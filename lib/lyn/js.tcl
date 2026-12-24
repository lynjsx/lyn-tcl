# lib/lyn/js.tcl — Parser for what stands inside { } in markup and in `fn` bodies: JavaScript with `$name`
# for state, props and prelude variables, and with markup as a value. One tree serves both sides: the compiler
# writes it as JavaScript for the browser, and the server works it out itself for the first HTML.
#
# A node is the list {type position ...}. Types:
#   num value | str text | tpl strings exprs | regex source flags | id name dollar | this
#   arr items | obj props | fn params body isExpr async (function name: it isn't an arrow, and has its own this) | un op a | pre op a | post op a
#   bin op a b | log op a b | cond a b c | assign op target value | seq items | spread a
#   mem object name optional | idx object key optional | call fn args optional | new fn args | chain a | await a
#   jsx node
# Statements: var kind decls | expr a | if a b c | for init test step body | forof kind pattern a body
#   forin kind pattern a body | while a body | dowhile body a | return a | throw a | try block param handler final
#   block items | break | continue | empty | func name params body async | switch a cases
# Patterns: {id pos name} | {objpat pos {{key pattern default} ...} rest} | {arrpat pos {{pattern default} ...} rest}

namespace eval ::lyn::js {
    variable src ""
    variable n 0
    variable pos 0        ;# end of the current token
    variable file ""
    variable line0 1
    variable T ""         ;# type of the current token: id num str punct tpl eof
    variable V ""
    variable S 0          ;# its start
    variable NL 0         ;# a line break stands before it
    variable LB "\u007b"
    variable RB "\u007d"
    variable stack [list]

    variable prec [dict create ?? 1 || 2 && 3 | 4 ^ 5 & 6 == 7 != 7 === 7 !== 7 \
        < 8 > 8 <= 8 >= 8 instanceof 8 in 8 << 9 >> 9 >>> 9 + 10 - 10 * 11 / 11 % 11 ** 12]

    proc line_col {offset} {
        variable src; variable line0
        set before [string range $src 0 [expr {$offset - 1}]]
        set line [expr {[regexp -all "\n" $before] + $line0}]
        set col [expr {$offset - [string last "\n" $before]}]
        return [list $line $col]
    }

    proc fail {offset msg} {
        variable file
        foreach {line col} [line_col $offset] {}
        ::lyn::jsx::_err $file $line $col $msg
    }

    # Parsing starts inside a text whose positions count from its beginning
    proc open {text at fileName {firstLine 1}} {
        variable src; variable n; variable pos; variable file; variable line0; variable stack
        variable T; variable V; variable S; variable NL
        lappend stack [list $src $n $pos $file $line0 $T $V $S $NL]
        set src $text
        set n [string length $text]
        set pos $at
        set file $fileName
        set line0 $firstLine
    }

    proc close {} {
        variable src; variable n; variable pos; variable file; variable line0; variable stack
        variable T; variable V; variable S; variable NL
        foreach {src n pos file line0 T V S NL} [lindex $stack end] {}
        set stack [lrange $stack 0 end-1]
    }

    proc reset {} {
        variable stack
        set stack [list]
    }

    # ------------------------------------------------------------------ tokens

