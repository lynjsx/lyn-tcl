# lib/lyn/redact.tcl — Takes secrets out of what Studio shows: by the name of a field, a parameter or a column, in text that
# can't be read as anything (cut off JSON, a form, a page), and wherever else a value that was a secret comes back.

namespace eval ::lyn::redact {
    variable mask "\u2022\u2022\u2022\u2022\u2022\u2022\u2022\u2022"
    variable names {password passwd pwd passphrase secret token apikey privatekey credential authorization creditcard cardnumber cvv}
    variable whole_names {ssn pin otp cookie setcookie session sessionid jwt}
    variable secrets [dict create]   ;# values that were redacted in this request

    proc begin {} { variable secrets [dict create] }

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

    # Masks what follows the key in each match of a pattern with two groups: what stays, and the key in it
    proc _values {text pattern} {
        variable mask
        set out ""
        set at 0
        foreach {all keep key} [regexp -all -inline -indices $pattern $text] {
            if {![is_sensitive [::lyn::html::url_decode [string range $text {*}$key] 0]]} { continue }
            append out [string range $text $at [lindex $keep 1]] $mask
            set at [expr {[lindex $all 1] + 1}]
        }
        return [append out [string range $text $at end]]
    }

    # The secrets in text that nothing reads
    proc text {text} {
        variable mask
        set text [forget $text]
        # "password": "abc, the end may be missing
        set text [_values $text {("((?:[^"\\]|\\.)*)"\s*:\s*)(?:"(?:[^"\\]|\\.)*"?|[^\s,\}\]"\[\{]+)}]
        # "tokens": [... or "args": [...: nobody knows where it ends, and arguments go by position, so all that follows goes
        foreach {all key} [regexp -all -inline -indices {"((?:[^"\\]|\\.)*)"\s*:\s*[\[\{]} $text] {
            set k [string range $text {*}$key]
            if {$k eq "args" || [is_sensitive $k]} { set text "[string range $text 0 [lindex $all 1]]$mask"; break }
        }
        set text [_values $text {((?:^|[?&;\s])([^=&?;\s"<>]{1,200})=)[^&;\s"<>]+}]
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
                return [::lyn::json::jstr [if {[string length $text] > 1024} {format %s "[string range $text 0 1023]\u2026"} else {set text}]]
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
        foreach {k v} $pairs { dict set out $k [::lyn::json::jstr [expr {[is_sensitive $k] ? $mask : [text $v]}]] }
        return [::lyn::json::jobj $out]
    }

    # Which column each ? of a statement goes to, "" when nobody can tell
    proc _columns {sql} {
        # Texts and comments may have anything in them
        regsub -all {'(?:[^']|'')*'|--[^\n]*|/\*.*?\*/} $sql '' plain
        set inserted [list]
        set values -1
        set name {(?:"[^"]*"|`[^`]*`|\[[^\]]*\]|[^\s("`\[.]+)}
        if {[regexp -nocase "^\\s*(?:INSERT|REPLACE)\\s+(?:OR\\s+\\w+\\s+)?INTO\\s+(?:$name\\s*\\.\\s*)?($name)\\s*(?:\\(((?:$name|\[\\s,\])*)\\)\\s*)?VALUES" $plain all table list]} {
            set values [string length $all]
            foreach c [regexp -all -inline -- $name [string map {, " "} $list]] { lappend inserted [string trim $c "\"`\[\]"] }
            # Without a list of them: all that the table has
            if {$list eq "" && ![catch {::lyn::db::columns [string trim $table "\"`\[\]"]} columns]} {
                foreach c $columns { lappend inserted [dict get $c name] }
            }
            if {[regexp -nocase -indices -start $values {\m(?:ON\s+CONFLICT|RETURNING)\M} $plain after]} { set rest [lindex $after 0] } else { set rest [string length $plain] }
        }
        set out [list]
        set at [expr {max(0, $values)}]
        set depth 0; set place 0
        while {[regexp -indices -start $at {"[^"]*"|[?(),]} $plain m]} {
            set from [lindex $m 0]
            set at [expr {[lindex $m 1] + 1}]
            switch -- [string index $plain $from] {
                ( { if {[incr depth] == 1} { set place 0 } }
                ) { incr depth -1 }
                , { if {$depth == 1} { incr place } }
                ? {
                    set column ""
                    if {$values >= 0 && $from < $rest} {
                        # (1, ?, lower(?)): the third value is the third column's, whatever the others are
                        set column [lindex $inserted $place]
                    } elseif {$depth > 0 && [llength $out] && [regexp {^\s*,\s*$} [string range $plain $last $from-1]]} {
                        # The next one of the same list: IN (?, ?), max(?, ?)
                        set column [lindex $out end]
                    } else {
                        regexp -nocase {([A-Za-z_][A-Za-z0-9_]*)["`\]]?\s*(?:=|<>|!=|<=|>=|<|>|\mLIKE|\mIN\s*\()\s*(?:[A-Za-z_][A-Za-z0-9_]*\s*\(\s*)*$} \
                            [string range $plain [expr {max(0, $from - 160)}] [expr {$from - 1}]] -> column
                    }
                    lappend out $column
                    set last $at
                }
            }
        }
        return $out
    }

    # The values of a statement as typed ones, without those of a secret column and those that are secrets elsewhere
    proc bindings {sql bindings} {
        variable mask
        set columns [_columns $sql]
        set out [list]
        set i -1
        foreach b $bindings {
            incr i
            set v [expr {[::lyn::json::is_jval $b] ? $b : $b eq "__LYN_NULL__" ? [::lyn::json::jnull] : [::lyn::json::jstr $b]}]
            set text [::lyn::json::unwrap $v]
            set column [lindex $columns $i]
            if {($column ne "" && [is_sensitive $column]) || [is_known $text] || [regexp {^\$(?:2[abxy]|argon2|lyn_pbkdf2)} $text]} {
                lappend out [::lyn::json::jstr $mask]
            } else { lappend out [value $v] }
        }
        return [::lyn::json::jarr $out]
    }
}
