# ShiftGrid: the database, the scheduler, who may do what and the REST endpoints. The server functions are in ui/actions/roster_actions.lynt.

namespace eval ::app::roster {
    variable data_dir ""
    variable overtime_multiplier 1.5
    variable min_rest_hours 10.0

    # --- Compact DB helpers wrapping ::lyn::db ---
    proc _q1 {sql {binds {}}} { return [lindex [::lyn::db::query $sql $binds] 0] }
    proc _scalar {sql {binds {}} {def 0}} {
        set r [_q1 $sql $binds]
        if {$r eq ""} { return $def }
        set v [lindex [dict values $r] 0]
        return [if {$v eq ""} {set def} else {set v}]
    }
    proc _cnt {tbl {where {}}} {
        set q [::lyn::db::qb $tbl]
        foreach {k v} $where { set q [::lyn::db::qb_where $q $k = $v] }
        return [::lyn::db::qb_count $q]
    }
    proc _ins {tbl data} {
        set d [dict create]
        dict for {k v} $data { dict set d $k [expr {$v eq "" && $k in {employee_id reviewed_by target_employee_id} ? "__LYN_NULL__" : $v}] }
        return [::lyn::db::qb_insert [::lyn::db::qb $tbl] $d]
    }
    proc _upd {tbl data where} {
        set q [::lyn::db::qb $tbl]
        foreach {k v} $where { set q [::lyn::db::qb_where $q $k = $v] }
        set d [dict create]
        dict for {k v} $data { dict set d $k [expr {$v eq "" && $k in {employee_id reviewed_by target_employee_id} ? "__LYN_NULL__" : $v}] }
        ::lyn::db::qb_update $q $d
    }
    proc _del {tbl where} {
        set q [::lyn::db::qb $tbl]
        foreach {k v} $where { set q [::lyn::db::qb_where $q $k = $v] }
        ::lyn::db::qb_delete $q
    }
    proc _csv_row {cells} {
        set out [list]
        foreach c $cells { lappend out [::lyn::csv::escape $c] }
        return [join $out ","]
    }
    proc _monday_of {{dateStr ""}} {
        set ts [clock seconds]
        if {$dateStr ne ""} {
            if {![catch {clock scan $dateStr -format "%Y-%m-%d"} parsed]} {
                set ts $parsed
            }
        }
        set dow [clock format $ts -format "%u"]
        set offset [expr {($dow - 1) * 86400}]
        return [clock format [expr {$ts - $offset}] -format "%Y-%m-%d"]
    }

    proc _add_days {dateStr days} {
        set ts [clock scan $dateStr -format "%Y-%m-%d"]
        return [clock format [expr {$ts + ($days * 86400)}] -format "%Y-%m-%d"]
    }

    proc _week_days {monday} {
        set today [clock format [clock seconds] -format "%Y-%m-%d"]
        set days [list]
        for {set i 0} {$i < 7} {incr i} {
            set d [_add_days $monday $i]
            set ts [clock scan $d -format "%Y-%m-%d"]
            set dow [clock format $ts -format "%a"]
            set dayNum [clock format $ts -format "%b %d"]
            set u [clock format $ts -format "%u"]
            lappend days [dict create \
                date $d dow $dow label $dayNum \
                isToday [expr {$d eq $today ? 1 : 0}] \
                isWeekend [expr {$u >= 6 ? 1 : 0}]]
        }
        return $days
    }

    proc _week_range_label {monday} {
        set sunday [_add_days $monday 6]
        set t1 [clock scan $monday -format "%Y-%m-%d"]
        set t2 [clock scan $sunday -format "%Y-%m-%d"]
        return "[clock format $t1 -format {%b %d}] – [clock format $t2 -format {%b %d, %Y}]"
    }

    proc _time_to_mins {t} {
        set parts [split $t ":"]
        set h [scan [lindex $parts 0] %d]
        set m [scan [lindex $parts 1] %d]
        if {$h eq ""} { set h 0 }
        if {$m eq ""} { set m 0 }
        return [expr {$h * 60 + $m}]
    }

    proc _paid_hours {start end breakMins} {
        set s [_time_to_mins $start]
        set e [_time_to_mins $end]
        if {$e <= $s} { incr e 1440 }
        set mins [expr {$e - $s - $breakMins}]
        if {$mins < 0} { set mins 0 }
        return [expr {round(($mins / 60.0) * 100.0) / 100.0}]
    }

    proc _is_night {start end} {
        set s [_time_to_mins $start]
        set e [_time_to_mins $end]
        return [expr {$s >= 1200 || $e <= $s ? 1 : 0}]
    }

    proc _shift_interval_mins {workDate start end} {
        set base [expr {[clock scan $workDate -format "%Y-%m-%d"] / 60}]
        set s [_time_to_mins $start]
        set e [_time_to_mins $end]
        if {$e <= $s} { incr e 1440 }
        return [list [expr {$base + $s}] [expr {$base + $e}]]
    }

    proc _holidays_for {year {country US}} {
        set y $year
        if {$y < 2001 || $y > 2099} { set y [clock format [clock seconds] -format "%Y"] }
        set c [string toupper $country]
        return [list \
            [dict create date "${y}-01-01" name "New Year's Day" country $c] \
            [dict create date "${y}-01-19" name "Martin Luther King Jr. Day" country $c] \
            [dict create date "${y}-02-16" name "Presidents' Day" country $c] \
            [dict create date "${y}-05-25" name "Memorial Day" country $c] \
            [dict create date "${y}-06-19" name "Juneteenth" country $c] \
            [dict create date "${y}-07-04" name "Independence Day" country $c] \
            [dict create date "${y}-09-07" name "Labor Day" country $c] \
            [dict create date "${y}-11-11" name "Veterans Day" country $c] \
            [dict create date "${y}-11-26" name "Thanksgiving Day" country $c] \
            [dict create date "${y}-12-25" name "Christmas Day" country $c]]
    }

    proc _export_dir {} {
        variable data_dir
        set d [file join $data_dir exports]
        file mkdir $d
        return $d
    }

    proc _ensure_db {projectDir} {
        variable data_dir
        # The database is the one of lyn.json, and files go to storage/. ROSTER_DATA_DIR puts both in another folder
        set dir [::lyn::env::get ROSTER_DATA_DIR ""]
        set data_dir [expr {$dir ne "" ? $dir : [file join $projectDir storage]}]
        file mkdir $data_dir
        if {$dir ne ""} { ::lyn::db::connect "sqlite:[file join $dir roster.sqlite]" }
        _init_schema
        _seed_if_empty
    }

