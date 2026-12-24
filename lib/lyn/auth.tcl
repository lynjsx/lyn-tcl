# lib/lyn/auth.tcl — Session (H-11), RateLimiter (H-12), Auth/Gates/JWT (H-13/H-14/H-16/H-17) & OAuth PKCE S256 (H-15)

namespace eval ::lyn::session {
    variable cookie_name "lyn_session"
    variable store [dict create]
    variable active_id ""
    variable pending_set_cookie ""
    variable force_secure ""
    variable req_secure 0
    variable lifetime 43200      ;# seconds without a request before a session ends
    variable max_sessions 20000
    variable last_sweep 0

    proc reset {} {
        variable store [dict create]
        variable active_id ""
        variable pending_set_cookie ""
        variable force_secure ""
        variable req_secure 0
        variable lifetime 43200
        variable max_sessions 20000
        variable last_sweep 0
    }

    proc configure_secure {val} {
        variable force_secure
        set force_secure $val
    }

    proc configure {args} {
        variable lifetime; variable max_sessions
        foreach {k v} $args {
            switch -- $k {
                -lifetime { set lifetime $v }
                -maxSessions { set max_sessions $v }
                -secure { configure_secure $v }
                default { return -code error "Unknown session option '$k'" }
            }
        }
    }

    proc is_secure {{req ""}} {
        variable force_secure
        if {$force_secure ne ""} { return [expr {$force_secure ? 1 : 0}] }
        if {$req ne "" && [::lyn::http::is_secure $req]} { return 1 }
        return [::lyn::env::is_production]
    }

    # Binds the request's session, if its cookie names a live one. A visitor without a
    # session gets one at the first write, so plain page views store nothing.
    proc start {req} {
        variable cookie_name; variable store; variable active_id; variable pending_set_cookie
        variable req_secure; variable lifetime
        set pending_set_cookie ""
        set active_id ""
        set req_secure [is_secure $req]
        set now [clock seconds]
        sweep $now
        set sid [::lyn::http::cookie $req $cookie_name ""]
        if {$sid ne "" && [regexp {^[0-9a-f]{32,128}$} $sid] && [dict exists $store $sid]} {
            if {[dict get $store $sid _seen] + $lifetime < $now} {
                dict unset store $sid
            } else {
                dict set store $sid _seen $now
                set active_id $sid
            }
        }
        return $active_id
    }

    # Ends the request's hold on its session; what runs next starts without one.
    proc finish {} {
        variable active_id ""
        variable pending_set_cookie ""
        variable req_secure 0
    }

    proc sweep {{now ""}} {
        variable store; variable lifetime; variable last_sweep; variable max_sessions
        if {$now eq ""} { set now [clock seconds] }
        if {$now - $last_sweep < 60 && [dict size $store] < $max_sessions} { return }
        set last_sweep $now
        set keep [dict create]
        dict for {sid s} $store {
            if {[dict get $s _seen] + $lifetime >= $now} { dict set keep $sid $s }
        }
        set store $keep
        if {[dict size $store] < $max_sessions} { return }
        # Still full: drop the longest idle tenth, sessions holding no data first
        set order [list]
        dict for {sid s} $store {
            lappend order [list [expr {[dict size [dict get $s _data]] > 0}] [dict get $s _seen] $sid]
        }
        set drop [expr {max(1, $max_sessions / 10)}]
        foreach e [lrange [lsort -integer -index 0 [lsort -integer -index 1 $order]] 0 [expr {$drop - 1}]] {
            dict unset store [lindex $e 2]
        }
    }

    proc _new_record {{data {}} {flash {}}} {
        return [dict create _csrf [::lyn::crypto::random_hex 32] _data $data _flash $flash _seen [clock seconds]]
    }

    proc _set_cookie {sid} {
        variable cookie_name; variable pending_set_cookie; variable req_secure
        set pending_set_cookie "${cookie_name}=${sid}; Path=/; HttpOnly; SameSite=Lax[expr {$req_secure ? {; Secure} : {}}]"
    }

    proc _ensure {} {
        variable active_id; variable store; variable max_sessions
        if {[is_active]} { return }
        if {[dict size $store] >= $max_sessions} { sweep }
        set active_id [::lyn::crypto::random_hex 32]
        dict set store $active_id [_new_record]
        _set_cookie $active_id
    }

    proc is_active {} {
        variable active_id; variable store
        return [expr {$active_id ne "" && [dict exists $store $active_id]}]
    }

    proc id {} {
        _ensure
        variable active_id
        return $active_id
    }

    proc put {key val} {
        _ensure
        variable store
        variable active_id
        dict set store $active_id _data $key $val
    }

    proc get {key {default ""}} {
        variable store
        variable active_id
        if {[is_active] && [dict exists $store $active_id _data $key]} {
            return [dict get $store $active_id _data $key]
        }
        return $default
    }

    proc has {key} {
        variable store
        variable active_id
        return [expr {[is_active] && [dict exists $store $active_id _data $key]}]
    }

    proc forget {key} {
        variable store
        variable active_id
        if {[has $key]} {
            set d [dict get $store $active_id _data]
            dict unset d $key
            dict set store $active_id _data $d
        }
    }

