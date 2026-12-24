# lib/lyn/activity.tcl — What Lyn Studio keeps itself so that its Activity pages have something to show: the last mails, and the
# last run of each scheduled task. In files in the cache folder (.lyn-cache/studio), because mail is mostly sent by
# `lynt queue:work` and tasks run in `lynt schedule:run`, which are other processes than the server.
#
# Mails hold sign-in and reset links and people's addresses, so nothing is kept unless all of this is so:
#
#   - it isn't production;
#   - on.json says so, for this machine and a time that isn't over. The server writes it when it starts, and each request that
#     Studio answers makes it last 24 hours from then. A process without APP_ENV can't tell where it is, and a folder copied to
#     a server would go on collecting mail there;
#   - the process is a server or one of the `lynt` commands (keep_in), not a test run.
#
# Keeping never changes what the app does: every failure here is silent, and no lock is waited for longer than half a second.

namespace eval ::lyn::activity {
    variable keep_in ""     ;# the folder of this process, once it keeps
    variable seconds 86400
    variable mails 50
    variable mail_bytes 8388608
    variable body_bytes 262144
    variable characters 1000
    variable items 100
    variable died "The task's process ended before it finished"

    proc reset {} { variable keep_in "" }

    proc dir_of {cacheDir} { return [if {$cacheDir ne ""} {file join $cacheDir studio}] }

    # From now on this process keeps mails and runs in the project's cache folder, as long as `keeping` finds that it may
    proc keep {cacheDir} { variable keep_in [dir_of $cacheDir] }

    # The folder in which this process keeps things, or "" when it keeps nothing (which includes: any more)
    proc keeping {} {
        variable keep_in
        if {$keep_in eq "" || [::lyn::env::is_production] || [is_test_run]} { return "" }
        set on [_on $keep_in]
        if {![llength $on] || [lindex $on 0] ne [info hostname]} { return "" }
        if {[lindex $on 1] <= [clock seconds]} {
            # (nobody looks at them any more)
            clear_mails $keep_in
            return ""
        }
        return [if {[_is_private $keep_in]} {set keep_in}]
    }

    # The environment of tests, also when they start a server
    proc is_test_run {} {
        foreach key {LYN_ENV APP_ENV} {
            if {[string tolower [::lyn::util::trim [::lyn::env::get $key ""]]] in {test testing}} { return 1 }
        }
        return 0
    }

    # What a server with Studio does when it starts
    proc start {cacheDir} {
        if {[is_test_run]} { return }
        keep $cacheDir
        set dir [dir_of $cacheDir]
        renew $dir
        catch {_prune_mails $dir}
    }

    # {machine until}, or {}
    proc _on {dir} {
        set data [_json $dir on.json]
        set until [::lyn::json::jget $data until]
        if {[::lyn::json::jtype $until] ni {int double}} { return {} }
        return [list [::lyn::json::jget_str $data machine] [::lyn::json::jval $until]]
    }

    # Says that Studio is in use here, for the next 24 hours
    proc renew {dir} {
        variable seconds
        if {$dir eq "" || [::lyn::env::is_production]} { return }
        set ends [expr {[clock seconds] + $seconds}]
        catch {
            set was [_on $dir]
            # (a page makes several requests)
            if {[llength $was] && [lindex $was 0] eq [info hostname] && abs([lindex $was 1] - $ends) < 60} { return }
            _make_private $dir
            _write $dir on.json [::lyn::json::obj machine [::lyn::json::jstr [info hostname]] until [::lyn::json::jint $ends]]
        }
        return
    }

    # ------------------------------------------------------------------ mails

    # What a kept mail must have to be shown
    variable fields {
        sentAt {int} from {string null} replyTo {string null} to {array} cc {array} bcc {array} recipients {int} subject {string}
        transport {string} status {string} error {string null} text {string null} html {string null} cut {bool} headers {array} attachments {array}
    }