    proc _init_schema {} {
        ::lyn::db::execute {CREATE TABLE IF NOT EXISTS departments (id INTEGER PRIMARY KEY AUTOINCREMENT, code TEXT NOT NULL UNIQUE, name TEXT NOT NULL, color TEXT NOT NULL, min_daily_staff INTEGER NOT NULL DEFAULT 2, weekly_budget REAL NOT NULL DEFAULT 6000.0)}
        ::lyn::db::execute {CREATE TABLE IF NOT EXISTS employees (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, email TEXT NOT NULL UNIQUE, password_hash TEXT NOT NULL, role TEXT NOT NULL DEFAULT 'staff', title TEXT NOT NULL, department_id INTEGER NOT NULL, hourly_rate REAL NOT NULL DEFAULT 32.0, max_hours_week REAL NOT NULL DEFAULT 40.0, skills TEXT NOT NULL DEFAULT '', active INTEGER NOT NULL DEFAULT 1)}
        ::lyn::db::execute {CREATE TABLE IF NOT EXISTS shifts (id INTEGER PRIMARY KEY AUTOINCREMENT, work_date TEXT NOT NULL, start_time TEXT NOT NULL, end_time TEXT NOT NULL, break_mins INTEGER NOT NULL DEFAULT 30, department_id INTEGER NOT NULL, employee_id INTEGER, role_label TEXT NOT NULL DEFAULT 'General', status TEXT NOT NULL DEFAULT 'draft', notes TEXT NOT NULL DEFAULT '')}
        ::lyn::db::execute {CREATE TABLE IF NOT EXISTS time_off (id INTEGER PRIMARY KEY AUTOINCREMENT, employee_id INTEGER NOT NULL, start_date TEXT NOT NULL, end_date TEXT NOT NULL, kind TEXT NOT NULL DEFAULT 'pto', status TEXT NOT NULL DEFAULT 'pending', reason TEXT NOT NULL DEFAULT '', reviewed_by INTEGER, created_at TEXT NOT NULL)}
        ::lyn::db::execute {CREATE TABLE IF NOT EXISTS swap_requests (id INTEGER PRIMARY KEY AUTOINCREMENT, shift_id INTEGER NOT NULL, requester_id INTEGER NOT NULL, target_employee_id INTEGER, status TEXT NOT NULL DEFAULT 'pending', reason TEXT NOT NULL DEFAULT '', reviewed_by INTEGER, created_at TEXT NOT NULL)}
        ::lyn::db::execute {CREATE TABLE IF NOT EXISTS audit_logs (id INTEGER PRIMARY KEY AUTOINCREMENT, actor_name TEXT NOT NULL, action TEXT NOT NULL, summary TEXT NOT NULL, created_at TEXT NOT NULL)}
        ::lyn::queue::ensure_tables
    }

