# Snippets

Short recipes to copy. Each is a page you can put in `ui/pages/` and open.

## Counter

```tcl
# ui/pages/counter.lynt
namespace eval recipes::pages {
    proc CounterPage {} {
        set count [state 0]
        return (
            <main>
                <button onClick={() => $count = $count - 1}>−</button>
                <b>{$count}</b>
                <button onClick={() => $count = $count + 1}>+</button>
            </main>
        )
    }
}
```

## Form with errors per field

```tcl
# ui/pages/contact.lynt
namespace eval recipes::pages {
    # @Server
    # @RateLimit(5, 60)
    proc send_message {email:string text:string} {
        ::lyn::validator::validate [dict create email $email text $text] {
            email required|email
            text  required|min:10
        }
        ::lyn::mailer::send [dict create to shop@example.com subject "Message from $email" text $text]
        return sent
    }

    proc Contact {} {
        set email [state ""]
        set text [state ""]
        set errors [state [obj]]
        set done [state false]

        fn send {e} {
            e.preventDefault();
            try {
                send_message($email, $text);
                $done = true;
            } catch (err) {
                $errors = err.data?.errors ?? { text: err.message };
            }
        }

        if {$done} {
            return (<p>Thank you</p>)
        }

        return (
            <form onSubmit={send}>
                <input name="email" value={$email} onInput={e => $email = e.target.value} placeholder="Email" />
                <small class="error">{$errors.email}</small>
                <textarea name="text" value={$text} onInput={e => $text = e.target.value}></textarea>
                <small class="error">{$errors.text}</small>
                <button>Send</button>
            </form>
        )
    }
}
```

## Filter a list while typing

```tcl
# ui/pages/teas.lynt
namespace eval recipes::pages {
    proc Teas {} {
        set query [state ""]
        set teas [::lyn::json::jarr [list [jstr Assam] [jstr Darjeeling] [jstr "Earl Grey"] [jstr Sencha]]]
        set found [derived {$teas.filter(t => t.toLowerCase().includes($query.toLowerCase()))}]

        return (
            <main>
                <input type="search" value={$query} onInput={e => $query = e.target.value} placeholder="Filter" />
                <ul>{$found.map(t => <li key={t}>{t}</li>)}</ul>
                {$found.length == 0 && <p>Nothing found</p>}
            </main>
        )
    }
}
```

## Search on the server, after a pause

```tcl
# ui/pages/find.lynt
namespace eval recipes::pages {
    # @Server
    # @RateLimit(60, 60)
    proc find_cities {q:string} {
        set found [list]
        foreach c {Berlin Bern Lima Lisbon London} {
            if {[string equal -nocase -length [string length $q] $q $c]} { lappend found [jstr $c] }
        }
        return [jarr $found]
    }

    proc Find {} {
        set q [state ""]
        set cities [state [jarr [list]]]

        fn search {text} {
            const found = find_cities(text);
            if (text === $q) $cities = found;
        }

        fn typed {e} {
            $q = e.target.value;
            clearTimeout(window.findTimer);
            window.findTimer = setTimeout(() => search($q), 300);
        }

        return (
            <main>
                <input value={$q} onInput={typed} />
                <ul>{$cities.map(c => <li key={c}>{c}</li>)}</ul>
            </main>
        )
    }
}
```

`if (text === $q)` drops the answer to an older search that arrives late.

## Dialog

```tcl
# ui/pages/remove.lynt
namespace eval recipes::pages {
    proc Remove {} {
        set open [state false]
        set removed [state false]

        fn remove {} {
            $removed = true;
            $open = false;
        }

        return (
            <main>
                <button onClick={() => $open = true}>Delete account</button>
                {$open && (
                    <div class="overlay" onClick={() => $open = false}>
                        <div role="dialog" aria-modal="true" onClick={e => e.stopPropagation()}>
                            <p>Are you sure?</p>
                            <button onClick={remove}>Delete</button>
                            <button onClick={() => $open = false}>Cancel</button>
                        </div>
                    </div>
                )}
                <p>{$removed ? "Deleted" : ""}</p>
            </main>
        )
    }
}
```

For a plain question, `if (confirm("Are you sure?")) { … }` in a handler is enough. `lynt ui:add Modal` copies a ready dialog.

## Tabs that stay in the URL

