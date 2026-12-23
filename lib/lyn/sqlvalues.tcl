# lib/lyn/sqlvalues.tcl — Which columns the placeholders of a statement belong to: those a value is stored in or compared
# with. The profiler hides the values of the secret ones (see redact.tcl).
#
# It reads the statement's words, not its grammar: a value belongs to every column of its expression, on both sides of the `=`
# (COALESCE(token, '') = ?), and to all those of a comparison of several ((token, id) = (?, ?)). Where it can't tell, it says so
# with the name `?`, and the value is treated as one that could be a secret.

namespace eval ::lyn::sqlvalues {
    variable longest 50000    ;# characters: a request must not wait for its profile
    variable deepest 500      ;# brackets in one another
    variable most 50          ;# columns of one expression: more are `?`

    # Words that aren't columns. Those with a value begin another expression: `any` anywhere, `query` only as a part of a query,
    # not in EXTRACT(YEAR FROM token), `tables` as that, and what follows is where the rows come from
    variable words [dict create]
    foreach {does list} {
        any {AND OR WHERE ON HAVING SELECT LIMIT OFFSET FETCH ORDER GROUP PARTITION RETURNING UNION INTERSECT EXCEPT MINUS UPDATE DELETE VALUES WHEN THEN ELSE}
        query {SET WINDOW}
        tables {FROM JOIN USING WITH}
        none {LIKE ILIKE IN BETWEEN IS REGEXP RLIKE GLOB MATCH SIMILAR NOT NULL ALL ANY SOME DISTINCT AS TO BINARY TRUE FALSE DEFAULT ESCAPE COLLATE BY FOR ASC
            DESC ARRAY ROW RECURSIVE END}
    } { foreach w $list { dict set words $w $does } }
    unset -nocomplain does list w
    variable before_table {OR REPLACE IGNORE ROLLBACK ABORT FAIL LOW_PRIORITY HIGH_PRIORITY DELAYED INTO}

    # What is read now: the tokens (`types`, `texts` and `uppers`, `count` of them), the `names` of the placeholders, their
    # `numbers` ({place number}: SQLite's ?2 is the second value, a ? the one after the highest), the expression each is in
    # (`places`), the expressions that hold a placeholder or a bracket ({names in bracket sees}: its columns, each with the
    # bracket in it that it is from, 0 for its own and -1 for several; the expression that its bracket is a part of, that
    # bracket's number, and what it takes over from there, `all` or the columns of other `brackets`), those that are alike,
    # `later` the columns told after the rows, `aliases` the columns that another name stands for.
    #
    # T holds the open brackets, the statement itself first: T($depth,…) with `is` what opened it, `number`, `in` the expression
    # it is a part of, `source` when it is one of a query's tables, `query` whether it is a query, whose commas end an
    # expression, `given` the columns whose values it stands for, `into` those that the SELECT in it is stored in, `list` and
    # `item` those of a row's values and which comes now, `kept` what the WHENs of CASE a WHEN … are compared with. And of the
    # expression that is read now: `cols`, `marks`, `at` its number if it has one, `between`, `gives`, `tables`, `fresh`.
    # `into` and `list` are {none}, {is {columns}} or {later n}
    variable S
    variable T
    array set S {}
    array set T {}

    # {name columns} of each placeholder, in order; `positional` is how many ? have a value: a statement with another number of
    # them was misread, or is wrong, and then nothing is said about any of them
    proc columns {sql {positional ""}} {
        variable longest
        set readings [list]
        if {[string length $sql] <= $longest} {
            # Whether \' ends a text depends on the server (it doesn't in MySQL): where both can be, each says something
            foreach backslash {0 1} {
                if {$backslash && [string first "\\'" $sql] < 0} { break }
                if {[catch {_read $sql $backslash} found opts]} {
                    if {[lindex [dict get $opts -errorcode] 0] eq "LYN_SQL_READ"} { continue }
                    return -options $opts $found
                }
                set marks 0
                foreach p $found { if {[lindex $p 0] eq ""} { incr marks } }
                if {$positional eq "" || $positional == $marks} { lappend readings $found }
            }
        }
        _forget
        if {[llength $readings] == 2 && [lindex $readings 0] ne [lindex $readings 1]} { return [_either {*}$readings] }
        if {[llength $readings]} { return [lindex $readings 0] }
        set out [list]
        for {set i 0} {$i < ($positional eq "" ? 0 : $positional)} {incr i} { lappend out {{} ?} }
        return $out
    }

