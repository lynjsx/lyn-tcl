# tests/test_demos_parity.tcl — Full E2E + Real Node.js BrowserSession Tests for All 4 Showcase Apps (site, kanban, roster, coop), Studio & Admin

namespace eval ::lyntest {
    variable _root [::lyn::root_dir]

    test_case "Demo 1 (Tea Shop / examples/site): routes, 0-byte static, redirects, CSS & real Node.js BrowserSession" {
        variable _root
        set proj [::lyn::project::new [file join $_root examples site]]
        set appId [::lyn::app::new [dict create project $proj]]
        set t [::lyn::testing::tester_new $appId]

        set rHome [::lyn::testing::get $t "/"]
        ::lyn::testing::assert_ok $rHome
        ::lyn::testing::assert_see $rHome "Welcome"
        ::lyn::testing::assert_see $rHome "/site.css"

        set rAbout [::lyn::testing::get $t "/about"]
        ::lyn::testing::assert_ok $rAbout
        ::lyn::testing::assert_see $rAbout "ships no JavaScript of its own"
        ::lyn::testing::assert_dont_see $rAbout "SiteAbout"

        set rProds [::lyn::testing::get $t "/products?q=tea"]
        ::lyn::testing::assert_ok $rProds
        ::lyn::testing::assert_see $rProds "Green tea"
        ::lyn::testing::assert_see $rProds "Black tea"

        set rRedir [::lyn::testing::get $t "/products/tea"]
        ::lyn::testing::assert_redirect $rRedir "/products/green-tea"

        set r404 [::lyn::testing::get $t "/products/nonexistent-sku"]
        ::lyn::testing::assert_status $r404 404

        set rCss [::lyn::testing::get $t "/site.css"]
        ::lyn::testing::assert_ok $rCss
        ::lyn::testing::assert_see $rCss ".site"

        set bres [::lyn::testing::browser_run $t "/products/green-tea" [list \
            [dict create op assertSee text "Green tea"] \
            [dict create op assertSee text "Cart: 0"] \
            [dict create op clickText text "Dark"] \
            [dict create op assertSee text "Light"] \
            [dict create op clickText text "+"] \
            [dict create op clickText text "Add to cart"] \
            [dict create op assertSee text "Cart: 2"] \
            [dict create op assertSee text "2 in your cart"] \
        ]]
        assert_contains [dict get $bres bodyText] "Cart: 2"
    }

