# Getting Started

A component is a proc in a `.lynt` file that returns markup. The server renders it to HTML; the parts that react to state are compiled to a
small piece of JavaScript. Everything else of your app is ordinary Tcl.

## Requirements

- **Tcl 8.5 or 8.6** with the `sqlite3` package (`apt install tcl libsqlite3-tcl` on Debian and Ubuntu; macOS has both).
- **`curl`** for mail over SMTP, S3, OAuth and calls between services, and **`openssl`** for Ed25519 keys. Apps that use none of these need
  neither.
- **Node.js** for Lyn's own tests and for `browser_run` in [yours](testing.md#the-browser-side). Apps don't need it.

## Install

There is no package to install. Clone the repository and put its `bin` folder on your `PATH`:

```bash
git clone https://github.com/lynjsx/lyn-tcl
export PATH="$PWD/lyn-tcl/bin:$PATH"
lynt version
# lyn-tcl 0.1.3 (Tcl 8.6.13)
```

`lynt` runs with the `tclsh` that is first on your `PATH`.

## Make an app

```bash
lynt new hello
lynt serve hello
# Lyn-Tcl serving /home/me/hello
#   URL:    http://127.0.0.1:8080/
#   Studio: http://127.0.0.1:8080/_lyn/studio
```

## The first page

`ui/pages/index.lynt` is the page `/`. Replace it with this one:

```tcl
# ui/pages/index.lynt
namespace eval app::pages {
    # @Server
    proc greet {name:string} {
        if {[string trim $name] eq ""} { return "Hello from the server" }
        return "Hello, [string trim $name]"
    }

    proc Home {} {
        Page::title "Hello"
        set name [state ""]
        set reply [state ""]
        set count [state 0]

        return (
            <main>
                <h1>Hello</h1>
                <p>Clicked <b>{$count}</b></p>
                <button onClick={() => $count = $count + 1}>Add one</button>

                <input name="who" value={$name} onInput={e => $name = e.target.value} placeholder="Your name" />
                <button onClick={() => $reply = greet($name)}>Greet</button>
                <p>{$reply}</p>
            </main>
        )
    }
}
```

Save it, and the open page shows it. What happens here:

- `Home` starts with a capital and returns markup, so it is a **component**. The component of a file in `ui/pages` is the page.
- `[state 0]` makes a value that lives in the browser. Assigning to it in an event handler updates the markup that uses it.
- `greet` has `# @Server`: a handler that calls it makes an HTTP request (`POST /_lyn/rpc`) and waits for the answer. There is no `await` to
  write.
- `Add one` makes no request at all.

In VS Code you can stop at breakpoints in the handlers: see [Debug in VS Code](hot-reloading.md#debug-in-vs-code).

Two languages meet in a `.lynt` file. The lines of the proc are Tcl. Between `{` and `}` in the markup, and in `fn`, stands JavaScript, with
`$name` for your variables. `return (` … `)` is the border.

## Add a database

Write a migration, then run `lynt migrate hello`:

```sql
-- database/migrations/20260101_120000_create_teas.sql
-- UP
CREATE TABLE teas (id INTEGER PRIMARY KEY, name TEXT NOT NULL);
INSERT INTO teas (name) VALUES ('Assam'), ('Sencha');

-- DOWN
DROP TABLE teas;
```

```tcl
# ui/pages/teas.lynt
namespace eval app::pages {
    proc all_teas {} {
        return [::lyn::json::from_rows [::lyn::db::query {SELECT id, name FROM teas ORDER BY name}] {id}]
    }

    proc Teas {} {
        set teas [all_teas]
        return (<ul>{$teas.map(t => <li key={t.id}>{t.name}</li>)}</ul>)
    }
}
```

A Tcl value has no type, and markup needs to know a list from a text. `::lyn::json::from_rows` makes a list of objects out of rows; `{id}`
names the columns that are whole numbers. See [Values for markup](components.md#values-for-markup).

## Plain Tcl: the bootstrap file

`"bootstrap": "bootstrap.tcl"` in `lyn.json` names a file that is sourced once, before the first request. It is the place for gates, jobs,
mail and other Tcl files:

```tcl
# bootstrap.tcl
source [file join [file dirname [info script]] shop.tcl]
::lyn::live::channel teas {apply {{user params} { return 1 }}}
```

```tcl
# shop.tcl
namespace eval shop {
    proc count_teas {} { return [dict get [lindex [::lyn::db::query {SELECT COUNT(*) AS n FROM teas}] 0] n] }
}
```

```json
{
  "sources": { "ui": "App" },
  "pages": "ui/pages",
  "public": "public",
  "navigation": "spa",
  "bootstrap": "bootstrap.tcl"
}
```

`.lynt` files call such procs by their full name: `[shop::count_teas]`. Restart the server after changing a `.tcl` file.

## Project layout

```text
hello/
  lyn.json              configuration
  .env                  secrets and settings of this machine (don't commit it)
  bootstrap.tcl         optional: plain Tcl that runs at the start
  database/
    migrations/         SQL files for lynt migrate
    app.sqlite          the database (don't commit it)
  public/               files served as they are: /app.css is public/app.css
  ui/
    components/         components
    pages/              one file per page
```

## Configuration: lyn.json

| Key | Default | Meaning |
| --- | --- | --- |
| `sources` | `{"ui": "App"}` | Folders with `.lynt` files. The names behind them are for other tools of the family |
| `pages` | `ui/pages` | Folder whose files are pages |
| `public` | `public` | Folder with static files |
| `cache` | `.lyn-cache` | A folder that the search for `.tcl` files leaves out |
| `navigation` | `spa` | `spa`: links swap the page in place. `ssr`: they load pages normally. See [Navigation](pages.md#navigation) |
| `bootstrap` | none | A Tcl file that is sourced at the start |
| `boot` | none | A proc that is called after it with two arguments: the app and its folder |

## Environment variables

`.env` in the app's folder is loaded first. A variable that the process already has wins over the file. Read one with
`::lyn::env::get SHOP_NAME "Tea shop"`.

```text
APP_ENV=development
APP_KEY=6f1c…64 hex characters…
DB_DSN=sqlite:database/app.sqlite
```

| Variable | Used for |
| --- | --- |
| `APP_ENV` | `production` turns on [production mode](building-and-deploying.md#what-production-mode-changes) |
| `APP_KEY` | Signs tokens, OAuth state and storage links. At least 32 bytes: `openssl rand -hex 32` |
| `DB_DSN` | The [database](database.md): `sqlite:` and a path, counted from the app's folder |
| `LYN_STUDIO_HOSTS` | More host names that the development tools answer to, with commas |
| `LYN_SERVICE_SECRET`, `LYN_SERVICE_MAP`, `LYN_SERVICE_NAME` | [Microservices](microservices.md) |
| `LYN_TRACE` | `1`: `lynt` prints the Tcl trace of an error |

## Check the code

```bash
lynt check hello
# OK: 3 .lynt file(s) checked with 0 errors.
```

`lynt check` finds mistakes in markup, unknown variables, commands, components and props, guards that guard nothing, and code the browser
can't run.

## Next

- [Components](components.md): state, handlers, server functions
- [Pages](pages.md): URLs, layouts, navigation
- [Snippets](snippets.md): short recipes to copy
- [Building and Deploying](building-and-deploying.md)
- [Limits](limits.md)
