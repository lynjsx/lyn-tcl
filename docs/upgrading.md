# Upgrading

## After 0.2.1

An app from before starts as it is. `lyn.json` and the folders are now [the same in every Lyn port](project-structure.md); where yours has an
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
- **`lynt new`** refuses every folder that has files in it, not only one with an app.
- **`lynt make Price`** writes to `ui/components`, not to `ui`.
- **Numbers that are text** stay as they are: a text such as `007` or `1e5` in a cache, an attribute or an id was changed to a number before.

### The Admin Console

It has new pages, the same as in every Lyn port. What your app declares with `# @Admin` and `::lyn::admin::register` stays. Different is:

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

- It has new pages and a new API, [described here](studio-api.md). The addresses `/_lyn/studio/api/…` of 0.2.1 that aren't in it are gone.
- As in 0.2.1, it refuses what came through a tunnel or a proxy that says so. Did you ever open the development server through a tunnel? Then
  [read what can't be told apart](studio.md#who-gets-in).
- The value of a secret in `.env` comes only when you ask for it.
