# Services an app talks to, against the stand-ins in test/stand-ins.js: SMTP, S3, Redis, OAuth, and service calls
# between two real processes

namespace eval ::lyntest {
    proc fetch {path} {
        set port [dict get [stand_ins] http]
        return [::lyn::json::parse_plain [dict get [::lyn::outbound::request GET "http://127.0.0.1:$port$path" {} "" 5000 1] body]]
    }

    # Waits until the script gives true
    proc until {ms script} {
        set end [expr {[clock milliseconds] + $ms}]
        while {![uplevel 1 $script]} {
            if {[clock milliseconds] > $end} { error "This didn't happen in $ms ms: $script" }
            after 20
        }
    }


    test_case "Mail: SMTP over TLS delivers text, HTML and names outside ASCII; failures are errors" {
        set s [stand_ins]
        ::lyn::mailer::reset
        ::lyn::mailer::use_smtp localhost [dict get $s smtp] [list user me password {mail "pass" \word} caFile [file join [dict get $s dir] cert.pem]]
        ::lyn::mailer::default_from "shop@example.com" "Tea \"Shop\""
        set text "Line one\n.\n..two\n\u00e9\u4e16"
        ::lyn::mailer::send [dict create to {a@example.com {Maya Lin <b@example.com>}} subject "Gr\u00fc\u00dfe \u4e16\u754c" text $text html "<b>\u00e9</b>"]
        set m [lindex [fetch /mails] end]
        assert_eq [dict get $m rcpt] {<a@example.com> <b@example.com>}
        assert_eq [dict get $m secure] 1
        assert_eq [dict get $m user] me
        set data [string map {\r\n \n} [dict get $m data]]
        assert_true {[string match "*From: \"Tea \\\\\"Shop\\\\\"\" <shop@example.com>*" $data]} $data
        assert_true {[regexp {Subject: =\?UTF-8\?B\?([^?]+)\?=} $data -> b64]}
        assert_eq [encoding convertfrom utf-8 [::lyn::crypto::b64_decode $b64]] "Gr\u00fc\u00dfe \u4e16\u754c"
        assert_true {[regexp {text/plain; charset=utf-8\nContent-Transfer-Encoding: base64\n\n([A-Za-z0-9+/=\n]+)\n--} $data -> body]}
        assert_eq [string map {\r\n \n} [encoding convertfrom utf-8 [::lyn::crypto::b64_decode [string map {\n ""} $body]]]] $text

        ::lyn::mailer::send [dict create to {"Lin <b@example.com>" <a@example.com>} subject x text y]
        assert_eq [dict get [lindex [fetch /mails] end] rcpt] {<a@example.com>} "a name gets no mail"
        assert_throws {::lyn::mailer::send [dict create to "refused@example.com" subject x text y]} "wasn't sent"
        ::lyn::mailer::use_smtp localhost [dict get $s smtp] [list user me password wrong caFile [file join [dict get $s dir] cert.pem]]
        assert_throws {::lyn::mailer::send [dict create to "a@example.com" subject x text y]} "wasn't sent"
        # A certificate that nobody vouches for
        ::lyn::mailer::use_smtp localhost [dict get $s smtp] [list user me password {mail "pass" \word}]
        assert_throws {::lyn::mailer::send [dict create to "a@example.com" subject x text y]} "wasn't sent"
        assert_throws {::lyn::mailer::use_smtp localhost 25 {user me password x tls none}} "only sent over TLS"
        assert_throws {::lyn::mailer::send [dict create to "-oX@" subject x text y]} "isn't a mail address"
        assert_eq [llength [fetch /mails]] 2
        ::lyn::mailer::reset
    }

    test_case "Mail: in production a mailer that nobody set up is an error, not silence" {
        ::lyn::mailer::reset
        ::lyn::env::set_var APP_ENV production
        set rc [catch {::lyn::mailer::send [dict create to "a@example.com" subject x text y]} err]
        ::lyn::env::unset_var APP_ENV
        ::lyn::env::reset
        assert_true {$rc && [string match "*use_smtp*" $err]} $err
    }

