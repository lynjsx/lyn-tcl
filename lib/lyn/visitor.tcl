# lib/lyn/visitor.tcl — Whether a request comes from this computer, for what only the developer may use: Lyn Studio, the
# Admin Console without a password, its quick sign-in and hot reloading.
#
# A connection from 127.0.0.1 isn't enough: a tunnel (ngrok, cloudflared) or a reverse proxy runs on this computer too, and
# connects from 127.0.0.1 for a visitor anywhere. Most say who they connect for in a header, so every address in such a header
# has to be this computer's as well. Headers can only make a visitor less local: one who connects from elsewhere and sends
# `X-Forwarded-For: 127.0.0.1` stays remote.
#
# What passes on no address can't be told from a local browser: raw TCP (`ssh -R`, `ngrok tcp`), and a proxy that isn't set to
# send X-Forwarded-For, such as nginx with only `proxy_pass`.

namespace eval ::lyn::visitor {
    # Headers in which proxies name the visitor's address, the ones of most use to say why first
    variable address_headers {x-forwarded-for x-real-ip cf-connecting-ip true-client-ip x-client-ip x-cluster-client-ip fly-client-ip}

    # Whether an address is this computer's: 127.0.0.0/8 or ::1, also written ::ffff:127.0.0.1
    proc is_loopback {address} {
        set a [string tolower [string trim $address]]
        if {$a eq "localhost"} { return 1 }
        if {[regexp {^(?:0*:)*:?ffff:([0-9.]+)$} $a -> v4]} { set a $v4 }
        if {[regexp {^127\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$} $a -> b c d]} {
            foreach n [list $b $c $d] { if {[scan $n %d] > 255} { return 0 } }
            return 1
        }
        return [regexp {^(?:::0*1|(?:0{1,4}:){7}0{0,3}1)$} $a]
    }

    # The name in a Host header, in small letters, without its port or IPv6 brackets; "" when there is none
    proc host_name {host} {
        set h [string tolower [string trim $host]]
        if {[string index $h 0] eq "\["} {
            set end [string first "\]" $h]
            return [expr {$end <= 1 ? "" : [string range $h 1 [expr {$end - 1}]]}]
        }
        if {[llength [split $h :]] == 2} { set h [lindex [split $h :] 0] }
        return $h
    }

    # Whether a Host header names this computer: localhost, *.localhost, 127.0.0.1 or [::1], with any port
    proc is_local_host {host} {
        set name [host_name $host]
        return [expr {$name ne "" && ($name eq "localhost" || [string match "*.localhost" $name] || [is_loopback $name])}]
    }

    # Whether a Host header is an address and no name
    proc is_address {name} {
        return [expr {[regexp {^[0-9]{1,3}(?:\.[0-9]{1,3}){3}$} $name] || ([string first : $name] >= 0 && [regexp {^[0-9a-f:.]+$} $name])}]
    }

    # {name value …} as they were sent: twice the same name is twice in it, which the request's `headers` can't tell
    proc sent {req} { return [expr {[dict exists $req sentHeaders] ? [dict get $req sentHeaders] : [dict get $req headers]}] }

    # A name as servers and programs behind a proxy may read it: X_Forwarded_For and X.Forwarded.For are X-Forwarded-For
    proc _name {name} { return [regsub -all {[^a-z0-9]} [string tolower $name] -] }

    # Addresses, maybe with a port. Anything else ("unknown", "_hidden") counts as remote. The rightmost remote one, or "":
    # the last proxy knows best who it connected for
    proc _remote_hop {hops} {
        set found ""
        foreach hop $hops {
            set hop [string trim $hop " \t\""]
            if {$hop eq ""} { continue }
            # The address alone, 192.0.2.1:4711 or [2001:db8::1]:4711. Anything more isn't an address: a quote the visitor left
            # open can swallow what the proxy added after it
            set address $hop
            if {[regexp {^(?:\[([^\[\]]+)\]|([^:\[\]]+))(?::[0-9]+)?$} $hop -> v6 v4]} { set address $v6$v4 }
            if {![is_loopback $address]} { set found $hop }
        }
        return $found
    }

