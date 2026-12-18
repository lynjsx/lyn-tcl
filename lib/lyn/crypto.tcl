# lib/lyn/crypto.tcl — CSPRNG, SHA-256, HMAC-SHA256, PBKDF2, Constant-Time Compare, Base64URL & Ed25519 (Tcl 8.5+)

namespace eval ::lyn::crypto {
    variable pbkdf2_iterations 600000
    variable openssl_bin ""

    proc _find_openssl {} {
        variable openssl_bin
        if {$openssl_bin ne ""} { return $openssl_bin }
        foreach cand {/opt/homebrew/bin/openssl /usr/local/bin/openssl /usr/bin/openssl} {
            if {[file executable $cand]} {
                set openssl_bin $cand
                return $openssl_bin
            }
        }
        set openssl_bin "openssl"
        return $openssl_bin
    }

    proc random_bytes {n} {
        set fh [open /dev/urandom rb]
        fconfigure $fh -translation binary
        set data [read $fh $n]
        close $fh
        if {[string length $data] != $n} {
            return -code error "CSPRNG read failed"
        }
        return $data
    }

    proc hex_encode {bin} {
        binary scan $bin H* hex
        return $hex
    }

    proc hex_decode {hex} {
        return [binary format H* $hex]
    }

    proc random_hex {numBytes} {
        return [hex_encode [random_bytes $numBytes]]
    }

    # Pure-Tcl Base64 & Base64URL (works on Tcl 8.5 even without tcllib)
    variable b64_chars "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

    proc b64_encode {bin} {
        variable b64_chars
        set len [string length $bin]
        set out ""
        for {set i 0} {$i < $len} {incr i 3} {
            binary scan [string range $bin $i [expr {$i + 2}]] cu* bytes
            set n [llength $bytes]
            set b0 [lindex $bytes 0]
            set b1 [expr {$n > 1 ? [lindex $bytes 1] : 0}]
            set b2 [expr {$n > 2 ? [lindex $bytes 2] : 0}]
            set triple [expr {($b0 << 16) | ($b1 << 8) | $b2}]
            append out [string index $b64_chars [expr {($triple >> 18) & 0x3f}]]
            append out [string index $b64_chars [expr {($triple >> 12) & 0x3f}]]
            append out [expr {$n > 1 ? [string index $b64_chars [expr {($triple >> 6) & 0x3f}]] : "="}]
            append out [expr {$n > 2 ? [string index $b64_chars [expr {$triple & 0x3f}]] : "="}]
        }
        return $out
    }

    proc b64_decode {str} {
        variable b64_chars
        set clean [string map {"\r" "" "\n" "" " " "" "\t" ""} $str]
        set len [string length $clean]
        set out ""
        for {set i 0} {$i < $len} {incr i 4} {
            set c0 [string index $clean $i]
            set c1 [string index $clean [expr {$i + 1}]]
            set c2 [string index $clean [expr {$i + 2}]]
            set c3 [string index $clean [expr {$i + 3}]]
            set v0 [string first $c0 $b64_chars]
            set v1 [string first $c1 $b64_chars]
            set v2 [expr {$c2 eq "=" || $c2 eq "" ? 0 : [string first $c2 $b64_chars]}]
            set v3 [expr {$c3 eq "=" || $c3 eq "" ? 0 : [string first $c3 $b64_chars]}]
            if {$v0 < 0 || $v1 < 0 || $v2 < 0 || $v3 < 0} {
                return -code error "Invalid base64 input"
            }
            set triple [expr {($v0 << 18) | ($v1 << 12) | ($v2 << 6) | $v3}]
            append out [binary format c [expr {($triple >> 16) & 0xff}]]
            if {$c2 ne "=" && $c2 ne ""} {
                append out [binary format c [expr {($triple >> 8) & 0xff}]]
            }
            if {$c3 ne "=" && $c3 ne ""} {
                append out [binary format c [expr {$triple & 0xff}]]
            }
        }
        return $out
    }

    proc b64url_encode {bin} {
        set s [b64_encode $bin]
        set s [string map {"+" "-" "/" "_"} $s]
        return [string trimright $s "="]
    }

    proc b64url_decode {str} {
        set s [string map {"-" "+" "_" "/"} $str]
        set rem [expr {[string length $s] % 4}]
        if {$rem == 2} { append s "==" } elseif {$rem == 3} { append s "=" }
        return [b64_decode $s]
    }

    proc sha256_hex {data} { return [hex_encode [_sha256 [::lyn::util::utf8 $data]]] }
    proc sha256_bin {data} { return [_sha256 [::lyn::util::utf8 $data]] }
    proc sha256_hex_bin {binData} { return [hex_encode [_sha256 $binData]] }

