#!/usr/bin/env tclsh
# tests/run_all.tcl — Master Lyn-Tcl Test Runner

set _tests_dir [file dirname [file normalize [info script]]]
source [file join $_tests_dir .. lib lyn lyn.tcl]

# Temporary files of a run go into a folder of its own: other runs at the same time don't see them. It is removed at the end, by
# tidy.sh when the run was stopped before
set _tests_tmp [file join [::lyn::util::temp_dir] "lyn-tcl-tests-[pid]-[clock clicks]"]
file mkdir $_tests_tmp
set ::env(TMPDIR) $_tests_tmp
exec /bin/sh [file join $_tests_dir tidy.sh] [pid] $_tests_tmp </dev/null >/dev/null 2>/dev/null &

namespace eval ::lyntest {
    variable passed 0
    variable failed 0
    variable failures [list]

    proc assert_true {cond {msg "Expected true"}} {
        if {![uplevel 1 [list expr $cond]]} { return -code error $msg }
    }
    proc assert_eq {actual expected {msg ""}} {
        if {$actual ne $expected} {
            set prefix [expr {$msg ne "" ? "${msg}: " : ""}]
            return -code error "${prefix}expected '$expected', got '$actual'"
        }
    }
    proc assert_contains {haystack needle {msg ""}} {
        if {[string first $needle $haystack] < 0} {
            set prefix [expr {$msg ne "" ? "${msg}: " : ""}]
            return -code error "${prefix}expected to contain '$needle' (got: [string range $haystack 0 220])"
        }
    }
    proc assert_not_contains {haystack needle {msg ""}} {
        if {[string first $needle $haystack] >= 0} {
            set prefix [expr {$msg ne "" ? "${msg}: " : ""}]
            return -code error "${prefix}expected NOT to contain '$needle'"
        }
    }
    proc assert_throws {script {match ""}} {
        set rc [catch {uplevel 1 $script} err]
        if {$rc == 0} {
            return -code error "Expected error to be thrown (match='$match'), but succeeded"
        }
        if {$match ne "" && [string first [string tolower $match] [string tolower $err]] < 0} {
            return -code error "Expected error containing '$match', got '$err'"
        }
        return $err
    }

    proc test_case {name body} {
        variable passed
        variable failed
        variable failures
        # With variables of its own: none that an earlier test left is there, or is an array where this one wants a text
        set rc [catch {apply [list {} $body ::lyntest]} err opts]
        if {$rc in {0 2}} {
            incr passed
            puts "  \[PASS\] $name"
        } else {
            incr failed
            lappend failures [list $name $err [dict get $opts -errorinfo]]
            puts "  \[FAIL\] $name -> $err"
        }
    }

    proc make_temp_dir {prefix} {
        set d [file join [::lyn::util::temp_dir] "lyn-tcl-${prefix}-[pid]-[::lyn::crypto::random_hex 6]"]
        file mkdir $d
        return $d
    }

    # A project in a temporary folder: {relative/path content …}. Returns its folder.
    proc make_project {files {config {{"navigation": "spa"}}}} {
        set dir [make_temp_dir project]
        foreach {rel content} [concat [list lyn.json $config] $files] {
            set path [file join $dir $rel]
            file mkdir [file dirname $path]
            set fh [open $path w]
            fconfigure $fh -encoding utf-8
            puts -nonewline $fh $content
            close $fh
        }
        return $dir
    }

    # An app for such a project, and a tester for it
    proc make_app {files {config {{"navigation": "spa"}}}} {
        set dir [make_project $files $config]
        set app [::lyn::app::new [dict create project [::lyn::project::new $dir]]]
        return [list $app [::lyn::testing::tester_new $app] $dir]
    }

    proc _plain_app {} {
        clean_slate
        return [make_app {ui/pages/index.lynt {
proc Home {} {
    return (<p>hello</p>)
}
}}]
    }