    proc _seed_if_empty {} {
        if {[_cnt departments] > 0} { return }
        set pw [::lyn::auth::hash "demo1234"]
        set now [::lyn::util::datetime_iso]
        set mon [_monday_of ""]

        ::lyn::db::transaction {
            set depts {
                {ER  "Emergency"    "#ef4444" 3 9200.0}
                {ICU "Intensive"    "#6366f1" 2 7800.0}
                {PED "Pediatrics"   "#10b981" 2 6400.0}
                {OPS "Operations"   "#f59e0b" 2 5800.0}
                {LAB "Diagnostics"  "#0ea5e9" 2 5200.0}
            }
            set deptIds [dict create]
            foreach d $depts {
                lassign $d code name color minStaff budget
                set did [_ins departments [dict create code $code name $name color $color min_daily_staff $minStaff weekly_budget $budget]]
                dict set deptIds $code $did
            }

            set emps {
                {"Elena Vance"    "elena@shiftgrid.io"   manager    "Operations Director"   ER  58.0 40.0 "RN,ACLS,Lead,Triage"}
                {"Marcus Reid"    "marcus@shiftgrid.io"  supervisor "Charge Nurse"          ER  46.0 40.0 "RN,ACLS,Trauma"}
                {"Priya Patel"    "priya@shiftgrid.io"   staff      "ER Nurse"              ER  42.0 36.0 "RN,Triage,Pediatric"}
                {"Devon Brooks"   "devon@shiftgrid.io"   staff      "ER Tech"               ER  31.0 40.0 "EMT,Phlebotomy"}
                {"Hannah Kim"     "hannah@shiftgrid.io"  supervisor "ICU Lead"              ICU 51.0 40.0 "RN,CCRN,Vent"}
                {"Omar Hassan"    "omar@shiftgrid.io"    staff      "Critical Care RN"      ICU 44.0 36.0 "RN,CCRN,ACLS"}
                {"Chloe Bennett"  "chloe@shiftgrid.io"   staff      "Respiratory Therapist" ICU 39.0 40.0 "RRT,Vent"}
                {"Sofia Morales"  "sofia@shiftgrid.io"   staff      "Pediatric RN"          PED 41.0 36.0 "RN,PALS"}
                {"Liam O'Connor"  "liam@shiftgrid.io"    staff      "Pediatric Specialist"  PED 38.0 40.0 "RN,PALS,Triage"}
                {"Nadia Chen"     "nadia@shiftgrid.io"   staff      "Floor Coordinator"     OPS 34.0 40.0 "Ops,Dispatch"}
                {"Tyler Grant"    "tyler@shiftgrid.io"   staff      "Logistics Lead"        OPS 32.0 40.0 "Ops,Supply"}
                {"Aisha Bello"    "aisha@shiftgrid.io"   staff      "Lab Technologist"      LAB 37.0 40.0 "MLS,Micro,Phlebotomy"}
            }
            set empIds [dict create]
            set idx 0
            foreach e $emps {
                incr idx
                lassign $e name email role title dcode rate maxh skills
                set eid [_ins employees [dict create \
                    name $name email $email password_hash $pw role $role title $title \
                    department_id [dict get $deptIds $dcode] hourly_rate $rate max_hours_week $maxh \
                    skills $skills active 1]]
                dict set empIds $idx $eid
            }

            set shiftSpecs {
                {0 "07:00" "15:00" 30 ER  1 "Charge Lead"       published ""}
                {0 "07:00" "15:00" 30 ER  2 "Trauma RN"         published ""}
                {0 "15:00" "23:00" 30 ER  3 "Triage RN"         published ""}
                {0 "23:00" "07:00" 30 ER  4 "Night Tech"        published "Overnight coverage"}
                {0 "07:00" "19:00" 30 ICU 5 "ICU Charge"        published ""}
                {0 "19:00" "07:00" 30 ICU 6 "Night ICU RN"      published ""}
                {0 "08:00" "16:00" 30 PED 8 "Pediatric RN"      published ""}
                {0 "08:00" "16:00" 30 OPS 10 "Floor Coord"      published ""}
                {0 "07:30" "15:30" 30 LAB 12 "Lab Tech"         published ""}
                {1 "07:00" "15:00" 30 ER  1 "Charge Lead"       published ""}
                {1 "07:00" "15:00" 30 ER  2 "Trauma RN"         published ""}
                {1 "15:00" "23:00" 30 ER  3 "Triage RN"         published ""}
                {1 "07:00" "19:00" 30 ICU 5 "ICU Charge"        published ""}
                {1 "07:00" "15:00" 30 ICU 7 "Respiratory"       published ""}
                {1 "08:00" "16:00" 30 PED 9 "Pediatric Spec"    published ""}
                {1 "08:00" "16:00" 30 OPS 11 "Logistics"        published ""}
                {1 "07:30" "15:30" 30 LAB 12 "Lab Tech"         published ""}
                {2 "07:00" "15:00" 30 ER  1 "Charge Lead"       published ""}
                {2 "15:00" "23:00" 30 ER  2 "Trauma RN"         published ""}
                {2 "23:00" "07:00" 30 ER  4 "Night Tech"        published ""}
                {2 "07:00" "19:00" 30 ICU 6 "Critical Care RN"  published ""}
                {2 "08:00" "16:00" 30 PED 8 "Pediatric RN"      published ""}
                {2 "08:00" "16:00" 30 OPS 10 "Floor Coord"      published ""}
                {2 "15:00" "23:00" 30 ER  "" "Open Triage RN"   draft     "Open shift for claim"}
                {3 "07:00" "15:00" 30 ER  1 "Charge Lead"       published ""}
                {3 "07:00" "15:00" 30 ER  3 "Triage RN"         published ""}
                {3 "07:00" "19:00" 30 ICU 5 "ICU Charge"        published ""}
                {3 "07:00" "15:00" 30 ICU 7 "Respiratory"       published ""}
                {3 "08:00" "16:00" 30 PED 9 "Pediatric Spec"    published ""}
                {3 "08:00" "16:00" 30 OPS 11 "Logistics"        published ""}
                {3 "07:30" "15:30" 30 LAB 12 "Lab Tech"         published ""}
                {3 "19:00" "07:00" 30 ICU "" "Open Night ICU"   draft     "Needs CCRN"}
                {4 "07:00" "15:00" 30 ER  2 "Trauma RN"         published ""}
                {4 "15:00" "23:00" 30 ER  3 "Triage RN"         draft     ""}
                {4 "23:00" "07:00" 30 ER  4 "Night Tech"        draft     ""}
                {4 "07:00" "19:00" 30 ICU 6 "Critical Care RN"  published ""}
                {4 "08:00" "16:00" 30 PED 8 "Pediatric RN"      published ""}
                {4 "08:00" "16:00" 30 OPS 10 "Floor Coord"      draft     ""}
                {4 "07:30" "15:30" 30 LAB 12 "Lab Tech"         draft     ""}
                {5 "07:00" "15:00" 30 ER  2 "Weekend Charge"    draft     ""}
                {5 "07:00" "15:00" 30 ICU 7 "Respiratory"       draft     ""}
                {5 "08:00" "16:00" 30 PED 9 "Weekend Peds"      draft     ""}
                {5 "15:00" "23:00" 30 OPS "" "Open Weekend Ops" draft     "Open shift"}
                {6 "07:00" "15:00" 30 ER  4 "Weekend Tech"      draft     ""}
                {6 "08:00" "16:00" 30 OPS 11 "Weekend Supply"   draft     ""}
                {6 "08:00" "16:00" 30 LAB "" "Open Lab Shift"   draft     "Open weekend lab"}
            }
            set firstShiftId 0; set secondShiftId 0
            foreach sp $shiftSpecs {
                lassign $sp dayOff st et brk dcode eidx roleLbl status notes
                set eid [expr {$eidx eq "" ? "" : [dict get $empIds $eidx]}]
                set sid [_ins shifts [dict create \
                    work_date [_add_days $mon $dayOff] start_time $st end_time $et break_mins $brk \
                    department_id [dict get $deptIds $dcode] employee_id $eid role_label $roleLbl \
                    status $status notes $notes]]
                if {$firstShiftId == 0 && $eidx == 3} { set firstShiftId $sid }
                if {$secondShiftId == 0 && $eidx == 8} { set secondShiftId $sid }
            }

            _ins time_off [dict create employee_id [dict get $empIds 3] start_date [_add_days $mon 5] end_date [_add_days $mon 6] kind pto status approved reason "Family weekend trip" reviewed_by [dict get $empIds 1] created_at $now]
            _ins time_off [dict create employee_id [dict get $empIds 7] start_date [_add_days $mon 8] end_date [_add_days $mon 9] kind pto status pending reason "Annual vacation days" reviewed_by "" created_at $now]
            _ins time_off [dict create employee_id [dict get $empIds 10] start_date [_add_days $mon 4] end_date [_add_days $mon 4] kind medical status pending reason "Dental appointment" reviewed_by "" created_at $now]

            _ins swap_requests [dict create shift_id $firstShiftId requester_id [dict get $empIds 3] target_employee_id [dict get $empIds 2] status pending reason "Need to attend pediatric workshop" reviewed_by "" created_at $now]
            _ins swap_requests [dict create shift_id $secondShiftId requester_id [dict get $empIds 8] target_employee_id [dict get $empIds 9] status pending reason "Swapping Monday clinic shift" reviewed_by "" created_at $now]

            _ins audit_logs [dict create actor_name "Elena Vance" action "roster.seeded" summary "Initialized ShiftGrid schedule with 5 departments, 12 staff, and 46 shifts" created_at $now]
        }
    }

    proc _log_audit {action summary} {
        set u [current_persona]
        set actor [expr {$u ne "" ? [dict get $u name] : "System"}]
        _ins audit_logs [dict create actor_name $actor action $action summary $summary created_at [::lyn::util::datetime_iso]]
    }

    proc _public_emp {row} {
        set d [dict remove $row password_hash]
        dict set d id [::lyn::util::as_int [dict get $d id]]
        dict set d department_id [::lyn::util::as_int [dict get $d department_id]]
        dict set d active [::lyn::util::as_int [dict get $d active]]
        return $d
    }

    proc current_persona {} {
        set uid [::lyn::auth::session_id]
        if {$uid ne ""} {
            set r [_q1 {SELECT * FROM employees WHERE id = ? AND active = 1} [list $uid]]
            if {$r ne ""} { return [_public_emp $r] }
        }
        return ""
    }

    # The gate of # @Auth("manage_roster")
    proc _can_manage {u args} { return [expr {$u ne "" && [dict get $u role] in {manager supervisor}}] }
    proc _is_manager {} { return [_can_manage [current_persona]] }

    # For pages: who is signed in, or off to the sign-in page
    proc page_user {} {
        set u [current_persona]
        if {$u eq ""} { Page::redirect /login }
        return $u
    }

