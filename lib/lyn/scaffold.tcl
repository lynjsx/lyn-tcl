# lib/lyn/scaffold.tcl — What `lynt new` writes: the project layout that every Lyn framework has (docs/project-structure.md)

namespace eval ::lyn::scaffold {
    # What may be in the folder of a new app already: `git init` or a new repository on GitHub came first
    variable kept {.git .gitignore .gitattributes .github .DS_Store README.md LICENSE}
    variable folders {app app/models ui/pages ui/components public database/migrations}
    variable ignored {.env .lyn-cache/ /dist/ /build/ database/*.sqlite*}

    # "my-shop" is "My Shop"
    proc app_name {dir} {
        set out [list]
        foreach w [split [regsub -all {[^[:alnum:]]+} [file tail [file normalize $dir]] " "] " "] { if {$w ne ""} { lappend out [string toupper $w 0 0] } }
        return [if {[llength $out]} {join $out " "} else {format %s "Lyn App"}]
    }

    # lyn.json with every key, so that each is easy to find and change
    proc config_text {name {extension lynt}} {
        set j [list]
        foreach {k v} [list pages ui/pages components ui/components extension $extension public public cache .lyn-cache navigation spa bootstrap app/boot.tcl database database/app.sqlite migrations database/migrations] {
            lappend j $k [::lyn::json::jstr $v]
        }
        set text [::lyn::json::encode [::lyn::json::obj name [::lyn::json::jstr $name] sources [::lyn::json::obj ui [::lyn::json::jstr app]] {*}$j port [::lyn::json::jint 8080]] 0 1]
        # With four spaces, as the other Lyn frameworks write it
        return "[regsub -all -line {^ +} $text {&&}]\n"
    }

    # The files of a starter in resources/starters, as {path text ...}: the later folders' files take the place of the earlier ones'
    variable presets {
        default {base account} minimal {base} api {base api} saas {base account saas}
    }
    # What a starter leaves out of the folders before it
    variable without {api {public/style.css ui/pages/layout.lynt ui/components/Counter.lynt}}

    proc _files {preset} {
        variable presets; variable without
        set home [file join [::lyn::root_dir] resources starters]
        set files [dict create]
        foreach part [dict get $presets $preset] {
            foreach path [_below [file join $home $part]] { dict set files $path [::lyn::project::_read [file join $home $part $path]] }
        }
        if {[dict exists $without $preset]} { foreach path [dict get $without $preset] { dict unset files $path } }
        # Its migrations are 1_create_users.sql, 2_...: their names begin with the time from here on, in that order
        set names [list]
        foreach path [lsort [dict keys $files database/migrations/*]] {
            set name "[::lyn::migrations::next_stamp $names]_[regsub {^\d+_} [file tail $path] {}]"
            lappend names $name
            dict set files database/migrations/$name [dict get $files $path]
            dict unset files $path
        }
        if {[dict exists $files ui/pages/dashboard.lynt]} {
            set links [expr {$preset eq "saas" ? {<nav><a href="/projects">Projects</a><a href="/settings">Settings</a></nav>} : ""}]
            set text [dict get $files ui/pages/dashboard.lynt]
            dict set files ui/pages/dashboard.lynt [if {$links eq ""} {regsub {\n *@\{links\}} $text ""} else {string map [list "@{links}" $links] $text}]
        }
        return $files
    }

    proc _below {dir {at ""}} {
        set out [list]
        foreach f [lsort [glob -nocomplain -tails -directory [file join $dir $at] *]] {
            set path [file join $at $f]
            if {[file isdirectory [file join $dir $path]]} { lappend out {*}[_below $dir $path] } else { lappend out $path }
        }
        return $out
    }

    # A new app in a folder that isn't there, or that is empty. Returns the files, as paths in it
    proc create {dir {name ""} {extension lynt} {preset default}} {
        ::lyn::sources::checked $extension
        variable presets
        if {![dict exists $presets $preset]} { ::lyn::throw_http 422 "There is no starter '$preset'. There are: [join [dict keys $presets] {, }]" }
        variable kept; variable folders; variable ignored
        if {[file exists $dir] && ![file isdirectory $dir]} { ::lyn::throw_http 409 "'$dir' is a file, not a folder." }
        foreach f [glob -nocomplain -tails -directory $dir * .*] {
            if {$f ni [concat {. ..} $kept]} { ::lyn::throw_http 409 "Directory '$dir' already exists and is not empty." }
        }
        set root [file normalize $dir]
        if {$name eq ""} { set name [app_name $root] }
        set files [list lyn.json [config_text $name $extension] .gitignore "[join $ignored \n]\n"]
        foreach {path text} [_files $preset] {
            if {[::lyn::sources::is $path]} { set path [file rootname $path].$extension }
            lappend files $path $text
        }
        foreach folder $folders {
            if {![llength [lsearch -all -glob [dict keys $files] $folder/*]]} { lappend files $folder/.gitkeep "" }
        }
        set out [list]
        foreach {path text} $files {
            set full [file join $root $path]
            if {$path eq ".gitignore" && [file isfile $full]} {
                # .env has the app's key: a repository that was here first has to leave it out too
                set has [list]
                foreach line [split [::lyn::project::_read $full] \n] { lappend has [string trim $line] }
                set missing [list]
                foreach line $ignored { if {$line ni $has} { lappend missing $line } }
                if {[llength $missing]} {
                    set fh [open $full a]
                    puts $fh "\n[join $missing \n]"
                    close $fh
                }
                continue
            }
            ::lyn::uikit::write_new $full $text
            lappend out $path
        }
        ::lyn::env::write_private_file [file join $root .env] "APP_NAME=[::lyn::json::encode [::lyn::json::jstr $name]]\nAPP_ENV=development\nAPP_KEY=[::lyn::crypto::random_hex 32]\nDB_DSN=sqlite:database/app.sqlite\n"
        return [lsort [concat $out .env]]
    }
}
