# tests/test_batteries.tcl — DB/TX/Migrations/ORM, Cache, Storage, Mailer, Queue, Cron, Live SSE, RBAC, UiKit, LSP & Live TCP Server

namespace eval ::lyntest {
    test_case "DB: SQLite WAL, QueryBuilder, Transactions (rollback + after_commit), Migrations & ActiveRecord ORM (H-22)" {
        set tmpd [make_temp_dir db_test]
        ::lyn::db::connect "sqlite:[file join $tmpd app.sqlite]"
        set migDir [file join $tmpd migrations]
        file mkdir $migDir
        set fh [open [file join $migDir 20260101_create_items.sql] w]
        puts $fh "-- UP\nCREATE TABLE items (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, secret TEXT DEFAULT '', is_admin INTEGER DEFAULT 0);\n-- DOWN\nDROP TABLE items;"
        close $fh

        set applied [::lyn::migrations::migrate $migDir]
        assert_eq [llength $applied] 1 "1 migration applied"
        assert_true {[lsearch -exact [::lyn::db::tables] items] >= 0}

        catch {
            ::lyn::db::transaction {
                ::lyn::db::qb_insert [::lyn::db::qb items] [dict create name "RollbackItem"]
                ::lyn::db::after_commit { set ::lyntest::_ac_ran 1 }
                error "force rollback"
            }
        }
        assert_eq [::lyn::db::qb_count [::lyn::db::qb items]] 0 "Rolled back insert must not persist"

        set ::lyntest::_ac_ran 0
        ::lyn::db::transaction {
            ::lyn::db::qb_insert [::lyn::db::qb items] [dict create name "GoodItem"]
            ::lyn::db::after_commit { set ::lyntest::_ac_ran 1 }
        }
        assert_eq [::lyn::db::qb_count [::lyn::db::qb items]] 1
        assert_eq $::lyntest::_ac_ran 1 "after_commit must fire after commit"

        ::lyn::model::reset
        ::lyn::model::define Item [dict create table items fillable {name secret} guarded {is_admin} hidden {secret}]
        set created [::lyn::model::create Item [dict create name "Widget" secret "top-secret" is_admin 1]]
        assert_eq [dict get $created name] "Widget"
        assert_eq [dict get $created is_admin] 0 "Guarded column must not be mass-assigned"
        assert_true {![dict exists $created secret]} "Hidden column must be stripped from output"

        set rb [::lyn::migrations::rollback $migDir]
        assert_eq [llength $rb] 1 "Rollback reversed migration"
        file delete -force $tmpd
    }

    test_case "Cache (tags + Redis RESP2), Local Storage (signed temp URL) & Mailer (Fake + Queueable)" {
        ::lyn::cache::reset
        ::lyn::cache::put k1 "v1" 60 {tagA}
        ::lyn::cache::put k2 "v2" 60 {tagA tagB}
        assert_eq [::lyn::cache::get k1] "v1"
        ::lyn::cache::flush_tag tagA
        assert_eq [::lyn::cache::get k1 ""] ""
        assert_eq [::lyn::cache::get k2 ""] ""
        set resp2 [::lyn::cache::redis_encode_cmd {SET foo bar}]
        assert_contains $resp2 "*3\r\n\$3\r\nSET\r\n"

        set tmpd [make_temp_dir stor_test]
        ::lyn::storage::reset
        ::lyn::storage::register_local local $tmpd "/storage" [::lyn::crypto::random_hex 32]
        ::lyn::storage::put "notes/hello.txt" "hello lyn-tcl" local
        assert_eq [::lyn::storage::exists "notes/hello.txt" local] 1
        assert_eq [::lyn::storage::get "notes/hello.txt" local] "hello lyn-tcl"
        set turl [::lyn::storage::temporary_url "notes/hello.txt" 300 local]
        assert_contains $turl "signature="
        regexp {expires=([0-9]+)&signature=([0-9a-f]+)} $turl -> exp sig
        assert_eq [::lyn::storage::verify_temporary_url "notes/hello.txt" $exp $sig local] 1
        assert_eq [::lyn::storage::verify_temporary_url "notes/hello.txt" $exp "0000" local] 0
        file delete -force $tmpd

        ::lyn::mailer::fake
        ::lyn::mailer::send [dict create to "alice@example.com" subject "Welcome" text "Hello Alice"]
        assert_eq [llength [::lyn::mailer::sent]] 1
    }

    test_case "Durable Queue (lease + progress + H-19 is_owner), Vixie Cron Schedule & Deny-by-default Live SSE (H-19)" {
        ::lyn::db::connect "sqlite::memory:"
        ::lyn::queue::reset
        ::lyn::queue::ensure_tables
        ::lyn::queue::register sum_job [list apply {{payload ctx} {
            set jid [dict get $ctx id]
            set tot [expr {[dict get $payload a] + [dict get $payload b]}]
            ::lyn::queue::update_progress $jid completed 100 "Done" [::lyn::json::obj sum [::lyn::json::jint $tot]]
        }}]
        set jid [::lyn::queue::dispatch sum_job [dict create a 19 b 23] default 0 77]
        assert_eq [::lyn::queue::is_owner $jid [dict create id 77]] 1
        assert_eq [::lyn::queue::is_owner $jid [dict create id 88]] 0 "H-19 non-owner denied"
        set ran [::lyn::queue::work default 5]
        assert_eq $ran 1
        set prog [::lyn::queue::job_progress $jid]
        assert_eq [dict get $prog status] "completed"
        assert_contains [dict get $prog result] "\"sum\":42"

        ::lyn::schedule::reset
        set ts [clock scan "2026-06-15 10:15:00" -format "%Y-%m-%d %H:%M:%S" -gmt 1]
        assert_eq [::lyn::schedule::is_due "*/5 * * * *" $ts] 1
        assert_eq [::lyn::schedule::is_due "15 10 * * 1" $ts] 1
        assert_eq [::lyn::schedule::is_due "30 10 * * *" $ts] 0

        ::lyn::live::reset
        assert_eq [::lyn::live::can_subscribe "private:99" ""] 0 "Unregistered live channel denied by default"
        ::lyn::live::channel "board:*" [list apply {{u params} { expr {$u ne ""} }}]
        assert_eq [::lyn::live::can_subscribe "board:1" ""] 0
        assert_eq [::lyn::live::can_subscribe "board:1" [dict create id 1]] 1
        ::lyn::live::publish "board:1" "moved"
        ::lyn::auth::reset
        ::lyn::auth::set_propagated_user [dict create id 1]
        set liveReq [::lyn::http::request_new GET "/_lyn/live?channels=board:1&cursor=0" {Host 127.0.0.1 Accept application/json}]
        set liveRes [::lyn::live::handle $liveReq]
        assert_eq [dict get $liveRes status] 200
        assert_contains [dict get $liveRes body] "board:1"
        ::lyn::auth::set_propagated_user ""
    }