    # Keeps a message that the mailer handed over. mail: from, to (a list), subject, text, html, headers ({name value} pairs),
    # transport, status (sent, logged or failed), error
    proc add_mail {mail} {
        catch {
            set dir [keeping]
            if {$dir eq ""} { return }
            variable items; variable body_bytes
            _make_private $dir
            _make_private [file join $dir mail]
            set none [::lyn::json::jarr [list]]
            set to [list]; set headers [list]
            foreach a [lrange [dict get $mail to] 0 [expr {$items - 1}]] { lappend to [_short $a] }
            foreach pair [lrange [dict get $mail headers] 0 [expr {$items - 1}]] {
                lappend headers [::lyn::json::obj name [_short [lindex $pair 0]] value [_short [lindex $pair 1]]]
            }
            set cut 0
            foreach part {text html} {
                set whole [dict get $mail $part]
                set $part [::lyn::mask::cut_bytes $whole $body_bytes]
                if {[set $part] ne $whole} { set cut 1 }
            }
            set failed [expr {[dict get $mail status] eq "failed"}]
            set error [::lyn::mask::message [dict get $mail error]]
            if {$failed && [string trim $error] eq ""} { set error "The mail wasn't sent" }
            set now [clock microseconds]
            _write $dir mail/[_stamp $now].json [::lyn::json::obj \
                sentAt [::lyn::json::jint [expr {$now / 1000000}]] from [_short [dict get $mail from]] replyTo [::lyn::json::jnull] \
                to [::lyn::json::jarr $to] cc $none bcc $none recipients [::lyn::json::jint [llength [dict get $mail to]]] \
                subject [_short [dict get $mail subject]] transport [_short [dict get $mail transport]] status [::lyn::json::jstr [dict get $mail status]] \
                error [if {$failed} {::lyn::json::jstr $error} else {::lyn::json::jnull}] \
                text [::lyn::json::jmaybe $text] html [::lyn::json::jmaybe $html] cut [::lyn::json::jbool $cut] \
                headers [::lyn::json::jarr $headers] attachments $none]
            _prune_mails $dir
        }
        return
    }

    # The kept mails, newest first, after those that are too old are gone, as JSON objects with their id
    proc mails {dir} {
        variable fields
        set out [list]
        foreach name [_prune_mails $dir] {
            set mail [_json $dir mail/$name]
            set kept [dict create id [::lyn::json::jstr [file rootname $name]]]
            dict for {field types} $fields {
                set v [::lyn::json::jget $mail $field]
                # (another version's, or half a file: passed over)
                if {[::lyn::json::jtype $v] ni $types} { set kept ""; break }
                dict set kept $field $v
            }
            if {$kept ne ""} { lappend out [::lyn::json::jobj $kept] }
        }
        return $out
    }

    proc clear_mails {dir} {
        foreach name [concat [_names $dir mail .json] [_names $dir mail .tmp]] { _delete $dir mail/$name }
    }

    # The names of the mails' files that stay, newest first
    proc _prune_mails {dir} {
        variable seconds; variable mails; variable mail_bytes
        _prune_unfinished $dir mail
        set oldest [format %016lld [expr {([clock seconds] - $seconds) * wide(1000000)}]]
        set bytes 0
        set keep [list]
        foreach name [lreverse [_names $dir mail .json]] {
            if {[catch {file size [file join $dir mail $name]} size]} { continue }
            incr bytes $size
            if {[llength $keep] < $mails && $bytes <= $mail_bytes && [string compare $name $oldest] >= 0} { lappend keep $name } else { _delete $dir mail/$name }
        }
        return $keep
    }

    # Files that a process didn't finish before it died
    proc _prune_unfinished {dir folder} {
        foreach name [_names $dir $folder .tmp] {
            if {![catch {file mtime [file join $dir $folder $name]} at] && $at < [clock seconds] - 60} { _delete $dir $folder/$name }
        }
    }

    # ------------------------------------------------------------------ runs of scheduled tasks

    # A key for each task that stays the same when another one is added or moved: its name, and which one of that name
    proc task_keys {tasks} {
        set seen [dict create]
        set out [list]
        foreach t $tasks {
            set name [dict get $t name]
            dict incr seen $name
            lappend out [string range [::lyn::crypto::sha256_hex "$name\n[dict get $seen $name]"] 0 39]
        }
        return $out
    }

