# tests/test_places.tcl — An error names the .lynt file and the line of the statement: on the page, in JSON and in the terminal

source [file join $_tests_dir contract.tcl]

namespace eval ::lyntest {
    # Each file has one statement with HERE in it: that one fails. (~ is a backslash: Tcl would join the lines here already)
    variable failing [string map [list " ~\n" " \\\n"] {
        ui/pages/script.lynt {# a comment
proc Script {{a 1}} {
    set n [state 0]
    error "HERE"
    return (<p>{$n}</p>)
}
}
        ui/pages/later.lynt {proc Later {} { return (<After />) }
}
        ui/components/after.lynt {proc Part {} {
    return (
        <b>
            part
        </b>
    )
}

proc After {
    {a 1}
} {
    set n [state 0]
    if {$n > 3} {
        return (
            <p>
                many
            </p>
        )
    }
    set x [expr {
        1 + 2
    }]
    foreach i {1 2} { if {$i == 2} {
        error "HERE"
    } }
    return (<p onClick={() => $n = 1}>{$n}</p>)
}
}
        ui/pages/helped.lynt {proc helper {} {

    error "HERE"
}
proc Helped {} {
    set a 1
    set b 2
    helper
    return (<p>never</p>)
}
}
        ui/pages/block.lynt {proc Block {} {
    set done [::lyn::db::transaction {
        a_tool "the same words, and more than a trace shows of them" 1
        a_tool "the same words, and more than a trace shows of them" ~
            2
        ::lyn::db::transaction {
            a_tool "the same words, and more than a trace shows of them" 3
            a_tool "the same words, and more than a trace shows of them" HERE
            a_tool "the same words, and more than a trace shows of them" 4
        }
    }]
    return (<p>never</p>)
}
}
        ui/pages/below.lynt {proc below {body} { uplevel 1 $body }
proc Below {} {
    below ~
        {
            set a 1
            error "HERE"
        }
    return (<p>never</p>)
}
}
        ui/pages/second.lynt {proc one_by_one {first second} { uplevel 1 $first; uplevel 1 $second }
proc Second {} {
    one_by_one {
        a_tool "the same words, and more than a trace shows of them" 1
    } {
        set a 1
        a_tool "the same words, and more than a trace shows of them" HERE
    }
    return (<p>never</p>)
}
}
        ui/pages/kept.lynt {proc Kept {} {
    set body {error "said by it"}
    set a 1
    uplevel 0 $body   ;# HERE
    error "said by it"
    return (<p>never</p>)
}
}
        ui/pages/continued.lynt {proc Continued {} {
    foreach x {1 2} {
        set list [list ~
            $x]
        set list [list a ~
            [no_such HERE]]
    }
    return (<p>never</p>)
}
}
        ui/pages/lambda.lynt {proc Lambda {} {
    set a 1
    apply {{x} {
        set b $x
        error "HERE"
    }} 1
    return (<p>never</p>)
}
}
        ui/pages/tool.lynt {proc Tool {} {
    set a 1
    a_tool HERE
    return (<p>never</p>)
}
}
        ui/api/drawn.lynt {# @Route("GET", "/api/drawn")
proc api_drawn {} { ::lyn::component::render_component Child }
}
        ui/api/thrown.lynt {
# @Route("GET", "/api/thrown")
proc api_thrown {} {   ;# HERE
    set a 1
    return -code error "no statement of its own"
}
}
        ui/pages/parent.lynt {proc Parent {} {
    set a 1
    return (<div><Child /></div>)
}
}
        ui/components/child.lynt {proc Child {} {
    set words "\u8336 \u8336"
    error "HERE"
    return (<p>never</p>)
}
}
        ui/pages/markup.lynt {proc Markup {} {
    return (
        <p>
            {JSON.parse("HERE")}
        </p>
    )
}
}
        ui/actions/say.lynt {namespace eval shop {
    # @Server
    proc say {} {
        set a 1
        error "HERE"
    }
}
}
        ui/api/say.lynt {# @Route("GET", "/api/say")
proc api_say {} {

    error "HERE"
}
}
        ui/pages/index.lynt {proc Home {} { return (<button onClick={() => shop::say()}>x</button>) }
}
    }]
    # What fails where: the address, and the file that the place is in
    variable fails_at {
        /script pages/script /later components/after /helped pages/helped /block pages/block /below pages/below /second pages/second /kept pages/kept /continued pages/continued
        /lambda pages/lambda /tool pages/tool /api/thrown api/thrown /parent components/child /api/drawn components/child /markup pages/markup /api/say api/say
    }

