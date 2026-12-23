# tests/shop.tcl — An app with something in every section of Studio and the Admin Console, and one with nothing: what their APIs
# answer about each. The shared pages are run with these answers (test_pages.tcl).

namespace eval ::lyntest::shop {
    namespace path ::lyntest
    variable commit [string repeat a1b2c3d4 5]
    variable badge components/Feedback/StatusBadge

    variable files {
        lyn.json {{"name": "Shop", "database": "shop.sqlite"}}
        .env "APP_NAME=Shop\nLYN_APP_SECRET=0123456789abcdef0123456789abcdef\n"
        ui/pages/layout.lynt {
namespace eval app::pages {
    proc Layout {children} {
        set cart [context "cart" [jarr {}]]
        return (<main><span>{$cart.length}</span>{$children}</main>)
    }
}
}
        ui/pages/index.lynt {
namespace eval app::pages {
    proc Index {} {
        set cart [context "cart" [jarr {}]]
        return (<section><Card title="Cart" count={$cart.length}><button onClick={() => $cart = save_card("x")}>Add</button></Card></section>)
    }
}
}
        ui/components/Card.lynt {
namespace eval app::components {
    proc Card {title:string {count:int 0} children} {
        set locale [::lyn::context::get locale]
        return (<div permission="cards.view"><h2>{$title}</h2>{$children}</div>)
    }
    # @Server
    # @Auth("admin")
    # @Admin(group: "Cards", type: "action", title: "Save a card", confirm: "Sure?", danger: true)
    proc save_card {title:string {copies:int 1}} { return [string repeat $title $copies] }
}
}
        ui/api/cards.lynt {
namespace eval app::api {
    # @Route("GET", "/api/cards")
    # @Auth
    # @Admin(group: "Cards", type: "table", title: "All cards", columns: "title,n")
    proc cards {{status:string open} {page:int 1}} { return [::lyn::json::from_rows {{id 1 title One n 5} {id 2 title Two n 7}} {id n}] }
    # @Route("POST", "/api/cards/import")
    # @Admin(group: "Cards", type: "import", title: "Import cards", columns: "title,n")
    proc import_cards {csv:file {dry_run:bool false}} { return [::lyn::json::obj imported [::lyn::json::jint 0]] }
    # @Admin(group: "Reports", groupOrder: 3, type: "stats", title: "Numbers", icon: "chart")
    proc card_numbers {} { return [::lyn::json::obj cards [::lyn::json::jint 2] open [::lyn::json::jint 1]] }
}
}
        database/migrations/2026_01_01_000001_create_notes.sql "-- UP\nCREATE TABLE notes (id INTEGER PRIMARY KEY, body TEXT);\n-- DOWN\nDROP TABLE notes;\n"
    }

    # Nothing is left of another app
    proc clear {} {
        clean_slate
        ::lyn::db::reset
        ::lyn::cache::reset
        ::lyn::mesh::reset
        ::lyn::queue::reset
        ::lyn::schedule::reset
        ::lyn::mailer::reset
        ::lyn::live::reset
        ::lyn::registry::reset
        ::lyn::activity::reset
        ::lyn::outbound::mock ""
    }

