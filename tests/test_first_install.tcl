# tests/test_first_install.tcl — A new app works from the first command: what `lynt new` prints is done as it stands, every starter is
# an app that can be used, make:crud ends in a page that opens, and what a command doesn't know it refuses.

if {![llength [info commands ::lyntest::put_file]]} { source [file join $_tests_dir contract.tcl] }

namespace eval ::lyntest {
    variable command [file join [file normalize [::lyn::root_dir]] bin lynt]

    # A shell script in dir, as a person would type it: {code output}
    # (tclsh is the program that runs these tests: the first one on the PATH may be another, without sqlite3)
    proc _shell {dir script {path ""}} {
        set before $::env(PATH)
        if {$path eq ""} { set path $before }
        set own [file normalize [make_temp_dir tclsh]]
        put_file $own tclsh "#!/bin/sh\nexec '[info nameofexecutable]' \"\$@\"\n"
        file attributes $own/tclsh -permissions 0755
        if {[string first $before $path] >= 0} { set path $own:$path }
        set ::env(PATH) $path
        set rc [catch {exec /bin/sh -c "cd \"\$0\" && exec 2>&1 && $script" $dir} out]
        set ::env(PATH) $before
        file delete -force $own
        return [list $rc $out]
    }
    # A command of lynt in this process, in a folder: {code output}
    proc _in {dir args} {
        set before [pwd]
        cd $dir
        set rc [catch {_first {*}$args} out opts]
        cd $before
        return -options $opts $out
    }
    variable heard [list]
    proc _listen {line} { variable heard; lappend heard $line }
    proc _first {args} {
        variable heard [list]
        clean_slate
        ::lyn::schedule::reset
        ::lyn::db::reset
        rename ::lyn::cli::say ::lyn::cli::_said
        proc ::lyn::cli::say {line} { ::lyntest::_listen $line }
        set rc [catch {::lyn::cli::main $args} code]
        rename ::lyn::cli::say ""
        rename ::lyn::cli::_said ::lyn::cli::say
        ::lyn::db::reset
        return [if {$rc} {list 1 $code} else {list $code [join $heard \n]}]
    }
    # What it printed when it has to work, or to stop
    proc _in_ok {dir args} { foreach {code out} [_in $dir {*}$args] break; if {$code != 0} { error "lynt $args: $out" }; return $out }
    proc _in_no {dir args} { foreach {code out} [_in $dir {*}$args] break; if {$code == 0} { error "lynt $args should have stopped: $out" }; return $out }

    # A new app of a starter with its tables, and a tester: {tester folder home}
    proc _starter {preset} {
        set home [make_temp_dir first]
        _in_ok $home new app --preset=$preset
        _in_ok $home migrate app
        clean_slate
        return [list [::lyn::testing::tester_new [::lyn::app::new [dict create project [::lyn::project::new $home/app]]]] $home/app $home]
    }
    proc _texts {args} { set out [list]; foreach a $args { lappend out [::lyn::json::jstr $a] }; return $out }
    proc _status {t name args} { return [dict get [::lyn::testing::rpc $t $name $args] status] }
    proc _sign_up {t email} { ::lyn::testing::assert_ok [::lyn::testing::rpc $t sign_up [_texts Ann $email "long enough"]] "sign up" }
    proc _page {t path} { return [dict get [::lyn::testing::get $t $path] body] }

    # The texts of all files in a folder
    proc _texts_below {dir} {
        set out [list]
        foreach f [glob -nocomplain -directory $dir *] { if {[file isdirectory $f]} { lappend out {*}[_texts_below $f] } else { lappend out [get_file $f] } }
        return $out
    }

    test_case "lynt new: every starter checks, migrates and lists by the steps it prints" {
        variable command
        set home [file normalize [make_temp_dir steps]]
        foreach preset {default minimal api saas} {
            set folder "my $preset"
            foreach {code said} [_shell $home "'$command' new '$folder'[expr {$preset eq {default} ? {} : " --$preset"}]"] break
            assert_eq $code 0 $said
            assert_true {[regexp {Next:\n(.*?)\n\n} $said -> steps]} $said
            assert_contains $steps "cd 'my $preset'"
            assert_eq [string match "*migrate*" $steps] [expr {$preset ne "minimal"}] $preset
            assert_eq [string match "*http://127.0.0.1:8080/register*" $said] [expr {$preset in {default saas}}] $preset
            assert_contains $said "http://127.0.0.1:8080/_lyn/studio"
            assert_eq [string range [file attributes $home/$folder/.env -permissions] end-2 end] 600
            assert_not_contains [join [_texts_below $home/$folder/ui]] "@\{"
            # The printed steps, with check and list instead of a server that stays
            foreach instead {check list} {
                foreach {code out} [_shell $home [regsub { serve$} [string map {\n " && "} $steps] " $instead"]] break
                assert_eq $code 0 "$preset: $out"
            }
        }
        file delete -force $home
    }
    test_case "lynt new: refuses a starter that isn't there, two of them, and a folder with files" {
        set home [make_temp_dir refuse]
        assert_contains [_in_no $home new app --preset=blog] "There is no starter 'blog'. There are: default, minimal, api, saas"
        assert_contains [_in_no $home new app --api --saas] "Take one starter"
        put_file $home full/notes.txt mine
        assert_contains [_in_no $home new full] "not empty"
        assert_eq [glob -tails -directory $home *] full
        file mkdir $home/fresh/.git
        _in_ok $home new fresh
        file delete -force $home
    }

