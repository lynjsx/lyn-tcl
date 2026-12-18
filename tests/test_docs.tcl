# tests/test_docs.tcl — The code in README.md, docs/*.md and llms.txt. The files that one guide shows are one app: it has
# to pass `lynt check`, start, and answer on every page.

namespace eval ::lyntest {
    proc _doc_read {file} {
        set fh [open [file join [::lyn::root_dir] $file]]
        fconfigure $fh -encoding utf-8
        set text [read $fh]
        close $fh
        return $text
    }

    proc _doc_files {} {
        set out [list README.md llms.txt]
        foreach f [lsort [glob -directory [file join [::lyn::root_dir] docs] *.md]] { lappend out docs/[file tail $f] }
        return $out
    }

    # The blocks of code: {language line code …}
    proc _doc_blocks {text} {
        set out [list]
        set lang ""; set n 0
        foreach line [split $text \n] {
            incr n
            if {$lang eq "" && [regexp {^```(\S*)\s*$} $line -> lang]} {
                if {$lang eq ""} { error "line $n: a block without a language" }
                set at $n; set code [list]
            } elseif {$lang ne "" && $line eq "```"} {
                lappend out $lang $at [join $code \n]
                set lang ""
            } elseif {$lang ne ""} {
                lappend code $line
            }
        }
        if {$lang ne ""} { error "line $at: the block is never closed" }
        return $out
    }

    # The files that the blocks of a guide make: {path content …}. Blocks for the same .tcl file belong together.
    proc _doc_project {file text} {
        set files [dict create]
        foreach {lang at code} [_doc_blocks $text] {
            if {$lang in {bash text}} { continue }
            if {$lang eq "json"} {
                if {[catch {::lyn::json::parse $code} err]} { error "$file:$at: $err" }
                if {[regexp {"(bootstrap|sources|pages)"} $code]} { dict set files lyn.json $code }
                continue
            }
            if {![regexp {^\s*(?:#|//|--|<!--)\s+([\w./~\[\]-]+\.\w+)} $code -> path]} {
                error "$file:$at: the first line has to be a comment with the name of the file, not: [lindex [split $code \n] 0]"
            }
            # Files of the system or of an editor aren't part of the app
            if {[string match {[/~]*} $path]} { continue }
            if {[dict exists $files $path]} {
                if {![string match *.tcl $path]} { error "$file:$at: $path is in this guide twice" }
                dict append files $path "\n\n$code"
            } else {
                dict set files $path $code
            }
            if {[string match *.tcl $path] && ![info complete $code]} { error "$file:$at: a bracket is never closed" }
        }
        return $files
    }

    proc _doc_lynt {args} { return [exec [info nameofexecutable] [file join [::lyn::root_dir] bin lynt] {*}$args 2>@1] }

    proc _doc_lynt_try {args} {
        if {[catch {_doc_lynt {*}$args} out]} { regsub {\nchild process exited abnormally$} $out "" out }
        return $out
    }

    # A page for each component that the guide shows, so that they are all drawn: /try/Name
    proc _doc_try {files} {
        set out "namespace eval tried {\n"
        dict for {path code} $files {
            if {![string match ui/components/*.lynt $path]} { continue }
            foreach {_ name params} [regexp -all -inline -line {^\s*proc ([A-Z]\w*) (\S+|\{.*\}) \{$} $code] {
                set given ""; set inside ""
                foreach p [lindex $params 0] {
                    if {[llength $p] > 1} { continue }
                    lassign [split $p :] n type
                    if {$n eq "children"} { set inside "<i>inside</i>"; continue }
                    append given " $n=[dict get {"" "{() => 1}" string "\"some\"" int "{3}" double "{1.5}" bool "{true}"} $type]"
                }
                append out "    # @Route(\"/try/$name\")\n    proc Try$name {} { return (<main><$name$given>$inside</$name></main>) }\n"
            }
        }
        return "$out}\n"
    }

    # Writes the app of a guide to a folder of its own, and gives that folder
    proc _doc_app {file text} {
        set files [_doc_project $file $text]
        set n 0
        foreach path [dict keys $files] { incr n [string match *.lynt $path] }
        if {[string match "*ui/components/*" [dict keys $files]]} { dict set files ui/pages/tried.lynt [_doc_try $files]; incr n }
        # What the guide shows as plain Tcl is loaded too, also where it leaves that to the reader
        set boot [expr {[dict exists $files bootstrap.tcl] ? [dict get $files bootstrap.tcl] : ""}]
        foreach path [dict keys $files *.tcl] {
            if {$path eq "bootstrap.tcl" || [string match tests/* $path]} { continue }
            set word [expr {[string match */* $path] ? [file dirname $path] : [file rootname $path]}]
            if {![regexp "\\m$word\\M" $boot]} { append boot "\nsource \[file join \[file dirname \[info script\]\] $path\]" }
        }
        if {$boot ne ""} { dict set files bootstrap.tcl $boot }
        if {![dict exists $files lyn.json]} {
            dict set files lyn.json [expr {[dict exists $files bootstrap.tcl] ? {{"bootstrap": "bootstrap.tcl"}} : "{}"}]
        }
        if {$file ne "README.md"} {
            dict set files .env "APP_KEY=[string repeat k 40]\nDB_DSN=sqlite:database/app.sqlite\nS3_KEY=k\nS3_SECRET=s\nGITHUB_ID=i\nGITHUB_SECRET=s\nMAIL_PASSWORD=p\nREDIS_PASSWORD=\"redis pass\""
        }
        if {[dict exists $files bootstrap.tcl]} {
            # No Redis here: the stand-in listens elsewhere
            dict set files bootstrap.tcl [string map [list "127.0.0.1 6379" "127.0.0.1 [dict get [stand_ins] redis]"] [dict get $files bootstrap.tcl]]
        }
        set config [dict get $files lyn.json]
        dict unset files lyn.json
        return [list [make_project $files $config] $n $files]
    }

    foreach _f [_doc_files] {
        test_case "Docs: the code in $_f makes an app that passes the check, and its pages open" [string map [list @FILE@ $_f] {
            clean_slate
            lassign [_doc_app @FILE@ [_doc_read @FILE@]] dir n files
            if {[dict size $files] == 0} { return }
            assert_eq [string map [list $dir/ ""] [_doc_lynt_try check $dir]] "OK: $n .lynt file(s) checked with 0 errors."
            if {[file isdirectory [file join $dir database migrations]]} { _doc_lynt migrate $dir }
            foreach path [dict keys $files] {
                if {![string match tests/*.tcl $path]} { continue }
                set ::env(LYN_TCL) [::lyn::root_dir]
                assert_contains [exec [info nameofexecutable] [file join $dir $path] 2>@1] ok $path
            }
            set uris [list]
            foreach p [dict get [::lyn::json::parse_plain [_doc_lynt list $dir --json]] pages] {
                if {![regexp {[:\{*]} [dict get $p path]]} { lappend uris [dict get $p path] {} }
            }
            with_server $dir {
                foreach page [drive $url $uris] {
                    assert_eq [dict get $page errors] "" [dict get $page uri]
                    assert_true {[dict get $page status] < 500} "[dict get $page uri]: [dict get $page status]"
                }
            }
        }]
    }

    # The anchors that GitHub gives to the headings of a guide
    proc _doc_anchors {text} {
        set out [list]
        regsub -all -line {^```(?:.|\n)*?^```$} $text "" text
        foreach {_ h} [regexp -all -inline -line {^#+ (.*)$} $text] {
            regsub -all {[^\w\s-]} [string tolower $h] "" h
            lappend out [string map {" " -} [string trim $h]]
        }
        return $out
    }

    test_case "Docs: names of Lyn, commands of lynt, links and anchors exist" {
        clean_slate
        regexp {proc main .*?\n    \}\n} [_doc_read bin/lynt] main
        set commands [list]
        foreach {_ names} [regexp -all -inline -line {^            ([a-z][\w: -]*?) \{} $main] { foreach n $names { if {$n ne "-"} { lappend commands $n } } }
        set wrong [list]
        foreach f [_doc_files] {
            set text [_doc_read $f]
            foreach name [lsort -unique [regexp -all -inline {::lyn::[a-z_0-9]+(?:::[a-z_0-9]+)+} $text]] {
                if {[info commands $name] eq "" && ![info exists $name]} { lappend wrong "$f: there is no $name" }
            }
            foreach {_ name} [regexp -all -inline {(?:^|[\s`/&(])lynt ([a-z]+(?::[a-z]+)?)} $text] {
                if {$name ni $commands} { lappend wrong "$f: there is no `lynt $name`" }
            }
            foreach {_ link} [regexp -all -inline {\]\(([^)\s]+)\)} $text] {
                if {[regsub {^https://raw.githubusercontent.com/lynjsx/lyn-tcl/main/} $link ../ link] && $f eq "llms.txt"} { regsub {^../} $link "" link }
                if {[regexp {^https?:} $link]} { continue }
                lassign [split $link #] to anchor
                set path [expr {$to eq "" ? $f : [file join [file dirname $f] $to]}]
                if {![file exists [file join [::lyn::root_dir] $path]]} { lappend wrong "$f: $link leads nowhere"; continue }
                if {$anchor ne "" && $anchor ni [_doc_anchors [_doc_read $path]]} { lappend wrong "$f: $link has no such heading" }
            }
        }
        assert_eq [join $wrong \n] ""
    }

    test_case "Docs: a block that doesn't name its file is an error, and so is a file twice" {
        set f "```"
        assert_eq [dict keys [_doc_project x.md "${f}tcl\n# bootstrap.tcl\nset a 1\n$f\n${f}bash\nls\n$f"]] bootstrap.tcl
        assert_throws { _doc_project x.md "Text\n${f}tcl\nset a 1\n$f" } "x.md:2: the first line has to be a comment"
        assert_throws { _doc_project x.md "${f}tcl\n# a.lynt\n$f\n${f}tcl\n# a.lynt\n$f" } "twice"
        assert_throws { _doc_project x.md "$f\nset a 1\n$f" } "without a language"
        assert_throws { _doc_project x.md "${f}json\n{\"a\": }\n$f" } "x.md:1"
    }

    # What a page shows after each step
    proc _doc_seen {page} {
        assert_eq [dict get $page errors] "" [dict get $page uri]
        set out [list]
        foreach s [dict get $page seen] { lappend out [plain_text [dict get $s html]] }
        return $out
    }

    test_case "Docs: the example in README works: notes are added, checked and kept, and the delivery is asked for" {
        clean_slate
        lassign [_doc_app README.md [_doc_read README.md]] dir
        with_server $dir {
            lassign [drive $url {/ {{{input[name="note"]} "Buy tea"} =Add =More =More =More =More =Ask =Change}}] page
            set seen [_doc_seen $page]
            assert_eq [lindex $seen 0] "Notes Add 1 items More Ask"
            assert_contains [lindex $seen 2] "Add Buy tea 1 items"
            assert_contains [lindex $seen 7] "Buy tea Free delivery in 2 days Change"
            assert_contains [lindex $seen 8] "5 items More Ask"
            lassign [drive $url {/ {{{input[name="note"]} " "} =Add}}] page
            set seen [_doc_seen $page]
            assert_contains [lindex $seen 0] "Buy tea" "kept"
            assert_contains [lindex $seen 2] "The note field is required."
        }
    }

    test_case "Docs: the snippets do what they say" {
        clean_slate
        lassign [_doc_app docs/snippets.md [_doc_read docs/snippets.md]] dir
        set steps {
            /counter {=+ =+ =−}
            /contact {{{input[name="email"]} nobody} =Send {{input[name="email"]} a@example.com} {{textarea[name="text"]} "Is there any tea left?"} =Send}
            /teas {{{input[type="search"]} SEN} {{input[type="search"]} x}}
            /remove {{=Delete account} =Cancel {=Delete account} =Delete}
            /info {=price =reviews}
            /info?tab=price {}
            /theme {=Dark =Light}
            /log {=More =More}
            /articles {}
        }
        with_server $dir {
            foreach page [drive $url $steps] { set shown([dict get $page uri]) [_doc_seen $page] }
            assert_eq $shown(/counter) {{− 0 +} {− 1 +} {− 2 +} {− 1 +}}
            assert_contains [lindex $shown(/contact) 2] "The email field must be a valid email address."
            assert_contains [lindex $shown(/contact) 2] "The text field is required."
            assert_eq [lindex $shown(/contact) end] "Thank you"
            assert_eq $shown(/teas) {{Assam Darjeeling Earl Grey Sencha} Sencha {Nothing found}}
            assert_contains [lindex $shown(/remove) 1] "Are you sure?"
            assert_not_contains [lindex $shown(/remove) 2] "Are you sure?"
            assert_contains [lindex $shown(/remove) 4] "Deleted"
            assert_eq $shown(/info) {{about price reviews About us} {about price reviews Prices} {about price reviews Reviews}}
            assert_eq $shown(/info?tab=price) {{about price reviews Prices}}
            assert_eq $shown(/theme) {Dark Light Dark}
            assert_contains [lindex $shown(/log) 2] "Entry 11 Entry 12"
            assert_eq $shown(/articles) {{}} "no button without the permission"
            assert_eq [exec curl -s $url/api/sales] {[{"month":"May","total":120},{"month":"June","total":95}]}
            set res [exec curl -si $url/sales.csv]
            assert_contains $res "text/csv; charset=utf-8"
            assert_contains $res {attachment; filename="sales.csv"}
            assert_contains $res "month,total\nMay,120"
        }
    }
}
