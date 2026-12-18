# lib/lyn/flow.tcl — Reads the Tcl lines of a component: its commands with their places in the file, and
# what the browser has to work out itself (conditions and values that read state) as a tree like those of js.tcl.
#
# Items of a body:
#   decl pos name kind words raw      set x [state 1]  (kind: state context live prop derived)
#   set pos name word raw             set x ...
#   mut pos command name words raw    append x ..., incr x ..., lappend x ...
#   if pos branches raw               branches: {cond items}; cond is a range, "" for else
#   ret pos node                      return (<markup>)
#   retnone pos | rettext pos word    return, return "text"
#   fn pos name params body           fn name {params} {JavaScript}
#   page pos kind tree                Page::head_reactive {JavaScript}
#   cmd pos words raw                 any other command
# A word or a condition is the range {first last}: its text is [string range $src $first $last].

namespace eval ::lyn::flow {
    variable decl_kinds {state context live prop derived}

    proc _fail {at msg} { ::lyn::js::fail $at $msg }

    proc text {range} {
        return [string range $::lyn::js::src [lindex $range 0] [lindex $range 1]]
    }

    # ------------------------------------------------------------------ words and commands

    # The offset after the brace that closes the one at `at`, as Tcl counts them
    proc skip_braces {at} {
        upvar #0 ::lyn::js::src s
        set depth 1
        set i [expr {$at + 1}]
        while {[regexp -start $i -indices {[\u007b\u007d\\]} $s m]} {
            set j [lindex $m 0]
            switch -- [string index $s $j] {
                "\\" { set i [expr {$j + 2}]; continue }
                "\u007b" { incr depth }
                default { incr depth -1 }
            }
            set i [expr {$j + 1}]
            if {$depth == 0} { return $i }
        }
        _fail $at "This brace is never closed"
    }