    # The line with HERE in one of the files
    proc _here {files file} {
        set n 0
        foreach line [split [dict get $files $file] \n] { incr n; if {[string first HERE $line] >= 0} { return $n } }
        error "$file has no such line"
    }

    # Runs a script and gives what the app wrote to its terminal meanwhile
    proc _terminal {script} {
        set ::lyntest::said [list]
        proc ::lyn::app::puts {to text} { lappend ::lyntest::said $text }
        set rc [catch {uplevel 1 $script} res opts]
        rename ::lyn::app::puts ""
        if {$rc} { return -options $opts $res }
        return $::lyntest::said
    }

    test_case "An error names the file and the line of its statement: on the page, in JSON and in the terminal" {
        variable failing; variable fails_at
        clean_slate
        lassign [make_app $failing] app t dir
        ::lyn::db::connect sqlite::memory:
        ::lyn::db::execute {CREATE TABLE teas (name TEXT)}
        proc ::a_tool {args} {
            set a 1


            if {[string first HERE $args] >= 0} { error "a tool of a .tcl file" }
        }
        ::lyn::app::hot $app
        set rc [catch {
            foreach {uri file} $fails_at {
                set path $dir/ui/$file.lynt
                set line [_here $failing ui/$file.lynt]
                set terminal [_terminal {
                    set page [::lyn::app::handle $app [::lyn::http::request_new GET $uri {Host localhost} "" 127.0.0.1]]
                    set json [::lyn::app::handle $app [::lyn::http::request_new GET $uri {Host localhost Accept application/json} "" 127.0.0.1]]
                }]
                assert_eq [list [dict get $page status] [dict get $json status]] {500 500} $uri
                assert_true {[regexp {<pre>(.*)</pre>} [dict get $page body] -> text]} "$uri: [dict get $page body]"
                assert_eq [regexp -all -inline {[^\s/]+\.lynt:[0-9]+} $text] [list [file tail $path]:$line] "$uri, on the page: once"
                assert_contains $text $path:$line
                set json [::lyn::json::parse_plain [dict get $json body]]
                assert_eq [list [dict get $json file] [dict get $json line]] [list $path $line] "$uri, in JSON"
                assert_eq [llength $terminal] 2 $uri
                foreach text $terminal {
                    assert_contains [lindex [split $text \n] 0] "500 GET $uri: " $uri
                    assert_contains [lindex [split $text \n] 0] $path:$line "$uri, in the terminal"
                    assert_eq [regexp -all "\n[string map {. {\.}} $path]:" $text] 0 "$uri: not said again under it"
                    assert_true {[string match "*\n    while executing\n*" $text] || $uri eq "/markup"} "$uri: Tcl's trace is there"
                }
                # On a server the terminal has it, and nobody else
                ::lyn::env::set_var APP_ENV production
                set terminal [_terminal { set page [::lyn::app::handle $app [::lyn::http::request_new GET $uri {Host localhost} "" 127.0.0.1]] }]
                ::lyn::env::set_var APP_ENV ""
                assert_not_contains [dict get $page body] .lynt $uri
                assert_contains [lindex $terminal 0] $path:$line
                assert_eq [llength [split [lindex $terminal 0] \n]] 1 "without the trace, which repeats arguments"
            }
            set call {Host localhost Content-Type application/json X-Lyn-Rpc 1}
            set terminal [_terminal { set res [::lyn::app::handle $app [::lyn::http::request_new POST /_lyn/rpc $call {{"fn":"say","args":[]}} 127.0.0.1]] }]
            set at $dir/ui/actions/say.lynt:[_here $failing ui/actions/say.lynt]
            assert_eq [dict get [::lyn::json::parse_plain [dict get $res body]] error] "HERE ($at)"
            assert_contains [lindex $terminal 0] "500 POST /_lyn/rpc: say: HERE ($at)\n"
        } err opts]
        ::lyn::env::set_var APP_ENV ""
        rename ::a_tool ""
        ::lyn::db::reset
        file delete -force $dir
        if {$rc} { return -options $opts $err }
    }

