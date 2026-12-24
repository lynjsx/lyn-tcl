# tests/test_library.tcl — the parts of the library that an app calls by name: text, JSON, uploads, validation, the database,
# addresses of pages, cross-origin answers, functions called from the browser, sessions and accounts

source [file join [file dirname [file normalize [info script]]] contract.tcl]

namespace eval ::lyntest {
    proc _status {script} {
        if {![catch {uplevel 1 $script} err opts]} { return ok }
        return [lrange [dict get $opts -errorcode] 0 1]
    }

    # What the validator says about one value: "" when it's fine
    proc _says {rules value {others {}}} {
        if {![catch {::lyn::validator::validate [dict merge [dict create v $value] $others] [dict create v $rules]} err opts]} { return "" }
        if {[lindex [dict get $opts -errorcode] 0] ne "LYN_VALIDATION"} { error $err }
        return [join [dict get [lindex [dict get $opts -errorcode] 1] v] " "]
    }

    test_case "Text: HTML there and back, links that could run something, and the text of an attribute" {
        set text {<a href="x">'&amp;' é</a>}
        assert_eq [::lyn::html::unescape [::lyn::html::escape $text]] $text
        foreach {attr url want} {
            href     https://a.example/x?y=1    =
            href     /page#part                 =
            href     mailto:a@example.com       =
            href     {java	script:alert(1)}   about:blank
            href     data:text/html,x           about:blank
            href     data:image/png;base64,AA   about:blank
            src      data:image/png;base64,AA   =
            srcset   {/a.png 1x, /b.png 2x}     =
            srcset   {/a.png 1x, javascript:x 2x} about:blank
        } {
            assert_eq [::lyn::html::safe_url $url $attr] [if {$want eq "="} {set url} else {set want}] "$attr $url"
        }
        foreach {sent text} {a%20b+c {a b c} %C3%A9%zz% \u00e9%zz% \u65e5%20\u672c {\u65e5 \u672c} caf\u00e9%41 caf\u00e9A %e2%82%ac%2B \u20ac+ %4 %4 "" ""} {
            assert_eq [::lyn::html::url_decode [subst -nocommands -novariables $sent]] [subst -nocommands -novariables $text] $sent
        }
        # Every attribute that a browser loads from or goes to
        foreach attr {href xlink:href src action formaction poster cite srcset data HREF FormAction} {
            assert_not_contains [::lyn::html::attribute $attr [_js javascript:alert(1)]] javascript $attr
            assert_contains [::lyn::html::attribute $attr [_js /page]] /page $attr
        }
        assert_contains [::lyn::html::attribute data-note [_js javascript:x]] javascript:x
        foreach {name json want} {
            draggable        false                          { draggable="false"}
            aria-hidden      true                           { aria-hidden="true"}
            className        {["a", null, "b", false, ""]}  { class="a b"}
            class            {{"on": true, "off": false, "0": "first"}} { class="on first"}
            class            {[]}                           {}
            value            null                           { value=""}
            title            null                           {}
            hidden           true                           { hidden}
            data-ready       true                           { data-ready}
            onclick          {"alert(1)"}                   {}
            srcdoc           {"<b>"}                        {}
            data-n           12345678901234567890           { data-n="1.2345678901235E+19"}
            title            {"\"quoted\" & <b>"}           { title="&quot;quoted&quot; &amp; &lt;b&gt;"}
        } {
            assert_eq [::lyn::html::attribute $name [::lyn::json::parse $json]] $want "$name $json"
        }
        assert_eq [::lyn::html::attribute style [::lyn::json::parse {{"color": "red;background:url(x)", "width": null, "margin": "1px"}}]] { style="color:red\;background:url(x);margin:1px"}
    }

