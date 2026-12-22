# Uploads and Storage

## An upload

```tcl
# ui/pages/photo.lynt
namespace eval album::pages {
    proc Photo {} {
        set url [state ""]
        set error [state ""]
        set busy [state false]

        fn picked {e} {
            const file = e.target.files[0];
            if (!file) return;
            $busy = true;
            $error = "";
            try {
                $url = uploadFile("/api/photos", file).url;
            } catch (err) {
                $error = err.message;
            }
            $busy = false;
        }

        return (
            <main>
                <input type="file" accept="image/*" disabled={$busy} onChange={picked} />
                <p class="error">{$error}</p>
                {$url ? <img src={$url} alt="Your photo" /> : null}
            </main>
        )
    }
}
```

```tcl
# ui/api/photos.lynt
namespace eval album::api {
    # @Route("POST", "/api/photos")
    # @Auth
    proc add_photo {req} {
        if {![dict exists $req files file]} { ::lyn::throw_http 422 "Please choose a file" }
        set file [dict get $req files file]
        ::lyn::upload::validate $file -maxBytes 5000000 -allowedMimes {image/png image/jpeg}
        set key "[::lyn::crypto::random_hex 16].[::lyn::upload::safe_extension [dict get $file sniffedMime]]"
        ::lyn::storage::put $key [dict get $file data] photos
        return [obj url [jstr [::lyn::storage::temporary_url $key 3600 photos]]]
    }

    # The address of the links: only a link that Lyn signed, and only until it expires
    # @Route("GET", "/photos/{key}")
    proc show_photo {key:string expires:string signature:string} {
        if {![::lyn::storage::verify_temporary_url $key $expires $signature photos]} { ::lyn::throw_http 403 "This link has expired" }
        set data [::lyn::storage::get $key photos]
        return [::lyn::http::response 200 [list [list Content-Type [::lyn::upload::sniff_mime $data]] {Content-Disposition inline}] $data]
    }
}
```

```tcl
# app/boot.tcl
::lyn::storage::register_local photos [file join [file dirname [info script]] .. storage photos] /photos
```

`[dict get $req files]` has a file for each field of the form. `uploadFile` sends the field `file`.

| Key of a file | |
| --- | --- |
| `data`, `size` | Its bytes, and how many |
| `sniffedMime` | What it is, by its content |
| `name`, `clientMime` | What the visitor says: never trust these, and never use `name` as a path |

`::lyn::upload::validate` answers with status 422 when the file doesn't fit:

| Option | Default |
| --- | --- |
| `-maxBytes` | 10 MB |
| `-allowedMimes` | All. `{image/*}` is every picture |
| `-allowedExtensions` | All |
| `-field` | `file`: the name in the errors |

The whole request may have 50 MB. It is held in memory while it arrives.

## Storage

| Command | |
| --- | --- |
| `::lyn::storage::put key bytes ?disk? ?type?` | Writes a file, `2026/june.pdf` |
| `::lyn::storage::get key ?disk?` | Its bytes |
| `::lyn::storage::exists key ?disk?`, `::lyn::storage::delete key ?disk?` | |
| `::lyn::storage::temporary_url key seconds disk` | A link that works that long, for whoever has it. Signed with `APP_KEY` |
| `::lyn::storage::verify_temporary_url key expires signature disk` | Whether the link is good |

A key can't leave the disk's folder: `../` and links to other places are errors. A disk without a name is called `local`.

## S3

```tcl
# app/cloud.tcl
::lyn::storage::register_s3 backups my-bucket eu-central-1 [::lyn::env::get S3_KEY] [::lyn::env::get S3_SECRET]
# MinIO and other servers: their address, and 1 for the bucket in the path
::lyn::storage::register_s3 archive my-bucket us-east-1 [::lyn::env::get S3_KEY] [::lyn::env::get S3_SECRET] http://127.0.0.1:9000 1
```

Links to files in S3 lead to S3, so they need no endpoint of yours. Requests go through `curl`, and the server waits for them:
[Limits](limits.md#one-process).
