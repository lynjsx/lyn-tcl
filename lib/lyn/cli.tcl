# lib/lyn/cli.tcl — The command `lynt`: new, check, list, serve, migrate, queue, schedule, make, ui, split, keygen, lsp, test

namespace eval ::lyn::cli {
    # Options with a value; the others are on or off
    variable valued {host ext preset port format queue max-jobs fields name out version author description task result}
    # What each command takes: {command {most words} {options}}
    variable commands {
        new {1 {name ext minimal api saas preset}} check {1 {format}} build {1 {format}} list {1 {json}} routes {1 {json}}
        serve {1 {host port admin no-hot}} dev {1 {host port admin no-hot}}
        migrate {1 {}} migrate:rollback {1 {}} migrate:status {1 {}}
        queue:work {1 {queue max-jobs}} queue:status {1 {}} queue:failed {1 {}} queue:retry {2 {}} schedule:list {1 {}} schedule:run {1 {task result}}
        make {2 {force}} make:component {2 {force}} make:page {2 {force}} make:model {2 {migration fields force}} make:crud {99 {fields virtual auth public force}} make:migration {2 {}}
        ui:list {0 {}} ui:add {2 {force all}} ui:export {2 {out name version author description}} ui:install {2 {force}} ui:verify {1 {}}
        split:plan {1 {}} service:keygen {1 {}} lsp {99 {stdio}}
    }

    proc say {line} { puts $line }

    # {words options}: `--port=3000` and `--port 3000` are the same
    proc parse {command given} {
        variable valued; variable commands
        foreach {most known} [dict get $commands $command] break
        set words [list]; set options [dict create]
        for {set i 0} {$i < [llength $given]} {incr i} {
            set a [lindex $given $i]
            if {$a eq "-m"} { set a --migration }
            if {![regexp {^--?([a-z][a-z-]*)(=?)(.*)$} $a -> name eq value]} { lappend words $a; continue }
            if {$name ni $known} {
                error "lynt $command has no option '$a'[expr {[llength $known] ? "; it has --[join $known {, --}]" : ""}]. Run '[me] help' for what there is."
            }
            if {$name in $valued} {
                if {$eq eq ""} {
                    if {$i + 1 >= [llength $given]} { error "--$name needs a value: --$name=..." }
                    set value [lindex $given [incr i]]
                }
            } else {
                set value 1
            }
            dict set options $name $value
        }
        if {[llength $words] > $most} { error "lynt $command doesn't know what to do with '[lindex $words $most]'" }
        return [list $words $options]
    }

    # The app's folder: the one that is named or this one, or the nearest above it with a lyn.json. An app may have none: then it is a
    # folder with ui/ or app/boot.tcl
    proc _dir {words {at 0}} {
        set given [if {[llength $words] > $at} {lindex $words $at} else {format %s "."}]
        set dir [file normalize $given]
        if {![file isdirectory $dir]} { error "There is no folder $dir" }
        for {set at $dir} {1} {set at [file dirname $at]} {
            if {[file isfile [file join $at lyn.json]]} { return [if {$at eq $dir} {set given} else {set at}] }
            if {$at eq [file dirname $at]} { break }
        }
        if {[file isdirectory [file join $dir ui]] || [file isfile [file join $dir app boot.tcl]]} { return $given }
        error "There is no lyn.json in $dir or above: [me] new my-app makes an app"
    }

    # One word for a shell
    proc shell_word {text} {
        if {[regexp {^[A-Za-z0-9_./:@%+,=-]+$} $text]} { return $text }
        return "'[string map {' '\\''} $text]'"
    }

    # This program as a person types it from any folder: its name when that is this program, else its path
    proc me {} {
        set own [file join [::lyn::root_dir] bin lynt]
        foreach folder [split [expr {[info exists ::env(PATH)] ? $::env(PATH) : ""}] :] {
            set named [file join $folder lynt]
            if {[file pathtype $folder] ne "absolute" || ![file isfile $named]} { continue }
            # (the first one is what the shell runs)
            for {set i 0} {$i < 20 && ![catch {file readlink $named} to]} {incr i} { set named [file normalize [file join [file dirname $named] $to]] }
            if {[file normalize $named] eq [file normalize $own]} { return lynt }
            break
        }
        return [shell_word [file normalize $own]]
    }
    proc _option {options name {default ""}} { return [if {[dict exists $options $name]} {dict get $options $name} else {set default}] }
    # The name that a generator needs
    proc _name {words usage} {
        if {[lindex $words 0] eq ""} { error "Usage: lynt $usage" }
        return [lindex $words 0]
    }
    proc _created {proj args} { foreach path $args { say "Created [::lyn::project::short_path $proj $path]" } }
    proc _connect {proj} { ::lyn::db::connect_later [::lyn::project::database_dsn $proj] }