    test_case "A page without a title has the name of lyn.json, of .env, or of the folder" {
        foreach {config env title} {{{"name": "Tea & Co"}} "" "Tea &amp; Co"  {{}} "APP_NAME=Leaves\n" Leaves  {{}} "" ""} {
            clean_slate
            set files {ui/pages/index.lynt "proc Home {} {\n    return (<p>x</p>)\n}\n"}
            if {$env ne ""} { lappend files .env $env }
            foreach {app t dir} [make_app $files $config] break
            assert_contains [_page $t /] "<title>[expr {$title eq {} ? [file tail $dir] : $title}]</title>"
            file delete -force $dir
        }
        # (and an app without a project's folder)
        assert_contains [::lyn::page::document "" {}] "<title>Lyn App</title>"
    }

    test_case "Sign-up, sign-in and sign-out of a new app" {
        foreach {t dir home} [_starter default] break
        ::lyn::testing::assert_redirect [::lyn::testing::get $t /dashboard] /login
        assert_contains [_page $t /] "Sign up"
        set seen [::lyn::testing::browser_run $t /register [list [dict create op type selector {input[name="name"]} value Ann] [dict create op assertSee text "at least 8 characters"]]]
        assert_eq [dict get $seen title] "Sign up"
        assert_eq [_status $t sign_up {*}[_texts Ann ann@example.com short]] 422
        assert_eq [_status $t sign_up {*}[_texts Ann nobody "long enough"]] 422
        _sign_up $t Ann@Example.com
        set body [_page $t /dashboard]
        foreach part {Ann ann@example.com "Sign out"} { assert_contains $body $part }
        set ann [lindex [::lyn::db::query {SELECT role, password FROM users}] 0]
        assert_eq [dict get $ann role] member "nobody is made an administrator"
        assert_not_contains [dict get $ann password] "long enough"
        assert_contains [_page $t /] "/dashboard"
        assert_eq [_status $t sign_out] 200
        assert_eq [dict get [::lyn::testing::get $t /dashboard] status] 302

        # The same words for an address that has an account and one that hasn't
        set wrong [dict get [::lyn::testing::rpc $t sign_in [_texts ann@example.com "wrong password"]] body]
        assert_contains $wrong "This email and password don't match"
        assert_eq [dict get [::lyn::testing::rpc $t sign_in [_texts nobody@example.com "wrong password"]] body] $wrong
        assert_contains [dict get [::lyn::testing::rpc $t sign_up [_texts Ann ann@example.com "long enough"]] body] "This address can't be used"
        assert_eq [_status $t sign_in {*}[_texts " ANN@example.com" "long enough"]] 200
        assert_eq [dict get [::lyn::testing::get $t /dashboard] status] 200
        for {set i 0} {$i < 10} {incr i} { set last [_status $t sign_in {*}[_texts ann@example.com "wrong password"]] }
        assert_eq $last 429 "tries are limited"
        ::lyn::db::reset
        file delete -force $home
    }

