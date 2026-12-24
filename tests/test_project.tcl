# tests/test_project.tcl — A project and the command line: what `lynt new` writes, lyn.json in every state, old keys, odd folders,
# and what the generators make.

source [file join $_tests_dir contract.tcl]

namespace eval ::lyntest {
    # A command of lynt in this process: {code output}. One that stops with an error is {1 message}
    variable said [list]
    proc _heard {line} { variable said; lappend said $line }
    proc _lynt {args} {
        variable said [list]
        clean_slate
        ::lyn::db::reset
        rename ::lyn::cli::say ::lyn::cli::_say
        proc ::lyn::cli::say {line} { ::lyntest::_heard $line }
        set rc [catch {::lyn::cli::main $args} code]
        rename ::lyn::cli::say ""
        rename ::lyn::cli::_say ::lyn::cli::say
        ::lyn::db::reset
        if {$rc} { return [list 1 $code] }
        return [list $code [join $said \n]]
    }
    # Tcl 8.5 can't name a file with a character beyond the first 65536
    proc _beyond {} { return [expr {[package vcompare [info patchlevel] 8.6.10] >= 0 ? " [_emoji]" : ""}] }
    # The output of one that has to work
    proc _lynt_ok {args} {
        foreach {code out} [_lynt {*}$args] break
        if {$code != 0} { error "lynt $args: $out" }
        return $out
    }
    # And the message of one that has to stop
    proc _lynt_no {args} {
        foreach {code out} [_lynt {*}$args] break
        if {$code == 0} { error "lynt $args should have stopped: $out" }
        return $out
    }
    # The same as a program of its own, for what goes to the error output
    proc _lynt_program {args} {
        set rc [catch {exec [info nameofexecutable] [file join [::lyn::root_dir] bin lynt] {*}$args 2>@1} out]
        return [list $rc $out]
    }
    proc _files_of {dir {at ""}} {
        set out [list]
        foreach f [glob -nocomplain -tails -directory [file join $dir $at] * .*] {
            if {$f in {. ..}} { continue }
            set rel [if {$at eq ""} {set f} else {file join $at $f}]
            if {[file isdirectory [file join $dir $rel]]} { lappend out {*}[_files_of $dir $rel] } else { lappend out $rel }
        }
        return [lsort $out]
    }
    # What lyn.json with this text gives: {config notices-and-problems}
    proc _config {text {files {}}} {
        set dir [make_temp_dir config]
        put_file $dir lyn.json $text
        foreach {path content} $files { put_file $dir $path $content }
        set rc [catch {::lyn::project::load_config $dir} cfg opts]
        file delete -force $dir
        return -options $opts $cfg
    }

    # ------------------------------------------------------------------ lynt new

    test_case "lynt new: writes the standard layout, and an app that works" {
        set home [make_temp_dir new]
        set out [_lynt_ok new $home/my-shop --minimal]
        assert_eq [_files_of $home/my-shop] [lsort {.env .gitignore app/boot.tcl app/models/.gitkeep database/migrations/.gitkeep lyn.json public/style.css
            ui/components/Counter.lynt ui/pages/index.lynt ui/pages/layout.lynt}]
        foreach f [_files_of $home/my-shop] { assert_contains $out "  $f\n" "it says what it wrote" }
        assert_contains $out "Next:\n  cd $home/my-shop\n  [::lyn::cli::me] serve\n"
        assert_eq [get_file $home/my-shop/lyn.json] {{
    "name": "My Shop",
    "sources": {
        "ui": "app"
    },
    "pages": "ui/pages",
    "components": "ui/components",
    "extension": "lynt",
    "public": "public",
    "cache": ".lyn-cache",
    "navigation": "spa",
    "bootstrap": "app/boot.tcl",
    "database": "database/app.sqlite",
    "migrations": "database/migrations",
    "port": 8080
}
} "every key, in the order of docs/project-structure.md"
        assert_eq [get_file $home/my-shop/.gitignore] ".env\n.lyn-cache/\n/dist/\n/build/\ndatabase/*.sqlite*\n"
        set text [get_file $home/my-shop/.env]
        assert_true {[regexp {^APP_NAME="My Shop"\nAPP_ENV=development\nAPP_KEY=[0-9a-f]{64}\nDB_DSN=sqlite:database/app.sqlite\n$} $text]} "a key of its own, and nothing more"
        assert_eq [string range [file attributes $home/my-shop/.env -permissions] end-2 end] 600 "nobody else reads it"
        assert_eq [_lynt_ok check $home/my-shop] "OK: 3 source file(s) checked with 0 errors."
        assert_contains [_lynt_ok list $home/my-shop] "GET / -> Home"

        clean_slate
        set app [::lyn::app::new [dict create project [::lyn::project::new $home/my-shop]]]
        set res [::lyn::testing::get [::lyn::testing::tester_new $app] /]
        assert_eq [dict get $res status] 200
        assert_contains [dict get $res body] "<h1>My Shop</h1>"
        assert_eq [dict get [::lyn::testing::rpc [::lyn::testing::tester_new $app] square [list [::lyn::json::jint 7]]] body] {{"ok":true,"result":49}}
        ::lyn::db::reset
        file delete -force $home
    }

    test_case "lynt new: names and folders with anything in them" {
        set home [make_temp_dir new]
        foreach {folder name} [list "my shop" "My Shop" order_items "Order Items" "日本[_beyond]" "日本" "it's \"quoted\" \$x \[y\]" "It S Quoted X Y" ... "Lyn App"] {
            set shown [_lynt_ok new $home/$folder --minimal]
            set cfg [::lyn::project::load_config $home/$folder]
            assert_eq [dict get $cfg name] $name $folder
            assert_eq [lindex [_lynt check $home/$folder] 0] 0 $folder
            if {$folder eq "my shop"} { assert_contains $shown "cd '$home/my shop'" "ready to copy" }
        }
        _lynt_ok new $home/named "--name=</script> \"Tea\" \$HOME #1 日本"
        assert_eq [dict get [::lyn::project::load_config $home/named] name] "</script> \"Tea\" \$HOME #1 日本"
        clean_slate
        ::lyn::project::new $home/named
        assert_eq [::lyn::env::get APP_NAME] "</script> \"Tea\" \$HOME #1 日本" "the same out of .env"
        # Below folders that aren't there, from a folder that isn't this one, and up again
        _lynt_ok new $home/a/b/../c
        assert_true {[file isfile $home/a/c/lyn.json]}
        file delete -force $home
    }

    test_case "lynt: prints names for which the terminal has no characters" {
        set dir [make_project {app/boot.tcl "namespace eval app { proc boot {appId rootDir} { ::lyn::schedule::call 日本 {* * * * *} list } }"} {{"bootstrap": "app/boot.tcl"}}]
        set said [exec /usr/bin/env LC_ALL=en_US.ISO8859-1 [info nameofexecutable] [file join [::lyn::root_dir] bin lynt] schedule:list $dir]
        assert_contains $said "* * * * *"
        file delete -force $dir
    }

