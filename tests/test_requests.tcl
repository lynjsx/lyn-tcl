# tests/test_requests.tcl — what one request may leave behind for the next one

namespace eval ::lyntest {
    proc _whoami_app {} {
        clean_slate
        lassign [make_app {ui/pages/index.lynt {
proc Home {} {
    return (<p>hello</p>)
}
}}] app t
        ::lyn::rpc::register whoami [dict create handler [list apply {{args req} {
            set u [::lyn::auth::user]
            return [::lyn::json::jstr [expr {$u eq "" ? "nobody" : [dict get $u name]}]]
        }}]]
        return [list $app $t]
    }

    test_case "Requests: the user of a bearer token is gone at the next request" {
        lassign [_whoami_app] app t
        set tok [::lyn::auth::issue_token [dict create sub 7 name alice] 300]
        assert_eq [dict get [rpc_json [::lyn::testing::rpc $t whoami {} [list Authorization "Bearer $tok"]]] result] alice
        assert_eq [dict get [rpc_json [::lyn::testing::rpc $t whoami]] result] nobody "request without a token"
        assert_eq [dict get [rpc_json [::lyn::testing::rpc $t whoami {} {Authorization "Bearer broken.token.x"}]] result] nobody "request with a bad token"
        assert_eq [::lyn::auth::user] "" "no user between requests"
        assert_eq $::lyn::auth::active_jti "" "no token id between requests"
    }

    test_case "Requests: signing out revokes the caller's token only" {
        lassign [_whoami_app] app t
        ::lyn::rpc::register sign_out [dict create handler [list apply {{args req} { ::lyn::auth::logout $req; return ok }}]]
        set alice [::lyn::auth::issue_token [dict create sub 7 name alice] 300]
        ::lyn::testing::rpc $t whoami {} [list Authorization "Bearer $alice"]
        # A stranger signs out: alice's token was the last one seen and must stay valid
        ::lyn::testing::rpc $t sign_out
        assert_eq [dict get [rpc_json [::lyn::testing::rpc $t whoami {} [list Authorization "Bearer $alice"]]] result] alice
        ::lyn::testing::rpc $t sign_out {} [list Authorization "Bearer $alice"]
        assert_eq [dict get [rpc_json [::lyn::testing::rpc $t whoami {} [list Authorization "Bearer $alice"]]] result] nobody
    }

    test_case "Requests: grants, sessions, page state and an open transaction end with the request" {
        lassign [_whoami_app] app t
        ::lyn::db::connect "sqlite::memory:"
        ::lyn::db::execute {CREATE TABLE notes (body TEXT)}
        ::lyn::rpc::register leave_things [dict create handler [list apply {{args req} {
            ::lyn::permissions::grant {notes.delete}
            ::lyn::session::put who alice
            ::lyn::page::title "Secret title"
            ::lyn::context::set_val draft "private"
            ::lyn::db::execute BEGIN
            ::lyn::db::execute {INSERT INTO notes VALUES ('half done')}
            return ok
        }}]]
        ::lyn::testing::rpc $t leave_things
        assert_eq [::lyn::permissions::allowed notes.delete] 0 "grant"
        assert_eq [::lyn::session::get who] "" "session"
        assert_eq [::lyn::page::get_title] "" "title"
        assert_eq [::lyn::context::get draft] "" "context"
        assert_eq [::lyn::db::qb_count [::lyn::db::qb notes]] 0 "open transaction"
        ::lyn::db::reset
    }

    test_case "Requests: text from a visitor never counts as a typed value" {
        set open [format %c 123]
        foreach text [list "null oops" "string hello" "int 5" "object {a b}" $open "a ${open}b" "\"x" "{int} {7}"] {
            assert_eq [::lyn::json::is_jval $text] 0 $text
            assert_eq [::lyn::json::unwrap $text] $text
        }
        ::lyn::db::connect "sqlite::memory:"
        ::lyn::db::execute {CREATE TABLE notes (body TEXT)}
        foreach text [list "null oops" $open "string hello"] {
            ::lyn::db::execute {DELETE FROM notes}
            ::lyn::db::execute {INSERT INTO notes (body) VALUES (?)} [list $text]
            assert_eq [dict get [lindex [::lyn::db::query {SELECT body FROM notes}] 0] body] $text
        }
        ::lyn::db::reset
    }

    test_case "RPC: a function may return any text, number, list or response-shaped object" {
        lassign [_whoami_app] app t
        foreach {name script} {
            words   {return "three odd words"}
            brace   {return "\{"}
            one     {return alone}
            number  {return [::lyn::json::jint 42]}
            shaped  {return [::lyn::json::obj status [::lyn::json::jint 500] headers "" body "x"]}
            list    {return [::lyn::json::jarr [list [::lyn::json::jint 1] [::lyn::json::jstr b]]]}
        } {
            ::lyn::rpc::register $name [dict create handler [list apply [list {args req} $script]]]
        }
        foreach {name expected} {
            words {"result":"three odd words"} brace {"result":"\u007b"} one {"result":"alone"} number {"result":42}
            shaped {"result":{"status":500,"headers":"","body":"x"}} list {"result":[1,"b"]}
        } {
            set res [::lyn::testing::rpc $t $name]
            assert_eq [dict get $res status] 200 $name
            assert_contains [string map {"\"\{\"" "\"\\u007b\""} [dict get $res body]] $expected $name
        }
    }

