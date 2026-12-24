# lib/lyn/routing.tcl — RouteTable (Pages, Layouts, NotFound, JSON/Multipart Endpoints) & Handler Attributes

namespace eval ::lyn::attributes {
    proc empty {} {
        return [dict create requireAuth 0 abilities [list] permissions [list] middlewares [list] rateLimit "" service ""]
    }

    # A page is refused with a page, a call or an endpoint with JSON
    proc _refuse {req isPage message status {headers {}}} {
        if {$isPage && ![::lyn::http::expects_json $req]} { return [::lyn::http::response_error $message $status $headers] }
        return [::lyn::http::response_json [::lyn::json::obj error [::lyn::json::jstr $message]] $status $headers]
    }

    proc wrap_http {scope attrs req isPage bodyCmd} {
        # 1. Rate limiting (H-12)
        if {[dict exists $attrs rateLimit] && [dict get $attrs rateLimit] ne ""} {
            set rl [dict get $attrs rateLimit]
            set maxHits [dict get $rl max]
            set winSec [dict get $rl window]
            set key "attr:${scope}:[::lyn::ip::visitor [dict get $req remoteAddr]]"
            set check [::lyn::ratelimit::hit $key $maxHits $winSec]
            if {![dict get $check allowed]} {
                return [_refuse $req $isPage "Too many requests" 429 [list [list "Retry-After" [dict get $check retryAfter]]]]
            }
        }
        # 2. Auth & Gates (H-13 fail-closed)
        set reqAuth [expr {[dict exists $attrs requireAuth] ? [dict get $attrs requireAuth] : 0}]
        set abilities [expr {[dict exists $attrs abilities] ? [dict get $attrs abilities] : [list]}]
        set perms [expr {[dict exists $attrs permissions] ? [dict get $attrs permissions] : [list]}]
        if {$reqAuth || [llength $abilities] > 0 || [llength $perms] > 0} {
            set u [::lyn::auth::user]
            if {$u eq ""} {
                if {$isPage} {
                    return [::lyn::http::response_redirect [::lyn::auth::login_redirect] 302]
                }
                return [::lyn::http::response_json [::lyn::json::obj error [::lyn::json::jstr "Unauthenticated"]] 401]
            }
            foreach ab $abilities {
                if {![::lyn::auth::can $ab [list] $u]} { return [_refuse $req $isPage "Forbidden: missing ability '$ab'" 403] }
            }
            foreach pr $perms {
                if {![::lyn::permissions::allowed $pr $u]} { return [_refuse $req $isPage "Forbidden: missing permission '$pr'" 403] }
            }
        }
        # 3. Named route middlewares
        set mwCmds [list]
        if {[dict exists $attrs middlewares]} {
            foreach mwName [dict get $attrs middlewares] {
                set fn [::lyn::middleware::get_named $mwName]
                if {$fn eq ""} {
                    # A guard that isn't there must not let everybody through
                    ::lyn::app::_log_error $req "$scope: middleware '$mwName' isn't registered, request refused" "" 403
                    return [_refuse $req $isPage "Forbidden" 403]
                }
                lappend mwCmds $fn
            }
        }
        return [::lyn::middleware::run $req $mwCmds $bodyCmd]
    }
}

namespace eval ::lyn::routing {
    proc new_table {} {
        return [dict create \
            pages [list] \
            endpoints [list] \
            notFound "" \
            rootLayout "" \
            navigationMode "spa" \
            appName "" \
        ]
    }

    proc clear {tableVar} {
        upvar 1 $tableVar tbl
        dict set tbl pages [list]
        dict set tbl endpoints [list]
        dict set tbl notFound ""
        dict set tbl rootLayout ""
    }

    proc set_root_layout {tableVar compName} {
        upvar 1 $tableVar tbl
        dict set tbl rootLayout $compName
    }

    proc set_not_found {tableVar compName} {
        upvar 1 $tableVar tbl
        dict set tbl notFound $compName
    }

    proc normalize_pattern {pat} {
        set p [::lyn::util::trim $pat]
        if {$p eq "" || [string index $p 0] ne "/"} { set p "/$p" }
        if {[string length $p] > 1 && [string index $p end] eq "/"} { set p [string range $p 0 end-1] }
        return $p
    }

