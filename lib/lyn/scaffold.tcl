# lib/lyn/scaffold.tcl — What `lynt new` writes: the project layout that every Lyn framework has (docs/project-structure.md)

namespace eval ::lyn::scaffold {
    # What may be in the folder of a new app already: `git init` or a new repository on GitHub came first
    variable kept {.git .gitignore .gitattributes .github .DS_Store README.md LICENSE}
    variable folders {app app/models ui/pages ui/components public database/migrations}
    variable ignored {.env .lyn-cache/ database/*.sqlite*}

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

    proc _files {} {
        return {
            app/boot.tcl {
                # Runs once at the start, before the first request: the place for models, gates, jobs, channels and middlewares.
                namespace eval app {
                    proc boot {appId rootDir} {
                        # The models that `lynt make:model` writes
                        foreach file [lsort [glob -nocomplain -directory [file join $rootDir app models] *.tcl]] {
                            uplevel #0 [list source -encoding utf-8 $file]
                        }
                    }
                }
            }
            public/app.css {
                body { font-family: system-ui, sans-serif; max-width: 860px; margin: 40px auto; padding: 0 20px; color: #0f172a; background: #f8fafc }
            }
            ui/pages/layout.lynt {
                namespace eval app::pages {
                    proc Layout {children} {
                        Page::head {<link rel="stylesheet" href="/app.css">}
                        return (<main>{$children}</main>)
                    }
                }
            }
            ui/pages/index.lynt {
                namespace eval app::pages {
                    proc Home {} {
                        set name [::lyn::env::get APP_NAME "Lyn"]
                        Page::title $name
                        return (
                            <>
                                <h1>{$name}</h1>
                                <Counter />
                            </>
                        )
                    }
                }
            }
            ui/components/Counter.lynt {
                namespace eval app::components {
                    # @Server
                    proc square {n:int} { return [expr {$n * $n}] }

                    proc Counter {} {
                        set n [state 1]
                        set answer [state ""]
                        return (
                            <p>
                                {$n} <button onClick={() => $n = $n + 1}>Add one</button>
                                <button onClick={() => $answer = square($n)}>Square it on the server</button>
                                {$answer}
                            </p>
                        )
                    }
                }
            }
        }
    }

    # A new app in a folder that isn't there, or that is empty. Returns the files, as paths in it
    proc create {dir {name ""} {extension lynt}} {
        ::lyn::sources::checked $extension
        variable kept; variable folders; variable ignored
        if {[file exists $dir] && ![file isdirectory $dir]} { ::lyn::throw_http 409 "'$dir' is a file, not a folder." }
        foreach f [glob -nocomplain -tails -directory $dir * .*] {
            if {$f ni [concat {. ..} $kept]} { ::lyn::throw_http 409 "Directory '$dir' already exists and is not empty." }
        }
        set root [file normalize $dir]
        if {$name eq ""} { set name [app_name $root] }
        set files [list lyn.json [config_text $name $extension] .gitignore "[join $ignored \n]\n"]
        # (without the margin that the texts have here)
        foreach {path text} [_files] {
            if {[::lyn::sources::is $path]} { set path [file rootname $path].$extension }
            lappend files $path "[string trim [string map [list "\n                " "\n"] $text]]\n"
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
