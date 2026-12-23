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
        _scan_fingerprint $rootDir [concat $::lyn::sources::extensions {tcl js}] codeEntries
        _scan_fingerprint $publicDir {css} cssEntries
        set codeHash [string range [::lyn::crypto::sha256_hex [join [lsort $codeEntries] "\n"]] 0 15]
        set cssHash [string range [::lyn::crypto::sha256_hex [join [lsort $cssEntries] "\n"]] 0 15]
        return [::lyn::json::obj code [::lyn::json::jstr $codeHash] css [::lyn::json::jstr $cssHash]]
    }

    proc hmr_response {hmr req} {
        return [::lyn::http::response_json [hmr_fingerprint $hmr] 200 [list \
            [list "Cache-Control" "no-store"] \
            [list "X-Content-Type-Options" "nosniff"] \
        ]]
    }

    # ------------------------------------------------------------------ the profiler: the last requests, in memory

    proc profiler_new {{cacheDir ""}} {
        variable profilers; variable prof_seq
        incr prof_seq
        set id "prof_$prof_seq"
        dict set profilers $id [dict create entries [list] max 80 cacheDir $cacheDir]
        return $id
    }

    # {name value} of the header Content-Type decides how a body is read; what can't be read is redacted as text
    proc _body {bytes type} {
        if {[string trim $bytes] eq ""} { return [::lyn::json::jnull] }
        set text [::lyn::util::text $bytes]
        set first [string index [string trimleft $text] 0]
        if {([string match -nocase *json* $type] || $first in [list \u007b \u005b]) && [string length $text] < 262144 && ![catch {::lyn::json::parse $text} v]} {
            if {[::lyn::json::jtype $v] in {object array}} { return $v }
        }
        if {[string match -nocase *x-www-form-urlencoded* $type]} { return [::lyn::json::from_dict [::lyn::html::parse_query $text]] }
        return [::lyn::json::jstr $text]
    }

    proc _cut {text max mark} { return [if {[string length $text] > $max} {format %s "[string range $text 0 [expr {$max - 1}]]$mark"} else {set text}] }

    # An entry as Studio shows it. What is secret in one place (a password in the body) is taken out of all others
    proc _entry {req res durationMs route queries errMsg} {
        ::lyn::redact::begin
        set query [::lyn::redact::value [::lyn::json::from_dict [dict get $req query]]]
        set params [expr {[dict exists $route params] ? [dict get $route params] : [dict create]}]
        set places [dict create]
        dict for {k v} $params { dict set places $k [expr {[::lyn::json::is_jval $v] ? $v : [::lyn::json::jstr $v]}] }
        set places [::lyn::redact::value [::lyn::json::jobj $places]]
        set rpc [::lyn::json::jnull]
        set parsed [_body [dict get $req body] [::lyn::http::header $req Content-Type ""]]
        if {[::lyn::json::jtype $parsed] eq "string"} {
            set body [::lyn::json::jstr [::lyn::redact::text [_cut [::lyn::json::jval $parsed] 4096 "\u2026 (truncated)"]]]
        } elseif {[dict get $route kind] eq "rpc"} {
            set body [::lyn::redact::value [::lyn::redact::rpc $parsed]]
            set rpc $body
        } else { set body [::lyn::redact::value $parsed] }

        set type [::lyn::http::get_header $res Content-Type ""]
        set out [dict get $res body]
        set isText [::lyn::http::is_text $res]
        set size [string length [if {$isText} {::lyn::util::utf8 $out} else {set out}]]
        set preview [::lyn::json::jnull]
        if {$out ne "" && $isText} {
            if {[string match -nocase *json* $type] && [string length $out] < 262144 && ![catch {::lyn::json::parse $out} v]} {
                set preview [::lyn::redact::value $v]
            } else { set preview [::lyn::json::jstr [::lyn::redact::text [_cut [::lyn::redact::forget $out] 512 \u2026]]] }
        }
        set sent [list]
        foreach h [dict get $res headers] { lappend sent [lindex $h 0] [lindex $h 1] }

        set list [list]
        set ms 0.0
        foreach q $queries {
            set ms [expr {$ms + [dict get $q durationMs]}]
            if {[llength $list] >= 50} { continue }
            set sql [string trim [dict get $q sql]]
            lappend list [::lyn::json::obj connection [::lyn::json::jstr [dict get $q connection]] sql [::lyn::json::jstr [::lyn::redact::sql $sql]] \
                bindings [::lyn::redact::bindings $sql [dict get $q bindings]] durationMs [::lyn::json::jdouble [dict get $q durationMs]] \
                rows [::lyn::json::jint [dict get $q rows]] time [::lyn::json::jdouble [dict get $q time]]]
        }
        set u [::lyn::auth::user]
        set user [dict create]
        foreach k {id name fullName email role status} { if {$u ne "" && [dict exists $u $k]} { dict set user $k [dict get $u $k] } }
        set handled [::lyn::json::jnull]
        if {[dict get $route kind] in {page endpoint rpc}} {
            set handled [::lyn::json::obj kind [::lyn::json::jstr [dict get $route kind]] pattern [::lyn::json::jstr [dict get $route pattern]] \
                handler [::lyn::json::jstr [dict get $route handler]] params $places]
        }
        set now [clock milliseconds]
        return [::lyn::json::obj \
            id [::lyn::json::jstr [::lyn::crypto::random_hex 6]] time [::lyn::json::jstr [clock format [expr {$now / 1000}] -format %H:%M:%S]] \
            timestamp [::lyn::json::jdouble [expr {$now / 1000.0}]] method [::lyn::json::jstr [dict get $req method]] \
            uri [::lyn::json::jstr [::lyn::redact::text [dict get $req uri]]] path [::lyn::json::jstr [::lyn::redact::forget [dict get $req path]]] \
            ip [::lyn::json::jstr [dict get $req remoteAddr]] status [::lyn::json::jint [dict get $res status]] \
            durationMs [::lyn::json::jdouble $durationMs] memoryMb [::lyn::json::jdouble [memory_mb]] route $handled \
            params [::lyn::json::obj query $query route $places body $body rpc $rpc] headers [::lyn::redact::headers [dict get $req headers]] \
            context [::lyn::json::obj user [expr {[dict size $user] ? [::lyn::json::from_dict $user {id}] : [::lyn::json::jnull]}] \
                isImpersonating [::lyn::json::jbool [::lyn::auth::is_impersonating]] values [::lyn::redact::value [::lyn::json::jobj [::lyn::context::all]]]] \
            response [::lyn::json::obj status [::lyn::json::jint [dict get $res status]] size [::lyn::json::jint $size] headers [::lyn::redact::headers $sent] preview $preview] \
            queryCount [::lyn::json::jint [llength $queries]] totalSqlMs [::lyn::json::jdouble [::lyn::util::round2 $ms]] queries [::lyn::json::jarr $list] \
            error [expr {$errMsg eq "" ? [::lyn::json::jnull] : [::lyn::json::jstr [::lyn::redact::text $errMsg]]}]]
    }

    # What this process takes of the memory, where the system says it in a file; else 0
    proc memory_mb {} {
        if {[catch {open /proc/self/statm r} fh]} { return 0.0 }
        set pages [lindex [gets $fh] 1]
        close $fh
        return [::lyn::util::round2 [expr {$pages * 4096.0 / 1048576}]]
    }

    # route: {kind pattern handler params}; queries: {sql bindings durationMs rows connection time} each
    proc profiler_record {profId req res durationMs route queries {errMsg ""}} {
        variable profilers
        if {![dict exists $profilers $profId]} { return }
        set entries [linsert [dict get $profilers $profId entries] 0 [_entry $req $res $durationMs $route $queries $errMsg]]
        dict set profilers $profId entries [lrange $entries 0 [expr {[dict get $profilers $profId max] - 1}]]
    }

    # The requests as typed objects, the newest first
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

    # For ::lyn::app::tells_errors only. The title tells runtime/hmr.js that the message is in the <pre>, for what it shows over
    # an open page
    proc render_error_page {errMsg req queries {trace ""}} {
        set settings [concat [list "" ""] [::lyn::mask::settings]]
        set shown [::lyn::mask::secrets [::lyn::mask::cut $errMsg $::lyn::mask::looked_at] $settings]
        if {[::lyn::http::expects_json $req]} {
            set told [list error [::lyn::json::jstr $shown]]
            if {[regexp {^(.*):([0-9]+)$} [::lyn::places::of $trace] -> file line]} { lappend told file [::lyn::json::jstr $file] line [::lyn::json::jint $line] }
            return [::lyn::http::response_json [::lyn::json::obj {*}$told] 500 [list [list "Cache-Control" "no-store"]]]
        }
        set escErr [::lyn::html::escape [::lyn::places::told $shown $trace "\n\n" ""]]
        set escPath [::lyn::html::escape [dict get $req path]]
        set qHtml ""
        foreach q $queries {
            append qHtml "<li><code>[::lyn::html::escape [::lyn::mask::secrets [dict get $q sql] $settings]]</code> <small>([dict get $q durationMs]ms)</small></li>"
        }
        set html "<!doctype html><html><head><meta charset=\"utf-8\"><title>Lyn error</title><style>body{font-family:system-ui,sans-serif;background:#1e1e26;color:#e5e7eb;padding:32px;max-width:860px;margin:auto}pre{background:#111827;padding:16px;border-radius:10px;overflow:auto;color:#fca5a5}code{color:#93c5fd}</style></head><body><h1>Unhandled Exception on <code>${escPath}</code></h1><pre>${escErr}</pre><h3>Captured SQL Queries ([llength $queries])</h3><ul>${qHtml}</ul></body></html>"
        return [::lyn::http::response_html $html 500 [list [list "Cache-Control" "no-store"]]]
    }
}
