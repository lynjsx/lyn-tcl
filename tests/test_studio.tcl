# tests/test_studio.tcl — Lyn Studio's answers: the shapes of docs/studio-api.md, each action's guard, and odd data and requests

source [file join $_tests_dir contract.tcl]

namespace eval ::lyntest {
    # GitHub with one repository of components, for `outbound::mock`. The variable `github` can say another answer for a URL
    variable github [dict create]
    variable github_calls [list]
    proc _github {method url headers body} {
        variable github; variable github_calls
        lappend github_calls $url
        set sha [string repeat a1 20]
        dict for {pattern answer} $github { if {[string match $pattern $url]} { return [uplevel #0 $answer] } }
        set component "namespace eval app::components \{\n    proc StatusBadge \{\{text:string ok\}\} \{ return (<b class=\"badge\">\{\$text\}</b>) \}\n\}\n"
        set demo "namespace eval app::demo \{\n    proc Demo \{\} \{ return (<p><StatusBadge text=\"live\" /></p>) \}\n\}\n"
        set at components/Feedback/StatusBadge
        switch -glob -- $url {
            https://api.github.com/repos/*/commits/gone { return {status 404 body {}} }
            https://api.github.com/repos/*/commits/* { return [dict create status 200 body "{\"sha\":\"$sha\"}"] }
            */registry.json {
                return [dict create status 200 body [::lyn::json::encode [::lyn::json::parse [string map [list %at% $at] {{"components": [
                    {"name": "StatusBadge", "file": "%at%/component/StatusBadge.lynt", "demo": "%at%/demo/Demo.lynt", "docs": "%at%/docs/README.md", "faq": "%at%/faq/FAQ.md",
                     "image": "%at%/preview/shot.png", "category": "Feedback", "tags": ["badge"], "version": "1.2.0", "description": "A badge",
                     "contributor": {"name": "Maya", "website": "https://maya.example", "date": "2026-12-01"}},
                    {"name": "Bad", "file": "%at%/component/Bad.lynt", "contributor": {"name": "Eve", "website": "javascript:alert(1)"}}
                ]}}]]]]
            }
            */StatusBadge.lynt { return [dict create status 200 body $component] }
            */Demo.lynt { return [dict create status 200 body $demo] }
            */README.md { return [dict create status 200 body "# StatusBadge\n"] }
            */Packed.lyn-ui.json { return [dict create status 200 body [::lyn::json::encode [::lyn::json::obj schema [_js lyn-ui/v1] name [_js Packed] source [_js [string map {StatusBadge Packed} $component]]]]] }
        }
        return {status 404 body {}}
    }
    proc _use_github {} {
        variable github [dict create]
        variable github_calls [list]
        ::lyn::registry::reset
        set ::lyn::registry::pause_ms 0
        ::lyn::outbound::mock ::lyntest::_github
    }

    proc _names {list} { set out [list]; foreach x $list { lappend out [dict get $x name] }; return $out }

    test_case "The document's notation is read strictly, and a wrong answer is noticed" {
        foreach {wrong why} {
            "\{a: string" "Expected ," "\{a string\}" "Expected :" "\{a: text\}" "Not a type: text" "\[string" "Expected \]" "\{a: string\} b" "Left over: b"
            "\{a: string, a: bool\}" "Not a field's name" "\{1-2: string\}" "Expected :" "" "Not a type" "\{a: string b: bool\}" "Expected ,"
        } { if {![catch {shape::parse $wrong} got] || [string first [string range $why 0 9] $got] < 0} { error "$wrong: $got" } }
        set shape [shape::parse {{id: number|string, kind: "a"|"b", tags?: [{n: number}], map: {<name>: bool}, ok: true}}]
        foreach {json why} {
            {{"id":1,"kind":"a","map":{"any":true},"ok":true}} ""
            {{"id":"1","kind":"b","tags":[],"map":{},"ok":true}} ""
            {{"id":"1","kind":"c","map":{},"ok":true}} {x.kind is "c"}
            {{"id":null,"kind":"a","map":{},"ok":true}} {x.id is null}
            {{"id":1,"kind":"a","map":{},"ok":false}} {x.ok is false, not true}
            {{"id":1,"kind":"a","map":{"a":1},"ok":true}} {x.map.a is 1, not bool}
            {{"id":1,"kind":"a","map":{},"ok":true,"more":1}} {x.more isn't in the document}
            {{"id":1,"kind":"a","map":{}}} {x.ok is documented but isn't there}
            {{"id":1,"kind":"a","map":{},"ok":true,"tags":[{"n":"5"}]}} {x.tags[0].n is "5", not number}
            {{"id":1,"kind":"a","map":{},"ok":true,"tags":{"n":5}}} {not a list}
            {[]} {not an object}
        } {
            set got [shape::problem $shape [::lyn::json::parse $json] x]
            assert_true {$why eq "" ? $got eq "" : [string first $why $got] >= 0} "$json: $got"
        }
    }

    test_case "Studio: every action answers with the documented fields, names and types" {
        # (a page that asks the database, for the profiler's queries)
        lassign [_studio_app {ui/pages/index.lynt {
namespace eval app::pages {
    proc Home {} {
        set notes [llength [::lyn::db::query "SELECT id FROM notes"]]
        return (<Card title="Teas"><p>{$notes} notes</p></Card>)
    }
}
}} 0] app t dir
        _use_github
        ::lyn::db::connect sqlite:$dir/reports.sqlite reports
        ::lyn::db::execute {CREATE TABLE sales (id INTEGER PRIMARY KEY)} {} reports
        ::lyn::mailer::reset
        ::lyn::schedule::reset
        ::lyn::activity::start [dict get [dict get [::lyn::app::get $app] project] cacheDir]
        set shape::seen [dict create]
        set o [_studio $t overview]
        assert_eq "[dict get $o root] [dict get $o navigation] [dict get $o pagesCount] [dict get $o endpointsCount] [dict get $o dbConnected]" "$dir spa 2 1 1"
        assert_eq "[dict get $o framework id] [dict get $o framework lang] [dict get $o framework fileExt]" "lyn-tcl tcl .lynt"
        assert_eq [dict get $o features] [concat {*}$::lyn::portinfo::studio_features]
        assert_eq [dict get [_studio $t db/tables] tables] ""
        _studio $t db/query {{"sql":"SELECT 1 AS one"}}
        _studio $t queue
        assert_eq [dict get [lindex [dict get [_studio $t migrations] migrations] 0] status] pending
        assert_eq [dict get [_studio $t migrations/run "{}"] applied] {001_users.sql 002_notes.sql}
        assert_eq [dict get [lindex [dict get [_studio $t migrations] migrations] 0] status] ran
        assert_eq [dict get [_studio $t migrations/rollback "{}"] rolledBack] {002_notes.sql 001_users.sql}
        _studio $t migrations/run "{}"

        set routes [_studio $t routes]
        assert_eq [dict get [lindex [dict get $routes pages] 0] component] Office
        assert_eq [lindex [dict get [lindex [dict get $routes pages] 0] attributes] 0] {@Can("office")}
        assert_eq [dict get [lindex [dict get $routes pages] 0] layouts] Layout
        foreach f [dict get $routes serverFunctions] { dict set byName [dict get $f function] $f }
        set save [dict get $byName save_order]
        assert_eq "[dict get $save path] [dict get $save callers] [dict get $save signature]" "ui/api/orders.lynt Cart save_order item:string ?count:int?"
        assert_eq [lindex [dict get $save attributes] 0] {@RateLimit(20, 60)}
        assert_eq [lindex [dict get $byName charge attributes] 0] {@Service("billing")}
        assert_eq [dict get [lindex [dict get $routes endpoints] 0] params] {{name id type int optional 0} {name full type bool optional 1}}
        set g [_studio $t graph]
        assert_eq [llength [dict get $g components]] 5
        dict set ::lyn::mesh::services billing {http://10.0.0.5:8081 http://10.0.0.6:8081}
        set s [lindex [dict get [_studio $t services] services] 0]
        assert_eq "[dict get $s name] [dict get $s replicas] [dict get $s prefixes]" "billing 2 charge"
        ::lyn::mesh::reset
        set m [_studio $t middlewares]
        assert_eq [dict get $m global] ::lyn::middleware::request_id_mw
        foreach r [dict get $m routes] { dict set guarded [dict get $r symbol] [dict get $r protected] }
        assert_eq "[dict get $guarded Office] [dict get $guarded order] [dict get $guarded Home] [dict get $guarded save_order]" "1 1 0 0"

        set i [_studio $t impersonation]
        assert_eq [llength [dict get $i accounts]] 2
        assert_true {![regexp {hash-|tok-} $i]} "no password or token"
        assert_eq [dict get [_studio $t impersonation/start {{"id":2}}] currentUser name] Bob
        assert_eq [dict get [_studio $t impersonation/start {{"email":"ann@x.io"}}] currentUser id] 1
        _studio $t impersonation
        _studio $t impersonation/stop "{}"
        ::lyn::testing::rpc $t save_order [list [_js tea] [::lyn::json::jint 2]]
        ::lyn::testing::get $t /nowhere
        ::lyn::testing::get $t /?q=1
        assert_eq [dict get [_studio $t env/reveal {{"key":"MAIL_PASSWORD"}}] value] mail-pass-123

        ::lyn::queue::dispatch welcome {} mail
        ::lyn::queue::dispatch broken [dict create to a@b.c] mail
        ::lyn::queue::dispatch welcome {} default 600 "" key-1
        assert_eq [dict get [_studio $t queue/work "{}"] processed] 2
        set q [_studio $t queue]
        assert_eq "[dict get $q stats pending] [dict get $q stats delayed] [dict get $q stats failed]" "0 1 1"
        set failed_job [lindex [dict get $q failed] 0]
        assert_eq "[dict get $failed_job exception_class] [dict get $failed_job error_message] [dict get $failed_job payload]" {LYN_HTTP The mail server said no {"to":"a@b.c"}}
        _studio $t queue/retry "{\"id\":[dict get $failed_job id]}"
        _studio $t queue/work {{"queue":"mail","maxJobs":5}}
        _studio $t queue/retry {{"all":true}}
        _studio $t queue/work "{}"
        assert_eq [dict get [_studio $t queue/forget {{"all":true}}] removed] 1
        ::lyn::cache::put teas 5 60
        ::lyn::cache::put kept 6
        assert_eq [llength [dict get [_studio $t cache] entries]] 2
        _studio $t cache/forget {{"key":"teas"}}
        assert_eq [dict get [lindex [dict get [_studio $t cache] entries] 0] key] kept
        _studio $t cache/flush "{}"
        assert_eq [dict get [_studio $t cache] entries] ""

        ::lyn::db::execute {CREATE TABLE "order-items" (id INTEGER PRIMARY KEY, "na\u00efve ""x""" TEXT NOT NULL DEFAULT 'a')}
        _studio $t db/tables
        _studio $t db/rows?table=users
        _studio $t db/query {{"sql":"UPDATE users SET role = 'x' WHERE id = 2","allowWrite":true}}
        set entries [dict get [_studio $t profiler] entries]
        assert_true {[llength $entries] >= 3} "requests are kept"
        _studio $t profiler/clear "{}"

        assert_eq [llength [dict get [_studio $t ui/catalog] catalog]] 8
        assert_eq [dict get [_studio $t ui/add {{"name":"Pagination"}}] path] ui/components/Pagination.lynt
        assert_true {"ui/components/Pagination.lynt" in [dict get [_studio $t ui/catalog] files]}
        set r [_studio $t ui/remote]
        assert_eq "[dict get $r repo] [dict get $r branch] [llength [dict get $r items]] [dict get $r cached]" "lynjsx/tcl-components main 2 0"
        assert_eq [dict get [_studio $t ui/remote] cached] 1
        set file components/Feedback/StatusBadge/component/StatusBadge.lynt
        set p [_studio $t ui/remote/preview?file=$file]
        assert_eq "[dict get $p kind] [dict get $p sha256]" "lyn [::lyn::crypto::sha256_hex [dict get $p source]]"
        _studio $t ui/remote/preview?file=components/Packed.lyn-ui.json
        assert_eq [dict get [_studio $t ui/remote/preview?file=components/Feedback/StatusBadge/docs/README.md] kind] markdown
        _studio $t ui/remote/install "{\"file\":\"$file\",\"commit\":\"[dict get $p commit]\"}"
        assert_eq [dict get [lindex [dict get [_studio $t ui/remote] items] 0] installed] 1
        assert_eq [dict get [_studio $t ui/crud {{"model":"Song","fields":"title:string,plays:int"}}] route] /songs
        put_file $dir ui/components/Wrap.lynt "namespace eval app::components \{\n    proc Wrap \{\} \{ return (<StatusBadge />) \}\n\}\n"
        set b [dict get [_studio $t ui/export {{"file":"ui/components/Wrap.lynt","author":"Ann"}}] bundle]
        assert_eq "[dict get $b name] [dict get $b requires] [dict get $b author]" "Wrap StatusBadge Ann"
        _studio $t ui/install [_json_body bundle [_js [::lyn::json::encode [::lyn::json::from_dict [dict create schema lyn-ui/v1 name Copy source "proc Copy \{\} \{ return (<i>c</i>) \}"]]]]]
        put_file $dir ui/pages/wrong.lynt "proc Wrong \{\} \{ return (<div> \}\n"
        set d [_studio $t diagnostics]
        assert_eq "[dict get [lindex [dict get $d problems] 0] file]" ui/pages/wrong.lynt
        set checked [list]
        foreach f [dict get $d checked] { lappend checked [dict get $f file] }
        assert_eq "[lindex $checked 0] [lrange $checked 1 end]" "ui/pages/wrong.lynt [lsort [lrange $checked 1 end]]" "the one with mistakes first, then by name"
        assert_true {[llength $checked] > 5}
        _studio $t graph
        assert_eq [dict get [_studio $t overview] pagesCount] 3 "a file with a mistake leaves the app as it was"
        foreach {connection table} {reports sales "" users} { assert_true {$table in [_names [dict get [_studio $t db/tables?connection=$connection] tables]]} $table }
        assert_eq [_studio $t db/connections] {default default connections {{name default driver sqlite} {name reports driver sqlite}}}
        _studio $t live/send {{"channel":"teas","payload":"[1]"}}
        _studio $t live
        ::lyn::schedule::call brew "* * * * *" ::lyntest::_yes
        _studio $t schedules/run {{"id":"0:brew"}}
        ::lyn::schedule::run_now [lindex [::lyn::schedule::list_tasks] 0] [::lyn::activity::task_keys [::lyn::schedule::list_tasks]]
        _studio $t schedules
        ::lyn::mailer::send {from a@x.io to b@x.io subject Tea text "Hot, </b>"}
        _studio $t mail/message?id=[dict get [lindex [dict get [_studio $t mail] messages] 0] id]
        _studio $t mail/clear "{}"
        # What nothing sent: a table that can't be read (the page needs it; tested below), what this mailer has no way to say, and what only
        # other languages have
        assert_eq [shape::unseen [lsearch -all -inline -exact -not [dict keys $::lyn::studio::actions] ui/remote/demo]] [list overview.phpVersion {routes.endpoints[].params[].nullable} \
            {routes.endpoints[].params[].variadic} {routes.endpoints[].params[].byRef} {db/tables.tables[].error} migrations.runnable {mail/message.attachments[].name} \
            {mail/message.attachments[].type} {mail/message.attachments[].bytes} {diagnostics.problems[].severity}] "documented fields that no answer had"
        _studio_end $dir
    }

    test_case "Studio: the document names every action, feature and text, and nothing else" {
        set text [get_file [file join [::lyn::root_dir] docs studio-api.md]]
        set named [list]
        foreach {_ name guard} [regexp -all -inline -line {^\| `([a-z][a-z/-]*)` \| (read|mutation|studio call|frame) \|} $text] { lappend named $name [string map {mutation change "studio call" call} $guard] }
        # Lyn Tcl has no workflows and no traces: what isn't in `features` has no actions either
        assert_eq [lsearch -inline -regexp [concat $::lyn::portinfo::studio_features [dict keys $::lyn::studio::actions]] {workflow|trace}] ""
        foreach name {workflows workflows/run traces traces/trace traces/clear} { assert_true {$name in $named} $name; set named [dict remove $named $name] }
        set have [list]
        dict for {name what} $::lyn::studio::actions { lappend have $name [lindex $what 0] }
        foreach list {named have} { set pairs [list]; foreach {a b} [set $list] { lappend pairs "$a $b" }; set $list [lsort $pairs] }
        assert_eq $named $have "actions and their guards"
        foreach {what list} [list Studio $::lyn::portinfo::studio_features Admin $::lyn::portinfo::admin_features] {
            foreach f $list { assert_true {[regexp "\[ `\]$f\[ `.\n\]" $text]} "$what: $f" }
        }
        foreach key [concat [dict keys [::lyn::portinfo::studio_text]] [dict keys [::lyn::portinfo::admin_text]]] { assert_contains $text "| `$key` |" }
        assert_eq "[llength $::lyn::portinfo::studio_features] [dict size [::lyn::portinfo::studio_text]] [dict size [::lyn::portinfo::admin_text]]" "29 16 9"
    }

    test_case "Studio: an app without a database, a queue, a cache, .env or pages" {
        clean_slate
        ::lyn::db::reset
        ::lyn::cache::reset
        set dir [make_project {ui/readme.txt "nothing here"} {{}}]
        set app [::lyn::app::new [dict create project [::lyn::project::new $dir] studioEnabled 1]]
        set t [::lyn::testing::tester_new $app]
        set o [_studio $t overview]
        assert_eq "[dict get $o dbConnected] [dict get $o dbDriver] [dict get $o tablesCount] [dict get $o pagesCount] [dict get $o filesCount] [dict get $o env]" "0  0 0 0 "
        foreach action {routes graph services middlewares impersonation db/connections db/tables migrations queue live schedules mail cache profiler ui/catalog diagnostics} { _studio $t $action }
        foreach {action body} {
            db/rows?table=x "" db/query {{"sql":"SELECT 1"}} migrations/run "{}" migrations/rollback "{}" queue/work "{}" queue/retry {{"all":true}} queue/forget {{"all":true}}
        } { assert_contains [_studio_no $t 400 $action $body] "not connected" }
        assert_true {![file exists $dir/database]} "looking makes no database"
        _studio_end $dir
        # An app of routes alone, without a project
        set app [::lyn::app::new [dict create studioEnabled 1]]
        set t [::lyn::testing::tester_new $app]
        foreach action {overview routes middlewares diagnostics migrations live schedules mail} { _studio $t $action }
        _studio $t mail/clear "{}"
        foreach {action body} {graph "" ui/catalog "" ui/add {{"name":"Card"}}} { assert_contains [_studio_no $t 404 $action $body] "no project" }
    }

    test_case "Studio: who may call what: method, header, site and unknown actions" {
        lassign [_studio_app] app t dir
        dict for {action what} $::lyn::studio::actions {
            set kind [lindex $what 0]
            foreach {method headers} {
                GET {X-Lyn-Studio 1} POST {} POST {X-Lyn-Studio 0} POST {X-Lyn-Studio 1 Sec-Fetch-Site same-site} POST {X-Lyn-Studio 1 Sec-Fetch-Site strange} POST {X-Lyn-Studio 1 Sec-Fetch-Site cross-site}
                POST {X-Lyn-Studio 1 Origin http://127.0.0.1:9999} POST {X-Lyn-Studio 1 Origin https://evil.example} POST {X-Lyn-Studio 1 Origin null}
            } {
                set res [::lyn::testing::request $t $method /_lyn/studio/api/$action $headers "\[\]"]
                set status [dict get $res status]
                assert_eq [::lyn::http::get_header $res Cache-Control ""] no-store
                if {$kind eq "change"} {
                    assert_eq $status [expr {$method eq "GET" ? 405 : 403}] "$action $method $headers"
                    if {$method eq "GET"} { assert_eq [::lyn::http::get_header $res Allow ""] POST }
                } elseif {$kind eq "frame"} {
                    assert_eq $status 403 "$action $headers"
                } elseif {[regexp {cross-site|strange|evil|9999|null} $headers]} {
                    assert_eq $status 403 "$action $headers"
                } elseif {$kind eq "call"} {
                    assert_eq [expr {$status == 403}] [expr {$headers ni {{X-Lyn-Studio 1}}}] "$action $headers: $status"
                } else {
                    assert_true {$status in {200 400 404}} "$action $headers: $status"
                }
            }
        }
        assert_eq [_studio_no $t 404 nope] "Unknown studio endpoint"
        assert_eq [_studio_no $t 404 db/tables/x] "Unknown studio endpoint"
        foreach path {/_lyn/studio/nope /_lyn/studio/api /_lyn/studio/api/} { assert_eq [dict get [::lyn::testing::get $t $path] status] 404 $path }
        foreach path {/_lyn/studio /_lyn/studio/} { assert_eq [dict get [::lyn::testing::get $t $path] status] 200 $path }
        # Off in production, whatever the app turned on before
        ::lyn::env::set_var APP_ENV production
        assert_eq [dict get [::lyn::testing::get $t /_lyn/studio] status] 403
        _studio_no $t 403 overview
        assert_throws [list ::lyn::app::enable_studio $app] "production"
        ::lyn::env::set_var APP_ENV development
        _studio_end $dir
    }

    test_case "Studio: a body that isn't an object, and fields of the wrong type, are refused by name" {
        lassign [_studio_app] app t dir
        dict for {action what} $::lyn::studio::actions {
            if {[lindex $what 0] ne "change" || $action in {impersonation/stop migrations/run migrations/rollback profiler/clear}} { continue }
            foreach body [list "\[\]" "\[1\]" 5 null true {"text"} "\{broken" "\{\"a\":1" "nothing" "\x00" {{"a":1} {"b":2}}] {
                assert_contains [_studio_no $t 400 $action $body] "Send a JSON object"
            }
        }
        foreach {action field right} {
            impersonation/start id 1 impersonation/start email {"a"} env/reveal key {"a"} db/query sql {"SELECT 1"} db/query allowWrite true queue/work queue {"a"} queue/work maxJobs 5
            queue/retry id 1 queue/retry all true queue/forget id 1 cache/forget key {"a"} ui/remote/install file {"a"} ui/remote/install repo {"a"} ui/remote/install branch {"a"}
            ui/remote/install commit {"a"} ui/remote/install force true ui/add name {"a"} ui/add force true ui/crud model {"a"} ui/crud fields {"a"} ui/crud virtual true
            ui/crud auth true ui/crud force true ui/export file {"a"} ui/export version {"a"} ui/install bundle {"a"} ui/install force true
        } {
            foreach wrong {{[]} {{}} {["x"]} {{"a":1}} 1.5 {"\u0000maybe"}} {
                if {[string match {"*} $wrong] && ([string match {"*} $right] || $field eq "id")} { continue }
                set text [_studio_no $t 422 $action "{\"$field\":$wrong}"]
                assert_contains $text "\"$field\" must be" "$action $field $wrong"
            }
        }
        # A flag is on for true and 1 only
        foreach no {false 0 null {""}} { assert_contains [_studio_no $t 403 db/query "{\"sql\":\"DELETE FROM users\",\"allowWrite\":$no}"] "Not run, because" }
        # An empty body is an object without fields
        foreach {action status} {impersonation/start 400 env/reveal 404 db/query 400 queue/retry 400 queue/forget 400 cache/forget 422 ui/remote/install 400 ui/add 400 ui/crud 400 ui/export 400 ui/install 400} {
            foreach body {" " "{}"} { _studio_no $t $status $action $body }
        }
        # Too large, and too deep
        assert_contains [_studio_no $t 413 cache/forget "{\"key\":\"[string repeat x 2100000]\"}"] "larger than"
        assert_contains [_studio_no $t 400 cache/forget "[string repeat {[} 5000][string repeat {]} 5000]"] "Send a JSON object"
        _studio_end $dir
    }

    test_case "Studio, database: odd names, types, numbers and tables that can't be read" {
        lassign [_studio_app] app t dir
        set names [list order-items select "with \"quotes\"" "it's" "semi; DROP TABLE users" " leading" [_emoji] "\u540d\u524d" "a\nb" "</script>"]
        foreach n $names { ::lyn::db::execute "CREATE TABLE [::lyn::db::quote_any $n] (id INTEGER PRIMARY KEY, [::lyn::db::quote_any $n] TEXT)" }
        foreach n $names { ::lyn::db::execute "INSERT INTO [::lyn::db::quote_any $n] VALUES (1, 'here')" }
        foreach e [dict get [_studio $t db/tables] tables] { lappend listed [::lyn::util::utf8 [dict get $e name]]; assert_true {[dict get $e rows] ne ""} $e }
        foreach n $names {
            assert_true {[::lyn::util::utf8 $n] in $listed} "$n is listed"
            set rows [_studio $t db/rows?table=[::lyn::html::url_encode $n]]
            assert_eq "[dict get $rows total] [::lyn::util::utf8 [lrange [lindex [dict get $rows items] 0] 2 end]]" "1 [::lyn::util::utf8 [list $n here]]" $n
            assert_eq [dict get [_studio $t db/query [_json_body sql [_js "SELECT * FROM [::lyn::db::quote_any $n]"]]] count] 1 $n
        }
        # NULL, blobs, large numbers, floats, text that looks like a number, no primary key
        ::lyn::db::execute {CREATE TABLE odd (a, b BLOB, big INTEGER, f REAL, t TEXT, yes BOOLEAN)}
        ::lyn::db::execute "INSERT INTO odd VALUES (NULL, x'00ff10', 9007199254740993, 0.1, '007', 1), ('caf\u00e9 \"q\" </script>', x'', -9007199254740993, 2.0, '', 0)"
        foreach {status rows} [_studio_send $t db/rows?table=odd] break
        shape::check db/rows $rows
        set first [lindex [::lyn::json::jval [::lyn::json::jget $rows items]] 0]
        foreach {k type value} {a null "" big string 9007199254740993 f double 0.1 t string 007} {
            set v [::lyn::json::jget $first $k]
            assert_eq "[::lyn::json::jtype $v] [if {$type ne {null}} {::lyn::json::jval $v}]" "$type $value" "column $k"
        }
        assert_contains [::lyn::json::jval [::lyn::json::jget $first b]] "3 bytes"
        assert_eq [::lyn::json::jget_str [lindex [::lyn::json::jval [::lyn::json::jget $rows items]] 1] a] "caf\u00e9 \"q\" </script>"
        # Secrets of a row stay on the server, in rows and in the profiler
        set users [_studio $t db/rows?table=users]
        assert_true {![regexp {hash-|tok-} $users]} "hashes and tokens are masked"
        # Pages
        ::lyn::db::execute {CREATE TABLE many (n INTEGER)}
        ::lyn::db::transaction { for {set i 1} {$i <= 230} {incr i} { ::lyn::db::execute {INSERT INTO many VALUES (?)} [list $i] } }
        set r [_studio $t db/rows?table=many&perPage=100&page=3]
        assert_eq "[llength [dict get $r items]] [dict get $r lastPage] [dict get $r hasMore] [dict get $r total]" "30 3 0 230"
        foreach {query page perPage} {page=0 1 25 page=-1 1 25 page=x 1 25 page=999 999 25 perPage=5000 1 100 perPage=0 1 1 perPage=x 1 25 page=99999999999999999999 1 25 page=008 8 25} {
            set r [_studio $t db/rows?table=many&$query]
            assert_eq "[dict get $r page] [dict get $r perPage]" "$page $perPage" $query
        }
        set r [_studio $t db/query {{"sql":"SELECT n FROM many"}}]
        assert_eq "[llength [dict get $r rows]] [dict get $r count]" "200 230"
        ::lyn::db::execute {CREATE TABLE empty_one (id INTEGER)}
        set r [_studio $t db/rows?table=empty_one]
        assert_eq "[dict get $r items] [dict get $r total] [dict get $r lastPage] [dict get $r hasMore]" " 0 1 0"
        foreach n {nope "" users%00 USERS users;} { assert_eq [_studio_no $t 404 db/rows?table=$n] "Unknown table" }
        _studio_no $t 404 db/rows
        # One table whose module isn't there leaves the others readable
        set there {CREATE TABLE ghost (x, padding_padding_padding_padding_p)}
        set gone {CREATE VIRTUAL TABLE ghost USING "app:S3cr/et@1@cache"(x)}
        assert_eq [string length $there] [string length $gone]
        ::lyn::db::execute $there
        set file [string range [::lyn::db::dsn] [string length sqlite:] end]
        ::lyn::db::connect sqlite::memory:
        set fh [open $file r+b]
        set at [string first $there [read $fh]]
        assert_true {$at > 0} "the table's text is in the file"
        seek $fh $at
        puts -nonewline $fh $gone
        close $fh
        ::lyn::db::connect sqlite:$file
        foreach e [dict get [_studio $t db/tables] tables] { dict set byName [dict get $e name] $e }
        assert_eq "[dict get $byName ghost rows] [dict get $byName ghost columns] [dict get $byName many rows]" "  230"
        assert_eq [dict get $byName ghost error] "no such module: $::lyn::mask::text@cache"
        assert_eq [_studio_no $t 500 db/rows?table=ghost] "no such module: $::lyn::mask::text@cache"
        assert_eq [shape::unseen db/tables] "" "with what the test of the shapes left"
        _studio_end $dir
    }

    test_case "Studio, SQL Runner: reads alone without the switch, however a write is hidden; the connection stays as it was" {
        lassign [_studio_app] app t dir
        ::lyn::db::execute {CREATE TABLE n (id INTEGER)}
        ::lyn::db::execute {INSERT INTO n VALUES (1)}
        foreach sql [list "DELETE FROM n" "WITH x AS (SELECT 1) DELETE FROM n" "SELECT 1; DELETE FROM n" "PRAGMA user_version = 7" "/* */ DROP TABLE n" "select 1 -- \r; delete from n" \
            "SELECT 1 /* /* */ ; DELETE FROM n" "SELECT 'a" "SELECT 1\x00; DELETE FROM n" "SELECT load_extension('x')" "SELECT writefile('x', 'y')" "VACUUM INTO 'x'" "ATTACH 'x' AS y" \
            "EXPLAIN DELETE FROM n" "BEGIN" "PRAGMA writable_schema" "PRAGMA journal_mode(DELETE)" "SELECT ?" "SELECT :name" "SELECT \$x" "\ufeffDELETE FROM n" "SELECT\u00a01" "; ;" "INSERT INTO n VALUES (2)"] {
            assert_contains [_studio_no $t 403 db/query [_json_body sql [_js $sql]]] "Not run, because" $sql
        }
        assert_eq [::lyn::db::query {SELECT COUNT(*) AS c FROM n}] {{c 1}}
        foreach sql {"SELECT 'a; DELETE' AS s FROM n" "SELECT 1;" "SELECT 1 ; ;" "values (1)" "with x as (select 1) select * from x" "PRAGMA table_info(n)" "pragma user_version" "EXPLAIN QUERY PLAN SELECT 1" "SELECT \"id\" AS \"insert\" FROM n" "SELECT 1 -- delete"} {
            assert_eq [dict get [_studio $t db/query [_json_body sql [_js $sql]]] type] select $sql
        }
        assert_contains [_studio_no $t 500 db/query {{"sql":"SELECT * FROM nope"}}] "no such table"
        assert_contains [_studio_no $t 500 db/query {{"sql":"SELECT abs(-9223372036854775808)"}}] overflow
        # A read that failed leaves the app able to write
        ::lyn::db::execute {INSERT INTO n VALUES (2)}
        assert_eq [dict get [_studio $t db/query {{"sql":"DELETE FROM n","allowWrite":true}}] affected] 2
        assert_eq [dict get [_studio $t db/query {{"sql":"CREATE TABLE m (x); INSERT INTO m VALUES (1), (2)","allowWrite":1}}] affected] 2
        # A name of this program's own isn't a value for the statement
        assert_eq [dict get [_studio $t db/query {{"sql":"INSERT INTO n VALUES (:b)","allowWrite":true}}] affected] 1
        assert_eq [::lyn::db::query {SELECT COUNT(*) AS c FROM n WHERE id IS NULL}] {{c 1}}
        _studio_end $dir
    }

    test_case "Studio, SQL runner: a statement that never ends is stopped, and what the app writes next is there" {
        lassign [_studio_app] app t dir
        ::lyn::db::execute {CREATE TABLE n (id INTEGER)}
        set before $::lyn::sqlguard::limit_ms
        set ::lyn::sqlguard::limit_ms 100
        set endless "WITH RECURSIVE e(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM e) SELECT i FROM e WHERE i < 0"
        set rc [catch {
            foreach sql [list $endless "INSERT INTO n $endless" "BEGIN; INSERT INTO n VALUES (7); INSERT INTO n $endless"] {
                assert_contains [_studio_no $t 422 db/query [::lyn::json::encode [::lyn::json::obj sql [::lyn::json::jstr $sql] allowWrite [::lyn::json::jbool 1]]]] "it took longer than 0.1 seconds" $sql
                ::lyn::db::execute {INSERT INTO n VALUES (1)}
            }
            # Another program sees what was written since, and can write itself
            sqlite3 ::_another [lindex [[::lyn::db::_cmd] eval {PRAGMA database_list}] 2]
            assert_eq [::_another eval {SELECT COUNT(*), SUM(id) FROM n}] {3 3}
            ::_another eval {INSERT INTO n VALUES (1)}
        } res opts]
        set ::lyn::sqlguard::limit_ms $before
        catch {::_another close}
        if {$rc} { return -options $opts $res }
        _studio_end $dir
    }

    test_case "Studio, SQL runner: a transaction that isn't ended is rolled back, and the answer says so" {
        lassign [_studio_app] app t dir
        ::lyn::db::execute {CREATE TABLE n (id INTEGER)}
        foreach sql {BEGIN "BEGIN IMMEDIATE; INSERT INTO n VALUES (7)" "SAVEPOINT s; INSERT INTO n VALUES (7)"} {
            assert_contains [_studio_no $t 422 db/query [_json_body sql [_js $sql] allowWrite [::lyn::json::jbool 1]]] "rolled back" $sql
        }
        foreach sql {"BEGIN; INSERT INTO n VALUES (7); ROLLBACK" "BEGIN; INSERT INTO n VALUES (1); COMMIT"} {
            assert_eq [dict get [_studio $t db/query [_json_body sql [_js $sql] allowWrite [::lyn::json::jbool 1]]] type] statement $sql
        }
        assert_eq [::lyn::db::query {SELECT id FROM n}] {{id 1}}
        _studio_end $dir
    }

    test_case "Studio, queue: ids come back as they were sent, and the same retry twice is one" {
        lassign [_studio_app] app t dir
        foreach _ {1 2 3} { ::lyn::queue::dispatch broken {} }
        ::lyn::queue::dispatch nobody_does_this [dict create "</script>" "\u540d \"q\"" password hunter2-x]
        assert_eq [dict get [_studio $t queue/work {{"maxJobs":0}}] processed] 1 "at least one"
        assert_eq [dict get [_studio $t queue/work {{"maxJobs":5000}}] processed] 3
        set q [_studio $t queue]
        assert_eq [dict get $q stats failed] 4
        assert_true {![string match *hunter2* $q]} "a password in a payload"
        set ids [list]
        foreach f [dict get $q failed] { lappend ids [dict get $f id] }
        assert_eq $ids [lsort -integer -decreasing $ids] "the newest first, also of one second"
        foreach wrong {1.5 1e1 true {[7]} {{"id":7}}} { assert_eq [lindex [_studio_send $t queue/retry "{\"id\":$wrong}"] 0] 422 $wrong }
        # An id is a text or a whole number, and one that isn't there isn't there, whatever it looks like
        foreach missing {{"abc"} {"7x"} {" 1"} {"1 OR 1=1"} -1 {"01"} {"0x1"} {"1e0"} {"true"}} { assert_contains [_studio_no $t 404 queue/retry "{\"id\":$missing}"] "no failed job" }
        foreach missing {0 {"0"} 999 {"999"} {"999999999999999999"}} { assert_contains [_studio_no $t 404 queue/retry "{\"id\":$missing}"] "no failed job" }
        foreach nothing {{""} null} { _studio_no $t 400 queue/forget "{\"id\":$nothing}" }
        set one [lindex $ids 0]
        assert_eq [dict get [_studio $t queue/retry "{\"id\":\"$one\"}"] retried] 1
        _studio_no $t 404 queue/retry "{\"id\":$one}"
        assert_eq [dict get [_studio $t queue/forget "{\"id\":[lindex $ids 1]}"] removed] 1
        _studio_no $t 404 queue/forget "{\"id\":[lindex $ids 1]}"
        assert_eq [dict get [_studio $t queue/retry {{"all":true}}] retried] 2
        assert_eq [dict get [_studio $t queue/retry {{"all":true}}] retried] 0
        # A payload that isn't JSON, from an older version or another program
        ::lyn::db::execute {UPDATE _lyn_jobs SET payload = 'not json, password=abcd1234', last_error = 'x', unique_key = 'k' || id}
        assert_true {![string match *abcd1234* [_studio $t queue]]}
        _studio_end $dir
    }

    test_case "Studio, impersonation: an id nobody has leaves the session alone; accounts from the app's own list" {
        lassign [_studio_app] app t dir
        _studio $t impersonation/start {{"id":"2"}}
        set who [_studio $t impersonation]
        foreach {body text} {{{"id":99}} "'99'" {{"id":"2 OR 1=1"}} "'2 OR 1=1'" {{"email":"nobody@x.io"}} "'nobody@x.io'" {{"id":"</script>"}} "script"} {
            assert_contains [_studio_no $t 404 impersonation/start $body] $text
        }
        assert_eq [_studio $t impersonation] $who
        assert_eq "[dict get $who currentUser name] [dict get $who isImpersonating]" "Bob 0" "nobody was signed in before"
        # From one account to another: the first one is the impersonator, and stopping goes back
        ::lyn::testing::rpc $t sign_in {}
        set s [_studio $t impersonation/start {{"id":1}}]
        assert_eq "[dict get $s currentUser name] [dict get $s isImpersonating] [dict get $s impersonatorId]" "Ann 1 2"
        set s [_studio $t impersonation/stop "{}"]
        assert_eq "[dict get $s currentUser name] [dict get $s isImpersonating] [dict get $s impersonatorId]" "Bob 0 "
        ::lyn::db::execute {UPDATE users SET name = ?} [list "Bj\u00f6rn \"</script>\" \u540d"]
        assert_eq [dict get [lindex [dict get [_studio $t impersonation] accounts] 0] name] "Bj\u00f6rn \"</script>\" \u540d"
        # The app's own list, and what it says when it has none
        ::lyn::auth::configure -accountsLoader {apply {{limit} { return {{id 9 name Mia password hidden}} }}}
        assert_eq [dict get [_studio $t impersonation] accounts] {{id 9 name Mia}}
        ::lyn::auth::configure -accountsLoader {apply {{limit} { ::lyn::page::not_found "This shop has no accounts yet" }}}
        assert_eq [_studio_no $t 404 impersonation] "This shop has no accounts yet"
        _studio_end $dir
    }

    test_case "Studio, .env: masks secrets, and shows one only when asked" {
        lassign [_studio_app] app t dir
        foreach v [dict get [_studio $t overview] env] { dict set shown [dict get $v key] [list [dict get $v value] [dict get $v masked]] }
        assert_eq [dict get $shown APP_NAME] {{Tea Shop} 0}
        assert_eq [lindex [dict get $shown MAIL_PASSWORD] 1] 1
        assert_not_contains [dict get $shown MAIL_PASSWORD] pass-123
        assert_eq [dict get [_studio $t env/reveal {{"key":"EMPTY"}}] value] ""
        # Only what .env has: not the server's own environment
        foreach key {PATH HOME APP_KEY mail_password "" nope} { _studio_no $t 404 env/reveal [_json_body key [_js $key]] }
        _studio_end $dir
    }

    test_case "Studio, profiler: a secret is masked wherever it comes back" {
        lassign [_studio_app] app t dir
        set secret hunter2-secret
        set say {Content-Type application/json X-Lyn-Rpc 1}
        ::lyn::testing::rpc $t sign_in [list [_js maya@x.io] [_js $secret]]
        ::lyn::testing::request $t POST /_lyn/rpc $say "{\"batch\":\[{\"fn\":\"sign_in\",\"args\":\[\"a@b.c\",\"$secret\"\]}\]}"
        ::lyn::testing::request $t POST /_lyn/rpc $say "{\"fn\":\"nobody\",\"args\":\[\"$secret\"\]}"
        ::lyn::testing::request $t POST /_lyn/rpc $say "\{\"fn\":\"sign_in\",\"args\":\[\"a@b.c\",\"$secret"
        ::lyn::testing::request $t POST /nowhere {Content-Type application/json} "\{\"password\": \"$secret\", \"x\": \"caf"
        ::lyn::testing::request $t POST /nowhere {Content-Type application/json} "{\"password\":\"$secret\",\"note\":\"[string repeat x 300000]\"}"
        ::lyn::testing::request $t POST /nowhere {Content-Type application/x-www-form-urlencoded} "a=1&api_key=$secret"
        ::lyn::testing::request $t GET /?token=$secret&page=2 [list Authorization "Bearer $secret" Cookie "sid=$secret"]
        ::lyn::testing::request $t POST /nowhere {Content-Type text/plain} "\xff\xfe\x00 raw"
        foreach {status all} [_studio_send $t profiler] break
        shape::check profiler $all
        set text [::lyn::json::encode $all]
        assert_not_contains $text $secret
        assert_contains $text maya@x.io
        assert_eq [llength [::lyn::json::jval [::lyn::json::jget $all entries]]] 9
        # A list with a limit, the newest first
        for {set i 0} {$i < 90} {incr i} { ::lyn::testing::get $t /n$i }
        set entries [dict get [_studio $t profiler] entries]
        assert_eq "[llength $entries] [dict get [lindex $entries 0] path]" "80 /n89"
        _studio_end $dir
    }

    test_case "Studio, profiler: the secret of an address inside another one is masked too, however often it is encoded" {
        lassign [_studio_app {ui/api/away.lynt "namespace eval app::api {
            # @Route(\"GET\", \"/away\")
            proc away {to:string} { return \[::lyn::http::response_redirect \$to\] }
        }"}] app t dir
        set secret hunter2-secret
        set form {Content-Type application/x-www-form-urlencoded}
        foreach inner [list /reset?token=$secret&page=2 /reset?a=1&api_key=$secret http://ann:$secret@db.example/ /in#access_token=$secret] {
            set given $inner
            for {set i 0} {$i < 6} {incr i} {
                ::lyn::testing::get $t /login?next=$given&x=1 [list Referer http://127.0.0.1/login?next=$given X-Original-URL $given]
                ::lyn::testing::request $t POST /nowhere $form a=1&next=$given&b=2
                ::lyn::testing::request $t POST /nowhere {Content-Type application/json} "{\"next\":\"$given\",\"deep\":\[{\"to\":\"see $given now\"}\]}"
                ::lyn::testing::get $t /away?to=$given
                set given [::lyn::html::url_encode $given]
                set text [::lyn::json::encode [lindex [_studio_send $t profiler] 1]]
                assert_not_contains $text $secret "$inner, encoded $i times"
            }
        }
        # What is none stays
        ::lyn::testing::get $t /login?next=%2Fshop%3Fpage%3D2%26q%3D50%2525&mail=ann%40x.example&note=a%3Db
        set e [lindex [dict get [_studio $t profiler] entries] 0]
        assert_contains $e "/shop?page=2&q=50%25"
        assert_contains $e ann@x.example
        assert_contains $e a=b
        # A long one costs no time
        set started [clock milliseconds]
        ::lyn::testing::request $t POST /nowhere $form [string repeat next=%2Fa%3Fb%3Dc& 20000]
        ::lyn::testing::get $t /login?[string repeat a=%25& 2000]
        _studio $t profiler
        assert_true [expr {[clock milliseconds] - $started < 5000}]
        _studio_end $dir
    }

    test_case "Studio, profiler: an answer's size is the bytes that leave, and only text has a preview" {
        lassign [_studio_app {ui/api/answers.lynt "namespace eval app::api {
            # @Route(\"GET\", \"/bytes\")
            proc bytes {} { return \[::lyn::http::response 200 {{Content-Type application/octet-stream}} \\xff\\x00\\xfe\] }
            # @Route(\"GET\", \"/words\")
            proc words {} { return \[::lyn::http::response_text \\u65e5\\u672c\] }
        }"}] app t dir
        assert_eq [dict get [::lyn::testing::get $t /bytes] body] "\xff\x00\xfe"
        ::lyn::testing::get $t /words
        foreach e [lrange [dict get [_studio $t profiler] entries] 0 1] { lappend said [dict get $e path] [dict get $e response size] [dict get $e response preview] }
        assert_eq $said [list /words 6 "\u65e5\u672c" /bytes 3 ""]
        _studio_end $dir
    }

    test_case "Studio, cache: keys of any kind, and no values" {
        lassign [_studio_app] app t dir
        set odd [list "a b" "\u540d" "it's \"q\"" "</script>" "line\nbreak" -nocase "a(b)" "\$x \[exit\]" "\x7b"]
        foreach k $odd { ::lyn::cache::put $k value-of-one 60 }
        ::lyn::cache::put short-lived x 1
        set c [_studio $t cache]
        assert_eq "[dict get $c store] [dict get $c listed] [llength [dict get $c entries]]" "memory 1 10"
        assert_not_contains $c value-of-one
        foreach k $odd { _studio $t cache/forget [_json_body key [_js $k]] }
        assert_eq [llength [dict get [_studio $t cache] entries]] 1
        _studio $t cache/forget {{"key":"was never there"}}
        for {set i 0} {$i < 250} {incr i} { ::lyn::cache::put k$i 1 }
        assert_eq [llength [dict get [_studio $t cache] entries]] 200
        # Redis, and one that doesn't answer
        set s [stand_ins]
        ::lyn::cache::use_redis 127.0.0.1 [dict get $s redis] {password "redis pass" db 3 prefix "shop:*"}
        ::lyn::cache::put one [::lyn::json::jint 5] 60 {tag}
        ::lyn::cache::put two caf\u00e9
        set c [_studio $t cache]
        assert_eq "[dict get $c store] [llength [dict get $c entries]] [dict get $c error]" "redis 2 "
        foreach e [dict get $c entries] { dict set bytes [dict get $e key] [list [dict get $e bytes] [expr {[dict get $e expiresAt] ne ""}]] }
        assert_eq $bytes {one {1 1} two {5 0}}
        _studio $t cache/flush "{}"
        assert_eq [dict get [_studio $t cache] entries] ""
        catch {::lyn::cache::use_redis 127.0.0.1 1 {timeout 200}}
        assert_contains [dict get [_studio $t cache] error] "Can't reach Redis"
        ::lyn::cache::reset
        _studio_end $dir
    }

    test_case "Studio, migrations: run twice, a broken one, and files from Windows" {
        lassign [_studio_app {
            database/migrations/003_win.sql "\ufeff-- UP\r\nCREATE TABLE win (id INTEGER);\r\n\r\n-- DOWN\r\nDROP TABLE win;\r\n"
            database/migrations/readme.txt "not one"
        } 0] app t dir
        assert_eq [llength [dict get [_studio $t migrations/run "{}"] applied]] 3
        assert_eq [dict get [_studio $t migrations/run "{}"] applied] ""
        assert_true {"win" in [::lyn::db::tables]}
        put_file $dir database/migrations/004_broken.sql "-- UP\nCREATE TABLE half (id INTEGER);\nCREATE TABLE users (id INTEGER);\n-- DOWN\n"
        assert_contains [_studio_no $t 500 migrations/run "{}"] "already exists"
        assert_true {"half" ni [::lyn::db::tables]} "nothing of a migration that failed stays"
        file delete $dir/database/migrations/004_broken.sql
        assert_eq [llength [dict get [_studio $t migrations/rollback "{}"] rolledBack]] 3
        assert_eq [dict get [_studio $t migrations/rollback "{}"] rolledBack] ""
        # Its file is gone since it ran: undone in the list, and the page still works
        _studio $t migrations/run "{}"
        file delete $dir/database/migrations/003_win.sql
        _studio $t migrations
        _studio $t migrations/rollback "{}"
        _studio_end $dir
    }
}
