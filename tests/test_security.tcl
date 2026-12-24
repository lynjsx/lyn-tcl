# tests/test_security.tcl — Complete H-01 through H-31 Security Verification

namespace eval ::lyntest {
    test_case "H-01/H-02/H-03: Env secret masking, 32-byte secret check, 0600 perms & Studio prod guard" {
        ::lyn::env::reset
        ::lyn::env::set_var APP_KEY "short"
        assert_throws {::lyn::env::check_secret "short" APP_KEY} "32"
        set strong [::lyn::crypto::random_hex 32]
        ::lyn::env::set_var APP_KEY $strong
        ::lyn::env::check_secret $strong APP_KEY
        lassign [make_app [list .env "APP_KEY=$strong\nAPP_NAME=Shop\n" ui/pages/index.lynt {proc Home {} { return (<p>x</p>) }}]] shop t
        ::lyn::app::enable_studio $shop
        set shown [::lyn::testing::get $t /_lyn/studio/api/overview {X-Lyn-Studio 1}]
        assert_eq [dict get $shown status] 200
        assert_contains [dict get $shown body] APP_KEY
        assert_not_contains [dict get $shown body] [string range $strong 0 12] "secret must be masked"

        set tmpd [make_temp_dir sec_env]
        set privFile [file join $tmpd .env]
        ::lyn::env::write_private_file $privFile "APP_KEY=${strong}\n"
        assert_eq [string range [file attributes $privFile -permissions] end-2 end] 600 "private file permissions"
        file delete -force $tmpd

        # Studio blocked in production and from non-loopback peer
        ::lyn::env::set_var APP_ENV production
        set st [::lyn::studio::new dummyApp ""]
        set reqLocal [::lyn::http::request_new GET "/_lyn/studio" {Host 127.0.0.1:8080} "" "127.0.0.1"]
        set resProd [::lyn::studio::handle $st $reqLocal]
        assert_eq [dict get $resProd status] 403 "Studio must refuse access in production"

        ::lyn::env::set_var APP_ENV development
        set reqRemote [::lyn::http::request_new GET "/_lyn/studio" {Host 127.0.0.1:8080} "" "203.0.113.42"]
        set resRemote [::lyn::studio::handle $st $reqRemote]
        assert_eq [dict get $resRemote status] 403 "Studio must block non-loopback IP"
    }

