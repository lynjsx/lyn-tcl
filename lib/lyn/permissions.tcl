# lib/lyn/permissions.tcl — Granular RBAC (Permissions, Roles, User Groups, Wildcards & Inspection)

namespace eval ::lyn::permissions {
    variable active 0
    variable defined_objects [dict create]
    variable granted_override ""
    variable has_override 0
    variable mem_roles [dict create]
    variable mem_groups [dict create]
    variable mem_seq 0

    proc reset {} {
        variable active 0
        variable defined_objects [dict create]
        variable granted_override ""
        variable has_override 0
        variable mem_roles [dict create]
        variable mem_groups [dict create]
        variable mem_seq 0
        variable last_told 0
    }

    # Whether the tables of roles and groups are there. Asking makes none: the database may be one that can only be read
    proc has_tables {} {
        if {![::lyn::db::is_connected]} { return 0 }
        return [expr {[lsearch -exact [::lyn::db::tables] _lyn_roles] >= 0 && [lsearch -exact [::lyn::db::tables] _lyn_group_members] >= 0}]
    }

    # Whether pages tell the browser what the visitor may do. A database that can't be read doesn't stop a page that needs none
    proc is_active {} {
        variable active; variable defined_objects; variable has_override; variable mem_roles
        if {$active || $has_override || [dict size $defined_objects] > 0 || [dict size $mem_roles] > 0} { return 1 }
        if {[catch {has_tables} there]} { _unread $there; return 0 }
        return $there
    }

    # Says that roles and permissions can't be read, once a minute: nobody has any in that time, and pages are served without
    variable last_told 0
    proc _unread {why} {
        variable last_told
        set now [clock seconds]
        if {!$::lyn::app::log_errors || $now - $last_told < 60} { return }
        set last_told $now
        catch {puts stderr "[::lyn::util::datetime_iso] Roles and permissions can't be read, so visitors have none until they can: [::lyn::mask::message $why]"}
    }

    proc grant {permsList} {
        variable granted_override; variable has_override; variable active
        set has_override 1
        set active 1
        set out [list]
        foreach p $permsList { lappend out [normalize_key $p] }
        set granted_override $out
    }

    proc clear_grant {} {
        variable has_override
        set has_override 0
    }

    # Reads the granted override, or puts an earlier one back: a grant made while handling
    # a request ends with it.
    proc grant_state {{state ""}} {
        variable granted_override; variable has_override; variable active
        if {$state ne ""} { foreach {has_override granted_override active} $state {} }
        return [list $has_override $granted_override $active]
    }

    proc normalize_key {raw} {
        return [string tolower [::lyn::util::trim $raw]]
    }

    proc is_valid_custom_key {key} {
        return [regexp {^[a-z0-9][a-z0-9._:*-]{0,188}$} [normalize_key $key]]
    }

    # {tasks.create ""} is "Tasks — Create", of the category "Tasks"
    proc label_of {key} {
        if {$key eq "*"} { return "Full Access (All Permissions)" }
        set words [list]
        foreach part [regexp -all -inline {[^.:]+} $key] { lappend words [_words $part] }
        return [join $words " \u2014 "]
    }
    proc category_of {key} {
        if {$key eq "*"} { return System }
        return [expr {[regexp {^([^.:]+)[.:]} $key -> first] ? [_words $first] : "General"}]
    }
    proc _words {name} {
        set out [list]
        foreach w [regexp -all -inline {[^_\s-]+} $name] { lappend out [string toupper [string tolower $w] 0 0] }
        return [join $out " "]
    }

    proc split_keys {exprStr} {
        set out [list]
        foreach part [regexp -all -inline {[^|,]+} $exprStr] {
            set k [normalize_key $part]
            if {$k ne ""} { lappend out $k }
        }
        return $out
    }