    # What reading a file says: "" when it's fine
    proc _reads {source} {
        if {[catch {::lyn::compiler::parse_source $source x.lynt} err opts]} { return $err }
        return ""
    }

    # Clears what a suite before this one registered or signed in
    proc clean_slate {} {
        ::lyn::env::reset
        ::lyn::env::set_var APP_KEY [string repeat k 40]
        ::lyn::session::reset
        ::lyn::auth::reset
        ::lyn::ratelimit::reset
        ::lyn::permissions::reset
        ::lyn::middleware::reset
        ::lyn::component::reset
        ::lyn::rpc::reset
        ::lyn::rpc::configure -debug 0
        ::lyn::admin::reset
    }

    # Starts test/stand-ins.js once and returns {http port smtp port redis port dir folder}
    variable stand_ins ""
    proc stand_ins {} {
        variable stand_ins; variable stand_in_chan
        if {$stand_ins ne ""} { return $stand_ins }
        set dir [make_temp_dir standins]
        exec [::lyn::crypto::_find_openssl] req -x509 -newkey rsa:2048 -nodes -keyout [file join $dir key.pem] \
            -out [file join $dir cert.pem] -days 2 -subj /CN=localhost -addext "subjectAltName=DNS:localhost,IP:127.0.0.1" 2>@1
        set stand_in_chan [open "|[list node [file join [::lyn::root_dir] test stand-ins.js] $dir]" r+]
        gets $stand_in_chan line
        set stand_ins [dict merge [::lyn::json::parse_plain $line] [dict create dir $dir]]
        return $stand_ins
    }
    proc stop_stand_ins {} {
        variable stand_ins; variable stand_in_chan
        if {$stand_ins eq ""} { return }
        catch {close $stand_in_chan}
        file delete -force [dict get $stand_ins dir]
        set stand_ins ""
    }

    # Whether a server answers on this port. On Linux a connection to a free port can get that same port as its own and meet
    # itself: then nobody listens there yet
    proc listening {port} {
        if {[catch {socket 127.0.0.1 $port} chan]} { return 0 }
        set own [lindex [fconfigure $chan -sockname] 2]
        close $chan
        return [expr {$own != $port}]
    }

    # Runs a script while `lynt serve` serves a project in another process; `url` is its address in the script
    proc with_server {dir script {lynt ""} {options --no-hot}} {
        if {$lynt eq ""} { set lynt [file join [::lyn::root_dir] bin lynt] }
        set probe [socket -server {apply {{args} {}}} -myaddr 127.0.0.1 0]
        set port [lindex [fconfigure $probe -sockname] 2]
        close $probe
        set server [open "|[list [info nameofexecutable] $lynt serve $dir --port=$port {*}$options] 2>@1" r]
        set rc [catch {
            for {set i 0} {![listening $port]} {incr i} {
                if {$i > 300} { error "The server doesn't start" }
                after 20
            }
            uplevel 1 [list set url "http://127.0.0.1:$port"]
            uplevel 1 $script
        } err opts]
        exec kill [pid $server]
        catch {close $server}
        return -options $opts $err
    }

    # What a script in test/ prints for a JSON text
    proc node_with {script json} {
        set file [::lyn::util::private_temp_file spec [::lyn::util::utf8 $json]]
        set rc [catch {exec node [file join [::lyn::root_dir] test $script] < $file} out]
        file delete $file
        if {$rc} { error $out }
        return $out
    }

