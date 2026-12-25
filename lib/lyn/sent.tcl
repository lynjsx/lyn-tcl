# lib/lyn/sent.tcl — What the browser gets of a component: the values that its page can show, and no others.
#
# {$may && $n < 5 ? $code : ""} needs $code in the browser only if $may holds: state changes there, $may doesn't. So after a
# component is shown, its markup is gone through once more for what no state can change (properties, what its Tcl lines worked
# out, permissions). A side of a condition that this rules out is left out, and a value that nothing else reads isn't sent.
#
# A scope is ssr.tcl's: {instance map frame frame ...}. I(dim,frame) has the names in a frame whose value isn't known here,
# since it depends on the browser: a parameter of a handler, a row of a list that is in the state.
# What is found out about an instance is kept in I(instance,...), which goes when the page is done.

namespace eval ::lyn::sent {
    namespace path ::lyn::compiler

    # Methods whose function is called with each element
    variable by_row {map flatMap filter forEach find findIndex findLast findLastIndex some every}
    # Methods that change what they are called on, and what is another value each time
    variable changing {push pop shift unshift splice reverse sort fill copyWithin random now}

    # {values properties} for the browser, and for one inside other markup the names of the properties that it uses
    proc of {spec inst} {
        upvar #0 ::lyn::ssr::I I
        set steady $I($inst,steady)
        set same [list sent [dict get $spec name] $steady]
        if {[info exists I($same)]} {
            set I($inst,refs) $I($same)
            set I($inst,asked) 0
        } else {
            set I($inst,refs) [dict create]
            set I($inst,asked) 0
            # (going through it isn't a loop in the markup)
            set kept [list $::lyn::ssr::steps $::lyn::ssr::depth]
            set rc [catch { _component $spec $inst [expr {$steady eq "*"}] } err opts]
            foreach {::lyn::ssr::steps ::lyn::ssr::depth} $kept {}
            if {$rc} { return -options $opts $err }
            # Without a condition that was asked it is the same for every instance
            if {!$I($inst,asked)} { set I($same) $I($inst,refs) }
        }
        set refs $I($inst,refs)
        set vals [dict create]
        dict for {key v} $I($inst,vals) {
            if {[string match #f* $key]} { continue }
            if {![dict exists $spec caps $key] || [string match #if* $key] || [dict exists $refs [list cap $key]]} { dict set vals $key $v }
        }
        set props [dict create]
        dict for {key v} $I($inst,props) { if {[dict exists $refs [list prop $key]]} { dict set props $key $v } }
        set used [dict create]
        dict for {r _} $refs { if {[lindex $r 0] eq "prop"} { dict set used [lindex $r 1] 1 } }
        return [list $vals $props $used]
    }

    proc _component {spec inst alone} {
        if {$alone && [dict get $spec renderMode] in {simple layout}} { _numbered_tree [dict get $spec tree] $inst } else { _tree [dict get $spec insideTree] $inst }
        set last [list $inst [dict get $spec finalMap]]
        foreach p [dict get $spec pages] { _need [lindex $p 1] $last }
        # A new one that the browser makes starts with these
        if {!$alone} { foreach i [dict get $spec init] { if {[lindex $i 1 0] eq "ok"} { _need [lindex $i 1 1] [list $inst [lindex $i 1 2]] } } }
    }

    # The names of the properties that the state of the component around can't change
    proc steady_props {node sc} {
        set out [list]
        foreach a [dict get $node attrs] {
            if {[dict get $a kind] ne "expr"} { lappend out [dict get $a name]; continue }
            # (what a row or a parameter holds isn't known to stay)
            set own 0
            foreach n [lindex [_reads [dict get $a js] $sc] 1] { if {[_frame_of $n $sc] ne ""} { set own 1 } }
            if {!$own && [_steady [dict get $a js] $sc] ne ""} { lappend out [dict get $a name] }
        }
        return $out
    }

    # ------------------------------------------------------------------ what no state can change

    # {whether it can't be told, the names, the resolved values} that a tree reads
    proc _reads {e sc} {
        upvar #0 ::lyn::ssr::I I
        variable reading
        set comp $I([lindex $sc 0],comp)
        set key [list reads [dict get $comp name] $e]
        if {[info exists I($key)]} { return $I($key) }
        set saved [expr {[info exists reading] ? $reading : ""}]
        set reading [list 0 [dict create] [dict create]]
        _see $e 0 {}
        set I($key) [list [lindex $reading 0] [dict keys [lindex $reading 1]] [dict keys [lindex $reading 2]]]
        set reading $saved
        return $I($key)
    }

    proc _see {e stays locals} {
        variable reading; variable changing
        switch -- [lindex $e 0] {
            id {
                set n [lindex $e 2]
                if {$n eq "Page::path" && !$stays} { lset reading 0 1 }
                if {$n ni $locals} { lset reading 1 [dict merge [lindex $reading 1] [dict create $n 1]] }
            }
            res { lset reading 2 [dict merge [lindex $reading 2] [dict create [lindex $e 2] 1]] }
            assign - pre - post - await - new - this - jsx { lset reading 0 1 }
            fn { if {[lindex $e 4]} { _with_parts $e ::lyn::sent::_see $stays $locals } else { lset reading 0 1 } }
            default {
                if {[lindex $e 0] eq "call"} {
                    set callee [::lyn::js::strip [lindex $e 2]]
                    if {[lindex $callee 0] eq "mem" && [lindex $callee 3] in $changing} { lset reading 0 1 }
                    if {[lindex $callee 0] eq "id"} { _see $callee $stays $locals }
                }
                _with_parts $e ::lyn::sent::_see $stays $locals
            }
        }
        return $e
    }

    proc _frame_of {name sc} {
        upvar #0 ::lyn::ssr::F F ::lyn::ssr::I I
        foreach f [lrange $sc 2 end] {
            if {[dict exists $F($f) $name] || ([info exists I(dim,$f)] && $name in $I(dim,$f))} { return $f }
        }
        return ""
    }

    # The frames that a tree reads when no state can change its value, or "" when it can: {} is written as {0}
    proc _steady {e sc} {
        upvar #0 ::lyn::ssr::I I
        foreach {no names refs} [_reads $e $sc] {}
        if {$no} { return "" }
        set frames [list 0]
        foreach r $refs { if {![_steady_ref $r [lindex $sc 0]]} { return "" } }
        foreach n $names {
            set f [_frame_of $n $sc]
            if {$f ne ""} {
                if {[info exists I(dim,$f)] && $n in $I(dim,$f)} { return "" }
                lappend frames $f
            } elseif {![_steady_name $n $sc]} { return "" }
        }
        return $frames
    }

    proc _steady_name {name sc} {
        upvar #0 ::lyn::ssr::I I
        set comp $I([lindex $sc 0],comp)
        set env [lindex [dict get $comp maps] [lindex $sc 1]]
        if {[dict exists $env $name]} { return [_steady_ref [dict get $env $name] [lindex $sc 0]] }
        if {![dict exists $comp fns $name]} { return 1 }
        set key [lindex $sc 0],st,[list fn $name]
        if {![info exists I($key)]} {
            # (one that calls itself: the rest of it decides)
            set I($key) 1
            set names [dict create]
            _free_block [dict get $comp fns $name body] [dict get $comp fns $name params] names
            foreach n [dict keys $names] {
                if {$n eq "Page::path" || ![_steady_name $n [list [lindex $sc 0] [dict get $comp fns $name map]]]} { set I($key) 0; break }
            }
        }
        return $I($key)
    }

    proc _steady_ref {r inst} {
        upvar #0 ::lyn::ssr::I I
        switch -- [lindex $r 0] {
            cap { return 1 }
            prop { return [expr {$I($inst,steady) eq "*" || [lindex $r 1] in $I($inst,steady)}] }
            derived {
                set key $inst,st,$r
                if {![info exists I($key)]} {
                    foreach {tree map} [lindex [dict get $I($inst,comp) derived] [lindex $r 1]] {}
                    set I($key) [expr {[_steady $tree [list $inst $map]] ne ""}]
                }
                return $I($key)
            }
        }
        return 0
    }

    proc _asked {frames inst} {
        upvar #0 ::lyn::ssr::I I
        set I($inst,asked) 1
        foreach f [lrange $frames 1 end] { set I(asked,$f) 1 }
    }

    # Whether a tree holds, as a list of what is possible: 1, 0 or both. how: as a condition of js or of tcl
    proc _may {e sc {how js}} {
        upvar #0 ::lyn::ssr::I I
        set e [::lyn::js::strip $e]
        set inst [lindex $sc 0]
        set frames [_steady $e $sc]
        if {$frames ne ""} {
            _asked $frames $inst
            set key [list $inst truth $how [lindex $sc 1] $e]
            if {[llength $frames] == 1 && [info exists I($key)]} { return $I($key) }
            set out [expr {[catch { set v [::lyn::ssr::ev $e $sc]; expr {$how eq "tcl" ? [::lyn::ssr::tcl_true $v] : [::lyn::ssr::truthy $v]} } holds] ? {1 0} : $holds}]
            if {[llength $frames] == 1} { set I($key) $out }
            return $out
        }
        switch -- [lindex $e 0] {
            jsx - fn - arr - obj { if {$how eq "js"} { return 1 } }
            un { if {[lindex $e 2] eq "!"} { return [_not [_may [lindex $e 3] $sc js]] } }
            log {
                if {[lindex $e 2] eq "??"} { return [lsort -unique -decreasing [concat [_may [lindex $e 3] $sc $how] [_may [lindex $e 4] $sc $how]]] }
                return [_both [lindex $e 2] [_may [lindex $e 3] $sc $how] [_may [lindex $e 4] $sc $how]]
            }
            cond { return [_either [_may [lindex $e 2] $sc js] [lindex $e 3] [lindex $e 4] $sc $how] }
            bin { return [_compared $e $sc] }
            tcl {
                set args [lindex $e 3]
                switch -- [lindex $e 2] {
                    cond { return [_either [_may [lindex $args 0] $sc tcl] [lindex $args 1] [lindex $args 2] $sc $how] }
                    && - || { return [_both [lindex $e 2] [_may [lindex $args 0] $sc tcl] [_may [lindex $args 1] $sc tcl]] }
                    not { return [_not [_may [lindex $args 0] $sc tcl]] }
                    jval - cat { if {[llength $args] == 1} { return [_may [lindex $args 0] $sc $how] } }
                }
            }
            id {
                set comp $I($inst,comp)
                set env [lindex [dict get $comp maps] [lindex $sc 1]]
                if {[_frame_of [lindex $e 2] $sc] eq "" && [dict exists $env [lindex $e 2]]} { return [_may_ref [dict get $env [lindex $e 2]] $inst $how] }
            }
            res { return [_may_ref [lindex $e 2] $inst $how] }
        }
        return {1 0}
    }

    proc _may_ref {r inst how} {
        upvar #0 ::lyn::ssr::I I
        if {[lindex $r 0] ne "derived"} { return {1 0} }
        set key [list $inst may $how $r]
        if {![info exists I($key)]} {
            foreach {tree map} [lindex [dict get $I($inst,comp) derived] [lindex $r 1]] {}
            set I($key) [_may $tree [list $inst $map] $how]
        }
        return $I($key)
    }

    proc _not {a} { return [string map {1 0 0 1} $a] }

    # Of a && b and a || b
    proc _both {op a b} {
        set stops [expr {$op eq "||"}]
        if {$a eq $stops || $b eq $stops} { return $stops }
        if {$a eq !$stops} { return $b }
        if {$b eq !$stops} { return $a }
        return {1 0}
    }

    proc _either {test yes no sc how} {
        set out [list]
        if {1 in $test} { lappend out {*}[_may $yes $sc $how] }
        if {0 in $test} { lappend out {*}[_may $no $sc $how] }
        return [lsort -unique -decreasing $out]
    }

    # $show === true, when $show can't hold
    proc _compared {e sc} {
        set op [lindex $e 2]
        if {$op ni {== === != !==}} { return {1 0} }
        foreach {x y} {3 4 4 3} {
            set with [::lyn::js::strip [lindex $e $y]]
            if {[lindex $with 0] ne "id" || [lindex $with 2] ni {true false} || [_frame_of [lindex $with 2] $sc] ne ""} { continue }
            set wanted [expr {[lindex $with 2] eq "true"}]
            if {$wanted ni [_may [lindex $e $x] $sc]} { return [expr {$op in {!= !==}}] }
        }
        return {1 0}
    }

    # ------------------------------------------------------------------ what is needed

    proc _need_ref {r inst} {
        upvar #0 ::lyn::ssr::I I
        if {[dict exists $I($inst,refs) $r]} { return }
        dict set I($inst,refs) $r 1
        if {[lindex $r 0] eq "derived"} {
            foreach {e map} [lindex [dict get $I($inst,comp) derived] [lindex $r 1]] {}
            _need $e [list $inst $map]
        }
    }

    proc _need_name {name sc} {
        upvar #0 ::lyn::ssr::I I
        if {[_frame_of $name $sc] ne ""} { return }
        set inst [lindex $sc 0]
        set env [lindex [dict get $I($inst,comp) maps] [lindex $sc 1]]
        if {[dict exists $env $name]} { _need_ref [dict get $env $name] $inst; return }
        if {[dict exists $I($inst,comp) fns $name] && ![info exists I($inst,whole,$name)]} {
            set I($inst,whole,$name) 1
            _call_fn [_fn_of [list id 0 $name] $sc] {} 0
        }
    }

    proc _need_names {e sc} { foreach n [dict keys [free_names $e]] { _need_name $n $sc } }

    # Notes what the parts of a tree that can count read
    proc _need {e sc {_ {}}} {
        switch -- [lindex $e 0] {
            id { _need_name [lindex $e 2] $sc }
            res { _need_ref [lindex $e 2] [lindex $sc 0] }
            cond { _need_sides [lrange $e 2 4] js $sc }
            log { _need_second [lindex $e 2] [lindex $e 3] [lindex $e 4] js $sc }
            jsx { _node [lindex $e 2] $sc }
            fn { _call_fn [_fn_of $e $sc] {} 0 }
            call { _need_call $e $sc }
            assign { _need [lindex $e 3] $sc; _need [lindex $e 4] $sc }
            pre - post { _need [lindex $e 3] $sc }
            tcl {
                switch -- [lindex $e 2] {
                    cond { _need_sides [lindex $e 3] tcl $sc }
                    && - || { _need_second [lindex $e 2] [lindex $e 3 0] [lindex $e 3 1] tcl $sc }
                    default { _with_parts $e ::lyn::sent::_need $sc {} }
                }
            }
            paren - chain - await - spread - expr - mem - un - idx - bin - new - arr - seq - tpl - obj {
                if {[lindex $e 0] eq "new"} { _need [lindex $e 2] $sc }
                _with_parts $e ::lyn::sent::_need $sc {}
            }
            default { _need_names $e $sc }
        }
        return $e
    }

    proc _need_sides {parts how sc} {
        _need [lindex $parts 0] $sc
        set may [_may [lindex $parts 0] $sc $how]
        if {1 in $may} { _need [lindex $parts 1] $sc }
        if {0 in $may} { _need [lindex $parts 2] $sc }
    }

    proc _need_second {op a b how sc} {
        _need $a $sc
        if {$op eq "??" || [expr {$op eq "&&"}] in [_may $a $sc $how]} { _need $b $sc }
    }

    # {parameters body isExpression scope} of a function written here or a function of the component; "" if it is neither
    proc _fn_of {e sc} {
        upvar #0 ::lyn::ssr::I I
        set e [::lyn::js::strip $e]
        if {[lindex $e 0] eq "fn"} { return [list [lindex $e 2] [lindex $e 3] [lindex $e 4] $sc [_own_names $e]] }
        set inst [lindex $sc 0]
        if {[lindex $e 0] ne "id" || [_frame_of [lindex $e 2] $sc] ne "" || ![dict exists $I($inst,comp) fns [lindex $e 2]]} { return "" }
        if {[dict exists [lindex [dict get $I($inst,comp) maps] [lindex $sc 1]] [lindex $e 2]]} { return "" }
        set f [dict get $I($inst,comp) fns [lindex $e 2]]
        set params [list]
        foreach p [dict get $f params] { lappend params [list [list id 0 $p] "" 0] }
        return [list $params [dict get $f body] 0 [list $inst [dict get $f map]] {}]
    }

    # Goes through a function that is called with these: {1 value} or 0 for each. Gives whether a condition asked for one of them
    proc _call_fn {f given {sure 1}} {
        upvar #0 ::lyn::ssr::F F ::lyn::ssr::I I
        foreach {params body isExpr fsc own} $f {}
        set I(depth) [expr {[info exists I(depth)] ? $I(depth) + 1 : 1}]
        set vars [dict create]
        set dim $own
        set k 0
        foreach p $params {
            foreach {pattern def rest} $p {}
            set v [lindex $given $k]
            incr k
            if {!$sure || $rest || [lindex $v 0] ne "1" || [lindex $v 1 1] eq "undefined" || [catch { ::lyn::ssr::bind $pattern [lindex $v 1] vars $fsc }]} { lappend dim {*}[::lyn::js::pattern_names $pattern] }
            if {$def ne ""} { _need $def $fsc }
            foreach n [dict keys [_pattern_reads $pattern]] { _need_name $n $fsc }
        }
        set fr [::lyn::ssr::new_frame $vars]
        set I(dim,$fr) $dim
        set sc [linsert $fsc 2 $fr]
        # (functions that call each other without end: all that they name)
        if {$I(depth) > 40} { if {$isExpr} { _need_names $body $sc } else { set names [dict create]; _free_block $body {} names; foreach n [dict keys $names] { if {![info exists I([lindex $sc 0],whole,$n)]} { _need_name $n $sc } } }
        } elseif {$isExpr} { _need $body $sc } else { _block $body $sc }
        incr I(depth) -1
        set asked [info exists I(asked,$fr)]
        unset -nocomplain F($fr) I(dim,$fr) I(asked,$fr)
        return $asked
    }

    proc _pattern_reads {pattern} {
        set out [dict create]
        if {[lindex $pattern 0] ne "id"} { _free_pattern $pattern {} out }
        return $out
    }

    proc _need_call {e sc} {
        variable by_row
        set callee [::lyn::js::strip [lindex $e 2]]
        set args [lindex $e 3]
        if {[lindex $callee 0] eq "mem"} {
            _need [lindex $callee 2] $sc
            set f [expr {[lindex $callee 3] in $by_row && [llength $args] > 0 ? [_fn_of [lindex $args 0] $sc] : ""}]
            if {$f ne ""} {
                foreach {known exact rows} [_rows [lindex $callee 2] $sc] {}
                if {!$known} { _call_fn $f {} 0 }
                set k 0
                foreach row $rows {
                    if {![_call_fn $f [list [list 1 $row] [expr {$exact ? [list 1 [::lyn::ssr::num $k]] : 0}]]]} { break }
                    incr k
                }
                set args [lrange $args 1 end]
            }
            foreach a $args { _need $a $sc }
            return
        }
        foreach a $args { _need $a $sc }
        set f [_fn_of $callee $sc]
        if {$f eq ""} { _need $callee $sc; return }
        set given [list]
        foreach a $args {
            set v 0
            if {[lindex $a 0] eq "spread"} { set given ""; break }
            set frames [_steady $a $sc]
            if {$frames ne "" && ![catch { ::lyn::ssr::ev $a $sc } x]} { _asked $frames [lindex $sc 0]; set v [list 1 $x] }
            lappend given $v
        }
        _call_fn $f $given
    }

    # {known exact rows}: every row that a list can have, whatever the state; exact: these and in this order. added: it is
    # given to concat, where what isn't a list is a row
    proc _rows {e sc {added 0}} {
        upvar #0 ::lyn::ssr::I I
        set e [::lyn::js::strip $e]
        set inst [lindex $sc 0]
        set frames [_steady $e $sc]
        if {$frames ne ""} {
            if {[catch { ::lyn::ssr::ev $e $sc } v]} { return {0 0 {}} }
            set type [::lyn::json::jtype $v]
            if {!$added && $type in {null undefined}} { set rows {} } elseif {($added && $type ne "array") || [catch { ::lyn::ssr::items $v $sc 0 } rows]} { return {0 0 {}} }
            _asked $frames $inst
            return [list 1 1 $rows]
        }
        set parts [list]
        set all [list]
        switch -- [lindex $e 0] {
            id - res {
                set r [lindex $e 2]
                if {[lindex $e 0] eq "id"} {
                    set env [lindex [dict get $I($inst,comp) maps] [lindex $sc 1]]
                    if {[_frame_of $r $sc] ne "" || ![dict exists $env $r]} { return {0 0 {}} }
                    set r [dict get $env $r]
                }
                if {[lindex $r 0] ne "derived"} { return {0 0 {}} }
                foreach {tree map} [lindex [dict get $I($inst,comp) derived] [lindex $r 1]] {}
                lappend parts $tree
                set sc [list $inst $map]
            }
            cond {
                set may [_may [lindex $e 2] $sc]
                if {1 in $may} { lappend parts [lindex $e 3] }
                if {0 in $may} { lappend parts [lindex $e 4] }
            }
            log { lappend parts [lindex $e 3] [lindex $e 4] }
            arr {
                foreach x [lindex $e 2] { if {[lindex $x 0] ne "spread"} { return {0 0 {}} }; lappend parts [lindex $x 2] }
            }
            call {
                set callee [::lyn::js::strip [lindex $e 2]]
                if {[lindex $callee 0] ne "mem" || [lindex $callee 3] ni {filter slice sort reverse toSorted toReversed concat}} { return {0 0 {}} }
                lappend parts [lindex $callee 2]
                if {[lindex $callee 3] eq "concat"} {
                    foreach x [lindex $e 3] {
                        foreach {known _ rows} [_rows $x $sc 1] {}
                        if {!$known} { return {0 0 {}} }
                        lappend all {*}$rows
                    }
                }
            }
            tcl {
                if {[lindex $e 2] eq "cond"} {
                    set may [_may [lindex $e 3 0] $sc tcl]
                    if {1 in $may} { lappend parts [lindex $e 3 1] }
                    if {0 in $may} { lappend parts [lindex $e 3 2] }
                } elseif {[lindex $e 2] eq "jval"} { lappend parts [lindex $e 3 0] } else { return {0 0 {}} }
            }
            default { return {0 0 {}} }
        }
        foreach p $parts {
            foreach {known _ rows} [_rows $p $sc $added] {}
            if {!$known} { return {0 0 {}} }
            lappend all {*}$rows
        }
        return [list 1 0 $all]
    }

    # The statements of a function; gives whether they surely return
    proc _block {stmts sc} {
        upvar #0 ::lyn::ssr::F F ::lyn::ssr::I I
        set names [_declared $stmts]
        set fr ""
        if {[llength $names] > 0} {
            set fr [::lyn::ssr::new_frame [dict create]]
            set I(dim,$fr) $names
            set sc [linsert $sc 2 $fr]
        }
        set done 0
        foreach st $stmts {
            switch -- [lindex $st 0] {
                expr { _need [lindex $st 2] $sc }
                throw { _need [lindex $st 2] $sc; set done 1 }
                return { if {[lindex $st 2] ne ""} { _need [lindex $st 2] $sc }; set done 1 }
                block { set done [_block [lindex $st 2] $sc] }
                var {
                    foreach d [lindex $st 3] {
                        foreach n [dict keys [_pattern_reads [lindex $d 0]]] { _need_name $n $sc }
                        if {[lindex $d 1] eq ""} { continue }
                        _need [lindex $d 1] $sc
                        # A const that no state changes is known from here on
                        if {[lindex $st 2] ne "const" || [set frames [_steady [lindex $d 1] $sc]] eq ""} { continue }
                        if {[catch { ::lyn::ssr::ev [lindex $d 1] $sc } v]} { continue }
                        _asked $frames [lindex $sc 0]
                        set vars $F($fr)
                        if {[catch { ::lyn::ssr::bind [lindex $d 0] $v vars $sc }]} { continue }
                        set F($fr) $vars
                        set own [::lyn::js::pattern_names [lindex $d 0]]
                        set left [list]
                        foreach n $I(dim,$fr) { if {$n ni $own} { lappend left $n } }
                        set I(dim,$fr) $left
                    }
                }
                if {
                    _need [lindex $st 2] $sc
                    set may [_may [lindex $st 2] $sc]
                    set yes [expr {1 in $may ? [_block [list [lindex $st 3]] $sc] : 1}]
                    set no [expr {0 in $may ? ([lindex $st 4] eq "" ? 0 : [_block [list [lindex $st 4]] $sc]) : 1}]
                    set done [expr {$yes && $no}]
                }
                empty {}
                default { _need_names $st $sc }
            }
            if {$done} { break }
        }
        if {$fr ne ""} {
            # (what was asked of a const here was asked of what it is made of)
            unset -nocomplain F($fr) I(dim,$fr) I(asked,$fr)
        }
        return $done
    }

    # ------------------------------------------------------------------ markup

    # Whether the permission of an element lets it show
    proc _shows {node sc} {
        foreach a [dict get $node attrs] {
            if {[dict get $a name] ne "permission"} { continue }
            if {[dict get $a kind] eq "expr"} {
                _need [dict get $a js] $sc
                if {[_steady [dict get $a js] $sc] eq ""} { return 1 }
                _asked [_steady [dict get $a js] $sc] [lindex $sc 0]
            }
            upvar #0 ::lyn::ssr::I I
            set I([lindex $sc 0],asked) 1
            if {![catch { ::lyn::ssr::permitted $a $sc } ok] && !$ok} { return 0 }
        }
        return 1
    }

    proc _node {node sc} {
        upvar #0 ::lyn::ssr::I I
        if {[dict exists $node js]} { _need [dict get $node js] $sc }
        if {[dict exists $node attrs]} {
            if {![_shows $node $sc]} { return }
            set used [expr {[regexp {^[A-Z]} [dict get $node tag]] ? [_used $node $sc] : "*"}]
            foreach a [dict get $node attrs] {
                if {![dict exists $a js] || [dict get $a name] eq "permission"} { continue }
                if {$used ne "*" && [dict get $a name] ne "key" && ![dict exists $used [dict get $a name]]} { continue }
                _need [dict get $a js] $sc
            }
        }
        if {[dict exists $node children]} { foreach ch [dict get $node children] { _node $ch $sc } }
    }

    # The properties that a component in the markup uses, as the keys of a dict; "*" for all of them. It is known of those on
    # this page. One that isn't shown yet, or that gets something of a row, is gone through with the properties it would have
    proc _used {node sc} {
        upvar #0 ::lyn::ssr::I I
        set noted [list needs [lindex $sc 0] [dict get $node pos]]
        set other [expr {[info exists I($noted)] ? $I($noted) : "*"}]
        if {$other ne "*"} {
            set own 0
            foreach a [dict get $node attrs] {
                if {[dict exists $a js] && ![_is_handler [dict get $a name]]} { foreach n [lindex [_reads [dict get $a js] $sc] 1] { if {[_frame_of $n $sc] ne ""} { set own 1 } } }
            }
            if {!$own} { return $other }
        }
        set entry [::lyn::component::get [dict get $node tag]]
        # (what its Tcl lines work out isn't known without running them, and the browser makes no new one of these)
        if {![dict exists $entry spec] || [dict size [dict get $entry spec caps]] > 0 || ([info exists I(within)] && $I(within) > 20)} { return $other }
        set spec [dict get $entry spec]
        set props [dict create]
        set frames [list 0]
        set given [list]
        foreach a [dict get $node attrs] {
            set name [dict get $a name]
            lappend given $name
            if {[_is_handler $name]} { continue }
            if {[dict exists $a js]} {
                set f [_steady [dict get $a js] $sc]
                if {$f eq "" || [catch { ::lyn::ssr::ev [dict get $a js] $sc } v]} { continue }
                lappend frames {*}[lrange $f 1 end]
            } else {
                set v [::lyn::ssr::attr_value $a $sc]
                if {[::lyn::json::jtype $v] eq "string"} { set v [_to_jval [::lyn::json::jval $v]] }
            }
            dict set props $name $v
        }
        foreach p [dict get $spec params] { if {[dict get $p name] ni $given && [dict get $p name] ne "children" && [dict get $p optional]} { dict set props [dict get $p name] [default_of $p] } }
        set inst [incr ::lyn::ssr::inst_seq]
        array set I [list $inst,comp $spec $inst,vals [dict create] $inst,props $props $inst,live [dict create] $inst,steady [dict keys $props]]
        set I(within) [expr {[info exists I(within)] ? $I(within) + 1 : 1}]
        set used [lindex [of $spec $inst] 2]
        incr I(within) -1
        if {$I($inst,asked)} { _asked $frames [lindex $sc 0] }
        # (by name: a pattern would go through all that is known of the page, for each row)
        foreach k {comp vals props live steady refs asked} { unset -nocomplain I($inst,$k) }
        return $used
    }

    # Of markup that stays, the browser works out only what has a number
    proc _numbered {node sc} {
        if {[dict exists $node block]} { _node $node $sc; return }
        if {[dict exists $node slot]} { _need [dict get $node js] $sc }
        if {[dict exists $node attrs]} {
            if {![_shows $node $sc]} { return }
            if {[dict exists $node el]} { foreach a [dict get $node attrs] { if {[dict exists $a js] && [dict get $a name] ni {key permission}} { _need [dict get $a js] $sc } } }
        }
        if {[dict exists $node children]} { foreach ch [dict get $node children] { _numbered $ch $sc } }
    }

    proc _numbered_tree {tree inst} {
        foreach it $tree {
            switch -- [lindex $it 0] {
                mark { _numbered [lindex $it 1] [list $inst [lindex $it 2]] }
                if { _numbered_tree [lindex $it 3] $inst; _numbered_tree [lindex $it 4] $inst }
                srv { foreach b [lindex $it 2] { _numbered_tree $b $inst } }
            }
        }
    }

    # What a component returns; gives whether it surely does
    proc _tree {tree inst} {
        upvar #0 ::lyn::ssr::I I
        foreach it $tree {
            set sc [list $inst [lindex $it 2]]
            switch -- [lindex $it 0] {
                mark { _node [lindex $it 1] $sc; return 1 }
                value { _need [lindex $it 1] $sc; return 1 }
                none { return 1 }
                if {
                    _need [lindex $it 1] $sc
                    set may [_may [lindex $it 1] $sc tcl]
                    set yes [expr {1 in $may ? [_tree [lindex $it 3] $inst] : 1}]
                    set no [expr {0 in $may ? [_tree [lindex $it 4] $inst] : 1}]
                    if {$yes && $no} { return 1 }
                }
                srv {
                    if {![dict exists $I($inst,vals) [lindex $it 1]]} { continue }
                    set I($inst,asked) 1
                    if {[_tree [lindex $it 2 [lindex [dict get $I($inst,vals) [lindex $it 1]] 2]] $inst]} { return 1 }
                }
            }
        }
        return 0
    }
}

namespace eval ::lyn::compiler {
    # The same tree with each direct part put through a command: cmd part map locals
    proc _with_parts {e cmd map locals} {
        set each {{cmd map locals list} { set out [list]; foreach x $list { lappend out [{*}$cmd $x $map $locals] }; return $out } ::lyn::compiler}
        switch -- [lindex $e 0] {
            paren - chain - await - spread - expr - mem { lset e 2 [{*}$cmd [lindex $e 2] $map $locals] }
            un { lset e 3 [{*}$cmd [lindex $e 3] $map $locals] }
            idx - bin - log - cond {
                foreach k [dict get {idx {2 3} bin {3 4} log {3 4} cond {2 3 4}} [lindex $e 0]] { lset e $k [{*}$cmd [lindex $e $k] $map $locals] }
            }
            call - new {
                set callee [::lyn::js::strip [lindex $e 2]]
                if {[lindex $callee 0] eq "mem"} {
                    lset callee 2 [{*}$cmd [lindex $callee 2] $map $locals]
                    lset e 2 $callee
                } elseif {[lindex $callee 0] ne "id"} {
                    lset e 2 [{*}$cmd [lindex $e 2] $map $locals]
                }
                lset e 3 [apply $each $cmd $map $locals [lindex $e 3]]
            }
            arr - seq { lset e 2 [apply $each $cmd $map $locals [lindex $e 2]] }
            tpl - tcl { lset e 3 [apply $each $cmd $map $locals [lindex $e 3]] }
            obj {
                set pairs [list]
                foreach p [lindex $e 2] {
                    set from [expr {[lindex $p 0] eq "kv" ? 2 : 1}]
                    lappend pairs [concat [lrange $p 0 [expr {$from - 1}]] [apply $each $cmd $map $locals [lrange $p $from end]]]
                }
                lset e 2 $pairs
            }
            fn {
                if {[lindex $e 4]} {
                    set inner [concat $locals [_own_names $e]]
                    foreach p [lindex $e 2] { lappend inner {*}[::lyn::js::pattern_names [lindex $p 0]] }
                    lset e 3 [{*}$cmd [lindex $e 3] $map $inner]
                }
            }
            jsx { lset e 2 [_with_node_parts [lindex $e 2] $cmd $map $locals] }
        }
        return $e
    }

    proc _with_node_parts {node cmd map locals} {
        if {[dict exists $node js]} { dict set node js [{*}$cmd [dict get $node js] $map $locals] }
        if {[dict exists $node attrs]} {
            set attrs [list]
            foreach a [dict get $node attrs] {
                if {[dict exists $a js] && ![_is_handler [dict get $a name]]} { dict set a js [{*}$cmd [dict get $a js] $map $locals] }
                lappend attrs $a
            }
            dict set node attrs $attrs
        }
        if {[dict exists $node children]} {
            set list [list]
            foreach ch [dict get $node children] { lappend list [_with_node_parts $ch $cmd $map $locals] }
            dict set node children $list
        }
        return $node
    }
}
