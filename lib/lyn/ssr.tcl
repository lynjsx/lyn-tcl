# lib/lyn/ssr.tcl — Works out markup on the server, from the same trees that the browser's code is made of, so
# that both show the same. What it can't work out is an error with its place in the file, never silence.
#
# Values are typed values (json.tcl) and three types of its own: undefined, html ({text shape}) and
# function ({params body isExpression scope}).
# A scope is the list {instance map frame frame ...}: the component being shown, what its names stand for at
# this place of its code (see compiler.tcl), and the variables of the functions around, innermost first.

namespace eval ::lyn::ssr {
    variable F            ;# F(frame): dict of a function's variables
    array set F {}
    variable frame_seq 0
    variable I            ;# I(instance,comp|vals|props)
    array set I {}
    variable inst_seq 0
    variable reactive 0   ;# inside markup that the browser renders again: components belong to it
    variable select_values [list]
    variable depth 0
    variable max_steps 2000000
    variable steps 0

    proc reset {} {
        variable F; variable I; variable reactive; variable select_values; variable depth; variable steps
        array unset F
        array unset I
        set reactive 0
        set select_values [list]
        set depth 0
        set steps 0
    }

    proc undef {} { return [list $::lyn::json::tag undefined {}] }
    proc html_value {text shape} { return [list $::lyn::json::tag html [list $text $shape]] }

    proc fail {inst at msg} {
        variable I
        set where ""
        if {[info exists I($inst,comp)]} { set where [::lyn::compiler::place $I($inst,comp) $at] }
        return -code error -errorcode [list LYN_RENDER_ERROR $where] "[expr {$where ne {} ? "$where: " : {}}]$msg"
    }

    # JavaScript counts a character beyond \uffff as two halves, and so does Tcl 8.6. Tcl 9 counts one, and Tcl 8.5 the four bytes
    # that it keeps (see ::lyn::util::utf8). What markup counts, cuts, compares or searches has the halves there, and what comes of
    # it has whole characters again
    variable counted_otherwise [switch -- [info tclversion] {
        8.5 { format %s "\[\xf0-\xf4\]\[\x80-\xbf\uff80-\uffbf\]{3}" }
        8.6 { format %s "" }
        default { format {[%c-%c]} 0x10000 0x10ffff }
    }]
    proc has_others {text} { variable counted_otherwise; return [expr {$counted_otherwise ne "" && [regexp $counted_otherwise $text]}] }
    proc halves {v} {
        variable counted_otherwise
        if {![has_others $v]} { return $v }
        set map [list]
        foreach c [lsort -unique [regexp -all -inline $counted_otherwise $v]] {
            ::binary scan [::lyn::util::utf8 $c] cu4 bytes
            foreach {b1 b2 b3 b4} $bytes {}
            set cp [expr {((($b1 & 7) << 18) | (($b2 & 63) << 12) | (($b3 & 63) << 6) | ($b4 & 63)) - 0x10000}]
            lappend map $c [format %c%c [expr {0xd800 + ($cp >> 10)}] [expr {0xdc00 + ($cp & 0x3ff)}]]
        }
        return [string map $map $v]
    }
    proc whole {v} {
        set map [list]
        foreach pair [lsort -unique [regexp -all -inline {[\ud800-\udbff][\udc00-\udfff]} $v]] { lappend map $pair [::lyn::util::text [::lyn::util::utf8 $pair]] }
        return [string map $map $v]
    }

    # ------------------------------------------------------------------ conversions, as JavaScript does them

    proc truthy {v} {
        set p [lindex $v 2]
        switch -- [lindex $v 1] {
            bool { return $p }
            int { return [expr {$p != 0}] }
            double { return [expr {$p ne "NaN" && $p != 0}] }
            string { return [expr {$p ne ""}] }
            null - undefined { return 0 }
        }
        return 1
    }

    proc number {v} {
        set p [lindex $v 2]
        switch -- [lindex $v 1] {
            int - double { return $p }
            bool { return $p }
            null { return 0 }
            string { return [parse_number [string trim $p]] }
            array {
                if {[llength $p] == 0} { return 0 }
                if {[llength $p] == 1} { return [number [string_value [lindex $p 0]]] }
            }
        }
        return NaN
    }

    proc parse_number {s} {
        if {$s eq ""} { return 0 }
        if {[regexp {^[+-]?[0-9]+$} $s]} {
            set digits [string trimleft $s "+-"]
            set digits [string trimleft $digits 0]
            if {$digits eq ""} { return 0 }
            if {[string length $digits] <= 15} { return [expr {[string index $s 0] eq "-" ? -$digits : $digits}] }
            return [expr {double("[expr {[string index $s 0] eq {-} ? {-} : {}}]$digits.0")}]
        }
        if {[regexp {^[+-]?(?:[0-9]+\.?[0-9]*|\.[0-9]+)(?:[eE][+-]?[0-9]+)?$} $s]} { return [expr {double($s)}] }
        if {[regexp {^0[xX][0-9a-fA-F]+$} $s]} { return [expr {wide($s)}] }
        if {$s eq "Infinity" || $s eq "+Infinity"} { return Inf }
        if {$s eq "-Infinity"} { return -Inf }
        return NaN
    }

    # A typed number: whole ones are ints, as JavaScript writes them
    proc num {x} {
        if {[string is wideinteger -strict $x] && abs($x) < 9223372036854775808} {
            return [list $::lyn::json::tag int $x]
        }
        if {$x eq "NaN"} { return [list $::lyn::json::tag double NaN] }
        if {$x eq "Inf" || $x eq "-Inf"} { return [list $::lyn::json::tag double $x] }
        if {abs($x) < 1e15 && $x == floor($x)} { return [list $::lyn::json::tag int [expr {wide($x)}]] }
        return [list $::lyn::json::tag double [expr {double($x)}]]
    }

    proc number_text {x} {
        if {[string is wideinteger -strict $x] && abs($x) < 9223372036854775808} { return $x }
        if {$x eq "NaN"} { return NaN }
        if {$x eq "Inf"} { return Infinity }
        if {$x eq "-Inf"} { return -Infinity }
        set s [expr {double($x)}]
        if {abs($x) < 1e21 && $x == floor($x)} {
            # The digits that tell it from its neighbours, and zeros after them
            if {![regexp {^(-?)([0-9.]+)e\+([0-9]+)$} $s -> neg m e]} { return [format %.0f $x] }
            set digits [string map {. ""} $m]
            return "$neg$digits[string repeat 0 [expr {$e + 1 - [string length $digits]}]]"
        }
        if {[regexp {^(-?)([0-9.]+)e([+-])0*([0-9]+)$} $s -> neg m sign e]} {
            if {$sign eq "-" && $e <= 6} {
                set digits [string map {. ""} $m]
                return "${neg}0.[string repeat 0 [expr {$e - 1}]]$digits"
            }
            regsub {\.0$} $m "" m
            return "$neg${m}e$sign$e"
        }
        return $s
    }

    # String(v)
    proc str {v} {
        set p [lindex $v 2]
        switch -- [lindex $v 1] {
            string { return $p }
            int { return $p }
            double { return [number_text $p] }
            bool { return [expr {$p ? "true" : "false"}] }
            null { return null }
            undefined { return undefined }
            array {
                set out [list]
                foreach it $p { lappend out [if {[lindex $it 1] in {null undefined}} {} else {str $it}] }
                return [join $out ,]
            }
            object { return "\[object Object\]" }
            html { return [lindex $p 0] }
        }
        return ""
    }

    # The keys and values of an object in the order that JavaScript lists them: whole numbers first, by size, then the others as
    # they were added. A dict of Tcl keeps the order it was written in, and markup would show another one than the browser
    proc js_order {pairs} {
        set numbers [list]
        set others [list]
        foreach {k v} $pairs {
            if {[string is digit -strict $k] && [string length $k] < 11 && ($k eq "0" || [string index $k 0] ne "0") && $k < 4294967295} {
                lappend numbers [list $k $v]
            } else { lappend others $k $v }
        }
        if {![llength $numbers]} { return $pairs }
        return [concat {*}[lsort -integer -index 0 $numbers] $others]
    }

    # The same for a value and all that is in it
    proc js_ordered {v} {
        set out [list]
        switch -- [lindex $v 1] {
            object { foreach {k x} [js_order [lindex $v 2]] { lappend out $k [js_ordered $x] } }
            array { foreach x [lindex $v 2] { lappend out [js_ordered $x] } }
            default { return $v }
        }
        return [list [lindex $v 0] [lindex $v 1] $out]
    }

    proc string_value {v} { return [::lyn::json::jstr [str $v]] }

