# lib/lyn/runtime.tcl — Page, Shared Context, ComponentContext/Registry & BrowserRuntime (lyn.js + Tree-Shaking)

namespace eval ::lyn::context {
    variable store [dict create]

    proc reset {} {
        variable store
        set store [dict create]
    }

    proc get {key {default ""}} {
        variable store
        if {[dict exists $store $key]} { return [dict get $store $key] }
        return $default
    }

    proc set_val {key val} {
        variable store
        dict set store $key $val
    }

    proc has {key} {
        variable store
        return [dict exists $store $key]
    }

    # {key typed-value …} of everything in it
    proc all {} {
        variable store
        set out [dict create]
        dict for {k v} $store { dict set out $k [expr {[::lyn::json::is_jval $v] ? $v : [::lyn::json::jstr $v]}] }
        return $out
    }
}

namespace eval ::lyn::browser_runtime {
    variable loaded 0
    variable files [dict create]
    variable version ""
    variable stdlib_params "{php,global}"
    variable stdlib_helpers [dict create]
    variable stdlib_functions [dict create]
    variable stdlib_needs [dict create]

    proc _ensure_loaded {} {
        variable loaded
        variable files
        variable version
        variable stdlib_params
        variable stdlib_helpers
        variable stdlib_functions
        variable stdlib_needs
        if {$loaded} { return }
        set loaded 1
        set distDir [file join [::lyn::root_dir] runtime dist]
        foreach name {lyn nav hmr blocks components context live call server tclops} {
            set p [file join $distDir "${name}.js"]
            if {[file isfile $p]} {
                set fh [open $p r]
                ::lyn::util::text_file $fh
                dict set files $name [read $fh]
                close $fh
            }
        }
        set stdPath [file join $distDir tcl.json]
        if {[file isfile $stdPath]} {
            set fh [open $stdPath r]
            ::lyn::util::text_file $fh
            set raw [read $fh]
            close $fh
            if {![catch {::lyn::json::parse_plain $raw} parsed]} {
                if {[dict exists $parsed params]} { set stdlib_params [dict get $parsed params] }
                if {[dict exists $parsed helpers]} { set stdlib_helpers [dict get $parsed helpers] }
                if {[dict exists $parsed functions]} { set stdlib_functions [dict get $parsed functions] }
                if {[dict exists $parsed needs]} { set stdlib_needs [dict get $parsed needs] }
            }
        }
        set combined ""
        foreach k [lsort [dict keys $files]] {
            append combined "${k}:[dict get $files $k]\n"
        }
        set version [string range [::lyn::crypto::sha256_hex $combined] 0 11]
    }

    proc version {} {
        _ensure_loaded
        variable version
        return $version
    }

    proc source_for {name} {
        _ensure_loaded
        variable files
        if {[dict exists $files $name]} { return [dict get $files $name] }
        return ""
    }

    proc stdlib_function_names {} {
        _ensure_loaded
        variable stdlib_functions
        return [lsort [dict keys $stdlib_functions]]
    }

    proc handle_request {req} {
        _ensure_loaded
        variable version
        set q [dict get $req query]
        set part [if {[dict exists $q part]} {dict get $q part}]
        if {$part ne ""} {
            if {$part ni {nav hmr}} {
                return [::lyn::http::response_text "Not Found" 404]
            }
            set name $part
        } else {
            set name "lyn"
        }
        set js [source_for $name]
        if {$js eq ""} {
            return [::lyn::http::response_text "Runtime asset missing" 500]
        }
        set reqV [if {[dict exists $q v]} {dict get $q v}]
        set cc [expr {$reqV eq $version && $version ne "" ? "public, max-age=31536000, immutable" : "no-cache"}]
        return [::lyn::http::response 200 [list \
            [list "Content-Type" "application/javascript; charset=utf-8"] \
            [list "Cache-Control" $cc] \
            [list "X-Content-Type-Options" "nosniff"] \
        ] $js]
    }

