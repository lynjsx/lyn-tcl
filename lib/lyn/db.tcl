# lib/lyn/db.tcl — Native SQLite3 Driver, QueryBuilder (H-21), Migrations & ActiveRecord ORM (H-22)

package require sqlite3

namespace eval ::lyn::db {
    variable connections [dict create]
    variable conn_dsn [dict create]
    variable in_tx [dict create]
    variable open_in [list]           ;# the connections of the open `transaction`s, the innermost last
    variable after_commit_cbs [dict create]
    variable query_listener ""
    variable opened 0                 ;# how many were opened, for the names of their commands
    variable waiting [dict create]    ;# name -> dsn of a database that is opened by the first query
    variable files [dict create]      ;# name -> {path which-file which-journal} of an open file, see _which
    variable gone [dict create]       ;# name -> path of a file that was removed while it was open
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
        variable waiting [dict create]
        variable files [dict create]
        variable gone [dict create]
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

    # A name of a table or a column as it is, in quotes: order-items, select, one with a quote or an emoji. For names that come
    # from the database itself; what a visitor sends goes through quote_ident
    proc quote_any {name} {
        if {$name eq "" || [string first \x00 $name] >= 0} {
            return -code error -errorcode {LYN_SQL_IDENT} "Invalid SQL identifier (H-21)"
        }
        return "\"[string map {\" \"\"} $name]\""
    }

