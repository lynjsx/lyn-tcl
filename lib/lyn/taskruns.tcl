# lib/lyn/taskruns.tcl — Lyn Studio's Schedules page: the scheduled tasks with what is known of their runs, and Run now.
#
# Run now starts `lynt schedule:run` for one task, a process of its own: the task runs as it does from the scheduler (nobody is
# signed in, there is no request), one that calls exit or crashes doesn't take the server along, and a long one goes on when
# Studio has stopped waiting. Tcl opens its sockets and files so that such a process doesn't have them too.

namespace eval ::lyn::taskruns {
    variable wait_ms 3000    ;# the server answers one request at a time, so nobody else meanwhile
    variable still_running "Not run: it is still running"

    # What schedules/run takes: the task's position and name, so that the id of a task that was moved or renamed since finds
    # nothing rather than another one
    proc id {index task} { return "$index:[dict get $task name]" }

    # The position of the task with an id, or -1
    proc find {id} {
        set i 0
        foreach t [::lyn::schedule::list_tasks] {
            if {[id $i $t] eq $id} { return $i }
            incr i
        }
        return -1
    }

    proc listing {dir} {
        set tasks [::lyn::schedule::list_tasks]
        set runs [if {$dir ne ""} {::lyn::activity::runs $dir}]
        set out [list]
        set i 0
        foreach t $tasks key [::lyn::activity::task_keys $tasks] {
            foreach {running last} [if {[dict exists $runs $key]} {dict get $runs $key} else {format %s {0 {}}}] break
            set problem [::lyn::schedule::problem [dict get $t expression]]
            set next [::lyn::schedule::next_run [dict get $t expression]]
            lappend out [::lyn::json::obj id [::lyn::json::jstr [id $i $t]] name [::lyn::json::jstr [dict get $t name]] \
                description [::lyn::json::jmaybe [dict get $t description]] expression [::lyn::json::jstr [dict get $t expression]] timezone [::lyn::json::jstr UTC] \
                problem [if {$problem eq ""} {::lyn::json::jnull} else {::lyn::json::jstr [::lyn::mask::message $problem]}] \
                nextRun [if {$next eq ""} {::lyn::json::jnull} else {::lyn::json::jint $next}] running [::lyn::json::jbool $running] lastRun [_last $last]]
            incr i
        }
        return [::lyn::json::jarr $out]
    }

    proc _last {last} {
        if {![llength $last]} { return [::lyn::json::jnull] }
        foreach {at status ms error} $last break
        return [::lyn::json::obj startedAt [::lyn::json::jint $at] status [::lyn::json::jstr $status] durationMs [_ms $ms] error [::lyn::json::jmaybe $error]]
    }
    proc _ms {ms} { return [if {$ms eq ""} {::lyn::json::jnull} else {::lyn::json::jdouble $ms}] }

    proc _answer {status {ms ""} {error ""}} {
        return [::lyn::json::obj ok [::lyn::json::jbool [expr {$status in {ran running}}]] status [::lyn::json::jstr $status] durationMs [_ms $ms] error [::lyn::json::jmaybe $error]]
    }

