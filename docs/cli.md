# Command Line

`lynt` works on the app in the current folder, or in the one you name. Options are written `--port=3000` or `--port 3000`.

```bash
lynt new hello                       # a new app: layout, page, component with a server function, breakpoints in VS Code
lynt serve hello                     # http://127.0.0.1:8080. lynt dev is the same command
lynt serve hello --port=3000 --admin # with the admin console
lynt serve hello --host=0.0.0.0      # reachable from other computers
lynt serve hello --no-hot            # without hot reloading
lynt serve hello --reuse             # nothing to do when this app is served there already
lynt check hello                     # compiles every .lynt file, reports what is wrong
lynt list hello --json               # pages, endpoints, server functions
lynt version
lynt help
```

`APP_ENV=production` decides whether `serve` runs [for production](building-and-deploying.md#what-production-mode-changes). `lynt build` is
another name for `lynt check`: there is nothing to build.

If the port is taken, `serve` says so and ends with code 1, before the app starts. With `--reuse` it ends with code 0 when the server there is
the dev server of the same app, with hot reloading on. The task for [VS Code](hot-reloading.md#debug-in-vs-code) uses it.

## Making files

```bash
lynt make Price              # ui/Price.lynt
lynt make:model Tea -m       # models/Tea.tcl, and a migration
lynt make:crud Member        # ui/pages/members.lynt with list, form and server functions, and a migration
lynt make:crud Member --auth # the same for signed-in users
lynt make:migration add_tags # database/migrations/<time>_add_tags.sql
lynt ui:list                 # components to copy
lynt ui:add DataTable        # ui/components/DataTable.lynt
```

A file that is there already is never overwritten: the command stops.

## Database and background work

```bash
lynt migrate                          # runs the new files of database/migrations
lynt migrate:rollback                 # undoes the last batch
lynt migrate:status
lynt queue:work --queue=mail          # runs the jobs that wait now, then stops
lynt queue:work --max-jobs=100
lynt queue:status
lynt queue:failed
lynt queue:retry 12                   # or: all
lynt schedule:list
lynt schedule:run                     # the tasks of this minute, for cron
```

The commands for jobs and tasks source the bootstrap file first, because that is where they are registered.

## Services and editors

```bash
lynt split:plan           # server functions by their @Service
lynt service:keygen       # an Ed25519 key pair
lynt lsp                  # the language server, for editors
```

## Checking in CI

```bash
lynt check --format=github     # marks the lines in a pull request
lynt check --format=json       # for other tools
tclsh tests/shop_test.tcl      # your tests: see the guide on testing
```

`lynt` ends with a code other than 0 when something is wrong. `LYN_TRACE=1` prints where an error came from. `lynt test` runs the tests of
Lyn itself.
