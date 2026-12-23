# lib/lyn/mask.tcl — The one place that takes secrets out of messages before Lyn Studio, the Admin Console or the error page of a
# development server shows or keeps them: the message of a server or a driver can repeat the address it was given, password
# included.

namespace eval ::lyn::mask {
    variable text "\u2022\u2022\u2022\u2022\u2022\u2022\u2022\u2022"
    variable characters 1000
    variable looked_at 65536   ;# more characters of a message than this aren't even looked at
    # What a shell sets to a path, not to a secret, whatever the name looks like
    variable no_secret {PWD OLDPWD SSH_AUTH_SOCK XAUTHORITY}

    # The first characters of a text, with a mark when there were more. Tcl 8 keeps one beyond \uffff as two: it counts as one
    # here, and is never cut in half
    proc cut {s max} {
        if {[string length $s] <= $max} { return $s }
        set at [_index $s $max]
        if {$at >= [string length $s]} { return $s }
        return "[string range $s 0 [expr {$at - 1}]]\u2026"
    }

    # Where the character number n of a text begins
    proc _index {s n} {
        set at $n
        while {1} {
            set to [expr {$n + [regexp -all {[\ud800-\udbff]} [string range $s 0 [expr {$at - 1}]]]}]
            if {$to == $at} { return $at }
            set at $to
        }
    }

    # The first bytes of a text in UTF-8, with the mark when there were more; never half a character
    proc cut_bytes {s max} {
        # (each character takes a byte at least: the rest isn't looked at)
        set bytes [::lyn::util::utf8 [string range $s 0 $max]]
        if {[string length $bytes] <= $max && [string length $s] <= $max + 1} { return $s }
        set at [expr {min($max, [string length $bytes])}]
        while {$at > 0 && [string match "\[\x80-\xbf\]" [string index $bytes $at]]} { incr at -1 }
        return "[::lyn::util::text [string range $bytes 0 [expr {$at - 1}]]]\u2026"
    }

    # What `secrets` leaves of an error's message, at most 1,000 characters of it
    proc message {message} {
        variable characters; variable looked_at
        return [cut [secrets [cut $message $looked_at]] $characters]
    }

    proc is_secret_name {name} {
        variable no_secret
        return [expr {$name ni $no_secret && [regexp -nocase {SECRET|TOKEN|PASS|PWD|KEY|CREDENTIAL|AUTH|PRIVATE|SALT|DSN|DATABASE_URL|WEBHOOK} $name]}]
    }

    # The values of the secret settings, from .env and the environment, as they are and as an address has them, each with the
    # mask behind it: a list for `string map`, the longest first. Not those of less than 4 characters, which are in every
    # text, and no folder's path: the app's own is in every message that names a file
    proc settings {} {
        variable text
        set seen [dict create]
        foreach name [lsort -unique [concat [dict keys $::lyn::env::loaded] [dict keys $::lyn::env::overrides] [array names ::env]]] {
            if {![is_secret_name $name]} { continue }
            set value [::lyn::env::get $name ""]
            if {[string length $value] < 4 || ([file pathtype $value] eq "absolute" && [file isdirectory $value])} { continue }
            dict set seen $value 1
            dict set seen [::lyn::html::url_encode $value] 1
        }
        set out [list]
        foreach v [lsort -command {apply {{a b} { expr {[string length $b] - [string length $a]} }}} [dict keys $seen]] { lappend out $v $text }
        return $out
    }

    # The message without the user and password of an address (also one that can't be parsed, or without a scheme), the values
    # of password= and the like, and the values of secret settings (`map`: those of `settings`, for who asks many times)
    proc secrets {message {map ""}} {
        variable text
        set message [string map [if {$map eq ""} {settings} else {set map}] $message]
        if {[string first @ $message] >= 0} {
            set out ""
            set at 0
            foreach span [regexp -all -inline -indices {\S*@\S*} $message] {
                append out [string range $message $at [expr {[lindex $span 0] - 1}]] [_address [string range $message {*}$span]]
                set at [expr {[lindex $span 1] + 1}]
            }
            set message [append out [string range $message $at end]]
        }
        regsub -all -nocase {\m(password|passwd|pwd)(\s*=\s*)(?:"[^"]*"?|'[^']*'?|[^\s;,&)"'][^\s;,&)]*)} $message "\\1\\2$text" message
        return $message
    }

    # A word without what an address in it has before its last @ (S3cr/et@1 is a password somebody has):
    # redis://app:secret@host, and app:secret@host as many programs are given it. ann@x.example has no password and stays
    proc _address {word} {
        variable text
        set at [string last @ $word]
        set before [string range $word 0 [expr {$at - 1}]]
        set scheme [string first :// $before]
        if {$scheme >= 0} { return "[string range $before 0 [expr {$scheme + 2}]]$text[string range $word $at end]" }
        # The first colon with something behind it; not one after a closing quote, as in {"id":7,"to":"ann@x.example"}
        for {set colon [string first : $before]} {$colon >= 0} {set colon [string first : $before [expr {$colon + 1}]]} {
            if {$colon == $at - 1 || [_quote_ends [string range $before [expr {max(0, $colon - 8)}] [expr {$colon - 1}]]]} { continue }
            regexp {^(.*["'`(<\[\u007b=,;])?} [string range $before 0 [expr {$colon - 1}]] kept
            return "$kept$text[string range $word $at end]"
        }
        return $word
    }

    # Whether the text ends with a quote that closes: one at the start, or after a sign (dsn=':secret@host'), opens
    proc _quote_ends {s} {
        if {[string index $s end] ni {\" '}} { return 0 }
        set name [string trimright $s "\"'\\"]
        return [expr {$name ne "" && [string index $name end] ni {( < [ \u007b = , ; : `}}]
    }
}