    test_case "lynt new: leaves a folder with something in it alone" {
        set home [make_temp_dir new]
        _lynt_ok new $home/app --minimal
        set before [get_file $home/app/.env]
        assert_contains [_lynt_no new $home/app] "already exists and is not empty"
        assert_eq [get_file $home/app/.env] $before "its key stays"
        put_file $home full/notes.txt mine
        assert_contains [_lynt_no new $home/full] "already exists and is not empty"
        assert_eq [_files_of $home/full] notes.txt
        put_file $home plain x
        assert_contains [_lynt_no new $home/plain] "is a file, not a folder"
        assert_contains [_lynt_no new] "Usage: lynt new <dir>"
        assert_contains [_lynt_no new ""] "Usage: lynt new <dir>"

        # What a new repository has is no app: it stays, and .env is ignored
        put_file $home repo/README.md hello
        put_file $home repo/.git/HEAD ref
        put_file $home repo/.gitignore "node_modules\n.env\n"
        _lynt_ok new $home/repo
        assert_eq "[get_file $home/repo/README.md] [get_file $home/repo/.git/HEAD]" "hello ref"
        assert_eq [get_file $home/repo/.gitignore] "node_modules\n.env\n\n.lyn-cache/\n/dist/\n/build/\ndatabase/*.sqlite*\n"
        put_file $home ready/.gitignore ".env\r\n.lyn-cache/\r\n/dist/\r\n/build/\r\ndatabase/*.sqlite*\r\n"
        _lynt_ok new $home/ready
        assert_eq [string length [get_file $home/ready/.gitignore]] 56 "nothing to add, with the line endings of Windows too"

        # A folder that is a link, and one that can't be written
        file mkdir $home/real
        file link -symbolic $home/link $home/real
        _lynt_ok new $home/link
        assert_true {[file isfile $home/real/lyn.json]}
        file mkdir $home/closed
        file attributes $home/closed -permissions 00555
        if {![file writable $home/closed]} {
            assert_contains [_lynt_no new $home/closed/app] "Can't make the folder"
            assert_contains [_lynt_no new $home/closed] "Can't write"
            assert_eq [_files_of $home/closed] ""
        }
        file attributes $home/closed -permissions 00755
        file delete -force $home
    }

    # ------------------------------------------------------------------ lyn.json