    test_case "--saas: projects and settings are for people who are signed in, each with their own" {
        foreach {t dir home} [_starter saas] break
        foreach path {/projects /settings /dashboard} { assert_eq [dict get [::lyn::testing::get $t $path] status] 302 $path }
        foreach {name given} [list add_project [_texts X free] remove_project [list [::lyn::json::jint 1]] save_name [_texts X] save_password [_texts a "long enough"]] {
            assert_eq [_status $t $name {*}$given] 401 $name
        }
        _sign_up $t ann@example.com
        assert_eq [_status $t add_project {*}[_texts "Tea house" pro]] 200
        assert_eq [_status $t add_project {*}[_texts "Tea house" gold]] 422
        assert_contains [_page $t /projects] "Tea house"
        _status $t sign_out
        _sign_up $t bob@example.com
        assert_not_contains [_page $t /projects] "Tea house"
        assert_eq [_status $t remove_project [::lyn::json::jint 1]] 200
        assert_eq [llength [::lyn::db::query {SELECT id FROM projects}]] 1 "another person's project stays"
        assert_eq [_status $t save_name {*}[_texts Robert]] 200
        assert_eq [::lyn::db::query {SELECT name FROM users ORDER BY id}] {{name Ann} {name Robert}}
        assert_contains [_page $t /settings] Robert
        assert_eq [_status $t save_password {*}[_texts "not this one" "longer still"]] 422
        assert_eq [_status $t save_password {*}[_texts "long enough" "longer still"]] 200
        _status $t sign_out
        assert_eq [_status $t sign_in {*}[_texts bob@example.com "long enough"]] 401
        assert_eq [_status $t sign_in {*}[_texts bob@example.com "longer still"]] 200
        ::lyn::db::reset
        file delete -force $home
    }

