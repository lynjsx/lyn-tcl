# SprintFlow: the database, the roles, the jobs and the REST endpoints. The server functions are in ui/actions/kanban_actions.lynt.

namespace eval ::app::kanban {
    variable data_dir ""

    proc boot {appId projectDir} {
        # Behind a web server of your own: TRUSTED_PROXIES=127.0.0.1 in the environment
        set proxies [split [string map {, " "} [::lyn::env::get TRUSTED_PROXIES ""]]]
        if {[llength $proxies]} { ::lyn::app::use $appId [list ::lyn::middleware::trusted_proxies_mw $proxies] }
        variable data_dir
        # The database is the one of lyn.json, and files go to storage/. KANBAN_DATA_DIR puts both in another folder
        set d [::lyn::env::get KANBAN_DATA_DIR ""]
        set data_dir [expr {$d ne "" ? $d : [file join $projectDir storage]}]
        set storageDir [file join $data_dir [expr {$d ne "" ? "storage" : "files"}]]
        file mkdir $storageDir

        if {$d ne ""} { ::lyn::db::connect "sqlite:[file join $d kanban.sqlite]" }
        _migrate_and_seed

        ::lyn::storage::register_local local $storageDir "/storage"
        ::lyn::mailer::use_log [file join $data_dir mail.log]
        ::lyn::mailer::default_from "digest@sprintflow.io" "SprintFlow Digest"

        _configure_auth_rbac
        _configure_live_queue_schedule

        set proj [dict get [::lyn::app::get $appId] project]
        if {$proj ne ""} {
            set tbl [dict get $proj routes]
            dict set tbl navigationMode "spa"
            _register_endpoints_and_admin tbl
            dict set proj routes $tbl
            ::lyn::project::refresh proj 1
            ::lyn::app::set_field $appId project $proj
            ::lyn::app::set_routes $appId [dict get $proj routes]
        } else {
            set tbl [::lyn::routing::new_table]
            dict set tbl navigationMode "spa"
            _register_endpoints_and_admin tbl
            ::lyn::app::set_routes $appId $tbl
        }
    }