    # What GitHub has: a library with one component, its demo, docs and picture; or with none
    variable listed {}
    proc github {components} {
        variable listed $components
        set ::lyn::registry::pause_ms 0
        ::lyn::outbound::mock ::lyntest::shop::_github
    }
    proc _github {method url headers body} {
        variable commit; variable badge; variable listed
        if {[string match */commits/* $url]} { return [dict create status 200 body "{\"sha\": \"$commit\"}"] }
        set files [dict create registry.json "{\"components\": \[[join $listed ,]\]}" \
            $badge/component/StatusBadge.lynt "proc StatusBadge {label:string} { return (<span>{\$label}</span>) }\n" \
            $badge/demo/Demo.lynt "# function Demo\nproc Demo {} { return (<StatusBadge label=\"Online\" />) }\n" \
            $badge/docs/README.md "# StatusBadge\n\nA **pill**.\n" $badge/faq/FAQ.md "## Why?\n\nBecause.\n"]
        if {[regexp "/$commit/(.+)\$" $url -> path] && [dict exists $files $path]} { return [dict create status 200 body [dict get $files $path]] }
        return {status 404 body {Not Found}}
    }

    proc _tester {dir} {
        set app [::lyn::app::new [dict create project [::lyn::project::new $dir] studioEnabled 1 adminEnabled 1]]
        return [list $app [::lyn::testing::tester_new $app]]
    }
    proc _js {v} { return [::lyn::json::jstr $v] }

    # {app tester folder}
    proc app {} {
        variable files; variable badge
        clear
        set dir [make_temp_dir shop]
        foreach {path text} $files { put_file $dir $path $text }
        ::lyn::env::load $dir/.env
        foreach {app t} [_tester $dir] break
        ::lyn::db::execute {CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT, email TEXT, role TEXT, password TEXT)}
        foreach {id name role} {1 Ada admin 2 Bob editor 3 Cy viewer} {
            ::lyn::db::execute {INSERT INTO users (id, name, email, role, password) VALUES (?, ?, ?, ?, 'x')} [list $id $name [string tolower $name]@example.com $role]
        }
        ::lyn::mesh::service billing http://127.0.0.1:9
        ::lyn::context::set_val locale en
        ::lyn::admin::group Cards tasks 1 "Every card"
        ::lyn::admin::register rebuild {group Maintenance title "Rebuild the index"} ::lyntest::_yes
        ::lyn::cache::put cards.all {1 2} 60
        ::lyn::cache::put cards.kept 1
        ::lyn::app::use $app ::lyn::middleware::request_id_mw

        # A job that waits, one that failed, one that says how far it is
        ::lyn::queue::register fails ::lyntest::shop::_fails
        ::lyn::queue::register counts ::lyntest::shop::_counts
        ::lyn::queue::register waits ::lyntest::_yes
        ::lyn::queue::dispatch fails {n 1}
        ::lyn::queue::dispatch counts {n 2}
        ::lyn::queue::work
        ::lyn::queue::dispatch waits {n 3} default 3600

        # Roles, a group and a permission of its own
        ::lyn::permissions::define cards.print "Print cards" Cards "On paper" 1
        set role [::lyn::permissions::create_role Editors "" "Who edit" {cards.view cards.print}]
        ::lyn::permissions::create_group Desk "" "The desk" [list [dict get $role id]] 2

        # Events, tasks that ran, failed and can't run, and mail of every kind
        ::lyn::live::reset
        catch {::lyn::db::execute {DELETE FROM _lyn_live_events}}
        ::lyn::live::channel orders ::lyntest::_yes
        ::lyn::live::channel "orders:{id}" ::lyntest::_yes
        ::lyn::live::publish orders change [::lyn::json::obj id [::lyn::json::jint 1] note [_js "</script>"]]
        ::lyn::live::publish job:17 finished
        ::lyn::activity::start [dict get [dict get [::lyn::app::get $app] project] cacheDir]
        ::lyn::schedule::call clean-up "0 3 * * *" ::lyntest::_yes "Old <files> go"
        ::lyn::schedule::call report "0 0 31 2 *" ::lyntest::shop::_no_space
        # (`call` doesn't take what isn't a time: as if an older app had stored it)
        lappend ::lyn::schedule::tasks [dict create name odd expression "not a cron" description "" cmd ::lyntest::_yes]
        set keys [::lyn::activity::task_keys [::lyn::schedule::list_tasks]]
        foreach i {0 1} { ::lyn::schedule::run_now [lindex [::lyn::schedule::list_tasks] $i] [lindex $keys $i] }
        ::lyn::mailer::use_log $dir/mail.log
        ::lyn::mailer::send {from "Shop <shop@example.com>" to {"Ann <ann@example.com>" bob@example.com} subject "Your order" text "It is on its way"
            html {<h1>Hello</h1><p><a href="https://shop.example/reset?token=abc">Choose a new password</a></p>}}
        ::lyn::mailer::use_smtp mail.example.com 25
        set was [info body ::lyn::mailer::_send_smtp]
        proc ::lyn::mailer::_send_smtp {msg mime} { error {smtp://app:S3cr/et@1@mail.example.com doesn't answer} }
        catch {::lyn::mailer::send {from shop@example.com to eve@example.com subject "" text Hi}}
        proc ::lyn::mailer::_send_smtp {msg mime} $was

        # Requests for the profiler: a page, a server function and one that fails
        ::lyn::testing::get $t /?q=1
        ::lyn::testing::rpc $t save_card [list [_js x]]
        ::lyn::testing::get $t /api/cards

        github [list [::lyn::json::encode [::lyn::json::obj name [_js StatusBadge] version [_js 1.1.0] category [_js Feedback] author [_js "Jane Dev"] website [_js https://janedev.example] \
            contributedAt [_js 2026-12-10] description [_js "A small pill"] tags [::lyn::json::jarr [list [_js badge] [_js status]]] image [_js $badge/preview.png] \
            file [_js $badge/component/StatusBadge.lynt] demo [_js $badge/demo/Demo.lynt] docs [_js $badge/docs/README.md] faq [_js $badge/faq/FAQ.md]]]]
        return [list $app $t $dir]
    }
    proc _fails {payload job} { error "No paper" }
    proc _counts {payload job} { ::lyn::queue::update_progress [dict get $job id] running 50 Half }
    proc _no_space {} { error "No space left" }

    # The typed answer of an action, which must be fine
    proc _ask {t side action {body ""}} {
        set headers [dict create Sec-Fetch-Site same-origin Origin http://127.0.0.1:8080 Content-Type application/json [dict get {studio X-Lyn-Studio admin X-Lyn-Admin} $side] 1]
        set res [::lyn::testing::request $t [expr {$body eq "" ? "GET" : "POST"}] /_lyn/$side/api/$action $headers $body]
        if {[dict get $res status] != 200} { error "$side $action: [dict get $res status] [body_text $res]" }
        return [typed_body $res]
    }

    # Every answer the pages read, by the address they ask: {studio {action answer …} admin {…}}
    proc answers {} {
        variable badge; variable commit
        foreach {app t dir} [app] break
        set studio [dict create]
        foreach action {overview routes services middlewares impersonation db/connections db/tables db/rows?table=users&page=1 migrations queue live schedules mail cache
            ui/catalog ui/remote?repo=lynjsx/php-components&branch=main} { dict set studio $action [_ask $t studio $action] }
        foreach m [::lyn::json::jval [::lyn::json::jget [dict get $studio mail] messages]] {
            set action mail/message?id=[::lyn::json::jget_str $m id]
            dict set studio $action [_ask $t studio $action]
        }
        # With a file that doesn't compile and one that uses a component there isn't
        put_file $dir ui/components/Broken.lynt "proc Broken {} {\n    return (<div>)\n}\n"
        put_file $dir ui/components/Lost.lynt "proc Lost {} { return (<Missing title=\"x\" />) }\n"
        foreach action {graph diagnostics} { dict set studio $action [_ask $t studio $action] }
        file delete $dir/ui/components/Broken.lynt $dir/ui/components/Lost.lynt
        foreach file {component/StatusBadge.lynt demo/Demo.lynt docs/README.md faq/FAQ.md} {
            set action ui/remote/preview?file=$badge/$file&repo=lynjsx/php-components&branch=$commit
            dict set studio $action [_ask $t studio $action]
        }
        dict set studio profiler [_ask $t studio profiler]
        set admin [dict create dev-login [_ask $t admin dev-login {{"id":"1"}}]]
        foreach action {schema docs rbac rbac/inspect?userId=2&check=cards.view} { dict set admin $action [_ask $t admin $action] }
        clear
        file delete -force $dir
        return [dict create studio $studio admin $admin]
    }

    # What an app with nothing in it answers: no pages, .env, jobs, mail or panels, and no database, or an empty one. {answers tester folder}
    proc nothing {database} {
        clear
        set dir [make_temp_dir empty]
        put_file $dir lyn.json [expr {$database eq "" ? "{\"name\": \"Empty\"}" : "{\"name\": \"Empty\", \"database\": \"$database\"}"}]
        if {$database ne ""} { put_file $dir $database "" }
        github {}
        foreach {app t} [_tester $dir] break
        set out [dict create]
        foreach {side actions} {
            studio {overview routes graph services middlewares impersonation db/connections db/tables migrations queue live schedules mail cache profiler ui/catalog diagnostics
                ui/remote?repo=lynjsx/php-components&branch=main}
            admin {schema docs rbac}
        } { foreach action $actions { dict set out $side $action [_ask $t $side $action] } }
        return [list $out $t $dir]
    }
}
