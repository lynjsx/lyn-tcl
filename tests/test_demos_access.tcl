# tests/test_demos_access.tcl — Who may call and see what in the demos, and the component they share

namespace eval ::lyntest {
    # An app for a demo with a fresh database, and a visitor who isn't signed in
    proc demo {name {env development}} {
        clean_slate
        ::lyn::env::set_var APP_ENV $env
        ::lyn::env::set_var [string toupper $name]_DATA_DIR [make_temp_dir access_$name]
        return [::lyn::testing::tester_new [::lyn::app::new [dict create project [::lyn::project::new [file join [::lyn::root_dir] examples $name]]]]]
    }

    # Typed arguments from plain ones: {int 1 str a}
    proc typed_args {list} {
        set out [list]
        foreach {type v} $list { lappend out [::lyn::json::j$type $v] }
        return $out
    }
    proc call {t fn {arguments {}}} { return [::lyn::testing::rpc $t $fn [typed_args $arguments]] }
    proc result {t fn {arguments {}}} {
        set r [call $t $fn $arguments]
        ::lyn::testing::assert_ok $r "$fn $arguments"
        return [dict get [rpc_json $r] result]
    }
    proc refused {t fn arguments {match ""}} {
        set r [result $t $fn $arguments]
        assert_true {![dict get $r ok]} "$fn $arguments"
        assert_contains [dict get $r error] $match
    }

    # A demo's @Server functions that pages call
    proc demo_functions {} {
        set out [list]
        dict for {name spec} $::lyn::rpc::registry {
            if {[dict exists $spec compiled] && [::lyn::rpc::is_open $spec]} { lappend out $name }
        }
        return [lsort $out]
    }

    test_case "Demos: a visitor calls only the sign-in functions and the shared check; pages send them to the sign-in page" {
        foreach {name open pages} {
            kanban {check_task_size sign_in_user sign_out_user switch_user} {/ /sprints /team /insights /jobs/1}
            roster {check_shift_length sign_in_employee sign_out_employee switch_persona} {/ /requests /staff /analytics /jobs/1}
            coop   {check_co_maker signIn signOut signUp switchDemo} {/ /balances /savings /loans /appliances /store /raffles /approvals /employees /board /petty-cash}
        } {
            set t [demo $name]
            set answered [list]
            foreach fn [demo_functions] {
                set status [dict get [call $t $fn] status]
                if {$status != 401} { lappend answered $fn }
            }
            assert_eq [lsort $answered] $open $name
            assert_true {[llength [demo_functions]] > 15} $name
            foreach p $pages {
                set r [::lyn::testing::get $t $p]
                if {$p eq "/jobs/1" && $name eq "kanban"} { ::lyn::testing::assert_status $r 404 $p } else { ::lyn::testing::assert_redirect $r /login }
            }
        }
    }

    test_case "Demos: roles. What a team lead, a manager, staff or a director does is refused to the others" {
        foreach {name signIn gated} {
            kanban {switch_user {int 4}} {create_sprint delete_kanban_task dispatch_auto_balance save_column send_sprint_digest transition_sprint trigger_scheduled_tasks}
            roster {switch_persona {int 3}} {copy_previous_week delete_shift dispatch_auto_schedule dispatch_payroll_export publish_week review_swap review_time_off save_employee save_shift toggle_employee_active}
            coop {switchDemo {str carla@coop.local}} {savingsPostDividends submitApplianceDelivery submitBoardLoanDecision submitDisburseLoan submitMemberDecision submitNewRaffleCampaign submitPettyVoucher submitRaffleBulkTickets submitRaffleDraw submitReplenish submitResolution submitResolutionVote submitStaffLoanDecision submitStoreOrderStatus submitVoucherStep}
        } {
            set t [demo $name]
            result $t {*}$signIn
            set refused [list]
            foreach fn [demo_functions] {
                # Without arguments: the role is checked first, so nothing runs
                if {$fn in {switch_user switch_persona switchDemo sign_out_user sign_out_employee signOut}} continue
                if {[dict get [call $t $fn] status] == 403} { lappend refused $fn }
            }
            foreach fn $gated {
                if {$fn in [demo_functions]} { assert_true {$fn in $refused} "$name: $fn" } else { ::lyn::testing::assert_status [call $t $fn] 404 "$name: $fn isn't on a page" }
            }
            foreach fn $refused { assert_true {$fn in $gated} "$name: $fn should answer" }
        }
    }

