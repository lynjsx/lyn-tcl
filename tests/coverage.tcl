#!/usr/bin/env tclsh
# tests/coverage.tcl — Which lines of lib/ and bin/ the tests run. There is no usual tool for Tcl, so this one copies the
# project, puts a counter in front of every command of the copy and runs the tests in the copy: also what the tests start
# as programs of their own (lynt serve, lynt new) is counted. Nothing of it is in the framework.
#
#   tclsh tests/coverage.tcl [--min=90] [--root=folder] [--jobs=3] [--against=origin/main] [--show=file.tcl] [suite.tcl …]
#
# --min fails under that share of lines; --against also tells how many of the lines changed since a commit ran.
# A line counts when a command starts on it. `proc` and `namespace eval` themselves don't: loading a file runs them.

namespace eval ::cover {
    variable id 0
    variable places [dict create]    ;# file -> {line id …}
    variable inserts [list]

    # Where the braces that open at `at` close
    proc close_brace {text at} {
        set depth 0
        while {[regexp -indices -start $at {[\\\u007b\u007d]} $text m]} {
            set at [lindex $m 0]
            switch -- [string index $text $at] {
                "\\" { incr at 2; continue }
                "\u007b" { incr depth }
                "\u007d" { if {[incr depth -1] == 0} { return $at } }
            }
            incr at
        }
        error "A brace isn't closed"
    }

    # Commands from `at` on, until `end`, or the ] that closes them (nested). Returns where they end.
    proc script {text at end line_starts nested counted} {
        variable inserts; variable id
        while {$at < $end} {
            set ch [string index $text $at]
            if {[string is space $ch] || $ch eq ";"} { incr at; continue }
            if {$nested && $ch eq "\]"} { return $at }
            if {$ch eq "\\" && [string index $text [expr {$at + 1}]] eq "\n"} { incr at 2; continue }
            if {$ch eq "#"} {
                while {$at < $end && [string index $text $at] ne "\n"} { if {[string index $text $at] eq "\\"} { incr at }; incr at }
                continue
            }
            set from $at
            set words [list]
            while {$at < $end} {
                set ch [string index $text $at]
                if {$ch eq "\n" || $ch eq ";" || ($nested && $ch eq "\]")} { break }
                if {$ch eq "\\" && [string index $text [expr {$at + 1}]] eq "\n"} { incr at 2; continue }
                if {[string is space $ch]} { incr at; continue }
                set start $at
                if {$ch eq "\u007b" && [string range $text $at $at+2] ne "\u007b*\u007d"} {
                    set at [expr {[close_brace $text $at] + 1}]
                    lappend words [list brace [expr {$start + 1}] [expr {$at - 1}]]
                } elseif {$ch eq "\""} {
                    incr at
                    while {[set c [string index $text $at]] ne "\"" && $at < $end} {
                        if {$c eq "\\"} { incr at 2 } elseif {$c eq "\["} { set at [expr {[script $text [expr {$at + 1}] $end $line_starts 1 0] + 1}] } else { incr at }
                    }
                    incr at
                    lappend words [list quote [expr {$start + 1}] [expr {$at - 1}]]
                } else {
                    if {$ch eq "\u007b"} { incr at 3 }
                    while {$at < $end} {
                        set c [string index $text $at]
                        if {[string is space $c] || $c eq ";" || ($nested && $c eq "\]")} { break }
                        if {$c eq "\\"} {
                            if {[string index $text [expr {$at + 1}]] eq "\n"} { break }
                            incr at 2
                        } elseif {$c eq "\["} { set at [expr {[script $text [expr {$at + 1}] $end $line_starts 1 0] + 1}]
                        } elseif {$c eq "\$" && [string index $text [expr {$at + 1}]] eq "\u007b"} { set at [expr {[string first "\u007d" $text $at] + 1}]
                        } elseif {$c eq "\u007b"} { set at [expr {[close_brace $text $at] + 1}]
                        } else { incr at }
                    }
                    lappend words [list bare $start $at]
                }
            }
            if {[llength $words] == 0} { continue }
            set name [string trimleft [string range $text [lindex $words 0 1] [expr {[lindex $words 0 2] - 1}]] :]
            if {$counted && $name ni {proc namespace variable}} { incr id; lappend inserts [list $from $id] }
            bodies $text $name $words $line_starts
        }
        return $at
    }

