# tests/test_ui.tcl — The pages of Studio and the Admin Console: the same files as in lyn-php, what fills them in, and the Tcl they
# show. The pages also run here, in Node.js, against an app that serves them.

source [file join $_tests_dir contract.tcl]

namespace eval ::lyntest {
    # SHA-256 of the files that every Lyn framework serves, as in HASHES of lyn-php's tests/SharedUiTest.php. They are changed there
    # and copied here: resources/ui/<file> is src/Dev/ui/<file> of lyn-php
    variable shared_hashes {
        studio.html 1af507295f019ce5d2013dccbcea52c4df0565350ab44c1b7bfd67b395355c7c
        studio-graph.js 7fa92d536a4584e9d39c6a51505d993c2cf44e47338fc7f1133c532c4e035125
        admin.html f9b534977f4673dbffa9e72bfd425f4fba7b3fb0e84acf7d586c30bf368269ec
        admin-login.html 5220f7b6c6574481085bf999c6433bf12d7172de22af5c00d9eecd8f4c4ddc14
        admin-forbidden.html 0bed1b8ecdfe8ff33415ce8d042afc007ca486075eadeed1a5bd02b8ab32e16a
    }
    proc _shared {name} { return [::lyn::portinfo::_bytes ui $name] }

    test_case "The shared pages are lyn-php's, byte for byte" {
        variable shared_hashes
        assert_eq [lsort [glob -tails -directory [file join [::lyn::root_dir] resources ui] *]] [lsort [dict keys $shared_hashes]]
        dict for {name hash} $shared_hashes {
            assert_eq [::lyn::crypto::sha256_hex_bin [_shared $name]] $hash $name
            assert_true {[string first "\r" [_shared $name]] < 0} "$name has LF line ends"
        }
    }

    # A page as it should be served: its placeholders filled in once, whatever the values say
    proc _filled {name values} {
        set text [_shared $name]
        set out ""
        while {[regexp -indices {__(?:STUDIO_GRAPH_JS|BASE_JSON|ADMIN_TITLE|ADMIN_PREFIX|LOGIN_JSON|REASON)__} $text at]} {
            foreach {from to} $at {}
            append out [string range $text 0 [expr {$from - 1}]]
            set name [string range $text $from $to]
            append out [if {$name eq "__STUDIO_GRAPH_JS__"} {_shared studio-graph.js} else {::lyn::util::utf8 [dict get $values $name]}]
            set text [string range $text [expr {$to + 1}] end]
        }
        return $out$text
    }

    test_case "The pages are served as they are, with the placeholders filled in" {
        lassign [_studio_app {lyn.json {{"name": "Caf\u00e9 & <Tea> \"__BASE_JSON__\" 'x' </script>", "bootstrap": "app/boot.tcl", "database": "database/app.sqlite"}}}] app t dir
        set title "Caf\u00e9 &amp; &lt;Tea&gt; &quot;__BASE_JSON__&quot; &#39;x&#39; &lt;/script&gt; Admin"
        foreach {path file more} {/_lyn/studio studio.html {} /_lyn/studio/ studio.html {}} {
            set res [ask $app GET $path]
            assert_true {[dict get $res body] eq [_filled $file {}]} $path
        }
        set values [dict create __ADMIN_TITLE__ $title __ADMIN_PREFIX__ /_lyn/admin __BASE_JSON__ {"/_lyn/admin"}]
        set accounts {{"studioUrl":"/_lyn/studio","devAccounts":[{"id":"1","name":"Ann","email":"ann@x.io","role":"admin"}]}}
        foreach {path file more} [list /_lyn/admin admin-login.html [list __LOGIN_JSON__ [::lyn::json::encode_script [::lyn::json::parse $accounts]]] \
            /_lyn/admin/login admin-login.html [list __LOGIN_JSON__ [::lyn::json::encode_script [::lyn::json::parse $accounts]]]] {
            set res [ask $app GET $path]
            assert_true {[dict get $res body] eq [_filled $file [dict merge $values $more]]} $path
            assert_eq [::lyn::http::get_header $res Content-Type] "text/html; charset=utf-8"
            assert_eq "[::lyn::http::get_header $res Cache-Control] [::lyn::http::get_header $res X-Frame-Options]" "no-store DENY"
            set head [ask $app HEAD $path]
            assert_eq "[dict get $head status] [dict get $head body]" "200 "
        }
        # The console itself, at another address, and the page for whoever may not in
        ::lyn::app::enable_admin $app {guard ::lyntest::_guard prefix "internal/a&b/" title "__REASON__ & co"}
        proc ::lyntest::_guard {req} { return [expr {[dict get $req peerAddr] eq "127.0.0.1"}] }
        set values [dict create __ADMIN_TITLE__ "__REASON__ &amp; co" __ADMIN_PREFIX__ /internal/a&amp\;b __BASE_JSON__ {"/internal/a\u0026b"} __REASON__ "Your request was rejected by the configured admin guard."]
        assert_true {[dict get [ask $app GET /internal/a&b] body] eq [_filled admin.html $values]}
        set res [ask $app GET /internal/a&b {} "" 10.0.0.9]
        assert_eq [dict get $res status] 403
        assert_true {[dict get $res body] eq [_filled admin-forbidden.html $values]}
        _studio_end $dir
    }

