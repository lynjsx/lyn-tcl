# lib/lyn/graph.tcl — the component graph Lyn Studio draws (GET /_lyn/studio/api/graph)
#
# Every component of the project with its props, the components it renders (and the props it passes them), the
# pages and their layouts, and the contexts each component reads or writes: shared browser state
# (`set cart [context "cart" [jarr {}]]`) and the request's values on the server (`::lyn::context::get/has/set_val`).
#
# Built from the compiler's own reading of each .lynt file (::lyn::compiler::parse_source: its procs, their
# parameters, the markup and the JavaScript trees of handlers and fn bodies), and from the same page rules the
# project uses for its routes (::lyn::project::_page_role, _layouts_for). Nothing is run. A file that doesn't parse
# is listed in `problems`; the rest is still drawn. The shape is the same in every Lyn port; the view is
# resources/ui/studio-graph.js.

namespace eval ::lyn::graph {
    variable tags [list]
    variable writes [dict create]

    # The graph of a project: a typed JSON object {components contexts problems}
    proc build {proj} {
        set root [dict get $proj rootDir]
        set parsed [list]
        set problems [list]
        foreach f [::lyn::project::discover_source_files $proj] {
            set file [_display $root $f]
            if {[catch {::lyn::compiler::parse_source [::lyn::project::_read $f] $f} res opts]} {
                set line 0
                set ec [dict get $opts -errorcode]
                if {[lindex $ec 0] eq "LYN_COMPILE_ERROR"} { set line [lindex $ec 2] }
                regsub {^.*?:\d+:\d+: } $res "" res
                lappend problems [dict create file $file line $line message $res]
                continue
            }
            lappend parsed [list $file $res]
        }

        # Components are found by name in the whole app (a name that exists twice is a compile error)
        set comps [dict create]
        foreach pf $parsed {
            foreach {file f} $pf {}
            foreach p [dict get $f procs] {
                if {[dict get $p kind] ne "component"} { continue }
                set name [dict get $p name]
                if {[dict exists $comps $name]} {
                    lappend problems [dict create file $file line [dict get $p line] \
                        message "$name exists twice: it is also in [dict get $comps $name file]. Names are found without their namespace, so they have to differ."]
                    continue
                }
                dict set comps $name [dict create file $file abs [dict get $f file] entry $p]
            }
        }

        # Pages and layouts, as the project finds them (::lyn::project::refresh)
        set routeOf [dict create]
        set layoutAt [dict create]
        set notFound ""
        dict for {name c} $comps {
            set p [dict get $c entry]
            foreach r [dict get $p attrs routes] {
                if {![dict get $r isEndpoint] && ![dict exists $routeOf $name]} {
                    dict set routeOf $name [::lyn::routing::normalize_pattern [dict get $r path]]
                }
            }
            foreach {kind pattern} [::lyn::project::_page_role $proj [dict get $c abs] $p] {}
            switch -- $kind {
                page { if {![dict exists $routeOf $name]} { dict set routeOf $name $pattern } }
                layout { if {![dict exists $layoutAt $pattern]} { dict set layoutAt $pattern $name } }
                not_found { if {$notFound eq ""} { set notFound $name; dict set routeOf $name "/*" } }
            }
        }
        set rootLayout [expr {[dict exists $layoutAt ""] ? [dict get $layoutAt ""] : ""}]
        set isLayout [dict create]
        dict for {_ n} $layoutAt { dict set isLayout $n 1 }

        set contexts [dict create]
        set components [list]
        foreach pf $parsed {
            foreach {file f} $pf {}
            set source [dict get $f source]
            foreach p [dict get $f procs] {
                set name [dict get $p name]
                # The request's values on the server: any proc may read or set them
                set server [_server_uses [dict get $p body]]
                foreach u $server { _use contexts server [lindex $u 0] $name [lindex $u 1] }
                if {[dict get $p kind] ne "component" || [dict get [dict get $comps $name] abs] ne [dict get $f file]} { continue }

                # What its markup renders, and which variables its handlers and fn bodies assign
                variable tags; variable writes
                set tags [list]
                set writes [dict create]
                set decls [list]
                set ::lyn::graph::source $source
                if {[catch { _items [dict get $p items] decls } err]} {
                    lappend problems [dict create file $file line [dict get $p line] message "Can't read the markup of $name: $err"]
                }
                set renders [list]
                foreach node [lsort -command [list ::lyn::graph::_by_pos] $tags] {
                    set tag [dict get $node tag]
                    set props [list]
                    foreach a [dict get $node attrs] {
                        set an [dict get $a name]
                        # key and permission are read by Lyn, the component doesn't get them
                        if {$an in {key permission} || $an in $props} { continue }
                        lappend props $an
                    }
                    if {[llength [dict get $node children]] > 0 && "children" ni $props} { lappend props children }
                    set target [_resolve $comps $tag]
                    lappend renders [::lyn::json::obj \
                        component [expr {$target eq "" ? [::lyn::json::jnull] : [::lyn::json::jstr $target]}] \
                        tag [::lyn::json::jstr $tag] \
                        props [_strings $props] \
                        line [::lyn::json::jint [_line_of $source [dict get $node pos]]]]
                }

                set uses [list]
                foreach d $decls {
                    foreach {var key default hasDefault} $d {}
                    set access [expr {[dict exists $writes $var] ? "write" : "read"}]
                    _use contexts client $key $name read $default $hasDefault
                    if {$access eq "write"} { _use contexts client $key $name write }
                    lappend uses [list client $key $access $var]
                }
                foreach u $server { lappend uses [list server [lindex $u 0] [lindex $u 1] ""] }

                lappend components [dict create id $name file $file line [dict get $p line] \
                    kind [expr {[dict exists $routeOf $name] ? "page" : ([dict exists $isLayout $name] ? "layout" : "component")}] \
                    route [expr {[dict exists $routeOf $name] ? [dict get $routeOf $name] : ""}] \
                    layouts [_layouts $proj $layoutAt $rootLayout $notFound $routeOf $name [dict get $f file]] \
                    props [_props $p] renders $renders uses $uses]
            }
        }

        # The project's Tcl files (bootstrap.tcl and the rest) set request values too: the file is the writer
        foreach t [lsort [::lyn::project::_tcl_files $root [dict get $proj cacheDir]]] {
            if {[catch {::lyn::project::_read $t} text]} { continue }
            foreach u [_server_uses $text] { _use contexts server [lindex $u 0] [_display $root $t] [lindex $u 1] }
        }

        # [context "key" ...] starts with the value the server gave that key in this request: a component that
        # uses a key the server sets reads that value too
        set out [list]
        foreach c $components {
            set uses [dict get $c uses]
            foreach u $uses {
                foreach {kind key} $u break
                if {$kind ne "client" || ![dict exists $contexts server:$key]} { continue }
                set has 0
                foreach v $uses { if {[lindex $v 0] eq "server" && [lindex $v 1] eq $key} { set has 1 } }
                if {!$has} {
                    lappend uses [list server $key read ""]
                    _use contexts server $key [dict get $c id] read
                }
            }
            set ctx [list]
            foreach u $uses {
                foreach {kind key access var} $u {}
                set fields [list id [::lyn::json::jstr $kind:$key] key [::lyn::json::jstr $key] kind [::lyn::json::jstr $kind] access [::lyn::json::jstr $access]]
                if {$var ne ""} { lappend fields variable [::lyn::json::jstr "\$$var"] }
                lappend ctx [::lyn::json::obj {*}$fields]
            }
            lappend out [list [dict get $c file] [dict get $c line] [::lyn::json::obj \
                id [::lyn::json::jstr [dict get $c id]] \
                name [::lyn::json::jstr [dict get $c id]] \
                file [::lyn::json::jstr [dict get $c file]] \
                line [::lyn::json::jint [dict get $c line]] \
                kind [::lyn::json::jstr [dict get $c kind]] \
                route [expr {[dict get $c route] eq "" ? [::lyn::json::jnull] : [::lyn::json::jstr [dict get $c route]]}] \
                layouts [_strings [dict get $c layouts]] \
                props [::lyn::json::jarr [dict get $c props]] \
                renders [::lyn::json::jarr [dict get $c renders]] \
                contexts [::lyn::json::jarr $ctx]]]
        }
        set sorted [list]
        foreach c [lsort -command ::lyn::graph::_by_place $out] { lappend sorted [lindex $c 2] }

        set ctxOut [list]
        foreach id [lsort [dict keys $contexts]] {
            set c [dict get $contexts $id]
            lappend ctxOut [::lyn::json::obj id [::lyn::json::jstr $id] key [::lyn::json::jstr [dict get $c key]] kind [::lyn::json::jstr [dict get $c kind]] \
                default [expr {[dict get $c hasDefault] ? [::lyn::json::jstr [dict get $c default]] : [::lyn::json::jnull]}] \
                readers [_strings [dict get $c readers]] writers [_strings [dict get $c writers]]]
        }
        set probOut [list]
        foreach p $problems {
            lappend probOut [::lyn::json::obj file [::lyn::json::jstr [dict get $p file]] line [::lyn::json::jint [dict get $p line]] message [::lyn::json::jstr [dict get $p message]]]
        }
        return [::lyn::json::obj components [::lyn::json::jarr $sorted] contexts [::lyn::json::jarr $ctxOut] problems [::lyn::json::jarr $probOut]]
    }

