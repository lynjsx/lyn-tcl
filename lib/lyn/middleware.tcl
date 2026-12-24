# lib/lyn/middleware.tcl — Middleware Pipeline, SecurityHeaders (H-05), CORS, CSRF, TrustedProxies & Outbound HTTP (H-31)

namespace eval ::lyn::middleware {
    variable named_registry [dict create]

    proc reset {} {
        variable named_registry
        set named_registry [dict create]
    }

    proc register_named {name cmd} {
        variable named_registry
        dict set named_registry $name $cmd
    }

    proc get_named {name} {
        variable named_registry
        if {[dict exists $named_registry $name]} { return [dict get $named_registry $name] }
        return ""
    }

    proc run {req middlewares coreCmd} {
        if {[llength $middlewares] == 0} {
            return [uplevel #0 [list {*}$coreCmd $req]]
        }
        set mw [lindex $middlewares 0]
        set rest [lrange $middlewares 1 end]
        set nextCmd [list ::lyn::middleware::run_next $rest $coreCmd]
        return [uplevel #0 [list {*}$mw $req $nextCmd]]
    }

    proc run_next {rest coreCmd req} {
        return [run $req $rest $coreCmd]
    }

    # H-05: Default Security Headers (HSTS strictly HTTPS-only)
    proc apply_security_headers {res req {opts {}}} {
        set nosniff [expr {[dict exists $opts nosniff] ? [dict get $opts nosniff] : 1}]
        set frame [expr {[dict exists $opts frameOptions] ? [dict get $opts frameOptions] : "DENY"}]
        set ref [expr {[dict exists $opts referrerPolicy] ? [dict get $opts referrerPolicy] : "strict-origin-when-cross-origin"}]
        set coop [expr {[dict exists $opts coop] ? [dict get $opts coop] : "same-origin"}]
        set hstsMaxAge [expr {[dict exists $opts hstsMaxAge] ? [dict get $opts hstsMaxAge] : 31536000}]
        set csp [expr {[dict exists $opts csp] ? [dict get $opts csp] : ""}]

        if {$nosniff && [::lyn::http::get_header $res X-Content-Type-Options] eq ""} {
            set res [::lyn::http::set_header $res "X-Content-Type-Options" "nosniff"]
        }
        if {$frame ne "" && [::lyn::http::get_header $res X-Frame-Options] eq ""} {
            set res [::lyn::http::set_header $res "X-Frame-Options" $frame]
        }
        if {$ref ne "" && [::lyn::http::get_header $res Referrer-Policy] eq ""} {
            set res [::lyn::http::set_header $res "Referrer-Policy" $ref]
        }
        if {$coop ne "" && [::lyn::http::get_header $res Cross-Origin-Opener-Policy] eq ""} {
            set res [::lyn::http::set_header $res "Cross-Origin-Opener-Policy" $coop]
        }
        if {$csp ne "" && [::lyn::http::get_header $res Content-Security-Policy] eq ""} {
            set res [::lyn::http::set_header $res "Content-Security-Policy" $csp]
        }
        # H-05: HSTS MUST only be emitted on HTTPS requests
        if {$hstsMaxAge > 0 && [::lyn::http::is_secure $req]} {
            if {[::lyn::http::get_header $res Strict-Transport-Security] eq ""} {
                set res [::lyn::http::set_header $res "Strict-Transport-Security" "max-age=${hstsMaxAge}; includeSubDomains"]
            }
        }
        return $res
    }

    proc security_headers_mw {opts req next} {
        set res [{*}$next $req]
        return [apply_security_headers $res $req $opts]
    }

    # CORS middleware (fail-closed: refuses wildcard `*` with credentials=1)
    proc cors_mw {opts req next} {
        set origins [expr {[dict exists $opts origins] ? [dict get $opts origins] : [list]}]
        set creds [expr {[dict exists $opts credentials] ? [dict get $opts credentials] : 0}]
        set methods [expr {[dict exists $opts methods] ? [dict get $opts methods] : "GET, POST, PUT, PATCH, DELETE, OPTIONS"}]
        set allowHdrs [expr {[dict exists $opts headers] ? [dict get $opts headers] : "Content-Type, Authorization, X-CSRF-Token, X-Lyn-Rpc"}]
        if {$creds && ("*" in $origins)} {
            return -code error -errorcode {LYN_CORS_CONFIG} "CORS wildcard '*' cannot be combined with credentials=true"
        }
        set origin [::lyn::http::header $req origin ""]
        set allowed [expr {"*" in $origins ? "*" : $origin in $origins ? $origin : ""}]
        if {[dict get $req method] eq "OPTIONS"} {
            set res [::lyn::http::response 204]
            if {$allowed ne ""} {
                set res [::lyn::http::set_header $res "Access-Control-Allow-Methods" $methods]
                set res [::lyn::http::set_header $res "Access-Control-Allow-Headers" $allowHdrs]
            }
        } else {
            set res [{*}$next $req]
        }
        if {$allowed ne ""} {
            set res [::lyn::http::set_header $res "Access-Control-Allow-Origin" $allowed]
            if {$creds} { set res [::lyn::http::set_header $res "Access-Control-Allow-Credentials" "true"] }
        }
        # A cache has to keep an answer for each origin, and one for requests that don't name any
        return [expr {$allowed eq "*" ? $res : [::lyn::http::add_vary $res Origin]}]
    }

    # TrustedProxies middleware (H-12): the visitor's address behind proxies you trust
    # (addresses, or ranges such as 10.0.0.0/8). Each proxy appends the address it saw, so
    # the list is read from the right; what comes before the first untrusted address is
    # whatever the visitor wrote.
    proc trusted_proxies_mw {trustedIps req next} {
        set client [dict get $req remoteAddr]
        if {[::lyn::ip::in_list $client $trustedIps]} {
            foreach hop [lreverse [split [::lyn::http::header $req x-forwarded-for ""] ","]] {
                set hop [::lyn::util::trim $hop]
                if {[::lyn::ip::parse $hop] eq ""} { break }
                set client $hop
                if {![::lyn::ip::in_list $hop $trustedIps]} { break }
            }
            dict set req remoteAddr $client
            set xfp [string tolower [::lyn::util::trim [lindex [split [::lyn::http::header $req x-forwarded-proto ""] ","] end]]]
            if {$xfp eq "https"} {
                dict set req isSecure 1
                # For what comes after the middleware: the Secure cookie and Strict-Transport-Security
                set ::lyn::http::forwarded_https 1
                set ::lyn::session::req_secure [::lyn::session::is_secure $req]
            }
        }
        return [{*}$next $req]
    }

    # RequestId middleware
    proc request_id_mw {req next} {
        set rid [::lyn::http::header $req x-request-id ""]
        if {$rid eq "" || [::lyn::html::has_ctrl $rid] || [string length $rid] > 128} {
            set rid [::lyn::crypto::random_hex 16]
        }
        set res [{*}$next $req]
        return [::lyn::http::set_header $res "X-Request-Id" $rid]
    }
}

# IP addresses, as text: what a URL or a forwarded header may call one
namespace eval ::lyn::ip {
    # {4 a b c d} or {6 w0 … w7}, or "" if this isn't an address
    proc parse {text} {
        set s [string tolower [::lyn::util::trim $text]]
        if {[string index $s 0] eq "\[" && [string index $s end] eq "\]"} { set s [string range $s 1 end-1] }
        if {[regexp {^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$} $s -> a b c d]} {
            set out [list 4]
            foreach o [list $a $b $c $d] {
                scan $o %d o
                if {$o > 255} { return "" }
                lappend out $o
            }
            return $out
        }
        if {[string first ":" $s] < 0 || ![regexp {^[0-9a-f:.]+$} $s]} { return "" }
        # A dotted tail counts as two groups
        if {[regexp {^(.*:)([0-9.]+\.[0-9.]+)$} $s -> head tail]} {
            set v4 [parse $tail]
            if {[lindex $v4 0] != 4} { return "" }
            foreach {- a b c d} $v4 {}
            set s "${head}[format %x [expr {$a * 256 + $b}]]:[format %x [expr {$c * 256 + $d}]]"
        } elseif {[string first "." $s] >= 0} { return "" }
        set gap [string first "::" $s]
        if {$gap >= 0} {
            if {[string first "::" $s [expr {$gap + 1}]] >= 0} { return "" }
            set left [_groups [string range $s 0 [expr {$gap - 1}]]]
            set right [_groups [string range $s [expr {$gap + 2}] end]]
            if {$left eq "bad" || $right eq "bad"} { return "" }
            set missing [expr {8 - [llength $left] - [llength $right]}]
            if {$missing < 1} { return "" }
            return [concat 6 $left [lrepeat $missing 0] $right]
        }
        set all [_groups $s]
        if {$all eq "bad" || [llength $all] != 8} { return "" }
        return [concat 6 $all]
    }

    proc _groups {s} {
        set out [list]
        if {$s eq ""} { return $out }
        foreach g [split $s ":"] {
            if {![regexp {^[0-9a-f]{1,4}$} $g]} { return bad }
            scan $g %x n
            lappend out $n
        }
        return $out
    }

    # What inet_aton (and so curl and the system) takes for an IPv4 address: 1 to 4 parts,
    # each decimal, octal (0…) or hexadecimal (0x…). 2130706433 and 127.1 are 127.0.0.1.
    proc parse_loose_v4 {host} {
        set parts [split $host "."]
        set n [llength $parts]
        if {$n < 1 || $n > 4} { return "" }
        set nums [list]
        foreach p $parts {
            if {[regexp {^0x([0-9a-f]{0,8})$} [string tolower $p] -> h]} {
                set v 0
                if {$h ne ""} { scan $h %lx v }
            } elseif {[regexp {^0[0-7]{1,12}$} $p]} {
                scan $p %lo v
            } elseif {[regexp {^(0|[1-9][0-9]{0,9})$} $p]} {
                set v $p
            } else {
                return ""
            }
            lappend nums $v
        }
        set last [lindex $nums end]
        set value 0
        foreach v [lrange $nums 0 end-1] {
            if {$v > 255} { return "" }
            set value [expr {$value * 256 + $v}]
        }
        set room [expr {wide(1) << (8 * (5 - $n))}]
        if {$last >= $room} { return "" }
        set value [expr {wide($value) * $room + $last}]
        return [list 4 [expr {($value >> 24) & 255}] [expr {($value >> 16) & 255}] [expr {($value >> 8) & 255}] [expr {$value & 255}]]
    }

    proc _in {addr net} {
        foreach {base bits} [split $net "/"] {}
        set b [parse $base]
        if {$b eq "" || [lindex $b 0] != [lindex $addr 0]} { return 0 }
        set size [expr {[lindex $b 0] == 4 ? 8 : 16}]
        if {$bits eq ""} { set bits [expr {$size == 8 ? 32 : 128}] }
        foreach x [lrange $addr 1 end] y [lrange $b 1 end] {
            if {$bits <= 0} { return 1 }
            set take [expr {min($bits, $size)}]
            if {($x >> ($size - $take)) != ($y >> ($size - $take))} { return 0 }
            incr bits [expr {-$size}]
        }
        return 1
    }

    # An IPv4 address written inside an IPv6 one counts as the IPv4 address
    proc _plain {addr} {
        if {[lindex $addr 0] == 6} {
            set w [lrange $addr 1 end]
            set v4 [list 4 [expr {[lindex $w 6] >> 8}] [expr {[lindex $w 6] & 255}] [expr {[lindex $w 7] >> 8}] [expr {[lindex $w 7] & 255}]]
            if {[lrange $w 0 5] in {{0 0 0 0 0 65535} {100 65435 0 0 0 0}}} { return $v4 }
        }
        return $addr
    }

    # What a limit counts as one visitor: an IPv4 address, or the /64 network of an IPv6 one, all of whose addresses are one
    # visitor's
    proc visitor {address} {
        set addr [_plain [parse $address]]
        if {[lindex $addr 0] eq "6"} { return "[text [concat [lrange $addr 0 4] {0 0 0 0}]]/64" }
        return [if {$addr eq ""} {set address} else {text $addr}]
    }

    proc in_list {text nets} {
        set addr [parse $text]
        if {$addr eq ""} { return 0 }
        set addr [_plain $addr]
        foreach net $nets { if {[_in $addr $net]} { return 1 } }
        return 0
    }

    variable not_public {
        0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 172.16.0.0/12 192.0.0.0/24
        192.0.2.0/24 192.88.99.0/24 192.168.0.0/16 198.18.0.0/15 198.51.100.0/24 203.0.113.0/24 224.0.0.0/4 240.0.0.0/4
        ::/96 ::ffff:0:0/96 64:ff9b:1::/48 100::/64 2001::/23 2001:db8::/32 2002::/16 3fff::/20 fc00::/7 fe80::/10 fec0::/10 ff00::/8
    }

    # Can this address only be somewhere on the internet?
    proc is_public {addr} {
        variable not_public
        if {$addr eq ""} { return 0 }
        set addr [_plain $addr]
        foreach net $not_public { if {[_in $addr $net]} { return 0 } }
        return 1
    }

    proc text {addr} {
        if {[lindex $addr 0] == 4} { return [join [lrange $addr 1 end] "."] }
        set out [list]
        foreach w [lrange $addr 1 end] { lappend out [format %x $w] }
        return [join $out ":"]
    }
}

namespace eval ::lyn::outbound {
    variable mock_cmd ""
    variable resolve_cmd ::lyn::outbound::system_resolve
    variable curl_cmd ""
    variable max_response_bytes 52428800

    proc mock {cmd} {
        variable mock_cmd
        set mock_cmd $cmd
    }

    # Replaces how host names become addresses (tests): called with the name, returns a list
    proc resolver {cmd} {
        variable resolve_cmd
        set resolve_cmd [expr {$cmd eq "" ? "::lyn::outbound::system_resolve" : $cmd}]
    }

    proc _private {what} {
        return -code error -errorcode {LYN_OUTBOUND_SSRF} "Outbound URL targets private/loopback address '$what' (H-31)"
    }

    # {scheme host port address}; address is "" when the host is a name
    proc parse_url {url} {
        if {[::lyn::html::has_ctrl $url] || [regexp {[\s\\]} $url]} {
            return -code error -errorcode {LYN_OUTBOUND_INVALID} "Outbound URL contains forbidden CR/LF/NUL, spaces or backslashes (H-08)"
        }
        if {![regexp -nocase {^(https?)://([^/?#]*)} $url -> scheme authority]} {
            return -code error -errorcode {LYN_OUTBOUND_INVALID} "Outbound URL must use http:// or https:// (H-31)"
        }
        set scheme [string tolower $scheme]
        if {[string first "@" $authority] >= 0} {
            return -code error -errorcode {LYN_OUTBOUND_INVALID} "Outbound URL must not contain a user name; send an Authorization header (H-31)"
        }
        if {![regexp {^(\[[^\[\]]*\]|[^:\[\]]*)(?::([0-9]{0,5}))?$} $authority -> host port]} {
            return -code error -errorcode {LYN_OUTBOUND_INVALID} "Outbound URL has an invalid host"
        }
        if {$port eq ""} { set port [expr {$scheme eq "https" ? 443 : 80}] }
        scan $port %d port
        set host [string tolower $host]
        set addr ""
        if {[string index $host 0] eq "\["} {
            set addr [::lyn::ip::parse $host]
            set valid [expr {$addr ne ""}]
        } else {
            set host [string trimright $host "."]
            set valid [regexp {^[a-z0-9_]([a-z0-9_.-]*[a-z0-9_])?$} $host]
            # A host whose last part is a number is an address, or nothing
            if {$valid && [regexp {^(0x[0-9a-f]*|[0-9]+)$} [lindex [split $host "."] end]]} {
                set addr [::lyn::ip::parse_loose_v4 $host]
                set valid [expr {$addr ne ""}]
            }
        }
        if {!$valid || $port < 1 || $port > 65535} {
            return -code error -errorcode {LYN_OUTBOUND_INVALID} "Outbound URL has an invalid host"
        }
        return [list $scheme $host $port $addr]
    }

    # Refuses URLs that name a private address. What a host name points to is only known
    # when the request is made: request checks that as well.
    proc validate_url {url {allowPrivate 0}} {
        foreach {scheme host port addr} [parse_url $url] {}
        if {!$allowPrivate} {
            if {$addr ne "" && ![::lyn::ip::is_public $addr]} { _private $host }
            if {$addr eq "" && ([string first "." $host] < 0 || [regexp {(^|\.)(localhost|local|internal|home\.arpa|lan)$} $host])} { _private $host }
        }
        return 1
    }

    # The addresses of a host name, asked of the system
    proc system_resolve {host} {
        set out [list]
        foreach cmd [list [list getent ahosts $host] [list dscacheutil -q host -a name $host]] {
            if {[auto_execok [lindex $cmd 0]] eq ""} { continue }
            catch {exec {*}$cmd 2>/dev/null} text
            foreach line [split $text "\n"] {
                if {[regexp {^(?:ip(?:v6)?_address:\s*)?([0-9a-fA-F:.]+)(\s|$)} $line -> ip] && [::lyn::ip::parse $ip] ne "" && $ip ni $out} {
                    lappend out $ip
                }
            }
            break
        }
        return $out
    }

    # The address to connect to: checked here, and then used by curl as it is, so a second
    # DNS answer can't change it.
    proc _pin {host addr allowPrivate} {
        variable resolve_cmd
        if {$addr ne ""} { return [::lyn::ip::text $addr] }
        set ips [uplevel #0 [list {*}$resolve_cmd $host]]
        if {[llength $ips] == 0} {
            return -code error -errorcode {LYN_OUTBOUND_DNS} "Can't find the address of '$host'"
        }
        if {!$allowPrivate} {
            foreach ip $ips {
                if {![::lyn::ip::is_public [::lyn::ip::parse $ip]]} { _private "$host ($ip)" }
            }
        }
        return [lindex $ips 0]
    }

    # H-31: Outbound HTTP client with redirects strictly disabled + SSRF + CR/LF header guard (H-08).
    # The body is text, sent as UTF-8; request_binary sends bytes as they are.
    proc request {method url {headers {}} {body ""} {timeoutMs 10000} {allowPrivate 0}} {
        variable mock_cmd
        if {$mock_cmd ne ""} {
            _check $method $url $headers $allowPrivate
            return [uplevel #0 [list {*}$mock_cmd [string toupper [::lyn::util::trim $method]] $url $headers $body]]
        }
        return [request_binary $method $url $headers [::lyn::util::utf8 $body] $timeoutMs $allowPrivate]
    }

    proc _check {method url headers allowPrivate} {
        if {![regexp {^[A-Za-z]+$} [::lyn::util::trim $method]]} {
            return -code error -errorcode {LYN_OUTBOUND_INVALID} "Invalid HTTP method"
        }
        validate_url $url $allowPrivate
        foreach {hk hv} $headers { ::lyn::html::check_header $hk $hv }
    }

    # A value in curl's config format
    proc _quote {v} {
        return "\"[string map {\\ \\\\ \" \\\" \t \\t \n \\n \r \\r \v \\v} $v]\""
    }

    proc _read {path} {
        if {![file exists $path]} { return "" }
        set fh [open $path r]
        fconfigure $fh -translation binary
        set data [read $fh]
        close $fh
        return $data
    }

    # curl gets one argument list that never depends on the request: the URL, headers (with
    # their secrets) and body are in files only this user can read.
    proc request_binary {method url {headers {}} {body ""} {timeoutMs 10000} {allowPrivate 0}} {
        variable mock_cmd; variable curl_cmd; variable max_response_bytes
        set meth [string toupper [::lyn::util::trim $method]]
        _check $meth $url $headers $allowPrivate
        if {$mock_cmd ne ""} {
            return [uplevel #0 [list {*}$mock_cmd $meth $url $headers $body]]
        }
        foreach {scheme host port addr} [parse_url $url] {}
        set ip [_pin $host $addr $allowPrivate]

        set files [dict create]
        foreach f {body out head} { dict set files $f [::lyn::util::private_temp_file http [if {$f eq "body"} {set body}]] }
        set conf [list \
            "url = [_quote $url]" \
            "max-redirs = 0" \
            "globoff" "silent" "show-error" "path-as-is" \
            "proto = \"=http,https\"" \
            "noproxy = \"*\"" \
            "connect-timeout = 5" \
            "max-time = [format %.3f [expr {max(1, $timeoutMs) / 1000.0}]]" \
            "max-filesize = $max_response_bytes" \
            "output = [_quote [dict get $files out]]" \
            "dump-header = [_quote [dict get $files head]]" \
            "header = \"Expect:\""]
        if {$addr eq ""} {
            lappend conf "resolve = [_quote "${host}:${port}:[expr {[string first ":" $ip] >= 0 ? "\[$ip\]" : $ip}]"]"
        }
        if {$meth eq "HEAD"} { lappend conf "head" } else { lappend conf "request = [_quote $meth]" }
        foreach {hk hv} $headers {
            # "Name;" is how curl sends a header without a value
            lappend conf "header = [_quote [expr {$hv eq "" ? "${hk};" : "${hk}: ${hv}"}]]"
        }
        if {$meth ni {GET HEAD} && ($body ne "" || $meth in {POST PUT PATCH})} {
            lappend conf "data-binary = [_quote "@[dict get $files body]"]"
        }
        set confFile [::lyn::util::private_temp_file http [::lyn::util::utf8 "[join $conf "\n"]\n"]]
        set curl [expr {$curl_cmd ne "" ? $curl_cmd : [auto_execok curl]}]
        set rc [catch {
            if {$curl eq ""} { error "curl isn't installed" }
            exec {*}$curl -q -K $confFile 2>@1
        } err opts]
        set raw [_read [dict get $files head]]
        set out [_read [dict get $files out]]
        file delete -force $confFile {*}[dict values $files]
        if {$rc != 0} {
            return -code error -errorcode [list LYN_OUTBOUND_FAILED [lindex [dict get $opts -errorcode] 2]] "Request to $host failed: [lindex [split $err "\n"] 0]"
        }

        # Interim answers (100 Continue) come first: the last header block counts
        set block [lindex [split [string map [list "\r\n\r\n" "\x00"] [string trim $raw "\r\n"]] "\x00"] end]
        set lines [split [string map {"\r" ""} $block] "\n"]
        if {![regexp {^HTTP/[0-9.]+\s+([0-9]+)} [lindex $lines 0] -> status]} {
            return [dict create status 502 headers [dict create] body "" bytes ""]
        }
        set rHdrs [dict create]
        foreach hl [lrange $lines 1 end] {
            set col [string first ":" $hl]
            if {$col > 0} {
                dict set rHdrs [string tolower [::lyn::util::trim [string range $hl 0 [expr {$col - 1}]]]] [::lyn::util::trim [string range $hl [expr {$col + 1}] end]]
            }
        }
        set ct [expr {[dict exists $rHdrs content-type] ? [dict get $rHdrs content-type] : ""}]
        set text [expr {$ct eq "" || [regexp -nocase {^text/|json|xml|javascript|x-www-form-urlencoded} $ct]}]
        return [dict create status $status headers $rHdrs body [if {$text} {::lyn::util::text $out} else {set out}] bytes $out]
    }
}
