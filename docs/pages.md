# Pages, Layouts and Navigation

## Files are URLs

| File in `ui/pages` | URL |
| --- | --- |
| `index.lynt` | `/` |
| `about.lynt` | `/about` |
| `blog/index.lynt` | `/blog` |
| `blog/[slug].lynt` | `/blog/hello`, with `slug` |
| `files/[...path].lynt` | `/files/a/b/c`, with `path` |
| `layout.lynt` | no URL: around every page of its folder and those below |
| `not_found.lynt` | shown for what isn't there |

A page answers `GET` and `HEAD`, and `POST` for a form that is sent to its own page. For anything else make an [endpoint](endpoints.md).

The page is the component of the file. Others beside it need a file in `ui/components`, or an address of their own with `@Route`:

```tcl
# ui/pages/product.lynt
namespace eval shop::pages {
    # @Route("/products/{id}")
    proc Product {id:int {tab:string about}} {
        set found [::lyn::db::query {SELECT id, name FROM products WHERE id = ?} [list $id]]
        if {[llength $found] == 0} { Page::not_found "There is no product $id" }
        set product [::lyn::json::from_dict [lindex $found 0] {id}]
        Page::title [dict get [lindex $found 0] name]

        return (
            <article>
                <h1>{$product.name}</h1>
                <p>Tab: {$tab}</p>
            </article>
        )
    }
}
```

```sql
-- database/migrations/20260101_120000_create_products.sql
-- UP
CREATE TABLE products (id INTEGER PRIMARY KEY, name TEXT NOT NULL);
INSERT INTO products (id, name) VALUES (7, 'Sencha');

-- DOWN
DROP TABLE products;
```

- `{id}` is the parameter `id`. It is an `int`, so `/products/x` is a 404.
- Other parameters come from the query: `/products/7?tab=price`. A value that isn't of the parameter's type gives the default: for
  `{page:int 1}`, `?page=x` is page 1.

## What a page says about itself

```tcl
# ui/pages/old.lynt
namespace eval shop::pages {
    proc Old {{to:string ""}} {
        Page::title "Moved"
        Page::meta robots noindex
        Page::head {<link rel="canonical" href="https://shop.example/products/7">}
        if {$to eq "shop"} { Page::redirect /products/7 301 }
        set path [Page::path]
        return (<p>You asked for {$path}</p>)
    }
}
```

| Command | |
| --- | --- |
| `Page::title "Cart"` | Without one: `Lyn-Tcl App` |
| `Page::meta name content` | A `<meta>` in the head |
| `Page::head $html` | Goes into the head as it is: never put a visitor's text in it |
| `Page::redirect /login` | 302, or the number you give. Stays on this site |
| `Page::not_found "No such tea"` | 404, with your `not_found.lynt` |
| `Page::path`, `Page::host` | What was asked for |
| `Page::url Product {id 7}` | `/products/7` |

## Layouts

```tcl
# ui/pages/layout.lynt
namespace eval shop::pages {
    proc ShopLayout {children} {
        Page::title "Shop"
        Page::head {<link rel="stylesheet" href="/app.css">}

        return (
            <div class="site">
                <nav><a href="/">Home</a> <Cart /></nav>
                <main>{$children}</main>
            </div>
        )
    }
}
```

```tcl
# ui/components/cart.lynt
namespace eval shop::components {
    proc Cart {} {
        set cart [context "cart" [jarr {}]]
        return (<b>{$cart.length} in the cart</b>)
    }
}
```

A layout in `ui/pages/admin/` goes inside this one, around the pages of that folder. A page's title wins over the layout's. Guards belong on
pages: on a layout they are an error.

## Not found

```tcl
# ui/pages/not_found.lynt
namespace eval shop::pages {
    proc Missing {} {
        Page::title "Not found"
        set path [Page::path]
        return (<p>Nothing at {$path}. <a href="/">Back to the shop</a></p>)
    }
}
```

One for the whole app. It gets the layout of the top folder.

## Navigation

With `"navigation": "spa"` in `lyn.json`, a click on a link loads the next page and swaps it in. The layout's state and `[context]` stay. The
address, the back button and the scroll position work as usual.

```tcl
# ui/pages/go.lynt
namespace eval shop::pages {
    proc Go {} {
        return (
            <p>
                <a href="/products/7">Swaps the page in</a>
                <a href="/products/7" data-reload>Loads it in full</a>
                <button onClick={() => navigate("/products/7")}>From a handler</button>
                <button onClick={() => navigate("/", { reload: true })}>In full: after signing in or out</button>
                <button onClick={() => navigate("?tab=price", { shallow: true, replace: true })}>Only the address</button>
            </p>
        )
    }
}
```

`"mpa"` leaves links to the browser: each loads a whole page. (`"ssr"` is an older name for it.)

## Static files

`public/logo.svg` is `/logo.svg`. Files that start with a dot, and links that lead out of `public`, aren't served. A static file wins over a
page with the same address.
