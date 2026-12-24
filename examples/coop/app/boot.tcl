# BayaniCoop: the database, who may do what, the loan arithmetic and the REST endpoints. The server functions are in ui/data/store.lynt.

namespace eval ::app::coop {
    variable data_dir ""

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
        dict for {k v} $data { dict set d $k [expr {$v eq "" && $k in {product_id winner_member_id} ? "__LYN_NULL__" : $v}] }
        return [::lyn::db::qb_insert [::lyn::db::qb $tbl] $d]
    }
    proc _upd {tbl data where} {
        set q [::lyn::db::qb $tbl]
        foreach {k v} $where { set q [::lyn::db::qb_where $q $k = $v] }
        set d [dict create]
        dict for {k v} $data { dict set d $k [expr {$v eq "" && $k in {product_id winner_member_id} ? "__LYN_NULL__" : $v}] }
        ::lyn::db::qb_update $q $d
    }
    proc _csv_row {cells} {
        set out [list]
        foreach c $cells { lappend out [::lyn::csv::escape $c] }
        return [join $out ","]
    }
    proc _ensure_db {projectDir} {
        variable data_dir
        # The database is the one of lyn.json, and files go to storage/. COOP_DATA_DIR puts both in another folder
        set dir [::lyn::env::get COOP_DATA_DIR ""]
        set data_dir [expr {$dir ne "" ? $dir : [file join $projectDir storage]}]
        file mkdir $data_dir
        if {$dir ne ""} { ::lyn::db::connect "sqlite:[file join $dir coop.sqlite]" }
        _init_schema
        _seed_if_empty
    }

    proc _init_schema {} {
        ::lyn::db::execute {CREATE TABLE IF NOT EXISTS members (id INTEGER PRIMARY KEY AUTOINCREMENT, member_code TEXT NOT NULL UNIQUE, name TEXT NOT NULL, email TEXT NOT NULL UNIQUE, password_hash TEXT NOT NULL, status TEXT NOT NULL DEFAULT 'active', is_employee INTEGER NOT NULL DEFAULT 0, is_director INTEGER NOT NULL DEFAULT 0, employee_role TEXT NOT NULL DEFAULT '', board_role TEXT NOT NULL DEFAULT '', share_capital REAL NOT NULL DEFAULT 0.0, regular_savings REAL NOT NULL DEFAULT 0.0, time_deposit REAL NOT NULL DEFAULT 0.0, reward_points INTEGER NOT NULL DEFAULT 0, joined_at TEXT NOT NULL)}
        ::lyn::db::execute {CREATE TABLE IF NOT EXISTS loan_configs (id INTEGER PRIMARY KEY AUTOINCREMENT, code TEXT NOT NULL UNIQUE, name TEXT NOT NULL, method TEXT NOT NULL DEFAULT 'diminishing', annual_rate REAL NOT NULL DEFAULT 12.0, min_amount REAL NOT NULL DEFAULT 5000.0, max_amount REAL NOT NULL DEFAULT 250000.0, max_term_months INTEGER NOT NULL DEFAULT 24, service_fee_pct REAL NOT NULL DEFAULT 1.5, comakers_required INTEGER NOT NULL DEFAULT 1, board_threshold REAL NOT NULL DEFAULT 50000.0)}
        ::lyn::db::execute {CREATE TABLE IF NOT EXISTS products (id INTEGER PRIMARY KEY AUTOINCREMENT, sku TEXT NOT NULL UNIQUE, name TEXT NOT NULL, category TEXT NOT NULL, price REAL NOT NULL, stock INTEGER NOT NULL DEFAULT 10, appliance_eligible INTEGER NOT NULL DEFAULT 0, active INTEGER NOT NULL DEFAULT 1)}
        ::lyn::db::execute {CREATE TABLE IF NOT EXISTS loans (id INTEGER PRIMARY KEY AUTOINCREMENT, loan_number TEXT NOT NULL UNIQUE, member_id INTEGER NOT NULL, config_id INTEGER NOT NULL, principal REAL NOT NULL, term_months INTEGER NOT NULL, annual_rate REAL NOT NULL, method TEXT NOT NULL, monthly_payment REAL NOT NULL, total_payable REAL NOT NULL, balance REAL NOT NULL, purpose TEXT NOT NULL DEFAULT '', product_id INTEGER, delivery_status TEXT NOT NULL DEFAULT '', status TEXT NOT NULL DEFAULT 'pending_comakers', created_at TEXT NOT NULL)}
        ::lyn::db::execute {CREATE TABLE IF NOT EXISTS comaker_requests (id INTEGER PRIMARY KEY AUTOINCREMENT, loan_id INTEGER NOT NULL, borrower_id INTEGER NOT NULL, comaker_id INTEGER NOT NULL, guaranteed_amount REAL NOT NULL, status TEXT NOT NULL DEFAULT 'pending', note TEXT NOT NULL DEFAULT '', created_at TEXT NOT NULL)}
        ::lyn::db::execute {CREATE TABLE IF NOT EXISTS savings_txns (id INTEGER PRIMARY KEY AUTOINCREMENT, member_id INTEGER NOT NULL, account_type TEXT NOT NULL, kind TEXT NOT NULL, amount REAL NOT NULL, balance_after REAL NOT NULL, reference TEXT NOT NULL, created_at TEXT NOT NULL)}
        ::lyn::db::execute {CREATE TABLE IF NOT EXISTS store_orders (id INTEGER PRIMARY KEY AUTOINCREMENT, order_number TEXT NOT NULL UNIQUE, member_id INTEGER NOT NULL, product_id INTEGER NOT NULL, qty INTEGER NOT NULL DEFAULT 1, total_amount REAL NOT NULL, payment_mode TEXT NOT NULL DEFAULT 'savings', status TEXT NOT NULL DEFAULT 'pending', created_at TEXT NOT NULL)}
        ::lyn::db::execute {CREATE TABLE IF NOT EXISTS petty_cash_fund (id INTEGER PRIMARY KEY, imprest_limit REAL NOT NULL DEFAULT 25000.0, balance REAL NOT NULL DEFAULT 18450.0, custodian_id INTEGER NOT NULL)}
        ::lyn::db::execute {CREATE TABLE IF NOT EXISTS petty_vouchers (id INTEGER PRIMARY KEY AUTOINCREMENT, voucher_no TEXT NOT NULL UNIQUE, requester_id INTEGER NOT NULL, category TEXT NOT NULL, description TEXT NOT NULL, amount REAL NOT NULL, status TEXT NOT NULL DEFAULT 'requested', created_at TEXT NOT NULL)}
        ::lyn::db::execute {CREATE TABLE IF NOT EXISTS petty_replenishments (id INTEGER PRIMARY KEY AUTOINCREMENT, requested_by INTEGER NOT NULL, amount REAL NOT NULL, status TEXT NOT NULL DEFAULT 'pending', note TEXT NOT NULL DEFAULT '', created_at TEXT NOT NULL)}
        ::lyn::db::execute {CREATE TABLE IF NOT EXISTS resolutions (id INTEGER PRIMARY KEY AUTOINCREMENT, code TEXT NOT NULL UNIQUE, title TEXT NOT NULL, summary TEXT NOT NULL, proposed_by INTEGER NOT NULL, status TEXT NOT NULL DEFAULT 'open', created_at TEXT NOT NULL)}
        ::lyn::db::execute {CREATE TABLE IF NOT EXISTS resolution_votes (id INTEGER PRIMARY KEY AUTOINCREMENT, resolution_id INTEGER NOT NULL, director_id INTEGER NOT NULL, vote TEXT NOT NULL, created_at TEXT NOT NULL, UNIQUE(resolution_id, director_id))}
        ::lyn::db::execute {CREATE TABLE IF NOT EXISTS raffles (id INTEGER PRIMARY KEY AUTOINCREMENT, code TEXT NOT NULL UNIQUE, title TEXT NOT NULL, prize TEXT NOT NULL, ticket_price REAL NOT NULL DEFAULT 100.0, status TEXT NOT NULL DEFAULT 'open', winner_member_id INTEGER, winner_ticket TEXT NOT NULL DEFAULT '', created_at TEXT NOT NULL)}
        ::lyn::db::execute {CREATE TABLE IF NOT EXISTS raffle_tickets (id INTEGER PRIMARY KEY AUTOINCREMENT, raffle_id INTEGER NOT NULL, member_id INTEGER NOT NULL, ticket_no TEXT NOT NULL UNIQUE, created_at TEXT NOT NULL)}
        ::lyn::db::execute {CREATE TABLE IF NOT EXISTS coop_audit (id INTEGER PRIMARY KEY AUTOINCREMENT, actor_name TEXT NOT NULL, action TEXT NOT NULL, details TEXT NOT NULL, created_at TEXT NOT NULL)}
    }

    proc _calc_quote {cfg principal termMonths} {
        set p [expr {double($principal)}]
        set n [expr {int($termMonths) > 0 ? int($termMonths) : 12}]
        set rate [expr {double([dict get $cfg annual_rate])}]
        set method [dict get $cfg method]
        set feePct [expr {double([dict get $cfg service_fee_pct])}]
        set fee [expr {round($p * ($feePct / 100.0) * 100.0) / 100.0}]
        set r [expr {($rate / 100.0) / 12.0}]

        if {$method eq "flat"} {
            set totalInterest [expr {$p * ($rate / 100.0) * ($n / 12.0)}]
            set totalPayable [expr {$p + $totalInterest}]
            set monthly [expr {$totalPayable / $n}]
        } else {
            if {$r > 0.0} {
                set pow [expr {pow(1.0 + $r, $n)}]
                set monthly [expr {$p * ($r * $pow) / ($pow - 1.0)}]
            } else {
                set monthly [expr {$p / $n}]
            }
            set totalPayable [expr {$monthly * $n}]
            set totalInterest [expr {$totalPayable - $p}]
        }

        set sched [list]; set rem $p; set moPrinFlat [expr {$p / $n}]; set moIntFlat [expr {$totalInterest / $n}]
        for {set i 1} {$i <= $n} {incr i} {
            if {$method eq "flat"} {
                set ip $moIntFlat; set pp $moPrinFlat
            } else {
                set ip [expr {$rem * $r}]; set pp [expr {$monthly - $ip}]
            }
            set rem [expr {$rem - $pp}]
            if {$rem < 0.01} { set rem 0.0 }
            lappend sched [dict create \
                month $i payment [expr {round($monthly * 100.0) / 100.0}] \
                principal [expr {round($pp * 100.0) / 100.0}] \
                interest [expr {round($ip * 100.0) / 100.0}] \
                balance [expr {round($rem * 100.0) / 100.0}]]
        }

        return [dict create \
            configId [dict get $cfg id] configCode [dict get $cfg code] configName [dict get $cfg name] \
            method $method annualRate $rate principal [expr {round($p * 100.0) / 100.0}] \
            termMonths $n serviceFee $fee netProceeds [expr {round(($p - $fee) * 100.0) / 100.0}] \
            monthlyPayment [expr {round($monthly * 100.0) / 100.0}] \
            totalInterest [expr {round($totalInterest * 100.0) / 100.0}] \
            totalPayable [expr {round($totalPayable * 100.0) / 100.0}] schedule $sched]
    }

    proc _seed_if_empty {} {
        if {[_cnt members] > 0} { return }
        set pw [::lyn::auth::hash "coop1234"]
        set now [::lyn::util::datetime_iso]

        ::lyn::db::transaction {
            set memSpecs {
                {BC-1001 "Elena Santos"     "elena@coop.local"  active  0 1 ""              "Board Chair" 85000.0 64500.0 50000.0 420}
                {BC-1002 "Marco Reyes"      "marco@coop.local"  active  1 0 "Loan Officer"  ""            42000.0 31800.0 15000.0 215}
                {BC-1003 "Carla Mendoza"    "carla@coop.local"  active  0 0 ""              ""            28000.0 19400.0 10000.0 160}
                {BC-1004 "Sofia Lim"        "sofia@coop.local"  active  1 0 "Store & Petty" ""            36000.0 27200.0 20000.0 310}
                {BC-1005 "David Cruz"       "david@coop.local"  active  1 1 "Treasurer"     "Treasurer"   72000.0 52100.0 40000.0 380}
                {BC-1006 "Ramon Villanueva" "ramon@coop.local"  active  0 1 ""              "Director"    68000.0 44900.0 30000.0 290}
                {BC-1007 "Lucia Dizon"      "lucia@coop.local"  pending 0 0 ""              ""             5000.0  2500.0     0.0   0}
            }
            set mIds [dict create]
            foreach ms $memSpecs {
                lassign $ms code name email status isEmp isDir empRole brdRole cbu sav td pts
                set mid [_ins members [dict create \
                    member_code $code name $name email $email password_hash $pw status $status \
                    is_employee $isEmp is_director $isDir employee_role $empRole board_role $brdRole \
                    share_capital $cbu regular_savings $sav time_deposit $td reward_points $pts joined_at $now]]
                dict set mIds $code $mid
            }

            set lcSpecs {
                {REG "Regular Multi-Purpose Loan" diminishing 12.0 10000.0 300000.0 36 1.5 2 60000.0}
                {EMG "Emergency Calamity Loan"    flat         6.0  5000.0  50000.0 12 1.0 1 40000.0}
                {APP "Appliance Financing Loan"   flat        10.0  8000.0 100000.0 24 1.5 1 60000.0}
                {EDU "Educational Support Loan"   diminishing  8.0  5000.0 120000.0 24 1.0 1 50000.0}
            }
            set cIds [dict create]
            foreach lc $lcSpecs {
                lassign $lc code name method rate minA maxA maxT fee cm bt
                set cid [_ins loan_configs [dict create \
                    code $code name $name method $method annual_rate $rate min_amount $minA max_amount $maxA \
                    max_term_months $maxT service_fee_pct $fee comakers_required $cm board_threshold $bt]]
                dict set cIds $code $cid
            }

            set prodSpecs {
                {APP-REF-01 "FrostFree Inverter Refrigerator" "Appliances" 22490.0  8 1}
                {APP-WSH-02 "Front-Load Inverter Washer"      "Appliances" 19800.0  6 1}
                {APP-ACN-03 "Split-Type Aircon 1.5HP"         "Appliances" 28500.0  5 1}
                {APP-TV-04  "Smart LED TV 50-inch"            "Appliances" 18900.0  9 1}
                {GRO-RIC-05 "25kg Premium Dinorado Rice"      "Groceries"   1350.0 45 0}
                {GRO-FAM-06 "Grocery Family Pack"             "Groceries"   2450.0 30 0}
                {HOM-FAN-07 "Solar Emergency Fan"             "Home Goods"  1680.0 22 0}
                {HOM-STV-08 "Gas Stove Double Burner"         "Home Goods"  2890.0 15 0}
            }
            set pIds [dict create]
            foreach ps $prodSpecs {
                lassign $ps sku name cat price stk appElig
                set pid [_ins products [dict create sku $sku name $name category $cat price $price stock $stk appliance_eligible $appElig active 1]]
                dict set pIds $sku $pid
            }

            set regCfg [_q1 {SELECT * FROM loan_configs WHERE code = 'REG'}]
            set q1 [_calc_quote $regCfg 45000.0 18]
            set l1 [_ins loans [dict create \
                loan_number "LN-2026-001" member_id [dict get $mIds BC-1003] config_id [dict get $cIds REG] \
                principal 45000.0 term_months 18 annual_rate 12.0 method diminishing \
                monthly_payment [dict get $q1 monthlyPayment] total_payable [dict get $q1 totalPayable] \
                balance 31250.0 purpose "Home roof repair & solar panels" product_id "" delivery_status "" status active created_at $now]]

            set q2 [_calc_quote $regCfg 80000.0 24]
            set l2 [_ins loans [dict create \
                loan_number "LN-2026-002" member_id [dict get $mIds BC-1003] config_id [dict get $cIds REG] \
                principal 80000.0 term_months 24 annual_rate 12.0 method diminishing \
                monthly_payment [dict get $q2 monthlyPayment] total_payable [dict get $q2 totalPayable] \
                balance [dict get $q2 totalPayable] purpose "Small sari-sari store expansion" product_id "" delivery_status "" status pending_board created_at $now]]

            set appCfg [_q1 {SELECT * FROM loan_configs WHERE code = 'APP'}]
            set q3 [_calc_quote $appCfg 22490.0 12]
            set l3 [_ins loans [dict create \
                loan_number "LN-2026-003" member_id [dict get $mIds BC-1002] config_id [dict get $cIds APP] \
                principal 22490.0 term_months 12 annual_rate 10.0 method flat \
                monthly_payment [dict get $q3 monthlyPayment] total_payable [dict get $q3 totalPayable] \
                balance [dict get $q3 totalPayable] purpose "FrostFree Inverter Refrigerator" \
                product_id [dict get $pIds APP-REF-01] delivery_status "ready_for_pickup" status pending_staff created_at $now]]

            _ins comaker_requests [dict create loan_id $l1 borrower_id [dict get $mIds BC-1003] comaker_id [dict get $mIds BC-1001] guaranteed_amount 22500.0 status accepted note "Long-standing member" created_at $now]
            _ins comaker_requests [dict create loan_id $l1 borrower_id [dict get $mIds BC-1003] comaker_id [dict get $mIds BC-1006] guaranteed_amount 22500.0 status accepted note "Approved guarantee" created_at $now]
            _ins comaker_requests [dict create loan_id $l2 borrower_id [dict get $mIds BC-1003] comaker_id [dict get $mIds BC-1001] guaranteed_amount 40000.0 status pending note "Please co-sign store expansion" created_at $now]
            _ins comaker_requests [dict create loan_id $l2 borrower_id [dict get $mIds BC-1003] comaker_id [dict get $mIds BC-1005] guaranteed_amount 40000.0 status pending note "Co-maker invitation" created_at $now]
            _ins comaker_requests [dict create loan_id $l3 borrower_id [dict get $mIds BC-1002] comaker_id [dict get $mIds BC-1003] guaranteed_amount 11245.0 status pending note "Appliance loan co-maker" created_at $now]

            _ins store_orders [dict create order_number "ORD-2026-101" member_id [dict get $mIds BC-1003] product_id [dict get $pIds GRO-RIC-05] qty 2 total_amount 2700.0 payment_mode savings status pending created_at $now]
            _ins store_orders [dict create order_number "ORD-2026-102" member_id [dict get $mIds BC-1001] product_id [dict get $pIds GRO-FAM-06] qty 1 total_amount 2450.0 payment_mode savings status fulfilled created_at $now]

            _ins petty_cash_fund [dict create id 1 imprest_limit 25000.0 balance 18450.0 custodian_id [dict get $mIds BC-1004]]
            _ins petty_vouchers [dict create voucher_no "PCV-2026-01" requester_id [dict get $mIds BC-1004] category "Office Supplies" description "Receipt paper rolls & toner" amount 2850.0 status liquidated created_at $now]
            _ins petty_vouchers [dict create voucher_no "PCV-2026-02" requester_id [dict get $mIds BC-1002] category "Field Visit" description "Borrower site inspection transport" amount 1700.0 status disbursed created_at $now]
            _ins petty_vouchers [dict create voucher_no "PCV-2026-03" requester_id [dict get $mIds BC-1004] category "Member Assembly" description "Refreshments for orientation" amount 2000.0 status requested created_at $now]
            _ins petty_replenishments [dict create requested_by [dict get $mIds BC-1004] amount 6550.0 status pending note "Replenish back to PHP 25,000 imprest" created_at $now]

            set r1 [_ins resolutions [dict create code "RES-2026-01" title "Approve Q2 6.5% CBU Patronage Dividend" summary "Distribute 6.5% annualized share capital dividend to all active members in good standing." proposed_by [dict get $mIds BC-1001] status open created_at $now]]
            set r2 [_ins resolutions [dict create code "RES-2026-02" title "Expand Appliance Loan Line to PHP 1.5M" summary "Increase Coop Mart inverter appliance financing allocation for member households." proposed_by [dict get $mIds BC-1005] status open created_at $now]]
            set r3 [_ins resolutions [dict create code "RES-2026-03" title "Adopt Zero-JS Cooperative Portal" summary "Standardize member operations and ledger exports on Lyn full-stack runtime." proposed_by [dict get $mIds BC-1006] status approved created_at $now]]
            _ins resolution_votes [dict create resolution_id $r1 director_id [dict get $mIds BC-1005] vote yes created_at $now]
            _ins resolution_votes [dict create resolution_id $r2 director_id [dict get $mIds BC-1006] vote yes created_at $now]
            _ins resolution_votes [dict create resolution_id $r3 director_id [dict get $mIds BC-1001] vote yes created_at $now]
            _ins resolution_votes [dict create resolution_id $r3 director_id [dict get $mIds BC-1005] vote yes created_at $now]
            _ins resolution_votes [dict create resolution_id $r3 director_id [dict get $mIds BC-1006] vote yes created_at $now]

            set rf1 [_ins raffles [dict create code "RAF-2026-ANNIV" title "Anniversary Grand Appliance Raffle" prize "Split-Type Aircon 1.5HP + PHP 10,000 CBU" ticket_price 100.0 status open winner_member_id "" winner_ticket "" created_at $now]]
            set rf2 [_ins raffles [dict create code "RAF-2026-SAVER" title "Early Bird Savers Promo" prize "25kg Dinorado Rice x 4 Sacks" ticket_price 50.0 status open winner_member_id "" winner_ticket "" created_at $now]]
            _ins raffle_tickets [dict create raffle_id $rf1 member_id [dict get $mIds BC-1001] ticket_no "RAF1-0001" created_at $now]
            _ins raffle_tickets [dict create raffle_id $rf1 member_id [dict get $mIds BC-1001] ticket_no "RAF1-0002" created_at $now]
            _ins raffle_tickets [dict create raffle_id $rf1 member_id [dict get $mIds BC-1003] ticket_no "RAF1-0003" created_at $now]
            _ins raffle_tickets [dict create raffle_id $rf2 member_id [dict get $mIds BC-1001] ticket_no "RAF2-0001" created_at $now]
            _ins raffle_tickets [dict create raffle_id $rf2 member_id [dict get $mIds BC-1002] ticket_no "RAF2-0002" created_at $now]

            _ins savings_txns [dict create member_id [dict get $mIds BC-1001] account_type share_capital kind deposit amount 15000.0 balance_after 85000.0 reference "CBU-2026-01" created_at $now]
            _ins savings_txns [dict create member_id [dict get $mIds BC-1001] account_type regular_savings kind deposit amount 12500.0 balance_after 64500.0 reference "SAV-2026-01" created_at $now]
            _ins savings_txns [dict create member_id [dict get $mIds BC-1002] account_type regular_savings kind deposit amount 8000.0 balance_after 31800.0 reference "SAV-2026-02" created_at $now]
            _ins savings_txns [dict create member_id [dict get $mIds BC-1003] account_type share_capital kind deposit amount 5000.0 balance_after 28000.0 reference "CBU-2026-03" created_at $now]
            _ins savings_txns [dict create member_id [dict get $mIds BC-1003] account_type regular_savings kind deposit amount 6400.0 balance_after 19400.0 reference "SAV-2026-04" created_at $now]
            _ins savings_txns [dict create member_id [dict get $mIds BC-1004] account_type regular_savings kind deposit amount 4200.0 balance_after 27200.0 reference "SAV-2026-05" created_at $now]
            _ins savings_txns [dict create member_id [dict get $mIds BC-1005] account_type time_deposit kind deposit amount 20000.0 balance_after 40000.0 reference "TD-2026-06" created_at $now]

            _ins coop_audit [dict create actor_name "Elena Santos" action "coop.seeded" details "Initialized BayaniCoop ledger with 7 members, 4 loan configs, and 8 store products" created_at $now]
            _ins coop_audit [dict create actor_name "Marco Reyes" action "loan.evaluated" details "Reviewed LN-2026-002 (PHP 80,000) and escalated to Board of Directors" created_at $now]
            _ins coop_audit [dict create actor_name "Sofia Lim" action "petty_cash.replenish" details "Requested PHP 6,550 imprest replenishment" created_at $now]
        }
    }

    proc _log_audit {action details} {
        set m [current_member]
        set actor [expr {$m ne "" ? [dict get $m name] : "System"}]
        _ins coop_audit [dict create actor_name $actor action $action details $details created_at [::lyn::util::datetime_iso]]
    }

    proc _public_member {r} {
        return [dict create \
            id [::lyn::util::as_int [dict get $r id]] memberCode [dict get $r member_code] \
            name [dict get $r name] email [dict get $r email] status [dict get $r status] \
            isEmployee [::lyn::util::as_int [dict get $r is_employee]] isDirector [::lyn::util::as_int [dict get $r is_director]] \
            employeeRole [dict get $r employee_role] boardRole [dict get $r board_role] \
            shareCapital [expr {double([dict get $r share_capital])}] \
            regularSavings [expr {double([dict get $r regular_savings])}] \
            timeDeposit [expr {double([dict get $r time_deposit])}] \
            rewardPoints [::lyn::util::as_int [dict get $r reward_points]] joinedAt [dict get $r joined_at]]
    }

    proc _member_to_jval {m} {
        return [::lyn::json::jobj [dict create \
            id [::lyn::json::jint [dict get $m id]] memberCode [::lyn::json::jstr [dict get $m memberCode]] \
            name [::lyn::json::jstr [dict get $m name]] email [::lyn::json::jstr [dict get $m email]] \
            status [::lyn::json::jstr [dict get $m status]] isEmployee [::lyn::json::jbool [dict get $m isEmployee]] \
            isDirector [::lyn::json::jbool [dict get $m isDirector]] employeeRole [::lyn::json::jstr [dict get $m employeeRole]] \
            boardRole [::lyn::json::jstr [dict get $m boardRole]] shareCapital [::lyn::json::jdouble [dict get $m shareCapital]] \
            regularSavings [::lyn::json::jdouble [dict get $m regularSavings]] timeDeposit [::lyn::json::jdouble [dict get $m timeDeposit]] \
            rewardPoints [::lyn::json::jint [dict get $m rewardPoints]] joinedAt [::lyn::json::jstr [dict get $m joinedAt]]]]
    }

    proc current_member {} {
        set mid [::lyn::auth::session_id]
        if {$mid ne ""} {
            set r [_q1 {SELECT * FROM members WHERE id = ?} [list $mid]]
            if {$r ne ""} { return [_public_member $r] }
        }
        return ""
    }

    # Gates of the server functions and pages: # @Auth("member"), # @Auth("staff"), # @Auth("director")
    proc _is_active {m args} { return [expr {$m ne "" && [dict get $m status] eq "active"}] }
    proc _is_staff {m args} { return [expr {[_is_active $m] && ([dict get $m isEmployee] || [dict get $m isDirector])}] }
    proc _is_director {m args} { return [expr {[_is_active $m] && [dict get $m isDirector]}] }

    # For pages: the active member; a visitor goes to the sign-in page, an applicant to the pending notice
    proc page_member {} {
        set m [current_member]
        if {$m eq ""} { Page::redirect /login }
        if {![_is_active $m]} { Page::redirect /pending }
        return $m
    }

    # One-press demo accounts, without a password. In production only with DEMO_LOGIN=on.
    proc demo_login {} { return [expr {![::lyn::env::is_production] || [::lyn::env::get DEMO_LOGIN off] eq "on"}] }

    # A number from 0 to n-1 that nobody can foresee
    proc _random_below {n} {
        scan [::lyn::crypto::random_hex 6] %llx x
        return [expr {$x % $n}]
    }

    proc _badges_for {memberId} {
        set cm [_scalar {SELECT COUNT(*) FROM comaker_requests WHERE comaker_id = ? AND status = 'pending'} [list $memberId] 0]
        set ord [_cnt store_orders {status pending}]
        set pMem [_cnt members {status pending}]
        set pStaff [_cnt loans {status pending_staff}]
        set pBoard [_cnt loans {status pending_board}]
        set pRes [_cnt resolutions {status open}]
        return [dict create pendingCoMaker $cm pendingOrders $ord pendingApprovals [expr {$pMem + $pStaff + $pBoard}] pendingBoard [expr {$pBoard + $pRes}]]
    }

    # What the pages show. Staff and directors see all of it; a member sees their own accounts, loans and orders,
    # and only the names of the others; a visitor or applicant sees nothing but themselves.
    proc full_state_jval {} {
        set m [current_member]; set mid [expr {$m ne "" ? [dict get $m id] : 0}]
        if {![_is_active $m]} {
            set none [::lyn::json::jarr {}]
            return [::lyn::json::obj member [expr {$m ne "" ? [_member_to_jval $m] : [::lyn::json::jnull]}] badges [::lyn::json::jobj {}] \
                members $none loanConfigs $none products $none loans $none comakers $none savingsTxns $none orders $none \
                pettyCash [::lyn::json::jobj {}] vouchers $none replenishments $none resolutions $none raffles $none auditLogs $none pendingCoMakerList $none \
                loanBalance [::lyn::json::jint 0] coMakerExposure [::lyn::json::jint 0] myTicketCount [::lyn::json::jint 0]]
        }
        set staff [_is_staff $m]
        set badges [_badges_for $mid]
        if {!$staff} { foreach k {pendingOrders pendingApprovals pendingBoard} { dict set badges $k 0 } }

        set allMems [list]
        foreach r [::lyn::db::query {SELECT * FROM members ORDER BY id ASC}] {
            if {$staff || [dict get $r id] == $mid} {
                lappend allMems [_member_to_jval [_public_member $r]]
            } elseif {[dict get $r status] eq "active"} {
                lappend allMems [::lyn::json::from_dict [dict create id [dict get $r id] memberCode [dict get $r member_code] name [dict get $r name] status active] {id}]
            }
        }

        set configs [list]
        foreach c [::lyn::db::query {SELECT * FROM loan_configs ORDER BY id ASC}] {
            lappend configs [::lyn::json::from_dict $c {id max_term_months comakers_required} {annual_rate min_amount max_amount service_fee_pct board_threshold}]
        }
        set prods [list]
        foreach p [::lyn::db::query {SELECT * FROM products ORDER BY id ASC}] {
            lappend prods [::lyn::json::from_dict $p {id stock appliance_eligible active} {price}]
        }
        set loans [list]; set myLoanBal 0.0
        foreach l [::lyn::db::query {SELECT l.*, m.name AS member_name, m.member_code, c.code AS config_code, c.name AS config_name, COALESCE(p.name, '') AS product_name FROM loans l JOIN members m ON m.id = l.member_id JOIN loan_configs c ON c.id = l.config_id LEFT JOIN products p ON p.id = l.product_id ORDER BY l.id DESC}] {
            if {[dict get $l member_id] == $mid && [dict get $l status] eq "active"} { set myLoanBal [expr {$myLoanBal + double([dict get $l balance])}] }
            if {!$staff && [dict get $l member_id] != $mid} { continue }
            lappend loans [::lyn::json::from_dict $l {id member_id config_id term_months} {principal annual_rate monthly_payment total_payable balance}]
        }

        set comakers [list]; set myCmExp 0.0; set pendingCm [list]
        foreach r [::lyn::db::query {SELECT cr.*, l.loan_number, l.principal, b.name AS borrower_name, cm.name AS comaker_name FROM comaker_requests cr JOIN loans l ON l.id = cr.loan_id JOIN members b ON b.id = cr.borrower_id JOIN members cm ON cm.id = cr.comaker_id ORDER BY cr.id DESC}] {
            set jv [::lyn::json::jobj [dict create \
                id [::lyn::json::jint [dict get $r id]] loanId [::lyn::json::jint [dict get $r loan_id]] \
                loanNumber [::lyn::json::jstr [dict get $r loan_number]] borrowerId [::lyn::json::jint [dict get $r borrower_id]] \
                borrowerName [::lyn::json::jstr [dict get $r borrower_name]] comakerId [::lyn::json::jint [dict get $r comaker_id]] \
                comakerName [::lyn::json::jstr [dict get $r comaker_name]] guaranteedAmount [::lyn::json::jdouble [dict get $r guaranteed_amount]] \
                status [::lyn::json::jstr [dict get $r status]] note [::lyn::json::jstr [dict get $r note]]]]
            if {$staff || [dict get $r comaker_id] == $mid || [dict get $r borrower_id] == $mid} { lappend comakers $jv }
            if {[dict get $r comaker_id] == $mid && [dict get $r status] eq "accepted"} { set myCmExp [expr {$myCmExp + double([dict get $r guaranteed_amount])}] }
            if {[dict get $r comaker_id] == $mid && [dict get $r status] eq "pending"} { lappend pendingCm $jv }
        }

        set txns [list]
        foreach t [::lyn::db::query {SELECT t.*, m.name AS member_name, m.member_code FROM savings_txns t JOIN members m ON m.id = t.member_id WHERE ? OR t.member_id = ? ORDER BY t.id DESC LIMIT 40} [list $staff $mid]] {
            lappend txns [::lyn::json::from_dict $t {id member_id} {amount balance_after}]
        }
        set orders [list]
        foreach o [::lyn::db::query {SELECT o.*, m.name AS member_name, p.name AS product_name, p.sku FROM store_orders o JOIN members m ON m.id = o.member_id JOIN products p ON p.id = o.product_id ORDER BY o.id DESC}] {
            if {!$staff && [dict get $o member_id] != $mid} { continue }
            lappend orders [::lyn::json::from_dict $o {id member_id product_id qty} {total_amount}]
        }
        set pcf [_q1 {SELECT * FROM petty_cash_fund WHERE id = 1}]
        set vouchers [list]
        foreach v [::lyn::db::query {SELECT v.*, m.name AS requester_name FROM petty_vouchers v JOIN members m ON m.id = v.requester_id ORDER BY v.id DESC}] {
            lappend vouchers [::lyn::json::from_dict $v {id requester_id} {amount}]
        }
        set repls [list]
        foreach rp [::lyn::db::query {SELECT r.*, m.name AS requester_name FROM petty_replenishments r JOIN members m ON m.id = r.requested_by ORDER BY r.id DESC}] {
            lappend repls [::lyn::json::from_dict $rp {id requested_by} {amount}]
        }

        set resList [list]
        foreach rs [::lyn::db::query {SELECT r.*, m.name AS proposer_name FROM resolutions r JOIN members m ON m.id = r.proposed_by ORDER BY r.id DESC}] {
            set rid [dict get $rs id]
            set votes [::lyn::db::query {SELECT v.*, m.name AS director_name FROM resolution_votes v JOIN members m ON m.id = v.director_id WHERE v.resolution_id = ?} [list $rid]]
            set yesC 0; set noC 0; set vArr [list]
            foreach v $votes {
                if {[dict get $v vote] eq "yes"} { incr yesC } else { incr noC }
                lappend vArr [::lyn::json::from_dict $v {id resolution_id director_id}]
            }
            lappend resList [::lyn::json::jobj [dict create \
                id [::lyn::json::jint $rid] code [::lyn::json::jstr [dict get $rs code]] \
                title [::lyn::json::jstr [dict get $rs title]] summary [::lyn::json::jstr [dict get $rs summary]] \
                proposerName [::lyn::json::jstr [dict get $rs proposer_name]] status [::lyn::json::jstr [dict get $rs status]] \
                yesVotes [::lyn::json::jint $yesC] noVotes [::lyn::json::jint $noC] votes [::lyn::json::jarr $vArr]]]
        }

        set rafList [list]; set myTickets 0
        foreach rf [::lyn::db::query {SELECT rf.*, COALESCE(w.name, '') AS winner_name FROM raffles rf LEFT JOIN members w ON w.id = rf.winner_member_id ORDER BY rf.id DESC}] {
            set rfid [dict get $rf id]
            set tCount [_cnt raffle_tickets [dict create raffle_id $rfid]]
            set myC [_cnt raffle_tickets [dict create raffle_id $rfid member_id $mid]]
            incr myTickets $myC
            lappend rafList [::lyn::json::jobj [dict create \
                id [::lyn::json::jint $rfid] code [::lyn::json::jstr [dict get $rf code]] \
                title [::lyn::json::jstr [dict get $rf title]] prize [::lyn::json::jstr [dict get $rf prize]] \
                ticketPrice [::lyn::json::jdouble [dict get $rf ticket_price]] status [::lyn::json::jstr [dict get $rf status]] \
                winnerName [::lyn::json::jstr [dict get $rf winner_name]] winnerTicket [::lyn::json::jstr [dict get $rf winner_ticket]] \
                totalTickets [::lyn::json::jint $tCount] myTickets [::lyn::json::jint $myC]]]
        }
        set audits [list]
        foreach a [::lyn::db::query {SELECT * FROM coop_audit ORDER BY id DESC LIMIT 20}] { lappend audits [::lyn::json::from_dict $a {id}] }

        if {!$staff} { set pcf ""; set vouchers [list]; set repls [list]; set audits [list] }
        return [::lyn::json::jobj [dict create \
            member [expr {$m ne "" ? [_member_to_jval $m] : [::lyn::json::jnull]}] \
            badges [::lyn::json::from_dict $badges {pendingCoMaker pendingOrders pendingApprovals pendingBoard}] \
            loanBalance [::lyn::json::jdouble $myLoanBal] coMakerExposure [::lyn::json::jdouble $myCmExp] \
            myTicketCount [::lyn::json::jint $myTickets] pendingCoMakerList [::lyn::json::jarr $pendingCm] \
            members [::lyn::json::jarr $allMems] loanConfigs [::lyn::json::jarr $configs] products [::lyn::json::jarr $prods] \
            loans [::lyn::json::jarr $loans] comakers [::lyn::json::jarr $comakers] savingsTxns [::lyn::json::jarr $txns] \
            orders [::lyn::json::jarr $orders] \
            pettyCash [expr {$pcf ne "" ? [::lyn::json::from_dict $pcf {id custodian_id} {imprest_limit balance}] : [::lyn::json::jobj [dict create]]}] \
            vouchers [::lyn::json::jarr $vouchers] replenishments [::lyn::json::jarr $repls] \
            resolutions [::lyn::json::jarr $resList] raffles [::lyn::json::jarr $rafList] auditLogs [::lyn::json::jarr $audits]]]
    }

    proc _ok {{extra {}}} {
        set d [dict create ok [::lyn::json::jbool 1]]
        foreach {k v} $extra { dict set d $k $v }
        return [::lyn::json::jobj $d]
    }
    proc _err {msg} { return [::lyn::json::obj ok [::lyn::json::jbool 0] error [::lyn::json::jstr $msg]] }

    proc _quote_to_jval {q} {
        set sArr [list]
        foreach row [dict get $q schedule] { lappend sArr [::lyn::json::from_dict $row {month} {payment principal interest balance}] }
        return [::lyn::json::jobj [dict create \
            configId [::lyn::json::jint [dict get $q configId]] configCode [::lyn::json::jstr [dict get $q configCode]] \
            configName [::lyn::json::jstr [dict get $q configName]] method [::lyn::json::jstr [dict get $q method]] \
            annualRate [::lyn::json::jdouble [dict get $q annualRate]] principal [::lyn::json::jdouble [dict get $q principal]] \
            termMonths [::lyn::json::jint [dict get $q termMonths]] serviceFee [::lyn::json::jdouble [dict get $q serviceFee]] \
            netProceeds [::lyn::json::jdouble [dict get $q netProceeds]] monthlyPayment [::lyn::json::jdouble [dict get $q monthlyPayment]] \
            totalInterest [::lyn::json::jdouble [dict get $q totalInterest]] totalPayable [::lyn::json::jdouble [dict get $q totalPayable]] \
            schedule [::lyn::json::jarr $sArr]]]
    }

    # --- 7 v1 REST & Ledger CSV Endpoints ---
    proc _api_health {req argsDict} {
        return [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 1] service [::lyn::json::jstr "bayanicoop-api"]]]
    }

    proc _api_summary {req argsDict} {
        set totCbu [_scalar {SELECT COALESCE(SUM(share_capital),0) FROM members WHERE status='active'} {} 0.0]
        set totSav [_scalar {SELECT COALESCE(SUM(regular_savings + time_deposit),0) FROM members WHERE status='active'} {} 0.0]
        set totLoans [_scalar {SELECT COALESCE(SUM(balance),0) FROM loans WHERE status='active'} {} 0.0]
        return [::lyn::http::response_json [::lyn::json::obj \
            cooperative [::lyn::json::jstr "BayaniCoop Multi-Purpose Cooperative"] \
            activeMembers [::lyn::json::jint [_cnt members {status active}]] \
            totalShareCapital [::lyn::json::jdouble $totCbu] totalDeposits [::lyn::json::jdouble $totSav] \
            activeLoanPortfolio [::lyn::json::jdouble $totLoans] productsCount [::lyn::json::jint [_cnt products {active 1}]]]]
    }

    proc _api_loan_configs {req argsDict} {
        set arr [list]
        foreach c [::lyn::db::query {SELECT * FROM loan_configs ORDER BY id ASC}] {
            lappend arr [::lyn::json::from_dict $c {id max_term_months comakers_required} {annual_rate min_amount max_amount service_fee_pct board_threshold}]
        }
        return [::lyn::http::response_json [::lyn::json::jarr $arr]]
    }

    proc _api_loan_quote {req argsDict} {
        set q [dict get $req query]
        set cid [expr {[dict exists $q configId] ? [::lyn::util::as_int [dict get $q configId] 1] : 1}]
        set prin [expr {[dict exists $q principal] ? [::lyn::util::as_double [dict get $q principal] 25000.0] : 25000.0}]
        set term [expr {[dict exists $q termMonths] ? [::lyn::util::as_int [dict get $q termMonths] 12] : 12}]
        set cfg [_q1 {SELECT * FROM loan_configs WHERE id = ?} [list $cid]]
        if {$cfg eq ""} { return [::lyn::http::response_json [::lyn::json::obj error [::lyn::json::jstr "Loan config not found"]] 404] }
        return [::lyn::http::response_json [_quote_to_jval [_calc_quote $cfg $prin $term]]]
    }

    proc _api_store_products {req argsDict} {
        set arr [list]
        foreach p [::lyn::db::query {SELECT * FROM products WHERE active = 1 ORDER BY id ASC}] {
            lappend arr [::lyn::json::from_dict $p {id stock appliance_eligible active} {price}]
        }
        return [::lyn::http::response_json [::lyn::json::jarr $arr]]
    }

    proc _api_raffles {req argsDict} {
        set arr [list]
        foreach r [::lyn::db::query {SELECT * FROM raffles ORDER BY id DESC}] {
            lappend arr [::lyn::json::from_dict $r {id} {ticket_price}]
        }
        return [::lyn::http::response_json [::lyn::json::jarr $arr]]
    }

    proc _api_export_ledger {req argsDict} {
        set m [current_member]
        set lines [list "txn_id,member_code,member_name,account_type,kind,amount,balance_after,reference,created_at"]
        foreach t [::lyn::db::query {SELECT t.*, m.member_code, m.name AS member_name FROM savings_txns t JOIN members m ON m.id = t.member_id WHERE ? OR t.member_id = ? ORDER BY t.id ASC} [list [_is_staff $m] [dict get $m id]]] {
            lappend lines [_csv_row [list [dict get $t id] [dict get $t member_code] [dict get $t member_name] [dict get $t account_type] [dict get $t kind] [format %.2f [dict get $t amount]] [format %.2f [dict get $t balance_after]] [dict get $t reference] [dict get $t created_at]]]
        }
        return [::lyn::http::response 200 [list [list Content-Type "text/csv; charset=utf-8"] [list Content-Disposition {attachment; filename="bayanicoop-ledger.csv"}]] [join $lines "\n"]]
    }

    proc _register_endpoints {tblVar} {
        upvar 1 $tblVar tbl
        ::lyn::routing::add_endpoint tbl [dict create method GET pattern "/api/v1/health" name health handler ::app::coop::_api_health sourceFile app/boot.tcl]
        ::lyn::routing::add_endpoint tbl [dict create method GET pattern "/api/v1/summary" name summary handler ::app::coop::_api_summary sourceFile app/boot.tcl]
        ::lyn::routing::add_endpoint tbl [dict create method GET pattern "/api/v1/loan-configs" name loanConfigs handler ::app::coop::_api_loan_configs sourceFile app/boot.tcl]
        ::lyn::routing::add_endpoint tbl [dict create method GET pattern "/api/v1/loan-quote" name loanQuote handler ::app::coop::_api_loan_quote sourceFile app/boot.tcl]
        ::lyn::routing::add_endpoint tbl [dict create method GET pattern "/api/v1/store/products" name storeProducts handler ::app::coop::_api_store_products sourceFile app/boot.tcl]
        ::lyn::routing::add_endpoint tbl [dict create method GET pattern "/api/v1/raffles" name raffles handler ::app::coop::_api_raffles sourceFile app/boot.tcl]
        ::lyn::routing::add_endpoint tbl [dict create method GET pattern "/export/ledger.csv" name exportLedger attributes {requireAuth 1 abilities member} handler ::app::coop::_api_export_ledger sourceFile app/boot.tcl]
    }

    proc _adm_members {argsDict req} {
        set out [list]
        foreach r [::lyn::db::query {SELECT id, member_code, name, status, share_capital, regular_savings FROM members ORDER BY id ASC}] {
            lappend out [::lyn::json::from_dict $r {id} {share_capital regular_savings}]
        }
        return [::lyn::json::jarr $out]
    }
    proc _adm_loans {argsDict req} {
        set out [list]
        foreach r [::lyn::db::query {SELECT id, loan_number, principal, balance, status FROM loans ORDER BY id DESC}] {
            lappend out [::lyn::json::from_dict $r {id} {principal balance}]
        }
        return [::lyn::json::jarr $out]
    }
    proc _adm_products {argsDict req} {
        set out [list]
        foreach r [::lyn::db::query {SELECT id, sku, name, category, price, stock FROM products ORDER BY id ASC}] {
            lappend out [::lyn::json::from_dict $r {id stock} {price}]
        }
        return [::lyn::json::jarr $out]
    }
    proc _live_allow {u params} { return [_is_active $u] }

    proc boot {appId projectDir} {
        # Behind a web server of your own: TRUSTED_PROXIES=127.0.0.1 in the environment
        set proxies [split [string map {, " "} [::lyn::env::get TRUSTED_PROXIES ""]]]
        if {[llength $proxies]} { ::lyn::app::use $appId [list ::lyn::middleware::trusted_proxies_mw $proxies] }
        _ensure_db $projectDir
        ::lyn::auth::configure -table members -sessionUserResolver ::app::coop::current_member
        ::lyn::auth::define_gate member ::app::coop::_is_active
        ::lyn::auth::define_gate staff ::app::coop::_is_staff
        ::lyn::auth::define_gate director ::app::coop::_is_director
        ::lyn::live::reset
        ::lyn::live::channel coop ::app::coop::_live_allow

        ::lyn::admin::reset
        ::lyn::admin::group "BayaniCoop" dashboard 1 "Member equity, loan portfolio & Coop Mart"
        ::lyn::admin::register coop_members [dict create group BayaniCoop type table title "Members & Equity" order 1 columns {id member_code name status share_capital regular_savings}] ::app::coop::_adm_members
        ::lyn::admin::register coop_loans [dict create group BayaniCoop type table title "Loan Portfolio" order 2 columns {id loan_number principal balance status}] ::app::coop::_adm_loans
        ::lyn::admin::register coop_products [dict create group BayaniCoop type table title "Coop Mart Catalog" order 3 columns {id sku name category price stock}] ::app::coop::_adm_products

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
proc ::app::boot {appId rootDir} { ::app::coop::boot $appId $rootDir }