    proc next {} {
        variable src; variable n; variable pos
        variable T; variable V; variable S; variable NL
        set NL 0
        if {[regexp -start $pos -indices {\A(?:\s+|//[^\n]*|/\*(?:[^*]|\*+[^*/])*\*+/)+} $src m]} {
            if {[string first "\n" [string range $src [lindex $m 0] [lindex $m 1]]] >= 0} { set NL 1 }
            set pos [expr {[lindex $m 1] + 1}]
        }
        set S $pos
        if {$pos >= $n} { set T eof; set V ""; return }
        set ch [string index $src $pos]
        if {[regexp -start $pos {\A\$?[[:alpha:]_](?:[[:alnum:]_])*(?:::[A-Za-z_][A-Za-z0-9_]*)*} $src V]} {
            set T id
        } elseif {[regexp -start $pos {\A(?:0[xX][0-9a-fA-F](?:_?[0-9a-fA-F])*|0[bB][01](?:_?[01])*|0[oO][0-7](?:_?[0-7])*|(?:[0-9](?:_?[0-9])*\.?(?:[0-9](?:_?[0-9])*)?|\.[0-9](?:_?[0-9])*)(?:[eE][+-]?[0-9]+)?)} $src V]} {
            set T num
        } elseif {$ch eq "\"" || $ch eq "'"} {
            if {$ch eq "'"} {
                set ok [regexp -start $pos {\A'(?:[^'\\\n]|\\.)*'} $src V]
            } else {
                set ok [regexp -start $pos {\A"(?:[^"\\\n]|\\.)*"} $src V]
            }
            if {!$ok} { fail $pos "Unterminated string" }
            set T str
        } elseif {$ch eq "`"} {
            set T tpl
            set V "`"
        } elseif {[regexp -start $pos {\A(?:>>>=|\.\.\.|===|!==|\*\*=|<<=|>>=|>>>|&&=|\|\|=|\?\?=|=>|==|!=|<=|>=|&&|\|\||\?\?|\?\.(?![0-9])|\+\+|--|\+=|-=|\*=|/=|%=|&=|\|=|\^=|<<|>>|\*\*|[\u007b\u007d()\[\];,<>+\-*/%&|^!~?:=.@#])} $src V]} {
            set T punct
        } else {
            fail $pos "Unexpected character '$ch'"
        }
        set pos [expr {$S + [string length $V]}]
    }

    proc is {value} {
        variable T; variable V
        return [expr {$T eq "punct" && $V eq $value}]
    }

    proc word {value} {
        variable T; variable V
        return [expr {$T eq "id" && $V eq $value}]
    }

    proc shown {} {
        variable T; variable V
        return [expr {$T eq "eof" ? "the end" : "'$V'"}]
    }

    proc expect {value} {
        variable S
        if {![is $value]} { fail $S "Expected '$value' but found [shown]" }
        next
    }

    proc take {value} {
        if {[is $value]} { next; return 1 }
        return 0
    }

    proc mark {} {
        variable pos; variable T; variable V; variable S; variable NL
        return [list $pos $T $V $S $NL]
    }

    proc back {m} {
        variable pos; variable T; variable V; variable S; variable NL
        foreach {pos T V S NL} $m {}
    }

    proc unescape {s} {
        if {[string first "\\" $s] < 0} { return $s }
        set out ""
        set i 0
        set n [string length $s]
        while {$i < $n} {
            set b [string first "\\" $s $i]
            if {$b < 0} { append out [string range $s $i end]; break }
            append out [string range $s $i [expr {$b - 1}]]
            set c [string index $s [expr {$b + 1}]]
            set i [expr {$b + 2}]
            switch -- $c {
                n { append out "\n" }
                t { append out "\t" }
                r { append out "\r" }
                b { append out "\b" }
                f { append out "\f" }
                v { append out "\v" }
                0 { append out "\u0000" }
                "\n" {}
                x {
                    if {[regexp -start $i {\A[0-9a-fA-F]{2}} $s h]} { append out [format %c 0x$h]; incr i 2 } else { append out x }
                }
                u {
                    if {[regexp -start $i {\A[0-9a-fA-F]{4}} $s h]} {
                        append out [::lyn::json::escaped $s i]
                    } elseif {[regexp -start $i {\A\u007b([0-9a-fA-F]+)\u007d} $s all h]} {
                        append out [::lyn::json::codepoint [expr 0x$h]]
                        incr i [string length $all]
                    } else { append out u }
                }
                default { append out $c }
            }
        }
        return $out
    }

    # ------------------------------------------------------------------ expressions

    proc expression {} {
        variable S
        set at $S
        set first [assignment]
        if {![is ,]} { return $first }
        set items [list $first]
        while {[take ,]} { lappend items [assignment] }
        return [list seq $at $items]
    }

    # The parameters of a function: {pattern default isRest} each
    proc params {} {
        expect (
        set out [list]
        while {![is )]} {
            set rest [take ...]
            set p [pattern]
            set def ""
            if {[take =]} { set def [assignment] }
            lappend out [list $p $def $rest]
            if {![is )]} { expect , }
        }
        expect )
        return $out
    }

    proc pattern {} {
        variable T; variable V; variable S; variable LB; variable RB
        set at $S
        if {$T eq "id"} {
            set name [string trimleft $V "\$"]
            next
            return [list id $at $name]
        }
        if {[take $LB]} {
            set items [list]
            set rest ""
            while {![is $RB]} {
                if {[take ...]} { set rest [pattern]; break }
                if {$T eq "str"} { set key [unescape [string range $V 1 end-1]] } elseif {$T in {id num}} { set key $V } else { fail $S "Unexpected [shown]" }
                set kAt $S
                next
                if {[take :]} { set p [pattern] } else { set p [list id $kAt $key] }
                set def ""
                if {[take =]} { set def [assignment] }
                lappend items [list $key $p $def]
                if {![is $RB]} { expect , }
            }
            expect $RB
            return [list objpat $at $items $rest]
        }
        if {[take \[]} {
            set items [list]
            set rest ""
            while {![is \]]} {
                if {[take ,]} { lappend items [list "" ""]; continue }
                if {[take ...]} { set rest [pattern]; break }
                set p [pattern]
                set def ""
                if {[take =]} { set def [assignment] }
                lappend items [list $p $def]
                if {![is \]]} { expect , }
            }
            expect \]
            return [list arrpat $at $items $rest]
        }
        fail $S "Expected a name but found [shown]"
    }

    # An arrow function at the current token, or "" (and nothing read)
    proc arrow {} {
        variable T; variable V; variable S; variable LB
        set at $S
        set m [mark]
        set async 0
        if {[word async]} {
            next
            if {[word function]} { back $m; return "" }
            if {!([is (] || $T eq "id")} { back $m; return "" }
            set async 1
        }
        if {$T eq "id"} {
            set p [list [list [list id $S [string trimleft $V "\$"]] "" 0]]
            next
            if {![is =>]} { back $m; return "" }
        } elseif {[is (]} {
            if {[catch {params} p] || ![is =>]} { back $m; return "" }
        } else {
            back $m
            return ""
        }
        next
        if {[is $LB]} {
            return [list fn $at $p [blockBody] 0 $async]
        }
        return [list fn $at $p [assignment] 1 $async]
    }

    proc assignment {} {
        variable T; variable V; variable S
        set at $S
        if {[is (] || $T eq "id"} {
            set a [arrow]
            if {$a ne ""} { return $a }
        }
        set left [conditional]
        if {$T eq "punct" && $V in {= += -= *= /= %= **= <<= >>= >>>= &= |= ^= &&= ||= ??=}} {
            set op $V
            if {[lindex $left 0] ni {id mem idx} && !($op eq "=" && [lindex $left 0] in {arr obj})} {
                fail $S "Can't assign to this"
            }
            next
            return [list assign $at $op $left [assignment]]
        }
        return $left
    }

    proc conditional {} {
        variable S
        set at $S
        set c [binary 0]
        if {![is ?]} { return $c }
        next
        set a [assignment]
        expect :
        set b [assignment]
        return [list cond $at $c $a $b]
    }

    proc binary {min} {
        variable prec; variable T; variable V; variable S
        set at $S
        set left [unary]
        while {1} {
            if {!($T eq "punct" || ($T eq "id" && $V in {in instanceof}))} { break }
            set op $V
            if {![dict exists $prec $op]} { break }
            set p [dict get $prec $op]
            if {$p <= $min} { break }
            next
            # ** binds to the right
            set right [binary [expr {$op eq "**" ? $p - 1 : $p}]]
            set left [list [expr {$op in {&& || ??} ? "log" : "bin"}] $at $op $left $right]
        }
        return $left
    }

    proc unary {} {
        variable T; variable V; variable S
        set at $S
        if {$T eq "punct" && $V in {! - + ~}} {
            set op $V
            next
            return [list un $at $op [unary]]
        }
        if {$T eq "punct" && $V in {++ --}} {
            set op $V
            next
            return [list pre $at $op [unary]]
        }
        if {$T eq "id" && $V in {typeof void delete}} {
            set op $V
            next
            return [list un $at $op [unary]]
        }
        if {[word await]} {
            next
            return [list await $at [unary]]
        }
        set e [postfix]
        if {!$::lyn::js::NL && $T eq "punct" && $V in {++ --}} {
            set op $V
            next
            return [list post $at $op $e]
        }
        return $e
    }

    proc arguments {} {
        set out [list]
        expect (
        while {![is )]} {
            variable S
            if {[is ...]} {
                set at $S
                next
                lappend out [list spread $at [assignment]]
            } else {
                lappend out [assignment]
            }
            if {![is )]} { expect , }
        }
        expect )
        return $out
    }

    proc postfix {} {
        variable T; variable V; variable S
        set at $S
        if {[word new]} {
            next
            set callee [primary]
            while {[is .]} {
                next
                set name $V
                next
                set callee [list mem $at $callee $name 0]
            }
            set args [expr {[is (] ? [arguments] : [list]}]
            set e [list new $at $callee $args]
        } else {
            set e [primary]
        }
        set chain 0
        while {1} {
            if {[is .] || [is ?.]} {
                set opt [is ?.]
                if {$opt} { set chain 1 }
                next
                set nameAt $S
                if {$opt && [is (]} {
                    set e [list call $nameAt $e [arguments] 1]
                    continue
                }
                if {$opt && [is \[]} {
                    next
                    set k [expression]
                    expect \]
                    set e [list idx $nameAt $e $k 1]
                    continue
                }
                if {$T ne "id"} { fail $S "Expected a name after '.' but found [shown]" }
                if {[string index $V 0] eq "\$"} { fail $S "Write \[$V\] to use the value of $V as the name" }
                set name $V
                next
                set e [list mem $nameAt $e $name $opt]
            } elseif {[is \[]} {
                set kAt $S
                next
                set k [expression]
                expect \]
                set e [list idx $kAt $e $k 0]
            } elseif {[is (]} {
                set e [list call $at $e [arguments] 0]
            } else {
                break
            }
        }
        if {$chain} { return [list chain $at $e] }
        return $e
    }

    proc primary {} {
        variable T; variable V; variable S; variable pos; variable src; variable n; variable LB; variable RB
        set at $S
        switch -- $T {
            num {
                set v $V
                next
                return [list num $at [number $v]]
            }
            str {
                set v [unescape [string range $V 1 end-1]]
                next
                return [list str $at $v]
            }
            tpl { return [template] }
            id {
                if {$V eq "function"} { return [functionExpr 0] }
                if {$V eq "async"} {
                    set m [mark]
                    next
                    if {[word function]} { return [functionExpr 1] }
                    back $m
                }
                if {$V in {class yield import export super}} { fail $at "'$V' can't be used here" }
                set name $V
                next
                if {$name eq "this"} { return [list this $at] }
                if {[string index $name 0] eq "\$"} {
                    return [list id $at [string range $name 1 end] 1]
                }
                return [list id $at $name 0]
            }
            punct {}
            default { fail $at "Expected a value but found [shown]" }
        }
        switch -- $V {
            ( {
                next
                set e [expression]
                expect )
                return [list paren $at $e]
            }
            \[ {
                next
                # [name arg ...] is Tcl: say so instead of complaining about a comma
                set items [list]
                while {![is \]]} {
                    if {[is ,]} { next; lappend items [list undef $at]; continue }
                    if {[is ...]} {
                        set sAt $S
                        next
                        lappend items [list spread $sAt [assignment]]
                    } else {
                        lappend items [assignment]
                    }
                    if {[is \]]} { break }
                    if {![is ,]} {
                        if {[lindex $items 0 0] eq "id" && [llength $items] == 1} {
                            fail $at "Tcl commands don't run inside markup: call \[[lindex $items 0 2] ...\] in the lines before the return and use its result here"
                        }
                        fail $S "Expected ',' or ']' but found [shown]"
                    }
                    next
                }
                expect \]
                return [list arr $at $items]
            }
            / - /= {
                # A regular expression
                if {![regexp -start $at {\A/((?:[^/\\\[\n]|\\.|\[(?:[^\]\\\n]|\\.)*\])+)/([a-z]*)} $src all body flags]} {
                    fail $at "Unterminated regular expression"
                }
                set pos [expr {$at + [string length $all]}]
                next
                return [list regex $at $body $flags]
            }
            < {
                set node [::lyn::jsx::element $at]
                next
                return [list jsx $at $node]
            }
        }
        if {$V eq $LB} { return [objectLiteral] }
        fail $at "Expected a value but found [shown]"
    }

    proc number {v} {
        set v [string map {_ ""} [string tolower $v]]
        switch -- [string range $v 0 1] {
            0x { return [expr wide($v)] }
            0b {
                set r 0
                foreach d [split [string range $v 2 end] ""] { set r [expr {$r * 2 + $d}] }
                return $r
            }
            0o {
                set r 0
                foreach d [split [string range $v 2 end] ""] { set r [expr {$r * 8 + $d}] }
                return $r
            }
        }
        return $v
    }

    proc functionExpr {async} {
        variable T; variable V; variable S
        set at $S
        next
        set name ""
        if {$T eq "id"} { set name $V; next }
        set p [params]
        return [list fn $at $p [blockBody] 0 $async function $name]
    }

    proc objectLiteral {} {
        variable T; variable V; variable S; variable LB; variable RB
        set at $S
        expect $LB
        set props [list]
        while {![is $RB]} {
            set kAt $S
            if {[take ...]} {
                lappend props [list spread [assignment]]
            } elseif {[take \[]} {
                set k [assignment]
                expect \]
                expect :
                lappend props [list computed $k [assignment]]
            } else {
                if {$T eq "str"} {
                    set key [unescape [string range $V 1 end-1]]
                } elseif {$T in {id num}} {
                    set key $V
                } else {
                    fail $S "Expected a key but found [shown]"
                }
                set isId [expr {$T eq "id"}]
                set raw $V
                next
                if {[take :]} {
                    lappend props [list kv [string trimleft $key "\$"] [assignment]]
                } elseif {[is (] && $isId} {
                    set p [params]
                    lappend props [list kv $key [list fn $kAt $p [blockBody] 0 0 function ""]]
                } elseif {$isId} {
                    set name [string trimleft $raw "\$"]
                    lappend props [list kv $name [list id $kAt $name [expr {[string index $raw 0] eq "\$"}]]]
                } else {
                    fail $S "Expected ':' but found [shown]"
                }
            }
            if {![is $RB]} { expect , }
        }
        expect $RB
        return [list obj $at $props]
    }

    proc template {} {
        variable pos; variable src; variable n; variable S; variable LB; variable RB
        set at $S
        set i [expr {$at + 1}]
        set strings [list]
        set exprs [list]
        set cur ""
        while {1} {
            if {![regexp -start $i -indices {[`\\$]} $src m]} { fail $at "Unterminated template text" }
            set j [lindex $m 0]
            append cur [string range $src $i [expr {$j - 1}]]
            set ch [string index $src $j]
            if {$ch eq "`"} { set i [expr {$j + 1}]; break }
            if {$ch eq "\\"} {
                append cur [string range $src $j [expr {$j + 1}]]
                set i [expr {$j + 2}]
                continue
            }
            if {[string index $src [expr {$j + 1}]] eq $LB} {
                lappend strings [unescape $cur]
                set cur ""
                set pos [expr {$j + 2}]
                next
                lappend exprs [expression]
                if {![is $RB]} { fail $S "Expected '$RB' but found [shown]" }
                set i $pos
                continue
            }
            append cur "\$"
            set i [expr {$j + 1}]
        }
        lappend strings [unescape $cur]
        set pos $i
        next
        return [list tpl $at $strings $exprs]
    }

    # ------------------------------------------------------------------ statements

    proc blockBody {} {
        variable LB; variable RB
        expect $LB
        set out [statements]
        expect $RB
        return $out
    }

    # Statements up to a closing brace or the end
    proc statements {} {
        variable T; variable RB
        set out [list]
        while {$T ne "eof" && ![is $RB]} { lappend out [statement] }
        return $out
    }

    proc semicolon {} {
        variable T; variable S; variable NL; variable RB
        if {[take ";"]} { return }
        if {$NL || $T eq "eof" || [is $RB]} { return }
        fail $S "Expected ';' but found [shown]"
    }

    proc declaration {} {
        variable S; variable V
        set at $S
        set kind $V
        next
        set decls [list]
        while {1} {
            set p [pattern]
            set init ""
            if {[take =]} { set init [assignment] }
            lappend decls [list $p $init]
            if {![take ,]} { break }
        }
        return [list var $at $kind $decls]
    }

    proc statement {} {
        variable T; variable V; variable S; variable LB; variable RB; variable NL
        set at $S
        if {[is $LB]} { return [list block $at [blockBody]] }
        if {[take ";"]} { return [list empty $at] }
        if {$T eq "id"} {
            switch -- $V {
                let - const - var {
                    set d [declaration]
                    semicolon
                    return $d
                }
                if {
                    next
                    expect (
                    set c [expression]
                    expect )
                    set a [statement]
                    set b ""
                    if {[word else]} { next; set b [statement] }
                    return [list if $at $c $a $b]
                }
                for {
                    next
                    if {[word await]} { next }
                    expect (
                    set init ""
                    if {$T eq "id" && $V in {let const var}} {
                        set kind $V
                        set m [mark]
                        next
                        set p [pattern]
                        if {[word of] || [word in]} {
                            set type [expr {[word of] ? "forof" : "forin"}]
                            next
                            set e [expression]
                            expect )
                            return [list $type $at $kind $p $e [statement]]
                        }
                        back $m
                        set init [declaration]
                    } elseif {![is ";"]} {
                        set init [list expr $at [expression]]
                    }
                    expect ";"
                    set test [expr {[is ";"] ? "" : [expression]}]
                    expect ";"
                    set step [expr {[is )] ? "" : [expression]}]
                    expect )
                    return [list for $at $init $test $step [statement]]
                }
                while {
                    next
                    expect (
                    set c [expression]
                    expect )
                    return [list while $at $c [statement]]
                }
                do {
                    next
                    set b [statement]
                    if {![word while]} { fail $S "Expected 'while' but found [shown]" }
                    next
                    expect (
                    set c [expression]
                    expect )
                    take ";"
                    return [list dowhile $at $b $c]
                }
                return {
                    next
                    if {$NL || [is ";"] || [is $RB] || $T eq "eof"} {
                        set e ""
                    } else {
                        set e [expression]
                    }
                    semicolon
                    return [list return $at $e]
                }
                throw {
                    next
                    set e [expression]
                    semicolon
                    return [list throw $at $e]
                }
                try {
                    next
                    set b [blockBody]
                    set param ""
                    set handler ""
                    set hasCatch 0
                    set final ""
                    set hasFinal 0
                    if {[word catch]} {
                        set hasCatch 1
                        next
                        if {[take (]} { set param [pattern]; expect ) }
                        set handler [blockBody]
                    }
                    if {[word finally]} { set hasFinal 1; next; set final [blockBody] }
                    if {!$hasCatch && !$hasFinal} { fail $S "Expected 'catch' or 'finally' but found [shown]" }
                    return [list try $at $b $hasCatch $param $handler $hasFinal $final]
                }
                break - continue {
                    set w $V
                    next
                    semicolon
                    return [list $w $at]
                }
                switch {
                    next
                    expect (
                    set c [expression]
                    expect )
                    expect $LB
                    set cases [list]
                    while {![is $RB]} {
                        if {[word case]} { next; set test [expression] } elseif {[word default]} { next; set test "" } else { fail $S "Expected 'case' but found [shown]" }
                        expect :
                        set body [list]
                        while {![is $RB] && ![word case] && ![word default]} { lappend body [statement] }
                        lappend cases [list $test $body]
                    }
                    expect $RB
                    return [list switch $at $c $cases]
                }
                function - async {
                    set async 0
                    set m [mark]
                    if {$V eq "async"} { set async 1; next }
                    if {[word function]} {
                        next
                        set name $V
                        next
                        set p [params]
                        return [list func $at $name $p [blockBody] $async]
                    }
                    back $m
                }
                class - import - export { fail $S "'$V' can't be used here" }
            }
        }
        set e [expression]
        semicolon
        return [list expr $at $e]
    }

    # ------------------------------------------------------------------ helpers on trees

    # The names a pattern declares
    proc pattern_names {p} {
        switch -- [lindex $p 0] {
            id { return [list [lindex $p 2]] }
            objpat {
                set out [list]
                foreach it [lindex $p 2] { lappend out {*}[pattern_names [lindex $it 1]] }
                if {[lindex $p 3] ne ""} { lappend out {*}[pattern_names [lindex $p 3]] }
                return $out
            }
            arrpat {
                set out [list]
                foreach it [lindex $p 2] { if {[lindex $it 0] ne ""} { lappend out {*}[pattern_names [lindex $it 0]] } }
                if {[lindex $p 3] ne ""} { lappend out {*}[pattern_names [lindex $p 3]] }
                return $out
            }
        }
        return [list]
    }

    proc strip {e} {
        while {[lindex $e 0] eq "paren"} { set e [lindex $e 2] }
        return $e
    }
}
