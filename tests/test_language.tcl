# tests/test_language.tcl — the language of .lynt files, from its errors to what a page does in the browser: what the parser
# and the compiler refuse and where, and handlers, texts and branches that the browser follows

source [file join [file dirname [file normalize [info script]]] contract.tcl]

namespace eval ::lyntest {
    # What compiling says about a source: "" when it's fine
    proc _refuses {source} {
        if {![catch {::lyn::compiler::compile_source $source x.lynt} err opts]} { return "" }
        if {[lindex [dict get $opts -errorcode] 0] ne "LYN_COMPILE_ERROR"} { error $err }
        return [string map [list "x.lynt:" ""] [lindex [split $err \n] 0]]
    }

    test_case "Markup that can't be read is an error at its place" {
        clean_slate
        set L "\u007b"; set R "\u007d"
        foreach {markup said} [list \
            "<p>${L}1 2${R}</p>" "3:15: Expected '\u007d' but found '2'"                "<p>${L}#${R}</p>" "3:13: Expected a value but found '#'" \
            "<p>${L}\[1 2\]${R}</p>" "3:16: Expected ',' or ']' but found '2'"     "<p>${L}(1${R}</p>" "3:15: Expected ')' but found '\u007d'" \
            "<p>${L})${R}</p>" "3:13: Expected a value but found ')'"              "<p>${L}1 +${R}</p>" "3:16: Expected a value but found '\u007d'" \
            "<p>${L}${L}5: 1, +: 2${R}${R}</p>" "3:20: Expected a key but found '+'"   "<p>${L}${L}5${R}${R}</p>" "3:15: Expected ':' but found '\u007d'" \
            "<p>${L}${L}a b${R}${R}</p>" "3:16: Expected ',' but found 'b'"        "<p>${L}\"abc${R}</p>" "3:13: Unterminated string" \
            "<p>${L}`abc${R}</p>" "3:13: Unterminated template text"               "<p>${L}`a\$${L}1 2${R}`${R}</p>" "3:19: Expected '\u007d' but found '2'" \
            "<p>${L}class${R}</p>" "3:13: 'class' can't be used here"              "<p>${L}\$n" "3:15: Expected '\u007d' but found ')'" \
            "<p>a" "3:9: Unclosed JSX tag <p>"                                     "<p>a</b>" "3:15: Mismatched closing tag </b>, expected </p>" \
            "<5>" "3:10: Expected JSX tag name"                                    "<p !>a</p>" "3:12: Unexpected character '!' in <p> attributes" \
            "<p a=5>a</p>" "3:12: Expected quoted string or '{...}' for attribute 'a'" \
            "<p a=\"x>a</p>" "3:14: Unterminated value of 'a'"                     "<p a=\"1\" a=\"2\">a</p>" "3:18: <p> has the attribute 'a' twice" \
            "<p ${L}...\$n${R}>a</p>" "3:12: Spreading attributes isn't supported: write each attribute of <p>" \
            "<p bind:value=${L}\$n${R}>a</p>" "3:12: There is no bind:value: write value={\$x} and onInput={e => \$x = e.target.value}" \
            "<script>x</script>" "3:10: Security error (H-25): <script> tags are forbidden in JSX" \
            "<base href=\"/\" />" "3:10: Security error (H-25): <base> tags are forbidden in JSX" \
            "<p srcdoc=\"x\">a</p>" "3:12: Security error (H-25): srcdoc attribute is forbidden" \
            "<p dangerouslySetInnerHTML=${L}1${R}>a</p>" "3:12: Security error (H-25): dangerouslySetInnerHTML is forbidden" \
            "<p onclick=\"x()\">a</p>" "3:12: Security error (H-25): raw string event handler 'onclick=\"...\"' is forbidden; use a braced handler like onClick={...}" \
            "<a href=\"java\tscript:x\">a</a>" "3:12: Security error (H-25): unsafe URL scheme in 'href' attribute" \
            "<a href=\"data:text/html,x\">a</a>" "3:12: Security error (H-25): unsafe URL scheme in 'href' attribute" \
            "<p>${L}eval(\"1\")${R}</p>" "3:12: Security error (H-25): eval() is forbidden in JSX expressions" \
            "<p>${L}window.x${R}</p>" "3:13: 'window' only exists in the browser: use it in a handler, not in markup" \
            "<p>${L}\$n = 2${R}</p>" "3:13: Markup can't change n: change it in a handler"] {
            assert_eq [_refuses "proc P {} ${L}\n    set n \[state 1\]\nreturn ($markup)\n${R}"] $said $markup
        }
    }

