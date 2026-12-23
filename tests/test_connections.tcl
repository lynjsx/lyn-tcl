# tests/test_connections.tcl — Studio and the Admin Console over several database connections, and while the database can't be read:
# what they answer, that nobody is let in meanwhile, and that they work again without a restart.

source [file join $_tests_dir contract.tcl]

namespace eval ::lyntest {
    # Everything in a database, as text: to compare what was there before with what is there after
    proc _all_of {conn} {
        set out [list]
        foreach r [::lyn::db::query {SELECT name, sql FROM sqlite_master WHERE name NOT LIKE 'sqlite%' ORDER BY name} {} $conn] {
            lappend out $r
            if {[string match "CREATE TABLE*" [dict get $r sql]]} { lappend out [::lyn::db::query "SELECT * FROM [::lyn::db::quote_any [dict get $r name]]" {} $conn] }
        }
        return $out
    }

    proc _note_query {q} { variable noted; lappend noted [dict get $q sql] }

    variable odd_name "reports & \"co\" 'x'; --"

    test_case "Connections: each action works on the one it names, and never touches another" {
        variable odd_name
        lassign [_studio_app] app t dir
        foreach {name file} [list $odd_name reports ::x: colons] { ::lyn::db::connect sqlite:$dir/$file.sqlite $name }
        ::lyn::db::execute {CREATE TABLE users (id INTEGER PRIMARY KEY, place TEXT, secret TEXT)} {} $odd_name
        ::lyn::db::execute {INSERT INTO users (place, secret) VALUES ('Oslo', 'S3cr/et@1')} {} $odd_name
        assert_eq [_studio $t db/connections] [dict create default default connections [list {name default driver sqlite} [dict create name $odd_name driver sqlite] {name ::x: driver sqlite}]]
        set at connection=[::lyn::html::url_encode $odd_name]
        set before [_all_of default]
        set reports [_all_of $odd_name]

        # Its rows and not the default's, and no table of it is counted
        set sent [list]
        ::lyn::db::set_query_listener ::lyntest::_note_query
        variable noted [list]
        set table [lindex [dict get [_studio $t db/tables?$at] tables] 0]
        assert_eq "[dict get $table name] [dict get $table rows] [llength [dict get $table columns]]" "users  3"
        assert_eq [lsearch -inline -glob $noted *COUNT*] ""
        ::lyn::db::set_query_listener ""
        assert_eq [dict get [lindex [dict get [_studio $t db/tables] tables] end] rows] 2 "those of the default one are"
        assert_eq [dict get [lindex [dict get [_studio $t db/rows?table=users&$at] items] 0] place] Oslo
        assert_eq [dict get [lindex [dict get [_studio $t db/rows?table=users&$at] items] 0] secret] $::lyn::redact::mask
        assert_eq [dict get [lindex [dict get [_studio $t db/rows?table=users&connection=] items] 0] name] Ann "an empty name is the default one"
        assert_eq [dict get [_studio $t db/query [_json_body sql [_js "SELECT place FROM users"] connection [_js $odd_name]]] rows] {{place Oslo}}
        assert_contains [_studio_no $t 403 db/query [_json_body sql [_js "DELETE FROM users"] connection [_js $odd_name]]] "Not run"
        foreach m [dict get [_studio $t migrations?$at] migrations] { assert_eq [dict get $m status] pending }
        assert_eq [_all_of default] $before
        assert_eq [_all_of $odd_name] $reports "looking changed nothing"

        # Migrations there and back
        ::lyn::db::execute {DROP TABLE users} {} $odd_name
        assert_eq [dict get [_studio $t migrations/run [_json_body connection [_js $odd_name]]] applied] {001_users.sql 002_notes.sql}
        assert_eq [dict get [lindex [dict get [_studio $t db/rows?table=users&$at] items] 0] name] Ann
        assert_eq [_all_of default] $before "nor its journal"
        assert_eq [dict get [_studio $t migrations/rollback [_json_body connection [_js $odd_name]]] rolledBack] {002_notes.sql 001_users.sql}
        assert_eq [_all_of default] $before
        assert_true {"users" ni [::lyn::db::tables $odd_name]}
        assert_eq [dict get [_studio $t migrations/run {{"connection":null}}] applied] "" "null is the default one, where they ran"
        assert_eq [dict get [_studio $t db/query [_json_body sql [_js "CREATE TABLE extra (a)"] allowWrite [::lyn::json::jbool 1] connection [_js ::x:]]] type] statement
        assert_eq "[::lyn::db::tables ::x:] [_all_of default]" "extra $before"

        # Names that are options, or elements of an array, to Tcl, and two that are one name for a command
        set names [list -create "a(b)" "\$x \[exit\]" a::b a:::b]
        foreach name $names {
            ::lyn::db::connect sqlite::memory: $name
            ::lyn::db::execute {CREATE TABLE mine (name TEXT)} {} $name
            ::lyn::db::execute {INSERT INTO mine VALUES (?)} [list $name] $name
        }
        foreach name $names {
            assert_eq [dict get [lindex [dict get [_studio $t db/rows?table=mine&connection=[::lyn::html::url_encode $name]] items] 0] name] $name
            assert_eq [dict get [_studio $t db/query [_json_body sql [_js "SELECT name FROM mine"] connection [_js $name]]] rows] [list [list name $name]]
        }

        # A migration that makes the queue's table, on one connection after the other
        put_file $dir database/migrations/003_jobs.sql "-- UP\nCREATE TABLE IF NOT EXISTS jobs_log (id INTEGER PRIMARY KEY);\nINSERT INTO jobs_log DEFAULT VALUES;\n-- DOWN\nDROP TABLE jobs_log;\n"
        foreach conn [list $odd_name default] {
            _studio $t migrations/run [_json_body connection [_js $conn]]
            assert_eq [::lyn::db::query {SELECT id FROM jobs_log} {} $conn] {{id 1}} $conn
        }
        # One that fails: those before it stay
        put_file $dir database/migrations/004_one.sql "-- UP\nCREATE TABLE one (a);\n"
        put_file $dir database/migrations/005_wrong.sql "-- UP\nCREATE TABLE two (a);\nCREATE TABLES three (a);\n"
        assert_contains [_studio_no $t 500 migrations/run "{}"] "Migration 005_wrong.sql failed: near \"TABLES\": syntax error"
        assert_true {"one" in [::lyn::db::tables] && "two" ni [::lyn::db::tables]}
        assert_eq [dict get [lindex [dict get [_studio $t migrations] migrations] end] status] pending
        assert_eq [dict get [lindex [dict get [_studio $t migrations] migrations] end-1] status] ran
        put_file $dir database/migrations/005_wrong.sql "-- UP\nCREATE TABLE two (a);\n-- DOWN\nDROP TABLE two;\nDROP TABLE three;\n"
        assert_eq [dict get [_studio $t migrations/run "{}"] applied] 005_wrong.sql
        assert_contains [_studio_no $t 500 migrations/rollback "{}"] "Rolling 005_wrong.sql back failed: no such table: three"
        assert_true {"two" in [::lyn::db::tables]} "it is there as before"
        assert_eq [dict get [lindex [dict get [_studio $t migrations] migrations] end] status] ran

        # Names that aren't there and other types, on all six
        foreach wrong [list nobody "$odd_name " Default "a\u0000b" "\u65e5"] {
            set name [::lyn::html::url_encode $wrong]
            foreach action [list db/tables?connection=$name db/rows?table=users&connection=$name migrations?connection=$name] { assert_contains [_studio_no $t 404 $action] "No connection is called" }
            foreach action {db/query migrations/run migrations/rollback} { assert_contains [_studio_no $t 404 $action [_json_body sql [_js "SELECT 1"] connection [_js $wrong]]] "No connection is called" }
        }
        foreach wrong {7 true {["default"]} {{"name":"default"}}} {
            foreach action {db/query migrations/run migrations/rollback} { _studio_no $t 422 $action "{\"sql\":\"SELECT 1\",\"connection\":$wrong}" }
        }
        _studio_end $dir
    }

