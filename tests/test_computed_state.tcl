# A [state] variable that the Tcl lines of a component set again is computed (docs/components.md, "State"): it works like
# the same lines with a plain variable. One that a handler changes too is an error.

namespace eval ::lyntest {
    # name, with [state], without, the other lines, what the page shows for n = 0 1 2 3
    variable computed_pairs {
        "if and else" {set x [state low]} {set x low}
            {if {$n > 2} { set x high } else { set x low }} {low low low high}
        "keeps its first value" {set x [state "low"]} {set x "low"}
            {if {$n == 1} { set x one }} {low one low low}
        "over several lines" "set x \[state \\\n        low\]" {set x low}
            {if {$n > 1} { set x high }} {low low high high}
        "from its own value" {set x [state [expr {$n + 1}]]} {set x [expr {$n + 1}]}
            {set x [expr {$x * 2}]} {2 4 6 8}
        "incr and append" {set x [state 1]} {set x 1}
            "incr x \$n\n    append x !" {1! 2! 3! 4!}
        "a chain" "set y \[state 0\]\n    set x \[state 0\]" "set y 0\n    set x 0"
            "set y \[expr {\$n + 1}\]\n    if {\$y > 2} { set x \[expr {\$y * 10}\] }" {0 0 30 40}
    }

    proc _computed_source {declared rest {name P} {first 0}} {
        return "proc $name {{start:int $first}} {\n    set n \[state \$start\]\n    $declared\n    $rest\n    return (<p><b id=\"label\">{\$x}</b> <button id=\"inc\" onClick={() => \$n = \$n + 1}>more</button></p>)\n}"
    }

    proc _computed_js {source} {
        return [dict get [lindex [dict get [::lyn::compiler::compile_source $source] components] 0] minifiedJs]
    }

    test_case "Computed \[state\]: the browser code is that of a plain variable" {
        clean_slate
        foreach {name state plain rest _} $::lyntest::computed_pairs {
            set js [_computed_js [_computed_source $state $rest]]
            assert_eq $js [_computed_js [_computed_source $plain $rest]] $name
            assert_contains $js "__s.n" $name
            assert_not_contains $js "__s.x" $name
        }
    }