    # The header that says the request was made for someone elsewhere, as "Name: value", or ""
    proc remote_header {headers} {
        variable address_headers
        set host ""
        foreach {name value} $headers { if {[string tolower $name] eq "host" && $host eq ""} { set host [host_name $value] } }
        set found [dict create]
        foreach {name value} $headers {
            set value [string trim $value]
            set key [_name $name]
            if {$value eq ""} { continue }
            # No header has such a name
            if {[regexp {\s} $name]} { dict set found folded "[string trim $name]: $value"; continue }
            # An address header with something in front of its name is one, too: two lines that a server made one
            if {[regexp "^.*?([join $address_headers |])\$" $key -> which]} {
                if {[_remote_hop [split $value ,]] ne ""} { dict set found $which $value }
            } elseif {$key eq "forwarded"} {
                set hops [list]
                foreach {_ hop} [regexp -all -inline -nocase {(?:^|[;,])\s*for\s*=\s*("[^"]*"|[^;,\s]*)} $value] { lappend hops $hop }
                if {[_remote_hop $hops] ne ""} { dict set found forwarded $value }
            } elseif {$key eq "x-forwarded-host"} {
                # A tunnel that asks for localhost here tells the name the visitor used
                foreach n [split $value ,] {
                    set n [string trim $n " \t\""]
                    if {$n ne "" && ![is_local_host $n] && [host_name $n] ne $host} { dict set found $key $value }
                }
            }
        }
        foreach key [concat $address_headers [list forwarded x-forwarded-host folded]] {
            if {![dict exists $found $key]} { continue }
            set value [string range [dict get $found $key] 0 99]
            if {$key eq "folded"} { return $value }
            return "[join [_capitals [split $key -]] -]: $value"
        }
        return ""
    }

    proc _capitals {words} {
        set out [list]
        foreach w $words { lappend out [string toupper $w 0 0] }
        return $out
    }

    # Any header that a proxy or tunnel adds, whatever it says; "" when there is none. For the quick sign-in, which is for a
    # browser that connects to the server itself
    proc forwarding_header {headers} {
        foreach {name value} $headers {
            if {[string trim $value] eq ""} { continue }
            if {[regexp {^(?:forwarded|via|x-forwarded(?:-.*)?|x-original-.*|x-real-ip|x-client-ip|x-cluster-client-ip|cf-.*|true-client-ip|fly-client-ip|x-envoy-external-address)$} [_name $name]]} {
                return "[string trim $name]: [string range [string trim $value] 0 99]"
            }
        }
        return [remote_header $headers]
    }

    # The address that connected. `remoteAddr` is another one behind a proxy that the app trusts: whoever may send that header
    # would choose where they come from
    proc peer {req} { return [expr {[dict exists $req peerAddr] ? [dict get $req peerAddr] : [dict get $req remoteAddr]}] }

    proc is_local {req} {
        return [expr {[is_loopback [peer $req]] && [remote_header [sent $req]] eq ""}]
    }

    # For a refusal: why the visitor isn't this computer, or ""
    proc reason {req} {
        set header [remote_header [sent $req]]
        if {$header eq "" && [is_loopback [peer $req]]} { return "" }
        set how [expr {$header eq "" ? "comes from another computer ([peer $req])" : "is from another computer, or came through a proxy or tunnel ($header)"}]
        return "This request $how: open it at localhost, on the port `lynt serve` shows"
    }

    # Whether a tool for the developer answers to a Host: this computer's names, any address, and the names that were allowed.
    # A page of another site can point its own name here. "" when it does, else the name
    proc unknown_host {host allowed} {
        set name [host_name $host]
        if {$name eq "localhost" || [string match "*.localhost" $name] || [is_address $name]} { return "" }
        foreach a $allowed { if {$name ne "" && [host_name $a] eq $name} { return "" } }
        return [expr {$name eq "" ? "(none)" : $name}]
    }

    # Why a request is another site's, or "". A page of this one sends no Origin, or this Host. "null" is what a sandboxed frame
    # sends, and this page itself where the browser hides where it came from: the browser says which of the two it is
    proc other_site {req} {
        set site [string tolower [string trim [::lyn::http::header $req Sec-Fetch-Site ""]]]
        if {$site eq "cross-site"} { return "Lyn's tools don't answer requests from other sites. Open the address yourself." }
        set origin [string trim [::lyn::http::header $req Origin ""]]
        if {$origin eq "" || ([string tolower $origin] eq "null" && $site in {same-origin none})} { return "" }
        set from [::lyn::http::normalized_origin_host_port $origin]
        set to [::lyn::http::normalized_host_header [::lyn::http::header $req Host ""] [expr {[string match -nocase https:* $origin] ? 443 : 80}]]
        if {$from ne "" && $from eq $to} { return "" }
        return "This request is from another site ($origin)"
    }

    # The names of a setting with commas, LYN_STUDIO_HOSTS=a.test,b.test
    proc names {setting} {
        set out [list]
        foreach n [split $setting ,] { if {[string trim $n] ne ""} { lappend out [string trim $n] } }
        return $out
    }
}