    # The project with its bootstrap file, as {project app}. Commands that need a database have the one of lyn.json at least
    # keep: whether its mails and tasks are for Lyn Studio's Activity pages too
    proc load_app {dir {keep 0}} {
        set proj [::lyn::project::new $dir]
        if {$keep} { ::lyn::activity::keep [dict get $proj cacheDir] }
        set app [::lyn::app::new [dict create project $proj]]
        set proj [dict get [::lyn::app::get $app] project]
        if {![::lyn::db::is_connected]} { _connect $proj }
        return [list $proj $app]
    }

    proc help {} {
        return {Lyn-Tcl (lynt): a full-stack reactive web framework for Tcl

Usage: lynt <command> [arguments] [options]. The app is the folder you name, or this one.

The app:
  new <dir> [--minimal|--api|--saas]        A new app, with a sign-in. --minimal: without; --api: endpoints and a table;
      [--name="My shop" --ext=ltcl]         --saas: with projects and settings. --ext: its files end in .lynt (the default) or .ltcl
  serve [dir] [--port=8080 --host=127.0.0.1 --admin --no-hot]
                                            Serve it (dev is the same). The port is "port" in lyn.json unless you give one;
                                            --admin turns the Admin Console on in production
  check [dir] [--format=text|json|github]   Compile every .lynt and .ltcl file and say what is wrong (build is the same)
  list [dir] [--json]                       Its pages, endpoints and server functions

Database and background work:
  migrate | migrate:rollback | migrate:status [dir]
  queue:work [dir] [--queue=default --max-jobs=0]   Run the jobs that wait, then stop
  queue:status | queue:failed [dir]         queue:retry [id|all] [dir]
  schedule:list | schedule:run [dir]        (schedule:run: what is due now; call it once a minute)

Making files:
  make:page <Name> [dir]                    A page
  make:component <Name> [dir]               A component (make is the same)
  make:model <Name> [dir] [--migration --fields=title:string,price:float]
  make:crud <Model> [name:string price:float ...] [dir] [--fields=... --virtual --public]
                                            A page to list, search, add, change and delete the rows of a table, and its migration
                                            when the table isn't there. For people who are signed in; --public: for everybody
  make:migration <name> [dir]
  (--force writes over a file that is there)

UI kit:
  ui:list                                   The components of the kit
  ui:add <Name> [dir]                       Copy one into the project; ui:add --all [dir]: all that aren't there yet
  ui:export <file> [dir] [--out=file --name --version --author --description]
                                            Pack a component to pass on, as a .lyn-ui.json bundle
  ui:install <file.lyn-ui.json> [dir]       Put such a bundle in the project
  ui:verify [dir]                           Whether what Studio installed from GitHub is still as it was

More:
  split:plan [dir]                          Server functions by their service
  service:keygen                            An Ed25519 key pair for services
  lsp                                       The language server, for editors
  version                                   The versions of Lyn-Tcl and Tcl
  test                                      The tests of Lyn-Tcl itself}
    }

    proc cmd_new {words options} {
        set dir [_name $words "new <dir>"]
        set presets [list]
        foreach p {minimal api saas} { if {[dict exists $options $p]} { lappend presets $p } }
        if {[dict exists $options preset]} { lappend presets [dict get $options preset] }
        if {[llength $presets] > 1} { error "Take one starter: --minimal, --api or --saas" }
        set preset [if {[llength $presets]} {lindex $presets 0} else {format %s default}]
        set files [::lyn::scaffold::create $dir [_option $options name] [_option $options ext lynt] $preset]
        say "Created a Lyn app in [file normalize $dir]"
        foreach f $files { say "  $f" }
        say "\nNext:\n  cd [shell_word $dir]"
        if {$preset ne "minimal"} { say "  [me] migrate" }
        say "  [me] serve\n"
        say "The app: http://127.0.0.1:8080[expr {$preset in {default saas} ? { (sign up at http://127.0.0.1:8080/register)} : {}}]"
        say "Studio:  http://127.0.0.1:8080/_lyn/studio"
        return 0
    }

