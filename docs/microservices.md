# Microservices

One project can run in several processes. A `# @Service` above a server function says where it runs:

```tcl
# ui/pages/pay.lynt
namespace eval shop::pages {
    # @Server
    # @Auth
    # @Service("billing")
    proc charge {cents:int} {
        if {$cents <= 0} { ::lyn::throw_http 422 "Nothing to pay" }
        return "[dict get [::lyn::auth::user] name] paid $cents"
    }

    proc Pay {} {
        set answer [state ""]
        return (<p><button onClick={() => $answer = charge(450)}>Pay</button> {$answer}</p>)
    }
}
```

```bash
export LYN_SERVICE_SECRET=…the-same-32-characters-or-more-for-all…
LYN_SERVICE_NAME=billing lynt serve shop --port=8081
LYN_SERVICE_MAP="billing=http://127.0.0.1:8081" lynt serve shop --port=8080
```

The browser talks to port 8080. That process passes `charge` on to the other one and hands back its answer, errors included. Without the two
variables everything runs in one process.

| Variable | |
| --- | --- |
| `LYN_SERVICE_NAME` | This process is the service. It answers signed calls of its own functions, and nothing else |
| `LYN_SERVICE_MAP` | Where the services are: `billing=http://a:8081,http://b:8081;mail=http://c:8082`. Several addresses take turns |
| `LYN_SERVICE_SECRET` | Signs the calls. At least 32 characters |

- A signature covers the names of both services, the function, its arguments, the user, the visitor's address and the time. It holds for a
  minute, and once.
- Guards are asked by the service, for the user who called.
- A service that doesn't answer is an error with status 502: `Service 'billing' didn't answer`. The log says why.
- The caller waits for the answer, and so do its other visitors: [Limits](limits.md#one-process).

`lynt split:plan` lists which function belongs where:

```text
(this app): greet, list_notes
billing: charge, refund
```

## Keys instead of a secret

With one secret each service can sign as any other. With a key pair for the caller they can't:

```bash
lynt service:keygen
```

```tcl
# bootstrap.tcl
# The caller has its private key, the others its public key
if {[::lyn::env::get GATEWAY_PRIVATE_KEY] ne ""} {
    ::lyn::mesh::configure_ed25519 gateway [::lyn::env::get GATEWAY_PRIVATE_KEY] [::lyn::env::get GATEWAY_PUBLIC_KEY]
}
```

A process without `LYN_SERVICE_NAME` signs as `gateway`. This needs `openssl`.
