# Getting Started

A component is a proc in a `.lynt` file that returns markup. The server renders it to HTML; the parts that react to state are compiled to a
small piece of JavaScript. Everything else of your app is ordinary Tcl.

## Requirements

```bash
# Ubuntu / Debian (macOS has Tcl and its sqlite3 package already)
sudo apt-get install -y git tcl libsqlite3-tcl curl openssl
```

- **Tcl 8.5, 8.6 or 9** with the `sqlite3` package (the source of Tcl 9 brings the package with it).
- **`curl`** for mail over SMTP, S3, OAuth and calls between services, and **`openssl`** for Ed25519 keys. Apps that use none of these need
  neither.
- **Node.js** for Lyn's own tests and for `browser_run` in [yours](testing.md#the-browser-side). Apps don't need it.

## Install

There is no package to install. Clone the repository and put its `bin` folder on your `PATH`:

```bash
git clone https://github.com/lynjsx/lyn-tcl
export PATH="$PWD/lyn-tcl/bin:$PATH"
lynt version
# lyn-tcl 0.3.1 (Tcl 8.6.13)
```

`lynt` runs with the `tclsh` that is first on your `PATH`. Tcl 9 installs its program as `tclsh9.0`: give it a link named `tclsh`, or write
`tclsh9.0 lyn-tcl/bin/lynt` in place of `lynt`.

## Make an app

```bash
lynt new hello
cd hello
lynt migrate
lynt serve
# Lyn-Tcl serving /home/me/hello
#   URL:    http://127.0.0.1:8080/
#   Studio: http://127.0.0.1:8080/_lyn/studio
#   Admin:  http://127.0.0.1:8080/_lyn/admin
```

Open http://127.0.0.1:8080, and make your account at http://127.0.0.1:8080/register: nobody has one in advance. `lynt new` prints these
steps too, with the whole path of `lynt` when it isn't on your `PATH`.

| | |
| --- | --- |
| `lynt new hello` | A home page, `/register`, `/login`, and `/dashboard` for people who are signed in |
| `lynt new hello --minimal` | The home page only, without accounts and tables |
| `lynt new hello --api` | Endpoints in `ui/api/` with a table of items |
| `lynt new hello --saas` | The first one with `/projects`, where everybody has their own, and `/settings` |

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

Two languages meet in a `.lynt` file. The lines of the proc are Tcl. Between `{` and `}` in the markup, and in `fn`, stands JavaScript, with
`$name` for your variables. `return (` … `)` is the border.

## Add a database

Write a migration, then run `lynt migrate`:

```sql
-- database/migrations/2026_01_01_120000_create_teas.sql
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

`"bootstrap": "app/boot.tcl"` in `lyn.json` names a file that is sourced once, before the first request. It is the place for gates, jobs,
mail and other Tcl files. `lynt new` writes one that reads the models in `app/models`:

```tcl
# app/boot.tcl
source -encoding utf-8 [file join [file dirname [info script]] shop.tcl]
::lyn::live::channel teas {apply {{user params} { return 1 }}}

