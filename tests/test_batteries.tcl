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
        set old [::lyn::live::publish other]
        ::lyn::db::execute {UPDATE _lyn_live_events SET created_at = created_at - 90000}
        # Every 200th number looks for them
        for {set i 1} {$i <= 200} {incr i} { ::lyn::live::publish news }
        assert_eq [lindex [::lyn::db::query {SELECT MIN(id) AS a, COUNT(*) AS n FROM _lyn_live_events}] 0] [list a [expr {$old + 1}] n 200]
        # A page that saw them all misses nothing; one that slept hears once that its channels changed
        assert_eq [_live_after $old other] [list [expr {$old + 200}] {}]
        assert_eq [_live_after $asleep other] [list [expr {$old + 200}] {{other change {}}}]
        assert_eq [_live_after [expr {$old + 200}] other] [list [expr {$old + 200}] {}]
        assert_eq [lindex [_live_after 0 other] 1] {} "one that asks for the first time"
        _live_start
    }

    test_case "Live: numbers never start over, so a page that was open before a restart hears of what comes next" {
        clean_slate
        set dir [make_temp_dir live]
        # Without a database; with one whose old events are gone; with one in memory; with a file that is replaced
        foreach {dsn before} [list "" {} sqlite:$dir/a.sqlite {::lyn::db::execute {DELETE FROM _lyn_live_events}} sqlite::memory: {} sqlite:$dir/b.sqlite {}] {
            _live_start $dsn
            for {set i 0} {$i < 5} {incr i} { ::lyn::live::publish news }
            set old [::lyn::live::current_cursor]
            assert_eq [_live_after $old] [list $old {}] $dsn
            ::lyn::db::reset
            file delete $dir/b.sqlite
            after 20
            _live_start $dsn
            eval $before
            assert_true {[::lyn::live::publish news said [::lyn::json::jint 7]] > $old} $dsn
            lassign [_live_after $old] cursor events
            assert_eq [lindex $events end] {news said 7} "$dsn: it arrives"
            assert_true {$cursor > $old} "$dsn: and the page goes on from there"
            assert_eq [_live_after $cursor] [list $cursor {}] $dsn
        }
        # A table that an older version made goes on counting
        ::lyn::db::reset
        ::lyn::db::connect sqlite:$dir/c.sqlite
        ::lyn::db::execute {CREATE TABLE _lyn_live_events (id INTEGER PRIMARY KEY AUTOINCREMENT, channel TEXT NOT NULL, event TEXT NOT NULL, payload TEXT NOT NULL, created_at INTEGER NOT NULL)}
        ::lyn::db::execute {INSERT INTO _lyn_live_events (id, channel, event, payload, created_at) VALUES (40, 'news', 'change', '', ?)} [list [clock seconds]]
        assert_eq [::lyn::live::current_cursor] 40
        assert_eq [::lyn::live::publish news] 41
        # A page's question doesn't wait for a program that is writing
        sqlite3 ::_live_writer $dir/c.sqlite
        ::_live_writer eval {BEGIN IMMEDIATE; INSERT INTO _lyn_live_events (channel, event, payload, created_at) VALUES ('news', 'change', '', 1)}
        set t0 [clock milliseconds]
        assert_eq [_live_after 40] {41 {{news change {}}}}
        assert_eq [::lyn::live::current_cursor] 41
        assert_true {[clock milliseconds] - $t0 < 2000} "[expr {[clock milliseconds] - $t0}] ms"
        ::_live_writer eval ROLLBACK
        ::_live_writer close
        # Another process makes the table at the same moment as this one, and is first: one counter for both
        _live_start sqlite:$dir/d.sqlite
        ::lyn::db::query {SELECT 1}
        set ::_live_other [_live_process $dir "::lyn::db::connect sqlite:$dir/d.sqlite\nputs \[::lyn::live::publish news\]"]
        proc ::_live_first {args} {
            trace remove execution ::lyn::db::transaction enter ::_live_first
            set ::_live_number [eval $::_live_other]
        }
        trace add execution ::lyn::db::transaction enter ::_live_first
        after 20
        assert_eq [::lyn::live::publish news] [expr {$::_live_number + 1}]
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

    test_case "Auth: an option that doesn't exist is an error" {
        assert_throws { ::lyn::auth::configure -passwordColum secret } "Unknown auth option '-passwordColum'"
    }
}
