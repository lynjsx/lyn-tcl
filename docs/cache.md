# Cache

```tcl
# ui/pages/rates.lynt
namespace eval shop::pages {
    proc slow_rates {} { return [obj eur [jdouble 1.08] gbp [jdouble 1.27]] }

    proc Rates {} {
        # Asked for once in ten minutes
        set rates [::lyn::cache::remember rates 600 { slow_rates }]
        return (<p>1 euro is {$rates.eur} dollars</p>)
    }
}
```

| Command | |
| --- | --- |
| `::lyn::cache::put key value ?seconds? ?tags?` | Without seconds: until it is removed |
| `::lyn::cache::get key ?default?` | The value, or the default |
| `::lyn::cache::remember key seconds { … }` | The value that is there, or the result of the script, which is kept |
| `::lyn::cache::forget key` | Removes one |
| `::lyn::cache::flush_tag prices` | Removes all that have the tag |
| `::lyn::cache::clear` | Removes all of them |

```tcl
# app/prices.tcl
namespace eval shop {
    proc save_price {id price} {
        ::lyn::db::execute {UPDATE teas SET price = ? WHERE id = ?} [list $price $id]
        ::lyn::cache::flush_tag prices
    }
    proc cached_list {} {
        set list [::lyn::cache::get price_list]
        if {$list eq ""} {
            set list [::lyn::db::query {SELECT id, price FROM teas}]
            ::lyn::cache::put price_list $list 3600 {prices}
        }
        return $list
    }
}
```

## Redis

The cache is in the memory of the server, with 10,000 entries at most. With several servers, share it:

```tcl
# app/boot.tcl
source [file join [file dirname [info script]] prices.tcl]
::lyn::cache::use_redis 127.0.0.1 6379 [dict create password [::lyn::env::get REDIS_PASSWORD] prefix shop:]
```

| Option | |
| --- | --- |
| `user`, `password` | |
| `db` | Its number |
| `prefix` | Goes before every key |
| `timeout` | Milliseconds to wait for an answer |

`::lyn::cache::command INCR visits` sends any command to Redis. The connection isn't encrypted: keep Redis on the same computer or in a
private network.

Never cache something of one visitor under a key that others use.