    proc matches {grantKey needKey} {
        set g [normalize_key $grantKey]
        set n [normalize_key $needKey]
        if {$g eq "" || $n eq ""} { return 0 }
        if {$g eq "*" || $g eq $n} { return 1 }
        if {[string match "*.*" $g] && [string match "*\\*" $g]} {
            set pref [string range $g 0 end-1]
            return [string match "${pref}*" $n]
        }
        if {[string match "*:*" $g] && [string match "*\\*" $g]} {
            set pref [string range $g 0 end-1]
            return [string match "${pref}*" $n]
        }
        return 0
    }

    proc ensure_tables {} {
        if {![::lyn::db::is_connected]} { return }
        set have [::lyn::db::tables]
        set missing 0
        foreach t {_lyn_roles _lyn_role_permissions _lyn_user_groups _lyn_group_roles _lyn_group_members _lyn_user_roles _lyn_custom_permissions} { if {$t ni $have} { set missing 1 } }
        if {!$missing} { return }
        ::lyn::db::execute {
            CREATE TABLE IF NOT EXISTS _lyn_roles (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                slug TEXT NOT NULL UNIQUE,
                description TEXT NOT NULL DEFAULT '',
                is_system INTEGER NOT NULL DEFAULT 0,
                created_at INTEGER NOT NULL
            )
        }
        ::lyn::db::execute {
            CREATE TABLE IF NOT EXISTS _lyn_role_permissions (
                role_id INTEGER NOT NULL,
                permission_key TEXT NOT NULL,
                PRIMARY KEY (role_id, permission_key)
            )
        }
        ::lyn::db::execute {
            CREATE TABLE IF NOT EXISTS _lyn_user_groups (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL,
                slug TEXT NOT NULL UNIQUE,
                description TEXT NOT NULL DEFAULT '',
                created_at INTEGER NOT NULL
            )
        }
        ::lyn::db::execute {
            CREATE TABLE IF NOT EXISTS _lyn_group_roles (
                group_id INTEGER NOT NULL,
                role_id INTEGER NOT NULL,
                PRIMARY KEY (group_id, role_id)
            )
        }
        ::lyn::db::execute {
            CREATE TABLE IF NOT EXISTS _lyn_group_members (
                group_id INTEGER NOT NULL,
                user_id TEXT NOT NULL,
                PRIMARY KEY (group_id, user_id)
            )
        }
        ::lyn::db::execute {
            CREATE TABLE IF NOT EXISTS _lyn_user_roles (
                user_id TEXT NOT NULL,
                role_id INTEGER NOT NULL,
                PRIMARY KEY (user_id, role_id)
            )
        }
        ::lyn::db::execute {
            CREATE TABLE IF NOT EXISTS _lyn_custom_permissions (
                key TEXT PRIMARY KEY,
                label TEXT NOT NULL DEFAULT '',
                category TEXT NOT NULL DEFAULT 'Custom',
                description TEXT NOT NULL DEFAULT ''
            )
        }
    }

    # A permission of the app's own code, with words for the Admin Console. `isCustom`: one that an administrator made there,
    # which is kept in the database
    proc define {key {label ""} {category ""} {description ""} {isCustom 0}} {
        variable defined_objects; variable active
        set k [normalize_key $key]
        set active 1
        set record [dict create key $k label [if {$label ne ""} {set label} else {label_of $k}] category [if {$category ne ""} {set category} else {category_of $k}] \
            description $description isCustom $isCustom]
        if {$isCustom && [::lyn::db::is_connected]} {
            ensure_tables
            ::lyn::db::execute {INSERT OR REPLACE INTO _lyn_custom_permissions (key, label, category, description) VALUES (?, ?, ?, ?)} \
                [list $k [dict get $record label] [dict get $record category] $description]
        } else {
            dict set defined_objects $k $record
        }
        return $record
    }