    proc parse_segments {pattern {paramTypes {}}} {
        set trimmed [string trim $pattern "/"]
        if {$trimmed eq ""} { return [list] }
        set out [list]
        foreach seg [split $trimmed "/"] {
            if {([string index $seg 0] eq "\{" && [string index $seg end] eq "\}") ||
                ([string index $seg 0] eq "\[" && [string index $seg end] eq "\]")} {
                set inner [string range $seg 1 end-1]
                if {[string match "...*" $inner]} {
                    lappend out [list catchAll [string range $inner 3 end] string]
                } else {
                    set pt [expr {[dict exists $paramTypes $inner] ? [dict get $paramTypes $inner] : "string"}]
                    lappend out [list param $inner $pt]
                }
            } else {
                lappend out [list literal $seg string]
            }
        }
        return $out
    }

    proc _specificity_key {segments pattern} {
        set bits ""
        foreach s $segments {
            switch -- [lindex $s 0] {
                literal  { append bits "0" }
                param    { append bits "1" }
                catchAll { append bits "2" }
            }
        }
        return "${bits}|${pattern}"
    }

    proc file_path_to_pattern {relPath} {
        set noExt [expr {[::lyn::sources::is $relPath] ? [file rootname $relPath] : $relPath}]
        set segs [split $noExt "/"]
        if {[llength $segs] > 0 && [string tolower [lindex $segs end]] eq "index"} {
            set segs [lrange $segs 0 end-1]
        }
        set out [list]
        foreach s $segs {
            if {([string index $s 0] eq "\[" && [string index $s end] eq "\]") ||
                ([string index $s 0] eq "\{" && [string index $s end] eq "\}")} {
                set inner [string range $s 1 end-1]
                lappend out "\{$inner\}"
            } else {
                lappend out [string tolower [regsub -all {([a-z0-9])([A-Z])} $s {\1-\2}]]
            }
        }
        return "/[join $out /]"
    }

    proc add_page {tableVar pageSpec} {
        upvar 1 $tableVar tbl
        set pat [normalize_pattern [dict get $pageSpec pattern]]
        set pt [expr {[dict exists $pageSpec paramTypes] ? [dict get $pageSpec paramTypes] : [dict create]}]
        set segs [parse_segments $pat $pt]
        dict set pageSpec pattern $pat
        dict set pageSpec path $pat
        dict set pageSpec segments $segs
        dict set pageSpec specificity [_specificity_key $segs $pat]
        if {![dict exists $pageSpec layouts]} { dict set pageSpec layouts [list] }
        if {![dict exists $pageSpec attributes]} { dict set pageSpec attributes [::lyn::attributes::empty] }
        if {![dict exists $pageSpec queryParams]} { dict set pageSpec queryParams [list] }
        if {![dict exists $pageSpec sourceFile]} { dict set pageSpec sourceFile "" }

        set pages [list]
        foreach existing [dict get $tbl pages] {
            if {[dict get $existing pattern] ne $pat} { lappend pages $existing }
        }
        lappend pages $pageSpec
        set pages [lsort -command ::lyn::routing::_cmp_spec $pages]
        dict set tbl pages $pages
    }

    proc add_endpoint {tableVar epSpec} {
        upvar 1 $tableVar tbl
        set meth [string toupper [expr {[dict exists $epSpec method] ? [dict get $epSpec method] : "GET"}]]
        set pat [normalize_pattern [dict get $epSpec pattern]]
        set params [expr {[dict exists $epSpec params] ? [dict get $epSpec params] : [list]}]
        set pt [dict create]
        foreach p $params { dict set pt [dict get $p name] [dict get $p type] }
        set segs [parse_segments $pat $pt]
        dict set epSpec method $meth
        dict set epSpec pattern $pat
        dict set epSpec path $pat
        dict set epSpec segments $segs
        dict set epSpec specificity [_specificity_key $segs $pat]
        if {![dict exists $epSpec attributes]} { dict set epSpec attributes [::lyn::attributes::empty] }
        if {![dict exists $epSpec acceptsUpload]} { dict set epSpec acceptsUpload 0 }
        if {![dict exists $epSpec sourceFile]} { dict set epSpec sourceFile "" }

        set eps [list]
        foreach existing [dict get $tbl endpoints] {
            if {!([dict get $existing method] eq $meth && [dict get $existing pattern] eq $pat)} {
                lappend eps $existing
            }
        }
        lappend eps $epSpec
        set eps [lsort -command ::lyn::routing::_cmp_spec $eps]
        dict set tbl endpoints $eps
    }

    proc _cmp_spec {a b} {
        return [string compare [dict get $a specificity] [dict get $b specificity]]
    }