    proc flash {key val} {
        _ensure
        variable store
        variable active_id
        dict set store $active_id _flash $key $val
    }

    proc pull_flash {key {default ""}} {
        variable store
        variable active_id
        if {[is_active] && [dict exists $store $active_id _flash $key]} {
            set v [dict get $store $active_id _flash $key]
            set f [dict get $store $active_id _flash]
            dict unset f $key
            dict set store $active_id _flash $f
            return $v
        }
        return $default
    }

    proc csrf_token {} {
        _ensure
        variable store
        variable active_id
        return [dict get $store $active_id _csrf]
    }

    proc verify_csrf {candidate} {
        if {$candidate eq "" || ![is_active]} { return 0 }
        return [::lyn::crypto::constant_time_eq [csrf_token] $candidate]
    }

    # H-11: Rotate session ID & CSRF token on privilege elevation (prevents session fixation)
    proc regenerate {{req ""}} {
        variable store; variable active_id; variable req_secure
        if {$req ne ""} { set req_secure [is_secure $req] }
        set data [dict create]; set flash [dict create]
        if {[is_active]} {
            set data [dict get $store $active_id _data]
            set flash [dict get $store $active_id _flash]
            dict unset store $active_id
        }
        set active_id ""
        sweep
        set active_id [::lyn::crypto::random_hex 32]
        dict set store $active_id [_new_record $data $flash]
        _set_cookie $active_id
        return $active_id
    }

    proc invalidate {{req ""}} {
        variable store; variable active_id; variable cookie_name; variable pending_set_cookie; variable req_secure
        if {$req ne ""} { set req_secure [is_secure $req] }
        if {$active_id ne ""} { dict unset store $active_id }
        set active_id ""
        set pending_set_cookie "${cookie_name}=; Path=/; Max-Age=0; HttpOnly; SameSite=Lax[expr {$req_secure ? {; Secure} : {}}]"
    }

    proc exists {sid} {
        variable store
        return [dict exists $store $sid]
    }

    proc count {} {
        variable store
        return [dict size $store]
    }

    proc apply_pending_cookie {res} {
        variable pending_set_cookie
        if {$pending_set_cookie ne ""} {
            set res [::lyn::http::with_header $res "Set-Cookie" $pending_set_cookie]
            set pending_set_cookie ""
        }
        return $res
    }
}

namespace eval ::lyn::ratelimit {
    variable buckets [dict create]   ;# key -> {windowSeconds hits}
    variable max_buckets 50000
    variable last_sweep 0

    proc reset {} {
        variable buckets [dict create]
        variable last_sweep 0
    }

    proc sweep {now} {
        variable buckets; variable last_sweep; variable max_buckets
        if {$now - $last_sweep < 60 && [dict size $buckets] < $max_buckets} { return }
        set last_sweep $now
        set keep [dict create]
        dict for {k b} $buckets {
            if {[lindex $b 1 end] + [lindex $b 0] > $now} { dict set keep $k $b }
        }
        set over [expr {[dict size $keep] - $max_buckets + 1}]
        if {$over > 0} {
            # dicts keep their insertion order, and hit re-inserts: the first keys are the longest idle
            foreach k [lrange [dict keys $keep] 0 [expr {$over + $max_buckets / 10}]] { dict unset keep $k }
        }
        set buckets $keep
    }

    proc count {} {
        variable buckets
        return [dict size $buckets]
    }

    proc forget {key} { variable buckets; dict unset buckets $key }
    # Whether something was counted within its time, without counting
    proc is_known {key} {
        variable buckets
        if {![dict exists $buckets $key]} { return 0 }
        foreach {window hits} [dict get $buckets $key] {}
        return [expr {[lindex $hits end] + $window > [clock seconds]}]
    }

    # H-12: Sliding window rate limiter
    proc hit {key maxAttempts windowSeconds} {
        variable buckets
        set now [clock seconds]
        sweep $now
        set cutoff [expr {$now - $windowSeconds}]
        set hits [list]
        if {[dict exists $buckets $key]} {
            foreach ts [lindex [dict get $buckets $key] 1] {
                if {$ts > $cutoff} { lappend hits $ts }
            }
            dict unset buckets $key
        }
        if {[llength $hits] >= $maxAttempts} {
            set oldest [lindex $hits 0]
            set retry [expr {max(1, ($oldest + $windowSeconds) - $now)}]
            if {[llength $hits] > 0} { dict set buckets $key [list $windowSeconds $hits] }
            return [dict create allowed 0 remaining 0 retryAfter $retry]
        }
        lappend hits $now
        dict set buckets $key [list $windowSeconds $hits]
        return [dict create allowed 1 remaining [expr {$maxAttempts - [llength $hits]}] retryAfter 0]
    }
}