    proc _migrate_and_seed {} {
        ::lyn::db::execute {CREATE TABLE IF NOT EXISTS users (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, email TEXT NOT NULL UNIQUE, password_hash TEXT NOT NULL, role TEXT NOT NULL DEFAULT 'member', title TEXT NOT NULL DEFAULT 'Engineer', avatar_color TEXT NOT NULL DEFAULT '#6366f1', capacity_pts INTEGER NOT NULL DEFAULT 20)}
        ::lyn::db::execute {CREATE TABLE IF NOT EXISTS projects (id INTEGER PRIMARY KEY AUTOINCREMENT, code TEXT NOT NULL UNIQUE, name TEXT NOT NULL, description TEXT NOT NULL DEFAULT '', color TEXT NOT NULL DEFAULT '#6366f1', lead_id INTEGER NULL, next_seq INTEGER NOT NULL DEFAULT 101, created_at INTEGER NOT NULL)}
        ::lyn::db::execute {CREATE TABLE IF NOT EXISTS columns (id INTEGER PRIMARY KEY AUTOINCREMENT, project_id INTEGER NOT NULL, slug TEXT NOT NULL, name TEXT NOT NULL, color TEXT NOT NULL DEFAULT '#64748b', wip_limit INTEGER NOT NULL DEFAULT 0, position INTEGER NOT NULL DEFAULT 0, is_done INTEGER NOT NULL DEFAULT 0)}
        ::lyn::db::execute {CREATE TABLE IF NOT EXISTS sprints (id INTEGER PRIMARY KEY AUTOINCREMENT, project_id INTEGER NOT NULL, name TEXT NOT NULL, goal TEXT NOT NULL DEFAULT '', start_date TEXT NOT NULL, end_date TEXT NOT NULL, status TEXT NOT NULL DEFAULT 'planned')}
        ::lyn::db::execute {CREATE TABLE IF NOT EXISTS tasks (id INTEGER PRIMARY KEY AUTOINCREMENT, project_id INTEGER NOT NULL, column_id INTEGER NOT NULL, sprint_id INTEGER NULL, code TEXT NOT NULL UNIQUE, title TEXT NOT NULL, description TEXT NOT NULL DEFAULT '', priority TEXT NOT NULL DEFAULT 'medium', type TEXT NOT NULL DEFAULT 'feature', story_points INTEGER NOT NULL DEFAULT 3, assignee_id INTEGER NULL, reporter_id INTEGER NULL, due_date TEXT NULL, labels TEXT NOT NULL DEFAULT '', position INTEGER NOT NULL DEFAULT 0, checklist_json TEXT NOT NULL DEFAULT '[]', created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL)}
        ::lyn::db::execute {CREATE TABLE IF NOT EXISTS task_comments (id INTEGER PRIMARY KEY AUTOINCREMENT, task_id INTEGER NOT NULL, user_id INTEGER NOT NULL, body TEXT NOT NULL, created_at INTEGER NOT NULL)}
        ::lyn::db::execute {CREATE TABLE IF NOT EXISTS task_attachments (id INTEGER PRIMARY KEY AUTOINCREMENT, task_id INTEGER NOT NULL, user_id INTEGER NOT NULL, file_name TEXT NOT NULL, storage_path TEXT NOT NULL, mime_type TEXT NOT NULL, size_bytes INTEGER NOT NULL DEFAULT 0, created_at INTEGER NOT NULL)}
        ::lyn::db::execute {CREATE TABLE IF NOT EXISTS activities (id INTEGER PRIMARY KEY AUTOINCREMENT, project_id INTEGER NOT NULL, task_id INTEGER NULL, actor_name TEXT NOT NULL, action TEXT NOT NULL, summary TEXT NOT NULL, created_at INTEGER NOT NULL)}
        ::lyn::queue::ensure_tables
        ::lyn::permissions::ensure_tables

        if {[::lyn::db::qb_count [::lyn::db::qb users]] > 0} { return }
        set now [clock seconds]
        set pwHash [::lyn::auth::hash "demo1234"]

        set uIds [list]
        foreach u {
            {"Maya Lin" "maya@sprintflow.io" admin "VP of Engineering" "#6366f1" 18}
            {"Jordan Cruz" "jordan@sprintflow.io" lead "Staff Backend Eng" "#0ea5e9" 24}
            {"Aisha Patel" "aisha@sprintflow.io" lead "Design Systems Lead" "#ec4899" 20}
            {"Lucas Meyer" "lucas@sprintflow.io" member "Full-Stack Engineer" "#10b981" 22}
            {"Nadia Kim" "nadia@sprintflow.io" member "Platform & SRE" "#f59e0b" 20}
            {"Rafael Silva" "rafael@sprintflow.io" member "QA & Automation" "#8b5cf6" 16}
        } {
            lappend uIds [::lyn::db::insert_get_id {INSERT INTO users (name, email, password_hash, role, title, avatar_color, capacity_pts) VALUES (?, ?, ?, ?, ?, ?, ?)} [list [lindex $u 0] [lindex $u 1] $pwHash [lindex $u 2] [lindex $u 3] [lindex $u 4] [lindex $u 5]]]
        }
        foreach {maya jordan aisha lucas nadia rafael} $uIds {}

        set sflId [::lyn::db::insert_get_id {INSERT INTO projects (code, name, description, color, lead_id, next_seq, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)} [list SFL "SprintFlow Core" "Core web platform, Kanban board, realtime sync, and billing workflows." "#6366f1" $maya 117 [expr {$now - 30*86400}]]]
        set apiId [::lyn::db::insert_get_id {INSERT INTO projects (code, name, description, color, lead_id, next_seq, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)} [list API "Realtime API & Edge" "High-throughput Redis/Mercure pub-sub gateway, OAuth PKCE, and webhook workers." "#0ea5e9" $jordan 209 [expr {$now - 20*86400}]]]
        set mobId [::lyn::db::insert_get_id {INSERT INTO projects (code, name, description, color, lead_id, next_seq, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)} [list MOB "Mobile Companion" "Offline-first PWA, push notifications, and quick sprint triage." "#10b981" $aisha 305 [expr {$now - 10*86400}]]]

        set colsByProj [dict create]
        foreach pid [list $sflId $apiId $mobId] {
            set cmap [dict create]
            foreach c {{backlog Backlog "#64748b" 0 10 0} {todo Ready "#3b82f6" 5 20 0} {in_progress "In Progress" "#f59e0b" 3 30 0} {review "In Review" "#8b5cf6" 3 40 0} {done Done "#10b981" 0 50 1}} {
                set cid [::lyn::db::insert_get_id {INSERT INTO columns (project_id, slug, name, color, wip_limit, position, is_done) VALUES (?, ?, ?, ?, ?, ?, ?)} [list $pid [lindex $c 0] [lindex $c 1] [lindex $c 2] [lindex $c 3] [lindex $c 4] [lindex $c 5]]]
                dict set cmap [lindex $c 0] $cid
            }
            dict set colsByProj $pid $cmap
        }

        set sp13 [::lyn::db::insert_get_id {INSERT INTO sprints (project_id, name, goal, start_date, end_date, status) VALUES (?, ?, ?, ?, ?, ?)} [list $sflId "Sprint 13 · Foundations" "Ship auth, migrations, and dark theme" [::lyn::util::date_add_days -21] [::lyn::util::date_add_days -8] completed]]
        set sp14 [::lyn::db::insert_get_id {INSERT INTO sprints (project_id, name, goal, start_date, end_date, status) VALUES (?, ?, ?, ?, ?, ?)} [list $sflId "Sprint 14 · Drag-and-Drop v1" "Zero-JS Kanban DnD, live WIP limits & attachment uploads" [::lyn::util::date_add_days -7] [::lyn::util::date_add_days 6] active]]
        set sp15 [::lyn::db::insert_get_id {INSERT INTO sprints (project_id, name, goal, start_date, end_date, status) VALUES (?, ?, ?, ?, ?, ?)} [list $sflId "Sprint 15 · Enterprise Scale" "S3 presigned uploads, OAuth SSO & custom workflows" [::lyn::util::date_add_days 7] [::lyn::util::date_add_days 20] planned]]
        set spApi [::lyn::db::insert_get_id {INSERT INTO sprints (project_id, name, goal, start_date, end_date, status) VALUES (?, ?, ?, ?, ?, ?)} [list $apiId "Edge Sprint 4 · Mercure Push" "Sub-50ms realtime fan-out on Redis + Mercure" [::lyn::util::date_add_days -5] [::lyn::util::date_add_days 8] active]]
        set spMob [::lyn::db::insert_get_id {INSERT INTO sprints (project_id, name, goal, start_date, end_date, status) VALUES (?, ?, ?, ?, ?, ?)} [list $mobId "Mobile Sprint 2 · Triage UI" "Quick swipe actions & push digest" [::lyn::util::date_add_days -4] [::lyn::util::date_add_days 9] active]]

        set taskDefs [list \
            [list $sflId backlog __LYN_NULL__ SFL-101 "Custom column color & WIP alert thresholds" "Allow workspace leads to configure custom WIP alerts." medium feature 5 __LYN_NULL__ $maya 10 "ux,kanban" 10 {[{"text":"Color picker","done":true},{"text":"Alert pulse","done":false}]}] \
            [list $sflId backlog $sp15 SFL-102 "SAML / OIDC workspace SSO provisioning" "Auto-provision workspace members from enterprise IdPs." high feature 8 __LYN_NULL__ $maya 14 "auth,enterprise" 20 {[]}] \
            [list $sflId backlog __LYN_NULL__ SFL-103 "Keyboard shortcuts cheat sheet modal" "Show '?' modal with board shortcuts." low chore 2 __LYN_NULL__ $aisha 12 "ux,a11y" 30 {[]}] \
            [list $sflId todo $sp14 SFL-104 "Live attachment progress bar in task drawer" "Stream upload progress 0-100% using call()." high feature 5 $lucas $maya 2 "uploads,frontend" 10 {[{"text":"Multipart endpoint","done":true},{"text":"Progress bar","done":false}]}] \
            [list $sflId todo $sp14 SFL-105 "Fix duplicate history step on double-click filter" "Debounce shallow SPA history writes." urgent bug 3 $aisha $rafael 1 "routing,bugfix" 20 {[]}] \
            [list $sflId todo $sp14 SFL-106 "Scheduled overdue task digest via Mailer::queue()" "Deliver weekday morning digest." medium chore 3 __LYN_NULL__ $maya 4 "mail,cron" 30 {[]}] \
            [list $sflId todo $sp14 SFL-107 "Audit trail filter by actor and action type" "Filter live activity events on Insights." low feature 3 $rafael $jordan 5 "analytics" 40 {[]}] \
            [list $sflId in_progress $sp14 SFL-108 "Cross-column & vertical drag-and-drop reordering" "Pure HTML5 DnD with atomic SQLite re-indexing." urgent feature 8 $lucas $maya 1 "kanban,core" 10 {[{"text":"Cross-column drop","done":true},{"text":"Vertical reorder","done":true},{"text":"WIP banner","done":true}]}] \
            [list $sflId in_progress $sp14 SFL-109 "Prevent SQLite busy lock under concurrent drags" "Use BEGIN IMMEDIATE + busy_timeout=5000ms." high bug 5 $jordan $nadia -1 "database,perf" 20 {[]}] \
            [list $sflId in_progress $sp14 SFL-110 "Dark mode token contrast audit (WCAG AA)" "Verify priority pills meet 4.5:1 contrast." medium chore 3 $aisha $aisha 3 "design,a11y" 30 {[]}] \
            [list $sflId review $sp14 SFL-111 "Sprint capacity auto-balancer background job" "Assign unassigned tasks via Queue." high feature 5 $jordan $maya 2 "queue,planning" 10 {[]}] \
            [list $sflId review $sp14 SFL-112 "CSV export job with signed download link" "Export project tasks to LocalDisk CSV." medium feature 3 $nadia $maya 3 "export,storage" 20 {[]}] \
            [list $sflId done $sp14 SFL-113 "Zero-JS reactive Page::title() & dark Page::head()" "Sync title & dark tokens across SPA nav." medium feature 3 $aisha $maya -2 "core,ui" 10 {[]}] \
            [list $sflId done $sp14 SFL-114 "Eliminate async/await from .lynt event handlers" "Compile server RPC calls automatically." high spike 5 $jordan $maya -3 "compiler" 20 {[]}] \
            [list $sflId done $sp13 SFL-115 "Subtask checklist & threaded comments" "Interactive checklist & comments in drawer." medium feature 5 $lucas $aisha -9 "collaboration" 30 {[]}] \
            [list $sflId done $sp13 SFL-116 "End-to-end AppTester + BrowserSession suite" "Cover SSR, RPC, gates, and browser clicks." high chore 5 $rafael $maya -8 "testing,ci" 40 {[]}] \
            [list $apiId backlog __LYN_NULL__ API-201 "Rate-limit burst headers (X-RateLimit-Remaining)" "Expose remaining quota headers." medium feature 3 __LYN_NULL__ $jordan 8 "api,security" 10 {[]}] \
            [list $apiId todo $spApi API-202 "Redis Pub/Sub transport soak test at 10k msg/s" "Benchmark Live event fan-out." high spike 5 $nadia $jordan 3 "redis,realtime" 10 {[]}] \
            [list $apiId in_progress $spApi API-203 "Mercure private topic JWT key rotation" "Dual-key rotation without dropping SSE." urgent feature 5 $jordan $maya 1 "mercure,security" 10 {[]}] \
            [list $apiId review $spApi API-204 "AWS SigV4 presigned PUT upload verification" "Validate canonical headers & SHA256." high feature 5 $nadia $jordan 2 "s3,storage" 10 {[]}] \
            [list $apiId done $spApi API-205 "Native SSE stream mode on /_lyn/live?stream=1" "Keep-alive SSE with ETag fallback." medium feature 3 $jordan $maya -1 "sse,realtime" 10 {[]}] \
            [list $apiId done $spApi API-206 "OAuth 2.0 PKCE S256 for GitHub & Google" "Zero-dependency PKCE S256 flow." high feature 5 $lucas $maya -2 "oauth,auth" 20 {[]}] \
            [list $mobId todo $spMob MOB-301 "Touch-friendly quick move buttons on mobile cards" "Left/right column buttons on mobile." high feature 3 $aisha $maya 4 "mobile,ux" 10 {[]}] \
            [list $mobId in_progress $spMob MOB-302 "Compact sprint burn widget for small viewports" "Single-line completion bar." medium feature 3 $aisha $aisha 2 "responsive" 10 {[]}] \
            [list $mobId review $spMob MOB-303 "PWA manifest & theme-color sync" "Keep status bar synced with theme." low chore 2 $lucas $aisha 5 "pwa" 10 {[]}] \
            [list $mobId done $spMob MOB-304 "Offline empty-state banner" "Notify users before retrying RPCs." medium bug 2 $rafael $aisha -1 "offline" 10 {[]}] \
        ]

        set tidByCode [dict create]
        foreach t $taskDefs {
            set pid [lindex $t 0]
            set cid [dict get $colsByProj $pid [lindex $t 1]]
            set tid [::lyn::db::insert_get_id {INSERT INTO tasks (project_id, column_id, sprint_id, code, title, description, priority, type, story_points, assignee_id, reporter_id, due_date, labels, position, checklist_json, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)} \
                [list $pid $cid [lindex $t 2] [lindex $t 3] [lindex $t 4] [lindex $t 5] [lindex $t 6] [lindex $t 7] [lindex $t 8] [lindex $t 9] [lindex $t 10] [::lyn::util::date_add_days [lindex $t 11]] [lindex $t 12] [lindex $t 13] [lindex $t 14] [expr {$now - 4*86400}] [expr {$now - 3600}]]]
            dict set tidByCode [lindex $t 3] $tid
        }

        ::lyn::db::execute {INSERT INTO task_comments (task_id, user_id, body, created_at) VALUES (?, ?, ?, ?)} [list [dict get $tidByCode SFL-108] $lucas "Cross-column and vertical drop targets wired with atomic SQLite re-indexing." [expr {$now - 7200}]]
        ::lyn::db::execute {INSERT INTO task_comments (task_id, user_id, body, created_at) VALUES (?, ?, ?, ?)} [list [dict get $tidByCode SFL-108] $maya "Tested WIP limit alert pulse — crisp in light and dark modes!" [expr {$now - 3600}]]
        ::lyn::db::execute {INSERT INTO task_comments (task_id, user_id, body, created_at) VALUES (?, ?, ?, ?)} [list [dict get $tidByCode SFL-109] $jordan "Switched moveTask to BEGIN IMMEDIATE transactions." [expr {$now - 5400}]]
        ::lyn::db::execute {INSERT INTO task_comments (task_id, user_id, body, created_at) VALUES (?, ?, ?, ?)} [list [dict get $tidByCode SFL-104] $aisha "Upload progress bar ready for multipart endpoint." [expr {$now - 4200}]]

        log_activity $sflId [dict get $tidByCode SFL-108] "Lucas Meyer" moved_task "Moved SFL-108 to In Progress"
        log_activity $sflId [dict get $tidByCode SFL-111] "Jordan Cruz" moved_task "Moved SFL-111 to In Review"
        log_activity $sflId [dict get $tidByCode SFL-114] "Jordan Cruz" moved_task "Completed SFL-114 in Done"
        log_activity $apiId [dict get $tidByCode API-203] "Jordan Cruz" created_task "Created API-203 in Edge Sprint 4"
    }

