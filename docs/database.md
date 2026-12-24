# Database

SQLite, through Tcl's `sqlite3` package. `DB_DSN` in `.env` names the file, counted from the app's folder:

```text
DB_DSN=sqlite:database/app.sqlite
```

```tcl
# ui/pages/teas.lynt
namespace eval shop::pages {
    proc cheap {limit} {
        set rows [::lyn::db::query {SELECT id, name, price FROM teas WHERE price < ? ORDER BY name} [list $limit]]
        return [::lyn::json::from_rows $rows {id} {price}]
    }

    # @Server
    proc add_tea {name:string price:double} {
        return [jint [::lyn::db::insert_get_id {INSERT INTO teas (name, price) VALUES (?, ?)} [list $name $price]]]
    }

    proc Teas {} {
        set teas [state [cheap 20]]
        return (
            <main>
                <ul>{$teas.map(t => <li key={t.id}>{t.name}: {t.price}</li>)}</ul>
                <button onClick={() => $teas = [...$teas, { id: add_tea("Oolong", 7.5), name: "Oolong", price: 7.5 }]}>Add Oolong</button>
            </main>
        )
    }
}
```

Values always go through `?`, never into the text.

| Command | Gives |
| --- | --- |
| `::lyn::db::query sql values` | All rows, each a dict |
| `::lyn::db::execute sql values` | How many rows changed |
| `::lyn::db::insert_get_id sql values` | The new id |
| `::lyn::db::tables`, `::lyn::db::columns teas` | What is there |
| `::lyn::db::connect sqlite:/srv/data/log.sqlite log` | A second database. Name it as the last argument of the others: `::lyn::db::query $sql {} log` |

`[::lyn::json::jnull]` as a value is `NULL`. A `NULL` in a row reads as an empty text.

## Which file

| `DB_DSN`, `"database"` in `lyn.json`, `::lyn::db::connect` | |
| --- | --- |
| `database/app.sqlite`, `sqlite:database/app.sqlite`, `sqlite://database/app.sqlite`, `file:database/app.sqlite` | A path. In the first two places it counts from the app's folder |
| `/srv/data/app.sqlite`, `sqlite:/srv/data/app.sqlite`, `sqlite:///srv/data/app.sqlite`, `file:///srv/data/app.sqlite` | A whole path |
| `sqlite::memory:` | None: gone when the process ends |

The address of another database, such as `postgres://…`, is an error when the app starts. So are parameters (`file:app.sqlite?mode=ro`).

When another file is put in its place while the app runs (`mv copy.sqlite app.sqlite`), the next request opens the new one. When it is removed, every
query is an error until there is one again. A transaction that is open at that moment is an error, and `lynt queue:work` waits up to 30 seconds for the
file to come back. Don't write over the file with `cp` while the app runs: it stays the same file for SQLite, whose `-wal` file still has the old
changes, and they win. A copy of a running app's file needs its `-wal` file, too, or is made with SQLite's `VACUUM INTO`.

When SQLite ends a transaction by itself, because the disk is full for example, every later statement in the same `::lyn::db::transaction` is an
error: nothing of it is kept.

## More than one database

```tcl
# app/reports.tcl
::lyn::db::connect_later sqlite:[file join [file dirname [file dirname [file normalize [info script]]]] database reports.sqlite] reports

namespace eval shop {
    proc yearly {} { return [::lyn::db::query {SELECT year, total FROM years ORDER BY year} {} reports] }
}
```

`connect_later` opens the file at the first question, `connect` at once. Lyn Studio [shows every one](studio.md) of them; `lynt migrate` works on
the default one.

## Without writing SQL

