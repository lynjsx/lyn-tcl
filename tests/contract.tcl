# tests/contract.tcl — Reads the `shapes` blocks of docs/studio-api.md and says where an answer isn't what they say: names and types.
# For the suites of Studio and the Admin Console.

namespace eval ::lyntest::shape {
    variable all ""
    variable seen [dict create]    ;# documented fields that some answer had

    # {action shape …}
    proc all {} {
        variable all
        if {$all ne ""} { return $all }
        set fh [open [file join [::lyn::root_dir] docs studio-api.md]]
        fconfigure $fh -encoding utf-8
        set text [read $fh]
        close $fh
        foreach {_ block} [regexp -all -inline {\n```shapes\n(.*?)\n```} $text] {
            foreach entry [split [regsub -all -line {^([a-z][\w/-]*) = } $block "\x01\\1 = "] \x01] {
                if {![regexp {^(\S+) = (.*)$} $entry -> action shape]} { continue }
                if {[dict exists $all $action]} { error "$action is described twice" }
                dict set all $action [parse $shape]
            }
        }
        return $all
    }

    # `{name: string, tags?: [string]}` as data: a list of the shapes it may have, each {type T}, {list shape} or {object {name shape …}}
    proc parse {text} {
        variable tokens [regexp -all -inline {"[^"]*"|<\w+>|\w+\??|[{}\[\]|:,]|\S} $text]
        variable at 0
        set shape [_union]
        if {$at < [llength $tokens]} { error "Left over: [lrange $tokens $at $at+7]" }
        return $shape
    }
    proc _expect {token} {
        variable tokens; variable at
        if {[lindex $tokens $at] ne $token} { error "Expected $token before: [lrange $tokens $at $at+7]" }
        incr at
    }
    proc _union {} {
        variable tokens; variable at
        set any [list]
        while 1 {
            set token [lindex $tokens $at]
            incr at
            if {$token eq "\["} {
                lappend any [list list [_union]]
                _expect "\]"
            } elseif {$token eq "\{"} {
                set fields [dict create]
                while {[lindex $tokens $at] ne "\}"} {
                    set name [lindex $tokens $at]
                    if {![regexp {^(?:<\w+>|\w+\??)$} $name] || [dict exists $fields $name]} { error "Not a field's name, or one that is there twice: $name" }
                    incr at
                    _expect :
                    dict set fields $name [_union]
                    if {[lindex $tokens $at] ne "\}"} { _expect , }
                }
                incr at
                lappend any [list object $fields]
            } elseif {[string index $token 0] eq "\"" || $token in {string number bool null any true}} {
                lappend any [list type $token]
            } else {
                error "Not a type: $token"
            }
            if {[lindex $tokens $at] ne "|"} { return $any }
            incr at
        }
    }

    # What is different between a shape and a typed value, or ""
    proc problem {any value path} {
        variable seen
        set worst ""
        foreach shape $any {
            set before $seen
            set why [_with $shape $value $path]
            if {$why eq ""} { return "" }
            set seen $before
            # The one that says most is about a field inside, rather than "isn't null"
            if {$worst eq "" || [string first " " $why] > [string first " " $worst]} { set worst $why }
        }
        return $worst
    }
    proc _with {shape value path} {
        variable seen
        foreach {kind what} $shape break
        set type [::lyn::json::jtype $value]
        set is "$path is [string range [::lyn::json::encode $value] 0 79]"
        if {$kind eq "type"} {
            switch -- $what {
                string { set fits [expr {$type eq "string"}] }
                number { set fits [expr {$type in {int double}}] }
                bool { set fits [expr {$type eq "bool"}] }
                null { set fits [expr {$type eq "null"}] }
                true { set fits [expr {$type eq "bool" && [::lyn::json::jval $value]}] }
                any { set fits 1 }
                default { set fits [expr {$type eq "string" && "\"[::lyn::json::jval $value]\"" eq $what}] }
            }
            return [expr {$fits ? "" : "$is, not $what"}]
        }
        if {$kind eq "list"} {
            if {$type ne "array"} { return "$is, not a list" }
            set i -1
            foreach it [::lyn::json::jval $value] {
                set why [problem $what $it "$path\[[incr i]\]"]
                if {$why ne ""} { return $why }
            }
            return ""
        }
        if {$type ne "object"} { return "$is, not an object" }
        set d [::lyn::json::jval $value]
        set other ""
        dict for {name types} $what {
            if {[string index $name 0] eq "<"} { set other $types; continue }
            set plain [string trimright $name ?]
            if {![dict exists $d $plain]} {
                if {$plain eq $name} { return "$path.$plain is documented but isn't there" }
                continue
            }
            dict set seen [regsub -all {\[\d+\]} "$path.$plain" {[]}] 1
            set why [problem $types [dict get $d $plain] "$path.$plain"]
            if {$why ne ""} { return $why }
        }
        dict for {name it} $d {
            if {[dict exists $what $name] || [dict exists $what $name?]} { continue }
            if {$other eq ""} { return "$path.$name isn't in the document" }
            set why [problem $other $it "$path.$name"]
            if {$why ne ""} { return $why }
        }
        return ""
    }

    # Every field of a shape, by its path
    proc fields {any path} {
        set out [list]
        foreach shape $any {
            foreach {kind what} $shape break
            if {$kind eq "list"} { lappend out {*}[fields $what "${path}\[\]"] }
            if {$kind ne "object"} { continue }
            dict for {name types} $what {
                if {[string index $name 0] eq "<"} { continue }
                set plain "$path.[string trimright $name ?]"
                lappend out $plain {*}[fields $types $plain]
            }
        }
        return $out
    }

    # Stops the test when an answer isn't what the document says
    proc check {action value} {
        set action [lindex [split $action ?] 0]
        set shapes [all]
        if {![dict exists $shapes $action]} { error "docs/studio-api.md doesn't describe the answer of $action" }
        set why [problem [dict get $shapes $action] $value $action]
        if {$why ne ""} { error "The answer of $action isn't what docs/studio-api.md says: $why" }
    }

    # Documented fields that no answer had so far: as wrong as one that is missing
    proc unseen {actions} {
        variable seen
        set out [list]
        foreach action $actions {
            foreach f [fields [dict get [all] $action] $action] { if {![dict exists $seen $f] && $f ni $out} { lappend out $f } }
        }
        return $out
    }
}

namespace eval ::lyntest {
    # A file of a project, also with folders that aren't there yet
    proc put_file {dir rel text} {
        set path [file join $dir $rel]
        file mkdir [file dirname $path]
        set fh [open $path w]
        fconfigure $fh -encoding utf-8 -translation lf
        puts -nonewline $fh $text
        close $fh
        return $path
    }
    proc get_file {path} {
        set fh [open $path]
        fconfigure $fh -encoding utf-8 -translation lf
        set text [read $fh]
        close $fh
        return $text
    }

    # A request to an app as its server would make it: {status body headers}. `headers` go as they are, `peer` is who connected
    proc ask {app method uri {headers {}} {body ""} {peer 127.0.0.1}} {
        if {![dict exists $headers Host]} { set headers [concat {Host 127.0.0.1:8080} $headers] }
        return [::lyn::app::handle $app [::lyn::http::request_new $method $uri $headers $body $peer]]
    }
    # The body as text, and as a typed value
    proc body_text {res} { return [expr {[dict exists $res bytes] ? [encoding convertfrom utf-8 [dict get $res body]] : [dict get $res body]}] }
    proc typed_body {res} { return [::lyn::json::parse [body_text $res]] }
}