namespace eval ::lyn::auth {
    variable session_user_key "_lyn_auth_user"
    variable impersonate_key "_lyn_impersonator"
    variable table_name "users"
    variable password_col "password"
    variable identifier_col "email"
    variable login_redirect "/login"
    variable secret ""
    variable gates [dict create]
    variable user_loader ""
    variable accounts_loader ""
    variable session_user_resolver ""
    variable propagated_user ""
    variable revocations [dict create]     ;# what was revoked, where there is no file for it
    variable revocation_file ""
    variable active_jti ""
    variable active_exp 0
    variable dummy_hash ""
    variable test_user ""

    # Who is signed in belongs to one request: clear all of it before the next one.
    proc begin_request {} {
        variable propagated_user ""
        variable active_jti ""
        variable active_exp 0
    }

    # For tests: the user that requests are made as, until called again with "".
    proc act_as {u} {
        variable test_user
        set test_user [strip_password $u]
    }

    proc reset {} {
        variable test_user ""
        variable table_name "users"
        variable password_col "password"
        variable identifier_col "email"
        variable login_redirect "/login"
        variable secret ""
        variable gates [dict create]
        variable user_loader ""
        variable accounts_loader ""
        variable session_user_resolver ""
        variable propagated_user ""
        variable revocations [dict create]
        variable revocation_file ""
        variable active_jti ""
        variable active_exp 0
    }

    proc configure {args} {
        variable table_name; variable password_col; variable identifier_col; variable login_redirect
        variable secret; variable user_loader; variable accounts_loader; variable session_user_resolver
        variable revocation_file
        foreach {k v} $args {
            switch -- $k {
                -table { set table_name $v }
                -passwordColumn { set password_col $v }
                -identifierColumn { set identifier_col $v }
                -loginRedirect { set login_redirect $v }
                -secret { set secret $v }
                -userLoader { set user_loader $v }
                -accountsLoader { set accounts_loader $v }
                -sessionUserResolver { set session_user_resolver $v }
                -revocationFile { set revocation_file $v }
                default { return -code error "Unknown auth option '$k'" }
            }
        }
    }

    proc table_name {} { variable table_name; return $table_name }
    proc password_col {} { variable password_col; return $password_col }
    proc login_redirect {} { variable login_redirect; return $login_redirect }

    proc hash {pw} { return [::lyn::crypto::password_hash $pw] }
    proc verify {pw h} { return [::lyn::crypto::password_verify $pw $h] }
    proc needs_rehash {h} { return [::lyn::crypto::password_needs_rehash $h] }

    proc strip_password {u} {
        if {$u eq ""} { return "" }
        variable password_col
        foreach col [list $password_col password password_hash passwordHash secret] {
            catch {dict unset u $col}
        }
        return $u
    }

    # H-14: Constant-time dummy hash check prevents email/username timing enumeration
    proc attempt {identifier password {req ""}} {
        set u [check_credentials $identifier $password]
        if {$u ne ""} { login $u $req }
        return $u
    }

    # The account for these credentials, or "", without signing it in.
    proc check_credentials {identifier password} {
        variable table_name; variable identifier_col
        set row ""
        if {[::lyn::db::is_connected] && [::lyn::db::has_table $table_name]} {
            set rows [::lyn::db::query "SELECT * FROM [::lyn::db::quote_ident $table_name] WHERE LOWER([::lyn::db::quote_ident $identifier_col]) = LOWER(?) LIMIT 1" [list $identifier]]
            if {[llength $rows] > 0} { set row [lindex $rows 0] }
        }
        return [check_row $row $password]
    }

    # The account of a row of the users table, when the password is its own. For no row ("") it takes the same time
    proc check_row {row password} {
        variable table_name; variable password_col; variable dummy_hash
        if {$dummy_hash eq ""} { set dummy_hash [hash "lyn-dummy-timing-guard"] }
        if {$row eq ""} {
            verify $password $dummy_hash
            return ""
        }
        set stored [expr {[dict exists $row $password_col] ? [dict get $row $password_col] : ""}]
        if {![verify $password $stored]} { return "" }
        # An older kind of hash is replaced now that the password is at hand
        if {[needs_rehash $stored] && [dict exists $row id]} {
            catch {::lyn::db::execute "UPDATE [::lyn::db::quote_ident $table_name] SET [::lyn::db::quote_ident $password_col] = ? WHERE id = ?" [list [hash $password] [dict get $row id]]}
        }
        return [strip_password $row]
    }

    # H-11: Login rotates session ID & CSRF token
    proc login {userDict {req ""}} {
        variable session_user_key; variable impersonate_key
        set clean [strip_password $userDict]
        ::lyn::session::regenerate $req
        ::lyn::session::forget $impersonate_key
        # (an account that signs in itself doesn't keep what the console gave without a password)
        if {[lindex [::lyn::session::get _lyn_admin ""] 0] eq "quick"} { ::lyn::session::forget _lyn_admin }
        ::lyn::session::put $session_user_key $clean
    }

    proc logout {{req ""}} {
        variable active_jti; variable active_exp; variable propagated_user
        set jti $active_jti
        set until [expr {$active_exp > 0 ? $active_exp + 30 : [clock seconds] + 3600}]
        set active_jti ""; set active_exp 0; set propagated_user ""
        ::lyn::session::invalidate $req
        # (last: a token that can't be revoked is an error, and the session has ended all the same)
        if {$jti ne ""} { revoke_token $jti $until }
    }