    # One-press demo accounts, without a password. In production only with DEMO_LOGIN=on.
    proc demo_login {} { return [expr {![::lyn::env::is_production] || [::lyn::env::get DEMO_LOGIN off] eq "on"}] }

    proc demo_accounts {} {
        set rows [::lyn::db::query {SELECT e.*, d.code AS dept_code, d.name AS dept_name FROM employees e JOIN departments d ON d.id = e.department_id ORDER BY e.id ASC}]
        set out [list]
        foreach r $rows { lappend out [_public_emp $r] }
        return $out
    }

    proc _emp_to_jval {e} { return [::lyn::json::from_dict $e {id department_id active} {hourly_rate max_hours_week}] }
    proc _dept_to_jval {d} { return [::lyn::json::from_dict $d {id min_daily_staff} {weekly_budget}] }

    proc _shift_to_jval {s} {
        set hrs [_paid_hours [dict get $s start_time] [dict get $s end_time] [::lyn::util::as_int [dict get $s break_mins]]]
        set obj [dict create \
            id [::lyn::json::jint [dict get $s id]] \
            work_date [::lyn::json::jstr [dict get $s work_date]] \
            start_time [::lyn::json::jstr [dict get $s start_time]] \
            end_time [::lyn::json::jstr [dict get $s end_time]] \
            break_mins [::lyn::json::jint [dict get $s break_mins]] \
            department_id [::lyn::json::jint [dict get $s department_id]] \
            employee_id [expr {[dict get $s employee_id] eq "" ? [::lyn::json::jnull] : [::lyn::json::jint [dict get $s employee_id]]}] \
            role_label [::lyn::json::jstr [dict get $s role_label]] \
            status [::lyn::json::jstr [dict get $s status]] \
            notes [::lyn::json::jstr [dict get $s notes]] \
            paid_hours [::lyn::json::jdouble $hrs] \
            is_night [::lyn::json::jbool [_is_night [dict get $s start_time] [dict get $s end_time]]]]
        if {[dict exists $s dept_code]} { dict set obj dept_code [::lyn::json::jstr [dict get $s dept_code]] }
        if {[dict exists $s dept_color]} { dict set obj dept_color [::lyn::json::jstr [dict get $s dept_color]] }
        return [::lyn::json::jobj $obj]
    }

    proc _pending_count {} {
        return [expr {[_cnt time_off {status pending}] + [_cnt swap_requests {status pending}]}]
    }

    proc _check_conflicts {empId workDate startTime endTime breakMins {excludeShiftId 0}} {
        variable min_rest_hours
        set blockers [list]; set warnings [list]
        if {$empId eq "" || $empId == 0} {
            return [dict create ok 1 blockers $blockers warnings $warnings projectedHours 0.0 overtimeHours 0.0]
        }
        set emp [_q1 {SELECT * FROM employees WHERE id = ?} [list $empId]]
        if {$emp eq ""} {
            return [dict create ok 0 blockers [list "Employee not found."] warnings $warnings projectedHours 0.0 overtimeHours 0.0]
        }
        lassign [_shift_interval_mins $workDate $startTime $endTime] newStart newEnd
        set newPaid [_paid_hours $startTime $endTime $breakMins]

        set ptos [::lyn::db::query {SELECT * FROM time_off WHERE employee_id = ? AND status = 'approved' AND start_date <= ? AND end_date >= ?} [list $empId $workDate $workDate]]
        if {[llength $ptos] > 0} {
            lappend blockers "[dict get $emp name] has approved time off on ${workDate}."
        }

        set prevDay [_add_days $workDate -1]
        set nextDay [_add_days $workDate 1]
        set nearShifts [::lyn::db::query {SELECT * FROM shifts WHERE employee_id = ? AND work_date >= ? AND work_date <= ?} [list $empId $prevDay $nextDay]]
        foreach s $nearShifts {
            if {[dict get $s id] == $excludeShiftId} { continue }
            lassign [_shift_interval_mins [dict get $s work_date] [dict get $s start_time] [dict get $s end_time]] exStart exEnd
            if {$newStart < $exEnd && $exStart < $newEnd} {
                lappend blockers "Overlaps existing shift on [dict get $s work_date] ([dict get $s start_time]–[dict get $s end_time])."
            } else {
                set gapMins [expr {$newStart >= $exEnd ? ($newStart - $exEnd) : ($exStart - $newEnd)}]
                set gapHrs [expr {round(($gapMins / 60.0) * 10.0) / 10.0}]
                if {$gapHrs < $min_rest_hours} {
                    lappend warnings "Only ${gapHrs}h rest gap from shift on [dict get $s work_date] (policy minimum ${min_rest_hours}h)."
                }
            }
        }

        set mon [_monday_of $workDate]
        set sun [_add_days $mon 6]
        set weekShifts [::lyn::db::query {SELECT * FROM shifts WHERE employee_id = ? AND work_date >= ? AND work_date <= ?} [list $empId $mon $sun]]
        set existingHrs 0.0
        foreach s $weekShifts {
            if {[dict get $s id] == $excludeShiftId} { continue }
            set existingHrs [expr {$existingHrs + [_paid_hours [dict get $s start_time] [dict get $s end_time] [::lyn::util::as_int [dict get $s break_mins]]]}]
        }
        set projected [expr {round(($existingHrs + $newPaid) * 10.0) / 10.0}]
        set maxH [expr {double([dict get $emp max_hours_week])}]
        set ot [expr {$projected > $maxH ? round(($projected - $maxH) * 10.0) / 10.0 : 0.0}]
        if {$ot > 0.0} {
            lappend warnings "Projected ${projected}h exceeds ${maxH}h cap (+${ot}h overtime at 1.5x)."
        }

        return [dict create ok [expr {[llength $blockers] == 0 ? 1 : 0}] blockers $blockers warnings $warnings projectedHours $projected overtimeHours $ot]
    }