    # Whether there was one. The roles that had it lose it
    proc delete_custom {key} {
        variable defined_objects
        set k [normalize_key $key]
        if {![::lyn::db::is_connected]} {
            set there [dict exists $defined_objects $k]
            dict unset defined_objects $k
            return $there
        }
        ensure_tables
        return [::lyn::db::transaction {
            ::lyn::db::execute {DELETE FROM _lyn_role_permissions WHERE permission_key = ?} [list $k]
            expr {[::lyn::db::execute {DELETE FROM _lyn_custom_permissions WHERE key = ?} [list $k]] > 0}
        }]
    }

    # Those of the code, and those made in the console
    proc all_objects {} {
        variable defined_objects
        set merged $defined_objects
        if {[has_tables]} {
            foreach r [::lyn::db::query {SELECT key, label, category, description FROM _lyn_custom_permissions ORDER BY key ASC}] {
                dict set merged [dict get $r key] [dict merge $r {isCustom 1}]
            }
        }
        set out [list]
        foreach k [lsort [dict keys $merged]] { lappend out [dict get $merged $k] }
        return $out
    }

    proc _keys {perms} {
        set out [list]
        foreach p $perms {
            set p [normalize_key $p]
            if {$p ne "" && $p ni $out} { lappend out $p }
        }
        return [lsort $out]
    }

    # What a role and a group share: {table noun}. The name and slug of a new or changed one; its slug is nobody else's
    proc _named {noun all id name slug} {
        set name [::lyn::util::trim $name]
        if {$name eq ""} { ::lyn::throw_http 422 "$noun name is required." }
        set slug [::lyn::util::trim $slug]
        if {$slug eq "" && $id ne ""} { return [list $name ""] }
        if {$slug eq ""} { set slug $name }
        # (a name without Latin letters gives none)
        set slug [::lyn::util::slugify [if {[regexp {[A-Za-z0-9]} $slug]} {set slug} else {format %s custom}]]
        foreach x $all { if {[dict get $x slug] eq $slug && [dict get $x id] ne $id} { ::lyn::throw_http 422 "$noun slug '$slug' already exists." } }
        return [list $name $slug]
    }

    proc _by_id {all id} {
        foreach x $all { if {[dict get $x id] eq $id} { return $x } }
        return ""
    }
    # A role or a group with an id, "" when there is none
    proc role {id} { return [_by_id [all_roles] $id] }
    proc group {id} { return [_by_id [all_groups] $id] }

    proc create_role {name {slug ""} {description ""} {perms {}} {isSystem 0}} {
        variable active; variable mem_roles; variable mem_seq
        set active 1
        set isSystem [expr {$isSystem ? 1 : 0}]
        if {![::lyn::db::is_connected]} {
            foreach {name slug} [_named Role [all_roles] "" $name $slug] {}
            incr mem_seq
            dict set mem_roles $mem_seq [dict create id $mem_seq name $name slug $slug description $description isSystem $isSystem permissions [_keys $perms]]
            return [dict get $mem_roles $mem_seq]
        }
        ensure_tables
        return [::lyn::db::transaction {
            foreach {name slug} [_named Role [all_roles] "" $name $slug] {}
            set id [::lyn::db::insert_get_id {INSERT INTO _lyn_roles (name, slug, description, is_system, created_at) VALUES (?, ?, ?, ?, ?)} [list $name $slug $description $isSystem [clock seconds]]]
            _set_permissions $id $perms
            role $id
        }]
    }

    proc _set_permissions {id perms} {
        ::lyn::db::execute {DELETE FROM _lyn_role_permissions WHERE role_id = ?} [list $id]
        foreach p [_keys $perms] { ::lyn::db::execute {INSERT INTO _lyn_role_permissions (role_id, permission_key) VALUES (?, ?)} [list $id $p] }
    }

