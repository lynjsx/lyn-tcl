# lib/lyn/admin.tcl — The Admin Console of an app (`/_lyn/admin`): panels made of its endpoints and functions, and its roles, groups
# and permissions. Its pages are the same files in every Lyn framework (resources/ui/admin*.html); what they ask for is described in
# docs/studio-api.md.

namespace eval ::lyn::admin {
    variable prefix "/_lyn/admin"
    variable header_name "X-Lyn-Admin"
    variable hosts_env LYN_ADMIN_HOSTS
    variable types {table stats form action log detail chart import custom}
    variable inputs {text number checkbox select textarea json email password date datetime-local url tel color file}
    variable spec_keys {group groupOrder type title description icon order columns confirm danger submitLabel ability autoLoad fields hidden}
    variable field_keys {name label input type default required placeholder help options optionLabels min max step rows}
    # The role of an account that may use the console, when the app names no ability of its own
    variable administrator_roles {admin super superadmin super_admin owner}
    variable rbac_ability admin.rbac

    variable groups [dict create]      ;# name in small letters -> {name icon order description}
    variable registered [dict create]  ;# id -> {spec handler sourceFile line}
    variable endpoints [dict create]   ;# "METHOD /path" -> spec, for endpoints made in Tcl code
    variable functions [dict create]   ;# name -> function with # @Admin, from .lynt files

    # What a session signed in with is kept as a keyed hash. Sessions live in this process only, and so does the key
    variable mark_key ""

    proc reset {} {
        variable groups [dict create]
        variable registered [dict create]
        variable endpoints [dict create]
        variable functions [dict create]
    }

    # ------------------------------------------------------------------ what the app says about its panels

    # The icon, place and description of a tab. `icon` is a name of the page's icons: table, users, chart, settings…
    proc group {name {icon ""} {order 100} {description ""}} {
        variable groups
        set name [::lyn::util::trim $name]
        if {$name eq ""} { error "An admin group needs a name" }
        if {![string is integer -strict $order]} { error "Admin group $name: the order is a whole number, not '$order'" }
        dict set groups [string tolower $name] [dict create name $name icon $icon order $order description $description]
    }

    # A panel of Tcl code: handlerCmd gets {name value …} and the request
    proc register {id spec handlerCmd} {
        variable registered
        set id [::lyn::util::trim $id]
        if {$id eq ""} { error "An admin item needs an id" }
        set where [info frame -1]
        foreach {file line} {"" ""} {}
        if {[dict exists $where file]} { foreach {file line} [list [dict get $where file] [dict get $where line]] {} }
        dict set registered $id [dict create spec [item_spec $id $spec] handler $handlerCmd sourceFile $file line $line]
    }

    # The panel of an endpoint that Tcl code made (::lyn::routing::add_endpoint): GET /api/orders {group Orders …}. In a .lynt
    # file it is # @Admin(…) above the proc
    proc register_endpoint {args} {
        variable endpoints
        # Up to 0.2.3 it was called with {id method path name spec ?file?}: the panel has its id and name from the endpoint now
        if {[llength $args] in {5 6}} { set args [list [lindex $args 1] [lindex $args 2] [lindex $args 4]] }
        if {[llength $args] != 3} { error "wrong # args: should be \"::lyn::admin::register_endpoint method path spec\"" }
        foreach {method path spec} $args break
        set key "[string toupper $method] [::lyn::routing::normalize_pattern $path]"
        dict set endpoints $key [item_spec $key $spec]
    }

    # A function with # @Admin(…) in a .lynt file. Without # @Server only the console calls it
    proc register_compiled {name function} {
        variable functions
        dict set functions $name $function
    }

    # Forgets what came from .lynt files, before they are registered again
    proc forget_compiled {} { variable functions [dict create] }

    # Checks the options of a panel, and gives them back
    proc item_spec {id spec} {
        variable types; variable spec_keys; variable field_keys; variable inputs
        set who [expr {$id eq "" ? "" : "Admin item $id: "}]
        dict for {k _} $spec { if {$k ni $spec_keys} { error "${who}there is no option '$k', only [join $spec_keys {, }]" } }
        if {[dict exists $spec type] && [dict get $spec type] ni $types} { error "${who}there is no type '[dict get $spec type]', only [join $types {, }]" }
        foreach k {order groupOrder} {
            if {[dict exists $spec $k] && ![string is integer -strict [dict get $spec $k]]} { error "$who'$k' is a whole number, not '[dict get $spec $k]'" }
        }
        if {[dict exists $spec fields]} {
            foreach f [dict get $spec fields] {
                if {[llength $f] % 2 || ![dict exists $f name]} { error "${who}a field is {name x …}, not '$f'" }
                dict for {k _} $f { if {$k ni $field_keys} { error "${who}a field has no '$k', only [join $field_keys {, }]" } }
                if {[dict exists $f input] && [dict get $f input] ni $inputs} { error "${who}there is no input '[dict get $f input]', only [join $inputs {, }]" }
                if {[dict exists $f rows] && ![string is integer -strict [dict get $f rows]]} { error "$who'rows' is a whole number" }
            }
        }
        return $spec
    }

    # "list_all_users" is "List All Users"
    proc humanize {name} {
        regsub -all {([a-z])([A-Z])} $name {\1 \2} name
        set out [list]
        foreach w [regexp -all -inline {[^_.\s-]+} $name] { lappend out [string toupper [string tolower $w] 0 0] }
        return [join $out " "]
    }

    proc slug {name} {
        set slug [string trim [regsub -all {[^A-Za-z0-9]+} $name -] -]
        return [if {$slug eq ""} {format %s "general"} else {string tolower $slug}]
    }

    # ------------------------------------------------------------------ finding the panels

    proc _get {dict key {default ""}} { return [if {[dict exists $dict $key]} {dict get $dict $key} else {set default}] }
    proc _attrs {function} { return [_get $function attributes [::lyn::attributes::empty]] }

    # Whether an endpoint or function is for administrators by its address, name, namespace or guard
    proc _is_admin_named {function path} {
        if {[regexp {^/(?:api/)?admin(?:/|$)|/admin/} [string tolower $path]]} { return 1 }
        if {[string match "admin_*" [string tolower [dict get $function name]]]} { return 1 }
        if {"admin" in [split [string map {:: :} [string tolower [_get $function namespace]]] :]} { return 1 }
        foreach a [_get [_attrs $function] abilities] { if {[string match -nocase "*admin*" $a]} { return 1 } }
        return 0
    }

    # The panel that a function without # @Admin makes: its kind follows from its name, method and parameters
    proc _inferred {function method path} {
        set name [string tolower [dict get $function name]]
        set group General
        if {$path ne ""} {
            set parts [list]
            foreach s [split [string trim $path /] /] { if {$s ne "" && ![string match "\u007b*" $s]} { lappend parts $s } }
            while {[string tolower [lindex $parts 0]] in {api admin}} { set parts [lrange $parts 1 end] }
            if {[llength $parts]} { set group [humanize [lindex $parts 0]] }
        } else {
            set last [namespace tail [_get $function namespace]]
            if {$last ne "" && [string tolower $last] ni {ui app api actions admin lynapp}} { set group [humanize $last] }
        }
        set inputs 0; set upload 0
        foreach p [_get $function params] {
            if {[dict get $p name] eq "req"} { continue }
            set inputs 1
            if {[dict get $p type] eq "file"} { set upload 1 }
        }
        if {($upload && [regexp {import|csv|bulk} "$name [string tolower $path]"]) || [regexp {^(?:import_|csv_import|bulk_import)} $name]} { set type import
        } elseif {[regexp {stats|metrics|kpi|summary|overview|counts} $name]} { set type stats
        } elseif {[regexp {audit|log|activity|activities|events|feed|history} $name]} { set type log
        } elseif {[regexp {chart|breakdown|series|trend|distribution} $name]} { set type chart
        } elseif {[regexp {health|status|info|config|detail|inspect|get_|show_} $name]} { set type detail
        } elseif {$method eq "GET" || [regexp {^(?:list|all|search|find|browse|fetch)_} $name]} { set type table
        } elseif {$method eq "DELETE" || [regexp {^(?:delete|remove|purge|prune|clear|reset|flush|run|trigger|dispatch|revoke|suspend|ban)_} $name]} { set type action
        } else { set type [expr {$inputs ? "form" : "action"}] }
        set danger [expr {$method eq "DELETE" || [regexp {delete|remove|purge|prune|flush|revoke|reset|drop|destroy|ban|suspend} $name]}]
        set title [humanize $name]
        return [dict create group $group type $type title $title danger $danger confirm [expr {$danger ? "Are you sure you want to run $title?" : ""}]]
    }