    proc _skip_quotes {at} {
        upvar #0 ::lyn::js::src s
        set i [expr {$at + 1}]
        while {[regexp -start $i -indices {["\\\[]} $s m]} {
            set j [lindex $m 0]
            switch -- [string index $s $j] {
                "\\" { set i [expr {$j + 2}] }
                "\[" { set i [_skip_brackets $j] }
                default { return [expr {$j + 1}] }
            }
        }
        _fail $at "This quote is never closed"
    }

    proc _skip_brackets {at} {
        upvar #0 ::lyn::js::src s
        set i [expr {$at + 1}]
        while {1} {
            regexp -start $i -indices {\A(?:[\s;]|\\\n)*} $s m
            if {[lindex $m 1] >= $i} { set i [expr {[lindex $m 1] + 1}] }
            set ch [string index $s $i]
            if {$ch eq ""} { _fail $at "This bracket is never closed" }
            if {$ch eq "\]"} { return [expr {$i + 1}] }
            set i [skip_word $i 1]
        }
    }

    # The offset after the word at i. A bare word ends at a brace or bracket that closes something around it.
    proc skip_word {i {inBrackets 0}} {
        upvar #0 ::lyn::js::src s
        if {[regexp -start $i {\A\u007b\*\u007d(?=[^\s;])} $s]} { incr i 3 }
        set ch [string index $s $i]
        if {$ch eq "\u007b"} { return [skip_braces $i] }
        if {$ch eq "\""} { return [_skip_quotes $i] }
        set start $i
        while {1} {
            if {[regexp -start $i -indices {\A[^\s;\[\]\\\u007b\u007d]+} $s m]} { set i [expr {[lindex $m 1] + 1}] }
            set ch [string index $s $i]
            switch -- $ch {
                "\\" {
                    if {[string index $s [expr {$i + 1}]] eq "\n"} { return $i }
                    incr i 2
                }
                "\[" { set i [_skip_brackets $i] }
                "\u007b" { set i [skip_braces $i] }
                "\]" {
                    if {$inBrackets} { return $i }
                    incr i
                }
                default {
                    if {$i == $start} { _fail $i "Unexpected '$ch'" }
                    return $i
                }
            }
        }
    }

    # The words of the command at i, and the offset after it
    proc command {i {inBrackets 0}} {
        upvar #0 ::lyn::js::src s
        set words [list]
        while {1} {
            regexp -start $i -indices {\A(?:[ \t\r]|\\\n)*} $s m
            if {[lindex $m 1] >= $i} { set i [expr {[lindex $m 1] + 1}] }
            set ch [string index $s $i]
            if {$ch eq "" || $ch eq "\n" || $ch eq ";" || $ch eq "\u007d" || ($inBrackets && $ch eq "\]")} { break }
            set e [skip_word $i $inBrackets]
            lappend words [list $i [expr {$e - 1}]]
            set i $e
        }
        return [list $words $i]
    }

    proc _skip_space {i} {
        upvar #0 ::lyn::js::src s
        while {1} {
            regexp -start $i -indices {\A(?:[\s;]|\\\n)*} $s m
            if {[lindex $m 1] >= $i} { set i [expr {[lindex $m 1] + 1}] }
            if {[string index $s $i] ne "#"} { return $i }
            regexp -start $i -indices {\A(?:[^\n\\]|\\.)*} $s m
            set i [expr {[lindex $m 1] + 1}]
        }
    }

    # ------------------------------------------------------------------ the items of a body

    # Items from offset i to the closing brace of the body: {items end}
    proc items {i openAt {depth 0}} {
        upvar #0 ::lyn::js::src s
        variable decl_kinds
        set out [list]
        while {1} {
            set i [_skip_space $i]
            set ch [string index $s $i]
            if {$ch eq ""} { _fail $openAt "This brace is never closed" }
            if {$ch eq "\u007d"} { return [list $out [expr {$i + 1}]] }

            if {[regexp -start $i -indices {\Areturn\s*\(\s*} $s m] && [string index $s [expr {[lindex $m 1] + 1}]] eq "<"} {
                set node [::lyn::jsx::element [expr {[lindex $m 1] + 1}]]
                ::lyn::js::next
                if {![::lyn::js::is )]} {
                    if {[::lyn::js::is <]} { _fail $::lyn::js::S "return (...) takes one element: put them in <>...</>" }
                    _fail $::lyn::js::S "Expected ')' after the markup but found [::lyn::js::shown]"
                }
                lappend out [list ret $i $node]
                set i $::lyn::js::pos
                continue
            }
            if {[regexp -start $i {\Afn[ \t]+([A-Za-z_][A-Za-z0-9_]*)[ \t]*(?=\u007b)} $s all name]} {
                if {$depth} { _fail $i "fn $name must stand at the top of the component" }
                set p [expr {$i + [string length $all]}]
                set pEnd [skip_braces $p]
                set params [list]
                foreach w [string map {, " "} [string range $s [expr {$p + 1}] [expr {$pEnd - 2}]]] {
                    if {![regexp {^\$?([A-Za-z_][A-Za-z0-9_]*)$} $w -> w]} { _fail $p "'$w' isn't a parameter name" }
                    lappend params $w
                }
                regexp -start $pEnd -indices {\A\s*} $s m
                set b [expr {[lindex $m 1] >= $pEnd ? [lindex $m 1] + 1 : $pEnd}]
                if {[string index $s $b] ne "\u007b"} { _fail $b "fn $name needs a body in braces" }
                set ::lyn::js::pos [expr {$b + 1}]
                ::lyn::js::next
                set body [::lyn::js::statements]
                if {![::lyn::js::is "\u007d"]} { _fail $b "The body of fn $name is never closed" }
                set end $::lyn::js::pos
                foreach {ln col} [::lyn::js::line_col $b] {}
                ::lyn::jsx::validate_expr_security [string range $s $b $end] $::lyn::js::file $ln $col 0
                lappend out [list fn $i $name $params $body]
                set i $end
                continue
            }
            if {[regexp -start $i {\APage::(head|title)_reactive\s+(?=\u007b)} $s all kind]} {
                set ::lyn::js::pos [expr {$i + [string length $all] + 1}]
                ::lyn::js::next
                set e [::lyn::js::expression]
                if {![::lyn::js::is "\u007d"]} { _fail $::lyn::js::S "Expected '\u007d' but found [::lyn::js::shown]" }
                lappend out [list page $i $kind $e]
                set i $::lyn::js::pos
                continue
            }
            if {[regexp -start $i {\Aif(?=[\s\u007b])} $s]} {
                foreach {item i} [_if $i $depth] {}
                lappend out $item
                continue
            }

            set at $i
            foreach {words i} [command $i] {}
            set raw [string range $s $at [expr {$i - 1}]]
            set name [text [lindex $words 0]]
            set target [expr {[llength $words] > 1 ? [text [lindex $words 1]] : ""}]
            set plain [regexp {^[A-Za-z_][A-Za-z0-9_]*$} $target]
            switch -- $name {
                return {
                    if {[llength $words] == 1 || $target in {"" "\"\"" "\u007b\u007d" null}} {
                        lappend out [list retnone $at]
                    } elseif {[llength $words] == 2} {
                        if {[string index $target 0] eq "("} {
                            _fail $at "return ( must be followed by markup: return (<div>...</div>)"
                        }
                        lappend out [list rettext $at [lindex $words 1]]
                    } else {
                        _fail $at "A component returns markup: return (<div>...</div>)"
                    }
                    continue
                }
                set {
                    if {[llength $words] == 3 && $plain} {
                        set w [lindex $words 2]
                        if {[string index $s [lindex $w 0]] eq "\[" && [_skip_brackets [lindex $w 0]] == [lindex $w 1] + 1} {
                            foreach {inner _} [command [expr {[lindex $w 0] + 1}] 1] {}
                            set kind [text [lindex $inner 0]]
                            if {$kind in $decl_kinds} {
                                if {$depth} {
                                    _fail $at "$target: \[$kind ...\] must stand at the top of the component, not in a branch"
                                }
                                lappend out [list decl $at $target $kind [lrange $inner 1 end] $raw]
                                continue
                            }
                        }
                        lappend out [list set $at $target $w $raw]
                        continue
                    }
                }
                append - incr - lappend {
                    if {[llength $words] >= 2 && $plain} {
                        lappend out [list mut $at $name $target [lrange $words 2 end] $raw]
                        continue
                    }
                }
            }
            if {[regexp {\[\s*(state|context|live|derived)\s} $raw -> kind] && [regexp "set\\s+\[A-Za-z0-9_\]+\\s+\\\[$kind\\s" $raw]} {
                _fail $at "\[$kind ...\] must stand at the top of the component: set name \[$kind ...\]"
            }
            if {[regexp -indices {(?:^|[\s;\u007b])(return\s*\(\s*<)} $raw _ m]} {
                _fail [expr {$at + [lindex $m 0]}] "Markup can be returned at the top of the component or in an if, not inside $name"
            }
            lappend out [list cmd $at $words $raw]
        }
    }

    proc _if {at depth} {
        upvar #0 ::lyn::js::src s
        set i [expr {$at + 2}]
        set branches [list]
        set needCond 1
        while {1} {
            if {$needCond} {
                set i [_gap $i]
                set e [skip_word $i]
                set cond [list $i [expr {$e - 1}]]
                set i [_gap $e]
                if {[regexp -start $i {\Athen(?=[\s\u007b])} $s]} { set i [_gap [expr {$i + 4}]] }
            } else {
                set cond ""
            }
            if {[string index $s $i] ne "\u007b"} { _fail $i "Expected '\u007b' after the condition of if" }
            foreach {items end} [items [expr {$i + 1}] $i [expr {$depth + 1}]] {}
            lappend branches [list $cond $items]
            if {$cond eq ""} { set i $end; break }
            set j [_gap $end]
            if {[regexp -start $j {\Aelseif(?=[\s\u007b])} $s]} {
                set i [expr {$j + 6}]
            } elseif {[regexp -start $j {\Aelse(?=[\s\u007b])} $s]} {
                set i [_gap [expr {$j + 4}]]
                set needCond 0
            } else {
                set i $end
                break
            }
        }
        return [list [list if $at $branches [string range $s $at [expr {$i - 1}]]] $i]
    }

    # Space inside a command: a line only goes on after a backslash
    proc _gap {i} {
        upvar #0 ::lyn::js::src s
        regexp -start $i -indices {\A(?:[ \t\r]|\\\n)*} $s m
        return [expr {[lindex $m 1] >= $i ? [lindex $m 1] + 1 : $i}]
    }

    # ------------------------------------------------------------------ Tcl as a tree

    proc _no {at what} {
        return -code error -errorcode [list LYN_SERVER_ONLY $at $what] $what
    }

    # The value of a word
    proc word {range} {
        upvar #0 ::lyn::js::src s
        foreach {a b} $range {}
        set ch [string index $s $a]
        if {$ch eq "\u007b" && [string index $s $b] eq "\u007d"} {
            return [list str $a [string range $s [expr {$a + 1}] [expr {$b - 1}]]]
        }
        if {$ch eq "\"" && $b > $a} { return [_subst [expr {$a + 1}] [expr {$b - 1}]] }
        return [_subst $a $b]
    }

    proc _subst {a b} {
        upvar #0 ::lyn::js::src s
        set parts [list]
        set lit ""
        set i $a
        while {$i <= $b} {
            if {[regexp -start $i -indices {[$\\\[]} $s m] && [lindex $m 0] <= $b} { set j [lindex $m 0] } else { set j [expr {$b + 1}] }
            append lit [string range $s $i [expr {$j - 1}]]
            if {$j > $b} { break }
            switch -- [string index $s $j] {
                "\\" {
                    append lit [subst -nocommands -novariables [string range $s $j [expr {$j + 1}]]]
                    set i [expr {$j + 2}]
                }
                "\[" {
                    if {$lit ne ""} { lappend parts [list str $i $lit]; set lit "" }
                    set e [_skip_brackets $j]
                    lappend parts [_call [expr {$j + 1}] $j]
                    set i $e
                }
                default {
                    set v [_variable $j]
                    if {$v eq ""} { append lit "\$"; set i [expr {$j + 1}]; continue }
                    if {$lit ne ""} { lappend parts [list str $i $lit]; set lit "" }
                    lappend parts [lindex $v 0]
                    set i [lindex $v 1]
                }
            }
        }
        if {$lit ne "" || [llength $parts] == 0} { lappend parts [list str $a $lit] }
        if {[llength $parts] == 1} { return [lindex $parts 0] }
        return [list tcl $a cat $parts]
    }

    # The variable at offset j: {node end}, "" when the dollar is only text
    proc _variable {j} {
        upvar #0 ::lyn::js::src s
        if {[regexp -start $j {\A\$\u007b([^\u007d]*)\u007d} $s all name]} {
            return [list [list id $j $name 1] [expr {$j + [string length $all]}]]
        }
        if {![regexp -start $j {\A\$((?:::)?[A-Za-z0-9_]+(?:::[A-Za-z0-9_]+)*)(\(?)} $s all name paren]} { return "" }
        if {$paren ne ""} { _no $j "the array element \$$name\(...)" }
        if {[string first :: $name] >= 0} { _no $j "the variable \$$name" }
        return [list [list id $j $name 1] [expr {$j + [string length $all]}]]
    }

    # The command in brackets that starts at i; `at` is its bracket
    proc _call {i at} {
        upvar #0 ::lyn::js::src s
        set i [_skip_space $i]
        foreach {words e} [command $i 1] {}
        if {[string index $s [_skip_space $e]] ne "\]"} { _no $at "several commands in brackets" }
        set name [text [lindex $words 0]]
        set args [lrange $words 1 end]
        set n [llength $args]
        switch -- $name {
            expr {
                if {$n == 0} { _no $at "\[expr\] without an expression" }
                return [expression [list [lindex $args 0 0] [lindex $args end 1]]]
            }
            jstr - jint - jdouble - jbool - jnull - jarr - jobj - obj - list {
                if {$name in {jarr jobj} && $n == 1 && [text [lindex $args 0]] in {"\u007b\u007d" "\[list\]" "\[dict create\]" "\"\""}} {
                    return [list tcl $at [expr {$name eq "jarr" ? "list" : "obj"}] [list]]
                }
                if {$name eq "jobj"} { _no $at "\[jobj ...\]" }
                set out [list]
                foreach a $args { lappend out [word $a] }
                return [list tcl $at $name $out]
            }
            string {
                set sub [text [lindex $args 0]]
                set ok [dict create length 1 trim 1 trimleft 1 trimright 1 tolower 1 toupper 1 totitle 1 first 2 last 2 index 2 range 3 match 2 equal 2 compare 2 repeat 2 reverse 1]
                if {![dict exists $ok $sub] || $n - 1 != [dict get $ok $sub]} { _no $at "\[string $sub ...\]" }
                set out [list]
                foreach a [lrange $args 1 end] { lappend out [word $a] }
                return [list tcl $at $sub $out]
            }
            llength - join - lindex {
                if {$n < 1 || $n > 2 || ($name eq "llength" && $n != 1)} { _no $at "\[$name ...\]" }
                set out [list]
                foreach a $args { lappend out [word $a] }
                if {$name eq "lindex" && $n == 1} { return [lindex $out 0] }
                return [list tcl $at $name $out]
            }
            dict {
                set sub [text [lindex $args 0]]
                if {$sub ni {get exists} || $n < 3} { _no $at "\[dict $sub ...\]" }
                set out [list]
                foreach a [lrange $args 1 end] { lappend out [word $a] }
                return [list tcl $at dict$sub $out]
            }
        }
        _no $at "\[$name ...\]"
    }

    # ------------------------------------------------------------------ Tcl expressions

    variable ops [dict create || 1 && 2 | 3 ^ 4 & 5 in 6 ni 6 eq 7 ne 7 == 8 != 8 < 9 > 9 <= 9 >= 9 << 10 >> 10 + 11 - 11 * 12 / 12 % 12 ** 13]
    variable functions {abs int round double max min floor ceil sqrt bool fmod wide pow}
    variable X 0   ;# reading position, and the last offset of the expression
    variable XE 0

    proc expression {range} {
        variable X; variable XE
        upvar #0 ::lyn::js::src s
        foreach {a b} $range {}
        if {[string index $s $a] eq "\u007b" && [string index $s $b] eq "\u007d" && [skip_braces $a] == $b + 1} { incr a; incr b -1 }
        set saved [list $X $XE]
        set X $a
        set XE $b
        set rc [catch {
            set e [_ternary]
            _ws
            if {$X <= $XE} { _fail $X "Can't read this part of the expression: [string range $s $X $XE]" }
            set e
        } res opts]
        foreach {X XE} $saved {}
        return -options $opts $res
    }

    proc _ws {} {
        variable X
        upvar #0 ::lyn::js::src s
        regexp -start $X -indices {\A(?:\s|\\\n)*} $s m
        if {[lindex $m 1] >= $X} { set X [expr {[lindex $m 1] + 1}] }
    }

    proc _op {} {
        variable X; variable XE
        upvar #0 ::lyn::js::src s
        _ws
        if {$X > $XE} { return "" }
        if {[regexp -start $X {\A(?:\|\||&&|==|!=|<=|>=|<<|>>|\*\*|[|^&<>+\-*/%?:]|(?:eq|ne|in|ni)(?![A-Za-z0-9_]))} $s op]} { return $op }
        return ""
    }

    proc _ternary {} {
        variable X
        set at $X
        set c [_binary 0]
        if {[_op] ne "?"} { return $c }
        incr X
        set a [_ternary]
        if {[_op] ne ":"} { _fail $X "Expected ':' in the expression" }
        incr X
        return [list tcl $at cond [list $c $a [_ternary]]]
    }

    proc _binary {min} {
        variable X; variable ops
        _ws
        set at $X
        set left [_unary]
        while {1} {
            set op [_op]
            if {$op eq "" || ![dict exists $ops $op]} { return $left }
            set p [dict get $ops $op]
            if {$p <= $min} { return $left }
            incr X [string length $op]
            set right [_binary [expr {$op eq "**" ? $p - 1 : $p}]]
            if {$op eq "/" && ([_floats $left] || [_floats $right])} { set op fdiv }
            set left [list tcl $at $op [list $left $right]]
        }
    }

    # Whether a tree is a number with a fraction for certain: dividing by one isn't integer division
    proc _floats {e} {
        if {[lindex $e 0] eq "num"} { return [regexp {[.e]} [lindex $e 2]] }
        if {[lindex $e 0] ne "tcl"} { return 0 }
        set op [lindex $e 2]
        if {$op in {double sqrt floor ceil fmod pow fdiv}} { return 1 }
        if {$op in {+ - * ** neg pos abs}} { foreach a [lindex $e 3] { if {[_floats $a]} { return 1 } } }
        return 0
    }

    proc _unary {} {
        variable X; variable XE; variable functions
        upvar #0 ::lyn::js::src s
        _ws
        if {$X > $XE} { _fail $XE "The expression ends too early" }
        set at $X
        set ch [string index $s $X]
        switch -- $ch {
            ! - - - + - ~ {
                incr X
                return [list tcl $at [dict get {! not - neg + pos ~ inv} $ch] [list [_unary]]]
            }
            ( {
                incr X
                set e [_ternary]
                _ws
                if {[string index $s $X] ne ")"} { _fail $X "Expected ')' in the expression" }
                incr X
                return $e
            }
            "\[" {
                set e [_skip_brackets $X]
                set X $e
                return [_call [expr {$at + 1}] $at]
            }
            "\"" {
                set X [_skip_quotes $X]
                return [word [list $at [expr {$X - 1}]]]
            }
            "\u007b" {
                set X [skip_braces $X]
                return [word [list $at [expr {$X - 1}]]]
            }
            "\$" {
                set v [_variable $X]
                if {$v eq ""} { _fail $X "Expected a variable name after \$" }
                set X [lindex $v 1]
                return [lindex $v 0]
            }
        }
        if {[regexp -start $X {\A(?:0[xX][0-9a-fA-F]+|(?:[0-9]+\.?[0-9]*|\.[0-9]+)(?:[eE][+-]?[0-9]+)?)} $s num]} {
            incr X [string length $num]
            return [list num $at [expr {$num}]]
        }
        if {[regexp -start $X {\A([a-z][a-z0-9]*)\s*\(} $s all name]} {
            if {$name ni $functions} { _no $at "$name\(...)" }
            incr X [string length $all]
            set args [list]
            while {1} {
                _ws
                if {[string index $s $X] eq ")"} { incr X; break }
                lappend args [_ternary]
                _ws
                if {[string index $s $X] eq ","} { incr X }
                if {$X > $XE} { _fail $at "Expected ')' in the expression" }
            }
            return [list tcl $at $name $args]
        }
        if {[regexp -start $X {\A(true|false|yes|no|on|off)(?![A-Za-z0-9_])} $s all]} {
            incr X [string length $all]
            return [list num $at [expr {$all in {true yes on} ? 1 : 0}]]
        }
        _fail $X "Can't read this part of the expression: [string range $s $X $XE]"
    }

    # ------------------------------------------------------------------ what Tcl code uses

    # The commands that a piece of Tcl code calls, with their places: {name offset} ...
    proc commands {range} {
        upvar #0 ::lyn::js::src s
        foreach {i b} $range {}
        set out [list]
        while {1} {
            set i [_skip_space $i]
            if {$i > $b} { break }
            if {[string index $s $i] in {\] \u007d}} { incr i; continue }
            foreach {words e} [command $i] {}
            if {[llength $words] == 0} { break }
            lappend out {*}[_command_uses $words]
            set i [expr {$e > $i ? $e : $i + 1}]
        }
        return $out
    }

    proc _command_uses {words} {
        set name [text [lindex $words 0]]
        set out [list]
        if {[regexp {^[A-Za-z_:][A-Za-z0-9_:]*$} $name]} { lappend out [list $name [lindex $words 0 0]] }
        set code [list]
        set exprs [list]
        switch -- $name {
            if {
                set k 1
                set n [llength $words]
                while {$k < $n} {
                    set t [text [lindex $words $k]]
                    if {$t in {else then}} { incr k; if {$t eq "else"} { lappend code $k; incr k }; continue }
                    if {$t eq "elseif"} { incr k; lappend exprs $k; incr k; continue }
                    if {$k == 1} { lappend exprs $k } else { lappend code $k }
                    incr k
                }
            }
            while { lappend exprs 1; lappend code 2 }
            for { lappend code 1 3 4; lappend exprs 2 }
            foreach { lappend code [expr {[llength $words] - 1}] }
            catch { lappend code 1 }
            expr { for {set k 1} {$k < [llength $words]} {incr k} { lappend exprs $k } }
            dict { if {[text [lindex $words 1]] in {for with update map}} { lappend code [expr {[llength $words] - 1}] } }
        }
        for {set k 0} {$k < [llength $words]} {incr k} {
            set w [lindex $words $k]
            set braced [expr {[string index $::lyn::js::src [lindex $w 0]] eq "\u007b"}]
            if {$braced && $k in $code} {
                lappend out {*}[commands [list [expr {[lindex $w 0] + 1}] [expr {[lindex $w 1] - 1}]]]
            } elseif {!$braced || $k in $exprs} {
                lappend out {*}[_bracket_uses $w]
            }
        }
        return $out
    }

    proc _bracket_uses {range} {
        upvar #0 ::lyn::js::src s
        foreach {i b} $range {}
        set out [list]
        while {[regexp -start $i -indices {[\\\[]} $s m] && [lindex $m 0] <= $b} {
            set j [lindex $m 0]
            if {[string index $s $j] eq "\\"} { set i [expr {$j + 2}]; continue }
            set e [_skip_brackets $j]
            set k [expr {$j + 1}]
            while {1} {
                set k [_skip_space $k]
                if {$k >= $e - 1} { break }
                foreach {words k2} [command $k 1] {}
                if {[llength $words] == 0} { break }
                lappend out {*}[_command_uses $words]
                set k $k2
            }
            set i $e
        }
        return $out
    }

    # The variables that a piece of Tcl code reads ({name offset} ...), in braces too
    proc variables {range} {
        upvar #0 ::lyn::js::src s
        foreach {i b} $range {}
        set out [list]
        while {[regexp -start $i -indices {\$(?:([A-Za-z_][A-Za-z0-9_]*)(?!::|[A-Za-z0-9_])|\u007b([A-Za-z_][A-Za-z0-9_]*)\u007d)} $s m n1 n2] && [lindex $m 0] <= $b} {
            set i [expr {[lindex $m 1] + 1}]
            set k [expr {[lindex $m 0] - 1}]
            set slashes 0
            while {$k >= 0 && [string index $s $k] eq "\\"} { incr slashes; incr k -1 }
            if {$slashes % 2} { continue }
            set r [expr {[lindex $n1 0] >= 0 ? $n1 : $n2}]
            lappend out [list [string range $s [lindex $r 0] [lindex $r 1]] [lindex $m 0]]
        }
        return $out
    }
}