    # An empty slug leaves the one that it has
    proc update_role {id name {description ""} {perms {}} {slug ""}} {
        variable mem_roles
        if {![::lyn::db::is_connected]} {
            if {![dict exists $mem_roles $id]} { ::lyn::throw_http 422 "Role #$id not found." }
            foreach {name slug} [_named Role [all_roles] $id $name $slug] {}
            if {$slug ne ""} { dict set mem_roles $id slug $slug }
            foreach {k v} [list name $name description $description permissions [_keys $perms]] { dict set mem_roles $id $k $v }
            return [dict get $mem_roles $id]
        }
        ensure_tables
        return [::lyn::db::transaction {
            set old [role $id]
            if {$old eq ""} { ::lyn::throw_http 422 "Role #$id not found." }
            foreach {name slug} [_named Role [all_roles] $id $name $slug] {}
            ::lyn::db::execute {UPDATE _lyn_roles SET name = ?, slug = ?, description = ? WHERE id = ?} [list $name [if {$slug ne ""} {set slug} else {dict get $old slug}] $description $id]
            _set_permissions $id $perms
            role $id
        }]
    }

    # Whether there was one
    proc delete_role {id} {
        variable mem_roles
        if {![::lyn::db::is_connected]} {
            set there [dict exists $mem_roles $id]
            dict unset mem_roles $id
            return $there
        }
        ensure_tables
        return [::lyn::db::transaction {
            # (SQLite takes "7.0" for 7 where it compares it with a number)
            if {[role $id] eq ""} { return 0 }
            foreach t {_lyn_role_permissions _lyn_group_roles _lyn_user_roles} { ::lyn::db::execute "DELETE FROM $t WHERE role_id = ?" [list $id] }
            expr {[::lyn::db::execute {DELETE FROM _lyn_roles WHERE id = ?} [list $id]] > 0}
        }]
    }

    # {id name slug description isSystem permissions} of every role, by name
    proc all_roles {} {
        variable mem_roles
        if {![::lyn::db::is_connected]} { return [lsort -command ::lyn::permissions::_by_name [dict values $mem_roles]] }
        if {![has_tables]} { return [list] }
        set perms [dict create]
        foreach r [::lyn::db::query {SELECT role_id, permission_key FROM _lyn_role_permissions ORDER BY permission_key ASC}] { dict lappend perms [dict get $r role_id] [dict get $r permission_key] }
        set out [list]
        foreach r [::lyn::db::query {SELECT id, name, slug, description, is_system FROM _lyn_roles ORDER BY id ASC}] {
            set id [dict get $r id]
            lappend out [dict create id $id name [dict get $r name] slug [dict get $r slug] description [dict get $r description] isSystem [expr {[dict get $r is_system] != 0}] \
                permissions [if {[dict exists $perms $id]} {dict get $perms $id}]]
        }
        return [lsort -command ::lyn::permissions::_by_name $out]
    }
    proc _by_name {a b} {
        set c [string compare -nocase [dict get $a name] [dict get $b name]]
        return [expr {$c != 0 ? $c : [dict get $a id] - [dict get $b id]}]
    }

    # The ids of roles that exist, each once
    proc _roles_named {ids} {
        set known [list]
        foreach r [all_roles] { lappend known [dict get $r id] }
        set out [list]
        foreach id $ids {
            if {$id ni $known} { ::lyn::throw_http 422 "Role #$id not found." }
            if {$id ni $out} { lappend out $id }
        }
        return $out
    }
    proc _members {ids} {
        set out [list]
        foreach id $ids {
            set id [::lyn::util::trim $id]
            if {$id ne "" && $id ni $out} { lappend out $id }
        }
        return $out
    }

