# lib/lyn/uikit.tcl — The UI Kit (`lynt ui:add`), components as bundles to pass on (.lyn-ui.json), and what `lynt make` writes:
# components, models, migrations and whole pages for a table. Studio's UI & Generator tab uses the same.

namespace eval ::lyn::uikit {
    variable schema "lyn-ui/v1"

    # Components that are copied into a project, from resources/ui-kit
    proc list_components {} {
        set out [list]
        foreach {name category description tags} {
            DataTable Data {Table with search, sorting, a page size, page buttons and rows to pick} {table list sort search pagination}
            Pagination Navigation {Page numbers with gaps, Prev and Next, as links that work without JavaScript} {pagination navigation ssr spa}
            VirtualList Data {List that draws only the rows in view, for 10,000 and more} {virtual list performance scroll}
            CrudPanel CRUD {List with a form to add, change and delete, in the browser's memory} {crud table form admin}
            Modal Overlay {Button that opens a dialog; Escape closes it} {dialog overlay}
            Toast Feedback {Message from a shared context value} {message notification context}
            Badge Display {Short label in four tones} {label status}
            Card Layout {Box with a title around anything} {box panel}
        } { lappend out [dict create name $name version 1.0.0 category $category description $description tags $tags] }
        return $out
    }

    proc _resource {args} {
        set fh [open [file join [::lyn::root_dir] resources {*}$args] r]
        ::lyn::util::text_file $fh
        set text [read $fh]
        close $fh
        return $text
    }

    proc _find {name} {
        set names [list]
        foreach c [list_components] {
            if {[string equal -nocase [dict get $c name] $name]} { return [dict get $c name] }
            lappend names [dict get $c name]
        }
        ::lyn::throw_http 404 "There is no UI Kit component '$name'. There are: [join $names {, }]"
    }
    proc source_of {name} { return [_resource ui-kit [_find $name].lynt] }

    proc _check_name {name} {
        if {![regexp {^[A-Z][A-Za-z0-9]*$} $name]} { ::lyn::throw_http 422 "'$name' isn't a component name: it starts with a capital and has only letters and digits" }
    }

    # ------------------------------------------------------------------ files

    # Writes a file that wasn't there, or with `force` one that was. Never through a link: that would change a file somewhere
    # else, even one that isn't there yet. Of two at once, one writes it and the other hears that it exists
    proc write_new {path text {force 0} {hint "use --force to overwrite it"}} {
        if {![catch {file link $path}]} { ::lyn::throw_http 409 "$path is a symbolic link: not writing through it" }
        if {[catch {file mkdir [file dirname $path]} why]} { ::lyn::throw_http 500 "Can't make the folder [file dirname $path]: $why" }
        if {[catch {open $path [expr {$force ? {WRONLY CREAT TRUNC} : {WRONLY CREAT EXCL}}]} fh]} {
            if {!$force && [file exists $path]} { ::lyn::throw_http 409 "$path exists already ($hint)" }
            ::lyn::throw_http 500 "Can't write $path: $fh"
        }
        ::lyn::util::text_file $fh -translation lf
        puts -nonewline $fh $text
        close $fh
        return $path
    }

    # The errors that a file would bring into the project: its own, and those it causes elsewhere
    proc problems_with {proj path text} {
        set before [list]
        foreach e [::lyn::project::check $proj] { if {[dict get $e file] ne $path} { lappend before [dict get $e file] [dict get $e message] } }
        set kept $::lyn::project::unsaved
        dict set ::lyn::project::unsaved $path $text
        set rc [catch {::lyn::project::check $proj} errors opts]
        set ::lyn::project::unsaved $kept
        if {$rc} { return -options $opts $errors }
        set out [list]
        foreach e $errors {
            set known 0
            foreach {file message} $before { if {$file eq [dict get $e file] && $message eq [dict get $e message]} { set known 1 } }
            if {!$known} { lappend out $e }
        }
        return $out
    }

    # Puts a component in the project's folder for components, in the namespace of that folder, if the project still compiles
    # with it. `requires`: the components it says it needs. Returns the path
    proc _put {proj name source force {requires {}}} {
        set path [::lyn::sources::target $proj components $name]
        set text [in_namespace $source [::lyn::project::namespace_of $proj [file dirname $path]]]
        # First what is certain, before the compiler takes its time
        if {!$force && [file exists $path]} { ::lyn::throw_http 409 "[::lyn::project::short_path $proj $path] exists already (--force, or force in Studio, overwrites it)" }
        set problems [problems_with $proj $path $text]
        if {[llength $problems]} {
            set why [dict get [lindex $problems 0] message]
            set missing [list]
            foreach n $requires { if {$n ni [_component_names $proj]} { lappend missing $n } }
            if {[llength $missing]} { ::lyn::throw_http 422 "$name needs [join $missing {, }], which this project doesn't have: install that first ($why)" }
            ::lyn::throw_http 422 "$name doesn't compile here: $why"
        }
        return [write_new $path $text $force "--force, or force in Studio, overwrites it"]
    }

    proc _component_names {proj} {
        set out [list]
        foreach c [dict get [::lyn::json::unwrap [::lyn::graph::build $proj]] components] { lappend out [dict get $c name] }
        return $out
    }

    # The source with another namespace around its procs
    proc in_namespace {source ns} {
        if {![regexp {^[a-z_][a-z0-9_]*(?:::[a-z_][a-z0-9_]*)*$} $ns]} { ::lyn::throw_http 422 "'$ns' isn't a namespace" }
        if {![regexp -indices -line {^[ \t]*namespace[ \t]+eval[ \t]+([^\s\u007b]+)[ \t]*\u007b} $source all at]} { return $source }
        return [string replace $source {*}$at $ns]
    }

    proc is_installed {proj name} {
        return [expr {[regexp {^[A-Za-z0-9_]+$} $name] && [file isfile [::lyn::sources::target $proj components $name]]}]
    }

    # A component of the kit, in the project. Returns its path
    proc add {proj name {force 0}} {
        set name [_find $name]
        return [_put $proj $name [source_of $name] $force]
    }

    # ------------------------------------------------------------------ bundles

    # A component name out of what somebody typed: letters, digits and _, the first one a letter in capitals
    proc clean_name {name} {
        set clean [regsub -all {[^A-Za-z0-9_]} $name ""]
        if {[regexp {[/\\]|\.\.} $name] || ![regexp {^[A-Za-z]} $clean]} { ::lyn::throw_http 422 "'$name' isn't a component name" }
        return [string toupper $clean 0 0]
    }

    # A source file of the project as a bundle, a typed object. about: {name version author description}, each may be empty. The
    # components of other files that it uses are in `requires`
    proc export {proj path {about {}}} {
        set source [::lyn::project::_read $path]
        set own [list]; set uses [list]
        if {[catch {::lyn::compiler::parse_source $source $path} parsed]} { ::lyn::throw_http 422 $parsed }
        foreach p [dict get $parsed procs] { if {[dict get $p kind] eq "component"} { lappend own [dict get $p name] } }
        set shown [::lyn::project::short_path $proj $path]
        if {![llength $own]} { ::lyn::throw_http 422 "$shown has no component" }
        set all [_component_names $proj]
        foreach c [dict get [::lyn::json::unwrap [::lyn::graph::build $proj]] components] {
            if {[dict get $c name] ni $own} { continue }
            foreach r [dict get $c renders] {
                set n [lindex [split [dict get $r component] :] end]
                if {$n ne "" && $n in $all && $n ni $own && $n ni $uses} { lappend uses $n }
            }
        }
        foreach k {name version author description} { set $k [if {[dict exists $about $k]} {dict get $about $k}] }
        set name [clean_name [if {$name ne ""} {set name} else {lindex $own 0}]]
        if {$version eq ""} { set version 1.0.0 }
        if {$description eq ""} { set description "Shareable Lyn UI component ($name)" }
        set out [list schema [::lyn::json::jstr $::lyn::uikit::schema] name [::lyn::json::jstr $name] version [::lyn::json::jstr $version] \
            description [::lyn::json::jstr $description] author [::lyn::json::jstr $author] license [::lyn::json::jstr MIT] tags [_texts lyn-ui] \
            components [_texts $own] source [::lyn::json::jstr $source]]
        if {[llength $uses]} { lappend out requires [_texts $uses] }
        return [::lyn::json::obj {*}$out]
    }
    proc _texts {list} {
        set out [list]
        foreach v $list { lappend out [::lyn::json::jstr $v] }
        return [::lyn::json::jarr $out]
    }

    # A bundle, as its JSON text, into the project. Returns the path
    proc install {proj json {force 0}} {
        if {[catch {::lyn::json::parse $json 32} b]} { ::lyn::throw_http 422 "Invalid .lyn-ui.json bundle: $b" }
        if {[::lyn::json::jtype $b] ne "object" || [::lyn::json::jget_str $b schema ""] ne $::lyn::uikit::schema} {
            ::lyn::throw_http 422 "Unsupported UI bundle schema (expected $::lyn::uikit::schema)"
        }
        set d [::lyn::json::jval $b]
        foreach key {name source} {
            if {![dict exists $d $key]} { ::lyn::throw_http 422 "The UI bundle has no \"$key\"" }
            if {[::lyn::json::jtype [dict get $d $key]] ne "string"} { ::lyn::throw_http 422 "The UI bundle's \"$key\" must be text" }
            set $key [::lyn::json::jval [dict get $d $key]]
        }
        if {[::lyn::util::trim $source] eq ""} { ::lyn::throw_http 422 "The UI bundle has no source" }
        set requires [list]
        if {[dict exists $d requires] && [::lyn::json::jtype [dict get $d requires]] eq "array"} {
            foreach r [::lyn::json::jval [dict get $d requires]] { if {[::lyn::json::jtype $r] eq "string"} { lappend requires [::lyn::json::jval $r] } }
        }
        return [_put $proj [clean_name $name] $source $force $requires]
    }

    # ------------------------------------------------------------------ `lynt make`

    # A component to start from
    proc generate_component {name {ns app::components}} {
        _check_name $name
        return [string map [list %name% $name %ns% $ns] {namespace eval %ns% {
    proc %name% {{title:string "%name%"} {children ""}} {
        return (
            <section>
                <h3>{$title}</h3>
                {$children}
            </section>
        )
    }
}
}]
    }

    proc make_component {proj name {force 0}} {
        _check_name $name
        set path [::lyn::sources::target $proj components $name]
        return [write_new $path [generate_component $name [::lyn::project::namespace_of $proj [file dirname $path]]] $force]
    }

    # Words of a name: "order-items", order_items and OrderItems are Order Items
    proc studly {name} {
        set out ""
        foreach w [split [regsub -all {[^A-Za-z0-9]+} $name " "] " "] { append out [string toupper $w 0 0] }
        return $out
    }
    proc snake {name} { return [string tolower [regsub -all {([A-Za-z0-9])([A-Z])} $name {\1_\2}]] }
    proc plural {word} {
        if {[regexp -nocase {[^aeiou]y$} $word]} { return "[string range $word 0 end-1]ies" }
        return [expr {[string match -nocase *s $word] ? $word : "${word}s"}]
    }
    proc singular {word} {
        if {[regexp -nocase {[^aeiou]ies$} $word]} { return "[string range $word 0 end-3]y" }
        if {[regexp -nocase {(?:ss|sh|ch|x|z)es$} $word]} { return [string range $word 0 end-2] }
        if {[regexp -nocase {(?:ss|us|is|news|series)$} $word]} { return $word }
        return [regsub -nocase {s$} $word ""]
    }
    proc _usable {name} { return [regexp {^[A-Za-z_][A-Za-z0-9_]*$} $name] }
    proc _label {name} {
        set out [list]
        foreach w [split [::lyn::util::trim [string map {_ " "} $name]] " "] { if {$w ne ""} { lappend out [string toupper $w 0 0] } }
        return [join $out " "]
    }
    proc _field {name type required} { return [dict create name $name type $type label [_label $name] required $required] }

    # "title:string,price:float,notes:text:nullable" as {name type label required} each
    proc parse_fields {spec} {
        set out [list]
        set seen [list]
        foreach part [split $spec ,] {
            foreach {name type rule} [concat [split [::lyn::util::trim $part] :] [list "" ""]] break
            set name [regsub -all {[^A-Za-z0-9_]} $name ""]
            set type [string tolower [::lyn::util::trim $type]]
            if {$name eq "" || [string tolower $name] in [concat id $seen]} { continue }
            if {![_usable $name]} { ::lyn::throw_http 422 "'$name' isn't a name for a field: it starts with a letter" }
            lappend seen [string tolower $name]
            if {$type eq ""} { set type string }
            if {$type ni {string text int integer float number bool boolean email}} {
                ::lyn::throw_http 422 "Unknown type '$type' of the field $name. There are: string, text, int, float, bool, email"
            }
            set rule [string tolower [::lyn::util::trim $rule]]
            if {$rule ni {{} nullable required}} { ::lyn::throw_http 422 "'$name:$type:$rule' isn't a field: after the type comes only :nullable" }
            set type [string map {integer int boolean bool number float} $type]
            lappend out [_field $name $type [expr {$rule ne "nullable"}]]
        }
        return $out
    }

    proc _type_of_column {type} {
        set t [string tolower $type]
        if {[string match *bool* $t]} { return bool }
        if {[string match *int* $t]} { return int }
        if {[regexp {real|float|double|dec|numeric} $t]} { return float }
        return string
    }

    # What a page for a model or a table is made of: {singular plural table exists fields}. A table that is there is used as it is,
    # with its own name and columns
    proc plan {given fields} {
        # (SQLite writes beside a database that it only reads: in a folder that is closed it can't)
        if {[catch {::lyn::db::tables} tables]} { ::lyn::throw_http 500 "Can't read the project's database: $tables" }
        set exists 1
        if {$given in $tables} {
            set table $given
            set plural [studly $given]
            set singular [singular $plural]
        } else {
            set singular [studly [lindex [split [string map {\\ :} $given] :] end]]
            set plural [plural $singular]
            set table [snake $plural]
            if {$table ni $tables} {
                # "Person" with a table person, not persons
                if {[snake $singular] in $tables} { set table [snake $singular] } else { set exists 0 }
            }
        }
        if {![regexp {^[A-Za-z]} $singular]} { ::lyn::throw_http 422 "'$given' isn't a name for a model: it starts with a letter" }
        if {![_usable $table]} { ::lyn::throw_http 422 "The generator can't write a page for the table '$table': its name may only have letters, digits and underscores" }
        set columns [expr {$exists ? [::lyn::db::columns $table] : [list]}]
        if {$exists} {
            set names [list]
            foreach c $columns { lappend names [dict get $c name] }
            if {"id" ni $names} { ::lyn::throw_http 422 "The table '$table' has no id column, which a CRUD page finds its rows by" }
            foreach f $fields { if {[dict get $f name] ni $names} { ::lyn::throw_http 422 "The table '$table' has no column '[dict get $f name]'" } }
        }
        # Columns with a password or a token, or with somebody's rights, are left out, unless somebody asked for them by name:
        # {name needed} of each
        set secret [list]
        if {![llength $fields]} {
            foreach c $columns {
                set n [dict get $c name]
                if {[dict get $c pk] || ![_usable $n] || $n in {id created_at updated_at deleted_at}} { continue }
                if {[_left_out $n]} { lappend secret $n [expr {[dict get $c notnull] && [dict get $c dflt_value] eq ""}]; continue }
                lappend fields [_field $n [_type_of_column [dict get $c type]] [expr {[dict get $c notnull] && [dict get $c dflt_value] eq ""}]]
            }
        }
        if {![llength $fields] && $exists} { ::lyn::throw_http 422 "The table '$table' has no column that a page can show by itself: name the ones you want as fields (--fields=name:string)" }
        if {![llength $fields]} { set fields [list [_field name string 1] [_field status string 0]] }
        return [dict create singular $singular plural $plural table $table exists $exists fields $fields secret $secret]
    }

    # By its name a column holds a secret, or decides who may do what (a form for everybody mustn't change that)
    proc _left_out {name} {
        if {[::lyn::redact::is_sensitive $name]} { return 1 }
        return [regexp -nocase {(?:^|_)(?:salt|otp)(?:_|$)|^roles?$|^is_?(?:admin|staff|superuser)$|^admin$|permissions?$} $name]
    }

    # The page's text
    # access: public (everyone), user (who is signed in) or admin (whom the gate admin lets in). route: when it isn't the file's
    proc generate_crud {plan ns {virtual 0} {access user} {route ""}} {
        set columns [list]; set rules [list]
        set names [list]; set ints id; set doubles [list]; set bools [list]
        foreach f [dict get $plan fields] {
            foreach k {name type label required} { set $k [dict get $f $k] }
            lappend names $name
            switch -- $type { int { lappend ints $name } float { lappend doubles $name } bool { lappend bools $name } }
            lappend columns "\[obj key \[jstr $name\] label \[jstr \"$label\"\] type \[jstr $type\] required \[jbool $required\]\]"
            lappend rules "$name \"[expr {$required && $type ne {bool} ? {required} : {nullable}}]|[dict get {string {string|max:255} text string int int float numeric bool bool email {email|max:255}} $type]\""
        }
        set quoted [list]; set likes [list]; set sets [list]
        foreach n $names {
            lappend quoted "\"$n\""
            lappend likes "\"$n\" LIKE ? ESCAPE '\\'"
            lappend sets "\"$n\" = ?"
        }
        set guard [dict get [list public "" user "    # @Auth\n" admin "    # @Auth(\"admin\")\n"] $access]
        set open [dict get [list public "# Everyone can open this page and call its functions: put # @Auth above each to ask for a sign-in.\n" user "" \
            admin "# Accounts are for administrators: the gate \"admin\" (::lyn::auth::define_gate in app/boot.tcl) says who that is.\n"] $access]
        if {[dict size [dict get $plan secret]]} {
            append open "# Left out, because they hold secrets or rights: [join [dict keys [dict get $plan secret]] {, }].\n"
            set needed [dict keys [dict filter [dict get $plan secret] value 1]]
            if {[llength $needed]} { append open "# A new row can't be saved without [join $needed { and }] (NOT NULL): give it a value in save_[snake [dict get $plan singular]].\n" }
        }
        set text [_resource templates crud.lynt]
        # One of the two ways to show the rows
        foreach {mark keep} [list paged [expr {!$virtual}] virtual $virtual] {
            regsub -all "(?n)^ *#(?:$mark)\\{\\n" $text \x01 text
            regsub -all "(?n)^ *#\\}$mark\\n" $text \x02 text
            regsub -all {\x01([^\x01\x02]*)\x02} $text [expr {$keep ? {\1} : ""}] text
        }
        return [string map [list %ns% $ns %Plural% [dict get $plan plural] %Singular% [dict get $plan singular] %plural% [snake [dict get $plan plural]] \
            %singular% [snake [dict get $plan singular]] %table% [dict get $plan table] %auth% $guard %open% $open %perPage% [expr {$virtual ? 500 : 15}] \
            %columns% [join $columns " \\\n            "] %rules% [join $rules "\n            "] %names% [join $names " "] %select% [join $quoted ", "] %selectText% [string map {\" \\\"} [join $quoted ", "]] \
            %likes% [join $likes " OR "] %sets% [join $sets ", "] %marks% [join [lrepeat [llength $names] ?] ", "] \
            %ints% $ints %doubles% $doubles %bools% $bools] $text]
    }

    # The table's migration
    proc generate_migration {plan} {
        set columns [list "    id INTEGER PRIMARY KEY AUTOINCREMENT"]
        foreach f [dict get $plan fields] {
            lappend columns "    \"[dict get $f name]\" [dict get {string TEXT text TEXT email TEXT int INTEGER float REAL bool BOOLEAN} [dict get $f type]][expr {[dict get $f type] eq {bool} ? { NOT NULL DEFAULT 0} : [dict get $f required] ? { NOT NULL} : {}}]"
        }
        return "-- UP\nCREATE TABLE \"[dict get $plan table]\" (\n[join $columns ",\n"]\n);\n\n-- DOWN\nDROP TABLE \"[dict get $plan table]\";\n"
    }

    proc migration_path {proj name} {
        if {![regexp {^[A-Za-z0-9_]+$} $name]} { ::lyn::throw_http 422 "A migration name has only letters, digits and _" }
        set there [glob -nocomplain -tails -directory [::lyn::project::path_of $proj migrations] *]
        return [::lyn::project::path_of $proj migrations "[::lyn::migrations::next_stamp $there]_$name.sql"]
    }

    # A page to list, search, add, change and delete the rows of a table, with its server functions, and the migration of a table
    # that isn't there. {path component table route migration access}: migration is "" when there was no need for one. Nothing stays if the
    # project doesn't compile with the page or its address is taken.
    # Who may open it, and call its functions: who is signed in; for the table with the accounts whom the gate admin lets in; with
    # `public` everyone.
    proc crud {proj given {fieldSpec ""} {virtual 0} {public 0} {force 0}} {
        if {[dict get $proj config pages] eq ""} { ::lyn::throw_http 422 "This project has no pages folder: set \"pages\" in lyn.json" }
        set plan [plan $given [parse_fields $fieldSpec]]
        set component [dict get $plan plural]
        # Pages, layouts and what isn't found have names of their own
        set file [snake $component]
        if {$file in {index layout not_found}} { append file _page; append component Page }
        dict set plan plural $component
        set path [::lyn::sources::target $proj pages $file]
        # /log-entries; an older page that is there keeps its file, log_entries
        if {![file exists $path]} {
            set file [string map {_ -} $file]
            set path [::lyn::sources::target $proj pages $file]
        }
        set access [expr {$public ? "public" : [string tolower [dict get $plan table]] eq [string tolower $::lyn::auth::table_name] ? "admin" : "user"}]
        if {!$force && [file exists $path]} { ::lyn::throw_http 409 "[::lyn::project::short_path $proj $path] exists already (--force, or force in Studio, overwrites it)" }
        set text [generate_crud $plan [::lyn::project::namespace_of $proj [file dirname $path]] $virtual $access]
        set problems [problems_with $proj $path $text]
        if {[llength $problems]} { ::lyn::throw_http 422 "The page would not work here, so it was not written: [dict get [lindex $problems 0] message]" }
        set table [dict get $plan table]
        set migration ""
        if {![dict get $plan exists]} {
            set waiting [lindex [glob -nocomplain -directory [::lyn::project::path_of $proj migrations] *_create_$table.sql *_create_${table}_table.sql] 0]
            if {$waiting eq ""} {
                set migration [write_new [migration_path $proj create_$table] [generate_migration $plan]]
            } elseif {!$force || [::lyn::project::_read $waiting] ne [generate_migration $plan]} {
                ::lyn::throw_http 409 "[::lyn::project::short_path $proj $waiting] makes the table $table and hasn't run: `lynt migrate` first, then make the page without fields"
            }
        }
        if {[catch {write_new $path $text $force} why opts]} {
            if {$migration ne ""} { file delete $migration }
            return -options $opts $why
        }
        return [dict create path $path component $component table $table route [::lyn::routing::file_path_to_pattern $file] migration $migration access $access]
    }

    # A page of its own: Prices is ui/pages/prices.lynt, at /prices. {path route}
    proc make_page {proj name {force 0}} {
        if {[dict get $proj config pages] eq ""} { ::lyn::throw_http 422 "This project has no pages folder: set \"pages\" in lyn.json" }
        set page [studly $name]
        if {![regexp {^[A-Z][A-Za-z0-9]*$} $page]} { ::lyn::throw_http 422 "'$name' isn't a name for a page: it starts with a letter, for example Prices" }
        set file [string map {_ -} [snake $page]]
        set path [::lyn::sources::target $proj pages $file]
        if {!$force && [file exists $path]} { ::lyn::throw_http 409 "[::lyn::project::short_path $proj $path] exists already (--force overwrites it)" }
        set label [_label [snake $page]]
        set text "namespace eval [::lyn::project::namespace_of $proj [file dirname $path]] \{
    proc $page \{\} \{
        Page::title \"$label\"
        return (
            <>
                <h1>$label</h1>
            </>
        )
    \}
\}
"
        set problems [problems_with $proj $path $text]
        if {[llength $problems]} { ::lyn::throw_http 422 "The page would not work here, so it was not written: [dict get [lindex $problems 0] message]" }
        return [dict create path [write_new $path $text $force] route [::lyn::routing::file_path_to_pattern $file]]
    }

    # A model in app/models, and with `migration` its table. Returns the files
    proc make_model {proj name {fieldSpec ""} {migration 0} {force 0}} {
        _check_name $name
        set fields [parse_fields $fieldSpec]
        if {![llength $fields]} { set fields [list [_field title string 1]] }
        set table [snake [plural $name]]
        set names [list]
        foreach f $fields { lappend names [dict get $f name] }
        set path [file join [dict get $proj rootDir] app models $name.tcl]
        set out [list [write_new $path "# app/boot.tcl loads every file in this folder.\n::lyn::model::define $name \{table $table fillable \{[join $names " "]\}\}\n" $force]]
        if {$migration} { lappend out [write_new [migration_path $proj create_$table] [generate_migration [dict create table $table fields $fields]]] }
        return $out
    }
}