    test_case "Demos: one-press accounts are off in production, unless DEMO_LOGIN=on; a password always works" {
        foreach {name switch signIn somebody} {
            kanban {switch_user {int 1}} {sign_in_user {str maya@sprintflow.io str demo1234}} "Jordan Cruz"
            roster {switch_persona {int 1}} {sign_in_employee {str elena@shiftgrid.io str demo1234}} "Marcus Reid"
            coop   {switchDemo {str elena@coop.local}} {signIn {str elena@coop.local str coop1234}} ""
        } {
            set t [demo $name production]
            ::lyn::testing::assert_status [call $t {*}$switch] 403 $name
            if {$somebody ne ""} { assert_not_contains [dict get [::lyn::testing::get $t /login] body] $somebody }
            ::lyn::testing::assert_redirect [::lyn::testing::get $t /] /login
            result $t {*}$signIn
            ::lyn::testing::assert_ok [::lyn::testing::get $t /]
            ::lyn::env::set_var DEMO_LOGIN on
            ::lyn::testing::assert_ok [call $t {*}$switch]
        }
        set t [demo kanban]
        set login [dict get [::lyn::testing::get $t /login] body]
        assert_contains $login "Jordan Cruz"
        assert_not_contains $login "jordan@sprintflow.io"
        ::lyn::testing::assert_status [call $t sign_in_user {str maya@sprintflow.io str wrong-one}] 401
    }

