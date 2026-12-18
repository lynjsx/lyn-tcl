# Shared Context

`[context name first]` is a value that all components on the page share. Whoever assigns to it updates the others.

```tcl
# ui/components/cart.lynt
namespace eval shop::components {
    proc CartCount {} {
        set cart [context "cart" [jarr {}]]
        return (<b>{$cart.length} in the cart</b>)
    }

    proc AddToCart {sku:string} {
        set cart [context "cart" [jarr {}]]
        return (
            <button disabled={$cart.includes($sku)} onClick={() => $cart = [...$cart, $sku]}>
                {$cart.includes($sku) ? "In the cart" : "Add"}
            </button>
        )
    }
}
```

```tcl
# ui/pages/index.lynt
namespace eval shop::pages {
    proc Shop {} {
        return (
            <main>
                <CartCount />
                <AddToCart sku="sencha" />
                <AddToCart sku="oolong" />
            </main>
        )
    }
}
```

With `"navigation": "spa"` the value stays while the visitor goes from page to page. A full load starts again with the first value.

## Starting with the server's value

The first component that asks gives the first value. A layout can read it from the server:

```tcl
# ui/pages/layout.lynt
namespace eval shop::pages {
    proc ShopLayout {children} {
        set who [expr {[::lyn::auth::check] ? [dict get [::lyn::auth::user] name] : ""}]
        set user [context "user" $who]
        return (
            <div>
                <header>{$user ? $user : <a href="/login">Sign in</a>}</header>
                {$children}
            </div>
        )
    }
}
```

Everything in a context can be read in the browser. Give it only what this visitor may see.

## Messages from anywhere

`lynt ui:add Toast` copies a component that shows what others put in the context `toast`:

```tcl
# ui/components/save.lynt
namespace eval shop::components {
    proc Save {} {
        set toast [context "toast" ""]
        return (<button onClick={() => $toast = "Saved"}>Save</button>)
    }
}
```