    # SHA-256 (FIPS 180-4) in plain Tcl: nothing to install, and no process for each hash.
    # OpenSSL takes over where starting it costs less than the hash.
    variable sha_k [list \
        0x428a2f98 0x71374491 0xb5c0fbcf 0xe9b5dba5 0x3956c25b 0x59f111f1 0x923f82a4 0xab1c5ed5 \
        0xd807aa98 0x12835b01 0x243185be 0x550c7dc3 0x72be5d74 0x80deb1fe 0x9bdc06a7 0xc19bf174 \
        0xe49b69c1 0xefbe4786 0x0fc19dc6 0x240ca1cc 0x2de92c6f 0x4a7484aa 0x5cb0a9dc 0x76f988da \
        0x983e5152 0xa831c66d 0xb00327c8 0xbf597fc7 0xc6e00bf3 0xd5a79147 0x06ca6351 0x14292967 \
        0x27b70a85 0x2e1b2138 0x4d2c6dfc 0x53380d13 0x650a7354 0x766a0abb 0x81c2c92e 0x92722c85 \
        0xa2bfe8a1 0xa81a664b 0xc24b8b70 0xc76c51a3 0xd192e819 0xd6990624 0xf40e3585 0x106aa070 \
        0x19a4c116 0x1e376c08 0x2748774c 0x34b0bcb5 0x391c0cb3 0x4ed8aa4a 0x5b9cca4f 0x682e6ff3 \
        0x748f82ee 0x78a5636f 0x84c87814 0x8cc70208 0x90befffa 0xa4506ceb 0xbef9a3f7 0xc67178f2]
    variable sha_h [list \
        0x6a09e667 0xbb67ae85 0x3c6ef372 0xa54ff53a 0x510e527f 0x9b05688c 0x1f83d9ab 0x5be0cd19]
    variable sha_openssl_from 20000

    proc _sha256 {bin} {
        variable sha_h; variable sha_openssl_from
        if {[string length $bin] >= $sha_openssl_from} {
            set tmp [::lyn::util::private_temp_file sha $bin]
            set rc [catch {exec [_find_openssl] dgst -sha256 $tmp} out]
            file delete -force $tmp
            if {$rc == 0 && [regexp {([0-9a-fA-F]{64})\s*$} $out -> hex]} { return [hex_decode $hex] }
        }
        return [binary format I8 [_sha256_blocks $sha_h "$bin[_sha256_pad [string length $bin]]"]]
    }

    proc _sha256_pad {len} {
        return "\x80[string repeat "\x00" [expr {(55 - $len) % 64}]][binary format W [expr {$len * 8}]]"
    }

    proc _sha256_blocks {state data} {
        variable sha_k
        foreach {h0 h1 h2 h3 h4 h5 h6 h7} $state {}
        set len [string length $data]
        for {set at 0} {$at < $len} {incr at 64} {
            binary scan $data @${at}Iu16 w
            for {set i 16} {$i < 64} {incr i} {
                set x [lindex $w end-14]
                set y [lindex $w end-1]
                lappend w [expr {([lindex $w end-15] + [lindex $w end-6]
                    + ((($x >> 7) | ($x << 25)) ^ (($x >> 18) | ($x << 14)) ^ ($x >> 3)) % 0x100000000
                    + ((($y >> 17) | ($y << 15)) ^ (($y >> 19) | ($y << 13)) ^ ($y >> 10)) % 0x100000000) & 0xffffffff}]
            }
            set a $h0; set b $h1; set c $h2; set d $h3; set e $h4; set f $h5; set g $h6; set h $h7
            foreach k $sha_k v $w {
                set t [expr {$h + ((($e >> 6) | ($e << 26)) ^ (($e >> 11) | ($e << 21)) ^ (($e >> 25) | ($e << 7))) % 0x100000000
                    + (($e & $f) ^ (~$e & $g)) + $k + $v}]
                set h $g; set g $f; set f $e
                set e [expr {($d + $t) & 0xffffffff}]
                set n [expr {($t + ((($a >> 2) | ($a << 30)) ^ (($a >> 13) | ($a << 19)) ^ (($a >> 22) | ($a << 10))) % 0x100000000
                    + (($a & $b) ^ ($a & $c) ^ ($b & $c))) & 0xffffffff}]
                set d $c; set c $b; set b $a; set a $n
            }
            set h0 [expr {($h0 + $a) & 0xffffffff}]; set h1 [expr {($h1 + $b) & 0xffffffff}]
            set h2 [expr {($h2 + $c) & 0xffffffff}]; set h3 [expr {($h3 + $d) & 0xffffffff}]
            set h4 [expr {($h4 + $e) & 0xffffffff}]; set h5 [expr {($h5 + $f) & 0xffffffff}]
            set h6 [expr {($h6 + $g) & 0xffffffff}]; set h7 [expr {($h7 + $h) & 0xffffffff}]
        }
        return [list $h0 $h1 $h2 $h3 $h4 $h5 $h6 $h7]
    }

