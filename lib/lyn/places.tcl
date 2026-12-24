# lib/lyn/places.tcl — Which statement of a source file an error comes from, read from Tcl's own trace of it.
#
# A trace goes from the inside out: the start of the statement that failed, then the body it stands in with its line there
# ((procedure "save" line 3)), then the statement that called this one, and so on. In between there can be blocks, such as the one
# given to ::lyn::db::transaction (("uplevel" body line 2)). Their lines count from the block's own start, and the body
# that has the block comes further out.

namespace eval ::lyn::places {
    variable bodies [dict create]   ;# command -> {file, line where its body starts, body}

    proc remember {command file line body} { variable bodies; dict set bodies $command [list $file $line $body] }
    proc forget {} { variable bodies; set bodies [dict create] }

    # A trace that begins with its place, see ::lyn::compiler::_rethrow
    proc mark {trace place} { return "$place: $trace" }
    # (errors of the compiler and in markup begin with their place anyway, with the column)
    proc marked {trace} { return [expr {[regexp "^(\[^\\n\]+?$::lyn::sources::pattern:\[0-9\]+):(?:\[0-9\]+:)? " $trace -> place] ? $place : ""}] }

    # "file:line" of an error, "" if it comes from no source file
    proc of {trace} {
        set place [marked $trace]
        return [expr {$place eq "" ? [find $trace] : $place}]
    }

    # What an error says, for its developer: with its place, unless the text has that itself
    proc told {text trace {before " ("} {after ")"}} {
        set place [of $trace]
        return [expr {$place eq "" || [string first $place $text] >= 0 ? $text : "$text$before$place$after"}]
    }

    # "file:line" of the innermost statement in a source file, "" if none is in this trace. The Tcl lines of a component run without a
    # name: own is what `apply` got, and {file, line where they start, the lines}
    proc find {trace {own ""}} {
        variable bodies
        set statement ""
        set block ""     ;# {line statement} inside a block whose body is still to come
        set around ""    ;# the statement that ran the block, in case no source file has the block itself
        set lines [split $trace \n]
        for {set i 0} {$i < [llength $lines]} {incr i} {
            set line [lindex $lines $i]
            if {$line in {"    while executing" "    invoked from within" "    while compiling"}} {
                incr i
                set statement [_beginning [lindex $lines $i]]
                continue
            }
            if {![string match "    (*" $line]} { continue }
            if {[string match "    (lambda term \"*" $line]} {
                while {![regexp {" line [0-9]+\)$} $line] && $i < [llength $lines]} { incr i; append line \n [lindex $lines $i] }
            }
            if {![regexp {^    \((.*) line ([0-9]+)\)$} $line -> what n]} { continue }
            if {[regexp {^procedure "(.*)"$} $what -> name]} {
                set found [_named $name]
            } elseif {$own ne "" && [regexp {^lambda term "(.*)"$} $what -> text] && [string first [string range $text 0 end-4] [lindex $own 0]] == 0} {
                set found [list [lindex $own 1]]
            } else {
                set block [expr {$block eq "" ? [list $n $statement] : [list [expr {[lindex $block 0] + $n - 1}] [lindex $block 1]]}]
                continue
            }
            foreach body $found {
                foreach {file first text} $body {}
                set text [split $text \n]
                if {![_stands $statement $text $n]} { continue }
                set at [expr {$block eq "" ? $n : [_inside $text $n $statement {*}$block]}]
                if {$at ne ""} { return "$file:[expr {$first + $at - 1}]" }
                if {$around eq ""} { set around "$file:[expr {$first + $n - 1}]" }
            }
        }
        return $around
    }

    # The start of a statement in a trace, which has it in quotes and cuts it after 150 bytes
    proc _beginning {line} {
        regsub {(\.\.\.)?"$} [string range $line 1 end] "" line
        return [string range $line 0 36]
    }

    # The bodies that a procedure's name can mean. A trace has the name as the statement wrote it
    proc _named {name} {
        variable bodies
        if {[dict exists $bodies $name]} { return [list [dict get $bodies $name]] }
        set out [list]
        set end [expr {[string length $name] + 1}]
        dict for {command body} $bodies { if {[string range $command end-$end end] eq "::$name"} { lappend out $body } }
        return $out
    }

    proc _stands {statement lines n} { return [expr {$n <= [llength $lines] && ($statement eq "" || [string first $statement [lindex $lines $n-1]] >= 0)}] }

    # The line of a body for a statement on line k of a block, which is a part of the statement `outer` on line n, "" if the block isn't.
    # In a block, Tcl counts a line that ends with a backslash and the next one as one
    proc _inside {lines n outer k statement} {
        set all [string range [lindex $lines $n-1] [string first $outer [lindex $lines $n-1]] end]\n
        for {set start $n} {$start <= [llength $lines]} {incr start} {
            set at $start
            for {set left $k} {$left > 0 && $at <= [llength $lines]} {incr at} {
                if {$left == 1 && [_stands $statement $lines $at]} { return $at }
                if {![_goes_on [lindex $lines $at-1]]} { incr left -1 }
            }
            if {[info complete $all]} { break }
            append all [lindex $lines $start] \n
        }
        return ""
    }
    proc _goes_on {line} { return [expr {[regexp {\\+$} $line end] && [string length $end] % 2}] }
}
