# lib/lyn/demo.tcl — Draws a component from a repository together with its demo, for Studio's Online Explorer.
#
# That is somebody else's code, so it never runs in the server, which holds the app's secrets, database and code. It runs in a
# process of its own (lib/lyn/demo_child.tcl) with two walls around it, each good enough alone:
#
#   - a safe interpreter of Tcl, which has only the commands that a page needs: none to open files or connections, to load
#     libraries, to start programs or to read the environment;
#   - the system's own sandbox: `sandbox-exec` on macOS, bubblewrap (`bwrap`) on Linux. It lets the process read Tcl, Lyn and
#     the demo, and nothing else: no other file, nothing to write, no network, no other program. A system without one of them
#     runs no demos, and Studio says why.
#
# There is a limit on its time, its memory and what it gives back; the process is killed when it goes over. What it gives back
# comes through a pipe.
#
# The browser gets the page in a frame without access to Studio or the app (the headers below, and the frame's own sandbox).

namespace eval ::lyn::demo {
    variable seconds 10
    variable max_bytes 5000000
    variable memory_kb 1048576
    variable environment {LANG LC_ALL TZ TCL_LIBRARY LD_LIBRARY_PATH DYLD_LIBRARY_PATH}
    variable sandbox_exec /usr/bin/sandbox-exec
    variable taskpolicy /usr/sbin/taskpolicy
    variable bwrap {/usr/bin/bwrap /bin/bwrap /usr/local/bin/bwrap}   ;# never one from the folder the server was started in

    # Whatever a demo answers belongs to no site, also when its address is opened on its own
    proc answer {status text} {
        set type [expr {$status == 200 ? "text/html; charset=utf-8" : "text/plain; charset=utf-8"}]
        return [::lyn::http::response $status [list [list Content-Type $type] {Cache-Control no-store} \
            {Content-Security-Policy "sandbox allow-scripts; frame-ancestors 'self'; form-action 'none'; base-uri 'none'"} \
            {Referrer-Policy no-referrer} {X-Content-Type-Options nosniff} {X-Frame-Options SAMEORIGIN}] $text]
    }

    # The page of a demo, or an error whose message is for Studio. `demo` has a component that is called Demo
    proc render {component demo title} {
        # (asked before anything is written)
        set kind [_kind]
        set dir [file join [_realpath [::lyn::util::temp_dir]] lyn-demo-[::lyn::crypto::random_hex 16]]
        set rc [catch {
            file mkdir $dir
            file attributes $dir -permissions 0700
            foreach {name text} [list component.lynt $component demo.lynt $demo title.txt $title] {
                set fh [open [file join $dir $name] {WRONLY CREAT EXCL} 0600]
                fconfigure $fh -translation binary
                puts -nonewline $fh [::lyn::util::utf8 $text]
                close $fh
            }
            _run $kind $dir
        } html opts]
        file delete -force $dir
        return -options $opts $html
    }

    # The sandbox of this system: macos, or bubblewrap's path. Without one a demo doesn't run
    proc _kind {} {
        variable sandbox_exec; variable bwrap
        if {$::tcl_platform(os) eq "Darwin" && [file executable $sandbox_exec]} { return macos }
        if {$::tcl_platform(os) eq "Linux"} {
            foreach path $bwrap { if {[file executable $path]} { return $path } }
            error "Demos don't run here: they are other people's code, and the program that confines them isn't installed. Install bubblewrap (the package `bubblewrap`), and try again."
        }
        error "Demos don't run here: they are other people's code, and Lyn has no way to confine it on $::tcl_platform(os). Read the component's source instead."
    }

    # The folders and files that the process may read: Tcl's own, Lyn's, and the demo's
    proc _readable {dir} {
        set exe [_realpath [info nameofexecutable]]
        set all [list $exe [file join [file dirname [file dirname $exe]] lib] [info library] $dir]
        foreach part {lib runtime resources} { lappend all [file join [::lyn::root_dir] $part] }
        foreach name {LD_LIBRARY_PATH DYLD_LIBRARY_PATH} { if {[info exists ::env($name)]} { lappend all {*}[split $::env($name) :] } }
        set out [list]
        foreach path $all {
            # (Tcl 9 has its library inside of its program: that is no folder for the system)
            if {[file pathtype $path] ne "absolute" || ![file exists $path] || [lindex [file system $path] 0] ne "native"} { continue }
            set path [_realpath $path]
            if {$path ne "/" && $path ni $out} { lappend out $path }
        }
        return $out
    }