    proc inline_prelude {componentJs {forceLive 0}} {
        _ensure_loaded
        set pieces [list]
        if {[string first "__pe.h(" $componentJs] >= 0 || [string first "__pe.frag(" $componentJs] >= 0 ||
            [string first "__pe.t(" $componentJs] >= 0 || [string first "__pe.l(" $componentJs] >= 0 ||
            [string first "blocks:" $componentJs] >= 0} {
            set s [source_for blocks]
            if {$s ne ""} { lappend pieces $s }
        }
        if {[string first "__pe.c(" $componentJs] >= 0} {
            set s [source_for components]
            if {$s ne ""} { lappend pieces $s }
        }
        if {[string first "context:" $componentJs] >= 0 || [string first "\"context\"" $componentJs] >= 0} {
            set s [source_for context]
            if {$s ne ""} { lappend pieces $s }
        }
        if {$forceLive || [string first "live:true" $componentJs] >= 0 || [string first "live: true" $componentJs] >= 0 || [string first "\"live\":true" $componentJs] >= 0} {
            set s [source_for live]
            if {$s ne ""} { lappend pieces $s }
        }
        if {[string first "calls:" $componentJs] >= 0 || [string first "s.__call(" $componentJs] >= 0} {
            set s [source_for call]
            if {$s ne ""} { lappend pieces $s }
        }
        if {$forceLive || [string first "callServer(" $componentJs] >= 0 || [string first "serverValue(" $componentJs] >= 0} {
            set s [source_for server]
            if {$s ne ""} { lappend pieces $s }
        }
        if {[string first "__lynT." $componentJs] >= 0} { lappend pieces [source_for tclops] }
        set ext [tree_shake_stdlib $componentJs]
        if {$ext ne ""} { lappend pieces $ext }
        return [join $pieces "\n"]
    }

    proc tree_shake_stdlib {js} {
        _ensure_loaded
        variable stdlib_params
        variable stdlib_helpers
        variable stdlib_functions
        variable stdlib_needs

        set neededFuncs [dict create]
        set neededHelpers [dict create]
        set queue [list]
        foreach {full fnName} [regexp -all -inline {__pe\.(?:tcl|swift|php)\.([A-Za-z_][A-Za-z0-9_]*)} $js] {
            if {[dict exists $stdlib_functions $fnName] && ![dict exists $neededFuncs $fnName]} {
                dict set neededFuncs $fnName 1
                lappend queue $fnName
            }
        }
        while {[llength $queue] > 0} {
            set cur [lindex $queue end]
            set queue [lrange $queue 0 end-1]
            if {[dict exists $stdlib_needs $cur]} {
                foreach dep [dict get $stdlib_needs $cur] {
                    if {[dict exists $stdlib_helpers $dep] && ![dict exists $neededHelpers $dep]} {
                        dict set neededHelpers $dep 1
                        lappend queue $dep
                    } elseif {[dict exists $stdlib_functions $dep] && ![dict exists $neededFuncs $dep]} {
                        dict set neededFuncs $dep 1
                        lappend queue $dep
                    }
                }
            }
        }
        if {[dict size $neededFuncs] == 0} { return "" }
        set hList [list]
        foreach k [lsort [dict keys $neededHelpers]] { lappend hList [dict get $stdlib_helpers $k] }
        set fList [list]
        foreach k [lsort [dict keys $neededFuncs]] { lappend fList [dict get $stdlib_functions $k] }
        return "__pe.tcl.extend(($stdlib_params)=>{[join $hList "\n"]\nreturn{[join $fList ,]};});"
    }
}

namespace eval ::lyn::page {
    variable req_path "/"
    variable req_host "localhost"
    variable page_title ""
    variable head_tags [list]
    variable route_lookup_cmd ""

    proc begin_request {path host {lookupCmd ""}} {
        variable req_path
        variable req_host
        variable page_title
        variable head_tags
        variable route_lookup_cmd
        set req_path $path
        set req_host $host
        set page_title ""
        set head_tags [list]
        set route_lookup_cmd $lookupCmd
        ::lyn::context::reset
        ::lyn::component::begin_request
    }

    proc title {t} {
        variable page_title
        set page_title $t
    }

    proc get_title {} {
        variable page_title
        return $page_title
    }

    proc head {htmlTag} {
        variable head_tags
        if {$htmlTag ne "" && [lsearch -exact $head_tags $htmlTag] < 0} {
            lappend head_tags $htmlTag
        }
    }

    proc meta {name content} {
        head "<meta name=\"[::lyn::html::escape $name]\" content=\"[::lyn::html::escape $content]\">"
    }

