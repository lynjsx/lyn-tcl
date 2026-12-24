# lib/lyn/json.tcl — Strict Typed JSON Parser & Serializer (Tcl 8.5+, H-06 depth cap, H-27 HTML-safe escaping)

namespace eval ::lyn::json {
    variable default_max_depth 64

    # A typed value ("jval") is the list {tag type payload}. The tag is random for each
    # process, so no text that a visitor sends can pass for a typed value.
    variable tag
    set _fh [open /dev/urandom r]
    fconfigure $_fh -translation binary
    binary scan [read $_fh 12] H* tag
    close $_fh
    unset _fh
    set tag "jv$tag"

    proc jnull {} { return [list $::lyn::json::tag null {}] }
    proc jbool {v} {
        if {[string is boolean -strict $v]} {
            return [list $::lyn::json::tag bool [expr {$v ? 1 : 0}]]
        }
        return [list $::lyn::json::tag bool [expr {$v ne "" && $v != 0 ? 1 : 0}]]
    }
    proc jint {v} { return [list $::lyn::json::tag int [expr {wide($v)}]] }
    proc jdouble {v} { return [list $::lyn::json::tag double [expr {double($v)}]] }
    proc jstr {v} { return [list $::lyn::json::tag string [string range "$v" 0 end]] }
    proc jarr {items} { return [list $::lyn::json::tag array $items] }
    proc jobj {kvlist} { return [list $::lyn::json::tag object $kvlist] }

    proc is_jval {v} {
        return [expr {![catch {llength $v} n] && $n == 3 && [lindex $v 0] eq $::lyn::json::tag}]
    }

    proc jtype {v} { return [expr {[is_jval $v] ? [lindex $v 1] : ""}] }
    # (`expr {c ? $a : $b}` would make 7 of the text 007 and 1.5 of 1.50: `if` hands a text on as it is, here and elsewhere)
    proc jval {v} { return [if {[is_jval $v]} {lindex $v 2} else {set v}] }

    # Unwrap typed jval recursively into plain Tcl values (dict/list/scalar)
    proc unwrap {v} {
        if {![is_jval $v]} { return $v }
        set t [lindex $v 1]
        set p [lindex $v 2]
        switch -- $t {
            null { return "" }
            bool { return [expr {$p ? 1 : 0}] }
            int { return $p }
            double { return $p }
            string { return $p }
            array {
                set out [list]
                foreach item $p { lappend out [unwrap $item] }
                return $out
            }
            object {
                set out [dict create]
                foreach {k val} $p { dict set out $k [unwrap $val] }
                return $out
            }
        }
        if {$t eq "html"} { return [lindex $p 0] }
        if {$t eq "undefined"} { return "" }
        return $p
    }

    # The character with a code point; those beyond \uffff as two halves where Tcl has no others
    proc codepoint {cp} {
        if {$cp > 0xffff && $cp <= 0x10ffff && !$::lyn::util::tcl9} {
            incr cp -0x10000
            return [format %c%c [expr {0xd800 + ($cp >> 10)}] [expr {0xdc00 + ($cp & 0x3ff)}]]
        }
        return [format %c $cp]
    }

    # The character of \ud83c\udf75 or \u00e9 in JSON and JavaScript. `i` is where the first four digits begin, and then what follows
    proc escaped {s iVar} {
        upvar 1 $iVar i
        scan [string range $s $i [expr {$i + 3}]] %x cp
        incr i 4
        if {$cp >= 0xd800 && $cp < 0xdc00 && [regexp {\A\\u([dD][c-fC-F][0-9a-fA-F]{2})} [string range $s $i [expr {$i + 5}]] -> half]} {
            incr i 6
            scan $half %x low
            set cp [expr {0x10000 + (($cp - 0xd800) << 10) + $low - 0xdc00}]
        }
        return [codepoint $cp]
    }

    # Key lookup on typed object jval
    proc jget {obj key {default ""}} {
        if {![is_jval $obj] || [lindex $obj 1] ne "object"} { return $default }
        set d [lindex $obj 2]
        if {[dict exists $d $key]} { return [dict get $d $key] }
        return $default
    }

