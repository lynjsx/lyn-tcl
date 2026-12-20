# Breakpoints (docs/hot-reloading.md, "Debug in VS Code"): the source maps of dev pages, `lynt serve --reuse`, and the
# .vscode files that `lynt new` writes.

namespace eval ::lyntest {
    variable debug_page {# @Server
proc secret_rows {} { return "the code of a server function" }

proc Row {n:int onPick} {
    return (<li><button id={"pick" + $n} onClick={() => onPick($n)}>{$n}</button></li>)
}
# @Route("/")
proc Home {} {
    set count [state 0]
    set note [state ""]
    set twice [expr {$count * 2}]

    fn add {} {
        let step = 1;
        if ($count > 5) {
            step = 2;
        } else if ($count > 3) {
            step = 3;
        }
        for (let i = 0; i < step; i++) {
            $count = $count + 1;
        }
    }

    return (
        <main>
            <p id="label">{$count}/{$twice}/{$note}</p>
            <button id="b" onClick={add}>add</button>
            <i id="c" onClick={
                () => {
                    $count = 0;
                    $note = "reset";
                }
            }>reset</i>
            <u id="d" onClick={() => $note = "short"}>x</u>
            <ul>{[1, 2].map(i => <Row key={i} n={i} onPick={v => $note = "picked " + v} />)}</ul>
        </main>
    )
}
}
    # Lines of the statements in handlers and in fn, with the line of fn itself
    variable debug_lines {13 14 15 16 17 18 20 21 31 32 35 36}

    # The source map of a script, and {line in the source, the generated line …} for each mapped line
    proc decode_map {script} {
        if {![regexp {base64,([A-Za-z0-9+/=]+)} $script -> b64]} { error "no source map: $script" }
        set map [::lyn::json::parse_plain [::lyn::crypto::b64_decode $b64]]
        set generated [split $script \n]
        set line 0
        set out [list]
        set k 0
        foreach segments [split [dict get $map mappings] ";"] {
            foreach segment [split $segments ,] {
                set fields [list]
                set value 0; set shift 0
                foreach ch [split $segment ""] {
                    set digit [string first $ch $::lyn::compiler::vlq_chars]
                    set value [expr {$value | (($digit & 31) << $shift)}]
                    incr shift 5
                    if {$digit < 32} {
                        lappend fields [expr {$value & 1 ? -($value >> 1) : $value >> 1}]
                        set value 0; set shift 0
                    }
                }
                incr line [lindex $fields 2]
                lappend out [expr {$line + 1}] [lindex $generated $k]
            }
            incr k
        }
        return [list $map $out]
    }

    proc page_scripts {html} {
        set out [list]
        foreach {_ js} [regexp -all -inline {<script data-lyn-components>\n(.*?)\n</script>} $html] { lappend out $js }
        return $out
    }

