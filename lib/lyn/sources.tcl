# lib/lyn/sources.tcl — The names of source files. Card.lynt and Card.ltcl are the same kind of file: a project may use either
# extension, or both side by side. "extension" in lyn.json says which one the generators write.

namespace eval ::lyn::sources {
    variable extensions {lynt ltcl}   ;# the default first
    variable pattern {\.(?:lynt|ltcl)}

    proc is {path} { variable pattern; return [regexp "\[^/\]$pattern\$" $path] }

    # The file's name without its folder and extension: Index for ui/pages/Index.ltcl
    proc name {path} { return [expr {[is $path] ? [file rootname [file tail $path]] : [file tail $path]}] }

    # Where a generator writes a component or page: the file that is there with either extension, so that there's never a second one
    # beside it, else a new one with the project's
    proc target {proj key name} {
        variable extensions
        foreach extension $extensions {
            set path [::lyn::project::path_of $proj $key $name.$extension]
            if {[file exists $path] || ![catch {file link $path}]} { return $path }
        }
        return [::lyn::project::path_of $proj $key $name.[dict get $proj config extension]]
    }

    # The extension for a new app
    proc checked {extension} {
        variable extensions
        if {$extension ni $extensions} { ::lyn::throw_http 422 "Unknown extension '$extension': Lyn's source files end in .[join $extensions { or .}]" }
        return $extension
    }
}
