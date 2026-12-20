# lib/lyn/dev.tcl — HMR (/_lyn/hmr), Request/SQL Profiler & Dev ErrorPage

namespace eval ::lyn::dev {
    variable profilers [dict create]
    variable prof_seq 0

    proc hmr_new {proj} {
        set rootDir [expr {[dict exists $proj rootDir] ? [dict get $proj rootDir] : ""}]
        set publicDir [expr {[dict exists $proj publicDir] ? [dict get $proj publicDir] : ""}]
        return [dict create rootDir $rootDir publicDir $publicDir version [clock milliseconds]]
    }

    proc _scan_fingerprint {dir exts outVar} {
        upvar 1 $outVar out
        if {$dir eq "" || ![file isdirectory $dir]} { return }
        set skip {node_modules vendor .git storage data .lyn-cache}
        set queue [list $dir]
        while {[llength $queue] > 0 && [llength $out] < 2000} {
            set cur [lindex $queue 0]
            set queue [lrange $queue 1 end]
            foreach entry [lsort [glob -nocomplain -directory $cur *]] {
                set base [file tail $entry]
                if {[file isdirectory $entry]} {
                    if {$base ni $skip} { lappend queue $entry }
                } elseif {[file isfile $entry]} {
                    set ext [string tolower [string trimleft [file extension $entry] "."]]
                    if {$ext in $exts} {
                        lappend out "${entry}:[file mtime $entry]:[file size $entry]"
                    }
                }
            }
        }
    }

    proc hmr_fingerprint {hmr} {
        set rootDir [expr {[dict exists $hmr rootDir] ? [dict get $hmr rootDir] : ""}]
        set publicDir [expr {[dict exists $hmr publicDir] ? [dict get $hmr publicDir] : ""}]
        set codeEntries [list]
        set cssEntries [list]
        _scan_fingerprint $rootDir {lynt tcl js} codeEntries
        _scan_fingerprint $publicDir {css} cssEntries
        set codeHash [string range [::lyn::crypto::sha256_hex [join [lsort $codeEntries] "\n"]] 0 15]
        set cssHash [string range [::lyn::crypto::sha256_hex [join [lsort $cssEntries] "\n"]] 0 15]
        return [::lyn::json::obj code [::lyn::json::jstr $codeHash] css [::lyn::json::jstr $cssHash]]
    }

    proc hmr_response {hmr req} {
        return [::lyn::http::response_json [hmr_fingerprint $hmr] 200 [list \
            [list "Cache-Control" "no-store"] \
            [list "X-Content-Type-Options" "nosniff"] \
            [list "X-Lyn-Project" [project_id [dict get $hmr rootDir]]] \
        ]]
    }

    # Names a project to `lynt serve --reuse`, without saying its path
    proc project_id {rootDir} {
        return [string range [::lyn::crypto::sha256_hex [::lyn::util::utf8 [::lyn::server::_realpath_dir $rootDir]]] 0 15]
    }

    # The project_id of the project whose dev server answers there with hot reloading on, or ""
    variable probe
    proc project_at {host port {timeoutMs 3000}} {
        variable probe
        if {$host in {"" localhost 0.0.0.0}} { set host 127.0.0.1 }
        if {[catch {socket -async $host $port} chan]} { return "" }
        set probe [dict create text "" done 0]
        fconfigure $chan -blocking 0 -translation binary -buffering none
        fileevent $chan writable [list ::lyn::dev::_probe_ask $chan $host:$port]
        fileevent $chan readable [list ::lyn::dev::_probe_read $chan]
        set timer [after $timeoutMs {dict set ::lyn::dev::probe done 1}]
        while {![dict get $probe done]} { vwait ::lyn::dev::probe }
        after cancel $timer
        catch {close $chan}
        set head [string range [dict get $probe text] 0 [string first "\r\n\r\n" [dict get $probe text]]]
        if {[regexp -nocase {\r\nX-Lyn-Project:[ \t]*([0-9a-f]+)} $head -> id]} { return $id }
        return ""
    }

    proc _probe_ask {chan address} {
        variable probe
        fileevent $chan writable {}
        if {[catch {puts -nonewline $chan "GET /_lyn/hmr HTTP/1.1\r\nHost: $address\r\nAccept: application/json\r\nConnection: close\r\n\r\n"}]} {
            dict set probe done 1
        }
    }

    proc _probe_read {chan} {
        variable probe
        if {[catch {read $chan 4096} got]} { dict set probe done 1; return }
        dict append probe text $got
        set text [dict get $probe text]
        if {[eof $chan] || [string first "\r\n\r\n" $text] >= 0 || [string length $text] > 65536} { dict set probe done 1 }
    }

    proc profiler_new {{cacheDir ""}} {
        variable profilers; variable prof_seq
        incr prof_seq
        set id "prof_$prof_seq"
        dict set profilers $id [dict create entries [list] max 100 cacheDir $cacheDir]
        return $id
    }

