# tests/test_visitor.tcl — Who counts as the developer at this computer. A tunnel (ngrok, cloudflared) or a proxy connects from
# 127.0.0.1 for visitors anywhere: they must not get Studio, hot reloading, the Admin Console without a password or its quick sign-in.

source [file join $_tests_dir contract.tcl]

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
        "Forwarded, a name with a space" {Host localhost Forwarded "for=127.0.0.1;x for=203.0.113.9"}
        "Forwarded, something without a value" {Host localhost Forwarded "for=127.0.0.1;garbage"}
        "Forwarded, a quote at its end" {Host localhost Forwarded "for=127.0.0.1;proto=http\""}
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
        "a name in Forwarded" {Host localhost Forwarded "for=127.0.0.1;host=abc.example-tunnel.dev"}
        "a name in Forwarded, in quotes" {Host localhost Forwarded "Host = \"abc.example-tunnel.dev:443\"; for=\"\[::1\]\""}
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
        "with Forwarded and X-Real-IP" {Host localhost Forwarded "for=\"\[::1\]:4711\";proto=http;host=\"localhost:8080\"" X-Real-IP ::1}
        "through two local proxies" {Host localhost X-Forwarded-For "::1, 127.0.0.1:9000" Via "1.1 local"}
        "a list with an end missing" {Host localhost X-Forwarded-For "127.0.0.1, "}
        "an empty header" {Host localhost X-Forwarded-For ""}
    }

    # A browser of its own: `jar` keeps the cookie of its session
    variable jar ""
    # The answer to a request with exactly these headers: the headers of the console's page, the cookie and `headers`
    proc _visit {app method uri headers {body ""} {peer 127.0.0.1}} {
        variable jar
        set all {X-Lyn-Admin 1 X-Lyn-Studio 1 Content-Type application/json}
        if {$jar ne ""} { lappend all Cookie $jar }
        set res [::lyn::app::handle $app [::lyn::http::request_new $method $uri [concat $all $headers] $body $peer]]
        foreach c [::lyn::http::all_headers $res Set-Cookie] { set jar [lindex [split $c ";"] 0] }
        return $res
    }
    proc _quick {app headers {peer 127.0.0.1}} { variable jar ""; return [dict get [_visit $app POST /_lyn/admin/api/dev-login $headers {{"id":"1"}} $peer] status] }
    proc _listed {app headers {peer 127.0.0.1}} { return [string match *ann@x.io* [dict get [_visit $app GET /_lyn/admin/login $headers "" $peer] body]] }
    proc _schema {app headers {peer 127.0.0.1}} { return [dict get [_visit $app GET /_lyn/admin/api/schema $headers "" $peer] status] }

    proc _me {app headers {peer 127.0.0.1}} { return [string match *Ann* [plain_text [dict get [_visit $app GET /me $headers "" $peer] body]]] }

    proc _password_pw {name password req} { return [expr {$password eq "pw"}] }
    proc _put_session {saved req next} { ::lyn::session::put _lyn_admin $saved; return [uplevel #0 [list {*}$next $req]] }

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
        assert_eq [::lyn::visitor::elsewhere [::lyn::http::request_new GET / {Host myapp.test Forwarded "for=127.0.0.1;host=myapp.test"} "" 127.0.0.1]] ""
        assert_true {[::lyn::visitor::elsewhere [::lyn::http::request_new GET / {Host myapp.test X-Forwarded-For 127.0.0.1 X-Forwarded-Host "myapp.test, other.test"} "" 127.0.0.1]] ne ""}
        assert_contains [::lyn::visitor::elsewhere [::lyn::http::request_new GET / {" cX-Forwarded-For" 127.0.0.1} "" 127.0.0.1]] "(cX-Forwarded-For: 127.0.0.1)" "no header has a space in its name"
        # A refusal says which header, and not all of a long one
        set why [::lyn::visitor::elsewhere [::lyn::http::request_new GET / [list Host localhost CF-Connecting-IP [string repeat 9 5000]] "" 127.0.0.1]]
        assert_contains $why "(CF-Connecting-IP: 999"
        assert_true {[string length $why] < 320}
        assert_contains [::lyn::visitor::elsewhere [::lyn::http::request_new GET / {Host localhost} "" 192.168.1.20]] "comes from another computer (192.168.1.20)"
    }

    test_case "Quick sign-in: listed and given only at this computer, at a name of this computer" {
        variable tunnels; variable at_home; variable jar
        lassign [_studio_app] app t dir
        foreach {case headers} $at_home {
            assert_true {[_listed $app $headers]} "listed: $case"
            assert_eq [_quick $app $headers] 200 $case
            assert_eq [_schema $app $headers] 200 "$case, signed in"
        }
        foreach hosts [list "" "abc.example-tunnel.dev, evil.test"] {
            # what the refusal of an unknown name suggests doesn't help a tunnel
            ::lyn::env::set_var LYN_ADMIN_HOSTS $hosts
            foreach {case headers} [concat $tunnels {"DNS rebinding" {Host evil.test} "an address of the network" {Host 192.168.1.5}}] {
                assert_true {![_listed $app $headers]} "not listed: $case ($hosts)"
                assert_eq [_quick $app $headers] 403 "$case ($hosts)"
                assert_true {$jar eq "" || [_schema $app {Host localhost}] == 401} "no session: $case"
            }
        }
        foreach {case headers} $at_home { assert_eq [_quick $app $headers 192.168.1.20] 403 "$case, from the network" }
        # The developer at a name of their own is told where it works; nobody else is
        ::lyn::env::set_var LYN_ADMIN_HOSTS myapp.test,abc.example-tunnel.dev
        set hint {"openAtLocalhost":true}
        assert_contains [dict get [_visit $app GET /_lyn/admin/login {Host myapp.test}] body] $hint
        foreach headers {{Host localhost} {Host myapp.test X-Forwarded-For 203.0.113.9}} { assert_not_contains [dict get [_visit $app GET /_lyn/admin/login $headers] body] $hint }
        # Wrong ids, and accounts that aren't an administrator's
        foreach {body status} {{{}} 422 {{"id":null}} 422 {{"id":""}} 422 {{"id":["1"]}} 422 {{"id":true}} 422 {{"id":2}} 403 {{"id":"99"}} 403 {{"id":"1 OR 1=1"}} 403 {{"id":1}} 200 {[1]} 400 {"id"} 400 {} 422} {
            set jar ""
            assert_eq [dict get [_visit $app POST /_lyn/admin/api/dev-login {Host localhost} $body] status] $status $body
        }
        assert_eq [dict get [_visit $app GET /_lyn/admin/api/dev-login {Host localhost}] status] 405
        _studio_end $dir
    }

    test_case "Quick sign-in: an administrator behind any number of customers" {
        foreach {app t dir} [_studio_app] {}
        set reset [list ::lyn::auth::configure -accountsLoader ""]
        ::lyn::app::enable_admin $app
        ::lyn::db::execute {DROP TABLE IF EXISTS users}
        ::lyn::db::execute {CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT, email TEXT, password_hash TEXT, role TEXT)}
        ::lyn::db::execute {INSERT INTO users (name, email, role) WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 1200)
            SELECT 'C' || i, 'c' || i || '@x.io', CASE i % 3 WHEN 0 THEN NULL ELSE 'customer' END FROM n}
        ::lyn::db::execute {INSERT INTO users VALUES (1201, 'Boss', 'boss@x.io', 'hush-hash', ' Admin ')}
        set page [dict get [_visit $app GET /_lyn/admin/login {Host localhost}] body]
        assert_contains $page boss@x.io
        foreach not {c1@x.io c1200@x.io hush-hash} { assert_not_contains $page $not }
        foreach {id status} {1201 200 1200 403} {
            variable jar ""
            assert_eq [dict get [_visit $app POST /_lyn/admin/api/dev-login {Host localhost} [format {{"id":%d}} $id]] status] $status $id
        }
        assert_eq [llength [::lyn::auth::accounts_with_role {customer} 7]] 7
        assert_eq [::lyn::auth::accounts_with_role {owner}] ""
        # The app's own list of accounts, too; a table without roles has nobody
        ::lyn::auth::configure -accountsLoader {apply {{limit} { set out [lrepeat 300 {id 5 role customer}]; lappend out {id 9 role Owner password_hash hush} {id 10}; return $out }}}
        assert_eq [::lyn::auth::accounts_with_role {owner admin}] {{id 9 role Owner}}
        {*}$reset
        ::lyn::db::execute {ALTER TABLE users DROP COLUMN role}
        assert_eq [::lyn::auth::accounts_with_role {admin}] ""
        _studio_end $dir
    }

    test_case "Quick sign-in: off as soon as anything else says who may come in" {
        variable tunnels; variable at_home; variable jar
        lassign [_studio_app] app t dir
        set hash [::lyn::auth::hash supersecret]
        foreach {name value} [list LYN_ADMIN_PASSWORD supersecret LYN_ADMIN_PASSWORD_HASH $hash] {
            ::lyn::env::set_var $name $value
            foreach {case headers} [concat $at_home $tunnels] {
                assert_true {![_listed $app $headers]} "$name: $case"
                assert_eq [_quick $app $headers] 403 "$name: $case"
            }
            # The password works through a tunnel, once the tunnel's name is allowed: it doesn't switch the Host check off here
            set tunnel [lindex $tunnels 1]
            set login {{"email":"admin","password":"supersecret"}}
            set jar ""
            set no [_visit $app POST /_lyn/admin/api/login $tunnel $login]
            assert_eq [dict get $no status] 403
            assert_contains [dict get $no body] "does not answer to Host 'abc.example-tunnel.dev'"
            assert_eq [_schema $app {Host 192.168.1.5:8080}] 401 "an address is no name of another site"
            ::lyn::env::set_var LYN_ADMIN_HOSTS abc.example-tunnel.dev
            assert_eq [dict get [_visit $app POST /_lyn/admin/api/login $tunnel $login] status] 200 $name
            assert_eq [_schema $app $tunnel] 200
            ::lyn::env::unset_var $name; ::lyn::env::unset_var LYN_ADMIN_HOSTS
            assert_eq [_schema $app {Host localhost}] 401 "the password is gone, and so is its session"
        }
        # Asking for a sign-in doesn't either
        ::lyn::app::enable_admin $app {requireLogin 1}
        foreach {method uri} {GET /_lyn/admin GET /_lyn/admin/login GET /_lyn/admin/api/schema POST /_lyn/admin/api/login} {
            assert_eq [dict get [_visit $app $method $uri {Host evil.test} [expr {$method eq "POST" ? $login : ""}]] status] 403 $uri
        }
        assert_eq [_schema $app {Host localhost}] 401
        foreach cfg {{guard ::lyntest::_yes} {ability office} {authenticate ::lyntest::_yes}} {
            ::lyn::app::enable_admin $app $cfg
            assert_true {![_listed $app {Host localhost}]} $cfg
            assert_eq [_quick $app {Host localhost}] 403 $cfg
        }
        ::lyn::app::enable_admin $app
        assert_eq [_quick $app {Host localhost}] 200 "with nothing of that"
        ::lyn::env::set_var APP_ENV production
        assert_eq [_schema $app {Host localhost}] 401 "its session doesn't last on a server"
        assert_true {![_listed $app {Host localhost}]}
        assert_eq [_quick $app {Host localhost}] 403 production
        _studio_end $dir
    }

    test_case "Quick sign-in: its session stays at this computer, and ends with a password, a role or an account" {
        variable tunnels; variable jar
        lassign [_studio_app] app t dir
        set home {Host localhost}
        assert_eq [_quick $app $home] 200
        set mine $jar
        assert_eq [_schema $app {Host localhost X-Forwarded-For 203.0.113.9}] 403 "its cookie used through a tunnel"
        assert_eq [_schema $app $home 192.168.1.20] 403 "or from the network"
        assert_eq [_schema $app $home] 200 "the developer's own stays"
        ::lyn::env::set_var LYN_ADMIN_HOSTS myapp.test
        assert_eq [_schema $app {Host myapp.test}] 401 "at a name that is only allowed"
        foreach {what do undo} {
            "a password was set" {::lyn::env::set_var LYN_ADMIN_PASSWORD supersecret} {::lyn::env::unset_var LYN_ADMIN_PASSWORD}
            "the account isn't an administrator any more" {::lyn::db::execute {UPDATE users SET role = 'member' WHERE id = 1}} {::lyn::db::execute {UPDATE users SET role = 'admin' WHERE id = 1}}
            "its password was changed" {::lyn::db::execute {UPDATE users SET password_hash = 'other' WHERE id = 1}} {}
            "the account is gone" {::lyn::db::execute {DELETE FROM users WHERE id = 1}} {}
        } {
            assert_eq [_quick $app $home] 200 $what
            assert_eq [_schema $app $home] 200 $what
            eval $do
            assert_eq [_schema $app $home] 401 $what
            eval $undo
            assert_eq [_schema $app $home] 401 "$what, for good"
        }
        # A session from before quick ones had a mark, or with one that somebody made up
        ::lyn::db::execute {INSERT INTO users (id, name, email, role) VALUES (1, 'Ann', 'ann@x.io', 'admin')}
        foreach saved [list [list quick {id 1 role admin}] [list quick {id 1 role admin} ""] [list quick {id 1 role admin} abc] [list table {id 1 role admin} quick]] {
            ::lyn::app::use $app [list ::lyntest::_put_session $saved]
            set jar ""
            _visit $app GET / $home
            assert_true {$jar ne ""}
            assert_eq [_schema $app $home] 401 $saved
            ::lyn::app::set_field $app middlewares {}
        }
        _studio_end $dir
    }

    test_case "Quick sign-in: its session is none elsewhere on the app's own pages either, and Studio's Sign in as doesn't change that" {
        variable tunnels; variable jar
        lassign [_studio_app {ui/pages/me.lynt {
namespace eval app::pages {
    # @Server
    proc mine {} { return ok }
    proc Me {} {
        set u [::lyn::auth::user]
        set name [expr {$u eq "" ? "nobody" : [dict get $u name]}]
        return (<p>{$name}</p>)
    }
}
}}] app t dir
        set home {Host localhost}
        assert_eq [_quick $app $home] 200
        set mine $jar
        assert_true {[_me $app $home]} "signed in to the app too"
        ::lyn::env::set_var LYN_ADMIN_HOSTS myapp.test
        foreach {case headers} [concat $tunnels {"a name that is only allowed" {Host myapp.test}}] {
            assert_true {![_me $app $headers]} $case
            set jar $mine
        }
        assert_true {![_me $app $home 192.168.1.20]} "from the network"
        assert_true {[_me $app $home]} "the developer's own goes on"
        assert_eq [dict get [_visit $app POST /_lyn/studio/api/impersonation/start $home {{"id":"2"}}] status] 200
        assert_contains [dict get [_visit $app GET /me $home] body] Bob
        assert_not_contains [dict get [_visit $app GET /me {Host localhost X-Forwarded-For 203.0.113.9}] body] Bob "still a session without a password"
        set jar $mine
        # It ends for the app too
        foreach {what do undo} {
            "a password" {::lyn::env::set_var LYN_ADMIN_PASSWORD supersecret} {::lyn::env::unset_var LYN_ADMIN_PASSWORD}
            "an ability" {::lyn::app::enable_admin $app {ability office}} {::lyn::app::enable_admin $app}
            "production" {::lyn::env::set_var APP_ENV production} {::lyn::env::unset_var APP_ENV}
            "no console" {::lyn::app::set_field $app admin ""} {::lyn::app::enable_admin $app}
            "another role" {::lyn::db::execute {UPDATE users SET role = 'member' WHERE id = 1}} {::lyn::db::execute {UPDATE users SET role = 'admin' WHERE id = 1}}
        } {
            assert_eq [_quick $app $home] 200 $what
            set mine $jar
            assert_true {[_me $app $home]} $what
            eval $do
            assert_true {![_me $app $home]} "$what ends it"
            eval $undo
            set jar $mine
            assert_true {![_me $app $home]} "$what, for good"
        }
        # The same browser signs in with a password: an ordinary session from then on
        ::lyn::rpc::register sign_in_now [dict create handler {apply {{args req} { ::lyn::auth::login {id 1 name Ann role admin} $req; return ok }}}]
        assert_eq [_quick $app $home] 200
        assert_eq [dict get [_visit $app POST /_lyn/rpc {Host localhost X-Lyn-Rpc 1} {{"fn":"sign_in_now","args":[]}}] status] 200
        assert_true {[_me $app {Host abc.example-tunnel.dev X-Forwarded-For 203.0.113.9}]}
        _studio_end $dir
    }

    test_case "An authenticator's session is not tied to this computer" {
        variable tunnels; variable jar
        lassign [_studio_app] app t dir
        ::lyn::app::enable_admin $app {authenticate ::lyntest::_password_pw}
        set jar ""
        assert_eq [dict get [_visit $app POST /_lyn/admin/api/login {Host localhost} {{"email":"ops","password":"wrong"}}] status] 401
        assert_eq [dict get [_visit $app POST /_lyn/admin/api/login {Host localhost} {{"email":"ops","password":"pw"}}] status] 200
        assert_eq [_schema $app {Host localhost}] 200
        assert_eq [_schema $app [lindex $tunnels 1]] 200
        _studio_end $dir
    }

    test_case "Studio, hot reloading and the console without a sign-in stay at this computer" {
        variable tunnels; variable at_home; variable jar ""
        lassign [_studio_app {database/migrations/001_users.sql - lyn.json {{"name": "Tea Shop", "bootstrap": "app/boot.tcl"}}} 0] app t dir
        ::lyn::app::hot $app
        set paths {/_lyn/studio /_lyn/studio/api/overview /_lyn/hmr /_lyn/admin /_lyn/admin/api/schema /_lyn/admin/api/rbac}
        foreach {case headers} $at_home {
            foreach p $paths { assert_eq [dict get [_visit $app GET $p $headers] status] 200 "$p, $case" }
            foreach p $paths { assert_eq [dict get [_visit $app GET $p $headers "" 192.168.1.20] status] 403 "$p, $case, from the network" }
        }
        foreach hosts {"" abc.example-tunnel.dev,myapp.test} {
            foreach k {LYN_ADMIN_HOSTS LYN_STUDIO_HOSTS} { ::lyn::env::set_var $k $hosts }
            foreach {case headers} $tunnels { foreach p $paths { assert_eq [dict get [_visit $app GET $p $headers] status] 403 "$p, $case ($hosts)" } }
        }
        foreach p {/_lyn/studio/api/overview /_lyn/admin/api/schema} { assert_contains [dict get [_visit $app GET $p [lindex $tunnels 1]] body] "(X-Forwarded-For: 203.0.113.9)" "$p says why" }
        # A name of the developer's own, from /etc/hosts or behind a local proxy
        foreach headers {{Host myapp.test} {Host myapp.test X-Forwarded-For 127.0.0.1 X-Forwarded-Host myapp.test}} {
            foreach p $paths { assert_eq [dict get [_visit $app GET $p $headers] status] 200 "$p $headers" }
        }
        # A guard of the app's own decides alone
        ::lyn::app::enable_studio $app {guard ::lyntest::_yes}
        ::lyn::app::enable_admin $app {guard ::lyntest::_yes}
        foreach p $paths { assert_eq [dict get [_visit $app GET $p [lindex $tunnels 1]] status] 200 "$p with a guard" }
        # Hot reloading alone, without Studio
        ::lyn::app::set_field $app studio ""
        assert_eq [dict get [_visit $app GET /_lyn/hmr {Host localhost}] status] 200
        foreach {case headers} $tunnels { assert_eq [dict get [_visit $app GET /_lyn/hmr $headers] status] 403 $case }
        foreach headers {{Host evil.test} {Host localhost Origin https://evil.test} {Host localhost Sec-Fetch-Site cross-site}} { assert_eq [dict get [_visit $app GET /_lyn/hmr $headers] status] 403 $headers }
        _studio_end $dir
    }

    test_case "Errors while you develop: the developer at this computer reads what went wrong, everybody else that something did" {
        variable tunnels; variable at_home
        clean_slate
        ::lyn::db::reset
        ::lyn::env::set_var SHOP_KEY KEY-12345678
        lassign [make_app {
            app/shop.lynt {
proc fails {} {
    ::lyn::db::query {SELECT 'redis://app:S3cr/et@1@cache' AS address}
    error "app/cache.tcl: no redis://app:S3cr/et@1@cache:6379 with KEY-12345678"
}
# @Server
proc say_it {} { fails }
# @Server
proc taken {} { ::lyn::throw_http 409 "Ann has app:S3cr/et@1@cache" }
# @Route("GET", "/api/say")
proc api_say {} { fails }
}
            ui/pages/broken.lynt "proc Broken {} { fails; return (<p>never</p>) }"
            ui/pages/index.lynt "proc Home {} { return (<button onClick={() => { say_it(); taken(); }}>Ask</button>) }"
        } {{"sources": ["app", "ui"]}}] app t dir
        ::lyn::db::connect sqlite::memory:
        ::lyn::app::hot $app
        # (a guard that lets somebody from elsewhere into Studio changes nothing here)
        ::lyn::app::enable_studio $app {guard ::lyntest::_yes}
        set who [list]
        foreach {case headers} $at_home { lappend who $case $headers 127.0.0.1 1 "$case, from the network" $headers 192.0.2.7 0 }
        foreach {case headers} $tunnels { lappend who $case $headers 127.0.0.1 0 }
        proc _asks {app uri headers peer {method GET} {body ""}} {
            set res [::lyn::app::handle $app [::lyn::http::request_new $method $uri $headers $body $peer]]
            return [list [dict get $res status] [dict get $res body]]
        }
        proc _calls {app name headers peer} {
            # (without Origin: behind a tunnel with HTTPS that is another site's, as long as the app doesn't trust the proxy)
            set all {Content-Type application/json X-Lyn-Rpc 1}
            foreach {k v} $headers { if {$k ne "Origin"} { lappend all $k $v } }
            foreach {status body} [_asks $app /_lyn/rpc $all $peer POST "{\"fn\":\"$name\",\"args\":\[\]}"] break
            return [list $status [dict get [::lyn::json::parse_plain $body] error]]
        }
        proc _logs {req msg info {status 500}} { lappend ::lyntest::logged $msg }
        rename ::lyn::app::_log_error ::lyntest::_kept_log
        interp alias {} ::lyn::app::_log_error {} ::lyntest::_logs
        set rc [catch {
            set m $::lyn::mask::text
            set why "app/cache.tcl: no redis://app:S3cr/et@1@cache:6379 with KEY-12345678"
            set shown "app/cache.tcl: no redis://$m@cache:6379 with $m"
            set plain "<!doctype html><html><head><meta charset=\"utf-8\"><title>Lyn error</title></head><body><h1>500 Internal Server Error</h1>\n<p>What went wrong is said where the server runs: in its terminal, and in a browser on that computer.</p></body></html>"
            foreach {case headers peer told} $who {
                set ::lyntest::logged [list]
                foreach uri {/broken /api/say} {
                    foreach {status body} [_asks $app $uri $headers $peer] break
                    if {$told} {
                        assert_eq $status 500 "$uri, $case"
                        assert_contains $body "<pre>$shown\n\n$dir/app/shop.lynt:4</pre>"
                        assert_contains $body "<code>SELECT &#39;redis://$m@cache&#39; AS address</code>"
                        foreach secret {S3cr KEY-12345678} { assert_not_contains $body $secret }
                    } else { assert_eq [list $status $body] [list 500 $plain] "$uri, $case" }
                }
                if {!$told} { assert_eq [_asks $app /api/say [concat $headers {Accept application/json}] $peer] {500 {{"error":"Internal Server Error"}}} $case }
                assert_eq [_calls $app say_it $headers $peer] [list 500 [if {$told} {format %s "$shown ($dir/app/shop.lynt:4)"} else {format %s "Internal server error"}]] $case
                # The terminal has it all, whoever asked
                assert_eq [lsort -unique $::lyntest::logged] [list $why "say_it: $why"] $case
                # What the app says to its visitors stays as it is
                assert_eq [_calls $app taken $headers $peer] {409 {Ann has app:S3cr/et@1@cache}} $case
            }
            # A file that can't be compiled
            put_file $dir ui/pages/broken.lynt "proc Broken {} { return (<p>never</b>) }"
            foreach {case headers peer told} $who {
                foreach {status body} [_asks $app /broken $headers $peer] break
                if {$told} { assert_contains $body "<pre>$dir/ui/pages/broken.lynt:1:" } else { assert_eq $body $plain $case }
                assert_contains [lindex $::lyntest::logged end] "ui/pages/broken.lynt:1:" $case
            }
            # Without hot reloading, and in production, nobody reads it
            put_file $dir ui/pages/broken.lynt "proc Broken {} { fails; return (<p>never again</p>) }"
            foreach production {production ""} {
                ::lyn::env::set_var APP_ENV $production
                if {$production eq ""} { ::lyn::app::set_field $app hmr ""; ::lyn::rpc::configure -debug 0 }
                assert_contains [_asks $app /broken {} 127.0.0.1] "<h1>500 Internal Server Error</h1>"
                foreach words {S3cr cache.tcl SELECT} { assert_not_contains [_asks $app /broken {} 127.0.0.1] $words }
                assert_eq [_calls $app say_it {} 127.0.0.1] {500 {Internal server error}} $production
            }
            assert_eq [lindex [_asks $app /broken {} 127.0.0.1] 1] "<!doctype html><html><head><meta charset=\"utf-8\"><title>500 Internal Server Error</title></head><body><h1>500 Internal Server Error</h1></body></html>"
        } err opts]
        interp alias {} ::lyn::app::_log_error {}
        rename ::lyntest::_kept_log ::lyn::app::_log_error
        ::lyn::db::reset
        file delete -force $dir
        if {$rc} { return -options $opts $err }
    }

    test_case "Trusted proxies say nothing about who the developer is" {
        variable jar ""
        foreach users {1 0} {
            lassign [_studio_app [if {!$users} {list database/migrations/001_users.sql -}]] app t dir
            ::lyn::app::use $app [list ::lyn::middleware::trusted_proxies_mw {192.168.0.0/16 127.0.0.1}]
            ::lyn::rpc::register who [dict create handler {apply {{args req} { return [dict get $req remoteAddr] }}}]
            set headers {Host localhost X-Forwarded-For 127.0.0.1}
            assert_contains [dict get [_visit $app POST /_lyn/rpc [concat {X-Lyn-Rpc 1} $headers] {{"fn":"who","args":[]}} 192.168.1.20] body] 127.0.0.1 "the app believes it"
            assert_eq [dict get [_visit $app GET /_lyn/studio/api/overview $headers "" 192.168.1.20] status] 403 "Studio doesn't"
            assert_eq [dict get [_visit $app GET /_lyn/hmr $headers "" 192.168.1.20] status] [expr {[dict get [::lyn::app::get $app] hmr] eq "" ? 404 : 403}]
            assert_eq [_schema $app $headers 192.168.1.20] 403 "nor does the console"
            assert_eq [_quick $app $headers 192.168.1.20] 403
            assert_true {![_listed $app $headers 192.168.1.20]}
            # Behind a trusted proxy at this computer it is still the visitor's address that counts
            assert_eq [_quick $app {Host localhost X-Forwarded-For 203.0.113.9}] 403
            _studio_end $dir
        }
    }

    # Header values are bytes: one that isn't UTF-8, or has a NUL, is refused with an answer that is still JSON
    variable junk [list "\xff\xfe" "localhost\xff" "localhost\x00" "\x00" "loc\x00alhost" "\xe2\x98" "\xe2\x80\xaelocalhost" <script> "a b" [string repeat a 9000]]

    test_case "A Host, Origin or address that isn't text is refused, never an error" {
        variable junk; variable jar ""
        lassign [_studio_app] app t dir
        lassign [_studio_app {database/migrations/001_users.sql -}] bare _ dir2
        foreach value $junk {
            foreach headers [list [list Host $value] [list Host localhost Origin http://$value] [list Host localhost Sec-Fetch-Site $value] \
                [list Host localhost X-Forwarded-For $value] [list Host localhost X-Forwarded-Host $value]] {
                set shown "[lrange $headers 0 2] [::lyn::html::url_encode [string range $value 0 40]]"
                foreach {which method uri} {app POST /_lyn/admin/api/dev-login app GET /_lyn/studio/api/overview app POST /_lyn/studio/api/cache/flush bare GET /_lyn/admin/api/schema} {
                    set res [_visit [set $which] $method $uri $headers [expr {$method eq "POST" ? {{"id":"1"}} : ""}]]
                    assert_eq [dict get $res status] 403 "$uri, $shown"
                    assert_true {[::lyn::json::jget_str [typed_body $res] error] ne ""} "$uri, $shown"
                }
            }
        }
        _studio_end $dir; _studio_end $dir2
    }

    # What a server at this address answers to exactly these bytes: {status body}
    proc _raw {address port lines {body ""}} {
        set s [socket $address $port]
        fconfigure $s -translation binary
        puts -nonewline $s "[join $lines \r\n]\r\n\r\n$body"
        flush $s
        set got [read $s]
        close $s
        set end [string first \r\n\r\n $got]
        return [list [lindex $got 1] [string range $got [expr {$end + 4}] end]]
    }
    # The address of this computer in its network, or ""
    proc _lan_address {} {
        return [exec node -e {for (const l of Object.values(require('os').networkInterfaces())) for (const a of l) if (!a.internal && a.family === 'IPv4') { console.log(a.address); process.exit(0) }}]
    }

    test_case "The same with real connections to lynt serve, from this computer and from the network" {
        variable tunnels; variable at_home; variable junk
        lassign [_studio_app] app t dir
        ::lyn::db::reset
        set lan [_lan_address]
        with_server $dir {
            set port [lindex [split $url :] end]
            set quick {{"id":"1"}}
            set tools [list [list GET /_lyn/studio/api/overview] [list GET /_lyn/hmr] [list POST /_lyn/admin/api/dev-login $quick]]
            set from {127.0.0.1}
            if {$lan ne ""} { lappend from $lan }
            foreach address $from {
                foreach {expected cases} [list [expr {$address eq "127.0.0.1" ? 200 : 403}] $at_home 403 $tunnels] {
                    foreach {case headers} $cases {
                        foreach tool $tools {
                            foreach {method uri body} [concat $tool {{}}] break
                            set lines [list "$method $uri HTTP/1.1" "X-Lyn-Admin: 1" "X-Lyn-Studio: 1" "Content-Type: application/json" "Content-Length: [string length $body]"]
                            foreach {k v} $headers { lappend lines "$k: $v" }
                            set got [_raw $address $port $lines $body]
                            assert_eq [lindex $got 0] $expected "$uri, $case, from $address: [string range [lindex $got 1] 0 200]"
                        }
                    }
                }
            }
            # Bytes that aren't text, and lines that a proxy and a server may read differently
            foreach value $junk {
                foreach header {Host Origin Sec-Fetch-Site X-Forwarded-For X-Forwarded-Host} {
                    set lines [list "GET /_lyn/studio/api/overview HTTP/1.1" "$header: [expr {$header eq {Origin} ? "http://" : ""}]$value"]
                    if {$header ne "Host"} { lappend lines "Host: localhost" }
                    set status [lindex [_raw 127.0.0.1 $port $lines] 0]
                    assert_true {$status in {400 403}} "$header [::lyn::html::url_encode [string range $value 0 40]]: $status"
                }
            }
            foreach lines {
                {"Host: localhost" "Host: evil.test"} {"Host: evil.test" "Host: localhost"} {"Host: localhost" "X-A: b" " X-Forwarded-For: 203.0.113.9"}
                {"Host: localhost" "X-A" "X-Forwarded-For: 203.0.113.9"} {"Host : localhost"} {"Host: localhost" "X-Forwarded-For : 203.0.113.9"} {"Host: localhost" ": x"}
            } { assert_eq [lindex [_raw 127.0.0.1 $port [concat [list "GET /_lyn/studio/api/overview HTTP/1.1"] $lines]] 0] 400 $lines }
        } "" --host=0.0.0.0
        file delete -force $dir
    }

    test_case "lynt serve --host: the name that you give is yours too, beside those in .env, for Studio and the console" {
        clean_slate
        set dir [make_project [list .env "LYN_STUDIO_HOSTS=shop.test\n" ui/pages/index.lynt [string map {* \x7b + \x7d} {
proc Index *+ *
    set names "[::lyn::env::get LYN_STUDIO_HOSTS none] and [::lyn::env::get LYN_ADMIN_HOSTS none]"
    return (<p>*$names+</p>)
+
}]]]
        # (LOCALHOST: a name that every computer finds, and that isn't written as the one that is always let in)
        with_server $dir {
            set port [lindex [split $url :] end]
            assert_contains [lindex [_raw 127.0.0.1 $port [list "GET / HTTP/1.1" "Host: LOCALHOST"]] 1] "<p>shop.test,LOCALHOST and LOCALHOST</p>"
            foreach {host status} {LOCALHOST 200 shop.test 200 evil.test 403} {
                assert_eq [lindex [_raw 127.0.0.1 $port [list "GET /_lyn/studio/api/overview HTTP/1.1" "Host: $host"]] 0] $status $host
            }
        } "" {--no-hot --host=LOCALHOST}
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