    test_case "Connections: none, and only others than the default one" {
        lassign [_studio_app] app t dir
        ::lyn::db::reset
        assert_eq [_studio $t db/connections] {default {} connections {}}
        ::lyn::db::connect sqlite:$dir/other.sqlite other
        assert_eq [_studio $t db/connections] {default {} connections {{name other driver sqlite}}}
        assert_eq "[dict get [_studio $t db/tables] connected] [dict get [_studio $t db/tables?connection=other] connected]" "0 1"
        # Without a database that is said first, whatever else is missing
        foreach {action body} {db/query {{}} queue/work {{"maxJobs":"x"}} queue/retry {{}} queue/forget {{}} migrations/run {{}} migrations/rollback {{}} db/rows ""} { assert_eq [_studio_no $t 400 $action $body] "Database is not connected" $action }
        # The default one comes first, whenever it was made
        ::lyn::db::connect sqlite::memory:
        assert_eq [_studio $t db/connections] {default default connections {{name default driver sqlite} {name other driver sqlite}}}
        _studio_end $dir
    }

    # ------------------------------------------------------------------ a database that can't be read

    test_case "The database can't be read: what Studio says of it, that nothing is made, and that it works again by itself" {
        lassign [_studio_app] app t dir
        ::lyn::queue::dispatch welcome {}
        set file [::lyn::db::_native_path $dir/database/app.sqlite]
        ::lyn::db::query {PRAGMA wal_checkpoint(TRUNCATE)}
        ::lyn::db::reset
        file rename $dir/database/app.sqlite $dir/database/good
        foreach f [glob -nocomplain $dir/database/app.sqlite-*] { file delete $f }
        put_file $dir database/app.sqlite [string repeat "this is no database\n" 200]
        set junk [get_file $dir/database/app.sqlite]
        ::lyn::db::connect sqlite:$dir/database/app.sqlite
        set o [_studio $t overview]
        assert_eq "[dict get $o dbConnected] [dict get $o dbDriver] [dict get $o tablesCount]" "0 sqlite 0"
        foreach {action body} {
            db/tables "" db/rows?table=users "" db/query {{"sql":"SELECT 1"}} migrations "" migrations/run {{}} migrations/rollback {{}} queue "" queue/work {{}} queue/retry {{"all":true}} queue/forget {{"id":1}} live "" live/send {{"channel":"a"}}
            impersonation ""
        } { assert_contains [_studio_no $t 500 $action $body] "not a database" $action }
        foreach action {routes graph services middlewares cache profiler ui/catalog diagnostics schedules mail db/connections} { _studio $t $action }
        assert_eq [get_file $dir/database/app.sqlite] $junk "the file is as it was"
        # Somebody puts it right
        file rename -force $dir/database/good $dir/database/app.sqlite
        set o [_studio $t overview]
        assert_eq "[dict get $o dbConnected] [dict get $o dbDriver]" "1 sqlite"
        assert_eq [dict get [_studio $t db/rows?table=users] total] 2
        assert_eq [dict get [_studio $t queue] stats pending] 1
        _studio_end $dir
    }