    proc _user_loader {idOrEmail} {
        set rows [::lyn::db::query {SELECT * FROM users WHERE id = ? OR LOWER(email) = LOWER(?) LIMIT 1} [list $idOrEmail $idOrEmail]]
        return [expr {[llength $rows] > 0 ? [lindex $rows 0] : ""}]
    }

    proc _accounts_loader {limit} {
        return [::lyn::db::query {SELECT * FROM users ORDER BY id ASC LIMIT ?} [list $limit]]
    }

    proc _gate_manage_board {u args} {
        set r [string tolower [expr {[dict exists $u role] ? [dict get $u role] : ""}]]
        return [expr {$r eq "admin" || $r eq "lead"}]
    }

    proc _gate_admin_ws {u args} {
        set r [string tolower [expr {[dict exists $u role] ? [dict get $u role] : ""}]]
        return [expr {$r eq "admin"}]
    }

    proc _live_guard {u params} {
        return [expr {$u ne "" || [::lyn::auth::user] ne ""}]
    }

    # A job's progress holds its result, so only who started it follows it
    proc _live_job {u params} { return [owns_job [expr {[dict exists $params id] ? [dict get $params id] : 0}]] }

    proc _configure_auth_rbac {} {
        ::lyn::auth::configure -table users -passwordColumn password_hash -identifierColumn email -loginRedirect /login \
            -userLoader ::app::kanban::_user_loader \
            -accountsLoader ::app::kanban::_accounts_loader \
            -sessionUserResolver ::app::kanban::session_user
        ::lyn::auth::define_gate manage_board ::app::kanban::_gate_manage_board
        ::lyn::auth::define_gate admin_workspace ::app::kanban::_gate_admin_ws

        if {[llength [::lyn::permissions::all_roles]] == 0} {
            set rAdmin [::lyn::permissions::create_role "Administrator" admin "Full workspace access" [list "*"] 1]
            set rLead [::lyn::permissions::create_role "Team Lead" lead "Manage columns, tasks, insights, team" {tasks.create tasks.edit tasks.delete board.manage_columns insights.view insights.export_csv insights.run_cron users.manage} 0]
            set rMem [::lyn::permissions::create_role "Workspace Member" member "Create and edit tasks, view insights" {tasks.create tasks.edit insights.view insights.export_csv} 0]
            ::lyn::permissions::create_role "Read-Only Viewer" viewer "View insights only" {insights.view} 0

            set admins [list]; set leads [list]; set members [list]
            foreach u [::lyn::db::query {SELECT id, role FROM users ORDER BY id ASC}] {
                switch -- [dict get $u role] {
                    admin  { lappend admins [dict get $u id] }
                    lead   { lappend leads [dict get $u id] }
                    member { lappend members [dict get $u id] }
                }
            }
            ::lyn::permissions::create_group "Workspace Admins" workspace_admins "Administrators" [list [dict get $rAdmin id]] $admins
            ::lyn::permissions::create_group "Engineering Leads" engineering_leads "Team Leads" [list [dict get $rLead id]] $leads
            ::lyn::permissions::create_group "Product & QA Team" product_qa "Members" [list [dict get $rMem id]] $members
        }
        foreach k {tasks.create tasks.edit tasks.delete board.manage_columns insights.view insights.export_csv insights.run_cron users.manage} {
            ::lyn::permissions::define $k
        }
    }