    proc hmac_sha256_hex {key data} {
        return [hex_encode [hmac_sha256_bin [::lyn::util::utf8 $key] [::lyn::util::utf8 $data]]]
    }

    proc hmac_sha256_bin {keyBin dataBin} {
        foreach {in out} [_hmac_key $keyBin] {}
        return [_hmac_with $in $out $dataBin]
    }

    # What a key comes to: the two hash states after it, so that many HMACs with one key cost half
    proc _hmac_key {keyBin} {
        variable sha_h
        if {[string length $keyBin] > 64} { set keyBin [_sha256 $keyBin] }
        binary scan [binary format a64 $keyBin] Iu16 words
        set in [list]; set out [list]
        foreach w $words { lappend in [expr {$w ^ 0x36363636}]; lappend out [expr {$w ^ 0x5c5c5c5c}] }
        return [list [_sha256_blocks $sha_h [binary format I16 $in]] [_sha256_blocks $sha_h [binary format I16 $out]]]
    }

    proc _hmac_with {in out dataBin} {
        set inner [binary format I8 [_sha256_blocks $in "$dataBin[_sha256_pad [expr {64 + [string length $dataBin]}]]"]]
        return [binary format I8 [_sha256_blocks $out "$inner[_sha256_pad 96]"]]
    }

    proc hmac_sha256_b64url {data key} {
        set kb [::lyn::util::utf8 $key]
        set db [::lyn::util::utf8 $data]
        return [b64url_encode [hmac_sha256_bin $kb $db]]
    }

    # Constant-time string comparison (never short-circuits on content mismatch)
    proc constant_time_eq {a b} {
        set ba [::lyn::util::utf8 $a]
        set bb [::lyn::util::utf8 $b]
        set la [string length $ba]
        set lb [string length $bb]
        set maxl [expr {$la > $lb ? $la : $lb}]
        set diff [expr {$la ^ $lb}]
        for {set i 0} {$i < $maxl} {incr i} {
            set ca 0; set cb 0
            if {$i < $la} { binary scan [string index $ba $i] cu ca }
            if {$i < $lb} { binary scan [string index $bb $i] cu cb }
            set diff [expr {$diff | ($ca ^ $cb)}]
        }
        return [expr {$diff == 0}]
    }

    # PBKDF2-HMAC-SHA256 through `openssl enc -P`, which reads the password from stdin: an
    # argument list can be read by every user of the machine. Works with OpenSSL 1.1.1+ and
    # LibreSSL; salts other than 8 bytes need OpenSSL 3.2+. Without it, plain Tcl gives the
    # same result, but takes many seconds.
    proc pbkdf2_sha256_hex {password saltHex iterations {dkLen 32}} {
        if {![string is integer -strict $iterations] || $iterations < 1} { return -code error "Invalid iteration count" }
        if {[string length $saltHex] % 2 || ![string is xdigit -strict $saltHex]} { return -code error "Invalid salt" }
        set pwBin [::lyn::util::utf8 $password]
        if {$dkLen == 32 && $pwBin ne "" && ![regexp {[\x00\r\n]} $pwBin]} {
            set cmd [list [_find_openssl] enc -aes-256-ecb -pbkdf2 -iter $iterations -md sha256 -pass stdin -P]
            if {[string length $saltHex] != 16} { lappend cmd -saltlen [expr {[string length $saltHex] / 2}] }
            lappend cmd -S $saltHex
            set pwFile [::lyn::util::private_temp_file pw "$pwBin\n"]
            set rc [catch {exec {*}$cmd < $pwFile 2>@1} out]
            file delete -force $pwFile
            if {$rc == 0 && [regexp -nocase {key\s*=\s*([0-9a-f]{64})} $out -> hex]} { return [string tolower $hex] }
        }
        return [_pbkdf2_tcl $pwBin [hex_decode $saltHex] $iterations $dkLen]
    }

    proc _pbkdf2_tcl {pwBin saltBin iterations dkLen} {
        set out ""
        foreach {hin hout} [_hmac_key $pwBin] {}
        for {set block 1} {[string length $out] < $dkLen} {incr block} {
            set u [_hmac_with $hin $hout "${saltBin}[binary format I $block]"]
            binary scan $u Iu8 acc
            for {set i 2} {$i <= $iterations} {incr i} {
                set u [_hmac_with $hin $hout $u]
                binary scan $u Iu8 ub
                set next [list]
                foreach a $acc b $ub { lappend next [expr {$a ^ $b}] }
                set acc $next
            }
            append out [binary format I8 $acc]
        }
        return [string range [hex_encode $out] 0 [expr {$dkLen * 2 - 1}]]
    }

