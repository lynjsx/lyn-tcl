# lib/lyn/project.tcl — LynProject (`lyn.json`, .lynt discovery, incremental .lyn-cache, check & refresh)

namespace eval ::lyn::project {
    variable last_refresh_ms 0
    # The last time .lynt files were compiled: {durationMs compiledFiles totalFiles time timestamp}
    variable last_compile ""
    # What was said about a lyn.json already: each line once in a process
    variable told [dict create]

    # A setting of lyn.json: {value} when it is right, else {} and what it must be in `what`
    proc _setting {key type v whatVar} {
        upvar 1 $whatVar what
        set path [expr {$type eq "string" && ![regexp {[\x00-\x1f]} $v]}]
        set none [expr {$type eq "string" && $v eq ""}]
        switch -- $key {
            name {
                set what "the app's name, a text"
                if {$type eq "string" && [string trim $v] ne ""} { return [list [regsub -all {\s+} [string trim $v] " "]] }
            }
            sources {
                set what "an object of folders and their namespaces, {\"ui\": \"app\"}, or a list of folders"
                set out [dict create]
                if {$type eq "object"} {
                    dict for {dir ns} $v {
                        if {$dir eq "" || [::lyn::json::jtype $ns] ni {string null}} { return [list] }
                        dict set out $dir [::lyn::json::jval $ns]
                    }
                } elseif {$type eq "array"} {
                    foreach dir $v {
                        if {[::lyn::json::jtype $dir] ne "string" || [::lyn::json::jval $dir] eq ""} { return [list] }
                        dict set out [::lyn::json::jval $dir] ""
                    }
                } else {
                    return [list]
                }
                return [list $out]
            }
            pages {
                set what "a folder, or false for none"
                if {$type eq "bool" && !$v} { return [list ""] }
                if {$path} { return [list $v] }
            }
            extension {
                set what "\"[join $::lyn::sources::extensions {" or "}]\""
                if {$type eq "string" && $v in $::lyn::sources::extensions} { return [list $v] }
            }
            public - bootstrap {
                set what [expr {$key eq "public" ? "a folder" : "the path of a Tcl file"}]
                if {$path} { return [list $v] }
            }
            components - cache - migrations - database {
                set what [expr {$key eq "database" ? "the path of a SQLite file" : "a folder"}]
                if {$path && !$none} { return [list $v] }
            }
            boot {
                set what "the name of a procedure"
                if {$type eq "string"} { return [list $v] }
            }
            navigation {
                set what "\"spa\" or \"mpa\""
                # "ssr" was another name for it
                if {$type eq "string" && $v in {spa mpa ssr}} { return [list [string map {ssr mpa} $v]] }
            }
            port {
                set what "a port number, 1 to 65535"
                if {$type in {int string} && [regexp {^[1-9][0-9]{0,4}$} $v] && $v <= 65535} { return [list $v] }
            }
        }
        return [list]
    }

    # lyn.json with its defaults. `given`: the keys it has; `problems`: {key line message …} of those that are wrong, whose
    # default is used; `notices`: one line for each old key or folder. Without its sources there is no app, and without its
    # bootstrap file it would run without its sign-in and access rules: those two are errors.
    proc load_config {rootDir} {
        set cfg [dict create name "" sources [dict create ui app] pages ui/pages components ui/components extension [lindex $::lyn::sources::extensions 0] public public cache .lyn-cache \
            navigation spa bootstrap "" boot "" database database/app.sqlite migrations database/migrations port 8080 \
            given [list] problems [list] notices [list]]
        set cfgPath [file join $rootDir lyn.json]
        if {![file isfile $cfgPath]} { return $cfg }
        # Some Windows editors start a file with a mark
        set raw [string trimleft [_read $cfgPath] \ufeff]
        if {[catch {::lyn::json::parse $raw} typed]} { error "$cfgPath: $typed" }
        if {[::lyn::json::jtype $typed] ne "object"} { error "$cfgPath: expected an object, {\"pages\": \"ui/pages\"}" }
        set given [list]; set problems [list]; set notices [list]
        dict for {key value} [::lyn::json::jval $typed] {
            if {![dict exists $cfg $key] || $key in {given problems notices}} { continue }
            set type [::lyn::json::jtype $value]
            if {$type eq "null"} { continue }
            set right [_setting $key $type [::lyn::json::jval $value] what]
            if {[llength $right]} {
                dict set cfg $key [lindex $right 0]
                lappend given $key
                continue
            }
            if {$key in {sources bootstrap}} { error "$cfgPath: \"$key\" must be $what" }
            lappend problems $key [_line_of $raw $key] "\"$key\" must be $what"
        }
        if {[dict get $cfg bootstrap] eq "bootstrap.tcl"} {
            lappend notices "lyn.json: the bootstrap file now goes in app/: \"bootstrap\": \"app/boot.tcl\""
        }
        if {"boot" in $given} { lappend notices "lyn.json: \"boot\" isn't needed any more: call the procedure ::app::boot" }
        foreach {key value} [list given $given problems $problems notices $notices] { dict set cfg $key $value }
        return $cfg
    }

