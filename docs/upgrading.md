# Upgrading

## From 0.4.0 to 0.4.1

- **A value that the server's part of a condition refuses** [isn't sent to the browser](components.md#what-goes-to-the-browser) any more:
  `{$may && $open ? $code : ""}` had `$code` in the page's source also when `$may` was false. The same for properties that nothing on the page
  reads. If a script of your own reads the JSON of a component from the page, give it the value another way.
  Look for such places in your app: what stood there may have been read.
- What only another address shows (`{Page::path() == "/staff" ? $phone : ""}`, or an `if` with the address and a `return`) is still sent on every
  page, because the browser decides it when it follows a link. Give the value only there:
  `set phone ""; if {[Page::path] eq "/staff"} { set phone $number }`.

## From 0.3 to 0.4

- **New pages of `lynt make:crud`** are for people who are signed in, and the page of the `users` table is for those whom the gate `admin` lets
  in. They were open to everybody without `--auth`. Add `--public` for that. Pages that are there stay as they are.
- `make:crud` for a table such as `log_entries` writes `/log-entries` (it was `/log_entries`), and refuses a type it doesn't know (it was
  text). While a migration that makes the table waits, a second one is refused.
- **New migrations** are called `2026_12_24_101500_…`, as in the other ports, instead of `20261224_101500_…`. Files that are there keep their
  names, and new ones run after them.
- **A folder without an app** is an error for every command. `lynt check` said "0 errors", and `lynt serve nowhere` made the folder. An app
  without a `lyn.json` still works when it has `ui/` or `app/boot.tcl`. In a folder of an app, commands work on that app.
- **A page without a title** has the app's name (lyn.json's `name`, `APP_NAME`, or the folder's). It was "Lyn-Tcl App".
- New apps have `public/style.css` instead of `public/app.css`, and `dist/` and `build/` in `.gitignore`.
- Studio's list of mails deletes only the files that Lyn wrote. It deleted every old `.json` and `.tmp` file in its folder.

## 0.3.0