    # Two readings in one: the columns that a value has in either
    proc _either {one other} {
        set out [list]
        foreach reading [list $one $other] { foreach p $reading { if {[lindex $p 0] ne ""} { lappend out $p } } }
        set others [list]
        foreach p $other { if {[lindex $p 0] eq ""} { lappend others [lindex $p 1] } }
        set i -1
        foreach p $one {
            if {[lindex $p 0] ne ""} { continue }
            incr i
            set columns [dict create]
            foreach c [concat [lindex $p 1] [expr {$i < [llength $others] ? [lindex $others $i] : "?"}]] { dict set columns $c 1 }
            lappend out [list "" [dict keys $columns]]
        }
        return $out
    }

    proc _stop {} { return -code error -errorcode LYN_SQL_READ "This statement can't be read" }
    proc _forget {} { variable S; variable T; array unset S; array unset T }

    proc _read {sql backslash} {
        variable S; variable T
        _forget
        array set S {types {} texts {} uppers {} names {} numbers {} highest 0 numbered 0 places {} expressions {} alike {} brackets 0 broken 0 later {} aliases {} depth -1}
        _tokens $sql $backslash
        set S(count) [llength $S(types)]
        _push ""
        for {set i 0} {$i < $S(count)} {incr i} { set i [_token $i] }
        if {$S(broken) || $S(depth) > 0} { _stop }
        _end
        return [_result]
    }

    proc _add_token {type text} {
        variable S
        lappend S(types) $type
        lappend S(texts) $text
        lappend S(uppers) [string toupper $text]
    }

    # Where a text in quotes ends (its last quote), or -1
    proc _closed {sql quote at backslash} {
        while 1 {
            set end [string first $quote $sql $at]
            if {$end < 0} { return -1 }
            if {$backslash} {
                set slash [string first "\\" $sql $at]
                if {$slash >= 0 && $slash < $end} { set at [expr {$slash + 2}]; continue }
            }
            if {[string index $sql [expr {$end + 1}]] ne $quote} { return $end }
            set at [expr {$end + 2}]
        }
    }

