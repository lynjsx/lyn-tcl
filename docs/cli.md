# Command Line

`lynt` works on the app in the current folder, or in the one you name. Options are written `--port=3000` or `--port 3000`.

```bash
lynt new hello                       # a new app, in the layout of every Lyn port
lynt new hello --minimal             # without the sign-in and its table; --api: endpoints; --saas: with projects and settings
lynt new shop --name="Tea & Co"      # with a name of its own
lynt new shop --ext=ltcl             # with source files that end in .ltcl instead of .lynt
lynt serve hello                     # http://127.0.0.1:8080, or "port" in lyn.json. lynt dev is the same command
lynt serve hello --port=3000
lynt serve hello --admin             # with the admin console in production, too
lynt serve hello --host=0.0.0.0      # reachable from other computers
lynt serve hello --host=my-mac.local # Studio and the console answer to that name, too
lynt serve hello --no-hot            # without hot reloading
lynt check hello                     # compiles every .lynt and .ltcl file, reports what is wrong, also in lyn.json
lynt list hello --json               # pages, endpoints, server functions
lynt version
lynt help
```

A command or an option that isn't there is an error, and nothing is written. In a folder without an app a command says
`There is no lyn.json in /home/me or above: lynt new my-app makes an app`; in a folder of an app it works on that app.

`lynt new` doesn't touch a folder that has files in it. The [layout](project-structure.md) is the same in every Lyn port.

`APP_ENV=production` decides whether `serve` runs [for production](building-and-deploying.md#what-production-mode-changes). `lynt build` is
another name for `lynt check`: there is nothing to build.

## Making files

```bash
lynt make:page Prices        # ui/pages/prices.lynt
lynt make:component Price    # ui/components/Price.lynt (lynt make is the same)
lynt make:model Tea -m       # app/models/Tea.tcl, and a migration
lynt make:model Tea --fields=name:string,price:float -m
lynt make:crud Member name:string age:int   # ui/pages/members.lynt: list, search, add, change and delete, and a migration
lynt make:crud Member --public  # the same for everybody, also signed out
lynt make:crud Member --virtual # draws only the rows in view, for long lists
lynt make:migration add_tags # database/migrations/<time>_add_tags.sql
```

The files end in what [`"extension"`](project-structure.md#file-extensions) in `lyn.json` says, `lynt` or `ltcl`.

A file that is there already, with either of the two, is never overwritten: the command stops, unless you add `--force`. For a table that exists, `make:crud` takes its
columns, but not those that hold secrets or rights by their name (`password_hash`, `remember_token`, `api_key`, `role`, `is_admin`): the page has a comment that names them. With
`--fields` you get the ones you name.

**Who may open a page of `make:crud`**: people who are signed in (`# @Auth` above the page and its functions). The page of the `users` table is
for those whom the gate `admin` lets in. `--public` opens it to everybody. The command says which it is and how to get in, and the steps that
are left: `lynt migrate`, when it made the table's migration.

## Components of the UI kit

```bash
lynt ui:list                                      # components to copy
lynt ui:add DataTable                             # ui/components/DataTable.lynt
lynt ui:add --all                                 # all that aren't there yet
lynt ui:export ui/components/Price.lynt --out=price.lyn-ui.json   # one of yours, to pass on
lynt ui:install price.lyn-ui.json                 # and into another project
lynt ui:verify                                    # what Studio's Online Explorer installed: still as it was?
```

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

`lynt` ends with a code other than 0 when it can't do what you asked, `lynt check` also when it found an error, and `lynt queue:retry 12` when no
failed job has that number. `schedule:run` and `queue:work` end with 0 also when a task or a job failed: they say which on the terminal, and
[the list of failed jobs](queue-and-schedule.md) keeps the jobs. `LYN_TRACE=1` prints where an error came from. `lynt test` runs the tests of
Lyn itself.
