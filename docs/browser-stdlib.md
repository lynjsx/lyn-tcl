# The Languages of `.lynt`

The lines of a proc are Tcl, and run on the server. Markup, handlers, `fn` and `[derived]` are JavaScript, with `$name` for the variables of
the proc. Markup runs on the server for the first picture and in the browser afterwards, with the same result.

```tcl
# ui/pages/tour.lynt
namespace eval tour::pages {
    proc Tour {{name:string "ana maria"}} {
        set n [state 2]
        set teas [jarr [list [obj name [jstr Assam] price [jdouble 4.5]] [obj name [jstr Sencha] price [jdouble 9.5]]]]

        fn size {n} {
            if (n == 0) return "none";
            return n > 100 ? "many" : "few";
        }

        return (
            <dl>
                <dt>Text</dt>
                <dd>{"Hello, " + $name} {$name.toUpperCase()} {initials($name)} {$name.split(" ").join("-")}</dd>
                <dt>Numbers</dt>
                <dd>{7 / 2} {7 % 4} {(1234.5).toFixed(2)} {fmtMoney(1234.5)} {Math.max($n, 3)}</dd>
                <dt>Choices</dt>
                <dd>{size($n)} {$n > 1 ? "more" : "one"} {$n == 2 && "two"} {null ?? "nothing"}</dd>
                <dt>Lists</dt>
                <dd>{$teas.reduce((sum, t) => sum + t.price, 0)} {$teas.length} {$teas.find(t => t.price > 5)?.name}</dd>
                <dt>Objects</dt>
                <dd>{Object.keys({ ...$teas[0], sold: true }).join()} {JSON.stringify($teas[0])}</dd>
                <dd><button onClick={() => $n = $n + 1}>More</button></dd>
            </dl>
        )
    }
}
```

## In markup

| | |
| --- | --- |
| Text | `toUpperCase`, `toLowerCase`, `trim`, `trimStart`, `trimEnd`, `slice`, `substring`, `indexOf`, `lastIndexOf`, `includes`, `startsWith`, `endsWith`, `charAt`, `at`, `repeat`, `concat`, `padStart`, `padEnd`, `split`, `replace`, `replaceAll`, `localeCompare` |
| Numbers | `toFixed`, `toString`, `toLocaleString`, `Math.max`, `min`, `round`, `floor`, `ceil`, `trunc`, `abs`, `sqrt`, `sign`, `pow`, `Number`, `parseInt`, `parseFloat`, `isNaN` |
| Lists | `map`, `filter`, `find`, `findIndex`, `some`, `every`, `reduce`, `includes`, `indexOf`, `join`, `slice`, `concat`, `flat`, `flatMap`, `at`, `keys`, `reverse`, `sort`, `toReversed`, `toSorted`, `Array.isArray`, `Array.from` |
| Objects | `Object.keys`, `values`, `entries`, `assign`, `fromEntries`; `JSON.stringify`, `JSON.parse` |
| Lyn's own | `fmt(1234.5)` is `1,234.50`, `fmtMoney(1234.5)` is `$1,235`, `fmtPhp(1234.5)` is `₱1,234.50`, `initials("ana maria")` is `AM`, `can("edit")` asks a [gate](auth-and-middleware.md#gates) |
| Regular expressions | `/^a/i.test(x)`, and in `replace` and `split` |

Others stop with a message: work the value out above the `return`, or use the method in a handler.

Text is counted as the browser counts it: an emoji is two characters, for `length` and `slice` as for `[string length $x]` where it
[follows state](#tcl-that-follows-state). Elsewhere it depends on your Tcl: one in Tcl 9, two in 8.6, four in 8.5.

## In handlers only

`window`, `document`, `localStorage`, `setTimeout`, `fetch`, `confirm`, `Date`, `FormData` and the rest of the browser, and:

```tcl
# ui/pages/handlers.lynt
namespace eval tour::pages {
    proc Handlers {} {
        set name [state ""]

        fn picked {e} {
            const answer = uploadFile("/api/photos", e.target.files[0]);
            $name = answer.name;
        }

        return (
            <p>
                <input type="file" onChange={picked} /> {$name}
                <button onClick={() => navigate("/tour")}>Done</button>
            </p>
        )
    }
}
```

`uploadFile` sends the file as the field `file` and gives the JSON of the answer: [Uploads](uploads-and-storage.md). Calls to it and to server
functions wait by themselves, so there is no `await` to write.

Markup is JavaScript, so an object lists its keys as JavaScript does, on the server too: whole numbers first, by size, then the others in
the order they were added. For the dict `10 a 9 b`, `Object.keys` gives `9` and `10`. When rows need an order of their own, pass a list
(`jarr`) instead of an object with numbers as keys.

## Tcl that follows state

A line of Tcl that reads state is translated, if the browser can work it out:

| | |
| --- | --- |
| `if`, `elseif`, `else`, `return` | With `set`, `if` and `return` inside |
| `expr` | Operators, `? :`, `in`, `eq`, `abs`, `int`, `round`, `double`, `min`, `max`, `floor`, `ceil`, `sqrt`, `fmod`, `pow` |
| `string` | `length`, `trim`, `trimleft`, `trimright`, `tolower`, `toupper`, `totitle`, `first`, `last`, `index`, `range`, `match`, `equal`, `compare`, `repeat`, `reverse` |
| Lists and dicts | `llength`, `lindex`, `join`, `dict get`, `dict exists` |
| Others | `append`, `incr`, text in quotes, `jstr`, `jint`, `jdouble`, `jbool`, `jarr`, `obj` |

The text of a list or a dict is the same as Tcl's, on the server and in the browser: the keys of a dict in the order they were added, and
braces around an element with spaces.

Other commands run once, on the server. Using their result where it would have to follow state is an error, not a stale value.

## What is an error

`lynt check` reports unknown variables, commands, components and props; server functions in markup; `[state]` inside an `if`; and what Lyn
forbids in pages: `eval`, `new Function`, `innerHTML`, `document.write`, `<script>`, `<base>`, `srcdoc`, handlers as text and `javascript:`
addresses.
