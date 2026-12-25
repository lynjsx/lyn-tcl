# Components

A component is a proc whose name starts with a capital and that returns markup. It lives in a `.lynt` file.

```tcl
# ui/components/price.lynt
namespace eval shop::components {
    # <Price cents={450} />
    proc Price {cents:int {currency:string "$"}} {
        return (<span class="price">{$currency}{($cents / 100).toFixed(2)}</span>)
    }
}
```

```tcl
# ui/pages/index.lynt
namespace eval shop::pages {
    proc Shop {} {
        return (
            <Panel title="Teas">
                <p>Sencha <Price cents={950} /></p>
                <Stepper label="Cups" />
            </Panel>
        )
    }
}
```

- At the top of a `.lynt` file stand only `proc`, `namespace eval`, `variable` and `package require`.
- Components are found by name from every file, whatever their namespace. A name that exists twice is an error.
- A parameter is `name`, `name:type` or `{name:type "default"}`. Types: `string`, `int`, `double`, `bool`, `array`, `object`.

## Markup

```tcl
# ui/components/markup.lynt
namespace eval shop::components {
    proc Markup {{name:string Ann} {admin:bool false}} {
        set teas [jarr [list [obj id [jint 1] name [jstr Assam]] [obj id [jint 2] name [jstr Sencha]]]]

        return (
            <>
                {/* A comment that doesn't reach the page */}
                <p>Hello, {$name}. 2 + 3 is {2 + 3}.</p>
                <p class={$admin ? "admin" : ""} style={{ color: "teal", marginTop: "4px" }}>Text is escaped: {"<b>"}</p>
                <ul data-kind="list">{$teas.map(t => <li key={t.id}>{t.name}</li>)}</ul>
                {$admin && <a href="/admin">Admin</a>}
                {$teas.length == 0 ? <p>No teas</p> : null}
                <input disabled={!$admin} aria-label="Search" />
            </>
        )
    }
}
```

- Between `{` and `}` stands a JavaScript expression, with `$name` for the variables of the proc.
- Lists need a `key`, so that rows keep their place when the list changes.
- A space between two things on one line is kept. Where a line ends there is none: write `{" "}`.
- `null`, `true`, `false` and `undefined` show nothing.
- `javascript:` addresses are refused, and there is no attribute for raw HTML.

## Values for markup

Tcl has no types, so a list needs to be told from a text, and a number from its digits. These commands are there in every component:

| Command | Gives |
| --- | --- |
| `[jstr $x]` `[jint $x]` `[jdouble $x]` `[jbool $x]` `[jnull]` | Text, whole number, number, true or false, null |
| `[jarr [list …]]` | A list of such values |
| `[obj name [jstr $x] price [jint 5]]` | An object |
| `[::lyn::json::from_rows $rows {id count} {price}]` | Rows of the database: a list of objects. Behind the rows: the columns that are whole numbers, then those with a fraction. Others are text |
| `[::lyn::json::from_dict $d {id} {price} {active}]` | One dict: whole numbers, fractions, true or false |
| `[::lyn::json::parse $text]` | JSON |

A plain Tcl value is a text in markup, and a number if it looks like one in a calculation. A list that is empty is `[jarr {}]`.

## Children

```tcl
# ui/components/panel.lynt
namespace eval shop::components {
    proc Panel {title:string children} {
        return (<section class="panel"><h2>{$title}</h2>{$children}</section>)
    }
}
```

## State

```tcl
# ui/components/stepper.lynt
namespace eval shop::components {
    proc Stepper {label:string {start:int 1}} {
        set n [state $start]
        set open [state true]
        set double [expr {$n * 2}]

        return (
            <div>
                {$label}: <b>{$n}</b>, twice is {$double}
                <button disabled={$n <= 1} onClick={() => $n = $n - 1}>Less</button>
                <button onClick={() => $n = $n + 1}>More</button>
                <button onClick={() => $open = !$open}>{$open ? "Hide" : "Show"}</button>
                {$open ? <small>Steps of one</small> : null}
            </div>
        )
    }
}
```

`double` is worked out from state, so it follows it. Assign a new value to change a list or an object:

```tcl
# ui/components/basket.lynt
namespace eval shop::components {
    proc Basket {} {
        set items [state [jarr {}]]
        set form [state [obj name "" gift [jbool 0]]]

        fn add {} {
            $items = [...$items, $form.name];
            $form = { ...$form, name: "" };
        }

        return (
            <div>
                <input name="item" value={$form.name} onInput={e => $form = { ...$form, name: e.target.value }} />
                <label><input type="checkbox" checked={$form.gift} onChange={e => $form = { ...$form, gift: e.target.checked }} /> Gift</label>
                <button onClick={add}>Add</button>
                <ol>
                    {$items.map((name, i) => (
                        <li key={i}>{name} <button onClick={() => $items = $items.filter((_, j) => j != i)}>Remove</button></li>
                    ))}
                </ol>
            </div>
        )
    }
}
```

