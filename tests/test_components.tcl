# What a .lynt file can say: server functions, components in components, a top-level if, namespaces; what `check`
# finds; and the same result from the server and the browser

namespace eval ::lyntest {
    # Text of a component as the server shows it
    proc shown {source {name P} {props {}}} {
        ::lyn::component::reset
        set compiled [::lyn::compiler::compile_source $source]
        set routes [::lyn::routing::new_table]
        ::lyn::compiler::register_compiled_file $compiled routes
        ::lyn::component::begin_request
        return [::lyn::component::render_component $name $props]
    }

    proc check_errors {source} {
        set dir [make_project [list ui/f.lynt $source] {{"sources": {"ui": "A"}, "pages": ""}}]
        set out [list]
        foreach e [::lyn::project::check [::lyn::project::new $dir]] {
            lappend out "[dict get $e line]:[dict get $e column]: [lindex [split [dict get $e message] \n] 0]"
        }
        return $out
    }

    test_case "@Server functions answer with any type; what browser code doesn't call is 404" {
        clean_slate
        lassign [make_app {ui/pages/index.lynt {
namespace eval shop {
    # @Server
    proc add {a:int b:int} { return [expr {$a + $b}] }
    # @Server
    proc words {} { return "one odd number of words \{" }
    # @Server
    proc typed {} { return [::lyn::json::obj list [::lyn::json::jarr [list [::lyn::json::jint 1]]] on [::lyn::json::jbool 1]] }
    # @Server
    proc who {} { return [::lyn::auth::id] }
    # @Server
    proc unused {} { return secret }
    # @Server
    # @Service("billing")
    proc unused_service {} { return secret }
    # @Server
    proc only_tcl {} { return secret }
    proc plain {} { return secret }
    # @Route("GET", "/api/ping")
    proc ping {} { return [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 1]]] }

    proc Home {} {
        set x [state ""]
        set secret [only_tcl]
        return (<button onClick={() => { $x = add(1, 2); $x = words(); $x = typed(); $x = who(); }}>{$x}</button>)
    }
}
}}] app t
        set rpc {{fn list} { return [::lyn::testing::rpc $::lyntest::t $fn $list] }}
        set ::lyntest::t $t
        assert_eq [dict get [apply $rpc add [list [::lyn::json::jint 2] [::lyn::json::jint 3]]] body] {{"ok":true,"result":5}}
        assert_eq [dict get [apply $rpc words {}] body] "\{\"ok\":true,\"result\":\"one odd number of words \{\"\}"
        assert_eq [dict get [apply $rpc typed {}] body] {{"ok":true,"result":{"list":[1],"on":true}}}
        assert_eq [dict get [apply $rpc who {}] status] 200
        foreach fn {unused unused_service only_tcl plain ping Home shop::plain puts nothing} {
            assert_eq [dict get [apply $rpc $fn {}] status] 404 $fn
        }
        assert_eq [dict get [apply $rpc add [list [::lyn::json::jstr x] [::lyn::json::jint 3]]] status] 400
        assert_eq [dict get [::lyn::testing::get $t /api/ping] body] {{"ok":true}}
    }

    test_case "Components in components: props, children, own state, a function as a prop, on the server and in the browser" {
        set dir [make_project {
ui/parts/parts.lynt {
namespace eval shop::parts {
    # @Server
    proc double {n:int} { return [expr {$n * 2}] }

    proc Counter {start:int label {onPick ""}} {
        set c [state $start]
        return (
            <div>
                <b id={"v" + $label}>{$c}</b>
                <button id={"plus" + $label} onClick={() => $c = $c + 1}>+</button>
                <button id={"twice" + $label} onClick={() => { $c = double($c); }}>x2</button>
                <button id={"pick" + $label} onClick={() => onPick?.($c)}>pick</button>
            </div>
        )
    }
    proc Box {title children} {
        set shown [state true]
        return (
            <fieldset><legend id="fold" onClick={() => $shown = !$shown}>{$title}</legend>{$shown ? $children : <i>hidden</i>}</fieldset>
        )
    }
    proc Plain {text} { return (<em>{$text}</em>) }
}
}
ui/pages/index.lynt {
namespace eval shop::pages {
    proc Home {} {
        set n [state 2]
        set twice [expr {$n * 2}]
        return (
            <section id="label">
                <p>n={$n} twice={$twice}</p>
                <Counter start={5} label="A" />
                <Counter start={$n} label="B" onPick={v => $n = v} />
                <Box title="Box"><u>in {$n}</u></Box>
                <ul>{[1, 2].map(i => <li key={i}><Plain text={"row " + i} /></li>)}</ul>
            </section>
        )
    }
}
}
        }]
        with_server $dir {
            set page [lindex [drive $url {/ {#plusA #twiceA #plusB #pickB #fold #fold}}] 0]
        }
        assert_eq [dict get $page errors] {}
        set texts [list]
        foreach s [dict get $page seen] { lappend texts [regsub -all {\s+} [dict get $s label] ""] }
        set first "n=2twice=45+x2pick2+x2pickBoxin2row1row2"
        assert_contains [regsub -all {\s+} [plain_text [dict get $page source]] ""] $first
        assert_eq [lindex $texts 0] $first
        foreach {step want} {1 =46+ 2 =412+ 3 pick3+ 4 n=3twice=612+x2pick3+ 4 in3 5 Boxhiddenrow 6 in3} { assert_contains [lindex $texts $step] $want "step $step" }
        assert_not_contains [lindex $texts 5] in3
    }

    test_case "A top-level if on state: early return, elseif and else, the same in server and browser" {
        set dir [make_project {
ui/pages/index.lynt {
proc Home {{first:int 0}} {
    set n [state $first]
    if {$n == 1} { return (<p id="label">one <button id="next" onClick={() => $n = 2}>next</button></p>) }
    if {$n == 2} {
        set word "two"
        return (<p id="label">{$word} <button id="next" onClick={() => $n = 3}>next</button></p>)
    } elseif {$n > 2} {
        return (<p id="label">many <button id="next" onClick={() => $n = 0}>next</button></p>)
    } else {
        return (<p id="label">none <button id="next" onClick={() => $n = 1}>next</button></p>)
    }
}
}
        }]
        with_server $dir {
            set pages [drive $url {/ {#next #next #next #next} /?first=2 {} /?first=7 {}}]
        }
        foreach page $pages want {{none one two many none} two many} {
            assert_eq [dict get $page errors] {}
            set got [list]
            foreach s [dict get $page seen] { lappend got [lindex [dict get $s label] 0] }
            assert_eq $got $want
            assert_contains [plain_text [dict get $page source]] "[lindex $want 0] next"
        }
    }

    test_case "Parameters: the path counts before the query, and what isn't of the type gives the default, itself of that type" {
        lassign [make_app {
            {ui/pages/item/[id].lynt} "proc Item {id:int {tab one}} { return (<p>{\$id + 1}|{\$tab}</p>) }"
            {ui/pages/unit/[n].lynt} "proc Unit {n:integer} { return (<p>{\$n + 1}</p>) }"
            {ui/pages/rest/[...more].lynt} "proc Rest {more {page:int 1}} { return (<p>{\$more}|{\$page}</p>) }"
            ui/pages/wrap.lynt "proc Wrap {{children x}} { return (<p>{\$children ?? 'nobody'}</p>) }"
            ui/pages/need.lynt "proc Need {page:int who} { return (<p>{typeof \$page}|{\$page}|{\$who}</p>) }"
            ui/pages/list.lynt {
proc Lister {{page:int 1} {open:bool false} {price:float 2.50} {size:number 3} {n:integer 4} {on:boolean yes} {tags:array ""} {code 007} {zip:string 12} {children ""}} {
    set offset [expr {($page - 1) * 20}]
    return (<p>{[$page + 1, $offset, $open ? 'open' : 'shut', $price + 1, $size + 1, $n + 1, $on ? 'on' : 'off', $tags ? $tags.length : 'none', $code + 1, $zip + 1].join('|')}</p>)
}
}
            ui/components/row.lynt {
proc Row {{count:int 2} {price:float 2.50} {off:bool false} {zip:string 12} {any 5} {empty:int ""}} {
    return (<b>{$count + 1}|{$price + 1}|{$off ? 'off' : 'on'}|{$zip + 1}|{$any + 1}|{$empty === '' ? 'nothing' : 'something'}</b>)
}
}
            ui/pages/rows.lynt {
proc Rows {} {
    set open [state false]
    return (<div><Row /><button id="show" onClick={() => $open = true}>show</button><p id="label">{$open ? <Row /> : 'closed'}</p></div>)
}
}
        }] app t dir
        set shown [list apply {{t uri} { set r [::lyn::testing::get $t $uri]; return [expr {[regexp {<p>(.*?)</p>} [dict get $r body] -> text] ? $text : [dict get $r status]}] }} $t]
        foreach {uri want} {
            /item/7 8|one    /item/7?id=50&tab=two 8|two    /item/7?id=x 8|one    /item/x 404    /item/010 404
            /unit/5 6    /unit/x 404    /rest/a/b?more=c a/b|1    /rest/a?page=2 a|2
            /need string||    /need?page=2&who=me number|2|me    /need?page=x string||    /wrap nobody    /wrap?children=y nobody
            /need?page=2&page=3&who=me&who=you number|3|you    /need?page=2&page=x string||    /need?page[]=2 string||
        } { assert_eq [{*}$shown $uri] $want $uri }
        # (in the order of the page's parameters)
        set usual {2 0 shut 3.5 4 5 on none 0071 121}
        assert_eq [split [{*}$shown /list] |] $usual
        assert_eq [split [{*}$shown {/list?page=3&open=On&price=.5&size=1e2&n=0&on=no&tags=["a","b"]&code=1&zip=1&children=x}] |] {4 40 open 1.5 101 1 off 2 11 11}
        foreach {name values} [list page {x 0x10 010 1e3 true NaN "" 1.0 %201 99999999999999999999 1%00} open {maybe 2 "" %00} price {x 0x10 NaN Inf 1e999 ""} size {""} n {x 1.5} on {maybe} tags {a "" 7 {{"a":1}} {["a"}}] {
            foreach v $values { assert_eq [split [{*}$shown "/list?$name=$v"] |] $usual "$name=$v" }
        }
        # The browser draws a component with the same defaults
        with_server $dir { set page [lindex [drive $url {/rows {#show}}] 0] }
        assert_eq [dict get $page errors] {}
        assert_eq [dict get [lindex [dict get $page seen] 1] label] {3|3.5|on|121|6|nothing}
        assert_contains [dict get $page source] <b>3|3.5|on|121|6|nothing</b>
    }

    test_case "A namespace around a file: names are found without it, places in errors stay right" {
        clean_slate
        lassign [make_app {
ui/a.lynt {namespace eval app::a {
    proc helper {} { return a }
    # @Server
    proc from_a {} { return [helper] }
    proc Part {} { return (<b>part</b>) }
}}
ui/pages/index.lynt {namespace eval app::b {
    proc helper {} { return b }
    proc Home {} {
        set x [state [helper]]
        return (<p onClick={() => $x = from_a()}>{$x} <Part /></p>)
    }
}}
        }] app t
        assert_contains [plain_text [dict get [::lyn::testing::get $t /] body]] "b part"
        assert_eq [dict get [rpc_json [::lyn::testing::rpc $t from_a]] result] a
        assert_eq [list [::app::a::helper] [::app::b::helper]] {a b}

        assert_contains [check_errors "namespace eval app::a \{\n\n    proc P \{\} \{\n        return (<p>\{\$nope\}</p>)\n    \}\n\}"] {4:21: }
        assert_contains [check_errors "namespace eval a \{\nproc P \{\} \{ return (<p>1</p>) \}\n\}\nnamespace eval b \{\nproc P \{\} \{ return (<p>2</p>) \}\n\}"] "exists twice"
        assert_contains [check_errors "namespace eval a \{\n# @Server\nproc f \{\} \{\}\n\}\nnamespace eval b \{\nproc f \{\} \{\}\n\}"] "exists twice"
        assert_contains [check_errors "namespace eval a \{\nproc P \{\} \{ return (<p>1</p>) \}"] "1:"
    }

    test_case "check: every mistake is an error at its place" {
        foreach {source place words} {
            "proc P {} {\n return (<p>{\$nope.name}</p>)\n}"                         2:14 nope
            "proc P {} {\n return (<p>{\[no_such 1]}</p>)\n}"                        2: no_such
            "proc P {} {\n return (<p><Missing /></p>)\n}"                           2: Missing
            "proc P {} {\n set x \[nope_cmd 1]\n return (<p>{\$x}</p>)\n}"           2: nope_cmd
            "proc P {} {\n set x \[expr {\$y + 1}]\n return (<p>{\$x}</p>)\n}"       2: y
            "proc P {} {\n set n \[state 0]\n return (<p onClick={() => nofn(\$n)}>{\$n}</p>)\n}" 3: nofn
            "proc s {} { return 1 }\nproc P {} {\n set n \[state 0]\n return (<p onClick={() => s()}>{\$n}</p>)\n}" 4: s
            "proc P {} {\n set n \[state 0]\n set m \[clock format \$n]\n return (<p>{\$m}</p>)\n}" 4: clock
            "proc P {} {\n return (<p>\{\$a</p>)\n}"                                  "" ""
            "proc P {} {\n return (<p>a</b>)\n}"                                     2: b
            "proc C {x} { return (<b>{\$x}</b>) }\nproc P {} {\n return (<p><C y={1} /></p>)\n}" 3: y
            "proc C {x} { return (<b>{\$x}</b>) }\nproc P {} {\n return (<p><C /></p>)\n}" 3: x
            "proc P {} { return (<a href=\"javascript:x()\">a</a>) }"                1: "unsafe URL"
            "# @Middelware(\"x\")\nproc P {} { return (<a>a</a>) }"                  1: Middelware
            "# @Middleware(\"nobody\") @Route(\"/p\")\nproc P {} { return (<a>a</a>) }"             2: nobody
            "set x 1\nproc P {} { return (<a>a</a>) }"                               1: ""
        } {
            set errs [check_errors [subst -nocommands -novariables $source]]
            assert_true {[llength $errs] > 0} "No error for: $source"
            assert_true {[string match "$place*$words*" [lindex $errs 0]]} "$source -> $errs"
        }
        # A Tcl command in markup is a mistake of its own, reported before the unknown names
        set dir [make_project {ui/pages/index.lynt "proc P {} { return (<p>{\$nope.name} {\[no_such 1\]} <Missing /></p>) }"}]
        set rc [catch {exec [info nameofexecutable] [file join [::lyn::root_dir] bin lynt] check $dir 2>@1} out]
        assert_eq $rc 1
        assert_contains $out no_such
    }

    test_case "check: a middleware that the project's Tcl code registers is known" {
        set page "# @Middleware(\"gate\")\nproc P {} { return (<a>a</a>) }"
        foreach {tcl n} {
            "::lyn::middleware::register_named gate ::nothing"                      0
            "foreach g {gate other} { ::lyn::middleware::register_named \$g ::nothing }" 0
            "::lyn::middleware::register_named other ::nothing"                     1
        } {
            set dir [make_project [list ui/pages/index.lynt $page bootstrap.tcl $tcl]]
            assert_eq [llength [::lyn::project::check [::lyn::project::new $dir]]] $n $tcl
        }
    }

    test_case "Rendering errors are errors: the page is 500 and the place is in the log, not swallowed" {
        clean_slate
        lassign [make_app {ui/pages/index.lynt {
proc Boom {} {
    set rows [list a b]
    set x [lindex $rows 0 0 0 oops]
    return (<p>{$x}</p>)
}
}}] app t
        set res [::lyn::testing::get $t /]
        assert_eq [dict get $res status] 500
        assert_not_contains [dict get $res body] "<p>"
    }

    test_case "javascript: addresses from data never reach an href or src" {
        foreach bad [list "javascript:alert(1)" " JaVa\tScript:alert(1)" "\u0001javascript:x" "vbscript:x" "data:text/html,<script>1</script>"] {
            set html [shown {proc P {u} { return (<p><a href={$u}>a</a><iframe src={$u}></iframe><form action={$u}></form></p>) }} P [dict create u $bad]]
            assert_true {![regexp -nocase {script:|data:text} [regsub -all {(?s)<script.*?</script>} $html ""]]} $html
        }
        assert_contains [shown {proc P {u} { return (<a href={$u}>a</a>) }} P {u /a?b=1&c=2}] {href="/a?b=1&amp;c=2"}
        assert_contains [shown {proc P {u} { return (<a href={$u}>a</a>) }} P {u mailto:a@example.com}] {href="mailto:a@example.com"}
    }

    test_case "Only what the markup uses goes to the browser" {
        set html [shown {
proc P {} {
    set user [dict create name Maya password_hash s3cret-hash]
    set name [dict get $user name]
    set n [state 0]
    return (<p onClick={() => $n = $n + 1}>{$name} {$n}</p>)
}
        }]
        assert_contains $html Maya
        assert_not_contains $html s3cret-hash
    }

    # A line of test/expressions.txt is an expression of markup, or after `tcl` a command of Tcl that follows the state
    test_case "Expressions: the browser shows what the server showed, and both what Tcl gives" {
        clean_slate
        set fh [open [file join [::lyn::root_dir] test expressions.txt]]
        fconfigure $fh -encoding utf-8
        set lines [split [string trim [read $fh]] \n]
        close $fh
        set cases [list]
        set tea [::lyn::util::text "\xf0\x9f\x8d\xb5"]
        set named 0
        foreach line $lines {
            set tcl [regexp {^tcl (.*)$} $line -> command]
            set source "proc P {} \{\n set s \[state \"a,b\"\]\n set n \[state 3\]\n set f \[state 2.5\]\n set e \[state \"\"\]\n set l \[state \[jarr \[list \[jint 3\] \[jint 1\] \[jint 2\]\]\]\]\n set o \[state \[obj a \[jint 1\] b \[jstr x\]\]\]\n set m \[state \[obj b \[jint 1\] 10 \[jint 2\] 9 \[jint 3\] 010 \[obj 2 \[jint 4\] 1 \[jint 5\]\]\]\]\n"
            if {$tcl} { append source " set b \[state true\]\n set list {a a,b}\n set shown \[$command\]\n" }
            set start $source
            append source " return (<p>\{[if {$tcl} {format %s {$shown}} else {set line}]\}</p>)\n\}"
            set html [shown $source]
            # true, null and the like show nothing: then their names are compared, or a wrong one would look like a right one
            if {!$tcl && [regexp {^(?:<div[^>]*>)?(?:<!--.*?-->)*<p[^>]*>(?:<!--.*?-->)*</p>} $html]} {
                set line String($line)
                set html [shown "$start return (<p>\{$line\}</p>)\n\}"]
                incr named
            }
            # (how often Tcl itself counts a character beyond \uffff depends on its version: markup counts two, like the browser)
            if {$tcl && ![regexp {^j(?:str|int|double|bool) } $command] && [string first $tea $command] < 0} {
                set real [apply {{command s n f e l o m b list} { eval $command }} $command a,b 3 2.5 "" {3 1 2} {a 1 b x} {b 1 10 2 9 3 010 {2 4 1 5}} 1 {a a,b}]
                # (a whole number has no .0 in the browser)
                if {[string is double -strict $real]} { regsub {\.0$} $real "" real }
                regsub -all {<!--.*?-->} $html "" text
                regexp {<p[^>]*>(.*?)</p>} $text -> text
                assert_eq $text [::lyn::html::escape $real] $line
            }
            set js [dict get [::lyn::component::get P] minifiedJs]
            lappend cases [::lyn::json::obj src [::lyn::json::jstr $line] html [::lyn::json::jstr $html] js [::lyn::json::jstr $js]]
        }
        set root [::lyn::root_dir]
        set spec [::lyn::json::encode [::lyn::json::obj runtime [::lyn::json::jstr $root/runtime/dist/lyn.js] \
            prelude [::lyn::json::jstr [::lyn::browser_runtime::inline_prelude {__pe.h( blocks: __lynT. __pe.c( context:}]] \
            helpers [::lyn::json::jstr [::lyn::compiler::_emit_helpers_prelude {hasAwait 0 usesNav 0 usesCan 0 usesFmt 1 usesFmtMoney 1 usesFmtPhp 1 usesInitials 1 usesUpload 0}]] \
            cases [::lyn::json::jarr $cases]]]
        set res [::lyn::json::parse_plain [node_with compare.js $spec]]
        assert_eq [join [dict get $res different] \n] ""
        assert_eq [dict get $res compared] [llength $lines]
        assert_true {$named > 100} "only $named expressions show nothing"
    }

    test_case "Expressions: what the server can't work out is an error with its place, never silence" {
        clean_slate
        foreach {line message} {
            {$o.zz.y} "x.lynt:7:11: Can't read 'y' of undefined"
            {$o.zz[0]} "x.lynt:7:10: Can't read an element of undefined"
            {$s.name} "x.lynt:7:8: Can't read 'name' of text. A Tcl dict becomes an object with"
            {$o.zz.y()} "Can't call 'y' of undefined"
            {$o.zz()} "'zz' isn't a function: this object has no such key"
            {$o.a()} "This isn't a function"
            {$n()} "This isn't a function"
            {$l.find((x) => x > 9)()} "This isn't a function: it is undefined"
            {[...$n]} "Expected a list but this is int"
            {(() => { const [a] = $n; return a })()} "Expected a list but this is int"
            {(() => { const {a} = null; return a })()} "Can't read 'a' of null"
            {[].reduce((a, b) => a)} "reduce() of an empty list needs a first value"
            {$l.copyWithin(0)} "The server can't work out .copyWithin() of array: use it in a handler"
            {$s.normalize()} "The server can't work out .normalize() of string"
            {$n.toExponential()} "The server can't work out .toExponential() of a number"
            {Math.cbrt(8)} "The server can't work out Math.cbrt(): use it in a handler"
            {$s.replace("a", (x) => x)} "replace() with a function isn't worked out on the server"
            {$n.toLocaleString("en", {style: "percent"})} "toLocaleString() with a style isn't worked out on the server"
            {window.innerWidth} "'window' only exists in the browser: use it in a handler, not in markup"
            {new Date()} "'Date' only exists in the browser: use it in a handler, not in markup"
            {(() => { throw "no " + $n })()} "no 3"
            {(() => { while (true) {} })()} "This markup doesn't come to an end"
            {(() => { const f = (x) => f(x + 1); return f(0) })()} "These functions call each other without end"
            {(() => { try { return 1 } catch (e) { return 2 } })()} "'try' can't be used in markup"
            {(() => { f().x = 1; function f() { return {} } })()} "This can't be assigned to here"
            {delete $o.a} "'delete' can't be used in markup"
            {(function () { return this })()} "The server can't work out 'this'"
            {(function () { return arguments.length })(1)} "'arguments' only exists in the browser"
            {(() => { $n.x.y = 1 })()} "Markup can't change n"
            {(() => { let q = 1; q() })()} "This isn't a function"
            {new Map()} "'Map' only exists in the browser: use it in a handler, not in markup"
            {(async () => await 1)()} "wait for the server"
            {$n instanceof Object} "'Object' only exists in the browser: use it in a handler, not in markup"
        } {
            set ::lyn::ssr::max_steps 3000
            set rc [catch {shown "proc P {} \{\n set s \[state \"a,b\"\]\n set n \[state 3\]\n set l \[state \[jarr \[list \[jint 3\]\]\]\]\n set o \[state \[obj a \[jint 1\]\]\]\n return (\n<p>\{$line\}</p>)\n\}"} err]
            set ::lyn::ssr::max_steps 2000000
            assert_eq $rc 1 $line
            assert_contains [string map {<inline> x.lynt} $err] $message $line
        }
        # The same in a function that the markup calls
        foreach {body message} {
            {return new Map()} "<inline>:2:18: 'new' only works in the browser: use it in a handler, not in markup"
            {$n = 2; return 1} "'$n' can't be changed while the markup is worked out: change it in a handler"
            {return window.innerWidth} "'window' only exists in the browser"
        } { assert_throws {shown "proc P {} { set n \[state 1]\nfn f {} { $body }\nreturn (<p>\u007bf()\u007d</p>) }"} [string map {\$n n} $message] }
    }

    test_case "Development: a changed, new or removed file is taken in, and nothing of it stays" {
        clean_slate
        set dir [make_project {
            ui/pages/index.lynt "proc Home {} { set x \[state 1]; return (<p onClick={() => \$x = old_fn()}>{\$x} old</p>) }"
            ui/fns.lynt "# @Server\nproc old_fn {} { return 1 }"
            ui/pages/gone.lynt "proc Gone {} { return (<p>gone</p>) }"
        }]
        set proj [::lyn::project::new $dir]
        ::lyn::project::refresh proj 1
        set app [::lyn::app::new [dict create project $proj]]
        ::lyn::app::hot $app
        set t [::lyn::testing::tester_new $app]
        assert_contains [dict get [::lyn::testing::get $t /] body] old
        assert_eq [dict get [::lyn::testing::rpc $t old_fn] status] 200
        assert_eq [dict get [::lyn::testing::get $t /gone] status] 200
        foreach {f text} {
            ui/pages/index.lynt "proc Home {} { set x \[state 1]; return (<p onClick={() => \$x = new_fn()}>{\$x} fresh</p>) }"
            ui/fns.lynt "# @Server\nproc new_fn {} { return 1 }"
        } {
            set fh [open $dir/$f w]; puts $fh [subst -nocommands -novariables $text]; close $fh
            file mtime $dir/$f [expr {[clock seconds] + 5}]
        }
        file delete $dir/ui/pages/gone.lynt
        assert_contains [dict get [::lyn::testing::get $t /] body] fresh
        assert_eq [dict get [::lyn::testing::rpc $t old_fn] status] 404
        assert_eq [dict get [::lyn::testing::rpc $t new_fn] status] 200
        assert_eq [dict get [::lyn::testing::get $t /gone] status] 404
    }

    test_case "A lyn.json that isn't JSON is an error" {
        assert_throws {::lyn::project::new [make_project {} "\{\"pages\": "]} lyn.json
    }

    test_case "Emoji and other characters beyond \\uffff leave as they came" {
        foreach hex {f09f9982 41f09f9982c3a9 c3b0c2bb} {
            binary scan [::lyn::util::utf8 [encoding convertfrom utf-8 [binary format H* $hex]]] H* got
            assert_eq $got $hex
        }
        set smile [::lyn::json::parse_plain {"\ud83d\ude42!"}]
        binary scan [::lyn::util::utf8 $smile] H* got
        assert_eq $got f09f998221
        if {[info tclversion] < 9} { return }
        # Tcl 9 has these characters: one from JSON or JavaScript is the same as one from a file. Four letters of Latin-1 are four letters
        assert_eq [string length $smile] 2
        foreach text [list $smile [::lyn::json::codepoint 0x1f642]! [::lyn::js::unescape {\ud83d\ude42!}] [::lyn::js::unescape {\u{1f642}!}]] { assert_eq $text [encoding convertfrom utf-8 "\xf0\x9f\x99\x82!"] }
        binary scan [::lyn::util::utf8 "\u00f0\u009f\u0099\u0082"] H* got
        assert_eq $got c3b0c29fc299c282
    }

    test_case "lynt: what it generates compiles, and the editor server knows the project" {
        set dir [make_temp_dir cli]/app
        set lynt [list [info nameofexecutable] [file join [::lyn::root_dir] bin lynt]]
        exec {*}$lynt new $dir --minimal
        foreach args {{make Panel} {make:crud Note --auth} {make:model Pet -m}} { exec {*}$lynt [lindex $args 0] [lindex $args 1] $dir {*}[lrange $args 2 end] }
        foreach c [::lyn::uikit::list_components] { exec {*}$lynt ui:add [dict get $c name] $dir }
        assert_contains [exec {*}$lynt check $dir] "0 errors"
        exec {*}$lynt migrate $dir
        assert_contains [exec {*}$lynt split:plan $dir] "delete_note, list_notes, save_note"
        assert_true {[catch {exec {*}$lynt ui:add Nope $dir 2>@1} out] && [string match "*no UI Kit component*" $out]}

        set uri "file://$dir/ui/pages/index.lynt"
        set in ""
        foreach {text} [list "proc A {} \{ return (<p>\u00e9 <Panel /></p>) \}" "proc A {} \{\n return (<p>\u00e9 <Nope /></p>) \}"] {
            set body [encoding convertto utf-8 [::lyn::json::encode [::lyn::json::obj method [::lyn::json::jstr textDocument/didOpen] \
                params [::lyn::json::obj textDocument [::lyn::json::obj uri [::lyn::json::jstr $uri] text [::lyn::json::jstr $text]]]]]]
            append in "Content-Length: [string length $body]\r\n\r\n$body"
        }
        set file [::lyn::util::private_temp_file lsp $in]
        set out [exec {*}$lynt lsp < $file]
        file delete $file
        assert_eq [regexp -all {"diagnostics":\[\]} $out] 1
        assert_true {[regexp {"line":1,"character":[0-9]+\}.*Nope} $out]} $out
    }

    test_case "Functions: a word in a text that is also the name of a function stays text" {
        clean_slate
        set dir [make_temp_dir words]
        set src {proc Home {} {
    ::lyn::context::set_val about [jstr "Propose and vote on it"]
    set said [state ""]
    fn vote {choice} { $said = "voted " + choice; }
    return (<p><button id="yes" onClick={() => vote("yes")}>yes</button> <b id="label">{$said}</b></p>)
}}
        file mkdir [file join $dir ui pages]
        set f [open [file join $dir ui pages index.lynt] w]; puts $f $src; close $f
        with_server $dir { set page [lindex [drive $url {/ {#yes}}] 0] }
        assert_eq [dict get $page errors] {}
        assert_eq [dict get [lindex [dict get $page seen] 1] label] "voted yes"
        assert_contains [check_errors [string map [list {set said [state ""]} "set said \[state \"\"\]\n    set vote 3"] $src]] "has the name of a variable"
    }

    test_case "An if that the server decides: each way through it, with markup, values and handlers" {
        lassign [make_app {ui/pages/index.lynt {
proc Home {{who:string guest}} {
    set n [state 1]
    set known [expr {[lsearch {ann bob} $who] >= 0}]
    if {!$known && $who ne "guest"} { return (<p>Nobody is called {$who}</p>) }
    if {[string length $who] > 3} {
        set label "long"
        return (<p>{$label}: {$who} <button id="more" onClick={() => $n = $n + 1}>{$n}</button></p>)
    } elseif {[clock seconds] < 0} {
        return (<p>never</p>)
    } else {
        set label "short"
    }
    if {[string index $who 0] eq "a"} { return (<p id="label">{$label} a {$n}</p>) } else { return (<p>{$label} other {$n}</p>) }
}
} ui/components/shown.lynt {
proc Shown {admin:bool} {
    if {$admin} { return (<b>secret</b>) } else { return (<i>nothing</i>) }
}
} ui/pages/vault.lynt {
proc Vault {who:string} {
    set n [state 1]
    if {[string toupper $who] ne "BOSS" || [clock seconds] < 0} { return (<p>no <button onClick={() => $n = $n + 1}>{$n}</button></p>) }
    set secret "value-[expr {4700 + 11}]"
    return (<p>{$secret} <button onClick={() => $n = $n + 1}>{$n}</button></p>)
}
} ui/pages/plain.lynt {
proc Plain {who:string} {
    if {$who ne "boss"} { return (<p>no</p>) }
    return (<p>text-4711</p>)
}
} ui/pages/props.lynt {
proc Props {} { return (<p><Shown admin={true} /><Shown admin={false} /></p>) }
}}] app t dir
        foreach {uri text} {/?who=carl "Nobody is called carl" / "long: guest 1" /?who=ann "short a 1" /?who=bob "short other 1"} {
            set res [::lyn::testing::get $t $uri]
            assert_eq [dict get $res status] 200 $uri
            assert_eq [plain_text [dict get $res body]] $text $uri
        }
        assert_eq [plain_text [dict get [::lyn::testing::get $t /props] body]] "secret nothing"
        # What only the other side reads stays on the server, also when the component has code for the browser.
        # The code itself is the same for everybody. Without state there is no code, so the text isn't there either.
        foreach {who in} {guest 0 boss 1} {
            set body [dict get [::lyn::testing::get $t /vault?who=$who] body]
            assert_eq [expr {[string first "value-4711" $body] >= 0}] $in "the value, $who"
            assert_contains $body data-lyn-components
            assert_eq [expr {[string first "text-4711" [dict get [::lyn::testing::get $t /plain?who=$who] body]] >= 0}] $in "the text, $who"
        }
        with_server $dir {
            set page [lindex [drive $url {/ {#more #more}}] 0]
            assert_eq [dict get $page errors] ""
            assert_contains [plain_text [dict get [lindex [dict get $page seen] 2] html]] "long: guest 3"
        }
    }
}