    test_case "A handler that can't be read, or that would run text as code, is an error at its place" {
        clean_slate
        set L "\u007b"; set R "\u007d"
        foreach {code said} [list \
            "1 = 2" "3:31: Can't assign to this"                       "n() = 2" "3:33: Can't assign to this" \
            "class A ${L}${R}" "3:29: 'class' can't be used here"      "import x" "3:29: 'import' can't be used here" \
            "let 5 = 1" "3:33: Expected a name but found '5'"          "let \[a, 5\] = \[1\]" "3:37: Expected a name but found '5'" \
            "\$n = 1 \$n = 2" "3:36: Expected ';' but found '\$n'"     "switch (\$n) ${L} what: 1 ${R}" "3:43: Expected 'case' but found 'what'" \
            "\$gone = 1" "3:29: Unknown variable 'gone'"               "\$N = 1" "3:29: Unknown variable 'N' (did you mean n?)" \
            "\$size = 1" "3:29: size can't be changed: it comes from outside. Keep what changes in \[state ...\]." \
            "\$twice = 1" "3:29: twice can't be changed: it is worked out from other values. Keep what changes in \[state ...\]." \
            "\$at = 1" "3:29: at can't be changed: it has its value from the server. Keep what changes in \[state ...\]." \
            "add" "3:29: add is a server function: call it, add(...)"  "shop::add(1)" "3:29: Unknown function 'shop::add'" \
            "Function(\"x\")" "3:29: Unknown function 'Function'"      "x.constructor" "3:31: Security error (H-25): 'constructor' is forbidden in browser code" \
            "\$n.constructor" "3:32: Security error (H-25): 'constructor' is forbidden in browser code" \
            "new Function(\"x\")" "3:12: Security error (H-25): new Function is forbidden in JSX expressions" \
            "document.write(1)" "3:12: Security error (H-25): document.write() is forbidden in JSX" \
            "\$n.innerHTML = 1" "3:12: Security error (H-25): direct HTML injection (() => { \$n.innerHTML = 1 }) is forbidden in JSX"] {
            set source "proc P {{size:int 1}} ${L} set n \[state 1\]; set at \[clock seconds\]; set twice \[derived ${L}\$n * 2${R}\]\n\nreturn (<p onClick=${L}() => ${L} $code ${R}${R}>a</p>)\n${R}\n# @Server\nproc add {} { return 1 }"
            assert_eq [_refuses $source] $said $code
        }
        assert_contains [_refuses "proc P {} ${L} set n \[state 1\]\n return (<p onClick=${L}async () => ${L} \$n = 2 ${R}${R}>a</p>)\n${R}"] "explicit 'async' is not needed"
    }

    test_case "Lines before the markup: what the browser can't follow is an error that says what to do" {
        clean_slate
        foreach {lines said} {
            {incr n}                                         "3:1: n is state: give it its first value in [state ...], and change it in a handler"
            {set n 5}                                        "3:1: n is state"
            {if {$n > 0} { puts x; set n 5 }}                "3:1: n is state"
            {set m [list]; lappend m $n}                     "5:13: The server works out m once, from the state it starts with, because of [lappend ...]: the browser can't follow it. Write it as set m [derived {...}] or work it out in a handler."
            {if {$n > 1} { puts x; return (<b />) }}         "3:15: puts can't run here: the browser switches to this branch by itself, so it can only hold set, if and return. Move this line above the if."
            {if {[file exists "x$n"]} { return (<b />) }}    "3:1: The browser has to follow this if, because it reads state and chooses the markup, but it can't work out [file ...]. Work that out above the if, in a variable."
            {if {$n > 5} { return (<b />) } elseif {$n > 0} { set m 1 }}                 "5:13: m only has a value in some branches of an if with markup. Set it before that if."
            {if {$n > 5} { return (<b />) } elseif {$n > 0} { set m 1 } else { set m 2 }} "5:13: m gets different values in the branches of an if with markup. Set it before that if."
            {if {$n > 5} { return [clock seconds] }}         "3:15: A component returns markup. Put this in a variable and show it: return (<>{$text}</>)"
            {if {$n > 5} { if {[pid] > 1} { set m 1 }; return (<b />) }} "3:15: This if can't stand in a branch that the browser switches to by itself ([pid ...]). Move it above the if."
            {set m [Page::path]; return (<P2 />)}            "3:29: Unknown component <P2 />"
            {return (<p />)}                                 "|"
        } {
            assert_contains "[_refuses "proc P {} \u007b\n set n \[state 1\]\n$lines\n\nreturn (<p>\u007b\$m\u007d</p>)\n\u007d"]|" $said $lines
        }
        assert_eq [_refuses "proc p {} { return (<p>a</p>) }"] "1:1: p returns markup, so it is a component: its name starts with a capital letter, P"
        foreach {tag said} {
            {<Card />}                    "<Card /> needs the prop 'title'"
            {<card title="a" />}          "|"
            {<Card title="a" colour="b" />} "<Card /> has no prop 'colour' (it has title, size)"
            {<Card title="a">text</Card>} "<Card> shows no children: give it a parameter named children"
            {<CARD title="a" />}          "Unknown component <CARD /> (did you mean <Card />?)"
        } {
            assert_contains "[_refuses "proc P {} { return (<div>$tag</div>) }\nproc Card {title:string {size:int 1}} { return (<p>\u007b\$title\u007d \u007b\$size\u007d</p>) }"]|" $said $tag
        }
    }