    test_case "Granular RBAC Permissions (roles, groups, wildcards), UiKit & LSP 3.17" {
        ::lyn::db::connect "sqlite::memory:"
        ::lyn::permissions::ensure_tables
        ::lyn::permissions::reset
        ::lyn::permissions::define tasks.delete "Delete Tasks" Tasks
        ::lyn::permissions::define deploy.run "Run Deploy" Ops
        set rid [dict get [::lyn::permissions::create_role "Editor" editor "Can edit tasks" {tasks.* comments.create} 0] id]
        set gid [dict get [::lyn::permissions::create_group "Ops Team" ops "Operations" [list $rid] [list 501]] id]
        ::lyn::permissions::assign_role_to_user 501 $rid
        set u501 [dict create id 501 role member]
        assert_eq [::lyn::permissions::allowed tasks.delete $u501] 1 "Wildcard tasks.* matches tasks.delete"
        assert_eq [::lyn::permissions::allowed billing.wipe $u501] 0 "Unassigned permission denied"

        assert_true {[llength [::lyn::uikit::list_components]] >= 5}
        assert_contains [::lyn::uikit::generate_component Modal] "Modal"
        set lspInit [::lyn::lsp::handle_message [dict create jsonrpc "2.0" id 1 method "initialize" params [dict create]]]
        assert_contains [::lyn::json::encode $lspInit] "completionProvider"
    }

    test_case "Live TCP HttpServer socket exchange on ephemeral port" {
        set tbl [::lyn::routing::new_table]
        ::lyn::routing::add_endpoint tbl [dict create method GET pattern "/ping" name ping handler [list apply {{req args} {
            return [::lyn::http::response_json [::lyn::json::obj pong [::lyn::json::jbool 1] lang [::lyn::json::jstr tcl]]]
        }}]]
        set appId [::lyn::app::new [dict create routes $tbl]]
        set srv [::lyn::server::start "127.0.0.1" 0 [list ::lyn::app::handle $appId]]
        set port [dict get $srv port]

        set sock [socket 127.0.0.1 $port]
        # (without waiting: the server answers in this process, and couldn't while the client waits for the rest)
        fconfigure $sock -translation binary -buffering full -blocking 0
        puts -nonewline $sock "GET /ping HTTP/1.1\r\nHost: 127.0.0.1:${port}\r\nConnection: close\r\n\r\n"
        flush $sock
        set ::lyntest::_tcp_resp ""
        set ::lyntest::_tcp_done 0
        fileevent $sock readable [list apply {{s} {
            set chunk [read $s]
            append ::lyntest::_tcp_resp $chunk
            if {[eof $s]} { set ::lyntest::_tcp_done 1; close $s }
        }} $sock]
        set tid [after 3000 {set ::lyntest::_tcp_done 2}]
        vwait ::lyntest::_tcp_done
        catch {after cancel $tid}
        ::lyn::server::stop [dict get $srv id]

        assert_eq $::lyntest::_tcp_done 1 "TCP HTTP response completed cleanly"
        assert_contains $::lyntest::_tcp_resp "HTTP/1.1 200 OK"
        assert_contains $::lyntest::_tcp_resp "\"pong\":true"
    }

    test_case "Jobs: one that reports its progress isn't given to a second worker" {
        clean_slate
        ::lyn::db::connect sqlite::memory:
        set ::_took [list]
        ::lyn::queue::register slow {apply {{payload job} {
            lappend ::_took [dict get $job id]
            set id [dict get $job id]
            # a minute has passed, and it says that it is still at work
            ::lyn::db::execute {UPDATE _lyn_jobs SET reserved_at = reserved_at - 61 WHERE id = ?} [list $id]
            ::lyn::queue::update_progress $id running 50 Halfway
            if {[llength $::_took] < 3} { ::lyn::queue::work }
        }}}
        set id [::lyn::queue::dispatch slow]
        ::lyn::queue::work
        assert_eq $::_took $id
        assert_eq [dict get [::lyn::queue::job_progress $id] status] completed
    }

    test_case "Jobs: a worker that lost its job can't report on it, finish it or fail it" {
        clean_slate
        ::lyn::db::connect sqlite::memory:
        foreach end {return error report} {
            set ::_took [list]
            ::lyn::queue::register "lost-$end" [list apply {{end payload job} {
                set id [dict get $job id]
                lappend ::_took [dict get $job attempts]
                # silent for a minute, and another worker takes it
                ::lyn::db::execute {UPDATE _lyn_jobs SET attempts = 2, reserved_by = 'other' WHERE id = ?} [list $id]
                switch $end {
                    error { error "too late" }
                    report { ::lyn::queue::update_progress $id running 90 "Still me"; lappend ::_took reported }
                }
            }} $end]
            set id [::lyn::queue::dispatch "lost-$end" {} default 0 "" "key-$end"]
            ::lyn::queue::work default 1
            assert_eq $::_took 1 $end
            assert_eq [dict get [::lyn::queue::job_progress $id] status] running $end
            assert_eq [dict get [::lyn::queue::job_progress $id] progress] 5 $end
            assert_eq [llength [::lyn::db::query {SELECT id FROM _lyn_jobs WHERE id = ? AND reserved_by = 'other'} [list $id]]] 1 $end
            assert_eq [::lyn::queue::dispatch "lost-$end" {} default 0 "" "key-$end"] $id "the key is still taken"
        }
        assert_eq [llength [::lyn::db::query {SELECT id FROM _lyn_failed_jobs}]] 0
    }

