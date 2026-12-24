# tests/test_compiler_reactivity.tcl — .lynt Compiler, Zero-JS Static, Source Maps, SSR Permission Stripping & Real Node.js BrowserSession

namespace eval ::lyntest {
    test_case "Compiler: static .lynt ships 0-byte JS while interactive .lynt generates reactive JS + VLQ source map" {
        set staticSrc {
# @Route("/static")
proc StaticCard {{title "Hello"}} {
    Page::title "Static Page"
    return (
        <section class="card">
            <h1>{title}</h1>
            <p>Zero JavaScript shipped.</p>
        </section>
    )
}
        }
        set compS [::lyn::compiler::compile_source $staticSrc static_card.lynt]
        set c0 [lindex [dict get $compS components] 0]
        assert_eq [dict get $c0 isInteractive] 0 "Static component must not be interactive"
        assert_eq [dict get $c0 minifiedJs] "" "Static component must emit 0-byte JS"

        set interSrc {
# @Server
proc double_val {n:int} {
    return [::lyn::json::jint [expr {$n * 2}]]
}

# @Route("/counter")
proc CounterPage {} {
    Page::title "Counter"
    set count [state 0]
    return (
        <main>
            <h1>Interactive Counter</h1>
            <p>Count: {count}</p>
            <button id="inc-btn" onClick={() => count = count + 1}>Increment</button>
            <button id="rpc-btn" onClick={() => count = double_val(count)}>Double on Server</button>
        </main>
    )
}
        }
        set compI [::lyn::compiler::compile_source $interSrc counter.lynt]
        set ci [lindex [dict get $compI components] 0]
        assert_eq [dict get $ci isInteractive] 1 "Counter component must be interactive"
        assert_contains [dict get $ci minifiedJs] "window.__lyn.register(\"CounterPage\""
        assert_contains [dict get $ci minifiedJs] "callServer(\"double_val\""
        assert_contains [dict get $ci sourceMap] "\"version\":3"
        assert_contains [dict get $ci sourceMap] "counter.lynt"
        # A map has places, not the file itself, and the page's code neither has nor names one
        assert_eq [lsort [dict keys [::lyn::json::parse_plain [dict get $ci sourceMap]]]] {file mappings names sources version}
        foreach secret {sourcesContent sourceMappingURL "Double on Server</button>" "# @Route"} { assert_not_contains "[dict get $ci minifiedJs][dict get $ci sourceMap]" $secret }
    }

    test_case "Runtime: __pe.tcl.* stdlib tree-shaking from runtime/dist/tcl.json" {
        set shaked [::lyn::browser_runtime::tree_shake_stdlib {const x = __pe.tcl.intVal("42");}]
        assert_contains $shaked "intVal"
        assert_not_contains $shaked "swRound" "Unused stdlib helpers should be shaken out"
    }

    test_case "Compiler & SSR: permission=\"...\" attribute strips unauthorized UI server-side" {
        ::lyn::db::connect "sqlite::memory:"
        ::lyn::permissions::ensure_tables
        ::lyn::permissions::reset
        ::lyn::permissions::define billing.refund "Issue Refund" Billing

        set permSrc {
# @Route("/secret-ui")
proc SecretPanel {} {
    return (
        <div>
            <p>Public Notice</p>
            <button permission="billing.refund">Issue Refund</button>
        </div>
    )
}
        }
        set compiled [::lyn::compiler::compile_source $permSrc secret.lynt]
        set tbl [::lyn::routing::new_table]
        ::lyn::compiler::register_compiled_file $compiled tbl
        set appId [::lyn::app::new [dict create routes $tbl]]
        set t [::lyn::testing::tester_new $appId]

        # Guest / unprivileged user -> button stripped!
        ::lyn::permissions::clear_grant
        ::lyn::auth::reset
        set rDenied [::lyn::testing::get $t "/secret-ui"]
        ::lyn::testing::assert_ok $rDenied
        ::lyn::testing::assert_see $rDenied "Public Notice"
        ::lyn::testing::assert_dont_see $rDenied "Issue Refund"

        # Privileged user with billing.refund -> button rendered!
        ::lyn::permissions::grant {billing.refund}
        set rAllowed [::lyn::testing::get $t "/secret-ui"]
        ::lyn::testing::assert_ok $rAllowed
        ::lyn::testing::assert_see $rAllowed "Issue Refund"
        ::lyn::permissions::clear_grant
    }

    test_case "Real Node.js BrowserSession: hydrates compiled .lynt counter, clicks Increment & runs mocked @Server RPC" {
        set src {
# @Server
proc double_val {n:int} {
    return [::lyn::json::jint [expr {$n * 2}]]
}

# @Route("/counter")
proc CounterPage {} {
    Page::title "Counter Test"
    set count [state 0]
    return (
        <main>
            <h1>Interactive Counter</h1>
            <p>Count: {count}</p>
            <button id="inc-btn" onClick={() => count = count + 1}>Increment</button>
            <button id="rpc-btn" onClick={() => count = double_val(count)}>Double</button>
        </main>
    )
}
        }
        set compiled [::lyn::compiler::compile_source $src counter_e2e.lynt]
        set tbl [::lyn::routing::new_table]
        ::lyn::compiler::register_compiled_file $compiled tbl
        set appId [::lyn::app::new [dict create routes $tbl]]
        set t [::lyn::testing::tester_new $appId]

        set bres [::lyn::testing::browser_run $t "/counter" [list \
            [dict create op assertSee text "Count: 0"] \
            [dict create op click selector "#inc-btn"] \
            [dict create op click selector "#inc-btn"] \
            [dict create op assertSee text "Count: 2"] \
            [dict create op click selector "#rpc-btn"] \
            [dict create op assertSee text "Count: 4"] \
        ] {} [list [dict create match "double_val" ok 1 result [::lyn::json::jint 4]]]]
        assert_eq [dict get $bres title] "Counter Test"
        assert_contains [dict get $bres bodyText] "Count: 4"
    }
}