    proc _week_forecast_dict {weekStr} {
        variable overtime_multiplier
        set mon [_monday_of $weekStr]; set sun [_add_days $mon 6]; set days [_week_days $mon]
        set depts [::lyn::db::query {SELECT * FROM departments ORDER BY id ASC}]
        set emps [dict create]
        foreach e [::lyn::db::query {SELECT * FROM employees}] { dict set emps [dict get $e id] $e }
        set shifts [::lyn::db::query {SELECT * FROM shifts WHERE work_date >= ? AND work_date <= ?} [list $mon $sun]]

        set totalTarget 0; set totalBudget 0.0
        foreach d $depts {
            incr totalTarget [::lyn::util::as_int [dict get $d min_daily_staff]]
            set totalBudget [expr {$totalBudget + double([dict get $d weekly_budget])}]
        }
        set byDay [dict create]
        foreach d $days { dict set byDay [dict get $d date] [dict create date [dict get $d date] dow [dict get $d dow] assigned 0 open 0 target $totalTarget] }

        set empHrs [dict create]; set openCount 0; set draftCount 0; set pubCount 0
        foreach s $shifts {
            set wd [dict get $s work_date]
            if {[dict get $s status] eq "draft"} { incr draftCount } elseif {[dict get $s status] eq "published"} { incr pubCount }
            if {[dict get $s employee_id] eq ""} {
                incr openCount
                if {[dict exists $byDay $wd]} { dict set byDay $wd open [expr {[dict get $byDay $wd open] + 1}] }
                continue
            }
            if {[dict exists $byDay $wd]} { dict set byDay $wd assigned [expr {[dict get $byDay $wd assigned] + 1}] }
            set eid [dict get $s employee_id]
            set cur [expr {[dict exists $empHrs $eid] ? [dict get $empHrs $eid] : 0.0}]
            dict set empHrs $eid [expr {$cur + [_paid_hours [dict get $s start_time] [dict get $s end_time] [::lyn::util::as_int [dict get $s break_mins]]]}]
        }

        set cost 0.0; set otHrs 0.0; set otEmps 0; set totalHrs 0.0
        dict for {eid hrs} $empHrs {
            set totalHrs [expr {$totalHrs + $hrs}]
            if {![dict exists $emps $eid]} { continue }
            set emp [dict get $emps $eid]
            set cap [expr {double([dict get $emp max_hours_week])}]
            set rate [expr {double([dict get $emp hourly_rate])}]
            set reg [expr {$hrs < $cap ? $hrs : $cap}]
            set ot [expr {$hrs > $cap ? ($hrs - $cap) : 0.0}]
            if {$ot > 0.0} { incr otEmps; set otHrs [expr {$otHrs + $ot}] }
            set cost [expr {$cost + ($reg * $rate) + ($ot * $rate * $overtime_multiplier)}]
        }

        set understaffed 0; set dailyList [list]
        foreach d $days {
            set ds [dict get $byDay [dict get $d date]]
            if {[dict get $ds assigned] < [dict get $ds target]} { incr understaffed }
            lappend dailyList $ds
        }
        set pct [expr {$totalBudget > 0 ? int(round(($cost / $totalBudget) * 100.0)) : 0}]
        return [dict create \
            week $mon weekLabel [_week_range_label $mon] \
            totalBudget [expr {round($totalBudget * 100.0) / 100.0}] \
            projectedCost [expr {round($cost * 100.0) / 100.0}] \
            budgetPct $pct totalHours [expr {round($totalHrs * 10.0) / 10.0}] \
            overtimeHours [expr {round($otHrs * 10.0) / 10.0}] overtimeEmployees $otEmps \
            openCount $openCount draftCount $draftCount publishedCount $pubCount \
            understaffedDays $understaffed daily $dailyList]
    }

    proc _forecast_to_jval {f} {
        set dArr [list]
        foreach d [dict get $f daily] { lappend dArr [::lyn::json::from_dict $d {assigned open target}] }
        return [::lyn::json::jobj [dict create \
            week [::lyn::json::jstr [dict get $f week]] weekLabel [::lyn::json::jstr [dict get $f weekLabel]] \
            totalBudget [::lyn::json::jdouble [dict get $f totalBudget]] \
            projectedCost [::lyn::json::jdouble [dict get $f projectedCost]] \
            budgetPct [::lyn::json::jint [dict get $f budgetPct]] \
            totalHours [::lyn::json::jdouble [dict get $f totalHours]] \
            overtimeHours [::lyn::json::jdouble [dict get $f overtimeHours]] \
            overtimeEmployees [::lyn::json::jint [dict get $f overtimeEmployees]] \
            openCount [::lyn::json::jint [dict get $f openCount]] \
            draftCount [::lyn::json::jint [dict get $f draftCount]] \
            publishedCount [::lyn::json::jint [dict get $f publishedCount]] \
            understaffedDays [::lyn::json::jint [dict get $f understaffedDays]] \
            daily [::lyn::json::jarr $dArr]]]
    }

    proc list_week_roster_jval {{weekStr ""}} {
        set mon [_monday_of $weekStr]; set sun [_add_days $mon 6]; set days [_week_days $mon]
        set year [lindex [split $mon "-"] 0]
        set holMap [dict create]
        foreach h [_holidays_for $year US] { dict set holMap [dict get $h date] [dict get $h name] }

        set dayJvals [list]
        foreach d $days {
            set dt [dict get $d date]
            set hol [expr {[dict exists $holMap $dt] ? [dict get $holMap $dt] : ""}]
            lappend dayJvals [::lyn::json::jobj [dict create \
                date [::lyn::json::jstr $dt] dow [::lyn::json::jstr [dict get $d dow]] \
                label [::lyn::json::jstr [dict get $d label]] isToday [::lyn::json::jbool [dict get $d isToday]] \
                isWeekend [::lyn::json::jbool [dict get $d isWeekend]] holiday [::lyn::json::jstr $hol]]]
        }

        set deptJvals [list]
        foreach d [::lyn::db::query {SELECT * FROM departments ORDER BY id ASC}] { lappend deptJvals [_dept_to_jval $d] }

        set shifts [::lyn::db::query {SELECT s.*, d.code AS dept_code, d.color AS dept_color FROM shifts s JOIN departments d ON d.id = s.department_id WHERE s.work_date >= ? AND s.work_date <= ? ORDER BY s.work_date ASC, s.start_time ASC} [list $mon $sun]]
        set shiftJvals [list]; set empHours [dict create]
        foreach s $shifts {
            lappend shiftJvals [_shift_to_jval $s]
            if {[dict get $s employee_id] ne ""} {
                set eid [dict get $s employee_id]
                set cur [expr {[dict exists $empHours $eid] ? [dict get $empHours $eid] : 0.0}]
                dict set empHours $eid [expr {$cur + [_paid_hours [dict get $s start_time] [dict get $s end_time] [::lyn::util::as_int [dict get $s break_mins]]]}]
            }
        }

        set empJvals [list]
        foreach e [::lyn::db::query {SELECT e.*, d.code AS dept_code, d.color AS dept_color FROM employees e JOIN departments d ON d.id = e.department_id WHERE e.active = 1 ORDER BY e.department_id ASC, e.id ASC}] {
            set pe [_public_emp $e]
            set eid [dict get $pe id]
            set hrs [expr {[dict exists $empHours $eid] ? round([dict get $empHours $eid] * 10.0) / 10.0 : 0.0}]
            set maxh [expr {double([dict get $pe max_hours_week])}]
            set pct [expr {$maxh > 0 ? int(round(($hrs / $maxh) * 100.0)) : 0}]
            lappend empJvals [::lyn::json::jobj [dict create \
                id [::lyn::json::jint $eid] name [::lyn::json::jstr [dict get $pe name]] \
                email [::lyn::json::jstr [dict get $pe email]] role [::lyn::json::jstr [dict get $pe role]] \
                title [::lyn::json::jstr [dict get $pe title]] department_id [::lyn::json::jint [dict get $pe department_id]] \
                dept_code [::lyn::json::jstr [dict get $pe dept_code]] dept_color [::lyn::json::jstr [dict get $pe dept_color]] \
                hourly_rate [::lyn::json::jdouble [dict get $pe hourly_rate]] max_hours_week [::lyn::json::jdouble $maxh] \
                skills [::lyn::json::jstr [dict get $pe skills]] week_hours [::lyn::json::jdouble $hrs] \
                util_pct [::lyn::json::jint $pct] is_overtime [::lyn::json::jbool [expr {$hrs > $maxh}]]]]
        }

        set ptoJvals [list]
        foreach p [::lyn::db::query {SELECT * FROM time_off WHERE status = 'approved' AND start_date <= ? AND end_date >= ?} [list $sun $mon]] {
            lappend ptoJvals [::lyn::json::from_dict $p {id employee_id}]
        }

        return [::lyn::json::jobj [dict create \
            week [::lyn::json::jstr $mon] prevWeek [::lyn::json::jstr [_add_days $mon -7]] \
            nextWeek [::lyn::json::jstr [_add_days $mon 7]] weekLabel [::lyn::json::jstr [_week_range_label $mon]] \
            days [::lyn::json::jarr $dayJvals] departments [::lyn::json::jarr $deptJvals] \
            employees [::lyn::json::jarr $empJvals] shifts [::lyn::json::jarr $shiftJvals] \
            timeOff [::lyn::json::jarr $ptoJvals] forecast [_forecast_to_jval [_week_forecast_dict $mon]] \
            isManager [::lyn::json::jbool [_is_manager]]]]
    }

