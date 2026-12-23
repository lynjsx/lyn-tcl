# tests/test_admin.tcl — The Admin Console: its answers are what docs/studio-api.md says, who may come in, and what odd names, values and
# requests do.

source [file join $_tests_dir contract.tcl]

namespace eval ::lyntest {
    # Panels of every kind, each option of one, and the permissions that markup and code ask for
    variable admin_files {
        ui/api/admin.lynt {
namespace eval app::notes {
    variable added {}
    # @Server
    # @Admin(group: "Notes & More", groupOrder: 3, type: "table", title: "Find notes", description: "By their text", icon: "search", order: 2, columns: "id,text")
    proc find_notes {{q:string ""} {max:int 5}} {
        return [::lyn::json::from_rows [list [dict create id 1 text "$q/$max"]] {id}]
    }
    # @Admin(group: "Notes & More", type: "form", title: "Add a note", order: 1, submitLabel: "Save", confirm: "Sure?", danger: true)
    proc add_note {text:string {pinned:bool false} {on_date:string ""} {weight:float 1.5} {tags:array ""}} {
        variable added
        ::lyn::validator::validate [dict create text $text] {text required|max:10}
        lappend added $text
        return "Added $text, $pinned"
    }
    # @Admin(type: "action", title: "Boss only", ability: "boss")
    proc boss_only {} { return done }
    # @Server
    # @Auth
    # @Admin(title: "Guarded")
    proc guarded {} { return inside }
    # @RateLimit(2, 60)
    # @Admin(title: "Twice")
    proc twice {} { return again }
    # @Admin(title: "Breaks")
    proc breaks {} { error "secret path /etc/x" }
    # @Admin(title: "Refuses")
    proc refuses {} { ::lyn::throw_http 409 "That one is taken" }
    # @Admin(title: "Echo")
    proc echo {v:string} { return [jstr $v] }
    # @Admin(title: "Who asks")
    proc who_asks {word:string req} { return "$word [dict get $req remoteAddr]" }
    # @Admin(hidden: true)
    proc not_shown {} { return 1 }
    # @Route("GET", "/api/admin/says/{how}")
    # @Admin(title: "Says")
    proc says {how} {
        set text "日本 caf\u00e9"
        switch -- $how {
            json { return [jstr $text] }
            text { return [::lyn::http::response_text $text] }
            utf8 { return [::lyn::http::response 200 {{Content-Type application/octet-stream}} [::lyn::util::utf8 $text]] }
            latin { return [::lyn::http::response 200 {{Content-Type application/octet-stream}} "caf\xe9 z"] }
        }
    }
    # @Route("GET", "/api/notes/{id}")
    # @Admin(type: "detail", title: "One note")
    proc one_note {id:int {full:bool false}} {
        switch -- $id {
            404 { ::lyn::throw_http 404 "No such note" }
            405 { error "secret path /etc/y" }
            406 { ::lyn::validator::validate {text ""} {text required} }
            407 { return [::lyn::http::response_text "plain words"] }
            408 { return [::lyn::http::response_json [::lyn::json::obj error [::lyn::json::jstr "Not now"]] 409] }
            409 { return [::lyn::http::response_text "gone" 410] }
            410 { ::lyn::page::not_found "Nobody has it" }
        }
        return [::lyn::json::obj id [::lyn::json::jint $id] full [::lyn::json::jbool $full]]
    }
    # @Route("POST", "/api/admin/imports")
    proc import_notes {csv:file {dry_run:bool false}} { return [::lyn::json::obj rows [::lyn::json::jint 0]] }
}
}
        ui/api/admin_words.lynt {
namespace eval app::api {
    # @Route("GET", "/api/admin/people")
    # @Can("people.see")
    proc people {} { return [jarr {}] }
    # @Route("DELETE", "/api/admin/people/{id}")
    proc remove_person {id:int} { return 1 }
    # @Server
    proc admin_reindex {} { return 1 }
}
}
        ui/pages/desk.lynt {
namespace eval app::pages {
    # @Permission("desk.open|desk.see")
    proc Desk {} {
        set ok [::lyn::permissions::allowed "desk.count"]
        return (
            <main>
                <button class="x" permission="desk.close" onClick={() => find_notes("tea", 1)}>close</button>
                <Card title="T" permission="desk.card">c</Card>
                {can("desk.flow") && <p>flow</p>}
            </main>
        )
    }
}
}
    }
    proc _say {args req} { return [::lyn::json::obj said [::lyn::json::jstr [dict get $args words]] times [::lyn::json::jint [dict get $args times]]] }
    proc _kaputt {args req} { error "kaputt" }

    variable sesame ""
    test_case "Endpoints of Tcl code: the call of 0.2.3 makes the same panel as today's, and any other is an error" {
        ::lyn::admin::reset
        set spec {group Dashboard type stats title "Workspace Health" order 1}
        ::lyn::admin::register_endpoint GET /api/health $spec
        set now $::lyn::admin::endpoints
        foreach file {{} bootstrap.tcl} {
            ::lyn::admin::reset
            ::lyn::admin::register_endpoint endpoint:GET:/api/health get /api/health health $spec {*}$file
            assert_eq $::lyn::admin::endpoints $now $file
        }
        foreach wrong {{} {GET /a} {GET /a {} {}} {GET /a {} {} {} {} {}}} { assert_throws {::lyn::admin::register_endpoint {*}$wrong} "method path spec" }
        assert_throws {::lyn::admin::register_endpoint id GET /a a {colour red}} "there is no option 'colour'"
        ::lyn::admin::reset
    }

    # {app tester folder}: signed in as Ann, who is an administrator, unless `as` is ""
    proc _admin_app {{more {}} {cfg {}} {as ann@x.io}} {
        variable admin_files
        foreach {app t dir} [_studio_app [concat $admin_files $more]] {}
        ::lyn::admin::group "Notes & More" file 7 "Everything about notes"
        ::lyn::admin::register say {group Operations title "Say it" type form columns {a b} fields {
            {name words label "What to say" input textarea placeholder "Hello…" help "Shown to all" rows 5}
            {name times input number default 2 min 1 max 9 step 1}
            {name loud input checkbox}
            {name colour options {red green} optionLabels {blue "Deep blue"} default red}
        }} ::lyntest::_say
        ::lyn::admin::register kaputt {title "Kaputt"} ::lyntest::_kaputt
        ::lyn::admin::register_endpoint get /health {group Operations title "Health" type detail}
        set tbl [::lyn::app::routes $app]
        ::lyn::routing::add_endpoint tbl [dict create method GET pattern /health name health handler ::lyntest::_healthy]
        ::lyn::app::set_routes $app $tbl
        variable sesame
        ::lyn::auth::configure -passwordColumn password_hash
        if {$sesame eq ""} { set sesame [::lyn::auth::hash "open sesame"] }
        ::lyn::db::execute {UPDATE users SET password_hash = ?} [list $sesame]
        ::lyn::app::enable_admin $app $cfg
        if {$as ne ""} { assert_eq [_login $t $as] 200 "signed in" }
        return [list $app $t $dir]
    }
    proc _healthy {args} { return [::lyn::http::response_json [::lyn::json::obj ok [::lyn::json::jbool 1]]] }