    proc cmd_check {words options} {
        set format [_option $options format text]
        if {$format ni {text json github}} { error "--format is text, json or github, not '$format'" }
        set proj [::lyn::project::new [_dir $words]]
        set errors [::lyn::project::check $proj]
        if {$format eq "json"} {
            set list [list]
            foreach e $errors { lappend list [::lyn::json::from_dict $e {line column}] }
            say [::lyn::json::encode [::lyn::json::jarr $list] 0 1]
        } elseif {$format eq "github"} {
            foreach e $errors { say "::error file=[dict get $e file],line=[dict get $e line],col=[dict get $e column]::[dict get $e message]" }
        } elseif {![llength $errors]} {
            say "OK: [llength [::lyn::project::discover_source_files $proj]] source file(s) checked with 0 errors."
        } else {
            foreach e $errors { say [dict get $e message] }
        }
        return [expr {[llength $errors] > 0}]
    }

    proc cmd_list {words options} {
        foreach {proj app} [load_app [_dir $words]] break
        set table [::lyn::app::routes $app]
        set pages [list]; set endpoints [list]; set functions [list]
        foreach p [dict get $table pages] { lappend pages [::lyn::json::from_dict [dict create path [dict get $p path] component [dict get $p componentName]]] }
        foreach e [dict get $table endpoints] { lappend endpoints [::lyn::json::from_dict [dict create method [dict get $e method] path [dict get $e path] name [dict get $e name]]] }
        foreach r [::lyn::rpc::all] { lappend functions [::lyn::json::jstr [dict get $r name]] }
        if {[_option $options json 0]} {
            say [::lyn::json::encode [::lyn::json::obj pages [::lyn::json::jarr $pages] endpoints [::lyn::json::jarr $endpoints] rpcs [::lyn::json::jarr $functions]] 0 1]
            return 0
        }
        say "Pages ([llength $pages]):"
        foreach p [dict get $table pages] { say "  GET [dict get $p path] -> [dict get $p componentName]" }
        say "Endpoints ([llength $endpoints]):"
        foreach e [dict get $table endpoints] { say "  [dict get $e method] [dict get $e path] -> [dict get $e name]" }
        say "Server functions ([llength $functions]):"
        foreach r [::lyn::rpc::all] { say "  [dict get $r name]" }
        return 0
    }

    # Starts the server and says where it is. Returns the server
    proc serve {words options} {
        set host [_option $options host 127.0.0.1]
        set proj [::lyn::project::new [_dir $words]]
        set port [_option $options port [dict get $proj config port]]
        if {![regexp {^[0-9]{1,5}$} $port] || [scan $port %d] > 65535} { error "A port is a number from 1 to 65535, not '$port'" }
        set port [scan $port %d]
        # Before the bootstrap file runs: two servers of one app would share its database and its jobs
        if {[catch {close [socket -server ::lyn::cli::say {*}[expr {$host eq "0.0.0.0" ? {} : [list -myaddr $host]}] $port]} why]} {
            if {![string match "*address already in use*" $why]} { error "Can't listen on $host:$port: $why" }
            error "Port $port is already in use on $host, perhaps by another `lynt serve`. Stop that program, or choose another port: --port=[expr {$port < 65535 ? $port + 1 : 8081}]"
        }
        set production [::lyn::env::is_production]
        # Studio and the console answer to localhost and IP addresses. A name that you give here is your own
        if {!$production && $host ne "localhost" && ![regexp {^[0-9.]+$|:} $host]} {
            foreach key {LYN_STUDIO_HOSTS LYN_ADMIN_HOSTS} { ::lyn::env::set_var $key [string trimleft "[::lyn::env::get $key {}],$host" ,] }
        }
        set app [::lyn::app::new [dict create project $proj]]
        if {!$production} {
            if {![_option $options no-hot 0]} { ::lyn::app::hot $app }
            ::lyn::app::enable_studio $app
        }
        # (the bootstrap file may have turned it on with settings of its own)
        if {[dict get [::lyn::app::get $app] admin] eq "" && (!$production || [_option $options admin 0])} { ::lyn::app::enable_admin $app }
        set server [::lyn::app::serve $app $host $port 0]
        set url "http://[expr {$host eq {0.0.0.0} ? {localhost} : [string match *:* $host] ? "\[$host\]" : $host}]:[dict get $server port]"
        say "Lyn-Tcl serving [dict get $proj rootDir]"
        say "  URL:    $url/"
        if {!$production} { say "  Studio: $url/_lyn/studio" }
        set admin [dict get [::lyn::app::get $app] admin]
        if {$admin ne ""} { say "  Admin:  $url[dict get $admin prefix]" }
        flush stdout
        return $server
    }

