# lib/lyn/sqlguard.tcl — Keeps Studio's SQL Runner read-only unless "Allow write queries" is on: one statement that starts as a
# read, no word or function that writes or opens files, and a connection that refuses to write while it runs.
#
# A write hides wherever this file and SQLite disagree about where a comment or a quote ends, so what could be read two ways is
# refused, not guessed.

namespace eval ::lyn::sqlguard {
    variable denied {INSERT UPDATE DELETE MERGE UPSERT CREATE DROP ALTER TRUNCATE RENAME ATTACH DETACH VACUUM REINDEX ANALYZE ANALYSE
        GRANT REVOKE INTO COPY CALL EXEC EXECUTE DO LOCK UNLOCK SET RESET LOAD BEGIN COMMIT ROLLBACK SAVEPOINT RELEASE}
    variable functions {^(?:LOAD_EXTENSION|READFILE|WRITEFILE|EDIT|FTS3_TOKENIZER|SQLAR_.*|FSDIR|LSDIR|ZIPFILE)$}
    variable pragmas {database_list collation_list compile_options function_list module_list pragma_list table_list user_version schema_version
        application_id page_count page_size freelist_count encoding journal_mode foreign_keys data_version auto_vacuum cache_size synchronous
        busy_timeout query_only}
    # These take a table's or an index's name in parentheses; for the others, parentheses set the value
    variable pragmas_of_a_table {table_info table_xinfo index_list index_info index_xinfo foreign_key_list foreign_key_check integrity_check quick_check}

    proc _no {why} { return -code error -errorcode LYN_SQL_GUARD $why }

    # The statement as {kind text from} each: words, quoted names, strings and other marks, without the comments
    proc tokens {sql} {
        if {[string first \x00 $sql] >= 0} { _no "it contains a NUL byte" }
        set out [list]
        set at 0
        set n [string length $sql]
        while {$at < $n} {
            set c [string index $sql $at]
            set two [string range $sql $at [expr {$at + 1}]]
            if {[string first $c " \t\n\r\f"] >= 0} { incr at; continue }
            if {$two eq "--"} {
                set end [string first \n $sql $at]
                if {$end < 0} { set end $n }
                if {[string first \r [string trimright [string range $sql $at [expr {$end - 1}]] \r]] >= 0} { _no "a comment contains a carriage return" }
                set at $end
                continue
            }
            if {$two eq "/*"} {
                set end [string first "*/" $sql [expr {$at + 2}]]
                if {$end < 0 || [string first "/*" [string range $sql [expr {$at + 2}] $end]] >= 0} { _no "a comment is nested or not closed" }
                set at [expr {$end + 2}]
                continue
            }
            if {[set q [string first $c "'\"`\["]] >= 0} {
                set close [string index "'\"`\]" $q]
                set end $at
                while 1 {
                    set end [string first $close $sql [expr {$end + 1}]]
                    if {$end < 0} { _no "a quote is not closed" }
                    if {$close ne "\]" && [string index $sql [expr {$end + 1}]] eq $close} { incr end; continue }
                    break
                }
                lappend out [list [expr {$c eq "'" ? "string" : "name"}] [string range $sql $at $end] $at]
                set at [expr {$end + 1}]
                continue
            }
            if {[regexp -start $at {\A[A-Za-z0-9_\u0080-\uffff][A-Za-z0-9_$\u0080-\uffff]*} $sql word]} {
                if {[regexp {[\u0085\u00a0\u1680\u2000-\u200b\u2028\u2029\u202f\u205f\u3000\ufeff]} $word]} { _no "it has a space outside quotes that is not an ordinary one" }
                lappend out [list word $word $at]
                incr at [string length $word]
                continue
            }
            lappend out [list mark $c $at]
            incr at
        }
        return $out
    }

    # The one statement in a text, without the ; behind it. More than one, none at all or a parameter is an error
    proc single {sql} {
        set tokens [tokens $sql]
        while {[lindex $tokens end 1] eq ";"} {
            set sql [string range $sql 0 [expr {[lindex $tokens end 2] - 1}]]
            set tokens [lrange $tokens 0 end-1]
        }
        if {[llength $tokens] == 0} { _no "there is no statement" }
        foreach t $tokens {
            if {[lindex $t 0] ne "mark"} { continue }
            if {[lindex $t 1] eq ";"} { _no "only one statement at a time" }
            # The database would look for a value of that name
            if {[lindex $t 1] in {? : @ $}} { _no "a parameter ([lindex $t 1]) has no value here" }
        }
        return [list $sql $tokens]
    }

