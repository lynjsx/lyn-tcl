# lib/lyn/admin.tcl — Application Admin Console (`/_lyn/admin`): panels of the app, roles, groups and permissions

namespace eval ::lyn::admin {
    variable groups [dict create]
    variable items [dict create]
    variable header_name "X-Lyn-Admin"
    variable types {stats table log detail chart form action import custom}
    variable spec_keys {group type title description icon order columns confirm danger submitLabel ability autoLoad fields}
    variable field_keys {name label input type default required placeholder help options min max step rows}

    proc reset {} {
        variable groups [dict create]
        variable items [dict create]
    }

    proc group {name {icon ""} {order 100} {description ""}} {
        variable groups
        dict set groups [string tolower $name] [dict create name $name icon $icon order $order description $description]
    }

    # A function of Tcl code for the console: handlerCmd gets {name typed-value …} and the request
    proc register {id spec handlerCmd} {
        _add $id $spec [dict create kind admin_rpc fn $id source "" discovery registered handler $handlerCmd]
    }

    # An endpoint of the app. The console's page calls it as any page does, so its own guards hold.
    proc register_endpoint {id method path fn spec {source ""}} {
        _add $id $spec [dict create kind endpoint fn $fn method [string toupper $method] path $path source $source discovery registered]
    }

    # A function with # @Admin(…) in a .lynt file: its parameters are the inputs. Without # @Server only the
    # console calls it.
    proc register_compiled {id spec function} {
        set fields [list]
        foreach p [dict get $function params] {
            set f [dict create name [dict get $p name] type [dict get $p type] required [expr {![dict get $p optional]}]]
            if {[dict get $p optional]} { dict set f default [dict get $p default] }
            lappend fields $f
        }
        dict set spec fields $fields
        _add $id $spec [dict create kind admin_rpc fn $id source [dict get $function sourceFile] discovery attribute function $function]
    }

    # Forgets what came from .lynt files, before they are registered again
    proc forget_compiled {} {
        variable items
        dict for {id it} $items { if {[dict get $it discovery] eq "attribute"} { dict unset items $id } }
    }

    proc _add {id spec item} {
        variable items; variable types; variable spec_keys; variable field_keys
        dict for {k _} $spec { if {$k ni $spec_keys} { error "Admin item $id: there is no option '$k', only [join $spec_keys {, }]" } }
        set spec [dict merge [dict create group General type action title [humanize [dict get $item fn]] description "" icon "" order 100 \
            columns [list] confirm "" danger 0 submitLabel "" ability "" fields [list]] $spec]
        set type [dict get $spec type]
        if {$type ni $types} { error "Admin item $id: there is no type '$type', only [join $types {, }]" }
        set fields [list]
        foreach f [dict get $spec fields] {
            dict for {k _} $f { if {$k ni $field_keys} { error "Admin item $id: a field has no '$k', only [join $field_keys {, }]" } }
            lappend fields [_field $f $type]
        }
        dict set spec fields $fields
        if {![dict exists $spec autoLoad]} {
            set auto [expr {$type in {stats table log detail chart}}]
            foreach f $fields { if {[dict get $f required] && ![dict exists $f default]} { set auto 0 } }
            dict set spec autoLoad $auto
        }
        if {[dict get $spec submitLabel] eq ""} { dict set spec submitLabel [expr {$type eq "form" ? "Save" : $type eq "import" ? "Import" : "Run"}] }
        dict set items $id [dict merge [dict create id $id method POST path "" handler "" spec $spec] $item]
    }

    proc humanize {name} {
        regsub -all {([a-z0-9])([A-Z])} $name {\1 \2} name
        return [string toupper [string trim [regsub -all {[_.\-\s]+} [string tolower $name] " "]] 0 0]
    }

    # A field with all it lacks: the kind of input follows from the type, the options and the name
    proc _field {f itemType} {
        set name [dict get $f name]
        set type [dict get {int int integer int double float float float number float bool bool boolean bool array array object array string string any string} \
            [expr {[dict exists $f type] ? [string tolower [dict get $f type]] : "string"}]]
        dict set f type $type
        if {![dict exists $f label]} { dict set f label [humanize $name] }
        if {![dict exists $f required]} { dict set f required [expr {![dict exists $f default] && $type ne "bool"}] }
        if {![dict exists $f input]} {
            dict set f input [switch -- $type {
                bool { expr {"checkbox"} }
                int - float { expr {"number"} }
                array { expr {"json"} }
                default {
                    expr {[dict exists $f options] ? "select" : [regexp -nocase {password} $name] ? "password" : [regexp -nocase {email} $name] ? "email" :
                        [regexp -nocase {(^|_)date(_|$)|Date$} $name] ? "date" : $name eq "file" ? "file" : $itemType eq "import" && $name eq "csv" ? "textarea" : "text"}
                }
            }]
        }
        if {[dict get $f input] eq "number" && $type eq "string"} { dict set f type int }
        if {$type eq "float" && ![dict exists $f step]} { dict set f step any }
        return $f
    }

    proc parse_csv {content} {
        return [::lyn::csv::parse $content]
    }