    test_case "Source maps: each statement of a handler has a line of its own, which points to the .lynt file" {
        clean_slate
        lassign [make_app [list "ui/home.lynt" $::lyntest::debug_page]] app t dir
        ::lyn::app::hot $app
        set scripts [page_scripts [dict get [::lyn::testing::get $t /] body]]
        # The runtime's part, the two components, and the start of the one that the other shows
        set mapped [list]
        foreach js $scripts { if {[string match "*sourceMappingURL*" $js]} { lappend mapped $js } }
        assert_eq [llength $mapped] 2
        set lines [list]
        foreach js $mapped name {Row Home} {
            assert_contains $js "//# sourceURL=lyn:///home.lynt.$name.js"
            foreach {map pairs} [decode_map $js] {}
            assert_eq [dict exists $map sourcesContent] 0
            assert_eq [llength [dict get $map sources]] 1
            assert_eq [string map {%20 " "} [lindex [dict get $map sources] 0]] "file://[file join $dir ui/home.lynt]"
            foreach {line code} $pairs {
                lappend lines $line
                foreach loading {register( events: texts: blocks: render: __pe.h( "fn:"} { assert_not_contains $code $loading }
                if {$line == 21} { assert_contains $code "__s.count=__s.count + 1;" }
                if {$line == 32} { assert_eq $code "__s.note=\"reset\";" }
            }
            assert_not_contains $js "the code of a server function"
        }
        assert_eq [lsort -integer -unique $lines] [lsort -integer [concat 5 $::lyntest::debug_lines]]
    }

    test_case "Source maps: an address with spaces and other letters can be read back" {
        set js [::lyn::compiler::debug_script "a\u00011\u0002b\u0001\u0002c" "/x y/\u00e9%.lynt" P]
        foreach {map pairs} [decode_map $js] {}
        assert_eq [lindex [dict get $map sources] 0] "file:///x%20y/%C3%A9%25.lynt"
        assert_eq $pairs {1 b}
    }

    test_case "Source maps: the page works the same with them, and pages without hot reloading have none" {
        clean_slate
        set dir [make_project [list "ui/home.lynt" $::lyntest::debug_page]]
        foreach flags {{} --no-hot} {
            with_server $dir { set page [lindex [drive $url {/ {#b #b #b #b #b #c #d #pick2}}] 0] } "" $flags
            assert_eq [dict get $page errors] {}
            set labels [list]
            foreach s [dict get $page seen] { lappend labels [dict get $s label] }
            assert_eq $labels {0/0/ 1/2/ 2/4/ 3/6/ 4/8/ 7/14/ 0/0/reset 0/0/short {0/0/picked 2}} $flags
        }
        set source [dict get $page source]
        assert_eq [llength [page_scripts $source]] 1
        foreach what {sourceMappingURL sourceURL "\u0001" "\u0002" "\u0003" "\u0004"} { assert_not_contains $source $what }
        assert_contains $source "{__s.count=0;__s.note=\"reset\";}"
    }

    # --------------------------------------------------------------------------------------------------------------

    proc _new_app {} {
        set dir [file join [make_temp_dir vscode] app]
        exec [info nameofexecutable] [file join [::lyn::root_dir] bin lynt] new $dir
        return $dir
    }

    # Runs lynt: {exit code, all that it says}
    proc _lynt {args} {
        set rc [catch {exec [info nameofexecutable] [file join [::lyn::root_dir] bin lynt] {*}$args 2>@1} out opts]
        if {!$rc} { return [list 0 $out] }
        return [list [lindex [dict get $opts -errorcode] 2] $out]
    }

    proc _vscode {dir name} {
        set fh [open [file join $dir .vscode $name]]
        set text [read $fh]
        close $fh
        return $text
    }

    # Whether a line of the text matches the task's endsPattern, as VS Code reads it
    proc _task_ready {dir text} {
        return [exec node -e {
            const [tasks, text] = process.argv.slice(1);
            const { endsPattern } = JSON.parse(tasks).tasks[0].problemMatcher.background;
            console.log(text.split('\n').some((l) => new RegExp(endsPattern).test(l)) ? 1 : 0);
        } [_vscode $dir tasks.json] $text]
    }

    test_case "lynt new: the .vscode files name each other, and the guide shows the same ones" {
        set dir [_new_app]
        set launch [dict get [::lyn::json::parse_plain [_vscode $dir launch.json]] configurations]
        set tasks [dict get [::lyn::json::parse_plain [_vscode $dir tasks.json]] tasks]
        assert_eq [llength $launch] 1
        foreach {key want} {name "Lyn: browser only" type chrome url http://127.0.0.1:8080 skipFiles **/_lyn/** preLaunchTask "lynt serve"} {
            set got [dict get [lindex $launch 0] $key]
            assert_eq [expr {$key eq "skipFiles" ? [lindex $got 0] : $got}] $want $key
        }
        assert_eq [dict get [lindex $tasks 0] label] "lynt serve"
        assert_eq [dict get [lindex $tasks 0] command] "lynt serve --reuse"
        assert_eq [dict get [lindex $tasks 0] problemMatcher pattern regexp] {^(__lyn_none__)(\d+)(.*)$}
        assert_contains [_vscode $dir settings.json] {"debug.allowBreakpointsEverywhere": true}
        set fh [open [file join [::lyn::root_dir] docs/hot-reloading.md]]
        fconfigure $fh -encoding utf-8
        set guide [read $fh]
        close $fh
        foreach name {launch.json tasks.json settings.json} { assert_contains $guide "```json\n[_vscode $dir $name]```" $name }
    }

    test_case "lynt new: keeps the .vscode files that are there" {
        set dir [make_temp_dir vscode]
        file mkdir [file join $dir .vscode]
        set fh [open [file join $dir .vscode settings.json] w]
        puts -nonewline $fh {{"mine": 1}}
        close $fh
        _lynt new $dir
        assert_eq [_vscode $dir settings.json] {{"mine": 1}}
        assert_contains [_vscode $dir launch.json] "Lyn: browser only"
    }

    test_case "lynt serve: a taken port, and --reuse for the dev server of the same app" {
        set dir [_new_app]
        set other [_new_app]
        with_server $dir {
            set port [lindex [split $url :] end]
            lassign [_lynt serve $dir --reuse --port=$port] code said
            assert_eq $code 0 $said
            assert_contains $said "Lyn-Tcl already serving"
            assert_eq [_task_ready $dir $said] 1
            foreach {where flag} [list $dir --admin $other --reuse] {
                lassign [_lynt serve $where $flag --port=$port] code said
                assert_eq $code 1 $said
                assert_contains $said "127.0.0.1:$port is in use by another server"
                assert_eq [_task_ready $dir $said] 0
            }
            set head [exec curl -si $url/_lyn/hmr]
            assert_contains $head "X-Lyn-Project: [::lyn::dev::project_id $dir]"
            assert_not_contains $head [file tail [file dirname $dir]] "the header doesn't say the path"
            assert_not_contains [exec curl -si $url/] "X-Lyn-Project"
        } "" {}
        # Without hot reloading it isn't a server to debug in
        with_server $dir {
            assert_eq [lindex [_lynt serve $dir --reuse --port=[lindex [split $url :] end]] 0] 1
        }
    }

    test_case "lynt serve: the address is shown when the port is ours, in words that the task waits for" {
        set dir [_new_app]
        set server [open "|[list [info nameofexecutable] [file join [::lyn::root_dir] bin lynt] serve $dir --reuse --port=0] 2>@1" r]
        gets $server said
        gets $server address
        set rc [catch {
            assert_eq [_task_ready $dir $said] 1 $said
            regexp {http://127\.0\.0\.1:([0-9]+)/} $address -> port
            close [socket 127.0.0.1 $port]
        } err opts]
        exec kill [pid $server]
        catch {close $server}
        return -options $opts $err
    }

    test_case "A server that never answers isn't this app's" {
        set idle [socket -server {apply {{args} {}}} -myaddr 127.0.0.1 0]
        set port [lindex [fconfigure $idle -sockname] 2]
        assert_eq [::lyn::server::port_taken 127.0.0.1 $port] 1
        assert_eq [::lyn::dev::project_at 127.0.0.1 $port 100] ""
        close $idle
        assert_eq [::lyn::server::port_taken 127.0.0.1 $port] 0
        assert_eq [::lyn::dev::project_at 127.0.0.1 $port 100] ""
    }
}
