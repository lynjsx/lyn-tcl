# Runs once at the start, before the first request: the place for models, gates, jobs, channels and middlewares.
namespace eval app {
    proc boot {appId rootDir} {
        # The models that `lynt make:model` writes
        foreach file [lsort [glob -nocomplain -directory [file join $rootDir app models] *.tcl]] {
            uplevel #0 [list source -encoding utf-8 $file]
        }
        ::lyn::auth::configure -sessionUserResolver ::app::current_user -loginRedirect /login
        # Pages with # @Auth("admin"). Nobody is one at first: give an account the role with SQL, in Studio for example
        ::lyn::auth::define_gate admin {apply {{user args} { expr {[dict get $user role] eq "admin"} }}}
    }

    # Who is signed in, read again for each request
    proc current_user {} {
        set id [::lyn::auth::session_id]
        if {$id eq ""} { return "" }
        return [lindex [::lyn::db::query {SELECT id, name, email, role FROM users WHERE id = ?} [list $id]] 0]
    }
}