| Line of the proc | |
| --- | --- |
| `set n [state 0]` | A value of this component, in the browser |
| `set cart [context "cart" [jarr {}]]` | Shared by all components on the page: [Shared Context](context.md) |
| `set rows [live rows [list_rows] list_rows]` | Kept up to date: [Live Updates](live.md) |
| `set double [expr {$n * 2}]` | Follows the state it is made of |
| `set shown [derived {$rows.filter(r => r.open)}]` | The same, in JavaScript |
| `fn add {x} { $n = $n + x; }` | A function for the browser |
| `Page::title_reactive {"Cart (" + $n + ")"}` | The title follows too |

An `input`, `textarea` or `select` takes `value={$name} onInput={e => $name = e.target.value}`, a checkbox
`checked={$on} onChange={e => $on = e.target.checked}`.

What a visitor typed or chose in an `<input>` or `<textarea>` before the page's JavaScript ran stays when it starts; the next re-render of
that markup shows the state again, so give the field a handler that stores what it holds. A `<select>` shows the state from the start.

## `if` that follows the state

```tcl
# ui/components/order.lynt
namespace eval shop::components {
    proc Order {} {
        set step [state cart]
        set note "Nothing is sent yet"

        if {$step eq "paid"} {
            return (<p>Thank you! <button onClick={() => $step = "cart"}>Again</button></p>)
        }
        if {$step eq "pay"} {
            set note "The last step"
            set title "Payment"
        } else {
            set title "Your cart"
        }

        return (
            <section>
                <h3>{$title}</h3>
                <p>{$note}</p>
                <button onClick={() => $step = $step == "cart" ? "pay" : "paid"}>Next</button>
            </section>
        )
    }
}
```

