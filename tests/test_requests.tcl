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

    variable server_app {
        app/boot.tcl {
namespace eval app {
    proc boot {appId rootDir} {
        ::lyn::db::connect sqlite:$rootDir/app.sqlite
        ::lyn::db::execute {CREATE TABLE IF NOT EXISTS seen (who TEXT)}
        ::lyn::app::use $appId ::app::who
    }
    # Who asks is in a header, as from a proxy that signs people in
    proc who {req next} {
        set name [::lyn::http::header $req X-Name ""]
        if {$name ne ""} { ::lyn::auth::set_propagated_user [dict create id 1 name $name] }
        return [{*}$next $req]
    }
    proc me {} { set u [::lyn::auth::user]; return [expr {$u eq "" ? "nobody" : [dict get $u name]}] }
}
}
        ui/pages/index.lynt {
namespace eval app::pages {
    proc Home {} {
        set note [state "\n\nsecond"]
        set yes [jbool 1]
        set list [jarr [list [jint 1]]]
        return (<form><textarea name="a" value={$note}></textarea><textarea name="b" value={$yes}></textarea><textarea name="c" value={"\r\n<b>"}></textarea><textarea name="d" value={"plain"}></textarea><textarea name="e" value={$list}></textarea></form>)
    }
}
}
        ui/api/all.lynt {
namespace eval app::api {
    # @Route("GET", "/go")
    proc go {next:string {away:bool false}} { return [::lyn::http::response_redirect $next 302 $away] }
    # An answer that the app puts together itself, with nobody to look at its headers
    # @Route("GET", "/by-hand")
    proc by_hand {next:string {how:string new}} {
        if {$how eq "new"} { return [::lyn::http::response 302 [list [list location $next]] ""] }
        if {$how eq "with"} { return [::lyn::http::with_header [::lyn::http::response_text x 302] Location $next] }
        if {$how eq "set"} { return [::lyn::http::set_header [::lyn::http::response_text x 302] Location $next] }
        set res [::lyn::http::response_text fine 302]
        dict lappend res headers [list [if {$how eq "name"} {set next} else {format Location}] $next]
        return $res
    }
    # @Route("GET", "/header")
    proc header {} { return [::lyn::http::response 200 [list [list X-Name "na\u00efve \u65e5\u012f"]] fine] }
    # @Route("GET", "/says/{path}")
    proc says {path:string {text:string ""}} { return [::lyn::json::jstr "$path $text [::app::me]"] }
    # @Route("POST", "/says")
    proc says_all {text:string req} { return [::lyn::json::jstr $text] }
    # @Route("GET", "/slow")
    proc slow {} {
        set before [::app::me]
        ::lyn::db::transaction {
            ::lyn::db::execute {INSERT INTO seen (who) VALUES (?)} [list $before]
            after 700 {set ::app::done 1}
            vwait ::app::done
        }
        return "$before, then [::app::me]"
    }
    # @Route("GET", "/fast")
    proc fast {} { ::lyn::db::execute {INSERT INTO seen (who) VALUES (?)} [list [::app::me]]; return [::app::me] }
    # @Route("GET", "/seen")
    proc seen {} { return [::lyn::json::from_rows [::lyn::db::query {SELECT who FROM seen}]] }
    # @Route("GET", "/breaks")
    proc breaks {} { after 100 {set ::app::done 2}; vwait ::app::done; error "it broke" }
}
}
    }
    # Sends a request and leaves the connection open: its channel
    proc _send_to {url path {name ""}} {
        set c [socket 127.0.0.1 [lindex [split $url :] end]]
        fconfigure $c -translation binary
        puts -nonewline $c "GET $path HTTP/1.1\r\nHost: 127.0.0.1\r\n[if {$name ne ""} {format %s "X-Name: $name\r\n"}]\r\n"
        flush $c
        return $c
    }
    proc _answer_of {chan} { set text [read $chan]; close $chan; return $text }
    proc _body_of {answer} { return [string range $answer [expr {[string first "\r\n\r\n" $answer] + 4}] end] }

    test_case "The server: a redirect goes where the app may send people, whatever is in the address, and a header ends where it ends" {
        variable server_app
        clean_slate
        set dir [make_project $server_app {{"bootstrap": "app/boot.tcl"}}]
        with_server $dir {
            # \u012f and \u010a end in the bytes of a slash and of a line's end
            foreach {next want} {
                /%C4%AF/other.example /%C4%AF/other.example /%C4%8D%C4%8ASet-Cookie:a=b /%C4%8D%C4%8ASet-Cookie:a=b /caf%C3%A9?a=%C3%BC /caf%C3%A9?a=%C3%BC /%F0%9F%8D%B5 /%F0%9F%8D%B5 /plain?a=1%26b=2 /plain?a=1&b=2
            } {
                set answer [_answer_of [_send_to $url /go?next=$next]]
                assert_contains $answer "HTTP/1.1 302" $next
                assert_contains $answer "\r\nLocation: $want\r\n" $next
                assert_not_contains $answer "\r\nSet-Cookie:a=b" $next
            }
            foreach next {//other.example https://other.example %20//other.example %09//other.example /%09/other.example /%0a/other.example %01//other.example %00//other.example /%5Cother.example %5C%5Cother.example /%0d%0aSet-Cookie:a=b %C2%85//other.example /%7F/x} {
                set answer [_answer_of [_send_to $url /go?next=$next]]
                assert_true {![regexp -nocase -line {^Location:} $answer]} "$next: [string range $answer 0 200]"
                assert_not_contains $answer "\r\nSet-Cookie:a=b" $next
            }
            # Where the app says that it may go elsewhere: still in one line
            assert_contains [_answer_of [_send_to $url /go?away=1&next=https://other.example/%C4%AF]] "\r\nLocation: https://other.example/%C4%AF\r\n"
            set answer [_answer_of [_send_to $url /go?away=1&next=https://other.example/%0d%0aSet-Cookie:a=b]]
            assert_contains $answer "HTTP/1.1 400"
            assert_true {![regexp -nocase -line {^(Location|Set-Cookie):} $answer]}
            foreach how {new with set raw} {
                foreach {next want} {/%C4%AF/other.example /%C4%AF/other.example /%C4%8D%C4%8ASet-Cookie:a=b /%C4%8D%C4%8ASet-Cookie:a=b /a%2520b /a%20b} {
                    set answer [_answer_of [_send_to $url /by-hand?how=$how&next=$next]]
                    assert_contains [string map {location: Location:} $answer] "\r\nLocation: $want\r\n" "$how $next"
                }
                set answer [_answer_of [_send_to $url /by-hand?how=$how&next=/%0d%0aSet-Cookie:a=b]]
                assert_true {[regexp {^HTTP/1.1 [45]00 } $answer]} $how
                assert_true {![regexp -nocase -line {^(Location|Set-Cookie):} $answer]} $how
            }
            assert_contains [_answer_of [_send_to $url /by-hand?how=name&next=a%20b]] "HTTP/1.1 500"
            assert_contains [_answer_of [_send_to $url /header]] "X-Name: [::lyn::util::utf8 "na\u00efve \u65e5\u012f"]\r\n"

            # What a browser reads in a <textarea>: the first line break isn't part of it, so there is one more
            set html [_body_of [_answer_of [_send_to $url /]]]
            foreach {name text} [list a "\n\n\nsecond" b 1 c "\n\r\n&lt;b&gt;" d plain e Array] {
                assert_true {[regexp "<textarea\[^>\]* name=\"$name\"\[^>\]*>(\[^<\]*)</textarea>" $html -> got]} $name
                assert_eq $got $text $name
            }
        }
        file delete -force $dir
    }

    test_case "The server: bytes that aren't UTF-8 are taken as they are in every part of a request, and half a character harms nobody" {
        variable server_app
        clean_slate
        set dir [make_project $server_app {{"bootstrap": "app/boot.tcl"}}]
        set odd "a\xffz\xc3("
        set want [::lyn::util::utf8 $odd]
        with_server $dir {
            assert_eq [_body_of [_answer_of [_send_to $url /says/a%FFz%C3%28?text=$odd $odd]]] "\"$want $want $want\""
            foreach {type body} [list application/x-www-form-urlencoded text=$odd application/x-www-form-urlencoded text=a%FFz%C3%28 application/json "{\"text\":\"$odd\"}" \
                "multipart/form-data; boundary=x" "--x\r\nContent-Disposition: form-data; name=\"text\"\r\n\r\n$odd\r\n--x--\r\n"] {
                set c [socket 127.0.0.1 [lindex [split $url :] end]]
                fconfigure $c -translation binary
                puts -nonewline $c "POST /says HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Type: $type\r\nContent-Length: [string length $body]\r\n\r\n$body"
                flush $c
                assert_eq [_body_of [_answer_of $c]] "\"$want\"" $type
            }
            # Both halves of an emoji are one character, one of them alone is U+FFFD
            foreach {given said} [list {\ud83c\udf75} "\xf0\x9f\x8d\xb5" {\uD83C\uDF75x} "\xf0\x9f\x8d\xb5x" {\ud83c} "\xef\xbf\xbd" {\udf75\ud83c} "\xef\xbf\xbd\xef\xbf\xbd" {\ud83c\u007a} "\xef\xbf\xbdz" {\ud83c\ud83c\udf75} "\xef\xbf\xbd\xf0\x9f\x8d\xb5"] {
                set res [::lyn::outbound::request POST $url/says {Content-Type application/json} "{\"text\":\"$given\"}" 5000 1]
                assert_eq "[dict get $res status] [dict get $res bytes]" "200 \"$said\"" $given
            }
        }
        file delete -force $dir
    }

    test_case "The server: a handler that waits keeps its user and its transaction, also when somebody else asks meanwhile" {
        variable server_app
        clean_slate
        set dir [make_project $server_app {{"bootstrap": "app/boot.tcl"}}]
        with_server $dir {
            set one [_send_to $url /slow ann]
            after 150
            set two [_send_to $url /fast bob]
            set three [_send_to $url /fast]
            # One who doesn't wait for the answer, and one whose handler waits and fails
            close [_send_to $url /slow eve]
            set four [_send_to $url /breaks zoe]
            set five [_send_to $url /fast cat]
            assert_eq [_body_of [_answer_of $one]] {"ann, then ann"}
            assert_eq [_body_of [_answer_of $two]] {"bob"}
            assert_eq [_body_of [_answer_of $three]] {"nobody"}
            assert_contains [_answer_of $four] "HTTP/1.1 500"
            assert_eq [_body_of [_answer_of $five]] {"cat"}
            assert_eq [_body_of [_answer_of [_send_to $url /seen]]] {[{"who":"ann"},{"who":"bob"},{"who":"nobody"},{"who":"eve"},{"who":"cat"}]}
        }
        file delete -force $dir
    }

    test_case "Coroutines: a handler may use one, and it sees the same user" {
        if {[info commands ::coroutine] eq ""} { return }
        lassign [_whoami_app] app t
        ::lyn::rpc::register walk [dict create handler [list apply {{args req} {
            coroutine ::steps apply {{} { yield [::lyn::auth::user]; yield [::lyn::auth::user] }}
            set u [::steps]
            rename ::steps ""
            return [dict get $u name]
        }}]]
        ::lyn::testing::acting_as $t {id 7 name ann}
        assert_eq [dict get [rpc_json [::lyn::testing::rpc $t walk]] result] ann
        assert_eq [::lyn::auth::user] ""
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

    test_case "Pages: read, or sent a form, and nothing else" {
        lassign [make_app {ui/pages/index.lynt {proc Home {} {
            set name [state "0 7"]
            return (<main><b>{initials($name)}</b></main>)
        }}}] app t
        foreach {method path status} {GET / 200 HEAD / 200 POST / 200 PUT / 405 DELETE / 405 FOO / 405 FOO /none 404} {
            set res [::lyn::testing::request $t $method $path]
            assert_eq [dict get $res status] $status "$method $path"
            assert_eq [::lyn::http::get_header $res Allow] [if {$status == 405} {format "GET, HEAD, POST"}] "$method $path"
        }
        # (07 is no number here)
        assert_contains [regsub -all {<!--.*?-->} [dict get [::lyn::testing::get $t /] body] ""] ">07</b>"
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
        # As cron has it: 5/15 is from 5 on, and a day with a step isn't a day that is named
        foreach {time same} {
            "5/15 * * * *" "5,20,35,50 * * * *"   "0 20/2 * * *" "0 20,22 * * *"      "0 0 28/2 * *" "0 0 28,30 * *"   "0 0 * 11/1 *" "0 0 * 11,12 *"
            "0 0 * * 5/1" "0 0 * * 5,6,7"         "0 0 * * 2/5" "0 0 * * 0,2"         "0 0 * * */3" "0 0 * * 0,3,6"    "0 0 * * */7" "0 0 * * 0"
            "7/2147483648 * * * *" "7 * * * *"    "0 0 1-7/1 * *" "0 0 1-7 * *"
        } {
            # (every 23 hours of 2026, so that each hour comes)
            for {set at 1767225600} {$at < 1767225600 + 366 * 86400} {incr at 82800} {
                foreach minute {0 5 7 20} {
                    set when [expr {$at + $minute * 60}]
                    assert_eq [::lyn::schedule::is_due $time $when] [::lyn::schedule::is_due $same $when] "$time at [clock format $when -gmt 1]"
                }
            }
        }
        foreach {time dates} {
            "0 0 */2 * 1"  {2026-06-01 2026-06-15 2026-06-29 2026-07-13}
            "0 0 13 * */5" {2026-09-13 2026-11-13 2026-12-13 2027-06-13}
            "0 0 13 * 5"   {2026-06-05 2026-06-12 2026-06-13 2026-06-19}
            "5/25 9 * * *" {2026-06-01 2026-06-01 2026-06-01 2026-06-02}
        } {
            set at [clock scan "2026-05-31 12:00:00" -gmt 1]
            foreach date $dates {
                set at [::lyn::schedule::next_run $time $at]
                assert_eq [clock format $at -format %Y-%m-%d -gmt 1] $date $time
                assert_eq [::lyn::schedule::is_due $time $at] 1
            }
        }
        foreach wrong {nonsense "* * * *" "60 * * * *" "* * * * 8" "a * * * *" "*/0 * * * *" "1- * * * *"} {
            assert_contains [::lyn::schedule::problem $wrong] "Can't read the time"
            assert_eq [::lyn::schedule::next_run $wrong] ""
        }
    }

    test_case "Live: an event has its payload, with a database and without" {
        foreach dsn {"" sqlite::memory:} {
            lassign [_plain_app] app t
            ::lyn::db::reset
            ::lyn::live::reset
            if {$dsn ne ""} { ::lyn::db::connect $dsn }
            ::lyn::live::channel "room:{id}" {apply {{user params} { expr {[dict get $params id] eq "7"} }}}
            set at [::lyn::live::publish room:7 said [::lyn::json::obj text [::lyn::json::jstr hello]]]
            assert_contains [dict get [::lyn::testing::get $t /_lyn/live?channels=room:7] body] {"event":"said","payload":{"text":"hello"}}
            assert_eq [dict get [::lyn::testing::get $t /_lyn/live?channels=room:8] status] 403
            # More events than one answer holds: the next one goes on where this one ended
            for {set i 0} {$i < 130} {incr i} { ::lyn::live::publish room:7 said $i }
            set got 0
            for {set i 0} {$i < 3} {incr i} {
                set answer [::lyn::json::parse [dict get [::lyn::testing::get $t "/_lyn/live?channels=room:7&since=$at"] body]]
                incr got [llength [::lyn::json::unwrap [::lyn::json::jget $answer events]]]
                set at [::lyn::json::jget_int $answer cursor 0]
            }
            assert_eq $got 130
        }
        ::lyn::db::reset
    }

    test_case "Live: a page that stays open while the server restarts shows what happens next" {
        clean_slate
        set dir [make_project {app/boot.tcl {
namespace eval app {
    proc boot {appId rootDir} {
        set ::app::file $rootDir/count.txt
        ::lyn::db::connect sqlite::memory:
        ::lyn::live::channel count {apply {{user params} { return 1 }}}
    }
}
} ui/pages/index.lynt {
# @Server
proc how_many {} {
    if {![file exists $::app::file]} { return [jint 0] }
    set f [open $::app::file]; set n [gets $f]; close $f
    return [jint $n]
}
# @Server
proc add {} {
    set n [expr {[::lyn::json::unwrap [how_many]] + 1}]
    set f [open $::app::file w]; puts $f $n; close $f
    ::lyn::live::publish count
    return $n
}
proc Home {} {
    set n [live count [how_many] how_many]
    return (<p><b id="label">{$n}</b> <button id="add" onClick={() => add()}>add</button></p>)
}
}} {{"bootstrap": "app/boot.tcl"}}]
        with_server $dir {
            drive $url {/ {#add #add #add #add #add}}
            set open [dict get [lindex [drive $url {/ {}}] 0] source]
        }
        with_server $dir {
            drive $url {/ {#add}}
            set page [lindex [drive $url {/ {@live @live}} {} {} $open] 0]
        }
        assert_eq [dict get $page errors] {}
        set labels [list]; foreach s [dict get $page seen] { lappend labels [dict get $s label] }
        assert_eq $labels {5 6 6}
        assert_eq [llength [lsearch -all -exact [dict get $page asked] /_lyn/rpc]] 1 "the page asks again once: [dict get $page asked]"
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
