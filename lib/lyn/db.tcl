# lib/lyn/db.tcl — Native SQLite3 Driver, QueryBuilder (H-21), Migrations & ActiveRecord ORM (H-22)

package require sqlite3

namespace eval ::lyn::db {
    variable connections [dict create]
    variable conn_dsn [dict create]
    variable in_tx [dict create]
    variable after_commit_cbs [dict create]
    variable query_listener ""
    variable allowed_ops {= != <> < <= > >= LIKE {NOT LIKE} IS {IS NOT}}

    proc reset {} {
        variable connections
        variable conn_dsn
        variable in_tx
        variable after_commit_cbs
        variable query_listener
        dict for {name cmd} $connections {
            catch {$cmd close}
        }
        set connections [dict create]
        set conn_dsn [dict create]
        set in_tx [dict create]
        set after_commit_cbs [dict create]
        set query_listener ""
    }

    proc set_query_listener {cmd} {
        variable query_listener
        set query_listener $cmd
    }

    proc is_valid_ident {ident} {
        if {$ident eq ""} { return 0 }
        foreach seg [split $ident "."] {
            if {![regexp {^[A-Za-z_][A-Za-z0-9_]*$} $seg]} { return 0 }
        }
        return 1
    }

    # H-21: Strict identifier quoting
    proc quote_ident {ident} {
        if {![is_valid_ident $ident]} {
            return -code error -errorcode {LYN_SQL_IDENT} "Invalid SQL identifier '$ident' (H-21)"
        }
        set parts [list]
        foreach seg [split $ident "."] { lappend parts "\"$seg\"" }
        return [join $parts "."]
    }

    proc connect {dsn {name "default"}} {
        variable connections
        variable conn_dsn
        variable in_tx
        variable after_commit_cbs

        if {[dict exists $connections $name]} {
            catch {[dict get $connections $name] close}
        }
        set path $dsn
        if {[string match "sqlite:*" $dsn]} {
            set path [string range $dsn 7 end]
        }
        if {$path ne ":memory:" && [file dirname $path] ne "."} {
            file mkdir [file dirname $path]
        }
        set cmd "::lyn::db::_conn_${name}"
        catch {$cmd close}
        sqlite3 $cmd $path
        $cmd timeout 5000
        if {$path ne ":memory:"} {
            catch {$cmd eval {PRAGMA journal_mode=WAL;}}
        }
        catch {$cmd eval {PRAGMA foreign_keys=ON;}}
        dict set connections $name $cmd
        dict set conn_dsn $name $dsn
        dict set in_tx $name 0
        dict set after_commit_cbs $name [list]
        return $cmd
    }

    proc is_connected {{name "default"}} {
        variable connections
        return [dict exists $connections $name]
    }

    proc dsn {{name "default"}} {
        variable conn_dsn
        if {[dict exists $conn_dsn $name]} { return [dict get $conn_dsn $name] }
        return ""
    }

    proc _cmd {{name "default"}} {
        variable connections
        if {![dict exists $connections $name]} {
            return -code error "Database connection '$name' is not connected"
        }
        return [dict get $connections $name]
    }

    # Rewrite positional `?` placeholders outside quotes into SQLite `:__p0`, `:__p1`, ...
    proc _rewrite_sql {sql numBindings} {
        set out ""
        set len [string length $sql]
        set inSingle 0
        set inDouble 0
        set idx 0
        for {set i 0} {$i < $len} {incr i} {
            set ch [string index $sql $i]
            if {$ch eq "'" && !$inDouble} {
                set inSingle [expr {!$inSingle}]
                append out $ch
            } elseif {$ch eq "\"" && !$inSingle} {
                set inDouble [expr {!$inDouble}]
                append out $ch
            } elseif {$ch eq "?" && !$inSingle && !$inDouble} {
                append out ":__p${idx}"
                incr idx
            } else {
                append out $ch
            }
        }
        return $out
    }