    test_case "Getting Started, word by word: its pages work in a new app" {
        set home [make_temp_dir guide]
        _in_ok $home new hello
        set guide [get_file [::lyn::root_dir]/docs/getting-started.md]
        foreach {_ path text} [regexp -all -inline {```(?:tcl|sql)\n(?:#|--) ((?:ui|database)/\S+)\n([^`]*)```} $guide] { put_file $home/hello $path $text }
        _in_ok $home/hello check
        assert_contains [_in_ok $home/hello migrate] create_teas.sql
        clean_slate
        set t [::lyn::testing::tester_new [::lyn::app::new [dict create project [::lyn::project::new $home/hello]]]]
        assert_contains [_page $t /] "<title>Hello</title>"
        assert_contains [dict get [::lyn::testing::rpc $t greet [_texts Ann]] body] "Hello, Ann"
        foreach tea {Assam Sencha} { assert_contains [_page $t /teas] $tea }
        assert_eq [dict get [::lyn::testing::get $t /login] status] 200
        ::lyn::db::reset
        file delete -force $home
    }

    test_case "--api: its endpoints read, add and remove items" {
        foreach {t dir home} [_starter api] break
        assert_contains [_page $t /] /api/items
        assert_contains [_page $t /api/health] true
        set made [::lyn::testing::post_json $t /api/items [::lyn::json::obj title [::lyn::json::jstr "Write the docs"]]]
        assert_eq [dict get $made status] 201 [dict get $made body]
        foreach path {/api/items /api/items/1} { assert_contains [_page $t $path] "Write the docs" }
        assert_eq [dict get [::lyn::testing::post_json $t /api/items [::lyn::json::obj title [::lyn::json::jstr x]]] status] 422
        assert_eq [dict get [::lyn::testing::request $t DELETE /api/items/1] status] 200
        foreach method {GET DELETE} { assert_eq [dict get [::lyn::testing::request $t $method /api/items/1] status] 404 }
        ::lyn::db::reset
        file delete -force $home
    }

    test_case "lynt make:crud: from nothing to a page that works, by the steps and the way in it prints" {
        set home [file normalize [make_temp_dir crud]]
        _in_ok $home new app
        set app $home/app
        set said [_in_ok $app make:crud LogEntry title:string price:float --fields=note:text:nullable]
        foreach line {"Created ui/pages/log-entries.lynt" "Created database/migrations/" " migrate\n" " serve\n" "open http://127.0.0.1:8080/log-entries" "Everybody who is signed in may"
            "sign up at http://127.0.0.1:8080/register"} { assert_contains $said $line }
        # A second migration would make the table twice; the same page again, when somebody asks for that
        file delete $app/ui/pages/log-entries.lynt
        assert_contains [_in_no $app make:crud LogEntry title:string] "hasn't run"
        assert_true {![file exists $app/ui/pages/log-entries.lynt]}
        _in_ok $app make:crud LogEntry title:string price:float --fields=note:text:nullable --force
        assert_eq [llength [glob $app/database/migrations/*.sql]] 2
        _in_ok $app migrate
        set said [_in_ok $app make:crud User]
        assert_contains $said "Only accounts that the gate admin lets in"
        assert_true {[regexp {UPDATE "users"[^\n]+} $said sql]} $said
        assert_contains [_in_ok $app make:crud Notice text:string --public] "Everybody may open the page"
        _in_ok $app migrate

        clean_slate
        set t [::lyn::testing::tester_new [::lyn::app::new [dict create project [::lyn::project::new $app]]]]
        assert_eq [dict get [::lyn::testing::get $t /notices] status] 200
        foreach path {/log-entries /users} { ::lyn::testing::assert_redirect [::lyn::testing::get $t $path] /login }
        set row [::lyn::json::obj title [::lyn::json::jstr Tea] price [::lyn::json::jstr 2.5]]
        assert_eq [_status $t save_log_entry $row] 401
        _sign_up $t you@example.com
        assert_eq [dict get [::lyn::testing::get $t /log-entries] status] 200
        assert_eq [_status $t save_log_entry $row] 200
        assert_eq [::lyn::db::query {SELECT title, price FROM log_entries}] {{title Tea price 2.5}}
        assert_eq [dict get [::lyn::testing::get $t /users] status] 403
        assert_eq [_status $t list_users] 403
        ::lyn::db::execute $sql
        assert_contains [_page $t /users] you@example.com
        ::lyn::db::reset
        file delete -force $home
    }

    test_case "lynt make:crud: says so when the app has no sign-in, and refuses types and words it doesn't know" {
        set home [make_temp_dir crud]
        _in_ok $home new app --minimal
        set app $home/app
        assert_contains [_in_ok $app make:crud Product name:string] "There is no ui/pages/login here"
        put_file $app ui/pages/login.lynt "proc Login {} {\n    return (<p>x</p>)\n}\n"
        assert_contains [_in_ok $app make:crud Box name:string] "sign in at http://127.0.0.1:8080/login"
        foreach {given why} {{Order name:strin} "Unknown type 'strin' of the field name"  {Order name:string:nul} "after the type comes only :nullable"  {Order a b} "a field is written name:string"
            {Order --public --auth} "take one of them"} { assert_contains [_in_no $app make:crud {*}$given] $why }
        assert_true {![file exists $app/ui/pages/orders.lynt] && [llength [glob $app/database/migrations/*.sql]] == 2}
        # A page that an older Lyn made keeps its file and its address
        put_file $app ui/pages/tea_cups.lynt "proc Old {} {\n    return (<p>x</p>)\n}\n"
        assert_contains [_in_no $app make:crud TeaCup name:string] "ui/pages/tea_cups.lynt exists already"
        file delete -force $home
    }

    test_case "lynt: a command or option that isn't there is refused in one line, and nothing is written" {
        set home [make_temp_dir words]
        _in_ok $home new app --minimal
        set app $home/app
        foreach given {frobnicate {make:crud A --feilds=x:int} {build --ouput=x} {new other --blog} {new other more} {make:page A --exit} {serve --prot=1}} {
            assert_not_contains [_in_no $app {*}$given] \n $given
            assert_true {![file exists $app/other]}
        }
        assert_contains [_in_no $app build --ouput=x] "it has --format"
        assert_contains [_in_no $app version:x] "Unknown command"
        assert_contains [_in_no $app ui:list --x] "has no option '--x'. Run"
        assert_contains [_in_ok $app make:page --help] "Usage: lynt"
        assert_eq [_in_ok $app schedule:list] "No scheduled tasks"
        assert_eq [_in_ok $app queue:failed] "No failed jobs"
        assert_eq [_in_ok $app migrate:status] "There are no migrations"
        # The names that every port has
        assert_contains [_in_ok $app make:page "price list"] "The page is /price-list"
        assert_contains [_in_no $app make:page PriceList] "exists already"
        _in_ok $app make:page PriceList --force
        assert_contains [_in_no $app make:page 7up] "isn't a name for a page"
        assert_contains [_in_no $app make:page Counter] "so it was not written"
        assert_contains [_in_ok $app make:component Badge] "Badge.lynt"
        assert_contains [_in_ok $app ui:add --all] "Created ui/components/"
        assert_contains [_in_ok $app ui:add --all] "Every component is there already"
        assert_contains [_in_ok $app check] "0 errors"
        file delete -force $home
    }

    test_case "lynt: a folder without an app is named, and stays empty; in a folder of an app it is that app" {
        set home [file normalize [make_temp_dir empty]]
        foreach given {check serve build list migrate migrate:rollback migrate:status {make:page A} {make:crud A x:int} {make:component A} {make:model A} {make:migration a} {ui:add Badge} {ui:add --all} schedule:list queue:work} {
            assert_contains [_in_no $home {*}$given] "There is no lyn.json in $home or above: " $given
            assert_eq [glob -nocomplain -directory $home *] "" $given
        }
        assert_contains [_in_no $home serve nowhere] "There is no folder $home/nowhere"
        assert_contains [_in_no $home check nowhere] "There is no folder $home/nowhere"
        assert_true {![file exists $home/nowhere]}
        _in_ok $home new app --minimal
        _in_ok $home/app/ui/pages make:page Inner
        assert_true {[file isfile $home/app/ui/pages/inner.lynt]}
        # An app may have no lyn.json
        file delete $home/app/lyn.json
        _in_ok $home/app check
        file delete -force $home
    }

    test_case "A mistake in the markup is one line in the terminal, with its place, and no trace of the compiler" {
        variable logged
        foreach {app t dir} [make_app {ui/pages/index.lynt "proc Home {} {\n    return (<p>x</p>)\n}\n"}] break
        ::lyn::app::hot $app
        assert_eq [dict get [::lyn::testing::get $t /] status] 200
        put_file $dir ui/pages/broken.lynt "proc Broken {} {\n    return (<p>x</b>)\n}\n"
        set logged [list]
        rename ::puts ::lyntest::_puts
        proc ::puts {args} { if {[lindex $args 0] eq "stderr"} { lappend ::lyntest::logged [lindex $args 1] } else { ::lyntest::_puts {*}$args } }
        set rc [catch {::lyn::testing::get $t /} res]
        rename ::puts ""
        rename ::lyntest::_puts ::puts
        assert_eq $rc 0 $res
        assert_eq [dict get $res status] 500
        assert_eq [llength $logged] 1 $logged
        assert_contains [lindex $logged 0] "broken.lynt:2:"
        assert_not_contains [lindex $logged 0] "\n"
        file delete -force $dir
    }

    test_case "Migrations are named by the time in UTC, and after the newest one there" {
        foreach {names stamp} {{} 2026_12_24_100000  {2026_12_24_100000_a.sql 20991231_235959_old.sql} 2026_12_24_100001  2027_12_31_235959_a.sql 2028_01_01_000000} {
            assert_eq [::lyn::migrations::next_stamp $names 1798106400] $stamp
        }
        set home [make_temp_dir order]
        _in_ok $home new app
        foreach name {create_zebras create_apes add_age_to_apes} { _in_ok $home/app make:migration $name }
        set names [list]
        foreach f [lsort [glob -tails -directory $home/app/database/migrations *.sql]] { lappend names [regsub {^[\d_]+} $f ""] }
        assert_eq $names {create_users.sql create_zebras.sql create_apes.sql add_age_to_apes.sql}
        file delete -force $home
    }

    test_case "bin/lynt works through a link from another folder, and says in one sentence what is missing" {
        variable command
        set home [file normalize [make_temp_dir link]]
        file mkdir $home/bin $home/tcl $home/other
        file link -symbolic $home/bin/lynt $command
        foreach {code said} [_shell $home {lynt new app --minimal && cd app && lynt check} $home/bin:$::env(PATH)] break
        assert_eq $code 0 $said
        assert_contains $said "\n  lynt serve\n" "by its name, which finds this program"
        assert_eq [lsort [glob -tails -directory $home *]] {app bin other tcl}
        # Another program of that name comes first on the PATH: the whole path is said
        put_file $home other/lynt "#!/bin/sh\n"
        set before $::env(PATH)
        set ::env(PATH) relative:$home/other:$home/bin:$before
        assert_eq [::lyn::cli::me] [::lyn::cli::shell_word $command]
        set ::env(PATH) $before

        foreach {code said} [_shell $home "'$command' version" /nowhere] break
        assert_eq $code 1
        assert_contains $said "Lyn Tcl needs Tcl 8.5 or newer, and tclsh isn't there"
        assert_contains $said "sudo apt-get install -y git tcl libsqlite3-tcl"
        # A Tcl without its sqlite3 package
        put_file $home tcl/tclsh "#!/bin/sh\nexec '[info nameofexecutable]' '$home/tcl/without.tcl' \"\$@\"\n"
        put_file $home tcl/without.tcl {
            rename package _package
            proc package {args} { if {[lrange $args 0 1] eq {require sqlite3}} { error "can't find package sqlite3" }; uplevel 1 [list _package {*}$args] }
            set argv0 [lindex $argv 0]; set argv [lrange $argv 1 end]
            source $argv0
        }
        file attributes $home/tcl/tclsh -permissions 0755
        foreach {code said} [_shell $home "'$command' version" $home/tcl:/usr/bin:/bin] break
        assert_eq $code 1
        assert_contains $said "Lyn Tcl needs Tcl's sqlite3 package"
        assert_not_contains $said "invoked from"
        file delete -force $home
    }
}
