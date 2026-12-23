# tests/test_pages.tcl — The pages of Studio and the Admin Console as a person uses them, with what Lyn Tcl really answers.
#
# The pages and the cases (test/pages: pages.js, access.js and activity.js, in the small DOM of dom.js) are lyn-php's, unchanged,
# so the app of shop.tcl has the same things in it. smoke.js, also lyn-php's, opens every view with the answers of this app and of
# one with nothing in it. activity.js and smoke.js run once more in jsdom, which reads and writes HTML the way a browser does:
# `npm ci --ignore-scripts` brings it, and CI has it.

source [file join $_tests_dir contract.tcl]
source [file join $_tests_dir shop.tcl]

namespace eval ::lyntest {
    proc _pages_dir {} { return [file join [::lyn::root_dir] test pages] }
    # The DOMs there are: "" (dom.js), and jsdom when it is installed
    proc _doms {} {
        if {[file isdirectory [file join [::lyn::root_dir] node_modules jsdom]]} { return [list "" ./jsdom.js] }
        if {[info exists ::env(CI)]} { error "CI has jsdom: npm ci --ignore-scripts" }
        return [list ""]
    }
    # {exit code, output} of one of the scripts
    proc _page_script {dom args} {
        if {$dom ne ""} { set ::env(LYN_TEST_DOM) $dom }
        set rc [catch {exec node {*}$args 2>@1} said]
        unset -nocomplain ::env(LYN_TEST_DOM)
        return [list $rc $said]
    }
    # The names of a file's cases
    proc _page_cases {file} {
        set names [list]
        foreach {_ name} [regexp -all -inline -line {^ {2,4}async (\w+)\(\) \{$} [get_file [file join [_pages_dir] $file]]] { lappend names $name }
        assert_true {[llength $names] > 10} "$file has its cases"
        return $names
    }
    proc _use_pages {dom answers only names} {
        foreach {rc said} [_page_script $dom [file join [_pages_dir] pages.js] [file join [::lyn::root_dir] resources ui] $answers {*}$only] break
        set seen [list]; set wrong [list]
        foreach line [split $said \n] {
            if {[catch {::lyn::json::parse_plain $line} case]} { lappend wrong $line; continue }
            lappend seen [dict get $case name]
            if {![dict get $case ok]} { lappend wrong "[dict get $case name]: [dict get $case message]" }
        }
        assert_eq [join $wrong \n] "" $dom
        assert_eq [lsort $seen] [lsort $names] "every case ran"
    }
    proc _write_answers {dir answers} {
        set out [dict create]
        dict for {side actions} $answers { dict set out $side [::lyn::json::jobj $actions] }
        return [put_file $dir answers.json [::lyn::json::encode [::lyn::json::jobj $out]]]
    }

    # A typed answer with something put in at a path of names and positions
    proc _put_in {v path new} {
        if {![llength $path]} { return $new }
        set rest [lrange $path 1 end]
        if {[::lyn::json::jtype $v] eq "array"} {
            set items [::lyn::json::jval $v]
            return [::lyn::json::jarr [lreplace $items [lindex $path 0] [lindex $path 0] [_put_in [lindex $items [lindex $path 0]] $rest $new]]]
        }
        set fields [::lyn::json::jval $v]
        dict set fields [lindex $path 0] [_put_in [::lyn::json::jget $v [lindex $path 0]] $rest $new]
        return [::lyn::json::jobj $fields]
    }

    # What the pages can show and Lyn Tcl has no way to say: a task's time zone, a mail's copies, who it answers to and its attachments.
    # The cases look for them, so they are put in, as the API's document describes them
    proc _complete {studio} {
        set texts [list apply {{args} { set out [list]; foreach a $args { lappend out [::lyn::json::jstr $a] }; return [::lyn::json::jarr $out] }}]
        dict set studio schedules [_put_in [dict get $studio schedules] {tasks 0 timezone} [_js Asia/Tokyo]]
        dict set studio schedules [_put_in [dict get $studio schedules] {tasks 2 problem} [_js "Invalid cron expression"]]
        set at 0
        foreach m [::lyn::json::jval [::lyn::json::jget [dict get $studio mail] messages]] {
            set action mail/message?id=[::lyn::json::jget_str $m id]
            set whole [dict get $studio $action]
            if {[::lyn::json::jget_str $m status] eq "failed"} {
                dict set studio mail [_put_in [dict get $studio mail] [list messages $at transport] [_js custom]]
            } else {
                foreach {field value} [list cc [{*}$texts cy@example.com] bcc [{*}$texts di@example.com] recipients [::lyn::json::jint 4] transport [_js memory] replyTo [_js "Desk <desk@example.com>"] \
                    headers [::lyn::json::jarr [list [::lyn::json::obj name [_js X-Order] value [_js 7]]]] \
                    attachments [::lyn::json::jarr [list [::lyn::json::obj name [_js invoice.pdf] type [_js application/pdf] bytes [::lyn::json::jint 23]]]]] {
                    set whole [_put_in $whole [list $field] $value]
                    if {$field in {recipients transport}} { dict set studio mail [_put_in [dict get $studio mail] [list messages $at $field] $value] }
                }
                dict set studio $action $whole
            }
            incr at
        }
        # (a case takes any "()" on the page for a namespace that is missing)
        set label [::lyn::json::jget_str [::lyn::json::jget [dict get $studio overview] text] crudAuthLabel]
        dict set studio overview [_put_in [dict get $studio overview] {text crudAuthLabel} [_js [string map {() ""} $label]]]
        # (each compiler has its own words for this)
        set at 0
        foreach p [::lyn::json::jval [::lyn::json::jget [dict get $studio diagnostics] problems]] {
            if {[string match *Broken* [::lyn::json::jget_str $p file]]} {
                dict set studio diagnostics [_put_in [dict get $studio diagnostics] [list problems $at message] [_js "<div> is never closed: [::lyn::json::jget_str $p message]"]]
            }
            incr at
        }
        return $studio
    }

    test_case "The shared pages, used with the answers of an app that has everything" {
        set answers [shop::answers]
        set dir [make_temp_dir pages]
        set file [_write_answers $dir $answers]
        assert_not_contains [get_file $file] S3cr "no password in any answer"
        dict set answers studio [_complete [dict get $answers studio]]
        # (a case takes any two opening braces for a token of the page's; here it also starts the parameters of a proc)
        dict set answers admin docs [::lyn::json::parse [regsub -all {\x7b\x7b(?=\w+(?::\w+)? )} [::lyn::json::encode [dict get $answers admin docs]] "\x7b \x7b"]]
        set file [_write_answers $dir $answers]
        set activity [_page_cases activity.js]
        _use_pages "" $file {} [concat [_page_cases pages.js] [_page_cases access.js] $activity]
        foreach dom [lrange [_doms] 1 end] { _use_pages $dom $file activity $activity }
        file delete -force $dir
    }

    # {exit code, how many views, what it said}
    proc _smoke {dir answers {dom ""}} {
        foreach {rc said} [_page_script $dom [file join [_pages_dir] smoke.js] [_write_answers $dir $answers] [file join [::lyn::root_dir] resources ui]] break
        set views 0
        regexp -line {^([0-9]+) views, nothing wrong$} $said -> views
        return [list $rc $views $said]
    }

    test_case "Every view of Studio and the Admin Console opens, and an answer that is missing is noticed" {
        set answers [shop::answers]
        set dir [make_temp_dir pages]
        foreach dom [_doms] {
            foreach {rc views said} [_smoke $dir $answers $dom] break
            assert_eq $rc 0 $said
            assert_true {$views >= 85} "all its views: $views"
        }
        dict unset answers studio mail
        foreach {rc _ said} [_smoke $dir $answers] break
        assert_eq $rc 1
        assert_contains $said "studio activity/mail: there is no answer for mail"
        file delete -force $dir
    }

    test_case "Every view of an app with nothing in it: no database, and an empty one" {
        foreach database {"" empty.sqlite3} {
            foreach {answers t dir} [shop::nothing $database] break
            if {$database ne ""} { assert_eq [::lyn::db::query {SELECT name FROM sqlite_master}] "" "reading made no table" }
            foreach dom [_doms] {
                foreach {rc views said} [_smoke $dir $answers $dom] break
                assert_eq $rc 0 "$database: $said"
                assert_true {$views >= 50} "all its views: $views"
            }
            _studio_no $t [expr {$database eq "" ? 400 : 404}] db/rows?table=users
            _studio_no $t 404 mail/message?id=1
            shop::clear
            file delete -force $dir
        }
    }

    # Each input in a block that keeps the server's elements (%in%: keep), behind text and values in one, and in a block that
    # builds them again (copy)
    variable typed_fields {
        <input id="%in%-text" value={$text} onInput={e => $text = e.target.value} />
        <input id="%in%-search" type="search" value={$text} />
        <input id="%in%-email" type="email" value={$mail} />
        <input id="%in%-number" type="number" value={$num} onInput={e => $num = Number(e.target.value)} />
        <input id="%in%-range" type="range" value={$num} />
        <input id="%in%-date" type="date" value={$day} />
        <input id="%in%-null" value={$none} />
        <input id="%in%-false" value={$no} />
        <input id="%in%-zero" value={$zero} />
        <input id="%in%-true" value={$yes} />
        <input id="%in%-free" type="range" />
        <input id="%in%-hidden" type="hidden" value={$text} />
        <input id="%in%-file" type="file" />
        <input id="%in%-on" type="checkbox" value={$text} checked={$yes} onChange={e => $yes = e.target.checked} />
        <input id="%in%-off" type="checkbox" value={$none} checked={$no} />
        <input id="%in%-left" type="checkbox" checked={$yes} />
        <input id="%in%-alone" type="radio" value={$none} checked={$yes} />
        <input id="%in%-a" type="radio" name="%in%" value="a" checked={$pick === "a"} />
        <input id="%in%-b" type="radio" name="%in%" value="b" checked={$pick === "b"} />
        <input id="%in%-c" type="radio" name="%in%" value="c" checked={$pick === "c"} />
    }
    variable typed_page {
namespace eval app::pages {
    proc Index {} {
        set n [state 0]
        set open [state true]
        set text [state "saved"]
        set mail [state "saved@example.com"]
        set num [state 5]
        set day [state "2026-01-02"]
        set none [state null]
        set no [state false]
        set zero [state 0]
        set yes [state true]
        set pick [state "a"]
        set rows [state [jarr [list [jint 1] [jint 2] [jint 3]]]]
        return (
            <form>
                <p id="n">{$n}</p>
                <div>{$open ? <section>{$n} of {$num} %keep%<input id="both-keep" type="radio" name="both" checked={$pick === "b"} /></section> : null}</div>
                <div>{$open ? <section><b>x</b><i>{$n}</i>{$n >= 0 ? <u>%copy%<input id="both-copy" type="radio" name="both" checked={$pick === "a"} /></u> : null}</section> : null}</div>
                <ul>{$rows.map(r => <li key={r}><b>{$n}</b>{r > 0 ? <u><input id={"row-" + r} type="radio" name="row" checked={r === $zero + 1} /></u> : null}</li>)}</ul>
            </form>
        )
    }
}
}

    test_case "What a visitor typed or chose before the page's scripts ran stays, when the server wrote the field for that state" {
        variable typed_fields; variable typed_page
        clean_slate
        set fields [list]
        foreach in {keep copy} { lappend fields %$in% [string map [list %in% $in] $typed_fields] }
        set dir [make_project [list ui/pages/index.lynt [string map $fields $typed_page]] {{"navigation": "mpa"}}]
        assert_eq [::lyn::project::check [::lyn::project::new $dir]] ""
        set t [::lyn::testing::tester_new [::lyn::app::new [dict create project [::lyn::project::new $dir]]]]
        set res [::lyn::testing::get $t /]
        assert_eq [dict get $res status] 200
        # The served page, with the runtime's scripts in it instead of their addresses
        set page [dict get $res body]
        while {[regexp -indices {<script[^>]*\ssrc="([^"]*)"[^>]*></script>} $page all src]} {
            set script [::lyn::testing::get $t [string map {&amp; &} [string range $page {*}$src]]]
            assert_eq [dict get $script status] 200 [string range $page {*}$all]
            set page "[string range $page 0 [expr {[lindex $all 0] - 1}]]<script>[string map {</script {<\/script}} [body_text $script]]</script>[string range $page [expr {[lindex $all 1] + 1}] end]"
        }
        assert_true {[regexp {<input[^>]* id="keep-text"[^>]* value="saved"} $page]} "the server fills the inputs in"
        put_file $dir page.html $page
        foreach dom [concat fake [expr {[llength [_doms]] > 1 ? "jsdom" : ""}]] {
            foreach case {inputs untouched typed reported chosen anotherState anotherChoice chosenFile} {
                assert_eq [lindex [_page_script "" [file join [_pages_dir] typed-before.js] $dir/page.html $case $dom] 1] "$case: ok" $dom
            }
        }
        file delete -force $dir
    }
}