    test_case "S3: put, get, exists, delete and links, with any key and bytes" {
        set s [stand_ins]
        ::lyn::storage::reset
        set url "http://127.0.0.1:[dict get $s http]/s3"
        ::lyn::storage::register_s3 box shop eu-west-1 AKIDTEST stand-in-secret $url 1
        set bytes "\x00\xff\r\n\x80PNG"
        foreach key [list a/b.bin "with space & plus+.bin" "\u00e9/\u4e16.txt" "~t(1)*'.bin"] {
            ::lyn::storage::put $key $bytes box
            assert_eq [::lyn::storage::get $key box] $bytes
            assert_eq [::lyn::storage::exists $key box] 1
            set res [::lyn::outbound::request_binary GET [::lyn::storage::temporary_url $key 60 box] {} "" 5000 1]
            assert_eq [list [dict get $res status] [dict get $res bytes]] [list 200 $bytes]
            ::lyn::storage::delete $key box
            assert_eq [list [::lyn::storage::exists $key box] [::lyn::storage::get $key box]] {0 {}}
        }
        ::lyn::storage::register_s3 bad shop eu-west-1 AKIDTEST wrong-secret $url 1
        assert_throws {::lyn::storage::put a x bad} "S3 refused"
        assert_throws {::lyn::storage::get a bad} "S3 refused"
        ::lyn::storage::reset
    }

    test_case "Storage: a link inside a disk doesn't lead out of it" {
        set dir [make_temp_dir disk]
        file mkdir $dir/disk $dir/outside
        set fh [open $dir/outside/secret.txt w]; puts -nonewline $fh secret; close $fh
        file link -symbolic $dir/disk/out $dir/outside
        file link -symbolic $dir/disk/one.txt $dir/outside/secret.txt
        ::lyn::storage::register_local box $dir/disk
        foreach k {out/secret.txt one.txt} {
            assert_throws {::lyn::storage::get $k box} "leads out"
            assert_eq [::lyn::storage::exists $k box] 0
            assert_throws {::lyn::storage::put $k x box} "leads out"
        }
        assert_throws {::lyn::storage::put out/new.txt x box} "leads out"
        ::lyn::storage::put in/new.txt ok box
        assert_eq [::lyn::storage::get in/new.txt box] ok
        ::lyn::storage::reset
        file delete -force $dir
    }

    test_case "Cache: Redis keeps text, typed values, tags and time limits" {
        set s [stand_ins]
        ::lyn::cache::reset
        set opts {password "redis pass" db 2 prefix "t:"}
        ::lyn::cache::use_redis 127.0.0.1 [dict get $s redis] $opts
        ::lyn::cache::put name "\u00e9 \u4e16\r\n\$5" 0 {people}
        assert_eq [::lyn::cache::get name] "\u00e9 \u4e16\r\n\$5"
        ::lyn::cache::put empty ""
        assert_eq [::lyn::cache::get empty default] ""
        ::lyn::cache::put typed [::lyn::json::obj n [::lyn::json::jint 5]]
        assert_eq [::lyn::json::encode [::lyn::cache::get typed]] {{"n":5}}
        assert_eq [::lyn::cache::get nothing none] none
        set runs 0
        foreach _ {1 2} { assert_eq [::lyn::cache::remember r 60 {incr runs; set x "v$runs"}] v1 }
        assert_eq $runs 1
        ::lyn::cache::flush_tag people
        assert_eq [::lyn::cache::get name gone] gone
        ::lyn::cache::forget typed
        assert_eq [::lyn::cache::get typed gone] gone
        # What another program put there needn't be UTF-8
        set other [socket 127.0.0.1 [dict get $s redis]]
        fconfigure $other -translation binary
        foreach words [list {AUTH {redis pass}} {SELECT 2} [list SET t:odd "s\xffz"] [list SET "t:caf\xe9" sx] [list SADD t:tag:odd "t:caf\xe9"]] {
            puts -nonewline $other "*[llength $words]\r\n"
            foreach w $words { puts -nonewline $other "\$[string length $w]\r\n$w\r\n" }
            flush $other
            assert_true {[string index [gets $other] 0] in {+ :}} [lindex $words 0]
        }
        assert_eq [::lyn::cache::get odd] "\u00ffz"
        set keys [list]
        foreach e [dict get [::lyn::cache::listing] entries] { lappend keys [dict get $e key] }
        assert_eq [lsort $keys] [lsort [list empty odd "caf\u00e9" r]]
        ::lyn::cache::flush_tag odd
        puts -nonewline $other "*3\r\n\$3\r\nDEL\r\n\$5\r\nt:odd\r\n\$6\r\nt:caf\xe9\r\n"
        flush $other
        assert_eq [gets $other] ":2\r"
        close $other
        # The connection broke: the next command opens a new one
        close $::lyn::cache::chan
        assert_throws {::lyn::cache::use_redis 127.0.0.1 [dict get $s redis] {password wrong}} "WRONGPASS"
        ::lyn::cache::use_redis 127.0.0.1 [dict get $s redis] $opts
        assert_eq [::lyn::cache::get r] v1
        set sock [socket -server {apply {{c args} {}}} -myaddr 127.0.0.1 0]
        set port [lindex [fconfigure $sock -sockname] 2]
        close $sock
        assert_throws {::lyn::cache::use_redis 127.0.0.1 $port} "Can't reach Redis"
        ::lyn::cache::reset
    }

