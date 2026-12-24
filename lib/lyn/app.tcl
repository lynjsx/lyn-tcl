# lib/lyn/app.tcl — Main Lyn-Tcl HTTP Application Orchestrator (H-01, H-02, H-05, full lifecycle)

namespace eval ::lyn::app {
    variable instances [dict create]
    variable seq 0
    # The database that the last project named, as long as no code connects another one
    variable project_dsn ""

    # A project's database is opened by the first query. An app that names none, and has none in the usual place, has no database
    proc _connect_project {proj} {
        variable project_dsn
        if {[::lyn::db::is_connected] && ($project_dsn eq "" || [::lyn::db::dsn] ne $project_dsn)} { return }
        set dsn [::lyn::project::database_dsn $proj]
        if {[::lyn::env::get DB_DSN ""] eq "" && "database" ni [dict get $proj config given] && ![file exists [string range $dsn 7 end]]} {
            if {[::lyn::db::is_connected]} { ::lyn::db::reset }
            return
        }
        set project_dsn $dsn
        ::lyn::db::connect_later $dsn
    }

    # Runs the bootstrap file, then the procedure in it: ::app::boot, or the one that "boot" in an older lyn.json names
    proc _boot {appId proj} {
        set file [dict get $proj bootstrapFile]
        if {$file eq ""} { return }
        set named [dict get $proj bootProc]
        # (another app in this process may have left its own)
        if {[info commands ::app::boot] ne ""} { rename ::app::boot "" }
        uplevel #0 [list source -encoding utf-8 $file]
        if {$named ne "" && [info commands $named] eq ""} { error "$file defines no procedure '$named', which \"boot\" in lyn.json names" }
        set command [expr {$named ne "" ? $named : "::app::boot"}]
        if {[info commands $command] ne ""} { uplevel #0 [list $command $appId [dict get $proj rootDir]] }
    }

    proc new {{opts {}}} {
        variable instances
        variable seq
        incr seq
        set id "app_$seq"
        set proj [expr {[dict exists $opts project] ? [dict get $opts project] : ""}]
        set routes [expr {[dict exists $opts routes] ? [dict get $opts routes] : ($proj ne "" ? [dict get $proj routes] : [::lyn::routing::new_table])}]
        set nav [expr {$proj ne "" ? [dict get [dict get $proj config] navigation] : "spa"}]
        dict set routes navigationMode $nav
        ::lyn::mesh::boot_from_env
        set app [dict create \
            id $id \
            project $proj \
            routes $routes \
            middlewares [list] \
            middlewareNames [list] \
            applySecurityHeaders 1 \
            hmr "" \
            studio "" \
            admin "" \
            profiler "" \
            rpcPath "/_lyn/rpc" \
            runtimePath "/_lyn/lyn.js" \
            cspNonce "" \
            onProjectRefresh "" \
        ]
        dict set instances $id $app
        if {$proj ne ""} {
            _connect_project $proj
            _boot $id $proj
        }
        # A project whose boot procedure didn't load its .lynt files, or that has none
        set cur [get $id]
        set proj [dict get $cur project]
        if {$proj ne "" && [dict size [dict get $proj compiledFiles]] == 0} {
            ::lyn::project::refresh proj 1
            set_field $id project $proj
            set_routes $id [dict get $proj routes]
        }
        if {[dict exists $opts studioEnabled] && [dict get $opts studioEnabled]} {
            enable_studio $id
        }
        if {[dict exists $opts adminEnabled] && [dict get $opts adminEnabled]} {
            enable_admin $id
        }
        return $id
    }

    proc get {appId} {
        variable instances
        return [dict get $instances $appId]
    }

    proc set_field {appId key val} {
        variable instances
        set app [dict get $instances $appId]
        dict set app $key $val
        dict set instances $appId $app
    }

    proc routes {appId} {
        variable instances
        return [dict get $instances $appId routes]
    }

    proc set_routes {appId newRoutes} {
        set_field $appId routes $newRoutes
    }

    proc use {appId mwCmd {name ""}} {
        variable instances
        set app [dict get $instances $appId]
        set mws [dict get $app middlewares]
        set names [dict get $app middlewareNames]
        lappend mws $mwCmd
        lappend names [expr {$name ne "" ? $name : [lindex $mwCmd 0]}]
        dict set app middlewares $mws
        dict set app middlewareNames $names
        dict set instances $appId $app
        return $appId
    }

    proc without_security_headers {appId} {
        set_field $appId applySecurityHeaders 0
        return $appId
    }

    # H-01/H-02: Refuse hot() in production
    proc hot {appId} {
        if {[::lyn::env::is_production]} {
            return -code error -errorcode {LYN_PROD_GUARD} "App.hot() cannot be enabled in production (H-01)"
        }
        set app [get $appId]
        set proj [dict get $app project]
        if {$proj eq ""} {
            return -code error "App.hot() requires a LynProject"
        }
        set_field $appId hmr [::lyn::dev::hmr_new $proj]
        ::lyn::component::configure -debug 1
        ::lyn::rpc::configure -debug 1
        return $appId
    }

    # H-01/H-02: Refuse Studio in production
    proc enable_studio {appId {opts {}}} {
        if {[::lyn::env::is_production]} {
            return -code error -errorcode {LYN_PROD_GUARD} "App.enableStudio() cannot be enabled in production (H-01)"
        }
        set app [get $appId]
        set proj [dict get $app project]
        set cacheDir [expr {$proj ne "" ? [dict get $proj cacheDir] : ""}]
        set prof [::lyn::dev::profiler_new $cacheDir]
        set_field $appId profiler $prof
        set allowedHosts [expr {[dict exists $opts allowedHosts] ? [dict get $opts allowedHosts] : [list]}]
        set guardCmd [expr {[dict exists $opts guard] ? [dict get $opts guard] : ""}]
        set_field $appId studio [::lyn::studio::new $appId $prof $allowedHosts $guardCmd]
        return $appId
    }

    # The Admin Console, at /_lyn/admin. Options: guard ability authenticate title builtInLogin requireLogin autoDiscover includeAll
    # allowedHosts prefix studioUrl
    proc enable_admin {appId {cfg {}}} {
        set_field $appId admin [::lyn::admin::new $appId $cfg]
        return $appId
    }

    # One request. Everything that belongs to it (user, session, page, query log, an open
    # transaction) is cleared before it starts and again after it ends.
    proc handle {appId req} {
        _reset_request_state
        ::lyn::db::check_files
        set grant [::lyn::permissions::grant_state]
        set rc [catch {_handle $appId $req} res opts]
        _reset_request_state
        ::lyn::permissions::grant_state $grant
        return -options $opts $res
    }

    proc _reset_request_state {} {
        variable _captured_queries [list]
        note_route app "" ""
        ::lyn::auth::begin_request
        ::lyn::mesh::begin_request
        ::lyn::session::finish
        ::lyn::page::begin_request "/" "localhost"
        set ::lyn::http::forwarded_https 0
        ::lyn::db::set_query_listener ""
        ::lyn::db::rollback_open
    }

    variable log_errors 1

    proc _log_error {req msg info {status 500}} {
        variable log_errors
        if {!$log_errors} { return }
        set line "[::lyn::util::datetime_iso] $status [dict get $req method] [dict get $req path]: [::lyn::places::told $msg $info]"
        # Tcl's trace repeats arguments (passwords too), so production logs leave it out
        if {$info ne "" && ![::lyn::env::is_production]} {
            # (it begins with the place and the message, which stand above already)
            foreach said [list "[::lyn::places::marked $info]: $msg\n" "$msg\n"] {
                if {[string first $said $info] == 0} { set info [string range $info [string length $said] end]; break }
            }
            append line "\n$info"
        }
        catch {puts stderr $line}
    }

    proc _handle {appId req} {
        set startUs [clock microseconds]
        if {[::lyn::mesh::is_node]} { return [::lyn::mesh::serve_node $req] }
        ::lyn::session::start $req
        set app [get $appId]
        ::lyn::admin::check_quick_session [dict get $app admin] $req
        ::lyn::auth::authenticate_from_request $req

        set path [dict get $req path]

        # 1. Pre-middleware dev intercepts on raw socket peer IP (H-01)
        set st [dict get $app studio]
        if {$st ne "" && ($path eq "/_lyn/studio" || [string match "/_lyn/studio/*" $path])} {
            if {[catch {::lyn::studio::handle $st $req} res opts]} { set res [_error_response $res $opts $req] }
            return [::lyn::session::apply_pending_cookie $res]
        }
        set hmr [dict get $app hmr]
        if {$hmr ne "" && $path eq "/_lyn/hmr"} {
            # Only the developer's own browser asks whether the files changed
            if {$st ne ""} {
                set ref [::lyn::studio::refuse_request $st $req]
                if {$ref ne ""} { return $ref }
            } elseif {[::lyn::env::is_production] || ![::lyn::visitor::is_local $req] || [::lyn::http::is_cross_site $req] ||
                [::lyn::visitor::unknown_host [dict get $req host] [::lyn::visitor::names [::lyn::env::get LYN_STUDIO_HOSTS ""]]] ne ""} {
                return [::lyn::http::response_text "Forbidden" 403]
            }
            return [::lyn::dev::hmr_response $hmr $req]
        }

        # Capture SQL queries for Profiler / ErrorPage
        set prof [dict get $app profiler]
        set ::lyn::app::_captured_queries [list]
        if {$prof ne "" || $hmr ne ""} {
            ::lyn::db::set_query_listener ::lyn::app::_record_query
        }

        note_route app "" $path
        set errMsg ""
        set rc [catch {
            ::lyn::middleware::run $req [dict get $app middlewares] [list ::lyn::app::_dispatch_core $appId]
        } res opts]
        ::lyn::db::set_query_listener ""

        if {$rc != 0 && [lindex [dict get $opts -errorcode] 0] eq "LYN_HTTP"} {
            set res [_error_response $res $opts $req]
        } elseif {$rc != 0} {
            set trace [expr {[dict exists $opts -errorinfo] ? [dict get $opts -errorinfo] : ""}]
            # (a mistake in a .lynt file: the message has its place, and Tcl's trace would be the compiler's own)
            _log_error $req $res [expr {[lindex [dict get $opts -errorcode] 0] eq "LYN_COMPILE_ERROR" ? "" : $trace}]
            set errMsg [::lyn::places::told $res $trace]
            if {$hmr ne "" && [tells_errors $req]} {
                set res [::lyn::dev::render_error_page $res $req $::lyn::app::_captured_queries $trace]
            } elseif {[::lyn::http::expects_json $req]} {
                set res [::lyn::http::response_json [::lyn::json::obj error [::lyn::json::jstr "Internal Server Error"]] 500]
            } else {
                set res [::lyn::http::response_error "Internal Server Error" 500 {} \
                    [if {$hmr ne ""} {format %s "What went wrong is said where the server runs: in its terminal, and in a browser on that computer."}]]
            }
        }

        set res [::lyn::session::apply_pending_cookie $res]
        if {[dict get $app applySecurityHeaders]} {
            set hasCustom [expr {[lsearch -exact [dict get $app middlewareNames] "::lyn::middleware::security_headers_mw"] >= 0}]
            if {!$hasCustom} {
                if {$::lyn::http::forwarded_https} { dict set req isSecure 1 }
                set res [::lyn::middleware::apply_security_headers $res $req]
            }
        }

        if {$prof ne "" && ![string match "/_lyn/lyn.js*" $path] && $path ne "/_lyn/hmr"} {
            set dur [::lyn::util::round2 [expr {([clock microseconds] - $startUs) / 1000.0}]]
            ::lyn::dev::profiler_record $prof $req $res $dur $::lyn::app::_route $::lyn::app::_captured_queries $errMsg
        }
        return $res
    }

    # Whether this visitor may read what an unexpected error says, without its passwords and keys: only the developer at this
    # computer. An error names files, code and data of the app. Everybody else gets what production gives, and the log has it all
    proc tells_errors {req} { return [expr {![::lyn::env::is_production] && [::lyn::visitor::is_local $req]}] }

    # The answer to ::lyn::throw_http 422 "…", or to an unexpected error, whose text goes to the log only
    proc _error_response {msg opts req} {
        set code [dict get $opts -errorcode]
        if {[lindex $code 0] eq "LYN_HTTP"} {
            set status [lindex $code 1]
        } else {
            _log_error $req $msg [dict get $opts -errorinfo]
            set status 500
            set msg "Internal Server Error"
        }
        if {[::lyn::http::expects_json $req]} {
            return [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 0] error [::lyn::json::jstr $msg]] $status]
        }
        return [::lyn::http::response_error $msg $status]
    }

    # What answers this request, for the profiler: kind is page, endpoint, rpc or something of Lyn itself
    variable _route {kind app pattern {} handler {} params {}}
    proc note_route {kind pattern handler {params {}}} {
        variable _route [dict create kind $kind pattern $pattern handler $handler params $params]
    }

    proc _record_query {qEntry} {
        lappend ::lyn::app::_captured_queries $qEntry
    }

    proc _dispatch_core {appId req} {
        set app [get $appId]
        set path [dict get $req path]
        set meth [dict get $req method]

        # 1. RPC (`POST /_lyn/rpc`)
        if {$path eq [dict get $app rpcPath]} {
            note_route rpc $path ""
            return [::lyn::rpc::handle $req]
        }

        # 2. Application Admin Console (`/_lyn/admin*`)
        set adm [dict get $app admin]
        if {$adm ne ""} {
            set ap [dict get $adm prefix]
            if {$path eq $ap || [string match "${ap}/*" $path]} {
                note_route admin $ap ::lyn::admin::handle
                return [::lyn::admin::handle $adm $req]
            }
        }

        # 3. Realtime Live Hub (`GET /_lyn/live`)
        if {$path eq "/_lyn/live"} {
            note_route live $path ::lyn::live::handle
            return [::lyn::live::handle $req]
        }

        # 4. Embedded Browser Runtime (`GET /_lyn/lyn.js`)
        if {$path eq [dict get $app runtimePath]} {
            note_route runtime $path ::lyn::browser_runtime::handle_request
            return [::lyn::browser_runtime::handle_request $req]
        }

        # 4b. Static files from `public/` (H-10 hardened)
        set proj [dict get $app project]
        if {($meth eq "GET" || $meth eq "HEAD") && $proj ne "" && [dict get $proj publicDir] ne ""} {
            set sres [::lyn::server::serve_static_file $path [dict get $proj publicDir] [expr {$meth eq "HEAD"}]]
            if {$sres ne ""} {
                note_route static $path public
                return $sres
            }
        }

        # 5. Dev HMR incremental refresh
        set compileHdr ""
        if {[dict get $app hmr] ne "" && $proj ne ""} {
            foreach {cnt ms} [refresh $appId] {}
            set compileHdr "lyn-compile;dur=${ms}.00;desc=\"$cnt file(s)\""
        }

        set tbl [routes $appId]
        # 6. Endpoints first, then Pages
        foreach {matched epRes} [::lyn::routing::handle_endpoint $tbl $req] {}
        if {$matched} { return $epRes }

        set t0 [clock milliseconds]
        set hmrP [expr {[dict get $app hmr] ne "" ? "/_lyn/hmr" : ""}]
        set pageRes [::lyn::routing::handle_page $tbl $req $hmrP [dict get $app rpcPath] [dict get $app cspNonce]]
        if {$compileHdr ne ""} {
            set rMs [expr {[clock milliseconds] - $t0}]
            set pageRes [::lyn::http::set_header $pageRes "Server-Timing" "${compileHdr}, lyn-render;dur=${rMs}.00"]
        }
        return $pageRes
    }

    # Compiles what changed in the .lynt files since the last time. {number of files, milliseconds}
    proc refresh {appId} {
        set app [get $appId]
        set proj [dict get $app project]
        if {$proj eq ""} { return {0 0} }
        foreach {cnt ms} [::lyn::project::refresh proj 0] {}
        set_field $appId project $proj
        if {$cnt > 0} {
            set_routes $appId [dict get $proj routes]
            set cb [dict get $app onProjectRefresh]
            if {$cb ne ""} { uplevel #0 $cb }
        }
        return [list $cnt $ms]
    }

    proc serve {appId {host "127.0.0.1"} {port 8080} {blocking 1}} {
        set app [get $appId]
        set proj [dict get $app project]
        set pub [expr {$proj ne "" ? [dict get $proj publicDir] : ""}]
        set srv [::lyn::server::start $host $port [list ::lyn::app::handle $appId] $pub]
        if {[dict get $app studio] ne "" && $proj ne ""} { ::lyn::activity::start [dict get $proj cacheDir] }
        if {$blocking} {
            vwait ::lyn::server::_forever
        }
        return $srv
    }
}