    # Notes that a task starts. What it returns goes to run_ended: it holds a lock that the system gives back when this process
    # dies, so a run that never ends isn't taken for one that goes on. {} when nothing is kept
    proc run_started {task} {
        set run {}
        catch {
            set dir [keeping]
            if {$dir eq ""} { return {} }
            _make_private $dir
            _make_private [file join $dir runs]
            set at [_stamp [clock microseconds]]
            # (under another name until it is locked: one that isn't is the file of a process that died)
            set new [file join $dir runs $at-[pid].tmp]
            set lock [::lyn::filelock::take $new]
            set file [file join $dir runs $at-$task.run]
            file rename $new $file
            set run [dict create dir $dir lock $lock file $file task $task at $at]
        }
        return $run
    }

    # Notes how a run ended. status: ran or failed; tasks: the keys of all tasks there are, others are forgotten
    proc run_ended {run status durationMs error tasks} {
        if {$run eq {}} { return }
        catch {
            _remember [dict get $run dir] [dict create [dict get $run task] [_run [dict get $run at] $status $durationMs $error]] $tasks
        }
        catch {file delete [dict get $run file]}
        ::lyn::filelock::free [dict get $run lock]
    }

    # Notes why the runs of a task ended that began since then and whose process is gone, for the one who waited for it
    proc run_died {dir task since error tasks} {
        catch {
            foreach {_ dead _} [_marks $dir] break
            if {[dict exists $dead $task] && [_at [dict get $dead $task]] >= $since} {
                _remember $dir [dict create $task [_run "[lindex [dict get $dead $task] 0]" failed "" $error]] $tasks
            }
        }
        return
    }

    # The end of a run as it is kept: {at status durationMs error}
    proc _run {at status durationMs error} { return [list $at $status $durationMs [if {$status eq "failed"} {::lyn::mask::message $error}]] }
    proc _at {run} { return [_number [string range [lindex $run 0] 0 15]] }
    proc _number {digits} { scan $digits %lld n; return $n }

    # key of a task -> {running last}; last: {startedAt status durationMs error}, or {}
    proc runs {dir} {
        foreach {going dead _} [_marks $dir] break
        set out [dict create]
        dict for {task run} [_newest [_last_runs $dir] $dead] { dict set out $task [list 0 [lreplace $run 0 0 [expr {[_at $run] / 1000000}]]] }
        foreach task $going { dict set out $task [list 1 [if {[dict exists $out $task]} {lindex [dict get $out $task] 1}]] }
        return $out
    }

    proc _remember {dir runs tasks} {
        set lock [::lyn::filelock::take [file join $dir schedule.lock] 500]
        # (enough on a busy computer; the task isn't held up for longer)
        if {$lock eq ""} { return }
        set rc [catch {
            foreach {_ dead files} [_marks $dir] break
            set all [list]
            dict for {task run} [_newest [_newest [_last_runs $dir] $dead] $runs] {
                if {$task ni $tasks} { continue }
                foreach {at status durationMs error} $run break
                lappend all $task [::lyn::json::obj at [::lyn::json::jstr $at] status [::lyn::json::jstr $status] \
                    durationMs [if {$durationMs eq ""} {::lyn::json::jnull} else {::lyn::json::jdouble $durationMs}] error [::lyn::json::jmaybe $error]]
            }
            _write $dir schedule.json [::lyn::json::jobj $all]
            foreach name $files { _delete $dir runs/$name }
        } why opts]
        ::lyn::filelock::free $lock
        return -options $opts $why
    }

    # key -> the run; what can't be read isn't there
    proc _last_runs {dir} {
        set out [dict create]
        set all [_json $dir schedule.json]
        if {[::lyn::json::jtype $all] ne "object"} { return $out }
        foreach {task run} [::lyn::json::jval $all] {
            foreach {field types} {at string status string durationMs {int double null} error {string null}} {
                if {[::lyn::json::jtype [::lyn::json::jget $run $field]] ni $types} { set run ""; break }
                set $field [::lyn::json::unwrap [::lyn::json::jget $run $field]]
            }
            if {$run ne "" && [regexp {^[0-9]{16}-} $at] && $status in {ran failed}} { dict set out $task [list $at $status $durationMs $error] }
        }
        return $out
    }