```tcl
# ui/pages/info.lynt
namespace eval recipes::pages {
    proc Info {{tab:string about}} {
        set current [state $tab]
        set tabs [jarr [list [jstr about] [jstr price] [jstr reviews]]]

        fn show {name} {
            $current = name;
            navigate("?tab=" + name, { shallow: true, replace: true });
        }

        return (
            <main>
                <nav>
                    {$tabs.map(t => (
                        <button key={t} class={t == $current ? "on" : ""} onClick={() => show(t)}>{t}</button>
                    ))}
                </nav>
                {$current == "price" ? <section>Prices</section>
                    : $current == "reviews" ? <section>Reviews</section>
                    : <section>About us</section>}
            </main>
        )
    }
}
```

## Remember a choice in the browser

```tcl
# ui/pages/theme.lynt
namespace eval recipes::pages {
    proc Theme {} {
        set theme [state light]

        fn start {} { $theme = localStorage.getItem("theme") || "light"; }

        fn turn {} {
            $theme = $theme == "light" ? "dark" : "light";
            localStorage.setItem("theme", $theme);
        }

        return (
            <div class={"page " + $theme} onMount={start}>
                <button onClick={turn}>{$theme == "light" ? "Dark" : "Light"}</button>
            </div>
        )
    }
}
```

## More rows on demand

```tcl
# ui/pages/log.lynt
namespace eval recipes::pages {
    # @Server
    proc log_rows {after:int} {
        set rows [list]
        for {set i [expr {$after + 1}]} {$i <= min(12, $after + 5)} {incr i} {
            lappend rows [obj id [jint $i] text [jstr "Entry $i"]]
        }
        return [jarr $rows]
    }

    proc Log {} {
        set rows [state [log_rows 0]]
        set more [state true]

        fn load {} {
            const next = log_rows($rows.at(-1).id);
            $rows = [...$rows, ...next];
            $more = next.length == 5;
        }

        return (
            <main>
                <ul>{$rows.map(r => <li key={r.id}>{r.text}</li>)}</ul>
                <button hidden={!$more} onClick={load}>More</button>
            </main>
        )
    }
}
```

## Keyboard shortcut

```tcl
# ui/pages/keys.lynt
namespace eval recipes::pages {
    proc Keys {} {
        set hits [state 0]

        fn listen {} {
            const press = (e) => { if (e.key == "/") $hits = $hits + 1; };
            document.addEventListener("keydown", press);
            return () => document.removeEventListener("keydown", press);
        }

        return (<main onMount={listen}><p>Pressed: <b>{$hits}</b></p></main>)
    }
}
```

What `onMount` returns runs when the element leaves the page.

## A function for some users only

```tcl
# ui/pages/articles.lynt
namespace eval recipes::pages {
    # @Server
    # @Auth
    # @Permission("articles.publish")
    # @RateLimit(20, 60)
    proc publish_article {id:int} {
        return [jbool [::lyn::db::execute {UPDATE articles SET live = 1 WHERE id = ?} [list $id]]]
    }

    proc Articles {} {
        set message [state ""]

        fn publish {} {
            try {
                $message = publish_article(1) ? "Published" : "There is no such article";
            } catch (err) {
                $message = err.status == 401 ? "Please sign in" : err.message;
            }
        }

        return (
            <main>
                <button permission="articles.publish" onClick={publish}>Publish</button>
                <p>{$message}</p>
            </main>
        )
    }
}
```

## JSON endpoint and CSV download

```tcl
# ui/api/sales.lynt
namespace eval recipes::api {
    proc sales_rows {} {
        return [list [dict create month May total 120] [dict create month June total 95]]
    }

    # @Route("GET", "/api/sales")
    proc sales {} {
        return [::lyn::json::from_rows [sales_rows] {total}]
    }

    # @Route("GET", "/sales.csv")
    proc sales_csv {} {
        set csv "month,total\r\n"
        foreach r [sales_rows] { append csv "[dict get $r month],[dict get $r total]\r\n" }
        set res [::lyn::http::response_text $csv]
        set res [::lyn::http::set_header $res Content-Type "text/csv; charset=utf-8"]
        return [::lyn::http::set_header $res Content-Disposition {attachment; filename="sales.csv"}]
    }
}
```

## Elsewhere in the guides

- [Sign-in page](auth-and-middleware.md#signing-in)
- [Upload](uploads-and-storage.md)
- [List that updates for everyone](live.md)
- [Background job with a progress bar](queue-and-schedule.md#background-jobs)
- [Drag and drop](components.md#drag-and-drop)
- [Logging requests](auth-and-middleware.md#middleware)