    test_case "OAuth: the callback checks state and PKCE, and only a checked address is the email" {
        set s [stand_ins]
        set base "http://127.0.0.1:[dict get $s http]/oauth"
        array unset ::oauth_got
        proc ::oauth_go {name req args} { return [::lyn::oauth::redirect $name] }
        proc ::oauth_back {name req args} { set ::oauth_got [::lyn::oauth::callback $name $req]; return [::lyn::http::response_text ok] }
        foreach {app tester dir} [make_app {}] {}
        set routes [::lyn::app::routes $app]
        foreach name {github google microsoft} {
            ::lyn::oauth::provider $name [list client_id app client_secret client-secret redirect_uri "https://app.example/back/$name" \
                authorize_url "$base/agree" token_url "$base/token" userinfo_url "$base/me" allow_private 1]
            if {$name eq "github"} { dict set ::lyn::oauth::providers github emails_url "$base/me/emails" }
            ::lyn::routing::add_endpoint routes [dict create method GET pattern /go/$name name go_$name handler [list ::oauth_go $name]]
            ::lyn::routing::add_endpoint routes [dict create method GET pattern /back/$name name back_$name handler [list ::oauth_back $name]]
        }
        ::lyn::app::set_routes $app $routes

        # The visitor goes to the provider, agrees, and comes back: gives the response of the callback
        proc ::oauth_round {tester name profile {change {}}} {
            set ::oauth_got ""
            set to [::lyn::http::get_header [::lyn::testing::get $tester /go/$name] Location]
            set q [::lyn::html::parse_query [lindex [split $to ?] 1]]
            set ::oauth_query $q
            set code [dict get [::lyntest::fetch "/oauth/agree?[lindex [split $to ?] 1]&profile=[::lyn::html::url_encode $profile]"] code]
            set state [dict get $q state]
            eval $change
            return [::lyn::testing::get $tester "/back/$name?code=$code&state=$state"]
        }
        set who {"sub":"42","name":"Maya","email":"maya@example.com"}
        foreach {name extra email other} {
            google {,"email_verified":true} maya@example.com {}
            google {,"email_verified":false} {} maya@example.com
            google {} {} maya@example.com
            microsoft {,"email_verified":true} {} maya@example.com
            github {,"emails":[{"email":"x@example.com","primary":false,"verified":true},{"email":"real@example.com","primary":true,"verified":true}]} real@example.com {}
            github {,"emails":[{"email":"maya@example.com","primary":true,"verified":false}]} {} maya@example.com
        } {
            set res [::oauth_round $tester $name "\u007b$who$extra\u007d"]
            assert_eq [dict get $res status] 200 [dict get $res body]
            assert_eq [list [dict get $::oauth_got id] [dict get $::oauth_got email] [dict get $::oauth_got unverified_email]] [list 42 $email $other] "$name $extra"
        }
        assert_eq [dict get $::oauth_query code_challenge_method] S256

        # Another state, a state used twice, somebody else's browser, no account id
        set good "\u007b$who\u007d"
        assert_eq [dict get [::oauth_round $tester google $good {set state 0123}] status] 403
        ::oauth_round $tester google $good {set ::oauth_again "/back/google?code=$code&state=$state"}
        assert_eq [dict get [::lyn::testing::get $tester $::oauth_again] status] 400
        set ::oauth_other [::lyn::testing::tester_new $app]
        assert_eq [dict get [::oauth_round $tester google $good {set tester $::oauth_other}] status] 400
        set ::lyn::app::log_errors 0
        # Everybody without one would have the same account
        foreach profile {{{"name":"No id"}} {{"sub":null}} {{"sub":""}} {{"sub":" \n"}} {{"sub":[]}} {{"sub":["42"]}} {{"sub":{"id":42}}} {{"sub":true}} {{"id":0}} {{"id":-1}} {{"id":4.2}} {{"sub":null,"id":false}} {[]} {"42"}} {
            assert_eq [dict get [::oauth_round $tester google $profile] status] 502 $profile
            assert_eq $::oauth_got "" $profile
        }
        # An id has an end
        assert_eq [dict get [::oauth_round $tester google "{\"sub\":\"[string repeat 7 256]\"}"] status] 502
        assert_eq [dict get [::oauth_round $tester google "{\"sub\":\"[string repeat 7 255]\"}"] status] 200
        foreach profile {{{"id":42}} {{"sub":null,"id":"42"}} {{"sub":"42","id":7}}} {
            assert_eq [dict get [::oauth_round $tester google $profile] status] 200 $profile
            assert_eq [dict get $::oauth_got id] 42 $profile
        }
        # The provider refuses a wrong PKCE verifier: the stand-in checks it
        assert_eq [dict get [::oauth_round $tester google $good {
            set ::lyn::session::store [string map [list [lindex [regexp -inline {verifier (\S+)} $::lyn::session::store] 1] wrong] $::lyn::session::store]
        }] status] 502
        set ::lyn::app::log_errors 1
        ::lyn::oauth::reset
        clean_slate
        file delete -force $dir
    }

