# lib/lyn/core.tcl — HTML Escaping, Security Validators (H-08/H-09), URL/CSV/Date Utilities, Structured Errors

namespace eval ::lyn {
    variable root_dir [file normalize [file join [file dirname [info script]] .. ..]]
    variable version "0.2.2"

    proc root_dir {} {
        variable root_dir
        return $root_dir
    }

    # Structured framework exceptions via Tcl -errorcode
    proc throw_http {status message {data ""}} {
        return -code error -errorcode [list LYN_HTTP $status $data] $message
    }

    proc throw_validation {errorsDict} {
        set flat [list]
        foreach k [lsort [dict keys $errorsDict]] {
            foreach msg [dict get $errorsDict $k] { lappend flat $msg }
        }
        set first [expr {[llength $flat] > 0 ? [lindex $flat 0] : "Validation failed."}]
        set extra [expr {[llength $flat] - 1}]
        set summary [expr {$extra > 0 ? "$first (and $extra more error[expr {$extra == 1 ? {} : {s}}])" : $first}]
        return -code error -errorcode [list LYN_VALIDATION $errorsDict] $summary
    }

    proc throw_redirect {location {status 302}} {
        return -code error -errorcode [list LYN_REDIRECT $status $location] "Redirect to $location"
    }

    proc throw_not_found {{message "Not Found"}} {
        return -code error -errorcode [list LYN_NOT_FOUND] $message
    }
}

namespace eval ::lyn::html {
    proc escape {str} {
        return [string map {
            "&" "&amp;"
            "<" "&lt;"
            ">" "&gt;"
            "\"" "&quot;"
            "'" "&#39;"
        } $str]
    }

