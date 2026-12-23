# lib/lyn/redact.tcl — Takes secrets out of what Studio shows: by the name of a field, a parameter or a column, in text that
# can't be read as anything (cut off JSON, a form, a page), and wherever else a value that was a secret comes back.

namespace eval ::lyn::redact {
    variable mask "\u2022\u2022\u2022\u2022\u2022\u2022\u2022\u2022"
    variable names {password passwd pwd passphrase secret token apikey privatekey credential authorization creditcard cardnumber cvv}
    variable whole_names {ssn pin otp cookie setcookie session sessionid jwt}
    variable secrets [dict create]   ;# values that were redacted in this request
    variable settings [list "" ""]   ;# the secret settings, see ::lyn::mask::settings
    variable longest_sql 100000

    proc begin {} {
        variable secrets [dict create]
        variable settings [concat [list "" ""] [::lyn::mask::settings]]
    }

    # Whether what a name holds is a secret: apiKey, API-Key and x_api_key are the same
    proc is_sensitive {name} {
        variable names; variable whole_names
        set n [regsub -all {[^a-z0-9]} [string tolower $name] ""]
        if {$n in $whole_names} { return 1 }
        foreach s $names { if {[string first $s $n] >= 0} { return 1 } }
        return 0
    }

    # Keeps a secret, to know it where it comes back: in the URL, a header, an SQL value, an error
    proc remember {v} {
        variable secrets
        switch -- [::lyn::json::jtype $v] {
            string { set text [::lyn::json::jval $v] }
            int - double { set text [::lyn::json::jval $v]; if {[string length $text] < 4} { return } }
            array { foreach it [::lyn::json::jval $v] { remember $it }; return }
            object { foreach {_ it} [::lyn::json::jval $v] { remember $it }; return }
            default { return }
        }
        if {$text ne ""} { dict set secrets $text 1 }
    }

    proc is_known {text} { variable secrets; return [dict exists $secrets $text] }

    # A text without the secrets of this request (those of 4 characters or more: shorter ones are in every text)
    proc forget {text} {
        variable secrets; variable mask
        set map [list]
        foreach s [dict keys $secrets] {
            if {[string length $s] < 4} { continue }
            foreach form [list $s [::lyn::html::url_encode $s] [string map {%20 +} [::lyn::html::url_encode $s]] \
                [string range [::lyn::json::escape_string $s] 1 end-1] [::lyn::html::escape $s]] { lappend map $form $mask }
        }
        return [string map $map $text]
    }

    # A text without the passwords of addresses and the secret settings in it
    proc _addresses {text} { variable settings; return [::lyn::mask::secrets $text $settings] }

    # Masks what follows the key in each match of a pattern with two groups: what stays, and the key in it. known: they are taken
    # out of everything else, too
    proc _values {text pattern {known 0}} {
        variable mask
        set out ""
        set at 0
        foreach {all keep key} [regexp -all -inline -indices $pattern $text] {
            if {![is_sensitive [::lyn::html::url_decode [string range $text {*}$key] 0]]} { continue }
            append out [string range $text $at [lindex $keep 1]] $mask
            set at [expr {[lindex $all 1] + 1}]
            if {$known} { remember [::lyn::json::jstr [::lyn::html::url_decode [string range $text [expr {[lindex $keep 1] + 1}] [lindex $all 1]] 0]] }
        }
        return [append out [string range $text $at end]]
    }