    test_case "Demo 2 (SprintFlow / examples/kanban): 6 pages, 26 tasks, upload, RPCs, Studio, 13-panel Admin + RBAC & Node.js BrowserSession" {
        variable _root
        set tmpd [make_temp_dir demo_kanban]
        ::lyn::env::reset
        ::lyn::env::set_var APP_ENV development
        ::lyn::env::set_var KANBAN_DATA_DIR $tmpd
        ::lyn::session::reset
        ::lyn::auth::reset
        ::lyn::admin::reset

        set proj [::lyn::project::new [file join $_root examples kanban]]
        set appId [::lyn::app::new [dict create project $proj studioEnabled 1 adminEnabled 1]]
        set t [::lyn::testing::tester_new $appId]

        ::lyn::testing::assert_ok [::lyn::testing::rpc $t sign_in_user [list [::lyn::json::jstr maya@sprintflow.io] [::lyn::json::jstr demo1234]]]
        foreach p {/ /sprints /team /insights /login /style.css /_lyn/lyn.js} {
            ::lyn::testing::assert_ok [::lyn::testing::get $t $p] "kanban GET $p"
        }

        set rHealth [::lyn::testing::get $t "/api/health"]
        ::lyn::testing::assert_ok $rHealth
        ::lyn::testing::assert_see $rHealth "\"app\":\"SprintFlow\""
        ::lyn::testing::assert_see $rHealth "\"tasks\":26"
        ::lyn::testing::assert_see $rHealth "\"projects\":3"
        ::lyn::testing::assert_see $rHealth "\"users\":6"

        set rBoard [::lyn::testing::rpc $t load_kanban_board [list [::lyn::json::jstr SFL]]]
        ::lyn::testing::assert_ok $rBoard
        ::lyn::testing::assert_see $rBoard "SFL-108"

        set bJson [::lyn::json::parse_plain [dict get $rBoard body]]
        set projId [dict get [dict get [dict get $bJson result] project] id]
        set firstColId [dict get [lindex [dict get [dict get $bJson result] columns] 0] id]
        set rCreate [::lyn::testing::rpc $t quick_create_task [list [::lyn::json::jint $projId] [::lyn::json::jint $firstColId] [::lyn::json::jstr "Ship Tcl 8.5 Kanban"]]]
        ::lyn::testing::assert_ok $rCreate
        ::lyn::testing::assert_see [::lyn::testing::get $t "/api/health"] "\"tasks\":27"

        set f [::lyn::upload::new file spec.txt text/plain "SprintFlow attachment body"]
        set rUp [::lyn::testing::upload $t "/api/tasks/1/attachments" [list $f]]
        ::lyn::testing::assert_status $rUp 201 "kanban multipart upload"
        set upData [::lyn::json::parse_plain [dict get $rUp body]]
        set rDl [::lyn::testing::get $t [dict get $upData download_url]]
        ::lyn::testing::assert_ok $rDl "kanban attachment download"
        ::lyn::testing::assert_see $rDl "SprintFlow attachment body"

        ::lyn::testing::assert_ok [::lyn::testing::get $t "/_lyn/studio"]
        ::lyn::testing::assert_ok [::lyn::testing::get $t "/_lyn/studio/api/overview"]
        set rStRoutes [::lyn::testing::get $t "/_lyn/studio/api/routes"]
        ::lyn::testing::assert_ok $rStRoutes
        ::lyn::testing::assert_see $rStRoutes "/sprints"
        ::lyn::testing::assert_see $rStRoutes "load_kanban_board"

        ::lyn::testing::assert_ok [::lyn::testing::post_json $t "/_lyn/admin/api/dev-login" [::lyn::json::obj id [::lyn::json::jint [dict get [lindex [::lyn::db::query {SELECT id FROM users WHERE email = 'maya@sprintflow.io'}] 0] id]]] {X-Lyn-Admin 1}]
        ::lyn::testing::assert_ok [::lyn::testing::get $t "/_lyn/admin"]
        ::lyn::testing::assert_status [::lyn::testing::get $t "/_lyn/admin/api/schema"] 403 "Admin API requires X-Lyn-Admin: 1"
        set rSchema [::lyn::testing::get $t "/_lyn/admin/api/schema" {X-Lyn-Admin 1}]
        ::lyn::testing::assert_ok $rSchema
        ::lyn::testing::assert_see $rSchema "Workspace Health"
        ::lyn::testing::assert_see $rSchema "Bulk Import Tasks (CSV)"
        # All 13 panels run: the console's page calls endpoints at their address, the functions here
        set hdr {X-Lyn-Admin 1 Content-Type application/json}
        set panels [dict get [::lyn::json::parse_plain [dict get $rSchema body]] items]
        assert_eq [llength $panels] 13
        set ids [dict create]
        foreach p $panels {
            set id [dict get $p id]
            dict set ids [dict get $p fn] $id
            if {[dict get $p kind] eq "endpoint"} { ::lyn::testing::assert_ok [::lyn::testing::get $t [dict get $p path]]; continue }
            if {![dict get $p autoLoad]} { continue }
            set r [::lyn::testing::post $t /_lyn/admin/api/invoke "{\"id\":\"$id\",\"args\":{}}" $hdr]
            ::lyn::testing::assert_ok $r
            assert_true {[llength [dict get [::lyn::json::parse_plain [dict get $r body]] result]] > 0} "$id shows something"
        }
        foreach {id given expected} {
            admin_import_tasks {{"csv":"title,priority\nFirst import,high\nX,low\nSecond import,\n"}} {imported 2}
            admin_import_users {{"csv":"name,email\nZoe Park,zoe@sprintflow.io\nNo Mail,nope\nMaya again,maya@sprintflow.io"}} {imported 1}
            admin_update_user_role {{"userId":6,"role":"lead"}} {is now lead}
            admin_update_user_role {{"userId":6,"role":"king"}} {role}
            admin_invite_member {{"name":"Ola Berg","email":"ola@sprintflow.io"}} {password}
            admin_run_overdue_audit {{}} {past due date}
            admin_prune_live_events {{}} {pruned}
        } {
            set r [::lyn::testing::post $t /_lyn/admin/api/invoke "{\"id\":\"[dict get $ids $id]\",\"args\":$given}" $hdr]
            assert_contains [::lyn::json::parse_plain [dict get $r body]] $expected $id
        }
        assert_eq [::lyn::db::qb_count [::lyn::db::qb users]] 8
        set rRbac [::lyn::testing::get $t "/_lyn/admin/api/rbac" {X-Lyn-Admin 1}]
        ::lyn::testing::assert_ok $rRbac
        ::lyn::testing::assert_see $rRbac "board.manage_columns"

        # Verify live() serialization emits "rpc" (not "fn") and live events emit null payload (regression: DnD must never wipe board/sprints)
        set rIdxHtml [::lyn::testing::get $t "/"]
        ::lyn::testing::assert_see $rIdxHtml "\"rpc\":\"load_kanban_board\""
        ::lyn::testing::assert_dont_see $rIdxHtml "\"fn\":\"load_kanban_board\""
        set rSprHtml [::lyn::testing::get $t "/sprints"]
        ::lyn::testing::assert_see $rSprHtml "\"rpc\":\"load_sprints_overview\""

        # Simulate drag-and-drop on board & sprint assignment, then verify /_lyn/live returns payload:null and sprints remain visible
        ::lyn::testing::assert_ok [::lyn::testing::rpc $t move_kanban_task [list [::lyn::json::jint 1] [::lyn::json::jint $firstColId] [::lyn::json::jint 0]]]
        ::lyn::testing::assert_ok [::lyn::testing::rpc $t assign_task_sprint [list [::lyn::json::jint 1] [::lyn::json::jint 2]]]
        set rLive [::lyn::testing::get $t "/_lyn/live?channels=tasks,sprints&since=0"]
        ::lyn::testing::assert_ok $rLive
        ::lyn::testing::assert_see $rLive "\"payload\":null"
        set rSprAfter [::lyn::testing::rpc $t load_sprints_overview [list [::lyn::json::jstr SFL]]]
        ::lyn::testing::assert_ok $rSprAfter
        ::lyn::testing::assert_see $rSprAfter "Sprint 14"

        set bres [::lyn::testing::browser_run $t "/" [list \
            [dict create op assertSee text "SprintFlow Core"] \
            [dict create op assertSee text "SFL-108"] \
            [dict create op clickText text "Dark"] \
            [dict create op assertSee text "Light"] \
        ] [list "/api/projects/metrics?project=SFL"]]
        assert_contains [dict get $bres bodyText] "SFL-108"

        set bSpr [::lyn::testing::browser_run $t "/sprints" [list \
            [dict create op assertSee text "Sprints & Backlog"] \
            [dict create op assertSee text "Sprint 14"] \
            [dict create op assertSee text "Product Backlog"] \
        ]]
        assert_contains [dict get $bSpr bodyText] "Sprint 14"

        file delete -force $tmpd
    }