An app from before starts as it is, unless it has one of the mistakes that are [errors now](#what-is-an-error-now). `lyn.json` and the folders are now [the same in every Lyn port](project-structure.md); where yours has an
old name, `lynt` says once what the new one is.

| Before | Now |
| --- | --- |
| `"bootstrap": "bootstrap.tcl"` | `"bootstrap": "app/boot.tcl"` |
| `"boot": "::shop::start"` | A procedure `::app::boot`, without a key |
| `"navigation": "ssr"` | `"navigation": "mpa"` |
| `models/` | `app/models/`, where `lynt make:model` writes |

All of the left side goes on working. [Upgrading an existing project](project-structure.md#upgrading-an-existing-project) has the steps.

- **`lyn.json`:** a key with a wrong value is named, and its default is used. A wrong `sources` or `bootstrap` stops the app.
- **Database:** without `DB_DSN` and `"database"`, an app uses `database/app.sqlite`, as before.
- **A second extension**: files may end in `.ltcl` as well as `.lynt`. Nothing changes for an app that uses `.lynt`, except that a `.ltcl` file in
  its source folders belongs to the app now. [File extensions](project-structure.md#file-extensions)
- **`lynt new`** refuses every folder that has files in it, not only one with an app.
- **`lynt make Price`** writes to `ui/components`, not to `ui`.
- **Redirects**: characters that aren't ASCII leave as an address has them, `/café` as `/caf%C3%A9`. Before, those outside Latin-1 left as other
  ones. An address with a control character is refused, also one of another site that you allow. Other header values are UTF-8 now.
- **Requests are answered one after another**, also when a handler waits with `vwait`. Before, a second request ran in the middle of the first,
  which then went on without its user and with the other's transaction. A handler that asks its own server something and waits for the answer
  waits for ever: call the command instead, or give the wait a limit.
- **Form fields**: a `<textarea value={$text}>` in a condition or a list keeps its text when the page's JavaScript starts; it was emptied
  before. What a visitor typed in a field before that [stays too](components.md#state).
- **Mail**: jobs of `::lyn::mailer::queue` are sent by `lynt queue:work` as well. Before, another process than the server didn't know them.
  A `to` that ends with `<address>` is one recipient. Before, a name such as `"Jo <x@y.example>"` got the mail, too, and a single `{` in the last
  name of a list hid the others.
- **Schedules**: a database transaction that a task leaves open is undone before the next task runs. A task that ends with `return` counts as
  run, no longer as failed. A time that can't be read doesn't stop the app any more: only that task doesn't run, and the log says why.
- **Jobs** that leave a transaction open fail, and what they wrote in it is undone. Before, such a job stopped `lynt queue:work`, or took the
  writes of the jobs after it with it.
- **Transactions**: when a transaction inside another is undone, what it asked for with `after_commit` isn't run any more.
- **Parameters of a page** have values of their type, [else the default](pages.md). Before, the default of `{page:int 1}` was the text `1`, so
  `{$page + 1}` showed 11, and `{open:bool false}` counted as true. A `?page=x` or `?page=0x10` reached the page as it was, and `?id=8` took the
  place of the 7 in `/products/7`. Defaults of components have their type too: `{zip:string 12}` is a text, `{price:float 2.50}` a number.
- **Refusals**: a page that `# @Can`, `# @Permission` or `# @RateLimit` refuses is a page with the reason; it was JSON before. A limit counts all
  addresses of a visitor's IPv6 network together.
- **Errors while you develop**: only a browser on your computer gets the message, without passwords and keys. A visitor elsewhere, also one who
  comes through a tunnel or a proxy, gets "500 Internal Server Error", as in production. The terminal has all of it.
  An error of a component has its line in the `.lynt` file now, and one of a helper or of a `::lyn::db::transaction` no longer a wrong line.
- **Live values**: numbers of events never start over; each is at least the milliseconds of the clock. Before, pages that were open stood still
  after a restart when the app had no database or one in memory, or when its file was replaced. [Pages that missed
  something](live.md#good-to-know) are told so once. What is published while a page is made reaches it, too, and what is published in a
  transaction of another database waits until that is written.
- **Roles and groups**: `::lyn::permissions` refuses the id of a role or group that doesn't exist.
- **Numbers that are text** stay as they are: a text such as `007` or `1e5` in a cache, an attribute or an id was changed to a number before.
- **Forms**: one without files may have 1 MB, at every address. A larger one gets 413 before it is read; up to 50 MB were read and taken apart
  before the endpoint refused it. Forms with files keep their 50 MB. The names of fields and files are read as UTF-8, and a file name that
  is too long is cut before its extension.
- **Pages** answer `GET`, `HEAD` and `POST`. Other methods got the page as well; now they get 405.
- **`.env`**: a comment is left out behind a value in quotes, too (`APP_ENV="production" # live`), and behind a tab. Before, quotes and comment
  were part of such a value, so this `APP_ENV` wasn't `production`.
- **`APP_ENV` and `LYN_ENV`**: a name that Lyn doesn't know, such as `staging` or a misspelled `prodution`, counts as production, and the terminal
  says so. Before, the app ran in development, with Studio. For development, write `development`, `dev`, `local`, `test` or `testing`, or nothing.
- **Failed jobs**: pages that ask `::lyn::queue::job_progress` or listen on `job:<id>` read [`The job failed`](queue-and-schedule.md#what-pages-learn-of-a-failed-job);
  `error` had the error's own words before, and `message` was `Failed`. An error of `::lyn::throw_http` reaches them as it is. The log names each
  job that fails, with the reason.
- **`lynt make:crud`** for a table that exists leaves out columns that hold secrets or rights, such as `password_hash` and `role`, and names them in a comment of the page.
  Pages that 0.2.3 made have such columns in the list, in the form and in what the browser gets: look for them. They also round ids beyond 9007199254740991 in the browser, so
  Delete takes the row beside it: make them again (`--force`) if a table has such ids.
- **`<meta name="lyn-permissions">`** is only in pages whose browser code asks for a permission (`permission="…"` in markup that changes there). Other pages
  no longer open the database for it. A script of your own that reads it needs such a page.
- **Database file**: when it is replaced while the app runs, the next request opens the new one. When it is removed, queries are errors until it
  is back. Before, the app went on writing into the old file, which nobody saw any more. `lynt queue:work` waits up to 30 seconds for it.
- **A transaction that SQLite ended by itself**, when the disk was full for example: later statements in the same `::lyn::db::transaction` are
  errors. Before, they were written although the transaction failed.
- **Schedules like cron**: `5/15` is from 5 on, every 15 (it was 5 alone), and a day field that begins with `*`, such as `*/2`, and a weekday have
  to fit both (one was enough).
- **`lynt queue:retry 12`** ends with 1 when no failed job has that number. A job whose payload can't be read fails; it stopped
  `lynt queue:work` each time.
- **Tcl 9** works too. Markup [counts an emoji as two characters](browser-stdlib.md#in-markup) on every Tcl, as the browser does. With Tcl 8.5
  the server counted four.

### What is an error now

- **A misspelled attribute in small letters**, such as `# @auth` or `# @ratelimit(5, 60)`. Before, it was a comment, and the proc had no guard.
  `lynt check` names each one.
- **An `.env` that is there and is no text file**: a folder, a link to nothing, or one in UTF-16. Before, the app started without its settings,
  in development mode.
- **The address of another database** in `DB_DSN` or `"database"`, such as `postgres://…`. Before, it was the name of a new, empty SQLite file.
  `sqlite://` and `file:` are read now, and `SQLite:` in any letters.
- **`lynt queue:work --max-jobs=abc`**: it needs a whole number.

### The Admin Console

It has new pages, the same as in every Lyn port. What your app declares with `# @Admin`, `::lyn::admin::register` and
`::lyn::admin::register_endpoint` stays. Different is:

- **It is there while you develop.** `lynt serve` has it at `/_lyn/admin` for every app; before, that address was 404 without `--admin`. In
  production it still takes `--admin` or `enable_admin`.
- **While the accounts can't be read**, because the database file is damaged for example, [nobody gets in by an account](admin.md#who-gets-in).

- **Signing in.** While you develop, an app with a table of accounts asks for a sign-in, with one click for administrators. In production, without
  an `ability`, accounts with the role `admin`, `super`, `superadmin`, `super_admin` or `owner` get in, and those with the permission `*`; the gate
  `admin` decides when the app has one. Give `ability` to let in others: [Who gets in](admin.md#who-gets-in).
- **An app without accounts**: the console is for you at this computer, and nobody gets in on a server until `LYN_ADMIN_PASSWORD` is set.
- **Names.** While you develop, other names than `localhost` have to be in `LYN_ADMIN_HOSTS`.
- **More panels.** Endpoints below `/api/admin`, and server functions that start with `admin_` or have a guard named after `admin`, are in the
  console without `# @Admin`. `enable_admin $appId {autoDiscover 0}` turns that off.
- **Ids** say what an item is: `admin_rpc:admin_orders`, not `admin_orders`. Only programs that call the API notice.
- **Registered commands** get plain values, `{id 7 reason late}`, no longer typed ones.
- **Icons** of groups are names (`users`, `chart`), not emojis.
- **Imports** take a file: `file:file`. A parameter `csv:string` still gets the text.
- **Access Control** is for administrators and accounts with the permission `admin.rbac`. A role with the short name of an account's `role` counts
  for that account.

### Studio

- It has new pages and a new API, [described here](studio-api.md). The addresses `/_lyn/studio/api/…` of 0.2.3 that aren't in it are gone.
- As in 0.2.3, it refuses what came through a tunnel or a proxy that says so. Did you ever open the development server through a tunnel? Then
  [read what can't be told apart](studio.md#who-gets-in).
- The value of a secret in `.env` comes only when you ask for it.
- **Activity** is new. For it, Lyn keeps the last mails and the last run of each task for a day while you develop, in `.lyn-cache/studio`:
  [what, and when not](studio.md#activity).
- Demos of the Online Explorer run only [where the system confines them](studio.md#the-ui-kit-and-the-online-explorer). On Linux that
  takes bubblewrap.
- Errors come without passwords and secret settings.