    # {1 value} of a parameter's type, or {0 ""} when the text of the address is none
    proc cast_url_param {raw type} {
        switch -- $type {
            int - integer {
                if {![regexp {^-?(?:0|[1-9][0-9]{0,18})$} $raw]} { return [list 0 ""] }
                if {[::lyn::util::whole $raw] eq ""} { return [list 0 ""] }
                return [list 1 [::lyn::json::jint $raw]]
            }
            double - float - number {
                set n [::lyn::util::decimal $raw]
                if {$n eq ""} { return [list 0 ""] }
                return [list 1 [::lyn::json::jdouble $n]]
            }
            bool - boolean {
                set lo [string tolower $raw]
                if {$lo in {1 true on yes}} { return [list 1 [::lyn::json::jbool 1]] }
                if {$lo in {0 false off no}} { return [list 1 [::lyn::json::jbool 0]] }
                return [list 0 ""]
            }
            array - object {
                # (written as JSON)
                if {[catch {::lyn::json::parse $raw} v] || [::lyn::json::jtype $v] ne $type} { return [list 0 ""] }
                return [list 1 $v]
            }
            default {
                return [list 1 [::lyn::json::jstr $raw]]
            }
        }
    }

    proc match_segments {segments path} {
        set trimmed [string trim $path "/"]
        set pathSegs [expr {$trimmed eq "" ? [list] : [split $trimmed "/"]}]
        set params [dict create]
        set pi 0
        set nPath [llength $pathSegs]
        set nSegs [llength $segments]
        for {set si 0} {$si < $nSegs} {incr si} {
            set seg [lindex $segments $si]
            set kind [lindex $seg 0]
            set name [lindex $seg 1]
            set type [lindex $seg 2]
            if {$kind eq "catchAll"} {
                set rest [join [lrange $pathSegs $pi end] "/"]
                dict set params $name [::lyn::json::jstr [::lyn::html::url_decode $rest 0]]
                return [list 1 $params]
            }
            if {$pi >= $nPath} { return [list 0 {}] }
            set actual [::lyn::html::url_decode [lindex $pathSegs $pi] 0]
            if {$kind eq "literal"} {
                if {$actual ne $name} { return [list 0 {}] }
            } else {
                foreach {ok casted} [cast_url_param $actual $type] {}
                if {!$ok} { return [list 0 {}] }
                dict set params $name $casted
            }
            incr pi
        }
        if {$pi != $nPath} { return [list 0 {}] }
        return [list 1 $params]
    }

    proc url_for {tbl compName {props {}}} {
        foreach p [dict get $tbl pages] {
            set cn [dict get $p componentName]
            if {$cn eq $compName || [string match "*.$compName" $cn]} {
                set used [dict create]
                set segs [list]
                foreach seg [dict get $p segments] {
                    set kind [lindex $seg 0]
                    set name [lindex $seg 1]
                    if {$kind eq "literal"} {
                        lappend segs $name
                    } else {
                        dict set used $name 1
                        set val [if {[dict exists $props $name]} {::lyn::json::unwrap [dict get $props $name]}]
                        lappend segs [::lyn::html::url_encode $val]
                    }
                }
                set base "/[join $segs /]"
                set qParts [list]
                dict for {k v} $props {
                    if {![dict exists $used $k]} {
                        set raw [::lyn::json::unwrap $v]
                        if {$raw ne ""} { lappend qParts "[::lyn::html::url_encode $k]=[::lyn::html::url_encode $raw]" }
                    }
                }
                if {[llength $qParts] > 0} { return "${base}?[join $qParts &]" }
                return $base
            }
        }
        return ""
    }

