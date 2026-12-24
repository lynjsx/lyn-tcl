# Security

## Check these first

1. `APP_ENV=production` and an `APP_KEY` of your own (`openssl rand -hex 32`) wherever others can reach the app, test sites included.
2. Every `# @Server` proc and endpoint that isn't for everybody has a guard. A guard on the page isn't enough:
   [Guards](auth-and-middleware.md#guards).
3. Arguments are checked: whose order is it, is the number allowed? Types are checked by Lyn, all else is up to you.
4. A `-sessionUserResolver` is set, so that a blocked account or a changed role counts at once: [Signing in](auth-and-middleware.md#signing-in).
5. State, `[context]`, `[live]`, what functions return and every variable that markup reads can be read by the visitor, shown or not:
   [What goes to the browser](components.md#what-goes-to-the-browser). Give them fields, not whole rows.
6. HTTPS in front, with the proxy named: [below](#behind-a-proxy).

## What Lyn does

| | |
| --- | --- |
| Text in markup | Escaped. There is no attribute for raw HTML, and `javascript:` addresses are refused. `Page::head` is the exception: it takes HTML as it is |
| Server functions | Only those that a handler calls answer. They take `POST` with JSON and `X-Lyn-Rpc: 1` from the same site, with at most 1 MB and 64 levels. Types of arguments are checked |
| Other sites | `POST`, `PUT`, `PATCH` and `DELETE` are refused when a page of another site sent them |
| Guards | One that is misspelled, also only in small letters, or stands where nobody asks it, is a compile error. A middleware that isn't registered refuses |
| Sessions | Random id, `HttpOnly`, `SameSite=Lax`, `Secure` in production and over HTTPS; a new id at each sign-in |
| Forms | At most 1 MB, a form with files 50 MB. What is larger is refused before it is read |
| Settings | An `.env` that is there and can't be read stops the app: it may be the one that says `APP_ENV=production`. A name in `APP_ENV` that Lyn doesn't know counts as production |
| Passwords | PBKDF2 with SHA-256, 600,000 rounds, compared in constant time. The hash never leaves with `::lyn::auth::user` |
| SQL | Values go separately from the text; names of tables and columns are checked |
| Files | Paths can't leave `public` or a disk's folder. Files that start with a dot aren't served |
| Mail | No line breaks in addresses and subjects; certificates are checked |
| Redirects | Stay on the site, unless you say otherwise. An address with a control character is refused in every case |
| Errors | The visitor reads "Internal Server Error". Only a browser on [this computer](#your-development-server) gets the message, while you develop. There, in Studio and in the Admin Console it has no passwords of addresses and no secret settings |
| Studio, hot reloading | For [this computer](#your-development-server), never in production. [What Studio keeps](studio.md#activity) of mails is for your user only |
| Demos of others' components | Run only [where the system confines them](studio.md#the-ui-kit-and-the-online-explorer) |
| Admin console | In production always with a sign-in; ten tries a minute, new session at each one, out at once when the account changes |

## Headers

Every answer has `X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY`, `Referrer-Policy: strict-origin-when-cross-origin` and
`Cross-Origin-Opener-Policy: same-origin`; over HTTPS `Strict-Transport-Security` for a year, with subdomains.

There is no `Content-Security-Policy` until you set one. This one fits apps without code from elsewhere. Pages carry their own scripts, so they
need `'unsafe-inline'`:

```tcl
# app/boot.tcl
namespace eval app {
    proc boot {appId rootDir} {
        ::lyn::app::use $appId [list ::lyn::middleware::trusted_proxies_mw {127.0.0.1 10.0.0.0/8}]
        ::lyn::app::use $appId [list ::lyn::middleware::security_headers_mw {
            csp "default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; img-src 'self' data: https:; frame-ancestors 'none'"
            frameOptions SAMEORIGIN
        }]
    }
}
```

```json
{ "bootstrap": "app/boot.tcl" }
```

| Option | Default |
| --- | --- |
| `csp` | none |
| `frameOptions` | `DENY` |
| `referrerPolicy` | `strict-origin-when-cross-origin` |
| `coop` | `same-origin` |
| `hstsMaxAge` | 31536000 seconds. `0`: no such header |
| `nosniff` | `1` |

## Behind a proxy

`trusted_proxies_mw`, as above, takes addresses and ranges. Only requests from these may say who the visitor is (`X-Forwarded-For`) and that
HTTPS was used (`X-Forwarded-Proto`). Without it every visitor has the proxy's address, so they share one rate limit.

The proxy has to send them: nginx needs `proxy_set_header Host $host;` and
`proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;`, Apache `ProxyPreserveHost On`; Caddy does it by itself.

## Your development server

Studio, hot reloading, the Admin Console while nothing says who may come in, and its [sign-in with one click](admin.md#signing-in-with-one-click)
answer only you, at this computer, and only you read the message of an error:

- The connection comes from this computer. `trusted_proxies_mw` has no say in that.
- No header names a visitor elsewhere. Lyn reads `X-Forwarded-For`, `X-Real-IP`, `CF-Connecting-IP`, `True-Client-IP`, `X-Client-IP`,
  `X-Cluster-Client-IP`, `Fly-Client-IP`, `Forwarded` and `X-Forwarded-Host`, which tunnels such as ngrok and cloudflared send. The refusal
  names the one it found.

A `guard` of your own on Studio or the console decides alone, so check there who may come in. It doesn't open the messages of errors.

**What Lyn can't detect:** whatever passes on no address looks like your own browser, and opens these tools to its visitors. Never put one of
these in front of a development server that others can reach:

- A forwarded TCP port: `ssh -R`, `ngrok tcp`, a port that your router forwards to a program on this computer.
- A proxy that isn't set to say who it connects for, such as nginx with only `proxy_pass`.

A proxy on your own computer has to send the visitor's address and keep the Host. nginx needs these lines; Apache needs
`ProxyPreserveHost On`; Caddy does both by itself:

```text
proxy_set_header Host $host;
proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
```

A proxy that sends `Via` or `X-Forwarded-Proto` and no address is refused.

## Requests to other servers

```tcl
# app/preview.tcl
namespace eval shop {
    # A visitor gave the address: servers inside your own network are refused
    proc page_title {url} {
        set res [::lyn::outbound::request GET $url {} "" 5000]
        if {![regexp -nocase {<title>([^<]*)} [dict get $res body] -> title]} { return $url }
        return $title
    }
}
```

Redirects aren't followed. `::lyn::outbound::request $method $url $headers $body $timeout 1` lets a call into your own network.
`::lyn::outbound::validate_url $url` makes no request and only looks at how the address is written: a name that belongs to a server inside your
network passes it.

## Secrets

`APP_KEY` signs tokens, OAuth state and storage links. There is no default: without one of at least 32 bytes these calls fail. Changing it
ends all tokens and links. Keep `.env` out of version control (`lynt new` writes a `.gitignore`).

## Reporting a problem

See [SECURITY.md](../SECURITY.md).