    proc create_group {name {slug ""} {description ""} {roleIds {}} {memberIds {}}} {
        variable active; variable mem_groups; variable mem_seq
        set active 1
        if {![::lyn::db::is_connected]} {
            foreach {name slug} [_named "User group" [all_groups] "" $name $slug] {}
            set roleIds [_roles_named $roleIds]
            incr mem_seq
            dict set mem_groups $mem_seq [dict create id $mem_seq name $name slug $slug description $description roleIds $roleIds memberIds [_members $memberIds]]
            return [dict get $mem_groups $mem_seq]
        }
        ensure_tables
        return [::lyn::db::transaction {
            foreach {name slug} [_named "User group" [all_groups] "" $name $slug] {}
            set id [::lyn::db::insert_get_id {INSERT INTO _lyn_user_groups (name, slug, description, created_at) VALUES (?, ?, ?, ?)} [list $name $slug $description [clock seconds]]]
            _set_group $id $roleIds $memberIds
            group $id
        }]
    }

    proc _set_group {id roleIds memberIds} {
        set roleIds [_roles_named $roleIds]
        ::lyn::db::execute {DELETE FROM _lyn_group_roles WHERE group_id = ?} [list $id]
        foreach rid $roleIds { ::lyn::db::execute {INSERT INTO _lyn_group_roles (group_id, role_id) VALUES (?, ?)} [list $id $rid] }
        ::lyn::db::execute {DELETE FROM _lyn_group_members WHERE group_id = ?} [list $id]
        foreach uid [_members $memberIds] { ::lyn::db::execute {INSERT INTO _lyn_group_members (group_id, user_id) VALUES (?, ?)} [list $id $uid] }
    }

    proc update_group {id name {description ""} {roleIds {}} {memberIds {}} {slug ""}} {
        variable mem_groups
        if {![::lyn::db::is_connected]} {
            if {![dict exists $mem_groups $id]} { ::lyn::throw_http 422 "User group #$id not found." }
            foreach {name slug} [_named "User group" [all_groups] $id $name $slug] {}
            set roleIds [_roles_named $roleIds]
            if {$slug ne ""} { dict set mem_groups $id slug $slug }
            foreach {k v} [list name $name description $description roleIds $roleIds memberIds [_members $memberIds]] { dict set mem_groups $id $k $v }
            return [dict get $mem_groups $id]
        }
        ensure_tables
        return [::lyn::db::transaction {
            set old [group $id]
            if {$old eq ""} { ::lyn::throw_http 422 "User group #$id not found." }
            foreach {name slug} [_named "User group" [all_groups] $id $name $slug] {}
            ::lyn::db::execute {UPDATE _lyn_user_groups SET name = ?, slug = ?, description = ? WHERE id = ?} [list $name [if {$slug ne ""} {set slug} else {dict get $old slug}] $description $id]
            _set_group $id $roleIds $memberIds
            group $id
        }]
    }

    # Whether there was one
    proc delete_group {id} {
        variable mem_groups
        if {![::lyn::db::is_connected]} {
            set there [dict exists $mem_groups $id]
            dict unset mem_groups $id
            return $there
        }
        ensure_tables
        return [::lyn::db::transaction {
            # (SQLite takes "7.0" for 7 where it compares it with a number)
            if {[group $id] eq ""} { return 0 }
            foreach t {_lyn_group_roles _lyn_group_members} { ::lyn::db::execute "DELETE FROM $t WHERE group_id = ?" [list $id] }
            expr {[::lyn::db::execute {DELETE FROM _lyn_user_groups WHERE id = ?} [list $id]] > 0}
        }]
    }

    # {id name slug description roleIds memberIds} of every group, by name
    proc all_groups {} {
        variable mem_groups
        if {![::lyn::db::is_connected]} { return [lsort -command ::lyn::permissions::_by_name [dict values $mem_groups]] }
        if {![has_tables]} { return [list] }
        set roles [dict create]; set members [dict create]
        foreach r [::lyn::db::query {SELECT group_id, role_id FROM _lyn_group_roles ORDER BY role_id}] { dict lappend roles [dict get $r group_id] [dict get $r role_id] }
        foreach r [::lyn::db::query {SELECT group_id, user_id FROM _lyn_group_members ORDER BY rowid}] { dict lappend members [dict get $r group_id] [dict get $r user_id] }
        # (not with `expr`: it would make 7 of the one member 007)
        set out [list]
        foreach g [::lyn::db::query {SELECT id, name, slug, description FROM _lyn_user_groups ORDER BY id ASC}] {
            set id [dict get $g id]
            lappend out [dict merge $g [dict create roleIds [if {[dict exists $roles $id]} {dict get $roles $id}] memberIds [if {[dict exists $members $id]} {dict get $members $id}]]]
        }
        return [lsort -command ::lyn::permissions::_by_name $out]
    }