    proc handle_endpoint {tbl req} {
        set canonical [::lyn::html::canonical_path [dict get $req path]]
        set meth [dict get $req method]
        set matchedWrong [list]
        foreach ep [dict get $tbl endpoints] {
            foreach {ok pathParams} [match_segments [dict get $ep segments] $canonical] {}
            if {!$ok} { continue }
            if {[dict get $ep method] ne $meth} {
                lappend matchedWrong [dict get $ep method]
                continue
            }
            ::lyn::app::note_route endpoint [dict get $ep pattern] [dict get $ep name] $pathParams
            # H-06 body size checks
            set isMp [expr {[dict get $req baseContentType] eq "multipart/form-data"}]
            set maxB [expr {$isMp ? $::lyn::http::default_max_upload_bytes : $::lyn::http::max_body_bytes}]
            if {[string length [dict get $req body]] > $maxB} {
                return [list 1 [::lyn::http::response_json [::lyn::json::obj error [::lyn::json::jstr "Payload too large"]] 413]]
            }
            # H-07 cross-site CSRF & JSON Content-Type guard for everything that can change data
            if {$meth ni {GET HEAD OPTIONS}} {
                if {![dict get $ep acceptsUpload] && [dict get $req body] ne "" && ![::lyn::http::is_json_content_type $req]} {
                    return [list 1 [::lyn::http::response_json [::lyn::json::obj error [::lyn::json::jstr "Content-Type must be application/json"]] 415]]
                }
                if {![::lyn::http::is_json_content_type $req] && [::lyn::http::is_cross_site $req]} {
                    return [list 1 [::lyn::http::response_json [::lyn::json::obj error [::lyn::json::jstr "Cross-site request refused"]] 403]]
                }
            }
            set mergedArgs $pathParams
            dict for {qk qv} [dict get $req query] {
                if {![dict exists $mergedArgs $qk]} { dict set mergedArgs $qk [::lyn::json::jstr $qv] }
            }
            if {$meth ni {GET HEAD OPTIONS} && [dict get $req body] ne "" && [::lyn::http::is_json_content_type $req]} {
                if {[catch {::lyn::http::json_body $req} bJson]} {
                    return [list 1 [::lyn::http::response_json [::lyn::json::obj error [::lyn::json::jstr $bJson]] 400]]
                }
                if {[::lyn::json::jtype $bJson] eq "object"} {
                    dict for {bk bv} [::lyn::json::jval $bJson] {
                        if {![dict exists $mergedArgs $bk]} { dict set mergedArgs $bk $bv }
                    }
                }
            }
            if {[dict get $ep acceptsUpload]} {
                # The fields of a form, as its files, by their names
                dict for {fk fv} [dict get $req formFields] {
                    if {![dict exists $mergedArgs $fk]} { dict set mergedArgs $fk [::lyn::json::jstr $fv] }
                }
            }
            set rParams [dict create]
            dict for {pk pv} $pathParams { dict set rParams $pk [::lyn::json::unwrap $pv] }
            dict set req routeParams $rParams

            set handlerCmd [dict get $ep handler]
            set rc [catch {
                ::lyn::attributes::wrap_http [dict get $ep name] [dict get $ep attributes] $req 0 \
                    [list ::lyn::routing::_invoke_ep $handlerCmd $mergedArgs]
            } res opts]
            if {$rc != 0} {
                set ec [dict get $opts -errorcode]
                set tag [lindex $ec 0]
                if {$tag eq "LYN_VALIDATION"} {
                    set ed [lindex $ec 1]
                    set errObj [dict create]
                    dict for {ek ev} $ed {
                        set arr [list]
                        foreach m $ev { lappend arr [::lyn::json::jstr $m] }
                        dict set errObj $ek [::lyn::json::jarr $arr]
                    }
                    return [list 1 [::lyn::http::response_json [::lyn::json::obj error [::lyn::json::jstr $res] data [::lyn::json::obj errors [::lyn::json::jobj $errObj]]] 422]]
                } elseif {$tag eq "LYN_HTTP"} {
                    set st [lindex $ec 1]
                    return [list 1 [::lyn::http::response_json [::lyn::json::obj error [::lyn::json::jstr $res]] $st]]
                }
                return -options $opts $res
            }
            return [list 1 $res]
        }
        if {[llength $matchedWrong] > 0} {
            set allow [join [lsort -unique $matchedWrong] ", "]
            return [list 1 [::lyn::http::response_json [::lyn::json::obj error [::lyn::json::jstr "Method not allowed"]] 405 [list [list "Allow" $allow]]]]
        }
        return [list 0 ""]
    }

