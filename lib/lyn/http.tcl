# lib/lyn/http.tcl — Request, Response, Multipart Parser (H-06), UploadedFile Sniffer (H-29) & Header/Redirect Guards (H-08/H-09)

namespace eval ::lyn::upload {
    variable dangerous_exts {
        php php3 php4 php5 php7 php8 phtml pht phar
        html htm xhtml shtml svg svgz js mjs cjs jsx ts tsx
        exe dll bat cmd sh bash zsh ps1 cgi pl py rb jsp asp aspx htaccess htpasswd
    }
    variable mime_to_ext [dict create \
        image/png png image/jpeg jpg image/gif gif image/webp webp image/bmp bmp \
        application/pdf pdf text/plain txt text/csv csv application/json json \
        application/zip zip application/gzip gz audio/mpeg mp3 video/mp4 mp4 \
        application/octet-stream bin \
    ]

    # H-29: Sanitize filename (strip dirs, control chars, leading dots/spaces, cap 200 UTF-8 bytes)
    proc safe_name {raw} {
        set s $raw
        set s [regsub {^.*[/\\]} $s ""]
        set s [regsub -all {[\x00-\x1f\x7f]} $s ""]
        set s [string trimleft $s ". \t"]
        set s [string trim $s]
        while {[string length [::lyn::util::utf8 $s]] > 200} {
            set s [string range $s 0 end-1]
        }
        return [expr {$s ne "" ? $s : "upload.bin"}]
    }

    # H-29: Server-side magic-byte MIME sniffing (never trusts client Content-Type alone)
    proc sniff_mime {binData {fallbackName ""}} {
        set len [string length $binData]
        set head [string range $binData 0 63]
        binary scan $head cu* b
        set blen [llength $b]
        if {$blen >= 8 && [lindex $b 0] == 0x89 && [lindex $b 1] == 0x50 && [lindex $b 2] == 0x4E && [lindex $b 3] == 0x47} {
            return "image/png"
        }
        if {$blen >= 3 && [lindex $b 0] == 0xFF && [lindex $b 1] == 0xD8 && [lindex $b 2] == 0xFF} {
            return "image/jpeg"
        }
        if {$blen >= 6 && ([string range $head 0 5] eq "GIF87a" || [string range $head 0 5] eq "GIF89a")} {
            return "image/gif"
        }
        if {$blen >= 12 && [string range $head 0 3] eq "RIFF" && [string range $head 8 11] eq "WEBP"} {
            return "image/webp"
        }
        if {$blen >= 2 && [lindex $b 0] == 0x42 && [lindex $b 1] == 0x4D} {
            return "image/bmp"
        }
        if {$blen >= 4 && [string range $head 0 3] eq "%PDF"} {
            return "application/pdf"
        }
        if {$blen >= 4 && [lindex $b 0] == 0x50 && [lindex $b 1] == 0x4B && ([lindex $b 2] in {3 5 7})} {
            return "application/zip"
        }
        if {$blen >= 2 && [lindex $b 0] == 0x1F && [lindex $b 1] == 0x8B} {
            return "application/gzip"
        }
        if {$blen >= 8 && [string range $head 4 7] eq "ftyp"} {
            return "video/mp4"
        }
        if {$blen >= 3 && ([string range $head 0 2] eq "ID3" || ([lindex $b 0] == 0xFF && ([lindex $b 1] & 0xE0) == 0xE0))} {
            return "audio/mpeg"
        }
        # UTF-8 text check (no NUL byte)
        if {[string first "\x00" [string range $binData 0 2047]] < 0} {
            set txt [string tolower [string trim [encoding convertfrom utf-8 [string range $binData 0 2047]]]]
            if {[string match "<svg*" $txt] || ([string match "<?xml*" $txt] && [string first "<svg" $txt] >= 0)} {
                return "image/svg+xml"
            }
            if {[string match "<!doctype html*" $txt] || [string match "<html*" $txt] || [string match "<script*" $txt]} {
                return "text/html"
            }
            if {([string match "\{*" $txt] || [string match "\[*]" $txt]) && ![catch {::lyn::json::parse [encoding convertfrom utf-8 $binData]}]} {
                return "application/json"
            }
            if {[string match -nocase "*.csv" $fallbackName]} {
                return "text/csv"
            }
            return "text/plain"
        }
        return "application/octet-stream"
    }

