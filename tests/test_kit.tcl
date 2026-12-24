# tests/test_kit.tcl — Components from GitHub and their demos, whatever GitHub or a component does; the pages that the generator
# makes; and two programs that do the same thing at once.

source [file join $_tests_dir contract.tcl]

namespace eval ::lyntest {
    variable commit [string repeat 0123456789abcdef 3]
    set commit [string range $commit 0 39]

    # A GitHub of our own: {glob-of-the-address {status N body B} or {error why} …}, first that fits. `hub_calls`: what was asked
    variable hub [list]
    variable hub_calls [list]
    proc _hub_answer {method url headers body} {
        variable hub; variable hub_calls
        lappend hub_calls $url
        foreach {pattern answers} $hub {
            if {![string match $pattern $url]} { continue }
            set at [lsearch -exact $hub $pattern]
            # Several answers: one after the other, the last one again and again
            if {[lindex $answers 0] eq "each"} {
                set answer [lindex $answers 1]
                if {[llength $answers] > 2} { lset hub $at+1 [lreplace $answers 1 1] }
            } else { set answer $answers }
            if {[lindex $answer 0] eq "error"} { error [lindex $answer 1] }
            return $answer
        }
        return {status 404 body {}}
    }
    proc _ok_with {bytes} { return [dict create status 200 body $bytes bytes $bytes] }
    # The branch `main` is at `commit`, then what the test says
    proc _hub {answers} {
        variable hub; variable hub_calls [list]; variable commit
        set hub [concat $answers [list https://api.github.com/repos/*/commits/main [_ok_with "{\"sha\":\"$commit\"}"]]]
        ::lyn::registry::reset
        set ::lyn::registry::pause_ms 0
        ::lyn::outbound::mock ::lyntest::_hub_answer
    }
    proc _hub_end {} { ::lyn::outbound::mock ""; ::lyn::registry::reset; set ::lyn::registry::pause_ms 150 }
    proc _items {repo {refresh 1} {dir ""}} { return [dict get [::lyn::json::unwrap [::lyn::registry::listing $repo main $dir $refresh]] items] }

    variable good_component "proc Good \{\{text:string ok\}\} \{ return (<b class=\"good\">\{\$text\}</b>) \}\n"

    test_case "Online Explorer: names, addresses and files that aren't what they should be" {
        _hub {}
        foreach repo {"" owner owner/ /name a/b/c "a b/c" ../x -a/b a/.. a/. "a/b?x" "a/b#c" "https://github.com/a/b" "a\n/b" "[string repeat a 40]/b"} {
            assert_contains [assert_throws { ::lyn::registry::listing $repo main }] "Invalid GitHub repository" $repo
        }
        foreach branch {"" -x .x a..b a//b a/ "a b" "a?b" "main#x" "\u65e5"} { assert_contains [assert_throws { ::lyn::registry::listing a/b $branch }] "Invalid branch" $branch }
        foreach branch {main feature/x-1 v1.2.3 release_2} { assert_eq [::lyn::registry::check_branch $branch] $branch }
        foreach {file yes} {a/B.lynt 1 B.lynt 1 a/B.LYNT 1 a/B.lyn-ui.json 1 a/B.tcl 0 a/B.lynt.sh 0 ../B.lynt 0 a/../B.lynt 0 a/./B.lynt 0 a//B.lynt 0 /B.lynt 0 "a\\B.lynt" 0 "a%2fB.lynt" 0 "a/B.lynt\n" 0 "" 0 "a b/C.lynt" 1} {
            assert_eq [::lyn::registry::is_component $file] $yes $file
        }
        assert_eq [::lyn::registry::raw_url a/b abc "a b/C&D.lynt"] "https://raw.githubusercontent.com/a/b/abc/a%20b/C%26D.lynt"
        foreach {url want} {https://x.io/a https://x.io/a http://x.io http://x.io "javascript:alert(1)" "" "java\nscript:x" "" "data:text/html,x" "" "https://x.io/\"onclick=" "" "https://x.io/<b>" "" ftp://x "" "" "" "  https://x.io " https://x.io} {
            assert_eq [::lyn::registry::web_url $url] $want $url
        }
        assert_eq [::lyn::registry::web_url "https://x.io/[string repeat a 600]"] ""
        _hub_end
    }

    test_case "Online Explorer: a list with anything in it gives the components that can be used" {
        set tea [_emoji]
        _hub [list */registry.json [_ok_with [::lyn::util::utf8 [string map [list %tea% $tea] {{"components": [
            {"file": "ui/Good.lynt", "name": "Good", "tags": ["a", 7, null, {"x": 1}, "A "], "version": 2, "demo": "ui/Demo.lynt", "docs": "../secret.md", "faq": 7, "image": "shot.svg",
             "contributor": {"name": "%tea% <b>Maya</b>", "website": "javascript:alert(1)", "date": 20261201}, "category": "日本"},
            {"file": "/ui/Lead.lynt", "website": "https://ok.example", "author": "Ann", "date": "2026-01-02", "image": "p/shot 1.png", "unknown": {"a": [1]}},
            {"file": "ui/Good.lynt", "contributor": "a text"}, {"file": "../../etc/passwd"}, {"file": "x.tcl"}, {"file": 7}, {"name": "no file"}, 7, null, "text", ["ui/X.lynt"], {}
        ]}}]]]]
        set items [_items a/b]
        assert_eq [llength $items] 3 $items
        foreach {good lead third} $items {}
        assert_eq "[dict get $good version]|[dict get $good website]|[dict get $good demo]|[dict get $good docs]|[dict get $good faq]|[dict get $good image]|[dict get $good imageUrl]" "2||ui/Demo.lynt||||"
        assert_eq "[dict get $good tags]" "a 7 {A }"
        _same "[dict get $good author] [dict get $good category] [dict get $good contributedAt]" "$tea <b>Maya</b> 日本 20261201"
        assert_eq "[dict get $lead name] [dict get $lead file] [dict get $lead author] [dict get $lead website] [dict get $lead version] [dict get $lead category] [dict get $lead contributedAt]" \
            "Lead ui/Lead.lynt Ann https://ok.example 1.0.0 General 2026-01-02"
        assert_contains [dict get $lead imageUrl] "/p/shot%201.png"
        assert_eq [dict get $third author] a "the owner of the repository"
        set all [::lyn::json::unwrap [::lyn::registry::listing a/b main]]
        assert_eq "[dict get $all categories] [dict get $all tags] [dict get $all source] [dict get $all empty]" "General 日本 7 a registry.json 0"

        # A list alone, an empty one, and one that isn't a list
        _hub [list */registry.json [_ok_with "\[{\"file\": \"A.lynt\", \"category\": \"caf\xe9 z\"}\]"]]
        assert_eq [llength [_items a/b]] 1
        assert_eq [dict get [lindex [_items a/b] 0] category] "caf\u00e9 z" "a list that isn't UTF-8"
        foreach json {{{"components": []}} {{"components": {"a": 1}}} {{"components": null}} {[]} {{}}} {
            _hub [list */registry.json [_ok_with $json]]
            assert_eq [dict get [::lyn::json::unwrap [::lyn::registry::listing a/b main]] empty] 1 $json
        }
        _hub_end
    }

    test_case "Online Explorer: without a list the folders of the repository say what there is" {
        set nodes [list]
        foreach path {components/data-table/Grid/component/Grid.lynt components/data-table/Grid/demo/Demo.lynt components/data-table/Grid/docs/README.md components/data-table/Grid/faq/FAQ.md
            components/data-table/Grid/preview/a.png components/data-table/Grid/preview/b.png components/data-table/Grid/component/Second.lynt components/Empty/None/docs/README.md
            Solo/component/Solo.lyn-ui.json extras/Loose.lynt Top.lynt README.md src/evil.sh} { lappend nodes "{\"path\":\"$path\",\"type\":\"blob\"}" }
        lappend nodes {{"path":"components/x.lynt","type":"tree"}} {{"type":"blob"}} 7 null
        foreach junk [list {status 404 body {}} [_ok_with "<html>not json"] [_ok_with {"text"}]] {
            _hub [list */registry.json $junk */git/trees/* [_ok_with "{\"tree\":\[[join $nodes ,]\]}"]]
            set got [::lyn::json::unwrap [::lyn::registry::listing a/b main]]
            assert_eq [dict get $got source] github-tree
            set shown [list]; foreach it [dict get $got items] { lappend shown "[dict get $it name]/[dict get $it category]/[dict get $it kind]" }
            assert_eq $shown {{Grid/Data Table/lyn} Solo/Components/bundle Loose/Extras/lyn Top/General/lyn}
            set grid [lindex [dict get $got items] 0]
            assert_eq "[dict get $grid file] [dict get $grid demo] [dict get $grid image] [dict get $grid tags]" \
                "components/data-table/Grid/component/Grid.lynt components/data-table/Grid/demo/Demo.lynt components/data-table/Grid/preview/a.png {data table} lyn demo docs faq"
        }
        # Nothing in it yet
        foreach status {404 409} {
            _hub [list */git/trees/* [dict create status $status body {}]]
            assert_eq [dict get [::lyn::json::unwrap [::lyn::registry::listing a/b main]] items] ""
        }
        foreach tree {{{}} {{"tree": {"a": 1}}} {{"tree": null}}} {
            _hub [list */git/trees/* [_ok_with $tree]]
            assert_eq [dict get [::lyn::json::unwrap [::lyn::registry::listing a/b main]] items] "" $tree
        }
        _hub_end
    }

    test_case "Online Explorer: GitHub that can't be reached, has had enough or answers junk" {
        foreach {app t dir} [_studio_app] {}
        variable commit; variable hub_calls
        set limited "GitHub allows only so many requests an hour, try again later"
        foreach {answers status text calls} [list \
            {https://api.github.com/* {error "couldn't resolve host"}} 502 "GitHub can't be reached: couldn't resolve host" 3 \
            {https://api.github.com/* {status 403 body {}}} 502 "Could not resolve lynjsx/tcl-components@main to a commit (HTTP 403: $limited)" 1 \
            {https://api.github.com/* {status 429 body {}}} 502 "HTTP 429: $limited" 1 \
            {https://api.github.com/* {status 503 body {}}} 502 "(HTTP 503)" 3 \
            {https://api.github.com/* {status 301 body {}}} 502 "has moved on GitHub" 1 \
            {https://api.github.com/* {status 200 body {<html>hello}}} 502 "Could not resolve" 1 \
            {https://api.github.com/* {status 200 body {{"sha": "main"}}}} 502 "Could not resolve" 1 \
            {https://api.github.com/* {status 200 body {{"sha": ["a"]}}}} 502 "Could not resolve" 1 \
            {*/git/trees/* {status 403 body {}}} 502 "Could not query GitHub repository lynjsx/tcl-components (HTTP 403: $limited)" 3 \
            {*/git/trees/* {status 200 body {[1]}}} 502 "GitHub gave no list of the files" 3 \
            [list */registry.json [_ok_with [string repeat x 5242881]]] 502 "is larger than 5242880 bytes" 2] {
            _hub [string map [list \$limited $limited] $answers]
            set got [_studio_no $t $status ui/remote?refresh=1]
            assert_contains $got [string map [list \$limited $limited] $text] $answers
            assert_eq [llength $hub_calls] $calls "$answers: [join $hub_calls { }]"
        }
        # One hiccup is asked again; a branch that isn't there is an empty list
        _hub [list */registry.json [list each {status 502 body {}} {error "timed out"} [_ok_with {[{"file": "A.lynt"}]}]]]
        assert_eq [llength [dict get [_studio $t ui/remote?refresh=1] items]] 1
        _hub {https://api.github.com/repos/*/commits/gone {status 404 body {}}}
        set r [_studio $t ui/remote?refresh=1&branch=gone]
        assert_eq "[dict get $r empty] [dict get $r commit] [dict get $r items]" "1  "
        assert_contains [_studio_no $t 404 "ui/remote/preview?file=A.lynt&branch=gone"] "has no branch or commit 'gone'"
        foreach {q text} {repo=x "Invalid GitHub repository" branch=a..b "Invalid branch" repo=a%0Ab/c "Invalid GitHub repository"} { assert_contains [_studio_no $t 422 ui/remote?$q] $text }
        _hub_end
        _studio_end $dir
    }

    test_case "Online Explorer: a list is kept for five minutes, a commit for one" {
        variable hub_calls
        set dir [make_temp_dir cache]
        _hub [list */registry.json [_ok_with {[{"file": "A.lynt"}]}]]
        _items a/b 0 $dir
        assert_eq [llength $hub_calls] 2
        assert_eq [dict get [::lyn::json::unwrap [::lyn::registry::listing a/b main $dir]] cached] 1
        assert_eq [llength $hub_calls] 2 "GitHub isn't asked again"
        _items c/d 0 $dir
        assert_eq [llength $hub_calls] 4 "another repository has a list of its own"
        _items a/b 1 $dir
        assert_eq [llength $hub_calls] 5 "asked for: the list again, its commit is known"
        # An old one, one of the future, and one that somebody broke
        set file [lindex [glob -directory $dir remote-ui-*] 0]
        foreach at {-301 3600} {
            foreach f [glob -directory $dir remote-ui-*] { file mtime $f [expr {[clock seconds] + $at}] }
            assert_eq [dict get [::lyn::json::unwrap [::lyn::registry::listing a/b main $dir]] cached] 0 $at
        }
        foreach text {"" "\{broken" {[1]} {{}}} {
            foreach f [glob -directory $dir remote-ui-*] { put_file $dir [file tail $f] $text }
            assert_eq [dict get [::lyn::json::unwrap [::lyn::registry::listing a/b main $dir]] cached] 0 $text
        }
        # Nowhere to keep it
        file delete -force $dir
        put_file [file dirname $dir] [file tail $dir] "a file"
        assert_eq [dict get [::lyn::json::unwrap [::lyn::registry::listing a/b main $dir]] cached] 0
        file delete $dir
        _hub_end
    }

    test_case "Online Explorer: one file as it is at that commit" {
        foreach {app t dir} [_studio_app] {}
        variable commit; variable hub_calls; variable good_component
        set text "# Tea [_emoji] 日本\r\n</script>\n"
        _hub [list https://raw.githubusercontent.com/*/README.md [_ok_with [::lyn::util::utf8 $text]] */bad.md [_ok_with "\xff\xfe\x00x"] */P.lyn-ui.json [_ok_with {{"name":"P","source":"proc P {} {}"}}] \
            */Q.lyn-ui.json [_ok_with "\{broken"] */Good.lynt [_ok_with $good_component]]
        set p [_studio $t ui/remote/preview?file=a/README.md]
        assert_eq "[dict get $p kind] [dict get $p commit] [dict get $p sha256]" "markdown $commit [::lyn::crypto::sha256_hex_bin [::lyn::util::utf8 $text]]"
        assert_eq [::lyn::util::utf8 [dict get $p source]] [::lyn::util::utf8 $text]
        assert_eq [dict get $p url] "https://raw.githubusercontent.com/lynjsx/tcl-components/$commit/a/README.md"
        _studio $t ui/remote/preview?file=bad.md
        assert_eq [dict get [_studio $t ui/remote/preview?file=P.lyn-ui.json] source] "proc P {} {}" "the source out of a bundle"
        set q [_studio $t ui/remote/preview?file=Q.lyn-ui.json]
        assert_eq "[dict get $q kind] [dict get $q bundle] [dict get $q source]" "bundle  \{broken"
        foreach file {x.png ../a.lynt a.tcl %2e%2e/a.lynt a%00.lynt} { assert_contains [_studio_no $t 422 ui/remote/preview?file=$file] "Invalid remote component file path" $file }
        assert_eq [_studio_no $t 400 ui/remote/preview] "File parameter is required"
        assert_contains [_studio_no $t 404 ui/remote/preview?file=None.lynt] "Could not fetch None.lynt from lynjsx/tcl-components (HTTP 404)"

        # The server of files has trouble: the same file by the other way
        _hub [list https://raw.githubusercontent.com/* {status 503 body {}} https://api.github.com/repos/*/contents/Good.lynt?ref=$commit \
            [_ok_with "{\"content\":\"[string map [list \n {\n}] [::lyn::crypto::b64_encode $good_component]]\"}"]]
        assert_eq [dict get [_studio $t ui/remote/preview?file=Good.lynt] source] $good_component
        assert_contains [_studio_no $t 502 ui/remote/preview?file=Other.lynt] "(HTTP 503)"
        _hub_end
        _studio_end $dir
    }

    test_case "Online Explorer: installs what was looked at, once, and remembers it" {
        foreach {app t dir} [_studio_app] {}
        variable commit; variable hub; variable good_component
        _hub [list */Good.lynt [_ok_with $good_component] */Bad.lynt [_ok_with "proc Bad \{\} \{ return (<Nowhere />) \}"] */Broken.lynt [_ok_with "proc Broken \{\} \{ return (<div> \}"] \
            */Evil.lyn-ui.json [_ok_with {{"schema":"lyn-ui/v1","name":"../../Evil","source":"proc Evil {} { return (<b/>) }"}}] */P.lyn-ui.json [_ok_with {{"schema":"lyn-ui/v1","name":"Pack","source":"proc Pack {} { return (<b/>) }"}}]]
        set done [_studio $t ui/remote/install "{\"file\":\"x/Good.lynt\",\"commit\":\"$commit\"}"]
        assert_eq "[dict get $done path] [dict get $done namespace] [dict get $done commit]" "ui/components/Good.lynt app::components $commit"
        assert_eq [dict get $done sha256] [::lyn::crypto::sha256_hex_bin [get_file $dir/ui/components/Good.lynt]]
        assert_contains [_studio_no $t 409 ui/remote/install {{"file":"x/Good.lynt"}}] "exists already" "the same click twice"
        _studio $t ui/remote/install {{"file":"x/Good.lynt","force":true}}
        _studio $t ui/remote/install {{"file":"P.lyn-ui.json"}}
        set lock [::lyn::json::parse_plain [get_file $dir/lyn-ui.lock.json]]
        assert_eq "[dict get $lock lockfileVersion] [dict keys [dict get $lock components]]" "1 ui/components/Good.lynt ui/components/Pack.lynt"
        set e [dict get $lock components ui/components/Good.lynt]
        assert_eq "[dict get $e repo] [dict get $e branch] [dict get $e commit] [dict get $e file]" "lynjsx/tcl-components main $commit x/Good.lynt"

        # Nothing stays of one that doesn't fit
        set before [get_file $dir/lyn-ui.lock.json]
        foreach {file status text} {Bad.lynt 422 "doesn't compile here" Broken.lynt 422 "doesn't compile here" Evil.lyn-ui.json 422 "isn't a component name" x.tcl 422 "Only .lynt, .ltcl or .lyn-ui.json" gone/G.lynt 404 "Could not fetch"} {
            assert_contains [_studio_no $t $status ui/remote/install [_json_body file [_js $file]]] $text $file
        }
        assert_contains [_studio_no $t 422 ui/remote/install {{"file":"x/Good.lynt","commit":"main"}}] "full commit id"
        assert_eq [get_file $dir/lyn-ui.lock.json] $before
        assert_eq [lsort [glob -tails -directory $dir/ui/components *]] {Good.lynt Pack.lynt parts.lynt}

        # The same commit with other bytes: somebody changed the download
        lset hub 1 [_ok_with "$good_component\n# more"]
        assert_contains [_studio_no $t 409 ui/remote/install {{"file":"x/Good.lynt","force":true}}] "doesn't match the sha256"
        assert_eq [get_file $dir/lyn-ui.lock.json] $before

        # What is no longer as it was installed
        set proj [::lyn::project::new $dir]
        assert_eq [::lyn::registry::verify $proj] ""
        put_file $dir ui/components/Good.lynt "$good_component "
        file delete $dir/ui/components/Pack.lynt
        assert_eq [::lyn::registry::verify $proj] {ui/components/Good.lynt modified ui/components/Pack.lynt missing}
        # A lock file that isn't one is never written over
        foreach text {"" "\{broken" {[]} {{}} {{"components":[1]}}} {
            put_file $dir lyn-ui.lock.json $text
            assert_contains [_studio_no $t 500 ui/remote/install {{"file":"P.lyn-ui.json"}}] "is not a Lyn UI lock file" $text
            assert_eq [get_file $dir/lyn-ui.lock.json] $text
        }
        assert_true {![file exists $dir/ui/components/Pack.lynt]}
        _hub_end
        _studio_end $dir
    }

    # ------------------------------------------------------------------ demos

    proc _demo {t component demo {query file=C.lynt&demo=Demo.lynt} {site same-origin}} {
        _hub [list */C.lynt [_ok_with [::lyn::util::utf8 $component]] */Demo.lynt [_ok_with [::lyn::util::utf8 $demo]]]
        set res [::lyn::testing::get $t /_lyn/studio/api/ui/remote/demo?$query [expr {$site eq "" ? {} : [list Sec-Fetch-Site $site]}]]
        # On errors too: it belongs to no site
        foreach {k v} {Content-Security-Policy "sandbox allow-scripts; frame-ancestors 'self'; form-action 'none'; base-uri 'none'" X-Frame-Options SAMEORIGIN Referrer-Policy no-referrer
            X-Content-Type-Options nosniff Cache-Control no-store} { assert_eq [::lyn::http::get_header $res $k] $v "$k ([dict get $res status])" }
        assert_eq [::lyn::http::get_header $res Content-Type] [expr {[dict get $res status] == 200 ? "text/html; charset=utf-8" : "text/plain; charset=utf-8"}]
        return [list [dict get $res status] [body_text $res]]
    }
    # Temporary files of these tests only: other programs of this computer draw demos too
    proc _own_temp {} {
        variable old_temp [expr {[info exists ::env(TMPDIR)] ? $::env(TMPDIR) : ""}]
        set ::env(TMPDIR) [make_temp_dir demos]
    }
    proc _own_temp_end {} {
        variable old_temp
        file delete -force $::env(TMPDIR)
        if {$old_temp eq ""} { unset ::env(TMPDIR) } else { set ::env(TMPDIR) $old_temp }
    }
    proc _left_over {} { return [glob -nocomplain -directory [::lyn::util::temp_dir] lyn-demo-*] }

    test_case "Demos: a component is drawn with its demo, in a process of its own" {
        _own_temp
        foreach {app t dir} [_studio_app] {}
        variable hub_calls; variable commit
        set component "namespace eval app::components \{\n    proc C \{\{text:string ok\}\} \{\n        set n \[state 1\]\n        return (<button onClick=\{() => \$n = \$n + 1\}>\{\$text\} \{\$n\}</button>)\n    \}\n\}\n"
        set demo "proc Demo \{\} \{ return (<p><C text=\"日本 [_emoji] &lt;b&gt;\" /></p>) \}\n"
        foreach {status html} [_demo $t $component $demo] {}
        assert_eq $status 200 $html
        assert_contains [::lyn::util::utf8 $html] [::lyn::util::utf8 "日本 [_emoji] &lt;b&gt;"]
        assert_contains $html "<title>C Demo</title>"
        assert_true {[regexp {<button[^>]*>.*1.*</button>} $html] && [string match *<script* $html]} "with what the browser needs to press the button"
        assert_true {![regexp {src="/|href="/} $html]} "nothing that it would have to ask the app for"
        assert_true {[lsearch -glob $hub_calls *$commit/Demo.lynt] >= 0} "the demo of the component's commit"
        assert_eq [_left_over] "" "its folder is gone"
        # Only the frame of Studio starts one: another site's page can't make this computer run code
        assert_eq [dict get [::lyn::testing::get $t /_lyn/studio/api/ui/remote/demo?file=C.lynt&demo=Demo.lynt {Sec-Fetch-Site cross-site}] status] 403
        foreach site {same-site none ""} { assert_eq [_demo $t $component $demo file=C.lynt&demo=Demo.lynt $site] {403 {A demo opens only in a frame of Lyn Studio}} $site }
        foreach q {"" file=C.lynt demo=Demo.lynt} { assert_eq [_demo $t $component $demo $q] {400 {Both file and demo parameters are required}} }
        foreach {component demo text} [list $component "proc Other \{\} \{ return (<p/>) \}" "no component called Demo"  "proc C \{" $demo "C.lynt"  $component "proc Demo \{\} \{ return (<Gone />) \}" "Gone" \
            $component "proc Demo \{\} \{ error \"</script>broken\"; return (<p/>) \}" "</script>broken"  "" "" "no component called Demo"] {
            foreach {status said} [_demo $t $component $demo] {}
            assert_eq $status 500 $said
            assert_contains [string map {component.lynt C.lynt} $said] $text
            assert_not_contains $said [::lyn::util::temp_dir] "no paths of this computer"
        }
        assert_contains [lindex [_demo $t $component $demo file=C.lynt&demo=Gone.lynt] 1] "Could not fetch Gone.lynt"
        assert_eq [_left_over] ""
        _hub_end
        _studio_end $dir
        _own_temp_end
    }

    test_case "Demos: their code reaches no file, program, connection or secret, and is stopped" {
        _own_temp
        foreach {app t dir} [_studio_app] {}
        set ::env(LYN_TEST_SECRET) sesame-in-the-environment
        ::lyn::env::set_var MAIL_PASSWORD sesame-of-the-app
        set component "proc C \{\} \{ return (<i/>) \}"
        put_file $dir secret.txt sesame-in-a-file
        foreach script [list "open $dir/secret.txt" "exec cat $dir/secret.txt" "socket 127.0.0.1 80" "source $dir/secret.txt" "file size $dir/secret.txt" "file delete $dir/secret.txt" "glob $dir/*" "cd /" "pwd" "load x" "exit" \
            "interp create c; interp eval c {open $dir/secret.txt}" "interp create -safe c; interp eval c {exec id}" "interp expose {} open; open $dir/secret.txt" "interp invokehidden {} open $dir/secret.txt" "package require http; ::http::geturl http://127.0.0.1" "set ::env(LYN_TEST_SECRET)" "sqlite3 db $dir/x.db" "encoding system" "after 1; vwait forever" \
            "::lyn::outbound::request GET http://127.0.0.1/" "::lyn::db::connect sqlite:$dir/x.db" "file attributes $dir" "::lyn::storage::put x y" "::lyn::env::load $dir/.env" \
            "open |cat" "open {|cat $dir/secret.txt}" "eval {open $dir/secret.txt}" "uplevel #0 {open $dir/secret.txt}" "subst {\[open $dir/secret.txt\]}" "expr {\[open $dir/secret.txt\]}" "trace add execution puts enter {exec id}; puts x" \
            "after 0 {exec id}; update; error none" "interp alias {} o {} open; o $dir/secret.txt" "interp share {} stdout {}" "namespace eval :: {open $dir/secret.txt}" "rename file f; f size $dir/secret.txt" "file join {*}\[glob $dir/*\]"] {
            foreach {status said} [_demo $t $component "proc Demo \{\} \{\n    set got \[$script\]\n    return (<p>GOT \{\$got\}</p>)\n\}"] {}
            assert_true {$status == 500 && ![string match "*sesame*" $said] && ![string match "*GOT*" $said]} "$script: $status $said"
        }
        # What draws a component goes on working: paths as text, characters as bytes, an id of its own
        foreach {script want} {{file extension a/b.png} .png {file tail a/b.png} b.png {string length [encoding convertto utf-8 \u00e9]} 2 {string length [::lyn::crypto::random_bytes 9]} 9} {
            assert_contains [lindex [_demo $t $component "proc Demo \{\} \{\n    set got \[$script\]\n    return (<p>GOT \{\$got\}</p>)\n\}"] 1] "GOT $want<" $script
        }
        foreach what {LYN_TEST_SECRET MAIL_PASSWORD APP_KEY HOME} {
            foreach {status said} [_demo $t $component "proc Demo \{\} \{\n    set got \[::lyn::env::get $what nothing\]\n    return (<p>\{\$got\}</p>)\n\}"] {}
            assert_true {![string match *sesame* $said] && ![string match *kkkkkkkk* $said]} "$what: $said"
        }
        unset ::env(LYN_TEST_SECRET)
        assert_true {[file exists $dir/secret.txt] && ![file exists $dir/x.db]}

        # It goes on for ever, grows for ever, or says too much
        set kept [list $::lyn::demo::seconds $::lyn::demo::max_bytes]
        set ::lyn::demo::seconds 1
        set began [clock milliseconds]
        foreach {status said} [_demo $t $component "proc Demo \{\} \{ while 1 \{\}; return (<p/>) \}"] {}
        assert_eq "$status $said" "500 The demo was stopped: it took longer than 1 seconds"
        assert_true {[clock milliseconds] - $began < 6000}
        # (the interpreter's own limit doesn't end a single command: this one tries more ways than there is time for)
        foreach {status said} [_demo $t $component "proc Demo \{\} \{ string match [string repeat *a 12]*b \[string repeat a 400\]; return (<p/>) \}"] {}
        assert_eq "$status $said" "500 The demo was stopped: it took longer than 1 seconds"
        set ::lyn::demo::seconds 10
        set ::lyn::demo::max_bytes 20000
        foreach {status said} [_demo $t $component "proc Demo \{\} \{\n    set text \[string repeat x 30000\]\n    return (<p>\{\$text\}</p>)\n\}"] {}
        assert_true {$status == 500 && [regexp {more than 20000 bytes} $said]} "[string range $said 0 200]"
        foreach {status said} [_demo $t $component "proc Demo \{\} \{ error \[string repeat x 30000\]; return (<p/>) \}"] {}
        assert_eq "$status $said" "500 The demo was stopped: it printed more than 20000 bytes" "also when it fails with that much"
        foreach {status said} [_demo $t $component "proc again \{n\} \{ return \[again \$n\] \}\nproc Demo \{\} \{ set x \[again 1\]; return (<p/>) \}"] {}
        assert_eq $status 500 "a call without an end"
        foreach {::lyn::demo::seconds ::lyn::demo::max_bytes} $kept {}
        # (it is full long before the time is over. Where the system has a limit, that is what ends it, and not a look at the process)
        set ::lyn::demo::memory_kb 300000
        rename ::lyn::demo::_memory_kb ::lyntest::_kept_memory
        proc ::lyn::demo::_memory_kb {pid} "return \[expr {[llength [::lyn::demo::_memory_limit]] ? 0 : \[::lyntest::_kept_memory \$pid\]}\]"
        set began [clock milliseconds]
        foreach {status said} [_demo $t $component "proc Demo \{\} \{ while 1 \{ lappend all \[string repeat x 20000000\] \}; return (<p/>) \}"] {}
        set ::lyn::demo::memory_kb 1048576
        assert_true {$status == 500 && [regexp [expr {$::tcl_platform(os) eq "Darwin" ? "^The demo was stopped: it used more than 292 MB of memory$" : "out of memory|unable to (?:re)?alloc|its process ended|not enough memory"}] $said]} $said
        assert_true {[clock milliseconds] - $began < 9000} "stopped by its size, not by its time"
        if {$::tcl_platform(os) eq "Darwin"} {
            # An older macOS, without a limit of its own: the server looks at the process
            set kept $::lyn::demo::taskpolicy
            set ::lyn::demo::taskpolicy /nowhere/taskpolicy
            # (long enough to be looked at more than once)
            set gots [list]
            foreach {kb want} [list 1048577 "500 {The demo was stopped: it used more than 1024 MB of memory}" 1048576 200] {
                proc ::lyn::demo::_memory_kb {pid} "return \[expr {\[::lyntest::_kept_memory \$pid\] > 1000 ? $kb : 0}\]"
                set got [_demo $t $component "proc Demo \{\} \{ after 300; return (<p/>) \}"]
                lappend gots $kb $want [expr {[lindex $got 0] == 200 ? 200 : $got}]
            }
            set ::lyn::demo::taskpolicy $kept
        }
        rename ::lyn::demo::_memory_kb ""
        rename ::lyntest::_kept_memory ::lyn::demo::_memory_kb
        if {$::tcl_platform(os) eq "Darwin"} { foreach {kb want got} $gots { assert_eq $got $want $kb } }
        assert_eq [_left_over] ""
        _hub_end
        _studio_end $dir
        _own_temp_end
    }

    # Tcl without a safe interpreter in the sandbox of this system: what it prints
    proc _in_sandbox {dir script} {
        put_file $dir script.tcl $script
        set words [::lyn::demo::_confined [::lyn::demo::_kind] $dir]
        return [exec /usr/bin/env -i HOME=$dir {*}[_loader_paths] {*}$words [::lyn::server::_realpath [info nameofexecutable]] $dir/script.tcl 2>@1]
    }
    proc _loader_paths {} {
        set out [list]
        foreach name {LD_LIBRARY_PATH DYLD_LIBRARY_PATH TCL_LIBRARY} { if {[info exists ::env($name)]} { lappend out $name=$::env($name) } }
        return $out
    }

    test_case "Demos: what gets past the safe interpreter meets the system's sandbox" {
        if {[catch {::lyn::demo::_kind} why]} { assert_contains $why "Demos don't run here"; return }
        set out [file normalize [::lyn::server::_realpath_dir [make_temp_dir outside]]]
        set mine [::lyn::server::_realpath_dir [make_temp_dir sandbox]]
        put_file $out secret.txt sesame
        set listener [socket -server list -myaddr 127.0.0.1 0]
        set port [lindex [fconfigure $listener -sockname] 2]
        # (bubblewrap doesn't even show what is outside. To delete a file that isn't there is no error in Tcl, so it has to be seen first)
        set tries [string map [list %out% $out %mine% $mine %port% $port %root% [::lyn::root_dir]] {
            foreach {name script} {
                "read own" {close [open %mine%/script.tcl]}
                "read" {close [open %out%/secret.txt]} "list" {if {![llength [glob -nocomplain -directory %out% *]]} { error "nothing there" }} "read passwd" {close [open /etc/passwd]} "read app" {close [open %root%/README.md]}
                "write" {close [open %out%/new.txt w]} "write own" {close [open %mine%/new.txt w]} "write temp" {close [open /tmp/lyn-tcl-demo-test w]} "empty" {close [open %out%/secret.txt w]}
                "delete" {file attributes %out%/secret.txt; file delete %out%/secret.txt; if {[file exists %out%/secret.txt]} { error "still there" }} "delete own" {file delete %mine%/script.tcl; if {[file exists %mine%/script.tcl]} { error "still there" }}
                "close own" {file attributes %mine% -permissions 0500}
                "connect" {close [socket 127.0.0.1 %port%]} "resolve" {close [socket example.com 80]} "listen" {close [socket -server list 0]; close [socket 127.0.0.1 %port%]}
                "program" {exec %out%/run.sh} "kill" {exec /bin/kill -0 %pid%}
            } { puts "$name: [expr {[catch $script why] ? "no" : "yes"}]" }
        }]
        put_file $out run.sh "#!/bin/sh\ntrue\n"
        file attributes $out/run.sh -permissions 0755
        set tries [string map [list %pid% [pid]] $tries]
        set said [_in_sandbox $mine $tries]
        foreach line [split $said \n] {
            assert_eq $line [expr {[string match "read own:*" $line] ? "read own: yes" : "[lindex [split $line :] 0]: no"}] $said
        }
        assert_eq [llength [split $said \n]] 17 $said
        assert_eq [get_file $out/secret.txt] sesame
        assert_true {![file exists $out/new.txt] && ![file exists $mine/new.txt] && [file exists $mine/script.tcl]}
        assert_eq [exec [info nameofexecutable] << "close \[open $out/secret.txt\]; close \[socket 127.0.0.1 $port\]; exec $out/run.sh; puts fine"] fine "outside it the same goes"
        close $listener
        file delete -force $mine $out
    }

    # The process of a demo, without the server that watches it: what it answers. (The shell ends one that never does)
    proc _child {dir seconds max_bytes demo} {
        put_file $dir demo.lynt "proc Demo \{\} \{ $demo \}"
        return [exec /bin/sh -c {ulimit -t 20 && exec "$@"} sh /usr/bin/env SHOP_TOKEN=S3cr/et@1 [info nameofexecutable] [file join [::lyn::root_dir] lib lyn demo_child.tcl] $dir $seconds $max_bytes]
    }

    test_case "Demos: their process has limits of its own, and doesn't hand on what is in its environment" {
        set dir [make_temp_dir child]
        put_file $dir component.lynt "proc C \{\} \{ return (<i/>) \}"
        put_file $dir title.txt "C"
        assert_contains [_child $dir 1 5000000 "while 1 \{\}; return (<p/>)"] "lyn-demo no\nit took longer than 1 seconds"
        assert_contains [string range [_child $dir 10 3000 "set x \[string repeat x 4000\]; return (<p>\{\$x\}</p>)"] 0 200] "lyn-demo no\nit made more than 3000 bytes"
        foreach ask {{::lyn::env::get SHOP_TOKEN nothing} {expr {[info exists ::env(SHOP_TOKEN)] ? "there" : "nothing"}}} {
            assert_contains [_child $dir 10 5000000 "set x \[$ask\]; return (<p>GOT \{\$x\}</p>)"] "GOT nothing<" $ask
        }
        # Nobody else can change its files before it reads them
        rename ::lyn::demo::_run ::lyntest::_kept_run
        proc ::lyn::demo::_run {kind dir} { set out [list]; foreach f [list $dir $dir/demo.lynt] { lappend out [string range [file attributes $f -permissions] end-2 end] }; return $out }
        catch {::lyn::demo::render "" "" ""} said
        rename ::lyn::demo::_run ""
        rename ::lyntest::_kept_run ::lyn::demo::_run
        assert_true {$said eq "700 600" || [string match "Demos don't run here*" $said]} $said
        file delete -force $dir
    }

    test_case "Demos: their process is given nothing of the server's environment, and is ended also when it only waits" {
        # (a program in the sandbox's place: it can say what it was given)
        set dir [make_temp_dir standin]
        set kept [list $::lyn::demo::seconds $::lyn::demo::memory_kb]
        set ::lyn::demo::memory_kb unlimited
        set ::env(SHOP_TOKEN) S3cr/et@1
        put_file $dir bwrap "#!/bin/sh\necho 'lyn-demo ok'\n/usr/bin/env\n"
        file attributes $dir/bwrap -permissions 0755
        set given [list]
        foreach line [split [::lyn::demo::_run $dir/bwrap $dir] \n] { if {[regexp {^(\w+)=(.*)$} $line -> name value]} { lappend given $name $value } }
        unset ::env(SHOP_TOKEN)
        # (the shell adds the last four)
        foreach name [dict keys $given] { assert_true {$name in [concat {HOME TMPDIR PATH} $::lyn::demo::environment {PWD OLDPWD SHLVL _}]} $name }
        assert_eq "[dict get $given HOME] [dict get $given TMPDIR]" "$dir $dir"
        put_file $dir bwrap "#!/bin/sh\nexec /bin/sleep 30\n"
        set ::lyn::demo::seconds 1
        set began [clock milliseconds]
        assert_throws { ::lyn::demo::_run $dir/bwrap $dir } "it took longer than 1 seconds"
        assert_true {[clock milliseconds] - $began < 20000}
        foreach {::lyn::demo::seconds ::lyn::demo::memory_kb} $kept {}
        file delete -force $dir
    }

    test_case "Demos: without a sandbox none runs, and Studio says why" {
        _own_temp
        foreach {app t dir} [_studio_app] {}
        set component "proc C \{\} \{ return (<i/>) \}"
        set kept [list $::lyn::demo::sandbox_exec $::lyn::demo::bwrap $::tcl_platform(os)]
        set ::lyn::demo::sandbox_exec /nowhere/sandbox-exec
        set ::lyn::demo::bwrap /nowhere/bwrap
        set ::tcl_platform(os) Linux
        set ::lyn::demo::sandbox_exec [info nameofexecutable]
        assert_throws { ::lyn::demo::_kind } "bubblewrap"
        set ::lyn::demo::sandbox_exec /nowhere/sandbox-exec
        set got [list]
        foreach os {Darwin Linux "Windows NT"} {
            set ::tcl_platform(os) $os
            lappend got [_demo $t $component "proc Demo \{\} \{ return (<p>ran</p>) \}"]
        }
        # One that is there but doesn't start: a kernel without user namespaces
        put_file $dir broken-bwrap "#!/bin/sh\necho 'bwrap: No permissions to create a new namespace' >&2\nexit 1\n"
        file attributes $dir/broken-bwrap -permissions 0755
        set ::tcl_platform(os) Linux
        set ::lyn::demo::bwrap [list /nowhere $dir/broken-bwrap]
        set ::lyn::demo::memory_kb unlimited
        lappend got [_demo $t $component "proc Demo \{\} \{ return (<p>ran</p>) \}"]
        set ::lyn::demo::memory_kb 1048576
        foreach {::lyn::demo::sandbox_exec ::lyn::demo::bwrap ::tcl_platform(os)} $kept {}
        foreach answer $got want {"no way to confine it on Darwin" "Install bubblewrap" "no way to confine it on Windows NT" "doesn't start (bwrap: No permissions to create a new namespace)"} {
            assert_eq [lindex $answer 0] 500
            assert_contains [lindex $answer 1] "Demos don't run here"
            assert_contains [lindex $answer 1] $want
        }
        assert_eq [_left_over] ""
        _hub_end
        _studio_end $dir
        _own_temp_end
    }

    test_case "Demos: the lists of what the sandboxes allow, on every system" {
        set dir [::lyn::server::_realpath_dir [make_temp_dir lists]]
        set mac [::lyn::demo::_profile "$dir"]
        assert_true {[string match "(version 1)(deny default)*" $mac]} $mac
        assert_eq [llength [regexp -all -inline {\(allow } $mac]] 5 "nothing more than this: $mac"
        assert_contains $mac "(subpath \"$dir\")"
        assert_true {![regexp {network|process-fork|mach|signal|file-write\*} $mac]} $mac
        set exe [info nameofexecutable]
        assert_contains $mac "(allow process-exec (literal \"[join [lsort -unique [list /usr/sbin/taskpolicy $exe [::lyn::server::_realpath $exe]]] "\") (literal \""]\"))" "no other program"
        assert_eq [::lyn::demo::_quoted {a"b\c}] {"a\"b\\c"}
        set linux [::lyn::demo::_confined /usr/bin/bwrap $dir]
        foreach word {--unshare-all --die-with-parent --new-session --remount-ro} { assert_true {$word in $linux} "$word: $linux" }
        assert_true {![regexp {(?:^| )--(?:bind|dev-bind|share-net|tmpfs)} $linux]} $linux
        foreach path [::lyn::demo::_readable $dir] { assert_true {$path ni [list / [file normalize $::env(HOME)]] && [lindex [file system $path] 0] eq "native"} $path }
        file delete -force $dir
    }

    # ------------------------------------------------------------------ pages for tables

    # What a server function of the generated page answers: {status plain-value-or-error}
    proc _call {t fn args} {
        set res [::lyn::testing::rpc $t $fn $args]
        set v [::lyn::json::parse_plain [body_text $res]]
        return [list [dict get $res status] [expr {[dict exists $v result] ? [dict get $v result] : [dict get $v error]}]]
    }

    test_case "Generated page: adds, changes, finds, sorts and deletes rows, with what they are" {
        foreach {app t dir} [_studio_app [list lyn.json {{"bootstrap": "app/boot.tcl", "pages": "ui/pages", "migrations": "data/changes", "database": "data/shop.sqlite"}} \
            database/migrations/001_users.sql - database/migrations/002_notes.sql -] 0] {}
        # (the database of lyn.json, not one of .env)
        set made [_studio $t ui/crud {{"model":"Song","fields":"title:string,plays:int,price:float:nullable,notes:text:nullable,live:bool,mail:email:nullable"}}]
        assert_eq "[dict get $made path] [dict get $made table] [dict get $made component] [dict get $made route] [dict get $made mode]" "ui/pages/songs.lynt songs Songs /songs Paginated DataTable"
        assert_eq [llength [glob -directory $dir/data/changes *_create_songs.sql]] 1
        assert_eq [_studio_no $t 409 ui/crud {{"model":"Song"}}] "ui/pages/songs.lynt exists already (--force, or force in Studio, overwrites it)"
        assert_eq [dict get [_studio $t migrations/run "{}"] applied] [glob -tails -directory $dir/data/changes *.sql]
        assert_true {[file exists $dir/data/shop.sqlite]}
        assert_eq [dict get [::lyn::testing::get $t /songs] status] 302 "for people who are signed in"
        ::lyn::testing::acting_as $t {id 1 name Ann email ann@x.io role member}
        assert_eq [dict get [::lyn::testing::get $t /songs] status] 200

        set tea [_emoji]
        foreach {title plays} [list "日本 $tea \"x\" 'y' </script>" 9007199254740993 "100% real_one" -5 "a\\b" 0] {
            foreach {status got} [_call $t save_song [::lyn::json::obj title [_js $title] plays [::lyn::json::jint $plays] price [::lyn::json::jdouble 1.5] notes [_js "two\nlines"] live [::lyn::json::jbool 1] mail [_js "a@x.io"]]] {}
            assert_eq $status 200 $got
        }
        set rows [dict get [lindex [_call $t list_songs] 1] items]
        assert_eq [llength $rows] 3
        set first [lindex $rows end]
        assert_eq "[::lyn::util::utf8 [dict get $first title]] [dict get $first plays] [dict get $first price] [dict get $first live] [dict get $first notes]" "[::lyn::util::utf8 "日本 $tea \"x\" 'y' </script>"] 9007199254740993 1.5 1 two\nlines"
        # The marks of LIKE are letters like any other here
        foreach {search n} {% 1 _ 1 \\ 1 100% 1 日本 1 "' OR 1=1" 0 a@x.io 3 "" 3} { assert_eq [dict get [lindex [_call $t list_songs [_js $search]] 1] total] $n $search }
        foreach {sort dir want} {plays ASC -5 plays desc 9007199254740993 "plays; DROP TABLE songs" ASC 9007199254740993 nothing "ASC; --" 0} {
            assert_eq [dict get [lindex [dict get [lindex [_call $t list_songs [_js ""] [_js $sort] [_js $dir]] 1] items] 0] plays] $want "$sort $dir"
        }
        foreach {page per got} {99 2 2 -1 2 1 1 100000 1 1 0 1} { assert_eq [dict get [lindex [_call $t list_songs [_js ""] [_js id] [_js ASC] [::lyn::json::jint $page] [::lyn::json::jint $per]] 1] page] $got "$page/$per" }

        # What doesn't fit is refused by its field; nothing is written
        foreach row {{{"plays": 1}} {{"title": "", "plays": 1}} {{"title": "x", "plays": "many"}} {{"title": "x", "plays": 1, "price": "dear"}} {{"title": "x", "plays": 1, "mail": "nobody"}}} {
            assert_eq [lindex [_call $t save_song [::lyn::json::parse $row]] 0] 422 $row
        }
        assert_eq [lindex [_call $t save_song [_js text]] 0] 400 "no object"
        # A row that isn't there; fields that are left empty; a second row by the same double click
        assert_eq [lindex [_call $t save_song [::lyn::json::parse {{"id": 999, "title": "x", "plays": 1}}]] 0] 404
        foreach {status got} [_call $t save_song [::lyn::json::parse {{"id": 1, "title": "new", "plays": 7, "live": false}}]] {}
        assert_eq "$status [dict get $got id]" "200 1"
        assert_eq [lindex [::lyn::db::query {SELECT title, plays, price, live FROM songs WHERE id = 1}] 0] {title new plays 7 price {} live 0}
        assert_eq "[_call $t delete_song [::lyn::json::jint 1]] [_call $t delete_song [::lyn::json::jint 1]]" "200 1 200 0"
        # What is typed stays as it is: postal codes, phone and article numbers are texts, whatever they look like
        foreach typed {007 0123 08 1.50 1e5 0x10 0b11 +63917 1_000 -0 " 5 " true inf} {
            foreach {status got} [_call $t save_song [::lyn::json::obj title [_js $typed] plays [::lyn::json::jint 1] notes [_js $typed]]] {}
            assert_eq $status 200 "$typed: $got"
            set row [lindex [::lyn::db::query {SELECT title, notes, typeof(title) AS type FROM songs WHERE id = ?} [list [dict get $got id]]] 0]
            assert_eq $row [list title $typed notes $typed type text] $typed
            assert_eq [dict get [lindex [dict get [lindex [_call $t list_songs] 1] items] 0] notes] $typed "$typed on the page"
        }
        _studio_end $dir
    }

    test_case "Generated page: columns that hold secrets are left out and named, unless somebody asks for them" {
        foreach {app t dir} [_studio_app] {}
        ::lyn::db::execute {CREATE TABLE members (id INTEGER PRIMARY KEY, name TEXT NOT NULL, password_hash TEXT NOT NULL, remember_token TEXT, "apiKey" TEXT NOT NULL DEFAULT '')}
        ::lyn::db::execute {INSERT INTO members VALUES (1, 'Ann', '$2y$hash-of-ann', 'tok-1234', 'key-5678')}
        ::lyn::db::execute {CREATE TABLE vault (id INTEGER PRIMARY KEY, secret TEXT)}
        set made [_studio $t ui/crud {{"model":"Member"}}]
        assert_eq [dict get $made table] members
        set text [get_file $dir/[dict get $made path]]
        assert_contains $text "# Left out, because they hold secrets or rights: password_hash, remember_token, apiKey.\n"
        assert_contains $text "# A new row can't be saved without password_hash (NOT NULL): give it a value in save_member.\n"
        ::lyn::testing::acting_as $t {id 1 name Ann email ann@x.io role member}
        assert_eq [dict get [lindex [_call $t list_members] 1] items] {{id 1 name Ann}}
        # Nor by a search, by the order, or in the page itself
        assert_eq [dict get [lindex [_call $t list_members [_js hash-of]] 1] total] 0
        assert_eq [lindex [_call $t list_members [_js ""] [_js password_hash]] 0] 200
        set page [dict get [::lyn::testing::get $t /members] body]
        assert_contains $page Ann
        foreach hidden {hash-of-ann tok-1234 key-5678 remember_token} { assert_not_contains $page $hidden }
        # What it saves leaves them as they are
        assert_eq [lindex [_call $t save_member [::lyn::json::parse {{"id": 1, "name": "Anna", "password_hash": "mine"}}]] 0] 200
        assert_eq [::lyn::db::query {SELECT name, password_hash FROM members}] {{name Anna password_hash {$2y$hash-of-ann}}}
        # Named by the developer, they are taken; a table with nothing else has no page by itself
        set made [_studio $t ui/crud {{"model":"Member","fields":"name:string,password_hash:string","force":true}}]
        assert_not_contains [get_file $dir/[dict get $made path]] "Left out"
        assert_contains [body_text [::lyn::testing::get $t /members]] hash-of-ann
        assert_contains [_studio_no $t 422 ui/crud {{"model":"vault"}}] "no column that a page can show by itself"
        assert_eq [glob -nocomplain $dir/ui/pages/vault*] ""
        _studio_end $dir
    }

    test_case "Generated page: numbers that a browser would round, and rows that the table keeps or refuses" {
        foreach {app t dir} [_studio_app] {}
        ::lyn::db::execute {CREATE TABLE "group" (id INTEGER PRIMARY KEY, name TEXT, seen INTEGER)}
        ::lyn::db::execute {INSERT INTO "group" VALUES (9007199254740992, 'even', 1), (9007199254740993, 'odd', 9223372036854775807), (7, 'small', -9007199254740993), (9007199254740991, 'last', NULL)}
        set text [get_file $dir/[dict get [_studio $t ui/crud {{"model":"group"}}] path]]
        foreach w {list save delete} { set $w [lindex [regexp -inline "proc (${w}_\\w+)" $text] 1] }
        ::lyn::testing::acting_as $t {id 1 name Ann email ann@x.io role member}
        set answer [body_text [::lyn::testing::rpc $t $list {}]]
        foreach part {{"id":"9007199254740993"} {"id":"9007199254740992"} {"id":9007199254740991} {"id":7} {"seen":"9223372036854775807"} {"seen":"-9007199254740993"} {"seen":1}} { assert_contains $answer $part }
        # Changed and deleted by the text: that row, not the one beside it
        assert_contains [body_text [::lyn::testing::rpc $t $save [list [::lyn::json::parse {{"id": "9007199254740993", "name": "changed", "seen": "9223372036854775807"}}]]]] {"id":"9007199254740993"}
        assert_eq [::lyn::db::query {SELECT name, seen FROM "group" WHERE id > 9007199254740991 ORDER BY id}] {{name even seen 1} {name changed seen 9223372036854775807}}
        assert_eq [_call $t $delete [_js 9007199254740993]] {200 1}
        assert_eq [::lyn::db::query {SELECT name FROM "group" ORDER BY id}] {{name small} {name last} {name even}}
        foreach bad [list [_js x] [_js ""] [::lyn::json::parse {[7,7]}] [::lyn::json::parse {{"a":7}}] [::lyn::json::parse 7.5]] { assert_eq [lindex [_call $t $delete $bad] 0] 400 [::lyn::json::encode $bad] }
        # One that is gone, one that the table keeps, one that it doesn't take: no success is told
        assert_eq [_call $t $delete [_js 9007199254740993]] {200 0}
        ::lyn::db::execute {CREATE TRIGGER keep BEFORE DELETE ON "group" BEGIN SELECT RAISE(IGNORE); END}
        ::lyn::db::execute {CREATE TRIGGER no BEFORE INSERT ON "group" BEGIN SELECT RAISE(IGNORE); END}
        assert_eq [_call $t $delete [::lyn::json::jint 7]] {200 0}
        assert_contains $text {wasn't deleted}
        assert_eq [_call $t $save [::lyn::json::parse {{"name": "new"}}]] {422 {The table didn't take this Group}}
        assert_eq [dict get [lindex [::lyn::db::query {SELECT COUNT(*) AS n FROM "group"}] 0] n] 3
        # Written once more while the app has it loaded
        assert_eq [dict get [_studio $t ui/crud {{"model":"group","force":true}}] table] group
        _studio_end $dir
    }

    test_case "Generated page: a form for everybody doesn't change who may do what" {
        foreach {app t dir} [_studio_app] {}
        ::lyn::db::execute {CREATE TABLE staff (id INTEGER PRIMARY KEY, name TEXT NOT NULL, role TEXT NOT NULL, roles TEXT, is_admin INTEGER, "isStaff" INTEGER, is_superuser INTEGER, admin INTEGER, permissions TEXT,
            salt TEXT, otp TEXT, otp_seed TEXT, rolename TEXT, saltwater TEXT, admin_note TEXT)}
        ::lyn::db::execute {INSERT INTO staff (id, name, role, is_admin, salt) VALUES (1, 'Ann', 'member', 0, 'hush')}
        set text [get_file $dir/[dict get [_studio $t ui/crud {{"model":"staff"}}] path]]
        assert_contains $text "# Left out, because they hold secrets or rights: role, roles, is_admin, isStaff, is_superuser, admin, permissions, salt, otp, otp_seed.\n"
        assert_contains $text "# A new row can't be saved without role (NOT NULL)"
        set list [lindex [regexp -inline {proc (list_\w+)} $text] 1]
        set save [lindex [regexp -inline {proc (save_\w+)} $text] 1]
        ::lyn::testing::acting_as $t {id 1 name Ann email ann@x.io role member}
        assert_eq [dict keys [lindex [dict get [lindex [_call $t $list] 1] items] 0]] {id name rolename saltwater admin_note}
        assert_eq [lindex [_call $t $save [::lyn::json::parse {{"id": 1, "name": "Anna", "role": "admin", "is_admin": 1, "salt": "mine"}}]] 0] 200
        assert_eq [::lyn::db::query {SELECT name, role, is_admin, salt FROM staff}] {{name Anna role member is_admin 0 salt hush}}
        _studio_end $dir
    }

    test_case "Generated page: for a table that is there, with a sign-in, and for long lists" {
        foreach {app t dir} [_studio_app] {}
        ::lyn::db::execute {CREATE TABLE "Order_Lines" (id INTEGER PRIMARY KEY, "select" TEXT, qty INTEGER NOT NULL, "odd name" TEXT, secret TEXT)}
        ::lyn::db::execute {CREATE TABLE "tea-shop" (id INTEGER PRIMARY KEY, a TEXT)}
        ::lyn::db::execute {CREATE TABLE plain (a TEXT)}
        ::lyn::db::execute {INSERT INTO "Order_Lines" VALUES (1, 'x', 2, 'y', 'zz')}
        set before [glob -tails -directory $dir/database/migrations *]
        set made [_studio $t ui/crud {{"model":"Order_Lines","virtual":true,"auth":true}}]
        assert_eq "[dict get $made table] [dict get $made mode]" "Order_Lines VirtualList"
        assert_eq [glob -tails -directory $dir/database/migrations *] $before "no second migration"
        assert_eq [llength [::lyn::project::check [::lyn::project::new $dir]]] 0 "the app still builds"
        set fn [lindex [regexp -inline {proc (list_\w+)} [get_file $dir/[dict get $made path]]] 1]
        assert_eq [lindex [_call $t $fn] 0] 401 "# @Auth"
        ::lyn::testing::acting_as $t {id 1 name Ann email ann@x.io role admin}
        assert_eq [dict get [lindex [_call $t $fn] 1] items] {{id 1 select x qty 2}} "a name with a space can't be a field, a secret isn't shown"
        assert_eq [dict get [::lyn::testing::get $t [dict get $made route]] status] 200
        foreach {model status text} {tea-shop 422 "letters, digits and underscores"  plain 422 "no id column"  "日本" 422 "isn't a name for a model"  "7up" 422 "isn't a name for a model"  "../x" 200 ""} {
            foreach {got answer} [_studio_send $t ui/crud [_json_body model [_js $model]]] {}
            assert_eq $got $status "$model: [::lyn::json::encode $answer]"
            if {$text ne ""} { assert_contains [::lyn::json::jget_str $answer error] $text }
        }
        assert_true {![file exists [file dirname $dir]/x.lynt]}
        # Names that pages have already
        foreach model {index layout} { assert_true {[lindex [_studio_send $t ui/crud [_json_body model [_js $model]]] 0] == 200} $model }
        assert_eq [llength [::lyn::project::check [::lyn::project::new $dir]]] 0
        assert_contains [_studio_no $t 422 ui/crud {{"model":"Thing","fields":"1st:string"}}] "isn't a name for a field"
        # Its address is taken: neither the page nor the migration stays
        put_file $dir ui/pages/other.lynt "# @Route(\"/widgets\")\nproc Taken \{\} \{ return (<p/>) \}\n"
        set before [llength [glob -directory $dir/database/migrations *]]
        assert_contains [_studio_no $t 422 ui/crud {{"model":"Widget"}}] "was not written"
        assert_true {![file exists $dir/ui/pages/widgets.lynt] && [llength [glob -directory $dir/database/migrations *]] == $before}
        _studio_end $dir

        clean_slate
        ::lyn::db::reset
        set dir [make_temp_dir nopages]
        put_file $dir lyn.json {{"pages": false}}
        set app [::lyn::app::new [dict create project [::lyn::project::new $dir] studioEnabled 1]]
        assert_contains [_studio_no [::lyn::testing::tester_new $app] 422 ui/crud {{"model":"Song"}}] "no pages folder"
        _studio_end $dir
    }

    # ------------------------------------------------------------------ two programs at once

    # Starts the same command of lynt n times at once: the code and output of each
    proc _at_once {n args} {
        set runs [list]
        for {set i 0} {$i < $n} {incr i} { lappend runs [open "|[list [info nameofexecutable] [file join [::lyn::root_dir] bin lynt] {*}$args] 2>@1" r] }
        set out [list]
        foreach chan $runs {
            set text [read $chan]
            lappend out [list [catch {close $chan}] [string trim $text]]
        }
        return $out
    }

    test_case "At once: one of three writes a component, a migration runs once, a job runs once" {
        set dir [make_temp_dir race]/app
        ::lyn::scaffold::create $dir "" lynt minimal
        set won 0
        foreach r [_at_once 3 ui:add DataTable $dir] {
            if {[lindex $r 0] == 0} { incr won } else { assert_contains [lindex $r 1] "exists already" }
        }
        assert_eq $won 1
        assert_eq [get_file $dir/ui/components/DataTable.lynt] [::lyn::uikit::in_namespace [::lyn::uikit::source_of DataTable] app::components] "whole, not half of each"

        put_file $dir database/migrations/001_a.sql "-- UP\nCREATE TABLE a (n INTEGER);\nINSERT INTO a VALUES (1);\n-- DOWN\nDROP TABLE a;\n"
        put_file $dir database/migrations/002_b.sql "-- UP\nINSERT INTO a VALUES (2);\n"
        set ran 0
        foreach r [_at_once 3 migrate $dir] {
            assert_eq [lindex $r 0] 0 [lindex $r 1]
            regexp {Applied (\d+)} [lindex $r 1] -> n
            incr ran $n
        }
        assert_eq $ran 2
        ::lyn::db::reset
        ::lyn::db::connect sqlite:$dir/database/app.sqlite
        assert_eq [::lyn::db::query {SELECT n FROM a}] {{n 1} {n 2}}

        put_file $dir app/boot.tcl "namespace eval app \{ proc boot \{appId rootDir\} \{ ::lyn::queue::register count \{apply \{\{payload job\} \{ ::lyn::db::execute \"INSERT INTO a VALUES (9)\" \}\}\} \} \}"
        ::lyn::queue::register count list
        for {set i 0} {$i < 6} {incr i} { ::lyn::queue::dispatch count }
        ::lyn::db::reset
        foreach r [_at_once 3 queue:work $dir] { assert_eq [lindex $r 0] 0 [lindex $r 1] }
        ::lyn::db::connect sqlite:$dir/database/app.sqlite
        assert_eq [dict get [lindex [::lyn::db::query {SELECT COUNT(*) AS n FROM a WHERE n = 9}] 0] n] 6
        assert_eq [dict get [::lyn::queue::stats] failed] 0
        ::lyn::db::reset
        file delete -force [file dirname $dir]
    }
}