    proc jget_str {obj key {default ""}} {
        set v [jget $obj $key [jnull]]
        if {![is_jval $v]} { return $default }
        set t [lindex $v 1]
        if {$t eq "null"} { return $default }
        if {$t eq "bool"} { return [expr {[lindex $v 2] ? "true" : "false"}] }
        return [lindex $v 2]
    }

    proc jget_int {obj key {default 0}} {
        set v [jget $obj $key [jnull]]
        if {![is_jval $v]} { return $default }
        set t [lindex $v 1]
        if {$t eq "int"} { return [lindex $v 2] }
        if {$t eq "double"} {
            set d [lindex $v 2]
            if {$d == floor($d)} { return [expr {wide($d)}] }
        }
        return $default
    }

    proc jget_double {obj key {default 0.0}} {
        set v [jget $obj $key [jnull]]
        if {![is_jval $v]} { return $default }
        set t [lindex $v 1]
        if {$t eq "int" || $t eq "double"} { return [expr {double([lindex $v 2])}] }
        return $default
    }

    proc jget_bool {obj key {default 0}} {
        set v [jget $obj $key [jnull]]
        if {![is_jval $v]} { return $default }
        if {[lindex $v 1] eq "bool"} { return [lindex $v 2] }
        return $default
    }

    # --- Strict Recursive-Descent JSON Parser (H-06 depth limit) ---

    proc parse {str {maxDepth 64}} {
        set state [list $str 0 [string length $str] $maxDepth]
        set res [_parse_value state 0]
        _skip_ws state
        if {[lindex $state 1] < [lindex $state 2]} {
            return -code error -errorcode {LYN_JSON_SYNTAX} "Unexpected trailing JSON content at offset [lindex $state 1]"
        }
        return $res
    }

    proc parse_plain {str {maxDepth 64}} {
        return [unwrap [parse $str $maxDepth]]
    }

    proc _skip_ws {stateVar} {
        upvar 1 $stateVar state
        set s [lindex $state 0]
        set i [lindex $state 1]
        set n [lindex $state 2]
        while {$i < $n} {
            set ch [string index $s $i]
            if {$ch eq " " || $ch eq "\t" || $ch eq "\n" || $ch eq "\r"} {
                incr i
            } else {
                break
            }
        }
        lset state 1 $i
    }

    proc _parse_value {stateVar depth} {
        upvar 1 $stateVar state
        set maxDepth [lindex $state 3]
        if {$depth > $maxDepth} {
            return -code error -errorcode {LYN_JSON_DEPTH} "JSON nesting depth exceeds maximum of $maxDepth"
        }
        _skip_ws state
        set s [lindex $state 0]
        set i [lindex $state 1]
        set n [lindex $state 2]
        if {$i >= $n} {
            return -code error -errorcode {LYN_JSON_SYNTAX} "Unexpected end of JSON input"
        }
        set ch [string index $s $i]
        switch -- $ch {
            "\{" { return [_parse_object state [expr {$depth + 1}]] }
            "\[" { return [_parse_array state [expr {$depth + 1}]] }
            "\"" { return [list $::lyn::json::tag string [_parse_string state]] }
            "t" {
                if {[string range $s $i [expr {$i + 3}]] eq "true"} {
                    lset state 1 [expr {$i + 4}]
                    return [list $::lyn::json::tag bool 1]
                }
                return -code error -errorcode {LYN_JSON_SYNTAX} "Invalid token at offset $i"
            }
            "f" {
                if {[string range $s $i [expr {$i + 4}]] eq "false"} {
                    lset state 1 [expr {$i + 5}]
                    return [list $::lyn::json::tag bool 0]
                }
                return -code error -errorcode {LYN_JSON_SYNTAX} "Invalid token at offset $i"
            }
            "n" {
                if {[string range $s $i [expr {$i + 3}]] eq "null"} {
                    lset state 1 [expr {$i + 4}]
                    return [list $::lyn::json::tag null {}]
                }
                return -code error -errorcode {LYN_JSON_SYNTAX} "Invalid token at offset $i"
            }
            default {
                if {$ch eq "-" || ($ch >= "0" && $ch <= "9")} {
                    return [_parse_number state]
                }
                return -code error -errorcode {LYN_JSON_SYNTAX} "Unexpected character '$ch' at offset $i"
            }
        }
    }