    proc new {appId {cfg {}}} {
        set prefix [expr {[dict exists $cfg prefix] ? [dict get $cfg prefix] : "/_lyn/admin"}]
        set title [expr {[dict exists $cfg title] ? [dict get $cfg title] : "Application Admin"}]
        set reqLogin [expr {[dict exists $cfg requireLogin] ? [dict get $cfg requireLogin] : [::lyn::env::is_production]}]
        set guard [expr {[dict exists $cfg guard] ? [dict get $cfg guard] : ""}]
        set studioUrl [expr {[dict exists $cfg studioUrl] ? [dict get $cfg studioUrl] : ""}]
        if {[::lyn::env::is_production] && !$reqLogin && $guard eq ""} {
            return -code error -errorcode {LYN_PROD_GUARD} "AdminPanel requires requireLogin=1 or a custom guard in production (H-02)"
        }
        set ability [expr {[dict exists $cfg ability] ? [dict get $cfg ability] : "admin"}]
        return [dict create \
            ability $ability \
            appId $appId \
            prefix $prefix \
            title $title \
            requireLogin $reqLogin \
            ownAbility [dict exists $cfg ability] \
            guard $guard \
            studioUrl $studioUrl \
        ]
    }

    proc _wrap_resp {res} {
        set res [::lyn::http::set_header $res "Cache-Control" "no-store"]
        set res [::lyn::http::set_header $res "X-Content-Type-Options" "nosniff"]
        set res [::lyn::http::set_header $res "X-Frame-Options" "DENY"]
        set res [::lyn::http::set_header $res "Referrer-Policy" "no-referrer"]
        return $res
    }

    # The account of the settings: {name password}, or "" without a LYN_ADMIN_PASSWORD of 10 characters or more
    proc env_account {} {
        set password [::lyn::env::get LYN_ADMIN_PASSWORD ""]
        if {[string length $password] < 10} { return "" }
        set name [::lyn::env::get LYN_ADMIN_USER ""]
        return [list [expr {$name eq "" ? "admin" : $name}] $password]
    }

    # In the session instead of a plain yes: another name or password ends it
    proc _env_mark {account} { return [::lyn::crypto::sha256_hex "[string length [lindex $account 0]]:[lindex $account 0]:[lindex $account 1]"] }

    # Whether this session signed in with the account of the settings. It is nobody on the app's own pages.
    proc _is_env {} {
        set account [env_account]
        set mark [::lyn::session::get _lyn_admin_env ""]
        return [expr {$account ne "" && $mark ne "" && [::lyn::crypto::constant_time_eq $mark [_env_mark $account]]}]
    }

    proc _env_attempt {name password} {
        set account [env_account]
        if {$account eq ""} { return 0 }
        set sameName [::lyn::crypto::constant_time_eq $name [lindex $account 0]]
        set samePassword [::lyn::crypto::constant_time_eq $password [lindex $account 1]]
        return [expr {$sameName && $samePassword}]
    }