    # The runs that have a file: the tasks whose process still holds it; the last run of those whose process is gone, by task;
    # and the names of the files of those
    proc _marks {dir} {
        variable died
        _prune_unfinished $dir runs
        set going [list]; set dead [dict create]; set files [list]
        foreach name [_names $dir runs .run] {
            if {![regexp {^([0-9]{16}-[0-9a-f]{8})-([0-9a-f]{40})\.run$} $name -> at task]} { continue }
            set path [file join $dir runs $name]
            if {[::lyn::filelock::is_taken $path]} { lappend going $task; continue }
            # (one that ended just now has said so itself)
            if {[file exists $path]} { dict set dead $task [list $at failed "" $died]; lappend files $name }
        }
        return [list $going $dead $files]
    }

    # Of each task the run that started last
    proc _newest {runs others} {
        dict for {task run} $others {
            if {![dict exists $runs $task] || [string compare [lindex $run 0] [lindex [dict get $runs $task] 0]] >= 0} { dict set runs $task $run }
        }
        return $runs
    }

    # ------------------------------------------------------------------ files

    proc _short {text} { variable characters; return [::lyn::json::jstr [::lyn::mask::cut $text $characters]] }

    # A name that sorts by time: 16 digits of microseconds, and something that no other has
    variable written {.json {^\d{16}-[0-9a-f]{8}\.json$} .run {^\d{16}-[0-9a-f]{8}-.*\.run$} .tmp {^(?:[0-9a-f]{16}|\d{16}-[0-9a-f]{8}(?:-\d+)?)\.tmp$}}
    proc _stamp {us} { return [format %016lld $us]-[::lyn::crypto::random_hex 4] }

    # Makes a folder that only this user can open; one that isn't his is an error
    proc _make_private {dir} {
        if {![file isdirectory $dir]} { file mkdir [file dirname $dir]; file mkdir $dir; file attributes $dir -permissions 0700 }
        if {![_is_private $dir]} { catch {file attributes $dir -permissions 0700} }
        if {![_is_private $dir]} { error "$dir isn't a folder of this user's only" }
    }
    proc _is_private {dir} {
        return [expr {![catch {file lstat $dir st}] && $st(type) eq "directory" && !($st(mode) & 0o77) && [file owned $dir]}]
    }

    # The names of a folder's files, oldest first
    # The files that were written here, by their names (_stamp, _write): others in the folder, which may be an app's own, aren't
    # shown and never deleted
    proc _names {dir folder ending} {
        variable written
        return [lsort [lsearch -all -inline -regexp [glob -nocomplain -tails -directory [file join $dir $folder] *$ending] [dict get $written $ending]]]
    }
    proc _delete {dir name} { catch {file delete [file join $dir $name]} }

    # A file as JSON: "" when it isn't there or can't be read
    proc _json {dir name} {
        if {[catch {
            set fh [open [file join $dir $name] rb]
            set bytes [read $fh 16777216]
            close $fh
            ::lyn::json::parse [::lyn::util::text $bytes]
        } data]} { catch {close $fh}; return "" }
        return $data
    }

    # Under another name first, so that nobody reads half of it; only this user can read it from its first byte
    proc _write {dir name data} {
        set path [file join $dir $name]
        set new [file join [file dirname $path] [::lyn::crypto::random_hex 8].tmp]
        set fh [open $new {WRONLY CREAT EXCL} 0600]
        set rc [catch {
            fconfigure $fh -translation binary
            puts -nonewline $fh [::lyn::util::utf8 [::lyn::json::encode $data]]
        } why opts]
        if {[catch {close $fh} closed how] && !$rc} { set rc 1; set why $closed; set opts $how }
        if {!$rc} { set rc [catch {file rename -force $new $path} why opts] }
        if {$rc} { catch {file delete $new} }
        return -options $opts $why
    }
}