    test_case "Jobs: one that leaves a transaction open fails, and the ones after it are done" {
        clean_slate
        set dir [make_temp_dir jobs]
        ::lyn::db::reset
        ::lyn::db::connect sqlite:$dir/a.sqlite
        ::lyn::db::connect sqlite:$dir/b.sqlite other
        foreach db {default other} { ::lyn::db::execute {CREATE TABLE done (word TEXT)} {} $db }
        proc _writes {word dbs end payload job} {
            foreach db $dbs {
                if {$end ne ""} { ::lyn::db::execute BEGIN {} $db }
                ::lyn::db::execute {INSERT INTO done VALUES (?)} [list $word] $db
            }
            if {$end eq "error"} { error "no paper" }
        }
        ::lyn::queue::register works [list ::lyntest::_writes worked {default other} ""]
        foreach {dbs end why} {default return "in the database 'default'," other return "in the database 'other'," {default other} return "in the database 'default' and in 'other'," {default other} error "no paper"} {
            ::lyn::queue::register leaves [list ::lyntest::_writes left $dbs $end]
            set id [::lyn::queue::dispatch leaves]
            ::lyn::queue::dispatch works
            assert_eq [::lyn::queue::work] 2 $dbs
            foreach db {default other} { assert_eq [::lyn::db::query {SELECT word FROM done} {} $db] {{word worked}} "$dbs: $db"; ::lyn::db::execute {DELETE FROM done} {} $db }
            assert_eq [dict get [::lyn::queue::job_progress $id] status] failed $dbs
            assert_contains [dict get [lindex [::lyn::db::query {SELECT error_message FROM _lyn_failed_jobs ORDER BY id DESC}] 0] error_message] $why
        }
        # A transaction of whoever runs the jobs stays open
        ::lyn::queue::dispatch works
        ::lyn::db::transaction { ::lyn::db::execute {INSERT INTO done VALUES ('mine')} {} other; ::lyn::queue::work } other
        assert_eq [list [::lyn::db::query {SELECT word FROM done}] [::lyn::db::query {SELECT word FROM done} {} other]] {{{word worked}} {{word mine} {word worked}}}
        ::lyn::db::reset
    }

    test_case "Jobs: one whose payload can't be read fails, and the ones behind it are done" {
        clean_slate
        ::lyn::db::reset
        ::lyn::db::connect sqlite::memory:
        set ::_done [list]
        ::lyn::queue::register works {apply {{payload job} { lappend ::_done [dict get $payload n] }}}
        foreach n {1 2 3} { set id($n) [::lyn::queue::dispatch works [dict create n $n]] }
        # (as another program could have written them)
        ::lyn::db::execute {UPDATE _lyn_jobs SET payload = '["n", pin-4711' WHERE id = ?} [list $id(1)]
        ::lyn::db::execute {UPDATE _lyn_jobs SET payload = '', attempts = 7 WHERE id = ?} [list $id(3)]
        assert_eq [::lyn::queue::work] 3
        assert_eq $::_done 2
        assert_eq [::lyn::db::query {SELECT COUNT(*) AS n FROM _lyn_jobs}] {{n 0}}
        set failed [::lyn::db::query {SELECT id, error_message FROM _lyn_failed_jobs ORDER BY id}]
        assert_eq [llength $failed] 2
        foreach f $failed { assert_contains [dict get $f error_message] "The job's payload can't be read" }
        # Put back, it would fail again: it stays, and the others go
        set bad [dict get [lindex $failed 0] id]
        assert_throws {::lyn::queue::retry $bad} "The payload of job #$bad can't be read"
        ::lyn::queue::register works {apply {{payload job} { error "no paper" }}}
        ::lyn::queue::dispatch works {n 4}
        ::lyn::queue::work
        assert_eq [::lyn::queue::retry_failed] 1
        assert_eq [::lyn::db::query {SELECT COUNT(*) AS n FROM _lyn_failed_jobs}] {{n 2}}
        ::lyn::db::reset
    }

    test_case "Jobs: pages read that one failed, and why only when the error is for visitors; the log and the list have the reason" {
        clean_slate
        ::lyn::db::reset
        ::lyn::db::connect sqlite::memory:
        ::lyn::queue::register fails {apply {{payload job} { eval [dict get $payload how] }}}
        foreach {how told} {
            {error "can't open /srv/shop/secret.key"} "The job failed"
            {::lyn::throw_http 422 "The file has no rows"} "The file has no rows"
            {::lyn::db::query {SELECT pin FROM nowhere}} "The job failed"
        } {
            set id [::lyn::queue::dispatch fails [dict create how $how]]
            ::lyn::queue::work
            set p [::lyn::queue::job_progress $id]
            assert_eq [list [dict get $p status] [dict get $p message] [dict get $p error]] [list failed $told $told]
            set event [lindex [::lyn::db::query {SELECT payload FROM _lyn_live_events ORDER BY id DESC LIMIT 1}] 0]
            assert_eq [dict get [::lyn::json::parse_plain [dict get $event payload]] message] $told
            set kept [dict get [lindex [::lyn::queue::failed 1] 0] error_message]
            assert_contains $kept [lindex {{secret.key} {no rows} {no such table}} [incr n]-1]
        }
        ::lyn::queue::register unknown {}
        dict unset ::lyn::queue::handlers unknown
        set id [::lyn::queue::dispatch unknown]
        ::lyn::queue::work
        assert_eq [dict get [::lyn::queue::job_progress $id] error] "The job failed"
        ::lyn::db::reset
    }

