# Lyn Studio

`lynt serve` has development tools at `/_lyn/studio`. They look and work as in every other Lyn port:

| Tab | Shows |
| --- | --- |
| Overview | Counts of components, pages, endpoints, functions and tables, the last compile, the cache (its keys, not the values), and `.env` |
| Routes & RPC | Pages, endpoints and server functions with their parameters and guards; call a function and see the answer; the [microservices](microservices.md) that this app knows |
| Components | [The component graph](#components-the-component-graph): props, what renders what, who reads or writes each context |
| Auth & Middleware | Who is signed in, sign in as somebody else without a password, the middlewares, which routes are guarded |
| Database | Tables and their rows, SQL, migrations, and the jobs: waiting and failed ones, run, try again, remove |
| UI & Generator | [Components to add](#the-ui-kit-and-the-online-explorer), a generator of pages for a table, bundles to pass on |
| Activity | [What the app does when nobody looks](#activity): live channels and events, schedules, sent mail |
| Profiler | The last 80 requests: status, time, SQL statements, errors |
| Diagnostics | What `lynt check` says |

- **SQL** runs one statement that only reads, in a connection that can't write. Tick **Allow write queries** for others; a transaction that they begin and don't end is rolled back. It shows the first
  200 rows.
- **Several databases**: with more than one [connection](database.md#more-than-one-database) a menu chooses the one that tables, SQL and
  migrations work on. Rows are counted only in the default one. A file that can't be opened says why, and the others go on working.
- **`.env`**: values of names such as `APP_KEY` or `DB_PASSWORD` come without their middle (`sk_l••••••••3f9a`). **Unmask** and **Copy** fetch
  the whole value, and only of what `.env` set.
- **Sign in as** is an account of your users table, and **Stop** brings your own session back. When a `-sessionUserResolver` doesn't follow
  the session, Studio says so instead.
- **Secrets in messages**: errors that Studio and the Admin Console show come without the passwords of addresses (`redis://••••••••@cache`) and
  without the values of secret settings. The profiler hides values that a statement stores in, or compares with, a column such as `password` or
  `api_token`. What it can't read with certainty it hides whole.

## Who gets in

Only you, at this computer:

- The request comes from this computer, and says of nobody else that it was made for them. Tunnels and proxies (ngrok, cloudflared, nginx with
  the lines below) connect from `127.0.0.1` for visitors anywhere, but pass on whose request it is in `X-Forwarded-For` and similar headers.
- It asks for `localhost`, `*.localhost`, an IP address, or a name in `LYN_STUDIO_HOSTS` (with commas, in `.env`). Any other name could belong
  to a page of another site that points it at your computer. `lynt serve --host=my-mac.local` allows its own name.
- It isn't from a page of another site. What changes something is a `POST` with the header `X-Lyn-Studio: 1`.

In production Studio doesn't exist: `::lyn::app::enable_studio` is an error there. An app that starts its own server can let others in on a test
site, `::lyn::app::enable_studio $appId {guard ::app::may_use_studio allowedHosts {test.example.com}}`: the command gets the request, and only
`1` and `true` let in.

**What passes on no address opens Studio to everyone it lets in**, because nothing tells its visitors from you. Never put these in front of a
development server that others can reach:

- Raw TCP forwards: `ssh -R`, `ngrok tcp`, a port that a router forwards.
- A proxy that isn't set to pass the address on. nginx with only `proxy_pass` is one.

A proxy on your own computer needs these lines. Apache passes the address on by itself; add `ProxyPreserveHost On`.

```text
proxy_set_header Host $host;
proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
```

To use Studio on another machine, bring its port to yours and open `http://localhost:8080/_lyn/studio`:

```bash
ssh -L 8080:127.0.0.1:8080 me@dev.example.com
```

## The UI kit and the Online Explorer

**UI kit** has the components of [`lynt ui:list`](ui-components.md), a generator that makes a page with list, form, search and import for a
table or a list of fields, and an export of your own components as one file.

The **Online Explorer** lists what others share in a GitHub repository, `lynjsx/tcl-components` unless you name another. You see the source,
the notes and a demo before you add one.

- What you look at is what you get: a listing is of one commit, and installing takes the file of that commit.
- `lyn-ui.lock.json` in your project says where each file came from, with its SHA-256. Commit it. Installing the same commit again must give
  the same file, or nothing is written. `lynt ui:verify` lists the files that were edited or deleted since.
- **A demo is somebody else's code.** It runs in a process of its own that the system confines, `sandbox-exec` on macOS and bubblewrap on Linux
  (`apt install bubblewrap`), and there in a safe interpreter of Tcl. It gets no file of yours, no `.env`, no database, no network and no other
  program; ten seconds, 1 GB of memory and 5 MB of output at most. The page is shown in a frame that can't reach the one around it. **Without
  such a program, and on Windows, demos don't run**, and Studio says why; source and notes still show. On Ubuntu 24.04 and later the system
  itself may refuse bubblewrap (`kernel.apparmor_restrict_unprivileged_userns`): the message is the program's own.
- What you add to your project is code of somebody else too, and nothing confines it there: read it first.
- GitHub allows 60 questions in an hour to those who don't sign in. A list is kept in `.lyn-cache` for five minutes; **Refresh** asks again.

## Activity

- **Live Hub**: the channels that `::lyn::live::channel` opened, those of recent events, and the last 50 events with the start of what they
  carry. **Send** publishes one, as `::lyn::live::publish` does. Pages ask for news and keep no connection, so nobody can say how many listen.
- **Schedules**: the tasks of `::lyn::schedule::call` with their next time, how the last run went, and why one never runs. **Run now** runs
  one, due or not, in a process of its own (`lynt schedule:run`): nobody is signed in there, and a task that calls `exit` doesn't stop the
  server. A second click while it runs is refused. Studio waits 3 seconds, and all other visitors with it; a longer task goes on, and the page
  says so. A task that your `boot.tcl` registers only in the server can't be run. `lynt serve` runs no due tasks by itself.
- **Sent Mail**: what [`::lyn::mailer`](mail.md) sent, also from `lynt queue:work`: sent, failed with the reason, or logged. Links in a mail
  can't be clicked there; copy them.

**What is kept for this.** The last 50 mails (8 MB in all, 256 KB of each text) for a day, and each task's last run, in `.lyn-cache/studio`,
which only your user can read. Nothing is kept in production, in tests (`APP_ENV=test`), by programs other than the server and `lynt`, with
Studio off, or on a computer where nobody started the server or opened Studio in the last 24 hours. When something can't be kept, the mail goes
out and the task runs all the same.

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
    `app/boot.tcl`). `[context "plan" ...]` starts with that value, so a component with that context reads it too.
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
curl -H 'X-Lyn-Studio: 1' -H 'Content-Type: application/json' -X POST -d '{"all":true}' http://127.0.0.1:8080/_lyn/studio/api/queue/retry
```

Every Lyn port answers in the same shapes: [the whole contract](studio-api.md#2-studio). `GET …/api/overview` lists what this port has, as `features`. There are no
workflows and no traces in Lyn Tcl, so their tabs are missing and their actions answer 404.

## The console of your app

Studio is for the app's code. For its data, with accounts that may come in on a server, there is the [Admin Console](admin.md).