    test_case "Demos: Studio takes on an account and gives it back; a changed role and a new sign-in count at once" {
        foreach {name start other names} {
            kanban {switch_user {int 1}}                  4                {"Maya Lin" "Lucas Meyer"}
            roster {switch_persona {int 1}}               3                {"" ""}
            coop   {switchDemo {str elena@coop.local}}    carla@coop.local {"Elena Santos" "Carla Mendoza"}
        } {
            set t [demo $name]
            ::lyn::app::enable_studio [dict get $::lyn::testing::testers $t appId]
            set headers {X-Lyn-Studio 1 Content-Type application/json Origin http://127.0.0.1:8080}
            result $t {*}$start
            set me [::lyn::testing::post $t /_lyn/studio/api/impersonation/start "{\"id\":\"$other\"}" $headers]
            ::lyn::testing::assert_ok $me
            set now [::lyn::json::parse_plain [dict get [::lyn::testing::get $t /_lyn/studio/api/impersonation $headers] body]]
            assert_eq [dict get $now isImpersonating] 1 $name
            if {[lindex $names 1] ne ""} { assert_eq [dict get $now currentUser name] [lindex $names 1] }
            assert_true {[llength [dict get $now accounts]] >= 6} "$name: accounts"
            ::lyn::testing::post $t /_lyn/studio/api/impersonation/stop "{}" $headers
            set now [::lyn::json::parse_plain [dict get [::lyn::testing::get $t /_lyn/studio/api/impersonation $headers] body]]
            assert_eq [dict get $now isImpersonating] 0 $name
            if {[lindex $names 0] ne ""} { assert_eq [dict get $now currentUser name] [lindex $names 0] }
        }
        set t [demo kanban]
        result $t switch_user {int 2}
        assert_true {[dict get [call $t save_column] status] != 403} "a lead"
        ::lyn::db::execute {UPDATE users SET role = 'member' WHERE id = 2}
        assert_eq [dict get [call $t save_column] status] 403 "a member from now on"
        ::lyn::db::execute {DELETE FROM users WHERE id = 2}
        ::lyn::testing::assert_redirect [::lyn::testing::get $t /] /login
    }

    test_case "Coop: a member sees their own accounts only, and works with their own loans only" {
        set t [demo coop]
        result $t switchDemo {str lucia@coop.local}
        ::lyn::testing::assert_redirect [::lyn::testing::get $t /savings] /pending
        ::lyn::testing::assert_status [call $t savingsDeposit {str regular_savings double 10}] 403
        assert_not_contains [dict get [call $t coopState] body] "Elena Santos"

        result $t switchDemo {str carla@coop.local}
        set state [call $t coopState]
        assert_contains [dict get $state body] "Elena Santos" "names for the co-maker list"
        assert_not_contains [dict get $state body] "elena@coop.local"
        assert_not_contains [dict get $state body] "64500" "somebody else's savings"
        set csv [dict get [::lyn::testing::assert_ok [::lyn::testing::get $t /export/ledger.csv]] body]
        assert_contains $csv "Carla Mendoza"
        assert_not_contains $csv "Elena Santos"

        set theirs [lindex [::lyn::db::query {SELECT id FROM loans WHERE member_id <> 3}] 0]
        ::lyn::db::execute {UPDATE loans SET status = 'active' WHERE id = ?} [list [dict get $theirs id]]
        refused $t loansRepay [list int [dict get $theirs id] double 100] "Not authorized"
        refused $t savingsWithdraw {str regular_savings double 999999} "Insufficient"
        refused $t savingsDeposit {str password_hash double 5} "Invalid account"

        # Staff: a loan and a voucher go one step at a time
        result $t switchDemo {str marco@coop.local}
        refused $t submitDisburseLoan [list int [dict get $theirs id]] "must be approved"
        refused $t submitMemberDecision {int 3 str reject} "Pending member not found"
        set id [dict get [result $t submitPettyVoucher {str Office str Paper double 100}] id]
        refused $t submitVoucherStep [list int $id str liquidated] "Invalid transition"
        assert_true {[dict get [result $t submitVoucherStep [list int $id str disbursed]] ok]}
        refused $t submitVoucherStep [list int $id str disbursed] "Invalid transition"
        assert_true {[dict get [result $t submitVoucherStep [list int $id str liquidated]] ok]}
        ::lyn::testing::assert_status [call $t submitResolution {str Title str Text}] 403 "staff aren't directors"
    }

    test_case "Kanban and roster: a job, its file and its progress belong to who started it; a task keeps valid values" {
        set t [demo kanban]
        foreach p {/api/projects/metrics /api/admin/export/tasks.csv /api/attachments/1/download} {
            set status [dict get [::lyn::testing::get $t $p] status]
            assert_true {$status in {401 404}} "$p: $status"
        }
        result $t switch_user {int 4}
        ::lyn::db::execute {UPDATE tasks SET title = 'Zoë' WHERE id = 1}
        set jid [dict get [result $t dispatch_project_export {int 1}] jobId]
        result $t process_kanban_jobs {int 3}
        ::lyn::testing::assert_ok [::lyn::testing::get $t /jobs/$jid]
        # The file was stored as bytes: what is sent are the same bytes, not encoded once more
        set file [::lyn::testing::assert_ok [::lyn::testing::get $t /api/exports/$jid/download]]
        assert_eq [::lyn::http::is_text $file] 0
        assert_contains [encoding convertfrom utf-8 [dict get $file body]] ",Zoë,"
        result $t switch_user {int 5}
        ::lyn::testing::assert_status [::lyn::testing::get $t /jobs/$jid] 404
        ::lyn::testing::assert_status [call $t job_progress [list int $jid]] 404
        set task {int 1 str Title str "" int 1 int 0 str %s str feature int 3 int 0 str "" str ""}
        ::lyn::testing::assert_ok [call $t update_kanban_task [string map {%s urgent} $task]]
        ::lyn::testing::assert_status [call $t update_kanban_task [string map {%s enormous} $task]] 422

        set t [demo roster]
        result $t switch_persona {int 3}
        refused $t create_swap_request {int 1 str "" str "please"} "your own shifts"
        result $t switch_persona {int 1}
        refused $t toggle_employee_active {int 1} "your own account"
        ::lyn::db::execute {UPDATE employees SET active = 0 WHERE id = 4}
        refused $t sign_in_employee {str devon@shiftgrid.io str demo1234} "Invalid email"
    }

    test_case "Kanban: the board's CSV button gives the project's tasks to everybody who is signed in, and no cell is a formula" {
        set t [demo kanban]
        ::lyn::testing::assert_status [::lyn::testing::get $t /api/projects/SFL/export.csv] 401
        result $t switch_user {int 5}
        ::lyn::testing::assert_see [::lyn::testing::get $t /] {/export.csv}
        set id 0
        foreach title [list {=HYPERLINK("http://x.example","Pay")} {+1+1} {-2+3} {@SUM(A1)} { =1} "\t=1" {Zoë, "quoted"} {-5}] {
            ::lyn::db::execute {UPDATE tasks SET title = ? WHERE id = ?} [list $title [incr id]]
        }
        set r [::lyn::testing::assert_ok [::lyn::testing::get $t /api/projects/sfl/export.csv]]
        assert_contains [::lyn::http::get_header $r Content-Type] text/csv
        assert_contains [::lyn::http::get_header $r Content-Disposition] {filename="sprintflow_sfl_tasks.csv"}
        set lines [split [dict get $r body] "\n"]
        assert_eq [lindex $lines 0] {Code,Title,Column,Priority,Type,Points,Due Date,Labels}
        set id 0
        foreach cell [list {"'=HYPERLINK(""http://x.example"",""Pay"")"} '+1+1 '-2+3 '@SUM(A1) {' =1} "'\t=1" {"Zoë, ""quoted"""} -5] {
            assert_contains [lindex $lines [incr id]] ",$cell," "line $id"
        }
        # The other project's tasks aren't in it
        assert_not_contains [dict get $r body] "\nAPI-"
        assert_contains [dict get [::lyn::testing::get $t /api/projects/API/export.csv] body] "\nAPI-"
        ::lyn::testing::assert_status [::lyn::testing::get $t /api/projects/NONE/export.csv] 404
    }

