# tests/test_guards.tcl — who gets in, where requests go, and what stays on the machine

namespace eval ::lyntest {

    test_case "Middleware: a name that isn't registered refuses functions, endpoints and pages" {
        lassign [_plain_app] app t
        set attrs [dict merge [::lyn::attributes::empty] {middlewares admins_only}]
        set ::lyntest::ran 0
        ::lyn::rpc::register guarded [dict create attributes $attrs handler [list apply {{args req} { incr ::lyntest::ran; return ran }}]]
        set tbl [::lyn::app::routes $app]
        ::lyn::routing::add_endpoint tbl [dict create method GET pattern /guarded name guarded attributes $attrs handler [list apply {{req params} { incr ::lyntest::ran; ::lyn::http::response_text ran }}]]
        set page [lindex [dict get $tbl pages] 0]
        dict set page pattern /guarded-page
        dict set page attributes $attrs
        ::lyn::routing::add_page tbl $page
        ::lyn::app::set_routes $app $tbl
        assert_eq [dict get [::lyn::testing::rpc $t guarded] status] 403 rpc
        assert_eq [dict get [::lyn::testing::get $t /guarded] status] 403 endpoint
        assert_eq [dict get [::lyn::testing::get $t /guarded-page] status] 403 page
        assert_eq $::lyntest::ran 0 "nothing behind the missing guard ran"
        ::lyn::middleware::register_named admins_only [list apply {{req next} { {*}$next $req }}]
        assert_eq [dict get [::lyn::testing::rpc $t guarded] status] 200 "registered"
        assert_eq [dict get [::lyn::testing::get $t /guarded] status] 200
        assert_eq [dict get [::lyn::testing::get $t /guarded-page] status] 200
    }

    test_case "Middleware: gates and permissions that nobody defined refuse" {
        lassign [_plain_app] app t
        ::lyn::testing::acting_as $t {id 1 name ann}
        foreach {name attrs} {gate {abilities no_such_gate} perm {permissions no.such}} {
            ::lyn::rpc::register $name [dict create attributes [dict merge [::lyn::attributes::empty] $attrs] handler [list apply {{args req} { return ran }}]]
            assert_eq [dict get [::lyn::testing::rpc $t $name] status] 403 $name
        }
    }