    proc list_requests_jval {} {
        set sArr [list]
        foreach r [::lyn::db::query {SELECT sr.*, s.work_date, s.start_time, s.end_time, s.role_label, d.code AS dept_code, req.name AS requester_name, COALESCE(tgt.name, 'Any Qualified') AS target_name FROM swap_requests sr JOIN shifts s ON s.id = sr.shift_id JOIN departments d ON d.id = s.department_id JOIN employees req ON req.id = sr.requester_id LEFT JOIN employees tgt ON tgt.id = sr.target_employee_id ORDER BY CASE sr.status WHEN 'pending' THEN 0 ELSE 1 END, sr.id DESC}] {
            lappend sArr [::lyn::json::from_dict $r {id shift_id requester_id}]
        }
        set pArr [list]
        foreach r [::lyn::db::query {SELECT t.*, e.name AS employee_name, d.code AS dept_code FROM time_off t JOIN employees e ON e.id = t.employee_id JOIN departments d ON d.id = e.department_id ORDER BY CASE t.status WHEN 'pending' THEN 0 ELSE 1 END, t.id DESC}] {
            lappend pArr [::lyn::json::from_dict $r {id employee_id}]
        }
        set myShifts [list]
        set u [current_persona]
        if {$u ne ""} {
            foreach r [::lyn::db::query {SELECT s.*, d.code AS dept_code FROM shifts s JOIN departments d ON d.id = s.department_id WHERE s.employee_id = ? ORDER BY s.work_date ASC LIMIT 20} [list [dict get $u id]]] {
                lappend myShifts [_shift_to_jval $r]
            }
        }
        set peers [list]
        foreach e [::lyn::db::query {SELECT id, name, role, title FROM employees WHERE active = 1 ORDER BY name ASC}] {
            lappend peers [::lyn::json::from_dict $e {id}]
        }
        return [::lyn::json::jobj [dict create \
            swaps [::lyn::json::jarr $sArr] timeOff [::lyn::json::jarr $pArr] \
            myShifts [::lyn::json::jarr $myShifts] employees [::lyn::json::jarr $peers] \
            pendingCount [::lyn::json::jint [_pending_count]] isManager [::lyn::json::jbool [_is_manager]]]]
    }

    proc list_staff_jval {} {
        set dArr [list]
        foreach d [::lyn::db::query {SELECT * FROM departments ORDER BY id ASC}] {
            dict set d staff_count [_cnt employees [dict create department_id [dict get $d id] active 1]]
            lappend dArr [::lyn::json::from_dict $d {id min_daily_staff staff_count} {weekly_budget}]
        }
        set eArr [list]
        foreach e [::lyn::db::query {SELECT e.*, d.code AS dept_code, d.name AS dept_name, d.color AS dept_color FROM employees e JOIN departments d ON d.id = e.department_id ORDER BY e.active DESC, e.department_id ASC, e.id ASC}] {
            lappend eArr [_emp_to_jval [_public_emp $e]]
        }
        return [::lyn::json::jobj [dict create departments [::lyn::json::jarr $dArr] employees [::lyn::json::jarr $eArr] isManager [::lyn::json::jbool [_is_manager]]]]
    }

    proc get_analytics_jval {{weekStr ""}} {
        set mon [_monday_of $weekStr]; set sun [_add_days $mon 6]
        set fc [_week_forecast_dict $mon]
        set depts [::lyn::db::query {SELECT * FROM departments ORDER BY id ASC}]
        set shifts [::lyn::db::query {SELECT s.*, e.hourly_rate FROM shifts s LEFT JOIN employees e ON e.id = s.employee_id WHERE s.work_date >= ? AND s.work_date <= ?} [list $mon $sun]]

        set deptSpend [dict create]; set deptHours [dict create]; set deptShifts [dict create]
        foreach s $shifts {
            set did [dict get $s department_id]
            dict set deptShifts $did [expr {([dict exists $deptShifts $did] ? [dict get $deptShifts $did] : 0) + 1}]
            if {[dict get $s employee_id] eq ""} { continue }
            set h [_paid_hours [dict get $s start_time] [dict get $s end_time] [::lyn::util::as_int [dict get $s break_mins]]]
            set rate [expr {[dict get $s hourly_rate] ne "" ? double([dict get $s hourly_rate]) : 35.0}]
            dict set deptHours $did [expr {([dict exists $deptHours $did] ? [dict get $deptHours $did] : 0.0) + $h}]
            dict set deptSpend $did [expr {([dict exists $deptSpend $did] ? [dict get $deptSpend $did] : 0.0) + ($h * $rate)}]
        }

        set bArr [list]
        foreach d $depts {
            set did [dict get $d id]
            set sp [expr {[dict exists $deptSpend $did] ? round([dict get $deptSpend $did] * 100.0) / 100.0 : 0.0}]
            set hr [expr {[dict exists $deptHours $did] ? round([dict get $deptHours $did] * 10.0) / 10.0 : 0.0}]
            set sc [expr {[dict exists $deptShifts $did] ? [dict get $deptShifts $did] : 0}]
            set bud [expr {double([dict get $d weekly_budget])}]
            set pct [expr {$bud > 0 ? int(round(($sp / $bud) * 100.0)) : 0}]
            lappend bArr [::lyn::json::jobj [dict create \
                id [::lyn::json::jint $did] code [::lyn::json::jstr [dict get $d code]] \
                name [::lyn::json::jstr [dict get $d name]] color [::lyn::json::jstr [dict get $d color]] \
                budget [::lyn::json::jdouble $bud] spend [::lyn::json::jdouble $sp] \
                hours [::lyn::json::jdouble $hr] shifts [::lyn::json::jint $sc] pct [::lyn::json::jint $pct]]]
        }
        set lArr [list]
        foreach l [::lyn::db::query {SELECT * FROM audit_logs ORDER BY id DESC LIMIT 20}] { lappend lArr [::lyn::json::from_dict $l {id}] }
        return [::lyn::json::jobj [dict create \
            week [::lyn::json::jstr $mon] weekLabel [::lyn::json::jstr [_week_range_label $mon]] \
            forecast [_forecast_to_jval $fc] departments [::lyn::json::jarr $bArr] \
            auditLogs [::lyn::json::jarr $lArr] isManager [::lyn::json::jbool [_is_manager]]]]
    }