    # The path of a database, or :memory:, from what may name one: a path, sqlite:PATH, sqlite://PATH (three slashes before an
    # absolute one) and file:PATH. The address of another database is an error, or it would be the name of a new, empty file
    proc path_of {dsn} {
        set path $dsn
        if {[regexp -nocase {^sqlite:(?://)?(.*)$} $dsn -> path]} { return [_named $dsn $path] }
        if {[regexp -nocase {^file:(?://(?:localhost)?(?=/))?(.*)$} $dsn -> path]} {
            if {![regexp {[?#%]} $path]} { return [_named $dsn $path] }
            return -code error "The database '[::lyn::mask::secrets $dsn {}]' has parameters or encoded characters in it, which Lyn doesn't read: name the file with sqlite:PATH"
        }
        # (one letter is a drive of Windows)
        if {[regexp {^[A-Za-z][A-Za-z0-9+.-]+:} $dsn]} {
            return -code error "The database '[::lyn::mask::secrets $dsn {}]' is not an SQLite one: Lyn Tcl works with SQLite only, as sqlite:database/app.sqlite"
        }
        return [_named $dsn $path]
    }
    proc _named {dsn path} {
        if {$path eq ""} { return -code error "The database '$dsn' names no file: write sqlite:PATH, or sqlite::memory:" }
        return $path
    }

    # Names a database without opening it: the first query does, and creates the file then
    proc connect_later {dsn {name "default"}} {
        path_of $dsn
        variable waiting; variable connections; variable conn_dsn; variable gone
        dict unset gone $name
        if {[dict exists $connections $name]} {
            catch {[dict get $connections $name] close}
            dict unset connections $name
        }
        dict set waiting $name $dsn
        dict set conn_dsn $name $dsn
    }

    # Whether the file of a database that waits isn't there yet: asking it for its tables shouldn't create it. Only a clear "no
    # such file" says so. A folder that can't be looked into, a link to nothing and a file that was there before don't: an app
    # without accounts lets the developer into its console
    proc _untouched {name} {
        variable waiting; variable connections; variable gone
        if {[dict exists $connections $name] || ![dict exists $waiting $name] || [dict exists $gone $name]} { return 0 }
        set path [path_of [dict get $waiting $name]]
        return [expr {$path ne ":memory:" && [catch {file lstat $path about} why opts] && [lindex [dict get $opts -errorcode] 1] eq "ENOENT"}]
    }

    # Which file a path is now: {device inode}, "" when there is none
    proc _which {path} { return [if {![catch {file stat $path about}]} {list $about(dev) $about(ino)}] }

    # Before a request: a database whose file was replaced since it was opened is opened again, or the app would go on reading and
    # writing the old one, which nobody sees any more. When the file was removed every query is an error until there is one
    # again, never an empty database in its place
    proc check_files {} {
        variable files; variable waiting; variable connections; variable conn_dsn; variable gone; variable in_tx
        dict for {name opened} $files {
            foreach {path was journal} $opened {}
            set now [_which $path]
            if {$now eq $was || ![dict exists $connections $name] || [dict get $in_tx $name] > 0} { continue }
            connect_later [dict get $conn_dsn $name] $name
            dict unset files $name
            # What the old file's journal still holds would be written into the new one. One that came with the new file stays
            if {$journal ne "" && [_which $path-wal] eq $journal} { file delete $path-wal $path-shm }
            if {$now eq ""} { dict set gone $name $path }
            catch {puts stderr "The database file $path was [expr {$now eq "" ? "removed" : "replaced"}] while the app was running[expr {$now eq "" ? ": put it back, or start the app again" : ": it is opened again"}]"}
        }
    }

    # Whether the file of an open database isn't at its path any more
    proc _moved {name} {
        variable files
        return [expr {[dict exists $files $name] && [_which [lindex [dict get $files $name] 0]] ne [lindex [dict get $files $name] 1]}]
    }

    # Runs a script that may be run again: while its database can't be read, as when somebody puts back a copy of it, a worker
    # tries for some seconds more. Not a web server, whose visitors all wait meanwhile
    variable patience_ms 0
    proc patiently {script} {
        variable patience_ms
        set until [expr {[clock milliseconds] + $patience_ms}]
        while {1} {
            check_files
            set rc [catch {uplevel 1 $script} res opts]
            if {$rc != 1 || ![is_error $opts 1] || [clock milliseconds] >= $until} { return -options [dict incr opts -level] $res }
            after 250
        }
    }

    # An error of a statement says so in its code: {LYN_DB 26}, with SQLite's number
    proc _failed {cmd opts} {
        set number 1
        catch {set number [$cmd errorcode]}
        return [dict replace $opts -errorcode [list LYN_DB $number]]
    }

    # Whether an error (the options that `catch` gives) is the database's; `down`: only one that can't be opened or read at all
    proc is_error {opts {down 0}} {
        foreach {kind number} [dict get $opts -errorcode] break
        if {$kind eq "LYN_DB_UNREADABLE"} { return 1 }
        # (busy, locked, a failure of the disk, damaged, can't be opened, not permitted, no database)
        return [expr {$kind eq "LYN_DB" && (!$down || $number in {5 6 10 11 14 23 26})}]
    }

    # In a `transaction` SQLite may have ended it by itself, as when the disk is full: what is written after that would stay,
    # although the transaction fails
    proc _still_in_transaction {cmd name} {
        variable in_tx
        if {[dict get $in_tx $name] < 1 || [catch {$cmd eval BEGIN}]} { return }
        $cmd eval ROLLBACK
        return -code error -errorcode {LYN_DB 1} "The transaction has ended already, by an error of the database or a ROLLBACK, and nothing of it was kept: no more can be done in it"
    }

    # Opens a database. One that can't be read (its file is something else) is tried again by each query, which says why
    proc connect {dsn {name "default"}} {
        connect_later $dsn $name
        if {[catch {_open $dsn $name} cmd opts]} {
            if {[lindex [dict get $opts -errorcode] 0] eq "LYN_DB_UNREADABLE"} { return "" }
            variable waiting; variable conn_dsn
            dict unset waiting $name
            dict unset conn_dsn $name
            return -options $opts $cmd
        }
        return $cmd
    }

    proc _open {dsn name} {
        variable connections; variable waiting; variable in_tx; variable after_commit_cbs; variable opened
        set path [path_of $dsn]
        if {$path ne ":memory:" && [file dirname $path] ne "."} {
            file mkdir [file dirname $path]
        }
        # (a number: a connection's name may have spaces or colons in it)
        set cmd "::lyn::db::_conn_[incr opened]"
        sqlite3 $cmd [_native_path $path]
        $cmd timeout 5000
        if {$path ne ":memory:"} {
            catch {$cmd eval {PRAGMA journal_mode=WAL;}}
        }
        catch {$cmd eval {PRAGMA foreign_keys=ON;}}
        # A file that is no database is only known when it is read. Kept open, it would stay that one when somebody puts it right
        if {[catch {$cmd eval {SELECT COUNT(*) FROM sqlite_master}} why] && [$cmd errorcode] in {11 14 26}} {
            $cmd close
            return -code error -errorcode LYN_DB_UNREADABLE $why
        }
        dict set connections $name $cmd
        dict unset waiting $name
        variable files; variable gone
        dict unset files $name
        dict unset gone $name
        if {$path ne ":memory:"} { dict set files $name [list $path [_which $path] [_which $path-wal]] }
        dict set in_tx $name 0
        dict set after_commit_cbs $name [list]
        return $cmd
    }

    # The connections of the app, the default one first, then as they were made. Nothing is opened for this
    proc connection_names {} {
        variable conn_dsn
        set names [dict keys $conn_dsn]
        set at [lsearch -exact $names default]
        return [if {$at > 0} {concat default [lreplace $names $at $at]} else {set names}]
    }

    proc is_connected {{name "default"}} {
        variable connections; variable waiting
        return [expr {[dict exists $connections $name] || [dict exists $waiting $name]}]
    }

    proc dsn {{name "default"}} {
        variable conn_dsn
        if {[dict exists $conn_dsn $name]} { return [dict get $conn_dsn $name] }
        return ""
    }

    proc _cmd {{name "default"}} {
        variable connections; variable waiting; variable gone
        if {![dict exists $connections $name] && [dict exists $waiting $name]} {
            if {[dict exists $gone $name] && ![file exists [dict get $gone $name]]} {
                return -code error -errorcode LYN_DB_UNREADABLE "The database file [dict get $gone $name] was removed while the app was running. Put it back, or start the app again"
            }
            if {[catch {_open [dict get $waiting $name] $name} why opts]} { return -options [dict replace $opts -errorcode LYN_DB_UNREADABLE] $why }
        }
        if {![dict exists $connections $name]} {
            return -code error "Database connection '$name' is not connected"
        }
        return [dict get $connections $name]
    }

    # `?` and `?2` outside texts, names in quotes and comments, as :__p0, :__p1, ... for the values: ?2 is the second one, and a
    # `?` the one after the highest before it, as SQLite counts them
    proc _rewrite_sql {sql numBindings} {
        if {[string first ? $sql] < 0} { return $sql }
        set out ""
        set at 0
        set highest 0
        foreach span [regexp -all -inline -indices {'(?:[^']|'')*'|"(?:[^"]|"")*"|`[^`]*`|\[[^\]]*\]|--[^\n]*|/\*(?:[^*]|\*+[^*/])*\*+/|\?[0-9]*} $sql] {
            foreach {from to} $span {}
            if {[string index $sql $from] ne "?"} { continue }
            set number [expr {$highest + 1}]
            if {$to > $from} { scan [string range $sql [expr {$from + 1}] $to] %lld number }
            if {$number > $highest} { set highest $number }
            append out [string range $sql $at [expr {$from - 1}]] ":__p[expr {$number - 1}]"
            set at [expr {$to + 1}]
        }
        return [append out [string range $sql $at end]]
    }

    # Text as the database keeps it, UTF-8. Tcl 8.5 has characters beyond \uffff in two forms of its own (see ::lyn::util::utf8),
    # and SQLite would store those: what it reads from bytes itself is right
    proc _native {cmd text} {
        if {![regexp $::lyn::util::beyond $text]} { return $text }
        set _lyn_bytes [::lyn::util::utf8 $text]
        return [$cmd onecolumn {SELECT CAST(@_lyn_bytes AS TEXT)}]
    }

    # A path as SQLite needs it, in the bytes that Tcl's own `file` and `open` use. For an emoji in it Tcl 8.6 gives others
    proc _native_path {path} {
        if {![regexp $::lyn::util::beyond $path]} { return $path }
        sqlite3 ::lyn::db::_path_text :memory:
        set _lyn_bytes [encoding convertto [encoding system] $path]
        set path [::lyn::db::_path_text onecolumn {SELECT CAST(@_lyn_bytes AS TEXT)}]
        ::lyn::db::_path_text close
        return $path
    }

    # A value or a name that comes out of SQLite, as text of Tcl's own. SQLite hands Tcl the bytes of an emoji as they are, and
    # in Tcl 8.6 `string tolower` of such a text writes past its end, which ends the server
    proc _text {value} { return [string range $value 0 end] }

    # The table with this name as `tables` gives it, or ""
    proc find_table {given {name "default"}} {
        set wanted [::lyn::util::utf8 $given]
        foreach t [tables $name] { if {$t eq $given || [::lyn::util::utf8 $t] eq $wanted} { return $t } }
        return ""
    }

    proc _log_query {sql fromUs rows {bindings {}} {name default}} {
        variable query_listener
        if {$query_listener ne ""} {
            set now [clock microseconds]
            catch {uplevel #0 [list {*}$query_listener [dict create sql $sql durationMs [::lyn::util::round2 [expr {($now - $fromUs) / 1000.0}]] rows $rows \
                bindings $bindings connection $name time [expr {$fromUs / 1000000.0}]]]}
        }
    }

    # A value of the database for Studio, with the type that SQLite says it has. JavaScript would round a whole number past
    # 2^53, and bytes aren't text: both are told as text
    proc typed_value {v type} {
        switch -- $type {
            null { return [::lyn::json::jnull] }
            integer { return [expr {$v > 9007199254740991 || $v < -9007199254740991 ? [::lyn::json::jstr $v] : [::lyn::json::jint $v]}] }
            real { return [::lyn::json::jdouble $v] }
            blob {
                binary scan [string range $v 0 31] H* hex
                return [::lyn::json::jstr "binary, [string length $v] bytes: 0x$hex[expr {[string length $v] > 32 ? "..." : ""}]"]
            }
        }
        return [::lyn::json::jstr $v]
    }

    # {rows count columns} of a statement: the first `keep` rows as typed objects. `types`: the statement can be put into
    # another one, which asks for the type of each value; without, a value that looks like a number is one
    proc typed_rows {sql keep {name "default"} {types 1}} {
        set cmd [_cmd $name]
        set sql [_native $cmd $sql]
        set from [clock microseconds]
        set columns [_columns_of $cmd [expr {$types ? "SELECT * FROM (\n$sql\n) LIMIT 0" : $sql}] $types]
        set rows [list]
        set count 0
        if {$types} {
            set names [list]; set asked [list]
            for {set i 0} {$i < [llength $columns]} {incr i} { lappend names c$i; lappend asked "c$i, typeof(c$i) AS t$i" }
            $cmd eval "WITH _lyn([join $names ,]) AS (\n$sql\n) SELECT [join $asked ,] FROM _lyn" cell {
                if {[incr count] > $keep} { continue }
                set row [dict create]
                set i 0
                foreach c $columns { dict set row $c [typed_value [_text $cell(c$i)] $cell(t$i)]; incr i }
                lappend rows [::lyn::json::jobj $row]
            }
        } else {
            $cmd eval $sql cell {
                if {[incr count] > $keep} { continue }
                set row [dict create]
                foreach c $cell(*) {
                    dict set row [_text $c] [typed_value [_text $cell($c)] [expr {$cell($c) ne "" && [::lyn::util::whole $cell($c)] eq $cell($c) ? "integer" : "text"}]]
                }
                lappend rows [::lyn::json::jobj $row]
            }
        }
        _log_query $sql $from $count {} $name
        return [list $rows $count $columns]
    }

    # The names of a statement's columns, also when it gives no row
    proc _columns_of {cmd sql run} {
        if {!$run} { return [list] }
        $cmd eval $sql cell {}
        set names [list]
        foreach c $cell(*) { lappend names [_text $c] }
        return $names
    }

    # Execute SELECT returning list of dicts (NULL values stored as empty string; use query_typed for null distinction)
    proc query {sql {bindings {}} {name "default"}} {
        set cmd [_cmd $name]
        _still_in_transaction $cmd $name
        set rewritten [_native $cmd [_rewrite_sql $sql [llength $bindings]]]
        set idx 0
        foreach b $bindings {
            if {[::lyn::json::is_jval $b]} {
                set t [::lyn::json::jtype $b]
                if {$t eq "null"} {
                    # Leave variable unset so SQLite binds NULL!
                    unset -nocomplain __p${idx}
                } else {
                    set __p${idx} [_native $cmd [::lyn::json::unwrap $b]]
                }
            } elseif {$b eq "__LYN_NULL__"} {
                unset -nocomplain __p${idx}
            } else {
                set __p${idx} [_native $cmd $b]
            }
            incr idx
        }
        set t0 [clock microseconds]
        set rows [list]
        if {[catch {
            $cmd eval $rewritten rowArr {
                set d [dict create]
                foreach col $rowArr(*) {
                    dict set d [_text $col] [_text $rowArr($col)]
                }
                lappend rows $d
            }
        } why opts]} { return -options [_failed $cmd $opts] $why }
        _log_query $sql $t0 [llength $rows] $bindings $name
        return $rows
    }

    proc execute {sql {bindings {}} {name "default"}} {
        set cmd [_cmd $name]
        _still_in_transaction $cmd $name
        set rewritten [_native $cmd [_rewrite_sql $sql [llength $bindings]]]
        set idx 0
        foreach b $bindings {
            if {[::lyn::json::is_jval $b]} {
                if {[::lyn::json::jtype $b] eq "null"} {
                    unset -nocomplain __p${idx}
                } else {
                    set __p${idx} [_native $cmd [::lyn::json::unwrap $b]]
                }
            } elseif {$b eq "__LYN_NULL__"} {
                unset -nocomplain __p${idx}
            } else {
                set __p${idx} [_native $cmd $b]
            }
            incr idx
        }
        set t0 [clock microseconds]
        if {[catch {$cmd eval $rewritten} why opts]} { return -options [_failed $cmd $opts] $why }
        set changes [$cmd changes]
        _log_query $sql $t0 $changes $bindings $name
        return $changes
    }

    # Statements as they are written, without values to put in: `?`, `:name` and `$name` in them are NULL. Returns how many rows
    # changed
    proc execute_text {_lyn_sql {_lyn_name "default"}} {
        set _lyn_cmd [_cmd $_lyn_name]
        _still_in_transaction $_lyn_cmd $_lyn_name
        set _lyn_from [clock microseconds]
        set _lyn_before [$_lyn_cmd total_changes]
        $_lyn_cmd eval [_native $_lyn_cmd $_lyn_sql]
        set _lyn_changes [expr {[$_lyn_cmd total_changes] - $_lyn_before}]
        _log_query $_lyn_sql $_lyn_from $_lyn_changes {} $_lyn_name
        return $_lyn_changes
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

    # The connection of the innermost open `transaction`, or ""
    proc innermost {} { variable open_in; return [lindex $open_in end] }

    proc transaction {body {name "default"} {immediate 1}} {
        variable in_tx
        variable after_commit_cbs
        variable open_in
        set cmd [_cmd $name]
        set around $open_in
        set depth [expr {[dict exists $in_tx $name] ? [dict get $in_tx $name] : 0}]
        if {$depth > 0} {
            set sp "lyn_sp_${depth}"
            # (a savepoint outside a transaction would begin one, and write it)
            _still_in_transaction $cmd $name
            $cmd eval "SAVEPOINT $sp"
            dict set in_tx $name [expr {$depth + 1}]
            lappend open_in $name
            set before [dict get $after_commit_cbs $name]
            set rc [catch {uplevel 1 $body} res opts]
            dict set in_tx $name $depth
            set open_in $around
            if {$rc != 0 && $rc != 2} {
                # (what it asked for with after_commit goes with it)
                dict set after_commit_cbs $name $before
                catch {$cmd eval "ROLLBACK TO SAVEPOINT $sp"}
                catch {$cmd eval "RELEASE SAVEPOINT $sp"}
                return -options $opts $res
            }
            $cmd eval "RELEASE SAVEPOINT $sp"
            if {$rc == 2} { return -options $opts $res }
            return $res
        }
        if {[catch {$cmd eval [expr {$immediate ? "BEGIN IMMEDIATE" : "BEGIN"}]} why opts]} { return -options [_failed $cmd $opts] $why }
        dict set in_tx $name 1
        dict set after_commit_cbs $name [list]
        lappend open_in $name
        set rc [catch {uplevel 1 $body} res opts]
        set open_in $around
        if {$rc != 0 && $rc != 2} {
            catch {$cmd eval "ROLLBACK"}
            dict set in_tx $name 0
            dict set after_commit_cbs $name [list]
            return -options $opts $res
        }
        # (in a file that was replaced or removed meanwhile nobody would see it)
        set moved [_moved $name]
        if {[catch {
            if {$moved} { return -code error -errorcode LYN_DB_UNREADABLE "The database file was replaced or removed during the transaction, so nothing of it was kept" }
            $cmd eval "COMMIT"
        } why commit]} {
            if {!$moved} { set commit [_failed $cmd $commit] }
            # (a foreign key that is checked at the end): nothing of it is written, and nothing stays open
            catch {$cmd eval "ROLLBACK"}
            dict set in_tx $name 0
            dict set after_commit_cbs $name [list]
            return -options $commit $why
        }
        dict set in_tx $name 0
        set cbs [dict get $after_commit_cbs $name]
        dict set after_commit_cbs $name [list]
        foreach cb $cbs {
            # (what was written stays, so whoever started the transaction doesn't get this as its error)
            if {[catch {uplevel #0 $cb} why failed]} { ::lyn::app::_log_error {method CALL path after_commit} $why [dict get $failed -errorinfo] }
        }
        if {$rc == 2} { return -options $opts $res }
        return $res
    }

    # Ends what a request, a job or a task left open: a transaction must not reach the next one. Not those of the connections in
    # `except`. Gives the names of the connections that had one
    proc rollback_open {{except {}}} {
        variable connections; variable in_tx; variable after_commit_cbs
        set ended [list]
        dict for {name cmd} $connections {
            if {$name in $except} { continue }
            if {![catch {$cmd eval ROLLBACK}]} { lappend ended $name }
            dict set in_tx $name 0
            dict set after_commit_cbs $name [list]
        }
        return $ended
    }

    # What is said of a job or a task that left a transaction open
    proc left_open_text {names} {
        return "It left a transaction open in the database '[join $names "' and in '"]', so what it wrote there was undone: end it with COMMIT, or use ::lyn::db::transaction"
    }

    # The connections with an open transaction, also one that was begun with a statement
    proc open_transactions {} {
        variable connections
        set out [list]
        dict for {name cmd} $connections {
            # (a transaction can't begin in another one)
            if {[catch {$cmd eval BEGIN}]} { lappend out $name } else { catch {$cmd eval ROLLBACK} }
        }
        return $out
    }

    proc tables {{name "default"}} {
        if {![is_connected $name] || [_untouched $name]} { return [list] }
        set rows [query {SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite\_%' ESCAPE '\' ORDER BY name ASC} {} $name]
        set out [list]
        foreach r $rows { lappend out [dict get $r name] }
        return $out
    }

    # Whether there is a table of this name. SQLite takes Users for users
    proc has_table {table {name "default"}} { return [expr {[string tolower $table] in [string tolower [tables $name]]}] }

    proc columns {tableName {name "default"}} {
        return [query "PRAGMA table_info([quote_any $tableName])" {} $name]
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
    # `name` is the connection, everywhere here
    proc ensure_table {{name "default"}} {
        ::lyn::db::execute_text {
            CREATE TABLE IF NOT EXISTS _lyn_migrations (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL UNIQUE,
                batch INTEGER NOT NULL,
                applied_at INTEGER NOT NULL
            )
        } $name
    }

    # What a new migration's name begins with: the time (UTC), 2026_12_24_101500. They run in the order of their names, so when
    # the newest of `names` isn't older, the second after it. (An older name, 20261224_101500_..., sorts before these.)
    proc next_stamp {names {now ""}} {
        set newest ""
        foreach name $names {
            if {[regexp {^(\d{4}_\d\d_\d\d_\d{6})_} $name -> stamp] && [string compare $stamp $newest] > 0} { set newest $stamp }
        }
        set stamp [clock format [if {$now eq ""} {clock seconds} else {set now}] -format %Y_%m_%d_%H%M%S -gmt 1]
        if {[string compare $newest $stamp] < 0} { return $stamp }
        return [clock format [expr {[clock scan $newest -format %Y_%m_%d_%H%M%S -gmt 1] + 1}] -format %Y_%m_%d_%H%M%S -gmt 1]
    }

    proc _parse_sql_file {path} {
        set fh [open $path r]; ::lyn::util::text_file $fh
        set raw [string map {\r\n \n} [string trimleft [read $fh] \ufeff]]; close $fh
        set up ""; set down ""; set mode "up"
        foreach line [split $raw "\n"] {
            set t [string tolower [string trim $line]]
            if {[string match "-- down*" $t]} { set mode "down"; continue }
            if {[string match "-- up*" $t]} { set mode "up"; continue }
            if {$mode eq "up"} { append up "$line\n" } else { append down "$line\n" }
        }
        return [list [string trim $up] [string trim $down]]
    }

    # The database's error doesn't say in which file it is
    proc _about {what script} {
        if {[catch {uplevel 1 $script} why opts]} { return -options $opts "$what: $why" }
    }

    # {name status batch appliedAt} of each file. Looking doesn't make the table, nor the database
    proc status {dir {conn "default"}} {
        set applied [dict create]
        if {"_lyn_migrations" in [::lyn::db::tables $conn]} {
            foreach r [::lyn::db::query {SELECT name, batch, applied_at FROM _lyn_migrations ORDER BY id ASC} {} $conn] {
                dict set applied [dict get $r name] $r
            }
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

    proc migrate {dir {conn "default"}} {
        ensure_table $conn
        set maxBatchRow [lindex [::lyn::db::query {SELECT COALESCE(MAX(batch), 0) AS b FROM _lyn_migrations} {} $conn] 0]
        set nextBatch [expr {[dict get $maxBatchRow b] + 1}]
        set ran [list]
        foreach item [status $dir $conn] {
            if {[dict get $item status] ne "pending"} { continue }
            set name [dict get $item name]
            foreach {upSql _} [_parse_sql_file [file join $dir $name]] {}
            set mine 1
            _about "Migration $name failed" {::lyn::db::transaction {
                # Another process may have run it since the list was made
                if {[llength [::lyn::db::query {SELECT 1 AS n FROM _lyn_migrations WHERE name = ?} [list $name] $conn]]} {
                    set mine 0
                } else {
                    if {$upSql ne ""} { ::lyn::db::execute_text $upSql $conn }
                    ::lyn::db::execute {INSERT INTO _lyn_migrations (name, batch, applied_at) VALUES (?, ?, ?)} [list $name $nextBatch [clock seconds]] $conn
                }
            } $conn}
            if {$mine} { lappend ran $name }
        }
        return $ran
    }

    proc rollback {dir {conn "default"}} {
        ensure_table $conn
        set maxBatchRow [lindex [::lyn::db::query {SELECT COALESCE(MAX(batch), 0) AS b FROM _lyn_migrations} {} $conn] 0]
        set batch [dict get $maxBatchRow b]
        if {$batch <= 0} { return [list] }
        set rows [::lyn::db::query {SELECT name FROM _lyn_migrations WHERE batch = ? ORDER BY id DESC} [list $batch] $conn]
        set rolled [list]
        foreach r $rows {
            set name [dict get $r name]
            set path [file join $dir $name]
            set downSql ""
            if {[file isfile $path]} {
                foreach {_ downSql} [_parse_sql_file $path] {}
            }
            set mine 0
            _about "Rolling $name back failed" {::lyn::db::transaction {
                # Another process may have undone it since the list was made
                if {[::lyn::db::execute {DELETE FROM _lyn_migrations WHERE name = ?} [list $name] $conn]} {
                    set mine 1
                    if {$downSql ne ""} { ::lyn::db::execute_text $downSql $conn }
                }
            } $conn}
            if {$mine} { lappend rolled $name }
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