    # The words that start a command in the sandbox
    proc _confined {kind dir} {
        variable sandbox_exec
        if {$kind eq "macos"} { return [concat [list $sandbox_exec -p [_profile $dir]] [_memory_limit]] }
        set words [list $kind --unshare-all --die-with-parent --new-session --cap-drop ALL --ro-bind /usr /usr]
        foreach path {/lib /lib64 /bin /etc/ld.so.cache} { lappend words --ro-bind-try $path $path }
        foreach path [_readable $dir] { if {![string match /usr/* $path]} { lappend words --ro-bind $path $path } }
        return [concat $words [list --proc /proc --dev /dev --remount-ro /dev --remount-ro / --chdir $dir]]
    }

    # With these words macOS ends a process that takes too much memory. They come last, as the limit is for one program only.
    # An older macOS doesn't know them: there _run looks at the process, and sees less of it when memory is short
    proc _memory_limit {} {
        variable taskpolicy; variable memory_kb
        set words [list $taskpolicy -m [expr {$memory_kb / 1024}]]
        return [if {![catch {exec {*}$words /usr/bin/true 2>/dev/null}]} {set words}]
    }

    # What macOS allows it: a list, so that whatever isn't on it is refused
    proc _profile {dir} {
        variable taskpolicy
        set read [list {(literal "/")} {(literal "/dev/null")} {(literal "/dev/urandom")}]
        foreach path [concat {/usr/lib /usr/share/zoneinfo /private/var/db/timezone /System/Library} [_readable $dir]] { lappend read "(subpath [_quoted $path])" }
        set exe [list [_quoted $taskpolicy] [_quoted [_realpath [info nameofexecutable]]] [_quoted [info nameofexecutable]]]
        return "(version 1)(deny default)(allow process-exec (literal [join [lsort -unique $exe] ") (literal "]))(allow file-read-metadata)(allow sysctl-read)(allow file-read* [join $read])(allow file-write-data (literal \"/dev/null\"))"
    }
    proc _quoted {path} { return "\"[string map {\\ \\\\ \" \\\"} $path]\"" }
    proc _realpath {path} { return [::lyn::server::_realpath $path] }

    proc _run {kind dir} {
        variable seconds; variable max_bytes; variable memory_kb; variable environment
        set env [list HOME=$dir TMPDIR=$dir PATH=/usr/bin:/bin]
        foreach name $environment { if {[info exists ::env($name)]} { lappend env $name=$::env($name) } }
        # The shell sets the limits, and becomes the process. (On macOS its limit on memory does nothing: see _memory_limit)
        set limits "ulimit -c 0 && ulimit -f 0 && ulimit -t [expr {$seconds + 2}] && [expr {$kind eq "macos" ? "" : "ulimit -v $memory_kb && "}]cd \"\$0\" && exec \"\$@\""
        set command [concat [list /usr/bin/env -i] $env [_confined $kind $dir] \
            [list [_realpath [info nameofexecutable]] [file join [_realpath_dir [::lyn::root_dir]] lib lyn demo_child.tcl] $dir $seconds $max_bytes]]
        set pipe [open |[list /bin/sh -c $limits $dir {*}$command </dev/null 2>@1] r]
        fconfigure $pipe -blocking 0 -translation binary
        set pid [lindex [pid $pipe] 0]
        set until [expr {[clock milliseconds] + $seconds * 1000 + 500}]
        set out ""; set over ""; set looked 0
        while {![eof $pipe] && $over eq ""} {
            append out [read $pipe 65536]
            set now [clock milliseconds]
            if {$now >= $until} { set over "took longer than $seconds seconds"
            } elseif {[string length $out] > $max_bytes + 100} { set over "printed more than $max_bytes bytes"
            } elseif {$kind eq "macos" && $now - $looked >= 50} {
                set looked $now
                if {[_memory_kb $pid] > $memory_kb} { set over [_too_large] }
            }
            if {[fblocked $pipe] && $over eq ""} { after 5 }
        }
        if {$over ne ""} { catch {exec /bin/sh -c {kill -9 "$0"} $pid 2>@1} }
        fconfigure $pipe -blocking 1
        if {[catch {close $pipe} _ ended] && $over eq "" && $kind eq "macos" && [lindex [dict get $ended -errorcode] 2] eq "SIGKILL"} { set over [_too_large] }
        if {$over ne ""} { error "The demo was stopped: it $over" }
        set text [::lyn::util::text $out]
        if {[string match "lyn-demo ok\n*" $text]} { return [string range $text 12 end] }
        regsub {^lyn-demo no\n} $text "" why
        set why [string trim [string range $why 0 4000]]
        if {[regexp {^(?:\S*/)?(?:bwrap|sandbox-exec|taskpolicy): } $why]} {
            error "Demos don't run here: the program that confines them doesn't start ([lindex [split $why \n] 0]). On Linux it needs user namespaces, which some systems allow only to programs with a profile of their own."
        }
        if {[string match "it took longer than *" $why]} { error "The demo was stopped: $why" }
        error "The demo doesn't work: [if {$why ne ""} {set why} else {format %s "its process ended"}]"
    }
    proc _realpath_dir {dir} { return [::lyn::server::_realpath_dir $dir] }

    proc _too_large {} { variable memory_kb; return "used more than [expr {$memory_kb / 1024}] MB of memory" }
    proc _memory_kb {pid} { return [expr {[catch {exec /bin/ps -o rss= -p $pid 2>/dev/null} n] || [scan $n %d n] != 1 ? 0 : $n}] }
}