    test_case "Text: addresses, queries, CSV, numbers and yes or no" {
        assert_eq [::lyn::html::canonical_path //a//b/] /a/b
        assert_eq [::lyn::html::canonical_path a\\b] /a%5Cb
        assert_eq [::lyn::html::canonical_path ""] /
        assert_eq [::lyn::html::parse_query "a=1&flag&&b=x%20y+z&c=%C3%A9&a=2"] "a 2 flag {} b {x y z} c \u00e9"
        assert_eq [::lyn::html::url_decode "100%&%zz%41"] "100%&%zzA"
        assert_throws {::lyn::html::check_header "X Y" 1} "Invalid HTTP header name"
        assert_throws {::lyn::html::check_header X "a\nSet-Cookie: b=1"} "CR/LF"
        assert_eq [::lyn::csv::parse "name,said\n\"Lin, Maya\",\"she said \"\"hi\"\"\"\n"] {headers {name said} rows {{name {Lin, Maya} said {she said "hi"}}}}
        assert_eq [::lyn::util::fmt_peso -1234567.891] "\u20b1-1,234,567.89"
        assert_eq [::lyn::util::fmt_peso 12] "\u20b112.00"
        foreach {v want} {7 7 " 8 " 8 7.6 8 abc -1 "" -1 010 10 -08 -8 +3 3 1e3 1000 0x1f -1 1e400 -1 NaN -1 9223372036854775807 9223372036854775807 9223372036854775808 -1 1e30 -1} { assert_eq [::lyn::util::as_int $v -1] $want "as_int '$v'" }
        foreach {v want} {7 7.0 7.25 7.25 08.50 8.5 010 10.0 .5 0.5 5. 5.0 -1.5e2 -150.0 abc -1.0 Inf -1.0 0x1f -1.0 1e999 -1.0} { assert_eq [::lyn::util::as_double $v -1.0] $want "as_double '$v'" }
        foreach {v want} {Yes 1 on 1 TRUE 1 1 1 no 0 Off 0 "" 0 0 0 maybe 2} { assert_eq [::lyn::util::as_bool $v 2] $want "as_bool '$v'" }
        assert_eq [::lyn::util::as_bool [::lyn::json::jbool 1]] 1
    }

    test_case "JSON: every escape, and what isn't JSON is an error with its place" {
        assert_eq [::lyn::json::parse_plain {"\/ \b \f \n \r \t \\ \" \u00e9"}] "/ \b \f \n \r \t \\ \" \u00e9"
        # A character beyond U+FFFF, as one escape pair, as itself and from its number
        _same [::lyn::json::parse_plain {"\ud83c\udf75"}] [::lyn::json::codepoint 0x1f375]
        assert_eq [::lyn::json::codepoint 0x4e16] \u4e16
        foreach {text said} {
            {[1 2]}        "Expected ','"
            {[1,}          "Un"
            {[1}           "Un"
            {{"a" 1}}      "Expected ':'"
            {{"a": 1 "b"}} "Expected ','"
            "\u007b\"a\": 1" "Un"
            {{a: 1}}       "Expected"
            nul            "Invalid"
            truth          "Invalid"
            fals           "Invalid"
            -              "Invalid"
            01             "trailing"
            1.             "trailing"
            {"abc}         "Unterminated"
            "\"ab\\"       "Unterminated"
            {"\u12"}       "uXXXX"
            {"\x"}         "escape"
            "\"a\u0001b\"" "control"
            {1 2}          "trailing"
            {}             "end"
        } {
            set wrong [catch {::lyn::json::parse $text} err]
            assert_true {$wrong} "'$text' was read as $err"
            assert_contains [string tolower $err] [string tolower $said] $text
        }
        foreach {open close} [list \[ \] "\u007b\"a\":" \u007d] {
            set text "[string repeat $open 70]1[string repeat $close 70]"
            assert_eq [lindex [_status {::lyn::json::parse $text}] 0] LYN_JSON_DEPTH $open
        }
        set o [::lyn::json::parse {{"i": 3, "whole": 4.0, "d": 1.5, "s": "7", "t": true, "n": null}}]
        foreach {how key want} {
            int i 3   int whole 4   int d -1   int s -1   int none -1
            double i 3.0   double d 1.5   double s -1   double none -1
            bool t 1   bool i -1   bool none -1
        } { assert_eq [::lyn::json::jget_$how $o $key -1] $want "$how of $key" }
        assert_eq [::lyn::json::encode "plain \"text\""] {"plain \"text\""}
    }

    test_case "Uploads: the type comes from the bytes, never from the name or from what the browser says" {
        set utf [encoding convertto utf-8 "caf\u00e9"]
        foreach {data mime ext} [list \
            "\x89PNG\r\n\x1a\n...." image/png png         "\xff\xd8\xff\xe0JFIF" image/jpeg jpg \
            GIF89a.... image/gif gif                      "RIFF....WEBPVP8 " image/webp webp \
            BM...... image/bmp bmp                        %PDF-1.7 application/pdf pdf \
            "PK\x03\x04...." application/zip zip          "\x1f\x8b\x08...." application/gzip gz \
            "\0\0\0\u0018ftypmp42" video/mp4 mp4            ID3...... audio/mpeg mp3 \
            {<svg onload="x()">} image/svg+xml bin        {<?xml version="1.0"?><svg/>} image/svg+xml bin \
            "<!DOCTYPE html><p>" text/html bin            "<script>x()</script>" text/html bin \
            "{\"a\": \"$utf\"}" application/json json     {[1, 2]} application/json json \
            "\u007bnot json" text/plain txt                    $utf text/plain txt \
            "\u007b\"a\": \"caf\xe9\"\u007d" application/json json "name;caf\xe9" text/plain txt \
            "\0\1\2" application/octet-stream bin         "" text/plain txt] {
            set f [::lyn::upload::new file photo.png "Image/PNG" $data]
            assert_eq [dict get $f sniffedMime] $mime [string range $data 0 20]
            assert_eq [::lyn::upload::safe_extension $mime] $ext $mime
        }
        assert_eq [dict get [::lyn::upload::new file list.csv "" "a,b\n1,2"] sniffedMime] text/csv
        assert_eq [dict get [::lyn::upload::new file "C:\\fakepath\\..\\.ht\u0001access " "" x] name] htaccess
        assert_eq [dict get [::lyn::upload::new file "/ .." "" x] name] upload.bin
        set long [dict get [::lyn::upload::new file "[string repeat \u4e16 100].png" "" x] name]
        assert_eq $long [string repeat \u4e16 65].png
        # The names in a form are UTF-8, as its values are
        set form "--b\r\nContent-Disposition: form-data; name=\"pr\u00e9nom\"\r\n\r\nZo\u00eb\r\n--b\r\nContent-Disposition: form-data; name=\"\u5199\u771f\"; filename=\"\u732b.png\"\r\n\r\nx\r\n--b--\r\n"
        foreach {fields uploads} [::lyn::http::parse_multipart [::lyn::util::utf8 $form] b] break
        assert_eq $fields [dict create pr\u00e9nom Zo\u00eb]
        assert_eq "[dict keys $uploads] [dict get $uploads \u5199\u771f name]" "\u5199\u771f \u732b.png"

        set png [::lyn::upload::new file a.png "" "\x89PNG\r\n\x1a\n...."]
        set svg [::lyn::upload::new file a.svg "" "<svg/>"]
        assert_eq [::lyn::upload::validate $png -allowedMimes {audio/* image/*} -allowedExtensions {.PNG jpg}] 1
        assert_throws {::lyn::upload::validate $svg -allowedMimes image/*} "'image/svg+xml' is not allowed"
        assert_throws {::lyn::upload::validate $png -allowedMimes text/*} "'image/png' is not allowed"
        assert_throws {::lyn::upload::validate $png -allowedExtensions pdf} "'.png' is not allowed"
        set wrong [catch {::lyn::upload::validate $png -maxBytes 5 -field avatar} err opts]
        assert_eq [dict get $opts -errorcode] {LYN_VALIDATION {avatar {{File exceeds maximum allowed size of 5 bytes.}}}}
        # A Markdown file has no type of its own
        assert_eq [::lyn::upload::validate [::lyn::upload::new file a.md "" "# hello"] -allowedExtensions md] 1
    }

    test_case "Validation: every rule, for typed values and for the texts of a form" {
        foreach {rules value said} [list \
            required "  " "The v field is required."       required [::lyn::json::jnull] "The v field is required." \
            required [::lyn::json::jint 0] ""               string [::lyn::json::jint 1] "The v field must be a string." \
            int 12 ""      int -012 ""      int 0x1f "The v field must be an integer."      int 1.5 "The v field must be an integer." \
            int 9223372036854775808 "The v field must be an integer."   int [::lyn::json::jbool 1] "The v field must be an integer." \
            numeric 1e3 ""     numeric .5 ""     numeric NaN "The v field must be numeric."     numeric [::lyn::json::jbool 0] "The v field must be numeric." \
            boolean true ""    boolean [::lyn::json::jbool 0] ""    boolean yes "The v field must be a boolean." \
            array [::lyn::json::jarr {}] ""     array a "The v field must be an array." \
            email "a@b.example" ""     email "a b@c.d" "The v field must be a valid email address." \
            url https://a.example/x ""     url javascript:x "The v field must be a valid URL."      url "http://a b" "The v field must be a valid URL." \
            int|min:10 010 ""     int|min:10 9 "The v field must be at least 10."     int|max:9 010 "The v field may not be greater than 9." \
            int|min:1 x "The v field must be an integer. The v field must be at least 1." \
            min:3 ab "The v field must be at least 3 characters."     max:2 "\u4e16\u754c" ""     max:2 abc "The v field may not be greater than 2 characters." \
            array|min:2 [::lyn::json::jarr [list [::lyn::json::jstr a]]] "The v field must have at least 2 items." \
            array|max:1 [::lyn::json::jarr [list [::lyn::json::jstr a] [::lyn::json::jstr b]]] "The v field may not have more than 1 items." \
            numeric|between:1,2 1.5 ""     numeric|between:1,2 x "The v field must be numeric. The v field must be between 1 and 2." \
            in:red,blue red ""     in:red,blue RED "The selected v is invalid."     not_in:red,blue blue "The selected v is invalid."     not_in:red,blue green "" \
            {regex:^[a-z]{2}:[0-9]$} ab:1 ""     {regex:^[a-z]{2}$} abc "The v format is invalid." \
            date 2026-12-23 ""     date 23.12.2026 "The v field must be a valid YYYY-MM-DD date." \
            alpha abc ""     alpha ab1 "The v field must only contain letters."     alpha_num ab1 ""     alpha_num ab-1 "The v field must only contain letters and numbers." \
            nullable|int "" ""     sometimes|int abc "The v field must be an integer."] {
            assert_eq [_says $rules $value] $said "$rules of '$value'"
        }
        foreach {rules value others said} {
            confirmed "open sesame" {v_confirmation "open sesame"} ""
            confirmed "open sesame" {v_confirmation "open"}        "The v confirmation does not match."
            confirmed "open sesame" {}                             "The v confirmation does not match."
            same:w a {w a} ""        same:w a {w b} "The v and w must match."                same:w a {} "The v and w must match."
            different:w a {w b} ""   different:w a {w a} "The v and w must be different."
        } { assert_eq [_says $rules $value $others] $said "$rules of '$value' with $others" }
        # A line break at the end belongs to none of them
        foreach {rules value} {email a@b.example url https://a.example/x alpha abc alpha_num ab1 date 2026-12-23 boolean true in:red,blue red {regex:^[a-z]{2}$} ab} {
            assert_true {[_says $rules $value] eq "" && [_says $rules "$value\n"] ne ""} $rules
        }
        assert_eq [::lyn::validator::validate [dict create a "5\n" b "1.50\n"] {a int b numeric}] {a 5 b 1.5}

        # What it gives back: only the fields with rules, and numbers as Tcl counts with them
        set ok [::lyn::validator::validate {age 08 price 010.50 code 007 admin 1 note ""} {age int price numeric code string note nullable gone sometimes|int}]
        assert_eq $ok {age 8 price 10.5 code 007 note {}}
        assert_eq [expr {[dict get $ok age] + 1}] 9
        assert_throws {::lyn::validator::validate {v 1} {v requird}} "requird"
    }

    test_case "Production: APP_ENV or LYN_ENV says so, and the other one can't take it back" {
        clean_slate
        foreach {app lyn is} {production "" 1    "" production 1    production development 1    development prod 1    " Production " " " 1    development "" 0    "" "" 0
            DEV " local " 0    test testing 0    productions "" 1    staging "" 1    dev staging 1    development " Prod " 1    "" live 1} {
            ::lyn::env::set_var APP_ENV $app
            ::lyn::env::set_var LYN_ENV $lyn
            assert_eq [::lyn::env::is_production] $is "APP_ENV='$app' LYN_ENV='$lyn'"
        }
        clean_slate
    }

    test_case "Production: an environment that Lyn doesn't know counts as it, and is named once" {
        clean_slate
        set dir [make_project {ui/pages/index.lynt "proc Home {} { return (<p>x</p>) }" .env "APP_ENV=prodution\n"} {{}}]
        set script "source [list [::lyn::root_dir]/lib/lyn/lyn.tcl]
            unset -nocomplain ::env(APP_ENV) ::env(LYN_ENV)
            set app \[::lyn::app::new \[dict create project \[::lyn::project::new [list $dir]\]\]\]
            foreach n {1 2} { puts \[::lyn::env::is_production\]; ::lyn::testing::get \[::lyn::testing::tester_new \$app\] / }
            ::lyn::env::set_var LYN_ENV \"live\\nis it\"; ::lyn::env::set_var APP_ENV {}; ::lyn::env::is_production"
        assert_eq [exec [info nameofexecutable] << $script 2> $dir/told.txt] "1\n1"
        set told [split [string trim [get_file $dir/told.txt]] \n]
        assert_eq [llength $told] 2 $told
        assert_contains [lindex $told 0] "APP_ENV=prodution isn't an environment that Lyn knows, so it counts as production"
        assert_contains [lindex $told 1] "LYN_ENV=live is it isn't"
        file delete -force $dir
        clean_slate
    }

    test_case "Files that aren't UTF-8 are read as they are: a page, .env and a migration" {
        clean_slate
        ::lyn::db::reset
        set dir [make_project {
            ui/pages/index.lynt "proc Home {} { return (<p>caf@ in a page</p>) }"
            .env "SHOP=caf@ shop\n"
            database/migrations/001_words.sql "CREATE TABLE words (word TEXT);\nINSERT INTO words VALUES ('caf@ in a table');\n"
        }]
        foreach rel {ui/pages/index.lynt .env database/migrations/001_words.sql} {
            set text [get_file $dir/$rel]
            set fh [open $dir/$rel wb]
            puts -nonewline $fh [string map {@ \xe9} $text]
            close $fh
        }
        set app [::lyn::app::new [dict create project [::lyn::project::new $dir]]]
        assert_contains [dict get [::lyn::testing::get [::lyn::testing::tester_new $app] /] body] "caf\u00e9 in a page"
        ::lyn::env::load $dir/.env
        assert_eq [::lyn::env::get SHOP] "caf\u00e9 shop"
        ::lyn::db::connect sqlite::memory:
        ::lyn::migrations::migrate $dir/database/migrations
        assert_eq [::lyn::db::query {SELECT word FROM words}] [list [list word "caf\u00e9 in a table"]]
        ::lyn::db::reset
        clean_slate
        file delete -force $dir
    }

    test_case "Database: values with a type, conditions, order, and what isn't a name or an operator" {
        clean_slate
        ::lyn::db::reset
        assert_throws {::lyn::db::query {SELECT 1} {} nowhere} "'nowhere' is not connected"
        assert_eq [::lyn::db::dsn nowhere] ""
        ::lyn::db::connect sqlite::memory:
        ::lyn::db::execute {CREATE TABLE teas (id INTEGER PRIMARY KEY, name TEXT, price REAL, note TEXT)}
        set add {INSERT INTO teas (name, price, note) VALUES (?, ?, ?)}
        ::lyn::db::execute $add [list [::lyn::json::jstr 007] [::lyn::json::jdouble 7.5] [::lyn::json::jnull]]
        ::lyn::db::execute $add [list "caf\u00e9 [_emoji] 'x' \"y\"; --" 1.50 ""]
        ::lyn::db::execute $add {Assam 9 strong}
        assert_eq [dict get [lindex [::lyn::db::query {SELECT name, note IS NULL AS none FROM teas WHERE price = ?} [list [::lyn::json::jdouble 7.5]]] 0] name] 007
        assert_eq [llength [::lyn::db::query {SELECT 1 FROM teas WHERE note IS ?} [list [::lyn::json::jnull]]]] 1
        _same [dict get [lindex [::lyn::db::query {SELECT name FROM teas WHERE id = 2}] 0] name] "caf\u00e9 [_emoji] 'x' \"y\"; --"
        # Values by their number: a ? after ?2 is the third one, and what stands in a text, a name or a comment isn't any
        assert_eq [::lyn::db::query {SELECT ?2 AS b, ?1 AS a, ? AS c, '?1' AS "?2", ?2 AS d -- ?9} {x y z}] {{b y a x c z ?2 ?1 d y}}

        set q [::lyn::db::qb teas]
        set names [list apply {{q} { set out [list]; foreach r [::lyn::db::qb_get $q] { lappend out [dict get $r id] }; return $out }}]
        assert_eq [{*}$names [::lyn::db::qb_order $q price desc]] {3 1 2}
        assert_eq [{*}$names [::lyn::db::qb_order [::lyn::db::qb_order $q note] id DESC]] {1 2 3}
        assert_eq [{*}$names [::lyn::db::qb_offset [::lyn::db::qb_limit [::lyn::db::qb_order $q id] 1] 1]] 2
        assert_eq [{*}$names [::lyn::db::qb_where $q note IS NULL]] 1
        assert_eq [{*}$names [::lyn::db::qb_where [::lyn::db::qb_where $q note "is not" NULL] name LIKE A%]] 3
        assert_eq [dict get [::lyn::db::qb_first [::lyn::db::qb_where $q id 3]] name] Assam
        assert_eq [::lyn::db::qb_first [::lyn::db::qb_where $q id 99]] ""
        assert_eq [_status {::lyn::db::qb_order $q id "ASC; DROP TABLE teas"}] LYN_SQL_DIR
        assert_eq [_status {::lyn::db::qb_where $q id "= 1 OR 1" 1}] LYN_SQL_OP
        assert_eq [_status {::lyn::db::qb_where $q "id; --" 1}] LYN_SQL_IDENT
        assert_eq [_status {::lyn::db::quote_any "a\0b"}] LYN_SQL_IDENT
        assert_eq [::lyn::db::quote_any {odd "name" [1]}] {"odd ""name"" [1]"}
        # What a write would leave out is refused: with a limit left out it would change every row that matches
        foreach part {limit offset} {
            foreach {write rest} {qb_update {{name Same}} qb_delete {}} {
                assert_eq [_status {::lyn::db::$write [::lyn::db::qb_$part [::lyn::db::qb_where $q id > 0] 1] {*}$rest}] LYN_SQL_PART
                assert_throws {::lyn::db::$write [::lyn::db::qb_$part $q 0] {*}$rest} "$write can't follow qb_$part"
                assert_eq "[::lyn::db::qb_count $q] [::lyn::db::qb_count [::lyn::db::qb_where $q name Same]]" "3 0" "$write after $part changed nothing"
            }
        }
        assert_eq [::lyn::db::qb_update [::lyn::db::qb_order [::lyn::db::qb_where $q id > 1] id] {note new}] 2 "an order alone"
        assert_eq [::lyn::db::qb_delete [::lyn::db::qb_where $q id > 1]] 2
        assert_eq [::lyn::db::qb_count $q] 1
    }

    test_case "Database: text with emoji that comes out of SQLite can be worked with like any other" {
        clean_slate
        ::lyn::db::connect sqlite::memory:
        # char(127861) is made by SQLite: Tcl gets its four bytes as they are. In Tcl 8.6 string tolower wrote past the end of
        # such a text, which ended the server
        set tea [_emoji]
        set many [string repeat "Tea$tea" 2000]
        ::lyn::db::execute {CREATE TABLE cups (id INTEGER PRIMARY KEY, name TEXT)}
        ::lyn::db::execute {INSERT INTO cups (name) VALUES (replace(hex(zeroblob(2000)), '00', 'Tea' || char(127861)))}
        set row [lindex [::lyn::db::query "SELECT name, char(127861) AS \"$tea\" FROM cups"] 0]
        foreach {op want} {tolower tea toupper TEA totitle Tea} {
            set got [string $op [dict get $row name]]
            assert_eq [string range $got 0 2] $want
            assert_eq [string length [::lyn::util::utf8 $got]] 14000 $op
        }
        _same [dict get $row name] $many
        foreach {k v} $row { if {$k ne "name"} { _same "$k $v" "$tea $tea"; _same [string tolower "$k$v"] $tea$tea } }
        lassign [::lyn::db::typed_rows "SELECT char(127861) AS \"$tea\"" 5] rows count columns
        _same [string tolower [lindex $columns 0]] $tea
        dict for {k v} [::lyn::json::jval [lindex $rows 0]] { _same [string toupper "$k[::lyn::json::jval $v]"] $tea$tea }
    }

    test_case "Profiler: the value of a secret column is hidden wherever its ? stands" {
        clean_slate
        ::lyn::db::connect sqlite::memory:
        ::lyn::db::execute {CREATE TABLE users (id INTEGER, name TEXT, password TEXT)}
        foreach {sql hidden} {
            {INSERT INTO users (id, name, password) VALUES (?, ?, ?)} {2}
            {INSERT INTO users (id, name, password) VALUES (1, ?, ?)} {1}
            {INSERT INTO users (id, password, name) VALUES (NULL, ?, ?)} {0}
            {insert into users(password,name) values (lower(?), 'a, b (?)'), ('x', ?)} {0}
            {INSERT INTO users VALUES (1, ?, ?)} {0 1}
            {REPLACE INTO main."users" ("id", [name], `password`) VALUES (coalesce(?, 1), 'x', trim(?, ' ')) ON CONFLICT DO UPDATE SET name = ?} {1}
            {INSERT INTO nowhere VALUES (?, ?)} {0 1}
            {UPDATE users SET name = ?, password = ? WHERE id = ?} {1}
            {UPDATE users SET password = lower(trim(?)), name = ?} {0}
            {SELECT * FROM users WHERE password IN (?, ?) AND name LIKE ?} {0 1}
            {SELECT * FROM users WHERE "password" = ? /* what? */ AND id > ?} {0}
            {SELECT ?, "a?b"} {}
        } {
            set values [list]
            for {set i 0} {$i < [regexp -all {\?} [regsub -all {'[^']*'|"[^"]*"|/\*.*?\*/} $sql ""]]} {incr i} { lappend values "value $i" }
            set got [::lyn::json::unwrap [::lyn::redact::bindings $sql $values]]
            assert_eq [llength $got] [llength $values] $sql
            set masked [list]
            for {set i 0} {$i < [llength $got]} {incr i} { if {[lindex $got $i] ne "value $i"} { lappend masked $i } }
            assert_eq $masked $hidden $sql
        }
    }

    test_case "Database: a transaction inside another one, and work for after it" {
        clean_slate
        ::lyn::db::reset
        ::lyn::db::connect sqlite::memory:
        ::lyn::db::execute {CREATE TABLE t (n)}
        set ::lyntest::after [list]
        ::lyn::db::after_commit {lappend ::lyntest::after now}
        assert_eq $::lyntest::after now "no transaction: at once"
        set got [::lyn::db::transaction {
            ::lyn::db::execute {INSERT INTO t VALUES (1)}
            ::lyn::db::after_commit {lappend ::lyntest::after later}
            assert_eq $::lyntest::after now
            # What an inner one asked for goes with it when it is undone
            catch {::lyn::db::transaction {
                ::lyn::db::execute {INSERT INTO t VALUES (2)}
                ::lyn::db::after_commit {lappend ::lyntest::after undone}
                ::lyn::db::transaction { ::lyn::db::after_commit {lappend ::lyntest::after inside} }
                error "the inner one fails"
            }} said
            assert_eq [::lyn::db::transaction { ::lyn::db::execute {INSERT INTO t VALUES (3)}; ::lyn::db::after_commit {lappend ::lyntest::after last}; set inner ok }] ok
            set outer done
        }]
        assert_eq [list $said $got $::lyntest::after] {{the inner one fails} done {now later last}}
        # One that fails is said in the log. The others are still done, and the transaction has its value
        rename ::lyn::app::_log_error ::lyntest::_kept_log
        proc ::lyn::app::_log_error {req msg info {status 500}} { lappend ::lyntest::logged "[dict get $req path]: $msg" [string match "*no ink*" $info] }
        set ::lyntest::logged [list]
        set got [::lyn::db::transaction { ::lyn::db::after_commit {error "no ink"}; ::lyn::db::after_commit {lappend ::lyntest::after next}; set outer value }]
        rename ::lyn::app::_log_error ""
        rename ::lyntest::_kept_log ::lyn::app::_log_error
        assert_eq [list $got [lindex $::lyntest::after end] $::lyntest::logged] {value next {{after_commit: no ink} 1}}
        assert_eq [::lyn::db::query {SELECT n FROM t}] {{n 1} {n 3}}
        # return inside one ends it with that value, and what was written stays
        set early [list apply {{} { return "[::lyn::db::transaction {
            ::lyn::db::transaction { ::lyn::db::execute {INSERT INTO t VALUES (4)}; return inner; error "not reached" }
        }], [::lyn::db::transaction { return outer; error "not reached" }]" }}]
        assert_eq [{*}$early] "inner, outer"
        assert_eq [llength [::lyn::db::query {SELECT n FROM t}]] 3
        ::lyn::db::connect_later sqlite::memory:
        assert_eq [::lyn::db::query {SELECT name FROM sqlite_master}] {} "another database, opened at the first question"
        ::lyn::db::reset
    }

    test_case "Database: a rollback that fails doesn't hide why it was needed" {
        clean_slate
        ::lyn::db::reset
        ::lyn::db::connect sqlite::memory:
        ::lyn::db::execute {CREATE TABLE t (n UNIQUE)}
        # (SQLite has already ended the transaction, and its savepoints: ROLLBACK is an error then)
        assert_eq [catch {::lyn::db::transaction { ::lyn::db::execute {INSERT INTO t VALUES (1)}; ::lyn::db::execute ROLLBACK; error "the outer reason" "" {SHOP outer} }} said opts] 1
        assert_eq [list $said [dict get $opts -errorcode]] {{the outer reason} {SHOP outer}}
        assert_eq [catch {::lyn::db::transaction { ::lyn::db::transaction { ::lyn::db::execute ROLLBACK; error "the inner reason" "" {SHOP inner} } }} said opts] 1
        assert_eq [list $said [dict get $opts -errorcode]] {{the inner reason} {SHOP inner}}
        assert_eq [catch {::lyn::db::transaction { ::lyn::db::execute {INSERT INTO t VALUES (2)}; ::lyn::db::execute {INSERT OR ROLLBACK INTO t VALUES (2)} }} said] 1
        assert_contains $said "UNIQUE"
        # The next one works
        ::lyn::db::transaction { ::lyn::db::execute {INSERT INTO t VALUES (3)} }
        assert_eq [::lyn::db::query {SELECT n FROM t}] {{n 3}}
        # One that is refused when it is written: nothing of it stays, no transaction stays open, and what waits for it isn't done
        ::lyn::db::execute {CREATE TABLE parent (id INTEGER PRIMARY KEY)}
        ::lyn::db::execute {CREATE TABLE child (parent_id INTEGER REFERENCES parent (id) DEFERRABLE INITIALLY DEFERRED)}
        set ::lyntest::after [list]
        assert_eq [catch {::lyn::db::transaction { ::lyn::db::execute {INSERT INTO child VALUES (7)}; ::lyn::db::after_commit {lappend ::lyntest::after done} }} said] 1
        assert_contains $said "FOREIGN KEY"
        assert_eq [list [::lyn::db::open_transactions] [::lyn::db::query {SELECT * FROM child}] $::lyntest::after] {{} {} {}}
        ::lyn::db::transaction { ::lyn::db::execute {INSERT INTO child VALUES (7)}; ::lyn::db::execute {INSERT INTO parent VALUES (7)}; ::lyn::db::after_commit {lappend ::lyntest::after done} }
        assert_eq [list [::lyn::db::query {SELECT parent_id FROM child}] $::lyntest::after] {{{parent_id 7}} done}
        ::lyn::db::reset
    }

    test_case "Database: after it ended a transaction by itself, nothing more is written in that block" {
        clean_slate
        ::lyn::db::reset
        set dir [make_temp_dir full]
        ::lyn::db::connect sqlite:$dir/a.sqlite
        ::lyn::db::connect sqlite::memory: other
        foreach db {default other} { ::lyn::db::execute {CREATE TABLE t (n UNIQUE)} {} $db }
        set wide [string repeat x 200000]
        foreach {ends why} {
            {::lyn::db::execute {INSERT INTO t VALUES (?)} [list $wide]} "database or disk is full"
            {::lyn::db::execute {INSERT OR ROLLBACK INTO t VALUES (1)}} "UNIQUE"
            {::lyn::db::execute ROLLBACK; error stop} "stop"
        } {
            foreach later {
                {::lyn::db::execute {INSERT INTO t VALUES (2)}}
                {::lyn::db::query {INSERT INTO t VALUES (2)}}
                {::lyn::db::execute_text "INSERT INTO t VALUES (2);"}
                {::lyn::db::transaction { ::lyn::db::execute {INSERT INTO t VALUES (2)} }}
            } {
                # (no room for more than there is now)
                ::lyn::db::query "PRAGMA max_page_count = [expr {[dict get [lindex [::lyn::db::query {PRAGMA page_count}] 0] page_count] + 1}]"
                set rc [catch {::lyn::db::transaction {
                    ::lyn::db::execute {INSERT INTO t VALUES (1)}
                    assert_contains [assert_throws $ends] $why
                    # (another database has nothing to do with it)
                    ::lyn::db::execute {INSERT OR IGNORE INTO t VALUES (5)} {} other
                    set said ""
                    catch $later said
                }} ended]
                assert_eq [list $rc [::lyn::db::query {SELECT n FROM t}]] {1 {}} "$ends, then $later"
                assert_contains $said "The transaction has ended already" $later
                ::lyn::db::query {PRAGMA max_page_count = 100000}
                ::lyn::db::transaction { ::lyn::db::execute {INSERT INTO t VALUES (3)} }
                assert_eq [::lyn::db::execute {DELETE FROM t}] 1 "the next one works"
            }
        }
        assert_eq [::lyn::db::query {SELECT n FROM t} {} other] {{n 5}}
        ::lyn::db::reset
        file delete -force $dir
    }

    test_case "Database: a file that is replaced or removed while the app runs" {
        clean_slate
        ::lyn::db::reset
        set dir [make_project {ui/api/words.lynt {
namespace eval app::api {
    # @Route("POST", "/api/words")
    proc add {word} { ::lyn::db::execute {INSERT INTO words VALUES (?)} [list $word]; return [count] }
    # @Route("GET", "/api/words")
    proc count {} { return [jint [dict get [lindex [::lyn::db::query {SELECT COUNT(*) AS n FROM words}] 0] n]] }
}
}} {{"database": "app.sqlite"}}]
        set make {{path n} {
            ::lyn::db::connect sqlite:$path made
            ::lyn::db::execute {CREATE TABLE words (word TEXT)} {} made
            for {set i 0} {$i < $n} {incr i} { ::lyn::db::execute {INSERT INTO words VALUES ('old')} {} made }
            ::lyn::db::execute {PRAGMA journal_mode=DELETE} {} made
            [dict get $::lyn::db::connections made] close
            dict unset ::lyn::db::connections made
            dict unset ::lyn::db::conn_dsn made
        }}
        apply $make $dir/app.sqlite 1
        set app [::lyn::app::new [dict create project [::lyn::project::new $dir]]]
        set t [::lyn::testing::tester_new $app]
        set add {{t} { return [dict get [::lyn::testing::post_json $t /api/words [::lyn::json::obj word [::lyn::json::jstr new]]] body] }}
        assert_eq [apply $add $t] 2
        set cmd [dict get $::lyn::db::connections default]
        assert_eq [apply $add $t] 3
        assert_eq [dict get $::lyn::db::connections default] $cmd "one connection for all requests"
        # Another file in its place: what is written goes there
        apply $make $dir/next.sqlite 10
        file rename -force $dir/next.sqlite $dir/app.sqlite
        assert_eq [apply $add $t] 11
        ::lyn::db::connect sqlite:$dir/app.sqlite look
        assert_eq [::lyn::db::query {SELECT COUNT(*) AS n FROM words} {} look] {{n 11}}
        [dict get $::lyn::db::connections look] close
        dict unset ::lyn::db::connections look
        dict unset ::lyn::db::conn_dsn look
        # One that comes with its own journal keeps it
        ::lyn::db::connect sqlite:$dir/next.sqlite made
        ::lyn::db::execute {CREATE TABLE words (word TEXT)} {} made
        for {set i 0} {$i < 20} {incr i} { ::lyn::db::execute {INSERT INTO words VALUES ('in the journal')} {} made }
        foreach end {"" -wal} { file copy $dir/next.sqlite$end $dir/kept$end }
        foreach end {"" -wal} { file rename -force $dir/kept$end $dir/app.sqlite$end }
        assert_eq [apply $add $t] 21
        # No file any more: an error, no empty database and no app without accounts
        file delete $dir/app.sqlite
        foreach n {1 2} { assert_eq [dict get [::lyn::testing::get $t /api/words] status] 500 }
        assert_throws {::lyn::db::tables} "was removed while the app was running"
        assert_eq [file exists $dir/app.sqlite] 0
        apply $make $dir/app.sqlite 4
        assert_eq [apply $add $t] 5 "there is one again"
        # In the middle of a transaction: what it wrote is in a file that nobody sees, so it fails
        apply $make $dir/third.sqlite 6
        assert_throws {::lyn::db::transaction {
            ::lyn::db::execute {INSERT INTO words VALUES ('lost')}
            file rename -force $dir/third.sqlite $dir/app.sqlite
        }} "nothing of it was kept"
        assert_eq [apply $add $t] 7
        ::lyn::db::reset
        file delete -force $dir
        clean_slate
    }

    test_case "Permissions: an app that names its own in app/boot.tcl starts while the database can't be read" {
        clean_slate
        ::lyn::db::reset
        set dir [make_project [list database/app.sqlite [string repeat "this is no database\n" 200] ui/pages/index.lynt "proc Home {} { return (<p>open</p>) }" \
            app/boot.tcl "namespace eval ::app {}\nproc ::app::boot {id dir} { ::lyn::permissions::define orders.refund {Give money back} Orders }\n"] \
            {{"bootstrap": "app/boot.tcl", "database": "database/app.sqlite"}}]
        set app [::lyn::app::new [dict create project [::lyn::project::new $dir]]]
        assert_eq [dict get [::lyn::testing::get [::lyn::testing::tester_new $app] /] status] 200
        assert_eq [dict keys $::lyn::permissions::defined_objects] orders.refund
        ::lyn::db::reset
        file delete -force $dir
        clean_slate
    }

    test_case "Database: one that can't be made is an error at once, and no connection of the app" {
        clean_slate
        ::lyn::db::reset
        set dir [make_temp_dir nodb]
        put_file $dir file "not a folder"
        assert_eq [catch {::lyn::db::connect sqlite:$dir/file/app.sqlite reports} said] 1
        assert_contains $said file
        assert_eq [list [::lyn::db::connection_names] [::lyn::db::is_connected reports]] {{} 0}
        # Named without opening it, each question says so, and it works as soon as the folder is there
        ::lyn::db::connect_later sqlite:$dir/file/app.sqlite reports
        assert_eq [catch {::lyn::db::query {SELECT 1 AS n} {} reports}] 1
        file delete $dir/file
        assert_eq [::lyn::db::query {SELECT 1 AS n} {} reports] {{n 1}}
        ::lyn::db::reset
        file delete -force $dir
    }

    test_case "Models: what a visitor may fill in, and nothing filled in at all" {
        clean_slate
        ::lyn::db::reset
        ::lyn::db::connect sqlite::memory:
        ::lyn::db::execute {CREATE TABLE people (id INTEGER PRIMARY KEY, name TEXT, admin INTEGER DEFAULT 0, pin TEXT DEFAULT '1234')}
        ::lyn::model::define Person {table people guarded {id admin} hidden pin}
        assert_eq [::lyn::model::create Person {id 7 name Maya admin 1}] {id 1 name Maya admin 0}
        assert_eq [_status {::lyn::model::create Person {admin 1}}] LYN_MASS_ASSIGN
        ::lyn::model::define Person {table people}
        assert_eq [_status {::lyn::model::create Person {name Maya}}] LYN_MASS_ASSIGN "without a list nothing can be filled in"
        ::lyn::model::define Note {}
        assert_eq [_status {::lyn::model::create Note {}}] LYN_MASS_ASSIGN
        ::lyn::db::reset
    }

    test_case "Routes: every kind of part, numbers in an address, and the address of a page by its name" {
        clean_slate
        lassign [make_app {
            ui/pages/teas/[id].lynt "namespace eval shop {\n    proc Tea {id:int {size:string small}} { return (<p>tea {\$id} {\$size}</p>) }\n}"
            ui/pages/docs/[...path].lynt "proc Docs {path:string} { set host \[Page::host]; return (<p>doc {\$path} at {\$host}</p>) }"
            ui/pages/price/[amount].lynt "proc Price {amount:float} { return (<p>price {\$amount}</p>) }"
            ui/pages/BigSale.lynt "proc Sale {} {\n    set to \[Page::url Tea {id 7 size {a b}}]\n    set all \"\[Page::url Docs {path a/b}] \[Page::url Tea {id 7}] \[Page::url Nobody]\"\n    return (<a href={\$to}>{\$all}</a>)\n}"
        }] app t dir
        foreach {uri status text} {
            /teas/7                      200 "tea 7 small"
            /teas/7?size=big             200 "tea 7 big"
            /teas/-3                     200 "tea -3 small"
            /teas/007                    404 ""
            /teas/7.5                    404 ""
            /teas/9223372036854775807    200 "tea 9223372036854775807 small"
            /teas/9999999999999999999    404 ""
            /docs/a/b%20c/%C3%A9         200 "doc a/b c/\u00e9 at 127.0.0.1:8080"
            /price/1.50                  200 "price 1.5"
            /price/010                   200 "price 10"
            /price/NaN                   404 ""
            /price/0x1f                  404 ""
            /big-sale                    200 "/docs/a%2Fb /teas/7 /"
        } {
            set res [::lyn::testing::get $t $uri]
            assert_eq [dict get $res status] $status $uri
            if {$text ne ""} { assert_contains [encoding convertfrom utf-8 [::lyn::util::utf8 [plain_text [dict get $res body]]]] [subst $text] $uri }
        }
        ::lyn::testing::assert_see [::lyn::testing::get $t /big-sale] {href="/teas/7?size=a%20b"}

        set table [::lyn::routing::new_table]
        ::lyn::routing::add_page table {componentName shop.Tea pattern teas/{id}/}
        ::lyn::routing::set_root_layout table Frame
        ::lyn::routing::set_not_found table Lost
        assert_eq [list [dict get $table rootLayout] [dict get $table notFound] [dict get [lindex [dict get $table pages] 0] pattern]] {Frame Lost /teas/{id}}
        ::lyn::routing::clear table
        assert_eq [list [dict get $table rootLayout] [dict get $table notFound] [dict get $table pages] [::lyn::routing::url_for $table Tea]] {{} {} {} {}}
    }

    test_case "Parameters: a default in the head of a proc is a value of its type, or null" {
        foreach {type text json} {int 5 5 int "" null int 1.5 null float 2 2 float x null bool true true bool "" null string 007 {"007"} array "" [] object "" \x7b\x7d
            array {["a", 1]} {["a",1]} object {{"a": [1]}} {{"a":[1]}} array oops null array 5 null} {
            assert_eq [::lyn::json::encode [::lyn::rpc::typed_default $type $text]] [subst -nocommands -novariables $json] "$type '$text'"
        }
    }

    test_case "Endpoints: what a body, a method and a type may be, in the endpoint's own answers" {
        clean_slate
        lassign [make_app {ui/api/teas.lynt {
namespace eval api {
    # @Route("PUT", "/api/teas/{id}")
    proc save {id:int {name:string none} {tags:array ""} {hot:bool false} {price:float 1.5}} {
        if {$name eq "taken"} { ::lyn::throw_http 409 "That name is taken" }
        if {$name eq "bad"} { ::lyn::throw_validation {name {{Not that one.}}} }
        if {$name eq "broken"} { error "at /srv/secret/path" }
        return "$id $name [llength $tags] $hot $price"
    }
    # @Route("GET", "/api/teas/{id}")
    proc show {id:int {since:float 0}} { return "$id $since" }
    # @Route("DELETE", "/api/teas/{id}")
    proc drop {id:int reason:string} { return $reason }
    # @Route("POST", "/api/photo")
    proc photo {{file:file nothing} {note:string ""} {tags:array ""}} { return "[if {$file eq "nothing"} {set file} else {dict get $file name}] $note [llength $tags]" }
    # @Route("POST", "/api/cover")
    proc cover {file:file} { return [dict get $file size] }
}
}}] app t dir
        set json {Content-Type application/json}
        set long "\"[string repeat x 1048577]\""
        foreach {method uri headers body status said} [list \
            PUT /api/teas/7 $json {{"name": "Assam", "tags": ["a", "b"], "hot": true, "price": 3}} 200 {"7 Assam 2 1 3"} \
            PUT /api/teas/7 $json "" 200 {"7 none 0 false 1.5"} \
            PUT /api/teas/7 $json {{"id": 9}} 200 {"7 none 0 false 1.5"} \
            PUT /api/teas/7?name=Query $json {{"name": "Body"}} 200 {"7 Query 0 false 1.5"} \
            PUT /api/teas/7 $json {{"hot": "yes"}} 200 {"7 none 0 1 1.5"} \
            PUT /api/teas/7 $json {{"tags": "a"}} 400 "must be an array" \
            PUT /api/teas/7 $json {{"tags": "[1]"}} 200 {"7 none 1 false 1.5"} \
            PUT /api/teas/7 $json {{"price": "NaN"}} 400 "'price' must be a float" \
            PUT /api/teas/7 $json {{"name": 5}} 400 "must be a string" \
            PUT /api/teas/7 $json {[1, 2]} 200 {"7 none 0 false 1.5"} \
            PUT /api/teas/7 $json "\u007b\"name\":" 400 "Invalid JSON body" \
            PUT /api/teas/7 $json "[string repeat \[ 70][string repeat \] 70]" 400 "nesting depth" \
            PUT /api/teas/7 $json $long 413 "Payload too large" \
            PUT /api/teas/7 {Content-Type text/plain} hello 415 "must be application/json" \
            PUT /api/teas/7 $json {{"name": "taken"}} 409 {{"error":"That name is taken"}} \
            PUT /api/teas/7 $json {{"name": "bad"}} 422 {"errors":{"name":["Not that one."]}} \
            PUT /api/teas/7 {Content-Type application/json Accept application/json} {{"name": "broken"}} 500 {{"error":"Internal Server Error"}} \
            PATCH /api/teas/7 $json "" 405 "Method not allowed" \
            GET /api/teas/x {} "" 404 "" \
            GET /api/teas/7?since=1e3 {} "" 200 {"7 1000.0"} \
            GET /api/teas/7?since=later {} "" 400 "'since' must be a float" \
            DELETE /api/teas/7 {} "" 400 "Missing 'reason'" \
            DELETE /api/teas/7?reason=old {Sec-Fetch-Site cross-site} "" 403 "Cross-site request refused" \
            POST /api/photo {} "" 200 {"nothing  0"} \
            POST /api/photo {Content-Type application/x-www-form-urlencoded} {note=hi+there&tags=["a"]} 200 {"nothing hi there 1"} \
            POST /api/cover {} "" 422 "Choose a file for 'file'"] {
            set res [::lyn::testing::request $t $method $uri $headers $body]
            set about "$method $uri [string range $body 0 40]"
            assert_eq [dict get $res status] $status "$about: [string range [dict get $res body] 0 200]"
            if {$said ne ""} { assert_contains [dict get $res body] $said $about }
            assert_not_contains [dict get $res body] /srv/secret $about
        }
        ::lyn::testing::assert_header [::lyn::testing::request $t PATCH /api/teas/7 $json] Allow "DELETE, GET, PUT"
        ::lyn::testing::assert_see [::lyn::testing::upload $t /api/photo [list [dict create fieldName file name a.png clientMime image/png data abc]] {note hi}] {"a.png hi 0"}
        # The same body with \n alone between the lines, as some clients write it
        set body "--b\nContent-Disposition: form-data; name=\"note\"\n\none\ntwo\n--b\nContent-Disposition: form-data; name=\"tags\"\n\n\[1\]\n--b--\n"
        ::lyn::testing::assert_see [::lyn::testing::post $t /api/photo $body {Content-Type "multipart/form-data; boundary=b"}] {"nothing one\ntwo 1"}
    }

    test_case "CORS: only the origins named, their preflights, and cookies when asked for" {
        clean_slate
        set asked [list apply {{opts method origin} {
            set req [::lyn::http::request_new $method /x [list Host a.example {*}[if {$origin ne ""} {list Origin $origin}]]]
            set res [::lyn::middleware::cors_mw $opts $req [list apply {{req} { ::lyn::http::response_text inside 200 {{Vary Accept}} }}]]
            set out [dict get $res status]
            foreach h {Origin Methods Headers Credentials} { lappend out [::lyn::http::get_header $res Access-Control-Allow-$h -] }
            return [concat $out [list [join [::lyn::http::all_headers $res Vary] |] [dict get $res body]]]
        }}]
        set one {origins https://partner.example methods GET headers X-Key}
        assert_eq [{*}$asked $one GET https://partner.example] {200 https://partner.example - - - {Accept, Origin} inside}
        # A cache keeps these apart from the answer for the partner
        assert_eq [{*}$asked $one GET https://other.example] {200 - - - - {Accept, Origin} inside}
        assert_eq [{*}$asked $one GET ""] {200 - - - - {Accept, Origin} inside}
        assert_eq [{*}$asked $one OPTIONS https://partner.example] {204 https://partner.example GET X-Key - Origin {}}
        assert_eq [{*}$asked $one OPTIONS https://other.example] {204 - - - - Origin {}}
        # One answer for everybody
        foreach origin {https://any.example ""} { assert_eq [{*}$asked {origins *} GET $origin] {200 * - - - Accept inside} $origin }
        assert_eq [{*}$asked [concat $one {credentials 1}] GET https://partner.example] {200 https://partner.example - - true {Accept, Origin} inside}
        assert_eq [lrange [{*}$asked {origins https://partner.example credentials 1} OPTIONS https://partner.example] 1 4] \
            {https://partner.example {GET, POST, PUT, PATCH, DELETE, OPTIONS} {Content-Type, Authorization, X-CSRF-Token, X-Lyn-Rpc} true}
        assert_eq [{*}$asked {} GET https://any.example] {200 - - - - {Accept, Origin} inside}
        foreach {has gives} {{} Origin {{Vary ""}} Origin {{Vary Accept} {vary Cookie}} {Accept, Cookie, Origin} {{Vary "Accept , ORIGIN"}} {Accept , ORIGIN} {{Vary *}} *} {
            assert_eq [join [::lyn::http::all_headers [::lyn::http::add_vary [::lyn::http::response 200 $has] Origin] Vary] |] $gives $has
        }
        assert_eq [_status {{*}$asked {origins {* https://a.example} credentials 1} GET ""}] LYN_CORS_CONFIG
    }

    test_case "Calls from the browser: arguments by place and by name, their types, and calls together" {
        clean_slate
        lassign [make_app {ui/pages/index.lynt {
proc Home {} {
    set said [state ""]
    return (<button onClick={() => { $said = order("a"); missing() }}>{$said}</button>)
}
} ui/actions/a.lynt {
# @Server
proc order {item:string {count:int 1} {price:float 2.5} {tags:array ""} {extra:object ""} {gift:bool false}} {
    return "$item $count $price [llength $tags] $gift"
}
# @Server
proc missing {} { ::lyn::throw_not_found "No such tea" }
proc inner {} { return secret }
}}] app t dir
        set ask [list apply {{t body {headers {}}} {
            set res [::lyn::testing::request $t POST /_lyn/rpc [concat {Content-Type application/json X-Lyn-Rpc 1} $headers] $body]
            set v [::lyn::json::parse_plain [dict get $res body]]
            foreach k {error result} { if {[dict exists $v $k]} { return [list [dict get $res status] [dict get $v $k]] } }
            return [list [dict get $res status] [dict get $v results]]
        }}]
        foreach {body want} {
            {{"fn": "order", "args": ["a"]}}                                {200 {a 1 2.5 0 false}}
            {{"fn": "order", "args": ["a", 2, 3, [1, 2], {}, true]}}        {200 {a 2 3 2 1}}
            {{"fn": "order", "args": {"price": 1.25, "item": "a"}}}         {200 {a 1 1.25 0 0}}
            {{"fn": "order", "args": {"item": "a", "gift": true}}}          {200 {a 1 2.5 0 1}}
            {{"fn": "order", "args": ["a", null]}}                          {200 {a  2.5 0 false}}
            {{"fn": "order", "args": {"count": 2}}}                         {400 {Missing required argument 'item'}}
            {{"fn": "order", "args": {"item": "a", "itme": 1}}}             {400 {Unknown argument 'itme'}}
            {{"fn": "order", "args": []}}                                   {400 {Missing required argument 'item'}}
            {{"fn": "order", "args": "a"}}                                  {400 {'args' must be a JSON array, or an object with the parameters' names}}
            {{"fn": "order", "args": [1]}}                                  {400 {Argument 'item' must be a string}}
            {{"fn": "order", "args": ["a", "2"]}}                           {400 {Argument 'count' must be an integer}}
            {{"fn": "order", "args": ["a", 1.5]}}                           {400 {Argument 'count' must be an integer}}
            {{"fn": "order", "args": ["a", 99999999999999999999]}}          {400 {Argument 'count' must be an integer}}
            {{"fn": "order", "args": ["a", 1, "2"]}}                        {400 {Argument 'price' must be a number}}
            {{"fn": "order", "args": ["a", 1, 1, {}]}}                      {400 {Argument 'tags' must be an array}}
            {{"fn": "order", "args": ["a", 1, 1, [], []]}}                  {400 {Argument 'extra' must be an object}}
            {{"fn": "order", "args": ["a", 1, 1, [], {}, 1]}}               {400 {Argument 'gift' must be a boolean}}
            {{"fn": "order", "args": ["a", 1, 1, [], {}, true, 7]}}         {400 {Too many arguments: expected at most 6, got 7}}
            {{"fn": "missing", "args": []}}                                 {404 {No such tea}}
            {{"fn": "inner", "args": {"x": 1}}}                             {404 {Unknown server function 'inner'}}
            {{"fn": "nobody", "args": []}}                                  {404 {Unknown server function 'nobody'}}
            {{"args": []}}                                                  {400 {Missing 'fn' field}}
            {[1]}                                                           {400 {RPC payload must be a JSON object}}
            null                                                            {400 {RPC payload must be a JSON object}}
        } { assert_eq [{*}$ask $t $body] $want $body }
        assert_eq [lindex [{*}$ask $t "\"[string repeat x $::lyn::rpc::max_body_bytes]\""] 0] 413
        set together {{"batch": [{"fn": "order", "args": ["a"]}, {"fn": "order", "args": {"no": 1}}, {"fn": "missing"}, 5]}}
        assert_eq [{*}$ask $t $together] {200 {{ok 1 result {a 1 2.5 0 false}} {ok 0 error {Missing required argument 'item'}} {ok 0 error {No such tea}} {ok 0 error {Unknown server function ''}}}}
        set many [join [lrepeat [expr {$::lyn::rpc::max_batch_size + 1}] {{"fn": "missing"}}] ,]
        assert_eq [{*}$ask $t "\u007b\"batch\": \[$many\]\u007d"] [list 400 "Batch exceeds $::lyn::rpc::max_batch_size calls"]
        assert_eq [::lyn::rpc::all_names] {missing order}
    }

    # Sends bytes as they are to a server that this process runs, and gives the whole answer
    proc _raw {port bytes} {
        set c [socket 127.0.0.1 $port]
        fconfigure $c -translation binary -blocking 0
        puts -nonewline $c $bytes; flush $c
        set ::lyntest::answer ""; set ::lyntest::closed 0
        fileevent $c readable [list apply {{c} {
            append ::lyntest::answer [read $c]
            if {[eof $c]} { close $c; set ::lyntest::closed 1 }
        }} $c]
        set guard [after 5000 {set ::lyntest::closed timeout}]
        vwait ::lyntest::closed
        after cancel $guard
        if {$::lyntest::closed ne "1"} { error "The server keeps the connection open" }
        return $::lyntest::answer
    }

    test_case "Components written in Tcl: state, context, live data and calls reach the browser" {
        clean_slate
        ::lyn::context::reset
        ::lyn::component::begin_request
        ::lyn::component::register Badge {isInteractive 1 minifiedJs {/* badge */} renderer {apply {{props ctx} {
            ::lyn::component::ctx_state $ctx count [::lyn::json::jint 2]
            ::lyn::component::ctx_prop $ctx label [::lyn::json::jstr "</script>"]
            ::lyn::component::ctx_context $ctx theme shop.theme [::lyn::json::jstr dark]
            ::lyn::component::ctx_live $ctx orders {orders office} [::lyn::json::jarr {}] list_orders [list [::lyn::json::jint 7]]
            dict set $ctx calls [dict create total [::lyn::json::jstr sum]]
            return "<b title=\"[dict get $props title]\">[::lyn::component::reactive_text 0 [::lyn::json::jstr "2 < 3"]]</b><i>two roots</i>"
        }}}}
        ::lyn::component::register Plain {isInteractive 0 renderer {apply {{props ctx} { return "<br>" }}}}
        set html [::lyn::component::render_component Badge {title hi}]
        assert_true {[regexp {^<div style="display:contents" data-pe-id="p1" data-pe-comp="Badge"><b title="hi"><!--pe:t:0-->2 &lt; 3<!--/pe:t:0--></b><i>two roots</i></div><script type="application/json" data-pe-state="p1">(.*)</script>$} $html -> json]} $html
        assert_not_contains $json </script>
        set cursor [::lyn::live::current_cursor]
        assert_eq [::lyn::json::parse_plain $json] [dict create state {count 2 theme dark orders {}} props {label </script>} \
            live [dict create orders [dict create channels {orders office} rpc list_orders args 7 cursor $cursor]] calls {total sum}]
        assert_eq [::lyn::context::get shop.theme] [::lyn::json::jstr dark] "the first one gives the shared value"
        ::lyn::context::set_val shop.theme [::lyn::json::jstr light]
        assert_contains [::lyn::component::render_component Badge {title hi}] {"theme":"light"}
        assert_eq [list [::lyn::component::has_live] [::lyn::component::has_interactive]] {1 1}
        assert_contains [::lyn::component::collected_js] "guard(\"Badge\",()=>\u007b\n/* badge */"
        assert_eq [::lyn::component::render_component Plain] <br>
        assert_eq [::lyn::component::all_names] {Badge Plain}
        assert_throws {::lyn::component::render_component Nobody} "Unknown component 'Nobody'"
        # Where the browser finds a component again: on its own element when there is one, else on one around it
        foreach {html alone} {
            <p>a</p> 1    {<p>a<br></p>} 1   {<div><div>a</div></div>} 1   {<div><!-- > --><p></p></div>} 1   <input/> 1   {<br><br>} 0
            {<p>a</p><p>b</p>} 0   {text <p></p>} 0   {<p>open} 0   {<p><!-- open</p>} 0   {</p>} 0   {<p>a</p> } 1   {<p>a</p>b} 0
        } { assert_eq [string match "<div style=\"display:contents\"*" [::lyn::component::_inject_root_attrs $html p1 X]] [expr {!$alone}] $html }
        clean_slate
    }

    test_case "The browser's own code: its parts, its version, and nothing else by that address" {
        lassign [_plain_app] app t dir
        set v [::lyn::browser_runtime::version]
        foreach {uri status cache} [list /_lyn/lyn.js 200 no-cache "/_lyn/lyn.js?v=$v" 200 "public, max-age=31536000, immutable" /_lyn/lyn.js?v=old 200 no-cache /_lyn/lyn.js?part=nav 200 no-cache] {
            set res [::lyn::testing::get $t $uri]
            assert_eq [list [dict get $res status] [::lyn::http::get_header $res Cache-Control]] [list $status $cache] $uri
        }
        foreach part {server ../lyn lyn.js} { ::lyn::testing::assert_status [::lyn::testing::get $t /_lyn/lyn.js?part=$part] 404 }
        assert_true {"joined" in [::lyn::browser_runtime::stdlib_function_names]}
        assert_eq [::lyn::browser_runtime::source_for nothing] ""
        # Only what a page uses is sent with it
        assert_eq [::lyn::browser_runtime::tree_shake_stdlib "a.b()"] ""
        set js [::lyn::browser_runtime::inline_prelude "__pe.tcl.len(__pe.tcl.joined(x)); s.__call(1)"]
        foreach word {len: count: joined: toStr= __call} { assert_true {[regexp "$word|[string trimright $word :=]\\W" $js]} "$word is missing" }
        assert_not_contains $js padLeft
    }

    test_case "Errors: a middleware's refusal keeps its status and text, anything else says nothing about itself" {
        lassign [_plain_app] app t dir
        ::lyn::app::use $app {apply {{req next} {
            switch -- [dict get $req path] {
                /teapot { ::lyn::throw_http 418 "I'm a <teapot>" }
                /broken { error "at /srv/secret/path" }
            }
            return [{*}$next $req]
        }}}
        set json {Accept application/json}
        foreach {uri headers status body} {
            /teapot {} 418 {<!doctype html><html><head><meta charset="utf-8"><title>418 I&#39;m a &lt;teapot&gt;</title></head><body><h1>418 I&#39;m a &lt;teapot&gt;</h1></body></html>}
            /teapot {Accept application/json} 418 {{"ok":false,"error":"I'm a <teapot>"}}
            /broken {} 500 {<!doctype html><html><head><meta charset="utf-8"><title>500 Internal Server Error</title></head><body><h1>500 Internal Server Error</h1></body></html>}
            /broken {Accept application/json} 500 {{"error":"Internal Server Error"}}
        } {
            set res [::lyn::testing::get $t $uri $headers]
            assert_eq [list [dict get $res status] [dict get $res body]] [list $status $body] $uri
            assert_eq [::lyn::http::get_header $res Cache-Control] no-store
            assert_eq [::lyn::http::get_header $res X-Frame-Options] DENY "$uri: an error has the headers of every answer, too"
        }
        ::lyn::app::without_security_headers $app
        assert_eq [::lyn::http::get_header [::lyn::testing::get $t /] X-Frame-Options none] none
        ::lyn::env::set_var APP_ENV production
        assert_eq [_status {::lyn::app::hot $app}] LYN_PROD_GUARD
        ::lyn::env::unset_var APP_ENV
        assert_throws {::lyn::app::hot [::lyn::app::new {}]} "requires"
        assert_eq [dict get [::lyn::http::response_json {a 1 b two}] body] {{"a":"1","b":"two"}}
        foreach {code text} {200 OK 201 Created 204 "No Content" 206 "Partial Content" 301 "Moved Permanently" 302 Found 303 "See Other" 304 "Not Modified"
            307 "Temporary Redirect" 308 "Permanent Redirect" 400 "Bad Request" 401 Unauthorized 402 "Payment Required" 403 Forbidden 404 "Not Found" 405 "Method Not Allowed"
            406 "Not Acceptable" 410 Gone 413 "Payload Too Large" 415 "Unsupported Media Type" 419 "Page Expired" 422 "Unprocessable Entity" 429 "Too Many Requests"
            500 "Internal Server Error" 501 "Not Implemented" 503 "Service Unavailable" 504 "Gateway Timeout" 508 "Loop Detected"} { assert_eq [::lyn::http::status_text $code] $text }
        assert_eq [::lyn::http::normalized_host_header "\[2001:DB8::1\]:8080"] {[2001:db8::1]:8080}
        assert_eq [::lyn::http::normalized_host_header "\[::1\]" 443] {[::1]:443}
        assert_eq [::lyn::http::normalized_host_header A.example] a.example:80
        assert_eq [::lyn::http::normalized_host_header "a\nb"] ""
    }

    test_case "Sessions: a note for one more request, the form token, and cookies over HTTPS only when asked for" {
        clean_slate
        assert_eq [::lyn::session::verify_csrf x] 0 "without a session"
        assert_eq [::lyn::session::pull_flash note none] none
        ::lyn::session::start [::lyn::http::request_new GET / {Host a.example}]
        ::lyn::session::flash note "Saved"
        ::lyn::session::put cart 3
        set token [::lyn::session::csrf_token]
        assert_eq [list [::lyn::session::verify_csrf $token] [::lyn::session::verify_csrf ${token}x] [::lyn::session::verify_csrf ""]] {1 0 0}
        set cookie [::lyn::http::get_header [::lyn::session::apply_pending_cookie [::lyn::http::response 200]] Set-Cookie]
        assert_not_contains $cookie Secure
        ::lyn::session::start [::lyn::http::request_new GET / [list Host a.example Cookie [lindex [split $cookie ";"] 0]]]
        assert_eq [list [::lyn::session::pull_flash note] [::lyn::session::pull_flash note gone] [::lyn::session::get cart]] {Saved gone 3}
        ::lyn::session::configure -secure 1
        ::lyn::session::start [::lyn::http::request_new GET / {Host a.example}]
        ::lyn::session::put cart 1
        assert_contains [::lyn::http::get_header [::lyn::session::apply_pending_cookie [::lyn::http::response 200]] Set-Cookie] "; Secure"
        assert_throws {::lyn::session::configure -lifetme 5} "Unknown session option '-lifetme'"
        clean_slate
    }

    test_case "Accounts: signing in, old password hashes, what a token must say, and who may be taken on" {
        clean_slate
        ::lyn::db::reset
        ::lyn::db::connect sqlite::memory:
        ::lyn::db::execute {CREATE TABLE members (id INTEGER PRIMARY KEY, login TEXT, pw TEXT, role TEXT)}
        ::lyn::auth::configure -table members -identifierColumn login -passwordColumn pw -secret [string repeat s 40]
        ::lyn::db::execute {INSERT INTO members (login, pw, role) VALUES (?, ?, 'boss')} [list Maya [::lyn::auth::hash "open sesame"]]
        ::lyn::session::start [::lyn::http::request_new GET / {Host a.example}]
        assert_eq [::lyn::auth::password_col] pw
        foreach {who with} {maya wrong nobody "open sesame" "' OR 1=1 --" x "" ""} { assert_eq [::lyn::auth::attempt $who $with] "" "$who" }
        assert_eq [::lyn::auth::check] 0
        assert_eq [_status {::lyn::auth::authorize orders.edit}] {LYN_HTTP 401}
        assert_eq [::lyn::auth::attempt MAYA "open sesame"] {id 1 login Maya role boss} "without the password"
        ::lyn::auth::define_gate boss {apply {{u args} { return [expr {[dict get $u role] eq "boss"}] }}}
        ::lyn::auth::define_gate owner {apply {{u of} { return [expr {[dict get $u id] == [dict get $of by]}] }}}
        ::lyn::auth::authorize boss
        assert_eq [list [::lyn::auth::can owner {by 1}] [::lyn::auth::can owner {by 2}] [::lyn::auth::can nothing {by 1}]] {1 0 0}
        assert_eq [_status {::lyn::auth::authorize nothing}] {LYN_HTTP 403}

        # Tokens
        set b64 [list apply {{json} { ::lyn::crypto::b64url_encode [::lyn::util::utf8 $json] }}]
        set sign [list apply {{b64 head body} {
            set text "[{*}$b64 $head].[{*}$b64 $body]"
            return "$text.[::lyn::crypto::hmac_sha256_b64url $text [string repeat s 40]]"
        }} $b64]
        set later [expr {[clock seconds] + 60}]
        set head {{"alg":"HS256","typ":"JWT"}}
        assert_eq [dict get [::lyn::auth::verify_token [{*}$sign $head "{\"typ\":\"access\",\"exp\":$later,\"sub\":\"7\"}"]] sub] 7
        foreach {head body said} [list \
            {{"alg":"none"}} "{\"typ\":\"access\",\"exp\":$later}" "Unsupported JWT algorithm" \
            {{"typ":"JWT"}} "{\"typ\":\"access\",\"exp\":$later}" "Unsupported JWT algorithm" \
            $head {{"typ":"access","exp":5}} "Token expired"    $head {{"typ":"access"}} "Token expired" \
            $head "{\"typ\":\"refresh\",\"exp\":$later}" "Invalid token type"    $head "{\"exp\":$later}" "Invalid token type"] {
            assert_throws {::lyn::auth::verify_token [{*}$sign $head $body]} $said
        }
        assert_throws {::lyn::auth::verify_token a.b} "Malformed token"
        assert_throws {::lyn::auth::verify_token "[::lyn::auth::issue_token {sub 7}]x"} "Invalid token signature"
        # A token may carry the account itself, and signs in for one request
        set token [::lyn::auth::issue_token [dict create user [::lyn::json::obj id [::lyn::json::jint 9] name [::lyn::json::jstr Rin] pw [::lyn::json::jstr hash]]]]
        ::lyn::auth::authenticate_from_request [::lyn::http::request_new GET / [list Host a.example Authorization "Bearer $token"]]
        assert_eq [::lyn::auth::user] {id 9 name Rin}
        # Entries for tokens that have ended go away by themselves
        ::lyn::auth::revoke_token old 5
        ::lyn::auth::revoke_token new
        assert_eq [dict keys $::lyn::auth::revocations] jti:new

        # Taking on an account: the app that decides itself who is signed in must agree
        ::lyn::auth::reset
        ::lyn::auth::configure -accountsLoader {apply {{limit} { return {{id 1 email ann@x.example name Ann password p} {id 2 email rin@x.example name Rin}} }}}
        ::lyn::session::start [::lyn::http::request_new GET / {Host a.example}]
        assert_eq [::lyn::auth::find_account "" RIN@x.example] {id 2 email rin@x.example name Rin}
        assert_eq [::lyn::auth::find_account 3] ""
        assert_eq [::lyn::auth::impersonate ann@x.example] {id 1 email ann@x.example name Ann}
        assert_eq [list [::lyn::auth::id] [::lyn::auth::is_impersonating]] {1 0} "nobody was signed in before"
        ::lyn::auth::stop_impersonating
        assert_eq [::lyn::auth::check] 0
        ::lyn::auth::configure -sessionUserResolver {apply {{} { return {id 5 name Fixed} }}}
        assert_eq [_status {::lyn::auth::impersonate 2}] {LYN_HTTP 409}
        assert_eq [::lyn::session::get $::lyn::auth::session_user_key none] none "and the session is as before"
        ::lyn::db::reset
        clean_slate
    }

    test_case "OAuth: an address that the provider hasn't checked is refused" {
        assert_eq [::lyn::oauth::require_verified_email {email a@b.example email_verified 1}] a@b.example
        foreach profile {{email a@b.example} {email a@b.example email_verified 0} {email_verified 1} {email "" email_verified 1}} {
            assert_eq [_status {::lyn::oauth::require_verified_email $profile}] {LYN_HTTP 403} $profile
        }
    }

    test_case "Settings: every way to write a value, yes or no, and numbers" {
        ::lyn::env::reset
        assert_eq [::lyn::env::parse "\ufeff# note\nexport A=1\nB = \"two words\"\r\nC='x#y'\nD=z # why\nnot a line\nE="] [::lyn::env::parse "A=1\nB=\"two words\"\nC='x#y'\nD=z # why\nE="]
        foreach {v bool int} {1 1 1 on 1 -1 Yes 1 -1 false 0 -1 OFF 0 -1 "" 7 -1 maybe 7 -1 010 7 10 08 7 8 5.5 7 -1} {
            ::lyn::env::set_var X $v
            assert_eq [list [::lyn::env::bool X 7] [::lyn::env::int X -1]] [list $bool $int] "'$v'"
        }
        foreach {line value} {
            {V="production" # live}      production
            "V=\"production\"\t# live\r" production
            {V='production' # it's on}   production
            {V="production"# live}       production
            "V=production\t# live"       production
            {V=production # "live"}      production
            {V="a # b" # c}              {a # b}
            {V='a # b' # c}              {a # b}
            {V="say \"hi\" # \\ x" # c}  {say "hi" # \ x}
            {V=#fff}                     #fff
            {V=a#b}                      a#b
            {V= # none yet}              {}
            {V="" # none yet}            {}
            {V="a" b # c}                "\"a\" b"
            {V='it's here'}              "it's here"
            {V="}                        "\""
        } {
            assert_eq [::lyn::env::parse $line] [list V $value] $line
        }
        ::lyn::env::reset
        ::lyn::config::reset
        ::lyn::config::load {mail.from a@b.example}
        ::lyn::config::merge {mail.name Shop}
        ::lyn::config::set_val app.debug 0
        assert_eq [list [::lyn::config::get mail.from] [::lyn::config::get mail.name] [::lyn::config::get app.debug] [::lyn::config::get nothing here] [::lyn::config::has app.debug] [::lyn::config::has nothing]] {a@b.example Shop 0 here 1 0}
        ::lyn::config::reset
        assert_eq [::lyn::config::has app.debug] 0
        clean_slate
    }

    test_case "Settings: a .env that is there and can't be read stops the app, and counts as production" {
        clean_slate
        set dir [make_project {ui/pages/index.lynt "proc Home {} { return (<p>x</p>) }"}]
        set said [list]
        foreach {make why} {
            {file mkdir $dir/.env} "a folder"
            {exec ln -s nowhere.env $dir/.env} "a link to a file that isn't there"
            {put_bytes $dir/.env "\xff\xfeA\x00P\x00P\x00_\x00E\x00N\x00V\x00=\x00p\x00r\x00o\x00d\x00"} "isn't text in UTF-8"
            {put_bytes $dir/.env "APP_ENV=production\n"; file attributes $dir/.env -permissions 0000} "permission denied"
        } {
            # (root reads every file)
            if {[string match *0000* $make] && $::tcl_platform(user) eq "root"} { continue }
            eval $make
            assert_eq [::lyn::env::is_production] 0 "before"
            assert_throws {::lyn::project::new $dir} $why
            assert_true {[::lyn::env::is_production]} $why
            assert_eq [catch {exec [info nameofexecutable] [::lyn::root_dir]/bin/lynt list $dir 2>@1} out] 1 $why
            assert_contains $out $why
            file delete -force $dir/.env
            ::lyn::project::new $dir
        }
        put_bytes $dir/.env "APP_ENV=\"production\" # live\n"
        ::lyn::project::new $dir
        assert_true {[::lyn::env::is_production]}
        file delete -force $dir
        clean_slate
    }

    test_case "Secrets: those in a list or an object are known again, short and empty ones aren't" {
        ::lyn::redact::begin
        ::lyn::redact::remember [::lyn::json::parse {[{"a": "pin-4711"}, [true, null], 4711471, 12, "", "abc"]}]
        assert_eq [::lyn::redact::forget "pin-4711 and 4711471, 12, abc"] "$::lyn::redact::mask and $::lyn::redact::mask, 12, abc"
        ::lyn::redact::begin
        assert_eq [::lyn::redact::forget pin-4711] pin-4711
    }

    test_case "Server: what isn't HTTP, bodies that are too large, HEAD, and a handler that fails" {
        clean_slate
        set dir [make_project [list public/a.css "a{}" public/page.html <p> public/data.json "{}" public/t.csv a,b public/app.mjs 1 public/x.jpg x public/x.gif x public/x.webp x public/x.woff2 x public/x.unknown x]]
        file mkdir $dir/public/sub
        file link -symbolic $dir/public/sub/same.css ../a.css
        file link -symbolic $dir/public/out.css ../lyn.json
        foreach {file type} {a.css text/css page.html text/html data.json application/json t.csv text/csv app.mjs application/javascript x.jpg image/jpeg x.gif image/gif x.webp image/webp
            x.woff2 font/woff2 x.unknown application/octet-stream sub/same.css text/css} {
            assert_eq [lindex [split [::lyn::http::get_header [::lyn::server::serve_static_file /$file $dir/public] Content-Type] ";"] 0] $type $file
        }
        foreach path {/ "" /sub /none.css /out.css /../lyn.json /%2e%2e/lyn.json /%252e%252e/lyn.json /.env /sub/./same.css "/a.css%00" "/a\\b"} {
            assert_eq [::lyn::server::serve_static_file $path $dir/public] "" $path
        }
        assert_eq [::lyn::server::serve_static_file /a.css $dir/nowhere] ""

        set srv [::lyn::server::start localhost 0 [list apply {{dir req} {
            if {[dict get $req path] eq "/fail"} { error "at /srv/secret/path" }
            set file [::lyn::server::serve_static_file [dict get $req path] $dir/public [expr {[dict get $req method] eq "HEAD"}]]
            return [if {$file ne ""} {set file} else {::lyn::http::response_text "got [dict get $req body]"}]
        }} $dir] "" 100]
        set port [dict get $srv port]
        # (after a refusal the server waits for the visitor to close, and _raw for the server)
        set linger $::lyn::server::linger_ms
        set ::lyn::server::linger_ms 100
        foreach {sent first body} [list \
            "GET /x HTTP/1.1\r\n\r\n" "200 OK" "got " \
            "POST /x HTTP/1.1\r\nContent-Length: 010\r\n\r\n0123456789" "200 OK" "got 0123456789" \
            "POST /x HTTP/1.1\r\nContent-Length: 2\r\nContent-Length: 2\r\n\r\nab" "200 OK" "got ab" \
            "POST /x HTTP/1.1\r\nContent-Length: 2\r\nContent-Length: 3\r\n\r\nabc" "400 Bad Request" "Bad Request" \
            "POST /x HTTP/1.1\r\nContent-Length: 3abc\r\n\r\nabc" "400 Bad Request" "Bad Request" \
            "POST /x HTTP/1.1\r\nContent-Length: -3\r\n\r\nabc" "400 Bad Request" "Bad Request" \
            "POST /x HTTP/1.1\r\nContent-Length: 101\r\n\r\n" "413 Payload Too Large" "Payload Too Large" \
            "POST /x HTTP/1.1\r\nContent-Length: 18446744073709551617\r\n\r\nabc" "413 Payload Too Large" "Payload Too Large" \
            "hello\r\n\r\n" "400 Bad Request" "Bad Request" \
            "GET /x HTTP/1.1\r\nno colon\r\n\r\n" "400 Bad Request" "Bad Request" \
            "GET /x HTTP/1.1\r\nA: 1\r\n folded\r\n\r\n" "400 Bad Request" "Bad Request" \
            "GET /x HTTP/1.1\r\nHost: a\r\nHost: b\r\n\r\n" "400 Bad Request" "Bad Request" \
            "GET /x HTTP/1.1\r\nA: [string repeat a 70000]" "400 Bad Request" "Bad Request" \
            "GET /a.css HTTP/1.1\r\n\r\n" "200 OK" "a{}"      "HEAD /a.css HTTP/1.1\r\n\r\n" "200 OK" "" \
            "HEAD /x HTTP/1.1\r\n\r\n" "200 OK" ""] {
            set answer [_raw $port $sent]
            set about [string range $sent 0 60]
            assert_eq [string range [lindex [split $answer \r] 0] 9 end] $first $about
            assert_eq [string range $answer [expr {[string first "\r\n\r\n" $answer] + 4}] end] $body $about
            if {[string match "HEAD /a*" $sent]} { assert_contains $answer "Content-Length: 3\r\n" "HEAD says how long the file is" }
        }
        # The reason goes to the log, not to the visitor
        rename ::puts ::lyntest::_puts
        proc ::puts {args} { if {[lindex $args 0] eq "stderr"} { lappend ::lyntest::said [lindex $args 1] } else { uplevel 1 [list ::lyntest::_puts {*}$args] } }
        set ::lyntest::said [list]
        set rc [catch {_raw $port "GET /fail HTTP/1.1\r\n\r\n"} answer]
        rename ::puts ""; rename ::lyntest::_puts ::puts
        ::lyn::server::stop [dict get $srv id]
        set ::lyn::server::linger_ms $linger
        assert_contains $answer "500 Internal Server Error"
        assert_not_contains $answer secret
        assert_contains $::lyntest::said "500 GET /fail: at /srv/secret/path"
        file delete -force $dir
    }

    # Sends head and body as a visitor does who listens only after having sent everything: {the answer, or what went wrong}
    proc _send_all {port head bytes} {
        set c [socket 127.0.0.1 $port]
        fconfigure $c -translation binary -blocking 0
        set ::lyntest::told ""; set ::lyntest::done ""
        puts -nonewline $c $head
        fileevent $c writable [list ::lyntest::_send_more $c $bytes]
        set guard [after 20000 {set ::lyntest::done "no answer in time"}]
        vwait ::lyntest::done
        after cancel $guard
        close $c
        return "$::lyntest::done$::lyntest::told"
    }
    proc _send_more {c left} {
        if {[catch {puts -nonewline $c [string repeat a [expr {min($left, 65536)}]]; flush $c} why]} { set ::lyntest::done "sending: $why"; return }
        if {$left > 65536} { fileevent $c writable [list ::lyntest::_send_more $c [expr {$left - 65536}]]; return }
        fileevent $c writable {}
        fileevent $c readable [list apply {{c} {
            if {[catch {append ::lyntest::told [read $c]} why]} { set ::lyntest::done "reading: $why"; return }
            if {[eof $c] || [regexp {\r\n\r\n.} $::lyntest::told]} { set ::lyntest::done " " }
        }} $c]
    }

    test_case "Server: who sends too much is told so, also after sending all of it, and a form may have one megabyte" {
        set srv [::lyn::server::start localhost 0 [list apply {{req} { return [::lyn::http::response_text "got [string length [dict get $req body]]"] }}] "" 2000000]
        set port [dict get $srv port]
        set form "Content-Type: application/x-www-form-urlencoded; charset=utf-8\r\n"
        foreach {head bytes want} [list \
            "Content-Length: 5000000\r\n" 5000000 "413 Payload Too Large" \
            "${form}Content-Length: 1048577\r\n" 1048577 "413 Payload Too Large" \
            "Content-Length: 1500000\r\n${form}" 1500000 "413 Payload Too Large" \
            "${form}Content-Length: 1048576\r\n" 1048576 "200 OK" \
            "Content-Type: text/plain\r\nContent-Length: 1500000\r\n" 1500000 "200 OK" \
            "Transfer-Encoding: chunked\r\n" 3000000 "411 " \
            "Content-Length: many\r\n" 3000000 "400 Bad Request"] {
            assert_contains [_send_all $port "POST /x HTTP/1.1\r\n$head\r\n" $bytes] "HTTP/1.1 $want" $head
        }
        # More parts than a form may have
        set parts [string repeat "--b\r\nContent-Disposition: form-data; name=\"a\"\r\n\r\n1\r\n" 65]--b--\r\n
        assert_contains [_send_all $port "POST /x HTTP/1.1\r\nContent-Type: multipart/form-data; boundary=b\r\nContent-Length: [string length $parts]\r\n\r\n$parts" 0] "HTTP/1.1 413 Payload Too Large"
        # The answer doesn't wait for the body
        assert_contains [_send_all $port "POST /x HTTP/1.1\r\n${form}Content-Length: 1048577\r\n\r\n" 0] "HTTP/1.1 413 Payload Too Large"
        # Not for ever: a while, and a number of bytes
        foreach {name few} {linger_ms 50 linger_bytes 100000} {
            set was [set ::lyn::server::$name]
            set ::lyn::server::$name $few
            set c [socket 127.0.0.1 $port]
            fconfigure $c -translation binary -blocking 0
            puts -nonewline $c "POST /x HTTP/1.1\r\nContent-Length: 5000000\r\n\r\n[if {$name eq "linger_bytes"} {string repeat a 200000}]"
            catch {flush $c}
            for {set i 0} {$i < 100 && ($i < 3 || [dict size $::lyn::server::conn_state])} {incr i} { after 50 {set ::lyntest::done ""}; vwait ::lyntest::done }
            assert_eq [dict size $::lyn::server::conn_state] 0 $name
            catch {close $c}
            set ::lyn::server::$name $was
        }
        ::lyn::server::stop [dict get $srv id]
        # The same in a test of an app, without a connection
        set t [::lyn::testing::tester_new [::lyn::app::new]]
        assert_eq [dict get [::lyn::testing::request $t POST /x {Content-Type application/x-www-form-urlencoded} [string repeat a=1& 300000]] status] 413
        assert_eq [dict get [::lyn::testing::request $t POST /x {Content-Type application/x-www-form-urlencoded} a=1] status] 404
    }

    test_case "Database: the ways to name a file, and the address of another database is none" {
        foreach {dsn path} {
            database/a.sqlite database/a.sqlite    /srv/a.sqlite /srv/a.sqlite    :memory: :memory:    C:/a.sqlite C:/a.sqlite    "my shop.sqlite" "my shop.sqlite"
            sqlite:a.sqlite a.sqlite    SQLite:a.sqlite a.sqlite    sqlite:/srv/a.sqlite /srv/a.sqlite    sqlite://a.sqlite a.sqlite    sqlite:///srv/a.sqlite /srv/a.sqlite
            sqlite::memory: :memory:    sqlite://:memory: :memory:    file:a.sqlite a.sqlite    file:/srv/a.sqlite /srv/a.sqlite    file:///srv/a.sqlite /srv/a.sqlite    FILE://localhost/srv/a.sqlite /srv/a.sqlite
        } { assert_eq [::lyn::db::path_of $dsn] $path $dsn }
        foreach {dsn why} {
            postgres://app:pin-4711@db.example/shop "SQLite only"    mysql:host=db;password=pin-4711 "SQLite only"    libsql://db.example "SQLite only"
            file:a.sqlite?mode=ro parameters    file:my%20shop.sqlite encoded    sqlite: "names no file"    sqlite:// "names no file"    "" "names no file"
        } {
            assert_eq [catch {::lyn::db::connect_later $dsn other} said] 1 $dsn
            assert_contains $said $why $dsn
            assert_not_contains $said pin-4711 $dsn
        }
        assert_true {"other" ni [::lyn::db::connection_names]}
        # An app says so when it starts, and makes no file of that name
        set dir [make_project {ui/pages/index.lynt "proc Home {} { return (<p>x</p>) }"} {{"database": "postgres://app:pin-4711@db.example/shop"}}]
        ::lyn::db::reset
        assert_eq [catch {::lyn::app::new [dict create project [::lyn::project::new $dir]]} said] 1
        assert_contains $said "SQLite only"
        assert_not_contains $said pin-4711
        assert_eq [glob -nocomplain -tails -directory $dir -- *postgres*] ""
        file delete -force $dir
        clean_slate
    }

    test_case "Addresses: every way to write one, and which are private" {
        foreach {text want} {
            1.2.3.4 {4 1 2 3 4}    1.2.3.256 ""    1.2.3 ""    " 1.2.3.4 " {4 1 2 3 4}
            ::1 {6 0 0 0 0 0 0 0 1}    [2001:db8::A] {6 8193 3512 0 0 0 0 0 10}    1:2:3:4:5:6:7:8 {6 1 2 3 4 5 6 7 8}    ::ffff:1.2.3.4 {6 0 0 0 0 0 65535 258 772}
            1:2:3 ""    1::2::3 ""    ::12345 ""    1:2:3:4:5:6:7:8:9 ""    1:2:3:4:5:6:7::8 ""   1:.2:3::4 ""    ::1.2.3.999 ""    g::1 ""    localhost ""
        } { assert_eq [::lyn::ip::parse $text] $want $text }
        foreach {text want} {127.1 {4 127 0 0 1} 2130706433 {4 127 0 0 1} 0x7f.1 {4 127 0 0 1} 0177.0.0.1 {4 127 0 0 1} 256.1 "" 1.2.3.4.5 "" 09.1 "" 4294967296 "" a.b ""} {
            assert_eq [::lyn::ip::parse_loose_v4 $text] $want $text
        }
        assert_eq [::lyn::ip::text {4 1 2 3 4}] 1.2.3.4
        assert_eq [::lyn::ip::text [::lyn::ip::parse 2001:db8::a]] 2001:db8:0:0:0:0:0:a
        foreach {text public} {8.8.8.8 1 10.1.2.3 0 ::ffff:10.1.2.3 0 64:ff9b::10.0.0.1 0 64:ff9b::8.8.8.8 1 2606:4700::1111 1 fe80::1 0 ::1 0} {
            assert_eq [::lyn::ip::is_public [::lyn::ip::parse $text]] $public $text
        }
        # Whom a limit counts: the /64 network of an IPv6 address, an IPv4 one also when it is written inside an IPv6 one
        foreach {text who} {
            203.0.113.7 203.0.113.7    ::ffff:203.0.113.7 203.0.113.7    ::FFFF:cb00:7107 203.0.113.7    64:ff9b::203.0.113.7 203.0.113.7
            2001:db8:1:2::1 2001:db8:1:2:0:0:0:0/64    2001:DB8:1:2:ffff:ffff:ffff:ffff 2001:db8:1:2:0:0:0:0/64    2001:db8:1:3::1 2001:db8:1:3:0:0:0:0/64
            "" ""    somebody somebody    fe80::1%en0 fe80::1%en0
        } { assert_eq [::lyn::ip::visitor $text] $who $text }
        assert_eq [::lyn::ip::in_list nonsense 0.0.0.0/0] 0
        assert_eq [::lyn::ip::in_list 10.1.2.3 {192.168.0.0/16 10.0.0.0/8}] 1
    }

    test_case "Outbound: a stand-in for tests sees checked calls, and a name without an address is an error" {
        ::lyn::outbound::mock [list apply {{method url headers body} { return [dict create status 200 headers {} body "$method $url $headers $body"] }}]
        set rc [catch {
            assert_eq [dict get [::lyn::outbound::request post https://a.example/x {A 1} "caf\u00e9"] body] "POST https://a.example/x A 1 caf\u00e9"
            assert_eq [_status {::lyn::outbound::request GET http://127.0.0.1/}] LYN_OUTBOUND_SSRF
            assert_eq [_status {::lyn::outbound::request "GET /x HTTP/1.1\nA:" https://a.example/}] LYN_OUTBOUND_INVALID
            assert_throws {::lyn::outbound::request GET https://a.example/ {A "b\r\nC: d"}} "CR/LF"
        } err opts]
        ::lyn::outbound::mock ""
        if {$rc} { return -options $opts $err }
        ::lyn::outbound::resolver {apply {{host} { return [list] }}}
        set said [_status {::lyn::outbound::request GET https://nowhere.example/}]
        ::lyn::outbound::resolver ""
        assert_eq $said LYN_OUTBOUND_DNS
    }

    test_case "Cache in memory: values end, and a full one makes room" {
        ::lyn::cache::reset
        set was $::lyn::cache::max_entries
        set ::lyn::cache::max_entries 20
        ::lyn::cache::put ended old 1
        ::lyn::cache::put stays 1.50 3600 {tea shop}
        dict set ::lyn::cache::mem ended [list old [expr {[clock seconds] - 5}]]
        assert_eq [list [::lyn::cache::get ended none] [::lyn::cache::get stays]] {none 1.50}
        dict set ::lyn::cache::mem ended [list old [expr {[clock seconds] - 5}]]
        for {set i 0} {$i < 18} {incr i} { ::lyn::cache::put k$i $i }
        ::lyn::cache::put one more
        assert_eq [list [dict size $::lyn::cache::mem] [::lyn::cache::get stays] [::lyn::cache::get k0]] {20 1.50 0} "the ended one made room"
        ::lyn::cache::put two more
        assert_eq [list [::lyn::cache::get stays gone] [::lyn::cache::get k0 gone] [::lyn::cache::get k2] [::lyn::cache::get two]] {gone gone 2 more} "else the oldest go"
        set runs 0
        foreach _ {1 2} { assert_eq [::lyn::cache::remember sum 60 { incr runs; format %.2f 1.5 }] 1.50 }
        assert_eq $runs 1
        ::lyn::cache::put a 1 60 tea; ::lyn::cache::put b 2 60 tea; ::lyn::cache::put a 3 60 tea
        ::lyn::cache::flush_tag tea
        assert_eq [list [::lyn::cache::get a gone] [::lyn::cache::get b gone] [::lyn::cache::get two]] {gone gone more}
        set ::lyn::cache::max_entries $was
        ::lyn::cache::reset
    }

    test_case "Storage: the disk of its own accord, one that isn't there, keys, and links that end" {
        clean_slate
        set dir [make_temp_dir disk]
        set was [pwd]
        cd $dir
        ::lyn::storage::reset
        set rc [catch {
            ::lyn::storage::put a/b.txt hello
            assert_eq [list [::lyn::storage::get a/b.txt] [file isfile $dir/storage/a/b.txt] [::lyn::storage::exists a//./b.txt]] {hello 1 1}
            ::lyn::storage::delete a/b.txt
            ::lyn::storage::delete a/b.txt
            assert_eq [::lyn::storage::exists a/b.txt] 0
            assert_throws {::lyn::storage::get x other} "'other' not registered"
            foreach key {../x a/../../x "a\\..\\x" "" / "a\0b"} { assert_eq [_status {::lyn::storage::put $key x}] LYN_STORAGE_TRAVERSAL "'$key'" }
            set url [::lyn::storage::temporary_url "caf\u00e9/1.txt" 60]
            regexp {expires=([0-9]+)&signature=([0-9a-f]+)} $url -> expires sig
            assert_eq [list [::lyn::storage::verify_temporary_url "caf\u00e9/1.txt" $expires $sig] [::lyn::storage::verify_temporary_url other $expires $sig] \
                [::lyn::storage::verify_temporary_url "caf\u00e9/1.txt" [expr {$expires + 1}] $sig] [::lyn::storage::verify_temporary_url "caf\u00e9/1.txt" soon $sig]] {1 0 0 0}
            regexp {expires=([0-9]+)&signature=([0-9a-f]+)} [::lyn::storage::temporary_url x -5] -> expires sig
            assert_eq [::lyn::storage::verify_temporary_url x $expires $sig] 0 "it has ended"
        } err opts]
        cd $was
        ::lyn::storage::reset
        file delete -force $dir
        return -options $opts $err
    }

    test_case "Mail: one that waits in the queue is sent by the worker, and a sender can't add headers" {
        clean_slate
        ::lyn::db::reset
        ::lyn::db::connect sqlite::memory:
        ::lyn::mailer::reset
        ::lyn::mailer::fake
        ::lyn::mailer::queue [dict create to maya@example.com subject "Tea" text "Hi"]
        assert_eq [::lyn::mailer::sent] {}
        ::lyn::queue::work mail
        assert_eq [dict get [lindex [::lyn::mailer::sent] 0] to] maya@example.com
        foreach {email name} {"a@b.example\nBcc: x@y.example" "" a@b.example "Shop\r\nBcc: x@y.example"} {
            assert_eq [_status {::lyn::mailer::default_from $email $name}] LYN_MAIL_HEADER_INJECTION
        }
        assert_throws {::lyn::mailer::send {to {} subject x text y}} "no recipient"
        # What it can't send isn't left out without a word
        rename ::lyn::app::_log_error ::lyntest::_kept_log
        proc ::lyn::app::_log_error {req msg info {status 500}} { lappend ::lyntest::logged $msg }
        set ::lyntest::logged [list]
        ::lyn::mailer::send {to a@b.example subject x text y cc c@b.example Reply-To d@b.example attachments {{name a.pdf}} note mine}
        rename ::lyn::app::_log_error ""
        rename ::lyntest::_kept_log ::lyn::app::_log_error
        assert_eq [regexp -all -inline {'[^']+' was left out} $::lyntest::logged] {{'cc' was left out} {'Reply-To' was left out} {'attachments' was left out}}
        assert_eq [dict get [lindex [::lyn::mailer::sent] end] note] mine
        ::lyn::mailer::reset
        ::lyn::db::reset
    }

    test_case "Mail: a name never adds a recipient, and never hides the others of a list" {
        # What the header To says of a mail to these
        set to [list apply {{to} {
            if {![regexp {\r\nTo: (.*?)\r\nSubject: } [::lyn::mailer::build_mime [dict create from shop@x.test to $to subject x text y]] -> line]} { return none }
            return [string map [list ",\r\n " " + "] $line]
        }}]
        foreach {given header} [list \
            me@x.test me@x.test    "  me@x.test " me@x.test    <me@x.test> me@x.test    {Jo Lin <me@x.test>} {"Jo Lin" <me@x.test>}    {"Lin, Jo" <me@x.test>} {"Lin, Jo" <me@x.test>}    {Lin, Jo <me@x.test>} {"Lin, Jo" <me@x.test>} \
            {a@x.test b@y.test} {a@x.test + b@y.test}    [list a@x.test {Jo Lin <b@y.test>}] {a@x.test + "Jo Lin" <b@y.test>}    {{Jo Lin <b@y.test>}} {"Jo Lin" <b@y.test>} \
            {"Jo <other@y.test>" <me@x.test>} {"Jo <other@y.test>" <me@x.test>}    {other@y.test <me@x.test>} {"other@y.test" <me@x.test>} \
            {"A \"B\" \\ C" <me@x.test>} {"A \"B\" \\ C" <me@x.test>}    {"other@y.test\\ " <me@x.test>} {"other@y.test\\" <me@x.test>}    {"other@y.test\ " <me@x.test>} {"other@y.test" <me@x.test>}    {J\o <me@x.test>} {"J\\o" <me@x.test>} \
            "J\u7b <me@x.test>" "\"J\u7b\" <me@x.test>"    [list "J\u7b <me@x.test>"] "\"J\u7b\" <me@x.test>"    [list {"Jo <x@y.test>" <a@x.test>} {"Al" <b@y.test>}] {"Jo <x@y.test>" <a@x.test> + "Al" <b@y.test>}] {
            assert_eq [{*}$to $given] $header $given
        }
        foreach given [list {<other@y.test> <me@x.test>} {<other@y.test> <me@x.test> } {"other@y.test" "third@y.test" <me@x.test>} {a@x.test, Jo <b@y.test>} {Jo "Tea" Lin <me@x.test>} {Jo <me@x.test>>} {"Jo" me@x.test} \
            [list a@x.test {<other@y.test> <me@x.test>}]] { assert_throws [list {*}$to $given] "isn't a mail address" }
        # In a list these have a \, as a name can: nobody could tell which it is
        foreach given [list "other@y.test J\\ <me@x.test>" [list a@x.test "J\u7b <b@y.test>"] [list {Al <a@x.test>} "J\u7d <b@y.test>"]] {
            assert_throws [list {*}$to $given] "can be one recipient or several"
        }
    }

    test_case "Schedule: each way to write a time" {
        set at [list apply {{expression when} { ::lyn::schedule::is_due $expression [clock scan $when -gmt 1] }}]
        foreach {expression due not} {
            @hourly       {2026-12-23 05:00}  {2026-12-23 05:01}
            @daily        {2026-12-23 00:00}  {2026-12-23 01:00}
            @midnight     {2026-12-23 00:00}  {2026-12-23 00:01}
            @weekly       {2026-12-20 00:00}  {2026-12-21 00:00}
            @monthly      {2026-12-01 00:00}  {2026-12-02 00:00}
            @Yearly       {2026-01-01 00:00}  {2026-02-01 00:00}
            {30 08 * * *} {2026-12-23 08:30}  {2026-12-23 09:30}
            {0 08-09 * * *}    {2026-12-23 09:00}  {2026-12-23 10:00}
            {5-20/5 * * * *}   {2026-12-23 09:15}  {2026-12-23 09:25}
            {*/20 * * * *}     {2026-12-23 09:40}  {2026-12-23 09:50}
            {0 0 13 * 5}       {2026-12-13 00:00}  {2026-12-14 00:00}
            {0 0 13 * 05}      {2026-12-25 00:00}  {2026-12-24 00:00}
            {0 0 * 01,12 1-5}  {2026-12-23 00:00}  {2026-12-26 00:00}
        } {
            assert_eq [list [{*}$at $expression $due] [{*}$at $expression $not]] {1 0} $expression
        }
        assert_eq [::lyn::schedule::is_due @every_minute] 1
        assert_eq [::lyn::schedule::is_due "* * *"] 0
        foreach expression {"60 * * * *" "* 24 * * *" "* * 0 * *" "* * * 13 *" "30-10 * * * *" "*/0 * * * *" "* * * *" "a * * * *" "1, * * * *" @sometimes} {
            assert_contains [::lyn::schedule::problem $expression] "Can't read the time '$expression'"
        }
        ::lyn::schedule::reset
        ::lyn::schedule::call broken @every_minute { error "no paper" }
        ::lyn::schedule::call fine @every_minute { set ::lyntest::ran 1 }
        assert_eq [::lyn::schedule::run_due] {{name broken status failed error {no paper}} {name fine status ran error {}}}
        ::lyn::schedule::reset
    }

    test_case "Live: channels, a stream, nothing new, and requests that make no sense" {
        clean_slate
        ::lyn::db::reset
        ::lyn::live::reset
        ::lyn::live::channel "orders.{id}" {apply {{user params} { expr {[dict get $params id] ne "9"} }}}
        ::lyn::live::channel news {apply {{user params} { return 1 }}}
        set ask [list apply {{query {headers {}} {method GET}} { ::lyn::live::handle [::lyn::http::request_new $method "/_lyn/live?$query" [concat {Host a.example} $headers]] }}]
        foreach {query status} [list channels=news 200 channels=news,orders.7 200 channels=orders.9 403 channels=news,secret 403 "" 400 channels=,, 400 \
            channels=[string repeat news. 60] 403 channels=[join [lrepeat 3 news] ,] 200] { assert_eq [dict get [{*}$ask $query] status] $status $query }
        set many [list]; for {set i 0} {$i <= $::lyn::live::max_channels} {incr i} { lappend many n$i }
        assert_eq [dict get [{*}$ask channels=[join $many ,]] status] 400
        assert_eq [::lyn::http::get_header [{*}$ask channels=news {} POST] Allow] GET
        foreach store {memory database} {
            if {$store eq "database"} { ::lyn::db::connect sqlite::memory: }
            set from [::lyn::live::current_cursor]
            assert_contains [dict get [{*}$ask channels=news&stream=1] body] ": cursor $from\n"
            assert_eq [dict get [::lyn::json::parse_plain [dict get [{*}$ask channels=news&since=$from] body]] events] {} $store
            set first [::lyn::live::publish news change [::lyn::json::obj n [::lyn::json::jint 1]]]
            ::lyn::live::publish other
            set last [::lyn::live::publish news note "caf\u00e9"]
            assert_true {$from < $first && $first < $last - 1} "$store: $from $first $last"
            assert_eq [::lyn::live::current_cursor] $last $store
            set got [::lyn::json::parse_plain [dict get [{*}$ask channels=news&since=$first] body]]
            assert_eq [list [dict get $got cursor] [llength [dict get $got events]] [dict get [lindex [dict get $got events] 0] event]] [list $last 1 note] $store
            # What isn't a whole number asks from the start on: everything that is kept
            foreach odd {-1 0x1 1e3 "" nan %20 1.5 99999999999999999999} {
                assert_eq [llength [dict get [::lyn::json::parse_plain [dict get [{*}$ask channels=news&since=$odd] body]] events]] 2 "$store: since=$odd"
            }
            assert_eq [llength [dict get [::lyn::json::parse_plain [dict get [{*}$ask channels=news&since=00$first] body]] events]] 1 "$store: a number with zeros before it"
            set stream [{*}$ask channels=news {Accept text/event-stream}]
            assert_eq [::lyn::http::get_header $stream Content-Type] "text/event-stream; charset=utf-8"
            assert_eq [regexp -all {(?n)^id: [0-9]+\ndata: \{.*\}$} [dict get $stream body]] 2 $store
            # A page that connects again asks at the same address, and says what it has
            foreach {had left} [list $first 1 $last 0 x 2] {
                assert_eq [regexp -all {(?n)^id: } [dict get [{*}$ask channels=news&since=0 [list Accept text/event-stream Last-Event-ID $had]] body]] $left "$store: Last-Event-ID $had"
            }
            assert_eq [regexp -all {(?n)^id: } [dict get [{*}$ask channels=news&since=$last [list Accept text/event-stream Last-Event-ID $first]] body]] 0 "$store: the larger one counts"
            set tag [::lyn::http::get_header [{*}$ask channels=news&since=$last] ETag]
            assert_eq [dict get [{*}$ask channels=news&since=$last [list If-None-Match $tag]] status] 304 $store
            assert_eq [dict get [{*}$ask channels=news&since=0 [list If-None-Match $tag]] status] 200 "$store: there is something new"
        }
        ::lyn::db::reset
        ::lyn::live::reset
    }

    test_case "Editors: completion, changes, closing, and messages that nobody knows" {
        set say [list apply {{method {params {}} {id 1}} { set a [::lyn::lsp::handle_message [concat [list method $method params $params] [if {$id ne ""} {list id $id}]]]; return [if {$a eq ""} {} else {::lyn::json::unwrap $a}] }}]
        assert_contains [dict get [{*}$say textDocument/completion] result] @Route
        assert_eq [dict get [{*}$say shutdown] result] ""
        assert_eq [dict get [{*}$say textDocument/hover] error code] -32601
        assert_eq [{*}$say initialized {} ""] ""
        assert_eq [{*}$say textDocument/didClose {} ""] ""
        # A file on its own, outside any project
        set uri untitled:a.lynt
        set bad "proc P {} {\n    return (<p>{\$gone}</p>)\n}"
        set found [dict get [{*}$say textDocument/didOpen [list textDocument [list uri $uri text $bad]] ""] params diagnostics]
        assert_eq [list [llength $found] [dict get [lindex $found 0] range start]] {1 {line 1 character 16}}
        assert_eq [dict get [{*}$say textDocument/didChange [list textDocument [list uri $uri] contentChanges [list [list text "proc P {} { return (<p>ok</p>) }"]]] ""] params diagnostics] ""

        set dir [make_temp_dir lsp]
        set in [open $dir/in wb]
        foreach text [list {{"jsonrpc":"2.0","id":"a","method":"shutdown"}} {{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{}}} {{"jsonrpc":"2.0","id":2,"method":"nothing/here"}} {{"jsonrpc":"2.0","method":"exit"}} {{"jsonrpc":"2.0","id":3,"method":"shutdown"}}] {
            puts -nonewline $in "Content-Type: x\r\nContent-Length: [string length $text]\r\n\r\n$text"
        }
        close $in
        set run "source {[file join [::lyn::root_dir] lib lyn lyn.tcl]}; ::lyn::lsp::serve stdin stdout"
        set fh [open $dir/run.tcl w]; puts $fh $run; close $fh
        exec [info nameofexecutable] $dir/run.tcl < $dir/in > $dir/out 2> $dir/err
        set fh [open $dir/out rb]; set out [read $fh]; close $fh
        set fh [open $dir/err rb]; set err [read $fh]; close $fh
        assert_eq [regexp -all -inline {"id":[^,]+} $out] {{"id":"a"} {"id":2}} "one that breaks doesn't end it, exit does"
        assert_contains $err textDocument
        file delete -force $dir
    }

    test_case "Testing an app: each check says what it expected and what came" {
        lassign [_plain_app] app t dir
        ::lyn::testing::with_header $t X-Probe 1
        assert_eq [dict get $::lyn::testing::testers $t defaultHeaders X-Probe] 1
        set res [::lyn::testing::get $t /]
        ::lyn::testing::assert_see [::lyn::testing::assert_ok $res] hello
        ::lyn::testing::assert_header $res X-Frame-Options DENY
        foreach {script said} {
            {assert_status $res 404 home}             "(home): expected HTTP 404, got 200. Body: <!"
            {assert_redirect $res /login}             "expected 3xx redirect, got 200"
            {assert_redirect [::lyn::http::response_redirect /a] /b} "expected Location '/b', got '/a'"
            {assert_see $res goodbye}                 "expected body to contain 'goodbye'"
            {assert_dont_see $res hello}              "expected body NOT to contain 'hello'"
            {assert_header $res X-Nothing}            "missing header 'X-Nothing'"
            {assert_header $res X-Frame-Options OPEN} "expected 'OPEN', got 'DENY'"
        } { assert_throws "::lyn::testing::$script" $said }
    }
}