    proc _log_query {sql ms rows} {
        variable query_listener
        if {$query_listener ne ""} {
            catch {uplevel #0 [list {*}$query_listener [dict create sql $sql durationMs $ms rows $rows]]}
        }
    }

    # Execute SELECT returning list of dicts (NULL values stored as empty string; use query_typed for null distinction)
    proc query {sql {bindings {}} {name "default"}} {
        set cmd [_cmd $name]
        set rewritten [_rewrite_sql $sql [llength $bindings]]
        set idx 0
        foreach b $bindings {
            if {[::lyn::json::is_jval $b]} {
                set t [::lyn::json::jtype $b]
                if {$t eq "null"} {
                    # Leave variable unset so SQLite binds NULL!
                    unset -nocomplain __p${idx}
                } else {
                    set __p${idx} [::lyn::json::unwrap $b]
                }
            } elseif {$b eq "__LYN_NULL__"} {
                unset -nocomplain __p${idx}
            } else {
                set __p${idx} $b
            }
            incr idx
        }
        set t0 [clock milliseconds]
        set rows [list]
        $cmd eval $rewritten rowArr {
            set d [dict create]
            foreach col $rowArr(*) {
                dict set d $col $rowArr($col)
            }
            lappend rows $d
        }
        _log_query $sql [expr {[clock milliseconds] - $t0}] [llength $rows]
        return $rows
    }

    proc execute {sql {bindings {}} {name "default"}} {
        set cmd [_cmd $name]
        set rewritten [_rewrite_sql $sql [llength $bindings]]
        set idx 0
        foreach b $bindings {
            if {[::lyn::json::is_jval $b]} {
                if {[::lyn::json::jtype $b] eq "null"} {
                    unset -nocomplain __p${idx}
                } else {
                    set __p${idx} [::lyn::json::unwrap $b]
                }
            } elseif {$b eq "__LYN_NULL__"} {
                unset -nocomplain __p${idx}
            } else {
                set __p${idx} $b
            }
            incr idx
        }
        set t0 [clock milliseconds]
        $cmd eval $rewritten
        set changes [$cmd changes]
        _log_query $sql [expr {[clock milliseconds] - $t0}] $changes
        return $changes
    }

    proc insert_get_id {sql {bindings {}} {name "default"}} {
        execute $sql $bindings $name
        return [[_cmd $name] last_insert_rowid]
    }

    proc after_commit {cb {name "default"}} {
        variable in_tx
        variable after_commit_cbs
        if {[dict exists $in_tx $name] && [dict get $in_tx $name] > 0} {
            set list [dict get $after_commit_cbs $name]
            lappend list $cb
            dict set after_commit_cbs $name $list
        } else {
            uplevel #0 $cb
        }
    }

    proc transaction {body {name "default"} {immediate 1}} {
        variable in_tx
        variable after_commit_cbs
        set cmd [_cmd $name]
        set depth [expr {[dict exists $in_tx $name] ? [dict get $in_tx $name] : 0}]
        if {$depth > 0} {
            set sp "lyn_sp_${depth}"
            $cmd eval "SAVEPOINT $sp"
            dict set in_tx $name [expr {$depth + 1}]
            set rc [catch {uplevel 1 $body} res opts]
            dict set in_tx $name $depth
            if {$rc != 0 && $rc != 2} {
                catch {$cmd eval "ROLLBACK TO SAVEPOINT $sp"}
                catch {$cmd eval "RELEASE SAVEPOINT $sp"}
                return -options $opts $res
            }
            $cmd eval "RELEASE SAVEPOINT $sp"
            if {$rc == 2} { return -options $opts $res }
            return $res
        }
        $cmd eval [expr {$immediate ? "BEGIN IMMEDIATE" : "BEGIN"}]
        dict set in_tx $name 1
        dict set after_commit_cbs $name [list]
        set rc [catch {uplevel 1 $body} res opts]
        if {$rc != 0 && $rc != 2} {
            catch {$cmd eval "ROLLBACK"}
            dict set in_tx $name 0
            dict set after_commit_cbs $name [list]
            return -options $opts $res
        }
        $cmd eval "COMMIT"
        dict set in_tx $name 0
        set cbs [dict get $after_commit_cbs $name]
        dict set after_commit_cbs $name [list]
        foreach cb $cbs { catch {uplevel #0 $cb} }
        if {$rc == 2} { return -options $opts $res }
        return $res
    }

    # Ends what a request left open: a transaction must not reach the next request.
    proc rollback_open {} {
        variable connections; variable in_tx; variable after_commit_cbs
        dict for {name cmd} $connections {
            catch {$cmd eval ROLLBACK}
            dict set in_tx $name 0
            dict set after_commit_cbs $name [list]
        }
    }

    proc tables {{name "default"}} {
        if {![is_connected $name]} { return [list] }
        set rows [query {SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name ASC} {} $name]
        set out [list]
        foreach r $rows { lappend out [dict get $r name] }
        return $out
    }

    proc columns {tableName {name "default"}} {
        set q [quote_ident $tableName]
        return [query "PRAGMA table_info($q)" {} $name]
    }

    # --- QueryBuilder (H-21 safe identifiers & operator allowlist) ---

    proc qb {tableName {conn "default"}} {
        return [dict create table $tableName conn $conn cols [list "*"] wheres [list] bindings [list] orders [list] limit -1 offset -1]
    }

    proc qb_where {q col op {val "__LYN_UNSET__"}} {
        variable allowed_ops
        if {$val eq "__LYN_UNSET__"} {
            set val $op; set op "="
        }
        set upOp [string toupper [string trim $op]]
        if {$upOp ni $allowed_ops} {
            return -code error -errorcode {LYN_SQL_OP} "Disallowed SQL operator '$op' (H-21)"
        }
        set qcol [quote_ident $col]
        set ws [dict get $q wheres]
        set bs [dict get $q bindings]
        if {$upOp eq "IS" || $upOp eq "IS NOT"} {
            lappend ws "$qcol $upOp NULL"
        } else {
            lappend ws "$qcol $upOp ?"
            lappend bs $val
        }
        dict set q wheres $ws
        dict set q bindings $bs
        return $q
    }

    proc qb_order {q col {dir "ASC"}} {
        set d [string toupper [string trim $dir]]
        if {$d ni {ASC DESC}} {
            return -code error -errorcode {LYN_SQL_DIR} "Invalid ORDER BY direction '$dir' (H-21)"
        }
        set os [dict get $q orders]
        lappend os "[quote_ident $col] $d"
        dict set q orders $os
        return $q
    }

    proc qb_limit {q n} { dict set q limit [expr {int($n)}]; return $q }
    proc qb_offset {q n} { dict set q offset [expr {int($n)}]; return $q }

    proc _qb_where_sql {q} {
        set ws [dict get $q wheres]
        if {[llength $ws] == 0} { return "" }
        return " WHERE [join $ws { AND }]"
    }

    proc qb_get {q} {
        set qt [quote_ident [dict get $q table]]
        set sql "SELECT * FROM $qt[_qb_where_sql $q]"
        if {[llength [dict get $q orders]] > 0} {
            append sql " ORDER BY [join [dict get $q orders] {, }]"
        }
        if {[dict get $q limit] >= 0} { append sql " LIMIT [dict get $q limit]" }
        if {[dict get $q offset] >= 0} { append sql " OFFSET [dict get $q offset]" }
        return [query $sql [dict get $q bindings] [dict get $q conn]]
    }

    proc qb_first {q} {
        set rows [qb_get [qb_limit $q 1]]
        return [expr {[llength $rows] > 0 ? [lindex $rows 0] : ""}]
    }

    proc qb_count {q} {
        set qt [quote_ident [dict get $q table]]
        set rows [query "SELECT COUNT(*) AS c FROM $qt[_qb_where_sql $q]" [dict get $q bindings] [dict get $q conn]]
        return [expr {[llength $rows] > 0 ? [dict get [lindex $rows 0] c] : 0}]
    }

    proc qb_insert {q rowDict} {
        set qt [quote_ident [dict get $q table]]
        set cols [list]; set phs [list]; set bs [list]
        dict for {k v} $rowDict {
            lappend cols [quote_ident $k]
            lappend phs "?"
            lappend bs $v
        }
        return [insert_get_id "INSERT INTO $qt ([join $cols ,]) VALUES ([join $phs ,])" $bs [dict get $q conn]]
    }

    # An UPDATE or DELETE has only the where conditions: a limit or offset left out without a word would change every matching row
    proc _only_wheres {q name} {
        foreach part {limit offset} {
            if {[dict get $q $part] < 0} { continue }
            return -code error -errorcode {LYN_SQL_PART} "$name can't follow qb_$part, which it would leave out: pick the rows first with qb_get, then $name each by its id"
        }
    }

    proc qb_update {q updDict} {
        _only_wheres $q qb_update
        set qt [quote_ident [dict get $q table]]
        set sets [list]; set bs [list]
        dict for {k v} $updDict {
            lappend sets "[quote_ident $k] = ?"
            lappend bs $v
        }
        foreach wb [dict get $q bindings] { lappend bs $wb }
        return [execute "UPDATE $qt SET [join $sets {, }][_qb_where_sql $q]" $bs [dict get $q conn]]
    }

    proc qb_delete {q} {
        _only_wheres $q qb_delete
        set qt [quote_ident [dict get $q table]]
        return [execute "DELETE FROM $qt[_qb_where_sql $q]" [dict get $q bindings] [dict get $q conn]]
    }
}

# --- Migrations ---
namespace eval ::lyn::migrations {
    proc ensure_table {} {
        ::lyn::db::execute {
            CREATE TABLE IF NOT EXISTS _lyn_migrations (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL UNIQUE,
                batch INTEGER NOT NULL,
                applied_at INTEGER NOT NULL
            )
        }
    }

    proc _parse_sql_file {path} {
        set fh [open $path r]; fconfigure $fh -encoding utf-8
        set raw [read $fh]; close $fh
        set up ""; set down ""; set mode "up"
        foreach line [split $raw "\n"] {
            set t [string tolower [string trim $line]]
            if {[string match "-- down*" $t]} { set mode "down"; continue }
            if {[string match "-- up*" $t]} { set mode "up"; continue }
            if {$mode eq "up"} { append up "$line\n" } else { append down "$line\n" }
        }
        return [list [string trim $up] [string trim $down]]
    }

    proc status {dir} {
        ensure_table
        set applied [dict create]
        foreach r [::lyn::db::query {SELECT name, batch, applied_at FROM _lyn_migrations ORDER BY id ASC}] {
            dict set applied [dict get $r name] $r
        }
        set out [list]
        foreach f [lsort [glob -nocomplain -directory $dir *.sql]] {
            set name [file tail $f]
            if {[dict exists $applied $name]} {
                set r [dict get $applied $name]
                lappend out [dict create name $name status "applied" batch [dict get $r batch] appliedAt [dict get $r applied_at]]
            } else {
                lappend out [dict create name $name status "pending" batch 0 appliedAt 0]
            }
        }
        return $out
    }

    proc migrate {dir} {
        ensure_table
        set maxBatchRow [lindex [::lyn::db::query {SELECT COALESCE(MAX(batch), 0) AS b FROM _lyn_migrations}] 0]
        set nextBatch [expr {[dict get $maxBatchRow b] + 1}]
        set ran [list]
        foreach item [status $dir] {
            if {[dict get $item status] ne "pending"} { continue }
            set name [dict get $item name]
            foreach {upSql _} [_parse_sql_file [file join $dir $name]] {}
            ::lyn::db::transaction {
                if {$upSql ne ""} { ::lyn::db::execute $upSql }
                ::lyn::db::execute {INSERT INTO _lyn_migrations (name, batch, applied_at) VALUES (?, ?, ?)} [list $name $nextBatch [clock seconds]]
            }
            lappend ran $name
        }
        return $ran
    }

    proc rollback {dir} {
        ensure_table
        set maxBatchRow [lindex [::lyn::db::query {SELECT COALESCE(MAX(batch), 0) AS b FROM _lyn_migrations}] 0]
        set batch [dict get $maxBatchRow b]
        if {$batch <= 0} { return [list] }
        set rows [::lyn::db::query {SELECT name FROM _lyn_migrations WHERE batch = ? ORDER BY id DESC} [list $batch]]
        set rolled [list]
        foreach r $rows {
            set name [dict get $r name]
            set path [file join $dir $name]
            set downSql ""
            if {[file isfile $path]} {
                foreach {_ downSql} [_parse_sql_file $path] {}
            }
            ::lyn::db::transaction {
                if {$downSql ne ""} { ::lyn::db::execute $downSql }
                ::lyn::db::execute {DELETE FROM _lyn_migrations WHERE name = ?} [list $name]
            }
            lappend rolled $name
        }
        return $rolled
    }
}

# --- ActiveRecord ORM with H-22 Mass-Assignment & Hidden Protection ---
namespace eval ::lyn::model {
    variable defs [dict create]

    proc reset {} { variable defs; set defs [dict create] }

    proc define {modelName spec} {
        variable defs
        if {![dict exists $spec table]} { dict set spec table "[string tolower $modelName]s" }
        if {![dict exists $spec primaryKey]} { dict set spec primaryKey "id" }
        if {![dict exists $spec fillable]} { dict set spec fillable [list] }
        if {![dict exists $spec guarded]} { dict set spec guarded [list "*"] }
        if {![dict exists $spec hidden]} { dict set spec hidden [list] }
        dict set defs $modelName $spec
    }

    proc _filter_mass_assign {spec inputDict} {
        set fillable [dict get $spec fillable]
        set guarded [dict get $spec guarded]
        set out [dict create]
        dict for {k v} $inputDict {
            if {[llength $fillable] > 0} {
                if {$k in $fillable} { dict set out $k $v }
            } elseif {"*" ni $guarded && $k ni $guarded} {
                dict set out $k $v
            }
        }
        return $out
    }

    proc _strip_hidden {spec row} {
        if {$row eq ""} { return "" }
        foreach h [dict get $spec hidden] { dict unset row $h }
        return $row
    }

    proc create {modelName inputDict} {
        variable defs
        set spec [dict get $defs $modelName]
        set filtered [_filter_mass_assign $spec $inputDict]
        if {[dict size $filtered] == 0} {
            return -code error -errorcode {LYN_MASS_ASSIGN} "No fillable attributes provided for $modelName (H-22)"
        }
        set id [::lyn::db::qb_insert [::lyn::db::qb [dict get $spec table]] $filtered]
        return [find $modelName $id]
    }

    proc find {modelName id} {
        variable defs
        set spec [dict get $defs $modelName]
        set row [::lyn::db::qb_first [::lyn::db::qb_where [::lyn::db::qb [dict get $spec table]] [dict get $spec primaryKey] "=" $id]]
        return [_strip_hidden $spec $row]
    }

    proc all {modelName} {
        variable defs
        set spec [dict get $defs $modelName]
        set rows [::lyn::db::qb_get [::lyn::db::qb [dict get $spec table]]]
        set out [list]
        foreach r $rows { lappend out [_strip_hidden $spec $r] }
        return $out
    }
}