    test_case "Attributes: # @Auth(\"gate\") asks the gate, and one that can't be read is an error" {
        clean_slate
        lassign [make_app {ui/pages/index.lynt {
# @Auth("lead")
# @Server
proc publish {} { return published }

# @Auth("lead", "staff")
# @Server
proc both {} { return both }

# @Auth
# @Server
proc read_it {} { return read }

proc Home {} {
    fn go {} { publish(); both(); read_it(); }
    return (<button onClick={go}>go</button>)
}
}}] app t
        assert_eq [dict get [::lyn::testing::rpc $t publish] status] 401
        ::lyn::testing::acting_as $t {id 1 role member}
        assert_eq [dict get [::lyn::testing::rpc $t publish] status] 403 "nobody defined the gate"
        ::lyn::auth::define_gate lead [list apply {{u args} { expr {[dict get $u role] eq "lead"} }}]
        assert_eq [dict get [::lyn::testing::rpc $t publish] status] 403
        assert_eq [dict get [::lyn::testing::rpc $t read_it] status] 200
        ::lyn::testing::acting_as $t {id 2 role lead}
        assert_eq [dict get [::lyn::testing::rpc $t publish] status] 200
        assert_eq [dict get [::lyn::testing::rpc $t both] status] 403 "passes one of two gates"
        foreach wrong {{@Auth(lead)} {@Auth("lead} {@Auth(ability: "lead")} {@RateLimit("many")}} {
            assert_throws { ::lyn::compiler::parse_source "# $wrong\n# @Server\nproc f {} { return 1 }\n" x.lynt } "Can't read this attribute"
        }
    }


    test_case "Guards: an attribute counts in every form of a Tcl comment" {
        set body "proc f {} { return 1 }\n"
        foreach comment {
            "# @Server\n# @Auth" "#@Server\n#@Auth" "## @Server\n### @Auth" "#\t@Server\n  #   @Auth  " "; # @Server\n;# @Auth" "#: @Server\n#- @Auth" "#! @Server\n# * @Auth"
            "# @Server @Auth" "# @Auth, @Server" "# @Server\n\n# What it does, @Can is in the text\n# @Auth\n" "# a note \\\n# @Server @Auth" "# @Auth()\n# @Server()"
        } {
            set file [::lyn::compiler::parse_source "$comment\n$body" x.lynt]
            set attrs [dict get [lindex [dict get $file procs] 0] attrs]
            assert_eq "[dict get $attrs isServer] [dict get $attrs requireAuth]" "1 1" $comment
        }
        set file [::lyn::compiler::parse_source "# @Server @Auth(\"lead\", \"staff\") @RateLimit(5, 60) @Permission(\"a.b\") @Middleware(\"log\")\n$body" x.lynt]
        set attrs [dict get [lindex [dict get $file procs] 0] attrs]
        assert_eq [dict get $attrs abilities] {lead staff}
        assert_eq [dict get $attrs rateLimit] {max 5 window 60}
        assert_eq "[dict get $attrs permissions] [dict get $attrs middlewares]" "a.b log"
    }

    test_case "Guards: an attribute that can't be read, or that stands where it does nothing, is an error" {
        set body "proc f {} { return 1 }\n"
        foreach {comment text} {
            "# @auth" "write @Auth"           "## @AUTH" "write @Auth"            "# @ratelimit(5, 60)" "write @RateLimit"
            "# @Auht" "Unknown attribute"     "# @Authenticated" "Unknown attribute" "# @Auth:" "Can't read"
            "# @Auth for members" "Can't read" "# @Server, then @Auth" "Can't read"  "# @Can" "Can't read"
            "# @Can(edit)" "Can't read"       "# @Permission(\"a\", \"b\")" "Can't read" "# @RateLimit(\"5\", 60)" "Can't read"
            "# @Auth(\"lead\"" "Can't read"   "# @Auth(lead)" "Can't read"        "# @Server(guests)" "Can't read"
        } {
            assert_contains [_reads "# @Server\n$comment\n$body"] $text $comment
        }
        # In small letters too: nobody would notice that a function is open to everybody
        foreach {comment meant} {
            "# @atuh(\"admin\")" Auth  "# @atuh" Auth        "# @requireAuth" Auth  "# @authenticated" Auth  "#@auht" Auth
            "# @sever" Server          "# @permision(\"a.b\")" Permission           "# @permisions" Permission  "# @rateLimits" RateLimit
            "# @ratelimt" RateLimit    "# @adminOnly" Admin  "# @midleware(\"x\")" Middleware  "# @cna(\"edit\")" Can  "# @rout(\"/x\")" Route
            "# @Atuh" Auth
        } {
            assert_contains [_reads "# @Server\n$comment\n$body"] "Unknown attribute @[regsub {^#\s*@(\w+).*$} $comment {\1}]: write @$meant" $comment
        }
        foreach comment {{# @guard("staff")} {# @needsLogin()} {# @loggedIn ("x")}} { assert_contains [_reads "# @Server\n$comment\n$body"] ": there are @Route, @Server, @Auth" $comment }
        foreach {source text} {
            "# @Server\nproc f {} {\n    # @atuh\n return 1\n}"   "inside the proc"
            "# @requireAuth\nvariable x 1\nproc f {} { return 1 }" "no proc below"
        } { assert_contains [_reads $source] $text $source }
        # What documentation tools and people write stays a comment
        foreach comment {
            "@param id the note" "@param {string} id" "@return its text" "@returns(string)" "@author Ann" "@authors Ann, Bo" "@note not for guests" "@todo(ann) later" "@see list_notes"
            "@throws LYN_HTTP" "@deprecated" "@since 0.3" "@example f 1" "@private" "@var x" "@test" "@shop.example is ours" "@types/node" "@auth/core is a package" "@server.example has it" "@admin-team" "ann@auth.example" "write to auht@shop.example"
            "@home we do it so" "@maya: is that right?" "@dan: please check" "@cat 5 cable" "@scan all of them" "@auto generated" "@oauth flow" "@man page" "@can't be empty" "@date 2026-12-23" "uses @atuh"
        } {

            assert_eq [_reads "# @Server\n# $comment\n$body"] "" $comment
            assert_eq [_reads "# @Server\nproc f {} {\n    # $comment\n    return 1\n}"] "" $comment
        }
        # `@param` and an address are other things
        assert_eq [_reads "# @Server\n# @param id the note\n# @return its text\n# mail a@Auth.example\n$body"] ""
        foreach {source text} {
            "# @Auth\nvariable x 1\nproc f {} { return 1 }"                 "no proc below"
            "# @Auth\nnamespace eval a {\n proc f {} { return 1 }\n}"       "above a namespace"
            "namespace eval a {\n proc f {} { return 1 }\n # @Auth\n}"      "no proc below"
            "proc f {} { return 1 }\n# @Auth\n"                             "no proc below"
            "proc f {} { return 1 } ;# @Auth\nproc g {} { return 1 }"       "behind other code"
            "namespace eval a { # @Auth\n proc f {} { return 1 }\n}"        "behind other code"
            "# @Server\nproc f {} { # @Auth\n return 1\n}"                  "inside the proc"
            "# @Server\nproc f {} {\n    # @Auth(\"lead\")\n return 1\n}"   "inside the proc"
            "# @Server\nproc f {} {\n    set x 1 ;# @Can(\"x\")\n return 1\n}" "inside the proc"
            "# @Route(\"/\")\nproc F {} {\n    # @Auth\n    return (<p>a</p>)\n}" "inside the proc"
            "# @Auth\nproc f {} { return 1 }"                               "guards nothing here"
            "# @RateLimit(5, 60)\nproc f {} { return 1 }"                   "guards nothing here"
            "# @Server\nproc F {} { return (<p>a</p>) }"                    "is for a function"
        } { assert_contains [_reads $source] $text $source }
    }

    test_case "Guards: one on a component that isn't a page, or above a proc in a .tcl file, is an error" {
        set page {ui/pages/index.lynt "proc Home {} { return (<Secret />) }"}
        set errors [::lyn::project::check [::lyn::project::new [make_project [concat $page {ui/components/secret.lynt "# @Auth\nproc Secret {} { return (<p>secret</p>) }"}]]]]
        assert_contains $errors "Secret isn't a page"
        set errors [::lyn::project::check [::lyn::project::new [make_project [concat $page {ui/components/secret.lynt "proc Secret {} { return (<p>x</p>) }" boot.tcl "# @Auth\nproc pay {} { return 1 }\n"}]]]]
        assert_contains $errors "does nothing in a .tcl file"
        # The page itself may have it, and its folder makes it a page
        assert_eq [::lyn::project::check [::lyn::project::new [make_project {ui/pages/index.lynt "# @Auth\nproc Home {} { return (<p>a</p>) }"}]]] ""
    }

    test_case "Guards: a guarded page can't be used as a tag, where nobody asks its guard" {
        clean_slate
        ::lyn::middleware::register_named audit [list apply {{req next} { {*}$next $req }}]
        foreach guard {{# @Auth} {# @Can("lead")} {# @Permission("a.b")} {# @RateLimit(5, 60)} {# @Middleware("audit")}} {
            foreach where {ui/pages/index.lynt ui/components/box.lynt} {
                set files [dict create ui/pages/index.lynt "proc Home {} { return (<p>home</p>) }" \
                    ui/pages/account.lynt "$guard\nproc Account {} { return (<p>account</p>) }"]
                dict set files $where "proc Box {} {\n return (<div><Account /></div>) }"
                set errors [::lyn::project::check [::lyn::project::new [make_project $files]]]
                assert_eq [llength $errors] 1 "$guard in $where: $errors"
                assert_eq "[dict get [lindex $errors 0] line] [file tail [dict get [lindex $errors 0] file]]" "2 [file tail $where]"
                assert_contains [dict get [lindex $errors 0] message] "<Account /> is a page with @"
            }
        }
        # A page without guards may be a tag, and the guarded one still opens as a page
        lassign [make_app {ui/pages/index.lynt "proc Home {} { return (<div><About /></div>) }" ui/pages/about.lynt "proc About {} { return (<p>about</p>) }" \
            ui/pages/account.lynt "# @Auth\nproc Account {} { return (<p>account</p>) }"}] app t
        assert_contains [dict get [::lyn::testing::get $t /] body] about
        assert_eq [dict get [::lyn::testing::get $t /account] status] 302
    }

    test_case "Guards: a refused page is a page for people and JSON for programs; a limit counts a network of IPv6 as one visitor" {
        clean_slate
        set ::lyn::app::log_errors 0
        lassign [make_app {ui/pages/index.lynt "# @RateLimit(1, 60)\nproc Home {} { return (<p>home</p>) }" ui/pages/desk.lynt "# @Can(\"desk.<b>\")\nproc Desk {} { return (<p>desk</p>) }"
            ui/api/price.lynt "# @RateLimit(1, 60)\n# @Route(\"GET\", \"/api/price\")\nproc price {} { return 5 }"
            ui/pages/till.lynt "# @Permission(\"till.open\")\nproc Till {} { return (<p>till</p>) }" ui/pages/door.lynt "# @Middleware(\"nobody\")\nproc Door {} { return (<p>door</p>) }"}] app t dir
        foreach uri {/ /api/price} { assert_eq [dict get [::lyn::testing::get $t $uri] status] 200 $uri }
        ::lyn::testing::acting_as $t {id 7 name Ann}
        # (an address that isn't a page has no page to show, whatever the visitor's program takes)
        assert_eq [dict get [::lyn::testing::get $t /api/price {Accept text/html}] body] {{"error":"Too many requests"}}
        foreach {uri status words} {/ 429 "Too many requests" /desk 403 "Forbidden: missing ability 'desk.<b>'" /till 403 "Forbidden: missing permission 'till.open'" /door 403 Forbidden} {
            foreach accept {text/html */* ""} {
                set res [::lyn::testing::get $t $uri [if {$accept ne ""} {list Accept $accept}]]
                assert_eq [list [dict get $res status] [::lyn::http::get_header $res Content-Type]] [list $status "text/html; charset=utf-8"] "$uri $accept"
                assert_contains [dict get $res body] "<h1>$status [::lyn::html::escape $words]</h1>"
                assert_eq [::lyn::http::all_headers $res Cache-Control] no-store $uri
                assert_eq [expr {[::lyn::http::get_header $res Retry-After] in {59 60}}] [expr {$status == 429}] $uri
            }
            set res [::lyn::testing::get $t $uri {Accept application/json}]
            assert_eq [list [dict get $res status] [::lyn::json::parse_plain [dict get $res body]]] [list $status [list error $words]] $uri
            assert_eq [expr {[::lyn::http::get_header $res Retry-After] in {59 60}}] [expr {$status == 429}] $uri
        }
        set ::lyn::app::log_errors 1
        foreach {ip status} {2001:db8:1:2::1 200 2001:db8:1:2:ffff::9 429 2001:db8:1:3::1 200 203.0.113.7 200 ::ffff:203.0.113.7 429 ::ffff:203.0.113.8 200} {
            ::lyn::testing::from_ip $t $ip
            assert_eq [dict get [::lyn::testing::get $t /] status] $status $ip
        }
        file delete -force $dir
    }

    test_case "Trusted proxies: over HTTPS the cookie is Secure and the browser is told to stay with HTTPS" {
        lassign [_plain_app] app t
        ::lyn::app::use $app [list ::lyn::middleware::trusted_proxies_mw {127.0.0.1}]
        ::lyn::rpc::register keep [dict create handler [list apply {{args req} { ::lyn::session::put a 1; return ok }}]]
        foreach {peer proto secure} {127.0.0.1 https 1 127.0.0.1 http 0 203.0.113.5 https 0 127.0.0.1 "" 0} {
            set res [::lyn::app::handle $app [::lyn::http::request_new POST /_lyn/rpc [list Content-Type application/json X-Lyn-Rpc 1 X-Forwarded-Proto $proto] {{"fn":"keep","args":[]}} $peer]]
            assert_eq [dict get $res status] 200
            assert_eq [string match "*; Secure*" [::lyn::http::get_header $res Set-Cookie]] $secure "cookie, $peer $proto"
            assert_eq [expr {[::lyn::http::get_header $res Strict-Transport-Security] ne ""}] $secure "HSTS, $peer $proto"
        }
    }

    test_case "Admin: the account of the settings" {
        lassign [_plain_app] app t
        ::lyn::env::set_var APP_ENV production
        ::lyn::app::enable_admin $app
        set json {X-Lyn-Admin 1 Content-Type application/json}
        set in {{t name password} { return [::lyn::testing::post $t /_lyn/admin/api/login "{\"email\":\"$name\",\"password\":\"$password\"}" {X-Lyn-Admin 1 Content-Type application/json}] }}
        set rbac {{t} { return [dict get [::lyn::testing::get $t /_lyn/admin/api/rbac {X-Lyn-Admin 1}] status] }}
        ::lyn::env::set_var LYN_ADMIN_PASSWORD short
        assert_eq [dict get [apply $in $t admin short] status] 401 "a short password is none"
        ::lyn::env::set_var LYN_ADMIN_PASSWORD a-long-password
        ::lyn::env::set_var LYN_ADMIN_USER boss
        foreach {name password status} {boss another-password 401 admin a-long-password 401 boss "" 422} { assert_eq [dict get [apply $in $t $name $password] status] $status "$name $password" }
        assert_eq [apply $rbac $t] 401
        # An app with a database and without accounts
        ::lyn::db::connect "sqlite::memory:"
        assert_eq [dict get [apply $in $t ann@x.io another-password] status] 401 "no table of accounts"
        ::lyn::db::reset
        set res [apply $in $t boss a-long-password]
        assert_eq [dict get $res status] 200
        assert_true {[::lyn::http::get_header $res Set-Cookie] ne ""} "a new session"
        assert_true {![string match *a-long-password* $res]} "the password isn't in the answer"
        assert_eq [apply $rbac $t] 200
        assert_eq [dict get [::lyn::testing::get $t /_lyn/admin] status] 200
        assert_eq [dict get [::lyn::testing::get $t /_lyn/studio] status] 404 "Studio stays off"
        assert_eq [::lyn::auth::user] "" "nobody in the app"
        ::lyn::env::set_var LYN_ADMIN_PASSWORD a-new-password
        assert_eq [apply $rbac $t] 401 "another password ends the session"
        apply $in $t boss a-new-password
        assert_eq [apply $rbac $t] 200
        ::lyn::testing::post $t /_lyn/admin/api/logout "{}" $json
        assert_eq [apply $rbac $t] 401 "signed out"
        foreach k {LYN_ADMIN_PASSWORD LYN_ADMIN_USER} { ::lyn::env::unset_var $k }
    }

    test_case "Admin: without a login it only answers this computer; signing in is limited and same-site" {
        lassign [_plain_app] app t
        ::lyn::app::enable_admin $app
        assert_eq [dict get [::lyn::testing::get $t /_lyn/admin] status] 200
        ::lyn::testing::from_ip $t 198.51.100.4
        assert_eq [dict get [::lyn::testing::get $t /_lyn/admin] status] 403
        assert_eq [dict get [::lyn::testing::get $t /_lyn/admin/api/rbac {X-Lyn-Admin 1}] status] 403
        set login {{"email":"a@b.c","password":"x"}}
        assert_eq [dict get [::lyn::testing::post $t /_lyn/admin/api/login $login {X-Lyn-Admin 1 Content-Type application/json Sec-Fetch-Site cross-site}] status] 403
        assert_eq [dict get [::lyn::testing::post $t /_lyn/admin/api/login $login {X-Lyn-Admin 1 Content-Type application/json}] status] 403 "nobody signs in from elsewhere"
        ::lyn::testing::from_ip $t 127.0.0.1
        set last ""
        for {set i 0} {$i < 11} {incr i} {
            set last [dict get [::lyn::testing::post $t /_lyn/admin/api/login $login {X-Lyn-Admin 1 Content-Type application/json}] status]
        }
        assert_eq $last 429
    }

    test_case "Studio, hot reloading and the admin console without a login answer this computer only" {
        lassign [_plain_app] app t
        ::lyn::app::hot $app
        ::lyn::app::enable_studio $app
        ::lyn::app::enable_admin $app
        set paths {/_lyn/studio /_lyn/studio/api/overview /_lyn/hmr /_lyn/admin /_lyn/admin/api/schema /_lyn/admin/api/rbac}
        foreach {headers peer status} {
            {} 127.0.0.1 200
            {Host localhost:8080} 127.0.0.1 200
            {Host shop.localhost} 127.0.0.1 200
            {Host [::1]:8080} ::1 200
            {} 198.51.100.4 403
            {Host evil.example} 127.0.0.1 403
            {Host evil.example Origin http://evil.example} 127.0.0.1 403
            {X-Forwarded-For 198.51.100.4} 127.0.0.1 403
            {X-Real-IP 198.51.100.4} 127.0.0.1 403
            {Forwarded for=198.51.100.4} 127.0.0.1 403
        } {
            ::lyn::testing::from_ip $t $peer
            foreach p $paths {
                assert_eq [dict get [::lyn::testing::get $t $p [concat {X-Lyn-Admin 1} $headers]] status] $status "$p $peer $headers"
            }
        }
        ::lyn::testing::from_ip $t 127.0.0.1
        assert_eq [dict get [::lyn::testing::post $t /_lyn/admin/api/dev-login {{"id":"1"}} {X-Lyn-Admin 1 Content-Type application/json Host evil.example}] status] 403
        foreach {path key} {/_lyn/studio LYN_STUDIO_HOSTS /_lyn/admin LYN_ADMIN_HOSTS} {
            assert_contains [dict get [::lyn::testing::get $t $path {Host dev.test}] body] "$key=dev.test"
            ::lyn::env::set_var $key "other.test, dev.test"
        }
        foreach p $paths { assert_eq [dict get [::lyn::testing::get $t $p {X-Lyn-Admin 1 Host dev.test}] status] 200 $p }
    }

    test_case "Endpoints: a DELETE from another site is refused" {
        lassign [_plain_app] app t
        set tbl [::lyn::app::routes $app]
        ::lyn::routing::add_endpoint tbl [dict create method DELETE pattern /notes name drop handler [list apply {{req params} { ::lyn::http::response_text gone }}]]
        ::lyn::app::set_routes $app $tbl
        assert_eq [dict get [::lyn::testing::request $t DELETE /notes {Origin https://evil.example}] status] 403
        assert_eq [dict get [::lyn::testing::request $t DELETE /notes {Sec-Fetch-Site cross-site}] status] 403
        assert_eq [dict get [::lyn::testing::request $t DELETE /notes {Origin http://127.0.0.1:8080}] status] 200
    }

    test_case "Trusted proxies: the visitor's own X-Forwarded-For entries don't count" {
        set seen [list apply {{req} { return "[dict get $req remoteAddr] [::lyn::http::is_secure $req]" }}]
        foreach {peer xff expected} {
            10.0.0.1 "6.6.6.6, 198.51.100.7" 198.51.100.7
            10.0.0.1 "6.6.6.6, 198.51.100.7, 10.1.2.3" 198.51.100.7
            10.0.0.1 "6.6.6.6, rubbish" 10.0.0.1
            10.0.0.1 "" 10.0.0.1
            203.0.113.5 "6.6.6.6" 203.0.113.5
            ::ffff:10.0.0.1 "198.51.100.7" 198.51.100.7
        } {
            set req [::lyn::http::request_new GET / [list X-Forwarded-For $xff X-Forwarded-Proto https] "" $peer]
            set got [::lyn::middleware::trusted_proxies_mw {10.0.0.0/8} $req $seen]
            assert_eq $got "$expected [expr {$peer ne "203.0.113.5"}]" "$peer / $xff"
        }
    }

    test_case "Sessions: plain visits store none, old ones end, and their number has a limit" {
        lassign [_plain_app] app t
        for {set i 0} {$i < 50} {incr i} {
            ::lyn::app::handle $app [::lyn::http::request_new GET / {} "" 203.0.113.9]
        }
        assert_eq [::lyn::session::count] 0 "visits without a cookie"
        ::lyn::rpc::register keep [dict create handler [list apply {{args req} { ::lyn::session::put a 1; return ok }}]]
        ::lyn::rpc::register read [dict create handler [list apply {{args req} { return "got [::lyn::session::get a none]" }}]]
        ::lyn::testing::rpc $t keep
        assert_eq [dict get [rpc_json [::lyn::testing::rpc $t read]] result] "got 1"
        ::lyn::session::configure -lifetime -1
        assert_eq [dict get [rpc_json [::lyn::testing::rpc $t read]] result] "got none" "past its lifetime"
        assert_eq [::lyn::session::count] 0
        ::lyn::session::configure -lifetime 3600 -maxSessions 20
        for {set i 0} {$i < 100} {incr i} {
            ::lyn::app::handle $app [::lyn::http::request_new POST /_lyn/rpc {Content-Type application/json X-Lyn-Rpc 1} {{"fn":"keep","args":[]}} 203.0.113.9]
        }
        assert_true {[::lyn::session::count] <= 20} "at most maxSessions"
    }

    test_case "Rate limits: keys are forgotten after their window, and their number has a limit" {
        ::lyn::ratelimit::reset
        set ::lyn::ratelimit::max_buckets 100
        for {set i 0} {$i < 500} {incr i} { ::lyn::ratelimit::hit "ip:$i" 5 60 }
        assert_true {[::lyn::ratelimit::count] <= 100} "got [::lyn::ratelimit::count]"
        assert_eq [dict get [::lyn::ratelimit::hit "ip:499" 2 60] allowed] 1
        assert_eq [dict get [::lyn::ratelimit::hit "ip:499" 2 60] allowed] 0 "recent keys still count"
        set ::lyn::ratelimit::max_buckets 50000
        ::lyn::ratelimit::reset
        ::lyn::ratelimit::hit old 5 10
        ::lyn::ratelimit::sweep [expr {[clock seconds] + 100}]
        assert_eq [::lyn::ratelimit::count] 0
    }

    test_case "Server: a connection that sends nothing, or stops half way, is closed" {
        set saved $::lyn::server::request_timeout_ms
        set ::lyn::server::request_timeout_ms 150
        set srv [::lyn::server::start 127.0.0.1 0 [list apply {{req} { ::lyn::http::response_text "got [dict get $req body]" }}]]
        set port [dict get $srv port]
        foreach {name sent expect} {
            silent "" "HTTP/1.1 408"
            half   "POST / HTTP/1.1\r\nContent-Length: 10\r\n\r\nabc" "HTTP/1.1 408"
            whole  "POST / HTTP/1.1\r\nContent-Length: 3\r\n\r\nabc" "HTTP/1.1 200"
            broken "POST / HTTP/1.1\r\nContent-Type: multipart/form-data; boundary=x\r\nContent-Length: 5\r\n\r\n--x--" "HTTP/1.1"
        } {
            set ::lyntest::answer ""; set ::lyntest::closed 0
            set c [socket 127.0.0.1 $port]
            fconfigure $c -translation binary -blocking 0
            puts -nonewline $c $sent; flush $c
            fileevent $c readable [list apply {{c} {
                append ::lyntest::answer [read $c]
                if {[eof $c]} { close $c; set ::lyntest::closed 1 }
            }} $c]
            set guard [after 5000 {set ::lyntest::closed timeout}]
            vwait ::lyntest::closed
            after cancel $guard
            assert_eq $::lyntest::closed 1 "$name: the server closes"
            assert_contains $::lyntest::answer $expect $name
        }
        assert_eq [dict size $::lyn::server::conn_state] 0
        # A large answer arrives whole
        ::lyn::server::stop [dict get $srv id]
        set ::lyn::server::request_timeout_ms $saved
        set srv [::lyn::server::start 127.0.0.1 0 [list apply {{req} { ::lyn::http::response_text [string repeat x 700000] }}]]
        set c [socket 127.0.0.1 [dict get $srv port]]
        fconfigure $c -translation binary -blocking 0
        puts -nonewline $c "GET / HTTP/1.1\r\n\r\n"; flush $c
        set ::lyntest::answer ""
        fileevent $c readable [list apply {{c} {
            append ::lyntest::answer [read $c]
            if {[eof $c]} { close $c; set ::lyntest::closed 1 }
        }} $c]
        vwait ::lyntest::closed
        assert_true {[string length $::lyntest::answer] > 700000} "got [string length $::lyntest::answer] bytes"
        ::lyn::server::stop [dict get $srv id]
    }

    test_case "Outbound: URLs that mean a private address, however they are written" {
        foreach url {
            http://2130706433/ http://0x7f.1/ http://0x7f000001/ http://127.1/ http://0177.0.0.1/ http://localhost./ http://localhost/
            http://api.localhost/ http://intranet/ http://printer.local/ http://10.0.0.8/ http://100.64.0.1/ http://0.0.0.0/ http://169.254.169.254/
            http://[::1]/ http://[::]/ http://[::ffff:127.0.0.1]/ http://[::ffff:7f00:1]/ http://[fd00::1]/ http://[fe80::1]/ http://[64:ff9b::7f00:1]/
            http://[2002:7f00:1::]/ http://192.168.1.1:8080/x http://localhost?x http://localhost#x http://localhost.:80?x http://127.0.0.1#@example.com http://127.0.0.1?.example.com
        } { assert_throws [list ::lyn::outbound::validate_url $url] "private" }
        foreach url [list http://user@127.0.0.1/ http://example.com@127.0.0.1/ http://a@b@localhost http://example.com:80@localhost/ http://1.2.3.4.5/ http://999.1.1.1/ http://300/a\\b http://exa%6dple.com/ http://a:99999/ ftp://example.com/ "http://example.com/a b" http:///x "http://\[::1/"] {
            assert_throws [list ::lyn::outbound::validate_url $url]
        }
        foreach url {http://example.com/ https://example.com:8443/a?b=c@d http://8.8.8.8/ http://134744072/ http://fda.example/ http://10.example/ http://127.0.0.1.example/ http://0x7f.example?a@b http://[2606:4700::1111]/ http://xn--bcher-kva.example/} {
            assert_eq [::lyn::outbound::validate_url $url] 1 $url
        }
    }

    test_case "Outbound: a name that points to a private address is refused before anything is sent" {
        set port [dict get [stand_ins] http]
        set before [::lyn::outbound::request GET http://127.0.0.1:$port/seen {} "" 5000 1]
        ::lyn::outbound::resolver [list apply {{host} { return [expr {$host eq "mixed.example" ? {93.184.216.34 10.0.0.7} : {127.0.0.1}}] }}]
        assert_throws [list ::lyn::outbound::request GET http://rebind.example:$port/echo] "private"
        assert_throws [list ::lyn::outbound::request GET http://mixed.example:$port/echo] "private"
        # Allowed on purpose: goes to the address that was checked, with the name as Host
        set res [::lyn::outbound::request GET http://service.example:$port/echo {} "" 5000 1]
        ::lyn::outbound::resolver ""
        assert_contains [dict get $res body] "\"host\":\"service.example:$port\""
        set after [::lyn::outbound::request GET http://127.0.0.1:$port/seen {} "" 5000 1]
        assert_eq [expr {[dict get [::lyn::json::parse_plain [dict get $after body]] count] - [dict get [::lyn::json::parse_plain [dict get $before body]] count]}] 1
    }

    test_case "Outbound: bodies, headers and URLs arrive as they are, whatever they look like" {
        set base http://127.0.0.1:[dict get [stand_ins] http]
        set dir [make_temp_dir outbound]
        set marker [file join $dir written]
        set secret [file join $dir secret.txt]
        set fh [open $secret w]; puts -nonewline $fh LOCAL-FILE-CONTENT; close $fh
        foreach body [list ">$marker" "2>$marker" "@$secret" "|touch $marker" "<$secret" "--output" "plain \"quotes\" \\ and\nlines" "caf\u00e9 \u20ac"] {
            set res [::lyn::outbound::request POST $base/echo [list X-Value [string map {"\n" " "} $body] Authorization "Bearer @$secret"] $body 5000 1]
            assert_eq [dict get $res status] 200
            set got [::lyn::json::parse_plain [dict get $res body]]
            assert_eq [dict get $got body] $body "body"
            assert_eq [dict get $got headers authorization] "Bearer @$secret" "header"
            if {[string is ascii $body]} { assert_eq [dict get $got headers x-value] [string map {"\n" " "} $body] }
        }
        assert_true {![file exists $marker]} "no file written by a body"
        set res [::lyn::outbound::request GET "$base/echo?q=\{a,b\}\[1-3\]&r=-K" {} "" 5000 1]
        assert_contains [dict get [::lyn::json::parse_plain [dict get $res body]] url] "r=-K"
        # An answer that isn't UTF-8 comes as it is
        set res [::lyn::outbound::request GET $base/latin {} "" 5000 1]
        assert_eq [list [dict get $res body] [dict get $res bytes]] [list "caf\u00e9" "caf\xe9"]
        file delete -force $dir
    }

    test_case "Outbound: redirects aren't followed, time limits under a second hold, secrets stay out of the process list" {
        set base http://127.0.0.1:[dict get [stand_ins] http]
        assert_eq [dict get [::lyn::outbound::request GET $base/redirect {} "" 5000 1] status] 302
        set t0 [clock milliseconds]
        assert_throws [list ::lyn::outbound::request GET $base/slow {} "" 300 1] "failed"
        assert_true {[clock milliseconds] - $t0 < 1200} "took [expr {[clock milliseconds] - $t0}] ms"
        # A stand-in curl that writes down its arguments
        set dir [make_temp_dir curl]
        set fh [open [file join $dir curl] w]; puts $fh "#!/bin/sh\nprintf '%s\\n' \"\$@\" > '$dir/args'"; close $fh
        file attributes [file join $dir curl] -permissions 0755
        set ::lyn::outbound::curl_cmd [list [file join $dir curl]]
        catch {::lyn::outbound::request POST $base/echo {Authorization "Bearer top-secret"} "private body" 5000 1}
        set ::lyn::outbound::curl_cmd ""
        set fh [open [file join $dir args] r]; set args [read $fh]; close $fh
        assert_not_contains $args top-secret
        assert_not_contains $args "private body"
        assert_not_contains $args "/echo"
        assert_eq [glob -nocomplain [file join [::lyn::util::temp_dir] lyn-http-*]] "" "temporary files are gone"
        file delete -force $dir
    }

    test_case "Storage: no signed links without a key of your own" {
        clean_slate
        ::lyn::env::unset_var APP_KEY
        set dir [make_temp_dir links]
        ::lyn::storage::reset
        ::lyn::storage::register_local files $dir
        assert_throws {::lyn::storage::temporary_url a.txt 60 files} "32 bytes"
        set exp [expr {[clock seconds] + 60}]
        set forged [::lyn::crypto::hmac_sha256_hex "lyn-local-dev-signing-key-32bytes!!" "a.txt|$exp"]
        assert_throws [list ::lyn::storage::verify_temporary_url a.txt $exp $forged files] "32 bytes"
        ::lyn::env::set_var APP_KEY [string repeat k 40]
        assert_eq [::lyn::storage::verify_temporary_url a.txt $exp $forged files] 0
        file delete -force $dir
        ::lyn::storage::reset
    }

    test_case "Passwords: never in an argument list, and the same hash without OpenSSL" {
        set dir [make_temp_dir openssl]
        set real [::lyn::crypto::_find_openssl]
        set fh [open [file join $dir openssl] w]; puts $fh "#!/bin/sh\nprintf '%s\\n' \"\$@\" >> '$dir/args'\nexec '$real' \"\$@\""; close $fh
        file attributes [file join $dir openssl] -permissions 0755
        set ::lyn::crypto::openssl_bin [file join $dir openssl]
        set h [::lyn::crypto::password_hash "s3cret w\u00f6rd" 1000]
        assert_eq [::lyn::crypto::password_verify "s3cret w\u00f6rd" $h] 1
        assert_eq [::lyn::crypto::password_verify "s3cret word" $h] 0
        set fh [open [file join $dir args] r]; set args [read $fh]; close $fh
        assert_not_contains $args s3cret
        assert_not_contains $args [::lyn::crypto::hex_encode s3cret]
        assert_contains $args "stdin"
        # The same hash where there is no OpenSSL
        set ::lyn::crypto::openssl_bin [file join $dir missing]
        assert_eq [::lyn::crypto::password_verify "s3cret w\u00f6rd" $h] 1 "plain Tcl"
        set ::lyn::crypto::openssl_bin $real
        # RFC 7914, section 11
        assert_eq [::lyn::crypto::_pbkdf2_tcl passwd salt 1 64] 55ac046e56e3089fec1691c22544b605f94185216dde0465e68b9d57c20dacbc49ca9cccf179b645991664b39d77ef317c71b845b1e30bd509112041d3a19783
        file delete -force $dir
    }

    test_case "Passwords: hashes of the first version still work and ask for a rehash" {
        # hashlib.pbkdf2_hmac('sha256', b'secret', bytes.fromhex('00112233445566778899aabbccddeeff'), 1000)
        set old "\$lyn_pbkdf2_sha256\$1000\$00112233445566778899aabbccddeeff\$588372775fb38b5711b6f36b465e293dc7b793e008550ee8a10bb26a8e7f85b8"
        assert_eq [::lyn::crypto::password_verify secret $old] 1
        assert_eq [::lyn::crypto::password_verify Secret $old] 0
        assert_eq [::lyn::crypto::password_needs_rehash $old] 1
        assert_true {$::lyn::crypto::pbkdf2_iterations >= 600000}
    }

    test_case "Keys: private keys are written to files nobody else can read or predict" {
        set f [::lyn::util::private_temp_file key "secret"]
        assert_eq [string range [file attributes $f -permissions] end-2 end] 600
        file delete $f
        set kp [::lyn::crypto::ed25519_keygen]
        assert_contains [dict get $kp privatePem] "PRIVATE KEY"
        assert_eq [glob -nocomplain [file join [::lyn::util::temp_dir] lyn-key-*]] "" "deleted afterwards"
        set sig [::lyn::crypto::ed25519_sign "hello \u20ac" [dict get $kp privatePem]]
        assert_eq [::lyn::crypto::ed25519_verify "hello \u20ac" $sig [dict get $kp publicPem]] 1
        assert_eq [::lyn::crypto::ed25519_verify "hello" $sig [dict get $kp publicPem]] 0
    }
}