    proc _parse_string {stateVar} {
        upvar 1 $stateVar state
        set s [lindex $state 0]
        set i [lindex $state 1]
        set n [lindex $state 2]
        if {[string index $s $i] ne "\""} {
            return -code error -errorcode {LYN_JSON_SYNTAX} "Expected '\"' at offset $i"
        }
        incr i
        set out ""
        while {$i < $n} {
            set ch [string index $s $i]
            if {$ch eq "\""} {
                incr i
                lset state 1 $i
                return $out
            }
            if {$ch eq "\\"} {
                incr i
                if {$i >= $n} {
                    return -code error -errorcode {LYN_JSON_SYNTAX} "Unterminated escape in JSON string"
                }
                set esc [string index $s $i]
                incr i
                switch -- $esc {
                    "\"" { append out "\"" }
                    "\\" { append out "\\" }
                    "/"  { append out "/" }
                    "b"  { append out "\b" }
                    "f"  { append out "\f" }
                    "n"  { append out "\n" }
                    "r"  { append out "\r" }
                    "t"  { append out "\t" }
                    "u"  {
                        set hex [string range $s $i [expr {$i + 3}]]
                        if {[string length $hex] != 4 || ![string is xdigit -strict $hex]} {
                            return -code error -errorcode {LYN_JSON_SYNTAX} "Invalid \\uXXXX escape at offset $i"
                        }
                        append out [escaped $s i]
                    }
                    default {
                        return -code error -errorcode {LYN_JSON_SYNTAX} "Invalid JSON escape '\\$esc'"
                    }
                }
            } else {
                scan $ch %c code
                if {$code < 0x20} {
                    return -code error -errorcode {LYN_JSON_SYNTAX} "Unescaped control char in JSON string at offset $i"
                }
                # All the ordinary characters that follow, at once
                set to [expr {[regexp -indices -start $i {["\\\x00-\x1f]} $s m] ? [lindex $m 0] : $n}]
                append out [string range $s $i [expr {$to - 1}]]
                set i $to
            }
        }
        return -code error -errorcode {LYN_JSON_SYNTAX} "Unterminated JSON string"
    }

    proc _parse_number {stateVar} {
        upvar 1 $stateVar state
        set s [lindex $state 0]
        set i [lindex $state 1]
        if {![regexp -start $i {\A(-?(?:0|[1-9][0-9]*))(\.[0-9]+)?([eE][+-]?[0-9]+)?} $s match intPart fracPart expPart]} {
            return -code error -errorcode {LYN_JSON_SYNTAX} "Invalid JSON number at offset $i"
        }
        lset state 1 [expr {$i + [string length $match]}]
        if {$fracPart eq "" && $expPart eq ""} {
            # wide() wraps silently, so a number that doesn't fit becomes a double
            if {$match > 9223372036854775807 || $match < -9223372036854775808} {
                return [list $::lyn::json::tag double [expr {double($match)}]]
            }
            return [list $::lyn::json::tag int [expr {wide($match)}]]
        }
        return [list $::lyn::json::tag double [expr {double($match)}]]
    }

    proc _parse_array {stateVar depth} {
        upvar 1 $stateVar state
        set maxDepth [lindex $state 3]
        if {$depth > $maxDepth} {
            return -code error -errorcode {LYN_JSON_DEPTH} "JSON nesting depth exceeds maximum of $maxDepth"
        }
        lset state 1 [expr {[lindex $state 1] + 1}]
        _skip_ws state
        set s [lindex $state 0]
        set i [lindex $state 1]
        set items [list]
        if {$i < [lindex $state 2] && [string index $s $i] eq "\]"} {
            lset state 1 [expr {$i + 1}]
            return [list $::lyn::json::tag array $items]
        }
        while {1} {
            lappend items [_parse_value state $depth]
            _skip_ws state
            set i [lindex $state 1]
            if {$i >= [lindex $state 2]} {
                return -code error -errorcode {LYN_JSON_SYNTAX} "Unterminated JSON array"
            }
            set ch [string index $s $i]
            if {$ch eq "\]"} {
                lset state 1 [expr {$i + 1}]
                return [list $::lyn::json::tag array $items]
            }
            if {$ch ne ","} {
                return -code error -errorcode {LYN_JSON_SYNTAX} "Expected ',' or '\]' in JSON array at offset $i"
            }
            lset state 1 [expr {$i + 1}]
        }
    }

    proc _parse_object {stateVar depth} {
        upvar 1 $stateVar state
        set maxDepth [lindex $state 3]
        if {$depth > $maxDepth} {
            return -code error -errorcode {LYN_JSON_DEPTH} "JSON nesting depth exceeds maximum of $maxDepth"
        }
        lset state 1 [expr {[lindex $state 1] + 1}]
        _skip_ws state
        set s [lindex $state 0]
        set i [lindex $state 1]
        set pairs [dict create]
        if {$i < [lindex $state 2] && [string index $s $i] eq "\}"} {
            lset state 1 [expr {$i + 1}]
            return [list $::lyn::json::tag object $pairs]
        }
        while {1} {
            _skip_ws state
            set key [_parse_string state]
            _skip_ws state
            set i [lindex $state 1]
            if {$i >= [lindex $state 2] || [string index $s $i] ne ":"} {
                return -code error -errorcode {LYN_JSON_SYNTAX} "Expected ':' after object key '$key' at offset $i"
            }
            lset state 1 [expr {$i + 1}]
            set val [_parse_value state $depth]
            dict set pairs $key $val
            _skip_ws state
            set i [lindex $state 1]
            if {$i >= [lindex $state 2]} {
                return -code error -errorcode {LYN_JSON_SYNTAX} "Unterminated JSON object"
            }
            set ch [string index $s $i]
            if {$ch eq "\}"} {
                lset state 1 [expr {$i + 1}]
                return [list $::lyn::json::tag object $pairs]
            }
            if {$ch ne ","} {
                return -code error -errorcode {LYN_JSON_SYNTAX} "Expected ',' or '\}' in JSON object at offset $i"
            }
            lset state 1 [expr {$i + 1}]
        }
    }

    # --- Serializer (H-27 HTML-safe escaping) ---

    proc escape_string {s {htmlSafe 0}} {
        set map [list \
            "\\" "\\\\" \
            "\"" "\\\"" \
            "\b" "\\b" \
            "\f" "\\f" \
            "\n" "\\n" \
            "\r" "\\r" \
            "\t" "\\t" \
            "\u2028" "\\u2028" \
            "\u2029" "\\u2029" \
        ]
        if {$htmlSafe} {
            lappend map "<" "\\u003c" ">" "\\u003e" "&" "\\u0026"
        }
        set mapped [string map $map $s]
        if {![regexp {[\x00-\x1f]} $mapped]} { return "\"$mapped\"" }
        # Escape remaining ASCII control chars 0x00..0x1F
        set out ""
        set len [string length $mapped]
        for {set i 0} {$i < $len} {incr i} {
            set ch [string index $mapped $i]
            scan $ch %c code
            if {$code < 0x20} {
                append out [format "\\u%04x" $code]
            } else {
                append out $ch
            }
        }
        return "\"$out\""
    }

    # A value for a <script> or an attribute of a page, whatever is in it: < > & ' and " leave as \u003C \u003E \u0026 \u0027 \u0022
    proc encode_script {v} {
        switch -- [jtype $v] {
            array {
                set out [list]
                foreach it [jval $v] { lappend out [encode_script $it] }
                return "\[[join $out ,]\]"
            }
            object {
                set out [list]
                foreach {k it} [jval $v] { lappend out "[encode_script [jstr $k]]:[encode_script $it]" }
                return "\{[join $out ,]\}"
            }
            string {
                return "\"[string map {\\\\ \\\\ \\\" \\u0022 < \\u003C > \\u003E & \\u0026 ' \\u0027} [string range [escape_string [jval $v]] 1 end-1]]\""
            }
        }
        return [encode $v]
    }

    proc encode {v {htmlSafe 0} {pretty 0} {indent 0}} {
        if {![is_jval $v]} {
            return [escape_string $v $htmlSafe]
        }
        set t [lindex $v 1]
        set p [lindex $v 2]
        switch -- $t {
            null { return "null" }
            bool { return [expr {$p ? "true" : "false"}] }
            int { return [expr {wide($p)}] }
            double {
                if {$p != $p || $p == Inf || $p == -Inf} { return "null" }
                set dstr [expr {double($p)}]
                if {[regexp {^-?[0-9]+\.0$} $dstr]} {
                    return [string range $dstr 0 end-2]
                }
                return $dstr
            }
            string { return [escape_string $p $htmlSafe] }
            array {
                if {[llength $p] == 0} { return "\[\]" }
                set parts [list]
                set next [expr {$indent + 2}]
                foreach item $p {
                    lappend parts [encode $item $htmlSafe $pretty $next]
                }
                if {$pretty} {
                    set pad [string repeat " " $next]
                    set cpad [string repeat " " $indent]
                    return "\[\n$pad[join $parts ",\n$pad"]\n$cpad\]"
                }
                return "\[[join $parts ,]\]"
            }
            object {
                if {[llength $p] == 0} { return "\{\}" }
                set parts [list]
                set next [expr {$indent + 2}]
                foreach {k val} $p {
                    set ek [escape_string $k $htmlSafe]
                    set ev [encode $val $htmlSafe $pretty $next]
                    if {$pretty} {
                        lappend parts "$ek: $ev"
                    } else {
                        lappend parts "$ek:$ev"
                    }
                }
                if {$pretty} {
                    set pad [string repeat " " $next]
                    set cpad [string repeat " " $indent]
                    return "\{\n$pad[join $parts ",\n$pad"]\n$cpad\}"
                }
                return "\{[join $parts ,]\}"
            }
        }
        return "null"
    }

    # Build a typed object quickly from alternating key-type-val triples or key-jval pairs
    proc obj {args} {
        if {[llength $args] == 1} { set args [lindex $args 0] }
        set d [dict create]
        foreach {k v} $args {
            if {[is_jval $v]} {
                dict set d $k $v
            } else {
                dict set d $k [jstr $v]
            }
        }
        return [list $::lyn::json::tag object $d]
    }

    # Build typed object from plain Tcl dict (strings/ints/doubles/nulls)
    # An id as a number or a text, whichever it is: JavaScript would round a number past 2^53
    proc jid {v} {
        return [expr {[regexp {^(?:0|-?[1-9][0-9]{0,15})$} $v] && abs($v) <= 9007199254740991 ? [jint $v] : [jstr $v]}]
    }

    # A text, or null for an empty one
    proc jmaybe {v} { return [expr {$v eq "" ? [jnull] : [jstr $v]}] }

    proc from_dict {d {intKeys {}} {doubleKeys {}} {boolKeys {}} {nullKeys {}}} {
        set out [dict create]
        dict for {k v} $d {
            if {$k in $nullKeys && $v eq ""} {
                dict set out $k [jnull]
            } elseif {$k in $boolKeys} {
                dict set out $k [jbool $v]
            } elseif {$k in $intKeys && [::lyn::util::whole $v] ne ""} {
                dict set out $k [jint [::lyn::util::whole $v]]
            } elseif {$k in $doubleKeys && [::lyn::util::decimal $v] ne ""} {
                dict set out $k [jdouble [::lyn::util::decimal $v]]
            } elseif {[is_jval $v]} {
                dict set out $k $v
            } else {
                dict set out $k [jstr $v]
            }
        }
        return [list $::lyn::json::tag object $out]
    }

    # Rows of the database as a JSON array. Tcl has no types: name the columns that are numbers.
    proc from_rows {rows {intKeys {}} {doubleKeys {}}} {
        set out [list]
        foreach r $rows { lappend out [from_dict $r $intKeys $doubleKeys] }
        return [jarr $out]
    }
}