    # Runs the task with this id and waits for its end, but not for ever. proj: the project, or ""
    proc run {proj id} {
        variable wait_ms
        if {$proj eq ""} { return [_answer failed "" "The task didn't run: this app has no project folder that `lynt schedule:run` could start it from"] }
        set dir [::lyn::activity::dir_of [dict get $proj cacheDir]]
        set began [clock microseconds]
        set result [file join $dir runs [::lyn::activity::_stamp $began].tmp]
        if {[catch {
            # The process writes its result there, and nowhere when nobody waits any more. That of a server which died is deleted
            # with the other unfinished files of this folder
            _make_folder $dir
            close [open $result {WRONLY CREAT EXCL} 0600]
            _start [dict get $proj rootDir] $id $result
        } pipe]} {
            catch {file delete $result}
            return [_answer failed "" "The task didn't run: [::lyn::mask::message $pipe]"]
        }
        set until [expr {[clock milliseconds] + $wait_ms}]
        set code ""
        while {[set said [_said $result]] eq "" && $code eq "" && [clock milliseconds] < $until} {
            if {[gets $pipe line] >= 0} { set code $line } elseif {[eof $pipe]} { set code "?" } else { after 20 }
        }
        # (it may have answered just before it ended)
        if {$said eq ""} { set said [_said $result] }
        catch {close $pipe}
        file delete $result
        if {$said ne ""} { return [_answer {*}$said] }
        if {$code eq ""} { return [_answer running] }
        set why "The task ended its process ([expr {[string is integer -strict $code] && $code > 128 ? "signal [expr {$code - 128}]" : "exit code $code"}])"
        set tasks [::lyn::schedule::list_tasks]
        set keys [::lyn::activity::task_keys $tasks]
        ::lyn::activity::run_died $dir [lindex $keys [find $id]] $began $why $keys
        return [_answer failed "" $why]
    }

    # Makes the folder of the runs, for this user only
    proc _make_folder {dir} { foreach d [list $dir [file join $dir runs]] { ::lyn::activity::_make_private $d } }

    # {status durationMs error} once the process has said it, or ""
    proc _said {result} {
        # (the task may have cleared the folder)
        if {[catch {open $result rb} fh]} { return "" }
        set text [::lyn::util::text [read $fh]]
        close $fh
        return [if {[string index $text end] eq "\n"} {string range $text 0 end-1}]
    }

    # Starts the process. The channel gives the code it ends with, and never waits. What the task prints is for the server's log
    proc _start {root id result} {
        set command [list [info nameofexecutable] [file join [::lyn::root_dir] bin lynt] schedule:run $root --task=[::lyn::crypto::hex_encode [::lyn::util::utf8 $id]] --result=$result]
        set pipe [open |[list /bin/sh -c {exec 3>&1 >&2; "$@" 3>&-; echo "$?" >&3} sh {*}$command </dev/null 2>@stderr] r]
        fconfigure $pipe -blocking 0
        return $pipe
    }

    # What that process does. load: a command that loads the app, which registers its tasks
    proc run_here {cacheDir task result load} {
        variable still_running
        set lock ""
        set said [list failed ""]
        if {[catch {
            # One Run now of a task at a time: a second click is a mistake
            set dir [::lyn::activity::dir_of $cacheDir]
            _make_folder $dir
            set lock [::lyn::filelock::take [file join $dir runs [string range [::lyn::crypto::sha256_hex $task] 0 39].lock] 100]
        } why]} {
            lappend said "The task didn't run: [::lyn::mask::message $why]"
        } elseif {$lock eq ""} {
            set said [list skipped "" $still_running]
        } elseif {[catch {uplevel #0 $load} why]} {
            lappend said "The app didn't start: [::lyn::mask::message $why]"
        } elseif {[set at [find [::lyn::util::text [::lyn::crypto::hex_decode $task]]]] < 0} {
            lappend said {`lynt schedule:run` doesn't know this task: register it in the file that "bootstrap" in lyn.json names}
        } else {
            # (who sees that it has ended can click again: the lock is given back before)
            set tasks [::lyn::schedule::list_tasks]
            set ran [::lyn::schedule::run_now [lindex $tasks $at] [lindex [::lyn::activity::task_keys $tasks] $at] [list ::lyn::filelock::free $lock]]
            set said [list [dict get $ran status] [dict get $ran durationMs] [if {[dict get $ran status] eq "failed"} {::lyn::mask::message [dict get $ran error]}]]
        }
        ::lyn::filelock::free $lock
        catch {
            set fh [open $result {WRONLY}]
            # (in one piece: who waits reads it meanwhile)
            fconfigure $fh -translation binary -buffersize 1000000
            puts -nonewline $fh [::lyn::util::utf8 "$said\n"]
            close $fh
        }
        return [lindex $said 0]
    }
}