    proc get_head_tags {} {
        variable head_tags
        return $head_tags
    }

    proc path {} {
        variable req_path
        return $req_path
    }

    proc host {} {
        variable req_host
        return $req_host
    }

    proc redirect {location {status 302}} {
        ::lyn::throw_redirect $location $status
    }

    proc not_found {{msg "Not Found"}} {
        ::lyn::throw_not_found $msg
    }

    proc url {component {props {}}} {
        variable route_lookup_cmd
        if {$route_lookup_cmd ne ""} {
            set resolved [uplevel #0 [list {*}$route_lookup_cmd $component $props]]
            if {$resolved ne ""} { return $resolved }
        }
        return "/"
    }

    # JavaScript in a <script>: nothing in it ends the tag, however it is written
    proc _inline {js} { return [regsub -all -nocase {</(script)} $js {<\\/\1}] }

    proc document {bodyHtml opts} {
        set title [if {[dict exists $opts title] && [dict get $opts title] ne ""} {dict get $opts title} else {format %s "Lyn-Tcl App"}]
        set headTags [expr {[dict exists $opts headTags] ? [dict get $opts headTags] : [list]}]
        set componentJs [expr {[dict exists $opts componentJs] ? [dict get $opts componentJs] : ""}]
        set hasInteractive [expr {[dict exists $opts hasInteractive] ? [dict get $opts hasInteractive] : 0}]
        set hasLive [expr {[dict exists $opts hasLive] ? [dict get $opts hasLive] : 0}]
        set navigation [expr {[dict exists $opts navigation] ? [dict get $opts navigation] : "spa"}]
        set rpcPath [expr {[dict exists $opts rpcPath] ? [dict get $opts rpcPath] : "/_lyn/rpc"}]
        set runtimePath [expr {[dict exists $opts runtimePath] ? [dict get $opts runtimePath] : "/_lyn/lyn.js"}]
        set hmrPath [expr {[dict exists $opts hmrPath] ? [dict get $opts hmrPath] : ""}]
        set layoutChain [expr {[dict exists $opts layoutChain] ? [dict get $opts layoutChain] : [list]}]
        set cspNonce [if {[dict exists $opts cspNonce]} {dict get $opts cspNonce}]

        set bodyAttr [expr {[dict exists $opts bodyStyle] ? " style=\"[::lyn::html::escape [dict get $opts bodyStyle]]\"" : ""}]
        set ver [::lyn::browser_runtime::version]
        set nonceAttr [expr {$cspNonce ne "" ? " nonce=\"[::lyn::html::escape $cspNonce]\"" : ""}]

        set headParts [list]
        lappend headParts "<meta charset=\"utf-8\">"
        lappend headParts "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">"
        lappend headParts "<title>[::lyn::html::escape $title]</title>"
        lappend headParts "<style${nonceAttr}>lyn-slot{display:contents}</style>"
        lappend headParts "<meta name=\"lyn-rpc\" content=\"[::lyn::html::escape $rpcPath]\">"
        lappend headParts "<meta name=\"lyn-navigation\" content=\"[::lyn::html::escape $navigation]\">"
        if {[llength $layoutChain] > 0} {
            lappend headParts "<meta name=\"lyn-layouts\" content=\"[::lyn::html::escape [join $layoutChain ,]]\">"
        }
        if {$hmrPath ne ""} {
            lappend headParts "<meta name=\"lyn-hmr\" content=\"[::lyn::html::escape $hmrPath]\">"
        }
        if {[::lyn::session::is_active]} {
            set csrf [::lyn::session::csrf_token]
            if {$csrf ne ""} {
                lappend headParts "<meta name=\"csrf-token\" content=\"[::lyn::html::escape $csrf]\">"
            }
        }
        # (only for a page whose browser code asks: the list is in the database, which other pages may not need)
        if {[string first "_can(" $componentJs] >= 0} {
            set perms [::lyn::permissions::effective_permissions]
            set pItems [list]
            foreach pr $perms { lappend pItems [::lyn::json::jstr $pr] }
            set pJson [::lyn::json::encode [::lyn::json::jarr $pItems]]
            lappend headParts "<meta name=\"lyn-permissions\" content=\"[::lyn::html::escape $pJson]\">"
        }
        foreach ht $headTags { lappend headParts $ht }

        set scripts ""
        set needsRuntime [expr {$hasInteractive || $navigation eq "spa" || $hmrPath ne ""}]
        if {$needsRuntime && [dict exists $opts inlineRuntime]} {
            # For a page that can't load anything: its frame belongs to no site
            append scripts "\n<script data-lyn-runtime>\n[_inline [::lyn::browser_runtime::source_for lyn]]\n</script>"
        } elseif {$needsRuntime} {
            append scripts "\n<script src=\"[::lyn::html::escape $runtimePath]?v=[::lyn::html::escape $ver]\" data-lyn-runtime${nonceAttr}></script>"
        }
        if {$navigation eq "spa"} {
            append scripts "\n<script src=\"[::lyn::html::escape $runtimePath]?part=nav&amp;v=[::lyn::html::escape $ver]\" data-lyn-runtime${nonceAttr}></script>"
        }
        if {$hmrPath ne ""} {
            append scripts "\n<script data-lyn-runtime${nonceAttr}>window.__lyn&&(window.__lyn.hmrPoll=true,window.__lyn.hmrInterval=2000);</script>"
            append scripts "\n<script src=\"[::lyn::html::escape $runtimePath]?part=hmr&amp;v=[::lyn::html::escape $ver]\" data-lyn-runtime${nonceAttr}></script>"
        }
        if {$componentJs ne ""} {
            set prelude [::lyn::browser_runtime::inline_prelude $componentJs $hasLive]
            set fullInline [expr {$prelude ne "" ? "${prelude}\n${componentJs}" : $componentJs}]
            append scripts "\n<script data-lyn-components${nonceAttr}>\n[_inline $fullInline]\n</script>"
        }

        return "<!DOCTYPE html>\n<html lang=\"en\">\n<head>\n[join $headParts "\n"]\n</head>\n<body$bodyAttr>\n${bodyHtml}${scripts}\n</body>\n</html>"
    }
}

namespace eval ::lyn::component {
    variable entries [dict create]
    variable req_seq 0
    variable req_js [dict create]
    variable req_js_order [list]
    variable req_has_interactive 0
    variable req_has_live 0
    variable req_live_from ""
    variable debug_mode 0

