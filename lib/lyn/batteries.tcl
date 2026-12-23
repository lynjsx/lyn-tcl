# lib/lyn/batteries.tcl — Cache, Storage (Local + S3 SigV4 H-30), Mailer (H-28), Queue, Schedule, Live (H-19), ServiceMesh (H-18), UiKit & LSP

# ==============================================================================
# 1. Cache (Memory w/ Tags + File + Redis RESP2)
# ==============================================================================
namespace eval ::lyn::cache {
    variable mem [dict create]
    variable tags [dict create]
    variable max_entries 10000
    variable redis ""        ;# connection settings, "" for the memory of this process
    variable chan ""

    proc reset {} {
        variable mem; variable tags; variable redis
        set mem [dict create]; set tags [dict create]
        _close
        set redis ""
    }

    # Keeps the cache in Redis, shared by all processes.
    #   ::lyn::cache::use_redis 127.0.0.1 6379 {password "..." db 0 prefix "shop:" timeout 2000}
    proc use_redis {host {port 6379} {options {}}} {
        variable redis
        _close
        set known {password "" user "" db 0 prefix "lyn:" timeout 2000}
        foreach k [dict keys $options] { if {![dict exists $known $k]} { error "Unknown Redis option '$k'" } }
        set redis [dict merge $known $options [dict create host $host port $port]]
        command PING
    }

    proc put {key val {ttlSeconds 0} {tagList {}}} {
        variable mem; variable tags; variable redis; variable max_entries
        if {$redis ne ""} {
            set args [list SET [_key $key] [_pack $val]]
            if {$ttlSeconds > 0} { lappend args EX $ttlSeconds }
            command {*}$args
            foreach t $tagList { command SADD [_key "tag:$t"] [_key $key] }
            return
        }
        if {[dict size $mem] >= $max_entries && ![dict exists $mem $key]} { _make_room }
        set exp [expr {$ttlSeconds > 0 ? [clock seconds] + $ttlSeconds : 0}]
        dict set mem $key [list $val $exp]
        foreach t $tagList {
            set ks [if {[dict exists $tags $t]} {dict get $tags $t}]
            if {$key ni $ks} { lappend ks $key }
            dict set tags $t $ks
        }
    }

    # Drops what has ended, and the oldest tenth if that isn't enough
    proc _make_room {} {
        variable mem; variable max_entries
        set now [clock seconds]
        dict for {k e} $mem { if {[lindex $e 1] > 0 && [lindex $e 1] < $now} { dict unset mem $k } }
        if {[dict size $mem] < $max_entries} { return }
        foreach k [lrange [dict keys $mem] 0 [expr {$max_entries / 10}]] { dict unset mem $k }
    }

    # {found value}
    proc _find {key} {
        variable mem; variable redis
        if {$redis ne ""} {
            set v [command GET [_key $key]]
            return [expr {$v eq "" ? [list 0 ""] : [list 1 [_unpack $v]]}]
        }
        if {![dict exists $mem $key]} { return [list 0 ""] }
        foreach {val exp} [dict get $mem $key] {}
        if {$exp > 0 && [clock seconds] > $exp} {
            dict unset mem $key
            return [list 0 ""]
        }
        return [list 1 $val]
    }

    proc get {key {default ""}} {
        foreach {found val} [_find $key] {}
        return [if {$found} {set val} else {set default}]
    }

    proc remember {key ttlSeconds body} {
        foreach {found val} [_find $key] {}
        if {$found} { return $val }
        set v [uplevel 1 $body]
        put $key $v $ttlSeconds
        return $v
    }

    proc forget {key} {
        variable mem; variable redis
        if {$redis ne ""} { command DEL [_key $key]; return }
        dict unset mem $key
    }

    proc flush_tag {tag} {
        variable mem; variable tags; variable redis
        if {$redis ne ""} {
            set set [_key "tag:$tag"]
            set keys [list]
            foreach k [command SMEMBERS $set] { lappend keys [::lyn::util::text $k] }
            command DEL $set {*}$keys
            return
        }
        if {[dict exists $tags $tag]} {
            foreach k [dict get $tags $tag] { dict unset mem $k }
            dict unset tags $tag
        }
    }

    # Removes everything that was put here; in Redis only what has our prefix
    proc clear {} {
        variable mem; variable tags; variable redis
        if {$redis ne ""} {
            foreach k [_redis_keys 0] { command DEL $k }
            return
        }
        set mem [dict create]; set tags [dict create]
    }

    # What is in it, for Studio: {store name listed 1 entries {{key bytes expiresAt} …}} without a value of any. expiresAt is ""
    # for what stays. At most `limit` entries, and not the lists of tags
    proc listing {{limit 200}} {
        variable mem; variable redis
        set entries [list]
        if {$redis ne ""} {
            set prefix [dict get $redis prefix]
            foreach k [_redis_keys $limit] {
                set key [string range $k [string length $prefix] end]
                if {[string match tag:* $key]} { continue }
                set ttl [command TTL $k]
                lappend entries [dict create key $key bytes [expr {max(0, [command STRLEN $k] - 1)}] expiresAt [expr {$ttl > 0 ? [clock seconds] + $ttl : ""}]]
            }
            return [dict create store redis entries $entries]
        }
        set now [clock seconds]
        dict for {k e} $mem {
            foreach {val exp} $e {}
            if {$exp > 0 && $exp < $now} { continue }
            if {[llength $entries] >= $limit} { break }
            lappend entries [dict create key $k bytes [string length [::lyn::util::utf8 [string range [_pack $val] 1 end]]] expiresAt [expr {$exp > 0 ? $exp : ""}]]
        }
        return [dict create store memory entries $entries]
    }