    test_case "Demo 3 (ShiftGrid / examples/roster): 6 pages, 12 staff, 46 shifts, compliance engine, payroll CSV owner isolation & BrowserSession" {
        variable _root
        set tmpd [make_temp_dir demo_roster]
        ::lyn::env::reset
        ::lyn::env::set_var APP_ENV development
        ::lyn::env::set_var ROSTER_DATA_DIR $tmpd
        ::lyn::session::reset
        ::lyn::auth::reset
        ::lyn::admin::reset

        set proj [::lyn::project::new [file join $_root examples roster]]
        set appId [::lyn::app::new [dict create project $proj studioEnabled 1 adminEnabled 1]]
        set t [::lyn::testing::tester_new $appId]

        ::lyn::testing::assert_ok [::lyn::testing::rpc $t sign_in_employee [list [::lyn::json::jstr elena@shiftgrid.io] [::lyn::json::jstr demo1234]]]
        foreach p {/ /requests /staff /analytics /login /style.css /api/holidays /api/roster/forecast} {
            ::lyn::testing::assert_ok [::lyn::testing::get $t $p] "roster GET $p"
        }

        set rHealth [::lyn::testing::get $t "/api/health"]
        ::lyn::testing::assert_ok $rHealth
        ::lyn::testing::assert_see $rHealth "\"app\":\"ShiftGrid\""
        ::lyn::testing::assert_see $rHealth "\"employees\":12"
        ::lyn::testing::assert_see $rHealth "\"shifts\":46"

        set mon [::app::roster::_monday_of ""]
        set rConf [::lyn::testing::rpc $t preview_shift_conflicts [list \
            [::lyn::json::jint 1] [::lyn::json::jstr $mon] [::lyn::json::jstr "08:00"] [::lyn::json::jstr "14:00"] [::lyn::json::jint 30] [::lyn::json::jint 0]]]
        ::lyn::testing::assert_ok $rConf
        ::lyn::testing::assert_see $rConf "\"ok\":false"
        ::lyn::testing::assert_see $rConf "Overlaps"

        set rExp [::lyn::testing::rpc $t dispatch_payroll_export [list [::lyn::json::jstr $mon]]]
        ::lyn::testing::assert_ok $rExp
        set expParsed [::lyn::json::parse_plain [dict get $rExp body]]
        set jid [dict get [dict get $expParsed result] jobId]
        set rCsv [::lyn::testing::get $t "/api/payroll/${jid}/download"]
        ::lyn::testing::assert_ok $rCsv "Owner downloads payroll CSV"
        ::lyn::testing::assert_see $rCsv "Elena Vance"

        ::lyn::testing::assert_ok [::lyn::testing::rpc $t switch_persona [list [::lyn::json::jint 3]]]
        ::lyn::testing::assert_status [::lyn::testing::get $t "/api/payroll/${jid}/download"] 404 "Non-owner gets 404"
        ::lyn::testing::assert_ok [::lyn::testing::rpc $t switch_persona [list [::lyn::json::jint 1]]]

        set bres [::lyn::testing::browser_run $t "/" [list \
            [dict create op assertSee text "ShiftGrid"] \
            [dict create op assertSee text "Elena Vance"] \
            [dict create op clickText text "Coverage"] \
            [dict create op assertSee text "Daily Staffing Coverage vs Target"] \
        ]]
        assert_contains [dict get $bres bodyText] "Daily Staffing Coverage vs Target"

        file delete -force $tmpd
    }

