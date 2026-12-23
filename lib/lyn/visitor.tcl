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

    # Whether the text is pairs such as for=192.0.2.1;host="a.example:80", with ; or , between them, and nothing else
    proc _is_forwarded {value} {
        set pair {[ \t]*(?:[!#$%&'*+.^_`|~0-9A-Za-z-]+[ \t]*=[ \t]*(?:"[^"\\]*"|[^\s",;=]+)[ \t]*)?}
        return [regexp "^${pair}(?:\[;,\]${pair})*\$" $value]
    }

    # Why this request isn't the developer's at this computer, or "". It starts from the address that connected (peerAddr),
    # never from the one that trusted_proxies_mw takes from a header, and reads the headers as they were sent, each of them
    proc elsewhere {req} {
        set peer [expr {[dict exists $req peerAddr] ? [dict get $req peerAddr] : ""}]
        if {![is_loopback $peer]} { return "This request comes from another computer ([expr {$peer eq "" ? "address unknown" : $peer}])" }
        set remote ""; set told 0; set passed ""
        foreach {name value} [dict get $req sentHeaders] {
            set value [string trim $value " \t"]
            if {$value eq ""} { continue }
            # No header has a name with a space in it: that is two lines, which a proxy and a server read differently
            if {[regexp {\s} $name]} { set remote [string range "[string trim $name]: $value" 0 119]; continue }
            # X_Forwarded_For and X.Forwarded.For are X-Forwarded-For to many servers
            set key [regsub -all {[^a-z0-9]} [string tolower $name] -]
            set addresses [list]; set names [list]
            if {$key eq "forwarded"} {
                # Read to its end: a text after a value, an open quote or a name with a space is read in another way elsewhere
                if {![_is_forwarded $value]} { set remote [string range "$name: $value" 0 119] }
                foreach pair [split [string map {; ,} $value] ,] {
                    if {[regexp -nocase {^\s*for\s*=(.*)$} $pair -> hop]} { lappend addresses {*}[_parts $hop] }
                    if {[regexp -nocase {^\s*host\s*=(.*)$} $pair -> asked]} { lappend names {*}[_parts $asked] }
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
        if {$remote ne ""} { return "This request came through a proxy or tunnel for a visitor elsewhere ($remote). Open it at localhost, on the port that `lynt serve` shows" }
        if {$passed ne "" && !$told} { return "This request came through a proxy that doesn't say for whom ($passed). Let it send X-Forwarded-For" }
        return ""
    }

    proc is_local {req} { return [expr {[elsewhere $req] eq ""}] }

    # Whether the request asks for a name of this computer. Every browser and tunnel sends Host: without one it is a local program's
    proc asks_for_this_computer {req} { return [is_local_host [dict get $req host]] }

    # The name in a Host that a tool for the developer doesn't answer to, or "". It answers to this computer's names, to any
    # address, and to the names that were allowed: a page of another site can point its own name here
    proc unknown_host {host allowed} {
        set name [bare $host]
        if {[is_local_host $name] || [is_address $name] || ($name ne "" && $name in [bare_names $allowed])} { return "" }
        return [expr {$name eq "" ? "(none)" : $name}]
    }

    # Why a request is another site's, or "". A page of this one sends no Origin, or this Host. "null" is what a sandboxed frame
    # sends, and this page itself where the browser hides where it came from: the browser says which of the two it is
    proc other_site {req} {
        set site [string tolower [string trim [::lyn::http::header $req Sec-Fetch-Site ""] " \t"]]
        # (what a browser says about its own pages: cross-site, or anything no browser sends, is refused)
        if {$site ni {"" same-origin same-site none}} { return "Lyn's tools don't answer requests from other sites. Open the address yourself." }
        set origin [string trim [::lyn::http::header $req Origin ""] " \t"]
        if {$origin eq "" || ([string tolower $origin] eq "null" && $site in {same-origin none})} { return "" }
        set from [::lyn::http::normalized_origin_host_port $origin]
        set to [::lyn::http::normalized_host_header [::lyn::http::header $req Host ""] [expr {[string match -nocase https:* $origin] ? 443 : 80}]]
        if {$from ne "" && $from eq $to} { return "" }
        return "This request is from another site ($origin)"
    }

    # The names of a setting with commas, LYN_STUDIO_HOSTS=a.test,b.test
    proc names {setting} {
        set out [list]
        foreach n [split $setting ,] { if {[::lyn::util::trim $n] ne ""} { lappend out [::lyn::util::trim $n] } }
        return $out
    }
    proc bare_names {hosts} {
        set out [list]
        foreach h $hosts { lappend out [bare $h] }
        return $out
    }
}