    test_case "Computed \[state\]: the server shows it and the browser works it out again, as with a plain variable" {
        clean_slate
        set files [list]
        set visits [list]
        set k 0
        foreach {name state plain rest _} $::lyntest::computed_pairs {
            foreach {kind declared} [list a $state b $plain] {
                lappend files ui/pages/$kind$k.lynt [_computed_source $declared $rest [string toupper $kind]$k]
                lappend visits /$kind$k {#inc #inc #inc}
            }
            lappend visits /a$k?start=3 {}
            incr k
        }
        # The example of the guide, with the id that the test looks for
        set fh [open [file join [::lyn::root_dir] docs/components.md]]
        fconfigure $fh -encoding utf-8
        set guide [read $fh]
        close $fh
        regexp {```tcl\n(# ui/components/meter\.lynt.*?)```} $guide -> example
        lappend files ui/meter.lynt [string map [list "<button onClick" "<button id=\"label\" onClick"] $example] \
            ui/pages/guide.lynt "proc Guide {} {\n    return (<main><Meter /></main>)\n}"
        lappend visits /guide {#label #label #label}

        with_server [make_project $files] { set pages [drive $url $visits] }
        set seen [dict create]
        foreach page $pages {
            assert_eq [dict get $page errors] {} [dict get $page uri]
            set labels [list]
            foreach s [dict get $page seen] { lappend labels [string trim [dict get $s label]] }
            dict set seen [dict get $page uri] $labels
            dict set sources [dict get $page uri] [dict get $page source]
        }
        set k 0
        foreach {name _ _ _ want} $::lyntest::computed_pairs {
            assert_eq [dict get $seen /a$k] $want $name
            assert_eq [dict get $seen /b$k] $want "$name, plain"
            assert_contains [plain_text [dict get $sources /a$k]] "[lindex $want 0] more" $name
            assert_contains [plain_text [dict get $sources /a$k?start=3]] "[lindex $want 3] more" $name
            incr k
        }
        assert_eq [dict get $seen /guide] {{0: low} {1: low} {2: low} {3: high}}
    }

    test_case "Computed \[state\]: without state it is worked out once, on the server" {
        clean_slate
        # A loop only runs on the server: x is kept with its last value
        foreach {declared} {{set x [state a]} {set x a}} {
            set source [_computed_source $declared {foreach i {1 2} { append x $i }}]
            assert_contains [shown $source] {<b id="label">a12</b>}
            lappend codes [_computed_js $source]
        }
        assert_eq [lindex $codes 0] [lindex $codes 1]
        assert_not_contains [lindex $codes 0] "__s.x"
        # With no other state and no handler, the component needs no browser code
        set source "proc P {{admin:int 0}} {\n set x \[state user\]\n if {\$admin} { set x admin }\n return (<p>{\$x}</p>)\n}"
        assert_eq [_computed_js $source] ""
        assert_contains [shown $source P {admin 1}] "<p>admin</p>"
    }

    test_case "Computed \[state\]: what only a branch reads that the server ruled out isn't sent" {
        clean_slate
        foreach declared {{set x [state none]} {set x none}} {
            set source "proc P {{admin:int 0}} {\n set n \[state 0\]\n $declared\n if {\$admin} { set x \[string map {_ -} TOP_SECRET\] }\n"
            append source " return (<p onClick={() => \$n = \$n + 1}>{\$x} {\$n}</p>)\n}"
            assert_not_contains [_computed_js $source] "TOP_SECRET"
            set guest [shown $source P {admin 0}]
            assert_not_contains $guest "TOP-SECRET"
            assert_contains $guest "none"
            assert_contains [shown $source P {admin 1}] "TOP-SECRET"
        }
    }

    test_case "\[state\] that the Tcl lines set and browser code changes is an error at the line that sets it" {
        set both {state variable "x" is computed in the component body and also changed in an event handler}
        foreach set {{set x $n} {set x 5} {if {$n > 1} { set x 5 }} {incr x} {foreach i {1 2} { set x $i }}} {
            foreach rest {
                "return (<p onClick={() => \$x = 1}>{\$x} {\$n}</p>)"
                "return (<p onClick={() => \$x++}>{\$x} {\$n}</p>)"
                "return (<input value={\$x} onInput={e => \$x = e.target.value} />)"
                "return (<ul>{\[1, 2\].map(i => <li key={i} onClick={() => \$x = i}>{\$x}</li>)}</ul>)"
                "fn reset {} { \$x = 0; }\n return (<p onClick={reset}>{\$x} {\$n}</p>)"
                "fn reset {} { \$x.a = 0; }\n return (<p onClick={reset}>{\$x} {\$n}</p>)"
            } {
                set errs [check_errors "proc P {} {\n set n \[state 0\]\n set x \[state 1\]\n $set\n $rest\n}"]
                assert_eq [llength $errs] 1 "$set / $rest"
                assert_contains [lindex $errs 0] "4:" "$set / $rest"
                assert_contains [lindex $errs 0] $both "$set / $rest"
                assert_contains [lindex $errs 0] "Change it in one place: compute it in the body, or let handlers change it and compute a second variable from it."
            }
        }
        # Another variable of the same name is not the computed one
        foreach handler {"x => x = 3" "() => { let x = 1; x = 2; }"} {
            assert_eq [check_errors "proc P {} {\n set n \[state 0\]\n set x \[state 1\]\n set x \$n\n return (<p onClick={$handler}>{\$x}</p>)\n}"] {} $handler
        }
    }

    test_case "\[context\] and \[live\] variables are still not set in the Tcl lines" {
        foreach declared {{[context "k" 0]} {[live ch 0 rows]}} {
            set errs [check_errors "# @Server\nproc rows {} { return 1 }\nproc P {} {\n set x $declared\n set x 1\n return (<p>{\$x}</p>)\n}"]
            assert_contains $errs "5:" $declared
            assert_contains $errs "x is state: give it its first value" $declared
        }
    }
}