    proc safe_extension {sniffedMime} {
        variable mime_to_ext
        variable dangerous_exts
        if {[dict exists $mime_to_ext $sniffedMime]} {
            set ext [dict get $mime_to_ext $sniffedMime]
            if {$ext ni $dangerous_exts} { return $ext }
        }
        return "bin"
    }

    proc new {fieldName originalName clientMime data} {
        set cleanName [safe_name $originalName]
        set sniffed [sniff_mime $data $cleanName]
        return [dict create \
            fieldName $fieldName \
            name $cleanName \
            clientMime [string tolower [string trim $clientMime]] \
            sniffedMime $sniffed \
            data $data \
            size [string length $data] \
        ]
    }

    # H-29 validation: `image/*` explicitly rejects `image/svg+xml`
    proc validate {fileDict args} {
        set maxBytes 10485760
        set allowedMimes [list]
        set allowedExts [list]
        set field "file"
        foreach {k v} $args {
            switch -- $k {
                -maxBytes { set maxBytes $v }
                -allowedMimes { set allowedMimes $v }
                -allowedExtensions { set allowedExts $v }
                -field { set field $v }
            }
        }
        set errs [list]
        set sz [dict get $fileDict size]
        set mime [dict get $fileDict sniffedMime]
        if {$sz > $maxBytes} {
            lappend errs "File exceeds maximum allowed size of $maxBytes bytes."
        }
        if {[llength $allowedMimes] > 0} {
            set ok 0
            foreach rule $allowedMimes {
                set r [string tolower [string trim $rule]]
                if {$r eq $mime} { set ok 1; break }
                if {$r eq "image/*"} {
                    if {[string match "image/*" $mime] && $mime ne "image/svg+xml"} { set ok 1; break }
                } elseif {[string match "*/*" $r] && [string match "*/\\*" $r]} {
                    set pref [string range $r 0 end-1]
                    if {[string match "${pref}*" $mime]} { set ok 1; break }
                }
            }
            if {!$ok} { lappend errs "File type '$mime' is not allowed." }
        }
        if {[llength $allowedExts] > 0} {
            set ext [string tolower [safe_extension $mime]]
            set origExt [string tolower [string trimleft [file extension [dict get $fileDict name]] "."]]
            set normAllowed [list]
            foreach e $allowedExts { lappend normAllowed [string tolower [string trimleft $e "."]] }
            if {$ext ni $normAllowed && !($ext eq "txt" && $origExt in $normAllowed && $origExt in {md csv txt json})} {
                lappend errs "File extension '.$ext' is not allowed."
            }
        }
        if {[llength $errs] > 0} {
            ::lyn::throw_validation [dict create $field $errs]
        }
        return 1
    }
}

namespace eval ::lyn::http {
    variable default_max_upload_bytes 52428800 ;# 50 MB (H-06)
    variable max_multipart_parts 64            ;# H-06 part cap
    variable forwarded_https 0                 ;# a trusted proxy says that the visitor came over HTTPS

    proc host_only {rawHost} {
        set h [string trim $rawHost]
        if {$h eq "" || [::lyn::html::has_ctrl $h]} { return "" }
        if {[regexp {^\[([0-9a-fA-F:]+)\](?::[0-9]+)?$} $h -> ip6]} {
            return [string tolower $ip6]
        }
        set colon [string last ":" $h]
        if {$colon > 0} {
            set port [string range $h [expr {$colon + 1}] end]
            if {[string is integer -strict $port]} {
                set h [string range $h 0 [expr {$colon - 1}]]
            }
        }
        return [string tolower $h]
    }

    proc is_loopback_ip {ip} {
        set bare [string tolower [string trim $ip]]
        if {$bare in {127.0.0.1 ::1 ::ffff:127.0.0.1 localhost}} { return 1 }
        if {[string match "127.*" $bare]} { return 1 }
        return 0
    }

    # Why a tool for this computer only (Studio, the admin console without a login) doesn't answer, or "".
    # The connection alone doesn't tell: a proxy on this computer passes on visitors from anywhere, and a
    # page of another site can point its own host name here.
    proc not_this_computer {req {allowedHosts {}}} {
        if {![is_loopback_ip [dict get $req remoteAddr]]} { return "it only answers this computer (H-01)" }
        foreach h {x-forwarded-for x-forwarded-host x-forwarded-proto x-real-ip forwarded via} {
            if {[header $req $h ""] ne ""} { return "this request came through a proxy" }
        }
        set host [host_only [dict get $req host]]
        foreach h [split [::lyn::env::get LYN_STUDIO_HOSTS ""] ","] { lappend allowedHosts [string tolower [string trim $h]] }
        if {$host eq "localhost" || [string match "*.localhost" $host] || [regexp {^(?:[0-9]+\.[0-9.]+|[0-9a-f]*:[0-9a-f:.]+)$} $host] || ($host ne "" && $host in $allowedHosts)} { return "" }
        return "it doesn't answer to the host '$host'. To allow it: LYN_STUDIO_HOSTS=$host in .env"
    }