    test_case "Static files: every type arrives byte for byte, with its own status text" {
        clean_slate
        set text "a { content: \"caf\u00e9 \u20ac\" }"
        set dir [make_project [list ui/pages/index.lynt "proc Home {} { return (<p>caf\u00e9</p>) }" public/a.css $text public/a.svg "<svg><text>$text</text></svg>" public/a.txt $text]]
        set bytes ""
        for {set i 0} {$i < 256} {incr i} { append bytes [format %c $i] }
        foreach name {a.ico a.mp3 a.png a.woff} {
            set fh [open [file join $dir public $name] w]; fconfigure $fh -translation binary; puts -nonewline $fh $bytes; close $fh
        }
        with_server $dir {
            foreach name {a.css a.svg a.txt a.ico a.mp3 a.png a.woff} {
                set fh [open [file join $dir public $name] r]; fconfigure $fh -translation binary; set want [read $fh]; close $fh
                set res [::lyn::outbound::request GET $url/$name {} "" 5000 1]
                assert_true {[dict get $res bytes] eq $want} "$name: [string length [dict get $res bytes]] bytes instead of [string length $want]"
            }
            assert_contains [dict get [::lyn::outbound::request GET $url/ {} "" 5000 1] body] "caf\u00e9"
            set c [socket 127.0.0.1 [lindex [split $url :] end]]
            fconfigure $c -translation binary
            puts -nonewline $c "POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n0\r\n\r\n"; flush $c
            assert_contains [read $c] "HTTP/1.1 411 Length Required" "a body in pieces"
            close $c
        }
        foreach {code text} {202 Accepted 408 "Request Timeout" 409 Conflict 502 "Bad Gateway" 299 OK 499 Error} { assert_eq [::lyn::http::status_text $code] $text }
    }

    test_case "Layouts: those of a page's folder stand inside the ones above" {
        lassign [make_app {
            ui/pages/layout.lynt "proc Site {children} { Page::title Site\n return (<main>{\$children}</main>) }"
            ui/pages/index.lynt "proc Home {} { return (<p>home</p>) }"
            ui/pages/admin/layout.lynt "proc Office {children} { Page::title Office\n return (<section>{\$children}</section>) }"
            ui/pages/admin/index.lynt "proc Admin {} { return (<p>admin</p>) }"
            ui/pages/admin/users/list.lynt "proc Users {} { Page::title Users\n return (<p>users</p>) }"
            ui/pages/admin/report.lynt "# @Route(\"/report\")\nproc Report {} { return (<p>report</p>) }"
            ui/more/help.lynt "# @Route(\"/help\")\nproc Help {} { return (<p>help</p>) }"
            ui/pages/not_found.lynt "proc Missing {} { return (<p>missing</p>) }"
        }] app t
        foreach {path around title} {/ {main} Site /admin {main section} Office /admin/users/list {main section} Users /report {main section} Office /help {main} Site /nope {main} Site} {
            set body [dict get [::lyn::testing::get $t $path] body]
            set found [list]
            foreach {_ tag} [regexp -all -inline {<(main|section)[ >]} $body] { lappend found $tag }
            assert_eq $found $around $path
            assert_contains $body "<title>$title</title>" $path
        }
        set errors [::lyn::project::check [::lyn::project::new [make_project {
            ui/pages/not_found.lynt "proc Missing {} { return (<p>a</p>) }" ui/pages/a/not_found.lynt "proc Lost {} { return (<p>b</p>) }"}]]]
        assert_contains $errors "One page is enough"
    }

    test_case "Validation: between counts text and lists, and compares numbers" {
        foreach {value rules ok} {5 integer|between:1,9 1 12 integer|between:1,9 0 2.5 numeric|between:1,9 1 x numeric|between:1,9 0 abc between:1,3 1 abcd between:1,3 0} {
            assert_eq [expr {![catch {::lyn::validator::validate [dict create n $value] [dict create n $rules]}]}] $ok "$value $rules"
        }
        set three [::lyn::json::parse {[1,2,3]}]
        assert_eq [llength [dict get [::lyn::validator::validate [dict create n $three] {n array|between:1,3}] n]] 3
        assert_throws {::lyn::validator::validate [dict create n $three] {n array|between:1,2}}
    }