    variable from_console {X-Lyn-Admin 1 Sec-Fetch-Site same-origin Origin http://127.0.0.1:8080 Content-Type application/json}
    # The answer to an action as {status typed-body}. A body makes it a POST
    proc _admin_send {t action {body ""} {method ""} {headers ""}} {
        variable from_console
        if {$headers eq ""} { set headers $from_console }
        if {$method eq ""} { set method [expr {$body eq "" ? "GET" : "POST"}] }
        set res [::lyn::testing::request $t $method /_lyn/admin/api/$action $headers [::lyn::util::utf8 $body]]
        return [list [dict get $res status] [typed_body $res]]
    }
    # The same for an answer that is fine and as the document says; as plain values
    proc _admin {t action {body ""} {method ""}} {
        foreach {status answer} [_admin_send $t $action $body $method] break
        if {$status != 200} { error "$action: $status [::lyn::json::encode $answer]" }
        shape::check $action $answer
        return [::lyn::json::unwrap $answer]
    }
    # And for one that is refused: its message
    proc _admin_no {t status action {body ""} {method ""}} {
        foreach {got answer} [_admin_send $t $action $body $method] break
        assert_eq $got $status "$action $body: [::lyn::json::encode $answer]"
        assert_true {![::lyn::json::unwrap [::lyn::json::jget $answer ok]]} "$action $body: ok is false"
        assert_eq [dict keys [::lyn::json::jval $answer]] {ok error} "$action $body: only an error"
        return [::lyn::json::jget_str $answer error]
    }
    proc _login {t name {password "open sesame"}} { return [lindex [_admin_send $t login [_json_body email [_js $name] password [_js $password]]] 0] }
    # The status of the page and of the schema for who isn't signed in, or is
    proc _access {t} { return "[dict get [::lyn::testing::get $t /_lyn/admin] status] [lindex [_admin_send $t schema] 0]" }
    # What running a panel answers: {status typed-body}
    proc _invoke {t id {given "{}"}} { return [_admin_send $t invoke "{\"id\":[::lyn::json::encode [_js $id]],\"args\":$given}"] }
    proc _result {t id {given "{}"}} {
        foreach {status answer} [_invoke $t $id $given] break
        if {$status != 200} { error "$id: $status [::lyn::json::encode $answer]" }
        assert_eq [dict keys [::lyn::json::jval $answer]] {ok status result durationMs} $id
        assert_true {[::lyn::json::jtype [::lyn::json::jget $answer durationMs]] in {int double}} "a real number"
        return [::lyn::json::unwrap [::lyn::json::jget $answer result]]
    }
    # {status error} of a panel that says no
    proc _refused {t id {given "{}"}} {
        foreach {status answer} [_invoke $t $id $given] break
        assert_true {![::lyn::json::unwrap [::lyn::json::jget $answer ok]] && [::lyn::json::unwrap [::lyn::json::jget $answer status]] == $status} "$id: [::lyn::json::encode $answer]"
        regsub { \(/[^ ]*/(ui/[^ ]*)\)$} [::lyn::json::jget_str $answer error] { (\1)} said
        return [list $status $said]
    }
    proc _by_id {items id} { foreach it $items { if {[dict get $it id] eq $id} { return $it } }; error "There is no item $id" }

    # ------------------------------------------------------------------ panels

    test_case "Console: every field of its answers is as docs/studio-api.md says" {
        foreach {app t dir} [_admin_app] {}
        set s [_admin $t schema]
        assert_eq [dict get $s title] "Tea Shop Admin"
        assert_eq "[dict get $s prefix] [dict get $s rpcPath] [dict get $s studioUrl]" "/_lyn/admin /_lyn/rpc /_lyn/studio"
        assert_eq "[dict get $s mode] [dict get $s loggedIn] [dict get $s loginAvailable] [dict get $s user]" "dev-loopback 1 1 id 1 name Ann email ann@x.io role admin"
        assert_eq [dict get $s features] {groups login devLogin rbac rbac.inspect docs csv.import csv.export}
        set n [llength [dict get $s items]]
        assert_eq "[dict get $s counts total] [dict get $s counts groups]" "$n [llength [dict get $s groups]]"
        assert_eq [expr {[dict get $s counts endpoints] + [dict get $s counts rpcs] + [dict get $s counts adminRpcs]}] $n

        # Roles and groups, so that each list has something in it
        set role [dict get [_admin $t rbac/roles {{"name":"Editor","description":"Edits","permissions":["desk.*"]}}] role]
        _admin $t rbac/groups "{\"name\":\"Desk\",\"roleIds\":\[[dict get $role id]\],\"memberIds\":\[2\]}"
        _admin $t rbac/permissions {{"key":"desk.burn","label":"Burn","category":"Desk","description":"Everything"}}
        _admin $t rbac
        _admin $t "rbac/inspect?userId=2&check=desk.close"
        _admin $t rbac/permissions {{"key":"desk.burn"}} DELETE
        foreach action {rbac/roles rbac/groups} { _admin $t $action {{"id":99}} DELETE }
        assert_eq [shape::unseen {schema rbac rbac/roles rbac/groups rbac/inspect rbac/permissions}] {schema.phpVersion {schema.items[].params[].phpType}} "fields that no answer had (these are lyn-php's own)"
        _studio_end $dir
    }

    test_case "Console: a panel has what # @Admin, the code or its name says about it" {
        foreach {app t dir} [_admin_app] {}
        set items [dict get [_admin $t schema] items]
        set find [_by_id $items rpc:find_notes]
        foreach {k v} {kind rpc group "Notes & More" groupSlug notes-more groupOrder 3 type table title "Find notes" description "By their text" icon search order 2 ability ""
            method POST fn find_notes placeholders "" hasUpload 0 columns {id text} confirm "" danger 0 autoLoad 1 submitLabel Load discovery attribute} {
            assert_eq [dict get $find $k] $v "find_notes $k"
        }
        assert_true {[string match "ui/api/admin.lynt:*" [dict get $find source]]} [dict get $find source]
        assert_eq [dict get [_by_id $items admin_rpc:guarded] attributes] @Auth
        assert_eq [dict get [_by_id $items admin_rpc:twice] attributes] {{@RateLimit(2, 60)}}

        # Its inputs: a type, a default, a place
        set add [_by_id $items admin_rpc:add_note]
        assert_eq "[dict get $add kind] [dict get $add submitLabel] [dict get $add confirm] [dict get $add danger]" "admin_rpc Save Sure? 1"
        set got [list]
        foreach p [dict get $add params] { lappend got "[dict get $p name] [dict get $p valueType] [dict get $p input] [dict get $p source] [dict get $p required] [dict get $p default]" }
        assert_eq $got {{text string text arg 1 } {pinned bool checkbox arg 0 0} {on_date string date arg 0 } {weight float number arg 0 1.5} {tags array json arg 0 }}

        # What was registered in code is called the same way
        set say [_by_id $items registered:say]
        assert_eq "[dict get $say kind] [dict get $say discovery] [dict get $say columns] [string match {*test_admin.tcl:*} [dict get $say source]]" "admin_rpc registered a b 1"
        foreach {words times loud colour} [dict get $say params] {}
        foreach {p want} {
            words {label "What to say" valueType string input textarea source arg required 1 nullable 0 default "" placeholder "Hello…" help "Shown to all" options "" min "" max "" step "" rows 5}
            times {label Times valueType int input number source arg required 0 nullable 0 default 2 placeholder "" help "" options "" min 1 max 9 step 1 rows 3}
            loud {valueType bool input checkbox required 0 default 0}
            colour {input select default red options {{value red label red} {value green label green} {value blue label {Deep blue}}}}
        } { foreach {k v} $want { assert_eq [dict get [set $p] $k] $v "$p $k" } }
        assert_eq "[dict get [_by_id $items endpoint:GET:/health] discovery] [dict get [_by_id $items endpoint:GET:/health] group]" "registered Operations"

        # An endpoint: where each value goes
        set one [_by_id $items "endpoint:GET:/api/notes/{id}"]
        assert_eq "[dict get $one placeholders] [dict get $one path] [dict get $one autoLoad]" "id /api/notes/{id} 0" "it asks for an id, so it doesn't load by itself"
        assert_eq "[dict get [lindex [dict get $one params] 0] source] [dict get [lindex [dict get $one params] 1] source]" "path query"
        set import [_by_id $items endpoint:POST:/api/admin/imports]
        assert_eq "[dict get $import type] [dict get $import hasUpload] [dict get [lindex [dict get $import params] 0] source] [dict get [lindex [dict get $import params] 1] source]" "import 1 file body"

        # By its name or address
        set people [_by_id $items endpoint:GET:/api/admin/people]
        assert_eq "[dict get $people group] [dict get $people type] [dict get $people ability] [dict get $people discovery]" "People table people.see convention"
        set gone [_by_id $items "endpoint:DELETE:/api/admin/people/{id}"]
        assert_eq "[dict get $gone type] [dict get $gone danger] [dict get $gone confirm]" "action 1 Are you sure you want to run Remove Person?"
        assert_eq [dict get [_by_id $items admin_rpc:admin_reindex] discovery] convention
        foreach it $items { assert_true {[dict get $it fn] ne "not_shown" && [dict get $it fn] ne "save_order"} "hidden, or nobody's panel: [dict get $it id]" }
        _studio_end $dir
    }

    test_case "Console: autoDiscover off leaves what is asked for, includeAll adds everything" {
        foreach {app t dir} [_admin_app] {}
        ::lyn::app::enable_admin $app {autoDiscover 0}
        set ids [list]; foreach it [dict get [_admin $t schema] items] { lappend ids [dict get $it discovery] }
        assert_eq [lsort -unique $ids] {attribute registered}
        ::lyn::app::enable_admin $app {includeAll 1}
        _by_id [dict get [_admin $t schema] items] rpc:save_order
        assert_throws { ::lyn::app::enable_admin $app {titel x} } "has no option 'titel'"
        ::lyn::app::enable_admin $app {title "My <b>shop</b>" prefix office/ studioUrl https://studio.example}
        set page [::lyn::testing::get $t /office]
        assert_eq [dict get $page status] 200
        assert_contains [dict get $page body] "My &lt;b&gt;shop&lt;/b&gt;"
        assert_eq [dict get [::lyn::testing::get $t /_lyn/admin] status] 404 "not at the usual place any more"
        _studio_end $dir
    }

    test_case "Console: what a function's name says" {
        clean_slate
        set adm [dict create]
        foreach {name method path params want} {
            list_users POST "" {} table         all_orders POST "" {} table        user_stats POST "" {} stats       audit_log POST "" {} log
            sales_chart POST "" {} chart        get_user POST "" {{name id type int}} detail
            import_users POST "" {{name csv type file}} import                       upload_csv POST "" {{name csv type file}} import
            delete_user POST "" {{name id type int}} action                          clear_cache POST "" {} action
            add_user POST "" {{name name type string}} form                          rebuild POST "" {} action
            show GET /api/admin/order-items {} table                                 wipe DELETE /api/x {} action
        } { assert_eq [dict get [::lyn::admin::_inferred [dict create name $name namespace app::api params $params] $method $path] type] $want $name }
        assert_eq [dict get [::lyn::admin::_inferred {name show namespace app::api} GET /api/admin/order-items/{id}] group] "Order Items"
        assert_eq [dict get [::lyn::admin::_inferred {name show namespace app::invoiceLines} POST ""] group] "Invoice Lines"
        assert_eq [dict get [::lyn::admin::_inferred {name show namespace app::api} GET /api/admin/{id}] group] General
        foreach {name type want} {api_token string password password string password email string email due_date string date homepage_url string url bio string textarea x int number x bool checkbox x array json name string text api_secret string password} {
            assert_eq [::lyn::admin::_input $name $type] $want "$name:$type"
        }
    }

    test_case "Console: a wrong @Admin or item is an error, not a panel that isn't there" {
        clean_slate
        foreach {given text} {
            {groop: "x"} "has no 'groop'"  {type: "tabel"} "no type 'tabel'"  {order: "first"} "Can't read 'order'"  {title: x} "Can't read this in @Admin"  {danger: 1} "Can't read 'danger'"
        } { assert_throws { ::lyn::compiler::parse_source "# @Admin($given)\nproc f {} { return 1 }" x.lynt } $text }
        foreach {spec text} {
            {tittle a} "no option 'tittle'"  {type tabel} "no type 'tabel'"  {order first} "'order' is a whole number"  {groupOrder 1.5} "'groupOrder' is a whole number"
            {fields {{name a placehodler b}}} "a field has no 'placehodler'"  {fields {{label a}}} "a field is"  {fields {{name a input slider}}} "no input 'slider'"
            {fields {{name a rows many}}} "'rows' is a whole number"
        } { assert_throws { ::lyn::admin::register x $spec cmd } $text }
        assert_throws { ::lyn::admin::register " " {} cmd } "needs an id"
        assert_throws { ::lyn::admin::group " " } "needs a name"
        assert_throws { ::lyn::admin::group Notes table first } "'first'"
        assert_eq [dict size $::lyn::admin::registered] 0
    }

    test_case "Console: groups have addresses of their own, whatever they are called" {
        foreach {app t dir} [_admin_app] {}
        set tea [_emoji]
        foreach {id group} [list a "R&D" b "R D" c "r-d!" d 日本 e 中国 f "$tea" g Overview h RBAC i "<b>\"quoted\"</b>\n" j "notes & MORE" k "__proto__"] {
            ::lyn::admin::register $id [dict create group $group title $id] ::lyntest::_say
        }
        # The first place that a panel asks for is its tab's
        foreach {id order} {y1 50 y2 20 y3 30} { ::lyn::admin::register $id [dict create group Yard groupOrder $order title $id fields {{name n input number min 0.5 max many}}] ::lyntest::_say }
        set s [_admin $t schema]
        set slugs [list]; set names [dict create]
        foreach g [dict get $s groups] { lappend slugs [dict get $g slug]; dict set names [dict get $g name] $g }
        assert_eq [llength [lsort -unique $slugs]] [llength $slugs] "no two tabs at one address: $slugs"
        foreach own {overview rbac docs} { assert_true {$own ni $slugs} "$own is the page's own" }
        foreach name [list "R&D" "R D" r-d! 日本 中国 $tea Overview RBAC "<b>\"quoted\"</b>" __proto__] { assert_true {[dict exists $names $name]} "the group $name: [dict keys $names]" }
        assert_eq [dict get $names Yard order] 20
        set n [lindex [dict get [_by_id [dict get $s items] registered:y1] params] 0]
        assert_eq "[dict get $n min] [dict get $n max]" "0.5 many"
        # One group in two spellings, with what the app says about it
        set notes [dict get $names "Notes & More"]
        assert_eq "[dict get $notes icon] [dict get $notes order] [dict get $notes description] [dict get $notes count]" "file 7 Everything about notes 3"
        assert_eq [dict get $notes types] {form 1 table 1 action 1}
        foreach it [dict get $s items] { assert_true {[dict get $it groupSlug] in $slugs} "[dict get $it id] is in a tab" }
        _studio_end $dir
    }

    test_case "Console: runs a panel, and says what is wrong with what it was given" {
        foreach {app t dir} [_admin_app] {}
        assert_eq [_result $t rpc:find_notes {{"q":"tea","max":3}}] {{id 1 text tea/3}}
        assert_eq [_result $t rpc:find_notes {{"q":"tea"}}] {{id 1 text tea/5}} "a default"
        assert_eq [_result $t rpc:find_notes] {{id 1 text /5}}
        assert_eq [_result $t admin_rpc:add_note {{"text":"tea","pinned":true}}] "Added tea, 1"
        assert_eq [_result $t registered:say {{"words":"hi"}}] {said hi times 2} "plain values, and the default of a field"
        assert_eq [_result $t admin_rpc:who_asks {{"word":"me"}}] "me 127.0.0.1" "the request isn't something the page sends"
        assert_eq [_result $t "endpoint:GET:/api/notes/{id}" {{"id":7,"full":true}}] {id 7 full 1}
        assert_eq [_result $t admin_rpc:guarded] inside "signed in to the console with the account of the app: signed in to the app"

        # A field that is needed, and rules of the function: by the field
        foreach given {{{}} {{"text":null}} {{"text":""}}} {
            foreach {status answer} [_invoke $t admin_rpc:add_note $given] break
            assert_eq "$status [::lyn::json::encode [::lyn::json::jget $answer errors]]" {422 {"text":["Text is required"]}} $given
        }
        foreach {status answer} [_invoke $t admin_rpc:add_note {{"text":"much too long for this"}}] break
        assert_eq "$status [dict keys [::lyn::json::unwrap [::lyn::json::jget $answer errors]]]" "422 text"
        assert_eq [lindex [_refused $t registered:say] 0] 422
        # A value of another type is refused, and isn't made into one
        foreach {id given} {rpc:find_notes {{"max":"many"}} rpc:find_notes {{"max":[1]}} rpc:find_notes {{"max":{"a":1}}} admin_rpc:add_note {{"text":["a"]}} admin_rpc:add_note {{"text":"a","pinned":"perhaps"}} "endpoint:GET:/api/notes/{id}" {{"id":"x"}}} {
            assert_true {[lindex [_refused $t $id $given] 0] in {400 422}} "$id $given"
        }
        assert_true {[lindex [_refused $t rpc:find_notes {{"nobody":"asked"}}] 0] in {400 422}} "a name that it doesn't have"

        # Its own refusals
        assert_eq [_refused $t admin_rpc:refuses] {409 {That one is taken}}
        assert_eq [_refused $t "endpoint:GET:/api/notes/{id}" {{"id":404}}] {404 {No such note}}
        assert_eq [_refused $t "endpoint:GET:/api/notes/{id}" {{"id":410}}] {404 {Nobody has it}}
        set id "endpoint:GET:/api/notes/{id}"
        assert_eq [_refused $t $id {{"id":405}}] {500 {secret path /etc/y (ui/api/admin.lynt:51)}}
        foreach {status answer} [_invoke $t $id {{"id":406}}] break
        assert_eq "$status [dict keys [::lyn::json::unwrap [::lyn::json::jget $answer errors]]]" "422 text"
        assert_eq [_result $t $id {{"id":407}}] "plain words"
        assert_eq "[_refused $t $id {{"id":408}}] [_refused $t $id {{"id":409}}]" "409 {Not now} 410 {HTTP 410}"
        assert_eq [_refused $t admin_rpc:breaks] {500 {secret path /etc/x (ui/api/admin.lynt:26)}} "in development the text helps"
        assert_eq [_refused $t registered:kaputt] {500 kaputt}
        assert_eq [list [_result $t admin_rpc:twice] [_result $t admin_rpc:twice] [lindex [_refused $t admin_rpc:twice] 0]] {again again 429}
        assert_eq [_admin_no $t 403 invoke {{"id":"admin_rpc:boss_only"}}] Forbidden "an ability that Ann doesn't have"
        ::lyn::auth::define_gate boss ::lyntest::_yes
        assert_eq [_result $t admin_rpc:boss_only] done

        ::lyn::env::set_var APP_ENV production
        assert_eq [_refused $t admin_rpc:breaks] {500 {Internal Server Error}} "on a server it is in the log"
        assert_eq [_refused $t $id {{"id":405}}] {500 {Internal Server Error}}
        assert_eq [_refused $t registered:kaputt] {500 {Internal Server Error}}
        assert_eq [_refused $t admin_rpc:refuses] {409 {That one is taken}} "what was meant to be said still is"
        _studio_end $dir
    }

    proc _no_accounts {limit} { error "redis://app:S3cr/et@1@cache:6379 is down" }

    test_case "Console: what goes wrong is shown without the passwords in it" {
        foreach {app t dir} [_admin_app {ui/api/cache.lynt {
namespace eval app::cache {
    variable down "redis://app:S3cr/et@1@cache:6379 is down"
    # @Admin(title: "Down")
    proc is_down {} { variable down; error $down }
    # @Admin(title: "Busy")
    proc is_busy {} { variable down; ::lyn::throw_http 409 $down }
    # @Admin(title: "Wrong")
    proc is_wrong {} { variable down; return -code error -errorcode [list LYN_VALIDATION [list url [list "$down, twice"]]] $down }
    # @Route("GET", "/api/down/{n}")
    # @Admin(title: "Address")
    proc at {n:int} {
        variable down
        switch -- $n {
            1 { error $down }
            2 { is_wrong }
            3 { ::lyn::throw_http 409 $down }
        }
        return [::lyn::http::response_json [::lyn::json::obj error [::lyn::json::jstr $down]] 503]
    }
}
}}] {}
        set shown "redis://$::lyn::mask::text@cache:6379 is down"
        # (an error that nobody meant to be read has its place after it)
        set ends [dict create {admin_rpc:is_down {{}}} " ($dir/ui/api/cache.lynt:5)" {endpoint:GET:/api/down/{n} {{"n":1}}} " ($dir/ui/api/cache.lynt:15)"]
        foreach {id args status} {
            admin_rpc:is_down {{}} 500  admin_rpc:is_busy {{}} 409  admin_rpc:is_wrong {{}} 422
            endpoint:GET:/api/down/{n} {{"n":1}} 500  endpoint:GET:/api/down/{n} {{"n":2}} 422  endpoint:GET:/api/down/{n} {{"n":3}} 409  endpoint:GET:/api/down/{n} {{"n":4}} 503
        } {
            foreach {got answer} [_invoke $t $id $args] break
            set key "$id {$args}"
            assert_eq "$got [::lyn::json::jget_str $answer error]" "$status $shown[expr {$status == 500 ? [dict get $ends $key] : {}}]" "$id $args"
            if {$status == 422} { assert_eq [::lyn::json::unwrap [::lyn::json::jget $answer errors]] [list url [list "$shown, twice"]] "$id: of the field" }
        }
        # The app's own list of accounts can't be read. Whoever wants to sign in still has the form
        ::lyn::auth::configure -accountsLoader ::lyntest::_no_accounts
        assert_eq [_admin_no $t 500 rbac/inspect?userId=1] $shown
        set page [::lyn::testing::get [::lyn::testing::tester_new $app] /_lyn/admin/login]
        assert_eq [dict get $page status] 200
        foreach secret {S3cr cache:6379} { assert_not_contains [body_text $page] $secret }
        assert_contains [body_text $page] {"devAccounts":[]}
        _studio_end $dir
    }

    test_case "Console: what a panel is given and gives back keeps every character" {
        foreach {app t dir} [_admin_app] {}
        foreach v [list "日本 [_emoji] \"quoted\" \\ 'it' </script> <!--" "two\nlines\r\n\ttab" "a\u0000b" "\u2028\u2029" 007 1e3 " spaces " true "\{" "\$x \[exit\]"] {
            _same [_result $t admin_rpc:echo [_json_body v [_js $v]]] $v
            _same [dict get [_result $t registered:say [_json_body words [_js $v]]] said] $v
        }
        # Bytes that aren't UTF-8, in what is sent and in what an endpoint of the app gives back
        variable from_console
        set res [::lyn::testing::request $t POST /_lyn/admin/api/invoke $from_console "\{\"id\":\"admin_rpc:echo\",\"args\":\{\"v\":\"a\xffz\"\}\}"]
        assert_eq "[dict get $res status] [::lyn::json::jget_str [typed_body $res] result]" "200 a\u00ffz"
        foreach {how said} [list json "日本 caf\u00e9" text "日本 caf\u00e9" utf8 "日本 caf\u00e9" latin "caf\u00e9 z"] {
            assert_eq [_result $t "endpoint:GET:/api/admin/says/{how}" "{\"how\":\"$how\"}"] $said $how
        }
        # Ids beyond 2^53, as a number and as a text
        assert_eq [_result $t "endpoint:GET:/api/notes/{id}" {{"id":9007199254740993}}] {id 9007199254740993 full 0}
        assert_eq [_result $t "endpoint:GET:/api/notes/{id}" {{"id":"9007199254740993"}}] {id 9007199254740993 full 0}
        _studio_end $dir
    }

    test_case "Console: a request that isn't one is refused by what is wrong with it" {
        foreach {app t dir} [_admin_app] {}
        foreach action {invoke rbac/roles rbac/groups rbac/permissions} {
            foreach body [list "\{broken" "\[1\]" "\"text\"" 7 null "\{\"a\":1\} x" "\x00" "\xff\xfe"] {
                foreach {got answer} [_admin_send $t $action $body] break
                assert_eq $got 400 "$action [string map [list \x00 NUL] $body]"
                assert_eq [::lyn::json::jget_str $answer error] "Send a JSON object"
            }
            assert_eq [_admin_no $t [expr {$action eq "invoke" ? 400 : 400}] $action " "] [expr {$action eq "invoke" ? "Specify an admin item id" : "Send a JSON object"}]
            foreach {got answer} [_admin_send $t $action "{\"name\":\"[string repeat x 2200000]\"}"] break
            assert_eq $got 413 "$action: too large"
        }
        foreach body {{{}} {{"id":null}} {{"id":""}} {{"id":7}} {{"id":["a"]}}} { assert_eq [_admin_no $t 400 invoke $body] "Specify an admin item id" }
        foreach args {"text" 7 true [1]} { _admin_no $t 422 invoke "{\"id\":\"admin_rpc:echo\",\"args\":[if {$args eq "text"} {set args {"text"}} else {set args}]}" }
        assert_eq [_refused $t admin_rpc:echo {[]}] {422 {V is required}} "no arguments, as PHP writes them"
        foreach id {admin_rpc:nobody rpc:add_note admin_rpc:not_shown endpoint:GET:/nowhere registered: "<b>"} { assert_contains [_admin_no $t 404 invoke [_json_body id [_js $id]]] "Unknown admin action '$id'" }
        assert_eq [_admin_no $t 404 nothing] "Unknown admin API endpoint"
        assert_eq [_admin_no $t 404 "schema/x"] "Unknown admin API endpoint"

        # Methods
        foreach {action method allow} {schema POST GET docs DELETE GET invoke GET POST rbac POST GET rbac/roles GET "POST, DELETE" rbac/inspect POST GET login GET POST logout GET POST dev-login GET POST} {
            set res [::lyn::testing::request $t $method /_lyn/admin/api/$action {X-Lyn-Admin 1}]
            assert_eq "[dict get $res status] [::lyn::http::get_header $res Allow]" "405 $allow" "$method $action"
        }
        foreach at {"" /login} {
            set res [::lyn::testing::request $t POST /_lyn/admin$at]
            assert_eq "[dict get $res status] [::lyn::http::get_header $res Allow]" "405 GET, HEAD" $at
            set res [::lyn::testing::request $t HEAD /_lyn/admin$at]
            assert_eq "[dict get $res status] [dict get $res body]" "200 " "HEAD $at"
        }
        assert_eq [dict get [::lyn::testing::get $t /_lyn/admin/other] status] 404
        assert_eq [dict get [::lyn::testing::get $t /_lyn/administration] status] 404

        # Only the console's own page: its header, from its own site
        foreach {headers text} {
            {} "Missing X-Lyn-Admin header"  {X-Lyn-Admin 0} "Missing X-Lyn-Admin header"  {X-Lyn-Admin 1 Sec-Fetch-Site cross-site} "Cross-site"
            {X-Lyn-Admin 1 Sec-Fetch-Site same-site} "Cross-site"  {X-Lyn-Admin 1 Origin https://evil.test} "Cross-origin"  {X-Lyn-Admin 1 Origin http://127.0.0.1:9999} "Cross-origin"
        } {
            foreach action {schema login invoke rbac} {
                set res [::lyn::testing::request $t [expr {$action in {login invoke} ? "POST" : "GET"}] /_lyn/admin/api/$action $headers]
                assert_eq [dict get $res status] 403 "$action $headers"
                assert_contains [dict get $res body] $text "$action $headers"
            }
        }
        # Every answer, a refusal too, stays out of caches and frames
        foreach uri {/_lyn/admin /_lyn/admin/login /_lyn/admin/api/schema /_lyn/admin/api/nothing} {
            set res [::lyn::testing::get $t $uri]
            foreach {k v} {Cache-Control no-store X-Frame-Options DENY X-Content-Type-Options nosniff Referrer-Policy no-referrer} { assert_eq [::lyn::http::get_header $res $k] $v "$uri $k" }
        }
        _studio_end $dir
    }

    test_case "Console: a double click runs a panel twice or makes one role, never half of one" {
        foreach {app t dir} [_admin_app] {}
        assert_eq "[_result $t admin_rpc:echo {{"v":"a"}}] [_result $t admin_rpc:echo {{"v":"a"}}]" "a a"
        _admin $t rbac/roles {{"name":"Editor"}}
        assert_eq [_admin_no $t 422 rbac/roles {{"name":"Editor"}}] "Role slug 'editor' already exists."
        _admin $t rbac/groups {{"name":"Desk"}}
        assert_eq [_admin_no $t 422 rbac/groups {{"name":"Desk"}}] "User group slug 'desk' already exists."
        # A group with a role that isn't there makes none
        assert_eq [_admin_no $t 422 rbac/groups {{"name":"Half","roleIds":[99],"memberIds":[2]}}] "Role #99 not found."
        assert_eq [llength [dict get [_admin $t rbac] groups]] 1
        _admin $t rbac/permissions {{"key":"a.b"}}
        _admin $t rbac/permissions {{"key":"a.b","label":"Again"}}
        set id [dict get [lindex [dict get [_admin $t rbac] roles] 0] id]
        assert_eq "[dict get [_admin $t rbac/roles "{\"id\":$id}" DELETE] deleted] [dict get [_admin $t rbac/roles "{\"id\":$id}" DELETE] deleted]" "1 0"
        _studio_end $dir
    }

    # ------------------------------------------------------------------ signing in

    test_case "Signing in: with an account of the app that is an administrator's" {
        foreach {app t dir} [_admin_app {} {} ""] {}
        assert_eq [_access $t] "200 401" "the sign-in page, and nothing of the API"
        assert_contains [dict get [::lyn::testing::get $t /_lyn/admin] body] "Tea Shop Admin"
        set res [::lyn::testing::get $t /_lyn/admin {Accept application/json}]
        assert_eq [dict get $res status] 401 "a program gets no page"
        foreach {name password status} {ann@x.io "" 422 "" "open sesame" 422 "  " x 422 ann@x.io wrong 401 nobody@x.io "open sesame" 401 bob@x.io "open sesame" 403 bob@x.io wrong 401} { assert_eq [_login $t $name $password] $status "$name/$password" }
        assert_eq [_access $t] "200 401"
        ::lyn::ratelimit::reset
        foreach body {{{"email":7,"password":"x"}} {{"email":["a"],"password":"x"}} {{"email":"a","password":{"b":1}}}} { _admin_no $t 422 login $body }
        _admin_no $t 400 login "\{broken"
        ::lyn::ratelimit::reset

        foreach {status answer} [_admin_send $t login {{"email":" ANN@x.io ","password":"open sesame"}}] break
        assert_eq "$status [::lyn::json::encode $answer]" {200 {"ok":true,"user":{"id":1,"name":"Ann","email":"ann@x.io","role":"admin"}}}
        assert_eq [dict get [_admin $t schema] user name] Ann
        # Nothing of the row that is nobody's business
        foreach action {schema rbac "rbac/inspect?userId=2"} { foreach secret {hash-2 tok-1 tok-2 password_hash api_token} { assert_not_contains [::lyn::json::encode [lindex [_admin_send $t $action] 1]] $secret $action } }
        assert_eq [::lyn::json::encode [lindex [_admin_send $t logout "{}"] 1]] {{"ok":true}}
        assert_eq [_access $t] "200 401"
        assert_eq [lindex [_admin_send $t login {{"username":"ann@x.io","password":"open sesame"}}] 0] 200 "username, too"
        # Every role that counts, and one that only looks like it
        foreach {role status} {admin 200 super 200 superadmin 200 super_admin 200 owner 200 " Admin " 200 administrator 403 member 403 "" 403} {
            ::lyn::ratelimit::reset
            ::lyn::db::execute {UPDATE users SET role = ? WHERE id = 1} [list $role]
            assert_eq [_login $t ann@x.io] $status "the role '$role'"
        }
        ::lyn::ratelimit::reset
        ::lyn::db::execute {UPDATE users SET role = NULL WHERE id = 1}
        assert_eq [_login $t ann@x.io] 403 "no role"
        _studio_end $dir
    }

    test_case "Signing in: changes the session, so that who knew the old one stays outside" {
        foreach {app t dir} [_admin_app {} {} ""] {}
        ::lyn::testing::get $t /_lyn/admin
        set before [dict get $::lyn::testing::testers $t cookies]
        assert_eq [_login $t ann@x.io] 200
        set after [dict get $::lyn::testing::testers $t cookies]
        assert_true {$before ne $after} "another cookie"
        assert_eq [_access $t] "200 200"
        # The old one, one that was changed, one that never was
        set own [lindex [dict values $after] 0]
        foreach value [list [lindex [dict values $before] 0] "[string range $own 0 end-1][expr {[string index $own end] eq "a" ? "b" : "a"}]" [string repeat a 64] "" "../../x" "\u0000"] {
            dict set ::lyn::testing::testers $t cookies [dict create [lindex [dict keys $after] 0] $value]
            assert_eq [lindex [_admin_send $t schema] 0] 401 "a session '$value'"
        }
        _studio_end $dir
    }

    test_case "Signing in: ends when the account, its password or its role isn't what it was" {
        foreach {change status why} {
            {UPDATE users SET password_hash = 'other' WHERE id = 1} 401 "another password"
            {UPDATE users SET role = 'member' WHERE id = 1} 401 "not an administrator any more"
            {DELETE FROM users WHERE id = 1} 401 "deleted"
            {UPDATE users SET name = 'Anna' WHERE id = 1} 200 "another name"
            {UPDATE users SET role = 'owner' WHERE id = 1} 200 "another role of administrators"
        } {
            foreach {app t dir} [_admin_app] {}
            assert_eq [lindex [_admin_send $t schema] 0] 200
            ::lyn::db::execute $change
            foreach action {schema rbac docs} { assert_eq [lindex [_admin_send $t $action] 0] $status "$why: $action" }
            assert_eq [lindex [_invoke $t admin_rpc:echo {{"v":"a"}}] 0] $status "$why: running a panel"
            if {$status == 401} {
                # (and stays ended when the account is as before)
                ::lyn::db::execute {INSERT OR REPLACE INTO users (id, name, email, role, password_hash) VALUES (1, 'Ann', 'ann@x.io', 'admin', 'x')}
                assert_eq [lindex [_admin_send $t schema] 0] 401 "$why: for good"
            } else { assert_eq [dict get [_admin $t schema] user name] [lindex [::lyn::db::query {SELECT name FROM users WHERE id = 1}] 0 1] $why }
            _studio_end $dir
        }
    }

    test_case "Signing in: a session of long ago is over" {
        foreach {app t dir} [_admin_app] {}
        assert_eq [lindex [_admin_send $t schema] 0] 200
        foreach id [dict keys $::lyn::session::store] { dict set ::lyn::session::store $id _seen [expr {[clock seconds] - 43201}] }
        assert_eq [_access $t] "200 401"
        _studio_end $dir
    }

    proc _with_env {pairs script} {
        foreach {k v} $pairs { ::lyn::env::set_var $k $v }
        set rc [catch {uplevel 1 $script} res opts]
        foreach {k v} $pairs { ::lyn::env::set_var $k "" }
        return -options $opts $res
    }

    test_case "Signing in: with the account of the settings" {
        foreach {app t dir} [_admin_app {} {} ""] {}
        set hash [::lyn::auth::hash "a long password"]
        foreach {settings name password status} [list \
            {LYN_ADMIN_PASSWORD "a long password"} admin "a long password" 200 \
            {LYN_ADMIN_PASSWORD "a long password"} ADMIN "a long password" 200 \
            {LYN_ADMIN_PASSWORD "a long password"} admin "a long passwore" 401 \
            {LYN_ADMIN_PASSWORD "a long password"} ann@x.io "open sesame" 401 \
            {LYN_ADMIN_PASSWORD "a long password" LYN_ADMIN_USER boss} boss "a long password" 200 \
            {LYN_ADMIN_PASSWORD "a long password" LYN_ADMIN_USER boss} admin "a long password" 401 \
            {LYN_ADMIN_PASSWORD "a long password" LYN_ADMIN_EMAIL boss@x.io LYN_ADMIN_USER other} boss@x.io "a long password" 200 \
            [list LYN_ADMIN_PASSWORD_HASH $hash LYN_ADMIN_PASSWORD "another password"] admin "a long password" 200 \
            [list LYN_ADMIN_PASSWORD_HASH $hash LYN_ADMIN_PASSWORD "another password"] admin "another password" 401 \
            {LYN_ADMIN_PASSWORD_HASH "not a hash"} admin "not a hash" 401 \
            {LYN_ADMIN_PASSWORD short} admin short 200 \
            {LYN_ADMIN_PASSWORD short APP_ENV production} admin short 401 \
            {LYN_ADMIN_PASSWORD "a long password" APP_ENV production} admin "a long password" 200] {
            ::lyn::ratelimit::reset
            _with_env $settings { assert_eq [_login $t $name $password] $status "$settings: $name / $password" }
        }
        _with_env {LYN_ADMIN_PASSWORD "a long password"} {
            assert_eq [_login $t admin "a long password"] 200
            set s [_admin $t schema]
            assert_eq "[dict get $s mode] [dict get $s user]" "guarded id env-admin name admin email admin role admin"
            assert_eq [_result $t admin_rpc:echo {{"v":"a"}}] a
            assert_eq [_refused $t admin_rpc:guarded] {401 Unauthenticated} "nobody in the app itself"
            _admin $t rbac
            ::lyn::env::set_var LYN_ADMIN_PASSWORD "changed since then"
            assert_eq [lindex [_admin_send $t schema] 0] 401 "another password ends it"
        }
        assert_eq [lindex [_admin_send $t schema] 0] 401 "and so does no password"
        _studio_end $dir
    }

    proc _own_check {name password req} {
        switch -- "$name/$password" {
            yes/pw { return 1 }
            row/pw { return {id 9 name Zoe email zoe@x.io role helper password_hash secret-hash} }
            no/pw { return 0 }
            breaks/pw { error "the directory doesn't answer" }
        }
        return ""
    }

    test_case "Signing in: with a check of the app's own" {
        foreach {app t dir} [_admin_app {} {authenticate ::lyntest::_own_check} ""] {}
        foreach {name status} {no 401 other 401 breaks 500} { assert_eq [_login $t $name pw] $status $name }
        assert_eq [_access $t] "200 401"
        assert_eq [_login $t yes pw] 200
        assert_eq [dict get [_admin $t schema] user] {id {} name yes email yes role admin}
        foreach {status answer} [_admin_send $t login {{"email":"row","password":"pw"}}] break
        assert_eq "$status [::lyn::json::encode $answer]" {200 {"ok":true,"user":{"id":9,"name":"Zoe","email":"zoe@x.io","role":"helper"}}}
        assert_eq [dict get [_admin $t schema] mode] guarded
        # The developer at this computer reads what an error says, an administrator who is elsewhere what is said on a server
        set id "endpoint:GET:/api/notes/{id}"
        foreach {ip rpc endpoint registered login} {
            127.0.0.1 {secret path /etc/x (ui/api/admin.lynt:26)} {secret path /etc/y (ui/api/admin.lynt:51)} kaputt "the directory doesn't answer"
            192.0.2.7 {Internal Server Error} {Internal Server Error} {Internal Server Error} {Internal Server Error}
        } {
            ::lyn::testing::from_ip $t $ip
            assert_eq [list [_refused $t admin_rpc:breaks] [_refused $t $id {{"id":405}}] [_refused $t registered:kaputt]] [list [list 500 $rpc] [list 500 $endpoint] [list 500 $registered]] $ip
            assert_eq [_admin_no $t 500 login {{"email":"breaks","password":"pw"}}] $login $ip
            assert_eq [_refused $t admin_rpc:refuses] {409 {That one is taken}} "$ip: what is meant to be said"
        }
        # The account of the settings doesn't go past it
        _with_env {LYN_ADMIN_PASSWORD "a long password"} { assert_eq [_login $t admin "a long password"] 401 }
        ::lyn::env::set_var APP_ENV production
        assert_contains [_admin_no $t 500 login {{"email":"breaks","password":"pw"}}] "Internal Server Error"
        _studio_end $dir
    }

    test_case "Signing in: only so many tries, from one address and for one account" {
        foreach {app t dir} [_admin_app {} {} ""] {}
        for {set i 0} {$i < 10} {incr i} { assert_eq [_login $t ann@x.io wrong] 401 "try $i" }
        set res [::lyn::testing::request $t POST /_lyn/admin/api/login {X-Lyn-Admin 1} {{"email":"ann@x.io","password":"open sesame"}}]
        assert_eq [dict get $res status] 429 "the right password, too late"
        assert_true {[::lyn::http::get_header $res Retry-After] in [split "1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40 41 42 43 44 45 46 47 48 49 50 51 52 53 54 55 56 57 58 59 60"]} "when to come back"
        _studio_end $dir

        # Many addresses guess one password between them; who signed in from an address before still gets in from there
        foreach {app t dir} [_admin_app {} {} ""] {}
        ::lyn::env::set_var APP_ENV production
        ::lyn::testing::from_ip $t 198.51.100.7
        assert_eq [_login $t ann@x.io] 200
        for {set i 0} {$i < 20} {incr i} {
            ::lyn::testing::from_ip $t 203.0.113.[expr {$i / 8}]
            assert_eq [_login $t ann@x.io wrong] 401 "try $i"
        }
        ::lyn::testing::from_ip $t 203.0.113.99
        assert_eq [_login $t ANN@x.io] 429 "an address that wasn't here before"
        assert_eq [_login $t bob@x.io] 403 "another account isn't held up"
        ::lyn::testing::from_ip $t 198.51.100.7
        assert_eq [_login $t ann@x.io] 200 "its owner, where she signed in before"
        # One network of IPv6 is one visitor
        ::lyn::ratelimit::reset
        for {set i 0} {$i < 10} {incr i} { ::lyn::testing::from_ip $t 2001:db8:1:2::$i; assert_eq [_login $t x$i wrong] 401 }
        ::lyn::testing::from_ip $t 2001:db8:1:2:ffff::1
        assert_eq [_login $t x wrong] 429
        ::lyn::testing::from_ip $t 2001:db8:1:3::1
        assert_eq [_login $t x wrong] 401
        # Those of IPv4 stay apart when a proxy writes them inside an IPv6 one
        for {set i 0} {$i < 10} {incr i} { ::lyn::testing::from_ip $t ::ffff:203.0.113.5; assert_eq [_login $t x$i wrong] 401 }
        foreach {ip status} {::ffff:203.0.113.6 401 ::ffff:203.0.113.5 429 203.0.113.5 429} {
            ::lyn::testing::from_ip $t $ip
            assert_eq [_login $t x wrong] $status $ip
        }
        _studio_end $dir
    }

    test_case "Signing in: nothing to sign in with" {
        clean_slate
        ::lyn::db::reset
        foreach {app t dir} [_plain_app] {}
        ::lyn::app::enable_admin $app
        # No users, no password: the developer at this computer comes in, and there is nothing to sign in to
        foreach {status answer} [_admin_send $t schema] break
        shape::check schema $answer
        assert_eq "$status [::lyn::json::unwrap [::lyn::json::jget $answer loggedIn]] [::lyn::json::unwrap [::lyn::json::jget $answer loginAvailable]] [::lyn::json::jtype [::lyn::json::jget $answer user]]" "200 0 0 null"
        assert_contains [_admin_no $t 400 login {{"email":"a","password":"b"}}] "No authentication backend configured"
        ::lyn::app::enable_admin $app {requireLogin 1}
        assert_eq [_access $t] "200 401"
        # A table that isn't one of users, and one without what is needed
        ::lyn::db::connect sqlite::memory:
        ::lyn::db::execute {CREATE TABLE users (id INTEGER PRIMARY KEY, nick TEXT)}
        ::lyn::db::execute {INSERT INTO users VALUES (1, 'x')}
        assert_eq [_login $t x x] 401
        # Its name in other letters is still its name
        ::lyn::db::reset
        ::lyn::db::connect sqlite::memory:
        ::lyn::app::enable_admin $app
        ::lyn::db::execute {CREATE TABLE Users (id INTEGER PRIMARY KEY, email TEXT, password TEXT, role TEXT)}
        ::lyn::db::execute {INSERT INTO Users VALUES (1, 'a@x.io', ?, 'admin')} [list [::lyn::auth::hash pin-4711]]
        assert_eq [_access $t] "200 401"
        assert_eq "[_login $t a@x.io wrong] [_login $t a@x.io pin-4711]" "401 200"
        ::lyn::db::reset
    }

    # ------------------------------------------------------------------ rules of the app

    proc _guard_by_header {req} { return [::lyn::http::header $req X-Key ""] }
    proc _guard_breaks {req} { error "no" }

    test_case "Rules: a guard lets in for a clear yes only" {
        foreach {app t dir} [_admin_app {} {guard ::lyntest::_guard_by_header} ""] {}
        variable from_console
        foreach {key status} {1 200 true 200 "" 403 0 403 false 403 yes 403 2 403 "true x" 403} {
            set headers [concat $from_console [list X-Key $key]]
            assert_eq [lindex [_admin_send $t schema "" "" $headers] 0] $status "'$key'"
            assert_eq [dict get [::lyn::testing::get $t /_lyn/admin $headers] status] $status "'$key': the page"
        }
        assert_eq [_admin_no $t 403 schema] Forbidden
        set page [dict get [::lyn::testing::get $t /_lyn/admin] body]
        assert_contains $page "Your request was rejected by the configured admin guard."
        assert_true {![regexp {__[A-Z_]+__} $page]} "everything is filled in"
        ::lyn::app::enable_admin $app {guard ::lyntest::_guard_breaks}
        assert_eq [_access $t] "403 403" "a guard that breaks lets nobody in"
        # Whom the guard lets in may use the console and change roles without an account of the app
        ::lyn::app::enable_admin $app {guard ::lyntest::_yes}
        set s [_admin $t schema]
        assert_eq "[dict get $s mode] [dict get $s loggedIn]" "guarded 0"
        _admin $t rbac
        foreach it [dict get $s items] { assert_eq [dict get $it ability] "" "what needs an ability isn't shown to nobody" }
        assert_eq [_admin_no $t 403 invoke {{"id":"admin_rpc:boss_only"}}] Forbidden
        _studio_end $dir
    }
    test_case "Rules: an ability of the app, for accounts of the app" {
        foreach {app t dir} [_admin_app {} {ability office} ""] {}
        assert_eq [_access $t] "200 401"
        assert_eq [_login $t ann@x.io] 403 "nobody has it yet"
        ::lyn::auth::define_gate office {apply {{u args} { return [expr {[dict get $u id] == 2}] }}}
        assert_contains [_admin_no $t 403 login {{"email":"ann@x.io","password":"open sesame"}}] "'office'"
        assert_eq [_login $t bob@x.io] 200 "whatever his role is"
        assert_eq [_access $t] "200 200"
        # Who is signed in to the app needs no second sign-in
        ::lyn::testing::request $t POST /_lyn/admin/api/logout {X-Lyn-Admin 1}
        ::lyn::testing::acting_as $t {id 2 email bob@x.io role member}
        assert_eq [_access $t] "200 200"
        # The console tells who isn't allowed
        ::lyn::testing::acting_as $t {id 1 email ann@x.io role admin}
        assert_eq [_access $t] "403 403"
        assert_contains [dict get [::lyn::testing::get $t /_lyn/admin] body] "lacks the required &#39;office&#39; permission"
        # An account that was deleted while it was signed in
        ::lyn::testing::guest $t
        assert_eq "[_login $t bob@x.io] [_access $t]" "200 200 200"
        ::lyn::db::execute {DELETE FROM users WHERE id = 2}
        assert_eq [_access $t] "200 401"
        ::lyn::app::enable_admin $app {ability office builtInLogin 0}
        set res [::lyn::testing::get $t /_lyn/admin]
        assert_eq "[dict get $res status] [::lyn::http::get_header $res Location]" "302 [::lyn::auth::login_redirect]" "the app's own sign-in page"
        assert_eq [lindex [_admin_send $t schema] 0] 401
        _studio_end $dir
    }

    test_case "Rules: a role that the app gave at the sign-in stays when the accounts have no column for it" {
        foreach {app t dir} [_admin_app {ui/api/enter.lynt {
# @Route("GET", "/enter")
proc enter {} {
    ::lyn::auth::login {id 2 email bob@x.io role manager}
    return [jbool 1]
}
}} {} ""] {}
        ::lyn::auth::define_gate office {apply {{u args} { return [expr {[dict exists $u role] && [dict get $u role] eq "manager"}] }}}
        ::lyn::app::enable_admin $app {ability office}
        assert_eq [dict get [::lyn::testing::get $t /enter] status] 200
        assert_eq [_access $t] "403 403" "with the column, the table says it"
        ::lyn::db::execute {ALTER TABLE users DROP COLUMN role}
        assert_eq [_access $t] "200 200" "without it, the session does"
        ::lyn::db::execute {DELETE FROM users WHERE id = 2}
        assert_eq [_access $t] "200 401" "for as long as the account is there"
        _studio_end $dir
    }

    test_case "Rules: the gate named admin says who is an administrator" {
        foreach {app t dir} [_admin_app {} {} ""] {}
        ::lyn::auth::define_gate admin {apply {{u args} { return [expr {[dict get $u email] eq "bob@x.io"}] }}}
        assert_eq "[_login $t ann@x.io] [_login $t bob@x.io]" "403 200" "it goes before the role"
        ::lyn::auth::define_gate admin {apply {{u args} { return 0 }}}
        assert_eq [lindex [_admin_send $t schema] 0] 401
        # A role that may do everything is one, too
        set role [::lyn::permissions::create_role Everything "" "" *]
        ::lyn::permissions::assign_role_to_user 2 [dict get $role id]
        assert_eq [_login $t bob@x.io] 200
        _studio_end $dir
    }

    test_case "Rules: on a server nobody is the developer" {
        foreach {app t dir} [_admin_app {} {} ""] {}
        ::lyn::env::set_var APP_ENV production
        ::lyn::app::enable_admin $app
        assert_eq [_access $t] "200 401"
        # Somebody who is signed in to the app isn't signed in here, whatever the role is
        foreach role {member admin} {
            ::lyn::testing::acting_as $t [dict create id 1 email ann@x.io role $role]
            assert_eq [_access $t] "200 401" $role
            assert_eq [lindex [_admin_send $t rbac/roles {{"name":"boss","permissions":["*"]}}] 0] 401 $role
        }
        ::lyn::testing::guest $t
        assert_not_contains [dict get [::lyn::testing::get $t /_lyn/admin/login] body] ann@x.io
        assert_eq [_admin_no $t 403 dev-login {{"id":"1"}}] "Quick admin picker is only available on localhost in development"
        assert_eq "[_login $t bob@x.io] [_login $t ann@x.io] [_access $t]" "403 200 200 200"
        assert_eq [dict get [_admin $t schema] mode] guarded
        # Any name, unless there is a list of them
        variable from_console
        set headers [concat $from_console {Host shop.example Origin https://shop.example}]
        assert_eq [lindex [_admin_send $t schema "" "" $headers] 0] 200
        _with_env {LYN_ADMIN_HOSTS "admin.example, *.x"} {
            assert_eq [lindex [_admin_send $t schema "" "" $headers] 0] 403
            assert_eq [lindex [_admin_send $t schema "" "" [concat $from_console {Host admin.example:443 Origin https://admin.example:443}]] 0] 200
        }
        # Without a sign-in there must be a rule
        assert_throws { ::lyn::app::enable_admin $app {requireLogin 0} } "can't be enabled in production"
        ::lyn::app::enable_admin $app {requireLogin 0 guard ::lyntest::_yes}
        _studio_end $dir
    }

    # ------------------------------------------------------------------ roles, groups and permissions

    test_case "Access control: a permission says where the app asks for it" {
        foreach {app t dir} [_admin_app] {}
        ::lyn::permissions::define desk.count "Count" "Desk work" "How many"
        _admin $t rbac/permissions {{"key":"Desk.Burn","label":"Burn \"it\" 日本","category":"","description":"x"}}
        set all [dict create]
        foreach p [dict get [_admin $t rbac] permissions] { dict set all [dict get $p key] $p }
        foreach {key kind tag component} {
            desk.open component_attr "# @Permission" Desk  desk.see component_attr "# @Permission" Desk  desk.close jsx_tag "<button permission>" Desk
            desk.card jsx_component "<Card permission>" Desk  desk.flow jsx_flow can() Desk  desk.count component_body ::lyn::permissions::allowed Desk
            orders.edit jsx_tag "<p permission>" Office
        } {
            set s [lindex [dict get $all $key sources] 0]
            assert_eq [list [dict get $s kind] [dict get $s tag] [dict get $s component]] [list $kind $tag $component] $key
            set file [expr {$key eq "orders.edit" ? "office" : "desk"}]
            assert_eq [dict get $s file] ui/pages/$file.lynt $key
            assert_contains [lindex [split [get_file $dir/ui/pages/$file.lynt] \n] [expr {[dict get $s line] - 1}]] $key "$key: its line"
            assert_eq [dict get $all $key isCustom] 0
        }
        set count [dict get $all desk.count]
        assert_eq "[dict get $count label] [dict get $count category] [dict get $count description] [dict get [lindex [dict get $count sources] 1] kind]" "Count Desk work How many defined"
        set burn [dict get $all desk.burn]
        assert_eq "[dict get $burn label] [dict get $burn category] [dict get $burn isCustom] [dict get $burn sources]" "Burn \"it\" 日本 Desk 1 {kind custom tag {Admin Custom}}"
        assert_eq "[dict get $all desk.close label] [dict get $all desk.close category]" "Desk — Close Desk"
        # A gate of the app isn't a permission
        ::lyn::auth::define_gate desk.flow ::lyntest::_yes
        assert_true {![string match *desk.flow* [_admin $t rbac]]}
        # One that somebody made is taken from every role; one that the app asks for can't be deleted
        set id [dict get [_admin $t rbac/roles {{"name":"R","permissions":["desk.burn","desk.see"]}}] role id]
        assert_eq [dict get [_admin $t rbac/permissions {{"key":"desk.burn"}} DELETE] deleted] 1
        assert_eq [dict get [::lyn::permissions::role $id] permissions] desk.see
        assert_eq [dict get [_admin $t rbac/permissions?key=desk.burn "" DELETE] deleted] 0
        assert_eq [_admin_no $t 400 rbac/permissions "" DELETE] "Permission key is required"
        _studio_end $dir
    }

    test_case "Access control: roles and groups, and what somebody may do and why" {
        foreach {app t dir} [_admin_app] {}
        set role [dict get [_admin $t rbac/roles {{"name":" Editor ","description":"Edits","permissions":["Desk.*","desk.see","desk.see"]}}] role]
        set id [dict get $role id]
        assert_eq [dict remove $role id] {slug editor name Editor description Edits isSystem 0 permissions {desk.* desk.see} permissionCount 2 groupIds {} groupCount 0}
        set all [dict get [_admin $t rbac/roles {{"name":"Boss","slug":"The Boss","permissions":["*"]}}] role]
        assert_eq [dict get $all slug] the_boss
        set group [dict get [_admin $t rbac/groups "{\"name\":\"Desk\",\"description\":\"Front\",\"roleIds\":\[$id,$id\],\"memberIds\":\[\"2\",2,\"u-7\"\]}"] group]
        set gid [dict get $group id]
        assert_eq [dict remove $group id] [list slug desk name Desk description Front roleIds $id roles [list [list id $id slug editor name Editor permissionCount 2]] memberIds {2 u-7} memberCount 2 effectivePermissions {desk.* desk.see}]
        set r [_admin $t rbac]
        assert_eq "[dict get $r dbAvailable] [llength [dict get $r users]] [dict get [lindex [dict get $r users] 0] id]" "1 2 1"
        foreach x [dict get $r roles] { if {[dict get $x id] == $id} { assert_eq "[dict get $x groupIds] [dict get $x groupCount]" "$gid 1" } }

        set who [_admin $t "rbac/inspect?userId=2&check=desk.close"]
        assert_eq [dict get $who user] {id 2 name Bob email bob@x.io role member}
        assert_eq [dict get $who groups] [list [list id $gid slug desk name Desk]]
        assert_eq [dict get $who roles] [list [list id $id slug editor name Editor sources {{group: Desk}} permissions {desk.* desk.see}]]
        assert_eq "[dict get $who permissions] [dict get $who check]" "desk.* desk.see key desk.close allowed 1"
        assert_eq [dict get [_admin $t "rbac/inspect?userId=2&check=other.x"] check allowed] 0
        ::lyn::permissions::assign_role_to_user 2 $id
        ::lyn::permissions::create_role Member "" "" {member.only}
        set who [_admin $t rbac/inspect?userId=2]
        assert_true {![dict exists $who check]}
        assert_eq [dict get [lindex [dict get $who roles] 0] sources] {{group: Desk} {direct assignment}}
        assert_eq [dict get [lindex [dict get $who roles] 1] sources] {{user.role (member)}} "the role that its account names"

        # Nobody has that id, or it isn't one
        foreach uid [list 3 u-7 9007199254740993 %F0%9F%8D%B5 %27%20OR%201=1 "2%00"] { assert_contains [_admin_no $t 404 "rbac/inspect?userId=$uid"] "No user has the id" $uid }
        foreach q {"" ?userId= ?userId=%20 ?check=a} { assert_eq [_admin_no $t 400 rbac/inspect$q] "Specify userId" }

        # Changed: the slug stays when none is given, members that aren't sent are gone
        set role [dict get [_admin $t rbac/roles "{\"id\":$id,\"name\":\"Writer\",\"permissions\":\[\]}"] role]
        assert_eq "[dict get $role slug] [dict get $role name] [dict get $role permissionCount] [dict get $role groupCount]" "editor Writer 0 1"
        assert_eq [dict get [_admin $t rbac/roles "{\"id\":\"$id\",\"name\":\"Writer\",\"slug\":\"writer\"}"] role slug] writer "an id as a text"
        assert_contains [_admin_no $t 422 rbac/roles "{\"id\":$id,\"name\":\"Writer\",\"slug\":\"the_boss\"}"] "already exists"
        assert_eq [_admin_no $t 422 rbac/roles {{"id":99,"name":"X"}}] "Role #99 not found."
        assert_eq [_admin_no $t 422 rbac/groups {{"id":99,"name":"X"}}] "User group #99 not found."
        set group [dict get [_admin $t rbac/groups "{\"id\":$gid,\"name\":\"Office\",\"roleIds\":\[[dict get $all id]\]}"] group]
        assert_eq "[dict get $group slug] [dict get $group memberCount] [dict get $group effectivePermissions]" "desk 0 *"

        # Deleted, by the body or the query; one that isn't there says so
        assert_eq [dict get [_admin $t rbac/roles?id=$id "" DELETE] deleted] 1
        assert_eq [dict get [_admin $t rbac/roles?id=$id "" DELETE] deleted] 0
        assert_eq [dict get [_admin $t rbac/groups "{\"id\":$gid}" DELETE] deleted] 1
        assert_eq [dict get [_admin $t rbac/groups {{"id":9999999999999}} DELETE] deleted] 0
        assert_eq "[_admin_no $t 400 rbac/roles "" DELETE] [_admin_no $t 400 rbac/groups "{}" DELETE]" "Role id is required User group id is required"
        assert_eq [llength [dict get [_admin $t rbac] groups]] 0

        # SQLite takes "7.0" for 7 where it compares it with a number
        set id [dict get [::lyn::permissions::create_role Kept] id]
        set gid [dict get [::lyn::permissions::create_group Kept "" "" [list $id] 2] id]
        foreach odd {%s.0 %se0 "%s " +%s 0%s} {
            set n [format $odd $id]
            assert_eq "[::lyn::permissions::delete_role $n] [::lyn::permissions::delete_group [format $odd $gid]] [::lyn::permissions::role $n] [::lyn::permissions::group [format $odd $gid]]" "0 0  " $odd
        }
        assert_eq "[dict get [::lyn::permissions::role $id] name] [dict get [::lyn::permissions::group $gid] roleIds]" "Kept $id"
        # An id that no role has gives nobody the role that gets it later
        set next [expr {$id + 1}]
        assert_throws { ::lyn::permissions::assign_role_to_user 1 $next } "Role #$next not found."
        assert_throws { ::lyn::permissions::assign_role_to_user 1 [::lyn::permissions::role $id] } "given by its id"
        assert_eq [dict get [::lyn::permissions::create_role Next "" "" {everything.*}] id] $next
        assert_eq [dict get [_admin $t "rbac/inspect?userId=1&check=everything.now"] check allowed] 0
        _studio_end $dir
    }

    test_case "Access control: names with anything in them, and fields of another type" {
        foreach {app t dir} [_admin_app] {}
        foreach name [list "日本 [_emoji]" "\"quoted\" 'it'" "</script><b>" "two\nlines" "a\u0000b" "'; DROP TABLE users; --" 007 null "\\" [string repeat x 5000]] {
            foreach {action kind} {rbac/roles role rbac/groups group} {
                set x [dict get [_admin $t $action [_json_body name [_js $name] description [_js $name]]] $kind]
                _same "[dict get $x name]|[dict get $x description]" "$name|$name" $kind
                assert_true {[regexp {^[a-z0-9_]+$} [dict get $x slug]]} "an address of plain letters: [dict get $x slug]"
                foreach other [dict get [_admin $t rbac] ${kind}s] { if {[dict get $other id] eq [dict get $x id]} { _same [dict get $other name] $name } }
                assert_eq [dict get [_admin $t $action [_json_body id [::lyn::json::jint [dict get $x id]]] DELETE] deleted] 1
            }
        }
        foreach {action body} {
            rbac/roles {{}}  rbac/roles {{"name":null}}  rbac/roles {{"name":"  "}}  rbac/roles {{"name":7}}  rbac/roles {{"name":["a"]}}  rbac/roles {{"name":"a","slug":7}}
            rbac/roles {{"name":"a","description":{}}}  rbac/roles {{"name":"a","permissions":"desk.see"}}  rbac/roles {{"name":"a","permissions":[7]}}  rbac/roles {{"name":"a","permissions":{"a":1}}}
            rbac/roles {{"name":"a","permissions":["two words"]}}  rbac/roles {{"name":"a","permissions":[""]}}  rbac/roles {{"id":"x","name":"a"}}  rbac/roles {{"id":-1,"name":"a"}}
            rbac/roles {{"id":1.5,"name":"a"}}  rbac/roles {{"id":[1],"name":"a"}}  rbac/roles {{"id":99999999999999999999,"name":"a"}}
            rbac/groups {{}}  rbac/groups {{"name":7}}  rbac/groups {{"name":"a","roleIds":1}}  rbac/groups {{"name":"a","roleIds":["x"]}}  rbac/groups {{"name":"a","roleIds":[null]}}
            rbac/groups {{"name":"a","memberIds":"2"}}  rbac/groups {{"name":"a","memberIds":[{"id":2}]}}
            rbac/permissions {{}}  rbac/permissions {{"key":""}}  rbac/permissions {{"key":7}}  rbac/permissions {{"key":"two words"}}  rbac/permissions {{"key":"日本"}}  rbac/permissions {{"key":".x"}}
            rbac/permissions {{"key":"a.b","label":7}}
        } { _admin_no $t 422 $action $body }
        _admin_no $t 422 rbac/permissions [_json_body key [_js [string repeat a 200]]]
        assert_eq [dict get [_admin $t rbac/roles {{"id":"x"}} DELETE] deleted] 0 "an id that nobody has"
        set r [_admin $t rbac]
        assert_eq "[dict get $r roles] [dict get $r groups]" " " "none of them made anything"
        _studio_end $dir
    }

    test_case "Access control: 201 accounts and more, and ids that aren't numbers" {
        foreach {app t dir} [_admin_app] {}
        ::lyn::db::transaction { for {set i 3} {$i <= 260} {incr i} { ::lyn::db::execute {INSERT INTO users (id, name, email) VALUES (?, ?, ?)} [list $i "N$i" ""] } }
        ::lyn::db::execute {INSERT INTO users (id, name, email) VALUES (9007199254740993, NULL, NULL)}
        assert_eq [llength [dict get [_admin $t rbac] users]] 200
        # A group keeps members that aren't among those
        set g [dict get [_admin $t rbac/groups {{"name":"Big","memberIds":[9007199254740993,"259","00259"," 260 ",""]}}] group]
        assert_eq [dict get $g memberIds] {9007199254740993 259 00259 260}
        foreach only {007 1e3 0x10} { assert_eq [dict get [_admin $t rbac/groups [_json_body name [_js Only$only] memberIds [::lyn::json::jarr [list [_js $only]]]]] group memberIds] $only }
        assert_eq [dict get [_admin $t rbac/inspect?userId=9007199254740993] user id] 9007199254740993
        _studio_end $dir

        # Texts as ids
        foreach {app t dir} [_admin_app [list database/migrations/001_users.sql "-- UP\nCREATE TABLE users (id TEXT PRIMARY KEY, name TEXT, email TEXT, role TEXT, password_hash TEXT);\nINSERT INTO users VALUES ('u-ann', 'Ann', 'ann@x.io', 'admin', 'h'), ('0123', 'Zed', 'zed@x.io', 'member', 'h');\n-- DOWN\nDROP TABLE users;\n"]] {}
        assert_eq [::lyn::json::encode [::lyn::json::jget [lindex [_admin_send $t "rbac/inspect?userId=0123"] 1] user]] {{"id":"0123","name":"Zed","email":"zed@x.io","role":"member"}}
        _admin_no $t 404 rbac/inspect?userId=123
        assert_eq [dict get [_admin $t schema] user id] u-ann
        _studio_end $dir
    }

    test_case "Access control: only for administrators, and nobody gives more than they have" {
        foreach {app t dir} [_admin_app {} {ability office} ""] {}
        ::lyn::auth::define_gate office ::lyntest::_yes
        assert_eq [_login $t bob@x.io] 200
        assert_eq [lindex [_admin_send $t schema] 0] 200
        foreach action {rbac rbac/inspect?userId=1} { assert_contains [_admin_no $t 403 $action] "administrators" }
        foreach action {rbac/roles rbac/groups rbac/permissions} { foreach method {POST DELETE} { _admin_no $t 403 $action {{"name":"x","key":"a.b","id":1,"permissions":["*"]}} $method } }
        # With admin.rbac: what he holds himself, no more
        set mine [::lyn::permissions::create_role Lead "" "" {admin.rbac desk.*}]
        set strong [::lyn::permissions::create_role Strong "" "" {orders.*}]
        set team [::lyn::permissions::create_group Team "" "" [list [dict get $strong id]] {1}]
        ::lyn::permissions::assign_role_to_user 2 [dict get $mine id]
        _admin $t rbac
        set ok [dict get [_admin $t rbac/roles {{"name":"Desk","permissions":["desk.see","desk.*"]}}] role]
        foreach {action method body} [list \
            rbac/roles POST {{"name":"All","permissions":["*"]}} \
            rbac/roles POST {{"name":"Orders","permissions":["orders.see"]}} \
            rbac/roles POST "{\"id\":[dict get $strong id],\"name\":\"Strong\",\"permissions\":\[\]}" \
            rbac/roles DELETE "{\"id\":[dict get $strong id]}" \
            rbac/groups POST "{\"name\":\"Mine\",\"roleIds\":\[[dict get $strong id]\],\"memberIds\":\[2\]}" \
            rbac/groups POST "{\"id\":[dict get $team id],\"name\":\"Team\",\"memberIds\":\[2\]}" \
            rbac/groups DELETE "{\"id\":[dict get $team id]}" \
            rbac/permissions POST {{"key":"orders.see"}} \
            rbac/permissions DELETE {{"key":"orders.see"}}] {
            assert_true {[regexp {'(\*|orders\.\*|orders\.see)' permission} [_admin_no $t 403 $action $body $method]]} "$method $action $body"
        }
        assert_eq "[dict get [::lyn::permissions::role [dict get $strong id]] permissions] [dict get [::lyn::permissions::group [dict get $team id]] memberIds]" "orders.* 1"
        _admin $t rbac/groups "{\"name\":\"Fine\",\"roleIds\":\[[dict get $ok id]\],\"memberIds\":\[1\]}"
        assert_eq [dict get [_admin $t rbac/roles "{\"id\":[dict get $ok id]}" DELETE] deleted] 1
        _studio_end $dir
    }

    test_case "Access control: without a database it can be read, and says what a change needs" {
        clean_slate
        ::lyn::db::reset
        foreach {app t dir} [make_app {ui/pages/index.lynt {proc Home {} { return (<p permission="notes.edit">x</p>) }}}] {}
        ::lyn::app::enable_admin $app
        set role [::lyn::permissions::create_role Editor "" "" {notes.*}]
        ::lyn::permissions::create_group Desk "" "" [list [dict get $role id]] {7}
        set r [_admin $t rbac]
        assert_eq "[dict get $r dbAvailable] [dict get $r users] [llength [dict get $r roles]] [llength [dict get $r groups]] [dict get [lindex [dict get $r permissions] 0] key]" "0  1 1 notes.edit"
        assert_eq [dict get [_admin $t "rbac/inspect?userId=7&check=notes.edit"] check allowed] 1 "somebody of a group, without a table of users"
        _admin_no $t 404 rbac/inspect?userId=8
        foreach action {rbac/roles rbac/groups rbac/permissions} { foreach method {POST DELETE} { assert_eq [_admin_no $t 400 $action {{"name":"x","key":"a.b","id":1}} $method] "Connect a database to change roles, groups and permissions" } }
        # Tcl code may still do all of it, for as long as the program runs
        set id [dict get $role id]
        assert_eq [dict get [::lyn::permissions::update_role $id Writer "Writes" {notes.see NOTES.see " "}] permissions] notes.see
        assert_eq [dict get [::lyn::permissions::update_role $id Writer "" {} writer] slug] writer
        assert_throws { ::lyn::permissions::update_role 99 X } "Role #99 not found."
        assert_throws { ::lyn::permissions::create_role Writer } "already exists"
        set gid [dict get [lindex [::lyn::permissions::all_groups] 0] id]
        assert_eq [dict get [::lyn::permissions::update_group $gid Office "" [list $id $id] {7 " 8 " 7} office] memberIds] {7 8}
        assert_throws { ::lyn::permissions::update_group 99 X } "User group #99 not found."
        assert_throws { ::lyn::permissions::update_group $gid X "" {99} } "Role #99 not found."
        ::lyn::permissions::define a.b
        assert_eq "[::lyn::permissions::delete_custom a.b] [::lyn::permissions::delete_custom a.b]" "1 0"
        assert_eq "[::lyn::permissions::delete_group $gid] [::lyn::permissions::delete_group $gid] [::lyn::permissions::delete_role $id] [::lyn::permissions::delete_role $id]" "1 0 1 0"
        # A database that can only be read: looking makes no tables
        set dir [make_temp_dir readonly]
        sqlite3 raw $dir/ro.sqlite
        raw eval {CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT, email TEXT, role TEXT)}
        raw close
        file attributes $dir/ro.sqlite -permissions 00444
        ::lyn::permissions::reset
        ::lyn::db::connect "sqlite:$dir/ro.sqlite"
        ::lyn::app::enable_admin $app {requireLogin 0}
        assert_eq [dict get [_admin $t rbac] roles] ""
        set text [_admin_no $t 500 rbac/roles {{"name":"x"}}]
        assert_contains $text readonly
        ::lyn::db::reset
        file delete -force $dir
    }

    test_case "The page of the Docs tab has its nine sections, for whoever is in" {
        foreach {app t dir} [_admin_app {} {} ""] {}
        assert_eq [lindex [_admin_send $t docs] 0] 401
        _login $t ann@x.io
        set got [list]
        foreach s [dict get [::lyn::json::unwrap [lindex [_admin_send $t docs] 1]] sections] { lappend got [dict get $s id] }
        assert_eq $got {quickstart discovery attributes groups types fields csv rbac security}
        _studio_end $dir
    }

    test_case "Hot reloading: the page finds the message on the error page, with its file and line" {
        set js [get_file [file join [::lyn::root_dir] runtime hmr.js]]
        assert_true {[regexp {title !== '([^']+)'} $js -> title]} "the title that hmr.js looks for"
        set body [dict get [::lyn::dev::render_error_page "ui/a.lynt:3:1: <Oops>" [::lyn::http::request_new GET /] {}] body]
        assert_contains $body "<title>$title</title>"
        assert_contains $body "<pre>ui/a.lynt:3:1: &lt;Oops&gt;</pre>"
        # (not the whole of a very long one)
        regexp {<pre>(.*)</pre>} [dict get [::lyn::dev::render_error_page [string repeat x 100000] [::lyn::http::request_new GET /] {}] body] -> long
        assert_eq [string length $long] 65537
    }
}
