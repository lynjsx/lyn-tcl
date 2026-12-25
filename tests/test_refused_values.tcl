# tests/test_refused_values.tcl — What stands behind a condition: a value that the server's part of the condition refuses isn't
# in the page, in no form, and after the state changed the browser shows what the server would show.

namespace eval ::lyntest {
    # name {Tcl lines} {markup} {what may be in the page when $may is refused}. $n is state (0, and 9 after a press), $kind is
    # "two", $a $b $c are values of the server, $may whether it allows them
    variable refused_forms {
        a {} {{$may && $n < 5 ? $a : ""}} {}
        b {} {{$n < 5 && $may ? $a : ""}} {}
        c {} {{!$may || $n > 5 ? "" : $a}} {}
        d {} {{$may ? ($n < 5 ? $a : "later") : "no"}} {}
        e {} {{$n < 5 ? ($may ? $a : "no") : "later"}} {}
        f {} {<b title={$may && $n < 5 ? $a : "no"}>{$n}</b>} {}
        g {} {{$may && <u onClick={() => $m = $a}>{$n}</u>}} {}
        g2 {} {<u onClick={() => { if ($may) { $m = $a } }}>{$n}</u>} {}
        g3 {fn keep {} { if (!$may) { return } $m = $a }} {<u onClick={() => keep()}>{$n}</u>} {}
        g4 {} {<u onClick={() => { if (!$may) { throw new Error("no") } $m = $a }}>{$n}</u>} {}
        h {if {!$may} { return (<main id="m"><b>no</b></main>) }} {{$n < 5 ? $a : ""}} {}
        h2 {if {$n > 5 || !$may} { return (<main id="m"><b>no</b><button id="go" onClick={() => $n = $n < 5 ? 9 : 0}>{$n}</button></main>) }} {{$a}} {}
        h3 {if {!$may} { return "" }} {{$n < 5 ? $a : ""}} {}
        i {set show [expr {$may && $n < 5}]} {{$show ? $a : ""}} {}
        i2 {set show [expr {$n < 5 && $may}]} {{$show && <b title={$a}>{$a}</b>}} {}
        i3 {set show [expr {$n < 5 && $may}]} {{$show === true ? $a : $show == 1 ? "one" : "no"}} {}
        i4 {set show [expr {!($n > 5 || !$may)}]} {{$show ? $a : ""}} {}
        i5 {set show [expr {$n < 5 ? $may : 0}]} {{$show ? $a : ""}} {}
        i6 {} {{($n < 5 ? $may : false) ? $a : ""}{(($n < 5 && $may) ?? false) ? $a : ""}} {}
        j {} {{$n < 5 ? ($kind == "one" ? $a : $kind == "two" ? $b : $c) : ""}} {B}
        j2 {if {$n < 5} { if {$kind eq "one"} { set x $a } elseif {$kind eq "two"} { set x $b } else { set x $c } } else { set x "" }} {{$x}} {B}
        j3 {switch $kind { one { set x $a } two { set x $b } default { set x $c } }} {{$n < 5 ? $x : ""}} {B}
        k {} {{$rows.map(r => $may && $n < 5 ? <b key={r.id}>{$a}</b> : "")}} {}
        k2 {} {{$rows.map(r => r.open && $may && $n < 5 ? <b key={r.id}>{$a}</b> : <i key={r.id}>{r.id}</i>)}} {}
        k3 {} {{$rows.map(r => r.sees && $n < 5 ? <b key={r.id}>{$a}</b> : <i key={r.id}>{r.id}</i>)}} {}
        k4 {} {{$rows.filter(r => r.id > $n - 5 && r.sees).map(r => <b key={r.id}>{$a}</b>)}} {A}
        k5 {} {{$rows.filter(r => r.id > $n - 5).map(r => r.sees ? <b key={r.id}>{$a}</b> : <i key={r.id}>{r.id}</i>)}} {}
        k6 {} {{$rows.map(r => { const ok = r.sees && r.open; if (!ok) return <i key={r.id}>{$n}</i>; return <b key={r.id}>{$n < 5 ? $a : "late"}</b> })}} {}
        k7 {fn row {r} { if (!r.sees) return <i>{$n}</i>; return <b>{$a}</b> }} {{$rows.map(r => <p key={r.id}>{row(r)}</p>)}} {}
        k8 {} {{$rows.map(r => <p key={r.id}>{r.tags.map(t => t == "x" && r.sees ? <b key={t}>{$a}{$n}</b> : t)}</p>)}} {}
        k9 {} {{($n < 5 ? $rows : $rows.slice(1)).map((r, i) => <b key={r.id}>{i}{r.sees ? $a : "-"}</b>)}} {}
        k10 {} {{(($n < 5 ? $rows : null) || $rows.concat($rows.slice(2, 1))).map(r => <b key={r.id}>{r.sees ? $a : $n}</b>)}} {}
        k13 {} {{$rows.concat($n < 5 ? $rows.slice(9) : null, $rows.slice(9)).map((r, i) => <b key={i}>{r == null ? $b : $n}</b>)}} {B}
        k11 {} {{[...$rows].map(r => <b key={r.id}>{r.sees && $n < 5 ? $a : $n}</b>)}} {}
        k12 {if {$n < 5} { set list $rows } else { set list $rows }} {{$list.map(r => <b key={r.id}>{r.sees ? $a : $n}</b>)}} {}
        l {set x "$a,$b"} {{$may && $n < 5 ? $x : ""}} {}
        o {} {{$may ? $a : $b}{$n}} {B}
        p {} {{$n < 5 ? <Badge code={$a} ok={$may} /> : <i>later</i>}} {}
        p2 {} {{$n < 5 ? <i>first</i> : <Badge code={$may ? $a : "none"} ok={true} />}} {}
        p3 {} {<div><Badge code={$a} ok={$may} /><Badge code={$b} ok={true} />{$n}</div>} {B}
        p4 {} {{$rows.map(r => <Badge key={r.id} code={$a} ok={r.sees && $n < 5} />)}} {A}
        p5 {} {{$rows.map(r => <Badge key={r.id} code="plain" ok={r.sees && $n < 5} />)}{$may && $n < 5 ? $a : ""}} {}
        q {if {$n < 5} { if {$may} { set x "y$a" } else { set x no } } else { set x "" }} {{$x}} {}
        r {set x none; if {$may} { set x $a }; if {$n > 5} { set x "" }} {{$x}} {}
        s {if {!$may} { return (<main id="m"><p>no</p></main>) }} {{$a}{$n}} {}
        t {set x none; if {$may} { set x $a }} {{$x} {$n}} {}
        u {} {{($may && $n < 5 && $a) || "no"}} {}
        v {} {{["x", ...($may && $n < 5 ? [$a] : [])].join("-")}} {}
        w {fn label {ok what} { return ok ? what.toUpperCase() : "none" }} {{label($may && $n < 5, "x")}{$may && $n < 5 ? label(true, $a) : ""}} {}
        x {} {<div html={$may && $n < 5 ? "<b>" + $a + "</b>" : "<i>no</i>"}></div>} {}
        y {} {<b permission="codes.see">{$a}{$n}</b>} {}
        y2 {} {<b permission={"codes." + "see"}>{$a}{$n}</b>} {}
        z {} {{$may && $n < 5 ? <b title={$a}>{$n}{$a}</b> : ""}} {}
        z2 {} {{$n}<!-- nothing reads $a --><i>{$b}</i>} {B}
    }