    proc _invoke_ep {handlerCmd mergedArgs req} {
        return [uplevel #0 [list {*}$handlerCmd $req $mergedArgs]]
    }

    proc handle_page {tbl req {hmrPath ""} {rpcPath "/_lyn/rpc"} {cspNonce ""}} {
        set canonical [::lyn::html::canonical_path [dict get $req path]]
        foreach p [dict get $tbl pages] {
            foreach {ok pathParams} [match_segments [dict get $p segments] $canonical] {}
            if {!$ok} { continue }
            ::lyn::app::note_route page [dict get $p pattern] [dict get $p componentName] $pathParams
            # (a form without an address of its own comes back to its page)
            if {[dict get $req method] ni {GET HEAD POST}} { return [::lyn::http::with_header [::lyn::http::response_text "Method Not Allowed" 405] Allow "GET, HEAD, POST"] }
            # The path counts before the query. What the query says has to be of the parameter's type, else the default counts
            set given [dict create]
            dict for {k v} [dict get $req query] { dict set given $k [::lyn::json::jstr $v] }
            foreach qp [dict get $p queryParams] {
                set k [dict get $qp name]
                set ok 0
                if {[dict exists $given $k]} { foreach {ok v} [cast_url_param [dict get $req query $k] [dict get $qp type]] {} }
                if {$ok} { dict set given $k $v } elseif {[dict get $qp optional]} { dict set given $k [::lyn::compiler::default_of $qp] } else { dict unset given $k }
            }
            dict unset given children
            return [render_page $tbl [dict get $p componentName] [dict merge $given $pathParams] [dict get $p layouts] [dict get $p attributes] $req 200 $hmrPath $rpcPath $cspNonce]
        }
        # Not Found
        set nf [dict get $tbl notFound]
        if {$nf ne "" && [::lyn::component::get $nf] ne ""} {
            set rl [dict get $tbl rootLayout]
            set layouts [expr {$rl ne "" ? [list $rl] : [list]}]
            return [render_page $tbl $nf [dict create] $layouts [::lyn::attributes::empty] $req 404 $hmrPath $rpcPath $cspNonce]
        }
        return [::lyn::http::response_text "404 Not Found" 404]
    }

    proc render_page {tbl compName props layouts attrs req defaultStatus hmrPath rpcPath cspNonce} {
        ::lyn::page::begin_request [dict get $req path] [dict get $req host] [list ::lyn::routing::url_for $tbl]
        set rc [catch {
            ::lyn::attributes::wrap_http $compName $attrs $req 1 \
                [list ::lyn::routing::_render_page_inner $tbl $compName $props $layouts $defaultStatus $hmrPath $rpcPath $cspNonce]
        } res opts]
        if {$rc != 0} {
            set ec [dict get $opts -errorcode]
            set tag [lindex $ec 0]
            if {$tag eq "LYN_REDIRECT"} {
                return [::lyn::http::response_redirect [lindex $ec 2] [lindex $ec 1]]
            }
            if {$tag eq "LYN_NOT_FOUND"} {
                set nf [dict get $tbl notFound]
                if {$nf ne "" && $nf ne $compName && [::lyn::component::get $nf] ne ""} {
                    set rl [dict get $tbl rootLayout]
                    set nLayouts [expr {$rl ne "" ? [list $rl] : [list]}]
                    return [render_page $tbl $nf [dict create] $nLayouts [::lyn::attributes::empty] $req 404 $hmrPath $rpcPath $cspNonce]
                }
                return [::lyn::http::response_text "404 Not Found" 404]
            }
            return -options $opts $res
        }
        return $res
    }

    proc _render_page_inner {tbl compName props layouts defaultStatus hmrPath rpcPath cspNonce req} {
        set pageHtml [::lyn::component::render_component $compName $props]
        set pageTitle [::lyn::page::get_title]
        set layoutChain [list]
        set innerSlot [expr {[llength $layouts] > 0 ? [lindex $layouts end] : ""}]
        set bodyHtml "<lyn-slot data-pe-slot=\"[::lyn::html::escape $innerSlot]\">${pageHtml}</lyn-slot>"
        # Wrap from innermost layout to outermost layout
        for {set i [expr {[llength $layouts] - 1}]} {$i >= 0} {incr i -1} {
            set layName [lindex $layouts $i]
            if {[::lyn::component::get $layName] eq ""} { continue }
            set layoutChain [linsert $layoutChain 0 $layName]
            set layProps [dict create children [::lyn::ssr::html_value $bodyHtml many]]
            set bodyHtml [::lyn::component::render_component $layName $layProps]
            # The title nearest to the page counts
            if {$pageTitle eq ""} { set pageTitle [::lyn::page::get_title] }
            if {$i > 0} {
                set outerSlot [lindex $layouts [expr {$i - 1}]]
                set bodyHtml "<lyn-slot data-pe-slot=\"[::lyn::html::escape $outerSlot]\">${bodyHtml}</lyn-slot>"
            }
        }
        set finalTitle [if {$pageTitle ne ""} {set pageTitle} else {::lyn::page::get_title}]
        if {$finalTitle eq ""} { set finalTitle [dict get $tbl appName] }
        set doc [::lyn::page::document $bodyHtml [dict create \
            title $finalTitle \
            headTags [::lyn::page::get_head_tags] \
            componentJs [::lyn::component::collected_js] \
            hasInteractive [::lyn::component::has_interactive] \
            hasLive [::lyn::component::has_live] \
            navigation [dict get $tbl navigationMode] \
            rpcPath $rpcPath \
            runtimePath "/_lyn/lyn.js" \
            hmrPath $hmrPath \
            layoutChain $layoutChain \
            cspNonce $cspNonce \
        ]]
        return [::lyn::http::response_html $doc $defaultStatus]
    }
}