    proc _configure_live_queue_schedule {} {
        foreach ch {projects columns sprints tasks users task_comments task_attachments activities _lyn_job_progress} {
            ::lyn::live::channel $ch ::app::kanban::_live_guard
        }
        ::lyn::live::channel "job:{id}" ::app::kanban::_live_job
        ::lyn::queue::register "auto_balance_sprint" ::app::kanban::_job_auto_balance
        ::lyn::queue::register "export_project_csv" ::app::kanban::_job_export_csv

        if {[llength [::lyn::schedule::list_tasks]] == 0} {
            ::lyn::schedule::call "prune-live-events" "0 * * * *" {::lyn::live::prune 3600} "Prune expired realtime live() cursor events"
            ::lyn::schedule::call "overdue-task-audit" "30 8 * * 1-5" ::app::kanban::_cron_overdue_audit "Log weekday morning overdue-task audit"
        }
    }

    proc _cron_overdue_audit {} {
        set today [::lyn::util::date_iso]
        set cnt [dict get [lindex [::lyn::db::query {SELECT COUNT(*) AS c FROM tasks t JOIN columns c ON c.id = t.column_id WHERE c.is_done = 0 AND t.due_date IS NOT NULL AND t.due_date <> '' AND t.due_date < ?} [list $today]] 0] c]
        log_activity 1 __LYN_NULL__ "Cron Scheduler" cron_check "Scheduled overdue audit found $cnt task(s) past due date"
    }

    proc _job_auto_balance {payload jobCtx} {
        set jid [dict get $jobCtx id]
        set pid [expr {[dict exists $payload project_id] ? [dict get $payload project_id] : 1}]
        set actor [expr {[dict exists $payload actor] ? [dict get $payload actor] : "Lead"}]
        ::lyn::queue::update_progress $jid running 25 "Analyzing team capacity..."
        set users [::lyn::db::query {SELECT id, name, capacity_pts FROM users ORDER BY id ASC}]
        set load [dict create]
        foreach u $users {
            set uid [dict get $u id]
            set pts [dict get [lindex [::lyn::db::query {SELECT COALESCE(SUM(t.story_points),0) AS p FROM tasks t JOIN columns c ON c.id = t.column_id WHERE t.assignee_id = ? AND c.is_done = 0} [list $uid]] 0] p]
            dict set load $uid $pts
        }
        set unassigned [::lyn::db::query {SELECT t.id, t.story_points FROM tasks t JOIN columns c ON c.id = t.column_id WHERE t.project_id = ? AND t.assignee_id IS NULL AND c.is_done = 0 ORDER BY t.story_points DESC} [list $pid]]
        set assigned 0
        foreach t $unassigned {
            set bestUid [dict get [lindex $users 0] id]
            set bestRatio 9999.0
            foreach u $users {
                set uid [dict get $u id]
                set ratio [expr {double([dict get $load $uid]) / double(max(1, [dict get $u capacity_pts]))}]
                if {$ratio < $bestRatio} { set bestRatio $ratio; set bestUid $uid }
            }
            ::lyn::db::execute {UPDATE tasks SET assignee_id = ?, updated_at = ? WHERE id = ?} [list $bestUid [clock seconds] [dict get $t id]]
            dict set load $bestUid [expr {[dict get $load $bestUid] + [dict get $t story_points]}]
            incr assigned
        }
        log_activity $pid __LYN_NULL__ $actor auto_balance "Auto-balanced $assigned unassigned task(s)"
        ::lyn::live::publish tasks
        ::lyn::queue::update_progress $jid completed 100 "Balanced $assigned task(s)" [::lyn::json::obj assigned [::lyn::json::jint $assigned] summary [::lyn::json::jstr "Auto-balanced $assigned task(s)"]]
    }