    proc unescape {str} {
        return [string map {&lt; < &gt; > &quot; \" &#39; ' &amp; &} $str]
    }

    # url, or about:blank when its scheme could run script or open a page of its own (javascript:,
    # data:text/html). The same rules as safeUrl() in runtime/dist/lyn.js.
    proc safe_url {url {attr href}} {
        if {$attr eq "srcset"} {
            foreach c [split $url ,] {
                set u [lindex [regexp -inline {\S+} $c] 0]
                if {[safe_url $u src] ne $u} { return about:blank }
            }
            return $url
        }
        set bare [string map {"\t" "" "\n" "" "\r" ""} [regsub {^[\u0000-\u0020]+} $url ""]]
        if {![regexp -nocase {^([a-z][a-z0-9+.\-]*):} $bare -> scheme]} { return $url }
        if {[string tolower $scheme] in {http https mailto tel sms blob}} { return $url }
        if {$attr in {src poster} && [regexp -nocase {^data:image/} $bare]} { return $url }
        return about:blank
    }

    proc _css_escape {css} {
        return [string map {\\; \\; \\\\ \\\\ \\\u007b \\\u007b \\\u007d \\\u007d ; \\; \u007b \\\u007b \u007d \\\u007d} $css]
    }

    proc _tokens {v} {
        set out [list]
        if {[::lyn::json::jtype $v] eq "array"} {
            foreach it [::lyn::json::jval $v] { if {[::lyn::ssr::on $it]} { lappend out [::lyn::ssr::shown $it] } }
        } else {
            foreach {k it} [::lyn::json::jval $v] {
                if {[::lyn::ssr::on $it]} { lappend out [if {[string is digit $k]} {::lyn::ssr::shown $it} else {set k}] }
            }
        }
        return [join $out " "]
    }

    # The text of an attribute for a typed value, " name=\"value\"" or nothing: what applyAttr() in
    # runtime/dist/lyn.js does in the browser.
    proc attribute {name v} {
        if {$name eq "className"} { set name class } elseif {$name eq "htmlFor"} { set name for }
        set lower [string tolower $name]
        set type [::lyn::json::jtype $v]
        set val [::lyn::json::jval $v]
        if {$lower in {disabled checked selected readonly required multiple hidden open autofocus novalidate}} {
            return [expr {[::lyn::ssr::on $v] ? " $name" : ""}]
        }
        if {[string match on* $lower] || $lower eq "srcdoc"} { return "" }
        if {$type eq "bool" && ($lower in {draggable spellcheck contenteditable} || [string match aria-* $lower])} {
            return " $name=\"[expr {$val ? "true" : "false"}]\""
        }
        if {$type in {null undefined function builtin short} || ($type eq "bool" && !$val)} {
            return [expr {$name eq "value" ? " value=\"\"" : ""}]
        }
        if {$name eq "style" && $type eq "object"} {
            set out [list]
            foreach {k it} $val {
                if {[::lyn::json::jtype $it] in {null undefined} || $it eq [::lyn::json::jbool 0]} { continue }
                lappend out "[_css_escape $k]:[_css_escape [::lyn::ssr::shown $it]]"
            }
            return " style=\"[escape [join $out ";"]]\""
        }
        if {$name eq "class"} {
            set cls [if {$type in {array object}} {_tokens $v} else {::lyn::ssr::shown $v}]
            return [expr {$cls eq "" ? "" : " class=\"[escape $cls]\""}]
        }
        if {$type eq "bool"} { return " $name" }
        set text [if {$type in {array object}} {_tokens $v} else {::lyn::ssr::shown $v}]
        if {$lower in {href xlink:href src action formaction poster cite srcset}} { set text [safe_url $text $lower] }
        return " $name=\"[escape $text]\""
    }

    proc has_ctrl {s} {
        return [regexp {[\x00-\x1f\x7f]} $s]
    }

    proc has_crlf_nul {s} {
        return [regexp {[\r\n\x00]} $s]
    }

    # RFC 9110 HTTP header token validation (H-08)
    proc is_valid_header_name {name} {
        if {$name eq ""} { return 0 }
        return [regexp {^[!#$%&'*+\-.^_`|~0-9A-Za-z]+$} $name]
    }

    # H-08: refuse CR/LF/NUL in header values
    proc check_header {name value} {
        if {![is_valid_header_name $name]} {
            return -code error -errorcode {LYN_INVALID_HEADER} "Invalid HTTP header name '$name'"
        }
        if {[has_crlf_nul $value]} {
            return -code error -errorcode {LYN_INVALID_HEADER} "Header value for '$name' contains CR/LF/NUL (H-08)"
        }
    }

    # H-09: Safe relative redirect validation (blocks //evil.com, /\evil, http://evil, CR/LF)
    proc is_safe_redirect {url} {
        if {$url eq "" || [has_ctrl $url]} { return 0 }
        if {[string index $url 0] ne "/"} { return 0 }
        set second [string index $url 1]
        if {$second eq "/" || $second eq "\\"} { return 0 }
        if {[string first "\\" $url] >= 0} { return 0 }
        return 1
    }

    # Canonical path (H-09: collapse //, strip trailing / except root, encode \ as %5C)
    proc canonical_path {path} {
        set p [string map {"\\" "%5C"} $path]
        while {[string first "//" $p] >= 0} {
            set p [string map {"//" "/"} $p]
        }
        if {$p eq "" || [string index $p 0] ne "/"} { set p "/$p" }
        if {[string length $p] > 1 && [string index $p end] eq "/"} {
            set p [string range $p 0 end-1]
        }
        return $p
    }

    proc url_encode {str} {
        set bin [::lyn::util::utf8 $str]
        set out ""
        set len [string length $bin]
        for {set i 0} {$i < $len} {incr i} {
            set ch [string index $bin $i]
            if {[regexp {^[A-Za-z0-9\-_.~]$} $ch]} {
                append out $ch
            } else {
                binary scan $ch cu byte
                append out [format "%%%02X" $byte]
            }
        }
        return $out
    }

    proc url_decode {str {plusAsSpace 1}} {
        if {$plusAsSpace} { set str [string map {"+" " "} $str] }
        set out ""
        set len [string length $str]
        for {set i 0} {$i < $len} {incr i} {
            set ch [string index $str $i]
            if {$ch eq "%" && $i + 2 < $len} {
                set hex [string range $str [expr {$i + 1}] [expr {$i + 2}]]
                if {[string is xdigit -strict $hex]} {
                    scan $hex %x byte
                    append out [binary format c $byte]
                    incr i 2
                    continue
                }
            }
            append out $ch
        }
        return [::lyn::util::text $out]
    }

    proc parse_query {qs} {
        set out [dict create]
        if {$qs eq ""} { return $out }
        foreach part [split $qs "&"] {
            if {$part eq ""} { continue }
            set eq [string first "=" $part]
            if {$eq < 0} {
                dict set out [url_decode $part] ""
            } else {
                set k [url_decode [string range $part 0 [expr {$eq - 1}]]]
                set v [url_decode [string range $part [expr {$eq + 1}] end]]
                dict set out $k $v
            }
        }
        return $out
    }
}

namespace eval ::lyn::csv {
    proc escape {val} {
        set s "$val"
        if {[regexp {[,"\r\n]} $s]} {
            return "\"[string map {"\"" "\"\""} $s]\""
        }
        return $s
    }

    proc parse {content} {
        # Strip UTF-8 BOM if present
        if {[string length $content] > 0 && [string index $content 0] eq "\uFEFF"} {
            set content [string range $content 1 end]
        }
        set records [list]
        set cur ""
        set inQuotes 0
        set len [string length $content]
        for {set i 0} {$i < $len} {incr i} {
            set ch [string index $content $i]
            if {$ch eq "\""} {
                set inQuotes [expr {!$inQuotes}]
                append cur $ch
            } elseif {!$inQuotes && ($ch eq "\n" || $ch eq "\r")} {
                if {$ch eq "\r" && $i + 1 < $len && [string index $content [expr {$i + 1}]] eq "\n"} {
                    incr i
                }
                if {[string trim $cur] ne ""} { lappend records $cur }
                set cur ""
            } else {
                append cur $ch
            }
        }
        if {[string trim $cur] ne ""} { lappend records $cur }
        if {[llength $records] == 0} { return [dict create headers [list] rows [list]] }

        set rawHeaders [_parse_line [lindex $records 0]]
        set headers [list]
        foreach h $rawHeaders { lappend headers [string tolower [string trim $h]] }
        set rows [list]
        foreach line [lrange $records 1 end] {
            set vals [_parse_line $line]
            set row [dict create]
            set idx 0
            foreach h $headers {
                if {$h ne ""} {
                    dict set row $h [if {$idx < [llength $vals]} {string trim [lindex $vals $idx]}]
                }
                incr idx
            }
            lappend rows $row
        }
        return [dict create headers $headers rows $rows]
    }

    proc _parse_line {line} {
        set fields [list]
        set cur ""
        set inQuotes 0
        set len [string length $line]
        for {set i 0} {$i < $len} {incr i} {
            set ch [string index $line $i]
            if {$inQuotes} {
                if {$ch eq "\""} {
                    if {$i + 1 < $len && [string index $line [expr {$i + 1}]] eq "\""} {
                        append cur "\""
                        incr i
                    } else {
                        set inQuotes 0
                    }
                } else {
                    append cur $ch
                }
            } else {
                if {$ch eq "\""} {
                    set inQuotes 1
                } elseif {$ch eq ","} {
                    lappend fields $cur
                    set cur ""
                } else {
                    append cur $ch
                }
            }
        }
        lappend fields $cur
        return $fields
    }
}

namespace eval ::lyn::util {
    # Tcl 9 gives up at bytes that aren't UTF-8 and at half a character. Tcl 8 goes on, and so does Lyn on both
    variable tcl9 [expr {[info tclversion] >= 9}]
    variable lenient [if {$tcl9} {list -profile tcl8}]
    # The text of bytes that a visitor, a file or another server sent
    proc text {bytes} { variable lenient; return [encoding convertfrom {*}$lenient utf-8 $bytes] }
    # Makes an open file one of such text
    proc text_file {fh args} { variable lenient; fconfigure $fh -encoding utf-8 {*}$lenient {*}$args }

    # The bytes of a text. Tcl 8.5 has no characters beyond \uffff: it keeps the bytes of one it reads as four
    # characters, and \ud83d\ude42 from JSON as two. Both leave as the real character, so that emoji survive. On some machines
    # the last three of those four are \uff80-\uffbf: 0x80-0xbf with its sign. (Tcl 9 has them; there only halves are left)
    variable beyond "[if {!$tcl9} {format %s "\[\xf0-\xf4\]\[\x80-\xbf\uff80-\uffbf\]{3}|"}]\[\ud800-\udfff\]"
    proc utf8 {text} {
        variable beyond; variable lenient
        set bytes [encoding convertto {*}$lenient utf-8 $text]
        if {![regexp $beyond $text]} { return $bytes }
        set out ""
        set at 0
        set pattern "\xc3\[\xb0-\xb4\](?:(?:\xc2|\xef\xbe)\[\x80-\xbf\]){3}|\xed\[\xa0-\xaf\]\[\x80-\xbf\]\xed\[\xb0-\xbf\]\[\x80-\xbf\]"
        foreach span [regexp -all -inline -indices $pattern $bytes] {
            foreach {from to} $span {}
            append out [string range $bytes $at [expr {$from - 1}]]
            binary scan [string map {"\xef\xbe" "" "\xc2" "" "\xc3" ""} [string range $bytes $from $to]] cu* b
            if {[llength $b] == 4} {
                append out [binary format c4 [list [expr {[lindex $b 0] + 0x40}] [lindex $b 1] [lindex $b 2] [lindex $b 3]]]
            } else {
                foreach {_ b1 b2 _ b4 b5} $b {}
                set cp [expr {0x10000 + (((($b1 & 0x0f) << 6) | ($b2 & 0x3f)) << 10) + ((($b4 & 0x0f) << 6) | ($b5 & 0x3f))}]
                append out [binary format c4 [list [expr {0xf0 | ($cp >> 18)}] [expr {0x80 | (($cp >> 12) & 0x3f)}] \
                    [expr {0x80 | (($cp >> 6) & 0x3f)}] [expr {0x80 | ($cp & 0x3f)}]]]
            }
            set at [expr {$to + 1}]
        }
        append out [string range $bytes $at end]
        # Half of such a character isn't text: a reader would give up on all of it
        return [regsub -all "\xed\[\xa0-\xbf\]\[\x80-\xbf\]" $out "\xef\xbf\xbd"]
    }

    # The folder for temporary files: TMPDIR, or else the system's own
    proc temp_dir {} {
        foreach d [list [expr {[info exists ::env(TMPDIR)] ? $::env(TMPDIR) : ""}] /var/tmp /tmp] {
            if {$d ne "" && [file isdirectory $d] && [file writable $d]} { return [file normalize $d] }
        }
        return -code error "No writable folder for temporary files: set TMPDIR"
    }

    # Creates a file that only this user can read, under a name nobody can guess or have
    # created before us, and returns its path.
    proc private_temp_file {prefix {data ""} {binary 1}} {
        set path [file join [temp_dir] "lyn-${prefix}-[::lyn::crypto::random_hex 16]"]
        set fh [open $path {WRONLY CREAT EXCL} 0600]
        if {$binary} { fconfigure $fh -translation binary } else { text_file $fh }
        puts -nonewline $fh $data
        close $fh
        return $path
    }

    proc round2 {n} { return [expr {round(double($n) * 100.0) / 100.0}] }
    proc fmt_money2 {n} { return [format "%.2f" [expr {double($n)}]] }
    proc fmt_peso {n} {
        set r [format "%.2f" [expr {double($n)}]]
        set parts [split $r "."]
        set intPart [lindex $parts 0]
        set fracPart [lindex $parts 1]
        set neg ""
        if {[string index $intPart 0] eq "-"} { set neg "-"; set intPart [string range $intPart 1 end] }
        while {[regsub {^([0-9]+)([0-9]{3})} $intPart {\1,\2} intPart]} {}
        return "₱${neg}${intPart}.${fracPart}"
    }
    proc initials {name} {
        set parts [split [string trim $name] " "]
        set out ""
        foreach p $parts {
            if {$p ne ""} {
                append out [string toupper [string index $p 0]]
                if {[string length $out] >= 2} { break }
            }
        }
        return [if {$out ne ""} {set out} else {format %s "U"}]
    }
    proc date_iso {{ts ""}} {
        if {$ts eq ""} { set ts [clock seconds] }
        return [clock format $ts -format "%Y-%m-%d" -gmt 1]
    }
    proc date_add_days {days {baseTs ""}} {
        if {$baseTs eq ""} { set baseTs [clock seconds] }
        return [clock format [expr {$baseTs + ($days * 86400)}] -format "%Y-%m-%d" -gmt 1]
    }
    proc datetime_iso {{ts ""}} {
        if {$ts eq ""} { set ts [clock seconds] }
        return [clock format $ts -format "%Y-%m-%d %H:%M:%S" -gmt 1]
    }
    proc short_dt {ts} {
        if {$ts eq "" || $ts == 0} { return "" }
        return [clock format $ts -format "%b %d, %H:%M" -gmt 1]
    }
    # Whether a path is in a folder. (Not with `string match`: a folder may be called "shop [old]")
    proc is_below {dir path} { return [expr {[string first "$dir/" $path] == 0}] }
    proc slugify {str} {
        set s [string tolower [string trim $str]]
        regsub -all {[^a-z0-9]+} $s "_" s
        set s [string trim $s "_"]
        return [if {$s ne ""} {set s} else {format %s "item"}]
    }
    # A text without the white space around it. `string trim` alone differs between the versions of Tcl: 8.6 takes NUL away too,
    # and "2" with a NUL behind it isn't the id 2
    proc trim {text} { return [string trim $text " \t\n\v\f\r"] }
    # The whole number that a text writes, as people write it, or "" when it is none or needs more than 64 bits. Tcl's own
    # checks aren't enough for what a visitor sends: 010 would count as 8, 0x1f as a number, and 2^63 would become negative
    proc whole {v} {
        if {![regexp {^\s*([+-]?)0*([0-9]+)\s*$} $v -> sign digits]} { return "" }
        set n [if {$sign eq "-" && $digits ne "0"} {set _ "-$digits"} else {set digits}]
        return [if {$n > 9223372036854775807 || $n < -9223372036854775808} {} else {set n}]
    }
    # The number that a text writes, with or without decimals, or "": 08.50 is 8.5; 0x1f, NaN, Inf and 1e999 are none
    proc decimal {v} {
        set n [whole $v]
        if {$n ne ""} { return $n }
        if {![regexp {^\s*([+-]?)0*([0-9]+\.?[0-9]*|\.[0-9]+)([eE][+-]?[0-9]+)?\s*$} $v -> sign digits e]} { return "" }
        if {![string match *.* $digits] && $e eq ""} { append digits .0 }
        if {[catch {expr {double("$sign$digits$e")}} n] || $n == Inf || $n == -Inf} { return "" }
        return $n
    }
    proc as_int {v {def 0}} {
        if {[::lyn::json::is_jval $v]} { set v [::lyn::json::unwrap $v] }
        set n [whole $v]
        if {$n ne ""} { return $n }
        set n [decimal $v]
        # Compared with 2^63 as a double: how Tcl 8.6.17 compares 2^63 with a whole number depends on the processor
        return [expr {$n eq "" || abs($n) >= 9223372036854775808.0 ? $def : round($n)}]
    }
    proc as_double {v {def 0.0}} {
        if {[::lyn::json::is_jval $v]} { set v [::lyn::json::unwrap $v] }
        set n [decimal $v]
        return [expr {$n eq "" ? $def : double($n)}]
    }
    proc as_bool {v {def 0}} {
        if {[::lyn::json::is_jval $v]} { set v [::lyn::json::unwrap $v] }
        set s [string tolower [string trim "$v"]]
        if {$s in {1 true yes on}} { return 1 }
        if {$s in {0 false no off ""}} { return 0 }
        return $def
    }
}