    # Whether a value is, or has in it, an address with a secret: /reset?token=… or http://user:password@host, however often it is
    # encoded
    proc _holds_secret {value} {
        for {set i 0} {$i < 4} {incr i} {
            foreach {_ name secret} [regexp -all -inline {[?&;#]([^=&?;#\s]{1,200})=([^&;#\s]+)} $value] {
                if {[is_sensitive [::lyn::html::url_decode $name 0]]} { remember [::lyn::json::jstr [::lyn::html::url_decode $secret 0]]; return 1 }
            }
            if {[_addresses $value] ne $value} { return 1 }
            if {[string first % $value] < 0} { return 0 }
            set plain [::lyn::html::url_decode $value 0]
            if {$plain eq $value} { return 0 }
            set value $plain
        }
        # (encoded more often than any program does: what it says isn't known)
        return 1
    }

    # A text in which an address may have another one as a value: /login?next=%2Freset%3Ftoken%3D…
    proc _nested {text} {
        variable mask
        set out ""
        set at 0
        foreach {_ keep value} [regexp -all -inline -indices {((?:^|[?&;#\s])[^=&?;#\s"<>]{1,200}=)([^&;\s"<>]+)} $text] {
            set given [string range $text {*}$value]
            if {![regexp {[%=@]} $given] || ![_holds_secret $given]} { continue }
            append out [string range $text $at [lindex $keep 1]] $mask
            set at [expr {[lindex $value 1] + 1}]
        }
        return [append out [string range $text $at end]]
    }

    # The value of a field, a parameter or a column, which may be such an address itself
    proc _field {text} {
        variable mask
        if {[string first = $text] < 0} { return [if {[string first % $text] >= 0 && [_holds_secret $text]} {set mask} else {set text}] }
        return [_nested [_values $text {([?&;#]([^=&?;#\s"<>]{1,200})=)[^&;\s"<>]+} 1]]
    }

    # What a job or its worker said: whole, without the secrets of an address and those that were in a payload
    proc message {text} { return [_addresses [forget $text]] }

    # The secrets in text that nothing reads
    proc text {text} {
        variable mask
        set text [_addresses [forget $text]]
        # "password": "abc, the end may be missing
        set text [_values $text {("((?:[^"\\]|\\.)*)"\s*:\s*)(?:"(?:[^"\\]|\\.)*"?|[^\s,\}\]"\[\{]+)}]
        # "tokens": [... or "args": [...: nobody knows where it ends, and arguments go by position, so all that follows goes
        foreach {all key} [regexp -all -inline -indices {"((?:[^"\\]|\\.)*)"\s*:\s*[\[\{]} $text] {
            set k [string range $text {*}$key]
            if {$k eq "args" || [is_sensitive $k]} { set text "[string range $text 0 [lindex $all 1]]$mask"; break }
        }
        set text [_nested [_values $text {((?:^|[?&;\s])([^=&?;\s"<>]{1,200})=)[^&;\s"<>]+}]]
        # A part of a form with files, and a field of a page
        set text [_values $text {(\mname="([^"]*)"[^\r\n]*(?:\r?\n[^\r\n]+)*\r?\n\r?\n)[^\r\n]+}]
        set text [_values $text {(\mname="([^"]*)"[^<>]*\s(?:value|content)=")[^"]+}]
        regsub -all {\$(?:2[abxy]|argon2id?|lyn_pbkdf2[a-z0-9_]*)\$[^\s"'<>&]+|\meyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]*} $text $mask text
        return $text
    }

    # A typed value with masks in place of its secrets, which are remembered. Long texts, long lists and what is nested
    # deep are cut
    proc value {v {depth 0}} {
        variable mask
        if {$depth > 6} { return [::lyn::json::jstr \u2026] }
        switch -- [::lyn::json::jtype $v] {
            object {
                set out [dict create]
                set n 0
                foreach {k it} [::lyn::json::jval $v] {
                    if {[incr n] > 100} { dict set out \u2026 [::lyn::json::jstr "([expr {[llength [::lyn::json::jval $v]] / 2 - 100}] more)"]; break }
                    if {[is_sensitive $k]} {
                        remember $it
                        dict set out $k [::lyn::json::jstr $mask]
                    } else { dict set out $k [value $it [expr {$depth + 1}]] }
                }
                return [::lyn::json::jobj $out]
            }
            array {
                set out [list]
                foreach it [lrange [::lyn::json::jval $v] 0 99] { lappend out [value $it [expr {$depth + 1}]] }
                if {[llength [::lyn::json::jval $v]] > 100} { lappend out [::lyn::json::jstr "(\u2026 [expr {[llength [::lyn::json::jval $v]] - 100}] more)"] }
                return [::lyn::json::jarr $out]
            }
            string {
                set text [::lyn::json::jval $v]
                return [::lyn::json::jstr [_field [_addresses [::lyn::mask::cut $text 1024]]]]
            }
        }
        return $v
    }

    # {"fn": "signIn", "args": ["a@b.c", "secret"]}, and each call of a batch: arguments go by position, so the function's
    # parameters say which are secret. Of a function that nobody knows no text stays
    proc rpc {v} {
        variable mask
        if {[::lyn::json::jtype $v] ne "object"} { return $v }
        set d [::lyn::json::jval $v]
        if {[dict exists $d batch] && [::lyn::json::jtype [dict get $d batch]] eq "array"} {
            set calls [list]
            foreach call [::lyn::json::jval [dict get $d batch]] { lappend calls [rpc $call] }
            dict set d batch [::lyn::json::jarr $calls]
            return [::lyn::json::jobj $d]
        }
        if {![dict exists $d fn] || ![dict exists $d args] || [::lyn::json::jtype [dict get $d args]] ne "array"} { return $v }
        set spec [::lyn::rpc::get [::lyn::json::jval [dict get $d fn]]]
        set args [list]
        set i 0
        foreach a [::lyn::json::jval [dict get $d args]] {
            set p [expr {$spec eq "" ? "" : [lindex [dict get $spec params] $i]}]
            incr i
            if {$p eq "" ? [::lyn::json::jtype $a] ni {int double bool null} : [is_sensitive [dict get $p name]]} {
                remember $a
                set a [::lyn::json::jstr $mask]
            }
            lappend args $a
        }
        dict set d args [::lyn::json::jarr $args]
        return [::lyn::json::jobj $d]
    }

    # {name value …} of headers as a typed object
    proc headers {pairs} {
        variable mask
        set out [dict create]
        foreach {k v} $pairs { dict set out $k [::lyn::json::jstr [if {[is_sensitive $k]} {set mask} else {_field [text $v]}]] }
        return [::lyn::json::jobj $out]
    }

    # The text of a statement as the profiler keeps it, with what a person needs to know when it is cut
    proc sql {sql} {
        variable longest_sql
        set text [forget $sql]
        if {[string length $text] <= $longest_sql} { return $text }
        return "[::lyn::mask::cut $text $longest_sql] (cut at 100,000 characters)"
    }

    # The values of a statement as typed ones, without those of a secret column and those that are secrets elsewhere. Of a
    # value whose column can't be told no text is left
    proc bindings {sql bindings} {
        variable mask
        if {![llength $bindings]} { return [::lyn::json::jarr [list]] }
        set out [list]
        set places [list]
        foreach p [::lyn::sqlvalues::columns $sql [llength $bindings]] { if {[lindex $p 0] eq ""} { lappend places [lindex $p 1] } }
        set i -1
        foreach b $bindings {
            incr i
            set typed [expr {[::lyn::json::is_jval $b] && [::lyn::json::jtype $b] ne "string"}]
            set v [if {[::lyn::json::is_jval $b]} {set b} elseif {$b eq "__LYN_NULL__"} {::lyn::json::jnull} else {::lyn::json::jstr $b}]
            set text [::lyn::json::unwrap $v]
            set secret [expr {$i >= [llength $places]}]
            foreach column [lindex $places $i] {
                if {![info exists known($column)]} { set known($column) [expr {$column ne "?" && [is_sensitive $column]}] }
                if {$known($column) || ($column eq "?" && !$typed && $b ne "__LYN_NULL__")} { set secret 1 }
            }
            if {$secret || [is_known $text] || [regexp {^\$(?:2[abxy]|argon2|lyn_pbkdf2)} $text]} {
                lappend out [::lyn::json::jstr $mask]
            } else { lappend out [value $v] }
        }
        return [::lyn::json::jarr $out]
    }
}
