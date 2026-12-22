# lib/lyn/body.tcl — Reads the fields of a JSON body for Studio and the Admin Console: each has its type or is refused by name.
# Nothing is made of a list or an object where a text belongs.

namespace eval ::lyn::body {
    # The body as a typed object. An empty one is an object without fields
    proc read {req {maxBytes 2097152}} {
        set raw [dict get $req body]
        if {[string length $raw] > $maxBytes} { ::lyn::throw_http 413 "The body is larger than $maxBytes bytes" }
        if {[::lyn::util::trim $raw] eq ""} { return [::lyn::json::jobj [dict create]] }
        if {[catch {::lyn::json::parse [encoding convertfrom utf-8 $raw]} v] || [::lyn::json::jtype $v] ne "object"} {
            ::lyn::throw_http 400 "Send a JSON object"
        }
        return $v
    }

    proc _wrong {key what} { ::lyn::throw_validation [dict create $key [list "\"$key\" must be $what"]] }

    # {type value} of a field, {null ""} when it isn't there
    proc _field {b key} {
        set d [::lyn::json::jval $b]
        if {![dict exists $d $key]} { return [list null ""] }
        set v [dict get $d $key]
        return [list [::lyn::json::jtype $v] [::lyn::json::jval $v]]
    }

    proc text {b key {default ""}} {
        foreach {type v} [_field $b $key] {}
        if {$type eq "null"} { return $default }
        if {$type ne "string"} { _wrong $key text }
        return $v
    }

    # On only for true (or 1): "false", a list or an object isn't yes
    proc flag {b key {default 0}} {
        foreach {type v} [_field $b $key] {}
        if {$type eq "null"} { return $default }
        if {$type eq "bool"} { return $v }
        if {$type in {int string} && $v in {0 1 ""}} { return [expr {$v eq "1"}] }
        _wrong $key "true or false"
    }

    proc number {b key default min max} {
        foreach {type v} [_field $b $key] {}
        if {$type eq "null"} { return $default }
        set n [::lyn::util::whole $v]
        if {$type ni {int string} || $n eq "" || [::lyn::util::trim $v] ne $v} { _wrong $key "a whole number" }
        return [expr {$n < $min ? $min : $n > $max ? $max : $n}]
    }

    # An id as it was sent, a number or a text; "" when there is none
    proc id {b key} {
        foreach {type v} [_field $b $key] {}
        if {$type eq "null"} { return "" }
        if {$type ni {int string}} { _wrong $key "a number or a text" }
        return $v
    }

    # The fields of an object in the body, {name typed-value …}
    proc map {b key} {
        foreach {type v} [_field $b $key] {}
        # (an empty one is [] in PHP)
        if {$type eq "null" || ($type eq "array" && ![llength $v])} { return [dict create] }
        if {$type ne "object"} { _wrong $key "an object" }
        return $v
    }

    # The number of a row; "" when there is none
    proc row_id {b key} {
        set v [id $b $key]
        if {$v in {"" 0}} { return "" }
        if {![regexp {^[1-9][0-9]{0,17}$} $v]} { _wrong $key "the number of a row" }
        return $v
    }

    proc _list {b key types what} {
        foreach {type v} [_field $b $key] {}
        if {$type eq "null"} { return [list] }
        if {$type ne "array"} { _wrong $key $what }
        set out [list]
        foreach it $v {
            if {[::lyn::json::jtype $it] ni $types} { _wrong $key $what }
            lappend out [::lyn::json::jval $it]
        }
        return $out
    }
    proc texts {b key} { return [_list $b $key {string} "a list of texts"] }
    proc ids {b key} { return [_list $b $key {int string} "a list of ids"] }
    proc row_ids {b key} {
        set out [ids $b $key]
        foreach v $out { if {![regexp {^[1-9][0-9]{0,17}$} $v]} { _wrong $key "a list of the numbers of rows" } }
        return $out
    }
}