    test_case "Jobs: a worker goes on when its database was away for a moment, and in the one that took its place" {
        clean_slate
        ::lyn::db::reset
        set dir [make_project {}]
        set file $dir/jobs.sqlite
        # A database with jobs, as one file
        set fill {{file words} {
            ::lyn::db::connect sqlite:$file
            foreach w $words { ::lyn::queue::dispatch note [dict create word $w] }
            ::lyn::db::query {PRAGMA wal_checkpoint(TRUNCATE)}
            ::lyn::db::reset
        }}
        set ::_done [list]
        set ::_dir $dir
        ::lyn::queue::register note {apply {{payload job} {
            lappend ::_done [set word [dict get $payload word]]
            if {$word eq "away"} {
                foreach end {"" -wal -shm} { if {[file exists $::_dir/jobs.sqlite$end]} { file rename $::_dir/jobs.sqlite$end $::_dir/kept$end } }
                exec /bin/sh -c {sleep 1; for end in -wal -shm ""; do if [ -f "$0/kept$end" ]; then mv "$0/kept$end" "$0/jobs.sqlite$end"; fi; done} $::_dir >/dev/null 2>/dev/null &
            }
            if {$word eq "other"} { file rename -force $::_dir/next.sqlite $::_dir/jobs.sqlite }
        }}}
        apply $fill $file {one away two}
        ::lyn::db::connect sqlite:$file
        set ::lyn::db::patience_ms 20000
        assert_eq [::lyn::queue::work] 3
        assert_eq $::_done {one away two} "each of them once"
        assert_eq [::lyn::db::query {SELECT status FROM _lyn_job_progress}] {{status completed} {status completed} {status completed}}
        ::lyn::db::reset
        file delete $file $file-wal $file-shm
        set ::_done [list]
        apply $fill $file {other lost}
        apply $fill $dir/next.sqlite {three four}
        ::lyn::db::connect sqlite:$file
        ::lyn::queue::work
        assert_eq $::_done {other three four}
        # A web server doesn't wait: everybody would
        set ::lyn::db::patience_ms 0
        file delete $file $file-wal $file-shm
        set from [clock milliseconds]
        assert_throws {::lyn::queue::work} "was removed while the app was running"
        assert_true {[clock milliseconds] - $from < 2000}
        ::lyn::db::reset
        file delete -force $dir
        unset ::_done ::_dir
    }

    test_case "Jobs: one whose workers keep dying ends as failed" {
        clean_slate
        ::lyn::db::connect sqlite::memory:
        set ::_took 0
        ::lyn::queue::register deadly {apply {{payload job} { incr ::_took }}}
        set id [::lyn::queue::dispatch deadly]
        ::lyn::db::execute {UPDATE _lyn_jobs SET attempts = 3, reserved_at = 1, reserved_by = 'dead' WHERE id = ?} [list $id]
        ::lyn::queue::work
        assert_eq $::_took 0
        assert_eq [dict get [::lyn::queue::job_progress $id] status] failed
        assert_contains [dict get [lindex [::lyn::db::query {SELECT * FROM _lyn_failed_jobs}] 0] error_message] "3 workers stopped"
    }

    # What a page gets when it asks for the events after `since`, as {cursor {{channel event payload} …}}
    proc _live_after {since {channels news}} {
        set res [::lyn::live::handle [::lyn::http::request_new GET "/_lyn/live?channels=$channels&since=$since" {Host a.example Accept application/json}]]
        assert_eq [dict get $res status] 200
        set got [::lyn::json::parse_plain [dict get $res body]]
        set list [list]
        foreach e [dict get $got events] { lappend list [list [dict get $e channel] [dict get $e event] [dict get $e payload]] }
        return [list [dict get $got cursor] $list]
    }

    # A hub as after a start of the process, with two channels
    proc _live_start {{dsn ""}} {
        ::lyn::db::reset
        ::lyn::live::reset
        if {$dsn ne ""} { ::lyn::db::connect $dsn }
        foreach name {news other} { ::lyn::live::channel $name {apply {{user params} { return 1 }}} }
    }

    # The command that runs a script with the library in a process of its own
    proc _live_process {dir script} {
        set f [open $dir/process.tcl w]
        puts $f "source {[file join [::lyn::root_dir] lib lyn lyn.tcl]}\n$script"
        close $f
        return [list exec [info nameofexecutable] $dir/process.tcl]
    }

    test_case "Live: events older than a day leave the database by themselves" {
        clean_slate
        _live_start sqlite::memory:
        set asleep [::lyn::live::publish news]
        ::lyn::live::publish other
        set old [::lyn::live::publish news]
        ::lyn::db::execute {UPDATE _lyn_live_events SET created_at = created_at - 90000}
        # One of 200 numbers looks for them. The newest of them stays
        set n 1
        while {[set last [::lyn::live::publish news]] % 200} { incr n; assert_true {$n < 20000} }
        assert_eq [lindex [::lyn::db::query {SELECT MIN(id) AS a, COUNT(*) AS n FROM _lyn_live_events}] 0] [list a $old n [expr {$n + 1}]]
        # A page that saw them all misses nothing; one that slept hears once that its channels changed
        assert_eq [_live_after $old other] [list $last {}]
        assert_eq [_live_after $asleep other] [list $last {{other change {}}}]
        assert_eq [_live_after $last other] [list $last {}]
        assert_eq [lindex [_live_after 0 other] 1] {} "one that asks for the first time"
        # When they can't be removed, the log says so, and publishing goes on
        ::lyn::db::execute {CREATE TRIGGER kept BEFORE DELETE ON _lyn_live_events BEGIN SELECT RAISE(ABORT, 'they stay'); END}
        ::lyn::db::execute {UPDATE _lyn_live_events SET created_at = created_at - 90000}
        set ::lyntest::said [list]
        proc ::lyn::app::puts {to text} { lappend ::lyntest::said [lindex [split $text \n] 0] }
        set rc [catch { set n 0; while {[::lyn::live::publish news] % 200} { assert_true {[incr n] < 20000} } } err opts]
        rename ::lyn::app::puts ""
        if {$rc} { return -options $opts $err }
        assert_true {[llength $::lyntest::said] == 1 && [string match "* 500 LIVE events: they stay" [lindex $::lyntest::said 0]]} $::lyntest::said
        _live_start
    }