    # Version 2 of the password format. OpenSSL's salt is 8 bytes on many machines, so the
    # 16-byte salt goes into an HMAC over the password first, and its first half is the salt
    # of PBKDF2: the same hash on every machine.
    proc _derive_v2 {password saltHex iterations} {
        set pre [hex_encode [hmac_sha256_bin [hex_decode $saltHex] [::lyn::util::utf8 $password]]]
        return [pbkdf2_sha256_hex $pre [string range $saltHex 0 15] $iterations]
    }

    proc password_hash {password {iterations ""}} {
        variable pbkdf2_iterations
        if {$iterations eq ""} { set iterations $pbkdf2_iterations }
        set saltHex [random_hex 16]
        return "\$lyn_pbkdf2_v2\$${iterations}\$${saltHex}\$[_derive_v2 $password $saltHex $iterations]"
    }

    proc password_verify {password hash} {
        if {[regexp {^\$lyn_pbkdf2_v2\$([0-9]{1,7})\$([0-9a-f]{32})\$([0-9a-f]{64})$} $hash -> iters saltHex expected]} {
            if {$iters < 1000 || $iters > 5000000} { return 0 }
            return [constant_time_eq [_derive_v2 $password $saltHex $iters] $expected]
        }
        # The first version: verified as before, and due for a rehash
        if {[regexp -nocase {^\$lyn_pbkdf2_sha256\$([0-9]{1,7})\$([0-9a-f]+)\$([0-9a-f]+)$} $hash -> iters saltHex expected]} {
            if {$iters < 1000 || $iters > 5000000} { return 0 }
            set dkLen [expr {[string length $expected] / 2}]
            if {$dkLen < 16 || $dkLen > 64} { return 0 }
            return [constant_time_eq [pbkdf2_sha256_hex $password $saltHex $iters $dkLen] [string tolower $expected]]
        }
        return 0
    }

    proc password_needs_rehash {hash} {
        variable pbkdf2_iterations
        if {![regexp {^\$lyn_pbkdf2_v2\$([0-9]+)\$} $hash -> iters]} { return 1 }
        return [expr {$iters < $pbkdf2_iterations}]
    }

    # --- Ed25519 Keypair / Sign / Verify via OpenSSL (H-18 ServiceMesh) ---

    proc _pem {path} {
        set fh [open $path r]
        set pem [string trim [read $fh]]
        close $fh
        return $pem
    }

    proc ed25519_keygen {} {
        set oss [_find_openssl]
        # The file exists, readable by this user only, before openssl writes the key into it
        set privFile [::lyn::util::private_temp_file key]
        set pubFile [::lyn::util::private_temp_file pub]
        set rc [catch {
            exec $oss genpkey -algorithm ED25519 -out $privFile 2>@1
            exec $oss pkey -in $privFile -pubout -out $pubFile 2>@1
            dict create privatePem [_pem $privFile] publicPem [_pem $pubFile]
        } res]
        file delete -force $privFile $pubFile
        if {$rc != 0} { return -code error "Ed25519 needs OpenSSL 1.1.1 or newer: $res" }
        return $res
    }

    proc ed25519_sign {message privatePem} {
        set oss [_find_openssl]
        set privFile [::lyn::util::private_temp_file key $privatePem]
        set msgFile [::lyn::util::private_temp_file msg [::lyn::util::utf8 $message]]
        set sigFile [::lyn::util::private_temp_file sig]
        set rc [catch {
            exec $oss pkeyutl -sign -inkey $privFile -rawin -in $msgFile -out $sigFile
            set fh [open $sigFile r]; fconfigure $fh -translation binary
            set sig [read $fh]; close $fh
            set sig
        } sig]
        file delete -force $privFile $msgFile $sigFile
        if {$rc != 0} { return -code error "Ed25519 sign failed: $sig" }
        return [b64url_encode $sig]
    }

    proc ed25519_verify {message sigB64Url publicPem} {
        if {[catch {b64url_decode $sigB64Url} sigBin]} { return 0 }
        set oss [_find_openssl]
        set pubFile [::lyn::util::private_temp_file pub $publicPem]
        set msgFile [::lyn::util::private_temp_file msg [::lyn::util::utf8 $message]]
        set sigFile [::lyn::util::private_temp_file sig $sigBin]
        set rc [catch {exec $oss pkeyutl -verify -pubin -inkey $pubFile -rawin -in $msgFile -sigfile $sigFile} out]
        catch {file delete -force $pubFile $msgFile $sigFile}
        return [expr {$rc == 0}]
    }
}