    # A cell of a CSV file. A spreadsheet runs a text that starts like a formula: the apostrophe makes it a text there
    proc _csv_cell {value} {
        if {[regexp {^\s*[=+@-]|^[\t\r\n]} $value] && ![regexp {^[+-]?\d+(\.\d+)?$} $value]} { set value "'$value" }
        return [::lyn::csv::escape $value]
    }

    # A project's tasks as CSV, and how many they are
    proc _project_csv {projectId} {
        set tasks [::lyn::db::query {SELECT t.*, c.name AS col_name FROM tasks t JOIN columns c ON c.id = t.column_id WHERE t.project_id = ? ORDER BY t.id ASC} [list $projectId]]
        set csv "Code,Title,Column,Priority,Type,Points,Due Date,Labels\n"
        foreach t $tasks {
            set cells [list]
            foreach k {code title col_name priority type story_points due_date labels} { lappend cells [_csv_cell [dict get $t $k]] }
            append csv "[join $cells ,]\n"
        }
        return [list $csv [llength $tasks]]
    }

    proc _job_export_csv {payload jobCtx} {
        set jid [dict get $jobCtx id]
        set pid [expr {[dict exists $payload project_id] ? [dict get $payload project_id] : 1}]
        set actor [expr {[dict exists $payload actor] ? [dict get $payload actor] : "Member"}]
        set proj [lindex [::lyn::db::query {SELECT * FROM projects WHERE id = ?} [list $pid]] 0]
        set code [expr {$proj ne "" ? [dict get $proj code] : "SFL"}]
        foreach {csv n} [_project_csv $pid] {}
        set relPath "exports/kanban_${code}_${jid}.csv"
        ::lyn::storage::put $relPath [encoding convertto utf-8 $csv] local
        log_activity $pid __LYN_NULL__ $actor export_csv "Exported $n tasks for $code"
        ::lyn::queue::update_progress $jid completed 100 "Exported $n tasks" [::lyn::json::obj \
            projectCode [::lyn::json::jstr $code] \
            storagePath [::lyn::json::jstr $relPath] \
            downloadUrl [::lyn::json::jstr "/api/exports/${jid}/download"] \
            summary [::lyn::json::jstr "Exported $n tasks from $code"] \
        ]
    }

    proc log_activity {projectId taskId actor action summary} {
        catch {::lyn::db::execute {INSERT INTO activities (project_id, task_id, actor_name, action, summary, created_at) VALUES (?, ?, ?, ?, ?, ?)} [list $projectId $taskId $actor $action $summary [clock seconds]]}
        ::lyn::live::publish activities
    }

    proc current_user {} { return [::lyn::auth::user] }

    # The account as it is now: a changed role or a deleted account counts at once
    proc session_user {} { return [lindex [::lyn::db::query {SELECT * FROM users WHERE id = ?} [list [::lyn::auth::session_id]]] 0] }

    # One-press demo accounts, without a password. In production only with DEMO_LOGIN=on.
    proc demo_login {} { return [expr {![::lyn::env::is_production] || [::lyn::env::get DEMO_LOGIN off] eq "on"}] }

    proc demo_users {} {
        set out [list]
        foreach r [::lyn::db::query {SELECT * FROM users ORDER BY id ASC}] {
            lappend out [::lyn::auth::strip_password $r]
        }
        return $out
    }

    proc current_user_jval {} {
        set u [current_user]
        if {$u eq ""} { return [::lyn::json::jnull] }
        return [::lyn::json::from_dict $u {id capacity_pts}]
    }

    proc demo_users_jval {} {
        # The sign-in page shows them to everybody: names and roles only
        set accs [list]
        if {![demo_login]} { return [::lyn::json::jarr $accs] }
        foreach a [demo_users] { lappend accs [::lyn::json::from_dict [dict create id [dict get $a id] name [dict get $a name] role [dict get $a role]] {id}] }
        return [::lyn::json::jarr $accs]
    }

    proc job_progress_jval {jid} {
        catch {::lyn::queue::work default 3}
        return [job_progress $jid]
    }

    proc owns_job {jobId} {
        set u [current_user]
        if {$u eq ""} { return 0 }
        return [::lyn::queue::is_owner $jobId $u]
    }

    proc list_projects_jval {} {
        set out [list]
        foreach p [::lyn::db::query {SELECT * FROM projects ORDER BY id ASC}] {
            set pid [dict get $p id]
            set openCnt [dict get [lindex [::lyn::db::query {SELECT COUNT(*) AS c FROM tasks t JOIN columns c ON c.id = t.column_id WHERE t.project_id = ? AND c.is_done = 0} [list $pid]] 0] c]
            set totCnt [dict get [lindex [::lyn::db::query {SELECT COUNT(*) AS c FROM tasks WHERE project_id = ?} [list $pid]] 0] c]
            dict set p open_count $openCnt
            dict set p total_count $totCnt
            lappend out [::lyn::json::from_dict $p {id lead_id next_seq created_at open_count total_count}]
        }
        return [::lyn::json::jarr $out]
    }