    # Active render contexts stack (for nested component renders)
    variable ctx_stack [list]

    proc reset {} {
        variable entries
        set entries [dict create]
        begin_request
    }

    proc configure {args} {
        variable debug_mode
        foreach {k v} $args {
            if {$k eq "-debug"} { set debug_mode $v }
        }
    }

    proc begin_request {} {
        variable req_seq
        variable req_js
        variable req_js_order
        variable req_has_interactive
        variable req_has_live
        variable req_live_from ""
        variable ctx_stack
        set req_seq 0
        set req_js [dict create]
        set req_js_order [list]
        set req_has_interactive 0
        set req_has_live 0
        set ctx_stack [list]
        ::lyn::ssr::reset
        set ::lyn::compiler::render_depth 0
        set ::lyn::compiler::current ""
    }

    proc register {name entryDict} {
        variable entries
        dict set entries $name $entryDict
    }

    proc get {name} {
        variable entries
        if {[dict exists $entries $name]} { return [dict get $entries $name] }
        return ""
    }

    proc unregister {name} {
        variable entries
        dict unset entries $name
    }

    # Puts the browser code of a component on the page, with that of the components it shows
    proc need_js {name} {
        variable entries; variable req_js; variable req_js_order; variable req_has_interactive
        if {[dict exists $req_js $name] || ![dict exists $entries $name]} { return }
        set e [dict get $entries $name]
        dict set req_js $name [dict get $e minifiedJs]
        set req_has_interactive 1
        if {[dict exists $e deps]} { foreach d [dict get $e deps] { need_js $d } }
        lappend req_js_order $name
    }

    proc all_names {} {
        variable entries
        return [lsort [dict keys $entries]]
    }

    # A component whose browser code throws is reported by its name, and the others still work
    proc _guarded {name js} {
        return "window.__lyn&&window.__lyn.guard([::lyn::json::encode [::lyn::json::jstr $name]],()=>{\n$js\n});"
    }