# Called next, for what needs the app itself
namespace eval app {
    proc boot {appId rootDir} {
        ::lyn::app::use $appId [list ::lyn::middleware::security_headers_mw {frameOptions SAMEORIGIN}]
    }
}
```

```tcl
# app/shop.tcl
namespace eval shop {
    proc count_teas {} { return [dict get [lindex [::lyn::db::query {SELECT COUNT(*) AS n FROM teas}] 0] n] }
}
```

```json
{
    "name": "Tea shop",
    "bootstrap": "app/boot.tcl"
}
```

`.lynt` files call such procs by their full name: `[shop::count_teas]`. Restart the server after changing a `.tcl` file.

## Project layout

```text
hello/
  lyn.json              configuration
  .env                  secrets and settings of this machine (don't commit it)
  app/
    boot.tcl            plain Tcl that runs at the start
    models/             one file per model: lynt make:model
  database/
    migrations/         SQL files for lynt migrate
    app.sqlite          the database (don't commit it)
  public/               files served as they are: /style.css is public/style.css
  ui/
    components/         components
    pages/              one file per page
```

It is the layout of every Lyn port. [Project structure](project-structure.md) says more, also about apps in the older layout.

## Configuration: lyn.json

| Key | Default | Meaning |
| --- | --- | --- |
| `name` | none | The app's name: the title of a page that has none, and of the [Admin Console](admin.md) |
| `sources` | `{"ui": "app"}` | Folders with `.lynt` and `.ltcl` files, and the namespace that generated files get |
| `pages` | `ui/pages` | Folder whose files are pages; `false` for none |
| `components` | `ui/components` | Folder for new components: `lynt make`, `lynt ui:add`, Studio |
| `extension` | `lynt` | What new files end in: `lynt` or `ltcl`. [Both are read](project-structure.md#file-extensions) |
| `public` | `public` | Folder with static files |
| `cache` | `.lyn-cache` | Folder for what the tools keep |
| `navigation` | `spa` | `spa`: links swap the page in place. `mpa`: they load pages normally. See [Navigation](pages.md#navigation) |
| `bootstrap` | none | A Tcl file that is sourced at the start. Its procedure `::app::boot` is called next, with the app and its folder |
| `database` | `database/app.sqlite` | The SQLite file, unless `DB_DSN` names another |
| `migrations` | `database/migrations` | Folder of the [migrations](database.md#migrations) |
| `port` | `8080` | Port of `lynt serve` without `--port` |

A key that is left out has its default. A wrong value is named on the terminal, and by `lynt check`.

## Environment variables

`.env` in the app's folder is loaded first. A variable that the process already has wins over the file. Read one with
`::lyn::env::get SHOP_NAME "Tea shop"`. The file is text in UTF-8, one `NAME=value` in a line:

- `#` starts a comment at the beginning of a line, after a space, and after a closing quote. `COLOR=#fff` is a value.
- Between double or single quotes everything counts as it is, also ` #`. In double quotes `\n`, `\t`, `\"` and `\\` are a line break, a tab, a quote and
  a backslash.
- A file that is there and can't be read (a folder, a link to nothing, UTF-16) stops the app with a message.

```text
APP_ENV=development
APP_KEY=6f1c…64 hex characters…
DB_DSN=sqlite:database/app.sqlite
```

| Variable | Used for |
| --- | --- |
| `APP_ENV` | `production` (or `prod`) turns on [production mode](building-and-deploying.md#what-production-mode-changes). So does every name that isn't `development`, `dev`, `local`, `test` or `testing`, with a warning: a misspelled one must not open Studio to anybody. Without a name the app is in development |
| `APP_KEY` | Signs tokens, OAuth state and storage links. At least 32 bytes: `openssl rand -hex 32` |
| `APP_NAME` | The name of the app: the pages of `lynt new` show it, and it is the title of pages without one when `lyn.json` has no `name` |
| `DB_DSN` | The [database](database.md#which-file): `sqlite:` and a path, counted from the app's folder. Goes before `database` in `lyn.json` |
| `LYN_STUDIO_HOSTS` | More host names that [Studio](studio.md#who-gets-in) answers to, with commas |
| `LYN_ADMIN_USER`, `LYN_ADMIN_EMAIL`, `LYN_ADMIN_PASSWORD`, `LYN_ADMIN_PASSWORD_HASH` | An account for the [Admin Console](admin.md#an-account-from-the-environment) alone |
| `LYN_ADMIN_HOSTS` | Host names that the [Admin Console](admin.md#which-names-it-answers-to) answers to, with commas |
| `LYN_SERVICE_SECRET`, `LYN_SERVICE_MAP`, `LYN_SERVICE_NAME` | [Microservices](microservices.md) |
| `LYN_TRACE` | `1`: `lynt` prints the Tcl trace of an error |

## Check the code

```bash
lynt check hello
# OK: 3 source file(s) checked with 0 errors.
```

`lynt check` finds mistakes in markup, unknown variables, commands, components and props, guards that guard nothing, and code the browser
can't run.

## Next

- [Components](components.md): state, handlers, server functions
- [Pages](pages.md): URLs, layouts, navigation
- [Snippets](snippets.md): short recipes to copy
- [Building and Deploying](building-and-deploying.md)
- [Limits](limits.md)