    proc body {text word line_starts} { if {[lindex $word 0] eq "brace"} { script $text [lindex $word 1] [lindex $word 2] $line_starts 0 1 } }

    # The [commands] in an expression in braces
    proc expression {text word line_starts} {
        if {[lindex $word 0] ne "brace"} { return }
        foreach {_ at end} $word {}
        while {$at < $end} {
            switch -- [string index $text $at] {
                "\\" { incr at 2 }
                "\u007b" { set at [expr {[close_brace $text $at] + 1}] }
                "\[" { set at [expr {[script $text [expr {$at + 1}] $end $line_starts 1 0] + 1}] }
                default { incr at }
            }
        }
    }

    proc bodies {text name words line_starts} {
        set last [lindex $words end]
        switch -glob -- $name {
            proc { body $text [lindex $words 3] $line_starts }
            namespace { if {[llength $words] == 4} { body $text $last $line_starts } }
            if {
                expression $text [lindex $words 1] $line_starts
                for {set i 2} {$i < [llength $words]} {incr i} {
                    set w [lindex $words $i]
                    set word [string range $text [lindex $w 1] [expr {[lindex $w 2] - 1}]]
                    if {[lindex $w 0] eq "bare" && $word eq "elseif"} { expression $text [lindex $words [incr i]] $line_starts; continue }
                    body $text $w $line_starts
                }
            }
            while { expression $text [lindex $words 1] $line_starts; body $text $last $line_starts }
            for { body $text $last $line_starts }
            expr - return { foreach w [lrange $words 1 end] { expression $text $w $line_starts } }
            dict { if {[string range $text [lindex $words 1 1] [expr {[lindex $words 1 2] - 1}]] in {for with update}} { body $text $last $line_starts } }
            foreach - uplevel - *remember { body $text $last $line_starts }
            catch - *transaction { body $text [lindex $words 1] $line_starts }
            switch {
                if {[lindex $last 0] ne "brace"} { return }
                if {[lindex $words end-1 0] eq "brace" && [llength $words] > 4} { return }
                # {pattern body pattern body …}
                foreach {_ at end} $last {}
                set pattern 1
                while {$at < $end} {
                    set c [string index $text $at]
                    if {[string is space $c]} { incr at; continue }
                    set from $at
                    if {$c eq "\u007b"} {
                        set at [expr {[close_brace $text $at] + 1}]
                        if {!$pattern} { body $text [list brace [expr {$from + 1}] [expr {$at - 1}]] $line_starts }
                    } elseif {$c eq "\""} {
                        incr at
                        while {[string index $text $at] ne "\""} { if {[string index $text $at] eq "\\"} { incr at }; incr at }
                        incr at
                    } else { while {$at < $end && ![string is space [string index $text $at]]} { if {[string index $text $at] eq "\\"} { incr at }; incr at } }
                    set pattern [expr {!$pattern}]
                }
            }
        }
    }

    # The text of a file with its counters, and in `places` where they are
    proc instrument {text file} {
        variable inserts [list]; variable places; variable id
        script $text 0 [string length $text] {} 0 1
        set out ""; set at 0; set line 1; set list [list]
        foreach e [lsort -integer -index 0 $inserts] {
            foreach {pos n} $e {}
            set part [string range $text $at [expr {$pos - 1}]]
            incr line [expr {[llength [split $part \n]] - 1}]
            append out $part "::cover_hit $n;"
            lappend list $line $n
            set at $pos
        }
        dict set places $file $list
        return [append out [string range $text $at end]]
    }

    proc read_file {path} { set fh [open $path r]; fconfigure $fh -encoding utf-8; set t [read $fh]; close $fh; return $t }
    proc write_file {path text} { set fh [open $path w]; fconfigure $fh -encoding utf-8; puts -nonewline $fh $text; close $fh }

    # Every process writes what it ran at once, once: one that is stopped has written it already
    # (on one line, in front of a file's first: the lines keep their numbers)
    variable counter {if {[info commands ::cover_hit] eq ""} {catch {set ::cover_file [open [file join %DIR% [pid]-[clock clicks]] w]; fconfigure $::cover_file -buffering line}; proc ::cover_hit {n} {if {![info exists ::cover_seen($n)]} {set ::cover_seen($n) 1; catch {puts $::cover_file $n}}}}}