    test_case "Service calls: a changed, repeated, late or misdirected one is refused" {
        ::lyn::mesh::reset
        ::lyn::mesh::configure_hmac [string repeat k 32]
        set sign [list ::lyn::mesh::sign_request gateway POST /_lyn/rpc {{"fn":"f"}} hmac 0 billing abc 10.1.1.1]
        set check [list ::lyn::mesh::verify_request]
        assert_eq [lindex [{*}$check [{*}$sign] POST /_lyn/rpc {{"fn":"f"}} billing] 0] 1
        foreach {k v} {X-Lyn-Service other X-Lyn-Service-Target mail X-Lyn-Service-Hop 0 X-Lyn-Service-User abd X-Lyn-Service-Ip 10.1.1.2 X-Lyn-Service-Alg ed25519 X-Lyn-Service-Ts 5 X-Lyn-Service-Nonce 00000000000000000000000000000000} {
            set h [{*}$sign]
            dict set h $k $v
            assert_eq [lindex [{*}$check $h POST /_lyn/rpc {{"fn":"f"}} [expr {$k eq "X-Lyn-Service-Target" ? "" : "billing"}]] 0] 0 "changed $k"
        }
        assert_eq [lindex [{*}$check [{*}$sign] POST /_lyn/rpc {{"fn":"g"}} billing] 0] 0
        assert_eq [lindex [{*}$check [{*}$sign] POST /other {{"fn":"f"}} billing] 0] 0
        assert_eq [lindex [{*}$check [{*}$sign] POST /_lyn/rpc {{"fn":"f"}} mail] 0] 0
        # Header names can't reach into the check
        set h [{*}$sign]
        dict set h X-Lyn-Service-Hmac_secret x
        dict set h X-Lyn-Service-Sig [::lyn::crypto::hmac_sha256_b64url x x]
        assert_eq [lindex [{*}$check $h POST /_lyn/rpc {{"fn":"f"}} billing] 0] 0
        # A caller with a key of its own isn't believed with the shared secret
        set kp [::lyn::crypto::ed25519_keygen]
        ::lyn::mesh::configure_ed25519 gateway "" [dict get $kp publicPem]
        assert_eq [lindex [{*}$check [{*}$sign] POST /_lyn/rpc {{"fn":"f"}} billing] 0] 0
        # Nonces are forgotten, and limited
        ::lyn::mesh::reset
        ::lyn::mesh::configure_hmac [string repeat k 32]
        set ::lyn::mesh::max_nonces 3
        foreach want {1 1 1 0} { assert_eq [lindex [{*}$check [{*}$sign] POST /_lyn/rpc {{"fn":"f"}} billing] 0] $want }
        set ::lyn::mesh::max_nonces 100000
        ::lyn::mesh::reset
    }