    proc _display {root path} {
        if {[string match "$root/*" $path]} { return [string range $path [expr {[string length $root] + 1}] end] }
        return $path
    }

    proc _strings {list} {
        set out [list]
        foreach v $list { lappend out [::lyn::json::jstr $v] }
        return [::lyn::json::jarr $out]
    }

    proc _line_of {source pos} { return [expr {[regexp -all \n [string range $source 0 [expr {$pos - 1}]]] + 1}] }
    proc _by_pos {a b} { return [expr {[dict get $a pos] - [dict get $b pos]}] }
    proc _by_place {a b} {
        set c [string compare [lindex $a 0] [lindex $b 0]]
        if {$c != 0} { return $c }
        return [expr {[lindex $a 1] - [lindex $b 1]}]
    }

    # A tag's component: the one with that name in the app, also when the tag names its namespace
    proc _resolve {comps tag} {
        if {[dict exists $comps $tag]} { return $tag }
        set tail [namespace tail $tag]
        if {$tail ne $tag && [dict exists $comps $tail]} { return $tail }
        return ""
    }

    # The layouts around a page, the outermost first (as ::lyn::project::refresh and ::lyn::routing give them)
    proc _layouts {proj layoutAt rootLayout notFound routeOf name file} {
        if {![dict exists $routeOf $name] || $name eq $rootLayout} { return [list] }
        if {$name eq $notFound} { return [expr {$rootLayout ne "" ? [list $rootLayout] : [list]}] }
        return [::lyn::project::_layouts_for $proj $layoutAt [dict create sourceFile $file]]
    }