    test_case "Handlers in the browser: every kind of text, object, function and wait, as JavaScript does it" {
        lassign [make_app {ui/pages/index.lynt {
# @Server
proc double {n:int} { return [jint [expr {$n * 2}]] }

proc Home {} {
    set said [state ""]
    set n [state 3]
    fn shout {word} { $said = word.toUpperCase() + $n }
    fn remote {} { $n = double($n); $said = "now " + $n }
    fn waits {} {
        const one = async x => { await null; return x + 1 }
        async function two(x) { return await one(x) + 1 }
        const three = async function (x) { return x + 3 }
        const four = async (x) => x + 4
        $said = [await two(1), await three(1), await four(1)].join()
    }
    return (
        <main>
            <p id="label">{$said}</p>
            <button id="escapes" onClick={() => { $said = "\r\b\f\v\0\u{1F375}\x41\u0042\q\t".split("").length + " " + "\u{1F375}".codePointAt(0) + "\x41\u0042\q" }}>1</button>
            <button id="template" onClick={() => { $said = `cost: $5 \`x\` \${n} ${$n}$` }}>2</button>
            <button id="object" onClick={() => {
                const k = "key", n = 1
                const o = { n, "b c": 2, 5: 3, [k + 1]: 4, twice(x) { return x * 2 }, ...{ z: 5 } }
                $said = JSON.stringify(o) + o.twice(4)
            }}>3</button>
            <button id="wait" onClick={waits}>4</button>
            <button id="made" onClick={() => {
                const m = new Map([["a", 1]])
                const c = { v: 2, get: function () { return this.v }, more(x) { return this.v + x + arguments.length } }
                const sum = function up(k) { return k ? k + up(k - 1) : 0 }
                $said = new Intl.NumberFormat("en-US").format(1234.5) + " " + m.get("a") + " " + c.get() + c.more(5, 6) + " " + sum(4) + " " + (void 0 === undefined) + " " + typeof m
            }}>5</button>
            <button id="flow" onClick={() => {
                let out = ""
                for (const [i, x] of ["a", "b", "c"].entries()) { if (i == 1) continue; out += x + i }
                switch ($n) { case 1: out += "one"; break; case 3: out += "three"; default: out += "!" }
                try { throw new Error("oops") } catch (e) { out += e.message } finally { out += "." }
                let k = 0
                do { k++ } while (k < 5)
                while (true) { if (k-- < 3) break }
                $said = out + k
            }}>6</button>
            <button id="sentence" onClick={$said = "statement"}>7</button>
            <button id="chosen" onClick={$n > 100 ? null : () => { $said = "chosen" }}>8</button>
            <button id="named" onClick={shout("hey")}>9</button>
            <button id="server" onClick={remote}>10</button>
            <button id="nothing" onClick={null}>11</button>
        </main>
    )
}
}}] app t dir
        assert_eq [::lyn::project::check [::lyn::project::new $dir]] ""
        set steps {escapes template object wait made flow sentence chosen named server nothing}
        with_server $dir {
            set page [lindex [drive $url [list / [regsub -all {\m\w+} $steps {#&}]]] 0]
        }
        assert_eq [dict get $page errors] ""
        foreach step $steps shows [lrange [dict get $page seen] 1 end] want {
            "11 127861ABq" "cost: $5 `x` ${n} 3$" {{"5":3,"n":1,"b c":2,"key1":4,"z":5}8} 3,4,5 "1,234.5 1 29 10 true object" a0c2three!oops.1 statement chosen HEY3 "now 6" "now 6"
        } { assert_eq [dict get $shows label] $want $step }
    }

    test_case "Branches that the browser follows: texts, values, nothing at all, and what each way worked out" {
        lassign [make_app {ui/step.lynt {
proc Step {n:int} {
    if {$n == 0} { return "" }
    if {$n > 3} { return "many: $n" }
    return (<b>{$n}</b>)
}
} ui/pages/index.lynt {
proc Home {} {
    set n [state 0]
    set at "x[expr {40 + 2}]"
    set size $n
    incr size
    append size "/" $at
    if {$n > 1} {
        if {$n > 2} { set word "large" } else { set word "middle" }
        set note "$word $at"
    } else {
        set word "small"
        set note ""
    }
    if {$n == 5} { return (<p id="label">five <button id="more" onClick={() => $n = 0}>again</button></p>) }
    return (<p id="label">{$size} {$word} {$note} <Step n={$n} /> <button id="more" onClick={() => $n++}>+</button></p>)
}
}}] app t dir
        assert_eq [plain_text [dict get [::lyn::testing::get $t /] body]] "1/x42 small +"
        with_server $dir {
            set page [lindex [drive $url {/ {#more #more #more #more #more #more}}] 0]
        }
        assert_eq [dict get $page errors] ""
        set seen [list]
        foreach s [dict get $page seen] { lappend seen [regsub -all {\s+} [string trim [dict get $s label]] " "] }
        assert_eq $seen {{1/x42 small +} {2/x42 small 1 +} {3/x42 middle middle x42 2 +} {4/x42 large large x42 3 +} {5/x42 large large x42 many: 4 +} {five again} {1/x42 small +}}
    }
}
