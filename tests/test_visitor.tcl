# tests/test_visitor.tcl — Who counts as the developer at this computer. A tunnel (ngrok, cloudflared) or a proxy connects from
# 127.0.0.1 for visitors anywhere: they must not get Studio, hot reloading, the admin console without a login or its quick sign-in.

namespace eval ::lyntest {
    # What reaches the app for visitors of a tunnel or proxy, by its own name or with the Host rewritten to localhost
    variable tunnels {
        "its own name" {Host abc.example-tunnel.dev X-Forwarded-For 203.0.113.9 Origin https://abc.example-tunnel.dev}
        "Host rewritten" {Host localhost:8080 X-Forwarded-For 203.0.113.9}
        "a visitor who says 127.0.0.1" {Host localhost X-Forwarded-For "127.0.0.1, 203.0.113.9"}
        "IPv6" {Host localhost X-Forwarded-For 2001:db8::7}
        "X-Real-IP" {Host localhost X-Real-IP 203.0.113.9}
        "CF-Connecting-IP" {Host 127.0.0.1:8080 CF-Connecting-IP 203.0.113.9}
        "True-Client-IP" {Host localhost True-Client-IP 203.0.113.9}
        "X-Client-IP" {Host localhost X-Client-IP 203.0.113.9}
        "X-Cluster-Client-IP" {Host localhost X-Cluster-Client-IP 203.0.113.9}
        "Fly-Client-IP" {Host localhost Fly-Client-IP 203.0.113.9}
        "X-Original-Forwarded-For" {Host localhost X-Forwarded-For 127.0.0.1 X-Original-Forwarded-For 203.0.113.9}
        "a tunnel in front of a local proxy" {Host localhost X-Forwarded-For "203.0.113.9:4000, 127.0.0.1"}
        "Forwarded" {Host localhost Forwarded "for=127.0.0.1, for=\"\[2001:db8::7\]:4711\";proto=https"}
        "Forwarded, for= not in front" {Host localhost Forwarded "proto=https; For = 203.0.113.9"}
        "Forwarded after a quote the visitor left open" {Host localhost Forwarded "for=\"127.0.0.1:, for=\"203.0.113.9:4711\";host=\"localhost:8080\""}
        "the same with a bracket" {Host localhost Forwarded "for=\"\[::1\], for=\"\[2001:db8::7\]:4711\""}
        "the same without quotes of its own" {Host localhost Forwarded "for=\"127.0.0.1:, for=203.0.113.9"}
        "a quote left open in another part" {Host localhost Forwarded "for=127.0.0.1;by=\", for=203.0.113.9"}
        "Forwarded, text after the address" {Host localhost Forwarded "for=127.0.0.1 203.0.113.9"}
        "Forwarded, text after the quotes" {Host localhost Forwarded "for=\"127.0.0.1\"x"}
        "Forwarded, a second for= without a comma" {Host localhost Forwarded "for=127.0.0.1 for=203.0.113.9"}
        "more than an address" {Host localhost X-Forwarded-For "127.0.0.1:80 203.0.113.9"}
        "a port that isn't one" {Host localhost X-Forwarded-For 127.0.0.1:x}
        "half a bracket" {Host localhost X-Forwarded-For "\[127.0.0.1"}
        "a name that begins like an address" {Host localhost X-Forwarded-For 127.evil.example}
        "a short way to write 127.0.0.1" {Host localhost X-Forwarded-For 127.1}
        "an address it hides" {Host localhost X-Forwarded-For unknown}
        "only the name" {Host localhost X-Forwarded-Host abc.example-tunnel.dev}
        "a name behind a local address" {Host localhost X-Forwarded-For 127.0.0.1 X-Forwarded-Host "localhost, abc.example-tunnel.dev"}
        "two headers of one name, the visitor's last" {Host localhost X-Forwarded-For 203.0.113.9 X-Forwarded-For 127.0.0.1}
        "two headers of one name, the visitor's first" {Host localhost X-Forwarded-For 127.0.0.1 X-Forwarded-For 203.0.113.9}
        "two headers of one name, the last empty" {Host localhost X-Forwarded-For 203.0.113.9 X-Forwarded-For ""}
        "the name with other characters" {Host localhost X-Forwarded-For 127.0.0.1 X_Forwarded.For 203.0.113.9}
        "glued to a line before it" {Host localhost X-AX-Forwarded-For 203.0.113.9}
        "a proxy that doesn't say for whom, Via" {Host localhost Via "1.1 edge"}
        "the same, X-Forwarded-Proto" {Host localhost X-Forwarded-Proto https}
        "the same, X-Forwarded-Host" {Host localhost X-Forwarded-Host localhost}
        "the same, Forwarded" {Host localhost Forwarded "proto=https;host=localhost"}
        "the same, an empty address" {Host localhost X-Forwarded-Proto https X-Forwarded-For ", "}
    }
    variable at_home {
        "localhost" {Host localhost:8080 Origin http://localhost:8080 Sec-Fetch-Site same-origin}
        "127.0.0.1" {Host 127.0.0.1:8080}
        "\[::1\]" {Host "\[::1\]:8080"}
        "app.localhost" {Host app.localhost}
        "no Host" {}
        "behind a proxy of the developer's" {Host localhost:8080 X-Forwarded-For 127.0.0.1 X-Forwarded-Host localhost:8080 X-Forwarded-Proto http}
        "with Forwarded and X-Real-IP" {Host localhost Forwarded "for=\"\[::1\]:4711\";proto=http" X-Real-IP ::1}
        "through two local proxies" {Host localhost X-Forwarded-For "::1, 127.0.0.1:9000" Via "1.1 local"}
        "a list with an end missing" {Host localhost X-Forwarded-For "127.0.0.1, "}
        "an empty header" {Host localhost X-Forwarded-For ""}
    }

    # A browser of its own: `jar` keeps the cookie of its session
    variable jar ""
    # The answer to a request with exactly these headers, those of the tools' pages and the cookie
    proc _visit {app method uri headers {body ""} {peer 127.0.0.1}} {
        variable jar
        set all {X-Lyn-Admin 1 X-Lyn-Studio 1 Content-Type application/json}
        if {$jar ne ""} { lappend all Cookie $jar }
        set res [::lyn::app::handle $app [::lyn::http::request_new $method $uri [concat $all $headers] $body $peer]]
        foreach c [::lyn::http::all_headers $res Set-Cookie] { set jar [lindex [split $c ";"] 0] }
        return $res
    }
    proc _status {app method uri headers {body ""} {peer 127.0.0.1}} { return [dict get [_visit $app $method $uri $headers $body $peer] status] }
    proc _quick {app headers {peer 127.0.0.1}} { variable jar ""; return [_status $app POST /_lyn/admin/api/dev-login $headers {{"id":"1"}} $peer] }
    proc _listed {app headers {peer 127.0.0.1}} { variable jar ""; return [string match *ann@x.io* [dict get [_visit $app GET /_lyn/admin $headers "" $peer] body]] }
    proc _schema {app headers {peer 127.0.0.1}} { return [_status $app GET /_lyn/admin/api/schema $headers "" $peer] }
    proc _home_page {app headers {peer 127.0.0.1}} { return [string match *Ann* [plain_text [dict get [_visit $app GET / $headers "" $peer] body]]] }
    proc _yes {args} { return 1 }

    variable accounts_boot {
::lyn::auth::configure -accountsLoader {apply {{limit} { list {id 1 name Ann email ann@x.io role admin} }}} \
    -userLoader {apply {{id} { expr {$id in {1 ann@x.io} ? {id 1 name Ann email ann@x.io role admin} : ""} }}}
namespace eval visitors { proc boot {app dir} { ::lyn::app::enable_admin $app {requireLogin 1} } }
}
    # An app with accounts, Studio, hot reloading and a console that asks for a sign-in
    proc _visitor_project {} {
        variable accounts_boot
        return [list [list bootstrap.tcl $accounts_boot ui/pages/index.lynt {
proc Home {} {
    set who [::lyn::auth::user]
    set name [expr {$who eq "" ? "nobody" : [dict get $who name]}]
    return (<p>hello {$name}</p>)
}
}] {{"bootstrap": "bootstrap.tcl", "boot": "::visitors::boot"}}]
    }
    proc _visitor_app {} {
        clean_slate
        lassign [make_app {*}[_visitor_project]] app t dir
        ::lyn::app::hot $app
        ::lyn::app::enable_studio $app
        return [list $app $dir]
    }

    test_case "Visitors: addresses and names of this computer" {
        foreach a [list 127.0.0.1 127.8.9.10 ::1 0:0:0:0:0:0:0:1 0000:0000:0000:0000:0000:0000:0000:0001 ::ffff:127.0.0.1 ::FFFF:7f00:1 " 127.0.0.1\t" localhost] {
            assert_true {[::lyn::visitor::is_loopback $a]} "$a is this computer"
        }
        foreach a [list "" 128.0.0.1 10.0.0.1 0.0.0.0 :: ::2 ::ffff:10.0.0.1 ::127.0.0.1 1::1 2001:db8::1 127.0.0.1.evil.test 127.evil.example 127.1 127.0.0.256 \
            0177.0.0.1 127.0.0.01 ::ffff:127.0.0.01 0x7f.0.0.1 2130706433 127.0.0.0/8 ::1%lo0 unknown "127.0.0.1\x00" "\x00" "127.0.0.1\n" "\[::1\]"] {
            assert_true {![::lyn::visitor::is_loopback $a]} "'$a' isn't"
        }
        foreach h [list localhost LOCALHOST:8080 a.localhost 127.0.0.1:80 "\[::1\]" "\[::1\]:80" ::1] { assert_true {[::lyn::visitor::is_local_host $h]} "$h names this computer" }
        foreach h [list "" :80 .localhost "\[\]" "\[::1" evil.test localhost.evil.test 127.evil.example evillocalhost localhost@evil.test evil.test/.localhost 192.168.1.5 0.0.0.0 \
            "\[2001:db8::1\]" "localhost\x00" "local\x00host" localhost:x] {
            assert_true {![::lyn::visitor::is_local_host $h]} "$h doesn't"
        }
    }

    test_case "Visitors: every header of a tunnel, by any name, and never the other way around" {
        variable tunnels; variable at_home
        foreach {case headers} $tunnels {
            assert_true {[::lyn::visitor::elsewhere [::lyn::http::request_new GET / $headers "" 127.0.0.1]] ne ""} $case
        }
        foreach {case headers} $at_home {
            assert_eq [::lyn::visitor::elsewhere [::lyn::http::request_new GET / $headers "" ::1]] "" $case
            # Headers never make someone who connects from elsewhere local, and without an address nobody knows who it is
            foreach peer {192.168.1.20 "" unknown} { assert_true {[::lyn::visitor::elsewhere [::lyn::http::request_new GET / $headers "" $peer]] ne ""} "$case, from '$peer'" }
        }
        assert_contains [::lyn::visitor::elsewhere [::lyn::http::request_new GET /]] "address unknown"
        assert_eq [::lyn::visitor::elsewhere [::lyn::http::request_new GET / {Host myapp.test X-Forwarded-Host MyApp.test:443 X-Forwarded-For 127.0.0.1} "" 127.0.0.1]] "" "the app's own name"
        # A refusal says which header, and not all of a long one
        set why [::lyn::visitor::elsewhere [::lyn::http::request_new GET / [list Host localhost CF-Connecting-IP [string repeat 9 5000]] "" 127.0.0.1]]
        assert_contains $why "(CF-Connecting-IP: 999"
        assert_true {[string length $why] < 320}
    }

    test_case "Studio, hot reloading and the console without a login stay at this computer" {
        variable tunnels; variable at_home; variable jar ""
        lassign [_visitor_app] app dir
        ::lyn::app::enable_admin $app
        set paths {/_lyn/studio /_lyn/studio/api/overview /_lyn/hmr /_lyn/admin /_lyn/admin/api/schema /_lyn/admin/api/rbac}
        foreach {case headers} $at_home {
            foreach p $paths { assert_eq [_status $app GET $p $headers] 200 "$p, $case" }
            foreach p $paths { assert_eq [_status $app GET $p $headers "" 192.168.1.20] 403 "$p, $case, from the network" }
        }
        # (what a refusal of an unknown name suggests doesn't help a tunnel)
        foreach hosts {"" abc.example-tunnel.dev,myapp.test} {
            ::lyn::env::set_var LYN_STUDIO_HOSTS $hosts
            foreach {case headers} $tunnels { foreach p $paths { assert_eq [_status $app GET $p $headers] 403 "$p, $case ($hosts)" } }
        }
        foreach p {/_lyn/studio/api/overview /_lyn/admin/api/schema /_lyn/admin} {
            assert_contains [dict get [_visit $app GET $p {Host localhost Fly-Client-IP 203.0.113.9}] body] "(Fly-Client-IP: 203.0.113.9)" "$p says why"
        }
        assert_contains [dict get [_visit $app GET /_lyn/admin {Host localhost X-Real-IP <script>}] body] "(X-Real-IP: &lt;script&gt;)"
        # A name of the developer's own, from /etc/hosts or behind a local proxy; an address; but no name that looks like one
        foreach headers {{Host myapp.test} {Host myapp.test X-Forwarded-For 127.0.0.1 X-Forwarded-Host myapp.test} {Host 192.168.1.5:8080}} {
            foreach p $paths { assert_eq [_status $app GET $p $headers] 200 "$p $headers" }
        }
        foreach host {127.evil.example 127.1 evil.test} { foreach p $paths { assert_eq [_status $app GET $p [list Host $host]] 403 "$p $host" } }
        # A guard of the app's own decides alone
        ::lyn::app::enable_studio $app {guard ::lyntest::_yes}
        ::lyn::app::enable_admin $app {guard ::lyntest::_yes}
        foreach p $paths { assert_eq [_status $app GET $p {Host x.test X-Forwarded-For 203.0.113.9}] 200 "$p with a guard" }
        # Hot reloading alone, without Studio
        ::lyn::app::set_field $app studio ""
        assert_eq [_status $app GET /_lyn/hmr {Host localhost}] 200
        foreach {case headers} $tunnels { assert_eq [_status $app GET /_lyn/hmr $headers] 403 $case }
        file delete -force $dir
    }

    test_case "Quick sign-in: listed and given only at this computer, at a name of this computer" {
        variable tunnels; variable at_home; variable jar
        lassign [_visitor_app] app dir
        foreach {case headers} $at_home {
            assert_true {[_listed $app $headers]} "listed: $case"
            assert_eq [_quick $app $headers] 200 $case
            assert_eq [_schema $app $headers] 200 "$case, signed in"
            assert_true {![_listed $app $headers 192.168.1.20]} "$case, from the network"
            assert_eq [_quick $app $headers 192.168.1.20] 403 "$case, from the network"
        }
        foreach hosts {"" "abc.example-tunnel.dev, evil.test, 192.168.1.5"} {
            ::lyn::env::set_var LYN_STUDIO_HOSTS $hosts
            foreach {case headers} [concat $tunnels {"DNS rebinding" {Host evil.test} "an address of the network" {Host 192.168.1.5} "looks like one" {Host 127.evil.example}}] {
                assert_true {![_listed $app $headers]} "not listed: $case ($hosts)"
                assert_eq [_quick $app $headers] 403 "$case ($hosts)"
                assert_eq $jar "" "no session: $case"
            }
        }
        assert_contains [dict get [_visit $app POST /_lyn/admin/api/dev-login {Host evil.test} {{"id":"1"}}] body] "only at localhost"
        assert_eq [_status $app POST /_lyn/admin/api/dev-login {Host localhost} {{"id":"2"}}] 404
        file delete -force $dir
    }

    test_case "Quick sign-in: off, and its sessions over, as soon as anything else says who may come in" {
        variable jar
        lassign [_visitor_app] app dir
        set home {Host localhost}
        foreach {what do undo} {
            "a password" {::lyn::env::set_var LYN_ADMIN_PASSWORD "a long password"} {::lyn::env::unset_var LYN_ADMIN_PASSWORD}
            "one that is too short to sign in with" {::lyn::env::set_var LYN_ADMIN_PASSWORD short} {::lyn::env::unset_var LYN_ADMIN_PASSWORD}
            "an ability" {::lyn::app::enable_admin $app {requireLogin 1 ability admin}} {::lyn::app::enable_admin $app {requireLogin 1}}
            "a guard" {::lyn::app::enable_admin $app {guard ::lyntest::_yes}} {::lyn::app::enable_admin $app {requireLogin 1}}
            "production" {::lyn::env::set_var APP_ENV production} {::lyn::env::set_var APP_ENV development}
            "no console" {::lyn::app::set_field $app admin ""} {::lyn::app::enable_admin $app {requireLogin 1}}
        } {
            assert_eq [_quick $app $home] 200 $what
            set mine $jar
            assert_true {[_home_page $app $home]} "$what: signed in to the app too"
            eval $do
            assert_true {![_home_page $app $home]} "$what ends its session"
            if {$what ni {"no console" "a guard"}} { assert_eq [_schema $app $home] 401 $what }
            if {$what ne "no console"} {
                assert_true {![_listed $app $home]} $what
                assert_eq [_quick $app $home] 403 $what
            }
            eval $undo
            set jar $mine
            assert_eq [_schema $app $home] 401 "$what, for good"
        }
        # A password doesn't open the console to other names
        ::lyn::app::enable_admin $app
        ::lyn::env::set_var LYN_ADMIN_PASSWORD "a long password"
        assert_eq [_schema $app {Host evil.test}] 403
        file delete -force $dir
    }

    test_case "Quick sign-in: its session stays at this computer; a sign-in with a password doesn't" {
        variable tunnels; variable jar
        lassign [_visitor_app] app dir
        set home {Host localhost}
        assert_eq [_quick $app $home] 200
        set mine $jar
        ::lyn::env::set_var LYN_STUDIO_HOSTS myapp.test
        foreach {case headers} [concat $tunnels {"a name that is only allowed" {Host myapp.test}}] {
            assert_true {[_schema $app $headers] in {401 403}} $case
            assert_true {![_home_page $app $headers]} "$case, the app's own pages"
            set jar $mine
        }
        assert_eq [_schema $app $home 192.168.1.20] 401 "from the network"
        assert_eq [_schema $app $home] 200 "the developer's own goes on"
        # Studio's "Sign in as" from there, and back
        assert_eq [_status $app POST /_lyn/studio/api/impersonation/start $home {{"id":"1"}}] 200
        assert_eq [_schema $app {Host localhost X-Forwarded-For 203.0.113.9}] 401 "still a session without a password"
        set jar $mine
        # The same browser signs in with a password: an ordinary session from then on
        ::lyn::rpc::register sign_in [dict create handler {apply {{args req} { ::lyn::auth::login {id 1 name Ann role admin} $req; return ok }}}]
        assert_eq [_status $app POST /_lyn/rpc {Host localhost X-Lyn-Rpc 1} {{"fn":"sign_in","args":[]}}] 200
        assert_eq [_schema $app {Host abc.example-tunnel.dev X-Forwarded-For 203.0.113.9}] 200
        ::lyn::env::set_var LYN_ADMIN_PASSWORD "a long password"
        assert_eq [_schema $app $home] 200
        file delete -force $dir
    }

    test_case "Trusted proxies say nothing about who the developer is" {
        variable jar ""
        foreach cfg {{requireLogin 1} {}} {
            lassign [_visitor_app] app dir
            ::lyn::app::enable_admin $app $cfg
            ::lyn::app::use $app [list ::lyn::middleware::trusted_proxies_mw {192.168.0.0/16 127.0.0.1}]
            ::lyn::rpc::register who [dict create handler {apply {{args req} { return [dict get $req remoteAddr] }}}]
            set headers {Host localhost X-Forwarded-For 127.0.0.1}
            assert_contains [dict get [_visit $app POST /_lyn/rpc [concat {X-Lyn-Rpc 1} $headers] {{"fn":"who","args":[]}} 192.168.1.20] body] 127.0.0.1 "the app believes it"
            foreach p {/_lyn/studio/api/overview /_lyn/hmr} { assert_eq [_status $app GET $p $headers "" 192.168.1.20] 403 "$p doesn't" }
            assert_eq [_schema $app $headers 192.168.1.20] [expr {$cfg eq "" ? 403 : 401}] "nor does the console"
            assert_eq [_quick $app $headers 192.168.1.20] 403
            assert_true {![_listed $app $headers 192.168.1.20]}
            # Behind a trusted proxy at this computer it is still the visitor's address that counts
            assert_eq [_quick $app {Host localhost X-Forwarded-For 203.0.113.9}] 403
            file delete -force $dir
        }
    }

    test_case "A Host, Origin or address that isn't text is refused, never an error" {
        variable jar ""
        lassign [_visitor_app] app dir
        foreach value [list "\xff\xfe" "localhost\xff" "local\x00host" "\xe2\x98" "\xe2\x80\xaelocalhost" <script> "a b" [string repeat a 9000]] {
            foreach headers [list [list Host $value] [list Host localhost Origin http://$value] [list Host localhost Sec-Fetch-Site $value] \
                [list Host localhost X-Forwarded-For $value] [list Host localhost X-Forwarded-Host $value]] {
                foreach {method uri} {POST /_lyn/admin/api/dev-login GET /_lyn/studio/api/overview GET /_lyn/hmr} {
                    set res [_visit $app $method $uri $headers {{"id":"1"}}]
                    set label "$uri, [lindex $headers end-1] [::lyn::html::url_encode [string range $value 0 40]]"
                    assert_eq [dict get $res status] 403 $label
                    assert_true {[dict exists [::lyn::json::parse_plain [dict get $res body]] error]} $label
                }
            }
        }
        file delete -force $dir
    }

    # What a server at this address answers to exactly these lines: its status
    proc _raw {address port lines {body ""}} {
        set s [socket $address $port]
        fconfigure $s -translation binary
        puts -nonewline $s "[join $lines \r\n]\r\n\r\n$body"
        flush $s
        set got [read $s]
        close $s
        return [lindex $got 1]
    }
    # An address of this computer in its network, or ""
    proc _lan_address {} {
        return [exec node -e {for (const l of Object.values(require('os').networkInterfaces())) for (const a of l) if (!a.internal && a.family === 'IPv4') { console.log(a.address); process.exit(0) }}]
    }

    test_case "The same with real connections to lynt serve, from this computer and from the network" {
        variable tunnels; variable at_home
        clean_slate
        set dir [make_project {*}[_visitor_project]]
        set lan [_lan_address]
        with_server $dir {
            set port [lindex [split $url :] end]
            set tools {GET /_lyn/studio/api/overview "" GET /_lyn/hmr "" POST /_lyn/admin/api/dev-login {{"id":"1"}}}
            set from 127.0.0.1
            if {$lan ne ""} { lappend from $lan }
            foreach address $from {
                foreach {expected cases} [list [expr {$address eq "127.0.0.1" ? 200 : 403}] $at_home 403 $tunnels] {
                    foreach {case headers} $cases {
                        foreach {method uri body} $tools {
                            set lines [list "$method $uri HTTP/1.1" "X-Lyn-Admin: 1" "Content-Type: application/json" "Content-Length: [string length $body]"]
                            foreach {k v} $headers { lappend lines "$k: $v" }
                            assert_eq [_raw $address $port $lines $body] $expected "$uri, $case, from $address"
                        }
                    }
                }
            }
            # An address on a line of its own belongs to the header before it
            foreach rest {" 203.0.113.9" "\t2001:db8::7" " Via: x"} {
                assert_eq [_raw 127.0.0.1 $port [list "GET /_lyn/studio/api/overview HTTP/1.1" "Host: localhost" "X-Forwarded-For: 127.0.0.1," $rest]] 400 $rest
            }
            assert_eq [_raw 127.0.0.1 $port [list "GET /_lyn/studio/api/overview HTTP/1.1" "Host: localhost" " X-Forwarded-For : 203.0.113.9"]] 400
            assert_eq [_raw 127.0.0.1 $port [list "GET /_lyn/studio/api/overview HTTP/1.1" "Host: localhost" "X-Forwarded-For : 203.0.113.9"]] 403
            assert_eq [_raw 127.0.0.1 $port [list "GET / HTTP/1.1" "Host: abc.example-tunnel.dev" "X-Forwarded-For: 203.0.113.9"]] 200 "the app itself answers everybody"
        } "" --host=0.0.0.0
        file delete -force $dir
    }

    test_case "A redirect to an address with letters beyond ASCII stays on this site and in one line" {
        clean_slate
        set dir [make_project [list ui/pages/index.lynt {
proc Home {} { return (<p>home</p>) }
# @Route("GET", "/go")
proc Go {{next /}} { ::lyn::http::response_redirect $next }
# @Route("GET", "/note")
proc Note {} { return [::lyn::http::response 200 [list [list X-Note "caf\u00e9 \u010a \u012f"]] ok] }
}]]
        with_server $dir {
            set port [lindex [split $url :] end]
            set ask {{port uri} {
                set sock [socket 127.0.0.1 $port]
                fconfigure $sock -translation binary
                puts -nonewline $sock "GET $uri HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n"
                flush $sock
                set answer [read $sock]; close $sock
                return $answer
            }}
            foreach {next want} {/%C4%AF/other.example /%C4%AF/other.example /%C4%8D%C4%8AX-More:1 /%C4%8D%C4%8AX-More:1 /caf%C3%A9?a=%C3%BC /caf%C3%A9?a=%C3%BC /plain?a=1 /plain?a=1} {
                set answer [apply $ask $port /go?next=$next]
                assert_contains $answer "HTTP/1.1 302" $next
                assert_contains $answer "\r\nLocation: $want\r\n" $next
                assert_not_contains $answer "\nX-More" $next
            }
            foreach next {//other.example /%0d%0aX-More:1 /%5Cother.example} {
                assert_not_contains [apply $ask $port /go?next=$next] "\r\nLocation:" $next
            }
            assert_contains [apply $ask $port /note] "\r\nX-Note: caf\u00c3\u00a9 \u00c4\u008a \u00c4\u00af\r\n"
        }
        file delete -force $dir
    }
}
