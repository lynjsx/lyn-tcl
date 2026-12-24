# tests/test_activity.tcl — Studio's Activity pages and what stands behind them: locks between processes, the mails and runs that are
# kept in .lyn-cache/studio, Run now, the scheduler, and the Live Hub.

source [file join $_tests_dir contract.tcl]

namespace eval ::lyntest {
    # Another Tcl that takes a lock and holds it until its input ends: {channel}
    proc _other_holds {path} {
        set script [file join [make_temp_dir lock] hold.tcl]
        put_file [file dirname $script] hold.tcl "source [list [file join [::lyn::root_dir] lib lyn lyn.tcl]]
            set lock \[::lyn::filelock::take [list $path] 2000\]
            puts \[expr {\$lock ne \"\"}\]; flush stdout
            exec /bin/sleep 20 >/dev/null 2>/dev/null </dev/null &
            gets stdin"
        set chan [open |[list [info nameofexecutable] $script] r+]
        assert_eq [gets $chan] 1 "the other process has it"
        return $chan
    }

    test_case "Locks: one at a time, given back when its process ends, and not kept by a program that it started" {
        set dir [make_temp_dir locks]
        set path "$dir/a 'lock'.lock"
        set lock [::lyn::filelock::take $path]
        assert_true {$lock ne ""} "it is free"
        assert_true {[::lyn::filelock::is_taken $path]}
        assert_eq [::lyn::filelock::take $path] ""
        # (a process that is killed can't clear up)
        assert_eq [glob -tails -directory $dir *] [list "a 'lock'.lock"] "one file, and none beside it"
        ::lyn::filelock::free $lock
        ::lyn::filelock::free $lock
        ::lyn::filelock::free ""
        assert_true {![::lyn::filelock::is_taken $path]}
        assert_true {![::lyn::filelock::is_taken $dir/nothing.lock]}
        assert_eq [string range [file attributes $path -permissions] end-2 end] 600
        assert_throws { ::lyn::filelock::take $dir/no/such/folder.lock }
        put_file $dir other.txt [string repeat "something else\n" 100]
        assert_throws { ::lyn::filelock::take $dir/other.txt } "Can't lock"
        assert_true {![::lyn::filelock::is_taken $dir/other.txt]}
        # Another process
        set other [_other_holds $path]
        assert_true {[::lyn::filelock::is_taken $path]}
        set from [clock milliseconds]
        assert_eq [::lyn::filelock::take $path 60] ""
        assert_true {[clock milliseconds] - $from >= 60} "it waits as long as it was told"
        exec kill -9 [pid $other]
        catch {close $other}
        set lock [::lyn::filelock::take $path 1000]
        assert_true {$lock ne ""} "the program that the process started goes on, the lock doesn't"
        ::lyn::filelock::free $lock
        file delete -force $dir
    }

    # ------------------------------------------------------------------ what is kept

    # Keeps in a new folder, as a server that was started: the folder
    proc _keeping {} {
        clean_slate
        ::lyn::mailer::reset
        ::lyn::schedule::reset
        set dir [make_temp_dir kept]
        ::lyn::activity::start $dir
        return $dir/studio
    }
    proc _kept_end {dir} {
        ::lyn::activity::reset
        ::lyn::mailer::reset
        ::lyn::schedule::reset
        file delete -force [file dirname $dir]
    }
    proc _sent {args} { ::lyn::mailer::send [dict merge {from shop@x.io to a@x.io subject Tea text Hot} $args] }
    # The kept mails as plain values
    proc _kept {dir} { set out [list]; foreach m [::lyn::activity::mails $dir] { lappend out [::lyn::json::unwrap $m] }; return $out }
    proc _modes {dir} {
        set out [list]
        foreach f [concat [list $dir] [glob -nocomplain $dir/*] [glob -nocomplain $dir/*/*]] { lappend out "[string map [list $dir .] $f] [string range [file attributes $f -permissions] end-2 end]" }
        return [lsort $out]
    }

    test_case "Mail: what was sent, logged or refused is kept for Studio, for this user only, newest first" {
        set dir [_keeping]
        ::lyn::mailer::use_log [file dirname $dir]/mail.log
        set smile [_emoji]
        _sent from "Shop <shop@x.io>" to {"Ann B <ann@x.io>" bob@x.io} subject "Your order\u00e9 $smile" html "<p>\u65e5\u672c $smile</p>"
        set mail [lindex [_kept $dir] 0]
        _same "[dict get $mail from]|[dict get $mail to]|[dict get $mail subject]|[dict get $mail html]" "Shop <shop@x.io>|{Ann B <ann@x.io>} bob@x.io|Your order\u00e9 $smile|<p>\u65e5\u672c $smile</p>"
        assert_eq "[dict get $mail recipients] [dict get $mail status] [dict get $mail transport] [dict get $mail cut] [dict get $mail error]" "2 logged log 0 "
        assert_true {abs([dict get $mail sentAt] - [clock seconds]) < 5}
        set names [list]
        foreach h [dict get $mail headers] { lappend names [string tolower [dict get $h name]] }
        assert_true {"mime-version" in $names && "from" ni $names && "subject" ni $names} $names
        assert_eq [lsearch -not -inline -regexp [_modes $dir] {^(\. 700|\./mail 700|\./(on|mail/\S+)\.json 600)$}] "" [_modes $dir]
        set log [open [file dirname $dir]/mail.log rb]
        assert_true {[string first [::lyn::util::utf8 "Subject: Your order\u00e9 $smile\n"] [read $log]] >= 0} "the log has the same characters"
        close $log
        # A line of a header that goes on in the next one isn't another header
        _sent to {"Ann <ann@x.io>" "Team: Tea <tea@x.io>"} html <p>
        set more [list]
        foreach h [dict get [lindex [_kept $dir] 0] headers] { lappend more [string tolower [dict get $h name]] }
        assert_eq $more $names
        # A name that looks like another address is in quotes
        _sent from {"A \"B\"" <a@x.io>} to {{"Jo <other@x.io>" <ann@x.io>} {Bo Li <bo@x.io>} cy@x.io}
        set mail [lindex [_kept $dir] 0]
        assert_eq [list [dict get $mail from] [dict get $mail to]] [list {"A \"B\"" <a@x.io>} {{"Jo <other@x.io>" <ann@x.io>} {Bo Li <bo@x.io>} cy@x.io}]
        # Text that is an option, a command or an element of an array to Tcl is text
        foreach odd [list -nonewline "a(b)" "\$x \[exit\]" "\x7b" "-code error"] {
            _sent subject $odd text $odd html $odd
            set mail [lindex [_kept $dir] 0]
            assert_eq [list [dict get $mail subject] [dict get $mail text] [dict get $mail html] [dict get $mail status]] [list $odd $odd $odd logged]
        }
        ::lyn::activity::clear_mails $dir
        _sent
        # A server that says no: kept with why, without the password, and the app is told as before
        ::lyn::env::set_var SMTP_PASSWORD 127.0.0.1
        ::lyn::mailer::use_smtp 127.0.0.1 1
        assert_throws { _sent subject "" }
        set mail [lindex [_kept $dir] 0]
        assert_eq "[dict get $mail status] [dict get $mail transport] [dict get $mail subject]" "failed smtp "
        assert_true {[string length [dict get $mail error]] > 5}
        assert_not_contains [dict get $mail error] 127.0.0.1 "a secret setting in the message"
        assert_eq [llength [_kept $dir]] 2
        # What an app does with its mail in its tests isn't for Studio
        ::lyn::mailer::fake
        _sent
        assert_eq [llength [_kept $dir]] 2
        assert_eq [llength [::lyn::mailer::sent]] 1
        ::lyn::activity::clear_mails $dir
        assert_eq [_kept $dir] ""
        _kept_end $dir
    }

    test_case "Mail: each part of a long subject is whole by itself" {
        for {set i 0} {$i < 6} {incr i} {
            set text "[string repeat a $i][string repeat "[_emoji]" 30]"
            set out ""
            foreach {_ word} [regexp -all -inline {=\?UTF-8\?B\?([^?]*)\?=} [::lyn::mailer::_header_text $text]] {
                set bytes [::lyn::crypto::b64_decode $word]
                assert_true {[regexp {^(?:[\x00-\x7f]|[\xf0-\xf4][\x80-\xbf]{3})*$} $bytes]} "whole characters, $i"
                append out $bytes
            }
            assert_eq $out [::lyn::util::utf8 $text] $i
        }
    }

    test_case "Mail: 60 of them, long ones, NUL and every byte, and at most 8 MiB" {
        set dir [_keeping]
        ::lyn::mailer::use_log [file dirname $dir]/mail.log
        for {set i 1} {$i <= 60} {incr i} { _sent subject "Number $i" }
        set mails [_kept $dir]
        assert_eq "[llength $mails] [dict get [lindex $mails 0] subject] [dict get [lindex $mails end] subject]" "50 Number 60 Number 11"
        assert_eq [llength [glob $dir/mail/*]] 50
        # 300 KiB of HTML: 256 of it, never half a character
        set many [string repeat "\u00e9" 150000]
        _sent html $many text "short"
        set mail [lindex [_kept $dir] 0]
        assert_eq "[dict get $mail cut] [string length [dict get $mail html]] [string index [dict get $mail html] end] [dict get $mail text]" "1 131073 \u2026 short"
        # As many bytes as there may be are whole
        _sent text [string repeat x 262144]
        assert_eq [dict get [lindex [_kept $dir] 0] cut] 0
        _sent text [string repeat x 262145]
        assert_eq [dict get [lindex [_kept $dir] 0] cut] 1
        set all ""
        for {set i 0} {$i < 256} {incr i} { append all [format %c $i] }
        _sent text $all
        assert_eq [dict get [lindex [_kept $dir] 0] text] $all
        ::lyn::activity::add_mail [dict create from "" to [string repeat "a@x.io " 300] subject [string repeat s 3000] text "" html "" headers [lrepeat 300 {X-A b}] transport t status failed error " "]
        set mail [lindex [_kept $dir] 0]
        assert_eq "[llength [dict get $mail to]] [dict get $mail recipients] [llength [dict get $mail headers]] [string length [dict get $mail subject]] [dict get $mail error]" "100 300 100 1001 The mail wasn't sent"
        # The files' size counts, not their number
        set was $::lyn::activity::mail_bytes
        set ::lyn::activity::mail_bytes 600000
        _sent text [string repeat y 262144]
        set left [llength [_kept $dir]]
        set ::lyn::activity::mail_bytes $was
        assert_true {$left < 50 && $left > 0} $left
        _kept_end $dir
    }

    test_case "Mail: a big one of bytes that aren't UTF-8 goes out and is kept in part" {
        set dir [_keeping]
        ::lyn::mailer::use_log [file dirname $dir]/mail.log
        set junk [string repeat "\xff\xfe\x00\xc3" [expr {[info exists ::env(LYN_COVERAGE)] ? 100000 : 3000000}]]
        _sent text $junk
        set mail [lindex [_kept $dir] 0]
        assert_eq "[dict get $mail status] [dict get $mail cut]" "logged 1"
        assert_true {[string length [dict get $mail text]] < 262146}
        _sent subject next
        assert_eq [dict get [lindex [_kept $dir] 0] subject] next
        _kept_end $dir
    }

    test_case "Mail: nothing is kept where it mustn't be, and it goes out all the same" {
        set dir [_keeping]
        set log [file dirname $dir]/mail.log
        ::lyn::mailer::use_log $log
        _sent subject first
        assert_eq [llength [_kept $dir]] 1
        set on [get_file $dir/on.json]
        # In production, in a test run
        foreach {name value} {APP_ENV production LYN_ENV production APP_ENV testing LYN_ENV " Test "} {
            ::lyn::env::set_var $name $value
            _sent subject $value
            ::lyn::activity::renew $dir
            ::lyn::env::reset
            assert_eq [llength [glob $dir/mail/*.json]] 1 "$name=$value"
        }
        ::lyn::env::set_var APP_ENV production
        ::lyn::activity::reset
        ::lyn::activity::start [file dirname $dir]
        assert_eq [::lyn::activity::keeping] ""
        ::lyn::activity::start $dir/none
        ::lyn::activity::renew $dir/none/studio
        assert_true {![file exists $dir/none]} "not even a folder"
        ::lyn::env::reset
        ::lyn::activity::keep [file dirname $dir]
        # A folder from another machine, one that says nothing, or something else
        foreach text [list [string map [list [info hostname] elsewhere] $on] "" "\x7b" "\[\]" "{\"machine\":\"[info hostname]\"}" "{\"machine\":\"[info hostname]\",\"until\":\"9999999999\"}"] {
            put_file $dir on.json $text
            assert_eq [::lyn::activity::keeping] "" $text
        }
        file delete $dir/on.json
        assert_eq [::lyn::activity::keeping] ""
        # Its time is over: what was there is deleted
        put_file $dir on.json "{\"machine\":\"[info hostname]\",\"until\":[expr {[clock seconds] - 1}]}"
        _sent subject late
        assert_eq [glob -nocomplain $dir/mail/*.json] ""
        # A folder that others can open is no place for mail, and is made one if it can be
        put_file $dir on.json $on
        file attributes $dir -permissions 0755
        assert_eq [::lyn::activity::keeping] ""
        ::lyn::activity::renew $dir
        put_file $dir on.json "{\"machine\":\"[info hostname]\",\"until\":1}"
        ::lyn::activity::renew $dir
        assert_eq [::lyn::activity::keeping] $dir
        # Nor is another user's, whatever its permissions
        proc ::lyn::activity::file {args} { return [if {[lindex $args 0] eq "owned"} {format 0} else {uplevel 1 [list ::file {*}$args]}] }
        set used [list [::lyn::activity::keeping] [catch {::lyn::activity::_make_private $dir} why] [string match "*isn't a folder of this user's only" $why]]
        rename ::lyn::activity::file ""
        assert_eq $used {{} 1 1}
        assert_eq [::lyn::activity::keeping] $dir
        # A process that nobody told to keep
        ::lyn::activity::reset
        _sent
        assert_eq [_kept $dir] ""
        # No room to write: the mail goes out
        ::lyn::activity::keep [file dirname $dir]
        file delete -force $dir/mail
        put_file $dir mail "a file"
        _sent subject "with no folder"
        assert_contains [get_file $log] "with no folder"
        assert_eq [_kept $dir] ""
        _kept_end $dir
    }

    test_case "Keeping: from the start of a server with Studio, and for a day from when somebody last looked at Studio" {
        foreach studio {0 1} {
            clean_slate
            ::lyn::activity::reset
            set dir [make_project {ui/pages/index.lynt "proc Home {} { return (<p>home</p>) }"}]
            set app [::lyn::app::new [dict create project [::lyn::project::new $dir] studioEnabled $studio]]
            ::lyn::server::stop [::lyn::app::serve $app 127.0.0.1 0 0]
            set on $dir/.lyn-cache/studio/on.json
            assert_eq "[file exists $on] [expr {[::lyn::activity::keeping] ne ""}]" "$studio $studio"
            if {!$studio} { file delete -force $dir }
        }
        set t [::lyn::testing::tester_new $app]
        set hour "{\"machine\":\"[info hostname]\",\"until\":[expr {[clock seconds] + 3600}]}"
        put_file $dir .lyn-cache/studio/on.json $hour
        ::lyn::testing::get $t /
        assert_eq [dict get [ask $app GET /_lyn/studio/api/overview $::lyntest::from_studio "" 203.0.113.7] status] 403
        assert_eq [get_file $on] $hour "neither a page of the app nor somebody who may not see Studio"
        _studio $t overview
        assert_true {abs([dict get [::lyn::json::unwrap [::lyn::json::parse [get_file $on]]] until] - [clock seconds] - 86400) < 60}
        ::lyn::activity::reset
        file delete -force $dir
    }

    test_case "Mail: old ones go, half-written files too, and what can't be read is passed over" {
        set dir [_keeping]
        ::lyn::mailer::use_log [file dirname $dir]/mail.log
        _sent subject one
        set name [lindex [glob -tails -directory $dir/mail *.json] 0]
        set old [format %016lld [expr {([clock seconds] - 86401) * wide(1000000)}]]-00000000.json
        file copy $dir/mail/$name $dir/mail/$old
        foreach {file text} {5-0000000a.json {} 6-0000000b.json {"half} 7-0000000c.json {{"sentAt":"x"}} 8-0000000d.json {[1]}} { put_file $dir/mail 999999999999999$file $text }
        set unfinished aaaaaaaaaaaaaaaa.tmp
        put_file $dir/mail $unfinished half
        put_file $dir/mail bbbbbbbbbbbbbbbb.tmp half
        file mtime $dir/mail/bbbbbbbbbbbbbbbb.tmp [expr {[clock seconds] - 120}]
        # An app's own files in that folder, however old, are left alone
        set own {settings.json 2020.json export.tmp 0000000000000001-report.json}
        foreach file $own { put_file $dir/mail $file "{}"; file mtime $dir/mail/$file 1 }
        set mails [_kept $dir]
        assert_eq "[llength $mails] [dict get [lindex $mails 0] id].json" "1 $name"
        assert_true {![file exists $dir/mail/$old] && ![file exists $dir/mail/bbbbbbbbbbbbbbbb.tmp] && [file exists $dir/mail/$unfinished]}
        foreach file $own { assert_true {[file exists $dir/mail/$file]} $file; file delete $dir/mail/$file }
        # A file that couldn't be written to its end: nothing stays of it, and what was there does
        put_file $dir/mail whole.txt whole
        assert_eq [catch {::lyn::activity::_write $dir mail/whole.txt [::lyn::json::jarr "\x7b"]} why] 1 $why
        assert_eq "[glob -tails -directory $dir/mail *.tmp] [get_file $dir/mail/whole.txt]" "$unfinished whole"
        file delete $dir/mail/whole.txt
        # A link in its place isn't followed out of the folder when it goes
        put_file [file dirname $dir] precious.txt kept
        file delete $dir/mail/$name
        file link -symbolic $dir/mail/$name [file dirname $dir]/precious.txt
        assert_eq [_kept $dir] ""
        ::lyn::activity::clear_mails $dir
        assert_eq [get_file [file dirname $dir]/precious.txt] kept
        assert_eq [glob -nocomplain $dir/mail/*] ""
        # The folder itself is a link to somebody's: not used
        file rename $dir [file dirname $dir]/moved
        file link -symbolic $dir [file dirname $dir]/moved
        assert_eq [::lyn::activity::keeping] ""
        file delete $dir
        # (macOS gives a link permissions of its own)
        exec /bin/sh -c {umask 077; ln -s "$1" "$2"} sh [file dirname $dir]/moved $dir
        assert_eq [::lyn::activity::keeping] ""
        file delete $dir
        file rename [file dirname $dir]/moved $dir
        _kept_end $dir
    }

    # ------------------------------------------------------------------ the scheduler

    test_case "When a task runs next: in UTC, also in years, and never when there is no such day" {
        set at [clock scan "2026-12-23 10:15:30" -gmt 1]
        foreach {expression want} {
            "* * * * *" "2026-12-23 10:16" "16 10 * * *" "2026-12-23 10:16" "15 10 * * *" "2026-12-24 10:15" "0 3 * * *" "2026-12-24 03:00" "@hourly" "2026-12-23 11:00" "@yearly" "2027-01-01 00:00"
            "0 0 29 2 *" "2028-02-29 00:00" "0 0 31 4 *" "" "0 0 31 2 *" "" "0 12 * * 7" "2026-12-27 12:00" "0 12 * * 0" "2026-12-27 12:00" "59 23 31 12 *" "2026-12-31 23:59"
            "*/20 8-9 * * 1-5" "2026-12-24 08:00" "0 0 13 * 5" "2026-12-25 00:00" "not a cron" "" "* * * *" "" "60 * * * *" "" "" ""
        } {
            set next [::lyn::schedule::next_run $expression $at]
            assert_eq [expr {$next eq "" ? "" : [clock format $next -format "%Y-%m-%d %H:%M" -gmt 1]}] $want $expression
            if {$next ne ""} { assert_true {[::lyn::schedule::is_due $expression $next]} "$expression is due then" }
        }
        set from [clock milliseconds]
        ::lyn::schedule::next_run "0 0 30 2 *"
        assert_true {[clock milliseconds] - $from < 2000} "a day that never comes"
    }

    proc _opens_and_leaves {} { ::lyn::db::execute BEGIN; ::lyn::db::execute {INSERT INTO marks (word) VALUES ('left open')} }
    proc _marks_one {} { ::lyn::db::execute {INSERT INTO marks (word) VALUES ('done')} }
    proc _nested_error {} { error "redis://app:S3cr/et@1@cache is down" }

    test_case "The scheduler: one that fails, or can't be read, or leaves a transaction open, holds up no other" {
        set dir [_keeping]
        ::lyn::db::connect sqlite:$dir/../marks.sqlite
        ::lyn::db::execute {CREATE TABLE marks (word TEXT)}
        set ::lyn::app::log_errors 0
        ::lyn::schedule::call odd "not a cron" ::lyntest::_yes
        set ::lyn::app::log_errors 1
        foreach {name cmd} {fails ::lyntest::_nested_error leaves ::lyntest::_opens_and_leaves works ::lyntest::_marks_one} { ::lyn::schedule::call $name "* * * * *" $cmd }
        ::lyn::schedule::call silent "* * * * *" {error ""}
        ::lyn::schedule::call returns "* * * * *" {return 5}
        ::lyn::schedule::call never "0 0 31 2 *" ::lyntest::_nested_error
        set said [list]
        rename ::lyn::app::_log_error ::lyntest::_kept_log
        proc ::lyn::app::_log_error {req msg info {status 500}} { lappend ::lyntest::logged [dict get $req path] $msg }
        set ::lyntest::logged [list]
        foreach r [::lyn::schedule::run_due] { lappend said "[dict get $r name] [dict get $r status]" }
        rename ::lyn::app::_log_error ""
        rename ::lyntest::_kept_log ::lyn::app::_log_error
        assert_eq $said {{odd failed} {fails failed} {leaves ran} {works ran} {silent failed} {returns ran}}
        assert_eq [list [llength $::lyntest::logged] [lindex $::lyntest::logged 0]] {2 leaves}
        assert_contains [lindex $::lyntest::logged 1] "It left a transaction open in the database 'default', so what it wrote there was undone"
        assert_eq [::lyn::db::query {SELECT word FROM marks}] {{word done}} "what was left open isn't written, what came after is"
        # A transaction of whoever runs the tasks stays open, that of a task on another connection doesn't
        ::lyn::db::connect sqlite::memory: other
        ::lyn::db::execute {CREATE TABLE marks (word TEXT)} {} other
        set all $::lyn::schedule::tasks
        ::lyn::schedule::reset
        ::lyn::schedule::call elsewhere "* * * * *" {::lyn::db::execute BEGIN {} other; ::lyn::db::execute {INSERT INTO marks VALUES ('left open')} {} other}
        ::lyn::db::transaction {
            ::lyn::db::execute {INSERT INTO marks (word) VALUES ('mine')}
            ::lyn::schedule::run_due
            assert_eq [::lyn::db::open_transactions] default
        }
        assert_eq "[::lyn::db::query {SELECT word FROM marks}] [::lyn::db::query {SELECT word FROM marks} {} other]" "{word done} {word mine} "
        ::lyn::schedule::reset
        set ::lyn::schedule::tasks $all
        ::lyn::schedule::run_due
        # What Studio shows of it. The run that couldn't start isn't one
        foreach t [::lyn::json::jval [::lyn::taskruns::listing $dir]] {
            set t [::lyn::json::unwrap $t]
            dict set last [dict get $t name] [dict get $t lastRun]
        }
        assert_eq "[dict get $last odd]|[dict get $last never]" "|"
        assert_eq [dict get $last fails error] "redis://$::lyn::mask::text@cache is down"
        assert_eq "[dict get $last silent error]|[dict get $last works status]" "The task failed|ran"
        assert_true {[dict get $last works durationMs] >= 0}
        assert_eq [glob -nocomplain $dir/runs/*] "" "no file stays behind"
        # A task that is gone is forgotten
        ::lyn::schedule::reset
        ::lyn::schedule::call works "* * * * *" ::lyntest::_marks_one
        ::lyn::schedule::run_due
        assert_eq [llength [::lyn::json::jval [::lyn::json::parse [get_file $dir/schedule.json]]]] 2 "one name and its run"
        ::lyn::db::reset
        _kept_end $dir
    }

    test_case "Runs: one that goes on, one whose process is gone, and a list that nobody can read" {
        set dir [_keeping]
        ::lyn::schedule::call twin "* * * * *" ::lyntest::_yes
        ::lyn::schedule::call twin "0 1 * * *" ::lyntest::_yes
        set keys [::lyn::activity::task_keys [::lyn::schedule::list_tasks]]
        assert_true {[lindex $keys 0] ne [lindex $keys 1]} "two of one name aren't one"
        set run [::lyn::activity::run_started [lindex $keys 0]]
        set shown [::lyn::json::unwrap [::lyn::taskruns::listing $dir]]
        assert_eq "[dict get [lindex $shown 0] id] [dict get [lindex $shown 0] running] [dict get [lindex $shown 1] running]" "0:twin 1 0"
        # The process died: its lock is gone, its file isn't
        ::lyn::filelock::free [dict get $run lock]
        set shown [::lyn::json::unwrap [::lyn::taskruns::listing $dir]]
        assert_eq "[dict get [lindex $shown 0] running] [dict get [lindex $shown 0] lastRun status] [dict get [lindex $shown 0] lastRun error] [dict get [lindex $shown 0] lastRun durationMs]" "0 failed The task's process ended before it finished "
        ::lyn::schedule::run_now [lindex [::lyn::schedule::list_tasks] 0] [lindex $keys 0]
        assert_eq [dict get [lindex [::lyn::json::unwrap [::lyn::taskruns::listing $dir]] 0] lastRun status] ran
        assert_eq [glob -nocomplain $dir/runs/*] ""
        # Why a process ended is said of the run that somebody waited for, not of one before it
        set run [::lyn::activity::run_started [lindex $keys 0]]
        ::lyn::filelock::free [dict get $run lock]
        foreach {since want} [list [expr {[clock microseconds] + 1000000}] $::lyn::activity::died 0 "exit code 3"] {
            ::lyn::activity::run_died $dir [lindex $keys 0] $since "exit code 3" $keys
            assert_eq [dict get [lindex [::lyn::json::unwrap [::lyn::taskruns::listing $dir]] 0] lastRun error] $want
        }
        assert_eq [glob -nocomplain $dir/runs/*] ""
        # A list that isn't one, and a run that isn't as this version writes it
        set good {{"at":"0000000000000001-0","status":"ran","durationMs":1,"error":null}}
        set texts [list "" "\x7b" "\[\]" "{\"[lindex $keys 0]\":7}"]
        foreach {part other} {0000000000000001-0 x {"ran"} {"gone"} {"ran"} null :1, {:"1",} {"error":null} {"error":7}} {
            lappend texts "{\"[lindex $keys 0]\":[string map [list $part $other] $good]}"
        }
        foreach text $texts {
            put_file $dir schedule.json $text
            assert_eq [dict get [lindex [::lyn::json::unwrap [::lyn::taskruns::listing $dir]] 0] lastRun] "" $text
        }
        put_file $dir schedule.json "{\"[lindex $keys 0]\":$good}"
        assert_eq [dict get [lindex [::lyn::json::unwrap [::lyn::taskruns::listing $dir]] 0] lastRun status] ran
        put_file $dir/runs odd-name.run ""
        ::lyn::taskruns::listing $dir
        # Two runs of one task at once: the last one is the one that began last, whichever ends last
        set first [::lyn::activity::run_started [lindex $keys 0]]
        set second [::lyn::activity::run_started [lindex $keys 0]]
        ::lyn::activity::run_ended $second ran 2 "" $keys
        ::lyn::activity::run_ended $first failed 3 "too late" $keys
        # (which stays known while the task runs again)
        set run [::lyn::activity::run_started [lindex $keys 0]]
        set shown [lindex [::lyn::json::unwrap [::lyn::taskruns::listing $dir]] 0]
        assert_eq "[dict get $shown running] [dict get $shown lastRun durationMs]" "1 2.0"
        ::lyn::activity::run_ended $run ran 4 "" $keys
        # Somebody holds the list: the task isn't held up for long, and nobody writes to it meanwhile
        set lock [::lyn::filelock::take $dir/schedule.lock]
        set was [get_file $dir/schedule.json]
        set from [clock milliseconds]
        ::lyn::schedule::run_due 1
        ::lyn::filelock::free $lock
        assert_true {[clock milliseconds] - $from < 3000}
        assert_eq [get_file $dir/schedule.json] $was
        assert_eq [::lyn::activity::run_ended {} ran 1 "" {}] ""
        # Another process holds it for a moment: the run is noted all the same
        put_file [file dirname $dir] brief.tcl "source [list [file join [::lyn::root_dir] lib lyn lyn.tcl]]
            set lock \[::lyn::filelock::take [list $dir/schedule.lock] 2000\]
            puts \[expr {\$lock ne \"\"}\]; flush stdout
            after 200"
        set run [::lyn::activity::run_started [lindex $keys 0]]
        set other [open |[list [info nameofexecutable] [file dirname $dir]/brief.tcl]]
        assert_eq [gets $other] 1 "the other process has it"
        ::lyn::activity::run_ended $run failed 5 "it waited" $keys
        close $other
        assert_eq [dict get [lindex [::lyn::json::unwrap [::lyn::taskruns::listing $dir]] 0] lastRun error] "it waited"
        _kept_end $dir
    }

    # ------------------------------------------------------------------ Run now

    variable tasks_app {
        app/boot.tcl {
namespace eval app {
    variable dir ""
    proc boot {appId rootDir} {
        variable dir $rootDir
        foreach {name words} {
            notes {} prints {} throws {} silent {} exits {} killed {} leaves {} slow {} twin first twin second long {} clears {} "od d; [\"\u65e5" {} "-force a(b)" {} reads {}
        } { ::lyn::schedule::call $name "0 1 1 1 *" [list ::app::run $name $words] }
    }
    proc note {text} { variable dir; set fh [open $dir/notes.txt a]; puts $fh $text; close $fh }
    proc run {name words} {
        variable dir
        note "$name$words by '[::lyn::auth::user]'"
        switch -- $name {
            prints { puts "printed\n\{"; puts stderr "and \" more" }
            throws { error "redis://app:S3cr/et@1@cache:6379 refused\nsecond line \{" }
            silent { error "" }
            exits { exit 3 }
            killed { exec kill -9 [pid]; after 5000 }
            leaves { note "left [exec /bin/sleep 25 >/dev/null 2>/dev/null </dev/null &]"; exit 4 }
            reads { note "read '[gets stdin]'" }
            slow { after 5000; note "slow is done" }
            clears { file delete [string range [lindex $::argv end] [string length --result=] end] }
            long { return [string repeat x 100000] }
        }
    }
}
}
    }
    proc _tasks_app {} {
        variable tasks_app
        clean_slate
        ::lyn::db::reset
        ::lyn::schedule::reset
        set dir [make_project $tasks_app {{"name": "Tasks", "bootstrap": "app/boot.tcl"}}]
        set app [::lyn::app::new [dict create project [::lyn::project::new $dir] studioEnabled 1]]
        ::lyn::activity::start [dict get [dict get [::lyn::app::get $app] project] cacheDir]
        return [list $app [::lyn::testing::tester_new $app] $dir]
    }
    # (a busy computer takes its time to start a process: Studio waits longer here)
    proc _run_now {t id {wait 30000}} {
        set was $::lyn::taskruns::wait_ms
        set ::lyn::taskruns::wait_ms $wait
        set r [_studio $t schedules/run [_json_body id [_js $id]]]
        set ::lyn::taskruns::wait_ms $was
        return $r
    }
    proc _task {t id} { foreach task [dict get [_studio $t schedules] tasks] { if {[dict get $task id] eq $id} { return $task } } }
    proc _endings {dir} { set all [list]; foreach f [glob -nocomplain $dir/*] { lappend all [file extension $f] }; return $all }
    proc _until {script} { for {set i 0} {$i < 400} {incr i} { if {[uplevel 1 $script]} { return 1 }; after 25 }; return 0 }

    test_case "Run now: in a process of its own, with what came of it" {
        lassign [_tasks_app] app t dir
        assert_eq [llength [dict get [_studio $t schedules] tasks]] 15
        set r [_run_now $t 0:notes]
        assert_eq "[dict get $r ok] [dict get $r status] [dict get $r error]" "1 ran "
        assert_true {[dict get $r durationMs] >= 0}
        assert_eq [get_file $dir/notes.txt] "notes by ''\n" "once, and nobody is signed in"
        set task [_task $t 0:notes]
        assert_eq "[dict get $task lastRun status] [dict get $task running]" "ran 0"
        assert_eq [dict get [_run_now $t 1:prints] status] ran
        set m $::lyn::mask::text
        foreach {id want} [list 2:throws "redis://$m@cache:6379 refused\nsecond line \{" 3:silent "The task failed" 4:exits "The task ended its process (exit code 3)" 5:killed "The task ended its process (signal 9)"] {
            set r [_run_now $t $id]
            assert_eq "[dict get $r ok] [dict get $r status] [dict get $r error]" "0 failed $want"
            assert_eq "[dict get [_task $t $id] lastRun status] [dict get [_task $t $id] lastRun error]" "failed $want"
        }
        # One that answers between the last look at its answer and the end of its process has answered
        proc ::lyn::taskruns::gets {pipe lineVar} {
            upvar 1 $lineVar line result result
            ::lyntest::put_file [file dirname $result] [file tail $result] "ran 7.5 {}\n"
            set line 0
            return 1
        }
        set r [_run_now $t 0:notes]
        rename ::lyn::taskruns::gets ""
        assert_eq "[dict get $r status] [dict get $r durationMs] [dict get $r error]" "ran 7.5 "
        # A program that it started goes on: it can run again
        foreach _ {1 2} { assert_eq [dict get [_run_now $t 6:leaves] error] "The task ended its process (exit code 4)" }
        # (it doesn't have what the server waits at)
        set result [::lyn::util::private_temp_file run]
        set pipe [::lyn::taskruns::_start $dir 6:leaves $result]
        set said ""
        assert_true {[_until { append said [read $pipe]; eof $pipe }]} "the end is seen though the program goes on"
        close $pipe
        file delete $result
        assert_eq $said "4\n"
        foreach {_ pid} [regexp -all -inline {left (\d+)} [get_file $dir/notes.txt]] { catch {exec kill $pid} }
        # What somebody types where the server runs isn't for the task
        put_file $dir ask.tcl "source [list [file join [::lyn::root_dir] lib lyn lyn.tcl]]
            set ::lyn::taskruns::wait_ms 30000
            puts \[::lyn::json::encode \[::lyn::taskruns::run \[::lyn::project::new [list $dir]\] 14:reads\]\]"
        assert_contains [exec [info nameofexecutable] $dir/ask.tcl << "typed\n"] {"status":"ran"}
        assert_contains [get_file $dir/notes.txt] "read ''"
        # Two of one name, and one whose name is anything
        foreach {id said} [list 8:twin twinfirst 9:twin twinsecond "12:od d; \[\"\u65e5" "od d; \[\"\u65e5" "13:-force a(b)" "-force a(b)"] {
            assert_eq [dict get [_run_now $t $id] status] ran $id
            assert_true {[string match "*$said by*" [string map {[ . ] .} [get_file $dir/notes.txt]]] || [string first "$said by" [get_file $dir/notes.txt]] >= 0} $id
        }
        assert_eq [dict get [_run_now $t 10:long] status] ran
        # What it had to say was in one of the files that it deleted
        set r [_run_now $t 11:clears]
        assert_eq "[dict get $r status] [dict get $r error]" "failed The task ended its process (exit code 0)"
        foreach {status body} {400 {{}} 400 {{"id":""}} 400 {{"id":null}} 422 {{"id":1.5}} 422 {{"id":["0:notes"]}} 404 {{"id":0}} 404 {{"id":"notes"}} 404 {{"id":"1:notes"}} 404 {{"id":"0:notes "}} 404 {{"id":"../0:notes"}}} {
            _studio_no $t $status schedules/run $body
        }
        # No file of a result stays, and one whose server died goes with the next run
        set runs $dir/.lyn-cache/studio/runs
        assert_eq [lsort -unique [_endings $runs]] .lock
        foreach {name age} {aaaaaaaaaaaaaaaa 61 0000000000000001-0000000a 61 0000000000000001-0000000a-77 61 bbbbbbbbbbbbbbbb 30} { put_file $runs $name.tmp ""; file mtime $runs/$name.tmp [expr {[clock seconds] - $age}] }
        assert_eq [dict get [_run_now $t 0:notes] status] ran
        assert_eq [glob -nocomplain -tails -directory $runs *.tmp] bbbbbbbbbbbbbbbb.tmp
        _studio_end $dir
        ::lyn::activity::reset
        ::lyn::schedule::reset
    }

    test_case "Run now: a long one goes on, a second click is refused, and the last run is known afterwards" {
        lassign [_tasks_app] app t dir
        set r [_run_now $t 7:slow 1000]
        assert_true {[_until { expr {[file exists $dir/notes.txt]} }]} "it has started"
        assert_true {[dict get [_task $t 7:slow] running]}
        set again [_run_now $t 7:slow]
        assert_eq "[dict get $r ok] [dict get $r status] [dict get $r durationMs]" "1 running "
        assert_eq "[dict get $again ok] [dict get $again status] [dict get $again error]" "0 skipped Not run: it is still running"
        # Another one at the same time
        assert_eq [dict get [_run_now $t 0:notes] status] ran
        # Who sees that it has ended can click again: the lock is given back before
        proc _locks {dir args} {
            foreach f [glob $dir/.lyn-cache/studio/runs/*.lock] { lappend taken [::lyn::filelock::is_taken $f] }
            return [set ::lyntest::taken [lsort $taken]]
        }
        set ending [list ::lyntest::_locks $dir]
        trace add execution ::lyn::activity::run_ended enter $ending
        put_file $dir said.txt ""
        assert_eq [::lyn::taskruns::run_here $dir/.lyn-cache [::lyn::crypto::hex_encode 0:notes] $dir/said.txt {}] ran
        trace remove execution ::lyn::activity::run_ended enter $ending
        assert_eq [string range [get_file $dir/said.txt] 0 3] "ran "
        assert_eq $::lyntest::taken {0 1} "only that of the slow one"
        assert_true {[_until { expr {![dict get [_task $t 7:slow] running] && [dict get [_task $t 7:slow] lastRun] ne ""} }]} "it ends"
        assert_eq [dict get [_task $t 7:slow] lastRun status] ran
        assert_eq [regexp -all {slow is done} [get_file $dir/notes.txt]] 1
        _studio_end $dir
        ::lyn::activity::reset
        ::lyn::schedule::reset
    }

    test_case "Run now: an app that doesn't start, a task that only this server has, and no project" {
        lassign [_tasks_app] app t dir
        ::lyn::schedule::call here "* * * * *" ::lyntest::_yes
        assert_contains [dict get [_run_now $t 15:here] error] "doesn't know this task"
        put_file $dir app/boot.tcl "namespace eval app { proc boot {appId rootDir} { error {no redis://app:S3cr/et@1@cache} } }"
        set r [_run_now $t 0:notes]
        assert_eq "[dict get $r status] [dict get $r error]" "failed The app didn't start: no redis://$::lyn::mask::text@cache"
        # A folder that can't be written to: there is no place for the answer, and no task runs without its lock
        put_file $dir app/boot.tcl "namespace eval app { proc boot {appId rootDir} { ::lyn::schedule::call notes {* * * * *} {::lyntest_none} } }"
        file delete -force $dir/.lyn-cache/studio
        put_file $dir .lyn-cache/studio "a file"
        assert_contains [dict get [_run_now $t 0:notes] error] "The task didn't run: "
        put_file $dir said.txt ""
        assert_eq [::lyn::taskruns::run_here $dir/.lyn-cache [::lyn::crypto::hex_encode 0:notes] $dir/said.txt {}] failed
        assert_contains [get_file $dir/said.txt] "The task didn't run: "
        _studio_end $dir
        set app [::lyn::app::new [dict create studioEnabled 1]]
        assert_contains [dict get [_run_now [::lyn::testing::tester_new $app] 0:notes] error] "no project folder"
        ::lyn::activity::reset
        ::lyn::schedule::reset
    }

    test_case "The commands: schedule:run notes its runs, says why one failed, and mail of a worker is kept" {
        clean_slate
        ::lyn::db::reset
        ::lyn::schedule::reset
        set dir [make_project {app/boot.tcl {
namespace eval app {
    proc boot {appId rootDir} {
        ::lyn::mailer::use_log $rootDir/mail.log
        ::lyn::schedule::call works "* * * * *" ::app::works "Every minute"
        ::lyn::schedule::call fails "* * * * *" ::app::fails
        ::lyn::schedule::call odd "every morning" ::app::works "Early"
    }
    proc works {} { ::lyn::mailer::send {from a@x.io to b@x.io subject "From a task" text t} }
    proc fails {} { error "No paper" }
}
}} {{"name": "Tasks", "bootstrap": "app/boot.tcl", "database": "app.sqlite"}}]
        set lynt [list [info nameofexecutable] [file join [::lyn::root_dir] bin lynt]]
        # No server ran here: nothing is kept
        catch {exec {*}$lynt schedule:run $dir 2>@1} said
        assert_contains $said "works: ran"
        assert_contains $said "fails: failed (No paper)"
        # A time that can't be read: the app starts, and the log and the list say which task it is
        set why "Can't read the time 'every morning': five fields"
        assert_contains $said " SCHEDULE odd: $why"
        assert_contains $said "odd: failed ($why"
        assert_contains [exec {*}$lynt schedule:list $dir 2>/dev/null] "  * * * * *  works \u2014 Every minute\n  * * * * *  fails \u2014 \n  every morning  odd \u2014 Early ($why"
        assert_true {![file exists $dir/.lyn-cache/studio]}
        set app [::lyn::app::new [dict create project [::lyn::project::new $dir] studioEnabled 1]]
        set t [::lyn::testing::tester_new $app]
        ::lyn::activity::start [dict get [dict get [::lyn::app::get $app] project] cacheDir]
        catch {exec {*}$lynt schedule:run $dir 2>@1} said
        assert_eq [dict get [_task $t 1:fails] lastRun error] "No paper"
        assert_eq [dict get [_task $t 0:works] description] "Every minute"
        # A mail that waits in the queue: every byte of it arrives, and it is sent by the worker
        set all "\u65e5 [_emoji] "
        for {set i 0} {$i < 256} {incr i} { append all [format %c $i] }
        ::lyn::mailer::queue [dict create from a@x.io to {"Ann <ann@x.io>"} subject "From a worker [_emoji]" text $all]
        catch {exec {*}$lynt queue:work $dir --queue=mail 2>@1} said
        set mails [dict get [_studio $t mail] messages]
        _same [dict get [lindex $mails 0] subject] "From a worker [_emoji]" $said
        _same [dict get [_studio $t mail/message?id=[dict get [lindex $mails 0] id]] text] $all
        assert_contains [get_file $dir/mail.log] "From a worker"
        # A server that is down at first: the second try sends the same
        ::lyn::queue::reset
        ::lyn::mailer::use_smtp 127.0.0.1 1
        ::lyn::mailer::queue [dict create from a@x.io to ann@x.io subject Twice text $all]
        ::lyn::queue::work mail
        ::lyn::mailer::use_log $dir/second.log
        _studio $t queue/retry {{"all":true}}
        ::lyn::queue::work mail
        foreach {mail want} [list 0 logged 1 failed] {
            set m [lindex [dict get [_studio $t mail] messages] $mail]
            assert_eq "[dict get $m subject] [dict get $m status]" "Twice $want"
            _same [dict get [_studio $t mail/message?id=[dict get $m id]] text] $all $want
        }
        foreach {status id} {400 "" 404 nope 404 ../../.env 404 %00 404 on} { _studio_no $t $status mail/message?id=$id }
        # A new server: the mails and the runs are still there
        set t [::lyn::testing::tester_new [::lyn::app::new [dict create project [::lyn::project::new $dir] studioEnabled 1]]]
        assert_true {[llength [dict get [_studio $t mail] messages]] >= 4}
        _studio $t mail/clear "{}"
        assert_eq [dict get [_studio $t mail] messages] ""
        _studio_end $dir
        ::lyn::activity::reset
        ::lyn::schedule::reset
        ::lyn::mailer::reset
        ::lyn::queue::reset
    }

    # ------------------------------------------------------------------ the Live Hub

    test_case "Live Hub: what is sent arrives as it was written, in a database and in memory" {
        foreach where {database memory} {
            if {$where eq "database"} { lassign [_studio_app] app t dir } else {
                clean_slate
                ::lyn::db::reset
                set dir [make_project {} {{}}]
                set t [::lyn::testing::tester_new [::lyn::app::new [dict create project [::lyn::project::new $dir] studioEnabled 1]]]
            }
            ::lyn::live::reset
            ::lyn::live::channel teas ::lyntest::_yes
            ::lyn::live::channel "tea:{id}" ::lyntest::_yes
            ::lyn::live::channel "news.*" ::lyntest::_yes
            set l [_studio $t live]
            assert_eq "[dict get $l transport] [dict get $l scope] [dict get $l history] [dict get $l events]" [expr {$where eq "database" ? "database shared all " : "memory process all "}]
            if {$where eq "database"} { assert_true {"_lyn_live_events" ni [::lyn::db::tables]} "reading made no table" }
            assert_eq [dict get $l channels] {{name teas pattern 0 subscribers {}} {name tea:{id} pattern 1 subscribers {}} {name news.* pattern 1 subscribers {}}}
            foreach {channel payload registered want} [list \
                teas {{"n": 9007199254740993}} 1 {{"n":9007199254740993}} tea:7 "\"</script>\"" 1 "\"</script>\"" teas "\"a\\u0000b\"" 1 "\"a\\u0000b\"" nobody "\[1,2.5,true\]" 0 "\[1,2.5,true\]" \
                -all "\"-code error\"" 0 "\"-code error\"" "a(b)" "\{\"a(b)\":\"\$x \[exit\]\"\}" 0 "\{\"a(b)\":\"\$x \[exit\]\"\}" "\$x \[exit\]" 1 0 1 \
                teas "" 1 null teas " \n " 1 null " teas " "null" 1 null teas "{}" 1 "{}" teas "\[\]" 1 "\[\]" teas "\"\"" 1 "\"\"" teas "\"\\ud83c\\udf75\"" 1 ""] {
                assert_eq [dict get [_studio $t live/send [_json_body channel [_js $channel] payload [_js $payload]]] registered] $registered "$channel $payload"
                set e [lindex [dict get [_studio $t live] events] 0]
                assert_eq "[dict get $e channel] [dict get $e event]" "[string trim $channel] change"
                if {$want ne ""} { assert_eq [dict get $e payload] $want } else { _same [dict get $e payload] "\"[_emoji]\"" }
            }
            foreach {status body} [list 400 {{}} 400 {{"channel":" "}} 422 {{"channel":7}} 422 {{"channel":"teas","payload":7}} 422 {{"channel":"teas","payload":{"a":1}}} 422 {{"channel":"tea:{id}"}} 422 {{"channel":"news.*"}} \
                422 [_json_body channel [_js teas] payload [_js "\x7boops"]] 422 {{"channel":"teas","payload":"{\"a\":1,}"}} 422 {{"channel":"teas","payload":"1e400"}} 422 {{"channel":"teas","payload":"[{\"a\":[-1e400]}]"}} 422 {{"channel":"teas","payload":"NaN"}} \
                422 {{"channel":"teas","payload":"1 2"}} 422 [_json_body channel [_js teas] payload [_js [string repeat \[ 5000]]] ] {
                _studio_no $t $status live/send $body
            }
            # 64 KiB, and a byte more. Studio shows 8 KiB of it, never half a character
            set max "\"[string repeat x 65534]\""
            _studio $t live/send [_json_body channel [_js teas] payload [_js $max]]
            set shown [dict get [lindex [dict get [_studio $t live] events] 0] payload]
            assert_eq "[string length $shown] [string index $shown end]" "8193 \u2026"
            _studio_no $t 422 live/send [_json_body channel [_js teas] payload [_js "$max "]]
            _studio $t live/send [_json_body channel [_js teas] payload [_js "\"[string repeat \u00e9 5000]\""]]
            assert_true {[string length [::lyn::util::utf8 [dict get [lindex [dict get [_studio $t live] events] 0] payload]]] <= 8195}
            # The limit counts bytes: two for each of these
            _studio $t live/send [_json_body channel [_js teas] payload [_js "\"[string repeat \u00e9 32767]\""]]
            _studio_no $t 422 live/send [_json_body channel [_js teas] payload [_js "\"[string repeat \u00e9 32768]\""]]
            for {set i 1} {$i <= 60} {incr i} { ::lyn::live::publish "many$i" tick [::lyn::json::jint $i] }
            set l [_studio $t live]
            assert_eq "[llength [dict get $l events]] [dict get [lindex [dict get $l events] 0] payload] [dict get [lindex [dict get $l events] end] payload]" "50 60 11"
            assert_eq [dict get [lindex [dict get $l channels] 3] name] many60 "the app's own first, then the newest"
            for {set i 1} {$i <= 250} {incr i} { ::lyn::live::publish "more$i" }
            assert_eq [llength [dict get [_studio $t live] channels]] 200
            _studio_end $dir
            ::lyn::live::reset
        }
        # A database in memory is this process's own
        lassign [_studio_app] app t dir
        ::lyn::db::connect sqlite::memory:
        ::lyn::live::publish teas ready
        set l [_studio $t live]
        assert_eq "[dict get $l transport] [dict get $l scope] [llength [dict get $l events]]" "database process 1"
        # An event without a payload, as another program may write it
        ::lyn::db::execute {UPDATE _lyn_live_events SET payload = ''}
        assert_eq [dict get [lindex [dict get [_studio $t live] events] 0] payload] null
        _studio_end $dir
        ::lyn::live::reset
    }
}
