# Admin Console

A page at `/_lyn/admin` with the tables, figures, forms and buttons of your app. Each is a proc with `# @Admin`:

```tcl
# ui/api/admin.lynt
namespace eval shop::admin {
    # @Admin(group: "Orders", type: "table", title: "All orders", order: 1, ability: "orders.view")
    proc admin_orders {{item:string ""}} {
        set rows [::lyn::db::query {SELECT id, item, total FROM orders WHERE item LIKE ? ORDER BY id DESC LIMIT 200} [list "%$item%"]]
        return [::lyn::json::from_rows $rows {id total}]
    }

    # @Admin(group: "Orders", type: "stats", title: "Totals", order: 2)
    proc admin_totals {} {
        set row [lindex [::lyn::db::query {SELECT COUNT(*) AS orders, COALESCE(SUM(total), 0) AS sum FROM orders}] 0]
        return [::lyn::json::from_dict $row {orders sum}]
    }

    # @Admin(group: "Orders", type: "form", title: "Add an order", submitLabel: "Save", order: 3, ability: "orders.add")
    proc admin_add_order {item:string total:int} {
        ::lyn::validator::validate [dict create item $item total $total] {item required|max:80 total integer|min:0}
        return [obj id [jint [::lyn::db::insert_get_id {INSERT INTO orders (item, total) VALUES (?, ?)} [list $item $total]]]]
    }

    # @Admin(group: "Orders", type: "import", title: "Import orders", columns: "item,total", order: 4, ability: "orders.add")
    proc admin_import_orders {csv:string} {
        set n 0
        foreach row [dict get [::lyn::csv::parse $csv] rows] {
            ::lyn::validator::validate $row {item required|max:80 total required|integer}
            ::lyn::db::execute {INSERT INTO orders (item, total) VALUES (?, ?)} [list [dict get $row item] [dict get $row total]]
            incr n
        }
        return [obj imported [jint $n]]
    }

    # @Admin(group: "Orders", type: "action", title: "Delete all", danger: true, confirm: "Delete every order?", order: 5, ability: "orders.purge")
    proc admin_purge {} { return [obj deleted [jint [::lyn::db::execute {DELETE FROM orders}]]] }
}
```

```sql
-- database/migrations/20260101_120000_create_orders.sql
-- UP
CREATE TABLE orders (id INTEGER PRIMARY KEY, item TEXT NOT NULL, total INTEGER NOT NULL);

-- DOWN
DROP TABLE orders;
```

Turn it on with `lynt serve --admin`, or from the code:

```tcl
# bootstrap.tcl
namespace eval shop {
    proc boot {app dir} {
        ::lyn::app::enable_admin $app {title "Shop console" requireLogin 1 ability console.open}
    }
}
::lyn::auth::define_gate console.open {apply {{user args} { expr {[dict get $user role] in {owner clerk}} }}}
```

```json
{ "bootstrap": "bootstrap.tcl", "boot": "::shop::boot" }
```

A proc with `# @Admin` and without `# @Server` can be called by the console only.

## Options

| Option of `# @Admin` | Default | |
| --- | --- | --- |
| `group` | `General` | |
| `title`, `description`, `icon` | The name of the proc, as words | |
| `type` | `action` | See below |
| `order` | `100` | Lower first |
| `ability` | none | The gate or permission that it takes, to see it and to run it |
| `columns` | all | Of a table; of the template of an import: `"item,total"` |
| `confirm` | none | A question before it runs |
| `danger` | `false` | A red button |
| `submitLabel` | | The text of the button |
| `autoLoad` | by the type | Run when it is opened |

| `type` | Return | Runs when it is opened |
| --- | --- | --- |
| `table`, `log` | A list of objects: `::lyn::json::from_rows` | yes |
| `stats` | An object with numbers | yes |
| `chart` | A list of `{label, value}` | yes |
| `detail` | An object | yes |
| `form`, `action`, `custom` | Anything. The parameters are the inputs | no |
| `import` | Anything. The parameter `csv` gets the text of the file | no |

An item from plain Tcl, with more to say about its inputs:

```tcl
# console.tcl
::lyn::admin::group Orders "📦" 1 "What was bought"
::lyn::admin::register refund {
    group Orders type form title "Refund" danger 1 confirm "Give the money back?" ability orders.refund
    fields {
        {name id type int label "Order"}
        {name reason options {broken late other}}
        {name note input textarea required 0 placeholder "Why?"}
    }
} {apply {{args req} { return "Refunded [dict get $args id]: [dict get $args reason]" }}}
```

Keys of a field: `name`, `label`, `input`, `type`, `default`, `required`, `placeholder`, `help`, `options`, `min`, `max`, `step`, `rows`.

## Who gets in

| Setting of `enable_admin` | Who gets in |
| --- | --- |
| `guard` | Whoever your command accepts: it gets the request and gives 1 or 0 |
| `requireLogin 1` | Who is signed in and passes the gate or has the permission in `ability` (`admin`, if you don't name one), or has the permission `*`. Without a gate of that name, also accounts with the role `admin` |
| `requireLogin 0` | Whoever sits at [this computer](security.md#your-development-server). In production that is an error |

Other settings: `title`, `prefix` (`/_lyn/admin`).

`lynt serve --admin` asks for a sign-in in production only. The sign-in page takes the accounts of
[`::lyn::auth::attempt`](auth-and-middleware.md#signing-in), ten tries a minute for an address or an account.

An account for the console alone, also for an app without users:

```bash
APP_ENV=production LYN_ADMIN_USER=boss LYN_ADMIN_PASSWORD='at least ten characters' lynt serve shop --admin
```

The name is `admin` when none is set. The account may use every item and is nobody on the app's own pages. Another name or
password ends its sessions. A `guard` goes before it.

### The quick sign-in

In development the sign-in page lists accounts of the app, to sign in with a click and without a password. That is for you alone:

- It works only at [this computer](security.md#your-development-server), and at `localhost`, a name that ends in `.localhost`, `127.0.0.1` or
  `[::1]`. A name in `LYN_STUDIO_HOSTS` isn't enough.
- It is off once `LYN_ADMIN_PASSWORD` is set, or `enable_admin` has a `guard` or an `ability`.
- Its session works only there too, on the app's own pages as well, and ends when the quick sign-in is switched off.

To show somebody the console through a tunnel, use one that sends the visitor's address (ngrok, cloudflared), `requireLogin 1` and
`LYN_ADMIN_PASSWORD`.

## Roles and permissions

Under Access Control administrators make roles (`orders.*`, `*`), groups, and permissions, and see what a user may do. It is the same as
[in the code](auth-and-middleware.md#roles-and-permissions), and kept in the database.

## The API

Each request needs the header `X-Lyn-Admin: 1` and has to come from the same site.

```bash
A=http://127.0.0.1:8080/_lyn/admin/api
curl -c jar -H 'X-Lyn-Admin: 1' -H 'Content-Type: application/json' -d '{"email":"ann@example.com","password":"…"}' $A/login
curl -b jar -H 'X-Lyn-Admin: 1' -H 'Content-Type: application/json' -d '{"id":"admin_add_order","args":{"item":"Mug","total":9}}' $A/invoke
```

| Call | |
| --- | --- |
| `POST login`, `POST logout` | |
| `GET schema` | The items that you may use, with their inputs |
| `POST invoke` | Runs one |
| `GET rbac`, `GET rbac/inspect?userId=7&check=orders.add` | Roles, groups and permissions; what a user may do |
| `POST` and `DELETE rbac/roles`, `rbac/groups`, `rbac/permissions` | Changes them |
