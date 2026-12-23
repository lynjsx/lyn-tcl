# lib/lyn/server.tcl — Non-blocking Event-Driven HTTP/1.1 Server (H-06 body caps, H-10 static hardening, H-01 raw peer IP)

namespace eval ::lyn::server {
    variable servers [dict create]
    variable conn_state [dict create]
    variable seq 0
    variable request_timeout_ms 30000   ;# to send the whole request head, and then between parts of the body
    variable write_timeout_ms 30000     ;# without the visitor taking any of the answer
    variable linger_ms 30000            ;# to read on after an answer to a request that wasn't read to its end …
    variable linger_bytes 268435456     ;# … and how much of it
    variable max_connections 1000
    variable waiting [list]             ;# whole requests that weren't answered yet
    variable answering 0

    # H-10: Hardened static file resolver (blocks .., double-encoded traversal, dotfiles except .well-known, escaping symlinks)
    proc serve_static_file {rawPath publicDir {headOnly 0}} {
        if {$rawPath eq "" || $rawPath eq "/" || $publicDir eq "" || ![file isdirectory $publicDir]} {
            return ""
        }
        # Decode twice to catch double-encoded traversal attempts (%252e%252e)
        set once [::lyn::html::url_decode $rawPath 0]
        set decoded [::lyn::html::url_decode $once 0]
        if {[string first "\x00" $decoded] >= 0 || [string first "\\" $decoded] >= 0} {
            return ""
        }
        set segs [list]
        set idx 0
        foreach s [split $decoded "/"] {
            if {$s eq ""} { continue }
            if {$s eq "." || $s eq ".."} { return "" }
            if {[string index $s 0] eq "."} {
                if {!($idx == 0 && $s eq ".well-known")} { return "" }
            }
            lappend segs $s
            incr idx
        }
        if {[llength $segs] == 0} { return "" }

        set rootReal [_realpath $publicDir]
        set candidate [file join $rootReal {*}$segs]
        if {![file exists $candidate] || ![file isfile $candidate]} {
            return ""
        }
        set fileReal [_realpath $candidate]
        if {![::lyn::util::is_below $rootReal $fileReal]} {
            return ""
        }
        set fh [open $fileReal rb]
        fconfigure $fh -translation binary
        set data [read $fh]
        close $fh
        set ext [string tolower [string trimleft [file extension $fileReal] "."]]
        set mime [mime_type $ext]
        set hdrs [list \
            [list "Content-Type" $mime] \
            [list "X-Content-Type-Options" "nosniff"] \
            [list "Cache-Control" "public, max-age=300"] \
        ]
        if {$headOnly} {
            lappend hdrs [list "Content-Length" [string length $data]]
            return [::lyn::http::response 200 $hdrs ""]
        }
        # `bytes`: the body is the file itself, not text that still needs an encoding
        return [dict merge [::lyn::http::response 200 $hdrs $data] {bytes 1}]
    }

    proc _realpath {path} {
        set p [file normalize $path]
        # Follow symlink chain safely
        set limit 16
        while {$limit > 0 && ![catch {file type $p} ft] && $ft eq "link"} {
            set target [file readlink $p]
            if {[file pathtype $target] eq "relative"} {
                set p [file normalize [file join [file dirname $p] $target]]
            } else {
                set p [file normalize $target]
            }
            incr limit -1
        }
        # Also resolve any symlinked parent directories
        set dir [file dirname $p]
        set tail [file tail $p]
        if {$dir ne $p} {
            set realDir [_realpath_dir $dir]
            return [file join $realDir $tail]
        }
        return $p
    }

    proc _realpath_dir {dir} {
        set cur [file normalize $dir]
        if {![catch {pwd} orig]} {
            if {![catch {cd $cur}]} {
                set resolved [pwd]
                catch {cd $orig}
                return $resolved
            }
        }
        return $cur
    }