    # A demo of Studio may write no file. It says at the end of its answer what it ran, and the server takes that off again:
    # so the demo is confined here as it always is
    variable said_by_a_demo {
catch {
    set ran [array names ::cover_seen]
    catch {lappend ran {*}[interp eval $box {array names ::cover_seen}]}
    puts -nonewline stdout "\x00ran $ran"
}
}
    variable taken_off {proc ::cover_take {out} {if {![regexp -indices {\x00ran ([0-9 ]*)$} $out all ran]} {return $out}; foreach n [string range $out {*}$ran] {::cover_hit $n}; string range $out 0 [expr {[lindex $all 0] - 1}]}}

    # Replaces what is in the text once. (A tool that finds nothing to replace would measure something else, and not say so)
    proc replace {text old new} {
        if {[llength [split [string map [list $old \x00] $text] \x00]] != 2} { error "coverage.tcl looks for this in the library, once: $old" }
        return [string map [list $old $new] $text]
    }

    # Lines that were added or changed since a commit: {file {line …} …}
    proc changed {root commit} {
        set out [dict create]
        set file ""
        foreach l [split [exec git -C $root diff -U0 $commit -- lib bin] \n] {
            if {[regexp {^\+\+\+ b/(.+)$} $l -> file]} { continue }
            if {[regexp {^@@ -\S+ \+(\d+)(?:,(\d+))? @@} $l -> from n]} {
                if {$n eq ""} { set n 1 }
                for {set i 0} {$i < $n} {incr i} { dict lappend out $file [expr {$from + $i}] }
            }
        }
        foreach f [split [exec git -C $root ls-files --others --exclude-standard lib bin] \n] {
            if {$f eq ""} { continue }
            for {set i 1} {$i <= [llength [split [read_file [file join $root $f]] \n]]} {incr i} { dict lappend out $f $i }
        }
        return $out
    }