    proc set_propagated_user {u} {
        variable propagated_user
        set propagated_user [strip_password $u]
    }

    proc authenticate_from_request {req} {
        variable active_jti; variable active_exp; variable propagated_user; variable test_user
        begin_request
        if {$test_user ne ""} { set propagated_user $test_user }
        set tok [dict get $req bearerToken]
        if {$tok eq ""} { return }
        if {![catch {verify_token $tok "access" 1} claims]} {
            set active_jti [if {[dict exists $claims jti]} {dict get $claims jti}]
            set active_exp [expr {[dict exists $claims exp] ? [dict get $claims exp] : 0}]
            if {[dict exists $claims user]} {
                set propagated_user [strip_password [dict get $claims user]]
            } else {
                set u [dict create]
                foreach k {sub id email role name} {
                    if {[dict exists $claims $k]} {
                        set dest [expr {$k eq "sub" ? "id" : $k}]
                        dict set u $dest [dict get $claims $k]
                    }
                }
                if {[dict size $u] > 0} { set propagated_user $u }
            }
        }
    }

    proc user {} {
        variable propagated_user; variable session_user_key; variable session_user_resolver
        if {$propagated_user ne ""} { return $propagated_user }
        # With a resolver the app says who it is, as the account is now and not as it was at the sign-in
        if {$session_user_resolver ne ""} { return [strip_password [uplevel #0 $session_user_resolver]] }
        return [strip_password [::lyn::session::get $session_user_key ""]]
    }

    # The id of the account that signed in, or that Studio took on: for a -sessionUserResolver
    proc session_id {} {
        variable session_user_key
        set u [::lyn::session::get $session_user_key ""]
        return [if {$u ne "" && [dict exists $u id]} {dict get $u id}]
    }

    proc check {} { return [expr {[user] ne ""}] }
    proc id {} {
        set u [user]
        if {$u ne "" && [dict exists $u id]} { return [dict get $u id] }
        return ""
    }

    # H-13: Fail-closed Gates
    proc define_gate {ability cmd} {
        variable gates
        dict set gates [string tolower $ability] $cmd
    }

    proc has_gate {ability} {
        variable gates
        return [dict exists $gates [string tolower $ability]]
    }

    proc can {ability {argsList {}} {overrideUser ""}} {
        variable gates
        set u [expr {$overrideUser ne "" ? $overrideUser : [user]}]
        if {$u eq ""} { return 0 }
        set key [string tolower $ability]
        if {[dict exists $gates $key]} {
            return [expr {[uplevel #0 [list {*}[dict get $gates $key] $u $argsList]] ? 1 : 0}]
        }
        if {[llength $argsList] == 0 && [info commands ::lyn::permissions::allowed] ne ""} {
            return [::lyn::permissions::allowed $ability $u]
        }
        return 0
    }

    proc authorize {ability {argsList {}}} {
        if {![check]} { ::lyn::throw_http 401 "Unauthenticated" }
        if {![can $ability $argsList]} { ::lyn::throw_http 403 "Forbidden: missing ability '$ability'" }
    }

    # Studio Dev Impersonation (disabled in production)
    # The account with an id, or with an email address; "" when there is none. An id is compared as text: "7x" isn't 7
    proc find_account {id {email ""}} {
        variable user_loader; variable accounts_loader; variable table_name; variable identifier_col
        if {$user_loader ne ""} { return [strip_password [uplevel #0 [list {*}$user_loader [if {$id ne ""} {set id} else {set email}]]]] }
        if {$accounts_loader eq "" && [::lyn::db::is_connected] && [::lyn::db::has_table $table_name]} {
            set have [list]
            foreach c [::lyn::db::columns $table_name] { lappend have [dict get $c name] }
            foreach {col value} [list id $id email $email $identifier_col $email] {
                if {$value eq "" || $col ni $have} { continue }
                set c [::lyn::db::quote_any $col]
                set rows [::lyn::db::query "SELECT * FROM [::lyn::db::quote_any $table_name] WHERE [expr {$col eq "id" ? "CAST($c AS TEXT) = ?" : "LOWER($c) = LOWER(?)"}] LIMIT 1" [list $value]]
                if {[llength $rows]} { return [strip_password [lindex $rows 0]] }
            }
            return ""
        }
        foreach u [impersonatable_accounts 1000] {
            foreach {key value} [list id $id email $email] {
                if {$value ne "" && [dict exists $u $key] && [string equal -nocase [dict get $u $key] $value]} { return $u }
            }
        }
        return ""
    }

    # Signs in as another account, for development. Nothing about the session changes when there is none like it ("" then), or
    # when the app decides itself who is signed in (LYN_HTTP 409)
    proc impersonate {id {email ""}} {
        variable session_user_key; variable impersonate_key; variable session_user_resolver
        if {[::lyn::env::is_production]} { return "" }
        # An address where an id belongs: ::lyn::auth::impersonate maya@example.com
        if {$email eq "" && [string first @ $id] > 0} { set email $id; set id "" }
        set target [find_account $id $email]
        if {$target eq ""} { return "" }
        set before [user]
        set kept [::lyn::session::get $session_user_key ""]
        ::lyn::session::put $session_user_key $target
        if {$session_user_resolver ne "" || [set ::lyn::auth::propagated_user] ne ""} {
            set now [user]
            if {$now eq "" || ![dict exists $now id] || ![dict exists $target id] || [dict get $now id] ne [dict get $target id]} {
                if {$kept eq ""} { ::lyn::session::forget $session_user_key } else { ::lyn::session::put $session_user_key $kept }
                ::lyn::throw_http 409 "The app decides itself who is signed in (-sessionUserResolver, or a token), so Studio can't switch the account. A resolver that starts from ::lyn::session::get $session_user_key can be switched."
            }
        }
        if {$before ne "" && [::lyn::session::get $impersonate_key ""] eq ""} { ::lyn::session::put $impersonate_key [if {$kept ne ""} {set kept} else {set before}] }
        return $target
    }

    proc stop_impersonating {} {
        variable session_user_key; variable impersonate_key
        set orig [::lyn::session::get $impersonate_key ""]
        if {$orig ne ""} {
            ::lyn::session::put $session_user_key $orig
            ::lyn::session::forget $impersonate_key
        } else {
            ::lyn::session::forget $session_user_key
        }
    }

    proc is_impersonating {} {
        variable impersonate_key
        return [expr {[::lyn::session::get $impersonate_key ""] ne ""}]
    }

    # The id of who impersonates, "" for nobody
    proc impersonator_id {} {
        variable impersonate_key
        set who [::lyn::session::get $impersonate_key ""]
        return [if {$who ne "" && [dict exists $who id]} {dict get $who id}]
    }

    proc impersonatable_accounts {{limit 50}} {
        variable accounts_loader; variable table_name
        if {$accounts_loader ne ""} {
            set raw [uplevel #0 [list {*}$accounts_loader $limit]]
            set out [list]
            foreach r $raw { lappend out [strip_password $r] }
            return $out
        }
        if {![::lyn::db::is_connected] || $table_name ni [::lyn::db::tables]} { return [list] }
        set rows [::lyn::db::qb_get [::lyn::db::qb_limit [::lyn::db::qb $table_name] $limit]]
        set out [list]
        foreach r $rows { lappend out [strip_password $r] }
        return $out
    }

    # The accounts with one of these roles (in small letters; an account may have it in any case), however many others there are
    proc accounts_with_role {roles {limit 50}} {
        variable accounts_loader; variable table_name
        if {$accounts_loader ne ""} {
            set all [impersonatable_accounts 1000000]
        } else {
            if {![::lyn::db::is_connected] || $table_name ni [::lyn::db::tables]} { return [list] }
            set names [list]
            foreach c [::lyn::db::columns $table_name] { lappend names [dict get $c name] }
            if {"role" ni $names} { return [list] }
            set marks [join [lrepeat [llength $roles] ?] ", "]
            set all [list]
            foreach r [::lyn::db::query "SELECT * FROM [::lyn::db::quote_any $table_name] WHERE LOWER(TRIM(role)) IN ($marks) LIMIT ?" [list {*}$roles $limit]] {
                lappend all [strip_password $r]
            }
        }
        set out [list]
        foreach a $all {
            if {[llength $out] < $limit && [dict exists $a role] && [string tolower [::lyn::util::trim [dict get $a role]]] in $roles} { lappend out $a }
        }
        return $out
    }

    # --- HS256 Signed JWT Tokens + Revocation (H-03, H-16, H-17) ---

    proc _resolve_secret {{override ""}} {
        variable secret
        set s [if {$override ne ""} {set override} elseif {$secret ne ""} {set secret} else {::lyn::env::get APP_KEY ""}]
        return [::lyn::env::check_secret $s "Auth signing secret"]
    }

    proc issue_token {claims {ttlSeconds 3600} {type "access"} {secretOverride ""}} {
        set sec [_resolve_secret $secretOverride]
        set now [clock seconds]
        set jti [::lyn::crypto::random_hex 16]
        set payload [dict create]
        dict for {k v} $claims {
            dict set payload $k [expr {[::lyn::json::is_jval $v] ? $v : [::lyn::json::jstr $v]}]
        }
        dict set payload typ [::lyn::json::jstr $type]
        dict set payload jti [::lyn::json::jstr $jti]
        dict set payload iat [::lyn::json::jint $now]
        dict set payload exp [::lyn::json::jint [expr {$now + $ttlSeconds}]]
        set hdrJson [::lyn::json::encode [::lyn::json::obj alg [::lyn::json::jstr HS256] typ [::lyn::json::jstr JWT]]]
        set bodyJson [::lyn::json::encode [::lyn::json::jobj $payload]]
        set h64 [::lyn::crypto::b64url_encode [::lyn::util::utf8 $hdrJson]]
        set b64 [::lyn::crypto::b64url_encode [::lyn::util::utf8 $bodyJson]]
        set sig [::lyn::crypto::hmac_sha256_b64url "${h64}.${b64}" $sec]
        return "${h64}.${b64}.${sig}"
    }

    proc verify_token {token {expectedType "access"} {checkRevoked 1} {secretOverride ""}} {
        set sec [_resolve_secret $secretOverride]
        set parts [split $token "."]
        if {[llength $parts] != 3} { ::lyn::throw_http 401 "Malformed token" }
        foreach {h64 b64 sig} $parts {}
        set expectedSig [::lyn::crypto::hmac_sha256_b64url "${h64}.${b64}" $sec]
        if {![::lyn::crypto::constant_time_eq $sig $expectedSig]} {
            ::lyn::throw_http 401 "Invalid token signature"
        }
        set hdr [::lyn::json::parse_plain [::lyn::util::text [::lyn::crypto::b64url_decode $h64]]]
        if {![dict exists $hdr alg] || [dict get $hdr alg] ne "HS256"} {
            ::lyn::throw_http 401 "Unsupported JWT algorithm (H-16)"
        }
        set claims [::lyn::json::parse_plain [::lyn::util::text [::lyn::crypto::b64url_decode $b64]]]
        set now [clock seconds]
        if {![dict exists $claims exp] || ([dict get $claims exp] + 30) < $now} {
            ::lyn::throw_http 401 "Token expired"
        }
        if {$expectedType ne "" && (![dict exists $claims typ] || [dict get $claims typ] ne $expectedType)} {
            ::lyn::throw_http 401 "Invalid token type"
        }
        if {$checkRevoked} {
            set jti [if {[dict exists $claims jti]} {dict get $claims jti}]
            set until [if {$jti ne ""} {_revoked "jti:$jti"}]
            if {$until ne "" && $until >= $now} {
                ::lyn::throw_http 401 "Token has been revoked (H-17)"
            }
            set sub [if {[dict exists $claims sub]} {dict get $claims sub}]
            set iat [expr {[dict exists $claims iat] ? [dict get $claims iat] : 0}]
            set until [if {$sub ne ""} {_revoked "user:$sub"}]
            if {$until ne "" && $iat <= $until} {
                ::lyn::throw_http 401 "User tokens have been revoked (H-17)"
            }
        }
        return $claims
    }

    proc revoke_token {jti {until ""}} {
        if {$until eq ""} { set until [expr {[clock seconds] + 86400}] }
        _revoke "jti:$jti" $until
    }

    proc revoke_user_tokens {userId} { _revoke "user:$userId" [clock seconds] }

    # The file with what was revoked: -revocationFile, or one beside the default database's. Other processes of the app and
    # its next start read it too. It isn't in the database itself, where a transaction that the app rolls back would take a
    # sign-out back with it. "" for an app without either, whose tokens are revoked in this process only.
    proc _revocation_file {} {
        variable revocation_file
        if {$revocation_file ne ""} { return $revocation_file }
        set dsn [::lyn::db::dsn]
        if {$dsn eq ""} { return "" }
        set path [::lyn::db::path_of $dsn]
        return [if {$path ne ":memory:"} {set beside "$path-revoked"}]
    }

    # Does $script, which has the file open as the SQLite command $list. What it does can be done twice: macOS's SQLite gives a
    # file up ("disk I/O error") when a name of it goes while it is open, as the first name of a new list does.
    proc _with_revocations {path script} {
        upvar 1 list list
        set list ::lyn::auth::_revocation_list
        foreach left {2 1 0} {
            set code 0
            set bad [catch {
                # (one that is empty was cut off: a new one is there with its table or not at all)
                if {[file size $path] == 0} { error "it is empty" }
                sqlite3 $list [::lyn::db::_native_path $path] -create false
                $list timeout 5000
                uplevel 1 $script
            } said]
            catch {set code [expr {[$list errorcode] & 255}]}
            catch {$list close}
            if {!$bad} { return $said }
            if {$code != 10 || !$left} { error $said }
            after 10
        }
    }

    # Until when what $name says is revoked, or for a user's tokens when they were; "" when nothing was. Where the file is
    # there and can't be read, every token is refused: one of those in it could be good again otherwise.
    proc _revoked {name} {
        variable revocations
        set path [_revocation_file]
        if {$path eq ""} { return [if {[dict exists $revocations $name]} {dict get $revocations $name}] }
        # (only a clear "no such file" says that there is none)
        if {[catch {file lstat $path there} why opts] && [lrange [dict get $opts -errorcode] 0 1] eq {POSIX ENOENT}} { return "" }
        set bad [catch {_with_revocations $path {$list onecolumn {SELECT until FROM revoked WHERE name = $name}}} until]
        if {$bad} {
            catch {puts stderr "[::lyn::util::datetime_iso] Tokens are refused, because $path says which were revoked and can't be read: $until"}
            ::lyn::throw_http 401 "Token can't be checked (H-17)"
        }
        return $until
    }

    # An error when it couldn't be written down. A list that can't be read stays as it is.
    proc _revoke {name until} {
        variable revocations
        set now [clock seconds]
        set path [_revocation_file]
        if {$path eq ""} {
            # An entry is only needed until its token expires
            dict for {k t} $revocations {
                if {[string match "jti:*" $k] && $t < $now} { dict unset revocations $k }
            }
            dict set revocations $name $until
            return
        }
        set bad [catch {
            if {[catch {file lstat $path there}]} { _make_revocations $path }
            _with_revocations $path {
                $list eval {BEGIN IMMEDIATE}
                $list eval {DELETE FROM revoked WHERE name LIKE 'jti:%' AND until < $now}
                $list eval {INSERT OR REPLACE INTO revoked (name, until) VALUES ($name, $until)}
                $list eval {COMMIT}
            }
        } why]
        if {$bad} { error "The token wasn't revoked, because $path can't be written: $why" }
        return
    }

    # An empty list, unless another process made one meanwhile
    proc _make_revocations {path} {
        file mkdir [file dirname $path]
        set new "$path.[::lyn::crypto::random_hex 8]"
        close [open $new {WRONLY CREAT EXCL} 0600]
        catch {
            sqlite3 ::lyn::auth::_revocation_list [::lyn::db::_native_path $new]
            _revocation_list eval {CREATE TABLE revoked (name TEXT PRIMARY KEY, until INTEGER NOT NULL)}
            _revocation_list close
            # (a link is refused when the name is taken; a file system without links gets the file itself)
            if {[catch {file link -hard $path $new}] && ![file exists $path]} { file rename $new $path }
        } why opts
        catch {_revocation_list close}
        file delete $new
        return -options $opts $why
    }
}

# --- OAuth 2.0 PKCE S256 (H-15) ---
namespace eval ::lyn::oauth {
    proc generate_verifier {} {
        return [::lyn::crypto::b64url_encode [::lyn::crypto::random_bytes 32]]
    }

    proc code_challenge {verifier} {
        return [::lyn::crypto::b64url_encode [::lyn::crypto::sha256_bin $verifier]]
    }

    proc begin_authorize {provider clientId redirectUri authorizeUrl {scopes "openid email profile"}} {
        set state [::lyn::crypto::random_hex 24]
        set verifier [generate_verifier]
        set challenge [code_challenge $verifier]
        ::lyn::session::put "_lyn_oauth_${provider}" [dict create state $state verifier $verifier until [expr {[clock seconds] + 600}]]
        set qs "response_type=code&client_id=[::lyn::html::url_encode $clientId]&redirect_uri=[::lyn::html::url_encode $redirectUri]&scope=[::lyn::html::url_encode $scopes]&state=${state}&code_challenge=${challenge}&code_challenge_method=S256"
        return [dict create url "${authorizeUrl}?${qs}" state $state verifier $verifier challenge $challenge]
    }

    proc verify_state {provider incomingState} {
        set saved [::lyn::session::get "_lyn_oauth_${provider}" ""]
        ::lyn::session::forget "_lyn_oauth_${provider}"
        if {$saved eq "" || ![dict exists $saved state] || [dict get $saved until] < [clock seconds]} {
            ::lyn::throw_http 400 "Missing OAuth state (H-15)"
        }
        if {![::lyn::crypto::constant_time_eq [dict get $saved state] $incomingState]} {
            ::lyn::throw_http 403 "OAuth state mismatch (H-15)"
        }
        return [dict get $saved verifier]
    }

    proc require_verified_email {profileDict} {
        set verified [expr {[dict exists $profileDict email_verified] ? [dict get $profileDict email_verified] : 0}]
        set email [expr {[dict exists $profileDict email] ? [dict get $profileDict email] : ""}]
        if {!$verified || $email eq ""} {
            ::lyn::throw_http 403 "OAuth provider account email is not verified (H-15)"
        }
        return $email
    }

    variable presets {
        github {authorize_url https://github.com/login/oauth/authorize token_url https://github.com/login/oauth/access_token
            userinfo_url https://api.github.com/user emails_url https://api.github.com/user/emails scopes {read:user user:email}}
        google {authorize_url https://accounts.google.com/o/oauth2/v2/auth token_url https://oauth2.googleapis.com/token
            userinfo_url https://openidconnect.googleapis.com/v1/userinfo scopes {openid email profile}}
        discord {authorize_url https://discord.com/api/oauth2/authorize token_url https://discord.com/api/oauth2/token
            userinfo_url https://discord.com/api/users/@me scopes {identify email}}
        microsoft {authorize_url https://login.microsoftonline.com/common/oauth2/v2.0/authorize
            token_url https://login.microsoftonline.com/common/oauth2/v2.0/token
            userinfo_url https://graph.microsoft.com/oidc/userinfo scopes {openid email profile}}
    }
    variable providers [dict create]

    proc reset {} { variable providers [dict create] }

    # ::lyn::oauth::provider github {client_id ... client_secret ... redirect_uri https://app.example/auth/github}
    # Others give authorize_url, token_url and userinfo_url as well. allow_private 1: a provider inside the network.
    proc provider {name options} {
        variable presets; variable providers
        set p [dict create client_id "" client_secret "" redirect_uri "" authorize_url "" token_url "" userinfo_url "" emails_url "" \
            scopes {openid email profile} allow_private 0]
        foreach k [dict keys $options] { if {![dict exists $p $k]} { error "Unknown OAuth option '$k'" } }
        if {[dict exists $presets $name]} { set p [dict merge $p [dict get $presets $name]] }
        set p [dict merge $p $options]
        foreach k {client_id client_secret redirect_uri authorize_url token_url userinfo_url} {
            if {[dict get $p $k] eq ""} { error "OAuth provider '$name' needs $k" }
        }
        dict set providers $name $p
    }

    proc _provider {name} {
        variable providers
        if {![dict exists $providers $name]} { error "Unknown OAuth provider '$name'" }
        return [dict get $providers $name]
    }

    # The response that sends the visitor to the provider
    proc redirect {name} {
        set p [_provider $name]
        set start [begin_authorize $name [dict get $p client_id] [dict get $p redirect_uri] [dict get $p authorize_url] [join [dict get $p scopes] " "]]
        return [::lyn::http::response_redirect [dict get $start url] 302 1]
    }

    # The account that the visitor comes back with, at redirect_uri:
    #   {provider id email unverified_email name avatar access_token raw}
    # email is set only if the provider says that it checked it. Microsoft never does: anybody can put any
    # address in an account there. Such an address is in unverified_email; don't look accounts up by it.
    proc callback {name req} {
        set p [_provider $name]
        set q [dict get $req query]
        set verifier [verify_state $name [if {[dict exists $q state]} {dict get $q state}]]
        if {[dict exists $q error]} { ::lyn::throw_http 403 "The sign-in was refused" }
        if {![dict exists $q code] || [dict get $q code] eq ""} { ::lyn::throw_http 400 "Missing authorization code" }
        set form [list]
        foreach {k v} [list grant_type authorization_code code [dict get $q code] client_id [dict get $p client_id] \
            client_secret [dict get $p client_secret] redirect_uri [dict get $p redirect_uri] code_verifier $verifier] {
            lappend form "$k=[::lyn::html::url_encode $v]"
        }
        set token [_fetch $p POST [dict get $p token_url] {Content-Type application/x-www-form-urlencoded} [join $form &]]
        set access [::lyn::json::jget_str $token access_token ""]
        if {$access eq ""} { ::lyn::throw_http 502 "The sign-in provider gave no token" }
        set auth [list Authorization "Bearer $access"]
        set raw [_fetch $p GET [dict get $p userinfo_url] $auth]

        set id ""
        foreach k {sub id} {
            set v [::lyn::json::jget $raw $k]
            if {$id eq "" && ([::lyn::json::jtype $v] eq "string" || ([::lyn::json::jtype $v] eq "int" && [::lyn::json::jval $v] > 0))} { set id [::lyn::json::jval $v] }
        }
        # Without an id, different people would get the same account
        if {[::lyn::util::trim $id] eq "" || [string length $id] > 255} { ::lyn::throw_http 502 "The sign-in provider gave no account id" }

        set address [_text $raw email]
        set email ""
        if {$name ne "microsoft" && $address ne ""} {
            foreach k {email_verified verified} {
                set v [::lyn::json::jget $raw $k]
                if {$v eq [::lyn::json::jbool 1] || ($k eq "email_verified" && $v eq [::lyn::json::jstr true])} { set email $address }
            }
        }
        if {$email eq "" && $name ne "microsoft" && [dict get $p emails_url] ne ""} {
            set list [_fetch $p GET [dict get $p emails_url] $auth]
            if {[::lyn::json::jtype $list] eq "array"} {
                foreach e [::lyn::json::jval $list] {
                    if {[::lyn::json::jtype $e] eq "object" && [::lyn::json::jget $e primary] eq [::lyn::json::jbool 1] && [::lyn::json::jget $e verified] eq [::lyn::json::jbool 1]} {
                        set email [_text $e email]
                    }
                }
            }
        }
        set shown ""
        foreach k {name login username global_name} { if {$shown eq ""} { set shown [_text $raw $k] } }
        set avatar [_text $raw picture]
        if {$avatar eq ""} { set avatar [_text $raw avatar_url] }
        return [dict create provider $name id $id email $email unverified_email [expr {$email eq "" ? $address : ""}] \
            name $shown avatar $avatar access_token $access raw [::lyn::json::unwrap $raw]]
    }

    proc _text {obj key} {
        set v [::lyn::json::jget $obj $key]
        return [if {[::lyn::json::jtype $v] eq "string"} {::lyn::json::jval $v}]
    }

    proc _fetch {p method url headers {body ""}} {
        lappend headers Accept application/json User-Agent lyn-tcl
        if {[catch {::lyn::outbound::request $method $url $headers $body 10000 [dict get $p allow_private]} res] ||
            [dict get $res status] >= 300 || [catch {::lyn::json::parse [dict get $res body]} parsed]} {
            set why [expr {[catch {dict get $res status} st] ? $res : "HTTP $st"}]
            ::lyn::app::_log_error {method OAUTH path -} "[lindex [split $url ?] 0]: $why" "" 502
            ::lyn::throw_http 502 "The sign-in provider didn't answer as expected"
        }
        return $parsed
    }
}