    test_case "lyn.json: every key may be left out" {
        foreach text {"{}" {{"name": null, "pages": null, "port": null}} {{"comment": "mine", "scripts": {"x": 1}, "given": 7}}} {
            set cfg [_config [string trim $text \"]]
            foreach {k v} {name "" sources {ui app} pages ui/pages components ui/components extension lynt public public cache .lyn-cache navigation spa bootstrap "" boot "" database database/app.sqlite
                migrations database/migrations port 8080 given "" problems "" notices ""} { assert_eq [dict get $cfg $k] $v "$text: $k" }
        }
        set dir [make_temp_dir none]
        assert_eq [dict get [::lyn::project::load_config $dir] pages] ui/pages "no lyn.json at all"
        file delete $dir
    }

    test_case "lyn.json: the standard keys do what they say" {
        clean_slate
        ::lyn::db::reset
        set dir [make_temp_dir keys]
        foreach {path text} {
            lyn.json {{"name": "  Tea \n  Shop ", "sources": {"src": "shop", "features": null}, "pages": "src/routes", "components": "src/parts", "public": "web",
                "cache": "var/cache", "navigation": "mpa", "bootstrap": "server/start.tcl", "database": "data/tea.db", "migrations": "data/changes", "port": "3131"}}
            server/start.tcl {namespace eval app { proc boot {appId rootDir} { set ::lyntest::booted $rootDir } }}
            src/routes/index.lynt {proc Home {} { return (<Part /> ) }}
            src/parts/Part.lynt {proc Part {} { return (<b>part</b>) }}
            features/billing/bill.lynt {proc Bill {} { return (<i>bill</i>) }}
            web/hello.txt hi
            data/changes/001_a.sql "-- UP\nCREATE TABLE a (id INTEGER);\n-- DOWN\nDROP TABLE a;\n"
        } { put_file $dir $path $text }
        set proj [::lyn::project::new $dir]
        set cfg [dict get $proj config]
        assert_eq "[dict get $cfg name]|[dict get $cfg port]|[dict get $cfg problems]" "Tea Shop|3131|"
        set files [list]; foreach f [::lyn::project::discover_source_files $proj] { lappend files [::lyn::project::short_path $proj $f] }
        assert_eq $files {features/billing/bill.lynt src/parts/Part.lynt src/routes/index.lynt}
        foreach {folder ns} {src shop src/parts shop::parts src/routes/Sub-Dir shop::routes::sub_dir features app features/billing billing elsewhere app} {
            assert_eq [::lyn::project::namespace_of $proj $folder] $ns $folder
        }
        set app [::lyn::app::new [dict create project $proj]]
        assert_eq $::lyntest::booted [dict get $proj rootDir]
        set t [::lyn::testing::tester_new $app]
        assert_contains [dict get [::lyn::testing::get $t /] body] "<b>part</b>"
        assert_eq [dict get [::lyn::testing::get $t /hello.txt] body] hi
        assert_eq [::lyn::admin::title_of [::lyn::admin::new $app]] "Tea Shop Admin"
        # The database of lyn.json opens with the first query, and its folder is made then
        assert_true {![file exists $dir/data/tea.db]}
        assert_contains [_lynt_ok migrate $dir] "Applied 1 migration(s): 001_a"
        assert_true {[file exists $dir/data/tea.db]}
        # .env goes before it
        put_file $dir .env "DB_DSN=sqlite:data/other.db\r\n"
        _lynt_ok migrate $dir
        assert_true {[file exists $dir/data/other.db]}
        ::lyn::db::reset
        file delete -force $dir
    }

    test_case "lyn.json: a wrong value is named with its line, and the others still count" {
        foreach {key wrong} {
            name {7 [] {{}} true {""} {"  "}}  pages {true 7 [] {{}} {"a\u0000b"}}  components {false 7 [] {""}}  public {true 7 {{}}}  cache {7 false {""} {"a\nb"}}
            navigation {{"SPA"} {"client"} true 7 {""}}  database {7 false {""} {{}}}  migrations {[] {""}}  port {0 65536 -1 80.5 1e3 {"eighty"} true [80] {""} {" 80"} {"080"}}  boot {7 []}
        } {
            foreach v $wrong {
                set other [expr {$key eq "migrations" ? "components" : "migrations"}]
                set cfg [_config "{\n  \"$key\": $v,\n  \"$other\": \"mine\"\n}"]
                set found [dict get $cfg problems]
                assert_eq "[lindex $found 0] [lindex $found 1] [llength $found]" "$key 2 3" "$key: $v"
                assert_contains [lindex $found 2] "\"$key\" must be"
                assert_eq [dict get $cfg $other] mine "$key: $v"
                assert_eq [dict get $cfg $key] [dict get [_config "{}"] $key] "its default: $key: $v"
            }
        }
        # Without these two there is no app, or one without its rules
        foreach {key v} {sources 7 sources true sources {"ui"} sources {{"ui": 7}} sources {{"": "app"}} sources {[7]} sources {[""]} bootstrap 7 bootstrap false bootstrap {["a"]}} {
            assert_contains [assert_throws { _config "{\"$key\": $v}" }] "\"$key\" must be"
        }
        assert_contains [assert_throws { ::lyn::project::new [make_project {} {{"bootstrap": "app/gone.tcl"}}] }] "there is no bootstrap file app/gone.tcl"
        foreach {text why} [list "\{\"pages\": " lyn.json "" lyn.json "\[1\]" "expected an object" "\"x\"" "expected an object" "\{'a': 1\}" lyn.json "\{\"a\": 1,\}" lyn.json "\{\"name\": \"\\x\"\}" lyn.json] {
            assert_contains [assert_throws { _config $text }] $why $text
        }
    }

    test_case "lyn.json: Windows line endings, a mark at the start, folders of Windows and duplicate keys" {
        set cfg [_config "\ufeff{\r\n  \"name\": \"Tea\",\r\n  \"port\": \"x\",\r\n  \"navigation\": \"ssr\"\r\n}\r\n"]
        assert_eq "[dict get $cfg name] [lrange [dict get $cfg problems] 0 1] [dict get $cfg navigation]" "Tea port 3 mpa"
        assert_eq [dict get [_config {{"port": 1, "port": 2}}] port] 2
        assert_eq [dict get [_config {{"sources": ["src", "features"]}}] sources] {src {} features {}} "a list of folders without a namespace"
        clean_slate
        set dir [make_project [list .env "APP_NAME=Tea\r\nQUOTED=\"a b\"\r\n" ui/pages/index.lynt "proc Home \{\} \{\r\n    return (\r\n        <p>one</p>\r\n    )\r\n\}\r\n" \
            database/migrations/001_a.sql "-- UP\r\nCREATE TABLE a (id INTEGER);\r\n-- DOWN\r\nDROP TABLE a;\r\n"]]
        foreach f {.env ui/pages/index.lynt database/migrations/001_a.sql} {
            set fh [open $dir/$f]; fconfigure $fh -translation binary; set raw [read $fh]; close $fh
            if {[string first \r $raw] < 0} { set fh [open $dir/$f w]; fconfigure $fh -translation crlf; puts -nonewline $fh $raw; close $fh }
        }
        set app [::lyn::app::new [dict create project [::lyn::project::new $dir]]]
        assert_eq "[::lyn::env::get APP_NAME]|[::lyn::env::get QUOTED]" "Tea|a b"
        assert_contains [dict get [::lyn::testing::get [::lyn::testing::tester_new $app] /] body] "<p>one</p>"
        assert_contains [_lynt_ok migrate $dir] "Applied 1"
        assert_contains [_lynt_ok migrate:rollback $dir] "Rolled back 1"
        file delete -force $dir
    }

    test_case "lyn.json: old keys and an old bootstrap file work, and say so once" {
        set old {proc start_it {appId dir} { set ::old_boot 1 }}
        set dir [make_project [list bootstrap.tcl $old ui/pages/index.lynt {proc Home {} { return (<p>old</p>) }}] {{"bootstrap": "bootstrap.tcl", "boot": "start_it", "port": 3000}}]
        foreach {code out} [_lynt_program list $dir] break
        assert_eq $code 0 $out
        assert_contains $out "GET / -> Home"
        set lines [list]
        foreach l [split $out \n] { if {[string match "lyn.json:*" $l]} { lappend lines $l } }
        assert_eq $lines [list {lyn.json: the bootstrap file now goes in app/: "bootstrap": "app/boot.tcl"} {lyn.json: "boot" isn't needed any more: call the procedure ::app::boot}] "one line each"
        clean_slate
        set ::old_boot 0
        ::lyn::app::new [dict create project [::lyn::project::new $dir]]
        assert_eq $::old_boot 1

        # The new file with the old key: the key counts, because it says something
        foreach {boot want} {{, "boot": "::shop::begin"} old {} new} {
            clean_slate
            set ::lyntest::which none
            set mixed [make_project [list app/boot.tcl {
                namespace eval app { proc boot {appId dir} { set ::lyntest::which new } }
                namespace eval shop { proc begin {appId dir} { set ::lyntest::which old } }
            } ui/pages/index.lynt {proc Home {} { return (<p>x</p>) }}] "{\"bootstrap\": \"app/boot.tcl\"$boot}"]
            ::lyn::app::new [dict create project [::lyn::project::new $mixed]]
            assert_eq $::lyntest::which $want $boot
            file delete -force $mixed
        }
        file delete -force $dir
    }

    test_case "lynt check: what is wrong in lyn.json and in the files, once each, in three formats" {
        set dir [make_project [list ui/pages/index.lynt "proc Home {} {\n    return (<Nope />)\n}"] "{\n  \"port\": \"x\"\n}"]
        set text [_lynt_no check $dir]
        assert_eq [regexp -all {must be a port number} $text] 1 $text
        assert_contains $text "lyn.json:2:"
        assert_contains $text "index.lynt:2:"
        assert_contains [_lynt_no build $dir] "Nope" "another name for it"
        set list [::lyn::json::parse_plain [_lynt_no check $dir --format=json]]
        assert_eq "[llength $list] [dict get [lindex $list 0] line] [file tail [dict get [lindex $list 0] file]]" "2 2 lyn.json"
        assert_contains [_lynt_no check $dir --format github] "::error file=[file normalize $dir]/lyn.json,line=2,col=1::"
        assert_contains [_lynt_no check $dir --format=xml] "--format is text, json or github, not 'xml'"
        file delete -force $dir
        # On the error output the other commands name it, too: once
        set dir [make_project {ui/pages/index.lynt {proc Home {} { return (<p>x</p>) }}} {{"port": "x"}}]
        foreach {code out} [_lynt_program list $dir] break
        assert_eq "$code [regexp -all {must be a port number, 1 to 65535 \(the default is used\)} $out]" "0 1" $out
        file delete -force $dir
        assert_contains [_lynt_ok check [make_project {}]] "OK: 0 source file(s)"
    }

    # ------------------------------------------------------------------ odd folders

    test_case "A project whose folder has a space, a quote and an emoji in it, seen through a link" {
        set home [make_temp_dir odd]
        set dir "$home/my \[shop\] 'x'[_beyond] \$y"
        _lynt_ok new $dir --minimal
        file link -symbolic $home/link $dir
        foreach at [list $dir $home/link] {
            assert_eq [_lynt_ok check $at] "OK: 3 source file(s) checked with 0 errors." $at
        }
        _lynt_ok make:crud Note $dir --fields=title:string --public
        _lynt_ok migrate $home/link
        clean_slate
        ::lyn::db::reset
        set app [::lyn::app::new [dict create project [::lyn::project::new $dir]]]
        assert_eq [dict get [::lyn::testing::get [::lyn::testing::tester_new $app] /notes] status] 200
        ::lyn::db::reset
        file delete -force $home
    }

    test_case "Folders of lyn.json: outside the project, absolute, through links, and links that lead back" {
        clean_slate
        set home [make_temp_dir paths]
        put_file $home shared/pages/index.lynt {proc Home {} { return (<p>shared</p>) }}
        put_file $home abs/Part.lynt {proc Part {} { return (<b>abs</b>) }}
        put_file $home app/lyn.json "{\"sources\": {\"../shared\": \"shared\", \"$home/abs\": \"abs\", \"linked\": \"linked\", \"gone\": \"gone\"}, \"pages\": \"../shared/pages\"}"
        put_file $home other/Linked.lynt {proc Linked {} { return (<i>linked</i>) }}
        file link -symbolic $home/app/linked $home/other
        file link -symbolic $home/other/back $home/app/linked
        set proj [::lyn::project::new $home/app]
        set names [list]; foreach f [::lyn::project::discover_source_files $proj] { lappend names [file tail $f] }
        assert_eq [lsort $names] {Linked.lynt Part.lynt index.lynt} "each once, though a link leads back"
        set app [::lyn::app::new [dict create project $proj]]
        assert_contains [dict get [::lyn::testing::get [::lyn::testing::tester_new $app] /] body] "<p>shared</p>"
        # One in the project that only another user may look into, as a database server makes them
        file mkdir $home/app/data
        file attributes $home/app/data -permissions 0000
        set wrong [::lyn::project::check [::lyn::project::new $home/app]]
        file attributes $home/app/data -permissions 0700
        assert_eq $wrong ""
        file delete -force $home
    }

    test_case "A project that can only be read is served; what writes says what it can't" {
        set home [make_temp_dir readonly]
        _lynt_ok new $home/app --minimal
        _lynt_ok migrate $home/app
        set closed [list]
        foreach f [concat [list $home/app] [glob -directory $home/app *]] { if {[file isdirectory $f]} { lappend closed $f } }
        lappend closed $home/app/ui/pages $home/app/ui/components $home/app/database/migrations $home/app/app/models
        foreach d $closed { file attributes $d -permissions 00555 }
        if {![file writable $home/app]} {
            assert_contains [_lynt_ok check $home/app] "0 errors"
            foreach given {{make Panel} {make:model Pet} {make:migration later} {ui:add Badge} {make:crud Note}} {
                set text [_lynt_no [lindex $given 0] [lindex $given 1] $home/app]
                assert_true {[regexp {Can't (?:write|make|read)} $text]} "$given: $text"
            }
            # The page can't be written: its migration doesn't stay either
            foreach d {database database/migrations} { file attributes $home/app/$d -permissions 00755 }
            assert_contains [_lynt_no make:crud Note $home/app] "Can't write"
            assert_eq [glob -nocomplain -directory $home/app/database/migrations *.sql] ""
            foreach d {database database/migrations} { file attributes $home/app/$d -permissions 00555 }
            clean_slate
            ::lyn::db::reset
            set app [::lyn::app::new [dict create project [::lyn::project::new $home/app] studioEnabled 1]]
            set t [::lyn::testing::tester_new $app]
            assert_eq [dict get [::lyn::testing::get $t /] status] 200
            _studio $t overview
            assert_contains [_studio_no $t 500 ui/add {{"name":"Badge"}}] "Can't write"
            ::lyn::db::reset
        }
        foreach d $closed { file attributes $d -permissions 00755 }
        file delete -force $home
    }

    # ------------------------------------------------------------------ the command line

    test_case "lynt: help, versions, and what it doesn't know" {
        foreach given {{} help --help -h} { assert_contains [_lynt_ok {*}[if {$given eq ""} {list ""} else {list $given}]] "Usage: lynt <command>" }
        assert_eq [_lynt_ok version] "lyn-tcl $::lyn::version (Tcl [info patchlevel])"
        assert_contains [_lynt_no serv] "Unknown command 'serv'"
        assert_contains [_lynt_no check . --formt=json] "lynt check has no option '--formt=json'"
        assert_contains [_lynt_no serve . --port] "--port needs a value"
        assert_contains [_lynt_no check a b] "doesn't know what to do with 'b'"
        # Everything in the help is a command, and every command is in the help
        set help [::lyn::cli::help]
        foreach c [dict keys $::lyn::cli::commands] {
            if {$c in {routes build dev make}} { continue }
            assert_true {[regexp "(?:^|\[\\s|\])[string map {: : - \\-} $c](?:\[\\s|\]|\$)" $help]} "the help has no $c"
        }
        foreach {code out} [_lynt_program nonsense] break
        assert_eq "$code [lindex [split $out \n] 0]" "1 lynt: Unknown command 'nonsense'. Run '[::lyn::cli::me] help' for what there is."
        assert_eq [lindex [_lynt_program version] 0] 0
        # A folder without an app is named, and nothing is made in it
        set dir [make_temp_dir nothing]
        assert_contains [_lynt_no check $dir] "There is no lyn.json"
        assert_contains [_lynt_no list $dir] "There is no lyn.json"
        assert_eq [glob -nocomplain -directory $dir *] {}
        # An app without a source file
        set out [open $dir/lyn.json w]
        puts $out "{}"
        close $out
        assert_contains [_lynt_ok check $dir] "0 source file(s)"
        assert_contains [_lynt_ok list $dir] "Pages (0):"
        assert_eq [::lyn::json::parse_plain [_lynt_ok list $dir --json]] {pages {} endpoints {} rpcs {}}
        file delete -force $dir
    }

    test_case "lynt serve: a port that is in use or isn't one, and its options" {
        set dir [make_temp_dir serve]/app
        _lynt_ok new $dir --minimal
        set taken [socket -server list -myaddr 127.0.0.1 0]
        set port [lindex [fconfigure $taken -sockname] 2]
        set text [_lynt_no serve $dir --port=$port]
        assert_contains $text "Port $port is already in use on 127.0.0.1"
        assert_contains $text "--port=[expr {$port < 65535 ? $port + 1 : 8081}]"
        put_file $dir lyn.json "{\"bootstrap\": \"app/boot.tcl\", \"port\": $port}"
        assert_contains [_lynt_no serve $dir] "Port $port is already in use" "the port of lyn.json"
        foreach p {0x50 65536 -1 eighty "" 80.5} { assert_contains [_lynt_no serve $dir --port=$p] "A port is a number from 1 to 65535" $p }
        assert_contains [_lynt_no serve $dir --port=$port --host=203.0.113.1] "Can't listen on 203.0.113.1:$port"
        foreach {code out} [_lynt_program serve $dir --port=$port] break
        assert_true {$code == 1 && [string match "lynt: Port $port is already in use*" $out]} $out
        close $taken

        # In this process: what it turns on, and says
        foreach {options production want} {
            {} 0 {hot 1 studio 1 admin 1}  {no-hot 1} 0 {hot 0 studio 1 admin 1}  {} 1 {hot 0 studio 0 admin 0}  {admin 1} 1 {hot 0 studio 0 admin 1}
        } {
            variable said
            clean_slate
            ::lyn::db::reset
            file delete $dir/.env
            if {$production} { ::lyn::env::set_var APP_ENV production }
            set ::lyntest::said [list]
            rename ::lyn::cli::say ::lyn::cli::_say
            proc ::lyn::cli::say {line} { ::lyntest::_heard $line }
            set rc [catch {::lyn::cli::serve [list $dir] [dict merge $options {port 0 host localhost}]} server opts]
            rename ::lyn::cli::say ""
            rename ::lyn::cli::_say ::lyn::cli::say
            if {$rc} { return -options $opts $server }
            ::lyn::server::stop [dict get $server id]
            set at http://localhost:[dict get $server port]
            assert_contains $said "URL:    $at/"
            foreach {what on} $want {
                if {$what eq "hot"} { continue }
                assert_eq [string match "*$at/_lyn/$what*" $said] $on "$options $production: $what"
            }
        }
        clean_slate
        file delete -force [file dirname $dir]
    }

    test_case "lynt serve: a name given to --host is one that Studio and the console answer to" {
        set dir [make_temp_dir serve]/app
        _lynt_ok new $dir --minimal
        set host [info hostname]
        if {[regexp {^[0-9.]*$|:} $host] || [string match -nocase localhost* $host] || [catch {close [socket -server list -myaddr $host 0]}]} { set host "" }
        foreach {given names} [list localhost "" 127.0.0.1 "" {*}[expr {$host eq "" ? {} : [list $host $host]}]] {
            clean_slate
            set server [::lyn::cli::serve [list $dir] [list port 0 host $given]]
            ::lyn::server::stop [dict get $server id]
            assert_eq "[::lyn::env::get LYN_STUDIO_HOSTS {}] [::lyn::env::get LYN_ADMIN_HOSTS {}]" "$names $names" $given
        }
        clean_slate
        file delete -force [file dirname $dir]
    }

    test_case "lynt: migrations, jobs, the schedule, services and keys" {
        set dir [make_temp_dir work]/app
        _lynt_ok new $dir --minimal
        assert_eq [_lynt_ok migrate $dir] "Applied 0 migration(s)"
        put_file $dir database/migrations/001_a.sql "-- UP\nCREATE TABLE a (id INTEGER);\n-- DOWN\nDROP TABLE a;\n"
        put_file $dir database/migrations/002_b.sql "-- UP\nCREATE TABLE b (id INTEGER);\n-- DOWN\nDROP TABLE b;\n"
        assert_eq [_lynt_ok migrate $dir] "Applied 2 migration(s): 001_a.sql, 002_b.sql"
        assert_eq [_lynt_ok migrate $dir] "Applied 0 migration(s)" "again"
        assert_contains [_lynt_ok migrate:status $dir] "001_a.sql (batch 1)"
        assert_eq [_lynt_ok migrate:rollback $dir] "Rolled back 2 migration(s): 002_b.sql, 001_a.sql"
        put_file $dir database/migrations/003_wrong.sql "-- UP\nCREATE TABLE a (id INTEGER);\nCREATE NONSENSE;\n"
        _lynt_no migrate $dir
        assert_contains [_lynt_ok migrate:status $dir] "003_wrong"
        file delete $dir/database/migrations/003_wrong.sql

        put_file $dir app/boot.tcl {
            namespace eval app {
                proc boot {appId rootDir} {
                    ::lyn::queue::register broken {apply {{payload job} { error "no paper\nin the tray" }}}
                    ::lyn::queue::register fine {apply {{payload job} { return done }}}
                    if {[::lyn::env::get ADD_JOBS ""] ne ""} { ::lyn::queue::dispatch broken; ::lyn::queue::dispatch fine }
                    ::lyn::schedule::call nightly "* * * * *" {apply {{} { return ok }}} "Every minute"
                }
            }
        }
        put_file $dir ui/api/pay.lynt "# @Server\n# @Service(\"billing\")\nproc charge {n:int} { return 1 }\n# @Server\nproc plain {} { return 1 }\n"
        if {[catch {_lynt_ok schedule:list $dir} out]} { error $out }
        assert_contains $out "* * * * *  nightly — Every minute"
        assert_contains [_lynt_ok schedule:run $dir] "nightly: "
        put_file $dir .env "ADD_JOBS=1\n"
        assert_contains [_lynt_ok queue:status $dir] {"pending": 2}
        put_file $dir .env ""
        assert_eq [_lynt_ok queue:work $dir --max-jobs=1] "Processed 1 job(s)."
        assert_eq [_lynt_ok queue:work $dir] "Processed 1 job(s)."
        assert_true {[regexp {^  (\d+)  broken  default  no paper$} [_lynt_ok queue:failed $dir] -> id]}
        assert_eq [_lynt_ok queue:retry $id $dir] "Put 1 job(s) back in the queue."
        assert_contains [_lynt_no queue:retry $id $dir] "There is no failed job $id" "twice"
        assert_eq [_lynt_ok queue:retry all $dir] "Put 0 job(s) back in the queue."
        foreach many {abc -1 1.5 ""} { assert_contains [_lynt_no queue:work $dir --max-jobs=$many] "--max-jobs is how many jobs" $many }
        _lynt_ok queue:work $dir
        assert_eq [_lynt_ok queue:retry $dir] "Put 1 job(s) back in the queue." "all of them"

        set plan [_lynt_ok split:plan $dir]
        assert_contains $plan "billing: charge"
        assert_true {[regexp {\(this app\): plain, square} $plan]} $plan
        assert_contains [_lynt_ok service:keygen] "BEGIN PRIVATE KEY"
        file delete -force [file dirname $dir]
    }

    # ------------------------------------------------------------------ the generators

    test_case "lynt make: files go into the project's own folders, with the namespace of each" {
        set dir [make_temp_dir make]
        put_file $dir lyn.json {{"sources": {"src": "shop", "ui": "app"}, "pages": "src/pages", "components": "ui/parts", "database": "data/x.sqlite", "migrations": "data/changes", "bootstrap": "app/boot.tcl"}}
        put_file $dir app/boot.tcl {namespace eval app { proc boot {appId rootDir} { foreach f [glob -nocomplain -directory $rootDir/app/models *.tcl] { uplevel #0 [list source $f] } } }}
        assert_eq [_lynt_ok make Panel $dir] "Created ui/parts/Panel.lynt"
        assert_contains [get_file $dir/ui/parts/Panel.lynt] "namespace eval app::parts \{"
        assert_eq [_lynt_ok make:component Other $dir] "Created ui/parts/Other.lynt"
        assert_contains [_lynt_no make Panel $dir] "exists already (use --force to overwrite it)"
        _lynt_ok make Panel $dir --force
        assert_eq [_lynt_ok ui:add badge $dir] "Created ui/parts/Badge.lynt"
        assert_contains [get_file $dir/ui/parts/Badge.lynt] "namespace eval app::parts \{"
        set text [_lynt_ok make:model Pet $dir --migration --fields=name:string,age:int:nullable]
        assert_true {[regexp {^Created app/models/Pet.tcl\nCreated data/changes/\d{4}_\d\d_\d\d_\d{6}_create_pets.sql$} $text]} $text
        assert_true {[regexp {^Created data/changes/\d{4}_\d\d_\d\d_\d{6}_later.sql$} [_lynt_ok make:migration later $dir]]}
        assert_eq [llength [lsort -unique [glob -tails -directory $dir/data/changes *]]] 2 "two in one second have names of their own"
        set text [_lynt_ok make:crud OrderItem $dir --fields=title:string,price:float,notes:text:nullable,paid:bool --public]
        assert_contains $text "Created src/pages/order-items.lynt"
        assert_contains $text "Then open http://127.0.0.1:8080/order-items"
        assert_contains [get_file $dir/src/pages/order-items.lynt] "namespace eval shop::pages \{"
        assert_eq [_lynt_ok check $dir] "OK: 4 source file(s) checked with 0 errors."
        _lynt_ok migrate $dir
        assert_true {[file exists $dir/data/x.sqlite]}
        clean_slate
        ::lyn::db::reset
        set app [::lyn::app::new [dict create project [::lyn::project::new $dir]]]
        set t [::lyn::testing::tester_new $app]
        assert_eq [dict get [::lyn::testing::get $t /order-items] status] 200
        assert_true {[info commands ::Pet::*] ne "" || [info commands ::Pet] ne "" || [catch {::lyn::model::all Pet}] == 0} "the model is loaded"
        ::lyn::db::reset

        foreach {given why} {
            {make} "Usage: lynt make <Name>"  {make panel} "isn't a component name"  {make ../X} "isn't a component name"  {make:model a/b} "isn't a component name"  {make:migration a/b} "only letters, digits"
            {make:migration ../x} "only letters, digits"  {make:crud 7up} "isn't a name for a model"  {make:crud ""} "Usage"  {ui:add Nothing} "no UI Kit component"  {ui:install gone.json} "There is no file"  {ui:export gone.lynt} "There is no file"
        } { assert_contains [_lynt_no {*}$given {*}[expr {[llength $given] > 1 ? [list $dir] : {}}]] $why $given }
        file delete -force $dir
    }

    test_case "lynt make:crud: a table that is there is used as it is" {
        set dir [make_temp_dir crud]/app
        _lynt_ok new $dir --minimal
        put_file $dir database/migrations/001_all.sql {-- UP
CREATE TABLE person (id INTEGER PRIMARY KEY, first_name TEXT NOT NULL, email TEXT, height REAL, active BOOLEAN NOT NULL DEFAULT 1, password TEXT, created_at INTEGER);
CREATE TABLE news (id INTEGER PRIMARY KEY, headline TEXT);
CREATE TABLE tag_list (tag TEXT);
INSERT INTO person (first_name, email) VALUES ('Ann', 'ann@x.io'), (NULL || 'x', NULL);
-- DOWN
DROP TABLE person;
}
        put_file $dir database/migrations/001_all.sql [string map {{, (NULL || 'x', NULL)} {, ('Bob', NULL)}} [get_file $dir/database/migrations/001_all.sql]]
        _lynt_ok migrate $dir
        set before [_files_of $dir/database/migrations]
        foreach {model route table} {Person /people person news /news news} {
            set text [_lynt_ok make:crud $model $dir --public]
            assert_not_contains $text " migrate" "$model: it is there"
            assert_true {[regexp {Then open http://127.0.0.1:8080(/\S+)} $text -> page]}
            assert_contains [get_file $dir/ui/pages[expr {$page eq "/" ? "/index" : $page}].lynt] "\"$table\"" "$model: the right table"
        }
        assert_eq [_files_of $dir/database/migrations] $before "no second migration"
        assert_contains [_lynt_no make:crud tag_list $dir] "has no id column"
        assert_contains [_lynt_no make:crud person $dir --force --fields=nothing:string] "has no column 'nothing'"
        assert_eq [lindex [_lynt check $dir] 0] 0

        # The page works with the rows that were there, and shows nothing of the password
        clean_slate
        ::lyn::db::reset
        set app [::lyn::app::new [dict create project [::lyn::project::new $dir]]]
        set t [::lyn::testing::tester_new $app]
        set file [lindex [glob -tails -directory $dir/ui/pages p*.lynt] 0]
        set body [dict get [::lyn::testing::get $t /[file rootname $file]] body]
        assert_contains $body "ann@x.io"
        # (but for the comment that says so)
        assert_eq [regexp -all -inline -line {^.*password.*$} [get_file $dir/ui/pages/$file]] {{# Left out, because they hold secrets or rights: password.}}
        ::lyn::db::reset
        file delete -force [file dirname $dir]
    }

    test_case "lynt ui: a component goes from one project to another, and what doesn't fit is refused" {
        set home [make_temp_dir ui]
        _lynt_ok new $home/a --minimal
        _lynt_ok new $home/b --minimal
        assert_contains [_lynt_ok ui:list] "DataTable (Data)"
        put_file $home/a ui/components/Hello.lynt "namespace eval app::components \{\n    proc Hello \{\{who:string \"[_emoji] 日本\"\}\} \{ return (<b>\{\$who\}</b>) \}\n\}\n"
        assert_eq [_lynt_ok ui:export ui/components/Hello.lynt $home/a --author=Ann --version=2.1.0 "--description=Says hello"] "Created dist/ui/Hello.lyn-ui.json"
        _lynt_ok ui:export ui/components/Hello.lynt $home/a "--out=$home/x y.json" --name=Greeting
        set b [::lyn::json::parse_plain [get_file $home/a/dist/ui/Hello.lyn-ui.json]]
        assert_eq "[dict get $b schema] [dict get $b name] [dict get $b version] [dict get $b author] [dict get $b description]" "lyn-ui/v1 Hello 2.1.0 Ann Says hello"
        assert_eq [_lynt_ok ui:install $home/a/dist/ui/Hello.lyn-ui.json $home/b] "Created ui/components/Hello.lynt"
        assert_contains [_lynt_no ui:install $home/a/dist/ui/Hello.lyn-ui.json $home/b] "exists already"
        _lynt_ok ui:install $home/a/dist/ui/Hello.lyn-ui.json $home/b --force
        assert_eq [get_file $home/b/ui/components/Hello.lynt] [get_file $home/a/ui/components/Hello.lynt]
        assert_contains [_lynt_no ui:export app/boot.tcl $home/a] "has no component"
        foreach {text why} {
            "\{broken" "Invalid .lyn-ui.json bundle"  {[1]} "Unsupported UI bundle schema"  {{"schema":"lyn-ui/v2","name":"X","source":"x"}} "Unsupported UI bundle schema"
            {{"schema":"lyn-ui/v1","source":"x"}} "has no \"name\""  {{"schema":"lyn-ui/v1","name":"X"}} "has no \"source\""  {{"schema":"lyn-ui/v1","name":7,"source":"x"}} "must be text"
            {{"schema":"lyn-ui/v1","name":"X","source":" "}} "has no source"  {{"schema":"lyn-ui/v1","name":"../../x","source":"proc X {} { return (<p/>) }"}} "isn't a component name"
            {{"schema":"lyn-ui/v1","name":"X","source":"proc X {} { return (<Nope />) }"}} "doesn't compile here"
            {{"schema":"lyn-ui/v1","name":"X","requires":["Nope"],"source":"proc X {} { return (<Nope />) }"}} "X needs Nope"
        } {
            put_file $home bad.json $text
            assert_contains [_lynt_no ui:install $home/bad.json $home/b] $why $text
        }
        assert_eq [lsort [glob -tails -directory $home/b/ui/components *]] {Counter.lynt Hello.lynt} "nothing of those stays"
        # Never through a link
        put_file $home outside.txt mine
        file link -symbolic $home/b/ui/components/Badge.lynt $home/outside.txt
        foreach force {"" --force} { _lynt_no ui:add Badge $home/b {*}$force }
        assert_eq [get_file $home/outside.txt] mine
        assert_eq [_lynt_ok ui:verify $home/b] "Every installed component is as it was."
        file delete -force $home
    }

    # ------------------------------------------------------------------ .lynt and .ltcl

    # The first lines of what `check` finds in a project
    proc _found {dir} {
        set out [list]
        foreach e [::lyn::project::check [::lyn::project::new $dir]] { lappend out [lindex [split [string map [list $dir/ ""] [dict get $e message]] \n] 0] }
        return $out
    }
    proc _extensions {dir} {
        set out [list]
        foreach f [_files_of $dir] { if {[file extension $f] in {.lynt .ltcl}} { lappend out [file extension $f] } }
        return [lsort -unique $out]
    }

    test_case "Extensions: which names are source files" {
        foreach {path name} {ui/pages/index.lynt index ui/pages/index.ltcl index /a.lynt/B.ltcl B Two.lynt.ltcl Two.lynt Kärtchen.ltcl Kärtchen {a b.ltcl} {a b}} {
            assert_eq [list [::lyn::sources::is $path] [::lyn::sources::name $path]] [list 1 $name] $path
        }
        foreach path {Card.tcl Card.lynt.bak Card.ltcl~ Card.ltcl.txt Card.lyn-ui.json Card.LTCL ltcl .ltcl .lynt ui/.ltcl Cardltcl {} x.lynt/ xltcl} { assert_eq [::lyn::sources::is $path] 0 $path }
    }

    test_case "Extensions: a project of both, with a rename while it runs" {
        clean_slate
        lassign [make_app {
            ui/pages/layout.ltcl {proc Layout {children} { return (<main id="own">{$children}</main>) }}
            ui/pages/index.lynt {proc Home {} { return (<New text="from lynt" />) }}
            ui/pages/blog/[slug].ltcl {proc Post {slug} { return (<Old text={$slug} />) }}
            ui/pages/not_found.ltcl {proc Missing {} { return (<p>nothing here</p>) }}
            ui/components/New.ltcl {# @Server
proc twice {n:int} { return [expr {$n * 2}] }
proc New {text} { set n [state 1]; return (<b onClick={() => $n = twice($n)}>New: {$text} {$n}</b>) }}
            ui/components/Old.lynt {proc Old {text} { return (<i>Old: {$text}</i>) }}
            ui/components/notes.ltcl.txt {not a source}
            ui/api/tea.ltcl {# @Route("GET", "/api/tea")
proc tea {} { error "no water" }}
        }] app t dir
        set rc [catch {
            assert_eq [_found $dir] {}
            assert_eq [llength [::lyn::project::discover_source_files [::lyn::project::new $dir]]] 7
            assert_contains [body_text [::lyn::testing::get $t /]] {<main id="own">}
            assert_contains [body_text [::lyn::testing::get $t /]] "New: "
            assert_contains [body_text [::lyn::testing::get $t /blog/hello]] "Old: hello"
            set missing [::lyn::testing::get $t /nothing]
            assert_eq [dict get $missing status] 404
            assert_contains [body_text $missing] "nothing here"
            assert_eq [dict get [::lyn::testing::rpc $t twice [list [::lyn::json::jint 4]]] body] {{"ok":true,"result":8}}

            # An error has the file's real name
            ::lyn::app::hot $app
            set ::lyn::app::log_errors 0
            set json [::lyn::json::parse_plain [body_text [::lyn::testing::get $t /api/tea {Accept application/json}]]]
            assert_eq $json [list error "no water" file $dir/ui/api/tea.ltcl line 2]

            # A rename changes no address and leaves nothing of the old file. The page's watcher sees it, and each save
            set print { set code [::lyn::json::jget_str [::lyn::dev::hmr_fingerprint [dict get [::lyn::app::get $app] hmr]] code] }
            set before [eval $print]
            assert_eq [eval $print] $before
            put_file $dir ui/components/notes.ltcl.txt "still none"
            assert_eq [eval $print] $before "not a source"
            file rename $dir/ui/components/Old.lynt $dir/ui/components/Old.ltcl
            set renamed [eval $print]
            assert_true {$renamed ne $before}
            assert_contains [body_text [::lyn::testing::get $t /blog/hi]] "Old: hi"
            assert_eq [dict get [::lyn::component::get Old] sourceFile] $dir/ui/components/Old.ltcl
            put_file $dir ui/components/Old.ltcl {proc Old {text} { return (<i>Older than that: {$text}</i>) }}
            assert_true {[eval $print] ne $renamed} "a save is seen"
            assert_contains [body_text [::lyn::testing::get $t /blog/hi]] "Older than that: hi"
            file rename $dir/ui/pages/index.lynt $dir/ui/pages/index.ltcl
            assert_contains [body_text [::lyn::testing::get $t /]] "New: "
            file delete $dir/ui/api/tea.ltcl
            assert_true {[dict exists $::lyn::places::bodies ::lynapp::tea]}
            assert_eq [dict get [::lyn::testing::get $t /api/tea] status] 404
            assert_true {![dict exists $::lyn::places::bodies ::lynapp::tea]}
        } err opts]
        set ::lyn::app::log_errors 1
        file delete -force $dir
        if {$rc} { return -options $opts $err }
    }

    test_case "Extensions: one component, page, layout or address in two files is an error that names both" {
        foreach {files said} {
            {ui/pages/about.lynt {proc About {} { return (<p>1</p>) }} ui/pages/about.ltcl {proc About {} { return (<p>2</p>) }}}
                {ui/pages/about.lynt:1:1: About exists twice: it is also in ui/pages/about.ltcl:1. Names are found without their namespace, so they have to differ.}
            {ui/pages/about.lynt {proc About {} { return (<p>1</p>) }} ui/pages/about.ltcl {proc Other {} { return (<p>2</p>) }}}
                {ui/pages/about.lynt:1:1: The address /about already belongs to Other in ui/pages/about.ltcl}
            {ui/pages/layout.lynt {proc Layout {children} { return (<p>{$children}</p>) }} ui/pages/layout.ltcl {proc Frame {children} { return (<b>{$children}</b>) }}}
                {ui/pages/layout.lynt:1:1: One layout is enough for a folder, and Frame in ui/pages/layout.ltcl is it already}
            {ui/pages/not_found.lynt {proc Gone {} { return (<p>1</p>) }} ui/pages/not_found.ltcl {proc Lost {} { return (<p>2</p>) }}}
                {ui/pages/not_found.lynt:1:1: One page is enough for what isn't found, and Lost in ui/pages/not_found.ltcl is it already}
        } {
            clean_slate
            set dir [make_project $files]
            assert_eq [_found $dir] [list $said]
            file delete -force $dir
        }
        clean_slate
        set dir [make_project {ui/parts/a.ltcl "# @Route(\"/a\")\n# @Route(\"/a\")\nproc A {} { return (<p>1</p>) }"}]
        assert_eq [_found $dir] {{ui/parts/a.ltcl:3:1: The address /a already belongs to A in ui/parts/a.ltcl}} "one page with an address twice"
        file delete -force $dir
        # Two layouts in two folders are fine
        clean_slate
        set dir [make_project {ui/pages/layout.lynt {proc Layout {children} { return (<p>{$children}</p>) }} ui/pages/shop/layout.ltcl {proc Frame {children} { return (<b>{$children}</b>) }}}]
        assert_eq [_found $dir] {}
        file delete -force $dir
    }

    test_case "Extensions: \"extension\" in lyn.json" {
        foreach {text extension} {{{}} lynt {{"extension": "lynt"}} lynt {{"extension": "ltcl"}} ltcl {{"extension": null}} lynt} {
            set cfg [_config $text]
            assert_eq [list [dict get $cfg extension] [dict get $cfg problems]] [list $extension {}] $text
        }
        foreach wrong {{"tcl"} {".ltcl"} {"LTCL"} 7 true {["lynt"]} {""} {"../lynt"} {"ltcl "}} {
            set cfg [_config "\{\n\"extension\": $wrong\}"]
            assert_eq [list [dict get $cfg extension] [dict get $cfg problems]] [list lynt {extension 2 {"extension" must be "lynt" or "ltcl"}}] $wrong
        }
        # Studio and the Admin Console say it in their texts
        clean_slate
        assert_eq [dict get [::lyn::json::unwrap [::lyn::portinfo::framework]] fileExt] .lynt
        lassign [make_app {ui/pages/index.lynt {proc Home {} { return (<p>x</p>) }}} {{"extension": "ltcl"}}] app t dir
        ::lyn::app::enable_studio $app
        ::lyn::app::enable_admin $app
        foreach uri {/_lyn/studio/api/overview /_lyn/admin/api/schema} {
            set body [body_text [::lyn::testing::get $t $uri {X-Lyn-Studio 1 X-Lyn-Admin 1}]]
            assert_contains $body {"fileExt":".ltcl"} $uri
        }
        _studio_end $dir
    }

    test_case "Extensions: what the generators write, and never a second file beside the first" {
        set home [make_temp_dir ext]
        foreach {own other} {ltcl lynt lynt ltcl} {
            set dir $home/$own
            put_file $dir lyn.json "\{\"extension\": \"$own\"\}"
            assert_eq [_lynt_ok make Badge $dir] "Created ui/components/Badge.$own"
            assert_eq [_lynt_ok ui:add DataTable $dir] "Created ui/components/DataTable.$own"
            foreach name {Pagination VirtualList} { _lynt_ok ui:add $name $dir }
            assert_contains [_lynt_ok make:crud Gadget $dir --fields=name:string] "Created ui/pages/gadgets.$own"
            assert_eq [_extensions $dir] .$own
            # With the other extension in lyn.json, the files that are there are refused or replaced
            put_file $dir lyn.json "\{\"extension\": \"$other\"\}"
            set all [_files_of $dir]
            assert_contains [_lynt_no make Badge $dir] "ui/components/Badge.$own exists already"
            assert_contains [_lynt_no ui:add DataTable $dir] "ui/components/DataTable.$own exists already"
            assert_contains [_lynt_no make:crud Gadget $dir --fields=name:string] "ui/pages/gadgets.$own exists already"
            assert_eq [_lynt_ok make Badge $dir --force] "Created ui/components/Badge.$own"
            assert_eq [_lynt_ok ui:add DataTable $dir --force] "Created ui/components/DataTable.$own"
            assert_contains [_lynt_ok make:crud Gadget $dir --fields=name:string --force] "Created ui/pages/gadgets.$own"
            assert_eq [_files_of $dir] $all "replaced, not a second file"
            # Nor is it written beside a link that leads nowhere
            exec ln -s $home/nowhere $dir/ui/components/Linked.$own
            assert_contains [_lynt_no make Linked $dir] "is a symbolic link"
            file delete $dir/ui/components/Linked.$own
            # A bundle has no extension of its own
            _lynt_ok ui:export ui/components/Badge.$own $dir --out=$home/$own.json
            assert_contains [_lynt_no ui:install $home/$own.json $dir] "Badge.$own exists already"
            file delete $dir/ui/components/Badge.$own
            assert_eq [_lynt_ok ui:install $home/$own.json $dir] "Created ui/components/Badge.$other"
            assert_contains [_lynt_ok check $dir] "OK: 5 source file(s)"
            assert_true {[::lyn::uikit::is_installed [::lyn::project::new $dir] Badge] && [::lyn::uikit::is_installed [::lyn::project::new $dir] DataTable]}
        }
        file delete -force $home
    }

    test_case "Extensions: lynt new --ext" {
        set home [make_temp_dir ext]
        foreach wrong {tcl .ltcl ../x 1 LTCL} {
            assert_eq [_lynt_no new $home/wrong --ext=$wrong] "Unknown extension '$wrong': Lyn's source files end in .lynt or .ltcl"
            assert_true {![file exists $home/wrong]} "nothing is written"
        }
        assert_contains [_lynt_no new $home/wrong --ext] "--ext needs a value"
        assert_contains [_lynt_no new $home/wrong --ext=] "Unknown extension ''"
        assert_contains [_lynt_ok new $home/shop --ext=ltcl --minimal] "  ui/pages/index.ltcl\n"
        assert_eq [_extensions $home/shop] .ltcl
        assert_eq [dict get [::lyn::project::load_config $home/shop] extension] ltcl
        assert_eq [_lynt_ok check $home/shop] "OK: 3 source file(s) checked with 0 errors."
        assert_contains [_lynt_ok make Card $home/shop] Card.ltcl
        _lynt_ok new $home/usual --minimal
        assert_eq [_extensions $home/usual] .lynt
        file delete -force $home
    }

    test_case "Extensions: from a repository, the project's own counts" {
        clean_slate
        ::lyn::registry::reset
        ::lyn::outbound::mock [list apply {{method url headers body} {
            if {[string match */commits/* $url]} { return [dict create status 200 body "\{\"sha\":\"[string repeat a 40]\"\}"] }
            return [dict create status 200 body "proc Chip \{text\} \{ return (<i>\{\$text\}</i>) \}\n"]
        }}]
        set rc [catch {
            foreach {own file} {ltcl components/Chip.lynt lynt components/Tags/Chip/component/Chip.ltcl} {
                set dir [make_project {ui/pages/index.lynt {proc Home {} { return (<p>x</p>) }}} "\{\"extension\": \"$own\"\}"]
                set proj [::lyn::project::new $dir]
                assert_eq [dict get [::lyn::registry::install $proj $file someone/components main] path] $dir/ui/components/Chip.$own
                assert_eq [::lyn::registry::verify $proj] {}
                assert_eq [::lyn::registry::_name $file] Chip
                foreach wrong {components/Chip.tcl components/../Chip.ltcl Chip.ltcl.tcl .ltcl} { assert_throws { ::lyn::registry::install $proj $wrong someone/components main } "can be installed" }
                file delete -force $dir
            }
        } err opts]
        ::lyn::outbound::mock ""
        ::lyn::registry::reset
        if {$rc} { return -options $opts $err }
    }

    test_case "Extensions: Studio exports both, and the language server checks both across each other" {
        clean_slate
        foreach {app t dir} [_studio_app {ui/pages/index.lynt {proc Home {} { return (<Tag />) }} ui/components/Tag.ltcl {proc Tag {} { return (<i>x</i>) }} ui/notes.txt x}] {}
        set json {Content-Type application/json X-Lyn-Studio 1}
        foreach {file status} {ui/components/Tag.ltcl 200 ui/pages/index.lynt 200 ui/notes.txt 404} {
            set res [::lyn::testing::request $t POST /_lyn/studio/api/ui/export $json "\{\"file\": \"$file\"\}"]
            assert_eq [dict get $res status] $status "$file: [body_text $res]"
        }
        _studio_end $dir

        set dir [make_project {ui/pages/index.lynt {proc Home {} { return (<Tag />) }} ui/components/Tag.ltcl {proc Tag {} { return (<i>x</i>) }}}]
        proc _opened {path text} {
            set said [::lyn::lsp::handle_message [dict create method textDocument/didOpen params [dict create textDocument [dict create uri file://$path text $text]]]]
            set out [list]
            foreach d [dict get [::lyn::json::unwrap $said] params diagnostics] { lappend out [dict get $d message] }
            ::lyn::lsp::handle_message {method textDocument/didClose}
            return $out
        }
        assert_eq [_opened $dir/ui/pages/index.lynt {proc Home {} { return (<Tag />) }}] {}
        assert_contains [_opened $dir/ui/pages/index.lynt {proc Home {} { return (<Tags />) }}] Tags
        assert_contains [_opened $dir/ui/components/Tag.ltcl {proc Tag {} { return (<i>x</b>) }}] ui/components/Tag.ltcl:1:
        # (a new one that isn't saved yet)
        assert_contains [_opened $dir/ui/components/More.ltcl {proc More {} { return (<Nobody />) }}] Nobody
        assert_contains [_opened $dir/ui/components/Tag.lynt {proc Tag {} { return (<i>x</i>) }}] "exists twice"
        file delete -force $dir
    }
}