    test_case "Services: the gateway forwards signed calls, the service answers nobody else" {
        set dir [make_project [dict create ui/pages/index.lynt {
            # @Server
            # @Auth
            # @Service("billing")
            proc charge {cents:int} {
                if {$cents < 0} { ::lyn::throw_validation [dict create cents [list "must be positive"]] }
                if {$cents == 0} { ::lyn::throw_http 422 "Nothing to pay" }
                if {$cents == 409} { ::lyn::throw_http 409 "Paid already" }
                return "[::lyn::env::get LYN_SERVICE_NAME gateway] charged $cents for [dict get [::lyn::auth::user] name] [dict exists [::lyn::auth::user] api_token]"
            }

            # @Server
            proc local {} { return "here: [::lyn::env::get LYN_SERVICE_NAME gateway]" }

            # @Server
            proc through {} { return "via [charge 7]" }

            proc Home {} {
                set a [state ""]
                return (<button onClick={() => { $a = charge(5); $a = local(); $a = through(); }}>{$a}</button>)
            }
        }]]
        set probe [socket -server {apply {{args} {}}} -myaddr 127.0.0.1 0]
        set port [lindex [fconfigure $probe -sockname] 2]
        close $probe
        set secret [string repeat s3 16]
        set node [open "|[list env LYN_SERVICE_NAME=billing LYN_SERVICE_SECRET=$secret [info nameofexecutable] [file join [::lyn::root_dir] bin lynt] serve $dir --port=$port] 2>@1" r]
        set url "http://127.0.0.1:$port"
        until 10000 {::lyntest::listening $port}

        clean_slate
        ::lyn::env::set_var LYN_SERVICE_SECRET $secret
        ::lyn::env::set_var LYN_SERVICE_MAP "billing=http://127.0.0.1:1,$url"
        set app [::lyn::app::new [dict create project [::lyn::project::new $dir]]]
        set t [::lyn::testing::tester_new $app]
        set rc [catch {
            assert_eq [dict get [::lyn::testing::rpc $t charge [list [::lyn::json::jint 5]]] status] 401
            ::lyn::testing::acting_as $t {id 3 name Maya api_token s3cret}
            foreach _ {1 2} {
                assert_eq [dict get [rpc_json [::lyn::testing::rpc $t charge [list [::lyn::json::jint 5]]]] result] "billing charged 5 for Maya 0"
            }
            assert_eq [dict get [rpc_json [::lyn::testing::rpc $t local]] result] "here: gateway"
            assert_eq [dict get [rpc_json [::lyn::testing::rpc $t through]] result] "via billing charged 7 for Maya 0"
            set bad [::lyn::testing::rpc $t charge [list [::lyn::json::jint -5]]]
            assert_eq [list [dict get $bad status] [dict get [rpc_json $bad] data errors cents]] {422 {{must be positive}}}
            foreach {cents status words} {0 422 "Nothing to pay" 409 409 "Paid already"} {
                set no [::lyn::testing::rpc $t charge [list [::lyn::json::jint $cents]]]
                assert_eq [list [dict get $no status] [dict get [rpc_json $no] error]] [list $status $words]
            }

            # Straight to the service: refused, whatever is asked
            set body {{"fn":"charge","args":[5]}}
            set plain {Content-Type application/json X-Lyn-Rpc 1}
            assert_eq [dict get [::lyn::outbound::request POST $url/_lyn/rpc $plain $body 5000 1] status] 401
            assert_eq [dict get [::lyn::outbound::request GET $url/ {} "" 5000 1] status] 404
            set signed [concat $plain [::lyn::mesh::sign_request gateway POST /_lyn/rpc $body hmac 0 billing]]
            assert_eq [dict get [::lyn::outbound::request POST $url/_lyn/rpc $signed $body 5000 1] status] 401 "signed, without a user"
            assert_true {[string match "*refused*" [dict get [::lyn::outbound::request POST $url/_lyn/rpc $signed $body 5000 1] body]]} "the same call again"
            set body {{"fn":"local","args":[]}}
            set signed [concat $plain [::lyn::mesh::sign_request gateway POST /_lyn/rpc $body hmac 0 billing]]
            assert_eq [dict get [::lyn::outbound::request POST $url/_lyn/rpc $signed $body 5000 1] status] 404 "not a function of this service"
        } err opts]
        exec kill [pid $node]
        catch {close $node}
        # Nobody there any more
        set ::lyn::app::log_errors 0
        set gone [::lyn::testing::rpc $t charge [list [::lyn::json::jint 5]]]
        set ::lyn::app::log_errors 1
        ::lyn::env::reset
        ::lyn::mesh::reset
        clean_slate
        file delete -force $dir
        if {$rc} { return -options $opts $err }
        assert_eq [dict get $gone status] 502
        assert_true {[string first 127.0.0.1 [dict get $gone body]] < 0} "addresses stay inside"
    }

