# lib/lyn/demo_child.tcl — The process that draws one demo of Studio's Online Explorer: see lib/lyn/demo.tcl.
#
#   tclsh demo_child.tcl <folder with component.lynt, demo.lynt and title.txt> <most bytes>
#
# It prints the page, and makes the file `done` when that is all of it.

lassign $argv dir max_bytes
if {[catch {
    foreach name {component.lynt demo.lynt title.txt} {
        set fh [open [file join $dir $name] r]
        fconfigure $fh -encoding utf-8
        set given($name) [read $fh]
        close $fh
    }

    # The framework, in an interpreter without the commands that reach outside. They are there while the framework's own files
    # load, and gone before a line of the demo is read
    set box [interp create -safe]
    set outside {open fconfigure glob pwd}
    foreach command $outside { interp expose $box $command }
    # (these two are the outer interpreter's: a safe one of Tcl 8.6 keeps most of what they do for itself)
    foreach command {file encoding} { interp alias $box $command {} $command }
    interp eval $box {package provide sqlite3 3}
    # (it has no environment but this)
    interp eval $box [list set ::env(TMPDIR) [file join $dir tmp]]
    set here [file dirname [file normalize [info script]]]
    foreach module {core json crypto env http middleware db auth permissions validation batteries runtime js jsx flow ssr compiler routing rpc admin} {
        interp invokehidden $box source [file join $here $module.tcl]
    }
    interp eval $box {
        ::lyn::browser_runtime::_ensure_loaded
        proc draw {files title} {
            set parsed [list]
            foreach {name source} $files { lappend parsed [::lyn::compiler::parse_source $source $name] }
            set table [::lyn::routing::new_table]
            foreach f [::lyn::compiler::link $parsed] { ::lyn::compiler::register_compiled_file $f table }
            if {[::lyn::component::get Demo] eq ""} { error "demo.lynt has no component called Demo" }
            ::lyn::page::begin_request / localhost
            ::lyn::component::begin_request
            set body [::lyn::component::render_component Demo]
            set named [::lyn::page::get_title]
            return [::lyn::page::document $body [dict create title [expr {$named ne "" ? $named : $title}] headTags [::lyn::page::get_head_tags] \
                componentJs [::lyn::component::collected_js] hasInteractive [::lyn::component::has_interactive] navigation mpa inlineRuntime 1 \
                bodyStyle "margin:0;padding:16px;background:#f8fafc;font-family:ui-sans-serif,system-ui,sans-serif"]]
        }
    }
    # What is left of them: paths as text, and characters as bytes
    foreach command $outside { interp hide $box $command }
    interp alias $box file {} only {join split tail dirname extension rootname} file
    interp alias $box encoding {} only {convertto convertfrom} encoding
    interp alias $box ::lyn::crypto::random_bytes {} random_bytes
    interp recursionlimit $box 400

    proc only {allowed command what args} {
        if {$what ni $allowed} { error "A demo can't use `$command $what`" }
        return [$command $what {*}$args]
    }
    proc random_bytes {n} {
        set fh [open /dev/urandom rb]
        set data [read $fh [expr {min(1024, int($n))}]]
        close $fh
        return $data
    }

    set page [interp eval $box [list draw [list component.lynt $given(component.lynt) demo.lynt $given(demo.lynt)] $given(title.txt)]]
    if {[string length $page] > $max_bytes} { error "it made more than $max_bytes bytes" }
} why]} {
    fconfigure stderr -encoding utf-8
    puts stderr $why
    exit 1
}
fconfigure stdout -encoding utf-8 -translation lf
puts -nonewline $page
flush stdout
close [open [file join $dir done] w]
exit 0