    proc mime_type {ext} {
        switch -- $ext {
            css   { return "text/css; charset=utf-8" }
            js - mjs { return "application/javascript; charset=utf-8" }
            json  { return "application/json; charset=utf-8" }
            html - htm { return "text/html; charset=utf-8" }
            svg   { return "image/svg+xml" }
            png   { return "image/png" }
            jpg - jpeg { return "image/jpeg" }
            gif   { return "image/gif" }
            webp  { return "image/webp" }
            ico   { return "image/x-icon" }
            woff2 { return "font/woff2" }
            csv   { return "text/csv; charset=utf-8" }
            txt   { return "text/plain; charset=utf-8" }
            default { return "application/octet-stream" }
        }
    }

    proc start {host port handlerCmd {publicDir ""} {maxBodyBytes 52428800}} {
        variable servers
        variable seq
        incr seq
        set id "srv_$seq"
        set bindHost [expr {$host eq "localhost" || $host eq "" ? "127.0.0.1" : $host}]
        if {$bindHost eq "0.0.0.0"} {
            set sock [socket -server [list ::lyn::server::_accept $id] $port]
        } else {
            set sock [socket -server [list ::lyn::server::_accept $id] -myaddr $bindHost $port]
        }
        set boundPort [lindex [fconfigure $sock -sockname] 2]
        dict set servers $id [dict create \
            id $id \
            sock $sock \
            host $bindHost \
            port $boundPort \
            handler $handlerCmd \
            publicDir $publicDir \
            maxBodyBytes $maxBodyBytes \
        ]
        return [dict create id $id host $bindHost port $boundPort sock $sock]
    }

    proc stop {id} {
        variable servers
        if {[dict exists $servers $id]} {
            catch {close [dict get $servers $id sock]}
            dict unset servers $id
        }
    }

    proc _accept {srvId chan peerIp peerPort} {
        variable conn_state; variable max_connections; variable request_timeout_ms
        if {[dict size $conn_state] >= $max_connections} { catch {close $chan}; return }
        fconfigure $chan -translation binary -blocking 0 -buffering full
        dict set conn_state $chan [dict create \
            srvId $srvId \
            peerIp $peerIp \
            buf "" \
            headersDone 0 \
            contentLength 0 \
            headerEnd -1 \
            timer [after $request_timeout_ms [list ::lyn::server::_timeout $chan]] \
        ]
        fileevent $chan readable [list ::lyn::server::_on_read $chan]
    }

    proc _timeout {chan} {
        variable conn_state
        if {![dict exists $conn_state $chan]} { return }
        fileevent $chan readable {}
        _write_and_close $chan [::lyn::http::response_text "Request Timeout" 408]
    }

    proc _set_timer {chan ms cmd} {
        variable conn_state
        if {![dict exists $conn_state $chan]} { return }
        after cancel [dict get $conn_state $chan timer]
        dict set conn_state $chan timer [after $ms $cmd]
    }