    test_case "Schedule: Sunday is 0 and 7, and a time that can't be read is an error" {
        set sunday [clock scan "2026-12-20 03:00:00" -gmt 1]
        foreach {time due} {"0 3 * * 7" 1 "0 3 * * 0" 1 "0 3 * * 1-7" 1 "0 3 * * 1-6" 0 "0 3 * * 6,7" 1 "0 3 * * */2" 1 "0 4 * * 7" 0} {
            assert_eq [::lyn::schedule::is_due $time $sunday] $due $time
        }
        assert_eq [::lyn::schedule::is_due "0 3 * * 7" [expr {$sunday + 86400}]] 0 Monday
        foreach wrong {nonsense "* * * *" "60 * * * *" "* * * * 8" "a * * * *" "*/0 * * * *" "1- * * * *"} {
            assert_throws [list ::lyn::schedule::call x $wrong foo] "Can't read the time"
        }
    }

    test_case "Live: an event has its payload, with a database and without" {
        foreach dsn {"" sqlite::memory:} {
            lassign [_plain_app] app t
            ::lyn::db::reset
            ::lyn::live::reset
            if {$dsn ne ""} { ::lyn::db::connect $dsn }
            ::lyn::live::channel "room:{id}" {apply {{user params} { expr {[dict get $params id] eq "7"} }}}
            ::lyn::live::publish room:7 said [::lyn::json::obj text [::lyn::json::jstr hello]]
            assert_contains [dict get [::lyn::testing::get $t /_lyn/live?channels=room:7] body] {"event":"said","payload":{"text":"hello"}}
            assert_eq [dict get [::lyn::testing::get $t /_lyn/live?channels=room:8] status] 403
            # More events than one answer holds: the next one goes on where this one ended
            for {set i 0} {$i < 130} {incr i} { ::lyn::live::publish room:7 said $i }
            set got 0; set at 1
            for {set i 0} {$i < 3} {incr i} {
                set answer [::lyn::json::parse [dict get [::lyn::testing::get $t "/_lyn/live?channels=room:7&since=$at"] body]]
                incr got [llength [::lyn::json::unwrap [::lyn::json::jget $answer events]]]
                set at [::lyn::json::jget_int $answer cursor 0]
            }
            assert_eq $got 130
        }
        ::lyn::db::reset
    }

    test_case "Endpoints: one with the parameter req takes forms and files, from the same site only" {
        clean_slate
        lassign [make_app {ui/api/files.lynt {
namespace eval shop::api {
    # @Route("POST", "/api/photos")
    proc add_photo {req} {
        set f [dict get $req files photo]
        ::lyn::upload::validate $f -allowedMimes {image/*} -field photo
        return [::lyn::json::obj name [jstr [dict get $f name]] size [jint [dict get $f size]] note [jstr [dict get $req formFields note]]]
    }
    # @Route("POST", "/api/notes")
    proc add_note {text:string} { return $text }
}
}}] app t
        set png [binary format H* 89504e470d0a1a0a0000]
        set photo [list [dict create fieldName photo name a.png clientMime image/png data $png]]
        assert_eq [dict get [::lyn::testing::upload $t /api/photos $photo {note hello}] body] {{"name":"a.png","size":10,"note":"hello"}}
        assert_eq [dict get [::lyn::testing::upload $t /api/photos $photo {note hello} {Origin http://evil.example}] status] 403
        assert_eq [dict get [::lyn::testing::upload $t /api/photos [list [dict create fieldName photo name a.png clientMime image/png data "<svg>"]] {note x}] status] 422
        assert_eq [dict get [::lyn::testing::upload $t /api/notes $photo {text hello}] status] 415
        assert_eq [dict get [::lyn::testing::post_json $t /api/notes [::lyn::json::obj text [::lyn::json::jstr hello]]] body] {"hello"}
    }

    test_case "lynt: new keeps an app that is there, and failed jobs are listed" {
        set dir [make_temp_dir again]/app
        set lynt [list [info nameofexecutable] [file join [::lyn::root_dir] bin lynt]]
        exec {*}$lynt new $dir
        assert_contains [exec {*}$lynt check $dir] "0 errors"
        assert_true {[file exists $dir/.gitignore]}
        set fh [open $dir/.env]; set before [read $fh]; close $fh
        assert_true {[catch {exec {*}$lynt new $dir 2>@1} out]}
        assert_contains $out "already exists and is not empty"
        set fh [open $dir/.env]; assert_eq [read $fh] $before ".env"; close $fh
        set fh [open $dir/boot.tcl w]; puts $fh "::lyn::queue::register broken {apply {{payload job} { error {no paper} }}}\nproc boot {app dir} { if {\[::lyn::queue::stats\] eq {pending 0 delayed 0 reserved 0 failed 0}} { ::lyn::queue::dispatch broken } }"; close $fh
        set fh [open $dir/lyn.json w]; puts $fh {{"bootstrap": "boot.tcl", "boot": "boot"}}; close $fh
        # DB_DSN in .env is connected before the bootstrap file runs, which adds a job here
        assert_contains [exec {*}$lynt queue:work $dir 2>@1] "Processed 1 job"
        assert_contains [exec {*}$lynt queue:failed $dir 2>@1] "no paper"
        assert_contains [exec {*}$lynt version] "lyn-tcl $::lyn::version"
    }
}