The server decides for the first picture, and the browser afterwards. Such an `if` holds only `set`, `if` and `return`: other commands run
once, on the server, so put them above it. [What the browser can follow](browser-stdlib.md#tcl-that-follows-state) lists the rest.

A condition without state is decided by the server alone. The lines of the other side don't run, so what they read doesn't reach the page:

```tcl
# ui/components/secret.lynt
namespace eval shop::components {
    proc Secret {} {
        if {![::lyn::auth::check]} { return (<p>Please sign in</p>) }
        set email [dict get [::lyn::auth::user] email]
        return (<p>Your address is {$email}</p>)
    }
}
```

## Events

```tcl
# ui/components/events.lynt
namespace eval shop::components {
    proc Events {} {
        set said [state ""]

        fn hello {name} { $said = "Hello, " + name; }

        return (
            <div onMouseLeave={() => $said = ""}>
                <button onClick={() => $said = "The short way"}>Short</button>
                <button onClick={() => { hello("Ann"); console.log($said); }}>Several</button>
                <form onSubmit={e => { e.preventDefault(); hello(new FormData(e.target).get("who")); }}>
                    <input name="who" onKeyDown={e => { if (e.key == "Escape") e.target.value = ""; }} />
                </form>
                <p>{$said}</p>
            </div>
        )
    }
}
```

A function that a parent gives to its child is a prop like others. `onMount` runs when an element appears, and what it returns runs when the
element leaves.

```tcl
# ui/components/picker.lynt
namespace eval shop::components {
    proc ColorButton {color:string onPick} {
        return (<button onClick={() => onPick?.($color)}>{$color}</button>)
    }

    proc Picker {} {
        set picked [state none]
        return (
            <p>
                <ColorButton color="green" onPick={c => $picked = c} />
                <ColorButton color="black" onPick={c => $picked = c} />
                {$picked}
            </p>
        )
    }
}
```

## Server functions

```tcl
# ui/components/stock.lynt
namespace eval shop::components {
    # @Server
    # @RateLimit(30, 60)
    proc in_stock {sku:string {count:int 1}} {
        set left [expr {[string length $sku] % 4}]
        return [obj ok [jbool [expr {$left >= $count}]] left [jint $left]]
    }

    proc Stock {sku:string} {
        set answer [state [jnull]]
        set busy [state false]
        set error [state ""]

        fn ask {} {
            $busy = true;
            $error = "";
            try {
                $answer = in_stock($sku, 2);
            } catch (err) {
                $error = err.status == 429 ? "Too many questions" : err.message;
            }
            $busy = false;
        }

        return (
            <p>
                <button disabled={$busy} onClick={ask}>Is it there?</button>
                {$answer ? ($answer.ok ? "Yes" : "Only " + $answer.left + " left") : ""}
                <span class="error">{$error}</span>
            </p>
        )
    }
}
```

- The browser waits for the answer at the call. Don't write `async` or `await`.
- Anyone can send such a request with any arguments. Types are checked (`"two"` isn't an `int`); check everything else yourself, and put a
  guard on what isn't for everybody: [Auth](auth-and-middleware.md#guards).
- A `# @Server` proc that no handler calls doesn't answer: 404.
- Refuse with `::lyn::throw_http 409 "Somebody was faster"`. The handler reads it as `err.status` and `err.message`. Failed
  [validation](endpoints.md#validation) is status 422, with the messages in `err.data.errors`.
- Other errors are status 500. The visitor reads only "Internal Server Error", and the log has the rest. While you develop, a browser on
  [your computer](security.md#your-development-server) gets the message too.

Guards and other comments above a proc:

| Comment | |
| --- | --- |
| `# @Server` | Handlers may call it |
| `# @Route("/x")`, `# @Route("GET", "/api/x")` | A [page](pages.md), an [endpoint](endpoints.md) |
| `# @Auth`, `# @Auth("staff")`, `# @Can("edit")`, `# @Permission("a.b")` | [Who may](auth-and-middleware.md#guards) |
| `# @RateLimit(20, 60)` | 20 calls in 60 seconds from one address |
| `# @Middleware("audit")` | [Yours](auth-and-middleware.md#middleware) |
| `# @Service("billing")` | Runs in [another process](microservices.md) |
| `# @Admin(…)` | A panel of the [admin console](admin.md) |

One that is misspelled, or stands where it does nothing, is an error: `# @Atuh`, `# @auth` and `# @ratelimit(20, 60)` as well. Words of a
documentation comment, such as `# @param` or `# @return`, a name (`# @dan: is this right?`) or an e-mail address are none.

## Drag and drop

```tcl
# ui/components/sorter.lynt
namespace eval shop::components {
    proc Sorter {} {
        set items [state [jarr [list [jstr Assam] [jstr Ceylon] [jstr Sencha]]]]
        set held [state ""]

        fn drop {before} {
            const rest = $items.filter(i => i != $held);
            const at = rest.indexOf(before);
            if (before != $held) $items = [...rest.slice(0, at), $held, ...rest.slice(at)];
            $held = "";
        }

        return (
            <ul>
                {$items.map(i => (
                    <li
                        key={i}
                        draggable="true"
                        class={i == $held ? "held" : ""}
                        onDragStart={e => { $held = i; e.dataTransfer.setData("text/plain", i); }}
                        onDragOver={e => e.preventDefault()}
                        onDrop={e => { e.preventDefault(); drop(i); }}
                    >{i}</li>
                ))}
            </ul>
        )
    }
}
```

## What goes to the browser

State, `[context]` and `[live]` go as they are. Of other variables only what the markup and the handlers read goes: `{$user.name}` sends the
name, not the rest of the row. Keep a whole row with secrets out of `[state]`.

What a condition refuses doesn't go, as long as no state can change that:

```tcl
# ui/components/salary.lynt
namespace eval shop::ui {
    proc Salary {amount:int {may_see:bool false}} {
        set open [state false]
        return (
            <p>
                <button onClick={() => $open = !$open}>Salary</button>
                {$may_see && $open ? <b>{fmtMoney($amount)}</b> : null}
            </p>
        )
    }
}
```

For somebody who may not see it, `$amount` isn't in the page: not in its text, and not in its source either. It doesn't matter where the condition
stands (`$open && $may_see`, an attribute, an `if` above the markup, a variable that holds it, a `fn`). Whoever may see it gets the amount with the
page, since the browser shows it without asking again. These go also when a condition hides them:

- What only state hides: `{$open ? $amount : ""}`. Everybody can look into the page's source.
- What the condition itself reads before it comes to the server's part: write `$may_see && $note !== ""`, not the other way round.
- The rows of a list that the browser draws, whole, with all their fields. Leave out on the server what isn't for everybody. (A value from outside
  the list goes if at least one row may show it.)
- A property that is an object, whole, when something reads a field of it.
- With `for`, `while` and `switch` in a function, and with conditions on rows that are held in state, everything that stands behind them.
- A component with state or handlers brings its code, and that is the same for everybody: the words and handlers of every branch are in it.
  Secrets belong in values, not in the text of the markup.

A page whose components have no state and no handlers is plain HTML, and loads no code for them.