    test_case "Live: numbers never start over, so a page that was open before a restart hears of what comes next" {
        clean_slate
        set dir [make_temp_dir live]
        # Without a database; with one whose old events are gone, or the whole table; with one in memory; with a file that is
        # replaced by a new one, or by a copy from before
        foreach {dsn before} [list "" {} sqlite:$dir/a.sqlite {::lyn::db::execute {DELETE FROM _lyn_live_events}} sqlite:$dir/a.sqlite {::lyn::db::execute {DROP TABLE _lyn_live_events}} \
            sqlite::memory: {} sqlite:$dir/b.sqlite {} sqlite:$dir/copied.sqlite {}] {
            _live_start $dsn
            ::lyn::live::publish news
            if {[string match *copied* $dsn]} { ::lyn::db::execute "VACUUM INTO '$dir/copy.sqlite'" }
            for {set i 0} {$i < 5} {incr i} { ::lyn::live::publish news }
            set old [::lyn::live::current_cursor]
            assert_eq [_live_after $old] [list $old {}] $dsn
            ::lyn::db::reset
            file delete $dir/b.sqlite
            if {[string match *copied* $dsn]} { file delete $dir/copied.sqlite $dir/copied.sqlite-wal $dir/copied.sqlite-shm; file rename $dir/copy.sqlite $dir/copied.sqlite }
            after 20
            _live_start $dsn
            eval $before
            assert_true {[::lyn::live::publish news said [::lyn::json::jint 7]] > $old} $dsn
            lassign [_live_after $old] cursor events
            assert_eq [lindex $events end] {news said 7} "$dsn: it arrives"
            assert_true {$cursor > $old} "$dsn: and the page goes on from there"
            assert_eq [_live_after $cursor] [list $cursor {}] $dsn
        }
        # A table that an older version made: the numbers go on from the clock
        ::lyn::db::reset
        ::lyn::db::connect sqlite:$dir/c.sqlite
        ::lyn::db::execute {CREATE TABLE _lyn_live_events (id INTEGER PRIMARY KEY AUTOINCREMENT, channel TEXT NOT NULL, event TEXT NOT NULL, payload TEXT NOT NULL, created_at INTEGER NOT NULL)}
        ::lyn::db::execute {INSERT INTO _lyn_live_events (id, channel, event, payload, created_at) VALUES (40, 'news', 'change', '', ?)} [list [clock seconds]]
        assert_eq [::lyn::live::current_cursor] 40
        set now [clock milliseconds]
        set next [::lyn::live::publish news]
        assert_true {$next >= $now && $next < $now + 5000} "$next at $now"
        # A page's question doesn't wait for a program that is writing
        sqlite3 ::_live_writer $dir/c.sqlite
        ::_live_writer eval {BEGIN IMMEDIATE; INSERT INTO _lyn_live_events (channel, event, payload, created_at) VALUES ('news', 'change', '', 1)}
        set t0 [clock milliseconds]
        assert_eq [_live_after 40] [list $next {{news change {}}}]
        assert_eq [::lyn::live::current_cursor] $next
        assert_true {[clock milliseconds] - $t0 < 2000} "[expr {[clock milliseconds] - $t0}] ms"
        ::_live_writer eval ROLLBACK
        ::_live_writer close
        # Another process makes the table at the same moment as this one, and is first: one counter for both, also when many
        # events in one millisecond take it past the clock
        _live_start sqlite:$dir/d.sqlite
        ::lyn::db::query {SELECT 1}
        set ::_live_other [_live_process $dir "::lyn::db::connect sqlite:$dir/d.sqlite
            set n \[::lyn::live::publish news\]
            ::lyn::db::execute {INSERT INTO _lyn_live_events (id, channel, event, payload, created_at) VALUES (?, 'news', 'ahead', '', 1)} \[list \[incr n 60000\]\]
            puts \$n"]
        proc ::_live_first {args} {
            trace remove execution ::lyn::db::execute enter ::_live_first
            set ::_live_number [eval $::_live_other]
        }
        trace add execution ::lyn::db::execute enter ::_live_first
        foreach more {1 2 3} { assert_eq [::lyn::live::publish news] [expr {$::_live_number + $more}] }
        assert_eq [::lyn::db::query {SELECT COUNT(*) AS n FROM sqlite_sequence WHERE name = '_lyn_live_events'}] {{n 1}}
        rename ::_live_first ""
        unset ::_live_number ::_live_other
        _live_start
    }

    test_case "Live, in memory: a page from before the start, or older than the oldest event, hears once that all its channels changed" {
        clean_slate
        _live_start
        ::lyn::live::publish news
        set old [::lyn::live::current_cursor]
        _live_start
        # Nothing was published since: what the page missed isn't known, and it is told so once
        lassign [_live_after $old news,other] cursor events
        assert_eq $events {{news change {}} {other change {}}}
        assert_eq $cursor [::lyn::live::current_cursor]
        assert_eq [_live_after $cursor news,other] [list $cursor {}]
        # A page of this process isn't told that, and neither is a program that asks for the first time
        set first [::lyn::live::publish news a]
        assert_eq [_live_after $cursor news,other] [list $first {{news a {}}}]
        assert_eq [_live_after 0 news,other] [list $first {{news a {}}}]
        # A number is at least the clock's, and higher than the last one when the clock stands still
        after 20
        set now [clock milliseconds]
        set first [::lyn::live::publish news b]
        assert_true {$first >= $now && $first < $now + 2000} "$first at $now"
        # In a stream the numbers go up, too
        set stream [dict get [::lyn::live::handle [::lyn::http::request_new GET "/_lyn/live?channels=news,other&stream=1&since=$old" {Host a.example}]] body]
        set ids [list]; foreach {-> id} [regexp -all -inline {(?n)^id: ([0-9]+)$} $stream] { lappend ids $id }
        assert_eq [llength $ids] 4
        assert_eq $ids [lsort -integer $ids]
        assert_true {[lindex $ids 0] > $old && [lindex $ids end] == $first} $ids
        # A new process, before anything was published in it
        after 20
        set answer [eval [_live_process [make_temp_dir live] "
            ::lyn::live::channel news {apply {{user params} { return 1 }}}
            puts \[::lyn::live::current_cursor\]
            puts \[dict get \[::lyn::live::handle \[::lyn::http::request_new GET /_lyn/live?channels=news&since=$first {Host a.example}\]\] body\]"]]
        foreach {start body} [split $answer \n] break
        assert_true {$start > $first} "$start after $first"
        assert_eq $body "{\"cursor\":$start,\"events\":\[{\"id\":$start,\"channel\":\"news\",\"event\":\"change\",\"payload\":null}\]}"

        # The newest 2,000 are kept. Whoever saw all that went away misses nothing
        for {set i 3} {$i <= 2000} {incr i} { ::lyn::live::publish other }
        assert_eq [llength [lindex [_live_after $cursor news,other] 1]] 2000
        ::lyn::live::publish other c
        assert_eq [llength [lindex [_live_after 0 news,other] 1]] 2000
        set last [::lyn::live::publish other d]
        assert_eq [lindex [_live_after $first] 1] {}
        assert_eq [lindex [_live_after $cursor] 1] {{news change {}}} "its events are gone, but not what they say"
        assert_eq [llength [lindex [_live_after 0 news,other] 1]] 2000
        assert_eq [_live_after $last] [list $last {}]
        _live_start
    }

    test_case "Live: what is published while a page is made is heard, because its number is older than its values" {
        clean_slate
        _live_start
        lassign [make_app {
            ui/actions/news.lynt {
# @Server
proc news_of {} {
    set read [jarr [list [jint 1]]]
    ::lyntest::meanwhile
    return $read
}
}
            ui/components/news.lynt {
proc News {{first:array ""}} {
    set news [live news $first news_of]
    return (<p>{$news.length}</p>)
}
}
            ui/components/frame.lynt "proc Frame {{first:array {}}} {\n    return (<div><News first={\$first} /></div>)\n}"
            ui/pages/direct.lynt "proc Direct {} {\n    set news \[live news \[news_of\] news_of\]\n    return (<p>{\$news.length}</p>)\n}"
            ui/pages/passed.lynt "proc Passed {} {\n    set first \[news_of\]\n    return (<News first={\$first} />)\n}"
            ui/pages/deep.lynt "proc Deep {} {\n    set first \[news_of\]\n    return (<Frame first={\$first} />)\n}"
            ui/pages/two.lynt "proc Two {} {\n    set first \[news_of\]\n    return (<div><News first={\$first} /><News first={\$first} /></div>)\n}"
            ui/pages/plain.lynt "proc Plain {} {\n    set first \[news_of\]\n    return (<p>{\$first.length}</p>)\n}"
            ui/pages/perhaps.lynt "proc Perhaps {{show:bool false}} {\n    return (<div>{\$show ? <News /> : 'no news'}</div>)\n}"
        }] app t dir
        # What another process does while the page is made
        proc ::lyntest::meanwhile {} { set ::lyntest::published [::lyn::live::publish news said] }
        proc ::lyntest::asked {args} { incr ::lyntest::times }
        trace add execution ::lyn::live::current_cursor enter ::lyntest::asked
        set rc [catch {
            foreach dsn {"" sqlite::memory:} {
                _live_start $dsn
                ::lyn::live::publish news
                foreach {page numbers} {direct 1 passed 1 deep 1 two 2 plain 0} {
                    set ::lyntest::times 0
                    set body [dict get [::lyn::testing::get $t /$page] body]
                    assert_eq $::lyntest::times [expr {$numbers > 0}] "$page: one number for all of them, and none is looked up for a page without live values"
                    set from [regexp -all -inline {(?:"cursor":)([0-9]+)} $body]
                    assert_eq [llength $from] [expr {2 * $numbers}] "$page: $body"
                    foreach {- since} $from { assert_eq [_live_after $since] [list $::lyntest::published {{news said {}}}] "$page, '$dsn'" }
                }
                # A component that Tcl code draws doesn't say that it is live
                ::lyn::component::register Hand {isInteractive 1 minifiedJs {} renderer {apply {{props ctx} {
                    ::lyntest::meanwhile
                    ::lyn::component::ctx_live $ctx news news [::lyn::json::jint 1] news_of
                    return <p>1</p>
                }}}}
                ::lyn::component::begin_request
                assert_true {[regexp {"cursor":([0-9]+)} [::lyn::component::render_component Hand] -> since]}
                assert_eq [_live_after $since] [list $::lyntest::published {{news said {}}}] "of Tcl code, '$dsn'"
                ::lyn::component::unregister Hand
            }
            # Nobody can read the events: pages with live values are shown all the same, go on from 0, and the log says it once for each
            ::lyn::db::execute {DROP TABLE _lyn_live_events}
            ::lyn::db::execute {CREATE TABLE _lyn_live_events (x)}
            proc ::lyntest::meanwhile {} {}
            foreach {uri numbers looked} {/plain 0 0 /perhaps 0 1 /perhaps?show=true 1 1 /direct 1 1 /two 2 1} {
                set ::lyntest::said [list]
                proc ::lyn::app::puts {to text} { lappend ::lyntest::said [lindex [split $text \n] 0] }
                set res [::lyn::testing::get $t $uri]
                rename ::lyn::app::puts ""
                assert_eq [list [dict get $res status] [lsort -unique [regexp -all -inline {"cursor":[0-9]+} [dict get $res body]]]] [list 200 [expr {$numbers ? {{"cursor":0}} : {}}]] $uri
                assert_eq [llength $::lyntest::said] $looked "$uri: $::lyntest::said"
                if {$looked} { assert_contains $::lyntest::said "500 LIVE events: no such column: id" }
            }
        } err opts]
        set ::lyn::app::log_errors 1
        trace remove execution ::lyn::live::current_cursor enter ::lyntest::asked
        rename ::lyntest::meanwhile ""
        rename ::lyntest::asked ""
        _live_start
        file delete -force $dir
        if {$rc} { return -options $opts $err }
    }

    # The names of the events that a page hears of next, when it saw the one with the number in this variable
    proc _live_names {seenVar} {
        upvar 1 $seenVar seen
        lassign [_live_after $seen] seen events
        set names [list]
        foreach e $events { lappend names [lindex $e 1] }
        return $names
    }

    test_case "Live: an event goes with the transaction that it is published in, whichever database that is of" {
        clean_slate
        set dir [make_temp_dir live]
        # The events are in the default database, or in memory when the app has only the other one
        foreach dsn [list sqlite:$dir/a.sqlite ""] {
            _live_start $dsn
            ::lyn::db::connect sqlite:$dir/shop.sqlite shop
            ::lyn::db::execute {CREATE TABLE IF NOT EXISTS t (n)} {} shop
            if {$dsn ne ""} { ::lyn::db::execute {CREATE TABLE t (n)} }
            set seen [::lyn::live::publish news start]
            # Another database: not before a page can read the change, and not at all when it is undone
            assert_eq [::lyn::db::transaction { ::lyn::db::execute {INSERT INTO t VALUES (1)} {} shop; ::lyn::live::publish news paid; _live_names seen } shop] {} "too early"
            assert_eq [_live_names seen] paid
            catch {::lyn::db::transaction { ::lyn::live::publish news undone; error no } shop}
            ::lyn::db::transaction {
                ::lyn::live::publish news outer
                catch {::lyn::db::transaction { ::lyn::live::publish news undone; error no } shop}
                ::lyn::db::transaction { ::lyn::live::publish news inner } shop
            } shop
            assert_eq [_live_names seen] {outer inner}
            # One that a statement began: the event isn't lost
            ::lyn::db::execute BEGIN {} shop
            ::lyn::live::publish news statement
            ::lyn::db::execute COMMIT {} shop
            assert_eq [_live_names seen] statement
            # What a job says of itself is written in the default database, so it waits for no other
            if {$dsn ne ""} {
                set id [::lyn::queue::dispatch nothing]
                ::lyn::live::channel "job:{id}" {apply {{user params} { return 1 }}}
                catch {::lyn::db::transaction { ::lyn::queue::update_progress $id running 5 half; error no } shop}
                assert_eq [lindex [_live_after $seen job:$id] 1] [list [list job:$id progress [list jobId $id status running progress 5 message half]]]
                _live_names seen
            }
        }
        # The database of the events itself: they are written, or undone, with the rest
        _live_start sqlite:$dir/a.sqlite
        ::lyn::db::connect sqlite:$dir/shop.sqlite shop
        set seen [::lyn::live::publish news start]
        catch {::lyn::db::transaction { ::lyn::live::publish news undone; error no }}
        assert_true {[::lyn::db::transaction { ::lyn::live::publish news both }] > $seen} "at once, in the same transaction"
        ::lyn::db::transaction { catch {::lyn::db::transaction { ::lyn::live::publish news undone; error no }} }
        assert_eq [_live_names seen] both
        # The innermost of two counts
        catch {::lyn::db::transaction { ::lyn::db::transaction { ::lyn::live::publish news mine }; error no } shop}
        ::lyn::db::transaction { ::lyn::db::transaction { ::lyn::live::publish news theirs } shop }
        ::lyn::db::transaction { catch {::lyn::db::transaction { ::lyn::db::transaction { ::lyn::live::publish news deep }; ::lyn::live::publish news dropped; error no } shop} }
        assert_eq [_live_names seen] {mine theirs deep}
        # The first event of all, in a transaction that a statement began
        ::lyn::db::execute {DROP TABLE _lyn_live_events}
        after 20
        ::lyn::db::execute BEGIN
        ::lyn::live::publish news first
        ::lyn::db::execute COMMIT
        assert_eq [lindex [_live_names seen] end] first
        ::lyn::db::execute BEGIN
        assert_eq [_live_names seen] {} "a page's question, with a transaction open"
        ::lyn::db::execute ROLLBACK
        _live_start
    }

    test_case "Live: a page's question reads the table at one moment, though another process takes old events away" {
        clean_slate
        set dir [make_temp_dir live]
        _live_start sqlite:$dir/a.sqlite
        set seen [::lyn::live::publish news a]
        ::lyn::live::publish news b
        set last [::lyn::live::publish other c]
        sqlite3 ::_live_writer $dir/a.sqlite
        ::lyn::db::set_query_listener {apply {{q} { if {[string match {*AS gone*} [dict get $q sql]]} { ::_live_writer eval {DELETE FROM _lyn_live_events} } }}}
        set got [_live_after $seen news,other]
        ::lyn::db::set_query_listener ""
        assert_eq [::lyn::db::query {SELECT COUNT(*) AS n FROM _lyn_live_events}] {{n 0}} "they went away in between"
        assert_eq $got [list $last {{news b {}} {other c {}}}]
        ::_live_writer close
        _live_start
    }

    test_case "Upgrade: a database of 0.2.3 with roles, a group, jobs, a failed job and live events in it goes on working" {
        clean_slate
        ::lyn::db::reset
        ::lyn::db::connect sqlite::memory:
        # What 0.2.3 made and wrote
        ::lyn::db::execute_text {
            CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT, email TEXT, role TEXT);
            INSERT INTO users VALUES (2, 'Bo', 'bo@x.io', 'user'), (3, 'Cy', 'cy@x.io', 'user');
            CREATE TABLE _lyn_roles (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, slug TEXT NOT NULL UNIQUE, description TEXT NOT NULL DEFAULT '', is_system INTEGER NOT NULL DEFAULT 0, created_at INTEGER NOT NULL);
            INSERT INTO _lyn_roles VALUES (1, 'Cards', 'cards', '', 0, 1766500000);
            CREATE TABLE _lyn_role_permissions (role_id INTEGER NOT NULL, permission_key TEXT NOT NULL, PRIMARY KEY (role_id, permission_key));
            INSERT INTO _lyn_role_permissions VALUES (1, 'cards.view');
            CREATE TABLE _lyn_user_groups (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, slug TEXT NOT NULL UNIQUE, description TEXT NOT NULL DEFAULT '', created_at INTEGER NOT NULL);
            INSERT INTO _lyn_user_groups VALUES (1, 'Crew', 'crew', '', 1766500000);
            CREATE TABLE _lyn_group_roles (group_id INTEGER NOT NULL, role_id INTEGER NOT NULL, PRIMARY KEY (group_id, role_id));
            INSERT INTO _lyn_group_roles VALUES (1, 1);
            CREATE TABLE _lyn_group_members (group_id INTEGER NOT NULL, user_id TEXT NOT NULL, PRIMARY KEY (group_id, user_id));
            INSERT INTO _lyn_group_members VALUES (1, '3');
            CREATE TABLE _lyn_user_roles (user_id TEXT NOT NULL, role_id INTEGER NOT NULL, PRIMARY KEY (user_id, role_id));
            INSERT INTO _lyn_user_roles VALUES ('2', 1);
            CREATE TABLE _lyn_custom_permissions (key TEXT PRIMARY KEY, label TEXT NOT NULL DEFAULT '', category TEXT NOT NULL DEFAULT 'Custom', description TEXT NOT NULL DEFAULT '');
            CREATE TABLE _lyn_jobs (id INTEGER PRIMARY KEY AUTOINCREMENT, queue TEXT NOT NULL DEFAULT 'default', name TEXT NOT NULL, payload TEXT NOT NULL, attempts INTEGER NOT NULL DEFAULT 0, max_attempts INTEGER NOT NULL DEFAULT 3, priority INTEGER NOT NULL DEFAULT 0, available_at INTEGER NOT NULL, reserved_at INTEGER NULL, reserved_by TEXT NULL, unique_key TEXT NULL, last_error TEXT NULL, created_at INTEGER NOT NULL, owner TEXT NULL);
            INSERT INTO _lyn_jobs (id, name, payload, available_at, created_at) VALUES (2, 'greet', '{"word":"two"}', 1766500000, 1766500000);
            CREATE TABLE _lyn_job_unique_keys (id INTEGER PRIMARY KEY AUTOINCREMENT, queue TEXT NOT NULL, unique_key TEXT NOT NULL, job_id INTEGER NOT NULL, created_at INTEGER NOT NULL, UNIQUE(queue, unique_key));
            CREATE TABLE _lyn_failed_jobs (id INTEGER PRIMARY KEY AUTOINCREMENT, queue TEXT NOT NULL, name TEXT NOT NULL, payload TEXT NOT NULL, attempts INTEGER NOT NULL, error_message TEXT NOT NULL, failed_at INTEGER NOT NULL);
            INSERT INTO _lyn_failed_jobs VALUES (1, 'default', 'greet', '{"word":"one"}', 1, 'no paper', 1766500000);
            CREATE TABLE _lyn_job_progress (id INTEGER PRIMARY KEY AUTOINCREMENT, job_id INTEGER NOT NULL UNIQUE, queue TEXT NOT NULL, name TEXT NOT NULL, status TEXT NOT NULL, progress INTEGER NOT NULL DEFAULT 0, message TEXT NULL, result TEXT NULL, error TEXT NULL, updated_at INTEGER NOT NULL, expires_at INTEGER NOT NULL, owner TEXT NULL);
            INSERT INTO _lyn_job_progress (job_id, queue, name, status, updated_at, expires_at) VALUES (2, 'default', 'greet', 'pending', 1766500000, 1766600000);
            CREATE TABLE _lyn_live_events (id INTEGER PRIMARY KEY AUTOINCREMENT, channel TEXT NOT NULL, event TEXT NOT NULL, payload TEXT NOT NULL, created_at INTEGER NOT NULL);
            INSERT INTO _lyn_live_events (channel, event, payload, created_at) VALUES ('news', 'change', '1', strftime('%s', 'now')), ('news', 'change', '2', strftime('%s', 'now'));
        }
        foreach {id name} {2 Bo 3 Cy} { assert_eq [::lyn::permissions::effective_permissions [dict create id $id name $name role user]] cards.view $name }
        assert_eq [dict get [::lyn::permissions::create_role More more "" {a.b}] id] 2
        assert_eq [dict get [lindex [::lyn::queue::failed] 0] error_message] "no paper"
        set ::_done [list]
        ::lyn::queue::register greet {apply {{payload job} { lappend ::_done [dict get $payload word] }}}
        assert_eq [::lyn::queue::work] 1
        assert_eq [::lyn::queue::retry_failed] 1
        ::lyn::queue::work
        assert_eq $::_done {two one}
        ::lyn::queue::register greet {apply {{payload job} { error "no ink" }}}
        ::lyn::queue::dispatch greet
        ::lyn::queue::work
        assert_eq [dict get [lindex [::lyn::queue::failed] 0] exception_class] error
        # A page that was open meanwhile has seen event 1
        foreach name {news} { ::lyn::live::channel $name {apply {{user params} { return 1 }}} }
        ::lyn::live::publish news change 3
        assert_eq [lindex [_live_after 1] 1] {{news change 2} {news change 3}}
        ::lyn::live::reset
        ::lyn::db::reset
        unset ::_done
    }

    test_case "Auth: an option that doesn't exist is an error" {
        assert_throws { ::lyn::auth::configure -passwordColum secret } "Unknown auth option '-passwordColum'"
    }
}