    # What the browser shows for a value in markup and attributes (php.strval in lyn.js)
    proc shown {v} {
        set p [lindex $v 2]
        switch -- [lindex $v 1] {
            string - int { return $p }
            double {
                if {$p eq "NaN"} { return NAN }
                if {$p eq "Inf"} { return INF }
                if {$p eq "-Inf"} { return -INF }
                if {$p == floor($p) && abs($p) < 9.2e18} { return [format %.0f $p] }
                set s [format %.14G $p]
                if {[regexp {^([^E]+)E([+-])0*([0-9]+)$} $s -> m sign e]} {
                    if {[string first . $m] < 0} { append m .0 }
                    return "${m}E$sign$e"
                }
                return $s
            }
            bool { return [expr {$p ? 1 : ""}] }
            null - undefined { return "" }
            array - object { return Array }
        }
        return ""
    }

    # true for '' and '0' too little, as php.bool in lyn.js: for class lists and boolean attributes
    proc on {v} {
        set p [lindex $v 2]
        switch -- [lindex $v 1] {
            string { return [expr {$p ne "" && $p ne "0"}] }
            array { return [expr {[llength $p] > 0}] }
            object { return [expr {[llength $p] > 0}] }
        }
        return [truthy $v]
    }

    # ------------------------------------------------------------------ expressions

    proc lookup {name sc at} {
        variable F; variable I
        foreach f [lrange $sc 2 end] {
            if {[dict exists $F($f) $name]} { return [dict get $F($f) $name] }
        }
        set inst [lindex $sc 0]
        set comp $I($inst,comp)
        set map [lindex [dict get $comp maps] [lindex $sc 1]]
        if {[dict exists $map $name]} {
            return [resolved [dict get $map $name] $inst]
        }
        if {[dict exists $comp fns $name]} {
            set fn [dict get $comp fns $name]
            set params [list]
            foreach p [dict get $fn params] { lappend params [list [list id 0 $p] "" 0] }
            return [list $::lyn::json::tag function [list $params [dict get $fn body] 0 [list $inst [dict get $fn map]]]]
        }
        switch -- $name {
            undefined { return [undef] }
            null { return [::lyn::json::jnull] }
            true { return [::lyn::json::jbool 1] }
            false { return [::lyn::json::jbool 0] }
            NaN { return [num NaN] }
            Infinity { return [num Inf] }
            Number - String - Boolean - parseInt - parseFloat - isNaN - encodeURIComponent - decodeURIComponent - fmt - fmtMoney - fmtPhp - initials - can {
                return [list $::lyn::json::tag builtin $name]
            }
        }
        fail $inst $at "'$name' only exists in the browser: use it in a handler, not in markup"
    }

    # The value of what a name stands for: {state key} {cap key} {prop name} {derived k}
    proc resolved {r inst} {
        variable I
        set key [lindex $r 1]
        switch -- [lindex $r 0] {
            state - cap {
                if {[dict exists $I($inst,vals) $key]} { return [dict get $I($inst,vals) $key] }
            }
            prop {
                if {[dict exists $I($inst,props) $key]} { return [dict get $I($inst,props) $key] }
            }
            derived { return [derived $inst $key] }
        }
        return [undef]
    }

    # Value number k of those that the component derives from its state
    proc derived {inst k} {
        variable I
        if {[info exists I($inst,d$k)]} { return $I($inst,d$k) }
        foreach {tree map} [lindex [dict get $I($inst,comp) derived] $k] {}
        set v [ev $tree [list $inst $map]]
        set I($inst,d$k) $v
        return $v
    }

    proc ev {e sc} {
        switch -- [lindex $e 0] {
            id { return [lookup [lindex $e 2] $sc [lindex $e 1]] }
            str { return [list $::lyn::json::tag string [lindex $e 2]] }
            num { return [num [parse_number [lindex $e 2]]] }
            paren { return [ev [lindex $e 2] $sc] }
            mem {
                set o [ev [lindex $e 2] $sc]
                if {[lindex $o 1] in {null undefined short}} {
                    if {[lindex $e 4] || [lindex $o 1] eq "short"} { return [list $::lyn::json::tag short {}] }
                    fail [lindex $sc 0] [lindex $e 1] "Can't read '[lindex $e 3]' of [lindex $o 1]"
                }
                if {[lindex $o 1] eq "string" && [lindex $o 2] ne "" && [lindex $e 3] ne "length"} {
                    fail [lindex $sc 0] [lindex $e 1] "Can't read '[lindex $e 3]' of text. A Tcl dict becomes an object with \[::lyn::json::from_dict \$d\]"
                }
                return [member $o [lindex $e 3]]
            }
            idx {
                set o [ev [lindex $e 2] $sc]
                if {[lindex $o 1] in {null undefined short}} {
                    if {[lindex $e 4] || [lindex $o 1] eq "short"} { return [list $::lyn::json::tag short {}] }
                    fail [lindex $sc 0] [lindex $e 1] "Can't read an element of [lindex $o 1]"
                }
                return [member $o [str [ev [lindex $e 3] $sc]]]
            }
            chain {
                set v [ev [lindex $e 2] $sc]
                if {[lindex $v 1] eq "short"} { return [undef] }
                return $v
            }
            bin { return [binary [lindex $e 2] [ev [lindex $e 3] $sc] [ev [lindex $e 4] $sc] $sc [lindex $e 1]] }
            log {
                set a [ev [lindex $e 3] $sc]
                switch -- [lindex $e 2] {
                    && { if {![truthy $a]} { return $a } }
                    || { if {[truthy $a]} { return $a } }
                    default { if {[lindex $a 1] ni {null undefined}} { return $a } }
                }
                return [ev [lindex $e 4] $sc]
            }
            cond {
                if {[truthy [ev [lindex $e 2] $sc]]} { return [ev [lindex $e 3] $sc] }
                return [ev [lindex $e 4] $sc]
            }
            call { return [call $e $sc] }
            jsx { return [node_value [lindex $e 2] $sc] }
            tpl {
                set out [lindex $e 2 0]
                foreach x [lindex $e 3] s [lrange [lindex $e 2] 1 end] { append out [str [ev $x $sc]] $s }
                return [list $::lyn::json::tag string $out]
            }
            un {
                set op [lindex $e 2]
                if {$op eq "typeof" && [lindex $e 3 0] eq "id" && [catch {ev [lindex $e 3] $sc}]} { return [::lyn::json::jstr undefined] }
                set v [ev [lindex $e 3] $sc]
                switch -- $op {
                    ! { return [::lyn::json::jbool [expr {![truthy $v]}]] }
                    - { set x [number $v]; return [num [expr {$x eq "NaN" ? "NaN" : -$x}]] }
                    + { return [num [number $v]] }
                    ~ { return [num [expr {~[int32 $v]}]] }
                    void { return [undef] }
                    typeof {
                        return [::lyn::json::jstr [switch -- [lindex $v 1] {
                            int - double { format number }
                            string { format string }
                            bool { format boolean }
                            undefined { format undefined }
                            function - builtin { format function }
                            default { format object }
                        }]]
                    }
                }
                fail [lindex $sc 0] [lindex $e 1] "'$op' can't be used in markup"
            }
            arr {
                set out [list]
                foreach it [lindex $e 2] {
                    if {[lindex $it 0] eq "spread"} {
                        lappend out {*}[items [ev [lindex $it 2] $sc] $sc [lindex $it 1]]
                    } else {
                        lappend out [ev $it $sc]
                    }
                }
                return [list $::lyn::json::tag array $out]
            }
            obj {
                set d [dict create]
                foreach p [lindex $e 2] {
                    switch -- [lindex $p 0] {
                        kv { dict set d [lindex $p 1] [ev [lindex $p 2] $sc] }
                        computed { dict set d [str [ev [lindex $p 1] $sc]] [ev [lindex $p 2] $sc] }
                        spread {
                            set v [ev [lindex $p 1] $sc]
                            if {[lindex $v 1] eq "object"} { foreach {k x} [lindex $v 2] { dict set d $k $x } }
                        }
                    }
                }
                return [list $::lyn::json::tag object [js_order $d]]
            }
            fn {
                # (one with a name of its own can call itself)
                set name [lindex $e 7]
                if {$name ne ""} { set sc [linsert $sc 2 [new_frame [dict create]]] }
                set f [list $::lyn::json::tag function [list [lindex $e 2] [lindex $e 3] [lindex $e 4] $sc]]
                if {$name ne ""} { dict set ::lyn::ssr::F([lindex $sc 2]) $name $f }
                return $f
            }
            tcl { return [tcl_op [lindex $e 2] [lindex $e 3] $sc [lindex $e 1]] }
            assign { return [assign $e $sc] }
            pre - post {
                set old [number [ev [lindex $e 3] $sc]]
                set new [num [expr {[lindex $e 2] eq "++" ? $old + 1 : $old - 1}]]
                store [lindex $e 3] $new $sc
                return [expr {[lindex $e 0] eq "pre" ? $new : [num $old]}]
            }
            seq {
                set v [undef]
                foreach x [lindex $e 2] { set v [ev $x $sc] }
                return $v
            }
            undef { return [undef] }
            res { return [resolved [lindex $e 2] [lindex $sc 0]] }
            regex { return [list $::lyn::json::tag regex [list [lindex $e 2] [lindex $e 3]]] }
            new { fail [lindex $sc 0] [lindex $e 1] "'new' only works in the browser: use it in a handler, not in markup" }
            await { fail [lindex $sc 0] [lindex $e 1] "'await' can't be used in markup" }
        }
        fail [lindex $sc 0] [lindex $e 1] "The server can't work out '[lindex $e 0]'"
    }

