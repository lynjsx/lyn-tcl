# Runs once at the start, before the first request: the place for models, gates, jobs, channels and middlewares.
namespace eval app {
    proc boot {appId rootDir} {
        # The models that `lynt make:model` writes
        foreach file [lsort [glob -nocomplain -directory [file join $rootDir app models] *.tcl]] {
            uplevel #0 [list source -encoding utf-8 $file]
        }
    }
}