    # What the compiler refuses, with what to write instead: the browser can't follow an if between lines of the server's alone
    variable refused_skips {{j2 Own} {k12 Own} {q Own} {r Own} {j3 Outer}}

    # A component of the forms, with $a … from its own lines, or as properties
    proc _refused_source {} {
        variable refused_forms; variable refused_skips
        set out {
proc secret {name} { return [string toupper "secret-$name"] }
proc rows {may} { return [jarr [list [obj id [jint 1] open [jbool 1] sees [jbool $may] tags [jarr [list [jstr x] [jstr y]]]] [obj id [jint 2] open [jbool 0] sees [jbool 0] tags [jarr {}]] [obj id [jint 7] open [jbool 1] sees [jbool $may] tags [jarr [list [jstr x]]]]]] }
proc Badge {code {ok:bool false}} {
    set seen [state 0]
    return (<b onClick={() => $seen = $seen + 1}>{$ok ? $code : "hidden"}{$seen}</b>)
}
}
        foreach {name lines markup _} $refused_forms {
            if {$name eq "z2"} { set markup {{$n}<i>{$b}</i>} }
            set body [string map [list %lines% [string map {"; " "\n    "} $lines] %markup% $markup] {
    set n [state $from]
    set m [state ""]
    %lines%
    return (<main id="m"><button id="go" onClick={() => $n = $n < 5 ? 9 : 0}>{$n}</button><em>{$m}</em>%markup%</main>)
}]
            # (rows of the state's own wouldn't be the server's)
            if {[list $name Own] ni $refused_skips} { append out "proc Own_$name {may:bool from:int} {\n    set a \[secret a\]; set b \[secret b\]; set c \[secret c\]; set kind \[string range twofold 0 2\]; set rows \[rows \$may\]$body}\n" }
            append out "proc Given_$name {may:bool from:int a b c kind rows} {$body}\n"
            if {[list $name Outer] in $refused_skips} { continue }
            append out "proc Outer_$name {may:bool from:int} {\n    set up \[state 0\]\n    set a \[secret a\]; set b \[secret b\]; set c \[secret c\]; set kind \[string range twofold 0 2\]; set rows \[rows \$may\]\n"
            append out "    return (<div><button id=\"up\" onClick={() => \$up = \$up + 1}>{\$up}</button><Given_$name may={\$may} from={\$from} a={\$a} b={\$b} c={\$c} kind={\$kind} rows={\$rows} /></div>)\n}\n"
        }
        return $out
    }