    test_case "Demo 4 (BayaniCoop / examples/coop): all 14 pages, 7 v1 REST/CSV endpoints, 33 RPCs & real Node.js BrowserSession" {
        variable _root
        set tmpd [make_temp_dir demo_coop]
        ::lyn::env::reset
        ::lyn::env::set_var APP_ENV development
        ::lyn::env::set_var COOP_DATA_DIR $tmpd
        ::lyn::session::reset
        ::lyn::auth::reset
        ::lyn::admin::reset

        set proj [::lyn::project::new [file join $_root examples coop]]
        set appId [::lyn::app::new [dict create project $proj studioEnabled 1 adminEnabled 1]]
        set t [::lyn::testing::tester_new $appId]

        ::lyn::testing::assert_ok [::lyn::testing::rpc $t signIn [list [::lyn::json::jstr elena@coop.local] [::lyn::json::jstr coop1234]]]
        foreach p {/ /balances /savings /loans /appliances /store /raffles /approvals /employees /board /petty-cash /login /signup /pending /style.css /favicon.svg} {
            ::lyn::testing::assert_ok [::lyn::testing::get $t $p] "coop GET $p"
        }

        ::lyn::testing::assert_see [::lyn::testing::assert_ok [::lyn::testing::get $t "/api/v1/health"]] "bayanicoop-api"
        ::lyn::testing::assert_see [::lyn::testing::assert_ok [::lyn::testing::get $t "/api/v1/summary"]] "BayaniCoop"
        ::lyn::testing::assert_see [::lyn::testing::assert_ok [::lyn::testing::get $t "/api/v1/loan-configs"]] "REG"
        ::lyn::testing::assert_see [::lyn::testing::assert_ok [::lyn::testing::get $t "/api/v1/loan-quote?configId=1&principal=30000&termMonths=12"]] "monthlyPayment"
        ::lyn::testing::assert_see [::lyn::testing::assert_ok [::lyn::testing::get $t "/api/v1/store/products"]] "FrostFree Inverter Refrigerator"
        ::lyn::testing::assert_see [::lyn::testing::assert_ok [::lyn::testing::get $t "/api/v1/raffles"]] "RAF-2026-ANNIV"
        ::lyn::testing::assert_see [::lyn::testing::assert_ok [::lyn::testing::get $t "/export/ledger.csv"]] "Elena Santos"

        set rDep [::lyn::testing::rpc $t savingsDeposit [list [::lyn::json::jstr regular_savings] [::lyn::json::jdouble 1500.0]]]
        ::lyn::testing::assert_ok $rDep
        ::lyn::testing::assert_see $rDep "66000"

        set rQuote [::lyn::testing::rpc $t loansQuote [list [::lyn::json::jint 1] [::lyn::json::jdouble 25000.0] [::lyn::json::jint 12]]]
        ::lyn::testing::assert_ok $rQuote
        ::lyn::testing::assert_see $rQuote "monthlyPayment"

        set rTkt [::lyn::testing::rpc $t submitRaffleTickets [list [::lyn::json::jint 1] [::lyn::json::jint 2]]]
        ::lyn::testing::assert_ok $rTkt
        ::lyn::testing::assert_see $rTkt "\"purchased\":2"

        set bres [::lyn::testing::browser_run $t "/" [list \
            [dict create op assertSee text "Cooperative Dashboard"] \
            [dict create op assertSee text "Elena Santos"] \
            [dict create op assertSee text "Co-Maker Guarantee Requests"] \
            [dict create op assertSee text "Open Board Resolutions"] \
        ]]
        assert_contains [dict get $bres bodyText] "BayaniCoop"

        file delete -force $tmpd
    }

