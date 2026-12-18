# Building and Deploying

There is nothing to build: the server compiles the `.lynt` files when it starts. Copy two folders to the machine, Lyn and your app, and check
the app there:

```bash
apt install tcl libsqlite3-tcl curl openssl
lynt check /srv/shop
lynt migrate /srv/shop
```

## Run

```ini
# /etc/systemd/system/shop.service
[Service]
ExecStart=/opt/lyn-tcl/bin/lynt serve /srv/shop --port=8080
Environment=APP_ENV=production
EnvironmentFile=/etc/shop.env
Restart=always
User=shop

[Install]
WantedBy=multi-user.target
```

`/etc/shop.env` holds `APP_KEY=…` (from `openssl rand -hex 32`) and your other secrets, readable by root only. The user `shop` must be able to
write to the folder of the database.

Jobs and scheduled tasks run beside it, once a minute:

```text
* * * * * /opt/shop-minute.sh
```

```sh
# /opt/shop-minute.sh
set -a
. /etc/shop.env
APP_ENV=production
/opt/lyn-tcl/bin/lynt schedule:run /srv/shop
/opt/lyn-tcl/bin/lynt queue:work /srv/shop
/opt/lyn-tcl/bin/lynt queue:work /srv/shop --queue=mail
```

`set -a` hands the variables on to `lynt`. Without `APP_ENV=production` mail would go to a log file.

## HTTPS

Put a web server in front. With Caddy:

```text
shop.example.com {
    reverse_proxy 127.0.0.1:8080
}
```

And tell Lyn to believe it, or every visitor has the proxy's address:

```tcl
# bootstrap.tcl
namespace eval shop {
    proc boot {app dir} {
        ::lyn::app::use $app [list ::lyn::middleware::trusted_proxies_mw {127.0.0.1 ::1}]
    }
}
```

```json
{ "bootstrap": "bootstrap.tcl", "boot": "::shop::boot" }
```

The proxy can also compress pages and speak HTTP/2, which Lyn doesn't.

## What production mode changes

| | Development | Production |
| --- | --- | --- |
| Studio, hot reloading | on, for this computer | don't exist |
| Errors | The message, and the Tcl trace in the log | "Internal Server Error"; the message is in the log |
| Session cookie | `Secure` over HTTPS | always `Secure`: sign-ins need HTTPS, or `localhost` |
| Mail without a server | goes to a log file | an error |
| Admin console | `--admin`: open for this computer | asks for a sign-in |

## Limits of the server

| | |
| --- | --- |
| Connections at the same time | 1000 |
| A request's head, and each pause in its body | 30 seconds |
| A server function call | 1 MB, 100 in a batch |
| Other JSON | 1 MB |
| A form with files | 50 MB, 64 parts |

## Logs

Errors go to stderr, so `journalctl -u shop` has them. Times are UTC:

```text
2026-12-18 17:39:23 500 GET /orders: no such table: orders
```

## One process

The server is one Tcl process that answers one request after the other. Sessions, rate limits, the list of ended tokens and the memory cache
live in it: they are gone after a restart, and a second server doesn't know them. Behind a load balancer send each visitor to the same one,
and use [Redis](cache.md#redis) for the cache. [Limits](limits.md#one-process) has more.

## Update

```bash
git -C /opt/lyn-tcl pull
lynt check /srv/shop && lynt migrate /srv/shop && systemctl restart shop
```

A restart signs everybody out.