    # What the page shows a parameter as, from its type and name
    proc _input {name type} {
        switch -- $type {
            bool { return checkbox }
            int - float { return number }
            array { return json }
        }
        set n [string tolower $name]
        if {[regexp {password|passwd|secret|token} $n]} { return password }
        if {[regexp {email} $n]} { return email }
        if {[regexp {^date$|_date$|due_date|start_date|end_date} $n]} { return date }
        if {[regexp {^url$|_url$|website|endpoint|webhook} $n]} { return url }
        if {[regexp {body|content|description|notes|bio|message|reason|sql|json|payload|markdown|html} $n]} { return textarea }
        return text
    }

    # A parameter as the page gets it. `p` is {name type optional default}, `over` what the app says about the field
    proc _param {p over where} {
        set name [dict get $p name]
        set given [string tolower [_get $over type [dict get $p type]]]
        set type [_get {int int integer int double float float float number float bool bool boolean bool string string array array object array} $given mixed]
        set default [::lyn::json::jnull]
        if {[dict exists $over default]} { set default [::lyn::rpc::typed_default $type [dict get $over default]]
        } elseif {[dict get $p optional]} { set default [::lyn::rpc::typed_default $type [dict get $p default]] }
        set options [list]
        foreach v [_get $over options] { lappend options [list $v $v] }
        dict for {v label} [_get $over optionLabels] { lappend options [list $v $label] }
        set input [expr {[dict exists $over input] ? [dict get $over input] : [llength $options] ? "select" : $given eq "file" ? "file" : [_input $name $type]}]
        if {$input eq "file" && $where eq "body"} { set where file }
        return [dict create name $name label [_get $over label [humanize $name]] valueType $type input $input source $where \
            required [expr {[dict exists $over required] ? ([dict get $over required] ? 1 : 0) : ![dict get $p optional]}] default $default \
            placeholder [_get $over placeholder] help [_get $over help] options $options min [_get $over min] max [_get $over max] \
            step [_get $over step [_get {int 1 float any} $type]] rows [_get $over rows 3]]
    }

