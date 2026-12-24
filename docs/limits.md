# Limits

What version 0.3.1 doesn't do, or does differently than you may expect.

## One process

- The server is one Tcl process with one thread. While it waits for another server (mail, S3, OAuth, a service, `::lyn::outbound::request`),
  or works on a long query, all other visitors wait too. Send mail with `::lyn::mailer::queue` and put slow work into
  [jobs](queue-and-schedule.md), which run in a process of their own.
- Sessions, rate limits, ended tokens and the memory cache are in its memory. A restart signs everybody out, and two servers don't share them.
  Only the cache can move to [Redis](cache.md#redis).
- Requests are answered one after another. A handler that waits with `vwait` keeps the next ones waiting, and one that waits for an answer of
  its own server never gets it.
- Uploads are held in memory while they arrive.

## Accounts

- Without a [`-sessionUserResolver`](auth-and-middleware.md#signing-in) the session keeps a copy of the account from the sign-in. A changed
  role, or an account that you delete, counts only at the next sign-in. Set a resolver.
- A page's guard is asked at the page's address. Using a guarded page as a tag in another one is an error.

## The language of `.lynt`

- The browser can follow only [a part of Tcl](browser-stdlib.md#tcl-that-follows-state): `if`, `expr`, `string` and a few others. Loops and your
  own procs run once, on the server. Use `[derived {…}]` for JavaScript instead.
- Names of components and server functions are unique in an app, whatever their namespace.
- No `<div {...attributes}>`, no `async` and `await`, no raw HTML in markup.
- Types are checked for the parameters of pages, endpoints, server functions and components only.

## Server

- SQLite only. There is no builder for tables: migrations are SQL.
- Live updates ask the server from time to time; there are no WebSockets.
- No HTTP/2, compression, range requests or kept connections. A web server in front can add the first two, and HTTPS.
- No `Content-Security-Policy` [until you set one](security.md#headers), and no nonces for scripts.
- Failed jobs aren't tried again by themselves. `lynt queue:work` and `lynt schedule:run` stop when they are done: cron has to start them.
- Scheduled times are UTC.
- Mail has no attachments and no copies (cc, bcc).
- SQLite is the only database.
- There are no workflows and no traces, so Studio doesn't have their tabs.
- Links to files on a local disk need [an endpoint of yours](uploads-and-storage.md#an-upload).
- The connection to Redis isn't encrypted.

## Tools

- Changes in `.tcl` files need a restart of `lynt serve`.
- `lynt new` has one kind of app.
- Tcl 8.5 can't open folders and files whose names have characters such as emojis. Tcl 8.6 and 9 can.
- The language server shows errors and completes a few names; it has no definitions or hover texts. The [VS Code extension](editors.md#vs-code) doesn't know `.ltcl` files yet.

## Not tested

The tests run in CI with Tcl 8.6 on Ubuntu (x86-64 and ARM64), with Tcl 9.0 on Ubuntu and with Tcl 8.5.9 on macOS. Windows isn't tested, nor
real S3, SMTP, Redis and OAuth services: the tests use stand-ins on the same computer.