    proc collected_js {} {
        variable req_js
        variable req_js_order
        variable entries
        # Components that others show first, then the ones that start by themselves
        set parts [list]
        set last [list]
        foreach k $req_js_order {
            set e [expr {[dict exists $entries $k] ? [dict get $entries $k] : ""}]
            if {[dict exists $e defJs]} {
                if {[dict get $e defJs] ne ""} { lappend parts [_guarded $k [dict get $e defJs]] }
                if {[dict get $e regJs] ne ""} { lappend last [_guarded $k [dict get $e regJs]] }
            } elseif {[dict get $req_js $k] ne ""} {
                lappend last [_guarded $k [dict get $req_js $k]]
            }
        }
        return [join [concat $parts $last] "\n"]
    }

    proc has_interactive {} {
        variable req_has_interactive
        return $req_has_interactive
    }

    proc has_live {} {
        variable req_has_live
        return $req_has_live
    }

    # --- Per-Component Render Context helpers (used by both compiled .lynt and native demos) ---

    proc ctx_new {compName id} {
        return [dict create \
            name $compName \
            id $id \
            state [dict create] \
            props [dict create] \
            live [dict create] \
            calls [dict create] \
            hasLive 0 \
        ]
    }

    proc ctx_state {ctxVar key initialJval} {
        upvar 1 $ctxVar ctx
        dict set ctx state $key $initialJval
        return $initialJval
    }

    proc ctx_prop {ctxVar key jval} {
        upvar 1 $ctxVar ctx
        dict set ctx props $key $jval
        return $jval
    }

    proc ctx_context {ctxVar stateKey contextKey defaultJval} {
        upvar 1 $ctxVar ctx
        if {[::lyn::context::has $contextKey]} {
            set v [::lyn::context::get $contextKey]
        } else {
            set v $defaultJval
            ::lyn::context::set_val $contextKey $v
        }
        dict set ctx state $stateKey $v
        return $v
    }

    # The number that the live values of a page go on from: the newest event before anything on the page was read. What is
    # published while the page is made comes after it, so the browser hears of that. While nobody can read it, the page is shown
    # all the same: with 0, as the browser asks for what is new from there on
    proc live_from {} {
        variable req_live_from
        if {$req_live_from eq "" && [catch {::lyn::live::current_cursor} req_live_from opts]} {
            ::lyn::app::_log_error {method LIVE path events} $req_live_from [dict get $opts -errorinfo]
            set req_live_from 0
        }
        return $req_live_from
    }

    # Whether a component may show live values. One of Tcl code doesn't say
    proc _may_be_live {entry} {
        if {![dict exists $entry spec]} { return [llength $::lyn::live::rules] }
        return [expr {[dict get $entry spec live] || [dict exists $entry spec liveInside]}]
    }

    proc ctx_live {ctxVar stateKey channels initialJval rpcName {rpcArgs {}}} {
        upvar 1 $ctxVar ctx
        dict set ctx state $stateKey $initialJval
        set chList [list]
        foreach ch $channels { lappend chList [::lyn::json::jstr $ch] }
        set argList [list]
        foreach a $rpcArgs { lappend argList $a }
        set liveSpec [::lyn::json::obj \
            channels [::lyn::json::jarr $chList] \
            rpc [::lyn::json::jstr $rpcName] \
            args [::lyn::json::jarr $argList] \
            cursor [::lyn::json::jint [live_from]] \
        ]
        dict set ctx live $stateKey $liveSpec
        dict set ctx hasLive 1
        return $initialJval
    }

    proc reactive_text {slotIdx jval} {
        set txt [::lyn::json::unwrap $jval]
        return "<!--pe:t:${slotIdx}-->[::lyn::html::escape $txt]<!--/pe:t:${slotIdx}-->"
    }

    proc reactive_block {slotIdx innerHtml} {
        return "<!--pe:b:${slotIdx}-->${innerHtml}<!--/pe:b:${slotIdx}-->"
    }