    # "ok", "login" (nobody is signed in) or "forbidden" (somebody is, but not an admin).
    # Admins are who the guard lets in, or else who passes the `admin` gate (option
    # `ability`), holds the permission `admin` or `*`, or, with no such gate, has the role
    # admin. Without requireLogin (development) only this computer gets in.
    proc _access {adm req} {
        set guard [dict get $adm guard]
        if {$guard ne ""} {
            set ok [uplevel #0 [list {*}$guard $req]]
            return [expr {[string is true -strict $ok] ? "ok" : "forbidden"}]
        }
        if {![dict get $adm requireLogin]} {
            return [expr {[::lyn::http::not_this_computer $req] eq "" ? "ok" : "forbidden"}]
        }
        if {[_is_env]} { return ok }
        set u [::lyn::auth::user]
        if {$u eq ""} { return login }
        return [expr {[is_admin $u [dict get $adm ability]] ? "ok" : "forbidden"}]
    }

    # Why there is no sign-in without a password, or "": it is for the developer, until something else says who may come in
    proc _quick_off {adm} {
        if {[::lyn::env::is_production]} { return "this is production" }
        if {$adm eq "" || [dict get $adm guard] ne "" || [dict get $adm ownAbility]} { return "a guard or an ability says who gets in" }
        if {[::lyn::env::get LYN_ADMIN_PASSWORD ""] ne ""} { return "LYN_ADMIN_PASSWORD is set" }
        return ""
    }

    # Why it doesn't work for this request, or "". A name in LYN_STUDIO_HOSTS isn't enough: it may be a tunnel's
    proc _quick_refusal {adm req} {
        set why [_quick_off $adm]
        if {$why eq ""} { set why [::lyn::visitor::elsewhere $req] }
        if {$why eq "" && ![::lyn::visitor::is_local_host [dict get $req host]]} { set why "it works only at localhost" }
        return $why
    }

    # A session that began without a password works only where that sign-in does, on the app's own pages too, and it ends when
    # that sign-in is switched off
    proc check_quick_session {adm req} {
        if {![::lyn::session::has _lyn_admin_quick]} { return }
        if {[_quick_off $adm] ne ""} {
            ::lyn::session::invalidate $req
        } elseif {[_quick_refusal $adm $req] ne ""} {
            set ::lyn::session::active_id ""
        }
    }

    proc _why_forbidden {adm req} {
        if {[dict get $adm guard] eq "" && ![dict get $adm requireLogin]} { return "Without a login, the console refuses: [::lyn::http::not_this_computer $req]" }
        return "This account isn't an administrator"
    }

    proc is_admin {u {ability admin}} {
        if {$u eq ""} { return 0 }
        if {[::lyn::auth::can $ability {} $u] || [::lyn::permissions::allowed "*" $u]} { return 1 }
        return [expr {![::lyn::auth::has_gate $ability] && [dict exists $u role] && [dict get $u role] eq "admin"}]
    }

    # Whether the visitor may see and use an item: the `ability` is a gate or a permission of theirs
    proc may_use {item} {
        set ability [dict get $item spec ability]
        if {$ability eq "" || [_is_env]} { return 1 }
        set u [::lyn::auth::user]
        return [expr {$u ne "" && ([::lyn::auth::can $ability {} $u] || [::lyn::permissions::allowed $ability $u])}]
    }

    # Roles and groups say who may do what, so administrators change them, not everybody whom the
    # option `ability` lets in
    proc _may_rbac {adm} {
        if {[_is_env]} { return 1 }
        set u [::lyn::auth::user]
        if {$u eq ""} { return [expr {[dict get $adm guard] ne "" || ![dict get $adm requireLogin]}] }
        return [expr {[is_admin $u] || (![dict get $adm requireLogin] && [dict get $adm guard] eq "")}]
    }

    proc handle {adm req} {
        variable header_name
        set pref [dict get $adm prefix]
        set path [dict get $req path]
        set sub [string range $path [string length $pref] end]

        if {$sub eq "" || $sub eq "/"} {
            set access [_access $adm $req]
            if {$access eq "login"} {
                return [_wrap_resp [::lyn::http::response_html [_render_login $adm $req] 200]]
            }
            if {$access ne "ok"} {
                return [_wrap_resp [::lyn::http::response_html [_render_forbidden $adm $req] 403]]
            }
            return [_wrap_resp [::lyn::http::response_html [_render_dashboard $adm] 200]]
        }

        if {![string match "/api/*" $sub]} {
            return [_wrap_resp [::lyn::http::response_text "Not Found" 404]]
        }
        set action [string range $sub 5 end]

        # Require X-Lyn-Admin: 1 on all Admin API routes (H-07)
        if {[::lyn::http::header $req $header_name ""] ne "1"} {
            return [_wrap_resp [::lyn::http::response_json [::lyn::json::obj error [::lyn::json::jstr "Missing $header_name: 1 header"]] 403]]
        }
        if {[::lyn::http::is_cross_site $req]} {
            return [_wrap_resp [::lyn::http::response_json [::lyn::json::obj error [::lyn::json::jstr "Cross-site Admin request refused"]] 403]]
        }
        # Signing in and out (behind the header and same-site checks too)
        if {$action in {login dev-login logout}} {
            if {[dict get $req method] ne "POST"} {
                return [_wrap_resp [::lyn::http::response_json [::lyn::json::obj error [::lyn::json::jstr "Method not allowed"]] 405 {{Allow POST}}]]
            }
            switch -- $action {
                login { return [_wrap_resp [_api_login $adm $req]] }
                dev-login { return [_wrap_resp [_api_dev_login $adm $req]] }
                logout {
                    ::lyn::auth::logout $req
                    return [_wrap_resp [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 1]]]]
                }
            }
        }
        switch -- [_access $adm $req] {
            login {
                return [_wrap_resp [::lyn::http::response_json [::lyn::json::obj error [::lyn::json::jstr "Admin authentication required"]] 401]]
            }
            forbidden {
                return [_wrap_resp [::lyn::http::response_json [::lyn::json::obj error [::lyn::json::jstr [_why_forbidden $adm $req]]] 403]]
            }
        }
        # What changes something takes POST (or DELETE) only
        set method [dict get $req method]
        set allowed [switch -- $action {
            schema - rbac - rbac/inspect { list GET }
            invoke { list POST }
            rbac/roles - rbac/groups - rbac/permissions { list POST DELETE }
            default { return [_wrap_resp [_no "Unknown Admin API '$action'" 404]] }
        }]
        if {$method ni $allowed} {
            return [_wrap_resp [::lyn::http::set_header [_no "Method not allowed" 405] Allow [join $allowed ", "]]]
        }
        if {[string match rbac* $action] && ![_may_rbac $adm]} { return [_wrap_resp [_no "Only an administrator works with roles and groups" 403]] }
        if {[string match rbac/*s $action]} {
            if {[catch { _api_rbac_change [string range $action 5 end] $method [::lyn::http::json_body $req] } res opts]} {
                set code [dict get $opts -errorcode]
                if {[lindex $code 0] ne "LYN_HTTP"} { return -options $opts $res }
                set res [_no $res [lindex $code 1]]
            }
            return [_wrap_resp $res]
        }
        switch -- $action {
            schema       { return [_wrap_resp [_api_schema $adm]] }
            invoke       { return [_wrap_resp [_api_invoke $req]] }
            rbac         { return [_wrap_resp [_api_rbac $adm]] }
            rbac/inspect { return [_wrap_resp [_api_rbac_inspect $req]] }
        }
    }

    proc _ok {args} { return [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 1] {*}$args]] }
    proc _no {message {status 400}} { return [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 0] error [::lyn::json::jstr $message]] $status] }
    proc _strings {list} {
        set out [list]
        foreach v $list { lappend out [::lyn::json::jstr $v] }
        return [::lyn::json::jarr $out]
    }

    proc _render_dashboard {adm} {
        set tpl [::lyn::studio::load_ui_resource admin]
        if {$tpl eq ""} { return "<!doctype html><html><body><h1>[dict get $adm title]</h1></body></html>" }
        set baseJson [::lyn::json::encode [::lyn::json::jstr [dict get $adm prefix]] 1]
        set titleEsc [::lyn::html::escape [dict get $adm title]]
        set studioUrl [dict get $adm studioUrl]
        set studioJson [expr {$studioUrl ne "" ? [::lyn::json::encode [::lyn::json::jstr $studioUrl] 1] : "null"}]
        return [string map [list \
            "__BASE_JSON__" $baseJson \
            "__ADMIN_TITLE__" $titleEsc \
            "__STUDIO_URL_JSON__" $studioJson \
        ] $tpl]
    }

    proc _render_login {adm req} {
        set tpl [::lyn::studio::load_ui_resource admin_login]
        if {$tpl eq ""} { return "<!doctype html><html><body><h1>Sign in</h1></body></html>" }
        set baseJson [::lyn::json::encode [::lyn::json::jstr [dict get $adm prefix]] 1]
        set titleEsc [::lyn::html::escape [dict get $adm title]]
        set prefEsc [::lyn::html::escape [dict get $adm prefix]]
        set studioLink [expr {[dict get $adm studioUrl] ne "" ? "<a href=\"[::lyn::html::escape [dict get $adm studioUrl]]\">Lyn Studio</a>" : ""}]
        set devHtml ""
        if {[_quick_refusal $adm $req] eq ""} {
            set accs [::lyn::auth::impersonatable_accounts 10]
            if {[llength $accs] > 0} {
                set rows ""
                foreach a $accs {
                    set aid [::lyn::html::escape [expr {[dict exists $a id] ? [dict get $a id] : ""}]]
                    set aname [::lyn::html::escape [expr {[dict exists $a name] ? [dict get $a name] : $aid}]]
                    set aemail [::lyn::html::escape [expr {[dict exists $a email] ? [dict get $a email] : ""}]]
                    set arole [::lyn::html::escape [expr {[dict exists $a role] ? [dict get $a role] : "admin"}]]
                    append rows "<button type=\"button\" class=\"dev-acc\" data-dev-id=\"${aid}\"><span class=\"dev-acc-info\"><strong>${aname}</strong><span class=\"dev-acc-mail\">${aemail}</span></span><span class=\"dev-acc-right\"><span class=\"badge-admin\">${arole}</span><span class=\"dev-go\">Sign In</span></span></button>"
                }
                set devHtml "<div class=\"dev-box\"><div class=\"dev-head\"><span>Localhost Dev — Quick Admin Sign-In</span></div><div class=\"dev-list\">${rows}</div></div>"
            }
        }
        return [string map [list \
            "__BASE_JSON__" $baseJson \
            "__ADMIN_TITLE__" $titleEsc \
            "__ADMIN_PREFIX__" $prefEsc \
            "__STUDIO_LINK__" $studioLink \
            "__DEV_PICKER__" $devHtml \
        ] $tpl]
    }

    proc _api_login {adm req} {
        set b [::lyn::http::json_body $req]
        set email [string trim [::lyn::json::jget_str $b email ""]]
        set pw [::lyn::json::jget_str $b password ""]
        foreach {key max} [list "admin-login:ip:[dict get $req remoteAddr]" 10 "admin-login:account:[string tolower $email]" 10] {
            set hit [::lyn::ratelimit::hit $key $max 60]
            if {![dict get $hit allowed]} {
                return [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 0] error [::lyn::json::jstr "Too many sign-in attempts. Try again in [dict get $hit retryAfter]s."]] 429 [list [list Retry-After [dict get $hit retryAfter]]]]
            }
        }
        if {[dict get $adm guard] eq "" && [_env_attempt $email $pw]} {
            # A new session of its own: whoever was signed in to the app before isn't any more
            ::lyn::auth::logout $req
            ::lyn::session::regenerate $req
            ::lyn::session::put _lyn_admin_env [_env_mark [env_account]]
            return [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 1] user [::lyn::json::obj id [::lyn::json::jstr env-admin] name [::lyn::json::jstr $email] role [::lyn::json::jstr admin]]]]
        }
        set u [::lyn::auth::check_credentials $email $pw]
        if {$u eq ""} {
            return [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 0] error [::lyn::json::jstr "Invalid credentials"]] 401]
        }
        if {[dict get $adm guard] eq "" && ![is_admin $u [dict get $adm ability]]} {
            return [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 0] error [::lyn::json::jstr "This account isn't an administrator"]] 403]
        }
        ::lyn::auth::login $u $req
        return [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 1] user [::lyn::json::from_dict $u {id}]]]
    }

    proc _render_forbidden {adm req} {
        set tpl [::lyn::studio::load_ui_resource admin_forbidden]
        if {$tpl eq ""} { return "<!doctype html><html><body><h1>403 Forbidden</h1></body></html>" }
        return [string map [list \
            "__BASE_JSON__" [::lyn::json::encode [::lyn::json::jstr [dict get $adm prefix]] 1] \
            "__ADMIN_TITLE__" [::lyn::html::escape [dict get $adm title]] \
            "__REASON__" [::lyn::html::escape [_why_forbidden $adm $req]] \
        ] $tpl]
    }

    proc _api_dev_login {adm req} {
        set why [_quick_refusal $adm $req]
        if {$why ne ""} { return [_no "There is no sign-in without a password: $why" 403] }
        set b [::lyn::http::json_body $req]
        set id [::lyn::json::jget_str $b id ""]
        if {$id eq ""} { set id [::lyn::json::jget_str $b email ""] }
        if {$id eq ""} { set id [::lyn::json::jget_int $b id 0] }
        set u [::lyn::auth::impersonate $id]
        if {$u eq ""} {
            return [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 0] error [::lyn::json::jstr "Account not found"]] 404]
        }
        ::lyn::session::put _lyn_admin_quick 1
        return [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 1] user [::lyn::json::from_dict $u {id}]]]
    }

    # ------------------------------------------------------------------ what resources/ui/admin.html asks for

    proc _field_json {f} {
        set type [dict get $f type]
        set out [list name [::lyn::json::jstr [dict get $f name]] label [::lyn::json::jstr [dict get $f label]] input [::lyn::json::jstr [dict get $f input]] \
            type [::lyn::json::jstr $type] required [::lyn::json::jbool [dict get $f required]]]
        foreach k {placeholder help step min max rows} { if {[dict exists $f $k]} { lappend out $k [::lyn::json::jstr [dict get $f $k]] } }
        if {[dict exists $f default]} { lappend out default [_default $f] }
        if {[dict exists $f options]} {
            set opts [list]
            foreach o [dict get $f options] { lappend opts [::lyn::json::obj value [::lyn::json::jstr $o] label [::lyn::json::jstr [humanize $o]]] }
            lappend out options [::lyn::json::jarr $opts]
        }
        return [::lyn::json::obj {*}$out]
    }

    proc _default {f} {
        set v [dict get $f default]
        if {[::lyn::json::is_jval $v]} { return $v }
        switch -- [dict get $f type] {
            int { return [::lyn::json::jint $v] }
            float { return [::lyn::json::jdouble $v] }
            bool { return [::lyn::json::jbool $v] }
        }
        return [::lyn::json::jstr $v]
    }

    proc _by_order {a b} {
        set c [expr {[lindex $a 0] - [lindex $b 0]}]
        return [expr {$c != 0 ? $c : [string compare -nocase [lindex $a 1] [lindex $b 1]]}]
    }

    proc _api_schema {adm} {
        variable groups; variable items
        set gMap $groups
        set sorted [list]
        dict for {id it} $items {
            if {[may_use $it]} { lappend sorted [list [dict get $it spec order] [dict get $it spec title] $it] }
        }
        set list [list]
        set counts [dict create]
        set byType [dict create]
        set kinds [dict create endpoint 0 rpc 0 admin_rpc 0]
        foreach entry [lsort -command ::lyn::admin::_by_order $sorted] {
            set it [lindex $entry 2]
            set sp [dict get $it spec]
            set key [string tolower [dict get $sp group]]
            if {![dict exists $gMap $key]} { dict set gMap $key [dict create name [dict get $sp group] icon "" order [dict get $sp order] description ""] }
            dict incr counts $key
            dict incr byType [dict get $sp type]
            # A function that pages call too is an ordinary server function
            set kind [dict get $it kind]
            if {[dict exists $it function] && [dict get $it function attributes isServer]} { set kind rpc }
            dict incr kinds $kind
            set params [list]; set upload 0
            foreach f [dict get $sp fields] {
                lappend params [_field_json $f]
                if {[dict get $f input] eq "file"} { set upload 1 }
            }
            set places [list]
            foreach {_ p} [regexp -all -inline {\{([^\}]+)\}} [dict get $it path]] { lappend places $p }
            lappend list [::lyn::json::obj id [::lyn::json::jstr [dict get $it id]] kind [::lyn::json::jstr $kind] fn [::lyn::json::jstr [dict get $it fn]] \
                method [::lyn::json::jstr [dict get $it method]] path [::lyn::json::jstr [dict get $it path]] placeholders [_strings $places] \
                group [::lyn::json::jstr [dict get $sp group]] groupSlug [::lyn::json::jstr [::lyn::util::slugify [dict get $sp group]]] type [::lyn::json::jstr [dict get $sp type]] \
                title [::lyn::json::jstr [dict get $sp title]] description [::lyn::json::jstr [dict get $sp description]] icon [::lyn::json::jstr [dict get $sp icon]] \
                order [::lyn::json::jint [dict get $sp order]] columns [_strings [dict get $sp columns]] confirm [::lyn::json::jstr [dict get $sp confirm]] \
                danger [::lyn::json::jbool [dict get $sp danger]] submitLabel [::lyn::json::jstr [dict get $sp submitLabel]] ability [::lyn::json::jstr [dict get $sp ability]] \
                autoLoad [::lyn::json::jbool [dict get $sp autoLoad]] hasUpload [::lyn::json::jbool $upload] params [::lyn::json::jarr $params] \
                discovery [::lyn::json::jstr [dict get $it discovery]] source [::lyn::json::jstr [_short_path $adm [dict get $it source]]]]
        }
        set tabs [list]
        dict for {key g} $gMap { if {[dict exists $counts $key]} { lappend tabs [list [dict get $g order] [dict get $g name] $g [dict get $counts $key]] } }
        set groupList [list]
        foreach entry [lsort -command ::lyn::admin::_by_order $tabs] {
            foreach {order name g count} $entry {}
            lappend groupList [::lyn::json::obj name [::lyn::json::jstr $name] slug [::lyn::json::jstr [::lyn::util::slugify $name]] icon [::lyn::json::jstr [dict get $g icon]] \
                order [::lyn::json::jint $order] description [::lyn::json::jstr [dict get $g description]] count [::lyn::json::jint $count]]
        }
        set u [::lyn::auth::user]
        set user [::lyn::json::jnull]
        if {$u ne ""} {
            set shown [dict create]
            foreach k {id name email role} { if {[dict exists $u $k]} { dict set shown $k [dict get $u $k] } }
            set user [::lyn::json::from_dict $shown {id}]
        }
        set mode [expr {[dict get $adm guard] ne "" ? "guard" : [dict get $adm requireLogin] ? "login" : "dev-loopback"}]
        return [_ok title [::lyn::json::jstr [dict get $adm title]] prefix [::lyn::json::jstr [dict get $adm prefix]] framework [::lyn::json::jstr Lyn-Tcl] \
            mode [::lyn::json::jstr $mode] user $user loggedIn [::lyn::json::jbool [expr {$u ne ""}]] loginAvailable [::lyn::json::jbool [dict get $adm requireLogin]] \
            studioUrl [::lyn::json::jstr [dict get $adm studioUrl]] \
            counts [::lyn::json::obj total [::lyn::json::jint [llength $list]] groups [::lyn::json::jint [llength $groupList]] endpoints [::lyn::json::jint [dict get $kinds endpoint]] \
                rpcs [::lyn::json::jint [dict get $kinds rpc]] adminRpcs [::lyn::json::jint [dict get $kinds admin_rpc]] byType [::lyn::json::from_dict $byType $::lyn::admin::types]] \
            groups [::lyn::json::jarr $groupList] items [::lyn::json::jarr $list] rbac [::lyn::json::jbool [_may_rbac $adm]] \
            rbacSummary [::lyn::json::obj roles [::lyn::json::jint [llength [::lyn::permissions::all_roles]]] groups [::lyn::json::jint [llength [::lyn::permissions::all_groups]]] \
                permissions [::lyn::json::jint [llength [_objects $adm]]]]]
    }

    proc _short_path {adm file} {
        set proj [dict get [::lyn::app::get [dict get $adm appId]] project]
        set root [expr {$proj ne "" ? "[dict get $proj rootDir]/" : ""}]
        return [expr {$root ne "" && [string first $root $file] == 0 ? [string range $file [string length $root] end] : $file}]
    }

    # {"id": "orders.add", "args": {"item": "Tea"}}: runs a function as a server function runs, with the same answers to errors
    proc _api_invoke {req} {
        variable items
        set body [::lyn::http::json_body $req]
        set id [::lyn::json::jget_str $body id ""]
        if {![dict exists $items $id]} { return [_no "There is no admin item '$id'" 404] }
        set it [dict get $items $id]
        if {![may_use $it]} { return [_no "You may not use this" 403] }
        if {[dict get $it kind] eq "endpoint"} { return [_no "$id is an endpoint: call [dict get $it method] [dict get $it path]"] }
        set given [::lyn::json::jget $body args [::lyn::json::jobj [dict create]]]
        set given [expr {[::lyn::json::jtype $given] eq "object" ? [::lyn::json::jval $given] : [dict create]}]
        set errors [dict create]
        foreach f [dict get $it spec fields] {
            set n [dict get $f name]
            if {[dict exists $given $n] && [::lyn::json::jtype [dict get $given $n]] ne "null" && !([dict get $f required] && [::lyn::json::jval [dict get $given $n]] eq "")} { continue }
            if {[dict exists $f default]} { dict set given $n [_default $f]
            } elseif {[dict get $f required]} { dict set errors $n [_strings [list "[dict get $f label] is required"]]
            } else { dict unset given $n }
        }
        if {[dict size $errors] > 0} {
            return [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 0] error [::lyn::json::jstr "Something is missing"] data [::lyn::json::obj errors [::lyn::json::jobj $errors]]] 422]
        }
        if {[dict exists $it function]} {
            set spec [dict get $it function]
            set args [list]
            foreach p [dict get $spec params] {
                set v [expr {[dict exists $given [dict get $p name]] ? [dict get $given [dict get $p name]] : [::lyn::json::jnull]}]
                # An input of the page gives whole numbers for a double, and text for what has no type
                lappend args $v
            }
        } else {
            set spec [dict create name $id params [list [dict create name args type object]] attributes [::lyn::attributes::empty] \
                handler [list ::lyn::admin::_run_registered [dict get $it handler]]]
            set args [list [::lyn::json::jobj $given]]
        }
        foreach {status answer headers} [::lyn::rpc::invoke_spec $spec $args $req] {}
        return [::lyn::http::response_json $answer $status $headers]
    }

    proc _run_registered {handler args req} {
        return [uplevel #0 [list {*}$handler [::lyn::json::jval [lindex $args 0]] $req]]
    }

    # ------------------------------------------------------------------ roles, groups and permissions

    # The permissions that Tcl code or an administrator defined, and those that the .lynt files ask for, each with
    # the places: {key label category description isCustom sources {{kind tag component file line} …}}
    proc _objects {adm} {
        set out [dict create]
        foreach o [::lyn::permissions::all_objects] { dict set out [dict get $o key] [dict merge $o {sources {}}] }
        set proj [dict get [::lyn::app::get [dict get $adm appId]] project]
        if {$proj ne ""} {
            foreach file [dict keys [dict get $proj compiledFiles]] {
                if {[catch {::lyn::project::_read $file} source]} { continue }
                set line 0; set owner ""
                foreach text [split $source \n] {
                    incr line
                    regexp {^\s*proc\s+([A-Za-z0-9_:]+)} $text -> owner
                    foreach {re kind} {{<([A-Za-z][A-Za-z0-9.]*)[^>]*\spermission="([^"]+)"} tag {()#\s*.*@Permission\s*\(\s*"([^"]+)"} attribute {()(?:isAllowed|permissions::allowed)[\s(]+["']?([A-Za-z0-9._:|*-]+)} code} {
                        foreach {_ tag keys} [regexp -all -inline $re $text] {
                            foreach key [::lyn::permissions::split_keys $keys] {
                                if {![dict exists $out $key]} {
                                    set category [humanize [lindex [split $key .:] 0]]
                                    dict set out $key [dict create key $key label [humanize [string map {: " "} $key]] category $category description "" isCustom 0 sources [list]]
                                }
                                set shown [expr {$kind eq "tag" ? "<$tag permission>" : $kind eq "attribute" ? "@Permission" : "isAllowed"}]
                                set o [dict get $out $key]
                                dict lappend o sources [dict create tag $shown component [expr {$kind eq "attribute" ? "" : $owner}] file [_short_path $adm $file] line $line]
                                dict set out $key $o
                            }
                        }
                    }
                }
            }
        }
        set list [list]
        foreach k [lsort [dict keys $out]] { lappend list [dict get $out $k] }
        return $list
    }

    proc _role_json {r groups} {
        set n 0
        foreach g $groups { if {[dict get $r id] in [dict get $g roleIds]} { incr n } }
        return [::lyn::json::obj id [::lyn::json::jint [dict get $r id]] name [::lyn::json::jstr [dict get $r name]] slug [::lyn::json::jstr [dict get $r slug]] \
            description [::lyn::json::jstr [dict get $r description]] isSystem [::lyn::json::jbool [dict get $r isSystem]] permissions [_strings [dict get $r permissions]] \
            permissionCount [::lyn::json::jint [llength [dict get $r permissions]]] groupCount [::lyn::json::jint $n]]
    }

    proc _group_json {g roles} {
        set ids [list]; set names [list]; set effective [list]
        foreach r $roles {
            if {[dict get $r id] ni [dict get $g roleIds]} { continue }
            lappend ids [::lyn::json::jint [dict get $r id]]
            lappend names [dict get $r name]
            lappend effective {*}[dict get $r permissions]
        }
        return [::lyn::json::obj id [::lyn::json::jint [dict get $g id]] name [::lyn::json::jstr [dict get $g name]] slug [::lyn::json::jstr [dict get $g slug]] \
            description [::lyn::json::jstr [dict get $g description]] roleIds [::lyn::json::jarr $ids] roles [_strings $names] memberIds [_strings [dict get $g memberIds]] \
            memberCount [::lyn::json::jint [llength [dict get $g memberIds]]] effectivePermissions [_strings [lsort -unique $effective]]]
    }

    proc _users {} {
        set out [list]
        foreach a [::lyn::auth::impersonatable_accounts 500] {
            set u [dict create name "" email "" role ""]
            foreach k {id name email role} { if {[dict exists $a $k]} { dict set u $k [dict get $a $k] } }
            if {[dict get $u name] eq ""} { dict set u name [dict get $u email] }
            lappend out $u
        }
        return $out
    }

    proc _api_rbac {adm} {
        set roles [::lyn::permissions::all_roles]
        set groups [::lyn::permissions::all_groups]
        set r [list]; foreach x $roles { lappend r [_role_json $x $groups] }
        set g [list]; foreach x $groups { lappend g [_group_json $x $roles] }
        set u [list]; foreach x [_users] { lappend u [::lyn::json::from_dict $x {id}] }
        set p [list]
        foreach o [_objects $adm] {
            set sources [list]
            foreach s [dict get $o sources] { lappend sources [::lyn::json::from_dict $s {line}] }
            lappend p [::lyn::json::obj key [::lyn::json::jstr [dict get $o key]] label [::lyn::json::jstr [dict get $o label]] category [::lyn::json::jstr [dict get $o category]] \
                description [::lyn::json::jstr [dict get $o description]] isCustom [::lyn::json::jbool [dict get $o isCustom]] sources [::lyn::json::jarr $sources]]
        }
        return [_ok dbAvailable [::lyn::json::jbool [::lyn::db::is_connected]] users [::lyn::json::jarr $u] roles [::lyn::json::jarr $r] groups [::lyn::json::jarr $g] permissions [::lyn::json::jarr $p]]
    }

    proc _find {list id} {
        foreach x $list { if {[dict get $x id] == $id} { return $x } }
        return ""
    }

    # POST makes or changes one (with its id), DELETE removes it
    proc _api_rbac_change {what method b} {
        if {$what eq "permissions"} {
            set key [::lyn::permissions::normalize_key [::lyn::json::jget_str $b key ""]]
            if {$method eq "DELETE"} { ::lyn::permissions::delete_custom $key; return [_ok] }
            if {![::lyn::permissions::is_valid_custom_key $key]} { ::lyn::throw_http 422 "A permission key has letters, digits, dots and dashes: orders.refund" }
            set label [::lyn::json::jget_str $b label ""]
            set category [::lyn::json::jget_str $b category ""]
            ::lyn::permissions::define $key $label [expr {$category eq "" ? "Custom" : $category}] [::lyn::json::jget_str $b description ""] 1
            return [_ok permission [::lyn::json::from_dict [dict create key $key label $label]]]
        }
        set id [::lyn::json::jget_int $b id 0]
        set all [expr {$what eq "roles" ? [::lyn::permissions::all_roles] : [::lyn::permissions::all_groups]}]
        set old [_find $all $id]
        if {($id != 0 || $method eq "DELETE") && $old eq ""} { ::lyn::throw_http 404 "There is no such [string range $what 0 end-1]" }
        if {$method eq "DELETE"} {
            if {$what eq "roles"} { ::lyn::permissions::delete_role $id } else { ::lyn::permissions::delete_group $id }
            return [_ok]
        }
        set name [string trim [::lyn::json::jget_str $b name ""]]
        if {$name eq ""} { ::lyn::throw_http 422 "A name is required" }
        set slug [string trim [::lyn::json::jget_str $b slug ""]]
        if {$slug eq ""} { set slug [expr {$old ne "" ? [dict get $old slug] : $name}] }
        set slug [::lyn::util::slugify $slug]
        foreach x $all { if {[dict get $x slug] eq $slug && [dict get $x id] != $id} { ::lyn::throw_http 422 "'$slug' exists already" } }
        set description [::lyn::json::jget_str $b description ""]
        set empty [::lyn::json::jarr [list]]
        if {$what eq "roles"} {
            set perms [::lyn::json::unwrap [::lyn::json::jget $b permissions $empty]]
            if {$id != 0} { set r [::lyn::permissions::update_role $id $name $description $perms $slug]
            } else { set r [::lyn::permissions::create_role $name $slug $description $perms 0] }
            return [_ok role [_role_json $r [::lyn::permissions::all_groups]]]
        }
        set roleIds [::lyn::json::unwrap [::lyn::json::jget $b roleIds $empty]]
        set members [::lyn::json::unwrap [::lyn::json::jget $b memberIds $empty]]
        foreach rid $roleIds { if {[_find [::lyn::permissions::all_roles] $rid] eq ""} { ::lyn::throw_http 422 "There is no role #$rid" } }
        if {$id != 0} { set g [::lyn::permissions::update_group $id $name $description $roleIds $members $slug]
        } else { set g [::lyn::permissions::create_group $name $slug $description $roleIds $members] }
        return [_ok group [_group_json $g [::lyn::permissions::all_roles]]]
    }

    # Why one user may or may not do something
    proc _api_rbac_inspect {req} {
        set q [dict get $req query]
        set id [expr {[dict exists $q userId] ? [dict get $q userId] : ""}]
        set check [string trim [expr {[dict exists $q check] ? [dict get $q check] : ""}]]
        set u [dict create id $id]
        set mine [list]; set via [dict create]
        foreach g [::lyn::permissions::all_groups] {
            if {$id ni [dict get $g memberIds]} { continue }
            lappend mine [::lyn::json::from_dict [dict create name [dict get $g name]]]
            foreach r [dict get $g roleIds] { dict lappend via $r [dict get $g name] }
        }
        foreach r [::lyn::permissions::roles_of $id] { dict lappend via $r "the user" }
        set roles [list]
        foreach r [::lyn::permissions::all_roles] {
            if {![dict exists $via [dict get $r id]]} { continue }
            lappend roles [::lyn::json::obj name [::lyn::json::jstr [dict get $r name]] slug [::lyn::json::jstr [dict get $r slug]] \
                sources [_strings [dict get $via [dict get $r id]]] permissions [_strings [dict get $r permissions]]]
        }
        set out [list groups [::lyn::json::jarr $mine] roles [::lyn::json::jarr $roles] permissions [_strings [::lyn::permissions::effective_permissions $u]]]
        if {$check ne ""} { lappend out check [::lyn::json::obj key [::lyn::json::jstr $check] allowed [::lyn::json::jbool [::lyn::permissions::allowed $check $u]]] }
        return [_ok {*}$out]
    }
}
