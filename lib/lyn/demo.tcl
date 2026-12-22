# lib/lyn/demo.tcl — Draws a component from a repository together with its demo, for Studio's Online Explorer.
#
# That is somebody else's code, so it never runs in the server, which holds the app's secrets, database and code. It runs in a
# process of its own (lib/lyn/demo_child.tcl) and there in a safe interpreter of Tcl, which has no command to open files or
# connections, to start programs or to read the environment. Around that:
#
#   - a folder of its own, removed afterwards, and only the variables of the environment that are named here;
#   - on macOS the system's sandbox: no network, and nothing to write but that folder;
#   - a limit on its time, its memory and what it gives back; the process is killed when it goes over;
#   - one run at a time for each demo.
#
# The browser gets the page in a frame without access to Studio or the app (the headers below, and the frame's own sandbox).

namespace eval ::lyn::demo {
    variable seconds 10
    variable max_bytes 5000000
    variable memory_kb 1048576
    variable environment {LANG LC_ALL TZ TCLLIBPATH TCL_LIBRARY LD_LIBRARY_PATH DYLD_LIBRARY_PATH}

    # Whatever a demo answers belongs to no site, also when its address is opened on its own
    proc answer {status text} {
        set type [expr {$status == 200 ? "text/html; charset=utf-8" : "text/plain; charset=utf-8"}]
        return [::lyn::http::response $status [list [list Content-Type $type] {Cache-Control no-store} \
            {Content-Security-Policy "sandbox allow-scripts; frame-ancestors 'self'; form-action 'none'; base-uri 'none'"} \
            {Referrer-Policy no-referrer} {X-Content-Type-Options nosniff} {X-Frame-Options SAMEORIGIN}] $text]
    }

    # The page of a demo, or an error whose message is for Studio. `demo` has a component that is called Demo
    proc render {component demo title} {
        variable seconds; variable max_bytes
        set lock [_lock [::lyn::crypto::sha256_hex "$component\x00$demo"]]
        set dir [file join [::lyn::util::temp_dir] lyn-demo-[::lyn::crypto::random_hex 16]]
        set rc [catch {
            file mkdir $dir [file join $dir tmp]
            file attributes $dir -permissions 0700
            foreach {name text} [list component.lynt $component demo.lynt $demo title.txt $title] {
                set fh [open [file join $dir $name] {WRONLY CREAT EXCL} 0600]
                fconfigure $fh -encoding utf-8 -translation lf
                puts -nonewline $fh $text
                close $fh
            }
            _run $dir
        } html opts]
        file delete -force $dir
        file delete $lock
        return -options $opts $html
    }

    # The file that says a demo runs. One that is older than any run may take was left by a server that stopped
    proc _lock {id} {
        variable seconds
        set path [file join [::lyn::util::temp_dir] lyn-demo-$id.lock]
        if {![catch {file mtime $path} at] && [clock seconds] - $at > $seconds + 5} { file delete $path }
        if {[catch {open $path {WRONLY CREAT EXCL} 0600} fh]} { error "This demo is still running. Try again in a moment." }
        close $fh
        return $path
    }

    proc _size {path} { return [expr {[catch {file size $path} n] ? 0 : $n}] }

    proc _run {dir} {
        variable seconds; variable max_bytes; variable memory_kb; variable environment
        set env [list HOME=$dir TMPDIR=[file join $dir tmp] PATH=/usr/bin:/bin:/usr/sbin:/sbin]
        foreach name $environment { if {[info exists ::env($name)]} { lappend env $name=$::env($name) } }
        # The shell sets the limits that this system has, and becomes the process
        set limits "ulimit -c 0 2>/dev/null; ulimit -f 40000 2>/dev/null; ulimit -v $memory_kb 2>/dev/null; exec \"\$@\""
        set out [file join $dir out.html]; set err [file join $dir err.txt]; set done [file join $dir done]
        set pid [lindex [exec /bin/sh -c $limits sh /usr/bin/env -i {*}$env {*}[_sandbox $dir] [info nameofexecutable] [file join [::lyn::root_dir] lib lyn demo_child.tcl] $dir $max_bytes </dev/null >$out 2>$err &] end]
        set until [expr {[clock milliseconds] + $seconds * 1000}]
        set over ""
        while {![file exists $done]} {
            if {[clock milliseconds] >= $until} { set over "took longer than $seconds seconds"; break }
            if {[_size $out] + [_size $err] > $max_bytes} { set over "printed more than $max_bytes bytes"; break }
            if {![_alive $pid]} { break }
            after 10
        }
        if {![file exists $done]} { catch {exec kill -9 $pid 2>@1} }
        if {$over ne ""} { error "The demo was stopped: it $over" }
        if {![file exists $done]} {
            set why [string trim [string range [encoding convertfrom utf-8 [::lyn::outbound::_read $err]] 0 4000]]
            error "The demo doesn't work: [expr {$why ne {} ? [string map [list $dir/ {}] $why] : {its process ended}}]"
        }
        return [encoding convertfrom utf-8 [::lyn::outbound::_read $out]]
    }

    # What starts a command in macOS's own sandbox: no network, and no file outside the folder can be written. The safe interpreter
    # has no command for either: this is for what gets past it. Nothing on other systems
    proc _sandbox {dir} {
        if {![file executable /usr/bin/sandbox-exec]} { return [list] }
        set folder [string map {\\ \\\\ \" \\\"} [::lyn::server::_realpath_dir $dir]]
        return [list /usr/bin/sandbox-exec -p "(version 1)(allow default)(deny network*)(deny file-write*)(allow file-write* (subpath \"$folder\") (literal \"/dev/null\"))"]
    }

    # Whether a process still runs. One that ended counts until Tcl has taken its result: so this looks at its state
    proc _alive {pid} {
        if {[catch {exec ps -o state= -p $pid 2>/dev/null} state]} { return 0 }
        return [expr {![string match Z* [string trim $state]]}]
    }
}