    proc normalized_origin_host_port {origin} {
        if {![regexp -nocase {^(https?)://([^/?#]+)} $origin -> scheme hostport]} {
            return ""
        }
        set scheme [string tolower $scheme]
        set defPort [expr {$scheme eq "https" ? 443 : 80}]
        return [normalized_host_header $hostport $defPort]
    }

    proc normalized_host_header {hostHeader {defaultPort 80}} {
        set h [string tolower [string trim $hostHeader]]
        if {$h eq "" || [::lyn::html::has_ctrl $h]} { return "" }
        if {[regexp {^(\[[0-9a-f:]+\])(?::([0-9]+))?$} $h -> ip6 port]} {
            return "${ip6}:[expr {$port ne {} ? $port : $defaultPort}]"
        }
        if {[regexp {^([^:]+):([0-9]+)$} $h -> host port]} {
            return "${host}:${port}"
        }
        return "${h}:${defaultPort}"
    }

    # Parse multipart/form-data (H-06: cap at max_multipart_parts)
    proc parse_multipart {body boundary} {
        variable max_multipart_parts
        set fields [dict create]
        set files [dict create]
        set delim "--$boundary"
        set dlen [string length $delim]
        set pos [string first $delim $body]
        if {$pos < 0} { return [list $fields $files] }
        set partCount 0
        while {$pos >= 0} {
            set start [expr {$pos + $dlen}]
            if {[string range $body $start [expr {$start + 1}]] eq "--"} { break }
            if {[string range $body $start [expr {$start + 1}]] eq "\r\n"} { incr start 2 } elseif {[string index $body $start] eq "\n"} { incr start 1 }
            set nextPos [string first "\r\n$delim" $body $start]
            set sepLen 2
            if {$nextPos < 0} {
                set nextPos [string first "\n$delim" $body $start]
                set sepLen 1
            }
            if {$nextPos < 0} { break }
            incr partCount
            if {$partCount > $max_multipart_parts} {
                ::lyn::throw_http 413 "Multipart upload exceeds maximum of $max_multipart_parts parts (H-06)"
            }
            set part [string range $body $start [expr {$nextPos - 1}]]
            set hdrEnd [string first "\r\n\r\n" $part]
            set hSep 4
            if {$hdrEnd < 0} { set hdrEnd [string first "\n\n" $part]; set hSep 2 }
            if {$hdrEnd >= 0} {
                set hdrText [string range $part 0 [expr {$hdrEnd - 1}]]
                set partData [string range $part [expr {$hdrEnd + $hSep}] end]
                set fieldName ""
                set fileName ""
                set ctype "application/octet-stream"
                foreach hl [split $hdrText "\n"] {
                    set hl [string trim $hl]
                    if {[regexp -nocase {^Content-Disposition:.*?\yname="([^"]*)"} $hl -> fn]} {
                        set fieldName $fn
                    }
                    if {[regexp -nocase {^Content-Disposition:.*?\yfilename="([^"]*)"} $hl -> fname]} {
                        set fileName $fname
                    }
                    if {[regexp -nocase {^Content-Type:\s*(.+)$} $hl -> ct]} {
                        set ctype [string trim $ct]
                    }
                }
                if {$fieldName ne ""} {
                    if {$fileName ne ""} {
                        dict set files $fieldName [::lyn::upload::new $fieldName $fileName $ctype $partData]
                    } else {
                        dict set fields $fieldName [encoding convertfrom utf-8 $partData]
                    }
                }
            }
            set pos [expr {$nextPos + $sepLen}]
        }
        return [list $fields $files]
    }

    proc request_new {method uri {headers {}} {body ""} {remoteAddr "127.0.0.1"}} {
        set meth [string toupper [string trim $method]]
        set qIdx [string first "?" $uri]
        if {$qIdx >= 0} {
            set rawPath [string range $uri 0 [expr {$qIdx - 1}]]
            set rawQs [string range $uri [expr {$qIdx + 1}] end]
        } else {
            set rawPath $uri
            set rawQs ""
        }
        set path [::lyn::html::canonical_path $rawPath]
        set query [::lyn::html::parse_query $rawQs]

        # Normalize headers (lowercase key -> value)
        set hdrs [dict create]
        foreach {k v} $headers {
            dict set hdrs [string tolower [string trim $k]] [string trim $v]
        }
        set host [expr {[dict exists $hdrs host] ? [dict get $hdrs host] : "127.0.0.1:8080"}]

        # Cookies
        set cookies [dict create]
        if {[dict exists $hdrs cookie]} {
            foreach pair [split [dict get $hdrs cookie] ";"] {
                set eq [string first "=" $pair]
                if {$eq > 0} {
                    set ck [string trim [string range $pair 0 [expr {$eq - 1}]]]
                    set cv [string trim [string range $pair [expr {$eq + 1}] end]]
                    dict set cookies $ck $cv
                }
            }
        }

        # Content-Type & Multipart / Form parsing
        set ct [expr {[dict exists $hdrs content-type] ? [dict get $hdrs content-type] : ""}]
        set baseCt [string tolower [string trim [lindex [split $ct ";"] 0]]]
        set formFields [dict create]
        set files [dict create]
        if {$baseCt eq "multipart/form-data" && [regexp -nocase {boundary=(?:"([^"]+)"|([^\s;]+))} $ct -> b1 b2]} {
            set boundary [expr {$b1 ne "" ? $b1 : $b2}]
            foreach {formFields files} [parse_multipart $body $boundary] {}
        } elseif {$baseCt eq "application/x-www-form-urlencoded"} {
            set formFields [::lyn::html::parse_query [encoding convertfrom utf-8 $body]]
        }

        # Bearer token
        set bearer ""
        if {[dict exists $hdrs authorization] && [regexp -nocase {^Bearer\s+(.+)$} [dict get $hdrs authorization] -> tok]} {
            set bearer [string trim $tok]
        }

        return [dict create \
            method $meth \
            uri $uri \
            path $path \
            rawPath $rawPath \
            queryString $rawQs \
            query $query \
            headers $hdrs \
            host $host \
            cookies $cookies \
            body $body \
            remoteAddr $remoteAddr \
            baseContentType $baseCt \
            formFields $formFields \
            files $files \
            bearerToken $bearer \
            routeParams [dict create] \
            isSecure 0 \
        ]
    }

    proc header {req name {default ""}} {
        set hdrs [dict get $req headers]
        set k [string tolower $name]
        if {[dict exists $hdrs $k]} { return [dict get $hdrs $k] }
        return $default
    }

    proc cookie {req name {default ""}} {
        set c [dict get $req cookies]
        if {[dict exists $c $name]} { return [dict get $c $name] }
        return $default
    }

    proc is_json_content_type {req} {
        set ct [dict get $req baseContentType]
        return [expr {$ct eq "application/json" || [string match "*+json" $ct]}]
    }

    proc expects_json {req} {
        set acc [string tolower [header $req accept ""]]
        if {[string first "application/json" $acc] >= 0 || [is_json_content_type $req]} { return 1 }
        if {[header $req x-lyn-rpc ""] eq "1"} { return 1 }
        return 0
    }

    proc is_secure {req} {
        if {[dict exists $req isSecure] && [dict get $req isSecure]} { return 1 }
        return 0
    }

    proc is_cross_site {req} {
        set sfs [string tolower [header $req sec-fetch-site ""]]
        if {$sfs ne "" && $sfs ne "same-origin" && $sfs ne "none"} {
            return 1
        }
        set orig [string trim [header $req origin ""]]
        if {$orig ne ""} {
            if {[string tolower $orig] eq "null"} { return 1 }
            set defPort [expr {[is_secure $req] ? 443 : 80}]
            set oHost [normalized_origin_host_port $orig]
            set rHost [normalized_host_header [dict get $req host] $defPort]
            if {$oHost eq "" || $rHost eq "" || $oHost ne $rHost} { return 1 }
        }
        return 0
    }

    proc json_body {req {maxDepth 64}} {
        set b [dict get $req body]
        if {$b eq ""} { return [::lyn::json::jobj [dict create]] }
        set text [encoding convertfrom utf-8 $b]
        if {[catch {::lyn::json::parse $text $maxDepth} val opts]} {
            set ec [lindex [dict get $opts -errorcode] 0]
            if {$ec eq "LYN_JSON_DEPTH"} {
                ::lyn::throw_http 400 $val
            }
            ::lyn::throw_http 400 "Invalid JSON body: $val"
        }
        return $val
    }

    # --- Responses (H-08 header CR/LF validation, H-09 safe redirects) ---

    proc response {status {headers {}} {body ""}} {
        set cleanHeaders [list]
        foreach pair $headers {
            set k [lindex $pair 0]
            set v [lindex $pair 1]
            ::lyn::html::check_header $k $v
            lappend cleanHeaders [list $k $v]
        }
        return [dict create status $status headers $cleanHeaders body $body]
    }

    proc response_text {text {status 200} {extraHeaders {}}} {
        set hdrs [list [list "Content-Type" "text/plain; charset=utf-8"]]
        foreach p $extraHeaders { lappend hdrs $p }
        return [response $status $hdrs $text]
    }

    proc response_html {html {status 200} {extraHeaders {}}} {
        set hdrs [list [list "Content-Type" "text/html; charset=utf-8"]]
        foreach p $extraHeaders { lappend hdrs $p }
        return [response $status $hdrs $html]
    }

    proc response_json {jval {status 200} {extraHeaders {}}} {
        set hdrs [list [list "Content-Type" "application/json; charset=utf-8"] [list "Cache-Control" "no-store"]]
        foreach p $extraHeaders { lappend hdrs $p }
        if {![::lyn::json::is_jval $jval]} {
            set jval [::lyn::json::obj $jval]
        }
        return [response $status $hdrs [::lyn::json::encode $jval]]
    }

    proc response_redirect {location {status 302} {allowExternal 0}} {
        if {!$allowExternal && ![::lyn::html::is_safe_redirect $location]} {
            ::lyn::throw_http 400 "Unsafe redirect target rejected (H-09)"
        }
        return [response $status [list [list "Location" $location]] ""]
    }

    proc response_sse {sseBody} {
        return [response 200 [list \
            [list "Content-Type" "text/event-stream; charset=utf-8"] \
            [list "Cache-Control" "no-cache, no-store"] \
            [list "Connection" "keep-alive"] \
            [list "X-Accel-Buffering" "no"] \
        ] $sseBody]
    }

    proc with_header {res name value} {
        ::lyn::html::check_header $name $value
        set hdrs [dict get $res headers]
        lappend hdrs [list $name $value]
        dict set res headers $hdrs
        return $res
    }

    proc set_header {res name value} {
        ::lyn::html::check_header $name $value
        set lname [string tolower $name]
        set out [list]
        foreach pair [dict get $res headers] {
            if {[string tolower [lindex $pair 0]] ne $lname} {
                lappend out $pair
            }
        }
        lappend out [list $name $value]
        dict set res headers $out
        return $res
    }

    proc get_header {res name {default ""}} {
        set lname [string tolower $name]
        foreach pair [dict get $res headers] {
            if {[string tolower [lindex $pair 0]] eq $lname} {
                return [lindex $pair 1]
            }
        }
        return $default
    }

    proc all_headers {res name} {
        set lname [string tolower $name]
        set out [list]
        foreach pair [dict get $res headers] {
            if {[string tolower [lindex $pair 0]] eq $lname} {
                lappend out [lindex $pair 1]
            }
        }
        return $out
    }

    proc status_text {code} {
        switch -- $code {
            200 { return "OK" }
            201 { return "Created" }
            204 { return "No Content" }
            301 { return "Moved Permanently" }
            302 { return "Found" }
            202 { return "Accepted" }
            206 { return "Partial Content" }
            303 { return "See Other" }
            304 { return "Not Modified" }
            307 { return "Temporary Redirect" }
            308 { return "Permanent Redirect" }
            400 { return "Bad Request" }
            401 { return "Unauthorized" }
            403 { return "Forbidden" }
            404 { return "Not Found" }
            402 { return "Payment Required" }
            405 { return "Method Not Allowed" }
            406 { return "Not Acceptable" }
            408 { return "Request Timeout" }
            409 { return "Conflict" }
            410 { return "Gone" }
            411 { return "Length Required" }
            413 { return "Payload Too Large" }
            415 { return "Unsupported Media Type" }
            419 { return "Page Expired" }
            422 { return "Unprocessable Entity" }
            429 { return "Too Many Requests" }
            500 { return "Internal Server Error" }
            501 { return "Not Implemented" }
            502 { return "Bad Gateway" }
            503 { return "Service Unavailable" }
            504 { return "Gateway Timeout" }
            508 { return "Loop Detected" }
            default { return [expr {$code < 300 ? "OK" : $code < 400 ? "Redirect" : "Error"}] }
        }
    }
}