    # The keys with our prefix; all of them for 0
    proc _redis_keys {limit} {
        variable redis
        set match [string map {* \\* ? \\? \[ \\\[ \\ \\\\} [dict get $redis prefix]]*
        set out [list]
        set cursor 0
        while 1 {
            foreach {cursor keys} [command SCAN $cursor MATCH $match COUNT 200] {}
            foreach k $keys {
                set k [::lyn::util::text $k]
                if {$k ni $out} { lappend out $k }
            }
            if {$cursor eq "0" || ($limit > 0 && [llength $out] >= $limit)} { break }
        }
        return [expr {$limit > 0 ? [lrange $out 0 [expr {$limit - 1}]] : $out}]
    }

    proc _key {key} { variable redis; return "[dict get $redis prefix]$key" }

    # Text and typed values, told apart when they come back
    proc _pack {val} {
        if {[::lyn::json::is_jval $val]} { return "j[::lyn::json::encode $val]" }
        return "s$val"
    }
    proc _unpack {bytes} {
        set v [::lyn::util::text $bytes]
        if {[string index $v 0] eq "j"} { return [::lyn::json::parse [string range $v 1 end]] }
        return [string range $v 1 end]
    }

    proc redis_encode_cmd {argsList} {
        set out "*[llength $argsList]\r\n"
        foreach a $argsList {
            set b [::lyn::util::utf8 $a]
            append out "\$[string length $b]\r\n${b}\r\n"
        }
        return $out
    }

    proc _close {} {
        variable chan
        if {$chan ne ""} { catch {close $chan} }
        set chan ""
    }

    # Sends one command to Redis and gives its answer as bytes: text, a number, a list, or "" for nothing
    proc command {args} {
        variable chan; variable redis
        if {$redis eq ""} { error "Redis isn't configured: call ::lyn::cache::use_redis" }
        set fresh [expr {$chan eq ""}]
        set rc [catch { _open; _exchange $args } res opts]
        if {$rc && !$fresh && [lindex [dict get $opts -errorcode] 0] eq "LYN_REDIS_CLOSED"} {
            # The server closed a connection that was idle
            _close
            set rc [catch { _open; _exchange $args } res opts]
        }
        if {$rc && [lindex [dict get $opts -errorcode] 0] ne "LYN_REDIS"} { _close }
        return -options $opts $res
    }

    proc _open {} {
        variable chan; variable redis
        if {$chan ne ""} { return }
        set where "[dict get $redis host]:[dict get $redis port]"
        set until [expr {[clock milliseconds] + [dict get $redis timeout]}]
        if {[catch {socket -async [dict get $redis host] [dict get $redis port]} s]} { error "Can't reach Redis at $where: $s" }
        while {[catch {fconfigure $s -peername} peer] || $peer eq ""} {
            set err [fconfigure $s -error]
            if {$err eq "" && [clock milliseconds] > $until} { set err "no answer" }
            if {$err ne ""} { close $s; error "Can't reach Redis at $where: $err" }
            after 2
        }
        fconfigure $s -translation binary -blocking 0 -buffering full
        set chan $s
        if {[catch {
            if {[dict get $redis password] ne ""} {
                set auth [list AUTH]
                if {[dict get $redis user] ne ""} { lappend auth [dict get $redis user] }
                _exchange [concat $auth [list [dict get $redis password]]]
            }
            if {[dict get $redis db] ne "0"} { _exchange [list SELECT [dict get $redis db]] }
        } err opts]} {
            _close
            return -options $opts $err
        }
    }

    proc _exchange {cmd} {
        variable chan; variable redis; variable until
        set until [expr {[clock milliseconds] + [dict get $redis timeout]}]
        if {[catch {puts -nonewline $chan [redis_encode_cmd $cmd]; flush $chan}]} { _closed }
        return [_answer]
    }

    proc _closed {} { return -code error -errorcode LYN_REDIS_CLOSED "Redis closed the connection" }

    proc _wait {} {
        variable chan; variable until
        if {[eof $chan]} { _closed }
        if {[clock milliseconds] > $until} { return -code error -errorcode LYN_REDIS_TIMEOUT "Redis didn't answer in time" }
        after 1
    }

    proc _line {} {
        variable chan
        while {[set n [gets $chan line]] < 0} { _wait }
        return [string trimright $line "\r"]
    }

    proc _answer {} {
        variable chan
        set line [_line]
        set rest [string range $line 1 end]
        switch -- [string index $line 0] {
            + - : { return $rest }
            - { return -code error -errorcode LYN_REDIS "Redis: $rest" }
            \$ {
                if {$rest < 0} { return "" }
                set want [expr {$rest + 2}]
                set data ""
                while {[string length $data] < $want} {
                    set part [read $chan [expr {$want - [string length $data]}]]
                    if {$part eq ""} { _wait } else { append data $part }
                }
                return [string range $data 0 end-2]
            }
            * {
                set out [list]
                for {set k 0} {$k < $rest} {incr k} { lappend out [_answer] }
                return $out
            }
        }
        return -code error -errorcode LYN_REDIS_CLOSED "Redis answered something unexpected"
    }
}

# ==============================================================================
# 2. Storage (LocalDisk w/ traversal guard + S3 AWS SigV4 H-30)
# ==============================================================================
namespace eval ::lyn::storage {
    variable disks [dict create]

    proc reset {} { variable disks; set disks [dict create] }

    proc register_local {name root {baseUrl "/storage"} {signingKey ""}} {
        variable disks
        file mkdir $root
        dict set disks $name [dict create kind local root [file normalize $root] baseUrl $baseUrl signingKey $signingKey]
    }

    proc register_s3 {name bucket region accessKey secretKey {endpoint ""} {pathStyle 0}} {
        variable disks
        dict set disks $name [dict create kind s3 bucket $bucket region $region accessKey $accessKey secretKey $secretKey endpoint $endpoint pathStyle $pathStyle]
    }

    proc _normalize_key {raw} {
        set s [string map {"\\" "/"} $raw]
        if {[string first "\x00" $s] >= 0} { return -code error -errorcode {LYN_STORAGE_TRAVERSAL} "NUL byte in storage key (H-30)" }
        set segs [list]
        foreach seg [split $s "/"] {
            if {$seg eq "" || $seg eq "."} { continue }
            if {$seg eq ".."} { return -code error -errorcode {LYN_STORAGE_TRAVERSAL} "Path traversal '..' rejected in storage key (H-30)" }
            lappend segs $seg
        }
        if {[llength $segs] == 0} { return -code error -errorcode {LYN_STORAGE_TRAVERSAL} "Empty storage key" }
        return [join $segs "/"]
    }

    proc _disk {name} {
        variable disks
        if {[dict exists $disks $name]} { return [dict get $disks $name] }
        if {$name eq "local"} {
            set defRoot [file join [pwd] storage]
            register_local local $defRoot
            return [dict get $disks local]
        }
        return -code error "Storage disk '$name' not registered"
    }

    # The file of a key. A link inside the disk must not lead out of it.
    proc _local_path {d clean} {
        set root [file dirname [file normalize [file join [dict get $d root] _]]]
        set full [file join $root $clean]
        set real [file dirname [file normalize [file join $full _]]]
        if {$real ne $full && ![string match "[string map {\\ \\\\ * \\* ? \\? [ \\[} $root]/*" $real]} {
            return -code error -errorcode {LYN_STORAGE_TRAVERSAL} "'$clean' leads out of the disk (H-30)"
        }
        return $full
    }

    proc put {key binData {diskName "local"} {contentType ""}} {
        set d [_disk $diskName]
        set clean [_normalize_key $key]
        if {[dict get $d kind] eq "local"} {
            set full [_local_path $d $clean]
            file mkdir [file dirname $full]
            set fh [open $full wb]
            fconfigure $fh -translation binary
            puts -nonewline $fh $binData
            close $fh
            return $clean
        }
        if {$contentType eq ""} { set contentType [::lyn::upload::sniff_mime $binData $clean] }
        _s3 $d PUT $clean $binData [list Content-Type $contentType]
        return $clean
    }

    proc get {key {diskName "local"}} {
        set d [_disk $diskName]
        set clean [_normalize_key $key]
        if {[dict get $d kind] eq "local"} {
            set full [_local_path $d $clean]
            if {![file isfile $full]} { return "" }
            set fh [open $full rb]
            fconfigure $fh -translation binary
            set data [read $fh]
            close $fh
            return $data
        }
        set res [_s3 $d GET $clean]
        return [if {[dict get $res status] == 404} {} else {dict get $res bytes}]
    }

    proc exists {key {diskName "local"}} {
        set d [_disk $diskName]
        if {[catch {_normalize_key $key} clean]} { return 0 }
        if {[dict get $d kind] eq "local"} {
            return [expr {![catch {_local_path $d $clean} full] && [file isfile $full]}]
        }
        return [expr {[dict get [_s3 $d HEAD $clean] status] < 300}]
    }

    proc delete {key {diskName "local"}} {
        set d [_disk $diskName]
        set clean [_normalize_key $key]
        if {[dict get $d kind] eq "local"} {
            file delete -force [_local_path $d $clean]
            return
        }
        _s3 $d DELETE $clean
    }

    proc temporary_url {key {ttlSeconds 900} {diskName "local"}} {
        set d [_disk $diskName]
        set clean [_normalize_key $key]
        set exp [expr {[clock seconds] + $ttlSeconds}]
        if {[dict get $d kind] eq "s3"} {
            return [s3_presigned_url $d $clean GET $ttlSeconds]
        }
        set sk [_signing_key $d]
        set sig [::lyn::crypto::hmac_sha256_hex $sk "${clean}|${exp}"]
        return "[dict get $d baseUrl]/${clean}?expires=${exp}&signature=${sig}"
    }

    proc verify_temporary_url {key expires sig {diskName "local"}} {
        set d [_disk $diskName]
        set clean [_normalize_key $key]
        if {![string is integer -strict $expires] || [clock seconds] > $expires} { return 0 }
        set sk [_signing_key $d]
        set expected [::lyn::crypto::hmac_sha256_hex $sk "${clean}|${expires}"]
        return [::lyn::crypto::constant_time_eq $sig $expected]
    }

    proc _signing_key {d} {
        set sk [dict get $d signingKey]
        if {$sk eq ""} { set sk [::lyn::env::get APP_KEY ""] }
        return [::lyn::env::check_secret $sk "The key for signed storage links (APP_KEY, or the disk's signingKey)"]
    }

    # {url host path}: the bucket in the host name, or in the path for servers that want that (pathStyle)
    proc _s3_address {d key} {
        set endpoint [dict get $d endpoint]
        if {$endpoint eq ""} { set endpoint "https://s3.[dict get $d region].amazonaws.com" }
        if {![regexp {^(https?://)([^/]+)(/.*)?$} $endpoint -> scheme host base]} { error "S3 endpoint must be http(s)://host: $endpoint" }
        set path [string trimright $base "/"]
        if {[dict get $d pathStyle]} { append path "/[dict get $d bucket]" } else { set host "[dict get $d bucket].$host" }
        foreach seg [split $key "/"] { append path "/[::lyn::html::url_encode $seg]" }
        return [list "$scheme$host$path" $host $path]
    }

    proc _s3_signature {d day scope amzDate canonical} {
        set sts "AWS4-HMAC-SHA256\n${amzDate}\n${scope}\n[::lyn::crypto::sha256_hex $canonical]"
        set k [::lyn::util::utf8 "AWS4[dict get $d secretKey]"]
        foreach part [list $day [dict get $d region] s3 aws4_request] { set k [::lyn::crypto::hmac_sha256_bin $k [::lyn::util::utf8 $part]] }
        return [::lyn::crypto::hex_encode [::lyn::crypto::hmac_sha256_bin $k [::lyn::util::utf8 $sts]]]
    }

    # One signed request (AWS Signature Version 4). A missing object is an answer, other failures are errors.
    proc _s3 {d method key {body ""} {headers {}}} {
        foreach {url host path} [_s3_address $d $key] {}
        set amzDate [clock format [clock seconds] -format "%Y%m%dT%H%M%SZ" -gmt 1]
        set day [string range $amzDate 0 7]
        set hash [::lyn::crypto::sha256_hex_bin $body]
        set scope "$day/[dict get $d region]/s3/aws4_request"
        set signed "host;x-amz-content-sha256;x-amz-date"
        set canonical "$method\n$path\n\nhost:$host\nx-amz-content-sha256:$hash\nx-amz-date:$amzDate\n\n$signed\n$hash"
        set sig [_s3_signature $d $day $scope $amzDate $canonical]
        lappend headers x-amz-content-sha256 $hash x-amz-date $amzDate \
            Authorization "AWS4-HMAC-SHA256 Credential=[dict get $d accessKey]/$scope, SignedHeaders=$signed, Signature=$sig"
        # An endpoint of your own may be inside the network
        set res [::lyn::outbound::request_binary $method $url $headers $body 60000 [expr {[dict get $d endpoint] ne ""}]]
        set status [dict get $res status]
        if {$status >= 300 && !($status == 404 && $method ne "PUT")} {
            set why ""
            regexp {<Code>([^<]*)</Code>} [dict get $res body] -> why
            return -code error -errorcode [list LYN_S3 $status] "S3 refused $method $key: HTTP $status $why"
        }
        return $res
    }

    # A link that works for ttlSeconds without further credentials (H-30)
    proc s3_presigned_url {d key {method "GET"} {ttlSeconds 900}} {
        foreach {url host path} [_s3_address $d $key] {}
        set ttl [expr {max(1, min(604800, $ttlSeconds))}]
        set amzDate [clock format [clock seconds] -format "%Y%m%dT%H%M%SZ" -gmt 1]
        set day [string range $amzDate 0 7]
        set scope "$day/[dict get $d region]/s3/aws4_request"
        set q "X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Credential=[::lyn::html::url_encode "[dict get $d accessKey]/$scope"]&X-Amz-Date=${amzDate}&X-Amz-Expires=${ttl}&X-Amz-SignedHeaders=host"
        set sig [_s3_signature $d $day $scope $amzDate "$method\n$path\n$q\nhost:$host\n\nhost\nUNSIGNED-PAYLOAD"]
        return "$url?$q&X-Amz-Signature=$sig"
    }
}

# ==============================================================================
# 3. Mailer (Fake, Log, SMTP w/ H-28 header injection guard, Queueable)
# ==============================================================================
namespace eval ::lyn::mailer {
    variable driver ""          ;# "" (the log, outside production), log, array, smtp
    variable log_path ""
    variable smtp [dict create]
    variable default_from "noreply@lyn-tcl.local"
    variable default_from_name "Lyn-Tcl"
    variable sent_messages [list]
    variable faked 0            ;# a test took over: nothing is kept for Studio

    proc reset {} {
        variable driver ""; variable log_path ""; variable sent_messages [list]; variable smtp [dict create]; variable faked 0
        variable default_from "noreply@lyn-tcl.local"; variable default_from_name "Lyn-Tcl"
    }

    proc fake {} { variable driver "array"; variable sent_messages [list]; variable faked 1 }
    proc use_log {path} { variable driver "log"; variable log_path $path; variable faked 0 }

    # Sends through an SMTP server, with curl: this Tcl's own TLS is too old.
    #   ::lyn::mailer::use_smtp mail.example.com 587 {user me password secret}
    # tls: starttls (required, default), implicit (port 465), or none, which sends no password
    proc use_smtp {host port {options {}}} {
        variable driver; variable smtp
        set known {user "" password "" tls starttls caFile "" timeout 30}
        foreach k [dict keys $options] { if {![dict exists $known $k]} { error "Unknown SMTP option '$k'" } }
        set o [dict merge $known $options]
        if {[dict get $o tls] ni {starttls implicit none}} { error "tls is starttls, implicit or none" }
        if {![regexp {^[A-Za-z0-9.\-]+$} $host] || ![string is integer -strict $port]} { error "Invalid SMTP server '$host:$port'" }
        if {[dict get $o user] ne "" && [dict get $o tls] eq "none"} { error "An SMTP password is only sent over TLS" }
        if {[string first ":" [dict get $o user]] >= 0} { error "An SMTP user name can't hold a colon" }
        if {[auto_execok curl] eq ""} { error "Sending mail through SMTP needs curl" }
        set smtp [dict merge $o [dict create host $host port $port]]
        set driver smtp
        variable faked 0
    }

    proc default_from {email {name ""}} {
        if {[::lyn::html::has_crlf_nul $email] || [::lyn::html::has_crlf_nul $name]} {
            return -code error -errorcode {LYN_MAIL_HEADER_INJECTION} "Mail header contains CR/LF/NUL (H-28)"
        }
        variable default_from $email
        variable default_from_name $name
    }

    # {name address} of `maya@example.com`, `Maya Lin <maya@example.com>` or `"Lin <tea>" <maya@example.com>`. In quotes a name may have
    # any character: a quote or a backslash has a \ in front of it there
    proc _address {text} {
        set name ""
        set addr [::lyn::util::trim $text]
        if {[regexp {^"((?:[^"\\]|\\.)*)"\s*<([^<>]+)>$} $addr -> quoted inner]} {
            set name [regsub -all {\\(.)} $quoted {\1}]
            set addr $inner
        } elseif {[regexp {^"?([^"<>]*?)"?\s*<([^<>]+)>$} $addr -> name inner] && ![regexp {@[^\s,;]+\s*[,;]} $name]} {
            # (`ann@example.com, Jo <jo@example.com>` are two)
            set addr $inner
        }
        if {![regexp {^[^\s<>()\[\],;:\\"@\u0000-\u001f\u007f]+@[A-Za-z0-9](?:[A-Za-z0-9.\-]*[A-Za-z0-9])?$} $addr]} {
            error "'$addr' isn't a mail address"
        }
        return [list [::lyn::util::trim $name] $addr]
    }

    # One recipient, or a list of them. In Tcl a text can be both, and a name may come from a visitor: what ends with <address> is one
    # recipient, and all before it is the name. So a name never adds somebody, and never hides the others of a list
    proc _recipients {msg} {
        set to [::lyn::util::trim [dict get $msg to]]
        if {[string index $to end] eq ">"} {
            # (in a list, the last name has a \ when it holds a single brace)
            if {[string first \\ $to] >= 0 && [string index $to 0] ne "\"" && ![catch { foreach t $to { _address $t } }]} {
                if {[llength $to] > 1} { error "'$to' can be one recipient or several: leave \\, { and } out of their names" }
                set to [lindex $to 0]
            }
            return [list [_address $to]]
        }
        if {![catch {_address $to} one] || [catch {llength $to}]} { return [list [_address $to]] }
        set list $to
        set out [list]
        foreach t $list { lappend out [_address $t] }
        if {[llength $out] == 0} { error "This mail has no recipient" }
        return $out
    }

    # Header text: characters outside ASCII as encoded words
    proc _header_text {s} {
        if {[regexp {^[\u0020-\u007e]*$} $s] && [string first "=?" $s] < 0} { return $s }
        set words [list]
        set part ""
        # (Tcl 8 keeps a character beyond \uffff as two: they stay together)
        foreach c [regexp -all -inline {[\ud800-\udbff][\udc00-\udfff]|.} $s] {
            if {[string length [::lyn::util::utf8 $part$c]] > 45} { lappend words $part; set part "" }
            append part $c
        }
        lappend words $part
        set out [list]
        foreach w $words { lappend out "=?UTF-8?B?[::lyn::crypto::b64_encode [::lyn::util::utf8 $w]]?=" }
        return [join $out "\r\n "]
    }

    proc _header_address {pair} {
        foreach {name addr} $pair {}
        if {$name eq ""} { return $addr }
        set shown [_header_text $name]
        if {$shown eq $name} { set shown [_in_quotes $name] }
        return "$shown <$addr>"
    }
    proc _in_quotes {name} { return "\"[string map {\\ \\\\ \" \\\"} $name]\"" }

    proc _part {type text} {
        set b64 [::lyn::crypto::b64_encode [::lyn::util::utf8 [string map {\r\n \r\n \n \r\n \r \r\n} $text]]]
        set lines [regexp -all -inline {.{1,76}} $b64]
        return "Content-Type: $type; charset=utf-8\r\nContent-Transfer-Encoding: base64\r\n\r\n[join $lines \r\n]\r\n"
    }

    proc _sender {msg} {
        variable default_from; variable default_from_name
        if {[dict exists $msg from] && [dict get $msg from] ne ""} { return [_address [dict get $msg from]] }
        return [list $default_from_name [lindex [_address $default_from] 1]]
    }

    proc build_mime {msg} {
        # H-28: Reject CR/LF/NUL in From, To, Subject, and custom headers
        foreach k {from to subject} {
            if {[dict exists $msg $k] && [::lyn::html::has_crlf_nul [dict get $msg $k]]} {
                return -code error -errorcode {LYN_MAIL_HEADER_INJECTION} "SMTP header injection blocked (H-28)"
            }
        }
        set sender [_sender $msg]
        set to [list]
        foreach r [_recipients $msg] { lappend to [_header_address $r] }
        set text [if {[dict exists $msg text]} {dict get $msg text}]
        set html [if {[dict exists $msg html]} {dict get $msg html}]
        set id "[::lyn::crypto::random_hex 16]@[lindex [split [lindex $sender 1] @] end]"
        set mime "From: [_header_address $sender]\r\nTo: [join $to ",\r\n "]\r\nSubject: [_header_text [dict get $msg subject]]\r\n"
        append mime "Date: [clock format [clock seconds] -format {%a, %d %b %Y %H:%M:%S +0000} -gmt 1]\r\nMessage-ID: <$id>\r\nMIME-Version: 1.0\r\n"
        if {$html eq ""} { return $mime[_part text/plain $text] }
        if {$text eq ""} { return $mime[_part text/html $html] }
        set b "lyn-[::lyn::crypto::random_hex 12]"
        append mime "Content-Type: multipart/alternative; boundary=\"$b\"\r\n\r\n"
        append mime "--$b\r\n[_part text/plain $text]--$b\r\n[_part text/html $html]--$b--\r\n"
        return $mime
    }

    proc send {msg} {
        set mime [build_mime $msg]
        foreach key [dict keys $msg] {
            if {[string map {- "" _ ""} [string tolower $key]] in {cc bcc replyto headers attachments}} {
                ::lyn::app::_log_error {method MAIL path send} "'$key' was left out: a message has only from, to, subject, text and html" "" 200
            }
        }
        set rc [catch {_deliver $msg $mime} status opts]
        _keep $msg $mime [if {$rc} {format %s failed} else {set status}] [if {$rc} {set status}]
        if {$rc} { return -options $opts $status }
        return 1
    }

    # Hands a message to the driver: `sent`, or `logged` when it was only written down
    proc _deliver {msg mime} {
        variable driver; variable log_path; variable sent_messages
        if {$driver eq "" && [::lyn::env::is_production]} {
            error "Mail isn't set up, so nothing was sent: call ::lyn::mailer::use_smtp (or use_log, to only write it down)"
        }
        switch -- $driver {
            array {}
            smtp { _send_smtp $msg $mime; return sent }
            default {
                set p [expr {$log_path ne "" ? $log_path : [file join [::lyn::util::temp_dir] lyn-tcl-mail-[pid].log]}]
                file mkdir [file dirname $p]
                # Mail holds links that sign people in: only for this user
                set fh [open $p {WRONLY CREAT APPEND} 0600]
                fconfigure $fh -translation binary
                set to [list]
                foreach r [_recipients $msg] { lappend to [lindex $r 1] }
                set text "--- [::lyn::util::datetime_iso] ---\nFrom: [lindex [_sender $msg] 1]\nTo: [join $to {, }]\nSubject: [dict get $msg subject]\n\n"
                foreach k {text html} { if {[dict exists $msg $k] && [dict get $msg $k] ne ""} { append text "[dict get $msg $k]\n\n" } }
                puts -nonewline $fh [::lyn::util::utf8 $text]
                close $fh
            }
        }
        lappend sent_messages [dict merge $msg [dict create mime $mime]]
        set sent_messages [lrange $sent_messages end-199 end]
        return logged
    }

    # Notes the message for Lyn Studio, if this process may (lib/lyn/activity.tcl). Its headers are those of what was handed over
    proc _keep {msg mime status error} {
        variable driver; variable faked
        if {$faked || [::lyn::activity::keeping] eq ""} { return }
        catch {
            set to [list]
            foreach r [_recipients $msg] { lappend to [_shown $r] }
            set headers [list]
            foreach line [split [regsub -all {\r\n[ \t]+} [string range $mime 0 [expr {[string first "\r\n\r\n" $mime] - 1}]] " "] "\n"] {
                if {[regexp {^([^:]+):\s*(.*?)\s*$} $line -> name value] && [string tolower $name] ni {from to subject}} { lappend headers [list $name $value] }
            }
            ::lyn::activity::add_mail [dict create from [_shown [_sender $msg]] to $to subject [dict get $msg subject] \
                text [if {[dict exists $msg text]} {dict get $msg text}] html [if {[dict exists $msg html]} {dict get $msg html}] \
                headers $headers transport [dict get {"" log log log array memory smtp smtp} $driver] status $status error $error]
        }
    }
    proc _shown {pair} {
        foreach {name addr} $pair {}
        if {$name eq ""} { return $addr }
        # (a name that looks like more than one can't be taken for that)
        return "[if {[regexp {[<>"\\,;]} $name]} {_in_quotes $name} else {set name}] <$addr>"
    }

    # curl gets no argument that depends on the mail: server, password, addresses and text are in private files
    proc _send_smtp {msg mime} {
        variable smtp
        set body [::lyn::util::private_temp_file mail [::lyn::util::utf8 $mime]]
        set tls [dict get $smtp tls]
        set conf [list \
            "url = [::lyn::outbound::_quote "[expr {$tls eq "implicit" ? "smtps" : "smtp"}]://[dict get $smtp host]:[dict get $smtp port]/lyn"]" \
            "silent" "show-error" "noproxy = \"*\"" "connect-timeout = 10" "max-time = [dict get $smtp timeout]" \
            "mail-from = [::lyn::outbound::_quote "<[lindex [_sender $msg] 1]>"]" \
            "upload-file = [::lyn::outbound::_quote $body]"]
        foreach r [_recipients $msg] { lappend conf "mail-rcpt = [::lyn::outbound::_quote "<[lindex $r 1]>"]" }
        if {$tls ne "none"} { lappend conf "ssl-reqd" }
        if {[dict get $smtp caFile] ne ""} { lappend conf "cacert = [::lyn::outbound::_quote [dict get $smtp caFile]]" }
        if {[dict get $smtp user] ne ""} { lappend conf "user = [::lyn::outbound::_quote "[dict get $smtp user]:[dict get $smtp password]"]" }
        set confFile [::lyn::util::private_temp_file mail [::lyn::util::utf8 "[join $conf \n]\n"]]
        set rc [catch {exec {*}[auto_execok curl] -q -K $confFile 2>@1} err]
        file delete -force $confFile $body
        if {$rc} {
            return -code error -errorcode LYN_MAIL_FAILED "The mail wasn't sent: [lindex [split $err \n] 0]"
        }
    }

    proc queue {msg {queueName "mail"}} {
        return [::lyn::queue::dispatch "_lyn_mail_send" $msg $queueName]
    }

    proc _queue_handler {payload jobCtx} {
        send $payload
    }

    proc sent {} { variable sent_messages; return $sent_messages }
}

# ==============================================================================
# 4. Durable SQLite Queue (Lease Fencing, Progress, Owner Guard H-19)
# ==============================================================================
namespace eval ::lyn::queue {
    variable handlers [dict create]
    variable worker_id "tcl-worker-[info hostname]-[pid]"
    # The jobs this process is working on: id -> the attempt it holds
    variable held [dict create]

    proc reset {} { variable handlers; set handlers [dict create] }

    proc register {name cmd} {
        variable handlers
        dict set handlers $name $cmd
    }

    proc ensure_tables {} {
        if {![::lyn::db::is_connected]} { return }
        ::lyn::db::execute {
            CREATE TABLE IF NOT EXISTS _lyn_jobs (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                queue TEXT NOT NULL DEFAULT 'default',
                name TEXT NOT NULL,
                payload TEXT NOT NULL,
                attempts INTEGER NOT NULL DEFAULT 0,
                max_attempts INTEGER NOT NULL DEFAULT 3,
                priority INTEGER NOT NULL DEFAULT 0,
                available_at INTEGER NOT NULL,
                reserved_at INTEGER NULL,
                reserved_by TEXT NULL,
                unique_key TEXT NULL,
                last_error TEXT NULL,
                created_at INTEGER NOT NULL,
                owner TEXT NULL
            )
        }
        ::lyn::db::execute {
            CREATE TABLE IF NOT EXISTS _lyn_job_unique_keys (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                queue TEXT NOT NULL,
                unique_key TEXT NOT NULL,
                job_id INTEGER NOT NULL,
                created_at INTEGER NOT NULL,
                UNIQUE(queue, unique_key)
            )
        }
        ::lyn::db::execute {
            CREATE TABLE IF NOT EXISTS _lyn_failed_jobs (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                queue TEXT NOT NULL,
                name TEXT NOT NULL,
                payload TEXT NOT NULL,
                attempts INTEGER NOT NULL,
                error_message TEXT NOT NULL,
                failed_at INTEGER NOT NULL,
                exception_class TEXT NOT NULL DEFAULT 'error',
                trace TEXT NULL
            )
        }
        # A table that an older version made
        set have [list]
        foreach c [::lyn::db::columns _lyn_failed_jobs] { lappend have [dict get $c name] }
        foreach {name type} {exception_class {TEXT NOT NULL DEFAULT 'error'} trace {TEXT NULL}} {
            if {$name ni $have} { ::lyn::db::execute "ALTER TABLE _lyn_failed_jobs ADD COLUMN $name $type" }
        }
        ::lyn::db::execute {
            CREATE TABLE IF NOT EXISTS _lyn_job_progress (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                job_id INTEGER NOT NULL UNIQUE,
                queue TEXT NOT NULL,
                name TEXT NOT NULL,
                status TEXT NOT NULL,
                progress INTEGER NOT NULL DEFAULT 0,
                message TEXT NULL,
                result TEXT NULL,
                error TEXT NULL,
                updated_at INTEGER NOT NULL,
                expires_at INTEGER NOT NULL,
                owner TEXT NULL
            )
        }
    }

    proc dispatch {name {payload {}} {queueName "default"} {delaySeconds 0} {owner ""} {uniqueKey ""}} {
        ensure_tables
        set now [clock seconds]
        set avail [expr {$now + max(0, $delaySeconds)}]
        if {$owner eq ""} { set owner [::lyn::auth::id] }
        set payloadJson [if {[::lyn::json::is_jval $payload]} {::lyn::json::encode $payload} else {::lyn::json::encode [::lyn::json::from_dict $payload]}]

        return [::lyn::db::transaction {
            if {$uniqueKey ne ""} {
                set ex [::lyn::db::query {SELECT job_id FROM _lyn_job_unique_keys WHERE queue = ? AND unique_key = ? LIMIT 1} [list $queueName $uniqueKey]]
                if {[llength $ex] > 0} { return [dict get [lindex $ex 0] job_id] }
            }
            set jid [::lyn::db::insert_get_id {
                INSERT INTO _lyn_jobs (queue, name, payload, attempts, max_attempts, priority, available_at, unique_key, created_at, owner)
                VALUES (?, ?, ?, 0, 3, 0, ?, ?, ?, ?)
            } [list $queueName $name $payloadJson $avail [if {$uniqueKey ne ""} {set uniqueKey} else {format %s "__LYN_NULL__"}] $now [if {$owner ne ""} {set owner} else {format %s "__LYN_NULL__"}]]]
            if {$uniqueKey ne ""} {
                ::lyn::db::execute {INSERT INTO _lyn_job_unique_keys (queue, unique_key, job_id, created_at) VALUES (?, ?, ?, ?)} [list $queueName $uniqueKey $jid $now]
            }
            ::lyn::db::execute {
                INSERT INTO _lyn_job_progress (job_id, queue, name, status, progress, message, updated_at, expires_at, owner)
                VALUES (?, ?, ?, 'pending', 0, 'Queued', ?, ?, ?)
            } [list $jid $queueName $name $now [expr {$now + 86400}] [if {$owner ne ""} {set owner} else {format %s "__LYN_NULL__"}]]
            return $jid
        }]
    }

    proc update_progress {jobId status progress message {resultJval ""} {errorMsg ""}} {
        variable held
        set now [clock seconds]
        # A job that still reports isn't lost: no other worker takes it. One that another worker has taken over stops here.
        if {[dict exists $held $jobId] && ![_renew $jobId [dict get $held $jobId]]} {
            return -code error -errorcode {LYN JOB LOST} "Job $jobId was silent for more than 60 seconds, so another worker has it now"
        }
        set resJson [if {$resultJval ne ""} {if {[::lyn::json::is_jval $resultJval]} {::lyn::json::encode $resultJval} else {set resultJval}}]
        if {$resJson ne ""} {
            ::lyn::db::execute {UPDATE _lyn_job_progress SET status=?, progress=?, message=?, result=?, updated_at=? WHERE job_id=?} \
                [list $status $progress $message $resJson $now $jobId]
        } elseif {$errorMsg ne ""} {
            ::lyn::db::execute {UPDATE _lyn_job_progress SET status=?, progress=?, message=?, error=?, updated_at=? WHERE job_id=?} \
                [list $status $progress $message $errorMsg $now $jobId]
        } else {
            ::lyn::db::execute {UPDATE _lyn_job_progress SET status=?, progress=?, message=?, updated_at=? WHERE job_id=?} \
                [list $status $progress $message $now $jobId]
        }
        # (it belongs to the rows above, so it waits for no transaction of another database)
        ::lyn::live::_store "job:${jobId}" "progress" [::lyn::json::obj jobId [::lyn::json::jint $jobId] status [::lyn::json::jstr $status] progress [::lyn::json::jint $progress] message [::lyn::json::jstr $message]]
    }

    # Only the attempt that has the job may report on it or end it
    proc _renew {jobId attempt} {
        variable worker_id
        ::lyn::db::execute {UPDATE _lyn_jobs SET reserved_at = ? WHERE id = ? AND reserved_by = ? AND attempts = ?} [list [clock seconds] $jobId $worker_id $attempt]
        return [_holds $jobId $attempt]
    }

    proc _holds {jobId attempt} {
        variable worker_id
        return [expr {[llength [::lyn::db::query {SELECT id FROM _lyn_jobs WHERE id = ? AND reserved_by = ? AND attempts = ?} [list $jobId $worker_id $attempt]]] > 0}]
    }

    proc work {{queueName "default"} {maxJobs 0}} {
        variable handlers; variable worker_id; variable held
        set processed 0
        while {$maxJobs == 0 || $processed < $maxJobs} {
            set now [clock seconds]
            set stale [expr {$now - 60}]
            ::lyn::db::patiently { ensure_tables; set claimed ""; ::lyn::db::transaction {
                set rows [::lyn::db::query {
                    SELECT * FROM _lyn_jobs
                    WHERE queue = ? AND available_at <= ? AND (reserved_at IS NULL OR reserved_at <= ?)
                    ORDER BY priority DESC, available_at ASC, id ASC LIMIT 1
                } [list $queueName $now $stale]]
                if {[llength $rows] > 0} {
                    set row [lindex $rows 0]
                    set jid [dict get $row id]
                    set att [expr {[dict get $row attempts] + 1}]
                    ::lyn::db::execute {UPDATE _lyn_jobs SET attempts=?, reserved_at=?, reserved_by=? WHERE id=?} [list $att $now $worker_id $jid]
                    update_progress $jid "running" 5 "Started"
                    dict set row attempts $att
                    set claimed $row
                }
            } }
            if {$claimed eq ""} { break }
            incr processed
            set jid [dict get $claimed id]
            set jname [dict get $claimed name]
            # (another program may have written it: the ones behind it don't wait for that)
            if {[catch {::lyn::json::parse_plain [dict get $claimed payload]} payload]} {
                _record_failure $claimed "The job's payload can't be read: $payload"
                continue
            }
            set jobCtx [dict create id $jid queue $queueName name $jname attempts [dict get $claimed attempts] owner [dict get $claimed owner]]
            # (mail was mostly queued by another process, which registered this one for itself only)
            if {$jname eq "_lyn_mail_send"} { register $jname ::lyn::mailer::_queue_handler }
            if {![dict exists $handlers $jname]} {
                _record_failure $claimed "No handler registered for job '$jname'"
                continue
            }
            if {[dict get $claimed attempts] > [dict get $claimed max_attempts]} {
                _record_failure $claimed "[dict get $claimed max_attempts] workers stopped before they finished this job"
                continue
            }
            set before $held
            dict set held $jid [dict get $claimed attempts]
            set open [::lyn::db::open_transactions]
            set rc [catch {uplevel #0 [list {*}[dict get $handlers $jname] $payload $jobCtx]} err opts]
            set held $before
            # One that it left open would hold what comes next, the note of its own end too
            set left [::lyn::db::rollback_open $open]
            if {$rc == 0 && [llength $left]} { set rc 1; set err [::lyn::db::left_open_text $left] }
            if {$rc != 0} {
                # What Tcl has for the kind of an error: the first word of its code (LYN_HTTP, POSIX, ARITH)
                set kind [expr {[dict exists $opts -errorcode] ? [lindex [dict get $opts -errorcode] 0] : ""}]
                _record_failure $claimed $err [expr {$kind in {"" NONE} ? "error" : $kind}] [expr {[dict exists $opts -errorinfo] ? [dict get $opts -errorinfo] : ""}]
            } else {
                ::lyn::db::patiently { ensure_tables; ::lyn::db::transaction {
                    if {[_holds $jid [dict get $claimed attempts]]} {
                        set cur [job_progress $jid]
                        if {$cur ne "" && [dict get $cur status] ne "completed"} {
                            update_progress $jid "completed" 100 "Completed"
                        }
                        ::lyn::db::execute {DELETE FROM _lyn_jobs WHERE id = ?} [list $jid]
                        ::lyn::db::execute {DELETE FROM _lyn_job_unique_keys WHERE job_id = ?} [list $jid]
                    }
                } }
            }
        }
        return $processed
    }

    proc _record_failure {job err {kind error} {trace ""}} {
        set jid [dict get $job id]
        set now [clock seconds]
        ::lyn::app::_log_error [dict create method JOB path "[dict get $job name] #$jid"] $err $trace
        # Pages read that it failed. Why can be in the words of a driver, with a path or a password in them: they are for the log,
        # Studio and the list of failed jobs, unless the job threw an error for visitors
        set public [if {$kind in {LYN_HTTP LYN_VALIDATION LYN_NOT_FOUND}} {set err} else {format %s "The job failed"}]
        ::lyn::db::patiently { ensure_tables; ::lyn::db::transaction {
            # A worker that lost the job has nothing to say about it any more
            if {[_holds $jid [dict get $job attempts]]} {
                update_progress $jid "failed" 100 $public "" $public
                # Tcl's trace repeats the payload, so only development keeps it
                ::lyn::db::execute {INSERT INTO _lyn_failed_jobs (queue, name, payload, attempts, error_message, failed_at, exception_class, trace) VALUES (?, ?, ?, ?, ?, ?, ?, ?)} \
                    [list [dict get $job queue] [dict get $job name] [dict get $job payload] [dict get $job attempts] $err $now $kind \
                        [expr {$trace eq "" || [::lyn::env::is_production] ? "__LYN_NULL__" : $trace}]]
                ::lyn::db::execute {DELETE FROM _lyn_jobs WHERE id = ?} [list $jid]
                ::lyn::db::execute {DELETE FROM _lyn_job_unique_keys WHERE job_id = ?} [list $jid]
            }
        } }
    }

    proc job_progress {jobId} {
        if {![::lyn::db::is_connected]} { return "" }
        ensure_tables
        set rows [::lyn::db::query {SELECT * FROM _lyn_job_progress WHERE job_id = ? LIMIT 1} [list $jobId]]
        if {[llength $rows] == 0} { return "" }
        return [lindex $rows 0]
    }

    # H-19: Strict owner check for job:{id}
    proc is_owner {jobId userDict} {
        if {![regexp {^[1-9][0-9]{0,17}$} "$jobId"]} { return 0 }
        if {$userDict eq "" || ![dict exists $userDict id]} { return 0 }
        set uid "[dict get $userDict id]"
        set row [job_progress $jobId]
        if {$row eq ""} { return 0 }
        set owner [dict get $row owner]
        if {$owner eq ""} { return 0 }
        return [::lyn::crypto::constant_time_eq $owner $uid]
    }

    proc stats {} {
        if {![::lyn::db::is_connected]} { return [dict create pending 0 delayed 0 reserved 0 failed 0] }
        ensure_tables
        set now [clock seconds]
        set p [dict get [lindex [::lyn::db::query {SELECT COUNT(*) AS c FROM _lyn_jobs WHERE reserved_at IS NULL AND available_at <= ?} [list $now]] 0] c]
        set d [dict get [lindex [::lyn::db::query {SELECT COUNT(*) AS c FROM _lyn_jobs WHERE reserved_at IS NULL AND available_at > ?} [list $now]] 0] c]
        set r [dict get [lindex [::lyn::db::query {SELECT COUNT(*) AS c FROM _lyn_jobs WHERE reserved_at IS NOT NULL}] 0] c]
        set f [dict get [lindex [::lyn::db::query {SELECT COUNT(*) AS c FROM _lyn_failed_jobs}] 0] c]
        return [dict create pending $p delayed $d reserved $r failed $f]
    }

    # How many jobs each queue has
    proc queues {} {
        if {![::lyn::db::is_connected]} { return [dict create] }
        ensure_tables
        set out [dict create]
        foreach r [::lyn::db::query {SELECT queue, COUNT(*) AS c FROM _lyn_jobs GROUP BY queue ORDER BY queue}] { dict set out [dict get $r queue] [dict get $r c] }
        return $out
    }

    # Whether the tables are there: looking at an empty queue shouldn't create them
    proc is_initialized {} { return [expr {[::lyn::db::is_connected] && "_lyn_jobs" in [::lyn::db::tables]}] }

    proc failed {{limit 50}} {
        if {![::lyn::db::is_connected]} { return [list] }
        ensure_tables
        return [::lyn::db::query {SELECT * FROM _lyn_failed_jobs ORDER BY failed_at DESC, id DESC LIMIT ?} [list $limit]]
    }

    # Jobs that wait, run later or run now
    proc waiting {{limit 50}} {
        ensure_tables
        return [::lyn::db::query {SELECT * FROM _lyn_jobs ORDER BY available_at ASC, id ASC LIMIT ?} [list $limit]]
    }

    proc recent_progress {{limit 50}} {
        ensure_tables
        return [::lyn::db::query {SELECT * FROM _lyn_job_progress ORDER BY updated_at DESC, id DESC LIMIT ?} [list $limit]]
    }

    # Removes one failed job, or all of them. Returns how many. An id is compared as text: "7x" isn't 7
    proc forget_failed {{id ""}} {
        ensure_tables
        if {$id eq ""} { return [::lyn::db::execute {DELETE FROM _lyn_failed_jobs}] }
        return [::lyn::db::execute {DELETE FROM _lyn_failed_jobs WHERE CAST(id AS TEXT) = ?} [list $id]]
    }

    # Puts one failed job, or all of them, back in the queue. Returns the ids of the new jobs. Who removes the row runs it: two
    # at the same time don't put a job back twice
    proc retry {{id ""}} {
        ensure_tables
        set rows [expr {$id ne "" ? [::lyn::db::query {SELECT * FROM _lyn_failed_jobs WHERE CAST(id AS TEXT) = ?} [list $id]] : [::lyn::db::query {SELECT * FROM _lyn_failed_jobs ORDER BY id}]}]
        set out [list]
        foreach r $rows {
            # One whose payload can't be read would fail again: it stays where it is, and the others go
            if {[catch {::lyn::json::parse [dict get $r payload]} payload]} {
                if {$id ne ""} { ::lyn::throw_http 422 "The payload of job #$id can't be read: $payload" }
                continue
            }
            ::lyn::db::transaction {
                if {[::lyn::db::execute {DELETE FROM _lyn_failed_jobs WHERE id = ?} [list [dict get $r id]]]} {
                    lappend out [dispatch [dict get $r name] $payload [dict get $r queue]]
                }
            }
        }
        return $out
    }
    proc retry_failed {{id ""}} { return [llength [retry $id]] }
}

# ==============================================================================
# 5. Cron Schedule Runner (5-field Vixie Cron)
# ==============================================================================
namespace eval ::lyn::schedule {
    variable tasks [list]

    proc reset {} { variable tasks; set tasks [list] }

    proc _match_field {exprStr val minV maxV} {
        foreach part [split $exprStr ","] {
            set step 1
            # 5/15 is 5-59/15, as cron has it
            if {[regexp {^(.+)/([0-9]+)$} $part -> base st]} {
                set part [expr {[string is digit -strict $base] ? "$base-$maxV" : $base}]
                set step $st
            }
            if {$part eq "*"} {
                if {(($val - $minV) % $step) == 0} { return 1 }
            } elseif {[regexp {^([0-9]+)-([0-9]+)$} $part -> lo hi]} {
                # (08 isn't a number for Tcl)
                scan $lo %d lo; scan $hi %d hi
                if {$val >= $lo && $val <= $hi && (($val - $lo) % $step) == 0} { return 1 }
            } elseif {[string is digit -strict $part]} {
                if {$val == [scan $part %d]} { return 1 }
            }
        }
        return 0
    }

    # The five fields of an expression, with the names such as @daily written out
    proc _fields {expression} {
        set name [string tolower [::lyn::util::trim $expression]]
        set names {@hourly {0 * * * *} @daily {0 0 * * *} @midnight {0 0 * * *} @weekly {0 0 * * 0} @monthly {0 0 1 * *}
            @yearly {0 0 1 1 *} @annually {0 0 1 1 *} @every_minute {* * * * *}}
        return [expr {[dict exists $names $name] ? [dict get $names $name] : [regexp -all -inline {\S+} $expression]}]
    }

    # Expressions are read in UTC
    proc is_due {cronExpr {ts ""}} {
        if {$ts eq ""} { set ts [clock seconds] }
        set fields [_fields $cronExpr]
        if {[llength $fields] != 5} { return 0 }
        scan [clock format $ts -format "%M %H" -gmt 1] "%d %d" mi hr
        return [expr {[_match_field [lindex $fields 0] $mi 0 59] && [_match_field [lindex $fields 1] $hr 0 23] && [_is_day $fields $ts]}]
    }

    # Whether the day, month and weekday fields match
    proc _is_day {fields ts} {
        foreach {_ _ day month weekday} $fields break
        scan [clock format $ts -format "%d %m %w" -gmt 1] "%d %d %d" dom mon dow
        if {![_match_field $month $mon 1 12]} { return 0 }
        set domMatch [_match_field $day $dom 1 31]
        # Sunday is 0 and 7
        set dowMatch [expr {[_match_field $weekday $dow 0 7] || ($dow == 0 && [_match_field $weekday 7 0 7])}]
        # Two days that are named: either will do. One that begins with * (also */2) names none, and both have to match
        if {![string match "\\**" $day] && ![string match "\\**" $weekday]} { return [expr {$domMatch || $dowMatch}] }
        return [expr {$domMatch && $dowMatch}]
    }

    # The next minute that an expression matches, or "" when there is none within four years (29 February is that far)
    proc next_run {expression {from ""}} {
        if {[problem $expression] ne ""} { return "" }
        set fields [_fields $expression]
        set from [expr {([if {$from eq ""} {clock seconds} else {set from}] / 60 + 1) * 60}]
        set day [expr {$from / 86400 * 86400}]
        set first [expr {($from - $day) / 60}]
        for {set i 0} {$i <= 1462} {incr i; incr day 86400; set first 0} {
            if {![_is_day $fields $day]} { continue }
            for {set at $first} {$at < 1440} {incr at} {
                if {[_match_field [lindex $fields 1] [expr {$at / 60}] 0 23] && [_match_field [lindex $fields 0] [expr {$at % 60}] 0 59]} { return [expr {$day + $at * 60}] }
            }
        }
        return ""
    }

    # Why an expression can't be read, or ""
    proc problem {expression} { return [if {[catch {_check $expression} why]} {set why}] }

    proc _check {expression} {
        set fields [_fields $expression]
        set ok [expr {[llength $fields] == 5}]
        foreach f $fields {min max} {0 59 0 23 1 31 1 12 0 7} {
            if {!$ok} { break }
            foreach part [split $f ","] {
                if {![regexp {^(?:\*|([0-9]+)(?:-([0-9]+))?)(?:/([1-9][0-9]*))?$} $part -> lo hi]} { set ok 0; break }
                foreach n [list $lo $hi] { if {$n ne "" && ([scan $n %d] < $min || [scan $n %d] > $max)} { set ok 0 } }
                if {$hi ne "" && [scan $hi %d] < [scan $lo %d]} { set ok 0 }
            }
        }
        if {!$ok} { return -code error "Can't read the time '$expression': five fields such as \"30 8 * * 1-5\" (minute, hour, day, month, weekday), or @hourly, @daily, @weekly, @monthly, @yearly" }
    }

    # A time that can't be read doesn't stop the app: the task says so where the tasks are listed, and fails when it is due
    proc call {name expression cmd {description ""}} {
        variable tasks
        set problem [problem $expression]
        if {$problem ne ""} { ::lyn::app::_log_error [dict create method SCHEDULE path $name] $problem "" }
        lappend tasks [dict create name $name expression $expression description $description cmd $cmd]
    }

    proc list_tasks {} { variable tasks; return $tasks }

    # Runs the tasks that are due (or all). One that fails, or whose time can't be read, doesn't hold up the others
    proc run_due {{forceAll 0} {ts ""}} {
        variable tasks
        set results [list]
        foreach t $tasks key [::lyn::activity::task_keys $tasks] {
            set problem [problem [dict get $t expression]]
            if {!$forceAll && $problem ne ""} {
                lappend results [dict create name [dict get $t name] status failed error $problem]
            } elseif {$forceAll || [is_due [dict get $t expression] $ts]} {
                lappend results [dict remove [_run $t $key] durationMs]
            }
        }
        return $results
    }

    # Runs a task once: {name status error durationMs}. before_end: a command that is called when the task has ended, and before
    # anybody can see that
    proc run_now {task key {before_end ""}} { return [_run $task $key $before_end] }

    proc _run {t key {before_end ""}} {
        variable tasks
        set run [::lyn::activity::run_started $key]
        set open [::lyn::db::open_transactions]
        set from [clock microseconds]
        set rc [catch {uplevel #0 [dict get $t cmd]} err]
        set ms [::lyn::util::round2 [expr {([clock microseconds] - $from) / 1000.0}]]
        # A transaction that it left open would hold what the next task writes
        set left [::lyn::db::rollback_open $open]
        if {[llength $left]} { ::lyn::app::_log_error [dict create method SCHEDULE path [dict get $t name]] [::lyn::db::left_open_text $left] "" }
        # (a script may end with `return`)
        set status [expr {$rc in {0 2} ? "ran" : "failed"}]
        if {$status eq "ran"} { set err "" } elseif {[string trim $err] eq ""} { set err "The task failed" }
        uplevel #0 $before_end
        ::lyn::activity::run_ended $run $status $ms $err [::lyn::activity::task_keys $tasks]
        return [dict create name [dict get $t name] status $status error $err durationMs $ms]
    }
}

# ==============================================================================
# 6. Realtime Live Hub (`/_lyn/live`, H-19 deny-by-default channels, ETag 304, SSE)
# ==============================================================================
namespace eval ::lyn::live {
    variable rules [list]
    variable max_channels 32
    # An open page asks for what came after the last number it saw, also after a restart, so numbers never start over: each is
    # higher than the last one, and at least the clock's milliseconds. Without a database the newest 2,000 events are kept here.
    # mem_gone: events up to this number are no longer here
    variable mem_events [list]
    variable mem_seq [clock milliseconds]
    variable mem_gone $mem_seq

    proc _next_id {} {
        variable mem_seq
        return [set mem_seq [expr {max($mem_seq + 1, [clock milliseconds])}]]
    }

    proc reset {} {
        variable rules [list]
        variable mem_events [list]
        variable mem_gone [_next_id]
    }

    proc _ensure_table {} {
        if {![::lyn::db::is_connected]} { return }
        ::lyn::db::execute {
            CREATE TABLE IF NOT EXISTS _lyn_live_events (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                channel TEXT NOT NULL,
                event TEXT NOT NULL,
                payload TEXT NOT NULL,
                created_at INTEGER NOT NULL
            )
        }
    }

    # Register authorized channel pattern (deny-by-default H-19)
    proc channel {pattern guardCmd} {
        variable rules
        set pNames [list]
        set rx "^"
        set len [string length $pattern]
        for {set i 0} {$i < $len} {incr i} {
            set ch [string index $pattern $i]
            if {$ch eq "\x7b"} {
                set close [string first "\x7d" $pattern $i]
                if {$close > $i} {
                    lappend pNames [string range $pattern [expr {$i + 1}] [expr {$close - 1}]]
                    append rx "(\[^/:\]+)"
                    set i $close
                    continue
                }
            }
            if {$ch eq "*"} {
                append rx ".*"
            } elseif {$ch in {. ^ $ + ? ( ) [ ] \\ |}} { append rx "\\$ch" } else { append rx $ch }
        }
        append rx "$"
        lappend rules [dict create pattern $pattern regex $rx params $pNames guard $guardCmd]
    }

    # A name with {part} or * stands for many channels
    proc is_pattern {channel} { return [regexp {\*|\{[^\}]*\}} $channel] }

    # Whether the app registered a channel that this name belongs to
    proc is_registered {ch} {
        variable rules
        foreach r $rules { if {[regexp -- [dict get $r regex] $ch]} { return 1 } }
        return 0
    }

    # What Lyn Studio shows: the newest kept events, newest first, and the channels of the newest 1,000. It makes no table
    proc kept {limit {scanned 1000}} {
        variable mem_events
        if {![::lyn::db::is_connected]} {
            set events [lreverse [lrange $mem_events end-[expr {$scanned - 1}] end]]
            set names [list]
            foreach e $events { if {[dict get $e channel] ni $names} { lappend names [dict get $e channel] } }
            return [list [lrange $events 0 [expr {$limit - 1}]] $names]
        }
        if {"_lyn_live_events" ni [::lyn::db::tables]} { return {{} {}} }
        set names [list]
        foreach r [::lyn::db::query {SELECT channel, MAX(id) AS last FROM (SELECT id, channel FROM _lyn_live_events ORDER BY id DESC LIMIT ?) GROUP BY channel ORDER BY last DESC} [list $scanned]] {
            lappend names [dict get $r channel]
        }
        return [list [::lyn::db::query {SELECT * FROM _lyn_live_events ORDER BY id DESC LIMIT ?} [list $limit]] $names]
    }

    proc can_subscribe {ch userDict} {
        variable rules
        if {$ch eq "" || [string length $ch] > 191 || [::lyn::html::has_ctrl $ch]} { return 0 }
        foreach r $rules {
            set matches [regexp -inline -- [dict get $r regex] $ch]
            if {[llength $matches] > 0} {
                set params [dict create]
                set idx 1
                foreach pn [dict get $r params] {
                    dict set params $pn [lindex $matches $idx]
                    incr idx
                }
                if {[uplevel #0 [list {*}[dict get $r guard] $userDict $params]]} { return 1 }
            }
        }
        return 0
    }

    proc current_cursor {} {
        variable mem_seq
        if {[::lyn::db::is_connected]} {
            _ensure_table
            set curRow [lindex [::lyn::db::query {SELECT COALESCE(MAX(id), 0) AS m FROM _lyn_live_events}] 0]
            if {$curRow ne ""} { return [::lyn::util::as_int [dict get $curRow m] 0] }
            return 0
        }
        return $mem_seq
    }

    # Tells the pages that listen. In a transaction the event goes with it: a page hears of a change when it can read it, and not
    # of one that is undone. The database of the events sees to that by itself; the transaction of another one has to end first
    proc publish {channel {event "change"} {payload ""}} {
        set in [::lyn::db::innermost]
        if {$in in {"" default}} { return [_store $channel $event $payload] }
        ::lyn::db::after_commit [list ::lyn::live::_store $channel $event $payload] $in
        return ""
    }

    proc _store {channel event payload} {
        variable mem_events; variable mem_gone
        set now [clock seconds]
        set pJson [if {$payload ne ""} {if {[::lyn::json::is_jval $payload]} {::lyn::json::encode $payload} else {set payload}}]
        if {[::lyn::db::is_connected]} {
            _ensure_table
            # (AUTOINCREMENT alone starts over in a new database, and goes back in a copy of an older one)
            set id [::lyn::db::insert_get_id {
                INSERT INTO _lyn_live_events (id, channel, event, payload, created_at)
                VALUES (MAX(CAST(? AS INTEGER), (SELECT COALESCE(MAX(seq), 0) + 1 FROM sqlite_sequence WHERE name = '_lyn_live_events')), ?, ?, ?, ?)
            } [list [clock milliseconds] $channel $event $pJson $now]]
            # Pages ask every few seconds, so nobody needs the events of yesterday
            if {$id % 200 == 0 && [catch {prune 86400} why opts]} { ::lyn::app::_log_error {method LIVE path events} $why [dict get $opts -errorinfo] }
            return $id
        }
        set id [_next_id]
        lappend mem_events [dict create id $id channel $channel event $event payload $pJson created_at $now]
        if {[llength $mem_events] > 2000} {
            set mem_gone [dict get [lindex $mem_events 0] id]
            set mem_events [lrange $mem_events 1 end]
        }
        return $id
    }

    proc prune {{olderThanSeconds 3600}} {
        if {![::lyn::db::is_connected]} { return 0 }
        _ensure_table
        set cutoff [expr {[clock seconds] - max(1, $olderThanSeconds)}]
        # The newest of them stays: it says that a page which has seen it misses nothing
        return [::lyn::db::execute {DELETE FROM _lyn_live_events WHERE created_at < ? AND id < (SELECT MAX(id) FROM _lyn_live_events WHERE created_at < ?)} [list $cutoff $cutoff]]
    }

    # An event as pages get it
    proc _event {row} {
        set payload [dict get $row payload]
        if {$payload eq "" || [catch {::lyn::json::parse $payload} value]} { set value [::lyn::json::jnull] }
        return [::lyn::json::obj id [::lyn::json::jint [dict get $row id]] channel [::lyn::json::jstr [dict get $row channel]] event [::lyn::json::jstr [dict get $row event]] payload $value]
    }

    proc handle {req} {
        variable max_channels; variable mem_events; variable mem_seq; variable mem_gone
        if {[dict get $req method] ne "GET"} {
            return [::lyn::http::response_json [::lyn::json::obj error [::lyn::json::jstr "Method not allowed"]] 405 [list [list "Allow" "GET"]]]
        }
        set q [dict get $req query]
        set rawCh [if {[dict exists $q channels]} {dict get $q channels}]
        set channels [list]
        foreach p [split $rawCh ","] {
            set c [::lyn::util::trim $p]
            if {$c ne "" && $c ni $channels} { lappend channels $c }
        }
        if {[llength $channels] == 0 || [llength $channels] > $max_channels} {
            return [::lyn::http::response_json [::lyn::json::obj error [::lyn::json::jstr "Provide 1..$max_channels channels"]] 400]
        }
        set u [::lyn::auth::user]
        foreach ch $channels {
            if {![can_subscribe $ch $u]} {
                return [::lyn::http::response_json [::lyn::json::obj error [::lyn::json::jstr "Forbidden channel '$ch'"]] 403]
            }
        }
        set since [::lyn::util::whole [if {[dict exists $q since]} {dict get $q since}]]
        # (an EventSource that connects again asks at the same address, and names the last event in a header)
        set last [::lyn::util::whole [::lyn::http::header $req last-event-id ""]]
        set since [expr {max($since eq "" ? 0 : $since, $last eq "" ? 0 : $last)}]
        # gone: events up to this number are no longer kept
        if {[::lyn::db::is_connected]} {
            _ensure_table
            set phs [join [lrepeat [llength $channels] "?"] ","]
            # In one statement, so that no event comes or goes in between. Without events it gives one row that has no id
            set rows [::lyn::db::query "SELECT last, gone, e.* FROM (
                    SELECT COALESCE((SELECT MAX(id) FROM _lyn_live_events), 0) AS last, COALESCE((SELECT MIN(id) FROM _lyn_live_events), 1) - 1 AS gone
                ) LEFT JOIN _lyn_live_events AS e ON id > ? AND channel IN ($phs) ORDER BY id LIMIT 100" [concat [list $since] $channels]]
            set cursor [dict get [lindex $rows 0] last]
            set gone [dict get [lindex $rows 0] gone]
            if {[dict get [lindex $rows 0] id] eq ""} { set rows [list] }
            # when there are more than 100, the next request goes on from here
            if {[llength $rows] == 100} { set cursor [dict get [lindex $rows end] id] }
        } else {
            set cursor $mem_seq
            set gone $mem_gone
            set rows [list]
            foreach ev $mem_events { if {[dict get $ev id] > $since && [dict get $ev channel] in $channels} { lappend rows $ev } }
        }
        set events [list]
        # A page that slept while events went away, or is from before this process or its database: what it missed isn't known
        # any more, so each of its channels may have changed. With the new cursor it hears that once
        if {$since > 0 && $since < $gone} {
            foreach ch $channels { lappend events [_event [dict create id $gone channel $ch event change payload ""]] }
        }
        foreach row $rows { lappend events [_event $row] }
        set isSse [expr {([dict exists $q stream] && [dict get $q stream] eq "1") || [string first "text/event-stream" [string tolower [::lyn::http::header $req accept ""]]] >= 0}]
        if {$isSse} {
            set sse "retry: 1500\n"
            if {[llength $events] == 0} {
                append sse ": cursor $cursor\n\n"
            } else {
                foreach ev $events {
                    append sse "id: [::lyn::json::jget_int $ev id 0]\ndata: [::lyn::json::encode $ev]\n\n"
                }
            }
            return [::lyn::http::response_sse $sse]
        }
        set etag "W/\"live-${cursor}\""
        if {[llength $events] == 0 && [::lyn::http::header $req if-none-match ""] eq $etag} {
            return [::lyn::http::response 304 [list [list "ETag" $etag] [list "Cache-Control" "no-store"]] ""]
        }
        return [::lyn::http::response_json [::lyn::json::obj cursor [::lyn::json::jint $cursor] events [::lyn::json::jarr $events]] 200 [list [list "ETag" $etag]]]
    }
}

# ==============================================================================
# 7. ServiceMesh (H-18 HMAC + Ed25519 + Replay Cache + Hop Cap), UiKit & LSP
# ==============================================================================
namespace eval ::lyn::mesh {
    # One project, several processes. A function with # @Service("billing") runs in the process that is called
    # billing; the others send the call there, signed. Which process is where:
    #   LYN_SERVICE_SECRET   the same 32 characters or more for all (or Ed25519 keys, configure_ed25519)
    #   LYN_SERVICE_MAP      billing=http://10.0.0.5:8081,http://10.0.0.6:8081;mail=http://10.0.0.7:8082
    #   LYN_SERVICE_NAME     the name of this process; without one it is the gateway, which visitors reach
    variable hmac_secret ""
    variable ed_private ""
    variable ed_publics [dict create]
    variable seen_nonces [dict create]
    variable max_nonces 100000
    variable window 60
    variable max_hops 8
    variable timeout_ms 30000
    variable services [dict create]   ;# name -> list of addresses
    variable turn [dict create]       ;# name -> number of the next address
    variable self ""
    variable hop 0                    ;# how many services this request came through
    variable client ""                ;# {method url headers body}: in place of HTTP, for tests

    proc reset {} {
        variable hmac_secret ""; variable ed_private ""; variable ed_publics [dict create]
        variable seen_nonces [dict create]; variable services [dict create]; variable turn [dict create]
        variable self ""; variable hop 0; variable client ""
    }

    proc begin_request {} { variable hop 0 }

    proc is_configured {} {
        variable hmac_secret; variable ed_private; variable ed_publics
        return [expr {$hmac_secret ne "" || $ed_private ne "" || [dict size $ed_publics] > 0}]
    }

    proc configure_hmac {sec} {
        ::lyn::env::check_secret $sec "ServiceAuth HMAC secret"
        variable hmac_secret $sec
    }

    proc configure_ed25519 {serviceName privPem pubPem} {
        variable ed_private; variable ed_publics
        if {$privPem ne ""} { set ed_private $privPem }
        if {$pubPem ne ""} { dict set ed_publics $serviceName $pubPem }
    }

    proc identify {name} {
        if {$name ne "" && ![regexp {^[A-Za-z0-9_\-]+$} $name]} { error "'$name' isn't a service name" }
        variable self [expr {$name eq "gateway" ? "" : $name}]
    }

    # Whether this process is one of the services, which only answer signed calls
    proc is_node {} { variable self; return [expr {$self ne ""}] }

    proc service {name urls} {
        variable services
        if {![regexp {^[A-Za-z0-9_\-]+$} $name]} { error "'$name' isn't a service name" }
        set clean [list]
        foreach u $urls {
            set u [string trimright [::lyn::util::trim $u] /]
            if {$u eq ""} { continue }
            ::lyn::outbound::parse_url $u
            lappend clean $u
        }
        if {[llength $clean] == 0} { error "Service '$name' has no address" }
        dict set services $name $clean
    }

    proc boot_from_env {} {
        variable services; variable self
        set s [::lyn::env::get LYN_SERVICE_SECRET ""]
        if {$s ne "" && ![is_configured]} { configure_hmac $s }
        set n [::lyn::env::get LYN_SERVICE_NAME ""]
        if {$n ne ""} { identify $n }
        foreach entry [split [::lyn::env::get LYN_SERVICE_MAP ""] ";"] {
            if {[::lyn::util::trim $entry] eq ""} { continue }
            if {![regexp {^\s*([^=\s]+)\s*=\s*(.+)$} $entry -> name urls]} { error "LYN_SERVICE_MAP: can't read '$entry'" }
            service $name [split $urls ,]
        }
        if {([dict size $services] > 0 || $self ne "") && ![is_configured]} {
            error "Services need LYN_SERVICE_SECRET: calls between them are signed"
        }
    }

    proc _canonical {fields} {
        foreach f $fields { if {[::lyn::html::has_ctrl $f]} { error "Control character in a service call" } }
        return [join $fields "\n"]
    }

    # Headers that prove who sends this request, to whom, for which user, and that it is new. All are signed.
    proc sign_request {serviceName method path body {alg "hmac"} {hopCount 0} {target "*"} {user ""} {ip ""}} {
        variable hmac_secret; variable ed_private; variable max_hops
        if {$hopCount >= $max_hops} { ::lyn::throw_http 508 "Service mesh hop cap ($max_hops) exceeded (H-18)" }
        set ts [clock seconds]
        set nonce [::lyn::crypto::random_hex 16]
        incr hopCount
        set canonical [_canonical [list $alg $serviceName $target $method $path $ts $nonce $hopCount $user $ip [::lyn::crypto::sha256_hex_bin $body]]]
        if {$alg eq "ed25519"} {
            if {$ed_private eq ""} { error "No Ed25519 key to sign with" }
            set sig [::lyn::crypto::ed25519_sign $canonical $ed_private]
        } else {
            if {$hmac_secret eq ""} { error "No LYN_SERVICE_SECRET to sign with" }
            set sig [::lyn::crypto::hmac_sha256_b64url $canonical $hmac_secret]
        }
        return [dict create \
            X-Lyn-Service $serviceName \
            X-Lyn-Service-Target $target \
            X-Lyn-Service-Alg $alg \
            X-Lyn-Service-Ts $ts \
            X-Lyn-Service-Nonce $nonce \
            X-Lyn-Service-Hop $hopCount \
            X-Lyn-Service-User $user \
            X-Lyn-Service-Ip $ip \
            X-Lyn-Service-Sig $sig \
        ]
    }

    # {1 ok {from hop user ip}} or {0 reason}
    proc verify_request {headers method path body {audience ""}} {
        variable hmac_secret; variable ed_publics; variable seen_nonces; variable max_hops; variable window; variable max_nonces
        set h [dict create user "" ip ""]
        dict for {k v} $headers {
            if {[regexp -nocase {^x-lyn-service(?:-(target|alg|ts|nonce|hop|user|ip|sig))?$} $k -> part]} { dict set h [expr {$part eq "" ? "from" : [string tolower $part]}] $v }
        }
        foreach k {from target alg ts nonce hop sig} {
            if {![dict exists $h $k] || [dict get $h $k] eq ""} { return [list 0 "Missing service signature ($k)"] }
        }
        foreach k {from target alg ts nonce hop sig user ip} { set $k [dict get $h $k] }
        if {![regexp {^[0-9]{1,12}$} $ts] || ![regexp {^[0-9]{1,3}$} $hop] || ![regexp {^[0-9a-f]{32}$} $nonce]} { return [list 0 "Malformed service signature"] }
        if {$hop > $max_hops} { return [list 0 "Hop cap exceeded (H-18)"] }
        if {$audience ne "" && $target ne $audience} { return [list 0 "This call is for another service"] }
        set now [clock seconds]
        if {abs($now - $ts) > $window} { return [list 0 "Timestamp outside replay window"] }
        if {[dict exists $seen_nonces $nonce]} { return [list 0 "Nonce replay detected (H-18)"] }

        if {[catch {_canonical [list $alg $from $target $method $path $ts $nonce $hop $user $ip [::lyn::crypto::sha256_hex_bin $body]]} canonical]} {
            return [list 0 "Malformed service signature"]
        }
        set ok 0
        if {[dict exists $ed_publics $from]} {
            # A service with a key of its own can't be imitated with the shared secret
            if {$alg eq "ed25519"} { set ok [::lyn::crypto::ed25519_verify $canonical $sig [dict get $ed_publics $from]] }
        } elseif {$alg eq "hmac" && $hmac_secret ne ""} {
            set ok [::lyn::crypto::constant_time_eq $sig [::lyn::crypto::hmac_sha256_b64url $canonical $hmac_secret]]
        }
        if {!$ok} { return [list 0 "Invalid service signature"] }
        # A nonce is remembered for as long as its time stamp is accepted
        if {[dict size $seen_nonces] % 500 == 499 || [dict size $seen_nonces] >= $max_nonces} {
            dict for {k t} $seen_nonces { if {$now - $t > 2 * $window} { dict unset seen_nonces $k } }
            if {[dict size $seen_nonces] >= $max_nonces} { return [list 0 "Too many service calls"] }
        }
        dict set seen_nonces $nonce $now
        return [list 1 "ok" [dict create from $from hop $hop user $user ip $ip]]
    }

    # The service that runs this function elsewhere, or "": it runs here
    proc remote {spec} {
        variable services; variable self
        set svc [expr {[dict exists $spec attributes service] ? [dict get $spec attributes service] : ""}]
        return [expr {$svc ne "" && $svc ne $self && [dict exists $services $svc] ? $svc : ""}]
    }

    # The signed-in user for another service: no password hash or other secret of the row
    proc _public_user {} {
        set u [::lyn::auth::user]
        if {$u eq ""} { return "" }
        set out [dict create]
        dict for {k v} $u {
            if {![regexp -nocase {pass|secret|token|hash|salt} $k]} { dict set out $k [expr {[::lyn::json::is_jval $v] ? $v : [::lyn::json::jstr $v]}] }
        }
        return [::lyn::crypto::b64url_encode [::lyn::util::utf8 [::lyn::json::encode [::lyn::json::jobj $out]]]]
    }

    # Calls function `fn` of a service with typed arguments and gives its typed result
    proc call {svc fn argsList {ip ""}} {
        variable services; variable turn; variable self; variable hop; variable ed_private; variable client; variable timeout_ms
        if {![dict exists $services $svc]} { ::lyn::throw_http 503 "Service '$svc' has no address" }
        set urls [dict get $services $svc]
        set body [::lyn::util::utf8 [::lyn::json::encode [::lyn::json::obj fn [::lyn::json::jstr $fn] args [::lyn::json::jarr $argsList]]]]
        set user [_public_user]
        set n [llength $urls]
        set why ""
        for {set k 0} {$k < $n} {incr k} {
            set t [expr {[dict exists $turn $svc] ? [dict get $turn $svc] % $n : 0}]
            dict set turn $svc [expr {$t + 1}]
            set url "[lindex $urls $t]/_lyn/rpc"
            regexp {^https?://[^/]+(/.*)$} $url -> path
            set headers [dict merge {Content-Type application/json Accept application/json X-Lyn-Rpc 1} \
                [sign_request [expr {$self eq "" ? "gateway" : $self}] POST $path $body [expr {$ed_private ne "" ? "ed25519" : "hmac"}] $hop $svc $user $ip]]
            if {[catch {
                if {$client ne ""} { uplevel #0 [list {*}$client POST $url $headers $body] } else { ::lyn::outbound::request_binary POST $url $headers $body $timeout_ms 1 }
            } res opts]} {
                set why $res
                # Only a call that never arrived may go to the next address: others may have run
                if {[lrange [dict get $opts -errorcode] 0 1] in {{LYN_OUTBOUND_FAILED 7} {LYN_OUTBOUND_FAILED 6} {LYN_OUTBOUND_DNS}}} { continue }
                break
            }
            set status [dict get $res status]
            if {[catch {::lyn::json::parse [dict get $res body]} answer] || [::lyn::json::jtype $answer] ne "object"} {
                set why "HTTP $status"
                # A proxy without a service behind it. A 503 of the function itself has run, and is passed on below
                if {$status == 503} { continue }
                break
            }
            if {$status < 300 && [::lyn::json::jtype [::lyn::json::jget $answer ok]] eq "bool" && [::lyn::json::jval [::lyn::json::jget $answer ok]]} {
                return [::lyn::json::jget $answer result]
            }
            # What the function refused, in its own words
            if {($status >= 400 && $status < 500) || $status == 503} {
                set data [::lyn::json::jget $answer data]
                set errs [expr {$status == 422 && [::lyn::json::jtype $data] eq "object" ? [::lyn::json::unwrap [::lyn::json::jget $data errors]] : ""}]
                if {$errs ne ""} { ::lyn::throw_validation $errs }
                ::lyn::throw_http $status [::lyn::json::jget_str $answer error "HTTP $status"]
            }
            set why "HTTP $status [::lyn::json::jget_str $answer error {}]"
            break
        }
        # The reason names addresses inside the network: for the log only
        ::lyn::app::_log_error {method CALL path /_lyn/rpc} "service '$svc', $fn: $why" "" 502
        ::lyn::throw_http 502 "Service '$svc' didn't answer"
    }

    # What a service answers: signed calls of its own functions, nothing else
    proc serve_node {req} {
        variable self; variable hop
        if {[dict get $req path] ne "/_lyn/rpc" || [dict get $req method] ne "POST"} { return [::lyn::http::response_text "404 Not Found" 404] }
        set error [::lyn::json::jstr "Service call refused"]
        foreach {ok why claims} [verify_request [dict get $req headers] POST [dict get $req path] [dict get $req body] $self] {}
        if {!$ok} {
            ::lyn::app::_log_error $req "service call refused: $why" "" 401
            return [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 0] error $error] 401]
        }
        set hop [dict get $claims hop]
        if {[dict get $claims ip] ne ""} { dict set req remoteAddr [dict get $claims ip] }
        ::lyn::auth::set_propagated_user ""
        if {[dict get $claims user] ne ""} {
            ::lyn::auth::set_propagated_user [::lyn::json::parse_plain [::lyn::util::text [::lyn::crypto::b64url_decode [dict get $claims user]]]]
        }
        if {[catch {::lyn::http::json_body $req 64} payload] || [::lyn::json::jtype $payload] ne "object"} {
            return [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 0] error [::lyn::json::jstr "Bad request"]] 400]
        }
        set fn [::lyn::json::jget_str $payload fn ""]
        set spec [::lyn::rpc::get $fn]
        if {$spec eq "" || ![dict exists $spec attributes service] || [dict get $spec attributes service] ne $self} {
            return [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 0] error [::lyn::json::jstr "Unknown server function '$fn'"]] 404]
        }
        foreach {st bodyObj headers} [::lyn::rpc::invoke_single $fn [::lyn::json::jval [::lyn::json::jget $payload args [::lyn::json::jarr {}]]] $req 1] {}
        return [::lyn::http::response_json $bodyObj $st $headers]
    }
}

namespace eval ::lyn::lsp {
    proc _answer {id result} { return [::lyn::json::obj jsonrpc [::lyn::json::jstr "2.0"] id $id result $result] }

    # The project that a file belongs to: the folder above it with a lyn.json, or ""
    proc _project_of {path} {
        set dir [file dirname $path]
        while {1} {
            if {[file isfile [file join $dir lyn.json]]} { return $dir }
            if {[file dirname $dir] eq $dir} { return "" }
            set dir [file dirname $dir]
        }
    }

    # The errors of one file: {line column message}…  Inside a project it is checked with the other files.
    proc _errors {uri text} {
        set path $uri
        if {[regexp {^file://(/.*)$} $uri -> p]} { set path [file normalize [::lyn::html::url_decode $p 0]] }
        set root [expr {[string match /* $path] ? [_project_of $path] : ""}]
        set out [list]
        if {$root ne ""} {
            dict set ::lyn::project::unsaved $path $text
            foreach e [::lyn::project::check [::lyn::project::new $root]] {
                if {[dict get $e file] eq $path} { lappend out [list [dict get $e line] [dict get $e column] [dict get $e message]] }
            }
        } elseif {[catch {::lyn::compiler::compile_source $text $path} err opts]} {
            set ec [dict get $opts -errorcode]
            lappend out [expr {[lindex $ec 0] eq "LYN_COMPILE_ERROR" ? [list [lindex $ec 2] [lindex $ec 3] $err] : [list 1 1 $err]}]
        }
        return $out
    }

    proc _diagnostics {uri text} {
        set diags [list]
        foreach e [_errors $uri $text] {
            foreach {line col msg} $e {}
            set line [expr {max(0, $line - 1)}]; set col [expr {max(0, $col - 1)}]
            lappend diags [::lyn::json::obj \
                range [::lyn::json::obj \
                    start [::lyn::json::obj line [::lyn::json::jint $line] character [::lyn::json::jint $col]] \
                    end [::lyn::json::obj line [::lyn::json::jint $line] character [::lyn::json::jint [expr {$col + 1}]]]] \
                severity [::lyn::json::jint 1] source [::lyn::json::jstr "lyn-tcl"] message [::lyn::json::jstr $msg]]
        }
        return [::lyn::json::obj jsonrpc [::lyn::json::jstr "2.0"] method [::lyn::json::jstr "textDocument/publishDiagnostics"] \
            params [::lyn::json::obj uri [::lyn::json::jstr $uri] diagnostics [::lyn::json::jarr $diags]]]
    }

    # One message from the editor, as a plain dict; gives the answer, or "" when there is none
    proc handle_message {msg {id ""}} {
        if {$id eq ""} { set id [expr {[dict exists $msg id] ? [::lyn::json::jint [dict get $msg id]] : ""}] }
        switch -- [expr {[dict exists $msg method] ? [dict get $msg method] : ""}] {
            initialize {
                return [_answer $id [::lyn::json::obj \
                    serverInfo [::lyn::json::obj name [::lyn::json::jstr "lyn-tcl-lsp"] version [::lyn::json::jstr $::lyn::version]] \
                    capabilities [::lyn::json::obj textDocumentSync [::lyn::json::jint 1] \
                        completionProvider [::lyn::json::obj triggerCharacters [::lyn::json::jarr [list [::lyn::json::jstr "@"]]]]]]]
            }
            textDocument/completion {
                set items [list]
                foreach lbl {@Route @Server @Auth @Can @Permission @RateLimit @Admin @Middleware @Service state derived context prop Page::title Page::head} {
                    lappend items [::lyn::json::obj label [::lyn::json::jstr $lbl] kind [::lyn::json::jint 14]]
                }
                return [_answer $id [::lyn::json::jarr $items]]
            }
            textDocument/didOpen {
                return [_diagnostics [dict get $msg params textDocument uri] [dict get $msg params textDocument text]]
            }
            textDocument/didChange {
                return [_diagnostics [dict get $msg params textDocument uri] [dict get [lindex [dict get $msg params contentChanges] end] text]]
            }
            textDocument/didClose {
                set ::lyn::project::unsaved [dict create]
                return ""
            }
            shutdown { return [_answer $id [::lyn::json::jnull]] }
        }
        if {$id eq ""} { return "" }
        return [::lyn::json::obj jsonrpc [::lyn::json::jstr "2.0"] id $id \
            error [::lyn::json::obj code [::lyn::json::jint -32601] message [::lyn::json::jstr "Method not found"]]]
    }

    # Content-Length counts bytes, so both channels carry bytes
    proc serve {in out} {
        fconfigure $in -translation binary
        fconfigure $out -translation binary -buffering none
        while {1} {
            set len 0
            while {[gets $in line] > 0} {
                if {$line eq "\r"} { break }
                regexp -nocase {^Content-Length:\s*([0-9]+)} $line -> len
            }
            if {[eof $in] || $len == 0} { return }
            set typed [::lyn::json::parse [::lyn::util::text [read $in $len]]]
            set msg [::lyn::json::unwrap $typed]
            if {[dict exists $msg method] && [dict get $msg method] eq "exit"} { return }
            if {[catch {handle_message $msg [::lyn::json::jget $typed id]} answer]} {
                puts stderr $::errorInfo
                continue
            }
            if {$answer eq ""} { continue }
            set bytes [::lyn::util::utf8 [::lyn::json::encode $answer]]
            puts -nonewline $out "Content-Length: [string length $bytes]\r\n\r\n$bytes"
        }
    }
}
