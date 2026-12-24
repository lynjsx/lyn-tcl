# Tea shop: the catalog that the pages in ui/pages show.

namespace eval ::app::site {
    variable catalog [list \
        [dict create sku green-tea name "Green tea" priceCents 450 about "Sencha from Shizuoka."] \
        [dict create sku black-tea name "Black tea" priceCents 390 about "Assam, strong and malty."] \
        [dict create sku mug       name "Mug"       priceCents 1200 about "Stoneware, 350 ml."] \
        [dict create sku teapot    name "Teapot"    priceCents 3400 about "Cast iron, 0.8 l."] \
    ]

    proc money {cents} {
        return "\$[::lyn::util::fmt_money2 [expr {double($cents) / 100.0}]]"
    }

    proc catalog_list {{sort "name"} {q ""}} {
        variable catalog
        set items [list]
        set ql [string tolower [string trim $q]]
        foreach it $catalog {
            if {$ql eq "" || [string first $ql [string tolower [dict get $it name]]] >= 0} {
                lappend items $it
            }
        }
        if {$sort eq "price"} {
            set items [lsort -command {apply {{a b} { expr {[dict get $a priceCents] - [dict get $b priceCents]} }}} $items]
        } else {
            set items [lsort -command {apply {{a b} { string compare [dict get $a name] [dict get $b name] }}} $items]
        }
        set out [list]
        foreach it $items {
            lappend out [::lyn::json::obj \
                sku [::lyn::json::jstr [dict get $it sku]] \
                name [::lyn::json::jstr [dict get $it name]] \
                price [::lyn::json::jstr [money [dict get $it priceCents]]] \
                about [::lyn::json::jstr [dict get $it about]] \
            ]
        }
        return [::lyn::json::jarr $out]
    }

    proc find_product {sku} {
        variable catalog
        foreach it $catalog {
            if {[dict get $it sku] eq $sku} { return $it }
        }
        return ""
    }

    proc boot {appId projectDir} {
        # The console: `lynt serve --admin`, with the account of LYN_ADMIN_PASSWORD in production
        ::lyn::admin::group Shop table 1 "What the shop sells"
        ::lyn::admin::register catalog {group Shop type table title "Catalog" description "Every product with its price" order 1} \
            {apply {{args req} { return [::app::site::catalog_list price] }}}
        # Behind a web server of your own: TRUSTED_PROXIES=127.0.0.1 in the environment
        set proxies [split [string map {, " "} [::lyn::env::get TRUSTED_PROXIES ""]]]
        if {[llength $proxies]} { ::lyn::app::use $appId [list ::lyn::middleware::trusted_proxies_mw $proxies] }
        set proj [dict get [::lyn::app::get $appId] project]
        if {$proj ne ""} {
            ::lyn::project::refresh proj 1
            ::lyn::app::set_field $appId project $proj
            ::lyn::app::set_routes $appId [dict get $proj routes]
        }
    }
}

# `lynt` calls this once at the start
proc ::app::boot {appId rootDir} { ::app::site::boot $appId $rootDir }