    # Why a statement isn't a plain read, or ""
    proc problem {sql} {
        if {[catch {single $sql} found]} { return $found }
        return [_problem [lindex $found 1]]
    }

    proc _problem {tokens} {
        variable denied; variable functions
        set first [expr {[lindex $tokens 0 0] eq "word" ? [string toupper [lindex $tokens 0 1]] : ""}]
        if {$first eq "PRAGMA"} { return [_pragma [lrange $tokens 1 end]] }
        if {$first ni {SELECT WITH VALUES EXPLAIN}} { return "a read starts with SELECT, WITH, VALUES, EXPLAIN or PRAGMA" }
        set i -1
        foreach t $tokens {
            incr i
            foreach {kind text at} $t {}
            set upper [string toupper [expr {$kind eq "name" ? [string range $text 1 end-1] : $text}]]
            if {$kind eq "word" && $i > 0} {
                # SQLite reads 1INTO as 1 INTO
                regsub {^[0-9]+} $upper "" bare
                foreach w [list $upper $bare] { if {$w in $denied} { return "$w is not for reading" } }
            }
            if {$kind in {word name} && [lindex $tokens [expr {$i + 1}] 1] eq "(" && [regexp $functions $upper]} {
                return "${upper}() does more than read the database"
            }
        }
        return ""
    }

    proc _pragma {tokens} {
        variable pragmas; variable pragmas_of_a_table
        # main.
        if {[lindex $tokens 1 1] eq "."} { set tokens [lrange $tokens 2 end] }
        set name [string tolower [lindex $tokens 0 1]]
        if {[lindex $tokens 0 0] ne "word" || $name ni [concat $pragmas $pragmas_of_a_table]} { return "PRAGMA $name is not one of those that only read" }
        set rest [lrange $tokens 1 end]
        if {[llength $rest] == 0} { return "" }
        if {[llength $rest] == 3 && [lindex $rest 0 1] eq "(" && [lindex $rest 1 0] ne "mark" && [lindex $rest 2 1] eq ")" && $name in $pragmas_of_a_table} { return "" }
        return "PRAGMA $name would set a value"
    }

    # How long a statement in Studio may take. One that never ends would hold up the server, and the file for every program
    variable limit_ms 30000

    # Runs `body` where it is called. A statement of connection `conn` that is still running after limit_ms is stopped, and
    # SQLite takes back what it had written
    proc limited {conn body} {
        variable limit_ms
        set cmd [::lyn::db::_cmd $conn]
        set until [expr {[clock milliseconds] + $limit_ms}]
        $cmd progress 10000 [list ::lyn::sqlguard::_late $until]
        set rc [catch {uplevel 1 $body} res opts]
        $cmd progress 0 {}
        if {$rc == 1 && [clock milliseconds] >= $until && [string match -nocase *interrupt* $res]} {
            ::lyn::throw_http 422 "The statement was stopped: it took longer than [expr {$limit_ms / 1000.0}] seconds. Nothing of it was kept"
        }
        return -options $opts $res
    }
    proc _late {until} { return [expr {[clock milliseconds] >= $until}] }

    # Runs a statement that `problem` found nothing in: {rows count}, with the first `keep` rows as typed objects. The
    # connection writes nothing meanwhile, and is as it was afterwards, also when the statement fails
    proc read {sql keep {conn default}} {
        foreach {sql tokens} [single $sql] {}
        set first [string toupper [lindex $tokens 0 1]]
        set cmd [::lyn::db::_cmd $conn]
        set before [$cmd onecolumn {PRAGMA query_only}]
        $cmd eval {PRAGMA query_only = ON}
        set rc [catch {::lyn::db::typed_rows $sql $keep $conn [expr {$first in {SELECT WITH VALUES}}]} res opts]
        $cmd eval "PRAGMA query_only = [expr {$before ? 1 : 0}]"
        return -options $opts $res
    }
}