    proc member {o name} {
        set p [lindex $o 2]
        switch -- [lindex $o 1] {
            object {
                if {[dict exists $p $name]} { return [dict get $p $name] }
            }
            array {
                if {$name eq "length"} { return [num [llength $p]] }
                if {[regexp {^(0|[1-9][0-9]*)$} $name] && $name < [llength $p]} { return [lindex $p $name] }
            }
            string {
                set p [halves $p]
                if {$name eq "length"} { return [num [string length $p]] }
                if {[regexp {^(0|[1-9][0-9]*)$} $name] && $name < [string length $p]} { return [::lyn::json::jstr [string index $p $name]] }
            }
        }
        return [undef]
    }

    proc int32 {v} {
        set x [number $v]
        if {$x eq "NaN" || $x eq "Inf" || $x eq "-Inf"} { return 0 }
        set x [expr {int($x) & 0xffffffff}]
        return [expr {$x >= 0x80000000 ? $x - 0x100000000 : $x}]
    }

    proc same {a b} {
        set ta [lindex $a 1]
        set tb [lindex $b 1]
        if {$ta in {int double} && $tb in {int double}} {
            return [expr {[lindex $a 2] eq "NaN" || [lindex $b 2] eq "NaN" ? 0 : [lindex $a 2] == [lindex $b 2]}]
        }
        if {$ta ne $tb} { return 0 }
        set x [lindex $a 2]
        set y [lindex $b 2]
        # (Tcl 8.5 can hold the same text in two ways)
        return [expr {$x eq $y || ($ta eq "string" && [has_others "$x$y"] && [halves $x] eq [halves $y])}]
    }

    proc loose {a b} {
        set ta [lindex $a 1]
        set tb [lindex $b 1]
        if {$ta in {null undefined} || $tb in {null undefined}} {
            return [expr {$ta in {null undefined} && $tb in {null undefined}}]
        }
        if {$ta eq $tb || ($ta in {int double} && $tb in {int double})} { return [same $a $b] }
        if {$ta in {array object} || $tb in {array object}} { return [expr {[str $a] eq [str $b]}] }
        set x [number $a]
        set y [number $b]
        return [expr {$x eq "NaN" || $y eq "NaN" ? 0 : $x == $y}]
    }

    proc binary {op a b sc at} {
        switch -- $op {
            === { return [::lyn::json::jbool [same $a $b]] }
            !== { return [::lyn::json::jbool [expr {![same $a $b]}]] }
            == { return [::lyn::json::jbool [loose $a $b]] }
            != { return [::lyn::json::jbool [expr {![loose $a $b]}]] }
            + {
                if {[lindex $a 1] in {string array object} || [lindex $b 1] in {string array object}} {
                    return [list $::lyn::json::tag string "[str $a][str $b]"]
                }
                return [arith + $a $b]
            }
            - - * - / - % - ** { return [arith $op $a $b] }
            < - > - <= - >= {
                if {[lindex $a 1] eq "string" && [lindex $b 1] eq "string"} {
                    set c [string compare [halves [lindex $a 2]] [halves [lindex $b 2]]]
                    return [::lyn::json::jbool [switch -- $op { < { expr {$c < 0} } > { expr {$c > 0} } <= { expr {$c <= 0} } >= { expr {$c >= 0} } }]]
                }
                set x [number $a]
                set y [number $b]
                if {$x eq "NaN" || $y eq "NaN"} { return [::lyn::json::jbool 0] }
                return [::lyn::json::jbool [switch -- $op { < { expr {$x < $y} } > { expr {$x > $y} } <= { expr {$x <= $y} } >= { expr {$x >= $y} } }]]
            }
            & { return [num [expr {[int32 $a] & [int32 $b]}]] }
            | { return [num [expr {[int32 $a] | [int32 $b]}]] }
            ^ { return [num [expr {[int32 $a] ^ [int32 $b]}]] }
            << { return [num [int32 [num [expr {[int32 $a] << ([int32 $b] & 31)}]]]] }
            >> { return [num [expr {[int32 $a] >> ([int32 $b] & 31)}]] }
            >>> { return [num [expr {([int32 $a] & 0xffffffff) >> ([int32 $b] & 31)}]] }
            in {
                if {[lindex $b 1] eq "object"} { return [::lyn::json::jbool [dict exists [lindex $b 2] [str $a]]] }
                if {[lindex $b 1] eq "array"} { return [::lyn::json::jbool [expr {[lindex [member $b [str $a]] 1] ne "undefined"}]] }
            }
        }
        fail [lindex $sc 0] $at "'$op' can't be worked out here"
    }

    proc arith {op a b} {
        set x [number $a]
        set y [number $b]
        if {$x eq "NaN" || $y eq "NaN"} { return [num NaN] }
        if {[catch {
            switch -- $op {
                + { set r [expr {$x + $y}] }
                - { set r [expr {$x - $y}] }
                * { set r [expr {$x * $y}] }
                / {
                    if {$y == 0} { set r [expr {$x == 0 ? "NaN" : ($x > 0 ? "Inf" : "-Inf")}] } else {
                        set r [expr {double($x) / $y}]
                    }
                }
                % { set r [expr {$y == 0 ? "NaN" : fmod($x, $y)}] }
                ** { set r [expr {pow($x, $y)}] }
            }
        }]} { set r NaN }
        if {[string is integer -strict $r] || ![regexp {^-?[0-9]+$} $r]} { return [num $r] }
        # Larger than JavaScript keeps exactly
        return [num [expr {double($r)}]]
    }

    proc items {v sc at} {
        switch -- [lindex $v 1] {
            array { return [lindex $v 2] }
            string {
                # A character beyond U+FFFF is two in Tcl 8.6, and four in Tcl 8.5: here it is one
                set out [list]
                foreach c [regexp -all -inline {(?:[\ud800-\udbff][\udc00-\udfff]|[\u00f0-\u00f4][\u0080-\u00bf]{3}|.)} [lindex $v 2]] { lappend out [::lyn::json::jstr $c] }
                return $out
            }
        }
        fail [lindex $sc 0] $at "Expected a list but this is [lindex $v 1]"
    }

    # ------------------------------------------------------------------ functions

    proc new_frame {vars} {
        variable F; variable frame_seq
        set id [incr frame_seq]
        set F($id) $vars
        return $id
    }

    proc bind {pattern value varsVar sc} {
        upvar 1 $varsVar vars
        switch -- [lindex $pattern 0] {
            id { dict set vars [lindex $pattern 2] $value }
            objpat {
                set used [list]
                foreach it [lindex $pattern 2] {
                    foreach {key p def} $it {}
                    lappend used $key
                    if {[lindex $value 1] in {null undefined}} { fail [lindex $sc 0] [lindex $pattern 1] "Can't read '$key' of [lindex $value 1]" }
                    set v [member $value $key]
                    if {[lindex $v 1] eq "undefined" && $def ne ""} { set v [ev $def $sc] }
                    bind $p $v vars $sc
                }
                if {[lindex $pattern 3] ne ""} {
                    set rest [dict create]
                    if {[lindex $value 1] eq "object"} { foreach {k x} [lindex $value 2] { if {$k ni $used} { dict set rest $k $x } } }
                    bind [lindex $pattern 3] [list $::lyn::json::tag object [js_order $rest]] vars $sc
                }
            }
            arrpat {
                set list [items $value $sc [lindex $pattern 1]]
                set k 0
                foreach it [lindex $pattern 2] {
                    foreach {p def} $it {}
                    if {$p ne ""} {
                        set v [expr {$k < [llength $list] ? [lindex $list $k] : [undef]}]
                        if {[lindex $v 1] eq "undefined" && $def ne ""} { set v [ev $def $sc] }
                        bind $p $v vars $sc
                    }
                    incr k
                }
                if {[lindex $pattern 3] ne ""} { bind [lindex $pattern 3] [list $::lyn::json::tag array [lrange $list $k end]] vars $sc }
            }
        }
    }

    proc apply_fn {f args inst at} {
        variable F; variable depth; variable steps; variable max_steps
        if {[lindex $f 1] eq "builtin"} { return [builtin [lindex $f 2] $args $inst $at] }
        if {[lindex $f 1] ne "function"} { fail $inst $at "This isn't a function" }
        if {[incr steps] > $max_steps} { fail $inst $at "This markup doesn't come to an end" }
        foreach {params body isExpr fsc} [lindex $f 2] {}
        if {$depth > 200} { fail $inst $at "These functions call each other without end" }
        incr depth
        set vars [dict create]
        set k 0
        foreach p $params {
            foreach {pattern def rest} $p {}
            if {$rest} {
                bind $pattern [list $::lyn::json::tag array [lrange $args $k end]] vars $fsc
                break
            }
            set v [expr {$k < [llength $args] ? [lindex $args $k] : [undef]}]
            if {[lindex $v 1] eq "undefined" && $def ne ""} { set v [ev $def $fsc] }
            bind $pattern $v vars $fsc
            incr k
        }
        set fr [new_frame $vars]
        set sc2 [linsert $fsc 2 $fr]
        if {$isExpr} {
            set v [ev $body $sc2]
        } else {
            set r [run $body $sc2]
            set v [expr {[lindex $r 0] eq "return" ? [lindex $r 1] : [undef]}]
        }
        incr depth -1
        return $v
    }

