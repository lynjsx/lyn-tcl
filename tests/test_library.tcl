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
            "\0\1\2" application/octet-stream bin         "" text/plain txt] {
            set f [::lyn::upload::new file photo.png "Image/PNG" $data]
            assert_eq [dict get $f sniffedMime] $mime [string range $data 0 20]
            assert_eq [::lyn::upload::safe_extension $mime] $ext $mime
        }
        assert_eq [dict get [::lyn::upload::new file list.csv "" "a,b\n1,2"] sniffedMime] text/csv
        assert_eq [dict get [::lyn::upload::new file "C:\\fakepath\\..\\.ht\u0001access " "" x] name] htaccess
        assert_eq [dict get [::lyn::upload::new file "/ .." "" x] name] upload.bin
        set long [dict get [::lyn::upload::new file "[string repeat \u4e16 100].png" "" x] name]
        assert_eq $long [string repeat \u4e16 66]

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

        # What it gives back: only the fields with rules, and numbers as Tcl counts with them
        set ok [::lyn::validator::validate {age 08 price 010.50 code 007 admin 1 note ""} {age int price numeric code string note nullable gone sometimes|int}]
        assert_eq $ok {age 8 price 10.5 code 007 note {}}
        assert_eq [expr {[dict get $ok age] + 1}] 9
        assert_throws {::lyn::validator::validate {v 1} {v requird}} "requird"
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
        assert_eq [::lyn::db::qb_delete [::lyn::db::qb_where $q id > 1]] 2
        assert_eq [::lyn::db::qb_count $q] 1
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
            catch {::lyn::db::transaction { ::lyn::db::execute {INSERT INTO t VALUES (2)}; error "the inner one fails" }} said
            assert_eq [::lyn::db::transaction { ::lyn::db::execute {INSERT INTO t VALUES (3)}; set inner ok }] ok
            set outer done
        }]
        assert_eq [list $said $got $::lyntest::after] {{the inner one fails} done {now later}}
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
            return [concat $out [list [dict get $res body]]]
        }}]
        set one {origins https://partner.example methods GET headers X-Key}
        assert_eq [{*}$asked $one GET https://partner.example] {200 https://partner.example - - - inside}
        assert_eq [{*}$asked $one GET https://other.example] {200 - - - - inside}
        assert_eq [{*}$asked $one GET ""] {200 - - - - inside}
        assert_eq [{*}$asked $one OPTIONS https://partner.example] {204 https://partner.example GET X-Key - {}}
        assert_eq [{*}$asked $one OPTIONS https://other.example] {204 - - - - {}}
        assert_eq [{*}$asked {origins *} GET https://any.example] {200 * - - - inside}
        assert_eq [{*}$asked [concat $one {credentials 1}] GET https://partner.example] {200 https://partner.example - - true inside}
        assert_eq [lrange [{*}$asked {origins https://partner.example credentials 1} OPTIONS https://partner.example] 1 4] \
            {https://partner.example {GET, POST, PUT, PATCH, DELETE, OPTIONS} {Content-Type, Authorization, X-CSRF-Token, X-Lyn-Rpc} true}
        assert_eq [{*}$asked {} GET https://any.example] {200 - - - - inside}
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
}