    proc main {argv} {
        variable places; variable counter
        set opt [dict create root [file dirname [file dirname [file normalize [info script]]]] min 0 jobs 3 against "" show "" keep ""]
        set suites [list]
        foreach a $argv {
            if {[regexp {^--([a-z]+)=(.*)$} $a -> k v]} { dict set opt $k $v } else { lappend suites $a }
        }
        set root [file normalize [dict get $opt root]]
        set dir [file join [expr {[info exists ::env(TMPDIR)] ? $::env(TMPDIR) : "/tmp"}] "lyn-coverage-[pid]-[clock clicks]"]
        set copy [file join $dir lyn]
        set hits [file join $dir hits]
        file mkdir $copy $hits
        if {[dict get $opt keep] eq ""} { exec /bin/sh $root/tests/tidy.sh [pid] $dir </dev/null >/dev/null 2>/dev/null & }
        foreach f [glob -directory $root *] { if {[file tail $f] ne "node_modules"} { file copy $f $copy } }
        foreach f [glob -nocomplain -types {f hidden} -directory $root *] { if {[file tail $f] ni {.git}} { file copy $f $copy } }
        if {[file isdirectory $root/node_modules]} { file link -symbolic $copy/node_modules $root/node_modules }
        foreach f [concat [lsort [glob -directory $copy/lib/lyn *.tcl]] [list $copy/bin/lynt]] {
            set rel [string range $f [expr {[string length $copy] + 1}] end]
            if {$rel eq "lib/lyn/lyn.tcl"} { continue }
            write_file $f "[string map [list %DIR% [list $hits]] $counter]; [instrument [read_file $f] $rel]"
        }
        variable said_by_a_demo; variable taken_off
        write_file $copy/lib/lyn/demo_child.tcl "[read_file $copy/lib/lyn/demo_child.tcl]$said_by_a_demo"
        write_file $copy/lib/lyn/demo.tcl "$taken_off; [replace [read_file $copy/lib/lyn/demo.tcl] {[::lyn::util::text $out]} {[::lyn::util::text [::cover_take $out]]}]"
        # The counters need no line of their own, so error messages keep the right line. In bin/lynt they come after its first
        # comment, which sh reads
        set lynt [read_file $copy/bin/lynt]
        set at [string first "#!/bin/sh" $lynt]
        set end [string first "\n\n" $lynt $at]
        write_file $copy/bin/lynt [string range $lynt $at $end][string range $lynt 0 $at-1][string range $lynt $end+1 end]
        file attributes $copy/bin/lynt -permissions 0755

        set runner $copy/tests/run_all.tcl
        if {[llength $suites] == 0} {
            regexp {set _suites \{(.*?)\}} [read_file $runner] -> suites
            set suites [concat {*}[list $suites]]
        }
        # The suites in some processes side by side, the next one as soon as a process is done
        set ::env(LYN_COVERAGE) 1   ;# (for tests that measure how long something takes)
        set ::cover::waiting $suites
        set ::cover::running 0
        set ::cover::bad 0
        for {set i 0} {$i < [dict get $opt jobs]} {incr i} { next $runner $dir }
        while {$::cover::running > 0} { vwait ::cover::running }

        set seen [dict create]
        foreach f [glob -nocomplain -directory $hits *] { foreach n [split [read_file $f] \n] { dict set seen $n 1 } }
        set changed [expr {[dict get $opt against] eq "" ? [dict create] : [changed $root [dict get $opt against]]}]
        set total 0; set ran 0; set cTotal 0; set cRan 0; set tTotal 0; set tRan 0
        puts [format "\n%-28s %8s %8s %7s" file lines ran share]
        dict for {file list} $places {
            set lines [dict create]
            foreach {line n} $list {
                incr cTotal
                set hit [dict exists $seen $n]
                incr cRan $hit
                dict set lines $line [expr {$hit || ([dict exists $lines $line] && [dict get $lines $line])}]
            }
            set n [dict size $lines]; set r 0
            set missed [list]
            dict for {line hit} $lines { if {$hit} { incr r } else { lappend missed $line } }
            incr total $n; incr ran $r
            puts [format "%-28s %8d %8d %6.1f%%" $file $n $r [expr {$n ? 100.0 * $r / $n : 100}]]
            if {[dict exists $changed $file]} {
                set mt [list]
                foreach line [dict get $changed $file] {
                    if {![dict exists $lines $line]} { continue }
                    incr tTotal
                    if {[dict get $lines $line]} { incr tRan } else { lappend mt $line }
                }
                if {[llength $mt]} { puts "    changed, not run: [join $mt { }]" }
            }
            if {[dict get $opt show] in [list all [file tail $file]]} { puts "    not run: [join $missed { }]" }
        }
        set share [expr {100.0 * $ran / $total}]
        puts [format "\nLines: %d of %d ran, %.2f%%. Commands: %d of %d, %.2f%%." $ran $total $share $cRan $cTotal [expr {100.0 * $cRan / $cTotal}]]
        if {$tTotal} { puts [format "Lines changed since %s: %d of %d ran, %.2f%%." [dict get $opt against] $tRan $tTotal [expr {100.0 * $tRan / $tTotal}]] }
        if {[dict get $opt keep] eq ""} { file delete -force $dir } else { puts "Kept in $dir" }
        if {$::cover::bad} { puts stderr "Some tests failed"; exit 1 }
        if {$share < [dict get $opt min]} { puts stderr [format "The tests run %.2f%% of the lines, less than %s%%" $share [dict get $opt min]]; exit 1 }
    }

    proc next {runner dir} {
        if {[llength $::cover::waiting] == 0} { return }
        set suite [lindex $::cover::waiting 0]
        set ::cover::waiting [lrange $::cover::waiting 1 end]
        set chan [open "|[list [info nameofexecutable] $runner $suite 2>@1]" r]
        fconfigure $chan -blocking 0
        set ::cover::said($chan) ""
        incr ::cover::running
        fileevent $chan readable [list ::cover::more $chan $suite $runner $dir]
    }

    proc more {chan suite runner dir} {
        append ::cover::said($chan) [read $chan]
        if {![eof $chan]} { return }
        fconfigure $chan -blocking 1
        set bad [catch {close $chan}]
        set text $::cover::said($chan)
        set line "stopped"
        regexp -line {^TOTAL: .*$} $text line
        puts "$suite: $line"
        flush stdout
        if {$bad || $line eq "stopped"} { set ::cover::bad 1; puts [string range $text end-6000 end] }
        next $runner $dir
        incr ::cover::running -1
    }
}

::cover::main $argv