    proc cmd_migrate {command words} {
        set proj [::lyn::project::new [_dir $words]]
        _connect $proj
        set dir [::lyn::project::path_of $proj migrations]
        switch -- $command {
            migrate {
                set ran [::lyn::migrations::migrate $dir]
                say "Applied [llength $ran] migration(s)[expr {[llength $ran] ? ": [join $ran {, }]" : ""}]"
            }
            migrate:rollback {
                set undone [::lyn::migrations::rollback $dir]
                say "Rolled back [llength $undone] migration(s)[expr {[llength $undone] ? ": [join $undone {, }]" : ""}]"
            }
            migrate:status {
                set all [::lyn::migrations::status $dir]
                if {![llength $all]} { say "There are no migrations" }
                foreach m $all { say "  \[[dict get $m status]\] [dict get $m name] (batch [dict get $m batch])" }
            }
        }
        return 0
    }

    proc cmd_queue {command words options} {
        if {$command eq "queue:retry"} {
            # [id|all] [dir]
            set id all
            if {[regexp {^(?:[0-9]+|all)$} [lindex $words 0]]} { set id [lindex $words 0]; set words [lrange $words 1 end] }
            load_app [_dir $words]
            set back [::lyn::queue::retry_failed [if {$id ne "all"} {set id}]]
            if {!$back && $id ne "all"} { error "There is no failed job $id. See: lynt queue:failed" }
            say "Put $back job(s) back in the queue."
            return 0
        }
        set most [::lyn::util::whole [_option $options max-jobs 0]]
        if {$most eq "" || $most < 0} { error "--max-jobs is how many jobs to run at most (0: all of them), not '[_option $options max-jobs]'" }
        load_app [_dir $words] 1
        switch -- $command {
            queue:work { set ::lyn::db::patience_ms 30000; say "Processed [::lyn::queue::work [_option $options queue default] $most] job(s)." }
            queue:status { say [::lyn::json::encode [::lyn::json::from_dict [::lyn::queue::stats] {pending delayed reserved failed}] 0 1] }
            queue:failed {
                set failed [::lyn::queue::failed 100]
                if {![llength $failed]} { say "No failed jobs" }
                foreach f $failed {
                    say "  [dict get $f id]  [dict get $f name]  [dict get $f queue]  [lindex [split [dict get $f error_message] \n] 0]"
                }
            }
        }
        return 0
    }

