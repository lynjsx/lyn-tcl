# Lyn Tcl (`.lynt`)

Write a web app in Tcl: pages, the parts that react in the browser, and server functions, together in `.lynt` files. The server renders
HTML. Event handlers run in the browser, and a handler that calls a server function makes the HTTP request for you. Lyn Tcl needs Tcl 8.5,
8.6 or 9 with the `sqlite3` package.

**[Lyn Tcl on lynjsx.com](https://lynjsx.com/tcl)** · [Guides](https://lynjsx.com/tcl/docs) · [Live demos](https://lynjsx.com/tcl/demo)

Version 0.4.1 is an early release. Read [Limits](docs/limits.md) and [Security](docs/security.md#check-these-first) before you put an app
online.

Lyn Tcl belongs to the [LynJSX](https://lynjsx.com) family, with the same ideas for other languages.

## An example

```tcl
# ui/pages/index.lynt
namespace eval notes::pages {
    # @Server
    proc list_notes {} {
        return [::lyn::json::from_rows [::lyn::db::query {SELECT id, body FROM notes ORDER BY id DESC LIMIT 50}] {id}]
    }

    # @Server
    # @RateLimit(20, 60)
    proc add_note {note:string} {
        ::lyn::validator::validate [dict create note $note] {note required|max:140}
        ::lyn::db::execute {INSERT INTO notes (body) VALUES (?)} [list $note]
        ::lyn::live::publish notes
        return [list_notes]
    }

    proc Notes {} {
        Page::title "Notes"
        set notes [live notes [list_notes] list_notes]
        set draft [state ""]
        set error [state ""]

        fn add {e} {
            e.preventDefault();
            try {
                $notes = add_note($draft);
                $draft = "";
                $error = "";
            } catch (err) {
                $error = err.message;
            }
        }

        return (
            <main>
                <h1>Notes</h1>
                <form onSubmit={add}>
                    <input name="note" value={$draft} onInput={e => $draft = e.target.value} />
                    <button>Add</button>
                </form>
                <p class="error">{$error}</p>
                <ul>{$notes.map(n => <li key={n.id}>{n.body}</li>)}</ul>
                <DeliveryQuote />
            </main>
        )
    }
}
```

```tcl
# ui/components/delivery_quote.lynt
namespace eval notes::components {
    # @Server
    proc quote_delivery {items:int} {
        if {$items >= 5} { return "Free delivery in 2 days" }
        return "Delivery in 2 days for \$4"
    }

    proc DeliveryQuote {} {
        set items [state 1]
        set answer [state ""]

        if {$answer ne ""} {
            return (<p>{$answer} <button onClick={() => $answer = ""}>Change</button></p>)
        }

        return (
            <p>
                {$items} items
                <button onClick={() => $items = $items + 1}>More</button>
                <button onClick={() => $answer = quote_delivery($items)}>Ask</button>
            </p>
        )
    }
}
```

```tcl
# app/boot.tcl
::lyn::db::execute {CREATE TABLE IF NOT EXISTS notes (id INTEGER PRIMARY KEY, body TEXT NOT NULL)}
::lyn::live::channel notes {apply {{user params} { return 1 }}}
```

`lyn.json`:

```json
{ "bootstrap": "app/boot.tcl", "database": "database/notes.sqlite" }
```

- The procs marked `# @Server` run on the server. Handlers call them as if they were local, without `await`.
- `if {$answer ne ""}` follows the state in the browser.
- `[live …]` asks again when something is published on `notes`, so a note added in one window shows up in the others.
- The page works as HTML before any script runs.

## Quickstart

```bash
# Ubuntu / Debian (macOS has Tcl and its sqlite3 package already)
sudo apt-get install -y git tcl libsqlite3-tcl curl openssl
```

```bash
git clone https://github.com/lynjsx/lyn-tcl
export PATH="$PWD/lyn-tcl/bin:$PATH"
lynt new hello
cd hello
lynt migrate
lynt serve
```

Open http://127.0.0.1:8080, and make your account at http://127.0.0.1:8080/register. http://127.0.0.1:8080/_lyn/studio is Studio,
http://127.0.0.1:8080/_lyn/admin the Admin Console. `lynt new` also takes `--minimal`, `--api` and `--saas`, and `--ext=ltcl` for files
that end in `.ltcl`: [Getting Started](docs/getting-started.md) goes on from here.

To look at one of the example apps:

```bash
cd ..
lynt serve lyn-tcl/examples/kanban --port=8764
```

| Example | | Sign in |
| --- | --- | --- |
| [`examples/site`](examples/site) | A small tea shop: pages, a layout, a cart | |
| [`examples/kanban`](examples/kanban) | A project board with SQLite, drag and drop, uploads, jobs | `maya@sprintflow.io` / `demo1234` |
| [`examples/roster`](examples/roster) | Shift planning for a hospital | `elena@shiftgrid.io` / `demo1234` |
| [`examples/coop`](examples/coop) | A portal for a cooperative: members, loans, a shop | `elena@coop.local` / `coop1234` |

## What is in it

| Part | | Guide |
| --- | --- | --- |
| Components | `[state]`, `if` that follows it, derived values, `[context]`, drag and drop. Only what markup reads goes to the browser | [Components](docs/components.md) |
| Pages | Files as URLs, parameters, nested layouts, titles, 404 | [Pages](docs/pages.md) |
| Server functions | Called from handlers, with checked arguments, `@Auth`, `@Permission` and `@RateLimit` | [Components](docs/components.md#server-functions) |
| Endpoints | `@Route`, uploads, validation, CORS | [Endpoints](docs/endpoints.md) |
| Database | SQLite: queries, transactions, migrations, models | [Database](docs/database.md) |
| Auth | Passwords, sessions, tokens, OAuth, roles and permissions in markup: `<button permission="tasks.delete">` | [Auth](docs/auth-and-middleware.md) |
| Live updates | `[live]` with channels that are closed until you open them | [Live Updates](docs/live.md) |
| Background work | Jobs with progress, a cron-like schedule | [Jobs](docs/queue-and-schedule.md) |
| Storage, mail, cache | Local disk and S3, SMTP, memory and Redis | [Storage](docs/uploads-and-storage.md), [Mail](docs/mail.md), [Cache](docs/cache.md) |
| Admin Console | `/_lyn/admin`: procs marked `@Admin` or named for it, roles, groups and permissions | [Admin Console](docs/admin.md) |
| Tools | One [project layout](docs/project-structure.md) for every Lyn framework, a test client, a language server, Studio, hot reloading | [Testing](docs/testing.md), [Editors](docs/editors.md), [Studio](docs/studio.md), [Deploying](docs/building-and-deploying.md) |

All guides: [docs/README.md](docs/README.md). For AI assistants there is [llms.txt](llms.txt).

## Working on Lyn Tcl

```bash
bin/lynt test                     # needs Node.js, curl and openssl; also runs the code in the guides
npm ci --ignore-scripts           # jsdom, for the tests of the pages; without it they use the small DOM only
npm run build                     # only after changing runtime/
```

Report security problems as described in [SECURITY.md](SECURITY.md). Lyn Tcl is under the license in [LICENSE](LICENSE).
