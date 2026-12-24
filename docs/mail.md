# Mail

```tcl
# ui/pages/join.lynt
namespace eval shop::pages {
    # @Server
    # @RateLimit(5, 60)
    proc join_list {email:string} {
        ::lyn::validator::validate [dict create email $email] {email required|email}
        ::lyn::mailer::queue [dict create \
            to $email \
            subject "Welcome" \
            text "Good to have you here." \
            html "<p>Good to have you <b>here</b>.</p>"]
        return "Please look into your mailbox"
    }

    proc Join {} {
        set email [state ""]
        set answer [state ""]
        return (
            <p>
                <input type="email" value={$email} onInput={e => $email = e.target.value} />
                <button onClick={() => $answer = join_list($email)}>Join</button>
                {$answer}
            </p>
        )
    }
}
```

| Command | |
| --- | --- |
| `::lyn::mailer::send $message` | Now; the visitor waits |
| `::lyn::mailer::queue $message` | With `lynt queue:work --queue=mail`. Needs the database |

| Key of a message | |
| --- | --- |
| `to` | An address, or a list of them |
| `subject`, `text`, `html` | `text`, `html` or both |
| `from` | Without it: `::lyn::mailer::default_from` |

Addresses and subjects with a line break are errors, so nobody adds recipients of their own. Escape what visitors wrote with
`::lyn::html::escape` before it goes into `html`.

`to` and `from` may have a name: `Maya Lin <maya@example.com>`. With a quote, `<` or `>` in it, it has to stand in quotes:
`"Lin <tea>" <maya@example.com>`, with a `\` before a quote or a `\` of its own. What ends with `<address>` is one recipient, whatever its name
says, so a name that a visitor chose never adds another. Text may have any character.

There are no copies (`cc`, `bcc`), no `reply_to`, no `headers` of your own and no `attachments`. A message that has one of these goes out without
it, and the log says so.

While you develop, [Lyn Studio](studio.md#activity) → **Activity → Sent Mail** shows the last 50 mails that the app sent, logged or failed to
send, also those of `lynt queue:work`.

## The server

```tcl
# app/boot.tcl
::lyn::mailer::default_from shop@example.com "Tea shop"
if {[::lyn::env::is_production]} {
    ::lyn::mailer::use_smtp smtp.example.com 587 [dict create user shop password [::lyn::env::get MAIL_PASSWORD]]
} else {
    ::lyn::mailer::use_log [file join [file dirname [info script]] .. mail.txt]
}
```

| Option of `use_smtp` | Default | |
| --- | --- | --- |
| `user`, `password` | none | |
| `tls` | `starttls` | `implicit` for port 465, `none` without encryption |
| `caFile` | the system's | A certificate authority of your own |
| `timeout` | `30` | Seconds |

The server's certificate is checked. `curl` sends the message. Without a server, `send` is an error in production, and while developing it only
writes to the log.

## In tests

```tcl
# tests/mail_test.tcl
source [file join $::env(LYN_TCL) lib lyn lyn.tcl]
::lyn::mailer::fake
::lyn::mailer::default_from shop@example.com
::lyn::mailer::send [dict create to ann@example.com subject Welcome text Hi]

set mail [lindex [::lyn::mailer::sent] 0]
if {[dict get $mail to] ne "ann@example.com"} { error "sent to [dict get $mail to]" }
puts ok
```