    proc cmd_make {command words options} {
        set usage [dict get {make "make <Name> [dir]" make:component "make:component <Name> [dir]" make:page "make:page <Name> [dir]" make:model "make:model <Name> [dir] [--migration]"
            make:crud "make:crud <Model> [name:string price:float ...] [dir] [--virtual --public]" make:migration "make:migration <name> [dir]"} $command]
        set name [_name $words $usage]
        set fields [_option $options fields]
        # name:string after the model is a field, what has no colon is the app's folder
        if {$command eq "make:crud"} {
            foreach w [lrange $words 1 end] { if {[string first : $w] > 0} { append fields [expr {$fields eq "" ? "" : ","}] $w } }
            set words [lsearch -all -inline -not -glob $words ?*:*]
            if {[llength $words] > 2} { error "lynt make:crud doesn't know what to do with '[lindex $words 2]': a field is written name:string" }
            if {[_option $options public 0] && [_option $options auth 0]} { error "--public lets everybody in and --auth doesn't: take one of them" }
        }
        set proj [::lyn::project::new [_dir $words 1]]
        set force [_option $options force 0]
        switch -- $command {
            make:model {
                _created $proj {*}[::lyn::uikit::make_model $proj $name $fields [_option $options migration 0] $force]
                if {[dict get $proj config bootstrap] ne "app/boot.tcl"} { say "Load it in the bootstrap file: source \[file join \$rootDir app models $name.tcl\]" }
            }
            make:migration { _created $proj [::lyn::uikit::write_new [::lyn::uikit::migration_path $proj $name] "-- UP\n\n-- DOWN\n"] }
            make:crud {
                _connect $proj
                set made [::lyn::uikit::crud $proj $name $fields [_option $options virtual 0] [_option $options public 0] $force]
                _created $proj [dict get $made path]
                if {[dict get $made migration] ne ""} { _created $proj [dict get $made migration] }
                set at http://127.0.0.1:[dict get $proj config port]
                say "\nNext:"
                if {[dict get $made migration] ne ""} { say "  [me] migrate" }
                say "  [me] serve\nThen open $at[dict get $made route]"
                _who_may_open $proj $made $at
            }
            make:page {
                set made [::lyn::uikit::make_page $proj $name $force]
                _created $proj [dict get $made path]
                say "The page is [dict get $made route]"
            }
            default { _created $proj [::lyn::uikit::make_component $proj $name $force] }
        }
        return 0
    }

    # Who may open a page of make:crud, and the way in
    proc _who_may_open {proj made at} {
        set access [dict get $made access]
        if {$access eq "public"} { say "Everybody may open the page and change its rows, also signed out (--public)."; return }
        if {$access eq "admin"} {
            say "Only accounts that the gate admin lets in may open the page and call its functions."
        } else {
            say "Everybody who is signed in may open the page and change its rows. For administrators only, write # @Auth(\"admin\") instead of # @Auth."
        }
        set there [list]
        foreach page {login register} {
            foreach ext $::lyn::sources::extensions { if {[file isfile [::lyn::project::path_of $proj pages $page.$ext]]} { lappend there $page; break } }
        }
        if {"login" ni $there} {
            say "There is no ui/pages/login here. Without a sign-in at /login nobody can open the page: make one (`[me] new` without\
                --minimal starts with one), or make the page again with --public --force, open to everybody."
            return
        }
        set in [expr {"register" in $there ? "sign up at $at/register" : "sign in at $at/login"}]
        if {$access eq "admin"} {
            append in ", then give your account the role admin in Studio ($at/_lyn/studio, Database, SQL Runner, with \"Allow write queries\" ticked):\n" \
                "  UPDATE [::lyn::db::quote_ident [dict get $made table]] SET role = 'admin' WHERE email = 'you@example.com'"
        }
        say "The way in: $in"
    }

    proc cmd_ui {command words options} {
        if {$command eq "ui:list"} {
            foreach c [::lyn::uikit::list_components] { say "  [dict get $c name] ([dict get $c category]) — [dict get $c description]" }
            return 0
        }
        if {$command eq "ui:verify"} {
            set changed [::lyn::registry::verify [::lyn::project::new [_dir $words]]]
            foreach {path what} $changed { say "  $path: $what" }
            if {![llength $changed]} { say "Every installed component is as it was." }
            return [expr {[llength $changed] > 0}]
        }
        set usage [dict get {ui:add "ui:add <Name> [dir]" ui:export "ui:export <file> [dir] [--out=file]" ui:install "ui:install <file.lyn-ui.json> [dir]"} $command]
        if {$command eq "ui:add" && [_option $options all 0]} {
            set proj [::lyn::project::new [_dir $words]]
            set added 0
            foreach c [::lyn::uikit::list_components] {
                set name [dict get $c name]
                if {![_option $options force 0] && [file exists [::lyn::sources::target $proj components $name]]} { continue }
                _created $proj [::lyn::uikit::add $proj $name [_option $options force 0]]
                incr added
            }
            if {!$added} { say "Every component is there already (--force writes them again)" }
            return 0
        }
        set what [_name $words $usage]
        set proj [::lyn::project::new [_dir $words 1]]
        set force [_option $options force 0]
        switch -- $command {
            ui:add { _created $proj [::lyn::uikit::add $proj $what $force] }
            ui:install {
                if {![file isfile $what]} { error "There is no file '$what'" }
                _created $proj [::lyn::uikit::install $proj [::lyn::project::_read $what] $force]
            }
            ui:export {
                set file [file normalize [if {[file isfile $what]} {set what} else {file join [dict get $proj rootDir] $what}]]
                if {![file isfile $file]} { error "There is no file '$what'" }
                set bundle [::lyn::uikit::export $proj $file $options]
                set out [_option $options out [file join [dict get $proj rootDir] dist ui [::lyn::json::jget_str $bundle name].lyn-ui.json]]
                # (its own output: exporting again is how it is brought up to date)
                _created $proj [::lyn::uikit::write_new [file normalize $out] "[::lyn::json::encode $bundle 0 1]\n" 1]
            }
        }
        return 0
    }

