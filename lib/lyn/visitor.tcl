# lib/lyn/visitor.tcl — Whether a request comes from this computer, for what only the developer may use: Lyn Studio, hot
# reloading, the admin console without a login and its quick sign-in.
#
# A connection from 127.0.0.1 isn't enough: a tunnel (ngrok, cloudflared) or a proxy runs on this computer too, and connects
# from there for a visitor anywhere. Most say in a header for whom, so every address in such a header has to be this
# computer's as well. Headers can only make a visitor less local: one who connects from elsewhere stays remote.
#
# What passes on nothing can't be told from a browser here: raw TCP (`ssh -R`, `ngrok tcp`, a port forwarded in a router),
# and a proxy that isn't set to send X-Forwarded-For, such as nginx with only `proxy_pass`.

namespace eval ::lyn::visitor {
    # Whether an address is this computer's: 127.0.0.0/8 or ::1, also as ::ffff:127.0.0.1. Only a whole address is one, not
    # 127.1, 0177.0.0.1, 127.example.com or ::1%lo0
    proc is_loopback {address} {
        set a [string tolower [string trim $address " \t"]]
        if {$a eq "localhost"} { return 1 }
        if {![is_address $a]} { return 0 }
        set ip [::lyn::ip::parse $a]
        if {[lindex $ip 0] == 4} { return [expr {[lindex $ip 1] == 127}] }
        if {[lrange $ip 1 5] ne {0 0 0 0 0}} { return 0 }
        return [expr {[lrange $ip 6 8] eq {0 0 1} || ([lindex $ip 6] == 0xffff && [lindex $ip 7] >> 8 == 127)}]
    }

    proc is_address {a} {
        if {![regexp -nocase {^[0-9a-f:.]+$} $a] || [::lyn::ip::parse $a] eq ""} { return 0 }
        # (010 is 8 to some programs and 10 to others)
        return [expr {![regexp {(?:^|[:.])0[0-9]+(?:\.|$)} [expr {[string first . $a] < 0 ? "" : $a}]]}]
    }

    # The name or address in localhost:80, 127.0.0.1:80 or [::1]:80. What is anything more stays as it is, and is nobody's: a
    # quote that the visitor left open can swallow what the proxy wrote after it
    proc bare {text} {
        set text [string tolower [string trim $text " \t"]]
        regexp {^"(.*)"$} $text -> text
        if {[regexp {^(?:\[([^\[\]]+)\]|([^:\[\]]+))(?::[0-9]+)?$} $text -> v6 name]} { return $v6$name }
        return $text
    }

    # Whether a Host header names this computer: localhost, *.localhost, 127.0.0.1 or [::1], with any port
    proc is_local_host {host} {
        set name [bare $host]
        return [expr {[regexp {^[a-z0-9._-]+\.localhost$} $name] || [is_loopback $name]}]
    }

    # The parts of a list with commas, each without its port; an empty one says nothing
    proc _parts {value} {
        set out [list]
        foreach part [split $value ,] { if {[string trim $part " \t\""] ne ""} { lappend out [bare $part] } }
        return $out
    }

    # Why this request isn't the developer's at this computer, or "". It starts from the address that connected (peerAddr),
    # never from the one that trusted_proxies_mw takes from a header, and reads the headers as they were sent, each of them
    proc elsewhere {req} {
        set peer [expr {[dict exists $req peerAddr] ? [dict get $req peerAddr] : ""}]
        if {![is_loopback $peer]} { return "this request comes from another computer ([expr {$peer eq "" ? "address unknown" : $peer}])" }
        set remote ""; set told 0; set passed ""
        foreach {name value} [dict get $req sentHeaders] {
            set value [string trim $value " \t"]
            if {$value eq ""} { continue }
            # X_Forwarded_For and X.Forwarded.For are X-Forwarded-For to many servers
            set key [regsub -all {[^a-z0-9]} [string tolower $name] -]
            set addresses [list]; set names [list]
            if {$key eq "forwarded"} {
                foreach pair [split [string map {; ,} $value] ,] {
                    if {[regexp -nocase {^\s*for\s*=(.*)$} $pair -> hop]} { lappend addresses {*}[_parts $hop] }
                }
            } elseif {[regexp {(?:forwarded-for|real-ip|connecting-ip|client-ip)$} $key]} {
                # X-Real-IP, CF-Connecting-IP, True-Client-IP, X-Client-IP, X-Cluster-Client-IP, Fly-Client-IP, X-Original-Forwarded-For …
                set addresses [_parts $value]
            } elseif {$key eq "x-forwarded-host"} {
                # A tunnel that asks for localhost says here which name the visitor used
                set names [_parts $value]
            } elseif {$key ne "via" && ![string match x-forwarded-* $key]} { continue }
            set shown [string range "$name: $value" 0 119]
            if {$passed eq ""} { set passed $shown }
            foreach a $addresses { if {[is_loopback $a]} { set told 1 } else { set remote $shown } }
            foreach n $names { if {![is_local_host $n] && $n ne [bare [dict get $req host]]} { set remote $shown } }
        }
        if {$remote ne ""} { return "this request came through a proxy or tunnel for a visitor elsewhere ($remote). Open it at localhost, on the port that `lynt serve` shows" }
        if {$passed ne "" && !$told} { return "this request came through a proxy that doesn't say for whom ($passed). Let it send X-Forwarded-For" }
        return ""
    }
}