    # --- Queue Jobs ---
    proc _job_auto_schedule {payload jobCtx} {
        set jobId [dict get $jobCtx id]
        set mon [_monday_of [expr {[dict exists $payload week] ? [dict get $payload week] : ""}]]
        set sun [_add_days $mon 6]
        set openShifts [::lyn::db::query {SELECT * FROM shifts WHERE employee_id IS NULL AND work_date >= ? AND work_date <= ? ORDER BY work_date ASC} [list $mon $sun]]
        set total [llength $openShifts]; set assigned 0; set details [list]
        ::lyn::queue::update_progress $jobId running 10 "Scanning ${total} open shifts for week ${mon}"
        foreach sh $openShifts {
            set cands [::lyn::db::query {SELECT * FROM employees WHERE department_id = ? AND active = 1 ORDER BY hourly_rate ASC} [list [dict get $sh department_id]]]
            set picked ""
            foreach c $cands {
                set chk [_check_conflicts [dict get $c id] [dict get $sh work_date] [dict get $sh start_time] [dict get $sh end_time] [::lyn::util::as_int [dict get $sh break_mins]] [dict get $sh id]]
                if {[dict get $chk ok]} { set picked $c; break }
            }
            if {$picked ne ""} {
                _upd shifts [dict create employee_id [dict get $picked id]] [dict create id [dict get $sh id]]
                incr assigned
                lappend details "Assigned [dict get $sh work_date] -> [dict get $picked name]"
            }
        }
        _log_audit "schedule.auto_fill" "Auto-scheduled ${assigned}/${total} open shifts for week ${mon}"
        set dArr [list]; foreach d $details { lappend dArr [::lyn::json::jstr $d] }
        ::lyn::queue::update_progress $jobId completed 100 "Auto-schedule complete: filled ${assigned} of ${total} open shifts." \
            [::lyn::json::obj filled [::lyn::json::jint $assigned] total [::lyn::json::jint $total] details [::lyn::json::jarr $dArr]]
        ::lyn::live::publish roster
    }

    proc _job_export_payroll {payload jobCtx} {
        variable overtime_multiplier
        set jobId [dict get $jobCtx id]
        set mon [_monday_of [expr {[dict exists $payload week] ? [dict get $payload week] : ""}]]
        set sun [_add_days $mon 6]
        ::lyn::queue::update_progress $jobId running 25 "Calculating payroll for week ${mon}"
        set emps [::lyn::db::query {SELECT e.*, d.code AS dept_code FROM employees e JOIN departments d ON d.id = e.department_id ORDER BY e.id ASC}]
        set shifts [::lyn::db::query {SELECT * FROM shifts WHERE employee_id IS NOT NULL AND work_date >= ? AND work_date <= ?} [list $mon $sun]]
        set empHrs [dict create]
        foreach s $shifts {
            set eid [dict get $s employee_id]
            set cur [expr {[dict exists $empHrs $eid] ? [dict get $empHrs $eid] : 0.0}]
            dict set empHrs $eid [expr {$cur + [_paid_hours [dict get $s start_time] [dict get $s end_time] [::lyn::util::as_int [dict get $s break_mins]]]}]
        }
        set lines [list "employee_id,name,department,role,hourly_rate,regular_hours,overtime_hours,gross_pay"]
        set grandTotal 0.0
        foreach e $emps {
            set eid [dict get $e id]
            set hrs [expr {[dict exists $empHrs $eid] ? [dict get $empHrs $eid] : 0.0}]
            set cap [expr {double([dict get $e max_hours_week])}]
            set rate [expr {double([dict get $e hourly_rate])}]
            set reg [expr {$hrs < $cap ? $hrs : $cap}]
            set ot [expr {$hrs > $cap ? ($hrs - $cap) : 0.0}]
            set pay [expr {($reg * $rate) + ($ot * $rate * $overtime_multiplier)}]
            set grandTotal [expr {$grandTotal + $pay}]
            lappend lines [_csv_row [list $eid [dict get $e name] [dict get $e dept_code] [dict get $e role] [format %.2f $rate] [format %.2f $reg] [format %.2f $ot] [format %.2f $pay]]]
        }
        set outFile [file join [_export_dir] "payroll-${jobId}.csv"]
        set fh [open $outFile w]; fconfigure $fh -encoding utf-8
        puts $fh [join $lines "\n"]; close $fh
        _log_audit "payroll.exported" "Exported payroll CSV for week ${mon} (total \$[format %.2f $grandTotal])"
        ::lyn::queue::update_progress $jobId completed 100 "Payroll CSV ready (\$[format %.2f $grandTotal])" \
            [::lyn::json::obj downloadUrl [::lyn::json::jstr "/api/payroll/${jobId}/download"] details [::lyn::json::jarr [list [::lyn::json::jstr "Exported [llength $emps] employees"]]]]
    }

    # --- REST Endpoints ---
    proc _api_health {req argsDict} {
        return [::lyn::http::response_json [::lyn::json::obj \
            ok [::lyn::json::jbool 1] app [::lyn::json::jstr "ShiftGrid"] \
            employees [::lyn::json::jint [_cnt employees]] shifts [::lyn::json::jint [_cnt shifts]]]]
    }