    # What the profiler keeps of a request besides its time: nothing secret, and no files
    proc _details {req res} {
        set headers [dict create]
        dict for {k v} [dict get $req headers] {
            dict set headers $k [expr {[::lyn::env::_is_sensitive_key $k] ? "••••••••" : $v}]
        }
        set out [dict create]
        foreach h [dict get $res headers] { dict set out [lindex $h 0] [expr {[::lyn::env::_is_sensitive_key [lindex $h 0]] ? "••••••••" : [lindex $h 1]}] }
        set query [redact [::lyn::json::from_dict [dict get $req query]]]
        set uri [dict get $req path]
        if {[llength [::lyn::json::jval $query]] > 0} {
            set parts [list]
            dict for {k v} [::lyn::json::jval $query] { lappend parts "$k=[::lyn::json::jval $v]" }
            append uri ?[join $parts &]
        }
        set body [::lyn::json::jnull]
        if {[string match -nocase *json* [::lyn::http::header $req Content-Type ""]] && [string length [dict get $req body]] < 65536 &&
            ![catch {::lyn::json::parse [encoding convertfrom utf-8 [dict get $req body]]} parsed]} {
            set body [redact [_named_args $parsed]]
        }
        set u [::lyn::auth::user]
        set user [dict create]
        foreach k {id name email} { if {$u ne "" && [dict exists $u $k]} { dict set user $k [dict get $u $k] } }
        return [list uri $uri ip [dict get $req remoteAddr] query $query headers $headers body $body user $user \
            impersonating [::lyn::auth::is_impersonating] responseHeaders $out size [string length [dict get $res body]]]
    }

    # {"fn": "signIn", "args": ["a@b.c", "secret"]} with the arguments by name, so that the secret ones show
    proc _named_args {v} {
        if {[::lyn::json::jtype $v] ne "object"} { return $v }
        set d [::lyn::json::jval $v]
        if {![dict exists $d fn] || ![dict exists $d args] || [::lyn::json::jtype [dict get $d args]] ne "array"} { return $v }
        set spec [::lyn::rpc::get [::lyn::json::jval [dict get $d fn]]]
        set named [dict create]
        set i 0
        foreach a [::lyn::json::jval [dict get $d args]] {
            set p [expr {$spec ne "" ? [lindex [dict get $spec params] $i] : ""}]
            incr i
            dict set named [expr {$p ne "" ? [dict get $p name] : "argument $i"}] $a
        }
        return [::lyn::json::obj fn [dict get $d fn] args [::lyn::json::jobj $named]]
    }

    # A typed value with dots in place of passwords, tokens and keys
    proc redact {v} {
        switch -- [::lyn::json::jtype $v] {
            object {
                set out [dict create]
                dict for {k it} [::lyn::json::jval $v] { dict set out $k [expr {[::lyn::env::_is_sensitive_key $k] ? [::lyn::json::jstr "••••••••"] : [redact $it]}] }
                return [::lyn::json::jobj $out]
            }
            array {
                set out [list]
                foreach it [::lyn::json::jval $v] { lappend out [redact $it] }
                return [::lyn::json::jarr $out]
            }
        }
        return $v
    }

    proc profiler_record {profId req res durationMs routeKind handler queries {errMsg ""}} {
        variable profilers
        if {![dict exists $profilers $profId]} { return }
        set p [dict get $profilers $profId]
        set entries [dict get $p entries]
        set entry [dict create \
            id [::lyn::crypto::random_hex 6] \
            time [::lyn::util::datetime_iso] \
            method [dict get $req method] \
            path [dict get $req path] \
            {*}[_details $req $res] \
            status [dict get $res status] \
            durationMs $durationMs \
            kind $routeKind \
            handler $handler \
            queries $queries \
            queryCount [llength $queries] \
            error $errMsg \
        ]
        set entries [linsert $entries 0 $entry]
        if {[llength $entries] > [dict get $p max]} {
            set entries [lrange $entries 0 [expr {[dict get $p max] - 1}]]
        }
        dict set p entries $entries
        dict set profilers $profId $p
    }

    proc profiler_entries {profId} {
        variable profilers
        if {![dict exists $profilers $profId]} { return [list] }
        return [dict get [dict get $profilers $profId] entries]
    }

    proc profiler_clear {profId} {
        variable profilers
        if {![dict exists $profilers $profId]} { return }
        dict set profilers $profId entries [list]
    }

    # The title tells runtime/hmr.js that the message is in the <pre>, for what it shows over an open page
    proc render_error_page {errMsg req queries} {
        set escErr [::lyn::html::escape $errMsg]
        set escPath [::lyn::html::escape [dict get $req path]]
        set qHtml ""
        foreach q $queries {
            append qHtml "<li><code>[::lyn::html::escape [dict get $q sql]]</code> <small>([dict get $q durationMs]ms)</small></li>"
        }
        set html "<!doctype html><html><head><meta charset=\"utf-8\"><title>Lyn error</title><style>body{font-family:system-ui,sans-serif;background:#1e1e26;color:#e5e7eb;padding:32px;max-width:860px;margin:auto}pre{background:#111827;padding:16px;border-radius:10px;overflow:auto;color:#fca5a5}code{color:#93c5fd}</style></head><body><h1>Unhandled Exception on <code>${escPath}</code></h1><pre>${escErr}</pre><h3>Captured SQL Queries ([llength $queries])</h3><ul>${qHtml}</ul></body></html>"
        return [::lyn::http::response_html $html 500 [list [list "Cache-Control" "no-store"]]]
    }
}
