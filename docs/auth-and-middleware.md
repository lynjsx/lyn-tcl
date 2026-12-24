# Auth, Permissions and Middleware

## Signing in

```tcl
# ui/pages/login.lynt
namespace eval shop::pages {
    # @Server
    # @RateLimit(10, 60)
    proc sign_in {email:string password:string} {
        if {[::lyn::auth::attempt $email $password] eq ""} { ::lyn::throw_http 401 "This email and password don't match" }
        return ok
    }

    # @Server
    proc sign_out {} {
        ::lyn::auth::logout
        return ok
    }

    proc Login {} {
        Page::title "Sign in"
        set email [state ""]
        set password [state ""]
        set error [state ""]

        fn send {e} {
            e.preventDefault();
            try {
                sign_in($email, $password);
                navigate("/account", { reload: true });
            } catch (err) {
                $error = err.message;
            }
        }

        return (
            <form onSubmit={send}>
                <input type="email" name="email" autocomplete="username" value={$email} onInput={e => $email = e.target.value} />
                <input type="password" name="password" autocomplete="current-password" value={$password} onInput={e => $password = e.target.value} />
                <button>Sign in</button>
                <p class="error">{$error}</p>
            </form>
        )
    }
}
```

```sql
-- database/migrations/20260101_120000_create_users.sql
-- UP
CREATE TABLE users (
    id INTEGER PRIMARY KEY,
    email TEXT NOT NULL UNIQUE,
    name TEXT NOT NULL,
    role TEXT NOT NULL DEFAULT 'member',
    password TEXT NOT NULL
);

-- DOWN
DROP TABLE users;
```

```tcl
# app/boot.tcl
namespace eval shop {
    # Who is signed in, read again for each request
    proc current_user {} {
        set id [::lyn::auth::session_id]
        if {$id eq ""} { return "" }
        return [lindex [::lyn::db::query {SELECT id, email, name, role FROM users WHERE id = ?} [list $id]] 0]
    }

    proc register {email name password} {
        set values [list $email $name [::lyn::auth::hash $password]]
        return [::lyn::db::insert_get_id {INSERT INTO users (email, name, password) VALUES (?, ?, ?)} $values]
    }
}
::lyn::auth::configure -sessionUserResolver ::shop::current_user -loginRedirect /login
```

`::lyn::auth::attempt` looks the account up, checks the password in the same time whether the account exists or not, and signs in.

| Option of `::lyn::auth::configure` | Default | |
| --- | --- | --- |
| `-table`, `-identifierColumn`, `-passwordColumn` | `users`, `email`, `password` | Where `attempt` looks |
| `-sessionUserResolver` | none | A command that gives the user as a dict, or an empty text. **Set one**: without it the session keeps a copy of the account from the moment of the sign-in, so a role that you take away stays until the next one |
| `-loginRedirect` | `/login` | Where pages send visitors who aren't signed in |

| Command | |
| --- | --- |
| `::lyn::auth::user`, `::lyn::auth::id`, `::lyn::auth::check` | Who it is, without the password; their id; whether anybody is |
| `::lyn::auth::login $user`, `::lyn::auth::logout` | Sign in somebody you know already, sign out |
| `::lyn::auth::hash $password`, `::lyn::auth::verify $password $hash` | Never store the password itself |

## Guards

```tcl
# ui/pages/account.lynt
namespace eval shop::pages {
    # @Server
    # @Auth
    # @RateLimit(10, 60)
    proc rename_me {name:string} {
        ::lyn::validator::validate [dict create name $name] {name required|max:80}
        ::lyn::db::execute {UPDATE users SET name = ? WHERE id = ?} [list $name [::lyn::auth::id]]
        return ok
    }

    # @Auth
    proc Account {} {
        set name [state [dict get [::lyn::auth::user] name]]
        return (
            <main>
                <input name="name" value={$name} onInput={e => $name = e.target.value} />
                <button onClick={() => rename_me($name)}>Save</button>
                <button onClick={() => { sign_out(); navigate("/login", { reload: true }); }}>Sign out</button>
            </main>
        )
    }
}
```

