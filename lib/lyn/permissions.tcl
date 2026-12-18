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
    }

    proc is_active {} {
        variable active; variable defined_objects; variable has_override; variable mem_roles
        if {$active || $has_override || [dict size $defined_objects] > 0 || [dict size $mem_roles] > 0} {
            return 1
        }
        if {[::lyn::db::is_connected]} {
            if {[lsearch -exact [::lyn::db::tables] "_lyn_roles"] >= 0} { return 1 }
        }
        return 0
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
        return [string tolower [string trim $raw]]
    }

    proc is_valid_custom_key {key} {
        return [regexp {^[a-z0-9][a-z0-9._:-]{1,95}$} [normalize_key $key]]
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

    proc define {key {label ""} {category "General"} {description ""} {isCustom 0}} {
        variable defined_objects; variable active
        set k [normalize_key $key]
        set active 1
        set lbl [expr {$label ne "" ? $label : $k}]
        dict set defined_objects $k [dict create key $k label $lbl category $category description $description isCustom $isCustom]
        if {$isCustom && [::lyn::db::is_connected]} {
            ensure_tables
            catch {::lyn::db::execute {INSERT OR REPLACE INTO _lyn_custom_permissions (key, label, category, description) VALUES (?, ?, ?, ?)} [list $k $lbl $category $description]}
        }
    }

    proc delete_custom {key} {
        variable defined_objects
        set k [normalize_key $key]
        dict unset defined_objects $k
        if {[::lyn::db::is_connected]} {
            catch {::lyn::db::execute {DELETE FROM _lyn_custom_permissions WHERE key = ?} [list $k]}
        }
    }

    proc all_objects {} {
        variable defined_objects
        set merged $defined_objects
        if {[::lyn::db::is_connected]} {
            ensure_tables
            foreach r [::lyn::db::query {SELECT key, label, category, description FROM _lyn_custom_permissions ORDER BY key ASC}] {
                dict set merged [dict get $r key] [dict create key [dict get $r key] label [dict get $r label] category [dict get $r category] description [dict get $r description] isCustom 1]
            }
        }
        set out [list]
        foreach k [lsort [dict keys $merged]] { lappend out [dict get $merged $k] }
        return $out
    }

    proc create_role {name {slug ""} {description ""} {perms {}} {isSystem 0}} {
        variable active; variable mem_roles; variable mem_seq
        set active 1
        set s [expr {$slug ne "" ? [::lyn::util::slugify $slug] : [::lyn::util::slugify $name]}]
        set normPerms [list]
        foreach p $perms {
            set np [normalize_key $p]
            if {$np ne "" && $np ni $normPerms} { lappend normPerms $np }
        }
        if {[::lyn::db::is_connected]} {
            ensure_tables
            set id [::lyn::db::insert_get_id {INSERT INTO _lyn_roles (name, slug, description, is_system, created_at) VALUES (?, ?, ?, ?, ?)} [list $name $s $description [expr {$isSystem ? 1 : 0}] [clock seconds]]]
            foreach np $normPerms {
                ::lyn::db::execute {INSERT OR IGNORE INTO _lyn_role_permissions (role_id, permission_key) VALUES (?, ?)} [list $id $np]
            }
            return [dict create id $id name $name slug $s description $description isSystem $isSystem permissions $normPerms]
        }
        incr mem_seq
        set rec [dict create id $mem_seq name $name slug $s description $description isSystem $isSystem permissions $normPerms]
        dict set mem_roles $mem_seq $rec
        return $rec
    }

    proc update_role {id name {description ""} {perms {}} {slug ""}} {
        variable mem_roles
        set normPerms [list]
        foreach p $perms {
            set np [normalize_key $p]
            if {$np ne "" && $np ni $normPerms} { lappend normPerms $np }
        }
        if {[::lyn::db::is_connected]} {
            ensure_tables
            if {$slug ne ""} {
                ::lyn::db::execute {UPDATE _lyn_roles SET name = ?, slug = ?, description = ? WHERE id = ?} [list $name [::lyn::util::slugify $slug] $description $id]
            } else {
                ::lyn::db::execute {UPDATE _lyn_roles SET name = ?, description = ? WHERE id = ?} [list $name $description $id]
            }
            ::lyn::db::execute {DELETE FROM _lyn_role_permissions WHERE role_id = ?} [list $id]
            foreach np $normPerms {
                ::lyn::db::execute {INSERT OR IGNORE INTO _lyn_role_permissions (role_id, permission_key) VALUES (?, ?)} [list $id $np]
            }
            foreach r [all_roles] { if {[dict get $r id] == $id} { return $r } }
        }
        if {[dict exists $mem_roles $id]} {
            set r [dict get $mem_roles $id]
            dict set r name $name; dict set r description $description; dict set r permissions $normPerms
            if {$slug ne ""} { dict set r slug [::lyn::util::slugify $slug] }
            dict set mem_roles $id $r
            return $r
        }
        ::lyn::throw_http 404 "Role #$id not found"
    }

    proc delete_role {id} {
        variable mem_roles
        if {[::lyn::db::is_connected]} {
            ensure_tables
            ::lyn::db::execute {DELETE FROM _lyn_role_permissions WHERE role_id = ?} [list $id]
            ::lyn::db::execute {DELETE FROM _lyn_group_roles WHERE role_id = ?} [list $id]
            ::lyn::db::execute {DELETE FROM _lyn_user_roles WHERE role_id = ?} [list $id]
            ::lyn::db::execute {DELETE FROM _lyn_roles WHERE id = ?} [list $id]
            return
        }
        dict unset mem_roles $id
    }

    proc all_roles {} {
        variable mem_roles
        if {[::lyn::db::is_connected]} {
            ensure_tables
            set out [list]
            foreach r [::lyn::db::query {SELECT * FROM _lyn_roles ORDER BY id ASC}] {
                set rid [dict get $r id]
                set pRows [::lyn::db::query {SELECT permission_key FROM _lyn_role_permissions WHERE role_id = ? ORDER BY permission_key ASC} [list $rid]]
                set ps [list]
                foreach pr $pRows { lappend ps [dict get $pr permission_key] }
                lappend out [dict create id $rid name [dict get $r name] slug [dict get $r slug] description [dict get $r description] isSystem [expr {[dict get $r is_system] != 0}] permissions $ps]
            }
            return $out
        }
        set out [list]
        foreach k [lsort -integer [dict keys $mem_roles]] { lappend out [dict get $mem_roles $k] }
        return $out
    }

    proc create_group {name {slug ""} {description ""} {roleIds {}} {memberIds {}}} {
        variable active; variable mem_groups; variable mem_seq
        set active 1
        set s [expr {$slug ne "" ? [::lyn::util::slugify $slug] : [::lyn::util::slugify $name]}]
        if {[::lyn::db::is_connected]} {
            ensure_tables
            set gid [::lyn::db::insert_get_id {INSERT INTO _lyn_user_groups (name, slug, description, created_at) VALUES (?, ?, ?, ?)} [list $name $s $description [clock seconds]]]
            foreach rid $roleIds {
                ::lyn::db::execute {INSERT OR IGNORE INTO _lyn_group_roles (group_id, role_id) VALUES (?, ?)} [list $gid $rid]
            }
            foreach uid $memberIds {
                ::lyn::db::execute {INSERT OR IGNORE INTO _lyn_group_members (group_id, user_id) VALUES (?, ?)} [list $gid "$uid"]
            }
            return [dict create id $gid name $name slug $s description $description roleIds $roleIds memberIds $memberIds]
        }
        incr mem_seq
        set rec [dict create id $mem_seq name $name slug $s description $description roleIds $roleIds memberIds $memberIds]
        dict set mem_groups $mem_seq $rec
        return $rec
    }

    proc update_group {id name {description ""} {roleIds {}} {memberIds {}} {slug ""}} {
        variable mem_groups
        if {[::lyn::db::is_connected]} {
            ensure_tables
            if {$slug ne ""} {
                ::lyn::db::execute {UPDATE _lyn_user_groups SET name = ?, slug = ?, description = ? WHERE id = ?} [list $name [::lyn::util::slugify $slug] $description $id]
            } else {
                ::lyn::db::execute {UPDATE _lyn_user_groups SET name = ?, description = ? WHERE id = ?} [list $name $description $id]
            }
            ::lyn::db::execute {DELETE FROM _lyn_group_roles WHERE group_id = ?} [list $id]
            foreach rid $roleIds { ::lyn::db::execute {INSERT OR IGNORE INTO _lyn_group_roles (group_id, role_id) VALUES (?, ?)} [list $id $rid] }
            ::lyn::db::execute {DELETE FROM _lyn_group_members WHERE group_id = ?} [list $id]
            foreach uid $memberIds { ::lyn::db::execute {INSERT OR IGNORE INTO _lyn_group_members (group_id, user_id) VALUES (?, ?)} [list $id "$uid"] }
            foreach g [all_groups] { if {[dict get $g id] == $id} { return $g } }
        }
        if {[dict exists $mem_groups $id]} {
            set g [dict get $mem_groups $id]
            dict set g name $name; dict set g description $description; dict set g roleIds $roleIds; dict set g memberIds $memberIds
            dict set mem_groups $id $g
            return $g
        }
        ::lyn::throw_http 404 "Group #$id not found"
    }

    proc delete_group {id} {
        variable mem_groups
        if {[::lyn::db::is_connected]} {
            ensure_tables
            ::lyn::db::execute {DELETE FROM _lyn_group_roles WHERE group_id = ?} [list $id]
            ::lyn::db::execute {DELETE FROM _lyn_group_members WHERE group_id = ?} [list $id]
            ::lyn::db::execute {DELETE FROM _lyn_user_groups WHERE id = ?} [list $id]
            return
        }
        dict unset mem_groups $id
    }

    proc all_groups {} {
        variable mem_groups
        if {[::lyn::db::is_connected]} {
            ensure_tables
            set out [list]
            foreach g [::lyn::db::query {SELECT * FROM _lyn_user_groups ORDER BY id ASC}] {
                set gid [dict get $g id]
                set rids [list]; foreach rr [::lyn::db::query {SELECT role_id FROM _lyn_group_roles WHERE group_id = ?} [list $gid]] { lappend rids [dict get $rr role_id] }
                set mids [list]; foreach mr [::lyn::db::query {SELECT user_id FROM _lyn_group_members WHERE group_id = ?} [list $gid]] { lappend mids [dict get $mr user_id] }
                lappend out [dict create id $gid name [dict get $g name] slug [dict get $g slug] description [dict get $g description] roleIds $rids memberIds $mids]
            }
            return $out
        }
        set out [list]
        foreach k [lsort -integer [dict keys $mem_groups]] { lappend out [dict get $mem_groups $k] }
        return $out
    }

    proc assign_role_to_user {userId roleId} {
        # create_role gives the whole role, not its id
        if {![string is integer -strict $roleId]} { return -code error "A role is given by its id: \[dict get \$role id\]" }
        if {[::lyn::db::is_connected]} {
            ensure_tables
            ::lyn::db::execute {INSERT OR IGNORE INTO _lyn_user_roles (user_id, role_id) VALUES (?, ?)} [list "$userId" $roleId]
        }
    }

    proc effective_permissions {{overrideUser ""}} {
        variable has_override; variable granted_override
        if {$has_override} { return $granted_override }
        set u [expr {$overrideUser ne "" ? $overrideUser : [::lyn::auth::user]}]
        if {$u eq ""} { return [list] }
        set uid [expr {[dict exists $u id] ? "[dict get $u id]" : ""}]
        set perms [dict create]
        if {$uid ne "" && [::lyn::db::is_connected]} {
            ensure_tables
            # Direct user roles + group roles
            set sql {
                SELECT DISTINCT rp.permission_key
                FROM _lyn_role_permissions rp
                WHERE rp.role_id IN (
                    SELECT role_id FROM _lyn_user_roles WHERE user_id = ?
                    UNION
                    SELECT gr.role_id FROM _lyn_group_roles gr
                    JOIN _lyn_group_members gm ON gm.group_id = gr.group_id
                    WHERE gm.user_id = ?
                )
                ORDER BY rp.permission_key ASC
            }
            foreach r [::lyn::db::query $sql [list $uid $uid]] {
                dict set perms [dict get $r permission_key] 1
            }
        } else {
            # Fallback to in-memory groups
            foreach g [all_groups] {
                if {$uid in [dict get $g memberIds]} {
                    foreach rid [dict get $g roleIds] {
                        foreach role [all_roles] {
                            if {[dict get $role id] == $rid} {
                                foreach p [dict get $role permissions] { dict set perms $p 1 }
                            }
                        }
                    }
                }
            }
        }
        return [lsort [dict keys $perms]]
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

    # The ids of the roles that a user has without a group
    proc roles_of {userId} {
        if {![::lyn::db::is_connected]} { return [list] }
        ensure_tables
        set out [list]
        foreach r [::lyn::db::query {SELECT role_id FROM _lyn_user_roles WHERE user_id = ?} [list "$userId"]] { lappend out [dict get $r role_id] }
        return $out
    }
}