    test_case "H-05: SecurityHeaders CSP + HTTPS-only HSTS + CORS fail-closed wildcard+credentials" {
        set appReqHttp [::lyn::http::request_new GET "/" {Host localhost} "" "127.0.0.1"]
        set resHttp [::lyn::middleware::security_headers_mw [dict create csp "default-src 'self'"] $appReqHttp [list apply {{r} { ::lyn::http::response_text "ok" }}]]
        assert_eq [::lyn::http::get_header $resHttp X-Content-Type-Options ""] "nosniff" "nosniff header"
        assert_contains [::lyn::http::get_header $resHttp Content-Security-Policy ""] "default-src 'self'" "CSP header"
        assert_eq [::lyn::http::get_header $resHttp Strict-Transport-Security ""] "" "HSTS must NOT be sent on plain HTTP"

        set appReqHttps [::lyn::http::request_new GET "/" {Host example.com X-Forwarded-Proto https} "" "127.0.0.1"]
        dict set appReqHttps isSecure 1
        set resHttps [::lyn::middleware::security_headers_mw [dict create] $appReqHttps [list apply {{r} { ::lyn::http::response_text "ok" }}]]
        assert_contains [::lyn::http::get_header $resHttps Strict-Transport-Security ""] "max-age=" "HSTS sent on HTTPS"

        # CORS fail-closed when wildcard + credentials requested (throws configuration error)
        set corsReq [::lyn::http::request_new GET "/" {Host localhost Origin https://evil.com}]
        assert_throws {::lyn::middleware::cors_mw [dict create origins {*} credentials 1] $corsReq [list apply {{r} { ::lyn::http::response_text "ok" }}]} "credentials"
    }

    test_case "H-06/H-07/H-24: JSON maxDepth=64, Multipart 64-part cap, RPC transport checks & strict typing" {
        set deep "[string repeat {[} 70]1[string repeat {]} 70]"
        assert_throws {::lyn::json::parse $deep 64} "depth"

        set bnd "B123"
        set mp ""
        for {set i 0} {$i < 70} {incr i} {
            append mp "--${bnd}\r\nContent-Disposition: form-data; name=\"f${i}\"\r\n\r\nv\r\n"
        }
        append mp "--${bnd}--\r\n"
        assert_throws {::lyn::http::parse_multipart $mp $bnd} "part"

        ::lyn::rpc::reset
        ::lyn::rpc::register add_nums [dict create \
            params [list [dict create name a type int] [dict create name b type int]] \
            handler [list apply {{args req} {
                set a [::lyn::json::unwrap [lindex $args 0]]
                set b [::lyn::json::unwrap [lindex $args 1]]
                return [::lyn::json::jint [expr {$a + $b}]]
            }}]]

        assert_eq [dict get [::lyn::rpc::handle [::lyn::http::request_new GET "/_lyn/rpc" {Host 127.0.0.1}]] status] 405
        assert_eq [dict get [::lyn::rpc::handle [::lyn::http::request_new POST "/_lyn/rpc" {Host 127.0.0.1 Content-Type text/plain X-Lyn-Rpc 1} "{}"]] status] 415
        assert_eq [dict get [::lyn::rpc::handle [::lyn::http::request_new POST "/_lyn/rpc" {Host 127.0.0.1 Content-Type application/json} {{"fn":"add_nums","args":[1,2]}}]] status] 403
        assert_eq [dict get [::lyn::rpc::handle [::lyn::http::request_new POST "/_lyn/rpc" {Host 127.0.0.1 Content-Type application/json X-Lyn-Rpc 1 Sec-Fetch-Site cross-site} {{"fn":"add_nums","args":[1,2]}}]] status] 403
        assert_eq [dict get [::lyn::rpc::handle [::lyn::http::request_new POST "/_lyn/rpc" {Host 127.0.0.1 Content-Type application/json X-Lyn-Rpc 1} {{"fn":"add_nums","args":["5",2]}}]] status] 400

        set rGood [::lyn::rpc::handle [::lyn::http::request_new POST "/_lyn/rpc" {Host 127.0.0.1 Content-Type application/json X-Lyn-Rpc 1} {{"fn":"add_nums","args":[5,7]}}]]
        assert_eq [dict get $rGood status] 200 "Valid typed RPC must succeed"
        assert_contains [dict get $rGood body] "\"result\":12"
    }

    test_case "H-08/H-09/H-10: Header CRLF block, open-redirect guard & hardened static file traversal/dotfile/symlink" {
        assert_throws {::lyn::html::check_header "X-Test" "ok\r\nEvil: 1"} "CR/LF"
        assert_true {[::lyn::html::is_safe_redirect "/dashboard"]}
        assert_true {![::lyn::html::is_safe_redirect "//evil.com"]}
        assert_true {![::lyn::html::is_safe_redirect "https://evil.com/phish"]}
        assert_throws {::lyn::http::response_redirect "https://evil.com" 302 0} "redirect"
        # Browsers take tabs and line ends out of an address, and read \ as /: each of these is //evil.example for them
        foreach to [list "/\t/evil.example" "/\n/evil.example" "/\r/evil.example" "/\r\n/evil.example" "/\\evil.example" "/\t\\evil.example" "\t//evil.example" "\\\\evil.example" \
            " //evil.example" "\x00//evil.example" "/ok\\..\\evil" "" "evil.example" "javascript:alert(1)"] {
            assert_true {![::lyn::html::is_safe_redirect $to]} [::lyn::html::url_encode $to]
            assert_throws {::lyn::http::response_redirect $to} "redirect"
        }

        set tmpd [make_temp_dir static_sec]
        set pub [file join $tmpd public]
        file mkdir $pub
        set fh [open [file join $pub ok.css] w]; puts $fh "body{}"; close $fh
        set fh [open [file join $pub .env] w]; puts $fh "SECRET=1"; close $fh
        set fh [open [file join $tmpd outside.txt] w]; puts $fh "secret"; close $fh
        catch {file link -symbolic [file join $pub escape.txt] [file join $tmpd outside.txt]}

        set rOk [::lyn::server::serve_static_file "/ok.css" $pub 0]
        assert_eq [dict get $rOk status] 200 "Normal CSS serves 200"
        set rTrav [::lyn::server::serve_static_file "/%252e%252e/outside.txt" $pub 0]
        assert_true {$rTrav eq "" || [dict get $rTrav status] >= 400} "Double-encoded traversal blocked"
        set rDot [::lyn::server::serve_static_file "/.env" $pub 0]
        assert_true {$rDot eq "" || [dict get $rDot status] >= 400} "Dotfile blocked"
        if {[file exists [file join $pub escape.txt]]} {
            set rSym [::lyn::server::serve_static_file "/escape.txt" $pub 0]
            assert_true {$rSym eq "" || [dict get $rSym status] >= 400} "Symlink escape blocked"
        }
        file delete -force $tmpd
    }

    test_case "H-11..H-17: Session fixation rotation, RateLimiter, fail-closed Gates, PBKDF2, OAuth PKCE S256 & JWT revocation" {
        ::lyn::session::reset
        ::lyn::session::start [::lyn::http::request_new GET "/" {Host localhost}]
        set oldId [::lyn::session::id]
        ::lyn::session::put user_id 42
        ::lyn::session::regenerate [::lyn::http::request_new GET "/" {Host localhost}]
        set newId [::lyn::session::id]
        assert_true {$oldId ne $newId} "Session ID must rotate"
        assert_true {![::lyn::session::exists $oldId]} "Old session ID must be purged"
        assert_eq [::lyn::session::get user_id] "42"

        ::lyn::ratelimit::reset
        set h1 [::lyn::ratelimit::hit "ip:1.2.3.4" 2 60]
        set h2 [::lyn::ratelimit::hit "ip:1.2.3.4" 2 60]
        set h3 [::lyn::ratelimit::hit "ip:1.2.3.4" 2 60]
        assert_eq [dict get $h1 allowed] 1
        assert_eq [dict get $h2 allowed] 1
        assert_eq [dict get $h3 allowed] 0 "3rd hit must be rate-limited"

        ::lyn::auth::reset
        assert_eq [::lyn::auth::can "undefined_gate"] 0 "Undefined gate must deny by default"

        assert_true {[::lyn::crypto::constant_time_eq "abc123" "abc123"]}
        assert_true {![::lyn::crypto::constant_time_eq "abc123" "abc124"]}
        set hsh [::lyn::crypto::password_hash "s3cr3tPass!" 10000]
        assert_true {[::lyn::crypto::password_verify "s3cr3tPass!" $hsh]}
        assert_true {![::lyn::crypto::password_verify "wrong" $hsh]}

        set ver [::lyn::oauth::generate_verifier]
        set chal [::lyn::oauth::code_challenge $ver]
        assert_true {[string length $ver] >= 43}
        assert_true {[string length $chal] >= 40}
        set authReq [::lyn::oauth::begin_authorize google cid "https://app/cb" "https://accounts.google.com/o/oauth2/v2/auth"]
        assert_contains [dict get $authReq url] "code_challenge_method=S256"
        assert_true {[::lyn::oauth::verify_state google [dict get $authReq state]] ne ""}
        assert_throws {::lyn::oauth::verify_state google "tampered-state"} "state"

        set sec [::lyn::crypto::random_hex 32]
        set tok [::lyn::auth::issue_token [dict create sub 99 role admin] 300 access $sec]
        set claims [::lyn::auth::verify_token $tok access 1 $sec]
        assert_eq [dict get $claims sub] 99
        assert_throws {::lyn::auth::verify_token "${tok}tamper" access 1 $sec} "signature"
        ::lyn::auth::revoke_token [dict get $claims jti]
        assert_throws {::lyn::auth::verify_token $tok access 1 $sec} "revoked"
        set tok2 [::lyn::auth::issue_token [dict create sub 99] 300 access $sec]
        ::lyn::auth::revoke_user_tokens 99
        assert_throws {::lyn::auth::verify_token $tok2 access 1 $sec} "revoked"
    }

    test_case "H-17: a revoked token stays revoked in another process, after a restart and when the list can't be read" {
        set dir [make_temp_dir "sec revoked's"]
        set file [file join $dir app.sqlite]
        set key [::lyn::crypto::random_hex 32]
        set tokens [dict create]
        foreach {name claims} {one {sub 7} two {sub 7} other {sub 8} mail {email a@b.example}} { dict set tokens $name [::lyn::auth::issue_token $claims 300 access $key] }
        # Another process of the app, from nothing: it says whether each token is good, and does what it is told first
        set ask [list apply {{file key tokens root {first {}}} {
            set script "source [list $root/lib/lyn/lyn.tcl]
                ::lyn::db::connect [list sqlite:$file]
                $first
                foreach t [list [dict values $tokens]] { puts -nonewline \[expr {\[catch {::lyn::auth::verify_token \$t access 1 $key} why] ? {no } : {yes }}] }"
            return [string trim [exec [info nameofexecutable] << $script 2>/dev/null]]
        }} $file $key $tokens [::lyn::root_dir]]
        set jti [apply {{t key} { dict get [::lyn::auth::verify_token $t access 0 $key] jti }} [dict get $tokens one] $key]
        proc ::lyntest::which_are_good {tokens key} {
            set out [list]
            foreach t [dict values $tokens] { lappend out [expr {[catch {::lyn::auth::verify_token $t access 1 $key}] ? "no" : "yes"}] }
            return $out
        }

        ::lyn::auth::reset
        ::lyn::db::connect sqlite:$file
        assert_eq [{*}$ask] "yes yes yes yes"
        assert_true [expr {![file exists $file-revoked]}] "asking makes no file"
        # In a transaction that is taken back, as when a page fails after the sign-out
        ::lyn::db::execute BEGIN
        ::lyn::auth::revoke_token $jti
        ::lyn::db::execute ROLLBACK
        assert_eq [::lyntest::which_are_good $tokens $key] "no yes yes yes"
        assert_eq [{*}$ask] "no yes yes yes" "another process"
        assert_eq [string range [file attributes $file-revoked -permissions] end-2 end] 600
        assert_eq [glob -tails -directory $dir app.sqlite-revoked*] app.sqlite-revoked "nothing beside it"
        # Revoked there: here at once
        assert_eq [{*}$ask {::lyn::auth::revoke_user_tokens 7}] "no no yes yes"
        assert_eq [::lyntest::which_are_good $tokens $key] "no no yes yes"
        # Several at once lose none, whoever of them makes the list (more than once: they have to meet while it is made)
        foreach round {1 2 3 4 5 6} {
            set running [list]
            foreach p {1 2 3 4} {
                set script "source [list [::lyn::root_dir]/lib/lyn/lyn.tcl]
                    ::lyn::auth::configure -revocationFile [list $dir/many$round]
                    for {set i 0} {\$i < 25} {incr i} { ::lyn::auth::revoke_token $p-\$i }"
                lappend running [open |[list [info nameofexecutable] << $script 2>@1] r]
            }
            foreach ch $running { set said [read $ch]; close $ch; assert_eq $said "" }
            ::lyn::auth::configure -revocationFile $dir/many$round
            set found 0
            foreach p {1 2 3 4} { for {set i 0} {$i < 25} {incr i} { if {[::lyn::auth::_revoked jti:$p-$i] ne ""} { incr found } } }
            assert_eq $found 100
        }
        # A name of the list goes while it is open: macOS's SQLite gives the file up, and it is done again
        file link -hard $dir/second $dir/many6
        set times 0
        assert_eq [::lyn::auth::_with_revocations $dir/many6 {
            incr times
            $list eval {BEGIN IMMEDIATE}
            if {$times == 1} { file delete $dir/second; after 100 }
            $list eval {INSERT INTO revoked VALUES ('jti:again', 1)}
            $list eval COMMIT
            $list onecolumn {SELECT COUNT(*) FROM revoked WHERE name = 'jti:again'}
        }] 1
        assert_true [expr {$times <= 2}]
        # What has expired goes, what goes for a user stays
        ::lyn::auth::revoke_user_tokens u
        ::lyn::auth::revoke_token old 5
        ::lyn::auth::revoke_token new
        assert_eq [list [::lyn::auth::_revoked jti:old] [expr {[::lyn::auth::_revoked jti:new] ne ""}] [expr {[::lyn::auth::_revoked user:u] ne ""}]] {{} 1 1}
        ::lyn::auth::configure -revocationFile ""

        # A list that is there and can't be read refuses all that could be in it, and isn't replaced
        set whole [apply {f { set ch [open $f rb]; set b [read $ch]; close $ch; return $b }} $file-revoked]
        foreach {what bytes} [list empty "" text "revoked tokens" half [string range $whole 0 4999] "without its table" table folder folder unreadable $whole] {
            file delete -force $file-revoked
            if {$what eq "folder"} { file mkdir $file-revoked } elseif {$what eq "without its table"} {
                sqlite3 other $file-revoked; other eval {CREATE TABLE x (a)}; other close
            } else { set ch [open $file-revoked wb]; puts -nonewline $ch $bytes; close $ch }
            if {$what eq "unreadable"} { file attributes $file-revoked -permissions 0; if {![catch {close [open $file-revoked]}]} continue }
            assert_eq [::lyntest::which_are_good $tokens $key] "no no no no" $what
            assert_eq [{*}$ask] "no no no no" "$what, another process"
            assert_throws {::lyn::auth::revoke_token $jti} "wasn't revoked"
            # (who signs out hears of it, and is signed out in the browser all the same)
            ::lyn::session::start [::lyn::http::request_new GET / {Host a.example}]
            ::lyn::auth::login {id 7 name Ann}
            set ::lyn::auth::active_jti $jti
            assert_eq [dict get [::lyn::auth::user] id] 7
            assert_throws {::lyn::auth::logout} "wasn't revoked"
            assert_eq [::lyn::auth::user] ""
            assert_eq [::lyntest::which_are_good $tokens $key] "no no no no" "$what stays"
        }
        file delete -force $file-revoked
        assert_eq [::lyntest::which_are_good $tokens $key] "yes yes yes yes" "without a list nothing is revoked"
        # An app without a database file: this process only
        foreach db {"" sqlite::memory:} {
            ::lyn::auth::reset
            ::lyn::db::reset
            if {$db ne ""} { ::lyn::db::connect $db }
            ::lyn::auth::revoke_token $jti
            assert_eq [::lyntest::which_are_good $tokens $key] "no yes yes yes" "database '$db'"
        }
        rename ::lyntest::which_are_good ""
        ::lyn::auth::reset
        file delete -force $dir
    }

    test_case "H-18: ServiceMesh HMAC + Ed25519 signing, replay protection & hop cap" {
        ::lyn::mesh::reset
        set sec [::lyn::crypto::random_hex 32]
        ::lyn::mesh::configure_hmac $sec
        set hdrs [::lyn::mesh::sign_request billing POST "/internal/charge" {{"amt":10}} hmac 1]
        lassign [::lyn::mesh::verify_request $hdrs POST "/internal/charge" {{"amt":10}}] ok msg
        assert_eq $ok 1 "Valid HMAC request verified"
        lassign [::lyn::mesh::verify_request $hdrs POST "/internal/charge" {{"amt":10}}] ok2 msg2
        assert_eq $ok2 0 "Replay nonce must be rejected"
        assert_contains [string tolower $msg2] "replay"

        # Hop cap exceeded at sign time (H-18)
        assert_throws {::lyn::mesh::sign_request billing POST "/x" "" hmac 99} "hop"

        # Ed25519 asymmetric verification
        set kp [::lyn::crypto::ed25519_keygen]
        ::lyn::mesh::configure_ed25519 orders [dict get $kp privatePem] [dict get $kp publicPem]
        set ehdrs [::lyn::mesh::sign_request orders POST "/internal/ship" {{"id":7}} ed25519 0]
        lassign [::lyn::mesh::verify_request $ehdrs POST "/internal/ship" {{"id":7}}] eok emsg
        assert_eq $eok 1 "Valid Ed25519 request verified: $emsg"
    }

    test_case "H-21/H-22/H-23/H-25/H-27/H-28/H-29/H-30/H-31: SQL allowlist, ORM mass-assign, Validator, JSX XSS, HTML-safe JSON, Mail CRLF, MIME sniffer, S3 SigV4 & SSRF" {
        assert_throws {::lyn::db::quote_ident "users; DROP TABLE users--"} "identifier"
        assert_throws {::lyn::db::qb_where [::lyn::db::qb users] id "UNION SELECT" 1} "operator"

        set vres [::lyn::validator::validate [dict create name "Alice" role "superadmin" age 28] [dict create name "required|string|min:2" age "integer|min:18"]]
        assert_eq [dict get $vres name] "Alice"
        assert_true {![dict exists $vres role]} "Unvalidated key 'role' must be stripped"
        assert_throws {::lyn::validator::validate [dict create x 1] [dict create x "bogus_rule"]} "Unknown"

        assert_throws {::lyn::jsx::parse {<a href="javascript:alert(1)">x</a>} 0 test.lynt 1} "unsafe URL scheme"
        assert_throws {::lyn::jsx::parse {<button onClick="alert(1)">x</button>} 0 test.lynt 1} "onClick"
        assert_throws {::lyn::jsx::parse {<input bind:value={$x} />} 0 test.lynt 1} "There is no bind:value: write value={\$x} and onInput"
        assert_throws {::lyn::jsx::parse {<iframe srcdoc="<script>1</script>" />} 0 test.lynt 1} "srcdoc"
        assert_throws {::lyn::jsx::parse {<div><script>alert(1)</script></div>} 0 test.lynt 1} "script"
        assert_throws {::lyn::jsx::parse {<div>{eval("1")}</div>} 0 test.lynt 1} "eval"

        set jHtml [::lyn::json::encode [::lyn::json::obj s [::lyn::json::jstr "</script><b>&</b>"]] 1]
        assert_not_contains $jHtml "</script>"
        assert_contains $jHtml "\\u003c"

        ::lyn::mailer::fake
        assert_throws {::lyn::mailer::send [dict create to "a@b.com\r\nBcc: evil@x.com" subject "Hi" text "Body"]} "H-28"

        set pngBytes "\x89PNG\r\n\x1a\n00000000"
        set fPng [::lyn::upload::new file photo.png image/png $pngBytes]
        assert_eq [dict get $fPng sniffedMime] "image/png"
        set fSvg [::lyn::upload::new file fake.png image/png "<svg onload=\"alert(1)\"></svg>"]
        assert_throws {::lyn::upload::validate $fSvg -allowedMimes {image/*}} "svg"

        # A name of 400,000 characters costs no time (it took minutes when it was cut one character at a time)
        set started [clock milliseconds]
        foreach long [list [string repeat a 400000] [string repeat . 400000]a [string repeat / 400000]a a[string repeat " " 400000]b] {
            set body "--XX\r\nContent-Disposition: form-data; name=\"f\"; filename=\"$long\"\r\n\r\nx\r\n--XX--\r\n"
            lassign [::lyn::http::parse_multipart $body XX] fields files
            assert_true [expr {[string length [dict get $files f name]] <= 200}]
        }
        assert_true [expr {[clock milliseconds] - $started < 5000}]
        assert_eq [::lyn::upload::safe_name [string repeat \u20ac 300]] [string repeat \u20ac 66]

        ::lyn::storage::reset
        ::lyn::storage::register_s3 media my-bucket us-east-1 AKIAIOSFODNN7EXAMPLE wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY
        set s3url [::lyn::storage::temporary_url "docs/report.pdf" 600 media]
        assert_contains $s3url "X-Amz-Algorithm=AWS4-HMAC-SHA256"
        assert_contains $s3url "X-Amz-Signature="

        assert_throws {::lyn::outbound::validate_url "http://169.254.169.254/latest/meta-data/"} "private"
        assert_throws {::lyn::outbound::validate_url "http://127.0.0.1:8080/secret"} "private"
    }
}