    # Opens pages of a running app in the fake browser and presses things: {uri steps …}. The server's answers are
    # real ones. signIn {name args}: a function to call first. source: the text of a page that is open already.
    # Gives for each page {uri status source seen {{label title html}…} asked errors}.
    proc drive {url pages {headers {}} {signIn {}} {source ""}} {
        set list [list]
        foreach {uri steps} $pages {
            set typed [list]
            foreach s $steps {
                lappend typed [expr {![string match =* $s] && [llength $s] == 2 ? [::lyn::json::jarr [list [::lyn::json::jstr [lindex $s 0]] [::lyn::json::jstr [lindex $s 1]]]] : [::lyn::json::jstr $s]}]
            }
            lappend list [::lyn::json::obj uri [::lyn::json::jstr $uri] steps [::lyn::json::jarr $typed] headers [::lyn::json::from_dict $headers] source [::lyn::json::jstr $source]]
        }
        set root [::lyn::root_dir]
        set spec [::lyn::json::encode [::lyn::json::obj origin [::lyn::json::jstr $url] runtime [::lyn::json::jstr $root/runtime/dist/lyn.js] pages [::lyn::json::jarr $list] \
            signIn [expr {$signIn eq "" ? [::lyn::json::jnull] : [::lyn::json::obj fn [::lyn::json::jstr [lindex $signIn 0]] args [::lyn::json::jarr [lindex $signIn 1]]]}]]]
        return [::lyn::json::parse_plain [node_with drive.js $spec]]
    }

    # The text between tags, without what the browser needs
    proc plain_text {html} {
        foreach re {{(?s)<head>.*?</head>} {(?s)<script.*?</script>} {<!--.*?-->}} { regsub -all $re $html "" html }
        regsub -all {<[^>]*>} $html " " html
        return [string trim [regsub -all {\s+} $html " "]]
    }

    proc shown {source {name P} {props {}}} {
        ::lyn::component::reset
        set compiled [::lyn::compiler::compile_source $source]
        set routes [::lyn::routing::new_table]
        ::lyn::compiler::register_compiled_file $compiled routes
        ::lyn::component::begin_request
        return [::lyn::component::render_component $name $props]
    }

    proc rpc_json {res} { return [::lyn::json::parse_plain [dict get $res body]] }
}

set _suites {
    test_security.tcl
    test_secrets.tcl
    test_compiler_reactivity.tcl
    test_components.tcl
    test_refused_values.tcl
    test_language.tcl
    test_batteries.tcl
    test_bulk_writes.tcl
    test_requests.tcl
    test_places.tcl
    test_guards.tcl
    test_services.tcl
    test_studio.tcl
    test_activity.tcl
    test_connections.tcl
    test_admin.tcl
    test_visitor.tcl
    test_ui.tcl
    test_pages.tcl
    test_project.tcl
    test_first_install.tcl
    test_kit.tcl
    test_library.tcl
    test_studio_graph.tcl
    test_docs.tcl
    test_demos_parity.tcl
    test_demos_access.tcl
}

# Names of suites on the command line run only those
if {[llength $argv] > 0} { set _suites $argv } else {
    # (a file that isn't in the list would never run, and nobody would see it)
    foreach f [lsort [glob -tails -directory $_tests_dir test_*.tcl]] {
        if {$f ni $_suites} { ::lyntest::test_case $f [list error "Not in the list of tests/run_all.tcl"] }
    }
}
foreach s $_suites {
    set sp [file join $_tests_dir $s]
    if {[file isfile $sp]} {
        puts "\n=== Suite: $s ==="
        # (one that can't be read to its end is a failure, and the others still run)
        if {[catch {source $sp} err opts]} { ::lyntest::test_case "$s" [list return -code error -errorinfo [dict get $opts -errorinfo] $err] }
    } else {
        ::lyntest::test_case $s [list error "There is no such suite"]
    }
}

::lyntest::stop_stand_ins
catch {file delete -force $_tests_tmp}

puts "\n========================================"
puts "TOTAL: $::lyntest::passed passed, $::lyntest::failed failed"
puts "========================================"
if {$::lyntest::failed > 0} {
    puts "\nFailure details:"
    foreach f $::lyntest::failures {
        lassign $f nm err info
        puts "--- $nm ---\n$err\n$info\n"
    }
    exit 1
}
exit 0
