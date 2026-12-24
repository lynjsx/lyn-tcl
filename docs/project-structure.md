# Project structure and lyn.json

Every Lyn port (PHP, Go, Python, Ruby, and the rest) uses the same project layout and the same `lyn.json`
keys, so a Lyn app looks the same whatever language runs it. This page is the same in every port; only the
code-entry file and the namespace syntax change. In lyn-tcl the code entry is `app/boot.tcl`, and the
source folder has a Tcl namespace (`app`).

## The layout

`lynt new my-app` creates:

```text
my-app/
├── lyn.json              the project's settings (below)
├── .env                  APP_ENV, APP_KEY (random), APP_NAME, DB settings; never committed
├── .gitignore            .env, the cache, database/*.sqlite
├── ui/
│   ├── pages/            pages: ui/pages/index.lynt is /, ui/pages/layout.lynt wraps them
│   └── components/       components the pages use
├── public/               static files (images, CSS, favicon), served as they are
├── database/
│   ├── app.sqlite        the default SQLite database (created on first use, gitignored)
│   └── migrations/       migrations, run in file-name order
├── app/                  server code in Tcl, with the bootstrap (lyn-tcl: app/boot.tcl)
└── tests/                optional
```

lyn-tcl also writes `app/models/`, where `lynt make:model` puts models; the bootstrap reads every file in it.

Other folders under `ui/` are yours: `ui/api/` for JSON endpoints, `ui/billing/` for a team's feature. Every
`.lynt` and `.ltcl` file under a source folder belongs to the project.

## File extensions

A source file ends in `.lynt` or in `.ltcl`: `Card.lynt` and `Card.ltcl` are the same kind of file. Use the one you
like, or both in one project; components, pages, layouts and hot reloading work across them. To switch, rename the
files: nothing in them changes, and addresses stay the same (`ui/pages/about.ltcl` is still `/about`).

`"extension"` in lyn.json says which one the generators write (`lynt make`, `lynt make:crud`, `lynt ui:add`, Studio's
UI kit). `lynt new my-app --ext=ltcl` starts an app with it. A component can't be in two files, so having both
`Card.lynt` and `Card.ltcl` declare `Card` is an error that names both files; the generators replace or refuse the
file that is there, whichever extension it has.

Every Lyn port has two extensions: its own `.lyn…` one, and `l` with the language's (`.lpy`, `.lrs`, `.lgo`).

## lyn.json

```json
{
    "name": "My app",
    "sources": { "ui": "app" },
    "pages": "ui/pages",
    "components": "ui/components",
    "extension": "lynt",
    "public": "public",
    "cache": ".lyn-cache",
    "navigation": "spa",
    "bootstrap": "app/boot.tcl",
    "database": "database/app.sqlite",
    "migrations": "database/migrations",
    "port": 8080
}
```

Every key may be left out; the default is used then. `lynt new` writes them all so they are easy to find and
change. Paths are relative to the folder lyn.json is in (absolute paths work too).

A key with a wrong value is named once on the command line and its default is used: the other keys still count.
`lynt check` fails until it is right. Only a wrong `sources` or `bootstrap` stops the app: without its bootstrap
it would run without its sign-in and access rules. Keys Lyn doesn't know are ignored.

| Key | Meaning | Default |
| --- | --- | --- |
| `name` | The app's name: the Admin Console's title (`<name> Admin`) | none (`Lyn Admin`) |
| `sources` | The source folders and the namespace each one maps to. A list (`["src"]`) gives folders without a namespace of their own. The generators and `ui:add` use it: with `{"ui": "shop"}` a component in `ui/components` is written into `namespace eval shop::components` | `{"ui": "app"}` |
| `pages` | The pages folder; `false` for none (`# @Route` endpoints still work) | `ui/pages` |
| `components` | The components folder: where `lynt ui:add`, Studio's UI kit and the generators put components | `ui/components` |
| `extension` | What the generators name source files: `"lynt"` or `"ltcl"`. Files of both are always read | `"lynt"` |
| `public` | Static files, served as they are (never dotfiles) | `public` |
| `cache` | The cache of the project's tools, such as what the Online Explorer has read | `.lyn-cache` |
| `navigation` | `"spa"`: links load the next page in the background and keep shared layouts alive; `"mpa"`: every link loads a whole page | `"spa"` |
| `bootstrap` | The code every entry point runs first: models, gates, jobs, channels, middlewares | none |
| `database` | The SQLite database, unless `DB_DSN` names another. Opened on the first query | `database/app.sqlite` |
| `migrations` | The migrations folder: `lynt migrate`, `lynt make:migration`, Studio's Migrations tab | `database/migrations` |
| `port` | The port `lynt serve` listens on unless `--port` is given | `8080` |

