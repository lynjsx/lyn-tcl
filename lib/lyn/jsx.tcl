# lib/lyn/jsx.tcl — Parser for the markup in .lynt files, with the checks of H-25

namespace eval ::lyn::jsx {
    variable void_tags {area base br col embed hr img input link meta param source track wbr}
    variable url_attrs {href src action formaction xlink:href poster data}

    proc _err {file line col msg} {
        return -code error -errorcode [list LYN_COMPILE_ERROR $file $line $col] "$file:$line:$col: $msg"
    }

    # Check JSX expression / raw string security rules (H-25)
    proc validate_expr_security {exprStr file line col {isEventHandler 0}} {
        if {[regexp {\yeval\s*\(} $exprStr]} {
            _err $file $line $col "Security error (H-25): eval() is forbidden in JSX expressions"
        }
        if {[regexp {\ynew\s+Function\y} $exprStr]} {
            _err $file $line $col "Security error (H-25): new Function is forbidden in JSX expressions"
        }
        if {[regexp {\y(innerHTML|outerHTML|dangerouslySetInnerHTML)\y} $exprStr]} {
            _err $file $line $col "Security error (H-25): direct HTML injection ($exprStr) is forbidden in JSX"
        }
        if {[regexp {\ydocument\.write\s*\(} $exprStr]} {
            _err $file $line $col "Security error (H-25): document.write() is forbidden in JSX"
        }
        if {$isEventHandler && [regexp {(?:^|\s)async\s*(?:\(|function\y)} $exprStr]} {
            _err $file $line $col "Compile error: explicit 'async' is not needed in JSX event handlers; server RPC calls are auto-awaited"
        }
    }

    proc validate_attr_security {name kind val file line col} {
        variable url_attrs
        set lower [string tolower $name]
        if {$lower eq "dangerouslysetinnerhtml"} {
            _err $file $line $col "Security error (H-25): dangerouslySetInnerHTML is forbidden"
        }
        # Known from other frameworks; here it would be an attribute that does nothing
        if {[string match "bind:*" $lower]} {
            set what [string range $name 5 end]
            _err $file $line $col "There is no $name: write $what={\$x} and onInput={e => \$x = e.target.$what}"
        }
        if {$lower eq "srcdoc"} {
            _err $file $line $col "Security error (H-25): srcdoc attribute is forbidden"
        }
        # Raw string event handlers like onclick="..." are forbidden (H-25)
        if {[string match "on*" $lower] && [string length $lower] > 2} {
            if {$kind eq "string"} {
                _err $file $line $col "Security error (H-25): raw string event handler '$name=\"...\"' is forbidden; use a braced handler like onClick={...}"
            }
            validate_expr_security $val $file $line $col 1
            return
        }
        if {$kind eq "expr"} {
            validate_expr_security $val $file $line $col 0
        }
        # Unsafe URL protocols (H-25)
        if {$lower in $url_attrs && $kind eq "string"} {
            set norm [string tolower [regsub -all {[\x00-\x20]} $val ""]]
            if {[string match "javascript:*" $norm] || [string match "vbscript:*" $norm] || [string match "data:text/html*" $norm]} {
                _err $file $line $col "Security error (H-25): unsafe URL scheme in '$name' attribute"
            }
        }
    }

    # Parses the element or fragment at startPos of src: {node end}. An element is a dict with kind, tag, attrs
    # ({name kind value pos}, with the tree of an expression in js), children and pos.
    proc parse {src {startPos 0} {file "<inline>"} {baseLine 1}} {
        ::lyn::js::open $src $startPos $file $baseLine
        set rc [catch {
            regexp -start $startPos -indices {\A\s*} $src m
            set node [element [expr {[lindex $m 1] + 1}]]
            list $node $::lyn::js::pos
        } res opts]
        ::lyn::js::close
        return -options $opts $res
    }

    proc _fail {offset msg} { ::lyn::js::fail $offset $msg }

    # The element at offset `at` of the text that ::lyn::js reads. Leaves ::lyn::js::pos after it, without
    # reading the token that follows.
    proc element {at} {
        variable void_tags
        upvar #0 ::lyn::js::src s ::lyn::js::pos pos
        if {[string index $s $at] ne "<"} { _fail $at "Expected '<' starting JSX element" }
        set i [expr {$at + 1}]
        if {[string index $s $i] eq ">"} {
            return [dict create kind fragment tag "" attrs [list] children [_children [expr {$i + 1}] "" $at] pos $at]
        }
        if {![regexp -start $i {\A[A-Za-z][A-Za-z0-9_.:\-]*} $s tag]} { _fail $i "Expected JSX tag name" }
        if {[string tolower $tag] eq "script"} {
            _fail $i "Security error (H-25): <script> tags are forbidden in JSX"
        }
        if {[string tolower $tag] eq "base"} {
            _fail $i "Security error (H-25): <base> tags are forbidden in JSX"
        }
        set isComponent [regexp {^[A-Z]} $tag]
        incr i [string length $tag]
        set attrs [list]
        set closed 0
        while {1} {
            regexp -start $i -indices {\A(?:\s+|/\*(?:[^*]|\*+[^*/])*\*+/)*} $s m
            set i [expr {[lindex $m 1] >= $i ? [lindex $m 1] + 1 : $i}]
            set ch [string index $s $i]
            if {$ch eq ""} { _fail $at "Unterminated opening tag <$tag>" }
            if {$ch eq ">"} { incr i; break }
            if {$ch eq "/" && [string index $s [expr {$i + 1}]] eq ">"} { set closed 1; incr i 2; break }
            if {$ch eq "\u007b"} { _fail $i "Spreading attributes isn't supported: write each attribute of <$tag>" }
            if {![regexp -start $i {\A[A-Za-z_][A-Za-z0-9_:.\-]*} $s name]} {
                _fail $i "Unexpected character '$ch' in <$tag> attributes"
            }
            set nameAt $i
            incr i [string length $name]
            foreach a $attrs {
                if {[dict get $a name] eq $name} { _fail $nameAt "<$tag> has the attribute '$name' twice" }
            }
            foreach {ln col} [::lyn::js::line_col $nameAt] {}
            regexp -start $i -indices {\A\s*} $s m
            set j [expr {[lindex $m 1] >= $i ? [lindex $m 1] + 1 : $i}]
            if {[string index $s $j] ne "="} {
                lappend attrs [dict create name $name kind bool value 1 pos $nameAt]
                continue
            }
            incr j
            regexp -start $j -indices {\A\s*} $s m
            set i [expr {[lindex $m 1] >= $j ? [lindex $m 1] + 1 : $j}]
            set ch [string index $s $i]
            if {$ch eq "\"" || $ch eq "'"} {
                set e [string first $ch $s [expr {$i + 1}]]
                if {$e < 0} { _fail $i "Unterminated value of '$name'" }
                set val [string range $s [expr {$i + 1}] [expr {$e - 1}]]
                if {!$isComponent} { validate_attr_security $name string $val $::lyn::js::file $ln $col }
                lappend attrs [dict create name $name kind string value $val pos $nameAt]
                set i [expr {$e + 1}]
            } elseif {$ch eq "\u007b"} {
                set js [_braced $i]
                set val [string trim [string range $s [expr {$i + 1}] [expr {$pos - 2}]]]
                validate_attr_security $name expr $val $::lyn::js::file $ln $col
                lappend attrs [dict create name $name kind expr value $val js $js pos $nameAt]
                set i $pos
            } else {
                _fail $nameAt "Expected quoted string or '{...}' for attribute '$name'"
            }
        }
        if {$closed || [string tolower $tag] in $void_tags} {
            set pos $i
            return [dict create kind element tag $tag attrs $attrs children [list] pos $at]
        }
        return [dict create kind element tag $tag attrs $attrs children [_children $i $tag $at] pos $at]
    }

    # The expression in the braces at offset `at`; "" when only a comment stands there
    proc _braced {at} {
        variable ::lyn::js::pos
        set ::lyn::js::pos [expr {$at + 1}]
        ::lyn::js::next
        if {[::lyn::js::is "\u007d"]} { return "" }
        set e [::lyn::js::expression]
        if {![::lyn::js::is "\u007d"]} {
            if {$::lyn::js::T eq "eof"} { _fail $at "Unterminated JSX expression '{...}'" }
            _fail $::lyn::js::S "Expected '\u007d' but found [::lyn::js::shown]"
        }
        return $e
    }

    proc _children {i tag openAt} {
        upvar #0 ::lyn::js::src s ::lyn::js::pos pos
        set out [list]
        while {1} {
            if {![regexp -start $i -indices {[<\u007b]} $s m]} { _fail $openAt "Unclosed JSX tag <$tag>" }
            set j [lindex $m 0]
            if {$j > $i} {
                set raw [string range $s $i [expr {$j - 1}]]
                # Lines without text are only layout; a space within a line counts
                if {[::lyn::util::trim $raw] ne "" || [string first "\n" $raw] < 0} {
                    regsub -all {[ \t\r\n]+} $raw " " text
                    lappend out [dict create kind text value $text pos $i]
                }
            }
            if {[string index $s $j] eq "\u007b"} {
                set js [_braced $j]
                if {$js ne ""} {
                    set val [string trim [string range $s [expr {$j + 1}] [expr {$pos - 2}]]]
                    foreach {ln col} [::lyn::js::line_col $j] {}
                    validate_expr_security $val $::lyn::js::file $ln $col 0
                    lappend out [dict create kind expr value $val js $js pos $j]
                }
                set i $pos
                continue
            }
            if {[string range $s $j [expr {$j + 3}]] eq "<!--"} {
                set e [string first "-->" $s [expr {$j + 4}]]
                if {$e < 0} { _fail $j "Unterminated HTML comment" }
                set i [expr {$e + 3}]
                continue
            }
            if {[regexp -start $j {\A</\s*([A-Za-z][A-Za-z0-9_.:\-]*)?\s*>} $s all name]} {
                if {$name ne $tag} { _fail [expr {$j + 2}] "Mismatched closing tag </$name>, expected </$tag>" }
                set pos [expr {$j + [string length $all]}]
                return $out
            }
            lappend out [element $j]
            set i $pos
        }
    }
}