    # One panel. `more`: {method path discovery}
    proc _item {adm id kind function spec more} {
        set attrs [_attrs $function]
        set path [dict get $more path]
        set method [dict get $more method]
        set places [list]
        foreach {_ p} [regexp -all -inline {\{([A-Za-z0-9_]+)[^\}]*\}} $path] { lappend places $p }
        set over [dict create]
        foreach f [_get $spec fields] { dict set over [dict get $f name] $f }
        set params [list]; set upload 0; set asks 0
        foreach p [_get $function params] {
            set name [dict get $p name]
            if {$name eq "req"} { continue }
            set where arg
            if {$kind eq "endpoint"} { set where [expr {$name in $places ? "path" : $method in {GET HEAD DELETE} ? "query" : "body"}] }
            set param [_param $p [_get $over $name] $where]
            if {[dict get $param input] eq "file"} { set upload 1 }
            if {[dict get $param required] && [::lyn::json::jval [dict get $param default]] eq ""} { set asks 1 }
            lappend params $param
        }
        set type [_get $spec type action]
        foreach k {title description submitLabel group} { set $k [::lyn::util::trim [_get $spec $k]] }
        if {$title eq ""} { set title [humanize [dict get $function name]] }
        if {$description eq ""} { set description [_get $attrs summary] }
        if {$group eq ""} { set group General }
        if {$submitLabel eq ""} {
            set submitLabel [dict get {table Load log Load stats Fetch chart Fetch detail Fetch form Submit action "Run Action" import "Import CSV" custom Execute} $type]
        }
        set ability [_get $spec ability]
        if {$ability eq ""} { set ability [lindex [_get $attrs abilities] 0] }
        set file [_get $function sourceFile]
        set line [_get $function line]
        return [dict create id $id kind $kind group $group groupOrder [_get $spec groupOrder] type $type title $title description $description \
            icon [_get $spec icon] order [_get $spec order 100] ability $ability method $method path $path fn [dict get $function name] \
            placeholders $places hasUpload $upload params $params columns [_get $spec columns] attributes [::lyn::studio::_attributes $attrs] \
            source "[_short_path $adm $file][expr {$line eq "" ? "" : ":$line"}]" confirm [_get $spec confirm] danger [expr {[_get $spec danger 0] ? 1 : 0}] \
            autoLoad [expr {[dict exists $spec autoLoad] ? ([dict get $spec autoLoad] ? 1 : 0) : ($type in {table stats log detail chart} && !$asks)}] \
            submitLabel $submitLabel discovery [dict get $more discovery]]
    }

    # The app's own option, # @Admin, or what its name says: {spec discovery}, "" for what isn't a panel
    proc _spec_of {adm function method path} {
        set admin [_get [_attrs $function] admin]
        if {$admin ne ""} { return [expr {[_get $admin hidden 0] ? "" : [list $admin attribute]}] }
        if {![dict get $adm includeAll] && !([dict get $adm autoDiscover] && [_is_admin_named $function $path])} { return "" }
        return [list [_inferred $function $method $path] convention]
    }

    proc _short_path {adm file} {
        set proj [dict get [::lyn::app::get [dict get $adm appId]] project]
        return [expr {$file eq "" || $proj eq "" ? $file : [::lyn::project::short_path $proj $file]}]
    }

    # Every panel: {groups items targets}. `forUser`: without what the visitor may not use. targets: id -> {kind function-or-handler}
    proc discover {adm {forUser 0}} {
        variable registered; variable endpoints; variable functions; variable groups
        set appId [dict get $adm appId]
        if {[dict get [::lyn::app::get $appId] hmr] ne ""} { catch {::lyn::app::refresh $appId} }
        set items [list]
        set targets [dict create]
        set seen [dict create]
        foreach ep [dict get [::lyn::app::routes $appId] endpoints] {
            set method [dict get $ep method]; set path [dict get $ep pattern]
            if {![dict exists $ep name]} { dict set ep name [string trim $path /] }
            dict set seen [dict get $ep name] 1
            set found [expr {[dict exists $endpoints "$method $path"] ? [list [dict get $endpoints "$method $path"] registered] : [_spec_of $adm $ep $method $path]}]
            if {$found eq "" || [_get [lindex $found 0] hidden 0]} { continue }
            set id "endpoint:$method:$path"
            lappend items [_item $adm $id endpoint $ep [lindex $found 0] [dict create method $method path $path discovery [lindex $found 1]]]
            dict set targets $id [list endpoint $ep]
        }
        # A server function that a component calls has an address (kind rpc); the others are called by the console alone
        foreach f [concat [::lyn::rpc::all] [dict values $functions]] {
            set name [dict get $f name]
            if {[dict exists $seen $name]} { continue }
            dict set seen $name 1
            set found [_spec_of $adm $f POST ""]
            if {$found eq ""} { continue }
            set kind [expr {[::lyn::rpc::get $name] ne "" && [::lyn::rpc::is_open $f] ? "rpc" : "admin_rpc"}]
            set id "$kind:$name"
            lappend items [_item $adm $id $kind $f [lindex $found 0] [dict create method POST path "" discovery [lindex $found 1]]]
            dict set targets $id [list function $f]
        }
        dict for {name r} $registered {
            set spec [dict get $r spec]
            if {[_get $spec hidden 0]} { continue }
            set params [list]
            foreach f [_get $spec fields] {
                set type [_get $f type [expr {[_get $f input] eq "number" ? "int" : [_get $f input] eq "checkbox" ? "bool" : "string"}]]
                # (a checkbox that nobody ticks says no)
                set yesNo [expr {$type in {bool boolean}}]
                lappend params [dict create name [dict get $f name] type $type optional [expr {[dict exists $f default] || $yesNo}] default [_get $f default [expr {$yesNo ? 0 : ""}]]]
            }
            set f [dict create name $name params $params sourceFile [dict get $r sourceFile] line [dict get $r line]]
            lappend items [_item $adm "registered:$name" admin_rpc $f $spec [dict create method POST path "" discovery registered]]
            dict set targets "registered:$name" [list registered [dict get $r handler]]
        }
        if {$forUser} {
            set mine [list]
            foreach it $items { if {[may_use $adm $it]} { lappend mine $it } }
            set items $mine
        }
        set items [lsort -command ::lyn::admin::_by_order $items]

        set tabs [dict create]
        foreach it $items {
            set key [string tolower [dict get $it group]]
            set own [dict get $it groupOrder]
            if {![dict exists $tabs $key]} {
                set tab [dict merge [dict create name [dict get $it group] icon "" description "" order [expr {$own ne "" ? $own : [dict get $it order]}]] [_get $groups $key]]
                dict set tabs $key [dict merge $tab [dict create key $key id $key title [dict get $tab name] count 0 types {}]]
            } elseif {![dict exists $groups $key] && $own ne "" && $own < [dict get $tabs $key order]} { dict set tabs $key order $own }
            dict set tabs $key count [expr {[dict get $tabs $key count] + 1}]
            set counts [dict get $tabs $key types]
            dict incr counts [dict get $it type]
            dict set tabs $key types $counts
        }
        # Two groups never share a tab, and none takes the place of the console's own
        set taken {overview rbac docs}
        set list [list]
        set slugs [dict create]
        foreach g [lsort -command ::lyn::admin::_by_order [dict values $tabs]] {
            set base [slug [dict get $g name]]
            set slug $base
            for {set n 2} {$slug in $taken} {incr n} { set slug "$base-$n" }
            lappend taken $slug
            dict set slugs [dict get $g key] $slug
            lappend list [dict replace $g slug $slug]
        }
        set out [list]
        foreach it $items { lappend out [dict replace $it groupSlug [dict get $slugs [string tolower [dict get $it group]]]] }
        return [dict create groups $list items $out targets $targets]
    }

    proc _by_order {a b} {
        set n [expr {[dict get $a order] - [dict get $b order]}]
        if {$n == 0} { set n [string compare [string tolower [dict get $a title]] [string tolower [dict get $b title]]] }
        return [expr {$n != 0 ? $n : [string compare [dict get $a id] [dict get $b id]]}]
    }

    # ------------------------------------------------------------------ the console of an app

    proc new {appId {cfg {}}} {
        variable prefix
        set known {guard ability authenticate title builtInLogin requireLogin autoDiscover includeAll allowedHosts prefix studioUrl}
        dict for {k _} $cfg { if {$k ni $known} { error "The Admin Console has no option '$k', only [join $known {, }]" } }
        set adm [dict merge [dict create appId $appId guard "" ability "" authenticate "" title "" builtInLogin 1 requireLogin "" autoDiscover 1 includeAll 0 allowedHosts {} \
            prefix $prefix studioUrl ""] $cfg]
        set at "/[string trim [dict get $adm prefix] /]"
        dict set adm prefix [expr {$at eq "/" ? $prefix : $at}]
        # On a server administrators sign in with their account, when nothing else says who may come in. Leaving that out needs a rule
        if {[::lyn::env::is_production] && ![_configured $adm] && ![_needs_login $adm]} {
            return -code error -errorcode {LYN_PROD_GUARD} \
                "The Admin Console without a login can't be enabled in production: give enable_admin a guard, an ability or authenticate, or set LYN_ADMIN_PASSWORD (H-02)"
        }
        return $adm
    }

    proc title_of {adm} {
        if {[dict get $adm title] ne ""} { return [dict get $adm title] }
        set proj [dict get [::lyn::app::get [dict get $adm appId]] project]
        set name [if {$proj ne ""} {::lyn::util::trim [_get [dict get $proj config] name]}]
        return [expr {$name eq "" ? "Lyn Admin" : "$name Admin"}]
    }

    proc _studio_url {adm} {
        if {[dict get $adm studioUrl] ne ""} { return [dict get $adm studioUrl] }
        return [expr {[dict get [::lyn::app::get [dict get $adm appId]] studio] ne "" ? $::lyn::studio::prefix : ""}]
    }

    # ------------------------------------------------------------------ who may come in

    # The account of the settings: {name kind secret}, "" when there is none. LYN_ADMIN_PASSWORD_HASH goes before LYN_ADMIN_PASSWORD
    proc env_account {} {
        set name ""
        foreach key {LYN_ADMIN_EMAIL LYN_ADMIN_USER} { if {$name eq ""} { set name [::lyn::util::trim [::lyn::env::get $key ""]] } }
        if {$name eq ""} { set name admin }
        foreach {key kind} {LYN_ADMIN_PASSWORD_HASH hash LYN_ADMIN_PASSWORD password} {
            set secret [::lyn::util::trim [::lyn::env::get $key ""]]
            if {$secret ne ""} { return [list $name $kind $secret] }
        }
        return ""
    }

    # A guard, an ability or an authenticator of the app's own
    proc _has_rule {adm} { return [expr {[dict get $adm guard] ne "" || [dict get $adm ability] ne "" || [dict get $adm authenticate] ne ""}] }
    proc _configured {adm} { return [expr {[_has_rule $adm] || [env_account] ne ""}] }
    # Open to the developer at this computer: in development, while nothing says who may come in
    proc _loopback {adm} { return [expr {![::lyn::env::is_production] && ![_configured $adm]}] }

    # A database that can't be read is an error here, never "no users": then nobody would need a login
    proc _has_users {} { return [expr {[::lyn::db::is_connected] && [::lyn::db::has_table [::lyn::auth::table_name]]}] }
    proc _needs_login {adm} {
        if {[dict get $adm requireLogin] ne ""} { return [expr {[dict get $adm requireLogin] ? 1 : 0}] }
        return [expr {[dict get $adm ability] ne "" || [dict get $adm authenticate] ne "" || [env_account] ne "" || [::lyn::env::is_production] || [_has_users]}]
    }
    # What checks a name and password: custom, env or table; "" when nothing can
    proc _backend {adm} {
        if {[dict get $adm authenticate] ne ""} { return custom }
        if {[env_account] ne ""} { return env }
        return [expr {[_has_users] ? "table" : ""}]
    }

    # An administrator: by the app's gate `admin` when it has one, else by the account's role; or whoever holds `*`
    proc is_administrator {u} {
        variable administrator_roles
        if {$u eq ""} { return 0 }
        if {[::lyn::auth::can admin {} $u] || [::lyn::permissions::allowed "*" $u]} { return 1 }
        return [expr {![::lyn::auth::has_gate admin] && [string tolower [::lyn::util::trim [_get $u role]]] in $administrator_roles}]
    }

    # The row of an account, as it is now. "" when it is gone
    proc _row {id} {
        if {$id eq "" || ![_has_users]} { return "" }
        set table [::lyn::db::quote_any [::lyn::auth::table_name]]
        return [lindex [::lyn::db::query "SELECT * FROM $table WHERE CAST(id AS TEXT) = ? LIMIT 1" [list $id]] 0]
    }

    proc _mark {args} {
        variable mark_key
        if {$mark_key eq ""} { set mark_key [::lyn::crypto::random_hex 32] }
        return [::lyn::crypto::hmac_sha256_hex $mark_key [list {*}$args]]
    }
    # What a session signed in with, to tell whether it still would: another password, name or role ends it. "" when it wouldn't
    proc _mark_now {adm kind u} {
        switch -- $kind {
            custom { return [_mark custom] }
            env { return [_mark env {*}[env_account]] }
        }
        set row [_row [_get $u id]]
        if {$row eq ""} { return [expr {$kind eq "quick" && ![_has_users] ? [_mark quick [_get $u id]] : ""}] }
        if {[dict get $adm ability] eq "" && ![is_administrator [::lyn::auth::strip_password $row]]} { return "" }
        # (whatever its password is called: the columns that never leave the server)
        set secrets [dict create]
        set shown [::lyn::auth::strip_password $row]
        dict for {k v} $row { if {![dict exists $shown $k]} { dict set secrets $k $v } }
        return [_mark table [_get $row id] $secrets]
    }

    # {kind account} of this console's own sign-in, "" when there is none (any more)
    proc _signed_in {adm} {
        set saved [::lyn::session::get _lyn_admin ""]
        if {$saved eq ""} { return "" }
        foreach {kind u mark} $saved {}
        # Without a password: only at this computer (see _is_quick), and until the app asks for one
        if {$kind eq "quick" ? [_get $adm quick 0] : $kind eq [_backend $adm]} {
            set now [_mark_now $adm $kind $u]
            if {$now ne "" && [::lyn::crypto::constant_time_eq $now $mark]} { return [list $kind $u] }
        }
        ::lyn::session::forget _lyn_admin
        return ""
    }
    # (while the accounts can't be read, somebody else's session isn't that of the settings)
    proc _is_env {adm} { return [_or_down {expr {[lindex [_signed_in $adm] 0] eq "env"}} 0] }

    # Who is asking: the console's own sign-in, or else the app's; as the account is now, not as it was when it signed in
    proc _person {adm} {
        set mine [_signed_in $adm]
        if {$mine ne ""} {
            foreach {kind u} $mine {}
            set row [expr {$kind in {table quick} ? [_row [_get $u id]] : ""}]
            return [expr {$row ne "" ? [::lyn::auth::strip_password $row] : $u}]
        }
        set u [::lyn::auth::user]
        # A token, or a resolver of the app, says itself who it is
        if {$u eq "" || $::lyn::auth::propagated_user ne "" || $::lyn::auth::session_user_resolver ne "" || ![_has_users] || [_get $u id] eq ""} { return $u }
        set account [::lyn::auth::find_account [dict get $u id]]
        # What the table has no column for, such as a role that the app gave at the sign-in, only the session knows
        return [expr {$account eq "" ? "" : [dict merge $u $account]}]
    }

    # Whether the visitor may see and use a panel. The account of the settings may use all of them; the guards of the function
    # itself are asked when it runs. Not one whose ability can't be looked up
    proc may_use {adm item} {
        set ability [dict get $item ability]
        if {$ability eq "" || [_is_env $adm]} { return 1 }
        return [_or_down {
            set u [_person $adm]
            expr {$u eq "" ? [_loopback $adm] : [::lyn::auth::can $ability {} $u]}
        } 0]
    }

    # What a script gives, or the other value when the database can't say; with a request, the log has the error
    proc _or_down {script otherwise {req ""}} {
        if {![catch {uplevel 1 $script} value opts]} { return $value }
        if {![::lyn::db::is_error $opts]} { return -options $opts $value }
        if {$req ne ""} { ::lyn::app::_log_error $req $value [dict get $opts -errorinfo] 200 }
        return $otherwise
    }

    # The app's own rule says who may come in; roles and groups say who may do what in the app. Only administrators change those,
    # and whoever holds admin.rbac, but no more than they hold themselves
    proc _is_unlimited {adm} {
        if {([dict get $adm ability] eq "" && [dict get $adm guard] eq "") || [_is_env $adm]} { return 1 }
        set u [_person $adm]
        return [expr {$u eq "" ? [dict get $adm guard] ne "" : [is_administrator $u]}]
    }
    proc _may_rbac {adm} { return [expr {[_is_unlimited $adm] || [::lyn::auth::can $::lyn::admin::rbac_ability {} [_person $adm]]}] }
    proc _need_held {adm permissions} {
        if {[_is_unlimited $adm]} { return }
        set held [::lyn::permissions::effective_permissions [_person $adm]]
        foreach p $permissions {
            set ok 0
            foreach h $held { if {[::lyn::permissions::matches $h $p]} { set ok 1 } }
            if {!$ok} { ::lyn::throw_http 403 "This needs the '$p' permission, which your account doesn't have." }
        }
    }

    # ------------------------------------------------------------------ answers

    proc _headers {res} {
        foreach {name value} {Cache-Control no-store X-Content-Type-Options nosniff X-Frame-Options DENY Content-Security-Policy "frame-ancestors 'none'"
            Cross-Origin-Resource-Policy same-origin Referrer-Policy no-referrer} {
            set res [::lyn::http::set_header $res $name $value]
        }
        return $res
    }
    proc _ok {args} { return [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 1] {*}$args]] }
    proc _no {message {status 400} {headers {}}} {
        return [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 0] error [::lyn::json::jstr [::lyn::mask::message $message]]] $status $headers]
    }
    proc _not_allowed {methods} { return [_no "Method Not Allowed" 405 [list [list Allow $methods]]] }
    proc _strings {list} {
        set out [list]
        foreach v $list { lappend out [::lyn::json::jstr $v] }
        return [::lyn::json::jarr $out]
    }

    # A page of resources/ui, with what every one of them has filled in
    proc _page {adm req file {values {}} {status 200}} {
        set res [::lyn::portinfo::page $file [concat [list __BASE_JSON__ [::lyn::json::encode_script [::lyn::json::jstr [dict get $adm prefix]]] \
            __ADMIN_TITLE__ [::lyn::html::escape [title_of $adm]] __ADMIN_PREFIX__ [::lyn::html::escape [dict get $adm prefix]]] $values] $status]
        if {[dict get $req method] eq "HEAD"} { dict set res body "" }
        return $res
    }
    proc _forbidden_page {adm req reason} { return [_page $adm $req admin-forbidden.html [list __REASON__ [::lyn::html::escape $reason]] 403] }
    proc _login_page {adm req} {
        set accounts [list]
        # (without a list of accounts there is still the form)
        if {[catch {_quick_accounts $adm $req} found]} { set found [list] }
        foreach a $found {
            lappend accounts [::lyn::json::obj id [::lyn::json::jstr [_get $a id]] name [::lyn::json::jmaybe [_get $a name]] email [::lyn::json::jmaybe [_get $a email]] role [::lyn::json::jmaybe [_get $a role]]]
        }
        # The developer at a name such as myapp.test: the page says where the quick sign-in works
        set hint [list]
        if {[_is_developer $adm $req] && ![::lyn::visitor::asks_for_this_computer $req] && ![catch {_has_users} there] && $there} { set hint [list openAtLocalhost [::lyn::json::jbool 1]] }
        set login [::lyn::json::obj studioUrl [::lyn::json::jmaybe [_studio_url $adm]] devAccounts [::lyn::json::jarr $accounts] {*}$hint]
        return [_page $adm $req admin-login.html [list __LOGIN_JSON__ [::lyn::json::encode_script $login]]]
    }

    # ------------------------------------------------------------------ requests

    proc handle {adm req} { return [_headers [_try [list _answer $adm $req]]] }

    proc _answer {adm req} {
        set sub [string range [dict get $req path] [string length [dict get $adm prefix]] end]
        set method [dict get $req method]
        set refused [_refuse_host $adm $req]
        if {$refused ne ""} { return $refused }
        if {[_loopback $adm]} {
            set why [::lyn::visitor::elsewhere $req]
            if {$why ne ""} { return [_no "Without a login of its own, Lyn Admin is for this computer only. $why. To let others in, set LYN_ADMIN_PASSWORD, or give enable_admin an ability, a guard or authenticate." 403] }
        }
        dict set adm quick [_is_quick $adm $req]
        if {$sub eq "/login"} {
            if {$method ni {GET HEAD}} { return [_not_allowed "GET, HEAD"] }
            return [_login_page $adm $req]
        }
        set isApi [regexp {^/api/(.*)$} $sub -> action]
        if {$isApi && $action in {login logout dev-login}} {
            set refused [_refuse_call $req]
            if {$refused ne ""} { return $refused }
            if {$method ne "POST"} { return [_not_allowed POST] }
            return [_try [list [dict get {login _api_login logout _api_logout dev-login _api_dev_login} $action] $adm $req] 1]
        }
        # Who may come in is a question to the database too. When that can't be answered nobody does, the developer included: an app
        # whose accounts can't be read isn't one without accounts
        if {[catch {_refuse_access $adm $req $isApi} refused opts]} { set refused [_closed $adm $req $isApi $refused $opts] }
        if {$refused ne ""} { return $refused }
        if {$sub in {"" /}} {
            if {$method ni {GET HEAD}} { return [_not_allowed "GET, HEAD"] }
            return [_page $adm $req admin.html]
        }
        if {!$isApi} { return [::lyn::http::response_text "Not Found" 404] }
        set refused [_refuse_call $req]
        if {$refused ne ""} { return $refused }
        if {($action eq "rbac" || [string match "rbac/*" $action]) && ![_may_rbac $adm]} {
            return [_no "Access Control is for administrators and accounts with the '$::lyn::admin::rbac_ability' permission." 403]
        }
        set known {schema {_api_schema GET} docs {_api_docs GET} invoke {_api_invoke POST} rbac {_api_rbac GET} rbac/permissions {_api_permissions {POST DELETE}}
            rbac/roles {_api_roles {POST DELETE}} rbac/groups {_api_groups {POST DELETE}} rbac/inspect {_api_inspect GET}}
        if {![dict exists $known $action]} { return [_no "Unknown admin API endpoint" 404] }
        foreach {command methods} [dict get $known $action] {}
        if {$method ni $methods} { return [_not_allowed [join $methods ", "]] }
        return [_try [list $command $adm $req]]
    }

    # signIn: every error of the database is about the accounts, and its words are for the log only
    proc _try {command {signIn 0}} {
        if {![catch {{*}$command} res opts]} { return $res }
        set code [dict get $opts -errorcode]
        switch -- [lindex $code 0] {
            LYN_HTTP { return [_no $res [lindex $code 1]] }
            LYN_VALIDATION { return [_no $res 422] }
        }
        if {[::lyn::db::is_error $opts [expr {!$signIn}]]} { return [_closed "" [lindex $command 2] 1 $res $opts] }
        ::lyn::app::_log_error [lindex $command 2] $res [dict get $opts -errorinfo]
        return [_no [_told [lindex $command 2] $res [dict get $opts -errorinfo]] 500]
    }

    variable no_accounts "The database can't be reached, so accounts, roles and permissions can't be checked. The server's terminal or log has the details."

    # The answer while nobody can say who may come in: without the words of the error, which go to the log
    proc _closed {adm req isApi why opts} {
        variable no_accounts
        set down [::lyn::db::is_error $opts]
        set status [expr {$isApi && $down ? 503 : 403}]
        ::lyn::app::_log_error $req $why [dict get $opts -errorinfo] $status
        set reason [expr {$down ? $no_accounts : "The app's own rule for who may use this console ended with an error. The server's terminal or log has the details."}]
        return [expr {$isApi ? [_no $reason $status] : [_forbidden_page $adm $req $reason]}]
    }

    # The text of an unexpected error for this visitor
    proc _told {req text trace} { return [if {[::lyn::app::tells_errors $req]} {::lyn::places::told $text $trace} else {format %s "Internal Server Error"}] }

    # In development another site's page could reach this console under a name of its own (DNS rebinding), whatever its password. A
    # server with a rule or password of its own may have any name, unless there is a list of them
    proc _refuse_host {adm req} {
        variable hosts_env
        set host [dict get $req host]
        set allowed [concat [dict get $adm allowedHosts] [::lyn::visitor::names [::lyn::env::get $hosts_env ""]]]
        set name [::lyn::visitor::bare $host]
        if {$name ne "" && $name in [::lyn::visitor::bare_names $allowed]} { return "" }
        if {[_has_rule $adm] || [::lyn::env::is_production]} {
            if {![llength $allowed]} { return "" }
        } elseif {[::lyn::visitor::unknown_host $host {}] eq ""} { return "" }
        set shown [if {$name eq ""} {set host} else {set name}]
        return [_no "Lyn Admin does not answer to Host '$shown'. Add $hosts_env=$shown or pass allowedHosts to ::lyn::app::enable_admin." 403]
    }

    # Every call of the API comes from the console's own page
    proc _refuse_call {req} {
        variable header_name
        if {[::lyn::http::header $req $header_name ""] ne "1"} { return [_no "Missing $header_name header" 403] }
        if {[string tolower [::lyn::http::header $req Sec-Fetch-Site same-origin]] ni {same-origin none}} { return [_no "Cross-site requests to Lyn Admin are not allowed" 403] }
        if {[::lyn::visitor::other_site $req] ne ""} { return [_no "Cross-origin requests to Lyn Admin are not allowed" 403] }
        return ""
    }

    # The answer for whoever may not come in, or ""
    proc _refuse_access {adm req isApi} {
        set guard [dict get $adm guard]
        if {$guard ne ""} {
            # Only a clear yes lets somebody in
            if {[catch {uplevel #0 [list {*}$guard $req]} yes opts]} { return [_closed $adm $req $isApi $yes $opts] }
            if {$yes in {1 true}} { return "" }
            return [expr {$isApi ? [_no Forbidden 403] : [_forbidden_page $adm $req "Your request was rejected by the configured admin guard."]}]
        }
        set ability [dict get $adm ability]
        if {$ability eq "" && ![_needs_login $adm]} {
            # (whoever isn't at this computer was refused before)
            return [expr {[_loopback $adm] ? "" : [_no Forbidden 403]}]
        }
        if {$ability eq "" ? [_signed_in $adm] eq "" : [_person $adm] eq ""} {
            # (a page for signing in helps nobody while what checks the password can't be read)
            if {[dict get $adm builtInLogin]} { _backend $adm }
            if {$isApi || [::lyn::http::expects_json $req]} { return [_no Unauthenticated 401] }
            if {[dict get $adm builtInLogin]} { return [_login_page $adm $req] }
            return [::lyn::http::response_redirect [::lyn::auth::login_redirect]]
        }
        if {$ability ne "" && ![_is_env $adm] && ![::lyn::auth::can $ability {} [_person $adm]]} {
            # ("no" is also the answer while roles can't be read)
            ::lyn::permissions::has_tables
            return [expr {$isApi ? [_no Forbidden 403] : [_forbidden_page $adm $req "Signed-in account lacks the required '$ability' permission."]}]
        }
        return ""
    }

    # ------------------------------------------------------------------ signing in

    proc _too_many {seconds} { return [_no "Too many login attempts. Try again in ${seconds}s." 429 [list [list Retry-After $seconds]]] }

    proc _shown {u} {
        set name ""
        foreach k {name fullName email} { if {$name eq ""} { set name [_get $u $k] } }
        set id [_get $u id]
        return [::lyn::json::obj id [expr {$id eq "" ? [::lyn::json::jnull] : [::lyn::json::jid $id]}] name [::lyn::json::jmaybe $name] email [::lyn::json::jmaybe [_get $u email]] \
            role [::lyn::json::jmaybe [_get $u role]]]
    }

    proc _api_login {adm req} {
        set address [::lyn::ip::visitor [dict get $req remoteAddr]]
        set hit [::lyn::ratelimit::hit "admin-login:$address" 10 60]
        if {![dict get $hit allowed]} { return [_too_many [dict get $hit retryAfter]] }
        set b [::lyn::body::read $req]
        set name [::lyn::util::trim [::lyn::body::text $b email]]
        if {$name eq ""} { set name [::lyn::util::trim [::lyn::body::text $b username]] }
        set password [::lyn::body::text $b password]
        if {$name eq "" || $password eq ""} { return [_no "Email/username and password are required." 422] }
        # Of an account too: the limit of an address lets many addresses guess one password between them. An address that signed in
        # to it before isn't held up by the others, so they can't lock its owner out
        set account [::lyn::crypto::sha256_hex [string tolower $name]]
        if {![::lyn::ratelimit::is_known "admin-login-known:$account:$address"]} {
            set hit [::lyn::ratelimit::hit "admin-login-account:$account" 20 300]
            if {![dict get $hit allowed]} { return [_too_many [dict get $hit retryAfter]] }
        }
        set backend [_backend $adm]
        switch -- $backend {
            custom { set u [_custom_account $adm $name $password $req] }
            env { set u [_env_account $req $name $password] }
            table { set u [_table_account $name $password] }
            default { return [_no "No authentication backend configured. Connect a database with a users table, set LYN_ADMIN_PASSWORD, or give authenticate to ::lyn::app::enable_admin." 400] }
        }
        if {$u eq ""} { return [_no "Invalid email/username or password." 401] }
        set ability [dict get $adm ability]
        if {$backend eq "table" && $ability eq "" && ![is_administrator $u]} {
            return [_no "This account isn't an administrator's (a `role` of [join $::lyn::admin::administrator_roles {, }]). To let others in, give ability to ::lyn::app::enable_admin." 403]
        }
        if {$backend ne "env" && $ability ne "" && ![::lyn::auth::can $ability {} $u]} { return [_no "Account does not have the required '$ability' permission." 403] }
        _sign_in $adm $req $backend $u
        # (the count of the address stays: signing in to an account of one's own buys no more guesses at another)
        ::lyn::ratelimit::forget "admin-login-account:$account"
        ::lyn::ratelimit::hit "admin-login-known:$account:$address" 1 2592000
        return [_ok user [_shown $u]]
    }

    # A new session, so that nobody who knew the old one gets in. The account of the app signs in to the app, too; that of the
    # settings is nobody there
    proc _sign_in {adm req kind u} {
        if {$kind eq "env" || [_get $u id] eq ""} {
            ::lyn::auth::logout $req
            ::lyn::session::regenerate $req
        } else { ::lyn::auth::login $u $req }
        ::lyn::session::put _lyn_admin [list $kind $u [_mark_now $adm $kind $u]]
    }

    # The app's own check gives the account, or 1 for an administrator who has none
    proc _custom_account {adm name password req} {
        set u [uplevel #0 [list {*}[dict get $adm authenticate] $name $password $req]]
        if {$u in {"" 0 false}} { return "" }
        if {$u in {1 true}} { return [dict create name $name email $name role admin] }
        return [::lyn::auth::strip_password $u]
    }

    proc _env_account {req name password} {
        foreach {known kind secret} [env_account] {}
        # (both are looked at, so that the time says nothing about the name)
        set sameName [::lyn::crypto::constant_time_eq [string tolower $name] [string tolower $known]]
        set same [expr {$kind eq "hash" ? [::lyn::auth::verify $password $secret] : [::lyn::crypto::constant_time_eq $password $secret]}]
        if {$kind eq "password" && [string length $secret] < 10 && [::lyn::env::is_production]} {
            ::lyn::app::_log_error $req "LYN_ADMIN_PASSWORD has less than 10 characters: on a server it lets nobody in" "" 401
            return ""
        }
        return [expr {$sameName && $same ? [dict create id env-admin name $known email $known role admin] : ""}]
    }

    # By its address, or by its user name where the table has them. An unknown one takes as long as a wrong password
    proc _table_account {name password} {
        set table [::lyn::db::quote_any [::lyn::auth::table_name]]
        set have [list]
        foreach c [::lyn::db::columns [::lyn::auth::table_name]] { lappend have [string tolower [dict get $c name]] }
        set row ""
        foreach col [list $::lyn::auth::identifier_col email username] {
            if {$row ne "" || [string tolower $col] ni $have} { continue }
            set row [lindex [::lyn::db::query "SELECT * FROM $table WHERE LOWER([::lyn::db::quote_any $col]) = LOWER(?) LIMIT 1" [list $name]] 0]
        }
        return [::lyn::auth::check_row $row $password]
    }

    proc _api_logout {adm req} {
        ::lyn::auth::logout $req
        return [_ok]
    }

    # ------------------------------------------------------------------ signing in without a password, for the developer

    # A session that began without a password works only where that sign-in does, on the app's own pages too. It ends when the
    # app asks for a password, and when its account changes
    proc check_quick_session {adm req} {
        if {[lindex [::lyn::session::get _lyn_admin ""] 0] ne "quick"} { return }
        if {[catch {expr {$adm eq "" || ![_loopback $adm] || [_signed_in [dict replace $adm quick 1]] eq ""}} ended]} {
            # The database can't say whether the account is still there: nobody is signed in for this request
            set ::lyn::session::active_id ""
        } elseif {$ended} {
            ::lyn::session::invalidate $req
        } elseif {![_is_quick $adm $req]} {
            set ::lyn::session::active_id ""
        }
    }

    # Only for the developer at this computer, at a name of this computer, and only while nothing else says who may come in. A
    # name in LYN_ADMIN_HOSTS doesn't count: it may be a tunnel's
    proc _is_quick {adm req} { return [expr {[_is_developer $adm $req] && [::lyn::visitor::asks_for_this_computer $req]}] }
    proc _is_developer {adm req} { return [expr {[_loopback $adm] && [::lyn::visitor::is_local $req]}] }
    proc _quick_accounts {adm req} {
        variable administrator_roles
        if {![_is_quick $adm $req]} { return [list] }
        set out [list]
        foreach a [::lyn::auth::accounts_with_role $administrator_roles 50] {
            if {[_get $a id] ne "" && [is_administrator $a]} { lappend out $a }
        }
        return $out
    }

    proc _api_dev_login {adm req} {
        if {![_is_quick $adm $req]} { return [_no "Quick admin picker is only available on localhost in development" 403] }
        set id [::lyn::body::id [::lyn::body::read $req] id]
        if {$id eq ""} { return [_no "Specify an admin account id" 422] }
        foreach a [_quick_accounts $adm $req] {
            if {[dict get $a id] ne $id} { continue }
            _sign_in $adm $req quick $a
            return [_ok user [_shown $a]]
        }
        return [_no "Admin account not found or does not have an admin role" 403]
    }

    # ------------------------------------------------------------------ what the page shows

    proc _number {v} {
        if {$v eq ""} { return [::lyn::json::jnull] }
        # (007 and 1.50 are how somebody wants it written)
        set n [::lyn::util::decimal $v]
        if {$n ne $v} { return [::lyn::json::jstr $v] }
        return [expr {[::lyn::util::whole $v] ne "" ? [::lyn::json::jint $v] : [::lyn::json::jdouble $v]}]
    }

    proc _param_json {p} {
        set options [list]
        foreach o [dict get $p options] { lappend options [::lyn::json::obj value [::lyn::json::jstr [lindex $o 0]] label [::lyn::json::jstr [lindex $o 1]]] }
        set out [list]
        foreach k {name label valueType input source placeholder help} { lappend out $k [::lyn::json::jstr [dict get $p $k]] }
        return [::lyn::json::obj {*}$out required [::lyn::json::jbool [dict get $p required]] nullable [::lyn::json::jbool 0] default [dict get $p default] \
            options [::lyn::json::jarr $options] min [_number [dict get $p min]] max [_number [dict get $p max]] step [::lyn::json::jmaybe [dict get $p step]] rows [::lyn::json::jint [dict get $p rows]]]
    }

    proc _item_json {it} {
        set out [list]
        foreach k {id kind group groupSlug type title description icon method fn source submitLabel discovery} { lappend out $k [::lyn::json::jstr [dict get $it $k]] }
        foreach k {ability path confirm} { lappend out $k [::lyn::json::jmaybe [dict get $it $k]] }
        foreach k {placeholders columns attributes} { lappend out $k [_strings [dict get $it $k]] }
        foreach k {hasUpload danger autoLoad} { lappend out $k [::lyn::json::jbool [dict get $it $k]] }
        set params [list]
        foreach p [dict get $it params] { lappend params [_param_json $p] }
        return [::lyn::json::obj {*}$out order [::lyn::json::jint [dict get $it order]] groupOrder [_number [dict get $it groupOrder]] params [::lyn::json::jarr $params]]
    }

    proc _counts {counts} {
        set out [dict create]
        dict for {k n} $counts { dict set out $k [::lyn::json::jint $n] }
        return [::lyn::json::jobj $out]
    }

    proc _api_schema {adm req} {
        set found [discover $adm [_has_rule $adm]]
        set items [list]
        set kinds {endpoint 0 rpc 0 admin_rpc 0}
        set types [dict create]
        foreach it [dict get $found items] {
            lappend items [_item_json $it]
            dict incr kinds [dict get $it kind]
            dict incr types [dict get $it type]
        }
        set groups [list]
        foreach g [dict get $found groups] {
            lappend groups [::lyn::json::obj name [::lyn::json::jstr [dict get $g name]] slug [::lyn::json::jstr [dict get $g slug]] icon [::lyn::json::jstr [dict get $g icon]] \
                order [::lyn::json::jint [dict get $g order]] description [::lyn::json::jstr [dict get $g description]] count [::lyn::json::jint [dict get $g count]] types [_counts [dict get $g types]]]
        }
        # Whoever got in without the accounts (a guard, the account of the settings) has the console while they can't be read, too
        set u [_or_down {_person $adm} ""]
        set login [_or_down {expr {[_backend $adm] ne ""}} 0]
        set rbac [_or_down {
            list permissions [llength [_permissions $adm]] roles [llength [::lyn::permissions::all_roles]] groups [llength [::lyn::permissions::all_groups]]
        } {permissions 0 roles 0 groups 0} $req]
        return [_ok title [::lyn::json::jstr [title_of $adm]] prefix [::lyn::json::jstr [dict get $adm prefix]] rpcPath [::lyn::json::jstr [dict get [::lyn::app::get [dict get $adm appId]] rpcPath]] \
            studioUrl [::lyn::json::jmaybe [_studio_url $adm]] mode [::lyn::json::jstr [expr {[_loopback $adm] ? "dev-loopback" : "guarded"}]] \
            loggedIn [::lyn::json::jbool [expr {$u ne ""}]] loginAvailable [::lyn::json::jbool $login] user [expr {$u eq "" ? [::lyn::json::jnull] : [_shown $u]}] \
            framework [::lyn::portinfo::framework [dict get [::lyn::app::get [dict get $adm appId]] project]] features [::lyn::portinfo::admin_features_json] text [::lyn::portinfo::text_json [::lyn::portinfo::admin_text]] \
            rbacSummary [_counts $rbac] \
            counts [::lyn::json::obj total [::lyn::json::jint [llength $items]] groups [::lyn::json::jint [llength $groups]] endpoints [::lyn::json::jint [dict get $kinds endpoint]] \
                rpcs [::lyn::json::jint [dict get $kinds rpc]] adminRpcs [::lyn::json::jint [dict get $kinds admin_rpc]] byType [_counts $types]] \
            groups [::lyn::json::jarr $groups] items [::lyn::json::jarr $items]]
    }

    proc _api_docs {adm req} { return [_ok sections [::lyn::json::jget [::lyn::portinfo::admin_docs] sections]] }

    # ------------------------------------------------------------------ running a panel

    # {"id": "admin_rpc:add_order", "args": {"item": "Tea"}}: with the guards, limits and middlewares of the function itself
    proc _api_invoke {adm req} {
        set b [::lyn::body::read $req]
        set idV [::lyn::json::jget $b id]
        set id [if {[::lyn::json::jtype $idV] eq "string"} {::lyn::util::trim [::lyn::json::jval $idV]}]
        if {$id eq ""} { return [_no "Specify an admin item id" 400] }
        set given [::lyn::body::map $b args]
        set found [discover $adm]
        if {![dict exists $found targets $id]} { return [_no "Unknown admin action '$id'" 404] }
        foreach it [dict get $found items] { if {[dict get $it id] eq $id} { break } }
        if {![may_use $adm $it]} { return [_no Forbidden 403] }

        set from [clock microseconds]
        set errors [dict create]
        foreach p [dict get $it params] {
            set n [dict get $p name]
            set v [_get $given $n [::lyn::json::jnull]]
            if {[::lyn::json::jtype $v] ne "null" && !([dict get $p required] && $v eq [::lyn::json::jstr ""])} { continue }
            dict unset given $n
            if {[dict get $p required]} { dict set errors $n [list "[dict get $p label] is required"]
            } elseif {[::lyn::json::jtype [dict get $p default]] ne "null"} { dict set given $n [dict get $p default] }
        }
        if {[dict size $errors]} { return [_outcome $from 422 [lindex [dict values $errors] 0 0] [dict create errors [_errors_json $errors]]] }
        foreach {kind target} [dict get $found targets $id] {}
        return [_run_$kind $target $id $given $req $from]
    }

    proc _errors_json {errors} {
        set out [dict create]
        dict for {k messages} $errors {
            set shown [list]
            foreach m $messages { lappend shown [::lyn::mask::message $m] }
            dict set out $k [_strings $shown]
        }
        return [::lyn::json::jobj $out]
    }

    # {ok status result durationMs}, or {ok status error durationMs} with what else there is to say
    proc _outcome {from status text {more {}} {headers {}}} {
        set ok [expr {$status < 400}]
        set out [list ok [::lyn::json::jbool $ok] status [::lyn::json::jint $status]]
        if {!$ok} { lappend out error [::lyn::json::jstr [::lyn::mask::message $text]] }
        lappend out {*}$more durationMs [::lyn::json::jdouble [::lyn::util::round2 [expr {([clock microseconds] - $from) / 1000.0}]]]
        return [::lyn::http::response_json [::lyn::json::obj {*}$out] [expr {$ok ? 200 : $status}] $headers]
    }

    # Runs a function with its guards. The developer at this computer reads an error's own text; otherwise it goes to the log
    proc _run {spec args req from} {
        set was $::lyn::rpc::debug_mode
        set ::lyn::rpc::debug_mode 1
        foreach {status answer headers} [::lyn::rpc::invoke_spec $spec $args $req] {}
        set ::lyn::rpc::debug_mode $was
        if {$status < 400} { return [_outcome $from 200 "" [dict create result [::lyn::json::jget $answer result]] $headers] }
        set data [::lyn::json::jval [::lyn::json::jget $answer data [::lyn::json::jobj {}]]]
        set text [::lyn::json::jget_str $answer error "HTTP $status"]
        if {$status == 500 && $text eq "Internal server error"} { set text "Internal Server Error" }
        return [_outcome $from $status $text [expr {[dict exists $data errors] ? [dict create errors [_errors_json [::lyn::json::unwrap [dict get $data errors]]]] : {}}] $headers]
    }

    proc _run_function {spec id given req from} {
        foreach p [dict get $spec params] { if {[dict get $p name] eq "req"} { dict set given req $req } }
        set args [::lyn::rpc::by_name [dict get $spec params] $given wrong]
        if {$wrong ne ""} { return [_outcome $from 400 $wrong] }
        return [_run $spec $args $req $from]
    }

    proc _run_registered {handler id given req from} {
        return [_run [dict create name [string range $id 11 end] params [list [dict create name args type object]] attributes [::lyn::attributes::empty] \
            handler [list ::lyn::admin::_call_registered $handler]] [list [::lyn::json::jobj $given]] $req $from]
    }
    # (plain values, as a proc of a .lynt file gets them)
    proc _call_registered {handler args req} { return [uplevel #0 [list {*}$handler [::lyn::json::unwrap [lindex $args 0]] $req]] }

    # The page calls endpoints at their own address; other programs may use this
    proc _run_endpoint {ep id given req from} {
        set rc [catch {
            ::lyn::attributes::wrap_http [dict get $ep name] [dict get $ep attributes] $req 0 [list ::lyn::routing::_invoke_ep [dict get $ep handler] $given]
        } res opts]
        if {$rc} {
            set code [dict get $opts -errorcode]
            switch -- [lindex $code 0] {
                LYN_VALIDATION { return [_outcome $from 422 $res [dict create errors [_errors_json [lindex $code 1]]]] }
                LYN_HTTP { return [_outcome $from [lindex $code 1] $res] }
                LYN_NOT_FOUND { return [_outcome $from 404 $res] }
            }
            ::lyn::app::_log_error $req "[dict get $ep name]: $res" [dict get $opts -errorinfo]
            return [_outcome $from 500 [_told $req $res [dict get $opts -errorinfo]]]
        }
        set status [dict get $res status]
        set body [dict get $res body]
        if {![::lyn::http::is_text $res]} { set body [::lyn::util::text $body] }
        if {[catch {::lyn::json::parse $body} value]} { set value [::lyn::json::jstr $body] }
        if {$status < 400} { return [_outcome $from $status "" [dict create result $value]] }
        return [_outcome $from $status [expr {[::lyn::json::jtype $value] eq "object" ? [::lyn::json::jget_str $value error "HTTP $status"] : "HTTP $status"}] [dict create data $value]]
    }

    # ------------------------------------------------------------------ roles, groups and permissions

    # The permissions that Tcl code or an administrator defined, and those that the .lynt files ask for, each with its places:
    # {key label category description isCustom sources {{kind tag component file line} …}}
    proc _permissions {adm} {
        set out [dict create]
        set proj [dict get [::lyn::app::get [dict get $adm appId]] project]
        if {$proj ne ""} {
            foreach file [dict keys [dict get $proj compiledFiles]] {
                if {[catch {::lyn::project::_read $file} source]} { continue }
                foreach s [_permission_places $source] {
                    foreach key [::lyn::permissions::split_keys [lindex $s 0]] {
                        if {![dict exists $out $key]} {
                            dict set out $key [dict create key $key label [::lyn::permissions::label_of $key] category [::lyn::permissions::category_of $key] description "" isCustom 0 sources {}]
                        }
                        set places [dict get $out $key sources]
                        set place [dict replace [lindex $s 1] file [_short_path $adm $file]]
                        if {$place ni $places} { dict set out $key sources [linsert $places end $place] }
                    }
                }
            }
        }
        foreach o [::lyn::permissions::all_objects] {
            set key [dict get $o key]
            set places [expr {[dict exists $out $key] ? [dict get $out $key sources] : {}}]
            lappend places [expr {[dict get $o isCustom] ? {kind custom tag "Admin Custom"} : {kind defined tag ::lyn::permissions::define}}]
            dict set out $key [dict replace $o sources $places]
        }
        return [lsort -command ::lyn::admin::_by_category [dict values $out]]
    }
    proc _by_category {a b} {
        set n [string compare [string tolower [dict get $a category]] [string tolower [dict get $b category]]]
        return [expr {$n != 0 ? $n : [string compare [dict get $a key] [dict get $b key]]}]
    }

    # {keys {kind tag component line}} of each place in a .lynt file that asks for a permission
    proc _permission_places {source} {
        # The procs, and where the markup of each begins: {line name markup-line}
        set procs [list]
        set n 0
        foreach line [split $source \n] {
            incr n
            if {[regexp {^\s*proc\s+([A-Za-z0-9_:]+)} $line -> name]} { lappend procs [list $n [namespace tail $name] 0] }
            if {[llength $procs] && [lindex $procs end 2] == 0 && [regexp {(?:^|[\s;])return\s*\(} $line]} { lset procs end 2 $n }
        }
        set out [list]
        foreach {pattern what} {
            {<([A-Za-z][A-Za-z0-9_.:-]*)\s(?:[^>]*\s)?permission\s*=\s*"([^"]+)"} tag
            {(\mcan\s*\(\s*["']|permissions::allowed\s+"?|auth::can\s+"?)([A-Za-z0-9._:|,*-]+)} code
            {(?n)^\s*#()[^\n]*@Permission\s*\(\s*"([^"]+)"} attribute
        } {
            foreach {all first keys} [regexp -all -inline -indices $pattern $source] {
                foreach v {first keys} { set $v [string range $source {*}[set $v]] }
                set line [expr {[regexp -all \n [string range $source 0 [lindex $all 0]]] + 1}]
                set owner ""; set markup 0
                foreach p $procs {
                    if {[lindex $p 0] > $line} {
                        # An attribute belongs to the proc below it
                        if {$what eq "attribute"} { set owner [lindex $p 1] }
                        break
                    }
                    foreach {_ owner markup} $p {}
                }
                switch -- $what {
                    tag { set place [list kind [expr {[string match {[A-Z]*} $first] ? "jsx_component" : "jsx_tag"}] tag "<$first permission>"] }
                    code {
                        # A gate of the app isn't a permission
                        if {[string match *can* $first] && [::lyn::auth::has_gate $keys]} { continue }
                        set place [list kind [expr {$markup && $line >= $markup ? "jsx_flow" : "component_body"}] tag [expr {[string match can* $first] ? "can()" : "::lyn::[string trim $first { "}]"}]]
                    }
                    attribute { set place [list kind component_attr tag "# @Permission"] }
                }
                lappend out [list $keys [dict create {*}$place component $owner line $line]]
            }
        }
        return $out
    }

    proc _permission_json {o} {
        set sources [list]
        foreach s [_get $o sources] { lappend sources [::lyn::json::from_dict $s {line}] }
        set out [list]
        foreach k {key label category description} { lappend out $k [::lyn::json::jstr [dict get $o $k]] }
        return [::lyn::json::obj {*}$out isCustom [::lyn::json::jbool [dict get $o isCustom]] sources [::lyn::json::jarr $sources]]
    }

    proc _ints {list} {
        set out [list]
        foreach n $list { lappend out [::lyn::json::jint $n] }
        return [::lyn::json::jarr $out]
    }
    proc _named_json {x args} {
        return [::lyn::json::obj id [::lyn::json::jint [dict get $x id]] slug [::lyn::json::jstr [dict get $x slug]] name [::lyn::json::jstr [dict get $x name]] {*}$args]
    }
    proc _role_json {r groups} {
        set ids [list]
        foreach g $groups { if {[dict get $r id] in [dict get $g roleIds]} { lappend ids [dict get $g id] } }
        return [_named_json $r description [::lyn::json::jstr [dict get $r description]] isSystem [::lyn::json::jbool [dict get $r isSystem]] permissions [_strings [dict get $r permissions]] \
            permissionCount [::lyn::json::jint [llength [dict get $r permissions]]] groupIds [_ints $ids] groupCount [::lyn::json::jint [llength $ids]]]
    }
    proc _group_json {g roles} {
        set ids [list]; set shown [list]; set all [list]
        foreach r $roles {
            if {[dict get $r id] ni [dict get $g roleIds]} { continue }
            lappend ids [dict get $r id]
            lappend shown [_named_json $r permissionCount [::lyn::json::jint [llength [dict get $r permissions]]]]
            lappend all {*}[dict get $r permissions]
        }
        return [_named_json $g description [::lyn::json::jstr [dict get $g description]] roleIds [_ints $ids] roles [::lyn::json::jarr $shown] memberIds [_strings [dict get $g memberIds]] \
            memberCount [::lyn::json::jint [llength [dict get $g memberIds]]] effectivePermissions [_strings [lsort -unique $all]]]
    }

    # The first 200 accounts, with no more than their name, address and role
    proc _users {} {
        set out [list]
        foreach a [lrange [::lyn::auth::impersonatable_accounts 200] 0 199] {
            set id [_get $a id]
            set name [_get $a name]
            if {$name eq ""} { set name [_get $a email "#$id"] }
            lappend out [::lyn::json::obj id [::lyn::json::jstr $id] name [::lyn::json::jstr $name] email [::lyn::json::jstr [_get $a email]] role [::lyn::json::jstr [_get $a role]]]
        }
        return $out
    }

    proc _api_rbac {adm req} {
        set roles [::lyn::permissions::all_roles]
        set groups [::lyn::permissions::all_groups]
        set r [list]; foreach x $roles { lappend r [_role_json $x $groups] }
        set g [list]; foreach x $groups { lappend g [_group_json $x $roles] }
        set p [list]; foreach x [_permissions $adm] { lappend p [_permission_json $x] }
        return [_ok dbAvailable [::lyn::json::jbool [::lyn::db::is_connected]] permissions [::lyn::json::jarr $p] roles [::lyn::json::jarr $r] groups [::lyn::json::jarr $g] users [::lyn::json::jarr [_users]]]
    }

    proc _need_store {} { if {![::lyn::db::is_connected]} { ::lyn::throw_http 400 "Connect a database to change roles, groups and permissions" } }

    # The body of a change; it isn't empty
    proc _body {req} {
        if {[::lyn::util::trim [dict get $req body]] eq ""} { ::lyn::throw_http 400 "Send a JSON object" }
        return [::lyn::body::read $req]
    }
    # What to delete is in the body or, without one, in the query
    proc _deleted {req key} {
        if {[::lyn::util::trim [dict get $req body]] ne ""} { return [::lyn::body::read $req] }
        return [::lyn::json::jobj [expr {[dict exists $req query $key] ? [dict create $key [::lyn::json::jstr [dict get $req query $key]]] : [dict create]}]]
    }

    proc _api_permissions {adm req} {
        _need_store
        if {[dict get $req method] eq "DELETE"} {
            set key [::lyn::util::trim [::lyn::body::text [_deleted $req key] key]]
            if {$key eq ""} { return [_no "Permission key is required" 400] }
            # (it is taken away from every role that has it)
            _need_held $adm [list $key]
            return [_ok deleted [::lyn::json::jbool [::lyn::permissions::delete_custom $key]]]
        }
        set b [_body $req]
        set key [::lyn::body::text $b key]
        _need_key $key
        _need_held $adm [list $key]
        foreach k {label category description} { set $k [::lyn::util::trim [::lyn::body::text $b $k]] }
        return [_ok permission [_permission_json [::lyn::permissions::define $key $label $category $description 1]]]
    }
    proc _need_key {key} {
        if {![::lyn::permissions::is_valid_custom_key $key]} {
            ::lyn::throw_http 422 "Invalid permission key '$key'. Use lowercase letters, numbers, dots, colons, underscores, or hyphens (e.g. 'tasks.delete')."
        }
    }

    proc _api_roles {adm req} {
        _need_store
        if {[dict get $req method] eq "DELETE"} {
            set id [::lyn::body::id [_deleted $req id] id]
            if {$id eq ""} { return [_no "Role id is required" 400] }
            _need_held $adm [_get [::lyn::permissions::role $id] permissions]
            return [_ok deleted [::lyn::json::jbool [::lyn::permissions::delete_role $id]]]
        }
        set b [_body $req]
        set id [::lyn::body::id $b id]
        foreach k {name slug description} { set $k [::lyn::util::trim [::lyn::body::text $b $k]] }
        set perms [::lyn::body::texts $b permissions]
        foreach p $perms { if {[::lyn::util::trim $p] ne "*"} { _need_key $p } }
        _need_held $adm [concat $perms [expr {$id eq "" ? {} : [_get [::lyn::permissions::role $id] permissions]}]]
        set role [expr {$id eq "" ? [::lyn::permissions::create_role $name $slug $description $perms] : [::lyn::permissions::update_role $id $name $description $perms $slug]}]
        return [_ok role [_role_json $role [::lyn::permissions::all_groups]]]
    }

    proc _permissions_of {roleIds} {
        set out [list]
        foreach r [::lyn::permissions::all_roles] { if {[dict get $r id] in $roleIds} { lappend out {*}[dict get $r permissions] } }
        return $out
    }

    proc _api_groups {adm req} {
        _need_store
        if {[dict get $req method] eq "DELETE"} {
            set id [::lyn::body::id [_deleted $req id] id]
            if {$id eq ""} { return [_no "User group id is required" 400] }
            _need_held $adm [_permissions_of [_get [::lyn::permissions::group $id] roleIds]]
            return [_ok deleted [::lyn::json::jbool [::lyn::permissions::delete_group $id]]]
        }
        set b [_body $req]
        set id [::lyn::body::id $b id]
        foreach k {name slug description} { set $k [::lyn::util::trim [::lyn::body::text $b $k]] }
        set roleIds [::lyn::body::ids $b roleIds]
        set members [::lyn::body::ids $b memberIds]
        _need_held $adm [_permissions_of [concat $roleIds [expr {$id eq "" ? {} : [_get [::lyn::permissions::group $id] roleIds]}]]]
        set group [expr {$id eq "" ? [::lyn::permissions::create_group $name $slug $description $roleIds $members] : [::lyn::permissions::update_group $id $name $description $roleIds $members $slug]}]
        return [_ok group [_group_json $group [::lyn::permissions::all_roles]]]
    }

    # What one user may do, and why
    proc _api_inspect {adm req} {
        set q [dict get $req query]
        set id [::lyn::util::trim [_get $q userId]]
        if {$id eq ""} { return [_no "Specify userId" 400] }
        set check [::lyn::util::trim [_get $q check]]
        set u [::lyn::auth::find_account $id]
        set roles [::lyn::permissions::all_roles]
        set groups [::lyn::permissions::all_groups]
        set via [::lyn::permissions::role_sources [expr {$u eq "" ? [dict create id $id] : $u}] $roles $groups]
        set mine [list]
        foreach g $groups { if {$id in [dict get $g memberIds]} { lappend mine [_named_json $g] } }
        # Without a users table, whoever has a role or group is one
        if {$u eq "" && ([_has_users] || (![llength $mine] && ![dict size $via]))} { return [_no "No user has the id $id" 404] }
        if {$u eq ""} { set u [dict create id $id] }
        set shown [list]
        foreach r $roles {
            if {[dict exists $via [dict get $r id]]} { lappend shown [_named_json $r sources [_strings [dict get $via [dict get $r id]]] permissions [_strings [dict get $r permissions]]] }
        }
        # Only what the list of users shows: the row may hold more that is nobody's business here
        set user [list id [::lyn::json::jid [dict get $u id]]]
        foreach k {name email role} { if {[dict exists $u $k]} { lappend user $k [::lyn::json::jmaybe [dict get $u $k]] } }
        set out [list user [::lyn::json::obj {*}$user] groups [::lyn::json::jarr $mine] roles [::lyn::json::jarr $shown] permissions [_strings [::lyn::permissions::effective_permissions $u]]]
        if {$check ne ""} { lappend out check [::lyn::json::obj key [::lyn::json::jstr $check] allowed [::lyn::json::jbool [::lyn::permissions::allowed $check $u]]] }
        return [_ok {*}$out]
    }
}