    proc assign_role_to_user {userId roleId} {
        # create_role gives the whole role, not its id
        if {[::lyn::util::whole $roleId] eq ""} { return -code error "A role is given by its id: \[dict get \$role id\]" }
        if {![::lyn::db::is_connected]} { return }
        ensure_tables
        ::lyn::db::transaction {
            # An id that no role has would give this user whatever role gets it later
            foreach id [_roles_named [list [::lyn::util::whole $roleId]]] {
                ::lyn::db::execute {INSERT OR IGNORE INTO _lyn_user_roles (user_id, role_id) VALUES (?, ?)} [list "$userId" $id]
            }
        }
        return
    }

    # Where a user's roles come from: role id -> {"direct assignment" "group: Desk" "user.role (lead)"}. A role whose slug is what
    # the account has in `role` counts, too
    proc role_sources {u {roles ""} {groups ""}} {
        set out [dict create]
        if {$u eq ""} { return $out }
        if {$roles eq ""} { set roles [all_roles] }
        if {$groups eq ""} { set groups [all_groups] }
        set uid [if {[dict exists $u id]} {::lyn::util::trim [dict get $u id]}]
        if {$uid ne ""} {
            foreach g $groups {
                if {$uid in [dict get $g memberIds]} { foreach id [dict get $g roleIds] { dict lappend out $id "group: [dict get $g name]" } }
            }
            foreach id [roles_of $uid] { dict lappend out $id "direct assignment" }
        }
        set slug [if {[dict exists $u role]} {string tolower [::lyn::util::trim [dict get $u role]]}]
        if {$slug ne ""} {
            foreach r $roles { if {[string tolower [dict get $r slug]] eq $slug} { dict lappend out [dict get $r id] "user.role ($slug)" } }
        }
        return $out
    }

    # What a user may do. While the database can't be read that is nothing, and no error: a page that needs no database is served
    proc effective_permissions {{overrideUser ""}} {
        variable has_override; variable granted_override
        if {$has_override} { return $granted_override }
        set u [expr {$overrideUser ne "" ? $overrideUser : [::lyn::auth::user]}]
        if {$u eq ""} { return [list] }
        if {[catch {
            set roles [all_roles]
            set via [if {[llength $roles]} {role_sources $u $roles}]
        } why opts]} {
            if {![::lyn::db::is_error $opts]} { return -options $opts $why }
            _unread $why
            return [list]
        }
        set perms [list]
        foreach r $roles { if {[dict exists $via [dict get $r id]]} { lappend perms {*}[dict get $r permissions] } }
        return [lsort -unique $perms]
    }

    proc allowed {exprStr {overrideUser ""}} {
        set needed [split_keys $exprStr]
        if {[llength $needed] == 0} { return 0 }
        set grants [effective_permissions $overrideUser]
        foreach need $needed {
            foreach g $grants {
                if {[matches $g $need]} { return 1 }
            }
        }
        return 0
    }

    # The ids of the roles that were given to a user, without a group
    proc roles_of {userId} {
        if {![has_tables] || [lsearch -exact [::lyn::db::tables] _lyn_user_roles] < 0} { return [list] }
        set out [list]
        foreach r [::lyn::db::query {SELECT role_id FROM _lyn_user_roles WHERE user_id = ? ORDER BY role_id} [list "$userId"]] { lappend out [dict get $r role_id] }
        return $out
    }
}