    # Adds a reader or writer of a context
    proc _use {ctxVar kind key who access {default ""} {hasDefault 0}} {
        upvar 1 $ctxVar contexts
        set id $kind:$key
        if {![dict exists $contexts $id]} {
            dict set contexts $id [dict create key $key kind $kind default "" hasDefault 0 readers [list] writers [list]]
        }
        if {$hasDefault && ![dict get $contexts $id hasDefault]} {
            dict set contexts $id default $default
            dict set contexts $id hasDefault 1
        }
        set list [expr {$access eq "write" ? "writers" : "readers"}]
        set who_list [dict get $contexts $id $list]
        if {$who ni $who_list} { dict set contexts $id $list [linsert $who_list end $who] }
    }

    # {key read|write} for each ::lyn::context::get/has/set_val with a written key
    proc _server_uses {code} {
        set out [list]
        foreach {_ method key} [regexp -all -inline {(?:::)?lyn::context::(get|has|set_val)\s+("[^"$\[\\]+"|\{[^\}]+\}|[A-Za-z0-9_.\-]+)} $code] {
            set key [string trim $key "\"\u007b\u007d"]
            set access [expr {$method eq "set_val" ? "write" : "read"}]
            if {[list $key $access] ni $out} { lappend out [list $key $access] }
        }
        return $out
    }

    # The props of a component: its parameters in order, with the type and default as written
    proc _props {p} {
        set out [list]
        set raw [dict get $p args]
        foreach item $raw param [dict get $p params] {
            set type ""
            regexp {^[^:]+:([a-zA-Z]+)$} [lindex $item 0] -> type
            set def [::lyn::json::jnull]
            if {[dict get $param optional]} { set def [::lyn::json::jstr [_written_default $raw [lindex $item 0] [lindex $item 1]]] }
            lappend out [::lyn::json::obj name [::lyn::json::jstr [dict get $param name]] type [::lyn::json::jstr $type] \
                required [::lyn::json::jbool [expr {![dict get $param optional]}]] default $def]
        }
        return $out
    }

    # The default of {name default} as it stands in the source: "$", {[]}, 0
    proc _written_default {raw head value} {
        set at [string first "\u007b" $raw]
        while {$at >= 0} {
            if {[regexp -start [expr {$at + 1}] -indices "\\A\\s*[string map {: \\:} [_re_quote $head]]\\s+" $raw m]} {
                set i [expr {[lindex $m 1] + 1}]
                set depth 0
                set quote 0
                set n [string length $raw]
                for {set j $i} {$j < $n} {incr j} {
                    set ch [string index $raw $j]
                    if {$ch eq "\\"} { incr j; continue }
                    if {$ch eq "\"" && $depth == 0} { set quote [expr {!$quote}]; continue }
                    if {$quote} { continue }
                    if {$ch eq "\u007b"} { incr depth } elseif {$ch eq "\u007d"} {
                        if {$depth == 0} { return [string trim [string range $raw $i [expr {$j - 1}]]] }
                        incr depth -1
                    }
                }
            }
            set at [string first "\u007b" $raw [expr {$at + 1}]]
        }
        return $value
    }

    proc _re_quote {s} { return [regsub -all {[][{}()*+?.\\^$|]} $s {\\&}] }

    # ------------------------------------------------------------------ the compiler's trees

    # The items of a component's body (::lyn::flow::items): markup it returns, fn bodies, Page::title_reactive,
    # branches of if, and its [context ...] declarations ({variable key default})
    proc _items {items declsVar} {
        upvar 1 $declsVar decls
        foreach it $items {
            switch -- [lindex $it 0] {
                ret { _node [lindex $it 2] }
                fn { _tree [lindex $it 4] }
                page { _tree [lindex $it 3] }
                if { foreach b [lindex $it 2] { _items [lindex $b 1] decls } }
                decl {
                    foreach {_ at var kind words raw} $it {}
                    if {$kind ne "context" || [llength $words] < 1} { continue }
                    if {![regexp {^"?([^"$\[]+)"?$} [_word [lindex $words 0]] -> key]} { continue }
                    set has [expr {[llength $words] > 1}]
                    lappend decls [list $var $key [expr {$has ? [_word [lindex $words 1]] : ""}] $has]
                }
            }
        }
    }

    proc _word {w} { return [string range $::lyn::graph::source [lindex $w 0] [lindex $w 1]] }
    variable source ""

    # Markup: element, fragment, text, {expression}
    proc _node {node} {
        variable tags
        switch -- [dict get $node kind] {
            element {
                if {[regexp {^[A-Z]} [namespace tail [dict get $node tag]]]} { lappend tags $node }
                foreach a [dict get $node attrs] { if {[dict get $a kind] eq "expr"} { _tree [dict get $a js] } }
                foreach ch [dict get $node children] { _node $ch }
            }
            fragment { foreach ch [dict get $node children] { _node $ch } }
            expr { _tree [dict get $node js] }
        }
    }

    # A JavaScript tree ({kind at ...}, ::lyn::js) or a list of them: markup inside it, and the variables it assigns
    proc _tree {x} {
        variable writes
        if {[catch {llength $x} n] || $n == 0} { return }
        set t [lindex $x 0]
        if {$n >= 2 && [regexp {^[a-z]+$} $t] && [string is integer -strict [lindex $x 1]]} {
            switch -- $t {
                str - num - regex - id - this - undef { return }
                jsx { _node [lindex $x 2]; return }
                assign - pre - post {
                    set root [::lyn::js::strip [lindex $x 3]]
                    while {[lindex $root 0] in {mem idx paren chain}} { set root [lindex $root 2] }
                    if {[lindex $root 0] eq "id"} { dict set writes [lindex $root 2] 1 }
                }
            }
            foreach y [lrange $x 2 end] { _tree $y }
            return
        }
        if {$n > 1 || [llength $t] > 1} { foreach y $x { if {$y ne $x} { _tree $y } } }
    }
}
