# lib/lyn/compiler.tcl — Compiles .lynt files: a component's Tcl lines run on the server, its markup is worked out
# by the server for the first HTML and by the browser after that, from one tree (js.tcl, flow.tcl, ssr.tcl).

# Global Page::* helpers callable directly inside .lynt Tcl preludes
namespace eval ::Page {
    proc title {t} { return [::lyn::page::title $t] }
    proc head {html} { return [::lyn::page::head $html] }
    proc meta {name content} { return [::lyn::page::meta $name $content] }
    proc redirect {loc {status 302}} { ::lyn::page::redirect $loc $status }
    proc not_found {{msg "Not Found"}} { ::lyn::page::not_found $msg }
    proc path {} { return [::lyn::page::path] }
    proc host {} { return [::lyn::page::host] }
    proc url {comp {props {}}} { return [::lyn::page::url $comp $props] }
}

# Execution namespace for .lynt server preludes (provides concise JSON + Page helpers)
namespace eval ::lyn::compiler::rt {
    proc jstr {v} { return [::lyn::json::jstr $v] }
    proc jint {v} { return [::lyn::json::jint $v] }
    proc jdouble {v} { return [::lyn::json::jdouble $v] }
    proc jbool {v} { return [::lyn::json::jbool $v] }
    proc jnull {} { return [::lyn::json::jnull] }
    proc jarr {items} { return [::lyn::json::jarr $items] }
    proc jobj {d} { return [::lyn::json::jobj $d] }
    proc obj {args} { return [::lyn::json::obj {*}$args] }
    proc unwrap {v} { return [::lyn::json::unwrap $v] }
}

namespace eval ::lyn::compiler {
    variable vlq_chars "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    variable C                 ;# the component being compiled
    array set C {}
    variable current ""        ;# the instance whose Tcl lines are running
    variable known [dict create functions {} components {} spaces {} qualified {}]   ;# what the project has, by name
    variable namespaces [list] ;# the namespaces of the project's files
    variable empty_meta {hasAwait 0 usesNav 0 usesCan 0 usesFmt 0 usesFmtMoney 0 usesFmtPhp 0 usesInitials 0 usesUpload 0}

    # Names that browser code may use without declaring them
    variable browser_names {window document console Math Number String Boolean Array Object JSON Date Map Set WeakMap WeakSet
        Promise RegExp Error TypeError RangeError parseInt parseFloat isNaN isFinite encodeURIComponent decodeURIComponent
        encodeURI decodeURI undefined null true false NaN Infinity setTimeout clearTimeout setInterval clearInterval
        requestAnimationFrame cancelAnimationFrame queueMicrotask localStorage sessionStorage navigator location history
        alert confirm prompt fetch FormData File FileReader Blob URL URLSearchParams Event CustomEvent Element HTMLElement Node
        AbortController Intl Symbol BigInt structuredClone getComputedStyle matchMedia performance crypto atob btoa
        IntersectionObserver ResizeObserver MutationObserver WebSocket EventSource Notification Image Audio globalThis
        TextEncoder TextDecoder scrollTo scrollBy screen innerWidth innerHeight arguments}
    # The ones that markup may use too, because the server has them
    variable shared_names {Math Number String Boolean Array Object JSON parseInt parseFloat isNaN encodeURIComponent
        decodeURIComponent undefined null true false NaN Infinity}
    variable helper_names {navigate can fmt fmtMoney fmtPhp initials uploadFile}

    # ------------------------------------------------------------------ small parts

    proc encode_vlq {value} {
        variable vlq_chars
        set v [expr {$value < 0 ? ((-$value) << 1) + 1 : ($value << 1)}]
        set out ""
        while {1} {
            set digit [expr {$v & 31}]
            set v [expr {$v >> 5}]
            if {$v > 0} { set digit [expr {$digit | 32}] }
            append out [string index $vlq_chars $digit]
            if {$v == 0} { break }
        }
        return $out
    }

    # The code without the marks that the emitter left (\u0001offset\u0002), and its source map
    proc build_source_map {sourceFile js} {
        set out ""
        set mappings [list]
        set segs [list]
        set col 0; set pCol 0; set pLine 0; set pSrcCol 0
        set i 0
        while {[regexp -start $i -indices {\u0001([0-9]+)\u0002|\n} $js m d]} {
            set piece [string range $js $i [expr {[lindex $m 0] - 1}]]
            append out $piece
            incr col [string length $piece]
            set i [expr {[lindex $m 1] + 1}]
            if {[lindex $d 0] < 0} {
                append out "\n"
                lappend mappings [join $segs ,]
                set segs [list]
                set col 0
                set pCol 0
                continue
            }
            foreach {line srcCol} [::lyn::js::line_col [string range $js [lindex $d 0] [lindex $d 1]]] {}
            incr line -1
            incr srcCol -1
            lappend segs "[encode_vlq [expr {$col - $pCol}]]A[encode_vlq [expr {$line - $pLine}]][encode_vlq [expr {$srcCol - $pSrcCol}]]"
            set pCol $col; set pLine $line; set pSrcCol $srcCol
        }
        append out [string range $js $i end]
        lappend mappings [join $segs ,]
        return [list $out [::lyn::json::encode [::lyn::json::obj \
            version [::lyn::json::jint 3] \
            file [::lyn::json::jstr "[file rootname [file tail $sourceFile]].js"] \
            sources [::lyn::json::jarr [list [::lyn::json::jstr $sourceFile]]] \
            names [::lyn::json::jarr [list]] \
            mappings [::lyn::json::jstr [join $mappings ";"]] \
        ]]]
    }

