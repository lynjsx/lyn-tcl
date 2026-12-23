# lib/lyn/env.tcl — .env Loader, Production Guard (H-02), Secret Length Check (H-03), Redaction & Config Store

namespace eval ::lyn::env {
    variable overrides [dict create]
    variable unset_keys [dict create]
    variable loaded [dict create]    ;# what .env files said, for Studio
    variable unreadable 0            ;# the last .env file is there, but can't be read
    variable told [list]             ;# {name value} of the environments that nobody knows and that were named already

    proc reset {} {
        variable overrides
        variable unset_keys
        variable loaded [dict create]
        variable unreadable 0
        variable told [list]
        set overrides [dict create]
        set unset_keys [dict create]
    }

    proc parse {content} {
        set out [dict create]
        # Windows editors put a mark in front of the first name
        foreach rawLine [split [string trimleft $content \ufeff] "\n"] {
            set line [::lyn::util::trim $rawLine]
            if {$line eq "" || [string index $line 0] eq "#"} { continue }
            if {[string match "export *" $line]} {
                set line [::lyn::util::trim [string range $line 7 end]]
            }
            set eq [string first "=" $line]
            if {$eq <= 0} { continue }
            set key [::lyn::util::trim [string range $line 0 [expr {$eq - 1}]]]
            if {![regexp {^[A-Za-z_][A-Za-z0-9_]*$} $key]} { continue }
            dict set out $key [_value [string range $line [expr {$eq + 1}] end]]
        }
        return $out
    }