    proc load_board_jval {{projectCode "SFL"}} {
        set upCode [string toupper $projectCode]
        set projs [::lyn::db::query {SELECT * FROM projects ORDER BY id ASC}]
        set proj [lindex $projs 0]
        foreach p $projs { if {[string toupper [dict get $p code]] eq $upCode} { set proj $p; break } }
        set pid [dict get $proj id]
        set today [::lyn::util::date_iso]

        set rawCols [::lyn::db::query {SELECT * FROM columns WHERE project_id = ? ORDER BY position ASC, id ASC} [list $pid]]
        set colsArr [list]; set doneIds [list]
        set nCols [llength $rawCols]
        for {set i 0} {$i < $nCols} {incr i} {
            set c [lindex $rawCols $i]
            set isDone [expr {[dict get $c is_done] != 0}]
            if {$isDone} { lappend doneIds [dict get $c id] }
            dict set c is_done $isDone
            dict set c prev_col_id [expr {$i > 0 ? [dict get [lindex $rawCols [expr {$i - 1}]] id] : 0}]
            dict set c next_col_id [expr {$i + 1 < $nCols ? [dict get [lindex $rawCols [expr {$i + 1}]] id] : 0}]
            lappend colsArr [::lyn::json::from_dict $c {id project_id wip_limit position prev_col_id next_col_id} {} {is_done}]
        }

        set sprints [::lyn::db::query {SELECT * FROM sprints WHERE project_id = ? ORDER BY CASE status WHEN 'active' THEN 0 WHEN 'planned' THEN 1 ELSE 2 END, id DESC} [list $pid]]
        set spArr [list]; set activeSpId 0
        foreach sp $sprints {
            if {[dict get $sp status] eq "active" && $activeSpId == 0} { set activeSpId [dict get $sp id] }
            lappend spArr [::lyn::json::from_dict $sp {id project_id}]
        }

        set users [demo_users]
        set uMap [dict create]; set uArr [list]
        foreach u $users {
            dict set uMap [dict get $u id] $u
            lappend uArr [::lyn::json::from_dict $u {id capacity_pts}]
        }

        set cCounts [dict create]
        foreach r [::lyn::db::query {SELECT task_id, COUNT(*) AS c FROM task_comments GROUP BY task_id}] { dict set cCounts [dict get $r task_id] [dict get $r c] }
        set aCounts [dict create]
        foreach r [::lyn::db::query {SELECT task_id, COUNT(*) AS c FROM task_attachments GROUP BY task_id}] { dict set aCounts [dict get $r task_id] [dict get $r c] }

        set taskArr [list]
        foreach t [::lyn::db::query {SELECT * FROM tasks WHERE project_id = ? ORDER BY position ASC, id ASC} [list $pid]] {
            set tid [dict get $t id]; set cid [dict get $t column_id]; set aid [dict get $t assignee_id]
            set uName ""; set uColor "#64748b"; set uIni ""
            if {$aid ne "" && [dict exists $uMap $aid]} {
                set au [dict get $uMap $aid]
                set uName [dict get $au name]; set uColor [dict get $au avatar_color]; set uIni [::lyn::util::initials $uName]
            }
            set due [dict get $t due_date]
            set isOverdue [expr {$due ne "" && [string compare $due $today] < 0 && ($cid ni $doneIds)}]
            set lbls [list]
            foreach lb [split [dict get $t labels] ","] {
                set tl [string trim $lb]
                if {$tl ne ""} { lappend lbls [::lyn::json::jstr $tl] }
            }
            set ckVal [expr {![catch {::lyn::json::parse [dict get $t checklist_json]} cv] ? $cv : [::lyn::json::jarr [list]]}]
            set ckItems [expr {[::lyn::json::jtype $ckVal] eq "array" ? [::lyn::json::jval $ckVal] : [list]}]
            set ckDone 0
            foreach ck $ckItems { if {[::lyn::json::jget_bool $ck done 0]} { incr ckDone } }
            set obj [::lyn::json::from_dict $t {id project_id column_id sprint_id story_points assignee_id reporter_id position created_at updated_at}]
            set od [::lyn::json::jval $obj]
            dict set od assignee_name [::lyn::json::jstr $uName]
            dict set od assignee_initials [::lyn::json::jstr $uIni]
            dict set od assignee_color [::lyn::json::jstr $uColor]
            dict set od is_overdue [::lyn::json::jbool $isOverdue]
            dict set od labels_csv [::lyn::json::jstr [dict get $t labels]]
            dict set od labels [::lyn::json::jarr $lbls]
            dict set od checklist $ckVal
            dict set od check_total [::lyn::json::jint [llength $ckItems]]
            dict set od check_done [::lyn::json::jint $ckDone]
            dict set od comments_count [::lyn::json::jint [expr {[dict exists $cCounts $tid] ? [dict get $cCounts $tid] : 0}]]
            dict set od attachments_count [::lyn::json::jint [expr {[dict exists $aCounts $tid] ? [dict get $aCounts $tid] : 0}]]
            lappend taskArr [::lyn::json::jobj $od]
        }

        return [::lyn::json::obj \
            project [::lyn::json::from_dict $proj {id lead_id next_seq created_at}] \
            projects [list_projects_jval] \
            columns [::lyn::json::jarr $colsArr] \
            sprints [::lyn::json::jarr $spArr] \
            activeSprintId [::lyn::json::jint $activeSpId] \
            users [::lyn::json::jarr $uArr] \
            tasks [::lyn::json::jarr $taskArr] \
        ]
    }

    proc project_metrics_jval {{projectCode "SFL"}} {
        set b [load_board_jval $projectCode]
        set cols [::lyn::json::jval [::lyn::json::jget $b columns]]
        set tasks [::lyn::json::jval [::lyn::json::jget $b tasks]]
        set doneColIds [list]
        foreach c $cols { if {[::lyn::json::jget_bool $c is_done 0]} { lappend doneColIds [::lyn::json::jget_int $c id 0] } }
        set tot 0; set done 0; set totPts 0; set donePts 0; set over 0; set unassigned 0
        set cntByCol [dict create]
        foreach t $tasks {
            incr tot
            set pts [::lyn::json::jget_int $t story_points 0]
            incr totPts $pts
            set cid [::lyn::json::jget_int $t column_id 0]
            dict incr cntByCol $cid 1
            if {$cid in $doneColIds} { incr done; incr donePts $pts }
            if {[::lyn::json::jget_int $t assignee_id 0] == 0 && ($cid ni $doneColIds)} { incr unassigned }
            if {[::lyn::json::jget_bool $t is_overdue 0]} { incr over }
        }
        set wipAlerts 0
        foreach c $cols {
            set w [::lyn::json::jget_int $c wip_limit 0]
            set cid [::lyn::json::jget_int $c id 0]
            set cc [expr {[dict exists $cntByCol $cid] ? [dict get $cntByCol $cid] : 0}]
            if {$w > 0 && $cc > $w} { incr wipAlerts }
        }
        set pct [expr {$tot > 0 ? int(round(double($done) / double($tot) * 100.0)) : 0}]
        return [::lyn::json::obj totalTasks [::lyn::json::jint $tot] openTasks [::lyn::json::jint [expr {$tot - $done}]] doneTasks [::lyn::json::jint $done] unassignedTasks [::lyn::json::jint $unassigned] completionPct [::lyn::json::jint $pct] totalPoints [::lyn::json::jint $totPts] donePoints [::lyn::json::jint $donePts] overdueTasks [::lyn::json::jint $over] wipAlerts [::lyn::json::jint $wipAlerts]]
    }

