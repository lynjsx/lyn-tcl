# lib/lyn/registry.tcl — Components from a repository on GitHub, for Studio's Online Explorer and `lynt ui:remote`.
#
#   components/<Category>/<Name>/component/<Name>.lynt   the component
#                               demo/Demo.lynt           a page with it, whose component is called Demo
#                               docs/README.md  faq/FAQ.md  preview/<image>
#
# Files may end in .ltcl as well. registry.json at the top of the repository names them; without it, the folders do.
#
# A branch moves, so what was listed or read may not be what gets installed. Each call finds the commit first and reads all files
# at that commit. lyn-ui.lock.json in the project records what was installed: repository, commit and the sha256 of each file.

namespace eval ::lyn::registry {
    variable max_bytes 5242880
    variable cache_seconds 300
    variable commit_seconds 60
    variable commits [dict create]    ;# repo@branch → {sha time}
    variable lock_file lyn-ui.lock.json
    variable pause_ms 150             ;# before GitHub is asked again after a 502, 503 or 504

    proc reset {} { variable commits [dict create] }

    proc _no {message {status 500}} { ::lyn::throw_http $status $message }

    proc check_repo {repo} {
        if {![regexp {^[A-Za-z0-9](?:[A-Za-z0-9-]{0,38})/[A-Za-z0-9._-]{1,100}$} $repo] || [regexp {/\.{1,2}$} $repo]} {
            _no "Invalid GitHub repository '$repo': use owner/name" 422
        }
        return $repo
    }
    proc check_branch {branch} {
        if {![regexp {^[A-Za-z0-9_][A-Za-z0-9._/-]{0,199}$} $branch] || [string first .. $branch] >= 0 || [string first // $branch] >= 0 || [string match */ $branch]} {
            _no "Invalid branch '$branch'" 422
        }
        return $branch
    }
    proc is_commit {ref} { return [regexp -nocase {^(?:[0-9a-f]{40}|[0-9a-f]{64})$} $ref] }

    # Whether a path is one inside the repository, of one of these kinds
    proc _file {path pattern} {
        if {![regexp {^[A-Za-z0-9._/ -]+$} $path] || [string length $path] > 300 || [string match /* $path] || [string first // $path] >= 0} { return 0 }
        foreach part [split $path /] { if {$part in {. .. ""}} { return 0 } }
        return [regexp -nocase $pattern $path]
    }
    proc is_component {path} { return [_file $path "\[^/\](?:$::lyn::sources::pattern|\\.lyn-ui\\.json)\$"] }
    proc is_asset {path} { return [_file $path "\[^/\](?:$::lyn::sources::pattern|\\.lyn-ui\\.json|\\.md)\$"] }
    proc is_image {path} { return [_file $path {\.(?:png|jpe?g|webp|gif|avif)$}] }

    proc raw_url {repo commit file} {
        set out [list]
        foreach part [split $file /] { lappend out [::lyn::html::url_encode $part] }
        return "https://raw.githubusercontent.com/$repo/$commit/[join $out /]"
    }

    # {status body}: bytes, as they came. No redirects: a file is read from GitHub itself or not at all
    proc _get {url} {
        variable max_bytes; variable pause_ms
        set got [dict create status 503 body ""]
        for {set try 1} {$try <= 3} {incr try} {
            set rc [catch {::lyn::outbound::request_binary GET $url {User-Agent lyn-studio Accept application/vnd.github+json} "" 8000} res opts]
            if {$rc} {
                if {[lindex [dict get $opts -errorcode] 0] in {LYN_OUTBOUND_SSRF LYN_OUTBOUND_INVALID}} { return -options $opts $res }
                if {$try == 3} { _no "GitHub can't be reached: $res" 502 }
            } else {
                set bytes [if {[dict exists $res bytes]} {dict get $res bytes} else {::lyn::util::utf8 [dict get $res body]}]
                if {[string length $bytes] > $max_bytes} { _no "$url is larger than $max_bytes bytes" 502 }
                set got [dict create status [dict get $res status] body $bytes]
                if {[dict get $got status] ni {502 503 504}} { return $got }
            }
            if {$try < 3} { after [expr {$pause_ms * $try}] }
        }
        return $got
    }

    # The JSON of an answer as a typed value, or "" when it is none
    proc _json {bytes} { return [expr {[catch {::lyn::json::parse [::lyn::util::text $bytes]} v] ? "" : $v}] }

    proc _why {status} {
        return [expr {$status in {403 429} ? "HTTP $status: GitHub allows only so many requests an hour, try again later" : "HTTP $status"}]
    }

    # The commit that a branch is at; a commit is itself. "" when there is no such branch, or nothing in the repository yet
    proc commit_of {repo branch} {
        variable commits; variable commit_seconds
        check_repo $repo; check_branch $branch
        if {[is_commit $branch]} { return [string tolower $branch] }
        set key $repo@$branch
        if {[dict exists $commits $key]} {
            foreach {sha at} [dict get $commits $key] {}
            if {[clock seconds] - $at < $commit_seconds} { return $sha }
        }
        set got [_get "https://api.github.com/repos/$repo/commits/$branch"]
        set status [dict get $got status]
        # No such repository or branch; an empty repository; no commit with that name
        if {$status in {404 409 422}} { return "" }
        if {$status in {301 302 307 308}} { _no "$repo has moved on GitHub: use its current owner/name" 502 }
        set v [_json [dict get $got body]]
        set sha [if {$status == 200 && [::lyn::json::jtype $v] eq "object"} {::lyn::json::jget_str $v sha ""}]
        # Not the branch's name instead: then nothing would say which code was installed
        if {![is_commit $sha]} { _no "Could not resolve $repo@$branch to a commit ([_why $status])" 502 }
        set sha [string tolower $sha]
        dict set commits $key [list $sha [clock seconds]]
        return $sha
    }

    # ------------------------------------------------------------------ the list

    proc _text {v key {default ""}} {
        if {[::lyn::json::jtype $v] ne "object"} { return $default }
        set d [::lyn::json::jval $v]
        if {![dict exists $d $key] || [::lyn::json::jtype [dict get $d $key]] ni {string int double}} { return $default }
        return [::lyn::json::jval [dict get $d $key]]
    }
    proc _texts {v key} {
        set out [list]
        if {[::lyn::json::jtype $v] ne "object" || ![dict exists [::lyn::json::jval $v] $key]} { return $out }
        set list [dict get [::lyn::json::jval $v] $key]
        if {[::lyn::json::jtype $list] ne "array"} { return $out }
        foreach it [::lyn::json::jval $list] { if {[::lyn::json::jtype $it] in {string int double}} { lappend out [::lyn::json::jval $it] } }
        return $out
    }
    # An address for a link: anyone may add a component, and with javascript: it would run in Studio
    proc web_url {url} {
        set url [string trim $url]
        return [expr {[regexp -nocase {^https?://[^\s"'<>\\\u0000-\u001f]+$} $url] && [string length $url] <= 500 ? $url : ""}]
    }

    # item: a dict with name version description category author website contributedAt tags file demo docs faq image kind
    proc _item {repo commit item} {
        set out [dict create]
        foreach k {name version description category author contributedAt file kind} { dict set out $k [::lyn::json::jstr [dict get $item $k]] }
        foreach k {website demo docs faq image} { dict set out $k [::lyn::json::jmaybe [dict get $item $k]] }
        dict set out imageUrl [::lyn::json::jmaybe [expr {[dict get $item image] eq "" ? "" : [raw_url $repo $commit [dict get $item image]]}]]
        set tags [list]
        foreach t [dict get $item tags] { lappend tags [::lyn::json::jstr $t] }
        dict set out tags [::lyn::json::jarr $tags]
        return [::lyn::json::jobj $out]
    }
    proc _kind {file} { return [expr {[string match *.lyn-ui.json $file] ? "bundle" : "lyn"}] }
    proc _name {file} { return [regsub -nocase "(?:$::lyn::sources::pattern|\\.lyn-ui\\.json)\$" [file tail $file] ""] }

    # What registry.json says: {components: [{file name …}]}, or that list alone
    proc _from_registry {repo commit v} {
        set entries [list]
        if {[::lyn::json::jtype $v] eq "array"} { set entries [::lyn::json::jval $v] }
        if {[::lyn::json::jtype $v] eq "object" && [dict exists [::lyn::json::jval $v] components]} {
            set list [dict get [::lyn::json::jval $v] components]
            if {[::lyn::json::jtype $list] eq "array"} { set entries [::lyn::json::jval $list] }
        }
        set out [list]
        foreach e $entries {
            set file [string trimleft [_text $e file] /]
            if {![is_component $file]} { continue }
            set item [dict create file $file kind [_kind $file] tags [_texts $e tags] version [_text $e version 1.0.0] description [_text $e description] category [_text $e category General]]
            dict set item name [_text $e name [_name $file]]
            foreach {k check} {demo is_asset docs is_asset faq is_asset image is_image} {
                set path [string trimleft [_text $e $k] /]
                dict set item $k [expr {$path ne "" && [$check $path] ? $path : ""}]
            }
            set who [::lyn::json::jobj [dict create]]
            if {[dict exists [::lyn::json::jval $e] contributor]} { set who [dict get [::lyn::json::jval $e] contributor] }
            dict set item author [_text $who name [_text $e author [lindex [split $repo /] 0]]]
            dict set item website [web_url [_text $who website [_text $e website]]]
            dict set item contributedAt [_text $who date [_text $e contributedAt [_text $e date]]]
            lappend out [_item $repo $commit $item]
        }
        return $out
    }

    # What the folders say
    proc _from_tree {repo commit v} {
        set owner [lindex [split $repo /] 0]
        set groups [dict create]
        set out [list]
        set nodes [expr {[::lyn::json::jtype $v] eq "object" && [dict exists [::lyn::json::jval $v] tree] ? [dict get [::lyn::json::jval $v] tree] : ""}]
        foreach node [expr {[::lyn::json::jtype $nodes] eq "array" ? [::lyn::json::jval $nodes] : [list]}] {
            set path [_text $node path]
            if {[_text $node type] ne "blob"} { continue }
            set category ""
            if {[regexp {^components/([A-Za-z0-9_-]+)/([A-Za-z0-9_-]+)/(component|demo|docs|faq|preview)/.+$} $path -> category name part]
                || [regexp {^(?:components/)?([A-Za-z0-9_-]+)/(component|demo|docs|faq|preview)/.+$} $path -> name part]} {
                set words [list]
                foreach w [split [string map {- " " _ " "} $category] " "] { if {$w ne ""} { lappend words [string toupper $w 0 0] } }
                set category [expr {[llength $words] ? [join $words " "] : "Components"}]
                set key $category/$name
                if {![dict exists $groups $key]} { dict set groups $key [dict create name $name category $category file "" demo "" docs "" faq "" image ""] }
                set field [dict get {component file demo demo docs docs faq faq preview image} $part]
                set ok [expr {$part eq "component" ? [is_component $path] : $part eq "preview" ? [is_image $path] : [is_asset $path]}]
                if {$ok && [dict get $groups $key $field] eq ""} { dict set groups $key $field $path }
            } elseif {[is_component $path]} {
                set dir [file tail [file dirname $path]]
                set category [expr {$dir in {. ""} ? "General" : [string toupper $dir 0 0]}]
                lappend out [_item $repo $commit [dict create name [_name $path] version 1.0.0 description "Component from $repo ($path)" category $category author $owner \
                    website "https://github.com/$owner" contributedAt "" tags [list [string tolower $category] [_kind $path]] file $path demo "" docs "" faq "" image "" kind [_kind $path]]]
            }
        }
        set found [list]
        dict for {_ g} $groups {
            if {[dict get $g file] eq ""} { continue }
            set tags [list [string tolower [dict get $g category]] [_kind [dict get $g file]]]
            foreach k {demo docs faq} { if {[dict get $g $k] ne "" && $k ni $tags} { lappend tags $k } }
            lappend found [_item $repo $commit [dict merge $g [dict create version 1.0.0 description "Component package from $repo" author $owner \
                website "https://github.com/$owner" contributedAt "" tags $tags kind [_kind [dict get $g file]]]]]
        }
        return [concat $found $out]
    }

    proc _result {repo branch commit source items} {
        set categories [list]; set tags [list]
        foreach it $items {
            set c [::lyn::json::jget_str $it category ""]
            if {$c ne "" && $c ni $categories} { lappend categories $c }
            foreach t [_texts $it tags] {
                set t [string tolower [string trim $t]]
                if {$t ne "" && $t ni $tags} { lappend tags $t }
            }
        }
        foreach list {categories tags} {
            set out [list]
            foreach v [lsort [set $list]] { lappend out [::lyn::json::jstr $v] }
            set $list [::lyn::json::jarr $out]
        }
        return [::lyn::json::obj repo [::lyn::json::jstr $repo] branch [::lyn::json::jstr $branch] commit [::lyn::json::jmaybe $commit] source [::lyn::json::jstr $source] \
            empty [::lyn::json::jbool [expr {![llength $items]}]] cached [::lyn::json::jbool 0] categories $categories tags $tags items [::lyn::json::jarr $items]]
    }

    # The components of a repository, a typed object. Kept in the project's cache folder for five minutes
    proc listing {repo branch {cacheDir ""} {refresh 0}} {
        variable cache_seconds
        check_repo $repo; check_branch $branch
        set cache [expr {$cacheDir eq "" ? "" : [file join $cacheDir "remote-ui-[::lyn::crypto::sha256_hex "lyn-tcl $repo@$branch"].json"]}]
        if {!$refresh && $cache ne "" && [file isfile $cache]} {
            set age [expr {[clock seconds] - [file mtime $cache]}]
            if {$age >= 0 && $age < $cache_seconds && ![catch {_json [::lyn::outbound::_read $cache]} v] && [::lyn::json::jtype $v] eq "object" && [dict exists [::lyn::json::jval $v] items]} {
                set d [::lyn::json::jval $v]
                dict set d cached [::lyn::json::jbool 1]
                return [::lyn::json::jobj $d]
            }
        }
        set commit [commit_of $repo $branch]
        if {$commit eq ""} {
            set out [_result $repo $branch "" github [list]]
        } else {
            set got [_get [raw_url $repo $commit registry.json]]
            set v [expr {[dict get $got status] == 200 ? [_json [dict get $got body]] : ""}]
            if {[::lyn::json::jtype $v] in {object array}} {
                set out [_result $repo $branch $commit registry.json [_from_registry $repo $commit $v]]
            } else {
                set got [_get "https://api.github.com/repos/$repo/git/trees/$commit?recursive=1"]
                set status [dict get $got status]
                if {$status ni {200 404 409}} { _no "Could not query GitHub repository $repo ([_why $status])" 502 }
                set v [_json [dict get $got body]]
                if {$status == 200 && [::lyn::json::jtype $v] ne "object"} { _no "GitHub gave no list of the files in $repo" 502 }
                set out [expr {$status == 200 ? [_result $repo $branch $commit github-tree [_from_tree $repo $commit $v]] : [_result $repo $branch $commit github [list]]}]
            }
        }
        # A folder that can't be written to only means that GitHub is asked again
        if {$cache ne ""} {
            catch {
                file mkdir $cacheDir
                set fh [open $cache w]
                fconfigure $fh -translation binary
                puts -nonewline $fh [::lyn::util::utf8 [::lyn::json::encode $out]]
                close $fh
            }
        }
        return $out
    }

    # ------------------------------------------------------------------ one file

    # {file kind source bundle repo branch commit url sha256}: bundle is a typed object or ""
    proc preview {file repo branch} {
        check_repo $repo; check_branch $branch
        set file [string trimleft $file /]
        if {![is_asset $file]} { _no "Invalid remote component file path: '$file'" 422 }
        set commit [commit_of $repo $branch]
        if {$commit eq ""} { _no "$repo has no branch or commit '$branch'" 404 }
        set url [raw_url $repo $commit $file]
        set got [_get $url]
        if {[dict get $got status] >= 500} {
            # The other way to the same file, when that server has trouble
            set again [_get "https://api.github.com/repos/$repo/contents/[string range $url [string length "https://raw.githubusercontent.com/$repo/$commit/"] end]?ref=$commit"]
            set v [_json [dict get $again body]]
            if {[dict get $again status] == 200 && [_text $v content] ne ""} {
                set got [dict create status 200 body [::lyn::crypto::b64_decode [regsub -all {\s} [_text $v content] ""]]]
            }
        }
        if {[dict get $got status] != 200} { _no "Could not fetch $file from $repo ([_why [dict get $got status]])" [expr {[dict get $got status] == 404 ? 404 : 502}] }
        set bytes [dict get $got body]
        set out [dict create file $file kind lyn source [::lyn::util::text $bytes] bundle "" repo $repo branch $branch commit $commit url $url sha256 [::lyn::crypto::sha256_hex_bin $bytes]]
        if {[string match -nocase *.md $file]} { dict set out kind markdown }
        if {[string match -nocase *.lyn-ui.json $file]} {
            dict set out kind bundle
            set v [_json $bytes]
            if {[::lyn::json::jtype $v] eq "object"} {
                dict set out bundle $v
                if {[_text $v source] ne ""} { dict set out source [_text $v source] }
            }
        }
        return $out
    }

    # ------------------------------------------------------------------ installing

    proc _lock_path {proj} { variable lock_file; return [file join [dict get $proj rootDir] $lock_file] }

    # {path in the project → {repo branch commit file url sourceSha256 sha256 installedAt}}
    proc read_lock {proj} {
        set path [_lock_path $proj]
        if {![file exists $path]} { return [dict create] }
        set v [_json [::lyn::outbound::_read $path]]
        if {[::lyn::json::jtype $v] ne "object" || [::lyn::json::jtype [::lyn::json::jget $v components]] ne "object"} {
            # Never written over: it is the record of what was installed
            _no "$path is not a Lyn UI lock file"
        }
        return [::lyn::json::unwrap [::lyn::json::jget $v components]]
    }

    # A component into the project, from a branch or, with `commit`, from the commit that was looked at: {path commit sha256}
    proc install {proj file repo branch {force 0} {commit ""}} {
        set file [string trimleft $file /]
        if {![is_component $file]} { _no "Only .lynt, .ltcl or .lyn-ui.json component files can be installed: '$file'" 422 }
        if {$commit ne "" && ![is_commit $commit]} { _no "Not a commit: '$commit'" 422 }
        set got [preview $file $repo [if {$commit ne ""} {set commit} else {set branch}]]
        set lock [read_lock $proj]
        dict for {_ e} $lock {
            if {[dict exists $e sourceSha256] && [dict get $e repo] eq $repo && [dict get $e file] eq $file && [dict get $e commit] eq [dict get $got commit] && [dict get $e sourceSha256] ne [dict get $got sha256]} {
                _no "$file from $repo@[dict get $got commit] doesn't match the sha256 in [_lock_path $proj]: the download was changed on the way, nothing was installed" 409
            }
        }
        if {[dict get $got kind] eq "bundle"} {
            set path [::lyn::uikit::install $proj [expr {[dict get $got bundle] ne "" ? [::lyn::json::encode [dict get $got bundle]] : [dict get $got source]}] $force]
        } else {
            set path [::lyn::uikit::_put $proj [::lyn::uikit::clean_name [_name $file]] [dict get $got source] $force]
        }
        set sha [::lyn::crypto::sha256_hex_bin [::lyn::outbound::_read $path]]
        dict set lock [::lyn::project::short_path $proj $path] [dict create repo $repo branch $branch commit [dict get $got commit] file $file url [dict get $got url] \
            sourceSha256 [dict get $got sha256] sha256 $sha installedAt [clock format [clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]]
        set out [dict create]
        foreach k [lsort [dict keys $lock]] { dict set out $k [::lyn::json::from_dict [dict get $lock $k]] }
        ::lyn::uikit::write_new [_lock_path $proj] "[::lyn::json::encode [::lyn::json::obj lockfileVersion [::lyn::json::jint 1] components [::lyn::json::jobj $out]] 0 1]\n" 1
        return [dict create path $path commit [dict get $got commit] sha256 $sha]
    }

    # What is no longer as it was installed: {path missing|modified …}
    proc verify {proj} {
        set out [list]
        dict for {rel e} [read_lock $proj] {
            set path [file join [dict get $proj rootDir] $rel]
            if {![file isfile $path]} {
                lappend out $rel missing
            } elseif {![dict exists $e sha256] || [::lyn::crypto::sha256_hex_bin [::lyn::outbound::_read $path]] ne [dict get $e sha256]} {
                lappend out $rel modified
            }
        }
        return $out
    }
}