    # The line of a key in the text of lyn.json
    proc _line_of {raw key} {
        if {![regexp -indices "\"$key\"\\s*:" $raw at]} { return 1 }
        return [expr {[regexp -all \n [string range $raw 0 [lindex $at 0]]] + 1}]
    }

    # Says a line about lyn.json on the error output, once
    proc _tell {line} {
        variable told
        if {[dict exists $told $line]} { return }
        dict set told $line 1
        catch {puts stderr $line}
    }

    proc new {rootDir} {
        set norm [file normalize $rootDir]
        set cfg [load_config $norm]
        foreach line [dict get $cfg notices] { _tell $line }
        foreach {key line message} [dict get $cfg problems] { _tell "[file join $norm lyn.json]: $message (the default is used)" }
        ::lyn::env::load [file join $norm .env]
        foreach {field key} {publicDir public cacheDir cache bootstrapFile bootstrap} {
            set $field [expr {[dict get $cfg $key] ne "" ? [file normalize [file join $norm [dict get $cfg $key]]] : ""}]
        }
        if {$bootstrapFile ne "" && ![file isfile $bootstrapFile]} { error "[file join $norm lyn.json]: there is no bootstrap file [dict get $cfg bootstrap]" }
        return [dict create \
            rootDir $norm \
            config $cfg \
            publicDir $publicDir \
            cacheDir $cacheDir \
            bootstrapFile $bootstrapFile \
            bootProc [dict get $cfg boot] \
            mtimes [dict create] \
            compiledFiles [dict create] \
            routes [::lyn::routing::new_table] \
        ]
    }

    # The app's name, the title of a page that has none: lyn.json's, APP_NAME, or the folder's
    proc app_name {proj} {
        foreach name [list [dict get $proj config name] [::lyn::env::get APP_NAME ""]] { if {[string trim $name] ne ""} { return $name } }
        return [file tail [dict get $proj rootDir]]
    }

    # A folder that lyn.json names, or a file in it, as a full path
    proc path_of {proj key args} { return [file normalize [file join [dict get $proj rootDir] [dict get $proj config $key] {*}$args]] }

    # A path as it is said to people: from the project's folder when it is in it
    proc short_path {proj path} {
        set root [dict get $proj rootDir]/
        return [if {[string first $root $path] == 0} {string range $path [string length $root] end} else {set path}]
    }

    # The Tcl namespace of the files in a folder: a source folder's and the folders below it, app::pages for ui/pages
    proc namespace_of {proj dir} {
        set root [dict get $proj rootDir]
        set dir [file normalize [file join $root $dir]]
        set best ""; set found app
        dict for {source ns} [dict get $proj config sources] {
            set at [file normalize [file join $root $source]]
            if {($dir eq $at || [string first $at/ $dir] == 0) && [string length $at] > [string length $best]} {
                set best $at
                set words [list]
                foreach w [split [string map {\\ :: . ::} $ns] :] { if {$w ne ""} { lappend words $w } }
                foreach w [file split [string range $dir [string length $at/] end]] { lappend words $w }
                set found [list]
                foreach w $words {
                    set w [regsub -all {[^a-z0-9_]+} [string tolower $w] _]
                    if {$w ne ""} { lappend found $w }
                }
                set found [expr {[llength $found] ? [join $found ::] : "app"}]
            }
        }
        return $found
    }