lyn-tcl: `"ssr"` is accepted as another name for `"mpa"`. `.env`'s `DB_DSN` (`lynt new` writes one) goes before
`database`: another SQLite file is a change of that line. A database that isn't there yet is made when the app first uses it.

## The bootstrap: app/boot.tcl

The file is sourced once, before the first request and before the jobs, tasks and migrations of the command line. When it has
a procedure `::app::boot`, that is called next, with the app and its folder:

```tcl
# app/boot.tcl
namespace eval app {
    proc boot {appId rootDir} {
        foreach file [lsort [glob -nocomplain -directory [file join $rootDir app models] *.tcl]] {
            uplevel #0 [list source -encoding utf-8 $file]
        }
        ::lyn::app::enable_admin $appId {title "Tea shop"}
    }
}
```

What needs no app can stand outside the procedure. See [Getting Started](getting-started.md#plain-tcl-the-bootstrap-file).

## Folder names and case

The standard folders are lowercase: `ui/pages`, `ui/components`. A port may keep another case only where its
language has a hard rule that requires it.

**lyn-tcl has no such rule.** Lyn reads its source files itself, and Tcl's namespaces are only names: they needn't
follow the folder. The generators write them in lowercase, `namespace eval app::pages` in `ui/pages` and
`namespace eval app::components` in `ui/components`. Page files are lowercase, because their name is the address
(`ui/pages/about.lynt` is `/about`); component files keep their component's name (`ui/components/Counter.lynt`).

## Compatibility

Projects made before this layout keep working unchanged:

- lyn-tcl: `"bootstrap": "bootstrap.tcl"` next to lyn.json and the key `boot`, which named the procedure to call, still work.
  Each prints one line on the terminal that names the new place:
  `lyn.json: the bootstrap file now goes in app/: "bootstrap": "app/boot.tcl"`. Every other key means what it meant.
- Other ports read their old keys and folders too (for example COBOL's `src/`, Lua's `sourceDir`, Java's and
  OCaml's `title`, `data/`, `storage/`) and print one line naming the new key or folder, such as
  `lyn.json: "title" is now "name"`.

`lynt new` only writes the standard layout.

## What `lynt new` writes

Every preset writes `lyn.json` with every key above, `.env` with a random `APP_KEY` (readable by you only), `.gitignore`, `app/boot.tcl`,
and the folders above (empty ones get a `.gitkeep`).

| Preset | `ui/` | Other |
| --- | --- | --- |
| (default) | layout, home, `/login`, `/register`, `/dashboard`, `<Counter>` | a `users` table, the `admin` gate |
| `--minimal` | layout, home, `<Counter>` | no table |
| `--api` | `ui/api/health.lynt`, `ui/api/items.lynt`, a home page | an `items` table |
| `--saas` | the default ones, `/projects`, `/settings` | `users` and `projects` tables: everybody sees and changes their own projects only |

`lynt migrate` makes the tables. No account is made in advance.

The app's name comes from its folder: `lynt new my-shop` names it "My Shop" in `lyn.json` and `.env`. `--name="Tea & Co"` gives
another. A folder that has files in it already is refused, and nothing in it changes.

## Upgrading an existing project

Nothing has to change. To use the standard layout:

1. Move the bootstrap: `mkdir -p app && git mv bootstrap.tcl app/boot.tcl`, with the Tcl files that it sources, and set
   `"bootstrap": "app/boot.tcl"`. `[file dirname [info script]]` in it is now the folder `app`; a path to a file outside of it starts
   with `[file dirname [file dirname [file normalize [info script]]]]`, or with `$rootDir` in `::app::boot`.
2. Name the procedure from `"boot"` `::app::boot`, and remove the key.
3. Add the keys you want: `name`, `components`, `database`, `migrations`, `port`.
4. `"navigation": "ssr"` may become `"mpa"`; both work.

What else changed for existing apps is in [Upgrading](upgrading.md).
