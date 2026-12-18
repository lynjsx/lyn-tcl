# UI Components

`lynt ui:add` copies a component into your project, where you change it as you like.

```bash
lynt ui:list
#   DataTable (Data) — Table that sorts and filters in the browser
#   Modal (Overlay) — Button that opens a dialog; Escape closes it
#   Toast (Feedback) — Message from a shared context value
#   Badge (Display) — Short label in four tones
#   Card (Layout) — Box with a title around anything
lynt ui:add DataTable
```

| Use | |
| --- | --- |
| `<Badge tone="good">Paid</Badge>` | `neutral`, `good`, `warn` or `bad` |
| `<Card title="Orders">…</Card>` | |
| `<DataTable columns={$columns} rows={$rows} />` | `columns`: the keys to show. A click on a heading sorts, the field filters |
| `<Modal label="Help" title="How it works">…</Modal>` | The button and its dialog |
| `<Toast />` | Put it in the layout. Any component shows a text with `set toast [context "toast" ""]` and `$toast = "Saved"` |

They bring their styles along, so there is no stylesheet to add.

`lynt make:crud Member` writes a whole page: list, form, server functions and the migration.

## Writing your own

```tcl
# ui/components/pagination.lynt
namespace eval shop::components {
    # <Pagination page={$page} pages={12} onPick={n => $page = n} />
    proc Pagination {page:int pages:int onPick} {
        return (
            <nav class="pages" aria-label="Pages">
                <button type="button" disabled={$page <= 1} onClick={() => onPick($page - 1)}>Back</button>
                <span>{$page} of {$pages}</span>
                <button type="button" disabled={$page >= $pages} onClick={() => onPick($page + 1)}>Next</button>
            </nav>
        )
    }
}
```

```tcl
# ui/pages/orders.lynt
namespace eval shop::pages {
    # @Server
    proc orders_page {page:int} {
        set rows [list]
        for {set i 1} {$i <= 5} {incr i} {
            set id [expr {($page - 1) * 5 + $i}]
            lappend rows [obj id [jint $id] name [jstr "Order $id"]]
        }
        return [jarr $rows]
    }

    proc Orders {} {
        set page [state 1]
        set rows [state [orders_page 1]]

        fn pick {n} {
            $rows = orders_page(n);
            $page = n;
        }

        return (
            <main>
                <ul>{$rows.map(r => <li key={r.id}>{r.name}</li>)}</ul>
                <Pagination page={$page} pages={12} onPick={pick} />
            </main>
        )
    }
}
```

A component without a state of its own, such as this one, follows the state of its parent. A parameter such as `onPick` takes a function.
