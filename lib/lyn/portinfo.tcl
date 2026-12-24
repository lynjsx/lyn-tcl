# lib/lyn/portinfo.tcl — The pages of Studio and the Admin Console, which every Lyn framework serves unchanged (resources/ui, copied
# from lyn-php), and what this framework tells them about itself: its name and version, texts and samples in Tcl.

namespace eval ::lyn::portinfo {
    variable studio_features {overview.summary overview.env overview.cache routes.pages routes.endpoints routes.rpc routes.services routes.playground graph
        auth.impersonation auth.matrix auth.global auth.builtin activity.live activity.schedules activity.mail db.tables db.sql db.migrations db.connections db.queue ui.catalog ui.remote ui.crud ui.export ui.install
        profiler diagnostics diagnostics.files}
    variable admin_features {groups login devLogin rbac rbac.inspect docs csv.import csv.export}
    # The repository of components that the Online Explorer opens
    variable components_repo "lynjsx/tcl-components"

    proc _bytes {args} {
        set fh [open [file join [::lyn::root_dir] resources {*}$args] rb]
        fconfigure $fh -translation binary
        set bytes [read $fh]
        close $fh
        return $bytes
    }

    # A shared page with its placeholders filled in, all at once: a value that has another placeholder's name in it stays as it
    # is. The answer has the file's own bytes, whatever Tcl makes of them as text
    proc page {file values {status 200}} {
        set map [list]
        foreach {name value} $values { lappend map $name [::lyn::util::utf8 $value] }
        if {$file eq "studio.html"} { lappend map __STUDIO_GRAPH_JS__ [_bytes ui studio-graph.js] }
        return [dict merge [::lyn::http::response_html [string map $map [_bytes ui $file]] $status] [dict create bytes 1]]
    }

    proc framework {{proj ""}} {
        variable components_repo
        set extension [expr {$proj eq "" ? [lindex $::lyn::sources::extensions 0] : [dict get $proj config extension]}]
        return [::lyn::json::obj name [::lyn::json::jstr "Lyn Tcl"] id [::lyn::json::jstr lyn-tcl] lang [::lyn::json::jstr tcl] \
            version [::lyn::json::jstr $::lyn::version] fileExt [::lyn::json::jstr .$extension] runtime [::lyn::json::jstr Tcl] \
            runtimeVersion [::lyn::json::jstr [info patchlevel]] componentsRepo [::lyn::json::jstr $components_repo] \
            keywords [::lyn::json::jarr [list [::lyn::json::jstr tcl] [::lyn::json::jstr lynt] [::lyn::json::jstr proc] [::lyn::json::jstr namespace]]]]
    }

    proc _list {names} {
        set out [list]
        foreach n $names { lappend out [::lyn::json::jstr $n] }
        return [::lyn::json::jarr $out]
    }
    proc studio_features_json {} { variable studio_features; return [_list $studio_features] }
    proc admin_features_json {} { variable admin_features; return [_list $admin_features] }

