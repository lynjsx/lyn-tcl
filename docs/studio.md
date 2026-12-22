# Lyn Studio

`lynt serve` has development tools at `/_lyn/studio`:

| Screen | Shows |
| --- | --- |
| Overview | Counts of pages, endpoints and functions, and the state of the app |
| Routes | Pages, endpoints, server functions, services and middlewares |
| Components | The component graph: props, what renders what, pages and layouts, who reads or writes each context |
| Database | Tables and their rows, SQL, migrations |
| Jobs | Waiting and failed ones: run, try again, remove |
| Profiler | The last 100 requests: status, time, SQL statements, errors |
| Sign in as | Take on an account without its password |
| UI kit | Add components and pages to the project |

It answers only this computer, under the name `localhost` or an address, and neither a page of another site nor visitors of a tunnel or
proxy, with the [exceptions that Lyn can't detect](security.md#your-development-server). Another name that you use for this computer goes
into `LYN_STUDIO_HOSTS`. In production it doesn't exist.

## Components: the component graph

The **Components** tab draws the app as boxes and arrows, in columns from the pages to what they render. It is made from the
compiler's own reading of the `.lynt` files; nothing runs.

- Every component: pages (with their address; the page for what isn't found shows as `/*`), layouts (the `layout.lynt` of a
  folder under `ui/pages`) and components. A component with `# @Route("/...")` is a page too.
- **Renders**: an arrow from a component to each component that it uses, with the props that it passes (`title, count, children`).
  Tags inside `{...}` count too, like a `<Badge />` in `{$teas.map(t => <Badge text={t} />)}`. `key` and `permission` are left out:
  Lyn reads them, the component doesn't get them. A tag that is no component of the project has no arrow. A layout's dashed arrow
  points to the pages that it wraps.
- **Props**: the parameters of the proc in order, with the type and the default as written: `{count:int 0}` has the type `int` and
  the default `0`, `{tags:array {[]}}` the default `{[]}`. A parameter without a default is required.
- **Contexts**, as round boxes:
  - `client:cart`, shared state: `set cart [context "cart" [jarr {}]]`. A component *writes* it when a handler or a `fn` assigns
    to the variable (`$cart = [...$cart, $sku]`, `$count++`); otherwise it reads it.
  - `server:plan`, a value of the request on the server: `::lyn::context::set_val plan ...` writes it, `::lyn::context::get` and
    `::lyn::context::has` read it, in a `.lynt` proc or in a Tcl file of the project (then the file is the writer, like
    `bootstrap.tcl`). `[context "plan" ...]` starts with that value, so a component with that context reads it too.
- Click a box for its details: the props, what it renders and with which props, who renders it (and a required prop that they leave
  out), the layouts around it and its contexts. Clicking a context lists who writes and who reads it.
- The list on the left filters by name, address or file; scroll to zoom and drag to move. Components that nothing renders, and
  files that can't be read (with the line and the message), are listed when nothing is selected. The rest of the graph is drawn
  all the same.

`GET /_lyn/studio/api/graph` answers the same as JSON:

```text
{ components: [{ id, name, file, line, kind, route, layouts,
                 props: [{ name, type, required, default }],
                 renders: [{ component, tag, props, line }],
                 contexts: [{ id, key, kind, access, variable? }] }],
  contexts:   [{ id, key, kind, default, readers, writers }],
  problems:   [{ file, line, message }] }
```

A component's `id` is its name, which is one in the whole app (namespaces don't count). `kind` is `page`, `layout` or `component`;
a context's `kind` is `client` or `server` and its `id` is `kind:key`. Every Lyn port answers in this shape and draws it with the
same view, `resources/ui/studio-graph.js`; `::lyn::graph::build $project` gives it in Tcl.

## The API

Its screens are made from a JSON API at `/_lyn/studio/api/`:

```bash
curl http://127.0.0.1:8080/_lyn/studio/api/routes
curl -H 'X-Lyn-Studio: 1' -H 'Content-Type: application/json' -X POST -d '{"id":"all"}' http://127.0.0.1:8080/_lyn/studio/api/queue/retry
```