    proc _on_read {chan} {
        variable servers
        variable conn_state
        if {![dict exists $conn_state $chan]} { catch {close $chan}; return }
        set st [dict get $conn_state $chan]
        set srvId [dict get $st srvId]
        if {![dict exists $servers $srvId]} { _close_chan $chan; return }
        set srv [dict get $servers $srvId]
        set maxBody [dict get $srv maxBodyBytes]

        if {[catch {read $chan 65536} chunk]} {
            _close_chan $chan; return
        }
        append buf [dict get $st buf] $chunk
        dict set st buf $buf

        if {![dict get $st headersDone]} {
            set idx [string first "\r\n\r\n" $buf]
            if {$idx < 0} {
                if {[string length $buf] > 65536 || [eof $chan]} {
                    _refuse $chan 400 "Bad Request"
                    return
                }
                dict set conn_state $chan $st
                return
            }
            dict set st headersDone 1
            dict set st headerEnd $idx
            set hdrPart [string range $buf 0 [expr {$idx - 1}]]
            set cl 0
            set given ""
            if {[regexp -nocase -line {^Transfer-Encoding:} $hdrPart]} {
                # Better than taking a body in pieces for an empty one
                _refuse $chan 411 "Send the body with a Content-Length"
                return
            }
            set type ""
            foreach line [lrange [split $hdrPart "\n"] 1 end] {
                if {[regexp -nocase {^Content-Type:(.*)$} [::lyn::util::trim $line] -> type]} { continue }
                if {![regexp -nocase {^Content-Length:(.*)$} [::lyn::util::trim $line] -> val]} { continue }
                # One that isn't a number, or two that differ, would be read in one way here and in another by a proxy
                if {![regexp {^\s*0*([0-9]+)$} $val -> val] || $given ni [list "" $val]} {
                    _refuse $chan 400 "Bad Request"
                    return
                }
                set given $val
                set cl $val
            }
            # H-06: Reject oversized bodies immediately before buffering
            if {$cl > [::lyn::http::body_limit $type $maxBody]} {
                _refuse $chan 413 "Payload Too Large"
                return
            }
            dict set st contentLength $cl
        }

        set hdrEnd [dict get $st headerEnd]
        set cl [dict get $st contentLength]
        set bodyStart [expr {$hdrEnd + 4}]
        set bodyAvail [expr {[string length $buf] - $bodyStart}]
        if {$bodyAvail < $cl} {
            # Cut off half way: nothing to answer
            if {[eof $chan]} { _close_chan $chan; return }
            variable request_timeout_ms
            dict set conn_state $chan $st
            _set_timer $chan $request_timeout_ms [list ::lyn::server::_timeout $chan]
            return
        }

        # Complete HTTP request received!
        fileevent $chan readable {}
        after cancel [dict get $st timer]
        set rawHdr [string range $buf 0 [expr {$hdrEnd - 1}]]
        set rawBody [if {$cl > 0} {string range $buf $bodyStart [expr {$bodyStart + $cl - 1}]}]
        set hdrLines [split $rawHdr "\n"]
        set reqLine [::lyn::util::trim [lindex $hdrLines 0]]
        if {![regexp {^([A-Z]+)\s+(\S+)\s+HTTP/} $reqLine -> method uri]} {
            _write_and_close $chan [::lyn::http::response_text "Bad Request" 400]
            return
        }
        # A folded line, a name with a space and a second Host are read in one way here and in another by a proxy
        set hdrList [list]
        set hosts 0
        foreach hl [lrange $hdrLines 1 end] {
            if {![regexp {^([!#$%&'*+.^_`|~0-9A-Za-z-]+):[ \t]*([^\x00-\x08\x0a-\x1f\x7f]*)$} [string trimright $hl "\r"] -> name value]} {
                _write_and_close $chan [::lyn::http::response_text "Bad Request" 400]
                return
            }
            if {[string tolower $name] eq "host"} { incr hosts }
            lappend hdrList $name [string trim $value " \t"]
        }
        if {$hosts > 1} {
            _write_and_close $chan [::lyn::http::response_text "Bad Request" 400]
            return
        }
        if {[catch {::lyn::http::request_new $method $uri $hdrList $rawBody [dict get $st peerIp]} req opts]} {
            # (a form with too many parts is a 413)
            foreach {kind status} [dict get $opts -errorcode] break
            if {$kind ne "LYN_HTTP"} { foreach {status req} {400 "Bad Request"} break }
            _write_and_close $chan [::lyn::http::response_text $req $status]
            return
        }
        variable waiting
        lappend waiting [list $chan [dict get $srv handler] $req]
        _answer_next
    }

    # Answers the requests one after another. Who is signed in, the session and an open transaction are the process's: when a
    # handler waits for something with `vwait`, another visitor's request has to wait too, or it would run in the middle of it
    proc _answer_next {} {
        variable waiting; variable answering
        if {$answering || ![llength $waiting]} { return }
        foreach {chan handler req} [lindex $waiting 0] break
        set waiting [lrange $waiting 1 end]
        set answering 1
        set method [dict get $req method]
        if {[catch {uplevel #0 [list {*}$handler $req]} res]} {
            catch {puts stderr "[::lyn::util::datetime_iso] 500 $method [dict get $req path]: $res"}
            set res [::lyn::http::response_text "Internal Server Error" 500]
        }
        set answering 0
        _write_and_close $chan $res [expr {$method eq "HEAD"}]
        if {[llength $waiting]} { after 0 ::lyn::server::_answer_next }
    }

    # Answers a request that wasn't read to its end. Closing at once would make the system throw away the answer, too, while the
    # visitor is still sending: what comes is read for a while, and forgotten
    proc _refuse {chan status text} {
        variable conn_state
        if {[dict exists $conn_state $chan]} { dict set conn_state $chan linger 0 }
        fileevent $chan readable {}
        _write_and_close $chan [::lyn::http::response_text $text $status]
    }

    proc _linger {chan} {
        variable conn_state; variable linger_ms
        dict set conn_state $chan buf ""
        fileevent $chan writable {}
        # Says that nothing more comes (Tcl 8.5 can't: there the Content-Length does)
        catch {close $chan write}
        fileevent $chan readable [list ::lyn::server::_on_rest $chan]
        _set_timer $chan $linger_ms [list ::lyn::server::_close_chan $chan]
    }

    proc _on_rest {chan} {
        variable conn_state; variable linger_bytes
        if {![dict exists $conn_state $chan]} { catch {close $chan}; return }
        if {[catch {string length [read $chan 65536]} n]} { _close_chan $chan; return }
        set n [expr {$n + [dict get $conn_state $chan linger]}]
        dict set conn_state $chan linger $n
        if {[eof $chan] || $n > $linger_bytes} { _close_chan $chan }
    }

    proc _write_and_close {chan res {headOnly 0}} {
        # (an app that puts its answer together itself has asked nobody whether its headers are any)
        foreach pair [dict get $res headers] {
            if {![catch {::lyn::html::check_header [lindex $pair 0] [lindex $pair 1]} why]} { continue }
            catch {puts stderr "[::lyn::util::datetime_iso] 500: $why"}
            set res [::lyn::http::response_text "Internal Server Error" 500]
            break
        }
        set status [dict get $res status]
        set reason [::lyn::http::status_text $status]
        set body [dict get $res body]
        set bodyBytes [if {[::lyn::http::is_text $res]} {::lyn::util::utf8 $body} else {set body}]
        set resp "HTTP/1.1 $status $reason\r\n"
        set hasLen 0
        foreach pair [dict get $res headers] {
            set k [lindex $pair 0]; set v [lindex $pair 1]
            if {[string tolower $k] eq "content-length"} { set hasLen 1 }
            # As bytes: a channel would write only the last byte of \u012f, which is a slash, and of \u010a, which ends the line
            append resp "[::lyn::util::utf8 "$k: [::lyn::http::_header_value $k $v]"]\r\n"
        }
        if {!$hasLen} {
            append resp "Content-Length: [string length $bodyBytes]\r\n"
        }
        append resp "Connection: close\r\n\r\n"
        _send $chan "$resp[if {$headOnly} {} else {set bodyBytes}]" 0
    }

    # Writes part by part, as the visitor takes it, and gives up on one that stops reading
    proc _send {chan data pos} {
        variable write_timeout_ms; variable conn_state
        if {$pos >= [string length $data]} {
            if {[dict exists $conn_state $chan linger]} { _linger $chan } else { _close_chan $chan }
            return
        }
        if {[catch {
            puts -nonewline $chan [string range $data $pos [expr {$pos + 65535}]]
            flush $chan
        }]} { _close_chan $chan; return }
        _set_timer $chan $write_timeout_ms [list ::lyn::server::_close_chan $chan]
        fileevent $chan writable [list ::lyn::server::_send $chan $data [expr {$pos + 65536}]]
    }

    proc _close_chan {chan} {
        variable conn_state
        if {[dict exists $conn_state $chan]} { after cancel [dict get $conn_state $chan timer] }
        dict unset conn_state $chan
        catch {fileevent $chan writable {}}
        catch {close $chan}
    }
}
