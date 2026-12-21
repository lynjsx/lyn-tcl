# tests/test_studio_graph.tcl — the component graph of Lyn Studio (GET /_lyn/studio/api/graph)

namespace eval ::lyntest {
    variable graph_files {
        bootstrap.tcl {
namespace eval app {
    proc boot {} { ::lyn::context::set_val plan "pro" }
}
}
        ui/components/card.lynt {
namespace eval shop::components {
    # <Card title="Tea" count={2}>...</Card>
    proc Card {title:string {count:int 0} {tags:array {[]}} {label "Add"} children} {
        return (<div class="card"><h2>{$title} ({$count})</h2>{$children}</div>)
    }

    proc Badge {text} {
        return (<b>{$text}</b>)
    }

    proc CartCount {} {
        set cart [context "cart" [jarr {}]]
        set plan [::lyn::context::get plan]
        return (<b>{$cart.length} in the cart</b>)
    }

    proc AddToCart {sku:string} {
        set cart [context "cart" [jarr {}]]
        return (<button onClick={() => $cart = [...$cart, $sku]}>Add</button>)
    }
}
}
        ui/pages/layout.lynt {
namespace eval shop::pages {
    proc ShopLayout {children} {
        return (<main><CartCount />{$children}</main>)
    }
}
}
        ui/pages/index.lynt {
namespace eval shop::pages {
    proc Shop {} {
        set teas [jarr [list [jstr Sencha] [jstr Assam]]]
        return (
            <section>
                <Card title="Teas" count={2}>
                    {$teas.map(t => <Badge key={t} text={t} />)}
                </Card>
                <AddToCart sku="sencha" />
                <Missing />
            </section>
        )
    }
}
}
        ui/pages/broken.lynt {
namespace eval shop::pages {
    proc Broken {} {
        return (<div>
    }
}
}
    }

    proc _graph_of {dir} { return [::lyn::json::unwrap [::lyn::graph::build [::lyn::project::new $dir]]] }
    proc _graph_component {g id} {
        foreach c [dict get $g components] { if {[dict get $c id] eq $id} { return $c } }
        error "no component $id in the graph"
    }
    proc _graph_context {g id} {
        foreach c [dict get $g contexts] { if {[dict get $c id] eq $id} { return $c } }
        error "no context $id in the graph"
    }

    test_case "Studio graph: components, props with types and defaults, what renders what, layouts and contexts" {
        clean_slate
        variable graph_files
        set dir [make_project $graph_files {{"navigation": "spa", "bootstrap": "bootstrap.tcl", "boot": "::app::boot"}}]
        set g [_graph_of $dir]

        set ids [list]
        foreach c [dict get $g components] { lappend ids [dict get $c id] }
        assert_eq $ids {Card Badge CartCount AddToCart Shop ShopLayout} "sorted by file, then line"

        set card [_graph_component $g Card]
        assert_eq "[dict get $card file] [dict get $card line] [dict get $card kind]" "ui/components/card.lynt 4 component"
        set props [list]
        foreach p [dict get $card props] { lappend props [list [dict get $p name] [dict get $p type] [dict get $p required] [dict get $p default]] }
        assert_eq $props {{title string 1 {}} {count int 0 0} {tags array 0 {{[]}}} {label {} 0 {"Add"}} {children {} 1 {}}} "props"
        set raw [::lyn::json::encode [::lyn::graph::build [::lyn::project::new $dir]]]
        assert_contains $raw {"name":"title","type":"string","required":true,"default":null}

        set shop [_graph_component $g Shop]
        assert_eq "[dict get $shop kind] [dict get $shop route] [dict get $shop layouts]" "page / ShopLayout"
        set renders [list]
        foreach r [dict get $shop renders] { lappend renders [list [dict get $r tag] [dict get $r component] [dict get $r props] [dict get $r line]] }
        assert_eq $renders {{Card Card {title count children} 7} {Badge Badge text 8} {AddToCart AddToCart sku 10} {Missing {} {} 11}} "renders, the tag inside {...} too"
        assert_contains $raw {"component":null,"tag":"Missing"}

        set layout [_graph_component $g ShopLayout]
        assert_eq "[dict get $layout kind] [dict get $layout route] [dict get $layout layouts]" "layout  "
        assert_eq [dict get [lindex [dict get $layout renders] 0] component] CartCount

        set add [_graph_component $g AddToCart]
        assert_eq [dict get $add contexts] {{id client:cart key cart kind client access write variable {$cart}}}
        set count [_graph_component $g CartCount]
        assert_eq [dict get $count contexts] {{id client:cart key cart kind client access read variable {$cart}} {id server:plan key plan kind server access read}}

        set cart [_graph_context $g client:cart]
        assert_eq "[dict get $cart default] | [dict get $cart readers] | [dict get $cart writers]" {[jarr {}] | CartCount AddToCart | AddToCart}
        set plan [_graph_context $g server:plan]
        assert_eq "[dict get $plan readers] | [dict get $plan writers]" "CartCount | bootstrap.tcl"
        assert_contains $raw {"id":"server:plan","key":"plan","kind":"server","default":null}

        assert_eq [llength [dict get $g problems]] 1
        set p [lindex [dict get $g problems] 0]
        assert_eq "[dict get $p file] [expr {[dict get $p line] > 0}]" "ui/pages/broken.lynt 1"
        assert_true {[dict get $p message] ne ""}
        file delete -force $dir
    }

    test_case "Studio graph: the not-found page and a server value that seeds a context" {
        clean_slate
        set dir [make_project {
            ui/pages/layout.lynt {
proc Frame {children} {
    set title [context "title" "Home"]
    return (<div><h1>{$title}</h1>{$children}</div>)
}
}
            ui/pages/about.lynt {
proc About {} {
    ::lyn::context::set_val title [jstr "About"]
    return (<p>About</p>)
}
}
            ui/pages/not_found.lynt {
proc Lost {} { return (<p>Not here</p>) }
}
        }]
        set g [_graph_of $dir]
        set lost [_graph_component $g Lost]
        assert_eq "[dict get $lost kind] [dict get $lost route] [dict get $lost layouts]" "page /* Frame"
        assert_eq [dict get [_graph_component $g About] layouts] Frame
        set t [_graph_context $g server:title]
        assert_eq "[dict get $t readers] | [dict get $t writers]" "Frame | About"
        assert_eq [dict get [_graph_context $g client:title] default] {"Home"}
        file delete -force $dir
    }

    test_case "Studio: the Components tab, the graph view and GET /_lyn/studio/api/graph" {
        clean_slate
        lassign [make_app {ui/pages/index.lynt {
proc Home {} {
    return (<Greeting name="Ann" />)
}
} ui/components/greeting.lynt {
proc Greeting {name:string} {
    return (<p>Hello {$name}</p>)
}
}}] app t dir
        ::lyn::app::enable_studio $app
        set headers {Origin http://127.0.0.1:8080}
        set page [::lyn::testing::get $t /_lyn/studio $headers]
        assert_eq [dict get $page status] 200
        assert_contains [dict get $page body] {data-tab="graph">Components</button>}
        assert_contains [dict get $page body] "window.LynGraph"
        assert_contains [dict get $page body] "LynGraph.mount(box, data)"

        set r [::lyn::testing::get $t /_lyn/studio/api/graph [concat $headers {X-Lyn-Studio 1}]]
        assert_eq [dict get $r status] 200
        set g [::lyn::json::parse_plain [dict get $r body]]
        set home [_graph_component $g Home]
        assert_eq "[dict get $home kind] [dict get $home route]" "page /"
        assert_eq [dict get [lindex [dict get $home renders] 0] component] Greeting

        # The view is the same file as in every other Lyn port
        set fh [open [file join [::lyn::root_dir] resources ui studio-graph.js]]; set js [read $fh]; close $fh
        assert_contains $js "Lyn Studio: the component graph. The same file in every Lyn port"
        file delete -force $dir
    }
}