    # What a call can't do, such as JSON.parse with something else than JSON, has its place too
    proc call {e sc} {
        set rc [catch {_call $e $sc} v opts]
        if {$rc == 1 && [lindex [dict get $opts -errorcode] 0] ne "LYN_RENDER_ERROR"} { fail [lindex $sc 0] [lindex $e 1] $v }
        return -options $opts $v
    }
    proc _call {e sc} {
        set callee [::lyn::js::strip [lindex $e 2]]
        set inst [lindex $sc 0]
        set at [lindex $e 1]
        if {[lindex $callee 0] eq "mem"} {
            set name [lindex $callee 3]
            set target [::lyn::js::strip [lindex $callee 2]]
            if {[lindex $target 0] eq "id" && [lindex $target 2] in {Math Object Array JSON Number String Date} && ![known [lindex $target 2] $sc]} {
                return [static [lindex $target 2] $name [args $e $sc] $inst $at]
            }
            set o [ev $target $sc]
            if {[lindex $o 1] in {null undefined short}} {
                if {[lindex $callee 4] || [lindex $o 1] eq "short"} { return [list $::lyn::json::tag short {}] }
                fail $inst [lindex $callee 1] "Can't call '$name' of [lindex $o 1]"
            }
            if {[lindex $o 1] eq "object" && [dict exists [lindex $o 2] $name]} {
                return [apply_fn [dict get [lindex $o 2] $name] [args $e $sc] $inst $at]
            }
            # value.name?.(): nothing when there is no such function
            if {[lindex $e 4] && [lindex $o 1] eq "object" && $name ni {hasOwnProperty toString valueOf}} { return [list $::lyn::json::tag short {}] }
            return [method $o $name [args $e $sc] $target $sc [lindex $callee 1]]
        }
        if {[lindex $callee 0] eq "id" && [lindex $callee 2] eq "Page::path"} {
            return [::lyn::json::jstr [::lyn::page::path]]
        }
        set f [ev $callee $sc]
        if {[lindex $f 1] in {null undefined short}} {
            if {[lindex $e 4] || [lindex $f 1] eq "short"} { return [list $::lyn::json::tag short {}] }
            fail $inst $at "This isn't a function: it is [lindex $f 1]"
        }
        return [apply_fn $f [args $e $sc] $inst $at]
    }

    proc known {name sc} {
        variable F; variable I
        foreach f [lrange $sc 2 end] { if {[dict exists $F($f) $name]} { return 1 } }
        set comp $I([lindex $sc 0],comp)
        return [dict exists [lindex [dict get $comp maps] [lindex $sc 1]] $name]
    }

    proc args {e sc} {
        set out [list]
        foreach a [lindex $e 3] {
            if {[lindex $a 0] eq "spread"} {
                lappend out {*}[items [ev [lindex $a 2] $sc] $sc [lindex $a 1]]
            } else {
                lappend out [ev $a $sc]
            }
        }
        return $out
    }

    proc arg {args k} { return [expr {$k < [llength $args] ? [lindex $args $k] : [undef]}] }

    proc group {digits} {
        while {[regsub {^([0-9]+)([0-9]{3})} $digits {\1,\2} digits]} {}
        return $digits
    }

    # A number with thousands separators, rounded half away from zero as Intl.NumberFormat does
    proc localized {x min max} {
        if {$x eq "NaN"} { return NaN }
        if {$x eq "Inf"} { return "\u221e" }
        if {$x eq "-Inf"} { return "-\u221e" }
        set neg [expr {$x < 0}]
        set s [rounded [expr {abs($x)}] $max]
        set int $s
        set frac ""
        regexp {^([0-9]+)\.([0-9]+)$} $s -> int frac
        while {[string length $frac] > $min && [string index $frac end] eq "0"} { set frac [string range $frac 0 end-1] }
        set out [group $int]
        if {$frac ne ""} { append out .$frac }
        if {$neg} { set out "-$out" }
        return $out
    }

    # Rounds the decimal digits that the number is written with (2.675 gives 2.68)
    proc rounded {x digits} {
        set s [number_text $x]
        if {![regexp {^([0-9]+)(?:\.([0-9]+))?$} $s -> int frac]} { return [format %.${digits}f $x] }
        append frac [string repeat 0 [expr {$digits + 1}]]
        set all "$int[string range $frac 0 [expr {$digits - 1}]]"
        set up [expr {[string index $frac $digits] >= 5}]
        set n [string trimleft $all 0]
        if {$n eq ""} { set n 0 }
        if {$up} { incr n }
        set n [string repeat 0 [expr {max(0, $digits + 1 - [string length $n])}]]$n
        if {$digits == 0} { return $n }
        return "[string range $n 0 end-$digits].[string range $n end-[expr {$digits - 1}] end]"
    }

    proc builtin {name args inst at} {
        set a [arg $args 0]
        switch -- $name {
            Number { if {[llength $args] == 0} { return [num 0] }; return [num [number $a]] }
            String { return [::lyn::json::jstr [if {[llength $args] == 0} {} else {str $a}]] }
            Boolean { return [::lyn::json::jbool [truthy $a]] }
            isNaN { return [::lyn::json::jbool [expr {[number $a] eq "NaN"}]] }
            parseInt {
                if {[regexp {^\s*([+-]?[0-9]+)} [str $a] -> d]} { return [num [parse_number $d]] }
                return [num NaN]
            }
            parseFloat {
                if {[regexp {^\s*([+-]?(?:[0-9]+\.?[0-9]*|\.[0-9]+)(?:[eE][+-]?[0-9]+)?)} [str $a] -> d]} { return [num [parse_number $d]] }
                return [num NaN]
            }
            encodeURIComponent { return [::lyn::json::jstr [uri_encode [str $a]]] }
            decodeURIComponent { return [::lyn::json::jstr [::lyn::html::url_decode [string map {+ %2B} [str $a]]]] }
            can { return [::lyn::json::jbool [::lyn::permissions::allowed [str $a]]] }
            initials {
                set out ""
                foreach w [regexp -all -inline {\S+} [if {[truthy $a]} {str $a}]] { append out [string index $w 0] }
                set out [string toupper [string range $out 0 1]]
                return [::lyn::json::jstr [if {$out eq ""} {format ??} else {set out}]]
            }
            fmt - fmtPhp - fmtMoney {
                set x [if {[truthy $a]} {number $a} else {set k 0}]
                switch -- $name {
                    fmt { set s [localized $x 2 2] }
                    fmtPhp { set s "\u20b1[localized $x 2 2]" }
                    fmtMoney { set s "\$[localized $x 0 0]" }
                }
                return [::lyn::json::jstr $s]
            }
        }
        fail $inst $at "'$name' can't be called here"
    }