    test_case "Services: a weak secret, or none, stops the start" {
        ::lyn::mesh::reset
        set dir [make_project {ui/pages/index.lynt {proc Home {} { return (<p>x</p>) }}}]
        foreach {k v want} {LYN_SERVICE_SECRET short "at least 32" LYN_SERVICE_MAP billing=http://127.0.0.1:1 LYN_SERVICE_SECRET} {
            ::lyn::env::reset
            ::lyn::env::set_var $k $v
            assert_throws {::lyn::app::new [dict create project [::lyn::project::new $dir]]} $want
            ::lyn::mesh::reset
        }
        ::lyn::env::reset
        file delete -force $dir
    }

    test_case "lynt: serves a project from any folder, through a link and with a space in the path, its runtime included" {
        set dir [make_temp_dir "any where"]
        file copy [file join [::lyn::root_dir] examples site] [file join $dir "my site"]
        file link -symbolic [file join $dir lynt] [file join [::lyn::root_dir] bin lynt]
        file link -symbolic [file join $dir again] lynt
        set here [pwd]
        cd $dir
        set rc [catch {
            with_server "my site" {
                assert_contains [exec curl -s -i $url/_lyn/lyn.js] "200 OK"
                assert_true {[string length [exec curl -s $url/_lyn/lyn.js]] > 10000} "the runtime"
            } ./again
        } err opts]
        cd $here
        file delete -force $dir
        return -options $opts $err
    }

    test_case "Services: a function that answers 503 has run and isn't sent to the next address; a proxy's 503 is" {
        ::lyn::mesh::configure_hmac [string repeat s3 16]
        set ::lyn::mesh::services {billing {http://127.0.0.1:1 http://127.0.0.1:2}}
        set ::lyn::mesh::turn {}
        set ::lyntest::asked 0
        set ::lyn::mesh::client {apply {{method url headers body} {
            incr ::lyntest::asked
            return [dict create status 503 headers {} body $::lyntest::answer]
        }}}
        set ::lyn::app::log_errors 0
        set seen {}
        set rc [catch {
            foreach ::lyntest::answer [list {{"ok":false,"error":"Closed today"}} {<h1>no server</h1>}] {
                set ::lyntest::asked 0
                catch { ::lyn::mesh::call billing charge {} } err opts
                lappend seen [list $::lyntest::asked [lindex [dict get $opts -errorcode] 1] $err]
            }
        } err opts]
        if {!$rc} {
            assert_eq $seen {{1 503 {Closed today}} {2 502 {Service 'billing' didn't answer}}}
            # What isn't an answer of a service is this side's fault, not the visitor's
            set ::lyn::mesh::client {apply {{method url headers body} {
                incr ::lyntest::asked
                return [dict create status $::lyntest::status headers {} body $::lyntest::answer]
            }}}
            foreach {::lyntest::status answers} {200 {<h1>hello</h1> {} 5 {[1]} null {{"result":1}} {{"ok":"true","result":1}}} 404 {<h1>nothing</h1> 5 {["here"]}} 503 {null {"later"}}} {
                foreach ::lyntest::answer $answers {
                    set ::lyntest::asked 0
                    catch { ::lyn::mesh::call billing charge {} } why how
                    lappend others $::lyntest::status [list $::lyntest::asked [lrange [dict get $how -errorcode] 0 1] $why]
                }
            }
            # (each once; a 503 that isn't the function's comes from a proxy without a service behind it, so the next address is asked)
            set no {{LYN_HTTP 502} {Service 'billing' didn't answer}}
            set rc [catch {foreach {status said} $others { assert_eq $said [linsert $no 0 [expr {$status == 503 ? 2 : 1}]] $status }} err opts]
        }
        set ::lyn::app::log_errors 1
        ::lyn::mesh::reset
        return -options $opts $err
    }
}
