# Testing

`::lyn::testing` asks the app without a server or a port. Cookies are kept, as in a browser. A test is a Tcl file that you run with `tclsh`:

```tcl
# tests/shop_test.tcl
source [file join $::env(LYN_TCL) lib lyn lyn.tcl]

set dir [file dirname [file dirname [file normalize [info script]]]]
::lyn::db::connect sqlite::memory:
::lyn::migrations::migrate [file join $dir database migrations]
set t [::lyn::testing::tester_new [::lyn::app::new [dict create project [::lyn::project::new $dir]]]]

# a page
set res [::lyn::testing::get $t /]
::lyn::testing::assert_ok $res
::lyn::testing::assert_see $res "<h1>Shop</h1>"

# a server function, with arguments that have types
set res [::lyn::testing::rpc $t quote_delivery [list [::lyn::json::jint 5]]]
::lyn::testing::assert_see $res "Free delivery"
::lyn::testing::assert_status [::lyn::testing::rpc $t quote_delivery [list [::lyn::json::jstr five]]] 400

# strangers stay out, Ann gets in
::lyn::testing::assert_redirect [::lyn::testing::get $t /account] /login
::lyn::testing::acting_as $t {id 1 name Ann role member}
::lyn::testing::assert_see [::lyn::testing::get $t /account] "Hello Ann"
puts ok
```

```bash
export LYN_TCL=/path/to/lyn-tcl
tclsh tests/shop_test.tcl
```

It tests this app:

```tcl
# ui/pages/index.lynt
namespace eval shop::pages {
    # @Server
    proc quote_delivery {items:int} {
        if {$items >= 5} { return "Free delivery" }
        return "Delivery for \$4"
    }

    proc Shop {} {
        set items [state 1]
        set answer [state ""]
        return (
            <main>
                <h1>Shop</h1>
                <button onClick={() => $items = $items + 1}>{$items} items</button>
                <button id="ask" onClick={() => $answer = quote_delivery($items)}>Ask</button>
                <p>{$answer}</p>
            </main>
        )
    }
}
```

```tcl
# ui/pages/account.lynt
namespace eval shop::pages {
    # @Auth
    proc Account {} {
        set name [dict get [::lyn::auth::user] name]
        return (<p>Hello {$name}</p>)
    }
}
```

| Command, after the tester | |
| --- | --- |
| `::lyn::testing::get $t uri ?headers?` | A response: a dict with `status`, `headers`, `body` |
| `::lyn::testing::post_json $t uri value ?headers?` | JSON |
| `::lyn::testing::request $t method uri ?headers? ?body?` | Anything else |
| `::lyn::testing::upload $t uri files ?fields?` | `files` is a list of `{fieldName photo name a.png clientMime image/png data …}` |
| `::lyn::testing::rpc $t name ?arguments?` | A server function |
| `::lyn::testing::acting_as $t user`, `::lyn::testing::guest $t` | Somebody is signed in, nobody is |
| `::lyn::testing::from_ip $t 203.0.113.9`, `::lyn::testing::with_header $t name value` | Another visitor |

| Check, after the response | |
| --- | --- |
| `assert_ok`, `assert_status $res 404`, `assert_redirect $res /login` | |
| `assert_see $res text`, `assert_dont_see $res text`, `assert_header $res name ?value?` | |

They stop the test with an error. `::lyn::mailer::fake` keeps mails in memory: [Mail](mail.md#in-tests). `::lyn::outbound::mock` answers
requests to other servers.

## The browser side

`browser_run` opens a page in Node.js with an imitation of the document, and presses its buttons:

```tcl
# tests/browser_test.tcl
source [file join $::env(LYN_TCL) lib lyn lyn.tcl]
set dir [file dirname [file dirname [file normalize [info script]]]]
set t [::lyn::testing::tester_new [::lyn::app::new [dict create project [::lyn::project::new $dir]]]]

::lyn::testing::browser_run $t / {
    {op clickText text "1 items"}
    {op assertSee text "2 items"}
    {op click selector #ask}
    {op wait ms 20}
    {op assertSee text "Free delivery"}
} {} [list [dict create match quote_delivery ok 1 result [::lyn::json::jstr "Free delivery"]]]
puts ok
```

The last argument has the answers of server functions: they aren't called. For layout, scrolling and real events use a browser.