    # HTML of ours that the pages insert as it is: never data. rpcPlaceholder and bundlePlaceholder are plain text
    proc studio_text {} {
        return [dict create \
            envEmpty {No variables loaded from <code>.env</code>} \
            cacheEmpty {Nothing is cached. Keep a slow result with <code>::lyn::cache::remember key seconds { ... }</code>.} \
            servicesEmpty {No remote services registered. Name them in <code>.env</code>: <code>LYN_SERVICE_MAP=billing=http://10.0.0.5:8081</code>, and mark functions with <code># @Service("billing")</code>.} \
            rpcPlaceholder {Server function name (e.g. save_order)} \
            middlewareEmpty {No middlewares for all requests. Add one in app/boot.tcl with <code>::lyn::app::use $appId command name</code>.} \
            accountsEmpty {No accounts found. Connect a database with a <code>users</code> table, or give your own with <code>::lyn::auth::configure -accountsLoader command</code>.} \
            dbNotConnected {No database connected. Name one in lyn.json (<code>"database": "database/app.sqlite"</code>), or call <code>::lyn::db::connect sqlite:path</code> in app/boot.tcl.} \
            queueEmpty {No jobs are waiting. Put one in the queue with <code>::lyn::queue::dispatch job_name $payload</code>.} \
            queueProgressEmpty {No progress yet. Call <code>::lyn::queue::update_progress $id running $percent $message</code> in a job's handler.} \
            liveEmpty {No channels. Say who may follow one in app/boot.tcl with <code>::lyn::live::channel "orders:{id}" command</code>.} \
            liveEventsEmpty {No events yet. The app sends one with <code>::lyn::live::publish orders:7 change $payload</code>.} \
            schedulesEmpty {No scheduled tasks. Register one in app/boot.tcl with <code>::lyn::schedule::call clean-up "0 3 * * *" command</code>.} \
            schedulesNote {Due tasks run when cron calls <code>lynt schedule:run</code> every minute. The dev server doesn't start them. A task that still runs when it is due again starts a second time.} \
            mailEmpty {No mail yet. Mail sent with <code>::lyn::mailer::send $message</code> shows here; with <code>::lyn::mailer::queue</code> it does once <code>lynt queue:work --queue=mail</code> has sent it.} \
            crudAuthLabel {Protect with <code># @Auth</code>} \
            bundlePlaceholder "{\"schema\":\"lyn-ui/v1\",\"name\":\"MyCard\",\"source\":\"namespace eval app::components \{ ... \}\"}"]
    }

    proc admin_text {} {
        return [dict create \
            emptyTitle {Quickstart &mdash; mark endpoints and functions with # @Admin} \
            emptyIntro {No admin endpoints or functions were found yet. Write <code># @Admin(...)</code> above any <code># @Route</code> endpoint, server function or other proc in a <code>.lynt</code> file (or give endpoints an address under <code>/api/admin/</code>):} \
            emptyCode {# ui/api/users.lynt
namespace eval app::api {
    # @Admin(group: "Users", type: "table", title: "All Users")
    # @Route("GET", "/api/admin/users")
    proc list_admin_users {{search:string ""} {limit:int 50}} {
        return [::lyn::json::from_rows [::lyn::db::query {SELECT id, name, email, role FROM users WHERE name LIKE ? LIMIT ?} [list "%$search%" $limit]] {id}]
    }

    # @Admin(group: "Users", type: "import", title: "Import Users CSV", columns: "name,email,role")
    # @Route("POST", "/api/admin/users/import")
    proc import_admin_users {file:file {dryRun:bool false}} {
        set rows [dict get [::lyn::csv::parse [encoding convertfrom utf-8 [dict get $file data]]] rows]
        return [::lyn::json::obj rows [::lyn::json::jint [llength $rows]] dryRun [::lyn::json::jbool $dryRun]]
    }
}} \
            discoveryAttribute {# @Admin} \
            discoveryRegistered {::lyn::admin::register} \
            groupSnippet "# app/boot.tcl \u2014 the tab \"{name}\"
::lyn::admin::group {nameJson} {iconJson} {order} {descriptionJson}

# ui/api/{slug}.lynt \u2014 another endpoint on this tab
namespace eval app::api {
    # @Admin(group: {nameJson}, type: \"table\", title: \"New Panel\", order: {nextOrder})
    # @Route(\"GET\", \"/api/admin/{slug}/example\")
    proc example_{slugIdent} {} { return \[::lyn::json::jarr \[list\]\] }
}" \
            permissionAttr {# @Permission} \
            rbacDbWarn {<strong>Database not connected:</strong> the permissions found in <code>.lynt</code> files are shown read-only. Connect a database (<code>"database"</code> in lyn.json, or <code>::lyn::db::connect</code>) to create roles and user groups.} \
            rbacNoPermissions {No permission objects match. Write <code>&lt;div permission="key"&gt;</code> or <code>[::lyn::permissions::allowed key]</code> in a <code>.lynt</code> file, or define one of your own on the Permission Objects tab.}]
    }

    proc text_json {texts} {
        set out [dict create]
        dict for {k v} $texts { dict set out $k [::lyn::json::jstr $v] }
        return [::lyn::json::jobj $out]
    }

    # The Docs tab of the Admin Console: {sections: [{id label icon keywords html}]}
    proc admin_docs {} { return [::lyn::json::parse [::lyn::util::text [_bytes admin-docs.json]]] }
}