| Comment above a page, an endpoint or a `# @Server` proc | Lets in |
| --- | --- |
| `# @Auth` | Anyone who is signed in |
| `# @Auth("staff")`, `# @Can("staff")` | Whom the gate allows |
| `# @Permission("orders.refund")` | Who has the permission |
| `# @Middleware("active")` | Whom the middleware lets through |
| `# @RateLimit(30, 60)` | 30 requests in 60 seconds, for each address. With IPv6, for each /64 network: a visitor has all of its addresses |

- Several guards must all agree. A visitor who isn't signed in is sent to the sign-in page, or gets 401 from a function; others get 403.
- **Guard the functions too.** A page's guard doesn't cover the functions its buttons call.
- A guard on a layout, on a component that isn't a page, or with a word that Lyn doesn't know is an error. So is a guarded page used as a tag
  (`<Account />`): its guard is asked at its address only.

## Gates

```tcl
# app/gates.tcl
::lyn::auth::define_gate staff {apply {{user args} { expr {[dict get $user role] eq "staff"} }}}
# with a value: ::lyn::auth::can owns [list $order]
::lyn::auth::define_gate owns {apply {{user order} { expr {[dict get $order user_id] == [dict get $user id]} }}}
```

`::lyn::auth::can staff` gives 1 or 0, `::lyn::auth::authorize staff` stops with 403. In markup: `{can("staff") && <a href="/stock">Stock</a>}`.

## Roles and permissions

They live in tables of the database, which Lyn makes when they are first used.

```tcl
# app/roles.tcl
namespace eval shop {
    proc make_roles {} {
        ::lyn::permissions::define orders.refund "Give money back" Orders
        if {[llength [::lyn::permissions::all_roles]]} { return }
        set owner [::lyn::permissions::create_role Owner owner "" {*}]
        ::lyn::permissions::create_role Clerk clerk "Works at the counter" {orders.* stock.view}
        ::lyn::permissions::assign_role_to_user 1 [dict get $owner id]
    }
}
```

```tcl
# ui/pages/orders.lynt
namespace eval shop::pages {
    # @Server
    # @Permission("orders.refund")
    proc refund {id:int} { return "Refunded $id" }

    # @Permission("orders.view")
    proc Orders {} {
        set done [state ""]
        return (
            <main>
                <button permission="orders.refund" onClick={() => $done = refund(7)}>Refund</button>
                <a permission="stock.view|stock.change" href="/stock">Stock</a>
                <p>{$done}</p>
            </main>
        )
    }
}
```

- An element with `permission` that the visitor lacks isn't in the page. That is for tidiness: `# @Permission` on the function is what
  protects.
