# JSON Endpoints and Validation

Pages and their handlers need no endpoints: they use [server functions](components.md#server-functions). Endpoints are for other programs,
downloads and uploads. An endpoint is a proc with `# @Route` and a method, in any `.lynt` file:

```tcl
# ui/api/orders.lynt
namespace eval shop::api {
    # @Route("GET", "/api/orders/{id}")
    proc show_order {id:int} {
        set rows [::lyn::db::query {SELECT id, name, count FROM orders WHERE id = ?} [list $id]]
        if {[llength $rows] == 0} { ::lyn::throw_http 404 "There is no such order" }
        return [::lyn::json::from_dict [lindex $rows 0] {id count}]
    }

    # @Route("GET", "/api/orders")
    proc list_orders {{page:int 1} {q:string ""}} {
        set rows [::lyn::db::query {SELECT id, name, count FROM orders WHERE name LIKE ? LIMIT 20 OFFSET ?} [list "%$q%" [expr {($page - 1) * 20}]]]
        return [::lyn::json::from_rows $rows {id count}]
    }

    # @Route("POST", "/api/orders")
    # @Permission("orders.add")
    # @RateLimit(30, 60)
    proc add_order {name:string count:int} {
        set clean [::lyn::validator::validate [dict create name $name count $count] {
            name  required|min:2|max:80
            count integer|min:1
        }]
        set id [::lyn::db::insert_get_id {INSERT INTO orders (name, count) VALUES (?, ?)} [list [dict get $clean name] [dict get $clean count]]]
        return [::lyn::http::response_json [obj id [jint $id]] 201]
    }
}
```

```sql
-- database/migrations/20260101_120000_create_orders.sql
-- UP
CREATE TABLE orders (id INTEGER PRIMARY KEY, name TEXT NOT NULL, count INTEGER NOT NULL);

-- DOWN
DROP TABLE orders;
```

```bash
curl 'localhost:8080/api/orders?q=tea&page=2'
curl -H 'Authorization: Bearer …' -H 'Content-Type: application/json' \
  -d '{"name": "Sencha", "count": 2}' localhost:8080/api/orders
```

Parameters are filled by name: from the path, the query and the JSON body. Their types are checked: `/api/orders/x` is a 404, and a text in
the body or the query where a number belongs is a 400. A `POST`, `PUT`, `PATCH` or `DELETE` with a body has to be JSON, else it gets 415.

## The request

A parameter with the name `req` gets the whole request. Such an endpoint also takes forms and [uploads](uploads-and-storage.md).

```tcl
# ui/api/trace.lynt
namespace eval shop::api {
    # @Route("GET", "/api/trace")
    proc trace_request {req} {
        return [obj \
            from [jstr [dict get $req remoteAddr]] \
            agent [jstr [::lyn::http::header $req user-agent unknown]] \
            theme [jstr [::lyn::http::cookie $req theme light]]]
    }
}
```

| | |
| --- | --- |
| `[dict get $req query]` | The query, as a dict |
| `[::lyn::http::json_body $req]` | The JSON body |
| `[dict get $req formFields]`, `[dict get $req files]` | A posted form and its files. A parameter `photo:file` gets one of them: [an upload](uploads-and-storage.md#an-upload) |
| `[dict get $req body]` | The body as bytes |
| `[::lyn::http::header $req x-trace ""]` | A header, or the last argument |
| `[::lyn::http::cookie $req theme light]` | A cookie |
| `[dict get $req remoteAddr]` | The visitor's address, through [trusted proxies](security.md#behind-a-proxy) |
| `[::lyn::auth::user]` | Who is signed in: [Auth](auth-and-middleware.md) |

## The response

| Return | Gives |
| --- | --- |
| A `::lyn::json::` value or a text | JSON |
| `[::lyn::http::response_json $value 201]` | JSON with a status |
| `[::lyn::http::response_text "a,b\r\n"]` | Plain text |
| `[::lyn::http::response_html $html]` | HTML as it is. Escape what comes from visitors with `::lyn::html::escape`, or better, make it a page |
| `[::lyn::http::response_redirect /login]` | 302. Other sites only with `[::lyn::http::response_redirect $url 302 1]` |
| `[::lyn::http::response 204]` | Any status, with headers and a body: `response 200 {{Content-Type image/png}} $bytes` |
| `[dict merge [::lyn::http::response 200 $headers $bytes] {bytes 1}]` | A stored file whose type is text, such as a CSV: without `bytes 1` Lyn encodes a body of a text type as UTF-8 again |
| `[::lyn::http::set_header $res Cache-Control no-store]` | The same response with a header |

Stop with `::lyn::throw_http 409 "Somebody was faster"`: the answer is `{"error": "Somebody was faster"}`.

## Validation

`::lyn::validator::validate values rules` gives the values that have rules, and nothing else. If one is wrong, the answer is status 422:

```json
{ "error": "The name field is required.", "data": { "errors": { "name": "The name field is required." } } }
```

In a handler that is `err.data.errors.name`: [Form with errors per field](snippets.md#form-with-errors-per-field).

Rules are joined with `|`. A rule that doesn't exist is an error.

| Rule | |
| --- | --- |
| `required` | Not missing and not blank |
| `nullable` | It may be missing or empty. Without it an empty field breaks rules such as `email` and `min` |
| `sometimes` | The rules count only if the field is there |
| `string`, `integer` or `int`, `numeric` or `float`, `boolean` or `bool`, `array` | The kind of value |
| `email`, `url`, `date`, `alpha`, `alpha_num` | |
| `min:2`, `max:80`, `between:2,80` | Characters; the value with `integer` or `numeric`; the length with `array` |
| `in:small,large`, `not_in:root` | One of these, none of these |
| `regex:^[A-Z]{3}$` | A Tcl pattern. The rule can't have a `\|` inside |
| `confirmed` | The field `<name>_confirmation` says the same |
| `same:other`, `different:other` | Compared with another field |

## Posts from other sites

A browser tells where a request comes from, and the server refuses changes (`POST`, `PUT`, `PATCH`, `DELETE`) that another site started, with
403. Programs such as curl send no origin and get through, so protect what matters with a sign-in or a token.

## CORS

```tcl
# app/boot.tcl
namespace eval app {
    proc boot {appId rootDir} {
        ::lyn::app::use $appId [list ::lyn::middleware::cors_mw {origins https://partner.example methods "GET, OPTIONS"}]
    }
}
```

```json
{ "bootstrap": "app/boot.tcl" }
```

| Option | Default |
| --- | --- |
| `origins` | None. `*` is everybody |
| `methods` | `GET, POST, PUT, PATCH, DELETE, OPTIONS` |
| `headers` | `Content-Type, Authorization, X-CSRF-Token, X-Lyn-Rpc` |
| `credentials` | `0`. `1` lets cookies through, and can't go with `*` |