    # The database of a project: DB_DSN of the environment or .env, else "database" in lyn.json. A relative file counts from
    # the project's folder
    proc database_dsn {proj} {
        set dsn [::lyn::env::get DB_DSN ""]
        if {$dsn eq ""} { set dsn [dict get $proj config database] }
        # ("database": "" is an app that has none: it starts, and a query says that there is nothing to open)
        set path [if {$dsn eq ""} {set dsn} else {::lyn::db::path_of $dsn}]
        return [expr {$path eq ":memory:" ? "sqlite::memory:" : "sqlite:[file join [dict get $proj rootDir] $path]"}]
    }

    # `seen`: the folders so far as they really are, for a link that leads back up
    proc _scan_sources {dir outVar {seen {}}} {
        upvar 1 $outVar out
        if {![file isdirectory $dir]} { return }
        set real [file dirname [file normalize [file join $dir x]]]
        if {$real in $seen} { return }
        lappend seen $real
        foreach entry [lsort [glob -nocomplain -directory $dir *]] {
            set tail [file tail $entry]
            if {[string index $tail 0] eq "."} { continue }
            if {[file isdirectory $entry]} {
                _scan_sources $entry out $seen
            } elseif {[::lyn::sources::is $tail]} {
                lappend out $entry
            }
        }
    }

    proc discover_source_files {proj} {
        set root [dict get $proj rootDir]
        set cfg [dict get $proj config]
        set seen [dict create]
        set files [list]
        set dirs [dict keys [dict get $cfg sources]]
        if {[dict get $cfg pages] ne ""} { lappend dirs [dict get $cfg pages] }
        foreach relDir $dirs {
            set found [list]
            _scan_sources [file normalize [file join $root $relDir]] found
            foreach f $found {
                if {![dict exists $seen $f]} { dict set seen $f 1; lappend files $f }
            }
        }
        # A new file in an editor, or one that the generators are about to write
        variable unsaved
        dict for {f _} $unsaved {
            if {[dict exists $seen $f] || ![::lyn::sources::is $f]} { continue }
            foreach relDir $dirs {
                if {[string first [file normalize [file join $root $relDir]]/ $f] == 0 && ![dict exists $seen $f]} { dict set seen $f 1; lappend files $f }
            }
        }
        return [lsort $files]
    }

    # Text of files that an editor holds and hasn't saved: {path text …}
    variable unsaved [dict create]

    proc _read {path} {
        variable unsaved
        if {[dict exists $unsaved $path]} { return [dict get $unsaved $path] }
        set fh [open $path r]
        ::lyn::util::text_file $fh
        set text [read $fh]
        close $fh
        return $text
    }