```tcl
# app/models/lists.tcl
namespace eval shop {
    proc latest {{word ""}} {
        set q [::lyn::db::qb teas]
        set q [::lyn::db::qb_where $q price < 20]
        if {$word ne ""} { set q [::lyn::db::qb_where $q name LIKE "%$word%"] }
        set q [::lyn::db::qb_limit [::lyn::db::qb_order $q id DESC] 10]
        return [::lyn::db::qb_get $q]
    }

    proc rename {id name} {
        return [::lyn::db::qb_update [::lyn::db::qb_where [::lyn::db::qb teas] id $id] [dict create name $name]]
    }
}
```

| Command | |
| --- | --- |
| `qb_where q column ?operator? value` | `=` when left out; `!=`, `<`, `<=`, `>`, `>=`, `LIKE`, `NOT LIKE`, `IS`, `IS NOT`. Several are joined with `AND` |
| `qb_order q column ?ASC\|DESC?`, `qb_limit q n`, `qb_offset q n` | |
| `qb_get q`, `qb_first q`, `qb_count q` | All rows, the first or an empty text, how many |
| `qb_insert q dict` | The new id |
| `qb_update q dict`, `qb_delete q` | How many rows |

Table and column names are checked: only letters, digits and `_`.

`qb_update` and `qb_delete` change every row that the conditions match. After `qb_limit` or `qb_offset` they are an error and change nothing: pick the rows first with `qb_get`, then change each by its id.

## Transactions

```tcl
# app/models/transfer.tcl
namespace eval shop {
    proc move_money {from to cents} {
        ::lyn::db::transaction {
            set changed [::lyn::db::execute {UPDATE accounts SET cents = cents - ? WHERE id = ? AND cents >= ?} [list $cents $from $cents]]
            if {!$changed} { ::lyn::throw_http 422 "There isn't enough in the account" }
            ::lyn::db::execute {UPDATE accounts SET cents = cents + ? WHERE id = ?} [list $cents $to]
            ::lyn::live::publish accounts
            ::lyn::db::after_commit { ::lyn::cache::forget totals }
        }
    }
}
```

An error undoes everything. `return` ends the transaction, which is then written, and gives its value to whoever started it: the lines after
the transaction still run. A transaction inside another is a savepoint.

`after_commit` runs a command when the outermost transaction is written, and never when one that it stands in is undone. When the command
fails, the log says so, and what was written stays. [Live events](live.md) don't need it: they go with the transaction by themselves.

## Migrations

```sql
-- database/migrations/2026_01_01_120000_create_teas.sql
-- UP
CREATE TABLE teas (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, price REAL NOT NULL);
CREATE INDEX teas_price ON teas (price);

-- DOWN
DROP TABLE teas;
```

```bash
lynt make:migration create_teas
lynt migrate
lynt migrate:rollback
lynt migrate:status
```

Files run in the order of their names, each once and in a transaction. `make:migration` begins the name with the time in UTC
(`2026_12_24_101500_`), always after the newest one there. `migrate:rollback` undoes those of the last `migrate`.

## Models

```tcl
# app/models/Member.tcl
::lyn::model::define Member {table members fillable {name email}}

namespace eval shop {
    # What a form sends, whatever is in it: only name and email are written
    proc sign_up {form} { return [::lyn::model::create Member $form] }
}
```

`::lyn::model::find Member 7` gives one row, `::lyn::model::all Member` every row. `guarded {role}` instead of `fillable` names the columns
that a form can't set, `hidden {password}` those that `find` and `all` leave out, `primaryKey` another key than `id`.

`lynt make:model Member` writes such a file. The [bootstrap file](getting-started.md#plain-tcl-the-bootstrap-file) of `lynt new` sources what is
in `app/models/`; in an older app add it:

```tcl
# app/boot.tcl
foreach file [glob -nocomplain -directory [file join [file dirname [info script]] models] *.tcl] { source -encoding utf-8 $file }
```

## Good to know

- Readers and one writer work side by side (WAL mode); a second writer waits up to 5 seconds.
- Foreign keys are checked, if you declare `REFERENCES`.
- A query holds up the server while it runs: [Limits](limits.md#one-process).