    proc _tokens {sql backslash} {
        set at 0
        set length [string length $sql]
        # A word, a number, blanks, or one sign: what most of a statement is. (Text is cut in pieces, as each match takes longer
        # the longer the text is)
        set word {\A[A-Za-z_\u0080-\uffff][A-Za-z0-9_$#\u0080-\uffff]*}
        while {$at < $length} {
            set c [string index $sql $at]
            switch -- $c {
                " " - "\n" - "\t" - "\r" - "\v" - "\f" { incr at; continue }
                "'" {
                    set end [_closed $sql ' [expr {$at + 1}] $backslash]
                    if {$end < 0} { _stop }
                    _add_token text [string range $sql $at [expr {min($end, $at + 201)}]]
                    set at [expr {$end + 1}]
                    continue
                }
                "\"" - "`" {
                    set end [_closed $sql $c [expr {$at + 1}] 0]
                    if {$end < 0} { _stop }
                    _add_token quoted [string map [list $c$c $c] [string range $sql [expr {$at + 1}] [expr {$end - 1}]]]
                    set at [expr {$end + 1}]
                    continue
                }
                "\[" {
                    # [a name] of SQL Server, not ARRAY[?, 'x'] nor a part of one, x[1:2]
                    set name [string range $sql [expr {$at + 1}] [expr {$at + 251}]]
                    set end [string first "\]" $name]
                    if {$end > 0 && ![regexp {[?:',]} [set name [string range $name 0 [expr {$end - 1}]]]]} {
                        _add_token quoted $name
                        incr at [expr {$end + 2}]
                        continue
                    }
                }
                "-" {
                    if {[string index $sql [expr {$at + 1}]] eq "-"} {
                        set end [string first \n $sql $at]
                        if {$end < 0} { return }
                        set at [expr {$end + 1}]
                        continue
                    }
                }
                "/" {
                    if {[string index $sql [expr {$at + 1}]] eq "*"} {
                        set end [string first "*/" $sql [expr {$at + 2}]]
                        if {$end < 0} { return }
                        set at [expr {$end + 2}]
                        continue
                    }
                }
                "$" {
                    # $tag$ a text of PostgreSQL $tag$; $name is a value by its name
                    if {[regexp {\A\$(?:[A-Za-z_][A-Za-z0-9_]*)?\$} [string range $sql $at [expr {$at + 100}]] tag]} {
                        set end [string first $tag $sql [expr {$at + [string length $tag]}]]
                        if {$end < 0} { _stop }
                        _add_token text "''"
                        set at [expr {$end + [string length $tag]}]
                        continue
                    }
                }
                "?" {
                    if {[string index $sql [expr {$at + 1}]] eq "?"} { _add_token rest ??; incr at 2; continue }
                    regexp {\A\?[0-9]*} [string range $sql $at [expr {$at + 20}]] mark
                    _add_token mark $mark
                    incr at [string length $mark]
                    continue
                }
                ":" {
                    if {[string index $sql [expr {$at + 1}]] eq ":"} { _add_token rest ::; incr at 2; continue }
                    if {[string index $sql [expr {$at - 1}]] ne ":" && [regexp -indices -start [expr {$at + 1}] {\A[A-Za-z_][A-Za-z0-9_]*} $sql m]} {
                        _add_token named [string range $sql $at [lindex $m 1]]
                        set at [expr {[lindex $m 1] + 1}]
                        continue
                    }
                }
                default {
                    if {[regexp -indices -start $at $word $sql m]} {
                        _add_token word [string range $sql $at [lindex $m 1]]
                        set at [expr {[lindex $m 1] + 1}]
                        continue
                    }
                    if {[string is digit $c] && [regexp -indices -start $at {\A[0-9][A-Za-z0-9_.]*} $sql m]} {
                        _add_token rest [string range $sql $at [lindex $m 1]]
                        set at [expr {[lindex $m 1] + 1}]
                        continue
                    }
                }
            }
            _add_token rest $c
            incr at
        }
    }

    # Whether token $i is this word or sign (not in quotes)
    proc _is {i text} {
        variable S
        return [expr {$i >= 0 && [lindex $S(uppers) $i] eq $text && [lindex $S(types) $i] ni {quoted text}}]
    }

    # Reads token $i and returns the last one that was read with it
    proc _token {i} {
        variable S; variable T
        set d $S(depth)
        set type [lindex $S(types) $i]
        set text [lindex $S(texts) $i]
        switch -- $type {
            named - mark {
                set place [llength $S(names)]
                lappend T($d,marks) $place
                if {$type eq "mark"} {
                    set number [expr {$S(highest) + 1}]
                    if {$text ne "?"} {
                        set S(numbered) 1
                        scan [string range $text 1 7] %d number
                        if {$number > 99999} { _stop } ;# (no list of so many is made)
                    }
                    dict set S(numbers) $place $number
                    if {$number > $S(highest)} { set S(highest) $number }
                }
                lappend S(names) [expr {$type eq "named" ? [string range $text 1 end] : ""}]
                return $i
            }
            quoted - word { return [_word $i [lindex $S(uppers) $i] [expr {$type eq "quoted"}]] }
            text {
                # The key of a secret in JSON: data->>'token' = ?, json_set(data, '$.token', ?)
                if {[string length $text] <= 200 && [::lyn::redact::is_sensitive $text]} { _add T($d,cols) $text 0 }
                return $i
            }
        }
        switch -- $text {
            ( - "\[" { _push $text }
            ) { if {$d == 0} { set S(broken) 1 }; _pop }
            "\]" { if {$T($d,is) eq "\["} { _pop } }
            , { if {$T($d,query)} { _end; incr T($d,item) } }
            ; {
                if {$d > 0} { set S(broken) 1 }
                _clause ""
                set T($d,into) none
            }
            * {
                set before [expr {$i > 0 && [lindex $S(types) [expr {$i - 1}]] ni {quoted text} ? [lindex $S(uppers) [expr {$i - 1}]] : ""}]
                if {$before in {. , SELECT DISTINCT ALL}} {
                    _add T($d,cols) ? 0 ;# (SELECT * FROM t) = ?
                    # SELECT u.*, ?: how many columns come before it isn't known
                    if {$T($d,list) ne "none"} { set T($d,list) {is {}} }
                }
            }
        }
        return $i
    }

    proc _word {i word quoted} {
        variable S; variable T; variable words
        set d $S(depth)
        set does [expr {!$quoted && [dict exists $words $word] ? [dict get $words $word] : ""}]
        if {!$quoted} {
            if {$word in {INSERT REPLACE}} { return [_insert $i] }
            if {$word eq "VALUES" && ([_is [expr {$i + 1}] (] || [_is [expr {$i + 1}] ROW])} { return [_values $i] }
            if {$word eq "CASE"} {
                _push CASE
                # CASE a WHEN …: what a is compared with is one expression with it
                set T($S(depth),kept) [expr {[_is [expr {$i + 1}] WHEN] ? "none" : ""}]
                return $i
            }
            if {$word eq "END" && $T($d,is) eq "CASE"} { _pop; return $i }
        }
        if {$does in {"" none}} {
            if {$word eq "BETWEEN" && $does ne ""} { set T($d,between) 1 }
            if {$word eq "TABLE" && !$quoted && [_is [expr {$i - 1}] (]} { _add T($d,cols) ? 0 } ;# (TABLE t) = ?
            if {$does ne ""} { return $i }
            # (a name before a bracket is a function's, one before a dot a table's, one after :: a type's)
            set text [lindex $S(texts) $i]
            if {[_is [expr {$i + 1}] (]} {
                if {[::lyn::redact::is_sensitive $text]} { _add T($d,cols) $text 0 } ;# set_password(?, ?)
            } elseif {![_is [expr {$i + 1}] .] && ![_is [expr {$i - 1}] ::]} {
                if {$T($d,query) && $T($d,tables) eq "" && [dict size $T($d,cols)] && [_is [expr {$i - 1}] AS]} {
                    set known [expr {[dict exists $S(aliases) $word] ? [dict get $S(aliases) $word] : [dict create]}]
                    foreach name [dict keys $T($d,cols)] { _add known $name 0 }
                    dict set S(aliases) $word $known
                }
                _add T($d,cols) $text 0
                set T($d,fresh) 0
            }
        } elseif {$word eq "AND" && $T($d,between)} {
            set T($d,between) 0 ;# BETWEEN ? AND ?
        } elseif {$T($d,is) eq "CASE" && $word in {WHEN THEN ELSE}} {
            _when $word
        } elseif {$word in {AND OR}} {
            _end
        } elseif {(($does eq "any" || $T($d,query)) && !($word in {FROM ON} && [_is [expr {$i - 1}] DISTINCT])
            && ($word ne "WITH" || (![dict size $T($d,cols)] && ![llength $T($d,marks)]))) || ($word eq "WITH" && $T($d,fresh))} {
            _clause $word
        }
        return $i
    }

    # What begins with one of a query's words
    proc _clause {word} {
        variable S; variable T; variable words
        _end
        set d $S(depth)
        if {$T($d,is) eq "CASE"} { set S(broken) 1 }
        if {$word in {SELECT WITH UPDATE DELETE VALUES}} { set T($d,query) 1 }
        set T($d,gives) [expr {$word in {SELECT VALUES} || !$T($d,query)}]
        set T($d,list) [expr {$word eq "SELECT" ? $T($d,into) : "none"}]
        set T($d,item) 0
        set T($d,tables) [expr {$word ne "" && [dict get $words $word] eq "tables" ? $word : ""}]
        set T($d,fresh) [expr {$word in {UNION INTERSECT EXCEPT MINUS}}]
    }

    # CASE [a] WHEN … THEN … ELSE …: its value is one after THEN or ELSE, the others are only looked at
    proc _when {word} {
        variable S; variable T
        set d $S(depth)
        set kept $T($d,kept)
        if {$kept eq "none"} {
            _end
        } elseif {$word eq "WHEN" && $kept ne ""} {
            _end
            foreach k {cols marks at} v $kept { set T($d,$k) $v }
            set T($d,kept) ""
        } elseif {$word ne "WHEN" && !$T($d,gives)} {
            set T($d,kept) [list $T($d,cols) $T($d,marks) $T($d,at)]
            foreach k {cols marks at} { set T($d,$k) "" }
        } elseif {$word ne "WHEN"} { _end }
        set T($d,gives) [expr {$word ne "WHEN"}]
    }

    proc _add {var name bracket} {
        variable S; variable T; variable most
        upvar 1 $var names
        if {![dict exists $names $name] && [dict size $names] >= $most} { set name ? }
        dict set names $name [expr {![dict exists $names $name] || [dict get $names $name] == $bracket ? $bracket : -1}]
    }

    proc _push {is {list none}} {
        variable S; variable T; variable deepest
        if {$S(depth) >= $deepest} { _stop }
        set in ""; set source ""; set into none
        set d $S(depth)
        if {$d >= 0} {
            if {$T($d,at) eq ""} {
                set T($d,at) [llength $S(expressions)]
                lappend S(expressions) ""
            }
            set in $T($d,at)
            set source [expr {$T($d,tables) ne "" ? $T($d,tables) : $T($d,query) && $list eq "none" ? "" : $T($d,source)}]
            if {$is eq "(" && $T($d,fresh)} { set into $T($d,into) }
        }
        set d [incr S(depth)]
        foreach {k v} [list is $is number [incr S(brackets)] in $in source $source query [expr {$is eq "" || $list ne "none"}] given "" into $into list $list item 0 kept none \
            cols "" marks "" at "" between 0 gives [expr {$is in {( "\["}}] tables "" fresh [expr {$is eq "("}]] { set T($d,$k) $v }
    }

    proc _pop {} {
        variable S; variable T
        if {$S(depth) == 0} { return }
        _end
        set d $S(depth)
        if {$T($d,kept) ni {"" none}} {
            foreach k {cols marks at} v $T($d,kept) { set T($d,$k) $v }
            set T($d,gives) 0
            _end
        }
        set up [incr S(depth) -1]
        foreach name [dict keys $T($d,given)] { _add T($up,cols) $name $T($d,number) } ;# LOWER(token) = ?
        set T($up,fresh) 0
    }

    proc _first {name names} {
        set out [dict create $name 0]
        dict for {k v} $names { if {$k ne $name} { dict set out $k $v } }
        return $out
    }

    # The expression that was read ends here
    proc _end {} {
        variable S; variable T
        set d $S(depth)
        if {$T($d,gives)} { foreach name [dict keys $T($d,cols)] { _add T($d,given) $name 0 } }
        if {[llength $T($d,marks)] || $T($d,at) ne ""} {
            set names $T($d,cols)
            if {$T($d,tables) ne "" && $T($d,at) ne ""} { dict set names ? 0 } ;# FROM unnest(?, ?) AS new (id, t)
            # A value of a query that is one of the tables of another: where that puts it isn't followed. MERGE's USING calls its
            # values what the table does
            set value [expr {$T($d,source) ne "" && $T($d,query) && ($T($d,list) ne "none" || $T($d,gives))}]
            if {$value && ($T($d,source) ne "USING" || (![dict size $names] && $T($d,list) eq "none"))} { set names [_first ? $names] }
            switch -- [lindex $T($d,list) 0] {
                later { set names [_first "\x00[lindex $T($d,list) 1] $T($d,item)" $names] }
                is {
                    set columns [lindex $T($d,list) 1]
                    set names [_first [expr {[lindex $columns $T($d,item)] ne "" ? [lindex $columns $T($d,item)] : "?"}] $names]
                }
            }
            set in [expr {$T($d,source) ne "" && $T($d,query) && !$value ? "" : $T($d,in)}]
            set expression [list $names $in [expr {![dict size $T($d,given)] && $T($d,is) ne "CASE" ? 0 : $T($d,number)}] [expr {$value ? "brackets" : "all"}]]
            if {$T($d,at) ne ""} {
                lset S(expressions) $T($d,at) $expression
                set at $T($d,at)
            } else {
                # (alike ones once: a statement may have thousands of values)
                set key [list [lrange $expression 1 end] [dict keys $names]]
                if {![dict exists $S(alike) $key]} {
                    dict set S(alike) $key [llength $S(expressions)]
                    lappend S(expressions) $expression
                }
                set at [dict get $S(alike) $key]
            }
            foreach place $T($d,marks) { dict set S(places) $place $at }
        }
        foreach k {cols marks at} { set T($d,$k) "" }
        set T($d,between) 0
        set T($d,fresh) 0
    }

    proc _result {} {
        variable S
        set around [list]
        set columns [list]
        foreach e $S(expressions) {
            foreach {names in bracket sees} $e {}
            set all [dict create]
            if {$in ne ""} { ;# (what a bracket is in has a lower number, so it is known by now)
                set outer [lindex $S(expressions) $in 0]
                if {$bracket ni [dict values $outer]} { set bracket 0 }
                set key [list $in $bracket $sees]
                if {![info exists seen($key)]} { set seen($key) [_around [lindex $around $in] $outer $bracket $sees] }
                set all $seen($key)
            }
            lappend around $all
            foreach name [dict keys $names] { if {![dict exists $all $name]} { dict set all $name 0 } }
            lappend columns [_told [dict keys $all]]
        }
        set out [list]
        if {$S(numbered)} {
            # With SQLite's numbers: the named ones first, then one for each number, which can stand in several places
            set numbered [dict create]
            set place -1
            foreach name $S(names) {
                set mine [lindex $columns [dict get $S(places) [incr place]]]
                if {$name ne ""} { lappend out [list $name $mine]; continue }
                set n [dict get $S(numbers) $place]
                foreach c $mine { set of($n,$c) 1 }
                if {![dict exists $numbered $n]} { dict set numbered $n [list] }
                if {![info exists done($n,$mine)]} { set done($n,$mine) 1; dict lappend numbered $n {*}$mine }
            }
            for {set n 1} {$n <= $S(highest)} {incr n} {
                lappend out [list "" [expr {[dict exists $numbered $n] ? [_unique [dict get $numbered $n]] : "?"}]]
            }
            return $out
        }
        set place -1
        foreach name $S(names) { lappend out [list $name [lindex $columns [dict get $S(places) [incr place]]]] }
        return $out
    }

    proc _unique {list} {
        set out [dict create]
        foreach v $list { dict set out $v 1 }
        return [dict keys $out]
    }

    # The columns that an expression has from those around it: without what they have from its own bracket. In
    # (a = ? OR token = ?) the first value isn't the token
    proc _around {around names bracket sees} {
        dict for {name from} $names {
            if {($bracket == 0 || $from != $bracket) && ($sees eq "all" || $from != 0)} { _add around $name 0 }
        }
        return $around
    }

    # The names, those that came after the rows in their place, with the columns that they stand for
    proc _told {names} {
        variable S
        set told [dict create]
        foreach name $names {
            if {[string index $name 0] eq "\x00"} {
                foreach {n item} [split [string range $name 1 end]] {}
                set name [lindex $S(later) $n $item]
                if {$name eq ""} { set name ? }
            }
            dict set told $name 0
        }
        if {![dict size $S(aliases)]} { return [dict keys $told] }
        set all [dict keys $told]
        for {set i 0} {$i < [llength $all]} {incr i} {
            set alias [string toupper [lindex $all $i]]
            if {![dict exists $S(aliases) $alias]} { continue }
            foreach name [dict keys [dict get $S(aliases) $alias]] {
                if {![dict exists $told $name]} { _add told $name 0; set all [dict keys $told] }
            }
        }
        return $all
    }

    # INSERT [OR …|IGNORE] INTO table [AS alias] [(columns)], then VALUES (…), (…), or SELECT …, or SET column = …
    proc _insert {at} {
        variable S; variable T; variable before_table
        set i [expr {$at + 1}]
        if {[_is $i (]} {
            # Either MERGE's INSERT (columns) VALUES (…), or the function INSERT(…) or REPLACE(…)
            foreach {columns i} [_names $i] {}
            return [if {[_is $i VALUES]} { _rows [expr {$i + 1}] [list is $columns] } else { set at }]
        }
        while {[lindex $S(types) $i] eq "word" && [lindex $S(uppers) $i] in $before_table} { incr i }
        for {incr i} {[_is $i .]} {incr i 2} {} ;# schema.table
        if {[_is $i AS]} { incr i 2 }
        foreach {columns i} [_names $i] {}
        set d $S(depth)
        set T($d,query) 1
        set T($d,source) ""
        set T($d,in) "" ;# (WITH x AS (INSERT …): the values are stored, whatever x is used for)
        # What may come first: OUTPUT (SQL Server), OVERRIDING … VALUE (PostgreSQL)
        while {$i < $S(count) && ![_is $i VALUES] && ![_is [expr {$i + 1}] (] && ![_is $i SELECT] && ![_is $i SET] && ![_is $i WITH] && ![_is $i (]} { incr i }
        if {[_is $i VALUES] || [_is $i VALUE]} { return [_rows [expr {$i + 1}] [list is $columns]] } ;# (MySQL has both)
        _clause ""
        set T($d,fresh) 1
        set T($d,into) [list is $columns]
        return [expr {$i - 1}]
    }

    # Rows of values from token $i on, for `columns` as `list` has them. Returns the last token
    proc _rows {i columns} {
        variable S
        _clause VALUES
        set depth $S(depth)
        while 1 {
            if {[_is $i ROW]} { incr i }
            if {![_is $i (]} { return [expr {$i - 1}] }
            _push VALUES $columns
            for {incr i} {$i < $S(count) && !([_is $i )] && $S(depth) == $depth + 1)} {incr i} { set i [_token $i] }
            if {$i >= $S(count)} { set S(broken) 1 }
            _pop
            if {![_is [expr {$i + 1}] ,]} { return $i }
            incr i 2
        }
    }

    # VALUES that aren't an INSERT's: (VALUES (?, ?)) AS source (id, token), and MySQL's VALUES(column)
    proc _values {i} {
        variable S; variable T
        if {[_is [expr {$i + 3}] )] && [lindex $S(types) [expr {$i + 2}]] ni {mark named}} { return $i }
        set into $T($S(depth),into)
        if {$into ne "none"} { return [_rows [expr {$i + 1}] $into] }
        set number [llength $S(later)]
        lappend S(later) [list]
        set end [_rows [expr {$i + 1}] [list later $number]]
        set at [expr {$end + 1}]
        if {[_is $at )]} {
            incr at [expr {[_is [expr {$at + 1}] AS] ? 3 : 2}]
            foreach {columns after} [_names $at] {}
            if {$after != $at} {
                lset S(later) $number $columns
                _pop
                return [expr {$after - 1}]
            }
        }
        return $end
    }

    # {names after}: the names in the bracket at $i, and what comes after it; {{} $i} when it isn't a list of names
    proc _names {i} {
        variable S
        if {![_is $i (]} { return [list {} $i] }
        set names [list ""]
        for {set at [expr {$i + 1}]} {$at < $S(count) && ![_is $at )]} {incr at} {
            if {[lindex $S(types) $at] in {word quoted} && [lindex $names end] eq ""} {
                lset names end [lindex $S(texts) $at]
            } elseif {[_is $at ,]} {
                lappend names ""
            } else { return [list {} $i] }
        }
        return [list $names [expr {$at + 1}]]
    }
}