    test_case "An error in what stands at the top of a file names its place, too" {
        clean_slate
        set dir [make_project {ui/pages/index.lynt "\nvariable fine 1\n\nvariable rates \[no_such \\\n    1\]\nproc Home {} { return (<p>x</p>) }\n"}]
        assert_eq [assert_throws { ::lyn::app::new [dict create project [::lyn::project::new $dir]] } no_such] "$dir/ui/pages/index.lynt:4: invalid command name \"no_such\""
        file delete -force $dir
    }

    test_case "Every line of a component's script stands where it is in the file" {
        clean_slate
        set root [file dirname $::_tests_dir]
        set lines 0
        foreach dir [concat [glob $root/examples/*]] {
            set errors [list]
            foreach {files compiled} [::lyn::project::_compile [::lyn::project::new $dir] errors] {}
            assert_eq $errors {} $dir
            foreach f $compiled {
                set source [split [get_file [dict get $f file]] \n]
                foreach comp [dict get $f components] {
                    set n [expr {[dict get $comp bodyLine] - 1}]
                    foreach line [split [dict get $comp script] \n] {
                        # (what the compiler wrote itself isn't in the file)
                        foreach part [split [string map {" ; " \u0001} $line] \u0001] {
                            set part [string trim $part " \t;\u007d"]
                            if {$part in {"" else return continue} || [regexp {::lyn::compiler::_rt_|\$_lynK} $part]} { continue }
                            assert_true {[string first $part [lindex $source $n]] >= 0} "[dict get $f file]:[expr {$n + 1}]: $part"
                            incr lines
                        }
                        incr n
                    }
                }
            }
        }
        assert_true {$lines > 100} "only $lines"
    }

    test_case "Places in a trace: names that mean several procedures, and what isn't in any file" {
        ::lyn::places::forget
        ::lyn::places::remember ::a::save /a.lynt 3 "\n one 1\n two 2"
        ::lyn::places::remember ::b::save /b.lynt 30 "\n one 1\n two 3"
        ::lyn::places::remember ::a::b::save /c.lynt 300 "\n other"
        set nl "\n    invoked from within\n"
        foreach {trace place} [list \
            "x\n    while executing\n\"two 3\"\n    (procedure \"save\" line 3)" /b.lynt:32 \
            "x\n    while executing\n\"two 2\"\n    (procedure \"save\" line 3)" /a.lynt:5 \
            "x\n    while executing\n\"two 3\"\n    (procedure \"::a::save\" line 3)" "" \
            "x\n    while executing\n\"other\"\n    (procedure \"b::save\" line 2)" /c.lynt:301 \
            "x\n    while executing\n\"one 1\"\n    (procedure \"save\" line 9)" "" \
            "x\n    (procedure \"::b::save\" line 2)" /b.lynt:31 \
            "x\n    while executing\n\"one 1\"\n    (procedure \"saved\" line 2)" "" \
            "x\n    while executing\n\"a\"\n    (lambda term \"{} \{\n never closed" "" \
            "x\n    while executing\n\"in\"\n    (\"uplevel\" body line 2)$nl\"up\"\n    (procedure \"::t\" line 1)$nl\"two 2\"\n    (procedure \"save\" line 3)" /a.lynt:5 \
            "/x.lynt:7: said" /x.lynt:7 "/x.lynt:7:12: said" /x.lynt:7 "/x.ltcl:7: said" /x.ltcl:7 "see /x.lynt" "" "" ""] {
            assert_eq [::lyn::places::of $trace] $place $trace
        }
        assert_eq [::lyn::places::told "said" "/x.lynt:7: said"] "said (/x.lynt:7)"
        assert_eq [::lyn::places::told "/x.lynt:7:12: said" "/x.lynt:7:12: said"] "/x.lynt:7:12: said"
        ::lyn::places::forget
    }
}