    test_case "Names of accounts with anything in them leave the sign-in page working" {
        lassign [_studio_app] app t dir
        ::lyn::db::execute {UPDATE users SET name = ?, email = CAST(x'fffe41' AS TEXT) WHERE id = 1} [list "</script><script>alert(1)</script> \u2028 [_emoji] '\" __BASE_JSON__\x01"]
        set body [encoding convertfrom utf-8 [dict get [ask $app GET /_lyn/admin/login] body]]
        assert_true {[regexp {const LOGIN = ([^\n]*);\n} $body -> json]} "the placeholder is filled in"
        assert_true {![regexp {[<>&'\u2028]} $json]} $json
        set account [lindex [dict get [::lyn::json::parse_plain $json] devAccounts] 0]
        assert_contains [dict get $account name] "</script><script>alert(1)</script>"
        assert_contains [dict get $account email] A
        _studio_end $dir
    }

    # What is written between <script> and </script>
    proc _scripts {html} {
        set out [list]
        foreach {_ code} [regexp -all -inline {(?s)<script>(.*?)</script>} $html] { lappend out $code }
        return $out
    }

    test_case "The scripts of the pages can be read by a browser" {
        lassign [_studio_app] app t dir
        set pages [list studio [ask $app GET /_lyn/studio] login [ask $app GET /_lyn/admin]]
        ::lyn::app::enable_admin $app {guard ::lyntest::_guard}
        lappend pages admin [ask $app GET /_lyn/admin] forbidden [ask $app GET /_lyn/admin {} "" 10.0.0.9]
        foreach {name res} $pages {
            set scripts [_scripts [encoding convertfrom utf-8 [dict get $res body]]]
            assert_true {[llength $scripts] >= 1} "$name has a script"
            set n 0
            foreach code $scripts { exec node --check [put_file $dir script-$name-[incr n].js $code] }
        }
        _studio_end $dir
    }

    test_case "Every text that the pages ask for is there, in Tcl, and nothing of PHP" {
        foreach {file texts} [list studio.html [::lyn::portinfo::studio_text] admin.html [::lyn::portinfo::admin_text]] {
            set asked [list]
            foreach {_ key} [regexp -all -inline {\mT\('([A-Za-z]+)'} [_shared $file]] { lappend asked $key }
            # (for features that Lyn Tcl doesn't have)
            foreach key {workflowsEmpty tracesEmpty} { set asked [lsearch -all -inline -exact -not $asked $key] }
            assert_eq [lsort [dict keys $texts]] [lsort -unique $asked] $file
            dict for {key text} $texts {
                assert_true {[string trim $text] ne ""} $key
                assert_true {![regexp {PHP|php|#\[|\$app->|Lyn\\} $text]} "$key: $text"
            }
        }
        set f [::lyn::json::unwrap [::lyn::portinfo::framework]]
        assert_eq "[dict get $f name] [dict get $f id] [dict get $f lang] [dict get $f fileExt] [dict get $f runtime]" "Lyn Tcl lyn-tcl tcl .lynt Tcl"
        assert_eq "[dict get $f version] [dict get $f runtimeVersion]" "$::lyn::version [info patchlevel]"
    }

    # Text as HTML shows it
    proc _unescape {html} { return [string map {&lt; < &gt; > &quot; "\"" &#39; ' &mdash; \u2014 &amp; &} $html] }
    # Commands of the framework that a text names and that aren't there
    proc _unknown_commands {text} {
        set out [list]
        foreach name [lsort -unique [regexp -all -inline {::lyn::[a-z_0-9]+::[a-z_0-9]+} $text]] { if {[info commands $name] eq "" && ![info exists $name]} { lappend out $name } }
        return $out
    }
    # An app whose files are these samples: each has its path in the first line. The tables of the samples are there
    proc _sample_app {samples {more {}}} {
        set files [list lyn.json {{"name": "Tea Shop", "bootstrap": "app/boot.tcl", "database": "database/app.sqlite"}} .env "APP_NAME=Tea\n" ui/pages/index.lynt "proc Home {} { return (<p>hello</p>) }" \
            database/migrations/001_users.sql "-- UP\nCREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT, email TEXT, role TEXT, title TEXT, password TEXT);\nCREATE TABLE orders (id INTEGER PRIMARY KEY, status TEXT);\nINSERT INTO users (name, email, role) VALUES ('Ann', 'ann@x.io', 'admin'), ('Bob', 'bob@x.io', 'member');\nINSERT INTO orders (status) VALUES ('open'), ('done'), ('open');\n-- DOWN\nDROP TABLE users;\nDROP TABLE orders;\n"]
        foreach code $samples {
            assert_true {[regexp {^# ((?:app|ui)/\S+)} $code -> path]} "the first line has the name of the file: [string range $code 0 80]"
            lappend files $path $code
        }
        clean_slate
        ::lyn::db::reset
        set dir [make_temp_dir samples]
        foreach {path text} [concat $files $more] { put_file $dir $path $text }
        if {![file exists $dir/app/boot.tcl]} { put_file $dir app/boot.tcl "namespace eval app { proc boot {appId rootDir} {} }\n" }
        set app [::lyn::app::new [dict create project [::lyn::project::new $dir] studioEnabled 1 adminEnabled 1]]
        ::lyn::migrations::migrate $dir/database/migrations
        set t [::lyn::testing::tester_new $app]
        ::lyn::testing::post $t /_lyn/admin/api/dev-login {{"id":1}} {X-Lyn-Admin 1 Content-Type application/json}
        ::lyn::testing::acting_as $t {id 1 name Ann email ann@x.io role admin}
        return [list $app $t $dir]
    }
    proc _result_or_error {answer} { return [dict merge [dict create result $answer errors ""] $answer] }
    proc _call_admin {t id args_} {
        # an answer without a result shows its error where one is expected
        return [_result_or_error [::lyn::json::unwrap [typed_body [::lyn::testing::post $t /_lyn/admin/api/invoke [::lyn::util::utf8 "{\"id\":\"$id\",\"args\":$args_}"] {X-Lyn-Admin 1 Content-Type application/json}]]]]
    }

    test_case "The samples in the texts of the pages are apps that work" {
        set text [::lyn::portinfo::admin_text]
        lassign [_sample_app [list [dict get $text emptyCode]]] app t dir
        assert_eq [dict get [lindex [dict get [_call_admin $t endpoint:GET:/api/admin/users {{"search":"bo"}}] result] 0] name] Bob
        _studio_end $dir
        # The page fills the sample of a tab in with the tab's name, whatever that is
        foreach {name slug ident} [list Users users users "R&D \"Lab\" \$x \[y\]" r-d-lab-x-y r_d_lab_x_y] {
            set js [list]
            foreach v [list $name users "All of it"] { lappend js [::lyn::json::encode [_js $v]] }
            foreach {nameJson iconJson descriptionJson} $js {}
            set code [string map [list "{name}" $name "{nameJson}" $nameJson "{iconJson}" $iconJson "{descriptionJson}" $descriptionJson "{order}" 3 "{nextOrder}" 4 "{slug}" $slug "{slugIdent}" $ident] [dict get $text groupSnippet]]
            assert_true {[regexp {(?s)^# app/boot\.tcl[^\n]*\n(.*?)\n\n(# ui/api/.*)$} $code -> boot lynt]} $code
            if {$slug eq "users"} {
                lassign [_sample_app [list "# app/boot.tcl\nnamespace eval app \{ proc boot \{appId rootDir\} \{\n$boot\n\} \}" $lynt]] app t dir
                assert_eq [dict get [_call_admin $t endpoint:GET:/api/admin/users/example "{}"] result] ""
                assert_eq "[dict get $::lyn::admin::groups users icon] [dict get $::lyn::admin::groups users description]" "users All of it"
                _studio_end $dir
            }
        }
        foreach t [concat [dict values [::lyn::portinfo::studio_text]] [dict values $text]] { assert_eq [_unknown_commands [_unescape $t]] "" $t }
    }

    # {section sample …} of the Docs tab of the Admin Console
    proc _doc_samples {} {
        set out [list]
        foreach s [dict get [::lyn::json::unwrap [::lyn::portinfo::admin_docs]] sections] {
            foreach {_ code} [regexp -all -inline {(?s)<pre>(.*?)</pre>} [dict get $s html]] { lappend out [dict get $s id] [_unescape $code] }
        }
        return $out
    }

    test_case "The Docs tab: its sections, icons and tokens are the page's, and its words are Tcl" {
        set ids [list]
        regexp {(?s)const ICONS = \{(.*?)\n\};} [_shared admin.html] -> icons
        foreach s [dict get [::lyn::json::unwrap [::lyn::portinfo::admin_docs]] sections] {
            lappend ids [dict get $s id]
            assert_eq [lsort [dict keys $s]] {html icon id keywords label}
            set html [dict get $s html]
            foreach {_ icon} [concat [list _ [dict get $s icon]] [regexp -all -inline {\{\{icon:([a-z-]+):[0-9]+\}\}} $html]] {
                assert_true {[regexp "(?n)^\\s*'?$icon'?\\s*:" $icons]} "there is an icon $icon"
            }
            foreach token [regexp -all -inline {\{\{[a-z][A-Za-z0-9:-]*\}\}} $html] {
                assert_true {[regexp {^\{\{(?:icon:[a-z-]+:[0-9]+|copy|prefix|rpcPath|mode|count:(?:total|endpoints|groups|rpcsAll)|widget:discoveryRows)\}\}$} $token]} $token
            }
            assert_eq [regexp -all {<pre>} $html] [regexp -all {<div class="code-wrap">\{\{copy\}\}<pre>} $html] "each sample has its button"
            foreach tag {div table tbody tr td p ul ol li code pre strong span} { assert_eq [regexp -all "<$tag\[ >\]" $html] [regexp -all "</$tag>" $html] "[dict get $s id]: <$tag>" }
            assert_true {![regexp {PHP|php|#\[|\$app-|Lyn\\|Admin::|JSX|\.lyn[^t]} "[dict get $s label] $html"]} "[dict get $s id] has something of PHP"
            assert_eq [_unknown_commands $html] "" [dict get $s id]
        }
        assert_eq $ids {quickstart discovery attributes groups types fields csv rbac security}
        # Every option is described, and no other
        foreach {id header names} [list attributes "# @Admin" $::lyn::admin::spec_keys] {
            set html [dict get [lindex [dict get [::lyn::json::unwrap [::lyn::portinfo::admin_docs]] sections] 2] html]
            set tables [regexp -all -inline {(?s)<tbody>.*?</tbody>} $html]
            foreach {table names} [list 0 $::lyn::admin::spec_keys 1 {guard ability authenticate title builtInLogin requireLogin autoDiscover includeAll allowedHosts prefix studioUrl}] {
                set told [list]
                foreach {_ name} [regexp -all -inline {<tr><td><code>([A-Za-z]+)</code>} [lindex $tables $table]] { lappend told $name }
                assert_eq [lsort $told] [lsort $names]
            }
        }
    }

    test_case "The Docs tab: every sample is an app that works" {
        set byPath [dict create]
        foreach {id code} [_doc_samples] {
            if {[regexp {^# ((?:app|ui)/\S+)} $code -> path]} { dict lappend byPath $path $code } else { dict lappend fragments $id $code }
        }
        # Each boot procedure starts with the files of the others
        set lynts [list]
        dict for {path codes} $byPath { if {$path ne "app/boot.tcl"} { assert_eq [llength $codes] 1 $path; lappend lynts [lindex $codes 0] } }
        assert_true {[llength $lynts] >= 6} "samples of .lynt files"
        foreach boot [dict get $byPath app/boot.tcl] {
            lassign [_sample_app [concat [list $boot] $lynts]] app t dir
            assert_eq [::lyn::project::check [dict get [::lyn::app::get $app] project]] "" "lynt check says nothing"
            assert_eq [dict get [::lyn::testing::get $t /_lyn/admin/api/schema {X-Lyn-Admin 1}] status] [expr {[string match */internal/admin* [dict get [::lyn::app::get $app] admin prefix]] ? 404 : 200}]
            if {[dict exists $::lyn::admin::registered forget_cached]} {
                ::lyn::auth::define_gate admin ::lyntest::_yes
                assert_eq [dict get [_call_admin $t registered:forget_cached {{"tag":"views","dryRun":true}}] result] {tag views dryRun 1}
                foreach tag {views all} { assert_eq [dict get [_call_admin $t registered:forget_cached "{\"tag\":\"$tag\",\"dryRun\":false}"] result] "tag $tag dryRun 0" }
            }
            _studio_end $dir
        }
        # And each panel does what the text says
        lassign [_sample_app [concat [list [lindex [dict get $byPath app/boot.tcl] 0]] $lynts] {ui/pages/head.lynt "proc Head {} {\n    set task \[obj title Tea\]\n    return (<TaskHeader task={\$task} />)\n}\n"}] app t dir
        assert_eq [dict get [_call_admin $t endpoint:GET:/api/admin/kpis "{}"] result] {healthy 1 users 2 openOrders 2}
        assert_eq [dict get [lindex [dict get [_call_admin $t endpoint:GET:/api/admin/users {{"role":"admin"}}] result items] 0] name] Ann
        assert_eq [dict get [_call_admin $t admin_rpc:create_admin_user {{"name":"C","email":"x"}}] errors] {name {{The name field must be at least 2 characters.}} email {{The email field must be a valid email address.}}}
        assert_eq [dict get [_call_admin $t admin_rpc:create_admin_user {{"name":"Cat","email":" Cat@X.io "}}] result] {id 3 name Cat email cat@x.io role member}
        assert_eq [dict get [::lyn::testing::rpc $t create_admin_user] status] 404 "it has no address"
        assert_eq [dict get [_call_admin $t endpoint:PATCH:/api/admin/users/{userId}/role {{"userId":3,"role":"lead"}}] result] {id 3 role lead}
        assert_eq [dict get [_call_admin $t endpoint:PATCH:/api/admin/users/{userId}/role {{"userId":99,"role":"lead"}}] status] 404
        set csv "\xef\xbb\xbfname,email,role\r\n\"Dee, D\",dee@x.io,\r\nNo,none,\r\nBob,bob@x.io,lead\r\n"
        foreach {dry n} {true 3 false 4} {
            set res [::lyn::testing::upload $t /api/admin/users/import [list [dict create fieldName file name m.csv clientMime text/csv data $csv]] [list dryRun $dry] {X-Lyn-Rpc 1}]
            set r [::lyn::json::unwrap [typed_body $res]]
            assert_eq "[dict get $res status] [dict get $r imported] [dict get $r skipped] [dict get [lindex [dict get $r created] 0] name]" "200 1 2 Dee, D"
            assert_eq [dict get [lindex [::lyn::db::query {SELECT COUNT(*) AS n FROM users}] 0] n] $n "dryRun $dry"
        }
        ::lyn::permissions::create_role Lead lead "" {tasks.create analytics.view}
        ::lyn::testing::acting_as $t {id 2 name Bob email bob@x.io role lead}
        set page [plain_text [dict get [::lyn::testing::get $t /head] body]]
        assert_contains $page "New Task"
        assert_contains $page "Read-only"
        assert_not_contains $page "Configure Columns"
        assert_eq [dict get [::lyn::testing::get $t /analytics] status] 200
        ::lyn::testing::acting_as $t {id 5 name Pat email p@x.io role member}
        assert_eq [dict get [::lyn::testing::get $t /analytics] status] 403
        _studio_end $dir
        # The parts of files: what a panel returns, and markup
        assert_eq [lsort -unique [dict keys $fragments]] {rbac types}
        set n 0; set files [list]
        foreach code [dict get $fragments types] {
            incr n
            set body [expr {[string match "return*" $code] ? "    # @Admin(group: \"P\", title: \"P$n\")\n    proc panel_$n {} {\n$code\n}" : $code}]
            lappend files ui/api/panel$n.lynt "namespace eval app::api {\n$body\n}\n"
        }
        lappend files ui/components/SprintAnalytics.lynt "proc SprintAnalytics {projectId:int} { return (<b>chart {\$projectId}</b>) }\n"
        lappend files ui/pages/index.lynt "namespace eval app::pages {\n# @Server\nproc delete_task {id:int} { return ok }\nproc Home {} {\nset projectId \[state 4\]\nreturn (<main>[lindex [dict get $fragments rbac] 0]</main>)\n}\n}\n"
        lassign [_sample_app {} $files] app t dir
        assert_eq [dict get [_call_admin $t admin_rpc:panel_1 "{}"] result] {ok 1 totalUsers 48 completionPct 84 columns {{name {In Progress} count 4} {name Done count 19}}}
        assert_eq [dict get [_call_admin $t admin_rpc:panel_2 "{}"] result total] 2
        assert_eq [llength [dict get [_call_admin $t admin_rpc:panel_3 "{}"] result]] 3
        assert_eq [dict get [_call_admin $t admin_rpc:admin_prune_live_events "{}"] result ok] 1
        ::lyn::permissions::create_role Lead lead "" {analytics.view tasks.edit}
        ::lyn::testing::acting_as $t {id 2 name Bob email bob@x.io role lead}
        set page [plain_text [dict get [::lyn::testing::get $t /] body]]
        assert_contains $page "chart"
        assert_not_contains $page "Delete Task"
        _studio_end $dir
    }

    test_case "Studio and the console, used in a browser: every tab with real answers, a form, a query and a component" {
        foreach {id code} [_doc_samples] { if {[regexp {^# ((?:app|ui)/\S+)} $code -> path] && ![info exists first($path)]} { set first($path) $code } }
        lassign [_sample_app [list $first(app/boot.tcl) $first(ui/api/admin.lynt) $first(ui/pages/analytics.lynt) $first(ui/components/TaskHeader.lynt)]] app t dir
        unset first
        ::lyn::db::reset
        with_server $dir {
            catch {exec node [file join [::lyn::root_dir] test shared-pages.js] $url 2>@1} said
        } "" ""
        set cases 0
        foreach line [split [string trim $said] \n] {
            if {![string match "\{*" $line]} { continue }
            set case [::lyn::json::parse_plain $line]
            assert_true {[dict get $case ok]} "[dict get $case name]: [dict get $case message]"
            incr cases
        }
        assert_eq $cases 4 $said
        file delete -force $dir
    }
}