    # What the project's own Tcl files define, read from their text: the .lynt files may use it.
    # {procs spaces functions components middlewares words open}
    #   words: every word in them, for names that are registered from a list
    #   open: what can't be known from the text (packages: commands; middlewares: computed names)
    proc scan_tcl {proj} {
        set procs [list]
        set spaces [list]
        set words [dict create]
        set open [list]
        set literal [dict create rpc [list] component [list] middleware [list]]
        foreach f [_tcl_files [dict get $proj rootDir] [dict get $proj cacheDir]] {
            set text [_read $f]
            foreach {_ n} [regexp -all -inline -line {^\s*proc\s+([^\s\u007b\u007d]+)} $text] { lappend procs [namespace tail $n] }
            foreach {_ n} [regexp -all -inline {namespace\s+eval\s+([A-Za-z0-9_:]+)} $text] { lappend spaces [string trim $n :] }
            foreach {_ kind n} [regexp -all -inline {::lyn::(rpc|component|middleware)::register(?:_named)?\s+(\S+)} $text] {
                set n [string trim $n "\"\u007b\u007d"]
                if {[regexp {[$\[]} $n]} { lappend open $kind } else { dict lappend literal $kind $n }
            }
            foreach {_ pkg} [regexp -all -inline {package\s+require\s+(?:-exact\s+)?(\S+)} $text] {
                if {$pkg ni {Tcl sqlite3}} { lappend open commands }
            }
            foreach w [regexp -all -inline {[A-Za-z_][A-Za-z0-9_\-]*} $text] { dict set words $w 1 }
        }
        return [dict create procs [lsort -unique $procs] spaces [lsort -unique $spaces] functions [dict get $literal rpc] \
            components [dict get $literal component] middlewares [dict get $literal middleware] words $words open [lsort -unique $open]]
    }

    proc _tcl_files {dir skip {depth 0}} {
        # (a folder that only another user may look into, such as a database server's, has no code of the app)
        if {[catch {glob -nocomplain -types f -directory $dir *.tcl} out]} { return [list] }
        if {$depth < 6} {
            foreach d [glob -nocomplain -types d -directory $dir *] {
                if {[file tail $d] in {node_modules tests test vendor} || $d eq $skip} { continue }
                lappend out {*}[_tcl_files $d $skip [expr {$depth + 1}]]
            }
        }
        return $out
    }

    proc _compile {proj errorsVar} {
        upvar 1 $errorsVar errors
        set files [list]
        foreach f [discover_source_files $proj] {
            if {[catch {::lyn::compiler::parse_source [_read $f] $f} parsed opts]} {
                lappend errors [_error_dict $f $parsed $opts]
            } else {
                lappend files $parsed
            }
        }
        # Names in a file that can't be read would all be unknown
        if {[llength $errors] > 0} { return [list $files [list]] }
        set compiled [::lyn::compiler::link $files errors [scan_tcl $proj]]
        _check_layout $proj $compiled errors
        _check_tcl_attributes $proj errors
        return [list $files $compiled]
    }

    proc _error_dict {file msg opts} {
        set ec [dict get $opts -errorcode]
        if {[lindex $ec 0] ne "LYN_COMPILE_ERROR"} { return -options $opts $msg }
        return [dict create file [lindex $ec 1] line [lindex $ec 2] column [lindex $ec 3] message $msg]
    }

    # The component's part in the project's pages: {kind pattern}, kind is page, layout, not_found or "".
    # For a layout the second one is its folder below the pages
    proc _page_role {proj file comp} {
        set rel [dict get $proj config pages]
        if {$rel eq "" || [llength [dict get $comp attrs routes]] > 0} { return [list "" ""] }
        set dir [file normalize [file join [dict get $proj rootDir] $rel]]
        if {![::lyn::util::is_below $dir $file]} { return [list "" ""] }
        set rel [string range $file [expr {[string length $dir] + 1}] end]
        set base [string tolower [file rootname [file tail $rel]]]
        if {$base eq "layout"} { return [list layout [string trimleft [file dirname $rel] .]] }
        if {$base in {not_found 404 notfound}} { return [list not_found ""] }
        return [list page [::lyn::routing::file_path_to_pattern $rel]]
    }

    # The layouts around a page, the outermost first: those of its folder and the ones above, or the top one
    # for a page that isn't in the pages folder
    proc _layouts_for {proj layouts page} {
        set dir [file normalize [file join [dict get $proj rootDir] [dict get $proj config pages]]]
        set folder ""
        if {[dict exists $page sourceFile] && [::lyn::util::is_below $dir [dict get $page sourceFile]]} {
            set folder [file dirname [string range [dict get $page sourceFile] [expr {[string length $dir] + 1}] end]]
        }
        set out [list]
        set at ""
        foreach part [concat [list ""] [file split $folder]] {
            if {$part ne "."} { set at [file join $at $part] }
            if {[dict exists $layouts $at] && [dict get $layouts $at] ni $out} { lappend out [dict get $layouts $at] }
        }
        return $out
    }

    # In a .tcl file an attribute is only a comment: whoever wrote one above a proc believes that it's guarded
    proc _check_tcl_attributes {proj errorsVar} {
        upvar 1 $errorsVar errors
        foreach f [_tcl_files [dict get $proj rootDir] [dict get $proj cacheDir]] {
            set n 0
            set found [list]
            foreach line [split [_read $f] \n] {
                incr n
                if {[regexp {^\s*(#.*)$} $line -> comment]} {
                    if {[::lyn::compiler::_attribute_in $comment] ne ""} { lappend found $n $comment }
                } elseif {[string trim $line] ne ""} {
                    if {[regexp {^\s*proc\s} $line]} {
                        foreach {at comment} $found {
                            _add_error errors [dict create file $f line $at] "$comment does nothing in a .tcl file: move the proc to a .[dict get $proj config extension] file, or give `attributes` when you register it"
                        }
                    }
                    set found [list]
                }
            }
        }
    }

    proc _check_layout {proj compiled errorsVar} {
        upvar 1 $errorsVar errors
        set seen [dict create]
        set all [dict create]
        set layouts [dict create]
        set missing ""
        foreach f $compiled {
            set pages 0
            foreach c [dict get $f components] {
                foreach {kind pattern} [_page_role $proj [dict get $f file] $c] {}
                # (one that exists twice is here two times, and the compiler has said so)
                set own "[dict get $c name] in [short_path $proj [dict get $c file]]"
                if {[dict exists $all $own]} { continue }
                dict set all $own 1
                set paths [list]
                foreach r [dict get $c attrs routes] { if {![dict get $r isEndpoint]} { lappend paths [::lyn::routing::normalize_pattern [dict get $r path]] } }
                # Guards are asked when a page is opened, not when a component is drawn inside one
                if {$kind ne "page" && [llength $paths] == 0} {
                    set word [::lyn::compiler::_guard_of [dict get $c attrs]]
                    if {$word ne ""} {
                        _add_error errors $c "@$word guards nothing here: [dict get $c name] isn't a page. Guard the page and the functions that it calls, or hide markup with <div permission=\"…\">"
                    }
                }
                if {$kind ne ""} {
                    if {[incr pages] > 1} {
                        _add_error errors $c "This file has two components. A page file holds one; put <[dict get $c name] /> in a file outside [dict get $proj config pages], or give it its own # @Route(\"/...\")"
                        continue
                    }
                    if {$kind eq "page"} { lappend paths $pattern }
                }
                foreach path $paths {
                    if {[dict exists $seen $path]} { _add_error errors $c "The address $path already belongs to [dict get $seen $path]" }
                    dict set seen $path $own
                }
                if {$kind eq "not_found"} {
                    if {$missing ne ""} { _add_error errors $c "One page is enough for what isn't found, and $missing is it already" }
                    set missing $own
                }
                if {$kind eq "layout"} {
                    # (layout.lynt beside layout.ltcl)
                    if {[dict exists $layouts $pattern]} { _add_error errors $c "One layout is enough for a folder, and [dict get $layouts $pattern] is it already" }
                    dict set layouts $pattern $own
                    set has 0
                    foreach p [dict get $c params] { if {[dict get $p name] eq "children"} { set has 1 } }
                    if {!$has || (![dict get $c childrenPlain] && ![dict get $c childrenInside])} {
                        _add_error errors $c "A layout shows the page: proc [dict get $c name] {children} { ... {\$children} ... }"
                    } elseif {[dict get $c isInteractive] && [dict get $c owner]} {
                        _add_error errors $c "A layout can't show {\$children} in a part that changes with its state: the browser doesn't have the page's markup. Show it outside that part."
                    }
                }
            }
        }
    }

    proc _add_error {errorsVar comp msg} {
        upvar 1 $errorsVar errors
        lappend errors [dict create file [dict get $comp file] line [dict get $comp line] column 1 message "[dict get $comp file]:[dict get $comp line]:1: $msg"]
    }

    # Every error in the .lynt files, without putting them to work
    proc check {proj} {
        set errors [list]
        set cfgPath [file join [dict get $proj rootDir] lyn.json]
        foreach {key line message} [dict get $proj config problems] {
            _add_error errors [dict create file $cfgPath line $line] $message
        }
        # (apart, because the compiler stops where it finds some)
        set found [list]
        foreach {files compiled} [_compile $proj found] {}
        set stopped [expr {[llength $files] == 0 || ([llength $found] && ![llength $compiled])}]
        lappend errors {*}$found
        if {$stopped} { return $errors }
        set scan [scan_tcl $proj]
        foreach f $files {
            ::lyn::compiler::check_tcl $f [dict get $scan procs] errors [expr {"commands" in [dict get $scan open]}]
            foreach p [dict get $f procs] {
                foreach m [dict get $p attrs middlewares] {
                    if {$m in [dict get $scan middlewares] || [dict exists $scan words $m] || "middleware" in [dict get $scan open]} { continue }
                    if {[::lyn::middleware::get_named $m] ne ""} { continue }
                    _add_error errors $p "Middleware '$m' isn't registered anywhere, so [dict get $p name] would refuse every request"
                }
            }
        }
        return [lsort -unique -command ::lyn::project::_error_order $errors]
    }

    proc _error_order {a b} {
        foreach k {file line column message} {
            set c [expr {$k in {line column} ? [dict get $a $k] - [dict get $b $k] : [string compare [dict get $a $k] [dict get $b $k]]}]
            if {$c != 0} { return [expr {$c < 0 ? -1 : 1}] }
        }
        return 0
    }

    # Compiles the .lynt files when one changed, appeared or went away, and puts them to work: routes,
    # components, server functions. They are compiled together, because they use each other.
    proc refresh {projVar {force 0}} {
        upvar 1 $projVar proj
        variable last_refresh_ms
        set t0 [clock milliseconds]
        set old [dict get $proj mtimes]
        set mtimes [dict create]
        set changed 0
        foreach f [discover_source_files $proj] {
            if {![file isfile $f]} { continue }
            # Size too: two saves may fall in one second
            set mt [list [file mtime $f] [file size $f]]
            dict set mtimes $f $mt
            if {![dict exists $old $f] || [dict get $old $f] ne $mt} { incr changed }
        }
        foreach f [dict keys $old] { if {![dict exists $mtimes $f]} { incr changed } }
        if {$force} { set changed [dict size $mtimes] }
        if {!$changed && !$force} { return [list 0 [expr {[clock milliseconds] - $t0}]] }

        set errors [list]
        foreach {files compiled} [_compile $proj errors] {}
        if {[llength $errors] > 0} {
            set e [lindex $errors 0]
            set msg [dict get $e message]
            if {[llength $errors] > 1} { append msg "\n(and [expr {[llength $errors] - 1}] more: run lynt check)" }
            return -code error -errorcode [list LYN_COMPILE_ERROR [dict get $e file] [dict get $e line] [dict get $e column]] $msg
        }

        # Out with what the files gave before, in with what they give now
        set routes [dict get $proj routes]
        dict set routes navigationMode [dict get $proj config navigation]
        dict set routes appName [app_name $proj]
        foreach k {pages endpoints} {
            set keep [list]
            foreach r [dict get $routes $k] { if {![dict exists $r compiled]} { lappend keep $r } }
            dict set routes $k $keep
        }
        foreach k {rootLayout notFound} {
            if {[dict exists $routes $k,compiled]} { dict set routes $k ""; dict unset routes $k,compiled }
        }
        ::lyn::compiler::unregister_all
        ::lyn::rpc::forget_calls
        set compiledFiles [dict create]
        set layouts [dict create]
        foreach f $compiled {
            dict set compiledFiles [dict get $f file] $f
            ::lyn::compiler::register_compiled_file $f routes
            foreach comp [dict get $f components] {
                foreach {kind pattern} [_page_role $proj [dict get $f file] $comp] {}
                set name [dict get $comp name]
                switch -- $kind {
                    layout {
                        dict set layouts $pattern $name
                        if {$pattern eq ""} { dict set routes rootLayout $name; dict set routes rootLayout,compiled 1 }
                    }
                    not_found { dict set routes notFound $name; dict set routes notFound,compiled 1 }
                    page {
                        set types [dict create]
                        foreach p [dict get $comp params] { dict set types [dict get $p name] [dict get $p type] }
                        ::lyn::routing::add_page routes [dict create pattern $pattern componentName $name layouts [list] \
                            attributes [dict get $comp attrs] sourceFile [dict get $f file] queryParams [dict get $comp params] \
                            paramTypes $types compiled 1]
                    }
                }
            }
        }

        # Pages without layouts of their own get those of their folders
        set rl [dict get $routes rootLayout]
        if {$rl ne ""} { dict set layouts "" $rl }
        set updatedPages [list]
        foreach p [dict get $routes pages] {
            if {[llength [dict get $p layouts]] == 0 && [dict get $p componentName] ne $rl} { dict set p layouts [_layouts_for $proj $layouts $p] }
            lappend updatedPages $p
        }
        dict set routes pages $updatedPages

        dict set proj mtimes $mtimes
        dict set proj compiledFiles $compiledFiles
        dict set proj routes $routes
        set last_refresh_ms [expr {[clock milliseconds] - $t0}]
        variable last_compile [dict create durationMs $last_refresh_ms compiledFiles $changed totalFiles [dict size $mtimes] \
            time [clock format [clock seconds] -format %H:%M:%S] timestamp [clock seconds]]
        return [list $changed $last_refresh_ms]
    }
}