    proc load_sprints_jval {{projectCode "SFL"}} {
        set b [load_board_jval $projectCode]
        set cols [::lyn::json::jval [::lyn::json::jget $b columns]]
        set doneColIds [list]
        set colNames [dict create]
        foreach c $cols {
            set cid [::lyn::json::jget_int $c id 0]
            dict set colNames $cid [::lyn::json::jget_str $c name ""]
            if {[::lyn::json::jget_bool $c is_done 0]} { lappend doneColIds $cid }
        }
        set rawSp [::lyn::json::jval [::lyn::json::jget $b sprints]]
        set tasks [::lyn::json::jval [::lyn::json::jget $b tasks]]
        set spOut [list]; set backlog [list]
        foreach t $tasks {
            set td [::lyn::json::jval $t]
            set cid [::lyn::json::jget_int $t column_id 0]
            set isDone [expr {$cid in $doneColIds}]
            dict set td is_done [::lyn::json::jbool $isDone]
            dict set td col_name [::lyn::json::jstr [expr {[dict exists $colNames $cid] ? [dict get $colNames $cid] : ""}]]
            set t2 [::lyn::json::jobj $td]
            if {[::lyn::json::jget_int $t sprint_id 0] == 0} { lappend backlog $t2 }
        }
        foreach sp $rawSp {
            set sid [::lyn::json::jget_int $sp id 0]
            set stasks [list]; set totPts 0; set donePts 0
            foreach t $tasks {
                if {[::lyn::json::jget_int $t sprint_id 0] == $sid} {
                    set td [::lyn::json::jval $t]
                    set cid [::lyn::json::jget_int $t column_id 0]
                    set isDone [expr {$cid in $doneColIds}]
                    dict set td is_done [::lyn::json::jbool $isDone]
                    dict set td col_name [::lyn::json::jstr [expr {[dict exists $colNames $cid] ? [dict get $colNames $cid] : ""}]]
                    lappend stasks [::lyn::json::jobj $td]
                    set pts [::lyn::json::jget_int $t story_points 0]
                    incr totPts $pts
                    if {$isDone} { incr donePts $pts }
                }
            }
            set pct [expr {$totPts > 0 ? int(round(double($donePts) / double($totPts) * 100.0)) : 0}]
            set sd [::lyn::json::jval $sp]
            dict set sd tasks [::lyn::json::jarr $stasks]
            dict set sd total_pts [::lyn::json::jint $totPts]
            dict set sd done_pts [::lyn::json::jint $donePts]
            dict set sd pct [::lyn::json::jint $pct]
            lappend spOut [::lyn::json::jobj $sd]
        }
        return [::lyn::json::obj \
            project [::lyn::json::jget $b project] \
            projects [::lyn::json::jget $b projects] \
            activeSprintId [::lyn::json::jget $b activeSprintId] \
            sprints [::lyn::json::jarr $spOut] \
            backlog [::lyn::json::jarr $backlog]]
    }

    proc load_team_jval {} {
        set out [list]
        foreach u [demo_users] {
            set uid [dict get $u id]
            set openPts [dict get [lindex [::lyn::db::query {SELECT COALESCE(SUM(t.story_points),0) AS p FROM tasks t JOIN columns c ON c.id = t.column_id WHERE t.assignee_id = ? AND c.is_done = 0} [list $uid]] 0] p]
            set cap [expr {max(1, [dict get $u capacity_pts])}]
            set pct [expr {int(round(double($openPts) / double($cap) * 100.0))}]
            dict set u open_pts $openPts
            dict set u utilization_pct $pct
            dict set u status [expr {$pct > 100 ? "Overloaded" : ($pct >= 75 ? "Near Cap" : "Available")}]
            lappend out [::lyn::json::from_dict $u {id capacity_pts open_pts utilization_pct}]
        }
        return [::lyn::json::obj members [::lyn::json::jarr $out]]
    }

    proc load_insights_jval {{projectCode "SFL"}} {
        set b [load_board_jval $projectCode]
        set acts [list]
        foreach a [::lyn::db::query {SELECT * FROM activities ORDER BY created_at DESC, id DESC LIMIT 20}] {
            lappend acts [::lyn::json::obj id [::lyn::json::jint [dict get $a id]] actor [::lyn::json::jstr [dict get $a actor_name]] action [::lyn::json::jstr [dict get $a action]] summary [::lyn::json::jstr [dict get $a summary]] at [::lyn::json::jstr [::lyn::util::short_dt [dict get $a created_at]]]]
        }
        set scheds [list]
        foreach s [::lyn::schedule::list_tasks] {
            lappend scheds [::lyn::json::obj name [::lyn::json::jstr [dict get $s name]] expression [::lyn::json::jstr [dict get $s expression]] description [::lyn::json::jstr [dict get $s description]]]
        }
        return [::lyn::json::obj project [::lyn::json::jget $b project] activities [::lyn::json::jarr $acts] scheduledTasks [::lyn::json::jarr $scheds]]
    }

    # --- Endpoints, and the tabs of the admin console. Its other panels are in ui/api/admin.lynt. ---
    proc _register_endpoints_and_admin {tblVar} {
        upvar 1 $tblVar tbl
        ::lyn::admin::group "Dashboard" dashboard 1 "Live project health, WIP & completion metrics"
        ::lyn::admin::group "Team & Projects" users 2 "Workspace members, roles, and CSV bulk onboarding"
        ::lyn::admin::group "Tasks & Audit" table 3 "Cross-project tasks, bulk CSV import, and activity log"
        ::lyn::admin::group "Operations" settings 4 "Queue worker, overdue task audit, and live buffer pruning"

        # 1. GET /api/health, shown in the admin console as well
        ::lyn::routing::add_endpoint tbl [dict create method GET pattern /api/health name health sourceFile app/boot.tcl handler ::app::kanban::_ep_health]
        ::lyn::admin::register_endpoint GET /api/health [dict create group Dashboard type stats title "Workspace Health" description "Live counts of projects, tasks, users, and pending jobs." order 1]

        # 2. GET /api/projects/metrics
        ::lyn::routing::add_endpoint tbl [dict create method GET pattern /api/projects/metrics name project_metrics attributes {requireAuth 1} sourceFile app/boot.tcl handler ::app::kanban::_ep_metrics]

        # 3. POST /api/tasks/{taskId}/attachments (multipart)
        ::lyn::routing::add_endpoint tbl [dict create method POST pattern "/api/tasks/{taskId}/attachments" name upload_task_attachment acceptsUpload 1 attributes {requireAuth 1} params [list [dict create name taskId type int]] sourceFile app/boot.tcl handler ::app::kanban::_ep_upload]

        # 4. GET /api/attachments/{id}/download
        ::lyn::routing::add_endpoint tbl [dict create method GET pattern "/api/attachments/{id}/download" name download_attachment attributes {requireAuth 1} params [list [dict create name id type int]] sourceFile app/boot.tcl handler ::app::kanban::_ep_download_att]

        # 5. GET /api/exports/{jobId}/download
        ::lyn::routing::add_endpoint tbl [dict create method GET pattern "/api/exports/{jobId}/download" name download_export attributes {requireAuth 1} params [list [dict create name jobId type int]] sourceFile app/boot.tcl handler ::app::kanban::_ep_download_export]

        # 6. GET /api/projects/{code}/export.csv, the board's CSV button: for everybody who is signed in, as the board is
        ::lyn::routing::add_endpoint tbl [dict create method GET pattern "/api/projects/{code}/export.csv" name export_project_tasks attributes {requireAuth 1} params [list [dict create name code type string]] sourceFile app/boot.tcl handler ::app::kanban::_ep_export_project]
    }