    test_case "The database can't be read: nobody comes into the Admin Console, and who was in is asked to wait" {
        lassign [_studio_app {ui/pages/me.lynt {
namespace eval app::pages {
    proc Me {} {
        set who nobody
        if {[::lyn::auth::check]} { set who [dict get [::lyn::auth::user] name] }
        return (<b>{$who}</b>)
    }
}
}}] app t dir
        set headers {X-Lyn-Admin 1 Sec-Fetch-Site same-origin Origin http://127.0.0.1:8080 Content-Type application/json}
        ::lyn::testing::request $t POST /_lyn/admin/api/dev-login $headers {{"id":"1"}}
        assert_eq [dict get [::lyn::testing::request $t GET /_lyn/admin/api/schema $headers] status] 200
        assert_contains [body_text [::lyn::testing::get $t /me]] <b>Ann</b> "on the app's pages too"
        ::lyn::db::query {PRAGMA wal_checkpoint(TRUNCATE)}
        ::lyn::db::reset
        file rename $dir/database/app.sqlite $dir/database/good
        foreach f [glob -nocomplain $dir/database/app.sqlite-*] { file delete $f }
        put_file $dir database/app.sqlite [string repeat "this is no database\n" 200]
        ::lyn::db::connect sqlite:$dir/database/app.sqlite
        foreach who [list $t [::lyn::testing::tester_new $app]] {
            foreach {method action body} {GET schema "" GET docs "" GET rbac "" GET rbac/inspect?userId=1 "" POST rbac/roles {{"name":"Boss","permissions":["*"]}} POST rbac/groups {{"name":"G"}} POST rbac/permissions {{"key":"a.b"}}
                POST invoke {{"id":"admin_rpc:x"}} POST dev-login {{"id":"1"}} POST login {{"email":"ann@x.io","password":"x"}}} {
                set res [::lyn::testing::request $who $method /_lyn/admin/api/$action $headers $body]
                assert_eq [dict get $res status] 500 $action
                assert_eq [lsort [dict keys [::lyn::json::unwrap [typed_body $res]]]] {error ok} $action
            }
            foreach page {/_lyn/admin /_lyn/admin/login} {
                set res [::lyn::testing::request $who GET $page {}]
                assert_true {[dict get $res status] == 500 || [string match *<html* [dict get $res body]]} $page
                assert_not_contains [body_text $res] "ann@x.io" $page
            }
        }
        assert_contains [body_text [::lyn::testing::get $t /me]] <b>nobody</b> "nor on the app's pages: whether the account is still there can't be said"
        file rename -force $dir/database/good $dir/database/app.sqlite
        assert_eq [dict get [::lyn::testing::request $t GET /_lyn/admin/api/schema $headers] status] 200 "still signed in"
        assert_contains [body_text [::lyn::testing::get $t /me]] <b>Ann</b>
        _studio_end $dir
    }

    proc _down {payload job} { error "redis://app:S3cr/et@1@cache:6379 is down for [dict get $payload password]" }

    test_case "Errors of statements: 500 with the driver's words, and a list that can be shown is" {
        lassign [_studio_app] app t dir
        ::lyn::db::execute {CREATE VIEW gone AS SELECT * FROM notes}
        ::lyn::db::execute {DROP TABLE notes}
        assert_contains [_studio_no $t 500 db/query {{"sql":"SELECT * FROM gone"}}] "notes"
        _studio_no $t 404 db/rows?table=nowhere
        assert_contains [_studio_no $t 500 db/query {{"sql":"SELECT FROM"}}] "syntax error"
        assert_contains [_studio_no $t 500 db/query [_json_body sql [_js "SELECT * FROM \"redis://app:S3cr/et@1@cache\""]]] "redis://$::lyn::mask::text@cache"
        # What a job said, and an address that a worker was given
        ::lyn::queue::register down ::lyntest::_down
        ::lyn::queue::dispatch down [dict create password hunter2-x to a@x.io]
        ::lyn::queue::work
        # (this one waits for its second try)
        ::lyn::queue::update_progress [::lyn::queue::dispatch later {}] running 10 "asks redis://app:S3cr/et@1@cache"
        ::lyn::db::execute {UPDATE _lyn_jobs SET last_error = 'no redis://app:S3cr/et@1@cache'}
        set q [_studio $t queue]
        foreach secret {S3cr hunter2-x} { assert_not_contains $q $secret }
        assert_contains [dict get [lindex [dict get $q failed] 0] error_message] "cache:6379"
        assert_eq [dict get [lindex [dict get $q jobs] 0] lastError] "no redis://$::lyn::mask::text@cache"
        assert_eq [dict get [lindex [dict get $q progress] 0] message] "asks redis://$::lyn::mask::text@cache"
        _studio_end $dir
    }

    test_case "A cache in Redis that is down: its address is shown without the password, and nothing else fails" {
        lassign [_studio_app] app t dir
        assert_throws { ::lyn::cache::use_redis 127.0.0.1 1 {password S3cr/et@1} } "Can't reach Redis"
        # (as after a start with a server that is gone now)
        dict set ::lyn::cache::redis host "app:S3cr/et@1@127.0.0.1"
        set c [_studio $t cache]
        assert_eq "[dict get $c store] [dict get $c entries]" "redis "
        assert_true {[dict get $c error] ne ""}
        assert_not_contains [dict get $c error] S3cr
        foreach {action body} {cache/forget {{"key":"a"}} cache/flush {{}}} { assert_not_contains [_studio_no $t 500 $action $body] S3cr }
        _studio $t overview
        ::lyn::cache::reset
        _studio_end $dir
    }
}
