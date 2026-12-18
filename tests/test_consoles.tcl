# tests/test_consoles.tcl — Lyn Studio and the admin console: their answers have what their pages read

namespace eval ::lyntest {
    proc _console_app {} {
        clean_slate
        lassign [make_app {
            ui/pages/index.lynt {
namespace eval shop {
    # @Server
    proc sign_in {email:string password:string} { return "hello $email" }
    proc Home {} {
        set text [state ""]
        return (<button onClick={() => { text = sign_in("a@b.c", "x") }}>{text}</button>)
    }
}
}
            database/migrations/001_notes.sql "-- UP\nCREATE TABLE notes (id INTEGER PRIMARY KEY, body TEXT, api_token TEXT);\n-- DOWN\nDROP TABLE notes;"
        }] app t dir
        ::lyn::db::connect "sqlite::memory:"
        ::lyn::app::enable_studio $app
        return [list $app $t $dir]
    }

    proc _studio {t path {body ""}} {
        set headers {X-Lyn-Studio 1 Content-Type application/json Origin http://127.0.0.1:8080}
        set r [expr {$body eq "" ? [::lyn::testing::get $t /_lyn/studio/api/$path $headers] : [::lyn::testing::post $t /_lyn/studio/api/$path $body $headers]}]
        return [dict merge [::lyn::json::parse_plain [dict get $r body]] [list status [dict get $r status]]]
    }

    proc _has {d what args} { foreach k $args { assert_true [dict exists $d $k] "$what has no $k" } }

    test_case "Studio: every answer has the fields that its page reads" {
        lassign [_console_app] app t dir
        _has [_studio $t overview] overview version tclVersion root navigation refreshMs filesCount componentsCount interactiveComponentsCount \
            staticComponentsCount pagesCount endpointsCount serverFunctionsCount dbConnected dbDriver tablesCount recentRequests recentErrors env
        set routes [_studio $t routes]
        assert_eq [dict get [lindex [dict get $routes pages] 0] component] Home
        _has [lindex [dict get $routes serverFunctions] 0] "a function" function params attributes
        _has [lindex [dict get [_studio $t middlewares] routes] 0] "a guard" kind method target symbol middlewares protected
        _has [_studio $t impersonation] impersonation currentUser isImpersonating accounts
        assert_eq [dict get [lindex [dict get [_studio $t migrations] migrations] 0] status] pending
        _studio $t migrations/run "{}"
        assert_eq [dict get [lindex [dict get [_studio $t migrations] migrations] 0] status] ran
        ::lyn::db::execute {INSERT INTO notes (body, api_token) VALUES ('milk', 'tok-123')}
        _has [lindex [dict get [_studio $t db/tables] tables] 0] "a table" name rows columns
        set rows [_studio $t db/rows?table=notes]
        assert_eq [dict get $rows total] 1
        assert_contains [dict get $rows items] milk
        assert_true {![string match *tok-123* $rows]} "a token isn't shown"
        assert_eq [dict get [_studio $t "db/rows?table=nope"] status] 404
        _has [_studio $t queue] queue stats jobs failed progress
        _has [_studio $t ui/catalog] catalog componentsDir catalog files
        assert_eq [dict get [_studio $t diagnostics] problems] ""
    }

    test_case "Studio: the profiler keeps a call's arguments by name, without its password" {
        lassign [_console_app] app t
        ::lyn::testing::rpc $t sign_in [list [::lyn::json::jstr maya@x.io] [::lyn::json::jstr hunter2-secret]]
        set all [dict get [_studio $t profiler] entries]
        assert_contains $all maya@x.io
        assert_true {![string match *hunter2* $all]} "the password isn't kept"
        _has [lindex $all 0] "an entry" id time method path uri ip status durationMs route params headers response context queries queryCount totalSqlMs
    }

    test_case "Studio: a query writes only when writing is switched on" {
        lassign [_console_app] app t
        ::lyn::db::execute {CREATE TABLE n (id INTEGER)}
        ::lyn::db::execute {INSERT INTO n VALUES (1)}
        foreach sql {
            "DELETE FROM n" "WITH x AS (SELECT 1) DELETE FROM n" "SELECT 1; DELETE FROM n" "PRAGMA user_version = 7" "/* */ DROP TABLE n"
        } { assert_eq [dict get [_studio $t db/query [::lyn::json::encode [::lyn::json::obj sql [::lyn::json::jstr $sql]]]] status] 403 $sql }
        assert_eq [dict get [_studio $t db/query {{"sql":"SELECT 'a; DELETE' AS s FROM n"}}] count] 1
        assert_eq [dict get [_studio $t db/query {{"sql":"DELETE FROM n","allowWrite":true}}] affected] 1
        assert_eq [dict get [_studio $t db/query "\{broken"] status] 400 "broken JSON"
    }

    test_case "Studio: adds a component and a page with its table, and leaves files that exist" {
        lassign [_console_app] app t dir
        assert_eq [dict get [_studio $t ui/crud {{"model":"Song","public":true}}] status] 200
        assert_true [file exists [file join $dir ui pages songs.lynt]]
        assert_eq [dict get [_studio $t ui/crud {{"model":"Song","public":true}}] status] 409
        assert_eq [dict get [_studio $t ui/crud {{"model":"../x"}}] status] 400
        set name [dict get [lindex [::lyn::uikit::list_components] 0] name]
        assert_eq [dict get [_studio $t ui/add "{\"name\":\"$name\"}"] status] 200
        set bundle [dict get [_studio $t ui/export "{\"file\":\"$name.lynt\"}"] bundle]
        assert_eq [dict get $bundle name] $name
        assert_eq [dict get [_studio $t ui/install [::lyn::json::encode [::lyn::json::obj bundle [::lyn::json::jstr {{"schema":"lyn-ui/v1","name":"../../x","source":"proc X {} { return (<p/>) }"}}]]]] status] 400
    }

    proc _admin {t path {body ""} {method POST}} {
        set headers {X-Lyn-Admin 1 Content-Type application/json Origin http://127.0.0.1:8080}
        set r [expr {$body eq "" ? [::lyn::testing::get $t /_lyn/admin/api/$path $headers] : [::lyn::testing::request $t $method /_lyn/admin/api/$path $headers $body]}]
        return [dict merge [::lyn::json::parse_plain [dict get $r body]] [list status [dict get $r status]]]
    }
    proc _invoke {t id {given "{}"}} { return [_admin $t invoke "{\"id\":\"$id\",\"args\":$given}"] }

    proc _admin_app {} {
        clean_slate
        lassign [make_app {
            ui/pages/index.lynt {proc Home {} { return (<div permission="notes.edit">edit</div>) }}
            ui/api/admin.lynt {
namespace eval app::notes {
    variable added {}
    # @Admin(group: "Notes & More", type: "table", title: "Find notes", order: 2, columns: "id,text")
    proc find_notes {{q:string ""} {max:int 5}} {
        return [::lyn::json::from_rows [list [dict create id 1 text "$q/$max"]] {id}]
    }
    # @Admin(group: "Notes & More", type: "form", title: "Add a note", order: 1, submitLabel: "Save")
    proc add_note {text:string pinned:bool {on_date:string ""}} {
        variable added
        ::lyn::validator::validate [dict create text $text] {text required|max:10}
        lappend added $text
        return "Added $text, $pinned"
    }
    # @Admin(type: "action", title: "Boss only", ability: "boss", danger: true, confirm: "Really?")
    proc boss_only {} { return done }
    # @Server
    # @Auth
    # @Admin(title: "Guarded")
    proc guarded {} { return inside }
    # @Admin(title: "Breaks")
    proc breaks {} { error "secret path /etc/x" }
    # @Route("GET", "/api/notes/{id}")
    # @Admin(type: "detail", title: "One note")
    proc one_note {id:int} { return [::lyn::json::obj id [::lyn::json::jint $id]] }
}
}
        }] app t dir
        ::lyn::admin::group "Notes & More" table 3 "All of them"
        ::lyn::admin::register empty {group Operations title "Empty" fields {{name key options {all some}}}} ::lyntest::_empty
        ::lyn::app::enable_admin $app
        return [list $app $t $dir]
    }
    proc _empty {args req} { return [::lyn::json::obj emptied [dict get $args key]] }

    test_case "Admin: functions with @Admin are items, with groups, inputs and types as the page reads them" {
        lassign [_admin_app] app t
        set s [_admin $t schema]
        _has $s schema title prefix mode user loggedIn loginAvailable studioUrl counts groups items rbac rbacSummary
        assert_eq [dict get $s mode] dev-loopback
        foreach g [dict get $s groups] { _has $g "a group" slug name icon count description order; lappend slugs [dict get $g slug] }
        foreach it [dict get $s items] {
            _has $it "an item" id kind fn method path placeholders group groupSlug type title description icon order columns confirm danger submitLabel ability autoLoad hasUpload params discovery source
            assert_true {[dict get $it groupSlug] in $slugs} "the tab of [dict get $it id]"
            dict set byId [dict get $it id] $it
        }
        set find [dict get $byId find_notes]
        assert_eq "[dict get $find type] [dict get $find autoLoad] [dict get $find columns] [dict get $find source]" "table 1 id text ui/api/admin.lynt"
        assert_eq [dict get [lindex [dict get $find params] 1] default] 5
        set inputs [list]
        foreach p [dict get $byId add_note params] { _has $p "a field" name label input type required; lappend inputs [dict get $p input] [dict get $p required] }
        assert_eq $inputs {text 1 checkbox 1 date 0}
        assert_eq [dict get $byId one_note kind] endpoint
        assert_eq [dict get $byId one_note placeholders] id
        assert_eq [dict get $byId guarded kind] rpc
        assert_true {![dict exists $byId boss_only]} "an item whose ability the visitor lacks isn't listed"
        assert_eq [dict get $s counts total] [llength [dict get $s items]]
    }

    test_case "Admin: items run with checked inputs, their ability and their own guards; nobody else calls them" {
        lassign [_admin_app] app t
        assert_eq [dict get [lindex [dict get [_invoke $t find_notes {{"q":"tea"}}] result] 0] text] tea/5
        assert_eq [dict get [_invoke $t add_note {{"text":"milk","pinned":true}}] result] "Added milk, 1"
        set r [_invoke $t add_note {{"text":""}}]
        assert_eq "[dict get $r status] [lsort [dict keys [dict get $r data errors]]]" "422 pinned text"
        set r [_invoke $t add_note {{"text":"far too long for this","pinned":false}}]
        assert_eq "[dict get $r status] [dict keys [dict get $r data errors]]" "422 text"
        assert_eq [dict get [_invoke $t find_notes {{"max":"many"}}] status] 400 "a text for a number"
        assert_eq [dict get [_invoke $t boss_only] status] 403
        assert_eq [dict get [_invoke $t guarded] status] 401
        assert_eq [dict get [_invoke $t nope] status] 404
        assert_eq [dict get [_admin $t invoke "\{broken"] status] 400 "broken JSON"
        assert_eq [dict get [_invoke $t empty {{"key":"all"}}] result emptied] all
        set r [_invoke $t breaks]
        assert_eq [dict get $r status] 500
        assert_true {![string match *secret* $r]} "an error's text stays on the server"
        # Without # @Server there is no address for them, with it a page must call them
        foreach fn {find_notes boss_only guarded} { assert_eq [dict get [::lyn::testing::rpc $t $fn] status] 404 $fn }
        ::lyn::testing::acting_as $t {id 1 name Ann role staff}
        ::lyn::auth::define_gate boss {apply {{u args} { expr {[dict get $u name] eq "Ann"} }}}
        assert_eq [dict get [_invoke $t boss_only] result] done
        assert_eq [dict get [_invoke $t guarded] result] inside
        # A reload leaves no items behind
        set proj [dict get [::lyn::app::get $app] project]
        ::lyn::compiler::unregister_all
        assert_eq [dict keys $::lyn::admin::items] empty
    }

    test_case "Admin: a wrong @Admin or item is an error" {
        foreach {given text} {
            {groop: "x"} "has no 'groop'"  {type: "tabel"} "no type 'tabel'"  {order: "first"} "Can't read 'order'"  {title: x} "Can't read this in @Admin"  {danger: 1} "Can't read 'danger'"
        } { assert_throws { ::lyn::compiler::parse_source "# @Admin($given)\nproc f {} { return 1 }" x.lynt } $text }
        assert_throws { ::lyn::admin::register x {tittle a} cmd } "no option 'tittle'"
        assert_throws { ::lyn::admin::register x {fields {{name a placehodler b}}} cmd } "a field has no 'placehodler'"
    }

    test_case "Admin: roles, groups and permissions as the page works with them" {
        lassign [_admin_app] app t
        ::lyn::db::connect "sqlite::memory:"
        ::lyn::db::execute {CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT, email TEXT, role TEXT, password_hash TEXT)}
        ::lyn::db::execute {INSERT INTO users VALUES (7, 'Bob', 'bob@x.io', 'member', 'hash-of-bob')}
        set r [_admin $t rbac]
        _has $r rbac dbAvailable users roles groups permissions
        assert_true {![string match *hash-of-bob* $r]}
        set edit [lindex [dict get $r permissions] 0]
        assert_eq "[dict get $edit key] [dict get [lindex [dict get $edit sources] 0] file]" "notes.edit ui/pages/index.lynt"
        set role [dict get [_admin $t rbac/roles {{"name":"Editor","permissions":["notes.*"]}}] role]
        assert_eq "[dict get $role slug] [dict get $role permissionCount] [dict get $role groupCount]" "editor 1 0"
        assert_eq [dict get [_admin $t rbac/roles {{"name":"Editor"}}] status] 422 "the same name twice"
        assert_eq [dict get [_admin $t rbac/roles {{"name":""}}] status] 422
        set group [dict get [_admin $t rbac/groups "{\"name\":\"Team\",\"roleIds\":\[[dict get $role id]\],\"memberIds\":\[\"7\"\]}"] group]
        assert_eq "[dict get $group memberCount] [dict get $group effectivePermissions] [dict get $group roles]" "1 notes.* Editor"
        set who [_admin $t "rbac/inspect?userId=7&check=notes.edit"]
        assert_eq "[dict get $who check allowed] [dict get [lindex [dict get $who roles] 0] sources] [dict get $who permissions]" "1 Team notes.*"
        assert_eq [dict get [_admin $t "rbac/inspect?userId=8&check=notes.edit"] check allowed] 0
        assert_eq [dict get [_admin $t rbac/permissions {{"key":"notes.burn","category":""}}] status] 200
        assert_eq [dict get [_admin $t rbac/permissions {{"key":"a b"}}] status] 422
        assert_eq [dict get [_admin $t rbac/permissions {{"key":"notes.burn"}} DELETE] status] 200
        assert_eq [dict get [_admin $t rbac/roles "{\"id\":[dict get $role id]}" DELETE] status] 200
        assert_eq [dict get [_admin $t rbac/roles {{"id":99}} DELETE] status] 404
        assert_eq [dict get [_admin $t rbac] roles] ""
        ::lyn::db::reset
    }

    test_case "Admin: who may open the console with a gate of its own can't change roles" {
        lassign [_plain_app] app t
        ::lyn::app::enable_admin $app {requireLogin 1 ability office}
        ::lyn::auth::define_gate office {apply {{u args} { return 1 }}}
        ::lyn::testing::acting_as $t {id 2 email bob@x.io role member}
        set s [_admin $t schema]
        assert_eq "[dict get $s status] [dict get $s rbac]" "200 0"
        assert_eq [dict get [_admin $t rbac] status] 403
        assert_eq [dict get [_admin $t rbac/roles {{"name":"x","permissions":["*"]}}] status] 403
        ::lyn::testing::acting_as $t {id 1 email ann@x.io role admin}
        assert_eq [dict get [_admin $t rbac] status] 200
    }

    test_case "Help: the Tcl in the consoles names commands that exist, and its functions can be read" {
        clean_slate
        foreach f {resources/ui/admin.html resources/ui/studio.html} {
            set fh [open [file join [::lyn::root_dir] $f]]; fconfigure $fh -encoding utf-8; set text [read $fh]; close $fh
            foreach name [lsort -unique [regexp -all -inline {::lyn::[a-z_0-9]+::[a-z_0-9]+} $text]] {
                assert_true {[info commands $name] ne "" || [info exists $name]} "$f: there is no $name"
            }
            set blocks [regexp -all -inline {docCodeBlock\(`([^`]*)`\)} $text]
            foreach {_ code} $blocks {
                if {![regexp {#\s*@|return\s*\(\s*<} $code] || [regexp {(?n)^\s*::lyn|^\s*<} $code]} { continue }
                set e [_reads $code]
                assert_eq $e "" "$f: $code"
            }
        }
    }

    test_case "Hot reloading: the page finds the message on the error page, with its file and line" {
        set fh [open [file join [::lyn::root_dir] runtime hmr.js]]; fconfigure $fh -encoding utf-8; set js [read $fh]; close $fh
        assert_true {[regexp {title !== '([^']+)'} $js -> title]} "the title that hmr.js looks for"
        set body [dict get [::lyn::dev::render_error_page "ui/a.lynt:3:1: <Oops>" {path /} {}] body]
        assert_contains $body "<title>$title</title>"
        assert_contains $body "<pre>ui/a.lynt:3:1: &lt;Oops&gt;</pre>"
    }
}
