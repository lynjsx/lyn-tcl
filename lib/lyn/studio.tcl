# lib/lyn/studio.tcl — Lyn Studio (`/_lyn/studio`), for development. The page is the same file in every Lyn framework
# (resources/ui/studio.html); what it asks for is described in docs/studio-api.md.

namespace eval ::lyn::studio {
    variable prefix "/_lyn/studio"

    # action → {guard proc}. read: any method. call: only from Studio's own page. change: that, with POST. frame: only for a
    # frame in Studio's page
    variable actions {
        overview {read _overview}
        routes {read _routes}
        graph {read _graph}
        services {read _services}
        middlewares {read _middlewares}
        impersonation {read _impersonation}
        impersonation/start {change _impersonation_start}
        impersonation/stop {change _impersonation_stop}
        env/reveal {change _env_reveal}
        db/tables {read _db_tables}
        db/rows {read _db_rows}
        db/query {change _db_query}
        db/connections {read _db_connections}
        migrations {read _migrations}
        migrations/run {change _migrations_run}
        migrations/rollback {change _migrations_rollback}
        queue {read _queue}
        queue/work {change _queue_work}
        queue/retry {change _queue_retry}
        queue/forget {change _queue_forget}
        live {call _live}
        live/send {change _live_send}
        schedules {read _schedules}
        schedules/run {change _schedules_run}
        mail {call _mail}
        mail/message {call _mail_message}
        mail/clear {change _mail_clear}
        cache {read _cache}
        cache/forget {change _cache_forget}
        cache/flush {change _cache_flush}
        profiler {read _profiler}
        profiler/clear {change _profiler_clear}
        diagnostics {read _diagnostics}
        ui/catalog {read _ui_catalog}
        ui/remote {call _ui_remote}
        ui/remote/preview {call _ui_remote_preview}
        ui/remote/demo {frame _ui_remote_demo}
        ui/remote/install {change _ui_remote_install}
        ui/add {change _ui_add}
        ui/crud {change _ui_crud}
        ui/export {change _ui_export}
        ui/install {change _ui_install}
    }

    proc new {appId profId {allowedHosts {}} {guardCmd ""}} {
        return [dict create appId $appId profiler $profId allowedHosts $allowedHosts guard $guardCmd]
    }

    proc _json {jval {status 200}} { return [::lyn::http::response_json $jval $status] }
    proc _ok {args} { return [_json [::lyn::json::obj ok [::lyn::json::jbool 1] {*}$args]] }
    # (whatever the message is, a secret in it isn't shown)
    proc _no {message {status 400}} { return [_json [::lyn::json::obj error [::lyn::json::jstr [::lyn::mask::message $message]]] $status] }

    proc _headers {res} {
        foreach {name value} {Cache-Control no-store X-Content-Type-Options nosniff X-Frame-Options DENY Referrer-Policy no-referrer} {
            if {[::lyn::http::get_header $res $name ""] eq "" || $name eq "Cache-Control"} { set res [::lyn::http::set_header $res $name $value] }
        }
        return $res
    }

    # ------------------------------------------------------------------ who may use it