    proc uri_encode {s} {
        return [string map {%21 ! %27 ' %28 ( %29 ) %2A * %2a * %7E ~ %7e ~ + %20} [::lyn::html::url_encode $s]]
    }

    proc static {object name args inst at} {
        set a [arg $args 0]
        switch -- $object.$name {
            Math.max - Math.min {
                set r [expr {$name eq "max" ? "-Inf" : "Inf"}]
                foreach v $args {
                    set x [number $v]
                    if {$x eq "NaN"} { return [num NaN] }
                    if {$name eq "max" ? $x > $r : $x < $r} { set r $x }
                }
                return [num $r]
            }
            Math.round { set x [number $a]; if {$x in {NaN Inf -Inf}} { return [num $x] }; return [num [expr {floor($x + 0.5)}]] }
            Math.floor { set x [number $a]; if {$x in {NaN Inf -Inf}} { return [num $x] }; return [num [expr {floor($x)}]] }
            Math.ceil { set x [number $a]; if {$x in {NaN Inf -Inf}} { return [num $x] }; return [num [expr {ceil($x)}]] }
            Math.trunc { set x [number $a]; if {$x in {NaN Inf -Inf}} { return [num $x] }; return [num [expr {($x < 0 ? ceil($x) : floor($x))}]] }
            Math.abs { set x [number $a]; if {$x eq "NaN"} { return [num NaN] }; return [num [expr {abs($x)}]] }
            Math.sqrt { set x [number $a]; if {$x eq "NaN" || $x < 0} { return [num NaN] }; return [num [expr {sqrt($x)}]] }
            Math.sign { set x [number $a]; if {$x eq "NaN"} { return [num NaN] }; return [num [expr {($x > 0) - ($x < 0)}]] }
            Math.pow { return [arith ** $a [arg $args 1]] }
            Number.isInteger { return [::lyn::json::jbool [expr {[lindex $a 1] eq "int"}]] }
            Number.isFinite { return [::lyn::json::jbool [expr {[lindex $a 1] in {int double} && [lindex $a 2] ni {NaN Inf -Inf}}]] }
            Number.isNaN { return [::lyn::json::jbool [expr {[lindex $a 2] eq "NaN" && [lindex $a 1] eq "double"}]] }
            Number.parseInt { return [builtin parseInt $args $inst $at] }
            Number.parseFloat { return [builtin parseFloat $args $inst $at] }
            Array.isArray { return [::lyn::json::jbool [expr {[lindex $a 1] eq "array"}]] }
            Array.of { return [list $::lyn::json::tag array $args] }
            Array.from {
                if {[lindex $a 1] eq "object"} {
                    set list [list]
                    set len [number [member $a length]]
                    for {set k 0} {$k < $len} {incr k} { lappend list [undef] }
                } else {
                    set list [items $a [list $inst 0] $at]
                }
                if {[llength $args] > 1} { return [list $::lyn::json::tag array [each $list [arg $args 1] $inst $at]] }
                return [list $::lyn::json::tag array $list]
            }
            Object.keys - Object.values - Object.entries {
                set out [list]
                set pairs [expr {[lindex $a 1] eq "object" ? [js_order [lindex $a 2]] : [list]}]
                if {[lindex $a 1] eq "array"} { set k -1; foreach it [lindex $a 2] { lappend pairs [incr k] $it } }
                foreach {k v} $pairs {
                    set jk [::lyn::json::jstr $k]
                    lappend out [switch -- $name { keys { set jk } values { set v } default { list $::lyn::json::tag array [list $jk $v] } }]
                }
                return [list $::lyn::json::tag array $out]
            }
            Object.assign {
                set d [expr {[lindex $a 1] eq "object" ? [lindex $a 2] : [dict create]}]
                foreach o [lrange $args 1 end] { if {[lindex $o 1] eq "object"} { foreach {k v} [lindex $o 2] { dict set d $k $v } } }
                return [list $::lyn::json::tag object [js_order $d]]
            }
            Object.fromEntries {
                set d [dict create]
                foreach it [items $a [list $inst 0] $at] { dict set d [str [member $it 0]] [member $it 1] }
                return [list $::lyn::json::tag object [js_order $d]]
            }
            JSON.stringify { return [::lyn::json::jstr [::lyn::json::encode [js_ordered $a]]] }
            JSON.parse { return [js_ordered [::lyn::json::parse [str $a]]] }
        }
        fail $inst $at "The server can't work out $object.$name\(): use it in a handler, or work the value out above the return"
    }

    proc each {list f inst at} {
        set out [list]
        set k 0
        foreach it $list { lappend out [apply_fn $f [list $it [num $k]] $inst $at]; incr k }
        return $out
    }

    proc range_of {args len} {
        set a [expr {[llength $args] > 0 && [lindex $args 0 1] ne "undefined" ? int([number [lindex $args 0]]) : 0}]
        set b [expr {[llength $args] > 1 && [lindex $args 1 1] ne "undefined" ? int([number [lindex $args 1]]) : $len}]
        if {$a < 0} { set a [expr {max(0, $len + $a)}] }
        if {$b < 0} { set b [expr {max(0, $len + $b)}] }
        return [list [expr {min($a, $len)}] [expr {min($b, $len)}]]
    }

    # o.name(...args); target is the tree of o, for the methods that change it
    proc method {o name args target sc at} {
        if {[lindex $o 1] in {string regex} && ([has_others [lindex $o 2]] || [has_others $args])} {
            return [whole [_method [halves $o] $name [halves $args] $target $sc $at]]
        }
        return [_method $o $name $args $target $sc $at]
    }

    proc _method {o name args target sc at} {
        set inst [lindex $sc 0]
        set p [lindex $o 2]
        set a [arg $args 0]
        set type [lindex $o 1]
        set T $::lyn::json::tag
        if {$type eq "array"} {
            switch -- $name {
                map { return [list $T array [each $p $a $inst $at]] }
                filter {
                    set out [list]; set k 0
                    foreach it $p { if {[truthy [apply_fn $a [list $it [num $k]] $inst $at]]} { lappend out $it }; incr k }
                    return [list $T array $out]
                }
                find - findIndex - some - every {
                    set k 0
                    foreach it $p {
                        set hit [truthy [apply_fn $a [list $it [num $k]] $inst $at]]
                        if {$hit && $name eq "find"} { return $it }
                        if {$hit && $name eq "findIndex"} { return [num $k] }
                        if {$hit && $name eq "some"} { return [::lyn::json::jbool 1] }
                        if {!$hit && $name eq "every"} { return [::lyn::json::jbool 0] }
                        incr k
                    }
                    return [switch -- $name { find { undef } findIndex { num -1 } some { ::lyn::json::jbool 0 } every { ::lyn::json::jbool 1 } }]
                }
                forEach { each $p $a $inst $at; return [undef] }
                reduce {
                    set k 0
                    if {[llength $args] > 1} { set acc [lindex $args 1] } else {
                        if {[llength $p] == 0} { fail $inst $at "reduce() of an empty list needs a first value" }
                        set acc [lindex $p 0]; set p [lrange $p 1 end]; set k 1
                    }
                    foreach it $p { set acc [apply_fn $a [list $acc $it [num $k]] $inst $at]; incr k }
                    return $acc
                }
                includes - indexOf {
                    set k 0
                    # (includes finds NaN, indexOf doesn't)
                    set nan [expr {$name eq "includes" && [lrange $a 1 2] eq "double NaN"}]
                    foreach it $p {
                        if {[same $it $a] || ($nan && [lrange $it 1 2] eq "double NaN")} { return [expr {$name eq "includes" ? [::lyn::json::jbool 1] : [num $k]}] }
                        incr k
                    }
                    return [expr {$name eq "includes" ? [::lyn::json::jbool 0] : [num -1]}]
                }
                join {
                    set out [list]
                    foreach it $p { lappend out [if {[lindex $it 1] in {null undefined}} {} else {str $it}] }
                    return [list $T string [join $out [if {[llength $args]} {str $a} else {format %s ","}]]]
                }
                slice {
                    foreach {x y} [range_of $args [llength $p]] {}
                    return [list $T array [lrange $p $x [expr {$y - 1}]]]
                }
                concat {
                    foreach v $args { if {[lindex $v 1] eq "array"} { lappend p {*}[lindex $v 2] } else { lappend p $v } }
                    return [list $T array $p]
                }
                flat {
                    set out [list]
                    foreach it $p { if {[lindex $it 1] eq "array"} { lappend out {*}[lindex $it 2] } else { lappend out $it } }
                    return [list $T array $out]
                }
                flatMap { return [method [list $T array [each $p $a $inst $at]] flat {} "" $sc $at] }
                at {
                    set k [expr {int([number $a])}]
                    if {$k < 0} { incr k [llength $p] }
                    return [member $o $k]
                }
                keys { set out [list]; for {set k 0} {$k < [llength $p]} {incr k} { lappend out [num $k] }; return [list $T array $out] }
                reverse - sort {
                    if {$name eq "reverse"} { set r [list $T array [lreverse $p]] } else { set r [list $T array [sorted $p $args $inst $at]] }
                    if {[lindex $target 0] eq "id"} { store $target $r $sc }
                    return $r
                }
                toReversed { return [list $T array [lreverse $p]] }
                toSorted { return [list $T array [sorted $p $args $inst $at]] }
                push { lappend p {*}$args; store $target [list $T array $p] $sc; return [num [llength $p]] }
                unshift { set p [concat $args $p]; store $target [list $T array $p] $sc; return [num [llength $p]] }
                pop - shift {
                    if {[llength $p] == 0} { return [undef] }
                    set r [lindex $p [expr {$name eq "pop" ? "end" : 0}]]
                    set p [expr {$name eq "pop" ? [lrange $p 0 end-1] : [lrange $p 1 end]}]
                    store $target [list $T array $p] $sc
                    return $r
                }
                toString { return [string_value $o] }
            }
        } elseif {$type eq "string"} {
            set len [string length $p]
            switch -- $name {
                toUpperCase - toLocaleUpperCase { return [list $T string [string toupper $p]] }
                toLowerCase - toLocaleLowerCase { return [list $T string [string tolower $p]] }
                trim { return [list $T string [string trim $p " \t\r\n\v\f\u00a0"]] }
                trimStart { return [list $T string [string trimleft $p " \t\r\n\v\f\u00a0"]] }
                trimEnd { return [list $T string [string trimright $p " \t\r\n\v\f\u00a0"]] }
                slice {
                    foreach {x y} [range_of $args $len] {}
                    return [list $T string [string range $p $x [expr {$y - 1}]]]
                }
                substring {
                    set x [expr {max(0, min($len, int([number $a])))}]
                    set y [expr {[llength $args] > 1 ? max(0, min($len, int([number [lindex $args 1]]))) : $len}]
                    if {$x > $y} { foreach {x y} [list $y $x] {} }
                    return [list $T string [string range $p $x [expr {$y - 1}]]]
                }
                substr {
                    foreach {x _} [range_of [list $a] $len] {}
                    set c [expr {[llength $args] > 1 ? int([number [lindex $args 1]]) : $len}]
                    return [list $T string [string range $p $x [expr {$x + $c - 1}]]]
                }
                indexOf { return [num [string first [str $a] $p [expr {[llength $args] > 1 ? int([number [lindex $args 1]]) : 0}]]] }
                lastIndexOf { return [num [string last [str $a] $p]] }
                includes { return [::lyn::json::jbool [expr {[str $a] eq "" || [string first [str $a] $p] >= 0}]] }
                startsWith { set s [str $a]; return [::lyn::json::jbool [string equal -length [string length $s] $s $p]] }
                endsWith { set s [str $a]; return [::lyn::json::jbool [expr {[string length $s] <= $len && [string range $p [expr {$len - [string length $s]}] end] eq $s}]] }
                charAt { return [list $T string [string index $p [expr {[llength $args] ? int([number $a]) : 0}]]] }
                at {
                    set k [expr {int([number $a])}]
                    if {$k < 0} { incr k $len }
                    return [member $o $k]
                }
                charCodeAt {
                    set c [string index $p [expr {[llength $args] ? int([number $a]) : 0}]]
                    if {$c eq ""} { return [num NaN] }
                    scan $c %c code
                    return [num $code]
                }
                repeat { return [list $T string [string repeat $p [expr {int([number $a])}]]] }
                concat { foreach v $args { append p [str $v] }; return [list $T string $p] }
                padStart - padEnd {
                    set want [expr {int([number $a]) - $len}]
                    set fill [if {[llength $args] > 1} {str [lindex $args 1]} else {format %s " "}]
                    if {$want <= 0 || $fill eq ""} { return $o }
                    set pad [string range [string repeat $fill $want] 0 [expr {$want - 1}]]
                    return [list $T string [if {$name eq "padStart"} {format %s "$pad$p"} else {format %s "$p$pad"}]]
                }
                split {
                    if {[llength $args] == 0} { return [list $T array [list $o]] }
                    set out [list]
                    if {[lindex $a 1] eq "regex"} {
                        set re [lindex $a 2 0]
                        while {$p ne "" && [regexp -indices -- $re $p m] && [lindex $m 1] >= [lindex $m 0]} {
                            lappend out [::lyn::json::jstr [string range $p 0 [expr {[lindex $m 0] - 1}]]]
                            set p [string range $p [expr {[lindex $m 1] + 1}] end]
                        }
                        lappend out [::lyn::json::jstr $p]
                    } else {
                        set sep [str $a]
                        if {$sep eq ""} {
                            for {set k 0} {$k < $len} {incr k} { lappend out [::lyn::json::jstr [string index $p $k]] }
                        } else {
                            while {[set k [string first $sep $p]] >= 0} {
                                lappend out [::lyn::json::jstr [string range $p 0 [expr {$k - 1}]]]
                                set p [string range $p [expr {$k + [string length $sep]}] end]
                            }
                            lappend out [::lyn::json::jstr $p]
                        }
                    }
                    if {[llength $args] > 1} { set out [lrange $out 0 [expr {int([number [lindex $args 1]]) - 1}]] }
                    return [list $T array $out]
                }
                replace - replaceAll {
                    set with [arg $args 1]
                    if {[lindex $with 1] in {function builtin}} { fail $inst $at "$name\() with a function isn't worked out on the server" }
                    set with [str $with]
                    if {[lindex $a 1] eq "regex"} {
                        foreach {re flags} [lindex $a 2] {}
                        set opts [list]
                        if {[string first g $flags] >= 0} { lappend opts -all }
                        if {[string first i $flags] >= 0} { lappend opts -nocase }
                        set sub [string map {\\ \\\\ & \\& \$& & \$1 \\1 \$2 \\2 \$3 \\3} $with]
                        return [list $T string [regsub {*}$opts -- $re $p $sub]]
                    }
                    set s [str $a]
                    if {$name eq "replaceAll"} { return [list $T string [string map [list $s $with] $p]] }
                    set k [string first $s $p]
                    if {$k < 0} { return $o }
                    return [list $T string [string range $p 0 [expr {$k - 1}]]$with[string range $p [expr {$k + [string length $s]}] end]]
                }
                localeCompare { return [num [string compare -nocase $p [str $a]]] }
                toString { return $o }
            }
        } elseif {$type in {int double}} {
            switch -- $name {
                toFixed {
                    set d [expr {[llength $args] ? int([number $a]) : 0}]
                    if {$p in {NaN Inf -Inf}} { return [string_value $o] }
                    return [list $T string [fixed $p $d]]
                }
                toString { return [string_value $o] }
                toLocaleString {
                    set min 0; set max 3
                    set opts [arg $args 1]
                    if {[lindex $opts 1] eq "object"} {
                        set x [member $opts minimumFractionDigits]
                        if {[lindex $x 1] eq "int"} { set min [lindex $x 2]; set max [expr {max($min, 3)}] }
                        set x [member $opts maximumFractionDigits]
                        if {[lindex $x 1] eq "int"} { set max [lindex $x 2] }
                        if {[dict exists [lindex $opts 2] style]} { fail $inst $at "toLocaleString() with a style isn't worked out on the server" }
                    }
                    return [list $T string [localized $p $min $max]]
                }
            }
        } elseif {$type eq "bool" && $name eq "toString"} {
            return [string_value $o]
        } elseif {$type eq "regex" && $name eq "test"} {
            foreach {re flags} $p {}
            return [::lyn::json::jbool [expr {[string first i $flags] >= 0 ? [regexp -nocase -- $re [str $a]] : [regexp -- $re [str $a]]}]]
        } elseif {$type eq "object"} {
            if {$name eq "hasOwnProperty"} { return [::lyn::json::jbool [dict exists $p [str $a]]] }
            if {$name ni {toString valueOf}} { fail $inst $at "'$name' isn't a function: this object has no such key" }
        }
        fail $inst $at "The server can't work out .$name\() of [expr {$type in {int double} ? "a number" : $type}]: use it in a handler, or work the value out above the return"
    }

    # x.toFixed(d): half goes away from zero, where C's format goes to the even digit
    proc fixed {x d} {
        set out [format %.${d}f $x]
        set long [format %.[expr {$d + 40}]f $x]
        if {[regexp {^50*$} [string range $long end-39 end]]} {
            set digits [string map {- "" . ""} [string range $long 0 end-40]]
            set n [string trimleft $digits 0]
            set n [expr {($n eq "" ? 0 : $n) + 1}]
            set n [string repeat 0 [expr {max(0, $d + 1 - [string length $n])}]]$n
            set out [expr {$x < 0 ? "-" : ""}][string range $n 0 end-$d]
            if {$d > 0} { append out .[string range $n end-[expr {$d - 1}] end] }
        }
        return $out
    }

    proc sorted {list args inst at} {
        if {[llength $args] == 0} {
            set keyed [list]
            foreach it $list { lappend keyed [list [halves [str $it]] $it] }
            set out [list]
            foreach k [lsort -index 0 $keyed] { lappend out [lindex $k 1] }
            return $out
        }
        return [lsort -command [list ::lyn::ssr::_order [lindex $args 0] $inst $at] $list]
    }

    proc _order {f inst at a b} {
        set x [number [apply_fn $f [list $a $b] $inst $at]]
        return [expr {$x eq "NaN" ? 0 : ($x > 0) - ($x < 0)}]
    }

    # ------------------------------------------------------------------ statements

    proc store {target value sc} {
        variable F
        set target [::lyn::js::strip $target]
        switch -- [lindex $target 0] {
            id {
                set name [lindex $target 2]
                foreach f [lrange $sc 2 end] {
                    if {[dict exists $F($f) $name]} { dict set F($f) $name $value; return }
                }
                fail [lindex $sc 0] [lindex $target 1] "'$name' can't be changed while the markup is worked out: change it in a handler"
            }
            mem - idx {
                set key [if {[lindex $target 0] eq "mem"} {lindex $target 3} else {str [ev [lindex $target 3] $sc]}]
                set o [ev [lindex $target 2] $sc]
                if {[lindex $o 1] eq "object"} {
                    set d [lindex $o 2]
                    dict set d $key $value
                    store [lindex $target 2] [list $::lyn::json::tag object [js_order $d]] $sc
                    return
                }
                if {[lindex $o 1] eq "array" && [string is integer -strict $key]} {
                    set l [lindex $o 2]
                    while {[llength $l] <= $key} { lappend l [undef] }
                    lset l $key $value
                    store [lindex $target 2] [list $::lyn::json::tag array $l] $sc
                    return
                }
            }
        }
        fail [lindex $sc 0] [lindex $target 1] "This can't be assigned to here"
    }

    proc assign {e sc} {
        foreach {_ at op target value} $e {}
        if {$op eq "="} {
            set v [ev $value $sc]
        } elseif {$op in {&&= ||= ??=}} {
            set v [ev [list log $at [string range $op 0 end-1] $target $value] $sc]
        } else {
            set v [binary [string range $op 0 end-1] [ev $target $sc] [ev $value $sc] $sc $at]
        }
        store $target $v $sc
        return $v
    }

    # Runs statements: "" or {return value}, break, continue
    proc run {stmts sc} {
        variable F; variable steps; variable max_steps
        # Their variables live in a frame of their own
        set own 0
        foreach st $stmts { if {[lindex $st 0] in {var func}} { set own 1; break } }
        if {$own} { set sc [linsert $sc 2 [new_frame [dict create]]] }
        set frame [lindex $sc 2]
        foreach st $stmts {
            if {[lindex $st 0] eq "func"} {
                dict set F($frame) [lindex $st 2] [list $::lyn::json::tag function [list [lindex $st 3] [lindex $st 4] 0 $sc]]
            }
        }
        foreach st $stmts {
            if {[incr steps] > $max_steps} { fail [lindex $sc 0] [lindex $st 1] "This markup doesn't come to an end" }
            switch -- [lindex $st 0] {
                expr { ev [lindex $st 2] $sc }
                var {
                    foreach d [lindex $st 3] {
                        set v [expr {[lindex $d 1] eq "" ? [undef] : [ev [lindex $d 1] $sc]}]
                        set vars $F($frame)
                        bind [lindex $d 0] $v vars $sc
                        set F($frame) $vars
                    }
                }
                return { return [list return [expr {[lindex $st 2] eq "" ? [undef] : [ev [lindex $st 2] $sc]}]] }
                if {
                    set branch [expr {[truthy [ev [lindex $st 2] $sc]] ? [lindex $st 3] : [lindex $st 4]}]
                    if {$branch ne ""} {
                        set r [run [list $branch] $sc]
                        if {$r ne ""} { return $r }
                    }
                }
                block {
                    set r [run [lindex $st 2] $sc]
                    if {$r ne ""} { return $r }
                }
                forof - forin {
                    set v [ev [lindex $st 4] $sc]
                    if {[lindex $st 0] eq "forof"} { set list [items $v $sc [lindex $st 1]] } else { set list [lindex [static Object keys [list $v] [lindex $sc 0] [lindex $st 1]] 2] }
                    foreach it $list {
                        set vars [dict create]
                        bind [lindex $st 3] $it vars $sc
                        set r [run [list [lindex $st 5]] [linsert $sc 2 [new_frame $vars]]]
                        if {$r eq "break"} { break }
                        if {[lindex $r 0] eq "return"} { return $r }
                    }
                }
                for {
                    set sc2 [linsert $sc 2 [new_frame [dict create]]]
                    foreach {_ _ init test step body} $st {}
                    if {[lindex $init 0] eq "var"} {
                        foreach d [lindex $init 3] {
                            set vars $F([lindex $sc2 2])
                            bind [lindex $d 0] [expr {[lindex $d 1] eq "" ? [undef] : [ev [lindex $d 1] $sc2]}] vars $sc2
                            set F([lindex $sc2 2]) $vars
                        }
                    } elseif {$init ne ""} { run [list $init] $sc2 }
                    while {$test eq "" || [truthy [ev $test $sc2]]} {
                        set r [run [list $body] $sc2]
                        if {$r eq "break"} { break }
                        if {[lindex $r 0] eq "return"} { return $r }
                        if {$step ne ""} { ev $step $sc2 }
                    }
                }
                while {
                    while {[truthy [ev [lindex $st 2] $sc]]} {
                        set r [run [list [lindex $st 3]] $sc]
                        if {$r eq "break"} { break }
                        if {[lindex $r 0] eq "return"} { return $r }
                    }
                }
                dowhile {
                    while {1} {
                        set r [run [list [lindex $st 2]] $sc]
                        if {$r eq "break"} { break }
                        if {[lindex $r 0] eq "return"} { return $r }
                        if {![truthy [ev [lindex $st 3] $sc]]} { break }
                    }
                }
                switch {
                    set v [ev [lindex $st 2] $sc]
                    set on 0
                    foreach pass {0 1} {
                        foreach c [lindex $st 3] {
                            foreach {test body} $c {}
                            if {!$on} {
                                if {$pass == 0 && $test ne "" && [same $v [ev $test $sc]]} { set on 1 }
                                if {$pass == 1 && $test eq ""} { set on 1 }
                            }
                            if {$on} {
                                set r [run $body $sc]
                                if {$r eq "break"} { set on 2; break }
                                if {$r ne ""} { return $r }
                            }
                        }
                        if {$on} { break }
                    }
                }
                break - continue { return [lindex $st 0] }
                empty - func {}
                throw {
                    set v [ev [lindex $st 2] $sc]
                    fail [lindex $sc 0] [lindex $st 1] [str $v]
                }
                default { fail [lindex $sc 0] [lindex $st 1] "'[lindex $st 0]' can't be used in markup" }
            }
        }
        return ""
    }

    # ------------------------------------------------------------------ Tcl conditions and values

    # A value as Tcl code of the component sees it
    proc plain {v} {
        set t [lindex $v 1]
        if {$t in {undefined null}} { return "" }
        return [::lyn::json::unwrap $v]
    }

    proc tcl_op {op args sc at} {
        set T $::lyn::json::tag
        if {$op eq "cond"} { return [ev [lindex $args [expr {[tcl_true [ev [lindex $args 0] $sc]] ? 1 : 2}]] $sc] }
        if {$op eq "&&"} { return [list $T int [expr {[tcl_true [ev [lindex $args 0] $sc]] && [tcl_true [ev [lindex $args 1] $sc]]}]] }
        if {$op eq "||"} { return [list $T int [expr {[tcl_true [ev [lindex $args 0] $sc]] || [tcl_true [ev [lindex $args 1] $sc]]}]] }
        set typed [list]
        set v [list]
        set counts [expr {$op in {length first last index range match compare < > <= >=}}]
        foreach a $args {
            set x [ev $a $sc]
            if {$counts} { set x [halves $x] }
            lappend typed $x
            lappend v [plain $x]
        }
        set a [lindex $v 0]
        set b [lindex $v 1]
        set rc [catch {
            switch -- $op {
                == { set r [expr {$a == $b}] } != { set r [expr {$a != $b}] }
                < { set r [expr {$a < $b}] } > { set r [expr {$a > $b}] }
                <= { set r [expr {$a <= $b}] } >= { set r [expr {$a >= $b}] }
                eq { set r [expr {$a eq $b}] } ne { set r [expr {$a ne $b}] }
                in { set r [expr {$a in $b}] } ni { set r [expr {$a ni $b}] }
                + { set r [expr {$a + $b}] } - { set r [expr {$a - $b}] }
                * { set r [expr {$a * $b}] } / { set r [expr {$a / $b}] } fdiv { set r [expr {double($a) / $b}] } % { set r [expr {$a % $b}] }
                ** { set r [expr {$a ** $b}] }
                & { set r [expr {$a & $b}] } | { set r [expr {$a | $b}] } ^ { set r [expr {$a ^ $b}] }
                << { set r [expr {$a << $b}] } >> { set r [expr {$a >> $b}] }
                not { set r [expr {!$a}] } neg { set r [expr {-$a}] } pos { set r [expr {+$a}] } inv { set r [expr {~$a}] }
                abs { set r [expr {abs($a)}] } int - wide { set r [expr {wide($a)}] } round { set r [expr {round($a)}] }
                double { set r [expr {double($a)}] } floor { set r [expr {floor($a)}] } ceil { set r [expr {ceil($a)}] }
                sqrt { set r [expr {sqrt($a)}] } bool { set r [expr {bool($a)}] }
                fmod { set r [expr {fmod($a, $b)}] } pow { set r [expr {pow($a, $b)}] }
                max { set r [::tcl::mathfunc::max {*}$v] } min { set r [::tcl::mathfunc::min {*}$v] }
                length { set r [string length $a] }
                trim - trimleft - trimright - tolower - toupper - totitle { return [list $T string [string $op $a]] }
                reverse { return [list $T string [join [lreverse [regexp -all -inline {[\ud800-\udbff][\udc00-\udfff]|.} [halves $a]]] ""]] }
                first - last { set r [string $op $a $b] }
                index { return [list $T string [string index $a $b]] }
                range { return [list $T string [string range $a $b [lindex $v 2]]] }
                match { set r [string match $a $b] }
                equal { set r [string equal $a $b] }
                compare { set r [string compare $a $b] }
                repeat { return [list $T string [string repeat $a $b]] }
                cat { return [list $T string [join $v ""]] }
                llength {
                    set r [expr {[lindex $typed 0 1] eq "array" ? [llength [lindex $typed 0 2]] : [llength $a]}]
                }
                lindex {
                    if {[lindex $typed 0 1] eq "array"} {
                        set x [lindex [lindex $typed 0 2] $b]
                        return [expr {$x eq "" ? [::lyn::json::jstr ""] : $x}]
                    }
                    return [::lyn::compiler::_to_jval [lindex $a $b]]
                }
                join { return [list $T string [join $a [if {[llength $v] > 1} {set b} else {format %s " "}]]] }
                dictget - dictexists {
                    set cur [lindex $typed 0]
                    foreach k [lrange $v 1 end] {
                        set has [expr {[lindex $cur 1] eq "object" ? [dict exists [lindex $cur 2] $k] : 0}]
                        if {!$has} {
                            if {$op eq "dictexists"} { return [list $T int 0] }
                            error "key \"$k\" not known in dictionary"
                        }
                        set cur [dict get [lindex $cur 2] $k]
                    }
                    return [expr {$op eq "dictexists" ? [list $T int 1] : $cur}]
                }
                jstr { return [::lyn::json::jstr $a] }
                jint { return [::lyn::json::jint $a] }
                jdouble { return [::lyn::json::jdouble $a] }
                jbool { return [::lyn::json::jbool $a] }
                jnull { return [::lyn::json::jnull] }
                jval { return [::lyn::compiler::_to_jval [if {[lindex $typed 0 1] eq "string"} {set a} else {lindex $typed 0}]] }
                list { return [list $T array $typed] }
                jarr { return [list $T array [lindex $typed 0 2]] }
                obj {
                    set d [dict create]
                    for {set k 0} {$k < [llength $v]} {incr k 2} { dict set d [lindex $v $k] [lindex $typed [expr {$k + 1}]] }
                    return [list $T object $d]
                }
                default { error "'$op' isn't worked out here" }
            }
        } err]
        if {$rc == 2} { return [expr {$counts ? [whole $err] : $err}] }
        if {$rc} { fail [lindex $sc 0] $at $err }
        return [num $r]
    }

    proc tcl_true {v} {
        set x [plain $v]
        return [expr {$x ? 1 : 0}]
    }

    # ------------------------------------------------------------------ markup

    # HTML is kept as {text shape}: nothing, one (a single element), or many (text, several nodes, or the
    # root of a component with state, which the browser puts in an element of its own)
    proc join_html {list} {
        set text ""
        set shape nothing
        foreach h $list {
            append text [lindex $h 0]
            if {[lindex $h 1] ne "nothing"} { set shape [expr {$shape eq "nothing" ? [lindex $h 1] : "many"}] }
        }
        return [list $text $shape]
    }

    # What a value shows as content
    proc content {v} {
        set p [lindex $v 2]
        switch -- [lindex $v 1] {
            null - undefined - bool - short { return [list "" nothing] }
            html { return $p }
            array {
                set out [list]
                foreach it $p { lappend out [content $it] }
                return [join_html $out]
            }
            object {
                set out [list]
                foreach {k it} $p { lappend out [content $it] }
                return [join_html $out]
            }
            function - builtin { return [list "" nothing] }
        }
        return [list [::lyn::html::escape [shown $v]] many]
    }

    proc node_value {node sc} {
        foreach {text shape} [render $node $sc] {}
        return [html_value $text $shape]
    }

    # A node may carry what the compiler numbered for the browser: block (markup it renders again), slot (a
    # text) and el (an element with handlers or changing attributes)
    proc render {node sc} {
        variable reactive
        if {[dict exists $node block]} {
            set k [dict get $node block]
            dict unset node block
            set saved $reactive
            set reactive 1
            foreach {text _} [render $node $sc] {}
            set reactive $saved
            return [list [::lyn::component::reactive_block $k $text] many]
        }
        set kind [dict get $node kind]
        if {$kind eq "text"} {
            return [list [::lyn::html::escape [::lyn::compiler::_decode_jsx_text [dict get $node value]]] many]
        }
        if {$kind eq "expr"} {
            set v [ev [dict get $node js] $sc]
            if {[dict exists $node slot]} {
                return [list [::lyn::component::reactive_text [dict get $node slot] [::lyn::json::jstr [shown $v]]] many]
            }
            return [content $v]
        }
        if {$kind eq "fragment"} {
            set out [list]
            foreach ch [dict get $node children] { lappend out [render $ch $sc] }
            return [join_html $out]
        }
        set tag [dict get $node tag]
        foreach a [dict get $node attrs] {
            if {[dict get $a name] eq "permission" && ![permitted $a $sc]} { return [list "" nothing] }
        }
        if {[regexp {^[A-Z]} $tag]} { return [component $node $sc] }
        return [list [element $node $sc [attributes $node $sc]] one]
    }

    proc permitted {a sc} {
        set need [if {[dict get $a kind] eq "expr"} {str [ev [dict get $a js] $sc]} else {dict get $a value}]
        return [::lyn::permissions::allowed $need]
    }

    # An element with its content; `attrs` is the text of its attributes
    proc element {node sc attrs {inner ""} {hasInner 0}} {
        variable select_values
        set tag [dict get $node tag]
        set lower [string tolower $tag]
        if {$lower in $::lyn::jsx::void_tags} { return "<$tag$attrs>" }
        if {!$hasInner} {
            set pushed 0
            foreach a [dict get $node attrs] {
                set name [dict get $a name]
                if {$name eq "html"} {
                    set v [attr_value $a $sc]
                    return "<$tag$attrs data-pe-html=\"\">[if {[lindex $v 1] in {null undefined} || $v eq [::lyn::json::jbool 0]} {} else {shown $v}]</$tag>"
                }
                if {$name eq "value" && $lower eq "textarea"} {
                    set text [shown [attr_value $a $sc]]
                    # (a browser leaves out the first line break after <textarea>)
                    return "<$tag$attrs>[expr {[string index $text 0] in [list \n \r] ? "\n" : ""}][::lyn::html::escape $text]</$tag>"
                }
                if {$name eq "value" && $lower eq "select"} {
                    lappend select_values [shown [attr_value $a $sc]]
                    set pushed 1
                }
            }
            set inner ""
            foreach ch [dict get $node children] { append inner [lindex [render $ch $sc] 0] }
            if {$pushed} { set select_values [lrange $select_values 0 end-1] }
            if {$lower eq "option" && [llength $select_values] > 0} {
                set own ""
                set has 0
                foreach a [dict get $node attrs] { if {[dict get $a name] eq "value"} { set has 1; set own [shown [attr_value $a $sc]] } }
                if {!$has} { set own [string trim [::lyn::html::unescape $inner]] }
                if {$own eq [lindex $select_values end]} { append attrs " selected" }
            }
        }
        return "<$tag$attrs>$inner</$tag>"
    }

    proc attr_value {a sc} {
        switch -- [dict get $a kind] {
            bool { return [::lyn::json::jbool 1] }
            string { return [::lyn::json::jstr [::lyn::compiler::_decode_jsx_text [dict get $a value]]] }
        }
        return [ev [dict get $a js] $sc]
    }

    proc attributes {node sc} {
        set out [expr {[dict exists $node el] ? " data-pe-e=\"[dict get $node el]\"" : ""}]
        set lower [string tolower [dict get $node tag]]
        foreach a [dict get $node attrs] {
            set name [dict get $a name]
            if {$name in {permission key html}} { continue }
            if {[string match -nocase on* $name]} { continue }
            if {$name eq "value" && $lower in {textarea select}} { continue }
            append out [::lyn::html::attribute $name [attr_value $a $sc]]
        }
        return $out
    }

    # <Name ...>...</Name>
    proc component {node sc} {
        variable reactive
        set name [dict get $node tag]
        set props [dict create]
        foreach a [dict get $node attrs] {
            if {[dict get $a name] in {key permission}} { continue }
            if {[dict get $a kind] eq "expr" && [string match {on[A-Z]*} [dict get $a name]]} { continue }
            dict set props [dict get $a name] [attr_value $a $sc]
        }
        if {[llength [dict get $node children]] > 0} {
            set parts [list]
            foreach ch [dict get $node children] { lappend parts [render $ch $sc] }
            dict set props children [html_value {*}[join_html $parts]]
        }
        if {$reactive} { return [::lyn::compiler::render_inside $name $props [::lyn::sent::steady_props $node $sc] [list needs [lindex $sc 0] [dict get $node pos]]] }
        return [list [::lyn::component::render_component $name $props] many]
    }

    # What a component returns: {html shape}
    proc tree {items inst} {
        foreach it $items {
            switch -- [lindex $it 0] {
                mark { return [render [lindex $it 1] [list $inst [lindex $it 2]]] }
                value { return [content [ev [lindex $it 1] [list $inst [lindex $it 2]]]] }
                none { return [list "" nothing] }
                if {
                    foreach {_ cond map then else} $it {}
                    set r [tree [expr {[tcl_true [ev $cond [list $inst $map]]] ? $then : $else}] $inst]
                    if {$r ne ""} { return $r }
                }
                srv {
                    foreach {_ key branches} $it {}
                    variable I
                    if {![dict exists $I($inst,vals) $key]} { continue }
                    set r [tree [lindex $branches [lindex [dict get $I($inst,vals) $key] 2]] $inst]
                    if {$r ne ""} { return $r }
                }
            }
        }
        return ""
    }
}