    # What stands behind the = of a line: between quotes up to the one that closes, whatever is in it, else up to a comment. A
    # comment begins at a # after white space, or after the closing quote. A quote with text behind it is an ordinary sign: it's
    proc _value {raw} {
        set val [::lyn::util::trim $raw]
        if {[regexp {^"((?:[^"\\]|\\.)*)"\s*(?:#.*)?$} $val -> inner]} {
            return [string map {"\\n" "\n" "\\r" "\r" "\\t" "\t" "\\\"" "\"" "\\\\" "\\"} $inner]
        }
        if {[regexp {^'([^']*)'\s*(?:#.*)?$} $val -> inner]} { return $inner }
        if {[regexp {^"(.*)"$|^'(.*)'$} $val -> double single]} { return $double$single }
        # (from the raw text: `COLOR=#fff` is a value, `COLOR= # none yet` isn't)
        if {[regexp -indices {\s#} $raw at]} { return [::lyn::util::trim [string range $raw 0 [lindex $at 0]]] }
        return $val
    }

    # Reads a .env file. One that isn't there is none; one that is there and can't be read as text is an error: without its
    # APP_ENV=production a server would start as a developer's computer
    proc load {path {overrideExisting 0}} {
        variable overrides
        variable loaded
        variable unreadable
        set unreadable 0
        set missing [catch {file lstat $path about} why opts]
        if {$missing && [lindex [dict get $opts -errorcode] 1] in {ENOENT ENOTDIR}} { return [dict create] }
        set unreadable 1
        if {$missing} { error "The settings can't be read: $why" }
        if {![file exists $path]} { error "$path is a link to a file that isn't there" }
        if {[file isdirectory $path]} { error "$path is a folder, not a file with settings" }
        if {[catch {open $path r} fh]} { error "The settings can't be read: $fh" }
        ::lyn::util::text_file $fh
        set content [read $fh]
        close $fh
        # (UTF-16 and UTF-32 have a NUL byte in every ASCII character)
        if {[string first \x00 $content] >= 0} { error "$path isn't text in UTF-8: save it again with that encoding" }
        set unreadable 0
        set parsed [parse $content]
        dict for {k v} $parsed {
            dict set loaded $k $v
            if {$overrideExisting || [get $k ""] eq ""} {
                dict set overrides $k $v
            }
        }
        return $parsed
    }

    proc set_var {key val} {
        variable overrides
        variable unset_keys
        dict unset unset_keys $key
        dict set overrides $key $val
    }

    proc unset_var {key} {
        variable overrides
        variable unset_keys
        dict unset overrides $key
        dict set unset_keys $key 1
    }

    proc get {key {default ""}} {
        variable overrides
        variable unset_keys
        if {[dict exists $unset_keys $key]} { return $default }
        if {[dict exists $overrides $key]} { return [dict get $overrides $key] }
        if {[info exists ::env($key)]} { return $::env($key) }
        return $default
    }

    proc bool {key {default 0}} {
        set v [string tolower [::lyn::util::trim [get $key ""]]]
        if {$v eq ""} { return $default }
        if {$v in {1 true yes on}} { return 1 }
        if {$v in {0 false no off}} { return 0 }
        return $default
    }

    proc int {key {default 0}} {
        set n [::lyn::util::whole [get $key ""]]
        return [if {$n eq ""} {set default} else {set n}]
    }

    # H-02: fail-closed production detection. Settings that can't be read may say production, and so may a name that isn't known
    # (staging, prodution)
    proc is_production {} {
        variable unreadable
        if {$unreadable} { return 1 }
        foreach k {APP_ENV LYN_ENV} {
            set v [string tolower [::lyn::util::trim [get $k ""]]]
            if {$v in {"" development dev local test testing}} { continue }
            if {$v ni {production prod}} { _tell_unknown $k [::lyn::util::trim [get $k]] }
            return 1
        }
        return 0
    }

    proc _tell_unknown {key name} {
        variable told
        if {[list $key $name] in $told} { return }
        lappend told [list $key $name]
        catch {puts stderr "$key=[::lyn::mask::cut [regsub -all {[[:cntrl:]]+} $name " "] 100] isn't an environment that Lyn knows, so it counts as production. For development, write development, dev, local or test"}
    }

    # H-03: require >= 32 bytes for cryptographic signing secrets
    proc check_secret {secret {what "APP_KEY"}} {
        if {$secret eq "" || [string length [::lyn::util::utf8 $secret]] < 32} {
            return -code error -errorcode {LYN_WEAK_SECRET} "$what must be at least 32 bytes long (H-03)"
        }
        return $secret
    }

    proc _is_sensitive_key {key} {
        set u [string toupper $key]
        foreach pat {SECRET KEY TOKEN PASS PWD CREDENTIAL AUTH PRIVATE DSN DATABASE_URL SMTP COOKIE SESSION} {
            if {[string first $pat $u] >= 0} { return 1 }
        }
        return 0
    }

    # The value of a variable that a .env file set, as the app has it now. The variables of the process itself (PATH, keys of
    # other programs) are nobody's business here
    proc loaded_value {key} {
        variable loaded
        if {![dict exists $loaded $key]} { return "" }
        return [get $key [dict get $loaded $key]]
    }
    proc is_loaded {key} { variable loaded; return [dict exists $loaded $key] }

    # A secret with its middle hidden, so that two of them can be told apart; a short one is hidden whole
    proc mask_middle {value} {
        set n [string length $value]
        set dots "\u2022\u2022\u2022\u2022\u2022\u2022\u2022\u2022"
        if {$n < 8} { return $dots }
        set keep [expr {$n >= 16 ? 4 : 2}]
        return "[string range $value 0 [expr {$keep - 1}]]$dots[string range $value end-[expr {$keep - 1}] end]"
    }

    # For Studio: {key value masked} of each variable that .env set
    proc partly_masked {} {
        variable loaded
        set out [list]
        foreach k [lsort [dict keys $loaded]] {
            set v [loaded_value $k]
            set secret [expr {[_is_sensitive_key $k] && $v ne ""}]
            lappend out [dict create key $k value [if {$secret} {mask_middle $v} else {set v}] masked $secret]
        }
        return $out
    }

    # H-03 private permissions
    proc ensure_private_dir {dir} {
        file mkdir $dir
        catch {file attributes $dir -permissions 0700}
    }

    # A file for its owner only. (A folder that was there keeps its permissions)
    proc write_private_file {path content} {
        if {![file isdirectory [file dirname $path]]} { ensure_private_dir [file dirname $path] }
        set fh [open $path {WRONLY CREAT TRUNC} 0600]
        ::lyn::util::text_file $fh
        puts -nonewline $fh $content
        close $fh
        catch {file attributes $path -permissions 0600}
    }
}

namespace eval ::lyn::config {
    variable store [dict create]

    proc reset {} {
        variable store
        set store [dict create]
    }

    proc set_val {dotPath val} {
        variable store
        dict set store $dotPath $val
    }

    proc get {dotPath {default ""}} {
        variable store
        if {[dict exists $store $dotPath]} { return [dict get $store $dotPath] }
        return $default
    }

    proc has {dotPath} {
        variable store
        return [dict exists $store $dotPath]
    }

    proc load {dictVal} {
        variable store
        set store $dictVal
    }

    proc merge {dictVal} {
        variable store
        dict for {k v} $dictVal { dict set store $k $v }
    }
}