    test_case "Architecture guard: no demos under lib/, zero hand-written UI JS, JSON HMR & live cursor resilience" {
        variable _root
        assert_eq [file exists [file join $_root lib lyn demos]] 0 "lib/lyn/demos must not exist"
        set handJs [list]
        foreach base {lib examples} {
            set q [list [file join $_root $base]]
            while {[llength $q] > 0} {
                set cur [lindex $q 0]; set q [lrange $q 1 end]
                foreach e [glob -nocomplain -directory $cur *] {
                    if {[file isdirectory $e]} {
                        if {[file tail $e] ni {.lyn-cache data node_modules}} { lappend q $e }
                    } elseif {[string match "*.js" $e]} {
                        lappend handJs $e
                    }
                }
            }
        }
        assert_eq [llength $handJs] 0 "Zero hand-written UI JS files under lib/ or examples/: $handJs"

        # Verify JSON HMR fingerprint response on dev app
        set tmpd [make_temp_dir hmr_check]
        ::lyn::env::reset
        ::lyn::env::set_var APP_ENV development
        ::lyn::env::set_var KANBAN_DATA_DIR $tmpd
        ::lyn::session::reset
        ::lyn::auth::reset
        set proj [::lyn::project::new [file join $_root examples kanban]]
        set appId [::lyn::app::new [dict create project $proj]]
        ::lyn::app::hot $appId
        set t [::lyn::testing::tester_new $appId]

        set rHmr [::lyn::testing::get $t "/_lyn/hmr"]
        ::lyn::testing::assert_ok $rHmr
        ::lyn::testing::assert_see $rHmr "\"code\":"
        ::lyn::testing::assert_see $rHmr "\"css\":"

        # Seed legacy payload="{}" live event and verify page still initializes cursor past it & uses rpc
        ::lyn::db::execute {INSERT INTO _lyn_live_events (channel, event, payload, created_at) VALUES ('tasks', 'update', '{}', 1)}
        ::lyn::testing::assert_ok [::lyn::testing::rpc $t switch_user [list [::lyn::json::jint 1]]]
        set rIdx [::lyn::testing::get $t "/"]
        ::lyn::testing::assert_ok $rIdx
        ::lyn::testing::assert_see $rIdx "\"rpc\":\"load_kanban_board\""
        ::lyn::testing::assert_see $rIdx "\"cursor\":"
        file delete -force $tmpd
    }
}