    variable entities [dict create amp & lt < gt > quot "\"" apos ' nbsp \u00a0 middot \u00b7 mdash \u2014 ndash \u2013 times \u00d7 \
        larr \u2190 rarr \u2192 uarr \u2191 darr \u2193 hellip \u2026 copy \u00a9 reg \u00ae trade \u2122 bull \u2022 laquo \u00ab raquo \u00bb \
        lsquo \u2018 rsquo \u2019 ldquo \u201c rdquo \u201d euro \u20ac pound \u00a3 yen \u00a5 cent \u00a2 deg \u00b0 plusmn \u00b1 check \u2713 divide \u00f7 sect \u00a7]

    # HTML entities in markup as the characters they stand for
    proc _decode_jsx_text {s} {
        variable entities
        if {[string first & $s] < 0} { return $s }
        set out ""
        set i 0
        while {[regexp -start $i -indices {&(?:#([0-9]+)|#[xX]([0-9a-fA-F]+)|([A-Za-z]+));} $s m d x n]} {
            append out [string range $s $i [expr {[lindex $m 0] - 1}]]
            set i [expr {[lindex $m 1] + 1}]
            if {[lindex $d 0] >= 0} {
                append out [::lyn::json::codepoint [scan [string range $s {*}$d] %d]]
            } elseif {[lindex $x 0] >= 0} {
                append out [::lyn::json::codepoint [scan [string range $s {*}$x] %x]]
            } elseif {[dict exists $entities [string range $s {*}$n]]} {
                append out [dict get $entities [string range $s {*}$n]]
            } else {
                append out [string range $s {*}$m]
            }
        }
        return $out[string range $s $i end]
    }

    proc _js_str {s} { return [::lyn::json::encode [::lyn::json::jstr $s]] }

    # A typed value for what Tcl code gives: numbers as they are normally written (not 007 or 1.50), true, false
    # and null are those, anything else is text. [jstr $x] keeps a value text.
    proc _to_jval {val} {
        if {[::lyn::json::is_jval $val]} { return $val }
        switch -- $val {
            true { return [::lyn::json::jbool 1] }
            false { return [::lyn::json::jbool 0] }
            null { return [::lyn::json::jnull] }
        }
        if {[regexp {^(?:0|-?[1-9][0-9]{0,14})$} $val]} { return [::lyn::json::jint $val] }
        if {[regexp {^-?[0-9]+\.[0-9]+(?:e[+-]?[0-9]+)?$} $val] && [expr {double($val)}] eq $val} { return [::lyn::json::jdouble $val] }
        return [::lyn::json::jstr $val]
    }

    # The default of a parameter, a text in the head of a proc, as a value of its type: 2.50 of a float is the number 2.5, false of
    # a bool isn't the text "false". One that is no such value stays what it is: "" of an int, or of an array
    proc default_of {param} {
        set v [dict get $param default]
        set typed [switch -- [string tolower [dict get $param type]] {
            int - integer - double - float - number - bool - boolean { ::lyn::rpc::typed_default [dict get $param type] $v }
            string { ::lyn::json::jstr $v }
        }]
        return [if {[::lyn::json::jtype $typed] ni {null ""}} {set typed} else {_to_jval $v}]
    }

    proc place {spec at} {
        set file [dict get $spec file]
        if {$at < 0} { return $file }
        foreach {line col} [_line_col $spec $at] {}
        return "$file:$line:$col"
    }

    proc _line_col {spec at} {
        set starts [dict get $spec lineStarts]
        set k 0
        set high [expr {[llength $starts] - 1}]
        while {$k < $high} {
            set mid [expr {($k + $high + 1) / 2}]
            if {[lindex $starts $mid] <= $at} { set k $mid } else { set high [expr {$mid - 1}] }
        }
        return [list [expr {$k + 1}] [expr {$at - [lindex $starts $k] + 1}]]
    }

    proc _line_starts {source} {
        set out [list 0]
        foreach m [regexp -all -inline -indices "\n" $source] { lappend out [expr {[lindex $m 0] + 1}] }
        return $out
    }

    proc _fail {at msg} { ::lyn::js::fail $at $msg }

    # ------------------------------------------------------------------ what a component's Tcl lines call

    proc _rt_set {name jv} {
        variable current
        dict set ::lyn::ssr::I($current,vals) $name $jv
        return [::lyn::json::unwrap $jv]
    }

    proc _rt_state {name initVal} { return [_rt_set $name [_to_jval $initVal]] }

    proc _rt_prop {name val} { return [_rt_set $name [_to_jval $val]] }

    proc _rt_context {name key {default ""}} {
        if {[::lyn::context::has $key]} {
            set v [::lyn::context::get $key]
        } else {
            set v [_to_jval $default]
            ::lyn::context::set_val $key $v
        }
        return [_rt_set $name $v]
    }

    proc _rt_live {name channels initVal rpcName {rpcArgs {}}} {
        variable current
        set args [list]
        foreach a $rpcArgs { lappend args [_to_jval $a] }
        dict set ::lyn::ssr::I($current,live) $name [list $channels $rpcName $args]
        return [_rt_set $name [_to_jval $initVal]]
    }

    proc _rt_value {k} {
        variable current
        set v [::lyn::ssr::derived $current $k]
        array unset ::lyn::ssr::I $current,d*
        return [::lyn::ssr::plain $v]
    }

    # Keeps the value that a variable has now for the markup: the variable may have none yet
    proc _rt_cap {key varName} {
        variable current
        upvar 1 $varName v
        if {[info exists v]} { dict set ::lyn::ssr::I($current,vals) $key [_to_jval $v] }
    }

    proc _rt_branch {key k} {
        variable current
        dict set ::lyn::ssr::I($current,vals) $key [::lyn::json::jint $k]
    }

    proc _rt_save {names} {
        set out [list]
        foreach n $names {
            upvar 1 $n v
            lappend out $n [info exists v] [if {[info exists v]} {set v}]
        }
        return $out
    }

    proc _rt_restore {saved} {
        foreach {n had value} $saved {
            upvar 1 $n v
            if {$had} { set v $value } else { unset -nocomplain v }
        }
    }

    # The order to run the branches of an if on state: the one that shows comes last
    proc _rt_order {n active} {
        set out [list]
        for {set k 0} {$k < $n} {incr k} { if {$k != $active} { lappend out $k } }
        lappend out $active
        return $out
    }

    # ------------------------------------------------------------------ attributes: # @Route("/x")

    variable attribute_words {Route Server Auth Can Permission Middleware RateLimit Service Admin}

    # What documentation tools and people write in comments
    variable comment_words {abstract access alias api arg argument arguments args async attention auth0 author authority authors auto brief bug callback category change changelog class code const
        constant constructor contributor copyright covers date default defgroup deprecated desc description detail details end endcode enum error errors event example examples
        exception export extends external file fires fixme function generator global group hidden history id ignore implements important inheritdoc inner instance interface internal
        item kind lends license link listens local member memberof method mixes mixin module name namespace note notes oauth optional override overview package par param params
        parameter parameters pre post private proc procedure prop property protected public purpose readonly ref remark remarks requires result return returns section see serve serves sideeffects
        since source static subpackage summary synopsis tag template test testcase this throw throws title todo tparam tutorial type typedef unreleased unused usage uses value var
        variable variation version virtual warn warning yield yields}

    # The attribute that a comment starts with, or "": `# @Auth`, `#@Auth`, `## @Auth`, `#: - @Auth`. Any case
    # counts, so that a guard that is misspelled is an error and not a comment. above: the comment stands above a proc, where
    # any word with parentheses looks like one
    proc _attribute_in {comment {above 0}} {
        variable comment_words
        if {![regexp {^[^A-Za-z0-9@"'`\u007b<]*(@([A-Za-z][A-Za-z0-9_]*)(.*))$} $comment -> text word rest]} { return "" }
        if {[string match {[A-Z]*} $word]} { return $text }
        # @param, @return and the like belong to other tools; @types/node and @shop.example are names
        if {[string tolower $word] in $comment_words || [regexp {^[-./:']\w} $rest]} { return "" }
        if {$above && [regexp {^(?:\(|\s+\(\s*")} $rest]} { return $text }
        set meant [_attribute_like $word]
        # (@dan, @cat and @scan are a letter away from @Can, which is nothing without its parentheses)
        if {$meant eq "Can" && [string tolower $word] ne "can" && ![regexp {^(?:\(|\s*\(?\s*")} $rest]} { return "" }
        return [if {$meant ne ""} {set text}]
    }

    # The attribute that a word is meant to be: one in another case, with a letter or two wrong, or with more around it
    # (requireAuth, authenticated)
    proc _attribute_like {word} {
        variable attribute_words
        set word [string tolower $word]
        set best ""; set least 3
        foreach a $attribute_words {
            set name [string tolower $a]
            if {$word eq $name} { return $a }
            set far [_letters_apart $word $name]
            if {$far < $least && ($far == 1 || [string length $name] > 5)} { set best $a; set least $far }
        }
        if {$best ne ""} { return $best }
        # (`can` is in too many words)
        foreach a $attribute_words { if {$a ne "Can" && [string first [string tolower $a] $word] >= 0} { return $a } }
        return ""
    }

    # How many letters have to be put in, taken out, changed or swapped with the next one to make one word of the other
    proc _letters_apart {a b} {
        set before [list]; set row [list]
        for {set j 0} {$j <= [string length $b]} {incr j} { lappend row $j }
        for {set i 1} {$i <= [string length $a]} {incr i} {
            set next [list $i]
            for {set j 1} {$j <= [string length $b]} {incr j} {
                set same [expr {[string index $a [expr {$i - 1}]] eq [string index $b [expr {$j - 1}]]}]
                set n [expr {min([lindex $row $j] + 1, [lindex $next end] + 1, [lindex $row [expr {$j - 1}]] + !$same)}]
                if {$i > 1 && $j > 1 && [string range $a [expr {$i - 2}] [expr {$i - 1}]] eq "[string index $b [expr {$j - 1}]][string index $b [expr {$j - 2}]]"} {
                    set n [expr {min($n, [lindex $before [expr {$j - 2}]] + 1)}]
                }
                lappend next $n
            }
            set before $row; set row $next
        }
        return [lindex $row end]
    }

    # Reads the comments above a proc: {text position own-line}. One line may hold several attributes.
    proc _parse_attributes {comments} {
        variable attribute_words
        set attrs [dict create routes [list] isServer 0 requireAuth 0 abilities [list] permissions [list] \
            middlewares [list] rateLimit "" admin "" service "" summary ""]
        set strings {^\s*"([^"]+)"\s*(?:,\s*"[^"]+"\s*)*$}
        for {set n 0} {$n < [llength $comments]} {incr n} {
            foreach {raw at} [lindex $comments $n] {}
            set line [string trimright [_attribute_in $raw 1]]
            if {$line eq "" && [dict get $attrs summary] eq ""} { dict set attrs summary [string trim $raw "# \t\r"] }
            # One that is longer goes on in the comments below it, until its parentheses are closed
            while {$line ne "" && [_is_open $line] && $n + 1 < [llength $comments]} {
                set more [lindex $comments [expr {$n + 1}] 0]
                if {[_attribute_in $more 1] ne ""} { break }
                append line " " [string trim $more "# \t\r"]
                incr n
            }
            set rest $line
            while {$rest ne ""} {
                if {![regexp {^@([A-Za-z][A-Za-z0-9_]*)(.*)$} $rest -> word rest]} { _fail $at "Can't read this attribute: $line" }
                if {$word ni $attribute_words} {
                    set meant [_attribute_like $word]
                    _fail $at "Unknown attribute @$word: [expr {$meant ne "" ? "write @$meant" : "there are @[join $attribute_words {, @}]"}]"
                }
                set call 0
                set given ""
                if {[regexp {^\s*\(} $rest]} {
                    set call 1
                    if {![regexp {^\s*\(((?:[^()"]|"[^"]*")*)\)(.*)$} $rest -> given rest]} { _fail $at "Can't read this attribute: $line" }
                }
                # After it: nothing, or the next one
                if {![regexp {^(?:\s+|\s*,\s*|$)(@.*|)$} $rest -> rest]} { _fail $at "Can't read this attribute: $line" }
                set given [string trim $given]
                set ok 1
                switch -- $word {
                    Route {
                        if {[regexp {^"([A-Za-z]+)"\s*,\s*"([^"]+)"$} $given -> meth pat]} {
                            dict lappend attrs routes [dict create method [string toupper $meth] path $pat isEndpoint 1]
                        } elseif {[regexp {^"([^"]+)"$} $given -> pat]} {
                            dict lappend attrs routes [dict create method "GET" path $pat isEndpoint 0]
                        } else { set ok 0 }
                    }
                    Server {
                        dict set attrs isServer 1
                        set ok [expr {$given eq ""}]
                    }
                    Auth {
                        # @Auth, or with the gates the user must pass: @Auth("manage_board")
                        dict set attrs requireAuth 1
                        set ok [expr {$given eq "" || [regexp $strings $given]}]
                        if {$ok} { foreach {- gate} [regexp -all -inline {"([^"]+)"} $given] { dict lappend attrs abilities $gate } }
                    }
                    Can - Permission - Middleware {
                        set ok [regexp {^"([^"]+)"$} $given -> v]
                        if {$ok} { dict lappend attrs [dict get {Can abilities Permission permissions Middleware middlewares} $word] $v }
                    }
                    RateLimit {
                        set ok [regexp {^([0-9]+)\s*,\s*([0-9]+)$} $given -> maxHits winSec]
                        if {$ok} { dict set attrs rateLimit [dict create max $maxHits window $winSec] }
                    }
                    Service {
                        set ok [regexp {^"([^"]+)"$} $given -> svc]
                        if {$ok} { dict set attrs service $svc }
                    }
                    Admin { dict set attrs admin [_admin_attribute $given $at] }
                }
                # A guard with a typing mistake must not be a comment
                if {!$ok} { _fail $at "Can't read this attribute: $line" }
            }
        }
        return $attrs
    }

    # Whether an attribute has a parenthesis that isn't closed on its line
    proc _is_open {line} {
        regsub -all {"[^"]*"} $line "" line
        return [expr {[regexp -all {\(} $line] > [regexp -all {\)} $line]}]
    }

    # @Admin(group: "Orders", type: "form", title: "Refund", order: 1, danger: true, fields: {why: {options: ["late", "broken"]}})
    # Gives what ::lyn::admin::item_spec takes: the same options as ::lyn::admin::register
    proc _admin_attribute {given at} {
        set out [dict create]
        while {$given ne ""} {
            if {![regexp {^([a-zA-Z]+)\s*[:=]\s*(.*)$} $given -> k rest]} { _fail $at "Can't read this in @Admin: $given" }
            set was $given
            set v [_admin_value rest $at]
            if {$v eq "" || ![regexp {^\s*(?:,\s*|$)(.*)$} $rest -> given]} { _fail $at "Can't read this in @Admin: $was" }
            if {$k ni $::lyn::admin::spec_keys} { _fail $at "@Admin has no '$k'" }
            set type [::lyn::json::jtype $v]
            set plain [::lyn::json::jval $v]
            switch -- $k {
                order - groupOrder { set ok [expr {$type eq "int"}] }
                danger - autoLoad - hidden { set ok [expr {$type eq "bool"}] }
                fields { set ok [expr {$type eq "object"}]; if {$ok} { set plain [_admin_fields $v $at] } }
                columns {
                    set ok [expr {$type in {string array}}]
                    set plain [expr {$type eq "string" ? [regexp -all -inline {[^,\s]+} $plain] : [::lyn::json::unwrap $v]}]
                }
                default { set ok [expr {$type eq "string"}] }
            }
            if {!$ok} { _fail $at "Can't read '$k' in @Admin" }
            dict set out $k $plain
        }
        if {[catch {::lyn::admin::item_spec "" $out} err]} { _fail $at "@Admin: [string trim $err]" }
        return $out
    }

    # A value as JavaScript writes it, and the text behind it: "text", 5, true, ["a", "b"], {name: "x"}. "" when it can't be read
    proc _admin_value {textVar at} {
        upvar 1 $textVar t
        set t [string trimleft $t]
        if {[regexp {^"([^"]*)"(.*)$} $t -> v t]} { return [::lyn::json::jstr $v] }
        if {[regexp {^(true|false)(?![A-Za-z0-9_])(.*)$} $t -> v t]} { return [::lyn::json::jbool [expr {$v eq "true"}]] }
        if {[regexp {^(-?[0-9]{1,15})(?![A-Za-z0-9_.])(.*)$} $t -> v t]} { scan $v %lld v; return [::lyn::json::jint $v] }
        if {[regexp {^(-?[0-9]+\.[0-9]+)(?![A-Za-z0-9_.])(.*)$} $t -> v t]} { return [::lyn::json::jdouble $v] }
        set list [regexp {^\[\s*(.*)$} $t -> t]
        if {!$list && ![regexp {^\u007b\s*(.*)$} $t -> t]} { return "" }
        set out [list]
        set end [expr {$list ? "\]" : "\u007d"}]
        while {[string index $t 0] ne $end} {
            if {!$list} {
                if {![regexp {^(?:"([^"]*)"|([A-Za-z_][A-Za-z0-9_]*))\s*:\s*(.*)$} $t -> quoted name t]} { return "" }
                lappend out $quoted$name
            }
            set v [_admin_value t $at]
            if {$v eq "" || ![regexp {^\s*(?:,\s*|(?=[\]\u007d]))(.*)$} $t -> t]} { return "" }
            lappend out $v
        }
        set t [string range $t 1 end]
        return [expr {$list ? [::lyn::json::jarr $out] : [::lyn::json::jobj [dict create {*}$out]]}]
    }

    # {status: {options: ["open", "paid"], label: "State"}} as {{name status options {open paid} label State}}
    proc _admin_fields {v at} {
        set out [list]
        dict for {name f} [::lyn::json::jval $v] {
            if {[::lyn::json::jtype $f] ne "object"} { _fail $at "Can't read 'fields' in @Admin: write $name: {label: \"…\"}" }
            set field [dict create name $name]
            dict for {k x} [::lyn::json::jval $f] {
                if {$k in {name type}} { _fail $at "@Admin: the field '$name' has its name and type from the proc; 'input' says how it is shown" }
                if {$k eq "options" && [::lyn::json::jtype $x] eq "object"} { set k optionLabels }
                dict set field $k [if {$k eq "default"} {set x} else {::lyn::json::unwrap $x}]
            }
            lappend out $field
        }
        return $out
    }

    # Comments that stand above nothing: an attribute in one guards nothing, so it's an error
    proc _no_attributes {comments why} {
        foreach c $comments {
            if {[_attribute_in [lindex $c 0]] ne ""} { _fail [lindex $c 1] "[string trim [lindex $c 0]] $why" }
        }
    }

    proc _params {rawArgs at} {
        if {[catch {llength $rawArgs}]} { _fail $at "Can't read these parameters" }
        set out [list]
        foreach item $rawArgs {
            set name [lindex $item 0]
            set type any
            regexp {^([^:]+):([a-zA-Z]+)$} $name -> name type
            set type [string tolower $type]
            if {![regexp {^[A-Za-z_][A-Za-z0-9_]*$} $name]} { _fail $at "'$name' isn't a parameter name" }
            if {$type ni {any int integer double float number bool boolean string array object file}} { _fail $at "Unknown type '$type' of parameter $name" }
            set has [expr {[llength $item] > 1}]
            lappend out [dict create name $name type $type optional $has default [if {$has} {lindex $item 1}]]
        }
        return $out
    }

    # ------------------------------------------------------------------ reading a file

    # The procs of a file, without looking at what they use:
    # {file source lineStarts setup procs}
    proc parse_source {source filePath} {
        ::lyn::js::open $source 0 $filePath
        set rc [catch { _parse_file $source $filePath } res opts]
        ::lyn::js::close
        return -options $opts $res
    }

    proc _parse_file {source filePath} {
        set starts [_line_starts $source]
        set comments [list]
        set procs [list]
        set setup [list]
        set ns [list ""]
        set nsAt [list]
        set nothing "has no proc below it"
        set i 0
        while {1} {
            regexp -start $i -indices {\A(?:[\s;]|\\\n)*} $source m
            if {[lindex $m 1] >= $i} { set i [expr {[lindex $m 1] + 1}] }
            set ch [string index $source $i]
            if {$ch eq ""} { break }
            if {$ch eq "#"} {
                regexp -start $i {\A[^\n]*} $source line
                if {![regexp {(?:^|\n)[\s;]*$} [string range $source [expr {max(0, $i - 400)}] [expr {$i - 1}]]]} {
                    _no_attributes [list [list $line $i]] "stands behind other code: put it on a line of its own above the proc"
                }
                lappend comments [list $line $i]
                incr i [string length $line]
                continue
            }
            if {$ch eq "\u007d" && [llength $nsAt] > 0} {
                _no_attributes $comments $nothing
                set comments [list]
                set ns [lrange $ns 0 end-1]
                set nsAt [lrange $nsAt 0 end-1]
                incr i
                continue
            }
            if {[regexp -start $i {\Anamespace\s+eval\s+([A-Za-z0-9_:]+)\s*(?=\u007b)} $source all name]} {
                set name [string trim $name :]
                if {![regexp {^[A-Za-z_][A-Za-z0-9_]*(?:::[A-Za-z_][A-Za-z0-9_]*)*$} $name]} { _fail $i "'$name' isn't a namespace name" }
                if {[regexp {^(?:lyn|tcl|oo|Page)(?:::|$)} $name]} { _fail $i "The namespace '$name' belongs to Lyn or Tcl" }
                lappend ns [expr {[lindex $ns end] eq "" ? $name : "[lindex $ns end]::$name"}]
                _no_attributes $comments "stands above a namespace: put it above each proc that it is for"
                incr i [string length $all]
                lappend nsAt $i
                incr i
                set comments [list]
                continue
            }
            if {[regexp -start $i {\Aproc\s+([A-Za-z0-9_:]+)\s+} $source all name]} {
                set at $i
                set name [string trimleft $name :]
                if {![regexp {^(?:[A-Za-z0-9_]+::)*[A-Za-z_][A-Za-z0-9_]*$} $name]} { _fail $at "'$name' isn't a name for a proc" }
                set argsAt [expr {$i + [string length $all]}]
                set argsEnd [::lyn::flow::skip_word $argsAt]
                set rawArgs [string range $source $argsAt [expr {$argsEnd - 1}]]
                if {[string index $rawArgs 0] eq "\u007b"} { set rawArgs [string range $rawArgs 1 end-1] }
                set bodyAt [::lyn::flow::_gap $argsEnd]
                if {[string index $source $bodyAt] ne "\u007b"} { _fail $at "Missing body for proc '$name'" }
                set attrs [_parse_attributes $comments]
                set comments [list]
                set short [namespace tail $name]
                set space [namespace qualifiers $name]
                if {[lindex $ns end] ne ""} { set space [expr {$space eq "" ? [lindex $ns end] : "[lindex $ns end]::$space"}] }
                set entry [dict create name $short ns $space args $rawArgs params [_params $rawArgs $argsAt] attrs $attrs \
                    line [lindex [::lyn::js::line_col $at] 0] pos $at bodyAt $bodyAt items "" file $filePath]
                # Markup in the body makes a component of it
                if {![regexp -start $bodyAt -indices {\n\s*proc\s} $source next]} { set next [list [string length $source] 0] }
                if {[regexp -start $bodyAt -indices {(?:^|[\s;\u007b])return\s*\(\s*<} $source r] && [lindex $r 0] < [lindex $next 0]} {
                    dict set entry kind component
                    foreach {items i} [::lyn::flow::items [expr {$bodyAt + 1}] $bodyAt] {}
                    dict set entry items $items
                } else {
                    dict set entry kind proc
                    set i [::lyn::flow::skip_braces $bodyAt]
                }
                dict set entry bodyEnd [expr {$i - 1}]
                dict set entry body [string range $source [expr {$bodyAt + 1}] [expr {$i - 2}]]
                _check_body $entry $source
                lappend procs $entry
                continue
            }
            set at $i
            foreach {words i} [::lyn::flow::command $i] {}
            if {[llength $words] == 0} { _fail $at "Unexpected '$ch'" }
            set first [::lyn::flow::text [lindex $words 0]]
            if {$first ni {variable package}} {
                _fail $at "Only procs, 'namespace eval', 'variable' and 'package require' can stand at the top of a .lynt file, not '$first'"
            }
            _no_attributes $comments $nothing
            lappend setup [list [lindex $ns end] [string range $source $at [expr {$i - 1}]] [lindex [::lyn::js::line_col $at] 0]]
            set comments [list]
        }
        if {[llength $nsAt] > 0} { _fail [lindex $nsAt end] "This namespace is never closed" }
        _no_attributes $comments $nothing
        return [dict create file $filePath source $source lineStarts $starts setup $setup procs $procs]
    }

    # An attribute inside a proc does nothing, and one above a proc that nobody outside can call guards nothing
    proc _check_body {entry source} {
        set from [expr {[dict get $entry bodyAt] + 1}]
        set to [expr {[dict get $entry bodyEnd] - 1}]
        if {[dict get $entry kind] eq "component" && [regexp -start $from -indices {(?:^|[\s;\u007b])return\s*\(\s*<} $source r]} { set to [lindex $r 0] }
        foreach {all line} [regexp -all -inline -indices -line {(?:^|[;\u007b])[ \t;]*(#.*)$} [string range $source $from $to]] {
            set at [expr {$from + [lindex $line 0]}]
            _no_attributes [list [list [string range $source $at [expr {$from + [lindex $line 1]}]] $at]] "stands inside the proc: put it on the line above 'proc [dict get $entry name]'"
        }
        set attrs [dict get $entry attrs]
        if {[dict get $entry kind] eq "component"} {
            foreach {key word} {isServer Server admin Admin service Service} {
                if {[dict get $attrs $key] ni {"" 0}} { _fail [dict get $entry pos] "@$word is for a function: [dict get $entry name] returns markup" }
            }
            return
        }
        if {[llength [dict get $attrs routes]] > 0} { return }
        if {[dict get $attrs isServer] || [dict get $attrs admin] ne ""} { return }
        foreach {key word} {requireAuth Auth abilities Can permissions Permission middlewares Middleware rateLimit RateLimit} {
            if {[dict get $attrs $key] ni {"" 0}} {
                _fail [dict get $entry pos] "@$word guards nothing here: [dict get $entry name] is neither # @Server, # @Route(\"GET\", \"/…\") nor # @Admin, so only Tcl code calls it"
            }
        }
    }

    # ------------------------------------------------------------------ names in trees

    # The names that a tree reads and doesn't declare itself: name -> position
    proc free_names {e} {
        set out [dict create]
        _free $e [list] out
        return $out
    }

    proc _free_list {list locals outVar} {
        upvar 1 $outVar out
        foreach e $list { _free $e $locals out }
    }

    proc _free {e locals outVar} {
        upvar 1 $outVar out
        switch -- [lindex $e 0] {
            id {
                set n [lindex $e 2]
                if {$n in {true false null undefined NaN Infinity} && ![lindex $e 3]} { return }
                if {$n ni $locals && ![dict exists $out $n]} { dict set out $n [lindex $e 1] }
            }
            str - num - regex - this - undef - res - break - continue - empty - "" {}
            tpl { _free_list [lindex $e 3] $locals out }
            arr - seq { _free_list [lindex $e 2] $locals out }
            obj {
                foreach p [lindex $e 2] { foreach x [lrange $p [expr {[lindex $p 0] eq "kv" ? 2 : 1}] end] { _free $x $locals out } }
            }
            paren - chain - await - spread - expr - return - throw { _free [lindex $e 2] $locals out }
            mem { _free [lindex $e 2] $locals out }
            idx { _free [lindex $e 2] $locals out; _free [lindex $e 3] $locals out }
            un - pre - post { _free [lindex $e 3] $locals out }
            bin - log - assign { _free [lindex $e 3] $locals out; _free [lindex $e 4] $locals out }
            cond - if { _free_list [lrange $e 2 4] $locals out }
            call - new { _free [lindex $e 2] $locals out; _free_list [lindex $e 3] $locals out }
            tcl { _free_list [lindex $e 3] $locals out }
            fn {
                set inner [concat $locals [_own_names $e]]
                foreach p [lindex $e 2] {
                    lappend inner {*}[::lyn::js::pattern_names [lindex $p 0]]
                    _free_pattern [lindex $p 0] $inner out
                    _free [lindex $p 1] $inner out
                }
                if {[lindex $e 4]} { _free [lindex $e 3] $inner out } else { _free_block [lindex $e 3] $inner out }
            }
            func {
                set inner [concat $locals arguments]
                foreach p [lindex $e 3] { lappend inner {*}[::lyn::js::pattern_names [lindex $p 0]]; _free [lindex $p 1] $inner out }
                _free_block [lindex $e 4] $inner out
            }
            block { _free_block [lindex $e 2] $locals out }
            var {
                foreach d [lindex $e 3] { _free_pattern [lindex $d 0] $locals out; _free [lindex $d 1] $locals out }
            }
            for {
                foreach {_ _ init test step body} $e {}
                set inner $locals
                if {[lindex $init 0] eq "var"} { foreach d [lindex $init 3] { lappend inner {*}[::lyn::js::pattern_names [lindex $d 0]] } }
                _free_list [list $init $test $step $body] $inner out
            }
            forof - forin {
                _free [lindex $e 4] $locals out
                _free [lindex $e 5] [concat $locals [::lyn::js::pattern_names [lindex $e 3]]] out
            }
            while - dowhile { _free [lindex $e 2] $locals out; _free [lindex $e 3] $locals out }
            try {
                foreach {_ _ body hasCatch param handler hasFinal final} $e {}
                _free_block $body $locals out
                if {$hasCatch} { _free_block $handler [concat $locals [expr {$param eq "" ? [list] : [::lyn::js::pattern_names $param]}]] out }
                if {$hasFinal} { _free_block $final $locals out }
            }
            switch {
                _free [lindex $e 2] $locals out
                set all [list]
                foreach c [lindex $e 3] { _free [lindex $c 0] $locals out; lappend all {*}[lindex $c 1] }
                _free_block $all $locals out
            }
            jsx { _free_node [lindex $e 2] $locals out }
            default { error "free names of '[lindex $e 0]'" }
        }
    }

    proc _free_pattern {p locals outVar} {
        upvar 1 $outVar out
        foreach it [expr {[lindex $p 0] in {objpat arrpat} ? [lindex $p 2] : [list]}] {
            _free [lindex $it end] $locals out
            _free_pattern [lindex $it end-1] $locals out
        }
    }

    # The names that a list of statements declares
    proc _declared {stmts} {
        set out [list]
        foreach st $stmts {
            if {[lindex $st 0] eq "var"} { foreach d [lindex $st 3] { lappend out {*}[::lyn::js::pattern_names [lindex $d 0]] } }
            if {[lindex $st 0] eq "func"} { lappend out [lindex $st 2] }
        }
        return $out
    }

    proc _free_block {stmts locals outVar} {
        upvar 1 $outVar out
        _free_list $stmts [concat $locals [_declared $stmts]] out
    }

    proc _free_node {node locals outVar} {
        upvar 1 $outVar out
        if {[dict exists $node js]} { _free [dict get $node js] $locals out }
        if {[dict exists $node attrs]} {
            foreach a [dict get $node attrs] { if {[dict exists $a js]} { _free [dict get $a js] $locals out } }
        }
        if {[dict exists $node children]} { foreach ch [dict get $node children] { _free_node $ch $locals out } }
    }

    # ------------------------------------------------------------------ the lines of a component
    #
    # What a name stands for at a place of the code (an environment: name -> one of these):
    #   state key    a value of the state; cap key: a value that the server worked out, kept beside the state
    #   prop name    derived k: worked out from the state where it's needed, also in the browser
    #   srv          a variable of the Tcl lines: `cap` from the moment markup uses it
    #   stale why    Tcl worked it out from the state once: markup can't use it

    proc _depends {name env} {
        variable C
        if {![dict exists $env $name]} { return "" }
        set r [dict get $env $name]
        switch -- [lindex $r 0] {
            state - stale { return state }
            prop { return prop }
            derived { return [lindex $C(dep) [lindex $r 1]] }
        }
        return ""
    }

    proc _depends_any {names env} {
        set out ""
        foreach n $names {
            set d [_depends $n $env]
            if {$d eq "state"} { return state }
            if {$d eq "prop"} { set out prop }
        }
        return $out
    }

    proc _map_id {map} {
        variable C
        set k [lsearch -exact $C(maps) $map]
        if {$k < 0} { lappend C(maps) $map; set k [expr {[llength $C(maps)] - 1}] }
        return $k
    }

    proc _piece {at text} {
        variable C
        if {!$C(quiet)} { lappend C(pieces) [list $at $text] }
    }

    # The environment for code that uses `names` here, as the number of a map. The Tcl variables among them are
    # kept from now on.
    proc _use {names env at} {
        variable C
        set map [dict create]
        dict for {n r} $env {
            if {[lindex $r 0] eq "srv"} {
                if {![dict exists $names $n]} { continue }
                set r [_capture $n $at]
            } elseif {[lindex $r 0] eq "stale" && [dict exists $names $n]} {
                _fail [dict get $names $n] [lindex $r 1]
            }
            dict set map $n $r
        }
        return [_map_id $map]
    }

    proc _capture {name at} {
        variable C
        set key $name
        if {[dict exists $C(times) $name] && [dict get $C(times) $name] > 1} { append key "#$C(version,$name)" }
        _piece $at "::lyn::compiler::_rt_cap $key $name"
        dict set C(caps) $key [list $at $name]
        if {[info exists C(value,$name)]} { dict set C(caps) $key [list $at $name $C(value,$name)] }
        return [list cap $key]
    }

    proc _derive {tree env at} {
        variable C
        set names [free_names $tree]
        set dep [_depends_any [dict keys $names] $env]
        set map [_use $names $env $at]
        set item [list $tree $map]
        set k [lsearch -exact $C(derived) $item]
        if {$k < 0} {
            lappend C(derived) $item
            lappend C(dep) $dep
            set k [expr {[llength $C(derived)] - 1}]
        }
        return $k
    }

    # A variable got a new value that only the server knows
    proc _assigned {name envVar {why ""}} {
        variable C
        upvar 1 $envVar env
        if {![info exists C(version,$name)]} { set C(version,$name) 0 }
        incr C(version,$name)
        unset -nocomplain C(value,$name)
        dict set env $name [expr {$why eq "" ? "srv" : [list stale $why]}]
    }

    proc _not_state {name env at} {
        if {[dict exists $env $name] && [lindex [dict get $env $name] 0] eq "state"} {
            _fail $at "$name is state: give it its first value in \[state ...\], and change it in a handler"
        }
    }

    # A value of Tcl code as a tree; an error with the code LYN_SERVER_ONLY when only the server has it. All its
    # variables must be known here.
    proc _translated {cmd range env} {
        set tree [::lyn::flow::$cmd $range]
        foreach {n at} [free_names $tree] {
            if {![dict exists $env $n]} { ::lyn::flow::_no $at "\$$n" }
            if {[lindex [dict get $env $n] 0] eq "stale"} { ::lyn::flow::_no $at "\$$n" }
        }
        # What only depends on Tcl variables is worked out here, once: the browser gets the result, not the
        # record or list it comes from
        set names [dict keys [free_names $tree]]
        set srv [list]
        foreach n $names { if {[lindex [dict get $env $n] 0] eq "srv"} { lappend srv $n } }
        if {[llength $srv] > 0} {
            if {[_depends_any $names $env] eq ""} { ::lyn::flow::_no [lindex $range 0] "\$[lindex $srv 0]" }
            _no_records $tree $srv
        }
        return $tree
    }

    # Elements of Tcl dicts and lists are taken on the server: the whole of it would go to the browser
    proc _no_records {e srv} {
        if {[lindex $e 0] ne "tcl"} { return }
        foreach {_ at op list} $e {}
        foreach a $list { _no_records $a $srv }
        if {$op in {dictget dictexists lindex llength join in ni}} {
            foreach n [dict keys [free_names $e]] { if {$n in $srv} { ::lyn::flow::_no $at "an element of \$$n" } }
        }
    }

    proc _try {script resultVar} {
        upvar 1 $resultVar result
        set rc [catch {uplevel 1 $script} result opts]
        if {$rc == 0} { return 1 }
        if {[lindex [dict get $opts -errorcode] 0] eq "LYN_SERVER_ONLY"} { return 0 }
        return -options $opts $result
    }

    proc _names_of {reads} {
        set out [list]
        foreach r $reads { lappend out [lindex $r 0] }
        return $out
    }

    proc _range_of {item} {
        set at [lindex $item 1]
        return [list $at [expr {$at + [string length [lindex $item end]] - 1}]]
    }

    proc _has_return {items} {
        foreach it $items {
            if {[lindex $it 0] in {ret retnone rettext}} { return 1 }
            if {[lindex $it 0] eq "if"} { foreach b [lindex $it 2] { if {[_has_return [lindex $b 1]]} { return 1 } } }
        }
        return 0
    }

    # The variables that Tcl code may set: the words of commands that set some
    proc _may_set {raw} {
        set out [list]
        foreach {_ name} [regexp -all -inline {(?:^|[^$A-Za-z0-9_:\u007b-])([A-Za-z_][A-Za-z0-9_]*)(?![A-Za-z0-9_:])} " [string map {\u007b " " \u007d " "} $raw]"] {
            if {$name ni $out} { lappend out $name }
        }
        return $out
    }

    # Goes through items. `inState`: inside a branch that the browser may switch to. Returns {tree returns}.
    proc _flow {items envVar inState} {
        variable C
        upvar 1 $envVar env
        set tree [list]
        foreach it $items {
            set at [lindex $it 1]
            switch -- [lindex $it 0] {
                fn - page {}
                decl { _declaration $it env }
                set {
                    foreach {_ _ name word raw} $it {}
                    _not_state $name $env $at
                    set reads [_names_of [::lyn::flow::variables $word]]
                    set dep [_depends_any $reads $env]
                    set before $env
                    if {[_try {_translated word $word $before} value]} {
                        # Tcl's text "5" is a number in the browser, as everywhere else
                        if {[lindex $value 0] eq "str"} {
                            set value [_literal $value]
                        } elseif {[lindex $value 0] eq "tcl" && [lindex $value 2] in {cat index range lindex join}} {
                            set value [list tcl $at jval [list $value]]
                        }
                        set k [_derive $value $before $at]
                        _piece $at $raw
                        _assigned $name env
                        dict set env $name [list derived $k]
                    } else {
                        _piece $at $raw
                        _assigned $name env [expr {$dep eq "state" ? [_stale_text $name $value] : ""}]
                        set C(value,$name) [list $value $dep]
                    }
                }
                mut {
                    foreach {_ _ cmd name words raw} $it {}
                    _not_state $name $env $at
                    set dep [_depends_any [concat $name [_names_of [::lyn::flow::variables [_range_of $it]]]] $env]
                    set old [if {[dict exists $env $name]} {dict get $env $name}]
                    if {$dep eq "state"} {
                        set ok [_try {
                            if {$cmd eq "lappend" || [lindex $old 0] eq "stale"} { ::lyn::flow::_no $at "\[$cmd ...\]" }
                            set args [list]
                            foreach w $words { lappend args [_translated word $w $env] }
                            set self [list id $at $name 1]
                            if {$cmd eq "incr"} {
                                list tcl $at + [list $self [expr {[llength $args] ? [lindex $args 0] : [list num $at 1]}]]
                            } else {
                                list tcl $at cat [concat [list $self] $args]
                            }
                        } value]
                        if {$ok} {
                            set k [_derive $value $env $at]
                            _piece $at $raw
                            _assigned $name env
                            dict set env $name [list derived $k]
                            continue
                        }
                        _piece $at $raw
                        _assigned $name env [_stale_text $name $value]
                        continue
                    }
                    _piece $at $raw
                    _assigned $name env
                }
                cmd {
                    foreach {_ _ words raw} $it {}
                    if {$inState} {
                        _fail $at "[::lyn::flow::text [lindex $words 0]] can't run here: the browser switches to this branch by itself, so it can only hold set, if and return. Move this line above the if."
                    }
                    _piece $at $raw
                    _command_sets $raw env $at
                }
                if {
                    foreach {sub returns} [_branches $it env $inState] {}
                    lappend tree {*}$sub
                    if {$returns} { return [list $tree 1] }
                }
                ret {
                    set node [lindex $it 2]
                    set names [dict create]
                    _free_node $node [list] names
                    lappend tree [list mark $node [_use $names $env $at]]
                    _leave $env $at $inState
                    return [list $tree 1]
                }
                rettext {
                    if {![_try {_translated word [lindex $it 2] $env} value]} {
                        _fail $at "A component returns markup. Put this in a variable and show it: return (<>{\$text}</>)"
                    }
                    lappend tree [list value $value [_use [free_names $value] $env $at]]
                    _leave $env $at $inState
                    return [list $tree 1]
                }
                retnone {
                    lappend tree [list none]
                    _leave $env $at $inState
                    return [list $tree 1]
                }
            }
        }
        return [list $tree 0]
    }

    # A component ends here: what its functions use of the Tcl variables is kept
    proc _leave {env at inState} {
        variable C
        foreach n $C(fnNames) {
            if {[dict exists $env $n] && [lindex [dict get $env $n] 0] eq "srv"} {
                _piece $at "::lyn::compiler::_rt_cap $n $n"
                dict set C(caps) $n [list $at $n]
                if {[info exists C(value,$n)]} { dict set C(caps) $n [list $at $n $C(value,$n)] }
            }
        }
        if {$C(nested)} { _piece $at continue } else { _piece $at return }
    }

    proc _stale_text {name what} {
        return "The server works out $name once, from the state it starts with, because of $what: the browser can't follow it. Write it as set $name \[derived {...}\] or work it out in a handler."
    }

    proc _literal {tree} {
        set v [_to_jval [lindex $tree 2]]
        set at [lindex $tree 1]
        switch -- [::lyn::json::jtype $v] {
            int - double { return [list num $at [::lyn::json::jval $v]] }
            bool { return [list id $at [expr {[::lyn::json::jval $v] ? "true" : "false"}] 0] }
            null { return [list id $at null 0] }
        }
        return $tree
    }

    proc _command_sets {raw envVar at {why ""}} {
        variable C
        upvar 1 $envVar env
        foreach n [_may_set $raw] {
            # A word of a text that is also the name of a function in this component
            if {[dict exists $C(fns) $n]} { continue }
            if {![dict exists $env $n]} {
                _assigned $n env $why
            } elseif {[lindex [dict get $env $n] 0] ne "state" &&
                [regexp {(?:^|[\s;\[\u007b])(?:set|lassign|foreach|append|incr|lappend|dict|catch|regexp|regsub|scan|gets|binary|upvar|global|variable|unset|array|for|while|lset|switch|uplevel|eval)\s} $raw]} {
                _assigned $n env $why
            }
        }
    }

    proc _declaration {it envVar} {
        variable C
        upvar 1 $envVar env
        foreach {_ at name kind words raw} $it {}
        if {[dict exists $env $name] && [lindex [dict get $env $name] 0] eq "state"} { _fail $at "$name is declared twice" }
        set n [llength $words]
        set texts [list]
        foreach w $words { lappend texts [::lyn::flow::text $w] }
        switch -- $kind {
            state {
                if {$n != 1} { _fail $at "\[state ...\] takes one value: \[state 0\], \[state \"\"\], \[state \[jarr {}\]\]" }
                lappend C(init) [list $name [_initial [lindex $words 0] $env $at]]
                _piece $at "set $name \[::lyn::compiler::_rt_state $name [lindex $texts 0]\]"
                dict set env $name [list state $name]
            }
            context {
                if {$n < 1 || $n > 2 || ![regexp {^"?([^"$\[]+)"?$} [lindex $texts 0] -> key]} { _fail $at "\[context ...\] takes a name in quotes and a first value" }
                dict set C(context) $name $key
                lappend C(init) [list $name [expr {$n == 2 ? [_initial [lindex $words 1] $env $at] : [list ok [list str $at ""] [_map_id {}]]}]]
                _piece $at "set $name \[::lyn::compiler::_rt_context $name \"$key\" [expr {$n == 2 ? [lindex $texts 1] : "{}"}]\]"
                dict set env $name [list state $name]
            }
            live {
                if {$n < 3 || $n > 4} { _fail $at "\[live ...\] takes the channels, the first value, a server function and its arguments" }
                set fn [string trim [lindex $texts 2] "\"\u007b\u007d"]
                if {![regexp {^[A-Za-z_][A-Za-z0-9_]*$} $fn]} { _fail $at "\[live ...\] takes the name of a server function as its third word" }
                _check_call $fn "" [lindex $words 2 0]
                set C(live) 1
                lappend C(init) [list $name [list no "\[live ...\]"]]
                _piece $at "set $name \[::lyn::compiler::_rt_live $name [join $texts { }]\]"
                dict set env $name [list state $name]
            }
            prop {
                if {$n != 1} { _fail $at "\[prop ...\] takes one value" }
                if {[_try {_translated word [lindex $words 0] $env} value]} {
                    if {[lindex $value 0] eq "str"} { set value [_literal $value] }
                    set k [_derive $value $env $at]
                    _piece $at "set $name \[::lyn::compiler::_rt_value $k\]"
                    _assigned $name env
                    dict set env $name [list derived $k]
                } else {
                    _piece $at "set $name \[::lyn::compiler::_rt_prop $name [lindex $texts 0]\]"
                    _assigned $name env
                    dict set C(caps) $name [list $at $name [list $value [_depends_any [_names_of [::lyn::flow::variables [lindex $words 0]]] $env]]]
                    dict set env $name [list cap $name]
                }
            }
            derived {
                if {$n != 1 || [string index [lindex $texts 0] 0] ne "\u007b"} { _fail $at "\[derived ...\] takes an expression in braces: \[derived {\$price * \$count}\]" }
                set m [::lyn::js::mark]
                set ::lyn::js::pos [expr {[lindex $words 0 0] + 1}]
                ::lyn::js::next
                set tree [::lyn::js::expression]
                if {![::lyn::js::is "\u007d"]} { _fail $::lyn::js::S "Expected '\u007d' but found [::lyn::js::shown]" }
                ::lyn::js::back $m
                set k [_derive $tree $env $at]
                _piece $at "set $name \[::lyn::compiler::_rt_value $k\]"
                _assigned $name env
                dict set env $name [list derived $k]
                dict set C(exprs) $k 1
            }
        }
    }

    # How the browser gets the first value of a state that it creates itself: {ok tree map} or {no reason}
    proc _initial {word env at} {
        if {[_try {_translated word $word $env} value]} {
            if {[lindex $value 0] eq "str"} {
                set value [_literal $value]
            } elseif {[lindex $value 0] eq "id" || ([lindex $value 0] eq "tcl" && [lindex $value 2] in {cat lindex})} {
                set value [list tcl $at jval [list $value]]
            }
            foreach n [dict keys [free_names $value]] {
                if {[lindex [dict get $env $n] 0] eq "srv"} { return [list no "\$$n"] }
            }
            return [list ok $value [_map_id $env]]
        }
        return [list no $value]
    }

    # if ... elseif ... else: {tree returns}
    proc _branches {it envVar inState} {
        variable C
        upvar 1 $envVar env
        foreach {_ at branches raw} $it {}
        set hasReturn [_has_return [list $it]]
        set reads [list]
        set hasElse 0
        foreach b $branches {
            if {[lindex $b 0] eq ""} { set hasElse 1 } else { lappend reads {*}[::lyn::flow::variables [lindex $b 0]] }
        }
        set dep [_depends_any [_names_of $reads] $env]
        set conds [list]
        set ok [_try {
            foreach b $branches { if {[lindex $b 0] ne ""} { lappend conds [_translated expression [lindex $b 0] $env] } }
        } why]

        if {!$hasReturn} {
            # Only values: one derived value for each variable, if the browser can work them out
            if {$ok && [_try {_merge_values $it $conds $env} merged]} {
                foreach {newEnv versions} $merged {}
                # The variables used above are kept before the if changes them
                _piece $at $raw
                foreach n $versions { _assigned $n env }
                set env $newEnv
                return [list [list] 0]
            }
            if {$inState} { _fail $at "This if can't stand in a branch that the browser switches to by itself ([expr {$ok ? $merged : $why}]). Move it above the if." }
            _piece $at $raw
            set rawReads [_depends_any [_names_of [::lyn::flow::variables [_range_of $it]]] $env]
            foreach n [_may_set $raw] { if {[dict exists $env $n]} { _not_assigned_state $it $n $env } }
            _command_sets $raw env $at [expr {$rawReads eq "state" ? [_stale_text "this value" "an if with commands that only run on the server"] : ""}]
            return [list [list] 0]
        }

        if {$dep eq "state"} {
            if {!$ok} {
                _fail $at "The browser has to follow this if, because it reads state and chooses the markup, but it can't work out $why. Work that out above the if, in a variable."
            }
            return [_state_if $it $conds env]
        }
        return [_server_if $it [expr {$ok && [_only_props $conds $env] ? $conds : ""}] env $inState]
    }

    proc _not_assigned_state {it n env} {
        if {[lindex [dict get $env $n] 0] eq "state" && [regexp "(?:^|\[\\s;\u007b\])(?:set|append|incr|lappend)\\s+$n\\s" [lindex $it end]]} {
            _not_state $n $env [lindex $it 1]
        }
    }

    proc _only_props {conds env} {
        foreach c $conds {
            foreach n [dict keys [free_names $c]] { if {[lindex [dict get $env $n] 0] eq "srv"} { return 0 } }
        }
        return 1
    }

    # The environment after an if that only sets variables, with one value for each: {env changed}. Fails with
    # LYN_SERVER_ONLY when one of them only exists on the server.
    proc _merge_values {it conds env} {
        variable C
        set saved [list $C(derived) $C(dep) $C(maps)]
        set rc [catch {
            set condValues [list]
            foreach c $conds { lappend condValues [list res [lindex $c 1] [list derived [_derive $c $env [lindex $it 1]]]] }
            set envs [list]
            foreach b [lindex $it 2] {
                set e $env
                _values_only [lindex $b 1] e
                lappend envs $e
            }
            _merge $envs $condValues [expr {[lindex $it 2 end 0] eq ""}] $env [lindex $it 1]
        } res opts]
        if {$rc} { foreach {C(derived) C(dep) C(maps)} $saved {} }
        return -options $opts $res
    }

    proc _values_only {items envVar} {
        variable C
        upvar 1 $envVar env
        foreach it $items {
            set at [lindex $it 1]
            switch -- [lindex $it 0] {
                set {
                    foreach {_ _ name word raw} $it {}
                    _not_state $name $env $at
                    set v [_translated word $word $env]
                    if {[lindex $v 0] eq "str"} { set v [_literal $v] }
                    dict set env $name [list derived [_derive $v $env $at]]
                }
                if {
                    set conds [list]
                    foreach b [lindex $it 2] { if {[lindex $b 0] ne ""} { lappend conds [_translated expression [lindex $b 0] $env] } }
                    set env [lindex [_merge_values $it $conds $env] 0]
                }
                default { ::lyn::flow::_no $at "\[[lindex [::lyn::flow::text [_range_of $it]] 0] ...\]" }
            }
        }
    }

    proc _merge {envs condValues hasElse env at} {
        variable C
        set changed [list]
        foreach e $envs {
            dict for {n r} $e {
                if {(![dict exists $env $n] || [dict get $env $n] ne $r) && $n ni $changed} { lappend changed $n }
            }
        }
        set out $env
        foreach n $changed {
            set old [expr {[dict exists $env $n] ? [dict get $env $n] : ""}]
            set values [list]
            foreach e $envs { lappend values [expr {[dict exists $e $n] ? [dict get $e $n] : $old}] }
            if {!$hasElse} { lappend values $old }
            foreach r $values {
                if {[lindex $r 0] in {srv stale}} { ::lyn::flow::_no $at "\$$n" }
            }
            set tree [_res_tree [lindex $values end] $at]
            for {set k [expr {[llength $values] - 2}]} {$k >= 0} {incr k -1} {
                set tree [list tcl $at cond [list [lindex $condValues $k] [_res_tree [lindex $values $k] $at] $tree]]
            }
            set dep prop
            foreach r [concat [list [lindex $condValues 0 2]] [_res_of $condValues] $values] {
                if {[lindex $r 0] eq "state" || ([lindex $r 0] eq "derived" && [lindex $C(dep) [lindex $r 1]] eq "state")} { set dep state }
            }
            lappend C(derived) [list $tree [_map_id {}]]
            lappend C(dep) $dep
            dict set out $n [list derived [expr {[llength $C(derived)] - 1}]]
        }
        return [list $out $changed]
    }

    proc _res_of {trees} {
        set out [list]
        foreach t $trees { lappend out [lindex $t 2] }
        return $out
    }

    proc _res_tree {r at} { return [expr {$r eq "" ? [list str $at ""] : [list res $at $r]}] }

    # The environment after branches with markup: those that returned don't count
    proc _after {envs returned hasElse env condValues at} {
        variable C
        set left [list]
        foreach e $envs r $returned { if {!$r} { lappend left $e } }
        if {!$hasElse} { lappend left $env }
        if {[llength $left] == 0} { return $env }
        if {[llength $left] == 1} { return [lindex $left 0] }
        # Several ways lead on: what they set differently has no one value here
        set out [lindex $left 0]
        foreach e [lrange $left 1 end] {
            dict for {n r} $e {
                if {![dict exists $out $n] || [dict get $out $n] ne $r} {
                    dict set out $n [list stale "$n gets different values in the branches of an if with markup. Set it before that if."]
                }
            }
        }
        foreach {n r} $out {
            set all 1
            foreach e $left { if {![dict exists $e $n]} { set all 0 } }
            if {!$all} { dict set out $n [list stale "$n only has a value in some branches of an if with markup. Set it before that if."] }
        }
        return $out
    }

    # An if that the browser decides again whenever the state changes. The server runs the lines of every branch,
    # the branch that shows first comes last, so that the browser has what each needs.
    proc _state_if {it conds envVar} {
        variable C
        upvar 1 $envVar env
        foreach {_ at branches raw} $it {}
        set n [llength $branches]
        set k [incr C(seq)]
        set maps [list]
        foreach c $conds { lappend maps [_use [free_names $c] $env $at] }
        set sets [list]
        foreach b $branches { foreach x [lindex $b 1] { if {[lindex $x 0] in {set mut}} { lappend sets [lindex $x [expr {[lindex $x 0] eq "set" ? 2 : 3}]] } } }
        set sets [lsort -unique $sets]
        set order "if"
        set idx 0
        foreach b $branches {
            if {[lindex $b 0] eq ""} { append order " {expr $idx}"; break }
            append order " [::lyn::flow::text [lindex $b 0]] {expr $idx} "
            incr idx
            append order [expr {[lindex $branches $idx 0] eq "" ? "else" : "elseif"}]
        }
        if {[lindex $branches end 0] ne ""} { append order " {expr -1}" }
        _piece $at "set _lynS$k \[::lyn::compiler::_rt_save {$sets}\]; foreach _lynK$k \[::lyn::compiler::_rt_order $n \[$order\]\] {"
        _piece $at "::lyn::compiler::_rt_restore \$_lynS$k"
        set nested $C(nested)
        set C(nested) 1
        set envs [list]
        set returned [list]
        set trees [list]
        set idx 0
        foreach b $branches {
            _piece [expr {[lindex $b 0] eq "" ? $at : [lindex $b 0 0]}] "if {\$_lynK$k == $idx} {"
            set e $env
            foreach {tree r} [_flow [lindex $b 1] e 1] {}
            # What a branch works out on the server is kept here, before another branch changes it
            dict for {name res} $e {
                if {[lindex $res 0] eq "srv" && (![dict exists $env $name] || [dict get $env $name] ne $res || $name in $sets)} {
                    if {$name in $sets && !$r} { dict set e $name [_capture $name [lindex $b 1 end 1]] }
                }
            }
            _piece "" "}"
            lappend envs $e
            lappend returned $r
            lappend trees $tree
            incr idx
        }
        _piece "" "}"
        set C(nested) $nested
        set out [expr {[lindex $branches end 0] eq "" ? [lindex $trees end] : [list]}]
        for {set j [expr {[llength $conds] - 1}]} {$j >= 0} {incr j -1} {
            set out [list [list if [lindex $conds $j] [lindex $maps $j] [lindex $trees $j] $out]]
        }
        set C(stateFlow) 1
        set hasElse [expr {[lindex $branches end 0] eq ""}]
        set env [_after $envs $returned $hasElse $env "" $at]
        return [list $out [expr {$hasElse && 0 ni $returned}]]
    }

    # An if that the server decides for good: its lines run as they are
    proc _server_if {it conds envVar inState} {
        variable C
        upvar 1 $envVar env
        foreach {_ at branches raw} $it {}
        set maps [list]
        set key "#if[incr C(seq)]"
        foreach c $conds { lappend maps [_use [free_names $c] $env $at] }
        set envs [list]
        set returned [list]
        set trees [list]
        set idx 0
        foreach b $branches {
            set condText [if {[lindex $b 0] eq ""} {} else {::lyn::flow::text [lindex $b 0]}]
            if {$idx == 0} {
                _piece $at "if $condText \u007b"
            } elseif {[lindex $b 0] eq ""} {
                _piece "" "\u007d else \u007b"
            } else {
                _piece "" "\u007d elseif $condText \u007b"
            }
            if {$conds eq ""} { _piece "" "::lyn::compiler::_rt_branch $key $idx" }
            set e $env
            foreach {tree r} [_flow [lindex $b 1] e $inState] {}
            lappend envs $e
            lappend returned $r
            lappend trees $tree
            incr idx
        }
        _piece "" "\u007d"
        if {$conds eq ""} {
            dict set C(caps) $key [list $at "" [list "an if that the server decides" ""]]
            set out [list [list srv $key $trees]]
        } else {
            set out [expr {[lindex $branches end 0] eq "" ? [lindex $trees end] : [list]}]
            for {set j [expr {[llength $conds] - 1}]} {$j >= 0} {incr j -1} {
                set out [list [list if [lindex $conds $j] [lindex $maps $j] [lindex $trees $j] $out]]
            }
        }
        set hasElse [expr {[lindex $branches end 0] eq ""}]
        # Variables that the server set in the branch it took have their value in Tcl
        set before $env
        set env [_after $envs $returned $hasElse $env "" $at]
        dict for {n r} $env {
            if {[lindex $r 0] ne "stale"} { continue }
            set onlyServer 1
            foreach e [concat $envs [expr {$hasElse ? [list] : [list $before]}]] ret $returned {
                if {$ret eq "1" || ![dict exists $e $n]} { continue }
                set x [dict get $e $n]
                if {[lindex $x 0] in {state stale} || ([lindex $x 0] eq "derived" && [lindex $C(dep) [lindex $x 1]] eq "state")} { set onlyServer 0 }
            }
            if {$onlyServer} { _assigned $n env }
        }
        return [list $out [expr {$hasElse && 0 ni $returned}]]
    }

    # The Tcl lines of a component as one script, each on the line it has in the file
    proc _script {pieces firstLine} {
        set out ""
        set line $firstLine
        foreach p $pieces {
            foreach {at text} $p {}
            set want [expr {$at eq "" ? $line : [lindex [::lyn::js::line_col $at] 0]}]
            if {$want > $line} { append out [string repeat "\n" [expr {$want - $line}]]; set line $want } else { append out " ; " }
            if {[string match "\u007d else*" $text]} { regsub { ; $} $out " " out }
            append out $text
            incr line [regexp -all "\n" $text]
        }
        return $out
    }

    # ------------------------------------------------------------------ browser code

    proc _resolve {name} {
        variable C
        set map [lindex $C(maps) $C(map)]
        return [expr {[dict exists $map $name] ? [dict get $map $name] : ""}]
    }

    proc _res_js {r} {
        variable C
        switch -- [lindex $r 0] {
            state { return "__s.[lindex $r 1]" }
            cap {
                set key [lindex $r 1]
                return [expr {[regexp {^\w+$} $key] ? "__s.$key" : "__s\[[_js_str $key]\]"}]
            }
            prop { return "__p.[lindex $r 1]" }
            derived { dict set C(needs) [lindex $r 1] 1; return "_d[lindex $r 1](__s,__p)" }
        }
        return undefined
    }

    proc _mark_at {at} { return [expr {$at eq "" ? "" : "\u0001$at\u0002"}] }

    proc _local {name} {
        variable C
        return [expr {$name in $C(locals)}]
    }

    proc _with_locals {names script} {
        variable C
        set saved $C(locals)
        lappend C(locals) {*}$names
        set rc [catch {uplevel 1 $script} res opts]
        set C(locals) $saved
        return -options $opts $res
    }

    proc _name_js {name at dollar} {
        variable C; variable browser_names; variable shared_names; variable helper_names; variable known
        if {[_local $name]} { return $name }
        set r [_resolve $name]
        if {$r ne ""} { return [_res_js $r] }
        if {[dict exists $C(fns) $name]} {
            return [expr {[dict exists $C(async) $name] ? "async " : ""}]\(...a)=>${name}(__s,__p,...a)
        }
        if {$dollar} { _unknown $name $at }
        if {$name in $browser_names} {
            if {$C(render) && $name ni $shared_names} {
                _fail $at "'$name' only exists in the browser: use it in a handler, not in markup"
            }
            return $name
        }
        if {$name in $helper_names} { return [_helper $name] }
        if {[dict exists $known functions $name]} { _fail $at "$name is a server function: call it, $name\(...)" }
        _unknown $name $at
    }

    proc _unknown {name at} {
        variable C; variable known
        set near ""
        set map [lindex $C(maps) $C(map)]
        foreach n [concat [dict keys $map] [dict keys $C(fns)] [dict keys [dict get $known functions]]] {
            if {[string tolower $n] eq [string tolower $name] || [string map {_ ""} [string tolower $n]] eq [string map {_ ""} [string tolower $name]]} { set near " (did you mean $n?)" }
        }
        _fail $at "Unknown variable '$name'$near"
    }

    proc _helper {name} {
        variable C
        switch -- $name {
            navigate { return window.__lyn.navigate }
            can { dict set C(meta) usesCan 1; return _can }
            fmt { dict set C(meta) usesFmt 1 }
            fmtMoney { dict set C(meta) usesFmtMoney 1 }
            fmtPhp { dict set C(meta) usesFmtPhp 1 }
            initials { dict set C(meta) usesInitials 1 }
            uploadFile { dict set C(meta) usesUpload 1; dict set C(meta) hasAwait 1 }
        }
        return $name
    }

    # A call of server function `name` from browser code
    proc _check_call {name args at} {
        variable C; variable known
        if {![dict exists $known functions $name]} {
            if {[dict exists $known words $name]} { dict set C(calls) $name 1; return }
            if {[dict exists $known components $name]} { _fail $at "$name is a component: write <$name />" }
            _fail $at "Unknown function '$name'"
        }
        set f [dict get $known functions $name]
        if {![dict get $f isServer]} {
            _fail $at "The browser can't call $name: write # @Server above it ([dict get $f file]:[dict get $f line])"
        }
        dict set C(calls) $name 1
        if {$args ne "" && [dict exists $f params]} {
            set params [dict get $f params]
            set given [lindex $args 0]
            if {[lindex $args 1]} { return }
            set need 0
            foreach p $params { if {![dict get $p optional]} { incr need } }
            if {$given > [llength $params]} { _fail $at "$name takes [llength $params] argument[expr {[llength $params] == 1 ? "" : "s"}], not $given" }
            if {$given < $need} { _fail $at "$name needs the argument '[dict get [lindex $params $given] name]'" }
        }
    }

    proc _emit_args {list} {
        set out [list]
        foreach a $list { lappend out [_emit $a] }
        return [join $out ,]
    }

    proc _emit_call {e} {
        variable C; variable browser_names; variable helper_names; variable known
        foreach {_ at callee args opt} $e {}
        set callee [::lyn::js::strip $callee]
        if {[lindex $callee 0] eq "id"} {
            set name [lindex $callee 2]
            set nameAt [lindex $callee 1]
            if {$name eq "Page::path"} {
                dict set C(meta) usesNav 1
                return "(window.location.pathname||\"/\")"
            }
            if {![_local $name]} {
                set r [_resolve $name]
                if {$r eq "" && [dict exists $C(fns) $name]} {
                    set js "${name}([join [concat __s __p [expr {[llength $args] ? [list [_emit_args $args]] : [list]}]] ,])"
                    if {[dict exists $C(async) $name]} {
                        if {$C(render)} { _fail $nameAt "$name calls the server, so markup can't use it: call it in a handler and keep the answer in state" }
                        dict set C(meta) hasAwait 1
                        return "(await $js)"
                    }
                    return $js
                }
                if {[lindex $r 0] eq "prop" && [regexp {^on[A-Z]} $name]} {
                    if {[llength $args] > 1} { _fail $nameAt "$name gets one argument: give it an object" }
                    return "__p.$name[expr {$opt ? "?." : ""}]([join [concat __s __p [expr {[llength $args] ? [list [_emit_args $args]] : [list]}]] ,])"
                }
                if {$r eq "" && [string first :: $name] >= 0} {
                    set tail [namespace tail $name]
                    if {[dict exists $known qualified [string trimleft $name :]]} { set name $tail } else { _fail $nameAt "Unknown function '$name'" }
                }
                if {$r eq "" && ![lindex $callee 3] && $name ni $browser_names && $name ni $helper_names} {
                    set spread 0
                    foreach a $args { if {[lindex $a 0] eq "spread"} { set spread 1 } }
                    _check_call $name [list [llength $args] $spread] $nameAt
                    if {$C(render)} { _fail $nameAt "Markup can't call the server function $name: call it in a handler, or above the return, and show the result" }
                    dict set C(meta) hasAwait 1
                    return "(await window.__lyn.callServer(\"$name\",\[[_emit_args $args]\]))"
                }
                if {$r eq "" && $name in {eval Function}} { _fail $nameAt "Security error (H-25): $name is forbidden in JSX expressions" }
                if {$r eq "" && $name eq "uploadFile"} {
                    if {$C(render)} { _fail $nameAt "uploadFile works in a handler, not in markup" }
                    _helper $name
                    return "(await uploadFile([_emit_args $args]))"
                }
            }
        }
        # (as it is written: a function that is called at once needs its parentheses)
        return "[_emit [lindex $e 2]][expr {$opt ? "?." : ""}]([_emit_args $args])"
    }

    proc _pattern_js {p} {
        switch -- [lindex $p 0] {
            id { return [lindex $p 2] }
            objpat {
                set out [list]
                foreach it [lindex $p 2] {
                    foreach {key t def} $it {}
                    lappend out "[_key_js $key]:[_pattern_js $t][expr {$def eq "" ? "" : "=[_emit $def]"}]"
                }
                if {[lindex $p 3] ne ""} { lappend out "...[_pattern_js [lindex $p 3]]" }
                return "\u007b[join $out ,]\u007d"
            }
            arrpat {
                set out [list]
                foreach it [lindex $p 2] {
                    foreach {t def} $it {}
                    lappend out [expr {$t eq "" ? "" : "[_pattern_js $t][expr {$def eq "" ? "" : "=[_emit $def]"}]"}]
                }
                if {[lindex $p 3] ne ""} { lappend out "...[_pattern_js [lindex $p 3]]" }
                return "\[[join $out ,]\]"
            }
        }
    }

    proc _key_js {k} { return [if {[regexp {^[A-Za-z_][A-Za-z0-9_]*$} $k]} {set k} else {_js_str $k}] }

    proc _params_js {params} {
        set out [list]
        foreach p $params {
            foreach {t def rest} $p {}
            lappend out "[expr {$rest ? "..." : ""}][_pattern_js $t][expr {$def eq "" ? "" : "=[_emit $def]"}]"
        }
        return [join $out ,]
    }

    proc _param_names {params} {
        set out [list]
        foreach p $params { lappend out {*}[::lyn::js::pattern_names [lindex $p 0]] }
        return $out
    }

    # {code isAsync} of a function's parameters and body, with its own idea of whether it waits for something
    # The names that a function brings along itself: `arguments`, and its own when it has one
    proc _own_names {e} { return [expr {[lindex $e 6] eq "function" ? [concat arguments [lindex $e 7]] : [list]}] }

    proc _emit_function {params body isExpr async {first ""} {own {}}} {
        variable C
        set savedAwait [dict get $C(meta) hasAwait]
        dict set C(meta) hasAwait 0
        incr C(cond)
        _with_locals [concat $own [_param_names $params]] {
            set ps [_params_js $params]
            if {$isExpr} {
                set js [_emit $body]
                if {[lindex $body 0] eq "obj"} { set js "($js)" }
            } else {
                set js "\u007b[_emit_block $body]\u007d"
            }
        }
        incr C(cond) -1
        set waits [expr {$async || [dict get $C(meta) hasAwait]}]
        dict set C(meta) hasAwait $savedAwait
        if {$waits && $C(render)} { _fail $C(at) "Markup can't wait for the server: call the function in a handler and keep the answer in state" }
        return [list "([join [concat $first [expr {$ps eq "" ? [list] : [list $ps]}]] ,])" $js $waits]
    }

    proc _emit {e} {
        variable C
        set at [lindex $e 1]
        switch -- [lindex $e 0] {
            id { return [_name_js [lindex $e 2] $at [lindex $e 3]] }
            res { return [_res_js [lindex $e 2]] }
            str { return [_js_str [lindex $e 2]] }
            num { return [lindex $e 2] }
            this { return this }
            undef { return undefined }
            regex { return "/[lindex $e 2]/[lindex $e 3]" }
            paren { return "([_emit [lindex $e 2]])" }
            chain { return [_emit [lindex $e 2]] }
            spread { return "...[_emit [lindex $e 2]]" }
            await { dict set C(meta) hasAwait 1; return "(await [_emit [lindex $e 2]])" }
            tpl {
                set out "`[_template_js [lindex $e 2 0]]"
                foreach x [lindex $e 3] s [lrange [lindex $e 2] 1 end] { append out "\$\u007b[_emit $x]\u007d[_template_js $s]" }
                return "$out`"
            }
            arr { return "\[[_emit_args [lindex $e 2]]\]" }
            seq { return [_emit_args [lindex $e 2]] }
            obj {
                set out [list]
                foreach p [lindex $e 2] {
                    switch -- [lindex $p 0] {
                        kv { lappend out "[_key_js [lindex $p 1]]:[_emit [lindex $p 2]]" }
                        computed { lappend out "\[[_emit [lindex $p 1]]\]:[_emit [lindex $p 2]]" }
                        spread { lappend out "...[_emit [lindex $p 1]]" }
                    }
                }
                return "\u007b[join $out ,]\u007d"
            }
            mem {
                set name [lindex $e 3]
                if {$name in {innerHTML outerHTML insertAdjacentHTML srcdoc constructor __proto__}} {
                    _fail $at "Security error (H-25): '$name' is forbidden in browser code"
                }
                return "[_emit [lindex $e 2]][expr {[lindex $e 4] ? "?." : "."}]$name"
            }
            idx { return "[_emit [lindex $e 2]][expr {[lindex $e 4] ? "?." : ""}]\[[_emit [lindex $e 3]]\]" }
            call { return [_emit_call $e] }
            new {
                return "new [_emit [lindex $e 2]]([_emit_args [lindex $e 3]])"
            }
            un {
                set op [lindex $e 2]
                set js [_emit [lindex $e 3]]
                # - -x isn't --x
                return "$op[expr {[string is alpha $op] || $op eq [string index $js 0] ? " " : ""}]$js"
            }
            pre { _assignable [lindex $e 3]; return "[lindex $e 2][_emit [lindex $e 3]]" }
            post { _assignable [lindex $e 3]; return "[_emit [lindex $e 3]][lindex $e 2]" }
            bin { return "[_emit [lindex $e 3]] [lindex $e 2] [_emit [lindex $e 4]]" }
            log {
                set a [_emit [lindex $e 3]]
                incr C(cond)
                set b [_emit [lindex $e 4]]
                incr C(cond) -1
                return "$a [lindex $e 2] $b"
            }
            cond {
                set c [_emit [lindex $e 2]]
                incr C(cond)
                set a [_emit [lindex $e 3]]
                set b [_emit [lindex $e 4]]
                incr C(cond) -1
                return "$c ? $a : $b"
            }
            assign {
                _assignable [lindex $e 3]
                return "[_emit [lindex $e 3]][lindex $e 2][_emit [lindex $e 4]]"
            }
            fn {
                set C(at) $at
                foreach {ps js waits} [_emit_function [lindex $e 2] [lindex $e 3] [lindex $e 4] [lindex $e 5] "" [_own_names $e]] {}
                set async [expr {$waits ? "async " : ""}]
                # (one written with `function`, or in an object, has its own `this`)
                if {[lindex $e 6] eq "function"} { return "${async}function [lindex $e 7]$ps$js" }
                return "$async$ps=>$js"
            }
            jsx { return [_emit_node [lindex $e 2]] }
            tcl { return [_emit_tcl $e] }
        }
        error "emit '[lindex $e 0]'"
    }

    proc _template_js {s} {
        set s [string range [_js_str $s] 1 end-1]
        return [string map {\\\" \" ` \\` \$ \\\$} $s]
    }

    # The functions behind these operators are in runtime/dist/tclops.js
    variable tcl_js [dict create == eqn != nen < lt > gt <= le >= ge eq eqs ne nes in isin ni notin + add - sub * mul / div fdiv fdiv % mod \
        ** pow & band | bor ^ bxor << shl >> shr cat cat]

    proc _emit_tcl {e} {
        variable C; variable tcl_js
        foreach {_ at op args} $e {}
        switch -- $op {
            cond {
                return "(__lynT.b([_emit [lindex $args 0]])?[_emit [lindex $args 1]]:[_emit [lindex $args 2]])"
            }
            && { return "(__lynT.b([_emit [lindex $args 0]])&&__lynT.b([_emit [lindex $args 1]])?1:0)" }
            || { return "(__lynT.b([_emit [lindex $args 0]])||__lynT.b([_emit [lindex $args 1]])?1:0)" }
            jnull { return null }
        }
        set name [expr {[dict exists $tcl_js $op] ? [dict get $tcl_js $op] : $op}]
        return "__lynT.${name}([_emit_args $args])"
    }

    proc _assignable {target} {
        variable C
        set target [::lyn::js::strip $target]
        set root $target
        while {[lindex $root 0] in {mem idx paren chain}} { set root [lindex $root 2] }
        if {[lindex $root 0] ne "id"} { return }
        set name [lindex $root 2]
        if {[_local $name]} { return }
        set r [_resolve $name]
        if {$C(render) && $r ne ""} { _fail [lindex $root 1] "Markup can't change $name: change it in a handler" }
        if {[lindex $target 0] ne "id"} { return }
        if {[lindex $r 0] eq "state"} { return }
        if {$r eq ""} { _name_js $name [lindex $root 1] [lindex $root 3] }
        set what [switch -- [lindex $r 0] { prop { format "comes from outside" } derived { format "is worked out from other values" } default { format "has its value from the server" } }]
        _fail [lindex $root 1] "$name can't be changed: it $what. Keep what changes in \[state ...\]."
    }

    proc _emit_block {stmts} {
        _with_locals [_declared $stmts] {
            set out ""
            foreach st $stmts { append out [_emit_statement $st] }
            set out
        }
    }

    proc _emit_statement {st} {
        variable C
        set at [lindex $st 1]
        set m [_mark_at $at]
        switch -- [lindex $st 0] {
            expr {
                set js [_emit [lindex $st 2]]
                if {[string index $js 0] eq "\u007b" || [string match "function*" $js]} { set js "($js)" }
                return "$m$js;"
            }
            var {
                set out [list]
                foreach d [lindex $st 3] { lappend out "[_pattern_js [lindex $d 0]][expr {[lindex $d 1] eq "" ? "" : "=[_emit [lindex $d 1]]"}]" }
                return "$m[lindex $st 2] [join $out ,];"
            }
            return { return "${m}return[expr {[lindex $st 2] eq "" ? "" : " [_emit [lindex $st 2]]"}];" }
            throw { return "${m}throw [_emit [lindex $st 2]];" }
            break - continue { return "$m[lindex $st 0];" }
            empty { return ";" }
            block { return "\u007b[_emit_block [lindex $st 2]]\u007d" }
            if {
                set out "${m}if([_emit [lindex $st 2]])"
                incr C(cond)
                append out "\u007b[_emit_block [list [lindex $st 3]]]\u007d"
                if {[lindex $st 4] ne ""} { append out "else\u007b[_emit_block [list [lindex $st 4]]]\u007d" }
                incr C(cond) -1
                return $out
            }
            while { return "${m}while([_emit [lindex $st 2]])\u007b[_emit_block [list [lindex $st 3]]]\u007d" }
            dowhile { return "${m}do\u007b[_emit_block [list [lindex $st 2]]]\u007dwhile([_emit [lindex $st 3]]);" }
            for {
                foreach {_ _ init test step body} $st {}
                set names [expr {[lindex $init 0] eq "var" ? [_declared [list $init]] : [list]}]
                return [_with_locals $names {
                    set a [expr {$init eq "" ? ";" : [_emit_statement $init]}]
                    set b [expr {$test eq "" ? "" : [_emit $test]}]
                    set c [expr {$step eq "" ? "" : [_emit $step]}]
                    set d "${m}for($a$b;$c)\u007b[_emit_block [list $body]]\u007d"
                }]
            }
            forof - forin {
                foreach {type _ kind p e body} $st {}
                set list [_emit $e]
                return [_with_locals [::lyn::js::pattern_names $p] {
                    set d "${m}for($kind [_pattern_js $p] [expr {$type eq "forof" ? "of" : "in"}] $list)\u007b[_emit_block [list $body]]\u007d"
                }]
            }
            try {
                foreach {_ _ body hasCatch param handler hasFinal final} $st {}
                set out "${m}try\u007b[_emit_block $body]\u007d"
                if {$hasCatch} {
                    append out [_with_locals [expr {$param eq "" ? [list] : [::lyn::js::pattern_names $param]}] {
                        set d "catch[expr {$param eq "" ? "" : "([_pattern_js $param])"}]\u007b[_emit_block $handler]\u007d"
                    }]
                }
                if {$hasFinal} { append out "finally\u007b[_emit_block $final]\u007d" }
                return $out
            }
            switch {
                set out "${m}switch([_emit [lindex $st 2]])\u007b"
                set all [list]
                foreach c [lindex $st 3] { lappend all {*}[lindex $c 1] }
                append out [_with_locals [_declared $all] {
                    set d ""
                    foreach c [lindex $st 3] {
                        append d [expr {[lindex $c 0] eq "" ? "default:" : "case [_emit [lindex $c 0]]:"}]
                        foreach x [lindex $c 1] { append d [_emit_statement $x] }
                    }
                    set d
                }]
                return "$out\u007d"
            }
            func {
                foreach {ps js waits} [_emit_function [lindex $st 3] [lindex $st 4] 0 [lindex $st 5] "" arguments] {}
                return "$m[expr {$waits ? "async " : ""}]function [lindex $st 2]$ps$js"
            }
        }
        error "statement '[lindex $st 0]'"
    }

    # A handler, called with the state, the props and the event
    proc _emit_handler {e} {
        variable C
        set e [::lyn::js::strip $e]
        set saved [list $C(render) $C(meta)]
        set C(render) 0
        set rc [catch {
            switch -- [lindex $e 0] {
                fn {
                    foreach {ps js waits} [_emit_function [lindex $e 2] [lindex $e 3] 0 [lindex $e 5] {__s __p}] {}
                }
                id {
                    set name [lindex $e 2]
                    if {![_local $name]} {
                        if {[_resolve $name] eq "" && [dict exists $C(fns) $name]} {
                            return -code 10 "(__s,__p,e)=>${name}(__s,__p,e)"
                        }
                        if {[lindex [_resolve $name] 0] eq "prop"} { return -code 10 "__p.$name" }
                        if {$name in {null undefined}} { return -code 10 null }
                    }
                    return -code 10 "(__s,__p,e)=>[_emit $e](e)"
                }
                cond { return -code 10 "[_emit [lindex $e 2]]?[_emit_handler [lindex $e 3]]:[_emit_handler [lindex $e 4]]" }
                default {
                    # A statement: onClick={$open = !$open}
                    set body [list [list expr [lindex $e 1] $e]]
                    set params [list [list [list id [lindex $e 1] e] "" 0]]
                    foreach {ps js waits} [_emit_function $params $body 0 0 {__s __p}] {}
                }
            }
            set js
        } res opts]
        foreach {C(render) meta} $saved {}
        dict set C(meta) hasAwait [dict get $meta hasAwait]
        if {$rc == 2} { return $res }
        if {$rc} { return -options $opts $res }
        return "[expr {$waits ? "async " : ""}]$ps=>$res"
    }

    # An arrow function whose body is an expression: the handler gives back nothing, as a statement would
    proc _is_handler {name} { return [regexp {^on[A-Za-z]} $name] }

    proc _handler_js {a} {
        set e [::lyn::js::strip [dict get $a js]]
        if {[lindex $e 0] eq "fn" && [lindex $e 4]} {
            lset e 3 [list [list expr [lindex $e 3 1] [lindex $e 3]]]
            lset e 4 0
        }
        return [_emit_handler $e]
    }

    proc _attr_js {a} {
        switch -- [dict get $a kind] {
            bool { return true }
            string { return [_js_str [_decode_jsx_text [dict get $a value]]] }
        }
        return [_emit [dict get $a js]]
    }

    proc _emit_children {node} {
        set out [list]
        foreach ch [dict get $node children] { lappend out [_emit_node $ch] }
        return $out
    }

    proc _emit_node {node} {
        variable C
        set kind [dict get $node kind]
        if {$kind eq "text"} { return [_js_str [_decode_jsx_text [dict get $node value]]] }
        if {$kind eq "expr"} { return "([_emit [dict get $node js]])" }
        if {$kind eq "fragment"} { return "__pe.frag([join [_emit_children $node] ,])" }
        set tag [dict get $node tag]
        set m [_mark_at [dict get $node pos]]
        set guard ""
        foreach a [dict get $node attrs] {
            if {[dict get $a name] eq "permission"} {
                dict set C(meta) usesCan 1
                set guard [_attr_js $a]
            }
        }
        if {$guard ne ""} { incr C(cond) }
        if {[regexp {^[A-Z]} $tag]} {
            set js [_emit_component $node]
        } else {
            set pairs [list]
            foreach a [dict get $node attrs] {
                set name [dict get $a name]
                if {$name eq "permission"} { continue }
                if {[dict get $a kind] eq "expr" && [_is_handler $name]} {
                    lappend pairs "[_js_str $name]:[_handler_js $a]"
                } else {
                    lappend pairs "[_js_str $name]:[_attr_js $a]"
                }
            }
            set js "__pe.h([join [concat [list [_js_str $tag] [expr {[llength $pairs] ? "\u007b[join $pairs ,]\u007d" : "null"}]] [_emit_children $node]] ,])"
        }
        if {$guard ne ""} {
            incr C(cond) -1
            return "${m}(_can($guard)?$js:null)"
        }
        return "$m$js"
    }

    proc _emit_component {node} {
        variable C; variable known
        set tag [dict get $node tag]
        set at [dict get $node pos]
        set info [_component_info $tag $at]
        if {![dict exists $info items]} { _fail $at "<$tag /> isn't from a .lynt file, so the browser can't show it again: put it outside the markup that changes" }
        set pairs [list]
        set key ""
        set changing 0
        foreach a [dict get $node attrs] {
            set name [dict get $a name]
            if {$name eq "permission"} { continue }
            if {$name eq "key"} { set key [_attr_js $a]; continue }
            if {[dict get $a kind] eq "expr" && [regexp {^on[A-Z]} $name]} {
                lappend pairs "$name:[_handler_js $a]"
                continue
            }
            if {[dict get $a kind] eq "expr"} {
                foreach n [dict keys [free_names [dict get $a js]]] {
                    if {[_local $n] || [_depends $n [lindex $C(maps) $C(map)]] ne ""} { set changing 1 }
                }
            }
            lappend pairs "$name:[_attr_js [_typed_attr $a $info]]"
        }
        _check_props $node $info
        dict set C(deps) $tag 1
        if {[dict get $info live] && $C(inBlock)} {
            _fail $at "<$tag /> follows live data, so it has to stand on its own: use it on a page or in a component without state"
        }
        set why [dict get $info serverOnly]
        if {$why ne "" && $C(inBlock) && ($C(cond) > 0 || $changing)} {
            _fail $at "The browser can't make a new <$tag /> here, because it starts with $why, which only the server has. Put it where it always shows, or give it the value as a prop."
        }
        set children undefined
        if {[llength [dict get $node children]] > 0} { set children "__pe.frag([join [_emit_children $node] ,])" }
        return "__pe.c(__lynC.$tag,\u007b[join $pairs ,]\u007d,$children[expr {$key eq "" ? "" : ",$key"}])"
    }

    # n="5" for a parameter n:int is the number 5
    proc _typed_attr {a info} {
        if {[dict get $a kind] ne "string"} { return $a }
        foreach p [dict get $info params] {
            if {[dict get $p name] ne [dict get $a name] || [dict get $p type] in {any string}} { continue }
            set v [_to_jval [dict get $a value]]
            if {[::lyn::json::jtype $v] ne "string"} {
                dict set a kind expr
                dict set a js [_literal [list str [dict get $a pos] [dict get $a value]]]
            }
        }
        return $a
    }

    proc _check_props {node info} {
        set tag [dict get $node tag]
        set given [list]
        foreach a [dict get $node attrs] {
            set name [dict get $a name]
            if {$name in {key permission}} { continue }
            lappend given $name
            set ok 0
            foreach p [dict get $info params] { if {[dict get $p name] eq $name} { set ok 1 } }
            if {!$ok} {
                set names [list]
                foreach p [dict get $info params] { lappend names [dict get $p name] }
                _fail [dict get $a pos] "<$tag /> has no prop '$name'[expr {[llength $names] ? " (it has [join $names {, }])" : ""}]"
            }
        }
        foreach p [dict get $info params] {
            set name [dict get $p name]
            if {$name eq "children"} { if {[dict get $p optional] || [llength [dict get $node children]] > 0} { continue } }
            if {![dict get $p optional] && $name ni $given} { _fail [dict get $node pos] "<$tag /> needs the prop '$name'" }
        }
        if {[llength [dict get $node children]] > 0} {
            foreach p [dict get $info params] { if {[dict get $p name] eq "children"} { return } }
            _fail [dict get $node pos] "<$tag> shows no children: give it a parameter named children"
        }
    }

    proc _component_info {tag at} {
        variable known
        if {[dict exists $known components $tag]} { return [dict get $known components $tag] }
        set near ""
        foreach n [dict keys [dict get $known components]] { if {[string tolower $n] eq [string tolower $tag]} { set near " (did you mean <$n />?)" } }
        _fail $at "Unknown component <$tag />$near"
    }

    # The body of the function that gives a component's markup
    proc _emit_tree {tree {withCond 0}} {
        variable C
        set out ""
        foreach it $tree {
            switch -- [lindex $it 0] {
                mark { set C(map) [lindex $it 2]; append out "return [_emit_node [lindex $it 1]];"; return $out }
                value { set C(map) [lindex $it 2]; append out "return [_emit [lindex $it 1]];"; return $out }
                none { append out "return null;"; return $out }
                if {
                    foreach {_ cond map then else} $it {}
                    set C(map) $map
                    append out "if(__lynT.b([_emit $cond]))\u007b[_emit_tree $then]\u007d"
                    if {[llength $else] > 0} { append out "else\u007b[_emit_tree $else]\u007d" }
                }
                srv {
                    set k 0
                    foreach b [lindex $it 2] {
                        if {[llength $b] > 0} { append out "if(__s\[[_js_str [lindex $it 1]]\]===$k)\u007b[_emit_tree $b]\u007d" }
                        incr k
                    }
                }
            }
        }
        return $out
    }

    # ------------------------------------------------------------------ one component

    proc _leaves {tree} {
        set out [list]
        foreach it $tree {
            switch -- [lindex $it 0] {
                mark - value { lappend out $it }
                if { lappend out {*}[_leaves [lindex $it 3]] {*}[_leaves [lindex $it 4]] }
                srv { foreach b [lindex $it 2] { lappend out {*}[_leaves $b] } }
            }
        }
        return $out
    }

    # Goes over markup: the components it uses, handlers, and where {$children} stands
    proc _survey {node {deep 0}} {
        variable C
        switch -- [dict get $node kind] {
            expr { _survey_tree [dict get $node js] 1 }
            fragment { foreach ch [dict get $node children] { _survey $ch $deep } }
            element {
                set tag [dict get $node tag]
                set isComponent [regexp {^[A-Z]} $tag]
                set passes 0
                foreach a [dict get $node attrs] {
                    if {[dict get $a kind] ne "expr"} { continue }
                    if {[_is_handler [dict get $a name]]} {
                        set C(handlers) 1
                        set passes 1
                        _survey_tree [dict get $a js] 2
                    } else {
                        if {$isComponent && [lindex [::lyn::js::strip [dict get $a js]] 0] eq "fn"} { set passes 1 }
                        _survey_tree [dict get $a js] 1
                    }
                }
                if {$isComponent} {
                    lappend C(uses) [list $tag [dict get $node pos] $passes [expr {[llength [dict get $node children]] > 0}] $node]
                }
                foreach ch [dict get $node children] { _survey $ch $deep }
            }
        }
    }

    # depth 1: directly in braces; 2 and more: inside something larger
    proc _survey_tree {e depth} {
        variable C
        set e [::lyn::js::strip $e]
        if {[lindex $e 0] eq "id" && [lindex $e 2] eq "children"} {
            if {$depth == 1} { set C(childrenPlain) 1 } else { set C(childrenInside) 1 }
            return
        }
        _walk $e
    }

    proc _walk {e} {
        variable C
        switch -- [lindex $e 0] {
            id { if {[lindex $e 2] eq "children"} { set C(childrenInside) 1 }; if {[lindex $e 2] eq "Page::path"} { set C(usesPath) 1 } }
            jsx { set C(nestedMarkup) 1; _survey [lindex $e 2] 1 }
            str - num - regex {}
            default { foreach x [lrange $e 2 end] { _walk_any $x } }
        }
    }

    # Trees hold lists of trees: go into whatever looks like one
    proc _walk_any {x} {
        if {[catch {llength $x} n] || $n == 0} { return }
        set t [lindex $x 0]
        if {$n >= 2 && [string is integer -strict [lindex $x 1]] && [regexp {^[a-z]+$} $t]} { _walk $x; return }
        if {$n > 1 || [llength $t] > 1} { foreach y $x { if {$y ne $x} { _walk_any $y } } }
    }

    # First pass over a component: everything that doesn't depend on other components
    proc analyze {entry parsed} {
        variable C; variable empty_meta
        array unset C
        array set C [list maps [list {}] derived [list] dep [list] caps [dict create] init [list] context [dict create] live 0 \
            seq 0 pieces [list] quiet 0 nested 0 stateFlow 0 fns [dict create] fnNames [list] calls [dict create] exprs [dict create] \
            uses [list] handlers 0 childrenPlain 0 childrenInside 0 usesPath 0 nestedMarkup 0 times [dict create]]
        set items [dict get $entry items]
        set env [dict create]
        foreach p [dict get $entry params] { dict set env [dict get $p name] [list prop [dict get $p name]] }

        set pages [list]
        set names [dict create]
        foreach it $items {
            if {[lindex $it 0] eq "fn"} {
                foreach {_ at name params body} $it {}
                if {[dict exists $C(fns) $name]} { _fail $at "fn $name is declared twice" }
                dict set C(fns) $name [dict create params $params body $body at $at map 0]
                _free_block $body $params names
            } elseif {[lindex $it 0] eq "page"} {
                lappend pages [lrange $it 2 3]
                _free [lindex $it 3] [list] names
            }
        }
        foreach n [dict keys $names] { if {![dict exists $C(fns) $n]} { lappend C(fnNames) $n } }
        _count_sets $items

        set start $env
        foreach {tree returns} [_flow $items env 0] {}
        if {!$returns} { _leave $env "" 0 }
        dict for {n f} $C(fns) {
            if {[dict exists $env $n]} { _fail [dict get $f at] "fn $n has the name of a variable: give one of them another name" }
        }
        # Functions may use what is declared below them
        set final [dict create]
        dict for {n r} $env {
            if {[lindex $r 0] eq "srv"} { if {$n in $C(fnNames)} { dict set final $n [list cap $n] }; continue }
            if {[lindex $r 0] eq "stale"} {
                if {$n in $C(fnNames)} { _fail [dict get $names $n] [lindex $r 1] }
                continue
            }
            dict set final $n $r
        }
        set finalMap [_map_id $final]
        foreach n [dict keys $C(fns)] { dict set C(fns) $n map $finalMap }

        foreach leaf [_leaves $tree] {
            if {[lindex $leaf 0] eq "mark"} {
                _survey [lindex $leaf 1]
            } elseif {[lindex $leaf 1 0] eq "id" && [lindex $leaf 1 2] eq "children"} {
                set C(childrenInside) 1
            }
        }
        foreach {e _} [concat {*}$C(derived)] { _walk $e }
        dict for {n f} $C(fns) { foreach st [dict get $f body] { _walk $st } }
        foreach p $pages { _walk [lindex $p 1] }

        set live $C(live)
        set states [dict create]
        foreach i $C(init) { dict set states [lindex $i 0] 1 }
        set base [expr {[dict size $states] > 0 || [dict size $C(fns)] > 0 || [llength $pages] > 0 || $C(handlers) || $C(usesPath)}]
        set why ""
        foreach i $C(init) { if {[lindex $i 1 0] eq "no" && !$live && $why eq ""} { set why [lindex $i 1 1] } }
        dict for {key c} $C(caps) { if {$why eq ""} { set why [expr {[llength $c] > 2 ? [lindex $c 2 0] : "\$[lindex $c 1]"}] } }

        return [dict create name [dict get $entry name] ns [dict get $entry ns] file [dict get $entry file] line [dict get $entry line] \
            lineStarts [dict get $parsed lineStarts] params [dict get $entry params] attrs [dict get $entry attrs] pos [dict get $entry pos] \
            items 1 tree $tree maps $C(maps) derived $C(derived) dep $C(dep) caps $C(caps) init $C(init) context $C(context) live $live \
            fns $C(fns) pages $pages finalMap $finalMap calls $C(calls) uses $C(uses) base $base stateFlow $C(stateFlow) \
            childrenPlain $C(childrenPlain) childrenInside $C(childrenInside) nestedMarkup $C(nestedMarkup) \
            script [_script $C(pieces) [lindex [::lyn::js::line_col [dict get $entry bodyAt]] 0]] \
            bodyLine [lindex [::lyn::js::line_col [dict get $entry bodyAt]] 0] \
            stateNames [dict keys $states] serverOnly $why isInteractive $base deps [dict create]]
    }

    proc _count_sets {items} {
        variable C
        foreach it $items {
            switch -- [lindex $it 0] {
                set { dict incr C(times) [lindex $it 2] }
                mut { dict incr C(times) [lindex $it 3] }
                decl { dict incr C(times) [lindex $it 2] }
                cmd { foreach n [_may_set [lindex $it end]] { dict incr C(times) $n } }
                if { foreach b [lindex $it 2] { _count_sets [lindex $b 1] } }
            }
        }
    }

    # Whether a component's {$children} can only be shown by the component that writes the tag
    proc _needs_owner {info} {
        return [expr {[dict get $info childrenInside] || ([dict get $info childrenPlain] && [dict get $info stateFlow])}]
    }

    # Second pass: browser code
    proc emit_component {info} {
        variable C; variable empty_meta
        array unset C
        array set C [list maps [dict get $info maps] dep [dict get $info dep] derived [dict get $info derived] fns [dict get $info fns] async [dict create] meta $empty_meta \
            locals [list] map 0 render 1 cond 0 inBlock 0 at 0 calls [dict get $info calls] deps [dict create] needs [dict create]]
        set name [dict get $info name]
        set tree [dict get $info tree]

        # Functions that wait for the server, and the functions that call those
        while {1} {
            set before $C(async)
            set compiled [dict create]
            dict for {fn f} $C(fns) {
                set C(map) [dict get $f map]
                set C(render) 0
                set C(at) [dict get $f at]
                set params [list]
                foreach p [dict get $f params] { lappend params [list [list id 0 $p] "" 0] }
                foreach {ps js waits} [_emit_function $params [dict get $f body] 0 0 {__s __p}] {}
                if {$waits} { dict set C(async) $fn 1 }
                dict set compiled $fn "[_mark_at [dict get $f at]][expr {$waits ? "async " : ""}]function $fn$ps$js\n"
            }
            if {$C(async) eq $before} { break }
        }
        set C(render) 1

        set hasTags [expr {[llength [dict get $info uses]] > 0}]
        set leaves [_leaves $tree]
        set owner [_needs_owner $info]
        set single [expr {[llength $leaves] == 1 && [lindex $tree 0 0] eq "mark"}]
        set parts [list]
        if {[dict size [dict get $info context]] > 0} {
            set pairs [list]
            dict for {k v} [dict get $info context] { lappend pairs "$k:[_js_str $v]" }
            lappend parts "context:\u007b[join $pairs ,]\u007d"
        }
        if {[dict get $info live]} { lappend parts "live:true" }

        set interactive [dict get $info isInteractive]
        if {!$interactive} {
            set mode static
        } elseif {[dict get $info childrenPlain] && !$owner} {
            set mode layout
        } elseif {$single && !$hasTags && !$owner && ![dict get $info nestedMarkup] && ![_branching [lindex $tree 0 1]] && [dict size $C(fns)] == 0 && ![dict get $info live] && [llength [dict get $info pages]] == 0} {
            set mode simple
        } else {
            set mode block
        }
        # Everything is checked, also what stays on the server
        set C(cond) [expr {$single ? 0 : 1}]
        set C(inBlock) [expr {$mode eq "block" || [dict get $info composed]}]
        set whole [_emit_tree $tree]
        set C(cond) 0
        if {$mode in {layout static} && ![dict get $info composed]} { set C(deps) [dict create] }
        set C(inBlock) 1
        set render "(__s,__p)=>"
        if {$single} {
            regexp {^return (.*);$} $whole -> one
            append render "($one)"
        } else {
            append render "\u007b$whole\u007d"
        }
        set pageItems [list]
        foreach p [dict get $info pages] {
            set C(map) [dict get $info finalMap]
            lappend pageItems "\u007bkind:[_js_str [lindex $p 0]],fn:(__s,__p)=>([_emit [lindex $p 1]])\u007d"
        }
        set outTree $tree
        set C(n,el) 0; set C(n,slot) 0; set C(n,block) 0
        set C(events) [list]; set C(texts) [list]; set C(attrs) [list]; set C(blocks) [list]
        if {$mode in {layout simple}} {
            set outTree [_number_tree $tree $mode]
        } elseif {$mode eq "block"} {
            lappend C(blocks) "0:$render"
        }
        set composed [dict get $info composed]
        if {[dict get $C(meta) usesNav] || [dict get $info navInside]} { lappend parts "nav:true" }
        if {[llength $pageItems] > 0} { lappend parts "page:\[[join $pageItems ,]\]" }
        if {[llength $C(events)] > 0} { lappend parts "events:\[[join $C(events) ,]\]" }
        if {[llength $C(texts)] > 0} { lappend parts "texts:\u007b[join $C(texts) ,]\u007d" }
        if {[llength $C(attrs)] > 0} { lappend parts "attrs:\[[join $C(attrs) ,]\]" }
        if {[llength $C(blocks)] > 0} { lappend parts "blocks:\u007b[join $C(blocks) ,]\u007d" }

        set defJs ""
        set regJs ""
        if {$interactive} { set regJs "window.__lyn&&window.__lyn.register([_js_str $name],\u007b[join $parts ,]\u007d);" }
        set stateful [expr {[llength [dict get $info init]] > 0 || [dict size [dict get $info caps]] > 0}]
        if {$composed} {
            set def [list "name:[_js_str $name]" "render:$render"]
            if {$stateful} { lappend def "init:[_init_js $info]" }
            set defaults [list]
            foreach p [dict get $info params] {
                if {[dict get $p optional] && [dict get $p name] ne "children"} {
                    lappend defaults "[dict get $p name]:[::lyn::json::encode [default_of $p]]"
                }
            }
            if {[llength $defaults] > 0} { lappend def "d:()=>(\u007b[join $defaults ,]\u007d)" }
            if {[dict size [dict get $info context]] > 0} { lappend def [lindex $parts 0] }
            if {$interactive} { lappend def "reg:()=>\u007b$regJs\u007d"; set regJs "__lynC.$name.reg();" }
            set defJs "(window.__lynC||(window.__lynC=\u007b\u007d)).$name=\u007b[join $def ,]\u007d;"
        }

        # What the code above uses: values derived from the state, helpers, functions
        set derivedJs ""
        set done [dict create]
        while {[dict size $C(needs)] > [dict size $done]} {
            foreach k [dict keys $C(needs)] {
                if {[dict exists $done $k]} { continue }
                dict set done $k 1
                foreach {e map} [lindex [dict get $info derived] $k] {}
                set C(map) $map
                append derivedJs "function _d${k}(__s,__p)\u007breturn [_emit $e];\u007d\n"
            }
        }
        # Derived values that nothing uses are still checked
        set k 0
        foreach d [dict get $info derived] {
            if {![dict exists $done $k]} { set C(map) [lindex $d 1]; _emit [lindex $d 0] }
            incr k
        }
        set fnJs [join [dict values $compiled] ""]
        set inner "[_emit_helpers_prelude $C(meta)]$derivedJs$fnJs"
        if {$composed} {
            set defJs [expr {$inner eq "" ? $defJs : "(()=>\u007b\n$inner$defJs\n\u007d)();"}]
        } elseif {$interactive && $inner ne ""} {
            set regJs "(()=>\u007b\n$inner$regJs\n\u007d)();"
        }
        foreach {defJs map1} [build_source_map [dict get $info file] $defJs] {}
        foreach {regJs map2} [build_source_map [dict get $info file] $regJs] {}
        set full [expr {$defJs ne "" && $regJs ne "" ? "$defJs\n$regJs" : "$defJs$regJs"}]

        return [dict merge $info [dict create tree $outTree insideTree $tree renderMode $mode isInteractive $interactive stateful $stateful owner $owner \
            defJs $defJs regJs $regJs minifiedJs $full sourceMap [expr {$full eq "" ? "" : ($composed ? $map1 : $map2)}] \
            deps [dict keys $C(deps)] calls [dict keys $C(calls)]]]
    }

    proc _init_js {info} {
        variable C
        set out ""
        foreach i [dict get $info init] {
            foreach {name v} $i {}
            if {[lindex $v 0] eq "ok"} {
                set C(map) [lindex $v 2]
                append out "__s.$name=[_emit [lindex $v 1]];"
            } else {
                append out "throw new Error([_js_str "<[dict get $info name]> starts with [lindex $v 1], which only the server has"]);"
                break
            }
        }
        return "(__p)=>\u007bconst __s=\u007b\u007d;${out}return __s;\u007d"
    }

    # Whether markup has parts that come and go, or lists: the browser then builds it again as a whole
    proc _branching {node} {
        if {[dict get $node kind] eq "expr"} { return [_may_branch [dict get $node js]] }
        foreach a [expr {[dict exists $node attrs] ? [dict get $node attrs] : [list]}] {
            if {[dict get $a name] in {permission html}} { return 1 }
        }
        foreach ch [expr {[dict exists $node children] ? [dict get $node children] : [list]}] { if {[_branching $ch]} { return 1 } }
        return 0
    }

    # Text slots show numbers and text; whatever may give nothing, a list or markup needs a block
    proc _may_branch {e} {
        set e [::lyn::js::strip $e]
        switch -- [lindex $e 0] {
            log - arr - obj - fn { return 1 }
            cond { return 1 }
            un { return [expr {[lindex $e 2] eq "!"}] }
            bin { return [expr {[lindex $e 2] in {== != === !== < > <= >= in instanceof}}] }
            call {
                set c [::lyn::js::strip [lindex $e 2]]
                if {[lindex $c 0] eq "mem"} { return [expr {[lindex $c 3] ni {toUpperCase toLowerCase trim toFixed toString join toLocaleString slice}}] }
                return [expr {[lindex $c 2] ni {Number String fmt fmtMoney fmtPhp initials encodeURIComponent parseInt parseFloat}}]
            }
        }
        return 0
    }

    # ------------------------------------------------------------------ markup that stays in place

    proc _number_tree {tree mode} {
        set out [list]
        foreach it $tree {
            switch -- [lindex $it 0] {
                mark {
                    set ::lyn::compiler::C(map) [lindex $it 2]
                    lset it 1 [_number_$mode [lindex $it 1]]
                }
                if { lset it 3 [_number_tree [lindex $it 3] $mode]; lset it 4 [_number_tree [lindex $it 4] $mode] }
                srv {
                    set bs [list]
                    foreach b [lindex $it 2] { lappend bs [_number_tree $b $mode] }
                    lset it 2 $bs
                }
            }
            lappend out $it
        }
        return $out
    }

    # Whether the browser may have to change a tree: it reads state, or the page's address
    proc _changes {e} {
        variable C
        set names [free_names $e]
        if {[dict exists $names Page::path]} { return 1 }
        set map [lindex $C(maps) $C(map)]
        foreach n [dict keys $names] {
            if {[_depends $n $map] eq "state"} { return 1 }
            if {[dict exists $C(fns) $n]} { return 1 }
        }
        return 0
    }

    proc _next {what} {
        variable C
        set k $C(n,$what)
        incr C(n,$what)
        return $k
    }

    # Numbers the attributes and handlers of an element that stays
    proc _number_element {node} {
        variable C
        set el ""
        foreach a [dict get $node attrs] {
            set name [dict get $a name]
            if {[dict get $a kind] ne "expr" || $name in {key permission}} { continue }
            if {[_is_handler $name]} {
                if {$el eq ""} { set el [_next el] }
                set ev [string tolower [string range $name 2 end]]
                if {$ev eq "doubleclick"} { set ev dblclick }
                lappend C(events) "\u007bel:$el,event:[_js_str $ev],fn:[_handler_js $a]\u007d"
            } elseif {[_changes [dict get $a js]]} {
                if {$el eq ""} { set el [_next el] }
                lappend C(attrs) "\u007bel:$el,attr:[_js_str $name],fn:(__s,__p)=>([_emit [dict get $a js]])\u007d"
            }
        }
        if {$el ne ""} { dict set node el $el }
        return $node
    }

    proc _number_simple {node} {
        variable C
        switch -- [dict get $node kind] {
            text { return $node }
            expr {
                if {[_changes [dict get $node js]]} {
                    set k [_next slot]
                    lappend C(texts) "$k:(__s,__p)=>([_emit [dict get $node js]])"
                    dict set node slot $k
                }
                return $node
            }
            element { set node [_number_element $node] }
        }
        set out [list]
        foreach ch [dict get $node children] { lappend out [_number_simple $ch] }
        dict set node children $out
        return $node
    }

    proc _holds_children {node} {
        if {[dict get $node kind] eq "expr"} {
            set e [::lyn::js::strip [dict get $node js]]
            return [expr {[lindex $e 0] eq "id" && [lindex $e 2] eq "children"}]
        }
        foreach ch [expr {[dict exists $node children] ? [dict get $node children] : [list]}] { if {[_holds_children $ch]} { return 1 } }
        return 0
    }

    # Markup around {$children}: what holds the children stays, and the parts beside them are blocks
    proc _number_layout {node} {
        variable C
        if {[dict get $node kind] eq "text"} { return $node }
        if {![_holds_children $node]} {
            if {[_dynamic_part $node]} {
                set k [_next block]
                lappend C(blocks) "$k:(__s,__p)=>([_emit_node $node])"
                dict set node block $k
            }
            return $node
        }
        if {[dict get $node kind] eq "expr"} { return $node }
        if {[dict get $node kind] eq "element"} {
            if {[regexp {^[A-Z]} [dict get $node tag]]} { return $node }
            set node [_number_element $node]
        }
        set out [list]
        foreach ch [dict get $node children] { lappend out [_number_layout $ch] }
        dict set node children $out
        return $node
    }

    proc _dynamic_part {node} {
        variable C
        set saved [array get C]
        set C(handlers) 0; set C(usesPath) 0; set C(uses) [list]; set C(childrenPlain) 0; set C(childrenInside) 0; set C(nestedMarkup) 0
        _survey $node
        set r [expr {$C(handlers) || $C(usesPath)}]
        array set C $saved
        if {$r} { return 1 }
        set names [dict create]
        _free_node $node [list] names
        set map [lindex $C(maps) $C(map)]
        foreach n [dict keys $names] {
            if {[_depends $n $map] eq "state" || [dict exists $C(fns) $n]} { return 1 }
        }
        return 0
    }

    # Emit tree-shaken JS helper definitions used by a compiled component
    proc _emit_helpers_prelude {meta} {
        set out ""
        if {[dict get $meta usesCan]} {
            append out "const _can=(k)=>{const m=document.querySelector('meta\[name=\"lyn-permissions\"\]');if(!m)return false;try{const l=JSON.parse(m.getAttribute('content')||'\"\"');return Array.isArray(l)&&(l.indexOf('*')>=0||l.indexOf(k)>=0||l.indexOf(k.split('.')\[0\]+'.*')>=0);}catch(e){return false;}};\n"
        }
        if {[dict get $meta usesFmt]} {
            append out "const fmt=(n)=>Number(n||0).toLocaleString('en-PH',{minimumFractionDigits:2,maximumFractionDigits:2});\n"
        }
        if {[dict get $meta usesFmtMoney]} {
            append out "const fmtMoney=(n)=>'$'+Number(n||0).toLocaleString('en-US',{minimumFractionDigits:0,maximumFractionDigits:0});\n"
        }
        if {[dict get $meta usesFmtPhp]} {
            append out "const fmtPhp=(n)=>'\u20B1'+Number(n||0).toLocaleString('en-PH',{minimumFractionDigits:2,maximumFractionDigits:2});\n"
        }
        if {[dict get $meta usesInitials]} {
            append out "const initials=(s)=>String(s||'').trim().split(/\\s+/).map(w=>w\[0\]||'').join('').slice(0,2).toUpperCase()||'??';\n"
        }
        if {[dict get $meta usesUpload]} {
            append out "async function uploadFile(url,file){const fd=new FormData();fd.append('file',file);const h={'Accept':'application/json'};const cm=document.querySelector('meta\[name=\"csrf-token\"\]');if(cm&&cm.content)h\['X-CSRF-TOKEN'\]=cm.content;const r=await fetch(url,{method:'POST',credentials:'same-origin',headers:h,body:fd});const d=await r.json();if(!r.ok)throw new Error(d.error||'Upload failed');return d;}\n"
        }
        return $out
    }



    # ------------------------------------------------------------------ a project

    # Compiles parsed files together. Errors go to `errors` (dicts with file line column message) if it is
    # given, otherwise the first one is thrown. `scan` has what the project's Tcl files define
    # (project::scan_tcl); without it, the components that exist already count too. Returns one dict for each file.
    proc link {files {errorsVar ""} {scan {}}} {
        variable known
        if {$errorsVar ne ""} { upvar 1 $errorsVar errors }
        set alone [expr {[dict size $scan] == 0}]
        dict set known spaces [expr {$alone ? [list] : [dict get $scan spaces]}]
        dict set known words [expr {$alone || "rpc" ni [dict get $scan open] ? [dict create] : [dict get $scan words]}]
        set collect [expr {$errorsVar ne ""}]
        set functions [dict create]
        set qualified [dict create]
        set components [dict create]
        # What isn't from these files: functions registered in Tcl code
        foreach spec [::lyn::rpc::all] {
            if {![dict exists $spec compiled]} {
                set params [list]
                foreach p [dict get $spec params] { lappend params [dict merge {type any optional 0 default ""} $p] }
                dict set functions [dict get $spec name] [dict create ns "" isServer 1 file [dict get $spec sourceFile] line 0 params $params]
            }
        }
        foreach n [::lyn::component::all_names] {
            set e [::lyn::component::get $n]
            if {[dict exists $e spec]} {
                if {$alone} { dict set components $n [dict get $e spec] }
            } else {
                dict set components $n [dict create name $n params [list] native 1 isInteractive [dict get $e isInteractive] live 0 serverOnly "" uses [list]]
            }
        }
        if {!$alone} {
            foreach n [dict get $scan functions] { if {![dict exists $functions $n]} { dict set functions $n [dict create ns "" isServer 1 file "" line 0] } }
            foreach n [dict get $scan components] {
                if {![dict exists $components $n]} { dict set components $n [dict create name $n params [list] native 1 isInteractive 0 live 0 serverOnly "" uses [list]] }
            }
        }
        foreach f $files {
            foreach p [dict get $f procs] {
                set name [dict get $p name]
                _guarded $f collect errors {
                    if {[dict get $p kind] eq "component" && ![regexp {^[A-Z]} $name]} {
                        _fail [dict get $p pos] "$name returns markup, so it is a component: its name starts with a capital letter, [string toupper $name 0 0]"
                    }
                    set first ""
                    if {[dict exists $functions $name]} { set first [dict get $functions $name] }
                    set own "[dict get $p ns]::$name"
                    # Plain procs are only called from Tcl, which knows namespaces
                    if {$first ne "" && [dict get $p kind] eq "proc" && ![dict get $p attrs isServer] && ![dict get $first isServer] && ![dict exists $qualified $own]} { set first "" }
                    dict set qualified $own 1
                    if {[dict exists $components $name] && !$alone} { set first [dict get $components $name] }
                    if {$first ne ""} {
                        set where [expr {[dict exists $first file] && [dict get $first file] ne "" ? "[dict get $first file]:[dict get $first line]" : "the Tcl code of the project"}]
                        _fail [dict get $p pos] "$name exists twice: it is also in $where. Names are found without their namespace, so they have to differ."
                    }
                    if {[dict get $p kind] eq "proc" && [_is_tcl_command $name]} { _fail [dict get $p pos] "'$name' is a command of Tcl: give the proc another name" }
                    if {[dict get $p kind] eq "component"} {
                        dict set components $name $p
                    } elseif {![dict exists $functions $name] || [dict get $p attrs isServer]} {
                        dict set functions $name [dict create ns [dict get $p ns] isServer [dict get $p attrs isServer] file [dict get $p file] line [dict get $p line] params [dict get $p params]]
                    }
                }
            }
        }
        dict set known functions $functions
        dict set known qualified $qualified
        dict set known components $components

        set infos [dict create]
        foreach f $files {
            foreach p [dict get $f procs] {
                if {[dict get $p kind] ne "component"} { continue }
                _guarded $f collect errors { dict set infos [dict get $p name] [dict merge [analyze $p $f] [dict create composed 0 navInside 0]] }
            }
        }
        set all [dict merge $components $infos]
        dict for {n c} $all { if {![dict exists $c base] && ![dict exists $c native]} { dict unset all $n } }

        # What components get from the ones they use
        set changed 1
        while {$changed} {
            set changed 0
            dict for {n c} $infos {
                set before $c
                foreach u [dict get $c uses] {
                    foreach {tag at passes hasChildren node} $u {}
                    if {![dict exists $all $tag]} { continue }
                    set t [dict get $all $tag]
                    if {[dict exists $t native]} { continue }
                    if {[dict get $t isInteractive] && ($passes || ($hasChildren && [_needs_owner $t]))} { dict set c isInteractive 1 }
                    if {[dict get $t serverOnly] ne "" && [dict get $c serverOnly] eq ""} { dict set c serverOnly [dict get $t serverOnly] }
                    if {[dict get $t live] || [dict exists $t liveInside]} { dict set c liveInside 1 }
                    if {([_uses_nav $t] || [dict get $t navInside]) && ![dict get $c navInside]} { dict set c navInside 1 }
                    if {([dict get $c isInteractive] || [dict get $c composed]) && ![dict get $t composed]} {
                        dict set t composed 1
                        dict set all $tag $t
                        if {[dict exists $infos $tag]} { dict set infos $tag $t }
                        set changed 1
                        if {$tag eq $n} { dict set c composed 1 }
                    }
                }
                if {$c ne $before} {
                    dict set infos $n $c
                    dict set all $n $c
                    set changed 1
                }
            }
        }
        dict set known components $all

        set done [dict create]
        foreach f $files {
            foreach p [dict get $f procs] {
                if {[dict get $p kind] ne "component" || ![dict exists $infos [dict get $p name]]} { continue }
                _guarded $f collect errors { _check_guarded_tags [dict get $infos [dict get $p name]] $components }
                _guarded $f collect errors { dict set done [dict get $p name] [emit_component [dict get $infos [dict get $p name]]] }
            }
        }

        set out [list]
        foreach f $files {
            set comps [list]
            set serverProcs [list]
            set endpoints [list]
            foreach p [dict get $f procs] {
                set name [dict get $p name]
                if {[dict get $p kind] eq "component"} {
                    if {[dict exists $done $name]} { lappend comps [dict get $done $name] }
                    continue
                }
                set qualified "::[expr {[dict get $p ns] eq "" ? "lynapp" : [dict get $p ns]}]::$name"
                set entry [dict create name $name ns [dict get $p ns] command $qualified args [dict get $p args] params [dict get $p params] body [dict get $p body] \
                    attrs [dict get $p attrs] isServer [dict get $p attrs isServer] file [dict get $p file] line [dict get $p line] \
                    bodyLine [lindex [_line_col $f [dict get $p bodyAt]] 0]]
                lappend serverProcs $entry
                _guarded $f collect errors { _check_params $p }
                foreach r [dict get $p attrs routes] {
                    _guarded $f collect errors {
                        if {![dict get $r isEndpoint]} { _fail [dict get $p pos] "$name returns no markup, so it can't be a page. An endpoint names its method: # @Route(\"GET\", \"[dict get $r path]\")" }
                    }
                    if {[dict get $r isEndpoint]} { lappend endpoints [dict merge $entry [dict create method [dict get $r method] path [dict get $r path]]] }
                }
            }
            lappend out [dict create file [dict get $f file] components $comps serverProcs $serverProcs endpoints $endpoints setup [dict get $f setup]]
        }
        return $out
    }

    # A file comes to an endpoint that takes a body, as part of a form; and what @Admin says of fields is about parameters
    proc _check_params {p} {
        set takes 0
        foreach r [dict get $p attrs routes] { if {[dict get $r isEndpoint] && [dict get $r method] ni {GET HEAD}} { set takes 1 } }
        set names [list]
        foreach a [dict get $p params] {
            lappend names [dict get $a name]
            if {[dict get $a type] eq "file" && !$takes} { _fail [dict get $p pos] "[dict get $p name] can't get the file '[dict get $a name]': only an endpoint can, such as # @Route(\"POST\", \"/api/files\")" }
        }
        set admin [dict get $p attrs admin]
        if {$admin eq "" || ![dict exists $admin fields]} { return }
        foreach f [dict get $admin fields] {
            if {[dict get $f name] ni $names} { _fail [dict get $p pos] "@Admin: [dict get $p name] has no parameter '[dict get $f name]'" }
        }
    }

    # A page's guards are asked when it is opened. Inside another component nobody would ask them.
    proc _check_guarded_tags {info components} {
        foreach u [dict get $info uses] {
            foreach {tag at} $u { break }
            if {![dict exists $components $tag] || ![dict exists $components $tag attrs]} { continue }
            set guard [_guard_of [dict get $components $tag attrs]]
            if {$guard eq ""} { continue }
            _fail $at "<$tag /> is a page with @$guard, which is asked when the page is opened, not here: move what both show into a component of its own, and guard each page that uses it"
        }
    }

    # The first guard among the attributes, as it is written, or ""
    proc _guard_of {attrs} {
        foreach {key word} {requireAuth Auth abilities Can permissions Permission middlewares Middleware rateLimit RateLimit} {
            if {[dict get $attrs $key] ni {"" 0}} { return $word }
        }
        return ""
    }

    proc _uses_nav {info} { return [expr {[dict exists $info usesPath] && [dict get $info usesPath]}] }

    # Runs a script with the text of file f open, and collects its compile error if asked to
    proc _guarded {f collectVar errorsVar script} {
        upvar 1 $collectVar collect $errorsVar errors
        ::lyn::js::open [dict get $f source] 0 [dict get $f file]
        set rc [catch {uplevel 1 $script} res opts]
        ::lyn::js::close
        if {$rc == 1 && $collect} {
            set ec [dict get $opts -errorcode]
            if {[lindex $ec 0] eq "LYN_COMPILE_ERROR"} {
                set e [dict create file [lindex $ec 1] line [lindex $ec 2] column [lindex $ec 3] message $res]
                if {$e ni $errors} { lappend errors $e }
                return
            }
        }
        return -options $opts $res
    }

    variable tcl_commands [list]
    proc _is_tcl_command {name} {
        variable tcl_commands
        if {[llength $tcl_commands] == 0} {
            set i [interp create]
            set tcl_commands [interp eval $i {info commands}]
            interp delete $i
        }
        return [expr {$name in $tcl_commands}]
    }

    # Compiles one file by itself: what it uses must be in it, or registered already
    proc compile_source {source {filePath "<inline>"}} {
        return [lindex [link [list [parse_source $source $filePath]]] 0]
    }

    # ------------------------------------------------------------------ what Tcl code of a file uses

    # Errors for variables that get no value anywhere and commands that don't exist. `extra` has the commands
    # that the Tcl files of the project define; `packages`: they load packages, whose commands can't be known.
    proc check_tcl {parsed extra errorsVar {packages 0}} {
        upvar 1 $errorsVar errors
        set collect 1
        foreach p [dict get $parsed procs] {
            set ranges [list]
            if {[dict get $p kind] eq "component"} {
                _tcl_ranges [dict get $p items] ranges
            } else {
                set ranges [list [list [expr {[dict get $p bodyAt] + 1}] [expr {[dict get $p bodyEnd] - 1}] code]]
            }
            set set [list]
            foreach q [dict get $p params] { lappend set [dict get $q name] }
            lappend set {*}[_may_set [dict get $p body]]
            foreach r $ranges {
                foreach {a b kind} $r {}
                if {$b < $a} { continue }
                _guarded $parsed collect errors {
                    foreach v [::lyn::flow::variables [list $a $b]] {
                        if {[lindex $v 0] ni $set && [lindex $v 0] ni {env errorInfo errorCode argv argv0 tcl_platform}} {
                            _fail [lindex $v 1] "Unknown variable '[lindex $v 0]'"
                        }
                    }
                }
                _guarded $parsed collect errors {
                    set list [switch -- $kind {
                        code { ::lyn::flow::commands [list $a $b] }
                        default { ::lyn::flow::_bracket_uses [list $a $b] }
                    }]
                    foreach c $list { _check_command [lindex $c 0] [lindex $c 1] [dict get $p ns] $extra $packages }
                }
            }
        }
    }

    proc _tcl_ranges {items outVar} {
        upvar 1 $outVar out
        foreach it $items {
            switch -- [lindex $it 0] {
                set { lappend out [concat [lindex $it 3] word] }
                mut { foreach w [lindex $it 4] { lappend out [concat $w word] } }
                cmd { set r [::lyn::compiler::_range_of $it]; lappend out [concat $r code] }
                decl {
                    if {[lindex $it 3] eq "derived"} { continue }
                    foreach w [lindex $it 4] { lappend out [concat $w word] }
                }
                if {
                    foreach b [lindex $it 2] {
                        if {[lindex $b 0] ne ""} { lappend out [concat [lindex $b 0] word] }
                        _tcl_ranges [lindex $b 1] out
                    }
                }
            }
        }
    }

    proc _check_command {name at ns extra packages} {
        variable known
        if {[string first :: $name] < 0} {
            if {[_is_tcl_command $name] || $name in $extra || [dict exists $known functions $name]} { return }
            if {[info commands ::lyn::compiler::rt::$name] ne "" || [info commands ::$name] ne ""} { return }
            if {[dict exists $known components $name]} { _fail $at "$name is a component: use <$name /> in markup" }
            if {$packages} { return }
            _fail $at "Unknown command '$name'"
        }
        set full ::[string trimleft $name :]
        set tail [namespace tail $full]
        if {[regexp {^::(?:lyn|Page)::} $full]} {
            if {[info commands $full] eq "" && ![regexp {^::lyn::(?:models|app)} $full]} { _fail $at "Unknown command '$name'" }
            return
        }
        if {[dict exists $known qualified [string trimleft $full :]]} { return }
        foreach space [dict get $known spaces] {
            if {"::$space" eq [namespace qualifiers $full] && $tail ni $extra} { _fail $at "Unknown command '$name'" }
        }
    }

    # ------------------------------------------------------------------ showing a component

    # Runs a component's Tcl lines for a new instance and gives its number
    proc _start {spec props} {
        variable current
        upvar #0 ::lyn::ssr::I I
        set inst [incr ::lyn::ssr::inst_seq]
        set vals [list]
        set names [list]
        set typed [dict create]
        foreach p [dict get $spec params] {
            set n [dict get $p name]
            lappend names $n
            if {[dict exists $props $n]} {
                set v [dict get $props $n]
                if {![::lyn::json::is_jval $v]} { set v [_to_jval $v] }
            } elseif {[dict get $p optional]} {
                set v [expr {$n eq "children" ? [::lyn::json::jnull] : [default_of $p]}]
            } else {
                set v [::lyn::json::jstr ""]
            }
            dict set typed $n $v
            lappend vals [::lyn::ssr::plain $v]
        }
        array set I [list $inst,comp $spec $inst,vals [dict create] $inst,props $typed $inst,live [dict create] $inst,steady *]
        if {[string trim [dict get $spec script] " ;\n"] eq "return"} { return $inst }
        set space "::[expr {[dict get $spec ns] eq "" ? "lynapp" : [dict get $spec ns]}]"
        _ensure_namespace $space
        set saved $current
        set current $inst
        set lambda [list $names [dict get $spec script] $space]
        set rc [catch {apply $lambda {*}$vals} res opts]
        set current $saved
        if {$rc == 1} {
            foreach k {file bodyLine script} { set $k [dict get $spec $k] }
            _rethrow $res $opts $file $bodyLine [list $lambda [list $file $bodyLine $script]]
        }
        return $inst
    }

    # Throws an error of Tcl code again, its trace now with the place in the .lynt file. What is meant for the framework (a redirect,
    # a refused value) goes on as it is, and so does an error that has its place. own: see ::lyn::places::find
    proc _rethrow {msg opts file line {own ""}} {
        set trace [dict get $opts -errorinfo]
        if {[lindex [dict get $opts -errorcode] 0] ni {LYN_HTTP LYN_REDIRECT LYN_VALIDATION LYN_NOT_FOUND} && [::lyn::places::marked $trace] eq ""} {
            set place [::lyn::places::find $trace $own]
            dict set opts -errorinfo [::lyn::places::mark $trace [expr {$place eq "" ? "$file:$line" : $place}]]
        }
        return -options $opts $msg
    }

    proc _ensure_namespace {space} {
        variable namespaces
        if {![namespace exists $space]} { namespace eval $space {} }
        set path [list ::lyn::compiler::rt]
        foreach n $namespaces { if {$n ne $space && [namespace exists $n]} { lappend path $n } }
        if {[namespace eval $space {namespace path}] ne $path} { namespace eval $space [list namespace path $path] }
    }

    # The renderer of a compiled component that stands on its own (a page, a layout, or one inside static markup)
    proc render_compiled_component {spec props ctxVar} {
        upvar #0 ::lyn::ssr::I I
        upvar 1 $ctxVar ctx
        variable render_depth
        incr render_depth
        set rc [catch {
            if {[dict get $spec owner] && [dict get $spec isInteractive] && [dict exists $props children] && [::lyn::json::jtype [dict get $props children]] eq "html" && [lindex [::lyn::json::jval [dict get $props children]] 0] ne ""} {
                error "[dict get $spec file]:[dict get $spec line]: <[dict get $spec name]> shows its children in a part that changes with its state, which a layout can't do: the browser doesn't have the page's markup. Show {\$children} outside that part."
            }
            set inst [_start $spec $props]
            if {[dict get $spec isInteractive]} {
                foreach {vals shown _} [::lyn::sent::of $spec $inst] {}
                dict set ctx state $vals
                if {[dict exists $shown children]} { dict unset shown children }
                dict set ctx props $shown
                dict for {name l} $I($inst,live) { _live_spec ctx $name $l }
            }
            set saved $::lyn::ssr::reactive
            set ::lyn::ssr::reactive [expr {[dict get $spec renderMode] eq "block"}]
            set r [catch {::lyn::ssr::tree [dict get $spec tree] $inst} html opts]
            set ::lyn::ssr::reactive $saved
            if {$r} { return -options $opts $html }
            set html [lindex $html 0]
            foreach d [dict get $spec deps] { ::lyn::component::need_js $d }
            if {[dict get $spec renderMode] eq "block"} { set html "<div>[::lyn::component::reactive_block 0 $html]</div>" }
            set html
        } res opts]
        incr render_depth -1
        if {$render_depth <= 0} { set render_depth 0; ::lyn::ssr::reset }
        if {$rc == 2} { set rc 0 }
        return -options $opts $res
    }
    variable render_depth 0

    proc _live_spec {ctxVar name l} {
        upvar 1 $ctxVar ctx
        foreach {channels rpc args} $l {}
        set list [list]
        foreach ch $channels { lappend list [::lyn::json::jstr $ch] }
        dict set ctx live $name [::lyn::json::obj \
            channels [::lyn::json::jarr $list] \
            rpc [::lyn::json::jstr $rpc] \
            args [::lyn::json::jarr $args] \
            cursor [::lyn::json::jint [::lyn::component::live_from]]]
        dict set ctx hasLive 1
    }

    # A component inside markup that the browser renders again: {html shape}. One with state takes it along in
    # data-pe-s on its root element. steady: the names of its properties that nothing in the browser changes; place: where
    # it is noted which ones it uses
    proc render_inside {name props {steady {}} {place needs}} {
        upvar #0 ::lyn::ssr::I I
        set entry [::lyn::component::get $name]
        if {![dict exists $entry spec]} { error "<$name /> isn't from a .lynt file, so it can't stand in markup that changes" }
        set spec [dict get $entry spec]
        ::lyn::component::need_js $name
        set inst [_start $spec $props]
        set I($inst,steady) $steady
        foreach {html shape} [::lyn::ssr::tree [dict get $spec insideTree] $inst] {}
        if {![info exists html]} { set html ""; set shape nothing }
        foreach {vals _ used} [::lyn::sent::of $spec $inst] {}
        set I($place) [dict merge [expr {[info exists I($place)] ? $I($place) : ""}] $used]
        if {![dict get $spec stateful]} { return [list $html $shape] }
        set state " data-pe-s=\"[::lyn::html::escape [::lyn::json::encode [::lyn::json::jobj $vals]]]\""
        if {$shape eq "one" && [regexp {^<[A-Za-z][A-Za-z0-9:.\-]*} $html start]} {
            return [list "$start$state[string range $html [string length $start] end]" many]
        }
        return [list "<div style=\"display:contents\"$state>$html</div>" many]
    }

    # ------------------------------------------------------------------ putting a compiled file to work

    proc register_compiled_file {compiled routesVar} {
        variable namespaces
        upvar 1 $routesVar routes
        set file [dict get $compiled file]
        foreach sp [concat [dict get $compiled serverProcs] [dict get $compiled components]] {
            set space "::[expr {[dict get $sp ns] eq "" ? "lynapp" : [dict get $sp ns]}]"
            if {$space ni $namespaces} { lappend namespaces $space }
        }
        foreach s [dict get $compiled setup] {
            foreach {ns code line} $s {}
            set space "::[expr {$ns eq "" ? "lynapp" : $ns}]"
            _ensure_namespace $space
            if {[catch {namespace eval $space $code} res opts]} { return -options $opts "$file:$line: $res" }
        }
        foreach sp [dict get $compiled serverProcs] {
            set command [dict get $sp command]
            set name [dict get $sp name]
            _ensure_namespace [namespace qualifiers $command]
            set args [list]
            foreach p [dict get $sp params] {
                lappend args [expr {[dict get $p optional] ? [list [dict get $p name] [dict get $p default]] : [dict get $p name]}]
            }
            set body [dict get $sp body]
            set service [dict get $sp attrs service]
            if {$service ne "" && ![dict get $sp isServer]} {
                error "$file:[dict get $sp line]: [dict get $sp name] has # @Service without # @Server"
            }
            if {$service ne ""} {
                # Tcl code that calls it reaches the service as well, wherever it runs
                set names [list]
                foreach p [dict get $sp params] { lappend names "\[set [dict get $p name]\]" }
                set body "if {\[::lyn::mesh::remote {attributes {service $service}}\] ne {}} { return \[::lyn::compiler::_call_service $service [dict get $sp name] \[list [join $names { }]\]\] }; $body"
            }
            proc $command $args $body
            ::lyn::places::remember $command $file [dict get $sp bodyLine] $body
            set function [dict create name $name params [dict get $sp params] attributes [dict get $sp attrs] sourceFile $file line [dict get $sp line] \
                namespace [dict get $sp ns] compiled 1 handler [list ::lyn::compiler::_call_function $command [list $file [dict get $sp bodyLine]]]]
            if {[dict get $sp isServer]} { ::lyn::rpc::register $name $function }
            if {[dict get $sp attrs admin] ne ""} { ::lyn::admin::register_compiled $name $function }
        }
        foreach n $namespaces { _ensure_namespace $n }
        foreach ep [dict get $compiled endpoints] {
            ::lyn::routing::add_endpoint routes [dict create \
                method [dict get $ep method] pattern [dict get $ep path] name [dict get $ep name] params [dict get $ep params] \
                attributes [dict get $ep attrs] sourceFile $file line [dict get $ep line] namespace [dict get $ep ns] compiled 1 acceptsUpload [_takes_request [dict get $ep params]] \
                handler [list ::lyn::compiler::_call_endpoint [dict get $ep command] [dict get $ep params] [list $file [dict get $ep bodyLine]]]]
        }
        foreach comp [dict get $compiled components] {
            set name [dict get $comp name]
            ::lyn::component::register $name [dict create name $name renderer [list ::lyn::compiler::render_compiled_component $comp] \
                minifiedJs [dict get $comp minifiedJs] defJs [dict get $comp defJs] regJs [dict get $comp regJs] deps [dict get $comp deps] \
                sourceMap [dict get $comp sourceMap] isInteractive [dict get $comp isInteractive] sourceFile $file spec $comp]
            foreach c [dict get $comp calls] { ::lyn::rpc::called $c }
            set attrs [dict get $comp attrs]
            set types [dict create]
            foreach p [dict get $comp params] { dict set types [dict get $p name] [dict get $p type] }
            foreach r [dict get $attrs routes] {
                if {[dict get $r isEndpoint]} { continue }
                ::lyn::routing::add_page routes [dict create pattern [dict get $r path] componentName $name layouts [list] attributes $attrs \
                    sourceFile $file queryParams [dict get $comp params] paramTypes $types compiled 1]
            }
        }
    }

    # Forgets what came from .lynt files, before they are registered again
    proc unregister_all {} {
        variable namespaces
        ::lyn::places::forget
        ::lyn::admin::forget_compiled
        foreach spec [::lyn::rpc::all] {
            if {[dict exists $spec compiled]} { ::lyn::rpc::unregister [dict get $spec name] }
        }
        foreach n [::lyn::component::all_names] {
            if {[dict exists [::lyn::component::get $n] spec]} { ::lyn::component::unregister $n }
        }
        set namespaces [list]
    }

    # What a Tcl function gives back, for the browser
    proc _result {res} { return [_to_jval $res] }

    proc _call_service {service name plain} {
        set typed [list]
        foreach a $plain { lappend typed [_to_jval $a] }
        return [::lyn::json::unwrap [::lyn::mesh::call $service $name $typed]]
    }

    proc _call_function {command where argsList req} {
        set plain [list]
        foreach a $argsList { lappend plain [::lyn::json::unwrap $a] }
        if {[catch {uplevel #0 [list $command {*}$plain]} res opts]} { _rethrow $res $opts {*}$where }
        return [_result $res]
    }

    # Whether an endpoint has the parameter `req`, or one that is a file: then it can read forms and files, and may get them
    proc _takes_request {params} {
        foreach p $params { if {[dict get $p name] eq "req" || [dict get $p type] eq "file"} { return 1 } }
        return 0
    }

    # An endpoint gets its parameters by name, from the address, the query or the JSON body; `req` is the request
    proc _call_endpoint {command params where req given} {
        set plain [list]
        foreach p $params {
            set n [dict get $p name]
            if {$n eq "req"} { lappend plain $req; continue }
            if {[dict get $p type] eq "file"} {
                # {name type data …}, as in [dict get $req files]: see ::lyn::upload::validate
                if {[dict exists $req files $n]} { lappend plain [dict get $req files $n]; continue }
                if {![dict get $p optional]} { ::lyn::throw_validation [dict create $n [list "Choose a file for '$n'"]] }
                lappend plain [dict get $p default]
                continue
            }
            if {![dict exists $given $n]} {
                if {![dict get $p optional]} { ::lyn::throw_http 400 "Missing '$n'" }
                lappend plain [dict get $p default]
                continue
            }
            set v [dict get $given $n]
            set type [dict get $p type]
            if {[::lyn::json::jtype $v] eq "string" && $type in {int integer double float number bool boolean}} {
                foreach {ok v} [::lyn::routing::cast_url_param [::lyn::json::jval $v] $type] {}
                if {!$ok} { ::lyn::throw_http 400 "'$n' must be [expr {$type in {int integer} ? "an integer" : "a $type"}]" }
            } elseif {[::lyn::json::jtype $v] eq "string" && $type in {array object}} {
                # A list in a form or an address is JSON
                if {![catch {::lyn::json::parse [::lyn::json::jval $v]} parsed]} { set v $parsed }
            }
            lappend plain [::lyn::json::unwrap [lindex [::lyn::rpc::_validate_typed_args [list $p] [list $v]] 0]]
        }
        if {[catch {uplevel #0 [list $command {*}$plain]} res opts]} { _rethrow $res $opts {*}$where }
        if {![::lyn::json::is_jval $res] && ![catch {dict size $res}] && [dict exists $res status] && [dict exists $res headers] && [dict exists $res body]} { return $res }
        return [::lyn::http::response_json [_result $res]]
    }
}
