# lib/lyn/filelock.tcl — Locks between processes. The system gives one back when its process ends, however it ends, and a
# program that the process started doesn't have it too.
#
# Tcl has no command for this, but SQLite, which Lyn needs anyway, locks its files that way: an empty file is a database that
# it can lock. (Tcl's `open` on such a file in the same process would give the lock back: only these commands may open it.)

namespace eval ::lyn::filelock {
    variable seq 0

    # Locks a file, which is made if needed, for this user only. Returns the lock, or "" when another one has it and didn't
    # give it back within some milliseconds. A file that can't be made is an error
    proc take {path {ms 0}} {
        variable seq
        close [open $path {WRONLY CREAT} 0600]
        set lock ::lyn::filelock::_lock_[incr seq]
        sqlite3 $lock [::lyn::db::_native_path $path]
        set until [expr {[clock milliseconds] + $ms}]
        while {[catch {
            # (in memory: no second file beside this one)
            $lock eval {PRAGMA journal_mode=MEMORY}
            $lock eval {BEGIN EXCLUSIVE}
        } why]} {
            set code [$lock errorcode]
            if {$code ni {5 6} || [clock milliseconds] >= $until} {
                $lock close
                if {$code in {5 6}} { return "" }
                error "Can't lock $path: $why"
            }
            after 5
        }
        return $lock
    }

    proc free {lock} { if {$lock ne ""} { catch {$lock close} } }

    # Whether somebody has the lock of a file that is there
    proc is_taken {path} {
        variable seq
        set lock ::lyn::filelock::_lock_[incr seq]
        if {[catch {sqlite3 $lock [::lyn::db::_native_path $path] -create false -readonly true}]} { return 0 }
        set taken [expr {[catch {$lock eval {SELECT COUNT(*) FROM sqlite_master}}] && [$lock errorcode] in {5 6}}]
        $lock close
        return $taken
    }
}
