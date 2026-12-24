# Admin Console

A page at `/_lyn/admin` with the tables, figures, forms and buttons of your app, for development and for production. It looks and
works as in every other Lyn port. Each panel is a proc with `# @Admin`:

```tcl
# ui/api/admin.lynt
namespace eval shop::api {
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

    # @Admin(group: "Orders", type: "import", title: "Import orders", columns: ["item", "total"], order: 4, ability: "orders.add")
    # @Route("POST", "/api/admin/orders/import")
    # @Permission("orders.add")
    proc import_orders {file:file {dryRun:bool false}} {
        ::lyn::upload::validate $file -maxBytes 2000000 -allowedExtensions {csv txt} -field file
        set rows [dict get [::lyn::csv::parse [encoding convertfrom utf-8 [dict get $file data]]] rows]
        foreach row $rows { ::lyn::validator::validate $row {item required|max:80 total required|integer} }
        if {!$dryRun} {
            foreach row $rows {
                ::lyn::db::execute {INSERT INTO orders (item, total) VALUES (?, ?)} [list [dict get $row item] [dict get $row total]]
            }
        }
        return [obj dryRun [jbool $dryRun] imported [jint [expr {$dryRun ? 0 : [llength $rows]}]]]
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

`lynt serve` has the console while you develop. In production it is there with `lynt serve --admin`, or when the code turns it on:

```tcl
# app/boot.tcl
namespace eval app {
    proc boot {appId rootDir} {
        ::lyn::admin::group Orders table 1 "What was bought"
        ::lyn::auth::define_gate console.open {apply {{user args} { expr {[dict get $user role] in {owner clerk}} }}}
        ::lyn::app::enable_admin $appId {title "Shop console" ability console.open}
    }
}
```

```json
{ "bootstrap": "app/boot.tcl" }
```

Its **Docs** tab has all of this with samples to copy, the icons, and a list of why each panel of your app is there.

## Which procs become panels

| Id | What | Others can call it |
| --- | --- | --- |
| `endpoint:GET:/api/admin/orders` | A proc with `# @Route` | At its address |
| `rpc:refund` | A `# @Server` proc that a component calls | At `/_lyn/rpc`, as before |
| `admin_rpc:admin_orders` | Any other proc with `# @Admin` | No, only the console |
| `registered:refund` | [A command of plain Tcl](#panels-from-plain-tcl) | No, only the console |

Endpoints and server functions are found without `# @Admin` too, when their address is below `/admin` or `/api/admin`, the proc's name starts
with `admin_`, its namespace has a part `admin`, or a guard such as `# @Auth("admin")` names it. The kind of panel then follows from the name:
`list_…` is a table, `…_stats` figures, `delete_…` a red button with a question before it. A plain proc is never guessed.
`# @Admin(hidden: true)` leaves one out.

The guards of the proc itself (`# @Auth`, `# @Permission`, `# @RateLimit`, `# @Middleware`) are asked in the console as everywhere else.

## Options of a panel

| Option of `# @Admin` | Default | |
| --- | --- | --- |
| `group` | `General` | The tab |
| `title`, `description` | The name of the proc as words, the first line of the comment above it | |
| `icon` | by the type | The name of an icon: `users`, `table`, `chart`, `mail`… |
| `type` | `action` | See below |
| `order`, `groupOrder` | `100`, none | Lower first: in the tab, and of the tab |
| `ability` | the gate in `# @Auth("…")` | The gate or permission that it takes, to see it and to run it |
| `fields` | from the parameters | What a field looks like: `{role: {options: ["clerk", "owner"]}, note: {input: "textarea"}}` |
| `columns` | all | Of a table; of the template of an import: `["item", "total"]` |
| `confirm` | none | A question before it runs |
| `danger` | `false` | A red button |
| `submitLabel` | by the type | The text of the button |
| `autoLoad` | by the type | Run when the tab is opened |
| `hidden` | `false` | Not in the console |

| `type` | Return | Runs when the tab is opened |
| --- | --- | --- |
| `table`, `log` | A list of objects: `::lyn::json::from_rows`, or an object with such a list as `items` | yes |
| `stats` | An object with numbers | yes |
| `chart` | A list of `{label, value}` | yes |
| `detail` | An object | yes |
| `form`, `action`, `custom` | Anything. The parameters are the inputs | no |
| `import` | Anything. Give it a parameter `file:file`: the page sends the CSV file, or the text that was pasted | no |

Only panels whose parameters all have a default load by themselves. After a form, an action or an import the others of the tab load again.

## Fields

The type of a parameter makes its input: `bool` a checkbox, `int` and `float` a number, `array` a field for JSON, `file` a file. A text follows
its name: `password`, `email`, `due_date`, `website` and `notes` get the input that fits. `fields` changes that, with the keys `label`,
`input`, `options` (a list, or an object of values and labels), `placeholder`, `help`, `default`, `required`, `min`, `max`, `step` and `rows`.
What `::lyn::validator::validate` refuses is shown at its field.

A column called `password`, or with a name that ends in `_hash`, `_token` or `_secret`, is hidden in a table until `columns` names it.
The browser gets it all the same: select what is needed.

## Panels from plain Tcl

```tcl
# app/console.tcl
::lyn::admin::register refund {
    group Orders type form title "Refund" danger 1 confirm "Give the money back?" ability orders.refund
    fields {
        {name id type int label "Order"}
        {name reason options {broken late other}}
        {name note input textarea required 0 placeholder "Why?"}
    }
} {apply {{args req} { return "Refunded [dict get $args id]: [dict get $args reason]" }}}
```

The command gets the values as `{name value …}`, and the request. `::lyn::admin::register_endpoint GET /api/orders {group Orders type table}`
does the same for [an endpoint that Tcl code made](endpoints.md). `::lyn::admin::group name icon order description` describes a tab.

## Who gets in

| What you set | Who gets in |
| --- | --- |
| nothing, and the app has no table of accounts | You, at this computer. In production nobody |
| nothing, and there is a table of accounts | Accounts whose `role` is `admin`, `super`, `superadmin`, `super_admin` or `owner`, or that have the permission `*`. If the app has a gate `admin`, that decides instead of the role |
| `LYN_ADMIN_PASSWORD` or `LYN_ADMIN_PASSWORD_HASH` | [The account of the environment](#an-account-from-the-environment) |
| `ability` | Who is signed in, to the app or here, and passes that gate or has that permission |
| `authenticate` | Whom your command knows: it gets the name, the password and the request, and gives the user as a dict, `1`, or an empty text |
| `guard` | Whoever your command accepts: it gets the request. Only `1` and `true` let in. It goes before everything else |

| Other options of `enable_admin` | Default | |
| --- | --- | --- |
| `title` | The `name` in `lyn.json` and "Admin" | |
| `requireLogin` | by itself | `1`: ask for a sign-in while developing, too. `0`: don't. In production `0` is an error |
| `builtInLogin` | `1` | `0`: visitors go to the app's own page for signing in (`-loginRedirect`) |
| `autoDiscover`, `includeAll` | `1`, `0` | Without the first only `# @Admin` counts; with the second every endpoint and server function is in it |
| `allowedHosts` | none | See [below](#which-names-it-answers-to) |
| `prefix` | `/_lyn/admin` | Another address |
| `studioUrl` | this app's Studio | Where the link to Studio leads |

The console's page for signing in takes ten tries a minute from an address (a `/64` network counts as one), and 20 in five minutes for an
account from addresses that haven't signed in to it before. An account that is deleted, or gets another role or password, is out at its next
request.

While the accounts can't be read, because the database file is damaged for example, they let nobody in, also not you at this computer: the
page answers 403, its API and signing in 503, with one sentence that says so. The log has the database's own message. Who was signed in still is
when it works again. Only an app whose database has no table of accounts, or no file yet, counts as one without accounts.

Those who don't need the accounts still get in, and find 0 roles, groups and permissions meanwhile: with a `guard`, an
`authenticate` or `requireLogin 0` of yours, or the account of the next section.

### An account from the environment

For the console alone, also for an app without users:

```bash
APP_ENV=production LYN_ADMIN_USER=boss LYN_ADMIN_PASSWORD='at least ten characters' lynt serve shop --admin
```

The name (`LYN_ADMIN_USER` or `LYN_ADMIN_EMAIL`) is `admin` when none is set. In production a password under ten characters lets nobody in.
`LYN_ADMIN_PASSWORD_HASH` takes what `::lyn::auth::hash` makes, between single quotes in `.env`. The account may use every panel and is
nobody on the app's own pages. Another name or password ends its sessions.

### Signing in with one click

While you develop, the page for signing in lists the administrators of the app's table: a click signs you in without a password. It is there
only while all of this holds:

- `APP_ENV` isn't `production`;
- no `guard`, `ability`, `authenticate` or `LYN_ADMIN_PASSWORD…` says who may come in;
- the address in the browser is `localhost`, `*.localhost`, `127.0.0.1` or `[::1]`;
- the request comes from [this computer](security.md#your-development-server). Tunnels and proxies that say who they connect for don't count as
  this computer.

The session of such a sign-in works only there too, on the app's own pages as well, and ends as soon as one of these no longer holds for the
app, or the account changes.

### Which names it answers to

While you develop, the console answers only to `localhost`, `*.localhost`, IP addresses, and the names in `LYN_ADMIN_HOSTS` (with commas) or
`allowedHosts`: a page of another site could point a name of its own at your computer. A password doesn't change that.
`lynt serve --host=my-mac.local` allows its own name. In production, or with a `guard`, `ability` or `authenticate`, any name works until you
list some.

### Tunnels and proxies

To show the console to someone through a tunnel, set `LYN_ADMIN_PASSWORD`, and the tunnel's name in `LYN_ADMIN_HOSTS`.

**What passes on no address opens the console to everyone it lets in**, because nothing tells its visitors from you. Never put these in front
of a development server that others can reach:

- Raw TCP forwards: `ssh -R`, `ngrok tcp`, a port that a router forwards.
- A proxy that isn't set to pass the address on. nginx with only `proxy_pass` is one.

A proxy on your own computer needs these lines, and the name you browse to in `LYN_ADMIN_HOSTS`. Apache passes the address on by itself; add
`ProxyPreserveHost On`.

```text
proxy_set_header Host $host;
proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
```

## Roles and permissions

Under **Access Control** administrators make roles (`orders.*`, `*`), groups and permissions, and see what a user may do. It is the same as
[in the code](auth-and-middleware.md#roles-and-permissions), and kept in the database. The permissions that your `.lynt` files name are in the
list by themselves.

Being let into the console isn't enough for this tab. Administrators may change everything. An account with the permission `admin.rbac` may
hand out only what it holds itself, and can't change roles and groups that hold more.

An account whose `role` is the short name of a role in this list has that role's permissions, too.

## The API

Each request needs the header `X-Lyn-Admin: 1` and has to come from the same site.

```bash
A=http://127.0.0.1:8080/_lyn/admin/api
curl -c jar -H 'X-Lyn-Admin: 1' -H 'Content-Type: application/json' -d '{"email":"ann@example.com","password":"…"}' $A/login
curl -b jar -H 'X-Lyn-Admin: 1' -H 'Content-Type: application/json' -d '{"id":"admin_rpc:admin_add_order","args":{"item":"Mug","total":9}}' $A/invoke
```

| Call | |
| --- | --- |
| `POST login`, `POST logout` | |
| `GET schema` | The panels that you may use, with their inputs |
| `POST invoke` | Runs one: `{id, args}`. The page itself calls endpoints and `rpc` functions at their own address |
| `GET docs` | The Docs tab |
| `GET rbac`, `GET rbac/inspect?userId=7&check=orders.add` | Roles, groups and permissions; what a user may do |
| `POST` and `DELETE rbac/roles`, `rbac/groups`, `rbac/permissions` | Changes them |

Every Lyn port answers in the same shapes: [the whole contract](studio-api.md#3-admin-console).