    test_case "The shared component: form, answer, form again, in all four demos" {
        foreach {name uri signIn press label before minus answer} {
            site   /products {} "Ask the shop" "Delivery:" {1 items} {4 items} {"Delivery in 2 days for $4" "Free delivery in 2 days"}
            kanban /insights {switch_user {int 1}} "Check the size" "Task size:" {1 points} {4 points} {"Fits in one sprint" "Split this task"}
            roster /staff {switch_persona {int 1}} "Check the rules" "Shift length:" {4 hours} {7 hours} {"Allowed, with a 30-minute break" "Too long: split this shift"}
            coop   /loans {switchDemo {str carla@coop.local}} "Ask the co-op" "Co-maker check:" {1000 to borrow} {4000 to borrow} {"No co-maker needed" "This loan needs a co-maker"}
        } {
            clean_slate
            set dir [make_temp_dir share_$name]
            foreach v {KANBAN_DATA_DIR ROSTER_DATA_DIR COOP_DATA_DIR} { set ::env($v) $dir }
            set rc [catch {
                with_server [file join [::lyn::root_dir] examples $name] {
                    set more [lrepeat 4 =More]
                    if {$name eq "kanban"} { lappend more =More =More =More }
                    if {$name eq "roster"} { lappend more =More }
                    set call [expr {$signIn eq "" ? "" : [list [lindex $signIn 0] [typed_args [lindex $signIn 1]]]}]
                    set page [lindex [drive $url [list $uri [concat =More =More =More =Less =Less =Less [list =$press] =Change $more [list =$press] =Change]] {} $call] 0]
                }
            } err opts]
            foreach v {KANBAN_DATA_DIR ROSTER_DATA_DIR COOP_DATA_DIR} { unset ::env($v) }
            if {$rc} { return -options $opts $err }
            assert_eq [dict get $page errors] {} $name
            set texts [list]
            foreach s [dict get $page seen] { lappend texts [regsub -all {\s+} [plain_text [dict get $s html]] " "] }
            assert_contains [regsub -all {\s+} [plain_text [dict get $page source]] " "] "$label $before" "$name: server"
            assert_contains [lindex $texts 0] "$label $before" "$name: browser"
            assert_contains [lindex $texts 3] "$label $minus" "$name: three times More"
            assert_contains [lindex $texts 6] "$label $before" "$name: three times Less"
            assert_contains [lindex $texts 7] [lindex $answer 0] $name
            assert_not_contains [lindex $texts 7] $label "$name: the answer takes the form's place"
            assert_contains [lindex $texts 8] "$label $before" "$name: Change"
            assert_contains [lindex $texts end-1] [lindex $answer 1] $name
            assert_contains [lindex $texts end] $label $name
        }
    }
}