- `create_role` and `create_group` give a dict with the `id`. `*` and `orders.*` are wildcards, `a|b` means one of them.
- In Tcl: `::lyn::permissions::allowed orders.refund`. Groups: `::lyn::permissions::create_group "Night shift" night "" $roleIds $userIds`.
- An account whose `role` is the short name of a role, `clerk`, has that role's permissions without `assign_role_to_user`.
- The [admin console](admin.md#roles-and-permissions) has screens for roles, groups and permissions.

## Middleware

```tcl
# app/middlewares.tcl
namespace eval shop {
    # for pages and functions that name it: # @Middleware("active")
    proc only_active {req next} {
        if {[::lyn::auth::check] && [dict get [::lyn::auth::user] role] ne "blocked"} { return [{*}$next $req] }
        return [::lyn::http::response_redirect /pending]
    }

    # for every request
    proc log_requests {req next} {
        set start [clock milliseconds]
        set res [{*}$next $req]
        puts "[dict get $res status] [dict get $req method] [dict get $req path] [expr {[clock milliseconds] - $start}] ms"
        return $res
    }
}
::lyn::middleware::register_named active ::shop::only_active
```

```json
{ "bootstrap": "app/boot.tcl" }
```

```tcl
# app/boot.tcl
foreach file {gates roles middlewares} { source [file join [file dirname [info script]] $file.tcl] }

namespace eval app {
    proc boot {appId rootDir} {
        ::lyn::app::use $appId ::shop::log_requests
        ::shop::make_roles
    }
}
```

A middleware that isn't registered refuses: `lynt check` names it, and the page answers 403.

Ready ones are `::lyn::middleware::cors_mw` ([CORS](endpoints.md#cors)), `::lyn::middleware::trusted_proxies_mw` and
`::lyn::middleware::security_headers_mw` ([Security](security.md)), and `::lyn::middleware::request_id_mw`, which gives each answer an
`X-Request-Id`.

## Sessions

`::lyn::session::put basket $items`, `::lyn::session::get basket {}`, `::lyn::session::forget basket`. `::lyn::session::flash note Saved` is
there for one more request: `::lyn::session::pull_flash note`.

The cookie holds a random id only; the data stays in the server's memory, so a restart signs everybody out.

```tcl
# app/sessions.tcl
::lyn::session::configure -lifetime 43200 -maxSessions 50000
```

## Tokens

```tcl
# ui/api/tokens.lynt
namespace eval shop::api {
    # @Route("POST", "/api/token")
    # @RateLimit(10, 60)
    proc make_token {email:string password:string} {
        set user [::lyn::auth::check_credentials $email $password]
        if {$user eq ""} { ::lyn::throw_http 401 "This email and password don't match" }
        return [obj token [jstr [::lyn::auth::issue_token [dict create sub [dict get $user id] name [dict get $user name]] 3600]]]
    }

    # @Route("GET", "/api/me")
    # @Auth
    proc who_am_i {} { return [jstr [dict get [::lyn::auth::user] name]] }
}
```

A request with `Authorization: Bearer <token>` is signed in. The claim `sub` is the user's `id`; `email`, `role` and `name` are taken over
too.

- For one purpose: `::lyn::auth::issue_token $claims 900 reset`, read with `::lyn::auth::verify_token $token reset`, which is an error when
  the token isn't good.
- `::lyn::auth::revoke_token $jti` ends one, `::lyn::auth::revoke_user_tokens $id` all of a user. Which ones is in a file beside the
  database's (`database/app.sqlite-revoked`), so it goes for every process of the app and after a restart. An app without a database names
  a file with `::lyn::auth::configure -revocationFile storage/revoked.sqlite`; without either, the server's memory has them until it stops.
  - Where the file is there and can't be read, every token is refused and the server's log says why. Delete the file to begin a new
    list: the tokens in it that haven't expired are good again then, unless `APP_KEY` changes too.

## OAuth

```tcl
# ui/api/github.lynt
namespace eval shop::api {
    # @Route("GET", "/auth/github")
    proc github_start {} { return [::lyn::oauth::redirect github] }

    # @Route("GET", "/auth/github/back")
    proc github_back {req} {
        set who [::lyn::oauth::callback github $req]
        if {[dict get $who email] eq ""} { ::lyn::throw_http 403 "Please confirm your email address at GitHub first" }
        set rows [::lyn::db::query {SELECT id, name FROM users WHERE email = ?} [list [dict get $who email]]]
        if {[llength $rows] == 0} { return [::lyn::http::response_redirect /join] }
        ::lyn::auth::login [lindex $rows 0] $req
        return [::lyn::http::response_redirect /account]
    }
}
```

```tcl
# app/oauth.tcl
::lyn::oauth::provider github [dict create \
    client_id [::lyn::env::get GITHUB_ID] \
    client_secret [::lyn::env::get GITHUB_SECRET] \
    redirect_uri https://shop.example/auth/github/back]
```

Lyn knows `google`, `github`, `microsoft` and others by name; for another one give `authorize_url`, `token_url` and `userinfo_url` too. State
and PKCE are made and checked. `email` is there only if the provider says that it checked the address. Otherwise it is in
`unverified_email`, always so with Microsoft: don't look up accounts by that.