    proc _refused_page {} {
        variable refused_forms; variable refused_skips
        set out "proc Home {{may:bool false} {from:int 0} {form a} {how Own}} {\n    if {\$may} { ::lyn::permissions::grant codes.see } else { ::lyn::permissions::clear_grant }\n"
        append out "    set a \[secret a\]; set b \[secret b\]; set c \[secret c\]; set kind \[string range twofold 0 2\]; set rows \[rows \$may\]\n"
        foreach {name _ _ _} $refused_forms {
            foreach {how props} {
                Own "may={\$may} from={\$from}"
                Given "may={\$may} from={\$from} a={\$a} b={\$b} c={\$c} kind={\$kind} rows={\$rows}"
                Outer "may={\$may} from={\$from}"
            } {
                if {[list $name $how] in $refused_skips} { continue }
                append out "    if {\$form eq \"$name\" && \$how eq \"$how\"} { return (<${how}_$name [subst -nocommands -novariables $props] />) }\n"
            }
        }
        append out "    return (<p>none</p>)\n}\n"
        return $out
    }

    # What a person sees: the markup without what the browser needs for itself
    proc _seen_markup {html} {
        foreach re {{<!--.*?-->} { data-pe-[a-z]+="[^"]*"} { key="[^"]*"} { style="display:contents"}} { regsub -all $re $html "" html }
        # (a component in markup that changes has an element of its own on the server, which the browser keeps)
        regsub -all {&#0?39;} $html ' html
        regsub -all {data-pe-html=""| data-pe-html} $html "" html
        return [expr {[regexp {<main id="m">.*</main>} $html html] ? $html : ""}]
    }

    test_case "What the server's part of a condition refuses isn't sent, in no form, and the browser shows what the server would" {
        variable refused_forms; variable refused_skips
        clean_slate
        set dir [make_project [list ui/components/forms.lynt [_refused_source] ui/pages/index.lynt [_refused_page]] {{"navigation": "mpa"}}]
        assert_eq [::lyn::project::check [::lyn::project::new $dir]] ""
        set pages [list]
        set what [list]
        foreach {form _ _ left} $refused_forms {
            foreach how {Own Given Outer} {
                if {[list $form $how] in $refused_skips} { continue }
                foreach may {true false} {
                    foreach from {0 9} {
                        set steps [expr {$how eq "Outer" ? {#up #go #go} : {#go #go}}]
                        lappend pages "/?form=$form&how=$how&may=$may&from=$from" [expr {$form in {h h3 s} && $may eq "false" ? {} : $steps}]
                        lappend what [list $form $how $may $from $left]
                    }
                }
            }
        }
        with_server $dir { set got [drive $url $pages] }
        set wrong [list]
        foreach page $got w $what { dict set by [lrange $w 0 3] $page }
        foreach page $got w $what {
            foreach {form how may from left} $w {}
            set source [dict get $page source]
            if {[dict get $page status] != 200} { lappend wrong "$w: [string range [plain_text $source] 0 300]"; continue }
            foreach e [dict get $page errors] { lappend wrong "$w: $e" }
            if {$may eq "false"} {
                foreach s {A B C} { if {$s ni $left && [string first SECRET-$s $source] >= 0} { lappend wrong "$form $how $from: sends $s" } }
            }
            # After each press: what the server shows when it starts there
            set seen [dict get $page seen]
            if {$how eq "Outer" && [llength $seen] > 1} { set seen [lreplace $seen 1 1] }
            set k 0
            foreach s $seen {
                set at [expr {$k % 2 ? 9 - $from : $from}]
                set want [_seen_markup [dict get $by [list $form $how $may $at] source]]
                set is [_seen_markup [dict get $s html]]
                if {$is ne $want} { lappend wrong "$form $how may=$may from=$from press $k: $is\n      the server: $want" }
                incr k
            }
        }
        file delete -force $dir
        assert_eq [join $wrong \n] ""
    }

    test_case "Without state, too, only what a handler of this page reads is sent" {
        set source {proc P {may:bool code note} {
    if {!$may} { return (<p>no</p>) }
    return (<p><u permission="codes.see" onClick={() => navigate($code)}>go</u><b>{$note}</b></p>)
}}
        ::lyn::permissions::grant codes.see
        set props [dict create may [::lyn::json::jbool 1] code [::lyn::json::jstr SECRET-CODE] note [::lyn::json::jstr NOTE]]
        assert_contains [shown $source P $props] SECRET-CODE
        dict set props may [::lyn::json::jbool 0]
        assert_not_contains [shown $source P $props] SECRET
        dict set props may [::lyn::json::jbool 1]
        ::lyn::permissions::clear_grant
        assert_not_contains [shown $source P $props] SECRET
        # Markup that stays: what the browser doesn't work out is there once
        set html [shown {proc P {code note} { return (<p><u onClick={() => navigate($code)}>go</u><b>{$note}</b></p>) }} P $props]
        assert_contains $html SECRET-CODE
        assert_eq [regexp -all NOTE $html] 1
    }
}
