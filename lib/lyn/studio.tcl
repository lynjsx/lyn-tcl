# lib/lyn/studio.tcl — Lyn Studio (`/_lyn/studio`), for development: routes, database, queue, requests

namespace eval ::lyn::studio {
    variable prefix "/_lyn/studio"
    variable header_name "X-Lyn-Studio"

    proc load_ui_resource {name} {
        set p [file join [::lyn::root_dir] resources ui "${name}.html"]
        if {![file isfile $p]} { return "" }
        set fh [open $p r]
        fconfigure $fh -encoding utf-8
        set txt [read $fh]
        close $fh
        return $txt
    }

    proc new {appId profId {allowedHosts {}} {guardCmd ""} {adminPrefix ""}} {
        return [dict create \
            appId $appId \
            profiler $profId \
            allowedHosts $allowedHosts \
            guard $guardCmd \
            adminPrefix $adminPrefix \
        ]
    }

    # H-01: Refuse in production, non-loopback peer IP (unless custom guard), disallowed Host, or cross-origin
    proc refuse_request {st req} {
        if {[::lyn::env::is_production]} {
            return [_wrap_resp [::lyn::http::response_json [::lyn::json::obj error [::lyn::json::jstr "Studio disabled in production (H-01)"]] 403]]
        }
        set guard [dict get $st guard]
        if {$guard ne ""} {
            if {![uplevel #0 [list {*}$guard $req]]} {
                return [_wrap_resp [::lyn::http::response_json [::lyn::json::obj error [::lyn::json::jstr "Studio access denied by guard"]] 403]]
            }
        } else {
            set why [::lyn::http::not_this_computer $req [dict get $st allowedHosts]]
            if {$why ne ""} {
                return [_wrap_resp [::lyn::http::response_json [::lyn::json::obj error [::lyn::json::jstr "Lyn Studio refuses: $why"]] 403]]
            }
        }
        if {[::lyn::http::is_cross_site $req]} {
            return [_wrap_resp [::lyn::http::response_json [::lyn::json::obj error [::lyn::json::jstr "Cross-origin Studio request refused (H-01)"]] 403]]
        }
        return ""
    }

    proc _require_mutation {req} {
        variable header_name
        if {[dict get $req method] ne "POST"} {
            return [_wrap_resp [::lyn::http::response_json [::lyn::json::obj error [::lyn::json::jstr "Method not allowed"]] 405]]
        }
        if {[::lyn::http::header $req $header_name ""] ne "1"} {
            return [_wrap_resp [::lyn::http::response_json [::lyn::json::obj error [::lyn::json::jstr "Missing $header_name: 1 header"]] 403]]
        }
        return ""
    }

    proc _wrap_resp {res} {
        set res [::lyn::http::set_header $res "Cache-Control" "no-store"]
        set res [::lyn::http::set_header $res "X-Content-Type-Options" "nosniff"]
        set res [::lyn::http::set_header $res "X-Frame-Options" "DENY"]
        set res [::lyn::http::set_header $res "Referrer-Policy" "no-referrer"]
        return $res
    }

    proc handle {st req} {
        variable prefix
        set ref [refuse_request $st $req]
        if {$ref ne ""} { return $ref }
        set path [dict get $req path]
        set sub [string range $path [string length $prefix] end]
        if {$sub eq "" || $sub eq "/"} {
            return [_wrap_resp [::lyn::http::response_html [_render_dashboard $st]]]
        }
        if {![string match "/api/*" $sub]} {
            return [_wrap_resp [::lyn::http::response_text "Not Found" 404]]
        }
        set action [string range $sub 5 end]
        switch -- $action {
            overview      { return [_wrap_resp [_api_overview $st]] }
            routes        { return [_wrap_resp [_api_routes $st]] }
            graph         { return [_wrap_resp [_api_graph $st]] }
            services      { return [_wrap_resp [_api_services $st]] }
            middlewares   { return [_wrap_resp [_api_middlewares $st]] }
            impersonation { return [_wrap_resp [_api_impersonation]] }
            impersonation/start {
                set m [_require_mutation $req]; if {$m ne ""} { return $m }
                return [_wrap_resp [_api_impersonation_start $req]]
            }
            impersonation/stop {
                set m [_require_mutation $req]; if {$m ne ""} { return $m }
                ::lyn::auth::stop_impersonating
                return [_wrap_resp [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 1]]]]
            }
            db/tables     { return [_wrap_resp [_api_db_tables]] }
            db/rows       { return [_wrap_resp [_api_db_rows $req]] }
            db/query {
                set m [_require_mutation $req]; if {$m ne ""} { return $m }
                return [_wrap_resp [_api_db_query $req]]
            }
            migrations    { return [_wrap_resp [_api_migrations $st]] }
            migrations/run {
                set m [_require_mutation $req]; if {$m ne ""} { return $m }
                return [_wrap_resp [_api_migrations_run $st]]
            }
            migrations/rollback {
                set m [_require_mutation $req]; if {$m ne ""} { return $m }
                return [_wrap_resp [_api_migrations_rollback $st]]
            }
            queue         { return [_wrap_resp [_api_queue]] }
            queue/work {
                set m [_require_mutation $req]; if {$m ne ""} { return $m }
                set ran [::lyn::queue::work "default" 10]
                return [_wrap_resp [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 1] processed [::lyn::json::jint $ran]]]]
            }
            queue/retry {
                set m [_require_mutation $req]; if {$m ne ""} { return $m }
                set cnt [::lyn::queue::retry_failed [_one_or_all $req]]
                return [_wrap_resp [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 1] retried [::lyn::json::jint $cnt]]]]
            }
            queue/forget {
                set m [_require_mutation $req]; if {$m ne ""} { return $m }
                return [_wrap_resp [_ok removed [::lyn::json::jint [::lyn::queue::forget_failed [_one_or_all $req]]]]]
            }
            profiler      { return [_wrap_resp [_api_profiler $st]] }
            profiler/clear {
                set m [_require_mutation $req]; if {$m ne ""} { return $m }
                ::lyn::dev::profiler_clear [dict get $st profiler]
                return [_wrap_resp [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 1]]]]
            }
            diagnostics   { return [_wrap_resp [_api_diagnostics $st]] }
            ui/catalog    { return [_wrap_resp [_api_ui_catalog $st]] }
            ui/add - ui/crud - ui/install {
                set m [_require_mutation $req]; if {$m ne ""} { return $m }
                return [_wrap_resp [_api_ui_write $st $req [lindex [split $action /] 1]]]
            }
            ui/export {
                set m [_require_mutation $req]; if {$m ne ""} { return $m }
                return [_wrap_resp [_api_ui_export $st $req]]
            }
            default {
                return [_wrap_resp [::lyn::http::response_json [::lyn::json::obj error [::lyn::json::jstr "Unknown Studio API endpoint '$action'"]] 404]]
            }
        }
    }

    proc _render_dashboard {st} {
        set tpl [load_ui_resource studio]
        if {$tpl eq ""} {
            return "<!doctype html><html><body><h1>Lyn Studio</h1></body></html>"
        }
        set adminPref [dict get $st adminPrefix]
        set adminJson [expr {$adminPref ne "" ? [::lyn::json::encode [::lyn::json::jstr $adminPref] 1] : "null"}]
        set page [string map [list "__ADMIN_PREFIX_JSON__" $adminJson] $tpl]
        # The component graph view, the same file in every Lyn port
        set graph [file join [::lyn::root_dir] resources ui studio-graph.js]
        if {[file isfile $graph]} {
            set fh [open $graph r]
            fconfigure $fh -encoding utf-8
            set js [read $fh]
            close $fh
            set at [string last "</body>" $page]
            if {$at >= 0} { set page "[string range $page 0 [expr {$at - 1}]]<script>\n$js</script>\n[string range $page $at end]" }
        }
        return $page
    }

    # ------------------------------------------------------------------ what resources/ui/studio.html asks for

    proc _ok {args} { return [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 1] {*}$args]] }
    proc _no {message {status 400}} { return [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 0] error [::lyn::json::jstr $message]] $status] }
    proc _strings {list} {
        set out [list]
        foreach v $list { lappend out [::lyn::json::jstr $v] }
        return [::lyn::json::jarr $out]
    }
    proc _project {st} { return [dict get [::lyn::app::get [dict get $st appId]] project] }
    proc _root {st} {
        set proj [_project $st]
        return [expr {$proj ne "" ? [dict get $proj rootDir] : [pwd]}]
    }
    proc _driver {} { return [lindex [split [::lyn::db::dsn] :] 0] }

    proc _api_overview {st} {
        set proj [_project $st]
        set tbl [::lyn::app::routes [dict get $st appId]]
        set files [expr {$proj ne "" ? [dict get $proj compiledFiles] : [dict create]}]
        set total 0; set interactive 0
        dict for {_ f} $files {
            foreach c [dict get $f components] {
                incr total
                if {[dict get $c isInteractive]} { incr interactive }
            }
        }
        set errors 0
        foreach e [::lyn::dev::profiler_entries [dict get $st profiler]] { if {[dict get $e status] >= 500} { incr errors } }
        return [_ok \
            framework [::lyn::json::jstr "Lyn-Tcl"] version [::lyn::json::jstr $::lyn::version] tclVersion [::lyn::json::jstr [info patchlevel]] \
            root [::lyn::json::jstr [_root $st]] navigation [::lyn::json::jstr [expr {$proj ne "" ? [dict get $proj config navigation] : ""}]] \
            filesCount [::lyn::json::jint [dict size $files]] refreshMs [::lyn::json::jint $::lyn::project::last_refresh_ms] \
            componentsCount [::lyn::json::jint $total] interactiveComponentsCount [::lyn::json::jint $interactive] \
            staticComponentsCount [::lyn::json::jint [expr {$total - $interactive}]] \
            pagesCount [::lyn::json::jint [llength [dict get $tbl pages]]] endpointsCount [::lyn::json::jint [llength [dict get $tbl endpoints]]] \
            serverFunctionsCount [::lyn::json::jint [llength [::lyn::rpc::all]]] \
            dbConnected [::lyn::json::jbool [::lyn::db::is_connected]] dbDriver [::lyn::json::jstr [_driver]] \
            tablesCount [::lyn::json::jint [llength [::lyn::db::tables]]] \
            recentRequests [::lyn::json::jint [llength [::lyn::dev::profiler_entries [dict get $st profiler]]]] recentErrors [::lyn::json::jint $errors] \
            env [::lyn::json::from_dict [::lyn::env::masked_dict]]]
    }

    # The guards of a page, endpoint or function as they are written: @Auth, @Can("x")…
    proc _guards {attrs} {
        set out [list]
        if {[dict exists $attrs requireAuth] && [dict get $attrs requireAuth]} { lappend out @Auth }
        foreach {key word} {abilities Can permissions Permission middlewares Middleware} {
            if {[dict exists $attrs $key]} { foreach v [dict get $attrs $key] { lappend out "@${word}(\"$v\")" } }
        }
        if {[dict exists $attrs rateLimit] && [dict get $attrs rateLimit] ne ""} {
            lappend out "@RateLimit([dict get $attrs rateLimit max], [dict get $attrs rateLimit window])"
        }
        if {[dict exists $attrs service] && [dict get $attrs service] ne ""} { lappend out "@Service(\"[dict get $attrs service]\")" }
        return $out
    }
    proc _attrs_of {item} { return [expr {[dict exists $item attributes] ? [dict get $item attributes] : [dict create]}] }

    # Every page, endpoint and server function: {kind method target symbol attributes spec}
    proc _everything {st} {
        set tbl [::lyn::app::routes [dict get $st appId]]
        set out [list]
        foreach p [dict get $tbl pages] { lappend out [list page GET [dict get $p pattern] [dict get $p componentName] [_attrs_of $p] $p] }
        foreach e [dict get $tbl endpoints] { lappend out [list endpoint [dict get $e method] [dict get $e pattern] [dict get $e name] [_attrs_of $e] $e] }
        foreach r [::lyn::rpc::all] { lappend out [list rpc POST [dict get $r name] [expr {[::lyn::rpc::is_open $r] ? "" : "no page calls it: 404"}] [_attrs_of $r] $r] }
        return $out
    }

    proc _api_routes {st} {
        foreach k {page endpoint rpc} { set $k [list] }
        foreach item [_everything $st] {
            foreach {kind method target symbol attrs spec} $item {}
            set fields [list attributes [_strings [_guards $attrs]]]
            switch -- $kind {
                page { lappend fields path [::lyn::json::jstr $target] component [::lyn::json::jstr $symbol] }
                endpoint { lappend fields method [::lyn::json::jstr $method] path [::lyn::json::jstr $target] function [::lyn::json::jstr $symbol] }
                rpc {
                    set ps [list]
                    foreach p [dict get $spec params] { lappend ps [::lyn::json::from_dict [dict create name [dict get $p name] type [dict get $p type]]] }
                    lappend fields function [::lyn::json::jstr $target] params [::lyn::json::jarr $ps]
                }
            }
            lappend $kind [::lyn::json::obj {*}$fields]
        }
        return [_ok pages [::lyn::json::jarr $page] endpoints [::lyn::json::jarr $endpoint] serverFunctions [::lyn::json::jarr $rpc]]
    }

    # Components, their props, what renders what, pages and layouts, and who reads or writes each context
    proc _api_graph {st} {
        set proj [_project $st]
        if {$proj eq ""} { return [_no "This app has no project of .lynt files" 404] }
        if {[catch {::lyn::graph::build $proj} graph]} { return [_no $graph 500] }
        return [::lyn::http::response_json $graph]
    }

    proc _api_services {st} {
        set out [list]
        set functions [dict create]
        foreach r [::lyn::rpc::all] {
            set a [_attrs_of $r]
            if {[dict exists $a service]} { dict lappend functions [dict get $a service] [dict get $r name] }
        }
        dict for {name urls} $::lyn::mesh::services {
            lappend out [::lyn::json::obj name [::lyn::json::jstr $name] url [::lyn::json::jstr [join $urls ", "]] functions [_strings [expr {[dict exists $functions $name] ? [dict get $functions $name] : [list]}]] \
                signed [::lyn::json::jbool [::lyn::mesh::is_configured]]]
        }
        return [_ok self [::lyn::json::jstr [expr {$::lyn::mesh::self eq "" ? "gateway" : $::lyn::mesh::self}]] services [::lyn::json::jarr $out]]
    }

    proc _api_middlewares {st} {
        set app [::lyn::app::get [dict get $st appId]]
        set routes [list]
        foreach item [_everything $st] {
            foreach {kind method target symbol attrs spec} $item {}
            set guards [_guards $attrs]
            set protected 0
            foreach g $guards { if {![string match @RateLimit* $g] && ![string match @Service* $g]} { set protected 1 } }
            lappend routes [::lyn::json::obj kind [::lyn::json::jstr $kind] method [::lyn::json::jstr $method] target [::lyn::json::jstr $target] \
                symbol [::lyn::json::jstr $symbol] middlewares [_strings $guards] protected [::lyn::json::jbool $protected]]
        }
        set builtin [list]
        foreach {name usage text} {
            @Auth {# @Auth} {Only for signed-in visitors. # @Auth("gate") also asks a gate.}
            @Can {# @Can("edit-post")} {Asks a gate: ::lyn::auth::define_gate edit-post command}
            @Permission {# @Permission("orders.edit")} {Asks the roles and groups of the visitor}
            @RateLimit {# @RateLimit(20, 60)} {20 calls in 60 seconds from one address}
            @Middleware {# @Middleware("name")} {One of yours: ::lyn::middleware::register_named name command. A name that isn't registered refuses.}
            security_headers {::lyn::middleware::security_headers_mw} {CSP, HSTS over HTTPS and the other headers}
            cors {::lyn::middleware::cors_mw} {Answers the origins that you list}
            trusted_proxies {::lyn::middleware::trusted_proxies_mw} {Takes the visitor's address from your own proxies only}
            request_id {::lyn::middleware::request_id_mw} {Gives each request an id}
        } { lappend builtin [::lyn::json::from_dict [dict create name $name usage $usage description $text]] }
        return [_ok global [_strings [dict get $app middlewareNames]] routes [::lyn::json::jarr $routes] builtin [::lyn::json::jarr $builtin]]
    }

    proc _api_impersonation {} {
        set u [::lyn::auth::user]
        set accs [list]
        foreach a [::lyn::auth::impersonatable_accounts 50] { lappend accs [::lyn::json::from_dict $a {id}] }
        return [_ok currentUser [expr {$u ne "" ? [::lyn::json::from_dict $u {id}] : [::lyn::json::jnull]}] \
            isImpersonating [::lyn::json::jbool [::lyn::auth::is_impersonating]] accounts [::lyn::json::jarr $accs]]
    }

    proc _api_impersonation_start {req} {
        set body [::lyn::http::json_body $req]
        set id [::lyn::json::jget_str $body id ""]
        if {$id eq ""} { set id [::lyn::json::jget_str $body email ""] }
        set u [::lyn::auth::impersonate $id]
        if {$u eq ""} {
            return [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 0] error [::lyn::json::jstr "Account not found"]] 404]
        }
        return [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 1] user [::lyn::json::from_dict $u {id}]]]
    }

    proc _columns {table} {
        set out [list]
        foreach c [::lyn::db::columns $table] { lappend out [::lyn::json::from_dict [dict create name [dict get $c name] type [dict get $c type]]] }
        return [::lyn::json::jarr $out]
    }

    proc _api_db_tables {} {
        set out [list]
        foreach t [::lyn::db::tables] {
            lappend out [::lyn::json::obj name [::lyn::json::jstr $t] rows [::lyn::json::jint [::lyn::db::qb_count [::lyn::db::qb $t]]] columns [_columns $t]]
        }
        return [_ok connected [::lyn::json::jbool [::lyn::db::is_connected]] driver [::lyn::json::jstr [_driver]] tables [::lyn::json::jarr $out]]
    }

    proc _api_db_rows {req} {
        set q [dict get $req query]
        set tbl [expr {[dict exists $q table] ? [dict get $q table] : ""}]
        if {![::lyn::db::is_valid_ident $tbl] || $tbl ni [::lyn::db::tables]} { return [_no "There is no table '$tbl'" 404] }
        set lim [expr {max(1, min(200, [::lyn::util::as_int [expr {[dict exists $q limit] ? [dict get $q limit] : 50}] 50]))}]
        set off [expr {max(0, [::lyn::util::as_int [expr {[dict exists $q offset] ? [dict get $q offset] : 0}] 0])}]
        set items [list]
        foreach r [::lyn::db::qb_get [::lyn::db::qb_offset [::lyn::db::qb_limit [::lyn::db::qb $tbl] $lim] $off]] {
            # Password hashes and keys aren't for the screen
            dict for {k v} $r { if {$v ne "" && [::lyn::env::_is_sensitive_key $k]} { dict set r $k "••••••••" } }
            lappend items [::lyn::json::from_dict $r]
        }
        return [_ok table [::lyn::json::jstr $tbl] total [::lyn::json::jint [::lyn::db::qb_count [::lyn::db::qb $tbl]]] columns [_columns $tbl] items [::lyn::json::jarr $items]]
    }

    proc _api_db_query {req} {
        set body [::lyn::http::json_body $req]
        set sql [string trim [::lyn::json::jget_str $body sql ""]]
        set allowWrite [::lyn::json::jget_bool $body allowWrite 0]
        if {$sql eq ""} {
            return [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 0] error [::lyn::json::jstr "Empty SQL query"]] 400]
        }
        # One statement that only reads: "WITH … DELETE", "PRAGMA x = 1" and "SELECT 1; DELETE …" write
        regsub -all {'(?:[^']|'')*'|"[^"]*"|--[^\n]*|/\*.*?\*/} $sql " " bare
        set isSelect [expr {[regexp -nocase {^\s*(SELECT|PRAGMA|EXPLAIN|WITH)\y} $bare] && ![regexp {;\s*\S} $bare] &&
            ![regexp -nocase {\y(INSERT|UPDATE|DELETE|REPLACE\s+INTO|DROP|ALTER|CREATE|ATTACH|VACUUM|load_extension|writefile)\y} $bare] &&
            !([regexp -nocase {^\s*PRAGMA} $bare] && [regexp {=} $bare])}]
        if {!$isSelect && !$allowWrite} {
            return [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 0] error [::lyn::json::jstr "Write SQL requires allowWrite=true"]] 403]
        }
        if {[catch {
            if {$isSelect} { set rows [::lyn::db::query $sql] } else { set changed [::lyn::db::execute $sql] }
        } err]} { return [_no $err] }
        if {!$isSelect} { return [_ok affected [::lyn::json::jint $changed]] }
        set out [list]
        foreach r $rows { lappend out [::lyn::json::from_dict $r] }
        return [_ok rows [::lyn::json::jarr $out] count [::lyn::json::jint [llength $out]]]
    }

    proc _api_migrations {st} {
        set dir [file join [_root $st] database migrations]
        set items [list]
        if {[file isdirectory $dir] && [::lyn::db::is_connected]} {
            foreach m [::lyn::migrations::status $dir] {
                set ran [expr {[dict get $m status] eq "applied"}]
                lappend items [::lyn::json::obj migration [::lyn::json::jstr [dict get $m name]] status [::lyn::json::jstr [expr {$ran ? "ran" : "pending"}]] \
                    batch [expr {$ran ? [::lyn::json::jint [dict get $m batch]] : [::lyn::json::jnull]}] \
                    ran_at [expr {$ran ? [::lyn::json::jstr [clock format [dict get $m appliedAt] -format "%Y-%m-%d %H:%M:%S"]] : [::lyn::json::jnull]}]]
            }
        }
        return [_ok directory [::lyn::json::jstr $dir] migrations [::lyn::json::jarr $items]]
    }

    proc _api_migrations_run {st} {
        set app [::lyn::app::get [dict get $st appId]]
        set proj [dict get $app project]
        set dir [expr {$proj ne "" ? [file join [dict get $proj rootDir] database migrations] : ""}]
        set ran [expr {$dir ne "" && [file isdirectory $dir] ? [::lyn::migrations::migrate $dir] : [list]}]
        set arr [list]; foreach r $ran { lappend arr [::lyn::json::jstr $r] }
        return [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 1] ran [::lyn::json::jarr $arr]]]
    }

    proc _api_migrations_rollback {st} {
        set app [::lyn::app::get [dict get $st appId]]
        set proj [dict get $app project]
        set dir [expr {$proj ne "" ? [file join [dict get $proj rootDir] database migrations] : ""}]
        set rolled [expr {$dir ne "" && [file isdirectory $dir] ? [::lyn::migrations::rollback $dir] : [list]}]
        set arr [list]; foreach r $rolled { lappend arr [::lyn::json::jstr $r] }
        return [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 1] rolledBack [::lyn::json::jarr $arr]]]
    }

    proc _api_queue {} {
        set jobs [list]; set failed [list]; set progress [list]
        if {[::lyn::db::is_connected]} {
            foreach j [::lyn::queue::waiting 25] {
                lappend jobs [::lyn::json::obj id [::lyn::json::jint [dict get $j id]] queue [::lyn::json::jstr [dict get $j queue]] name [::lyn::json::jstr [dict get $j name]] \
                    priority [::lyn::json::jint [dict get $j priority]] attempts [::lyn::json::jint [dict get $j attempts]] maxAttempts [::lyn::json::jint [dict get $j max_attempts]] \
                    availableAt [::lyn::json::jint [dict get $j available_at]] reservedAt [expr {[dict get $j reserved_at] ne "" ? [::lyn::json::jint [dict get $j reserved_at]] : [::lyn::json::jnull]}] \
                    payload [_redact [::lyn::json::parse [dict get $j payload]]] lastError [::lyn::json::jstr [dict get $j last_error]]]
            }
            foreach f [::lyn::queue::failed 25] {
                dict set f payload [::lyn::json::encode [_redact [::lyn::json::parse [dict get $f payload]]]]
                lappend failed [::lyn::json::from_dict $f {id attempts failed_at}]
            }
            foreach p [::lyn::queue::recent_progress 25] {
                lappend progress [::lyn::json::from_dict [dict create jobId [dict get $p job_id] queue [dict get $p queue] name [dict get $p name] status [dict get $p status] \
                    progress [dict get $p progress] message [dict get $p message] error [dict get $p error] updatedAt [dict get $p updated_at]] {jobId progress updatedAt}]
            }
        }
        return [_ok stats [::lyn::json::from_dict [::lyn::queue::stats] {pending delayed reserved failed}] \
            jobs [::lyn::json::jarr $jobs] failed [::lyn::json::jarr $failed] progress [::lyn::json::jarr $progress]]
    }

    # {all: true} or {id: 7}: "" means all of them
    proc _one_or_all {req} {
        set body [::lyn::http::json_body $req]
        if {[::lyn::json::jget_bool $body all 0]} { return "" }
        return [::lyn::util::as_int [::lyn::json::jget_str $body id 0] 0]
    }

    # A typed value without the secrets in it
    proc _redact {v} { return [::lyn::dev::redact $v] }

    proc _api_profiler {st} {
        set entries [list]
        foreach e [::lyn::dev::profiler_entries [dict get $st profiler]] {
            set qs [list]; set ms 0
            foreach q [dict get $e queries] {
                incr ms [dict get $q durationMs]
                lappend qs [::lyn::json::obj sql [::lyn::json::jstr [string trim [dict get $q sql]]] durationMs [::lyn::json::jint [dict get $q durationMs]] rows [::lyn::json::jstr [dict get $q rows]]]
            }
            set user [dict get $e user]
            lappend entries [::lyn::json::obj \
                id [::lyn::json::jstr [dict get $e id]] time [::lyn::json::jstr [dict get $e time]] method [::lyn::json::jstr [dict get $e method]] \
                path [::lyn::json::jstr [dict get $e path]] uri [::lyn::json::jstr [dict get $e uri]] ip [::lyn::json::jstr [dict get $e ip]] \
                status [::lyn::json::jint [dict get $e status]] durationMs [::lyn::json::jint [dict get $e durationMs]] \
                route [::lyn::json::from_dict [dict create kind [dict get $e kind] handler [dict get $e handler]]] \
                params [::lyn::json::obj query [dict get $e query] body [dict get $e body]] headers [::lyn::json::from_dict [dict get $e headers]] \
                response [::lyn::json::obj size [::lyn::json::jint [dict get $e size]] headers [::lyn::json::from_dict [dict get $e responseHeaders]]] \
                context [::lyn::json::obj user [expr {$user eq "" ? [::lyn::json::jnull] : [::lyn::json::from_dict $user {id}]}] isImpersonating [::lyn::json::jbool [dict get $e impersonating]]] \
                queryCount [::lyn::json::jint [dict get $e queryCount]] totalSqlMs [::lyn::json::jint $ms] queries [::lyn::json::jarr $qs] error [::lyn::json::jstr [dict get $e error]]]
        }
        return [_ok entries [::lyn::json::jarr $entries]]
    }

    proc _api_diagnostics {st} {
        set proj [_project $st]
        set problems [list]; set files 0
        if {$proj ne ""} {
            set files [dict size [dict get $proj compiledFiles]]
            foreach e [::lyn::project::check $proj] {
                set file [dict get $e file]
                set root [_root $st]/
                if {[string match $root* $file]} { set file [string range $file [string length $root] end] }
                lappend problems [::lyn::json::from_dict [dict create file $file line [dict get $e line] column [dict get $e column] message [dict get $e message]] {line column}]
            }
        }
        return [_ok files [::lyn::json::jint $files] problems [::lyn::json::jarr $problems]]
    }

    proc _components_dir {st} { return [file join [_root $st] ui components] }

    proc _api_ui_catalog {st} {
        set out [list]
        foreach c [::lyn::uikit::list_components] {
            lappend out [::lyn::json::obj name [::lyn::json::jstr [dict get $c name]] description [::lyn::json::jstr [dict get $c description]] \
                tags [_strings [list [dict get $c category]]] installed [::lyn::json::jbool [file exists [file join [_components_dir $st] [dict get $c name].lynt]]]]
        }
        set files [list]
        foreach f [lsort [glob -nocomplain -tails -directory [_components_dir $st] *.lynt]] { lappend files $f }
        return [_ok componentsDir [::lyn::json::jstr ui/components] catalog [::lyn::json::jarr $out] files [_strings $files]]
    }

    # Writes files, all of them or none: {path text …}. Answers with the first path.
    proc _write_files {st files force} {
        foreach {path text} $files { if {!$force && [file exists [file join [_root $st] $path]]} { return [_no "$path exists already" 409] } }
        foreach {path text} $files {
            set full [file join [_root $st] $path]
            file mkdir [file dirname $full]
            set fh [open $full w]; fconfigure $fh -encoding utf-8; puts -nonewline $fh $text; close $fh
        }
        set all [list]; foreach {path text} $files { lappend all $path }
        return [_ok path [::lyn::json::jstr [lindex $all 0]] files [_strings $all]]
    }

    proc _api_ui_write {st req what} {
        set b [::lyn::http::json_body $req]
        set force [::lyn::json::jget_bool $b force 0]
        set rc [catch {
            switch -- $what {
                add {
                    set name [::lyn::json::jget_str $b name ""]
                    set files [list ui/components/$name.lynt [::lyn::uikit::source_of $name]]
                }
                crud { set files [::lyn::uikit::crud_files [::lyn::json::jget_str $b model ""] [expr {![::lyn::json::jget_bool $b public 0]}]] }
                install {
                    set bundle [::lyn::json::parse [::lyn::json::jget_str $b bundle ""]]
                    if {[::lyn::json::jget_str $bundle schema ""] ne "lyn-ui/v1"} { error "This isn't a lyn-ui/v1 bundle" }
                    set name [::lyn::json::jget_str $bundle name ""]
                    ::lyn::uikit::_check_name $name
                    set source [::lyn::json::jget_str $bundle source ""]
                    ::lyn::compiler::parse_source $source $name.lynt
                    set files [list ui/components/$name.lynt $source]
                }
            }
        } err]
        if {$rc} { return [_no $err] }
        return [_write_files $st $files $force]
    }

    proc _api_ui_export {st req} {
        set b [::lyn::http::json_body $req]
        set file [::lyn::json::jget_str $b file ""]
        if {$file ni [glob -nocomplain -tails -directory [_components_dir $st] *.lynt]} { return [_no "There is no component file '$file'" 404] }
        set fh [open [file join [_components_dir $st] $file]]; fconfigure $fh -encoding utf-8; set source [read $fh]; close $fh
        set name [::lyn::json::jget_str $b name ""]
        if {$name eq "" && ![regexp {proc\s+([A-Z][A-Za-z0-9]*)\s} $source -> name]} { return [_no "$file has no component"] }
        set bundle [dict create schema lyn-ui/v1 name $name source $source]
        foreach k {version author description} { dict set bundle $k [::lyn::json::jget_str $b $k ""] }
        return [_ok bundle [::lyn::json::from_dict $bundle]]
    }

}