    proc _ep_health {req params} {
        set q [::lyn::queue::stats]
        return [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 1] app [::lyn::json::jstr SprintFlow] projects [::lyn::json::jint [::lyn::db::qb_count [::lyn::db::qb projects]]] tasks [::lyn::json::jint [::lyn::db::qb_count [::lyn::db::qb tasks]]] users [::lyn::json::jint [::lyn::db::qb_count [::lyn::db::qb users]]] queuePending [::lyn::json::jint [dict get $q pending]]]]
    }
    proc _ep_metrics {req params} {
        set code [expr {[dict exists $params project] ? [::lyn::json::unwrap [dict get $params project]] : "SFL"}]
        return [::lyn::http::response_json [project_metrics_jval $code]]
    }
    proc _ep_export_project {req params} {
        set code [string toupper [::lyn::json::unwrap [dict get $params code]]]
        set proj [lindex [::lyn::db::query {SELECT id, code FROM projects WHERE UPPER(code) = ?} [list $code]] 0]
        if {$proj eq ""} { return [::lyn::http::response_json [::lyn::json::obj error [::lyn::json::jstr "Project not found"]] 404] }
        set name [regsub -all {[^A-Za-z0-9_-]} [string tolower [dict get $proj code]] _]
        return [::lyn::http::response 200 [list [list Content-Type "text/csv; charset=utf-8"] [list Content-Disposition "attachment; filename=\"sprintflow_${name}_tasks.csv\""] [list Cache-Control no-store]] [lindex [_project_csv [dict get $proj id]] 0]]
    }
    proc _ep_upload {req params} {
        set u [current_user]
        if {$u eq ""} { return [::lyn::http::response_json [::lyn::json::obj error [::lyn::json::jstr "Sign in required"]] 401] }
        set tid [::lyn::util::as_int [expr {[dict exists $params taskId] ? [dict get $params taskId] : 0}]]
        set t [lindex [::lyn::db::query {SELECT project_id, code FROM tasks WHERE id = ?} [list $tid]] 0]
        if {$t eq ""} { return [::lyn::http::response_json [::lyn::json::obj error [::lyn::json::jstr "Task not found"]] 404] }
        set files [dict get $req files]
        if {[dict size $files] == 0} { return [::lyn::http::response_json [::lyn::json::obj error [::lyn::json::jstr "Missing uploaded file"]] 422] }
        set file [expr {[dict exists $files file] ? [dict get $files file] : [lindex [dict values $files] 0]}]
        ::lyn::upload::validate $file -maxBytes 5242880 -allowedExtensions {png jpg jpeg gif webp pdf txt md csv json zip}
        set safe [dict get $file name]
        set relPath "tasks/${tid}/[clock seconds]_${safe}"
        ::lyn::storage::put $relPath [dict get $file data] local
        set aid [::lyn::db::insert_get_id {INSERT INTO task_attachments (task_id, user_id, file_name, storage_path, mime_type, size_bytes, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)} \
            [list $tid [dict get $u id] $safe $relPath [dict get $file sniffedMime] [dict get $file size] [clock seconds]]]
        log_activity [dict get $t project_id] $tid [dict get $u name] uploaded_file "Uploaded $safe to [dict get $t code]"
        ::lyn::live::publish task_attachments
        return [::lyn::http::response_json [::lyn::json::obj id [::lyn::json::jint $aid] task_id [::lyn::json::jint $tid] file_name [::lyn::json::jstr $safe] mime_type [::lyn::json::jstr [dict get $file sniffedMime]] size_bytes [::lyn::json::jint [dict get $file size]] download_url [::lyn::json::jstr "/api/attachments/${aid}/download"]] 201]
    }
    proc _ep_download_att {req params} {
        set id [::lyn::util::as_int [expr {[dict exists $params id] ? [dict get $params id] : 0}]]
        set r [lindex [::lyn::db::query {SELECT * FROM task_attachments WHERE id = ?} [list $id]] 0]
        if {$r eq ""} { return [::lyn::http::response_json [::lyn::json::obj error [::lyn::json::jstr "Attachment not found"]] 404] }
        set data [::lyn::storage::get [dict get $r storage_path] local]
        if {$data eq ""} { return [::lyn::http::response_json [::lyn::json::obj error [::lyn::json::jstr "File missing"]] 404] }
        return [dict merge [::lyn::http::response 200 [list [list Content-Type [dict get $r mime_type]] [list Content-Disposition "attachment; filename=\"[dict get $r file_name]\""] [list Cache-Control no-store]] $data] {bytes 1}] ;# (what is stored is bytes already)
    }
    proc _ep_download_export {req params} {
        set jid [::lyn::util::as_int [expr {[dict exists $params jobId] ? [dict get $params jobId] : 0}]]
        if {![owns_job $jid]} { return [::lyn::http::response_json [::lyn::json::obj error [::lyn::json::jstr "Export not found"]] 404] }
        set prog [::lyn::queue::job_progress $jid]
        if {$prog eq "" || [dict get $prog status] ne "completed"} { return [::lyn::http::response_json [::lyn::json::obj error [::lyn::json::jstr "Export not ready"]] 404] }
        set res [::lyn::json::parse_plain [dict get $prog result]]
        set data [::lyn::storage::get [dict get $res storagePath] local]
        return [dict merge [::lyn::http::response 200 [list [list Content-Type "text/csv; charset=utf-8"] [list Content-Disposition "attachment; filename=\"sprintflow_export_${jid}.csv\""] [list Cache-Control no-store]] $data] {bytes 1}] ;# (what is stored is bytes already)
    }
}

# `lynt` calls this once at the start
proc ::app::boot {appId rootDir} { ::app::kanban::boot $appId $rootDir }