    # The answer for whoever may not, or "". In this order: production; a Host that a page of another site pointed here
    # (DNS rebinding); another site; and someone who isn't at this computer, or whom the guard doesn't let in.
    proc refuse_request {st req} {
        if {[::lyn::env::is_production]} { return [_headers [_no "Lyn Studio is off in production (H-01)" 403]] }
        set guard [dict get $st guard]
        set host [dict get $req host]
        set allowed [concat [dict get $st allowedHosts] [::lyn::visitor::names [::lyn::env::get LYN_STUDIO_HOSTS ""]]]
        # With a guard, its own rules count, unless there is a list of names
        if {$guard eq "" || [llength $allowed]} {
            set name [::lyn::visitor::unknown_host $host $allowed]
            if {$name eq "" && $guard ne "" && [::lyn::visitor::bare $host] ni [::lyn::visitor::bare_names $allowed]} { set name [::lyn::visitor::bare $host] }
            if {$name ne ""} {
                return [_headers [_no "Lyn Studio doesn't answer to the host name '$name': only to localhost, *.localhost, IP addresses and the names you allow, so that a page on another site can't reach it through DNS rebinding. To open Studio at this name, add LYN_STUDIO_HOSTS=$name to .env (or give allowedHosts to ::lyn::app::enable_studio)." 403]]
            }
        }
        set why [::lyn::visitor::other_site $req]
        if {$why ne ""} { return [_headers [_no $why 403]] }
        if {$guard ne ""} {
            # Only a clear yes: a guard that fails or gives something else lets nobody in
            if {[catch {uplevel #0 [list {*}$guard $req]} yes] || $yes ni {1 true}} { return [_headers [_no "Forbidden" 403]] }
            return ""
        }
        set why [::lyn::visitor::elsewhere $req]
        if {$why ne ""} { return [_headers [_no "Lyn Studio is for this computer only. $why. To let others in, give a guard to ::lyn::app::enable_studio." 403]] }
        return ""
    }

    # What each kind of action asks for on top of that
    proc _refuse_action {kind req} {
        if {$kind eq "read"} { return "" }
        set site [string tolower [::lyn::http::header $req Sec-Fetch-Site ""]]
        if {$kind eq "frame"} {
            if {$site ne "same-origin"} { return [::lyn::demo::answer 403 "A demo opens only in a frame of Lyn Studio"] }
            return ""
        }
        if {$kind eq "change" && [dict get $req method] ne "POST"} {
            return [::lyn::http::set_header [_no "Method Not Allowed" 405] Allow POST]
        }
        if {[::lyn::http::header $req X-Lyn-Studio ""] ne "1"} { return [_no "Missing X-Lyn-Studio header" 403] }
        if {$site ni {"" same-origin none}} { return [_no "This request is from another site" 403] }
        return ""
    }

    proc handle {st req} {
        variable prefix; variable actions
        set refused [refuse_request $st $req]
        if {$refused ne ""} { return $refused }
        set sub [string range [dict get $req path] [string length $prefix] end]
        if {$sub in {"" /}} { return [_headers [::lyn::portinfo::page studio.html {}]] }
        if {![regexp {^/api/(.+)$} $sub -> action]} { return [_headers [::lyn::http::response_text "Not Found" 404]] }
        if {![dict exists $actions $action]} { return [_headers [_no "Unknown studio endpoint" 404]] }
        foreach {kind command} [dict get $actions $action] {}
        set res [_refuse_action $kind $req]
        if {$res eq ""} { ::lyn::activity::renew [_activity $st] }
        if {$res eq "" && [catch {$command $st $req} res opts]} { set res [_failure $res $opts] }
        return [_headers $res]
    }

    proc _failure {message opts} {
        set code [dict get $opts -errorcode]
        switch -- [lindex $code 0] {
            LYN_HTTP { return [_no $message [lindex $code 1]] }
            LYN_VALIDATION { return [_no $message 422] }
            LYN_NOT_FOUND { return [_no $message 404] }
        }
        return [_no $message 500]
    }

    # ------------------------------------------------------------------ the project

    proc _app {st} { return [::lyn::app::get [dict get $st appId]] }
    proc _project {st} { return [dict get [_app $st] project] }
    proc _need_project {st} {
        set proj [_project $st]
        if {$proj eq ""} { ::lyn::throw_http 404 "This app has no project of source files (.lynt or .ltcl)" }
        return $proj
    }
    # Studio works on when a file has a mistake: Diagnostics shows it, and the rest is as it was before
    proc _refresh {st} { catch {::lyn::app::refresh [dict get $st appId]} }
    proc _driver {} { return [expr {[::lyn::db::is_connected] ? "sqlite" : ""}] }
    # The folder of what Studio keeps, "" in an app without a project
    proc _activity {st} { return [::lyn::activity::dir_of [_field [_project $st] cacheDir]] }
    proc _strings {list} {
        set out [list]
        foreach v $list { lappend out [::lyn::json::jstr $v] }
        return [::lyn::json::jarr $out]
    }
    proc _need_db {{conn default}} { if {![::lyn::db::is_connected $conn]} { ::lyn::throw_http 400 "Database is not connected" } }

    # The connection that a request names, exactly; without a name the default one
    proc _connection {name} {
        if {$name eq ""} { return default }
        if {$name ni [::lyn::db::connection_names]} { ::lyn::throw_http 404 "No connection is called \"[::lyn::mask::cut $name 100]\"" }
        return $name
    }
    proc _asked_connection {req} {
        set q [dict get $req query]
        return [_connection [if {[dict exists $q connection]} {dict get $q connection}]]
    }

    proc _overview {st req} {
        _refresh $st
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
        set entries [::lyn::dev::profiler_entries [dict get $st profiler]]
        set errors 0
        foreach e $entries {
            if {[::lyn::json::jval [::lyn::json::jget $e status]] >= 500 || [::lyn::json::jtype [::lyn::json::jget $e error]] ne "null"} { incr errors }
        }
        # A database that can't be opened is one that isn't there: the page works without
        set connected [expr {[::lyn::db::is_connected] && ![catch {llength [::lyn::db::tables]} tables]}]
        set last $::lyn::project::last_compile
        set env [list]
        foreach v [::lyn::env::partly_masked] { lappend env [::lyn::json::from_dict $v {} {} masked] }
        return [_json [::lyn::json::obj \
            root [::lyn::json::jstr [expr {$proj ne "" ? [dict get $proj rootDir] : [pwd]}]] \
            navigation [::lyn::json::jstr [expr {$proj ne "" ? [dict get $proj config navigation] : [dict get $tbl navigationMode]}]] \
            filesCount [::lyn::json::jint [dict size $files]] componentsCount [::lyn::json::jint $total] \
            interactiveComponentsCount [::lyn::json::jint $interactive] staticComponentsCount [::lyn::json::jint [expr {$total - $interactive}]] \
            pagesCount [::lyn::json::jint [llength [dict get $tbl pages]]] endpointsCount [::lyn::json::jint [llength [dict get $tbl endpoints]]] \
            serverFunctionsCount [::lyn::json::jint [llength [::lyn::rpc::all]]] \
            dbConnected [::lyn::json::jbool $connected] dbDriver [::lyn::json::jmaybe [_driver]] \
            tablesCount [::lyn::json::jint [expr {$connected ? $tables : 0}]] \
            recentRequests [::lyn::json::jint [llength $entries]] recentErrors [::lyn::json::jint $errors] \
            lastCompile [expr {$last eq "" ? [::lyn::json::jnull] : [::lyn::json::from_dict $last {durationMs compiledFiles totalFiles timestamp}]}] \
            refreshMs [::lyn::json::jint $::lyn::project::last_refresh_ms] env [::lyn::json::jarr $env] \
            framework [::lyn::portinfo::framework $proj] features [::lyn::portinfo::studio_features_json] text [::lyn::portinfo::text_json [::lyn::portinfo::studio_text]]]]
    }

    # What guards a page, endpoint or function, as it is written above it: @Auth, @Can("x")…
    proc _attributes {attrs} {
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
    proc _field {dict key {default ""}} { return [if {[dict exists $dict $key]} {dict get $dict $key} else {set default}] }

    # Every page, endpoint and server function: {kind method target symbol attributes spec}
    proc _everything {st} {
        set tbl [::lyn::app::routes [dict get $st appId]]
        set out [list]
        foreach p [dict get $tbl pages] { lappend out [list page GET [dict get $p pattern] [dict get $p componentName] [_attributes [_field $p attributes]] $p] }
        foreach e [dict get $tbl endpoints] { lappend out [list endpoint [dict get $e method] [dict get $e pattern] [_field $e name] [_attributes [_field $e attributes]] $e] }
        foreach r [::lyn::rpc::all] { lappend out [list rpc RPC "[dict get $r name]()" [dict get $r name] [_attributes [_field $r attributes]] $r] }
        return $out
    }

    proc _params {params {skip {}}} {
        set out [list]
        foreach p $params {
            if {[dict get $p name] in $skip} { continue }
            set type [_field $p type]
            lappend out [::lyn::json::obj name [::lyn::json::jstr [dict get $p name]] type [::lyn::json::jstr [expr {$type eq "" ? "mixed" : $type}]] \
                optional [::lyn::json::jbool [_field $p optional 0]]]
        }
        return [::lyn::json::jarr $out]
    }

    # Which components call each server function
    proc _callers {st} {
        set out [dict create]
        set proj [_project $st]
        if {$proj eq ""} { return $out }
        dict for {_ f} [dict get $proj compiledFiles] {
            foreach c [dict get $f components] {
                foreach fn [dict get $c calls] {
                    if {![dict exists $out $fn] || [dict get $c name] ni [dict get $out $fn]} { dict lappend out $fn [dict get $c name] }
                }
            }
        }
        return $out
    }

    proc _routes {st req} {
        _refresh $st
        foreach k {page endpoint rpc} { set $k [list] }
        set proj [_project $st]
        set callers [_callers $st]
        foreach item [_everything $st] {
            foreach {kind method target symbol attributes spec} $item {}
            set fields [list attributes [_strings $attributes]]
            switch -- $kind {
                page { lappend fields method [::lyn::json::jstr GET] path [::lyn::json::jstr $target] component [::lyn::json::jstr $symbol] layouts [_strings [dict get $spec layouts]] }
                endpoint {
                    lappend fields method [::lyn::json::jstr $method] path [::lyn::json::jstr $target] function [::lyn::json::jstr $symbol] \
                        params [_params [_field $spec params] req]
                }
                rpc {
                    set words [list]
                    foreach p [_field $spec params] {
                        set type [_field $p type]
                        set word [dict get $p name][expr {$type in {"" mixed} ? "" : ":$type"}]
                        lappend words [expr {[_field $p optional 0] ? "?$word?" : $word}]
                    }
                    set file [_field $spec sourceFile]
                    lappend fields function [::lyn::json::jstr $symbol] path [::lyn::json::jstr [expr {$proj ne "" ? [::lyn::project::short_path $proj $file] : $file}]] \
                        line [::lyn::json::jint [_field $spec line 0]] callers [_strings [_field $callers $symbol]] \
                        params [_params [_field $spec params]] signature [::lyn::json::jstr [string trim "$symbol [join $words { }]"]]
                }
            }
            lappend $kind [::lyn::json::obj {*}$fields]
        }
        return [_json [::lyn::json::obj pages [::lyn::json::jarr $page] endpoints [::lyn::json::jarr $endpoint] serverFunctions [::lyn::json::jarr $rpc]]]
    }

    # Components, their props, what renders what, pages and layouts, and who reads or writes each context
    proc _graph {st req} { return [_json [::lyn::graph::build [_need_project $st]]] }

    proc _services {st req} {
        set functions [dict create]
        foreach r [::lyn::rpc::all] {
            set service [_field [_field $r attributes] service]
            if {$service ne ""} { dict lappend functions $service [dict get $r name] }
        }
        set out [list]
        dict for {name urls} $::lyn::mesh::services {
            lappend out [::lyn::json::obj name [::lyn::json::jstr $name] url [::lyn::json::jstr [lindex $urls 0]] urls [_strings $urls] \
                replicas [::lyn::json::jint [llength $urls]] prefixes [_strings [_field $functions $name]] \
                timeoutSeconds [::lyn::json::jint [expr {$::lyn::mesh::timeout_ms / 1000}]] retries [::lyn::json::jint [expr {[llength $urls] - 1}]] \
                signed [::lyn::json::jbool [::lyn::mesh::is_configured]]]
        }
        return [_json [::lyn::json::obj self [::lyn::json::jstr [expr {$::lyn::mesh::self eq "" ? "gateway" : $::lyn::mesh::self}]] services [::lyn::json::jarr $out]]]
    }

    proc _middlewares {st req} {
        _refresh $st
        set routes [list]
        foreach item [_everything $st] {
            foreach {kind method target symbol attributes spec} $item {}
            set protected 0
            foreach a $attributes { if {[regexp {^@(Auth|Can|Permission)\y} $a]} { set protected 1 } }
            lappend routes [::lyn::json::obj kind [::lyn::json::jstr $kind] method [::lyn::json::jstr $method] target [::lyn::json::jstr $target] \
                symbol [::lyn::json::jstr $symbol] middlewares [_strings $attributes] protected [::lyn::json::jbool $protected]]
        }
        set builtin [list]
        foreach {name usage text} {
            ::lyn::middleware::security_headers_mw {::lyn::app::use $appId ::lyn::middleware::security_headers_mw} {Content-Security-Policy, HSTS over HTTPS, X-Content-Type-Options, X-Frame-Options and Referrer-Policy. On for every app, also without this line.}
            ::lyn::middleware::cors_mw {::lyn::app::use $appId [list ::lyn::middleware::cors_mw {origins {https://shop.example}}]} {Answers the origins that you list, and their preflight requests}
            ::lyn::middleware::trusted_proxies_mw {::lyn::app::use $appId [list ::lyn::middleware::trusted_proxies_mw {127.0.0.1}]} {Takes the visitor's address and https from your own proxies, and from nobody else}
            ::lyn::middleware::request_id_mw {::lyn::app::use $appId ::lyn::middleware::request_id_mw} {Gives each request an id, for the logs}
            @Auth {# @Auth} {Only for signed-in visitors: others go to the sign-in page, or get a 401}
            @Can {# @Can("edit-post")} {Asks a gate: ::lyn::auth::define_gate edit-post command}
            @Permission {# @Permission("orders.edit")} {Asks the roles and user groups of the visitor}
            @RateLimit {# @RateLimit(20, 60)} {20 calls in 60 seconds from one address, then 429 with Retry-After}
            @Middleware {# @Middleware("name")} {One of yours: ::lyn::middleware::register_named name command. A name that isn't registered refuses.}
        } { lappend builtin [::lyn::json::from_dict [dict create name $name usage $usage description $text]] }
        return [_json [::lyn::json::obj global [_strings [dict get [_app $st] middlewareNames]] builtin [::lyn::json::jarr $builtin] routes [::lyn::json::jarr $routes]]]
    }

    # ------------------------------------------------------------------ who is signed in

    # An account as the page may see it: nothing that is a secret
    proc _account {u} {
        if {$u eq ""} { return [::lyn::json::jnull] }
        set out [dict create]
        dict for {k v} [::lyn::auth::strip_password $u] {
            if {$k eq "id"} { dict set out $k [::lyn::json::jid $v]; continue }
            if {[::lyn::redact::is_sensitive $k]} { continue }
            dict set out $k [expr {[::lyn::json::is_jval $v] ? $v : [::lyn::json::jstr $v]}]
        }
        return [::lyn::json::jobj $out]
    }

    proc _who {} {
        set id [::lyn::auth::impersonator_id]
        return [list currentUser [_account [::lyn::auth::user]] isImpersonating [::lyn::json::jbool [::lyn::auth::is_impersonating]] \
            impersonatorId [expr {$id eq "" ? [::lyn::json::jnull] : [::lyn::json::jid $id]}]]
    }

    proc _impersonation {st req} {
        set out [list]
        foreach a [::lyn::auth::impersonatable_accounts 50] { if {[dict exists $a id]} { lappend out [_account $a] } }
        return [_json [::lyn::json::obj {*}[_who] accounts [::lyn::json::jarr $out]]]
    }

    proc _impersonation_start {st req} {
        set b [::lyn::body::read $req]
        set id [::lyn::body::id $b id]
        set email [::lyn::util::trim [::lyn::body::text $b email]]
        if {$id eq "" && $email eq ""} { ::lyn::throw_http 400 "Specify an account id or email to impersonate" }
        if {[::lyn::auth::impersonate $id $email] eq ""} {
            ::lyn::throw_http 404 "No account with [expr {$id ne "" ? "the id '$id'" : "the email '$email'"}]"
        }
        return [_ok {*}[_who]]
    }

    proc _impersonation_stop {st req} {
        ::lyn::auth::stop_impersonating
        return [_ok {*}[_who]]
    }

    proc _env_reveal {st req} {
        set key [::lyn::body::text [::lyn::body::read $req] key]
        if {$key eq "" || ![::lyn::env::is_loaded $key]} { ::lyn::throw_http 404 "Unknown .env variable" }
        return [_json [::lyn::json::obj key [::lyn::json::jstr $key] value [::lyn::json::jstr [::lyn::env::loaded_value $key]]]]
    }

    # ------------------------------------------------------------------ the database

    proc _db_connections {st req} {
        set out [list]
        foreach name [::lyn::db::connection_names] { lappend out [::lyn::json::obj name [::lyn::json::jstr $name] driver [::lyn::json::jstr sqlite]] }
        return [_json [::lyn::json::obj default [if {[::lyn::db::is_connected]} {::lyn::json::jstr default} else {::lyn::json::jnull}] connections [::lyn::json::jarr $out]]]
    }

    proc _columns {table conn} {
        set out [list]
        foreach c [::lyn::db::columns $table $conn] {
            lappend out [::lyn::json::obj name [::lyn::json::jstr [dict get $c name]] type [::lyn::json::jstr [dict get $c type]] \
                nullable [::lyn::json::jbool [expr {![dict get $c notnull] && ![dict get $c pk]}]] \
                default [::lyn::json::jmaybe [dict get $c dflt_value]] pk [::lyn::json::jbool [expr {[dict get $c pk] > 0}]]]
        }
        return [::lyn::json::jarr $out]
    }
    proc _count {table conn} { return [dict get [lindex [::lyn::db::query "SELECT COUNT(*) AS n FROM [::lyn::db::quote_any $table]" {} $conn] 0] n] }

    proc _db_tables {st req} {
        set conn [_asked_connection $req]
        if {![::lyn::db::is_connected $conn]} { return [_json [::lyn::json::obj connected [::lyn::json::jbool 0] tables [::lyn::json::jarr [list]]]] }
        set out [list]
        foreach t [::lyn::db::tables $conn] {
            # One table that can't be read (a virtual one whose module is missing) doesn't hide the others. Those of another
            # connection aren't counted: a database for reports can have tables of billions of rows
            if {[catch {list [if {$conn eq "default"} {::lyn::json::jint [_count $t $conn]} else {::lyn::json::jnull}] [_columns $t $conn]} got]} {
                lappend out [::lyn::json::obj name [::lyn::json::jstr $t] rows [::lyn::json::jnull] columns [::lyn::json::jarr [list]] error [::lyn::json::jstr [::lyn::mask::message $got]]]
            } else {
                lappend out [::lyn::json::obj name [::lyn::json::jstr $t] rows [lindex $got 0] columns [lindex $got 1]]
            }
        }
        return [_json [::lyn::json::obj connected [::lyn::json::jbool 1] driver [::lyn::json::jstr sqlite] tables [::lyn::json::jarr $out]]]
    }

    proc _query {req name {default ""}} {
        set q [dict get $req query]
        return [if {[dict exists $q $name]} {::lyn::util::trim [dict get $q $name]} else {set default}]
    }
    proc _query_number {req name default min max} {
        set v [_query $req $name]
        if {![regexp {^0*([0-9]{1,12})$} $v -> v]} { return $default }
        scan $v %lld v
        return [expr {$v < $min ? $min : $v > $max ? $max : $v}]
    }

    proc _db_rows {st req} {
        set conn [_asked_connection $req]
        _need_db $conn
        # Not trimmed: a table's name may start with a space
        set q [dict get $req query]
        set table [::lyn::db::find_table [if {[dict exists $q table]} {dict get $q table}] $conn]
        if {$table eq ""} { ::lyn::throw_http 404 "Unknown table" }
        set perPage [_query_number $req perPage 25 1 100]
        set page [_query_number $req page 1 1 1000000000]
        set total [_count $table $conn]
        set items [list]
        foreach row [lindex [::lyn::db::typed_rows "SELECT * FROM [::lyn::db::quote_any $table] LIMIT $perPage OFFSET [expr {($page - 1) * $perPage}]" $perPage $conn] 0] {
            # Password hashes and keys aren't for the screen
            set cells [::lyn::json::jval $row]
            dict for {k v} $cells {
                if {[::lyn::json::jtype $v] ne "null" && [::lyn::redact::is_sensitive $k]} { dict set cells $k [::lyn::json::jstr $::lyn::redact::mask] }
            }
            lappend items [::lyn::json::jobj $cells]
        }
        set last [expr {max(1, ($total + $perPage - 1) / $perPage)}]
        return [_json [::lyn::json::obj items [::lyn::json::jarr $items] total [::lyn::json::jint $total] page [::lyn::json::jint $page] \
            perPage [::lyn::json::jint $perPage] lastPage [::lyn::json::jint $last] hasMore [::lyn::json::jbool [expr {$page < $last}]] columns [_columns $table $conn]]]
    }

    proc _db_query {st req} {
        set b [::lyn::body::read $req]
        set conn [_connection [::lyn::body::text $b connection]]
        _need_db $conn
        set sql [::lyn::util::trim [::lyn::body::text $b sql]]
        set write [::lyn::body::flag $b allowWrite]
        if {$sql eq ""} { ::lyn::throw_http 400 "SQL query is required" }
        set why [::lyn::sqlguard::problem $sql]
        if {$why ne "" && !$write} { ::lyn::throw_http 403 "Not run, because $why. To run it anyway, enable \"Allow write queries\"" }
        set from [clock microseconds]
        if {$why eq ""} {
            foreach {rows count columns} [::lyn::sqlguard::limited $conn {::lyn::sqlguard::read $sql 200 $conn}] {}
            return [_json [::lyn::json::obj type [::lyn::json::jstr select] rows [::lyn::json::jarr $rows] count [::lyn::json::jint $count] durationMs [_ms $from]]]
        }
        # `:name`, `$x` and `@x` would be variables of this procedure
        set changed [::lyn::sqlguard::limited $conn {::lyn::db::execute_text $sql $conn}]
        # (it fails when none is open)
        if {![catch {[::lyn::db::_cmd $conn] eval ROLLBACK}]} {
            ::lyn::throw_http 422 "This began a transaction and didn't end it, so what it did since then was rolled back"
        }
        return [_json [::lyn::json::obj type [::lyn::json::jstr statement] affected [::lyn::json::jint $changed] durationMs [_ms $from]]]
    }
    proc _ms {from} { return [::lyn::json::jdouble [::lyn::util::round2 [expr {([clock microseconds] - $from) / 1000.0}]]] }

    proc _migrations_dir {st} { return [::lyn::project::path_of [_need_project $st] migrations] }
    proc _migration_list {st conn} {
        set out [list]
        foreach m [::lyn::migrations::status [_migrations_dir $st] $conn] {
            set ran [expr {[dict get $m status] eq "applied"}]
            lappend out [::lyn::json::obj migration [::lyn::json::jstr [dict get $m name]] status [::lyn::json::jstr [expr {$ran ? "ran" : "pending"}]] \
                batch [expr {$ran ? [::lyn::json::jint [dict get $m batch]] : [::lyn::json::jnull]}] \
                ran_at [::lyn::json::jmaybe [expr {$ran ? [clock format [dict get $m appliedAt] -format "%Y-%m-%d %H:%M:%S"] : ""}]]]
        }
        return [::lyn::json::jarr $out]
    }
    proc _migrations {st req} {
        set conn [_asked_connection $req]
        if {![::lyn::db::is_connected $conn] || [_project $st] eq ""} { return [_json [::lyn::json::obj connected [::lyn::json::jbool 0] migrations [::lyn::json::jarr [list]]]] }
        return [_json [::lyn::json::obj connected [::lyn::json::jbool 1] directory [::lyn::json::jstr [_migrations_dir $st]] migrations [_migration_list $st $conn]]]
    }
    proc _migrations_run {st req} {
        set conn [_connection [::lyn::body::text [::lyn::body::read $req] connection]]
        _need_db $conn
        set applied [::lyn::migrations::migrate [_migrations_dir $st] $conn]
        return [_ok applied [_strings $applied] migrations [_migration_list $st $conn]]
    }
    proc _migrations_rollback {st req} {
        set conn [_connection [::lyn::body::text [::lyn::body::read $req] connection]]
        _need_db $conn
        set rolled [::lyn::migrations::rollback [_migrations_dir $st] $conn]
        return [_ok rolledBack [_strings $rolled] migrations [_migration_list $st $conn]]
    }

    # ------------------------------------------------------------------ the queue

    proc _stats {} {
        set queues [dict create]
        dict for {name n} [::lyn::queue::queues] { dict set queues $name [::lyn::json::jint $n] }
        set stats [::lyn::queue::stats]
        return [::lyn::json::obj pending [::lyn::json::jint [dict get $stats pending]] delayed [::lyn::json::jint [dict get $stats delayed]] \
            reserved [::lyn::json::jint [dict get $stats reserved]] failed [::lyn::json::jint [dict get $stats failed]] queues [::lyn::json::jobj $queues]]
    }
    proc _number_or_null {v} { return [expr {[::lyn::util::whole $v] ne "" ? [::lyn::json::jint [::lyn::util::whole $v]] : [::lyn::json::jnull]}] }
    # A payload without the secrets in it. One that isn't JSON is a text
    proc _payload {text} {
        if {[catch {::lyn::json::parse $text} v]} { return [::lyn::json::jstr [::lyn::redact::text $text]] }
        return [::lyn::redact::value $v]
    }

    proc _queue {st req} {
        set none [::lyn::json::jarr [list]]
        if {![::lyn::db::is_connected]} {
            return [_json [::lyn::json::obj connected [::lyn::json::jbool 0] initialized [::lyn::json::jbool 0] stats [::lyn::json::jnull] jobs $none failed $none progress $none]]
        }
        if {![::lyn::queue::is_initialized]} {
            set zero [::lyn::json::jint 0]
            return [_json [::lyn::json::obj connected [::lyn::json::jbool 1] initialized [::lyn::json::jbool 0] \
                stats [::lyn::json::obj pending $zero delayed $zero reserved $zero failed $zero queues [::lyn::json::jobj [dict create]]] jobs $none failed $none progress $none]]
        }
        ::lyn::redact::begin
        set jobs [list]; set failed [list]; set progress [list]
        foreach j [::lyn::queue::waiting 50] {
            lappend jobs [::lyn::json::obj id [::lyn::json::jid [dict get $j id]] queue [::lyn::json::jstr [dict get $j queue]] name [::lyn::json::jstr [dict get $j name]] \
                payload [_payload [dict get $j payload]] attempts [::lyn::json::jint [dict get $j attempts]] maxAttempts [::lyn::json::jint [dict get $j max_attempts]] \
                priority [::lyn::json::jint [dict get $j priority]] availableAt [::lyn::json::jint [dict get $j available_at]] \
                reservedAt [_number_or_null [dict get $j reserved_at]] reservedBy [::lyn::json::jmaybe [dict get $j reserved_by]] \
                uniqueKey [::lyn::json::jmaybe [dict get $j unique_key]] lastError [::lyn::json::jmaybe [::lyn::redact::message [dict get $j last_error]]] createdAt [::lyn::json::jint [dict get $j created_at]]]
        }
        foreach f [::lyn::queue::failed 50] {
            lappend failed [::lyn::json::obj id [::lyn::json::jid [dict get $f id]] queue [::lyn::json::jstr [dict get $f queue]] name [::lyn::json::jstr [dict get $f name]] \
                payload [::lyn::json::jstr [::lyn::json::encode [_payload [dict get $f payload]]]] attempts [::lyn::json::jint [dict get $f attempts]] \
                exception_class [::lyn::json::jstr [dict get $f exception_class]] error_message [::lyn::json::jstr [::lyn::redact::message [dict get $f error_message]]] \
                trace [::lyn::json::jmaybe [::lyn::redact::message [dict get $f trace]]] failed_at [::lyn::json::jint [dict get $f failed_at]]]
        }
        foreach p [::lyn::queue::recent_progress 25] {
            lappend progress [::lyn::json::obj jobId [::lyn::json::jid [dict get $p job_id]] queue [::lyn::json::jstr [dict get $p queue]] name [::lyn::json::jstr [dict get $p name]] \
                status [::lyn::json::jstr [dict get $p status]] progress [::lyn::json::jint [dict get $p progress]] message [::lyn::json::jstr [::lyn::redact::message [dict get $p message]]] \
                result [expr {[dict get $p result] eq "" ? [::lyn::json::jnull] : [_payload [dict get $p result]]}] error [::lyn::json::jmaybe [::lyn::redact::message [dict get $p error]]] \
                updatedAt [::lyn::json::jint [dict get $p updated_at]]]
        }
        return [_json [::lyn::json::obj connected [::lyn::json::jbool 1] initialized [::lyn::json::jbool 1] stats [_stats] \
            jobs [::lyn::json::jarr $jobs] failed [::lyn::json::jarr $failed] progress [::lyn::json::jarr $progress]]]
    }

    proc _queue_work {st req} {
        _need_db
        set b [::lyn::body::read $req]
        set only [::lyn::util::trim [::lyn::body::text $b queue]]
        set max [::lyn::body::number $b maxJobs 25 1 100]
        set done 0
        # Without a name: every queue that has jobs
        foreach q [expr {$only ne "" ? [list $only] : [dict keys [::lyn::queue::queues]]}] {
            if {$done < $max} { incr done [::lyn::queue::work $q [expr {$max - $done}]] }
        }
        return [_ok processed [::lyn::json::jint $done] stats [_stats]]
    }

    # {all: true} or {id: 7}: "" means all of them
    proc _failed_id {b} {
        if {[::lyn::body::flag $b all]} { return "" }
        set id [::lyn::body::id $b id]
        if {$id eq ""} { ::lyn::throw_http 400 "Specify a failed job id or all=true" }
        return $id
    }
    proc _no_failed {id} { ::lyn::throw_http 404 "There is no failed job $id: it was retried or removed already" }

    proc _queue_retry {st req} {
        _need_db
        set id [_failed_id [::lyn::body::read $req]]
        set new [::lyn::queue::retry $id]
        if {$id eq ""} { return [_ok retried [::lyn::json::jint [llength $new]] stats [_stats]] }
        if {![llength $new]} { _no_failed $id }
        return [_ok retried [::lyn::json::jint 1] jobId [::lyn::json::jid [lindex $new 0]] stats [_stats]]
    }

    proc _queue_forget {st req} {
        _need_db
        set id [_failed_id [::lyn::body::read $req]]
        set n [::lyn::queue::forget_failed $id]
        if {$id ne "" && !$n} { _no_failed $id }
        return [_ok removed [::lyn::json::jint $n] stats [_stats]]
    }

    # ------------------------------------------------------------------ live events, scheduled tasks and mail

    # A kept payload as the text it is: null when the event has none
    proc _live_payload {text} { return [::lyn::json::jstr [::lyn::mask::cut_bytes [if {$text eq ""} {format %s null} else {set text}] 8192]] }

    proc _live {st req} {
        set database [::lyn::db::is_connected]
        foreach {kept recent} [::lyn::live::kept 50] break
        set names [list]
        foreach r $::lyn::live::rules { if {[dict get $r pattern] ni $names} { lappend names [dict get $r pattern] } }
        foreach name $recent { if {$name ni $names} { lappend names $name } }
        set channels [list]
        foreach name [lrange $names 0 199] {
            # (pages ask for new events again and again, no connection stays open: nobody to count)
            lappend channels [::lyn::json::obj name [::lyn::json::jstr $name] pattern [::lyn::json::jbool [::lyn::live::is_pattern $name]] subscribers [::lyn::json::jnull]]
        }
        set events [list]
        foreach e $kept {
            lappend events [::lyn::json::obj id [::lyn::json::jid [dict get $e id]] channel [::lyn::json::jstr [dict get $e channel]] \
                event [::lyn::json::jstr [dict get $e event]] payload [_live_payload [dict get $e payload]] createdAt [_number_or_null [dict get $e created_at]]]
        }
        # (an SQLite database in memory is this process's own)
        set shared [expr {$database && ![regexp -nocase {^(?:sqlite:(?://)?)?:memory:$} [::lyn::db::dsn]]}]
        return [_json [::lyn::json::obj transport [::lyn::json::jstr [expr {$database ? "database" : "memory"}]] scope [::lyn::json::jstr [expr {$shared ? "shared" : "process"}]] \
            history [::lyn::json::jstr all] payloads [::lyn::json::jbool 1] error [::lyn::json::jnull] channels [::lyn::json::jarr $channels] events [::lyn::json::jarr $events]]]
    }

    proc _live_send {st req} {
        set b [::lyn::body::read $req]
        set channel [::lyn::util::trim [::lyn::body::text $b channel]]
        set text [::lyn::body::text $b payload]
        if {$channel eq ""} { ::lyn::throw_http 400 "A channel is required" }
        if {[::lyn::live::is_pattern $channel]} { ::lyn::throw_http 422 "\"[::lyn::mask::cut $channel 100]\" stands for many channels: write the name of one" }
        if {[string length [::lyn::util::utf8 $text]] > 65536} { ::lyn::throw_http 422 "\"payload\" is longer than 64 KiB" }
        set payload [::lyn::json::jnull]
        # (what can be read but not sent on isn't valid either: 1e400 is no number that JSON has)
        if {[string trim $text " \t\r\n"] ne "" && ([catch {::lyn::json::parse $text} payload] || ![_is_finite $payload])} { ::lyn::throw_http 422 "\"payload\" isn't valid JSON" }
        ::lyn::live::publish $channel change $payload
        return [_ok registered [::lyn::json::jbool [::lyn::live::is_registered $channel]]]
    }

    proc _is_finite {v} {
        switch -- [::lyn::json::jtype $v] {
            double { return [expr {[::lyn::json::encode $v] ne "null"}] }
            array { foreach it [::lyn::json::jval $v] { if {![_is_finite $it]} { return 0 } } }
            object { foreach {_ it} [::lyn::json::jval $v] { if {![_is_finite $it]} { return 0 } } }
        }
        return 1
    }

    proc _schedules {st req} { return [_json [::lyn::json::obj scope [::lyn::json::jstr shared] tasks [::lyn::taskruns::listing [_activity $st]]]] }

    proc _schedules_run {st req} {
        set id [::lyn::body::id [::lyn::body::read $req] id]
        if {$id eq ""} { ::lyn::throw_http 400 "An id is required" }
        if {[::lyn::taskruns::find $id] < 0} { ::lyn::throw_http 404 "No task has this id" }
        return [_json [::lyn::taskruns::run [_project $st] $id]]
    }

    proc _kept_mails {st} { return [if {[_activity $st] ne ""} {::lyn::activity::mails [_activity $st]}] }

    proc _mail {st req} {
        set out [list]
        foreach mail [_kept_mails $st] {
            set shown [list]
            foreach field {id sentAt to recipients subject transport status error} { lappend shown $field [::lyn::json::jget $mail $field] }
            lappend out [::lyn::json::jobj $shown]
        }
        return [_json [::lyn::json::obj scope [::lyn::json::jstr shared] messages [::lyn::json::jarr $out]]]
    }

    proc _mail_message {st req} {
        set q [dict get $req query]
        set id [if {[dict exists $q id]} {dict get $q id}]
        if {$id eq ""} { ::lyn::throw_http 400 "An id is required" }
        # Looked up among the kept ones: what a request sends is never part of a path
        foreach mail [_kept_mails $st] { if {[::lyn::json::jget_str $mail id] eq $id} { return [_json $mail] } }
        ::lyn::throw_http 404 "This mail is no longer kept"
    }

    proc _mail_clear {st req} {
        ::lyn::body::read $req
        if {[_activity $st] ne ""} { ::lyn::activity::clear_mails [_activity $st] }
        return [_ok]
    }

    # ------------------------------------------------------------------ the cache

    # The keys of the cache, not the values: those may be what one visitor saw
    proc _cache {st req} {
        set error [::lyn::json::jnull]
        if {[catch {::lyn::cache::listing 200} got]} {
            set error [::lyn::json::jstr [::lyn::mask::message $got]]
            set got [dict create store redis entries [list]]
        }
        set out [list]
        foreach e [dict get $got entries] {
            lappend out [::lyn::json::obj key [::lyn::json::jstr [dict get $e key]] bytes [::lyn::json::jint [dict get $e bytes]] expiresAt [_number_or_null [dict get $e expiresAt]]]
        }
        return [_json [::lyn::json::obj store [::lyn::json::jstr [dict get $got store]] listed [::lyn::json::jbool 1] entries [::lyn::json::jarr $out] \
            now [::lyn::json::jint [clock seconds]] error $error]]
    }
    proc _cache_forget {st req} {
        set key [::lyn::body::text [::lyn::body::read $req] key]
        if {$key eq ""} { ::lyn::throw_http 422 "Missing key" }
        ::lyn::cache::forget $key
        return [_ok]
    }
    proc _cache_flush {st req} {
        ::lyn::body::read $req
        ::lyn::cache::clear
        return [_ok]
    }

    # ------------------------------------------------------------------ requests and mistakes

    proc _profiler {st req} { return [_json [::lyn::json::obj entries [::lyn::json::jarr [::lyn::dev::profiler_entries [dict get $st profiler]]]]] }
    proc _profiler_clear {st req} {
        ::lyn::dev::profiler_clear [dict get $st profiler]
        return [_ok]
    }

    proc _diagnostics {st req} {
        set proj [_project $st]
        set problems [list]; set files [list]; set errors [dict create]
        if {$proj ne ""} {
            foreach f [::lyn::project::discover_source_files $proj] { lappend files $f; dict set errors [::lyn::project::short_path $proj $f] 0 }
            foreach e [::lyn::project::check $proj] {
                set file [::lyn::project::short_path $proj [dict get $e file]]
                dict incr errors $file
                lappend problems [::lyn::json::obj message [::lyn::json::jstr [dict get $e message]] file [::lyn::json::jstr $file] \
                    line [::lyn::json::jint [dict get $e line]] column [::lyn::json::jint [dict get $e column]]]
            }
        }
        # Most errors first, then by file. (There are no warnings in this language)
        set order [list]
        foreach file [lsort [dict keys $errors]] { lappend order [list $file [dict get $errors $file]] }
        set checked [list]
        foreach row [lsort -integer -decreasing -index 1 $order] {
            lappend checked [::lyn::json::obj file [::lyn::json::jstr [lindex $row 0]] errors [::lyn::json::jint [lindex $row 1]] warnings [::lyn::json::jint 0]]
        }
        return [_json [::lyn::json::obj files [::lyn::json::jint [llength $files]] checked [::lyn::json::jarr $checked] problems [::lyn::json::jarr $problems]]]
    }

    # ------------------------------------------------------------------ components and pages that it writes

    proc _written {st path args} {
        set proj [_need_project $st]
        set ns [::lyn::project::namespace_of $proj [file dirname $path]]
        _refresh $st
        return [_ok path [::lyn::json::jstr [::lyn::project::short_path $proj $path]] namespace [::lyn::json::jstr $ns] {*}$args]
    }

    proc _ui_catalog {st req} {
        set proj [_need_project $st]
        set out [list]
        foreach c [::lyn::uikit::list_components] {
            lappend out [::lyn::json::obj name [::lyn::json::jstr [dict get $c name]] version [::lyn::json::jstr [dict get $c version]] \
                category [::lyn::json::jstr [dict get $c category]] description [::lyn::json::jstr [dict get $c description]] tags [_strings [dict get $c tags]] \
                installed [::lyn::json::jbool [::lyn::uikit::is_installed $proj [dict get $c name]]]]
        }
        set files [list]
        foreach f [::lyn::project::discover_source_files $proj] { lappend files [::lyn::project::short_path $proj $f] }
        set tables [list]
        catch { foreach t [::lyn::db::tables] { if {![string match "_lyn_*" $t]} { lappend tables $t } } }
        return [_json [::lyn::json::obj catalog [::lyn::json::jarr $out] {*}[_components $proj] tables [_strings $tables] files [_strings [lsort $files]]]]
    }
    proc _components {proj} {
        set dir [::lyn::project::path_of $proj components]
        return [list componentsDir [::lyn::json::jstr [::lyn::project::short_path $proj $dir]] componentsNamespace [::lyn::json::jstr [::lyn::project::namespace_of $proj $dir]]]
    }

    proc _repo {v} { return [if {$v eq ""} {set ::lyn::portinfo::components_repo} else {set v}] }
    proc _branch {v} { return [if {$v eq ""} {format %s "main"} else {set v}] }

    proc _ui_remote {st req} {
        set proj [_need_project $st]
        set found [::lyn::registry::listing [_repo [_query $req repo]] [_branch [_query $req branch]] [dict get $proj cacheDir] [expr {[_query $req refresh] eq "1"}]]
        set items [list]
        foreach it [::lyn::json::jval [::lyn::json::jget $found items]] {
            set d [::lyn::json::jval $it]
            dict set d installed [::lyn::json::jbool [::lyn::uikit::is_installed $proj [::lyn::json::jval [dict get $d name]]]]
            lappend items [::lyn::json::jobj $d]
        }
        set out [::lyn::json::jval $found]
        dict set out items [::lyn::json::jarr $items]
        return [_json [::lyn::json::jobj [dict merge $out [_components $proj]]]]
    }

    proc _ui_remote_preview {st req} {
        set file [_query $req file]
        if {$file eq ""} { ::lyn::throw_http 400 "File parameter is required" }
        set p [::lyn::registry::preview $file [_repo [_query $req repo]] [_branch [_query $req branch]]]
        return [_json [::lyn::json::from_dict $p {} {} {} bundle]]
    }

    # A remote component and its demo as a page, for the sandboxed frame in Studio. Their code runs in a process of its own
    proc _ui_remote_demo {st req} {
        set file [_query $req file]
        set demo [_query $req demo]
        if {$file eq "" || $demo eq ""} { return [::lyn::demo::answer 400 "Both file and demo parameters are required"] }
        if {[catch {
            set repo [_repo [_query $req repo]]
            set component [::lyn::registry::preview $file $repo [_branch [_query $req branch]]]
            set page [::lyn::registry::preview $demo $repo [dict get $component commit]]
            ::lyn::demo::render [dict get $component source] [dict get $page source] "[::lyn::sources::name $file] Demo"
        } html]} { return [::lyn::demo::answer 500 [::lyn::mask::message $html]] }
        return [::lyn::demo::answer 200 $html]
    }

    proc _ui_remote_install {st req} {
        set b [::lyn::body::read $req]
        set file [::lyn::util::trim [::lyn::body::text $b file]]
        set repo [_repo [::lyn::util::trim [::lyn::body::text $b repo]]]
        set branch [_branch [::lyn::util::trim [::lyn::body::text $b branch]]]
        set force [::lyn::body::flag $b force]
        # The commit that the user looked at, not whatever the branch points to by now
        set commit [::lyn::body::text $b commit]
        if {$file eq ""} { ::lyn::throw_http 400 "Component file is required" }
        if {$commit ne "" && ![regexp {^(?:[0-9a-f]{40}|[0-9a-f]{64})$} $commit]} { ::lyn::throw_http 422 "\"commit\" must be a full commit id (40 or 64 hexadecimal digits)" }
        set done [::lyn::registry::install [_need_project $st] $file $repo $branch $force $commit]
        return [_written $st [dict get $done path] commit [::lyn::json::jstr [dict get $done commit]] sha256 [::lyn::json::jstr [dict get $done sha256]]]
    }

    proc _ui_add {st req} {
        set b [::lyn::body::read $req]
        set name [::lyn::util::trim [::lyn::body::text $b name]]
        set force [::lyn::body::flag $b force]
        if {$name eq ""} { ::lyn::throw_http 400 "Component name is required" }
        return [_written $st [::lyn::uikit::add [_need_project $st] $name $force]]
    }

    proc _ui_crud {st req} {
        set b [::lyn::body::read $req]
        set model [::lyn::util::trim [::lyn::body::text $b model]]
        set fields [::lyn::util::trim [::lyn::body::text $b fields]]
        foreach flag {virtual auth force} { set $flag [::lyn::body::flag $b $flag] }
        if {$model eq ""} { ::lyn::throw_http 400 "Model or table name is required" }
        set proj [_need_project $st]
        # (always for people who are signed in; `lynt make:crud --public` makes one for everybody)
        set made [::lyn::uikit::crud $proj $model $fields $virtual 0 $force]
        _refresh $st
        set route ""
        foreach p [dict get [::lyn::app::routes [dict get $st appId]] pages] { if {[dict get $p componentName] eq [dict get $made component]} { set route [dict get $p pattern] } }
        return [_ok path [::lyn::json::jstr [::lyn::project::short_path $proj [dict get $made path]]] component [::lyn::json::jstr [dict get $made component]] \
            table [::lyn::json::jstr [dict get $made table]] route [::lyn::json::jmaybe $route] mode [::lyn::json::jstr [expr {$virtual ? "VirtualList" : "Paginated DataTable"}]]]
    }

    proc _ui_export {st req} {
        set b [::lyn::body::read $req]
        set file [string trimleft [::lyn::util::trim [::lyn::body::text $b file]] /]
        set about [dict create]
        foreach k {name version author description} { dict set about $k [::lyn::util::trim [::lyn::body::text $b $k]] }
        if {$file eq "" || ".." in [file split $file]} { ::lyn::throw_http 400 "Valid project source file (.lynt or .ltcl) is required" }
        set proj [_need_project $st]
        set path [file normalize [file join [dict get $proj rootDir] $file]]
        if {$path ni [::lyn::project::discover_source_files $proj]} { ::lyn::throw_http 404 "Only source files (.lynt or .ltcl) inside configured project sources can be exported" }
        return [_ok bundle [::lyn::uikit::export $proj $path $about]]
    }

    proc _ui_install {st req} {
        set b [::lyn::body::read $req]
        set bundle [::lyn::util::trim [::lyn::body::text $b bundle]]
        set force [::lyn::body::flag $b force]
        if {$bundle eq ""} { ::lyn::throw_http 400 "Paste a .lyn-ui.json bundle to install" }
        return [_written $st [::lyn::uikit::install [_need_project $st] $bundle $force]]
    }
}