    # Balanced single-root HTML check (prevents unnecessary display:contents wrapper on single-root layouts)
    proc _is_single_root_element {html} {
        set s [string trim $html]
        if {![regexp {^<([A-Za-z][A-Za-z0-9\-]*)(\s[^>]*)?/?>} $s openMatch tagName]} {
            return 0
        }
        set voidTags {area base br col embed hr img input link meta param source track wbr}
        set tagLower [string tolower $tagName]
        if {$tagLower in $voidTags || [string match "*/>" $openMatch]} {
            return [expr {[string length $openMatch] == [string length $s]}]
        }
        set depth 0
        set len [string length $s]
        set i 0
        set closedAtEnd 0
        while {$i < $len} {
            set lt [string first "<" $s $i]
            if {$lt < 0} { break }
            if {[string range $s $lt [expr {$lt + 3}]] eq "<!--"} {
                set ce [string first "-->" $s [expr {$lt + 4}]]
                if {$ce < 0} { return 0 }
                set i [expr {$ce + 3}]
                continue
            }
            set gt [string first ">" $s [expr {$lt + 1}]]
            if {$gt < 0} { return 0 }
            set tag [string range $s $lt $gt]
            if {[regexp {^</([A-Za-z][A-Za-z0-9\-]*)\s*>$} $tag -> ctag]} {
                incr depth -1
                if {$depth == 0} {
                    set rest [string trim [string range $s [expr {$gt + 1}] end]]
                    return [expr {$rest eq ""}]
                }
                if {$depth < 0} { return 0 }
            } elseif {[regexp {^<([A-Za-z][A-Za-z0-9\-]*)(\s[^>]*)?>$} $tag -> otag]} {
                set ol [string tolower $otag]
                if {$ol ni $voidTags && ![string match "*/>" $tag]} {
                    incr depth
                }
            }
            set i [expr {$gt + 1}]
        }
        return 0
    }

    proc _inject_root_attrs {html peId compName} {
        set s [string trim $html]
        set attrs " data-pe-id=\"[::lyn::html::escape $peId]\" data-pe-comp=\"[::lyn::html::escape $compName]\""
        if {[_is_single_root_element $s]} {
            if {[regsub {^(<[A-Za-z][A-Za-z0-9\-]*)} $s "\\1${attrs}" out]} {
                return $out
            }
        }
        return "<div style=\"display:contents\"${attrs}>${s}</div>"
    }

    proc render_component {compName {props {}}} {
        variable entries
        variable req_seq
        variable req_js
        variable req_js_order
        variable req_has_interactive
        variable req_has_live

        if {![dict exists $entries $compName]} {
            return -code error "Unknown component '$compName'"
        }
        set entry [dict get $entries $compName]
        set isInteractive [expr {[dict exists $entry isInteractive] ? [dict get $entry isInteractive] : 0}]
        set minJs [expr {[dict exists $entry minifiedJs] ? [dict get $entry minifiedJs] : ""}]
        set renderer [dict get $entry renderer]
        if {[_may_be_live $entry]} { live_from }

        incr req_seq
        set peId "p${req_seq}"
        set ::lyn::component::_cur_ctx_$peId [ctx_new $compName $peId]
        set ctxVar "::lyn::component::_cur_ctx_$peId"
        set rc [catch {uplevel #0 [list {*}$renderer $props $ctxVar]} html opts]
        set finalCtx [set $ctxVar]
        unset -nocomplain $ctxVar
        if {$rc != 0} {
            return -options $opts $html
        }

        if {!$isInteractive} {
            # Zero-JS static component: emit raw HTML, 0 bytes JS!
            return $html
        }

        set req_has_interactive 1
        if {[dict get $finalCtx hasLive]} { set req_has_live 1 }
        if {$minJs ne ""} { need_js $compName }

        set payloadDict [dict create]
        dict set payloadDict state [::lyn::json::jobj [dict get $finalCtx state]]
        dict set payloadDict props [::lyn::json::jobj [dict get $finalCtx props]]
        if {[dict size [dict get $finalCtx live]] > 0} {
            dict set payloadDict live [::lyn::json::jobj [dict get $finalCtx live]]
        }
        if {[dict size [dict get $finalCtx calls]] > 0} {
            dict set payloadDict calls [::lyn::json::jobj [dict get $finalCtx calls]]
        }
        set stateJson [::lyn::json::encode [::lyn::json::jobj $payloadDict] 1]
        set wrapped [_inject_root_attrs $html $peId $compName]
        return "${wrapped}<script type=\"application/json\" data-pe-state=\"[::lyn::html::escape $peId]\">${stateJson}</script>"
    }
}
