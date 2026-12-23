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

    test_case "A page that asks for no permission in the browser doesn't open the database to look for roles" {
        foreach {app t dir} [_studio_app {
            ui/pages/still.lynt "namespace eval pages {\n    proc Still {} {\n        return (<main>Still</main>)\n    }\n}\n"
            ui/pages/step.lynt "namespace eval pages {\n    proc Step {} {\n        set n \[state 0\]\n        return (<button onClick={() => \$n = step_add(\$n)}>{\$n}</button>)\n    }\n}\n"
            ui/pages/tools.lynt "namespace eval pages {\n    proc Tools {} {\n        set n \[state 0\]\n        return (<div><button onClick={() => \$n++}>{\$n}</button>{\$n > 0 ? <i permission=\"notes.edit\">Edit</i> : null}</div>)\n    }\n}\n"
            ui/api/step.lynt "namespace eval api {\n    # @Server\n    proc step_add {a:int} { return \[jint \[expr {\$a + 1}\]\] }\n    # @Route(\"GET\", \"/api/step\")\n    proc step_get {} { return \[obj ok \[jbool 1\]\] }\n}\n"
        }] {}
        set role [::lyn::permissions::create_role Editor "" "" notes.edit]
        ::lyn::permissions::assign_role_to_user 1 [dict get $role id]
        ::lyn::testing::acting_as $t [dict create id 1 name Ann]
        variable asked 0
        trace add execution ::lyn::db::_cmd enter {apply {args { incr ::lyntest::asked }}}
        set rc [catch {
            foreach {what script} {
                page {::lyn::testing::get $t /still} interactive {::lyn::testing::get $t /step} endpoint {::lyn::testing::get $t /api/step}
                function {::lyn::testing::rpc $t step_add [list [::lyn::json::parse 1]]}
            } {
                set asked 0
                set res [eval $script]
                assert_eq "[dict get $res status] $asked" "200 0" $what
                assert_not_contains [body_text $res] lyn-permissions $what
            }
            # The page whose browser code asks has the list
            set asked 0
            assert_contains [body_text [::lyn::testing::get $t /tools]] {name="lyn-permissions" content="[&quot;notes.edit&quot;]"}
            assert_true {$asked > 0}
        } why opts]
        trace remove execution ::lyn::db::_cmd enter {apply {args { incr ::lyntest::asked }}}
        _studio_end $dir
        if {$rc} { return -options $opts $why }
    }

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

    # A file in the place of the app's database that is none, and the good one back
    proc _damage {dir} {
        ::lyn::db::query {PRAGMA wal_checkpoint(TRUNCATE)}
        ::lyn::db::reset
        file rename $dir/database/app.sqlite $dir/database/good
        foreach f [glob -nocomplain $dir/database/app.sqlite-*] { file delete $f }
        put_file $dir database/app.sqlite [string repeat "this is no database\n" 200]
        ::lyn::db::connect sqlite:$dir/database/app.sqlite
    }
    proc _repair {dir} { file rename -force $dir/database/good $dir/database/app.sqlite }

    variable _console {X-Lyn-Admin 1 Sec-Fetch-Site same-origin Origin http://127.0.0.1:8080 Content-Type application/json}
    proc _admin {t method action {body ""}} { variable _console; return [::lyn::testing::request $t $method /_lyn/admin/api/$action $_console $body] }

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
        _admin $t POST dev-login {{"id":"1"}}
        assert_eq [dict get [_admin $t GET schema] status] 200
        assert_contains [body_text [::lyn::testing::get $t /me]] <b>Ann</b> "on the app's pages too"
        _damage $dir
        foreach who [list $t [::lyn::testing::tester_new $app]] {
            foreach {method action body} {GET schema "" GET docs "" GET rbac "" GET rbac/inspect?userId=1 "" POST rbac/roles {{"name":"Boss","permissions":["*"]}} POST rbac/groups {{"name":"G"}} POST rbac/permissions {{"key":"a.b"}}
                POST invoke {{"id":"admin_rpc:x"}} POST dev-login {{"id":"1"}} POST login {{"email":"ann@x.io","password":"x"}}} {
                set res [_admin $who $method $action $body]
                assert_eq [dict get $res status] 503 $action
                assert_eq [::lyn::json::unwrap [typed_body $res]] [list ok 0 error $::lyn::admin::no_accounts] $action
            }
            set res [::lyn::testing::request $who GET /_lyn/admin {}]
            assert_eq [dict get $res status] 403
            assert_contains [::lyn::http::get_header $res Content-Type] text/html
            assert_contains [body_text $res] "The database can&#39;t be reached"
            assert_not_contains [body_text $res] "not a database"
            foreach headers {{} {Host myapp.test}} {
                set res [::lyn::testing::request $who GET /_lyn/admin/login $headers]
                assert_not_contains [body_text $res] "ann@x.io"
                assert_not_contains [body_text $res] "not a database"
            }
        }
        assert_contains [body_text [::lyn::testing::get $t /me]] <b>nobody</b> "nor on the app's pages: whether the account is still there can't be said"
        _repair $dir
        assert_eq [dict get [_admin $t GET schema] status] 200 "still signed in"
        assert_contains [body_text [::lyn::testing::get $t /me]] <b>Ann</b>
        _studio_end $dir
    }

    proc _guard_yes {req} { return 1 }
    proc _guard_users {req} { return [expr {[llength [::lyn::db::query {SELECT id FROM users}]] > 0}] }
    proc _guard_broken {req} { error "no such thing" }
    proc _knows {name password req} { return [expr {$password eq "right" ? [list id 9 name $name email $name role admin] : ""}] }
    proc _resolver {} { return {id 1 name Ann role admin} }

    test_case "The database can't be read: who gets into the console without the accounts has it, with no roles, and no panel whose ability can't be looked up" {
        lassign [_studio_app {ui/api/panels.lynt {
namespace eval app::api {
    # @Admin(group: "Desk", type: "action")
    proc admin_open {} { return "opened" }
    # @Admin(group: "Desk", type: "action", ability: "desk.close")
    proc admin_close {} { return "closed" }
}
}}] app t dir
        ::lyn::permissions::create_role Desk desk "" {desk.close}
        set all [::lyn::json::unwrap [typed_body [_admin [lindex [list $t [::lyn::app::enable_admin $app {guard ::lyntest::_guard_yes}]] 0] GET schema]]]
        assert_true {[dict get $all rbacSummary roles] > 0 && [dict get $all rbacSummary permissions] > 0} "with the database there are some"
        ::lyn::app::enable_admin $app
        ::lyn::db::execute {ALTER TABLE users ADD COLUMN password TEXT}
        ::lyn::db::execute {UPDATE users SET password = ? WHERE id = 1} [list [::lyn::auth::hash pin-4711]]
        assert_eq [dict get [_admin $t POST login {{"email":"ann@x.io","password":"pin-4711"}}] status] 200
        _damage $dir
        # Who had signed in and comes in by a guard now: whether the ability is still theirs can't be said
        ::lyn::app::enable_admin $app {guard ::lyntest::_guard_yes}
        set res [_admin $t GET schema]
        assert_eq [dict get $res status] 200
        assert_contains [body_text $res] admin_rpc:admin_open
        assert_not_contains [body_text $res] admin_rpc:admin_close
        foreach {how closes} {{guard ::lyntest::_guard_yes} 0 {requireLogin 0} 1 {authenticate ::lyntest::_knows} 0 password 1} {
            if {$how eq "password"} { ::lyn::env::set_var LYN_ADMIN_PASSWORD "a long password"; set how {} }
            ::lyn::app::enable_admin $app $how
            set who [::lyn::testing::tester_new $app]
            if {$how eq "" || [dict exists $how authenticate]} {
                assert_eq [dict get [_admin $who GET schema] status] 401 $how
                assert_eq [dict get [_admin $who POST login {{"email":"admin","password":"wrong"}}] status] 401 $how
                assert_eq [dict get [_admin $who POST login "{\"email\":\"admin\",\"password\":\"[expr {$how eq "" ? "a long password" : "right"}]\"}"] status] 200 $how
            }
            assert_eq [dict get [::lyn::testing::request $who GET /_lyn/admin {}] status] 200 $how
            set res [_admin $who GET schema]
            assert_eq [dict get $res status] 200 $how
            set schema [::lyn::json::unwrap [typed_body $res]]
            assert_eq [dict get $schema rbacSummary] {permissions 0 roles 0 groups 0} $how
            set ids [list]
            foreach it [dict get $schema items] { lappend ids [dict get $it id] }
            assert_eq [list [expr {"admin_rpc:admin_open" in $ids}] [expr {"admin_rpc:admin_close" in $ids}]] [list 1 $closes] $how
            assert_eq [dict get [_admin $who POST invoke {{"id":"admin_rpc:admin_open"}}] status] 200 $how
            assert_eq [dict get [_admin $who POST invoke {{"id":"admin_rpc:admin_close"}}] status] [expr {$closes ? 200 : 403}] $how
            set res [_admin $who POST rbac/roles {{"name":"Boss","permissions":["*"]}}]
            assert_true {[dict get $res status] in {403 503}} "$how: never kept in memory only"
            assert_not_contains [body_text $res] "not a database"
        }
        ::lyn::env::unset_var LYN_ADMIN_PASSWORD
        # An app that always asks for a sign-in: no form for a password that nothing can check
        ::lyn::app::enable_admin $app {requireLogin 1}
        set who [::lyn::testing::tester_new $app]
        assert_eq "[dict get [::lyn::testing::request $who GET /_lyn/admin {}] status] [dict get [_admin $who GET schema] status]" "403 503"
        # A guard that asks the database, one that is broken, and an ability of somebody whom the app itself knows
        ::lyn::auth::configure -sessionUserResolver ::lyntest::_resolver
        foreach {how api page reason} {
            {guard ::lyntest::_guard_users} 503 403 "The database can"
            {guard ::lyntest::_guard_broken} 403 403 "own rule for who may use this console ended with an error"
            {ability desk.close} 503 403 "The database can"
        } {
            ::lyn::app::enable_admin $app $how
            foreach {res status} [list [_admin $t GET schema] $api [::lyn::testing::request $t GET /_lyn/admin {}] $page] {
                assert_eq [dict get $res status] $status $how
                assert_contains [body_text $res] $reason $how
                foreach word {"not a database" "no such thing"} { assert_not_contains [body_text $res] $word $how }
            }
        }
        ::lyn::auth::configure -sessionUserResolver ""
        _repair $dir
        _studio_end $dir
    }

    test_case "The database can't be read: only a file that isn't there yet is an app without accounts" {
        clean_slate
        ::lyn::db::reset
        set dir [make_project {ui/pages/index.lynt "proc Home {} { return (<p>x</p>) }" database/a.txt x}]
        exec ln -s nowhere/app.sqlite $dir/database/link.sqlite
        file mkdir $dir/shut
        file attributes $dir/shut -permissions 0000
        foreach {path open} {database/new.sqlite 1 later/new.sqlite 1 database/a.txt/app.sqlite 0 database/link.sqlite 0 shut/app.sqlite 0} {
            # (root looks into every folder)
            if {$path eq "shut/app.sqlite" && $::tcl_platform(user) eq "root"} { continue }
            put_file $dir lyn.json "{\"database\": \"$path\"}"
            ::lyn::db::reset
            set app [::lyn::app::new [dict create project [::lyn::project::new $dir]]]
            ::lyn::db::connect_later sqlite:$dir/$path
            ::lyn::app::enable_admin $app
            set res [_admin [::lyn::testing::tester_new $app] GET schema]
            assert_eq [dict get $res status] [expr {$open ? 200 : 503}] $path
            assert_eq [file exists $dir/$path] 0 "$path: asking makes no file"
        }
        file attributes $dir/shut -permissions 0700
        ::lyn::db::reset
        file delete -force $dir
        clean_slate
    }

    test_case "The database can't be read: pages that need none are served without permissions, and the log says so once a minute" {
        lassign [_studio_app {ui/pages/desk.lynt {
namespace eval app::pages {
    proc Desk {} { return (<main><p>open</p><i permission="desk.close">close</i></main>) }
}
}}] app t dir
        ::lyn::permissions::create_role Desk desk "" {desk.close}
        ::lyn::auth::configure -sessionUserResolver {apply {{} { return {id 1 name Ann role desk} }}}
        assert_contains [body_text [::lyn::testing::get $t /desk]] close</i>
        _damage $dir
        set errors $dir/errors.txt
        set script "source [list [::lyn::root_dir]/lib/lyn/lyn.tcl]
            cd [list $dir]
            set app \[::lyn::app::new \[dict create project \[::lyn::project::new .\]\]\]
            ::lyn::auth::configure -sessionUserResolver {apply {{} { return {id 1 name Ann role desk} }}}
            set t \[::lyn::testing::tester_new \$app\]
            foreach n {1 2 3} { set res \[::lyn::testing::get \$t /desk\] }
            puts \"\[dict get \$res status\] \[dict get \$res body\]\""
        set out [exec [info nameofexecutable] << $script 2> $errors]
        assert_eq [string range $out 0 3] "200 "
        assert_contains $out <p>open</p>
        assert_not_contains $out close</i>
        assert_eq [regexp -all "Roles and permissions can't be read" [get_file $errors]] 1 [get_file $errors]
        assert_eq [dict get [::lyn::testing::get $t /desk] status] 200
        _repair $dir
        assert_contains [body_text [::lyn::testing::get $t /desk]] close</i> "back by itself"
        ::lyn::auth::configure -sessionUserResolver ""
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