    proc cmd_services {command words} {
        if {$command eq "service:keygen"} {
            set pair [::lyn::crypto::ed25519_keygen]
            say "# Ed25519 key pair\n[dict get $pair publicPem]\n[dict get $pair privatePem]"
            return 0
        }
        load_app [_dir $words]
        set plan [dict create]
        foreach r [::lyn::rpc::all] {
            set service [expr {[dict exists $r attributes service] ? [dict get $r attributes service] : ""}]
            dict lappend plan [expr {$service eq "" ? "(this app)" : $service}] [dict get $r name]
        }
        dict for {service names} $plan { say "$service: [join [lsort $names] {, }]" }
        return 0
    }

    proc cmd_schedule {command words options} {
        set dir [_dir $words]
        # One task, for Run now in Lyn Studio (lib/lyn/taskruns.tcl)
        if {[_option $options task] ne ""} {
            set proj [::lyn::project::new $dir]
            ::lyn::activity::keep [dict get $proj cacheDir]
            ::lyn::taskruns::run_here [dict get $proj cacheDir] [_option $options task] [_option $options result] [list ::lyn::cli::load_app $dir]
            return 0
        }
        load_app $dir 1
        if {![llength [::lyn::schedule::list_tasks]]} { say "No scheduled tasks"; return 0 }
        if {$command eq "schedule:run"} {
            foreach r [::lyn::schedule::run_due] {
                say "  [dict get $r name]: [dict get $r status][expr {[dict get $r status] eq "failed" ? " ([dict get $r error])" : ""}]"
            }
        } else {
            foreach t [::lyn::schedule::list_tasks] {
                set problem [::lyn::schedule::problem [dict get $t expression]]
                say "  [dict get $t expression]  [dict get $t name] — [dict get $t description][if {$problem ne ""} {format { (%s)} $problem}]"
            }
        }
        return 0
    }

    # One command. Returns the program's code
    proc main {argv} {
        variable commands
        set command [lindex $argv 0]
        set rest [lrange $argv 1 end]
        # (Tcl 9 fails at a character that the terminal doesn't know, where Tcl 8 prints a ?)
        fconfigure stdout {*}$::lyn::util::lenient
        if {$command in {{} help --help -h}} { say [help]; return 0 }
        if {$command in {version --version}} { say "lyn-tcl $::lyn::version (Tcl [info patchlevel])"; return 0 }
        if {$command eq "test"} {
            return [catch {exec [info nameofexecutable] [file join [::lyn::root_dir] tests run_all.tcl] {*}$rest >@stdout 2>@stderr}]
        }
        if {![dict exists $commands $command]} { error "Unknown command '$command'. Run '[me] help' for what there is." }
        if {$command ne "lsp" && ("--help" in $rest || "-h" in $rest)} { say [help]; return 0 }
        foreach {words options} [parse $command $rest] break
        switch -glob -- $command {
            new { return [cmd_new $words $options] }
            check - build { return [cmd_check $words $options] }
            list - routes { return [cmd_list $words $options] }
            serve - dev { serve $words $options; vwait ::lyn::server::_forever; return 0 }
            migrate* { return [cmd_migrate $command $words] }
            queue:* { return [cmd_queue $command $words $options] }
            schedule:* { return [cmd_schedule $command $words $options] }
            make* { return [cmd_make $command $words $options] }
            ui:* { return [cmd_ui $command $words $options] }
            lsp { ::lyn::lsp::serve stdin stdout; return 0 }
        }
        return [cmd_services $command $words]
    }
}