    proc _api_holidays {req argsDict} {
        set q [dict get $req query]
        set y [expr {[dict exists $q year] ? [::lyn::util::as_int [dict get $q year] 0] : 0}]
        set c [expr {[dict exists $q country] ? [dict get $q country] : "US"}]
        set arr [list]
        foreach h [_holidays_for $y $c] { lappend arr [::lyn::json::from_dict $h] }
        return [::lyn::http::response_json [::lyn::json::jarr $arr]]
    }

    proc _api_forecast {req argsDict} {
        set q [dict get $req query]
        set wk [expr {[dict exists $q week] ? [dict get $q week] : ""}]
        return [::lyn::http::response_json [_forecast_to_jval [_week_forecast_dict $wk]]]
    }

    proc _api_download_payroll {req argsDict} {
        set jid [::lyn::util::as_int [expr {[dict exists $argsDict jobId] ? [dict get $argsDict jobId] : 0}] 0]
        set file [file join [_export_dir] "payroll-${jid}.csv"]
        set u [current_persona]
        if {$u eq "" || ![::lyn::queue::is_owner $jid $u] || ![file isfile $file]} {
            return [::lyn::http::response_text "Payroll export #${jid} not found.\n" 404]
        }
        set fh [open $file r]; fconfigure $fh -encoding utf-8
        set body [read $fh]; close $fh
        return [::lyn::http::response 200 [list [list Content-Type "text/csv; charset=utf-8"] [list Content-Disposition "attachment; filename=\"shiftgrid-payroll-${jid}.csv\""]] $body]
    }

    proc _register_endpoints {tblVar} {
        upvar 1 $tblVar tbl
        ::lyn::routing::add_endpoint tbl [dict create method GET pattern "/api/health" name health handler ::app::roster::_api_health sourceFile app/boot.tcl]
        ::lyn::routing::add_endpoint tbl [dict create method GET pattern "/api/holidays" name holidays handler ::app::roster::_api_holidays sourceFile app/boot.tcl]
        ::lyn::routing::add_endpoint tbl [dict create method GET pattern "/api/roster/forecast" name roster_forecast attributes {requireAuth 1} handler ::app::roster::_api_forecast sourceFile app/boot.tcl]
        ::lyn::routing::add_endpoint tbl [dict create method GET pattern "/api/payroll/{jobId}/download" name download_payroll handler ::app::roster::_api_download_payroll params [list [dict create name jobId type int]] sourceFile app/boot.tcl]
    }

    proc current_persona_jval {} {
        set u [current_persona]
        if {$u eq ""} { return [::lyn::json::jnull] }
        return [_emp_to_jval $u]
    }

    proc demo_accounts_jval {} {
        # The sign-in page shows them to everybody: names and roles only
        set accs [list]
        if {![demo_login]} { return [::lyn::json::jarr $accs] }
        foreach a [demo_accounts] { lappend accs [::lyn::json::from_dict [dict create id [dict get $a id] name [dict get $a name] role [dict get $a role] title [dict get $a title]] {id}] }
        return [::lyn::json::jarr $accs]
    }

    proc owns_job {jid} {
        set u [current_persona]
        return [expr {$u ne "" && [::lyn::queue::is_owner $jid $u]}]
    }

    proc job_progress_jval {jid} {
        catch {::lyn::queue::work default 3}
        return [job_progress $jid]
    }

    proc _adm_shifts {argsDict req} {
        set out [list]
        foreach r [::lyn::db::query {SELECT id, work_date, start_time, end_time, role_label, status FROM shifts ORDER BY work_date ASC, start_time ASC LIMIT 100}] {
            lappend out [::lyn::json::from_dict $r {id}]
        }
        return [::lyn::json::jarr $out]
    }

    proc _adm_employees {argsDict req} {
        set out [list]
        foreach r [::lyn::db::query {SELECT id, name, email, role, title FROM employees ORDER BY id ASC}] {
            lappend out [::lyn::json::from_dict $r {id}]
        }
        return [::lyn::json::jarr $out]
    }

    proc _live_allow_staff {u params} { return [expr {$u ne ""}] }
    proc _live_allow_job {u params} {
        if {$u eq ""} { return 0 }
        set jid [expr {[dict exists $params id] ? [dict get $params id] : ""}]
        return [::lyn::queue::is_owner $jid $u]
    }

    proc boot {appId projectDir} {
        # Behind a web server of your own: TRUSTED_PROXIES=127.0.0.1 in the environment
        set proxies [split [string map {, " "} [::lyn::env::get TRUSTED_PROXIES ""]]]
        if {[llength $proxies]} { ::lyn::app::use $appId [list ::lyn::middleware::trusted_proxies_mw $proxies] }
        _ensure_db $projectDir
        ::lyn::queue::register auto_schedule_week ::app::roster::_job_auto_schedule
        ::lyn::queue::register export_payroll_csv ::app::roster::_job_export_payroll
        ::lyn::schedule::reset
        ::lyn::schedule::call "weekly-roster-audit" "0 6 * * 1" [list ::app::roster::_log_audit "cron.weekly_audit" "Scheduled Monday roster compliance check"] "Weekly schedule compliance audit"

        ::lyn::auth::configure -table employees -sessionUserResolver ::app::roster::current_persona
        ::lyn::auth::define_gate manage_roster ::app::roster::_can_manage
        ::lyn::live::reset
        ::lyn::live::channel roster ::app::roster::_live_allow_staff
        ::lyn::live::channel approvals ::app::roster::_live_allow_staff
        ::lyn::live::channel "job:{id}" ::app::roster::_live_allow_job

        ::lyn::admin::reset
        ::lyn::admin::group "Roster" calendar 1 "ShiftGrid schedule, staffing & labor forecast"
        ::lyn::admin::register roster_shifts [dict create group Roster type table title "Shifts & Coverage" order 1 columns {id work_date start_time end_time role_label status}] ::app::roster::_adm_shifts
        ::lyn::admin::register roster_employees [dict create group Roster type table title "Employees" order 2 columns {id name email role title}] ::app::roster::_adm_employees

        set proj [dict get [::lyn::app::get $appId] project]
        if {$proj ne ""} {
            set tbl [dict get $proj routes]
            dict set tbl navigationMode "spa"
            _register_endpoints tbl
            dict set proj routes $tbl
            ::lyn::project::refresh proj 1
            ::lyn::app::set_field $appId project $proj
            ::lyn::app::set_routes $appId [dict get $proj routes]
        } else {
            set tbl [::lyn::routing::new_table]
            dict set tbl navigationMode "spa"
            _register_endpoints tbl
            ::lyn::app::set_routes $appId $tbl
        }
    }
}

# `lynt` calls this once at the start
proc ::app::boot {appId rootDir} { ::app::roster::boot $appId $rootDir }
