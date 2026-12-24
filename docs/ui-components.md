# UI Components

`lynt ui:add` copies a component into your project, where you change it as you like.

```bash
lynt ui:list
#   DataTable (Data) — Table with search, sorting, a page size, page buttons and rows to pick
#   Pagination (Navigation) — Page numbers with gaps, Prev and Next, as links that work without JavaScript
#   VirtualList (Data) — List that draws only the rows in view, for 10,000 and more
#   CrudPanel (CRUD) — List with a form to add, change and delete, in the browser's memory
#   Modal (Overlay) — Button that opens a dialog; Escape closes it
#   Toast (Feedback) — Message from a shared context value
#   Badge (Display) — Short label in four tones
#   Card (Layout) — Box with a title around anything
lynt ui:add DataTable
```

Studio's [UI & Generator](studio.md#the-ui-kit-and-the-online-explorer) tab adds the same with a click, and components that others share on GitHub.

| Use | |
| --- | --- |
| `<Badge tone="good">Paid</Badge>` | `neutral`, `good`, `warn` or `bad` |
| `<Card title="Orders">…</Card>` | |
| `<DataTable columns={$columns} rows={$rows} />` | `columns`: the keys to show, or objects with `key` and `label`. Also `per_page={25}`, and `onPick={picked => …}` for the rows that are ticked |
| `<Pagination page={$page} last_page={$last} total={$total} />` | Links to `?page=2`; `base_url="/posts?page="` for another address |
| `<VirtualList columns={$columns} rows={$rows} height={400} />` | `columns`: objects with `key` and `label`. Each row has an `id` |
| `<CrudPanel title="Members" columns={$columns} />` | For a first version: nothing is saved. `lynt make:crud` writes one that is |
| `<Modal label="Help" title="How it works">…</Modal>` | The button and its dialog |
| `<Toast />` | Put it in the layout. Any component shows a text with `set toast [context "toast" ""]` and `$toast = "Saved"` |

They bring their styles along, so there is no stylesheet to add.

`lynt make:crud Member` writes a whole page: list, form, server functions and the migration. It is for people who are signed in; `--public` opens it to everybody.

## Writing your own

```tcl
# ui/components/pager.lynt
namespace eval shop::components {
    # <Pager page={$page} pages={12} onPick={n => $page = n} />
    proc Pager {page:int pages:int onPick} {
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
                <Pager page={$page} pages={12} onPick={pick} />
            </main>
        )
    }
}
```

A component without a state of its own, such as this one, follows the state of its parent. A parameter such as `onPick` takes a function.
