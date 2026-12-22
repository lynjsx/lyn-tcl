# Hot Reloading

`lynt serve` watches the app. Save a file, and the open pages show the change. They keep the scroll position and the state of their
components. Only a component that stands inside another one with state starts again.

| Change | What happens |
| --- | --- |
| `.lynt` files | Compiled again, and open pages are updated in place |
| Stylesheets in `public/` | Only the stylesheets are loaded again |
| `.tcl` files, `lyn.json`, `.env` | Start `lynt serve` again. Sign-ins are lost, because sessions are in its memory |

A file with an error shows the message on the page, with its file and line. Save the fix, and the page comes back.

Pages ask `/_lyn/hmr` every two seconds. It answers [this computer](security.md#your-development-server) only, and doesn't exist in
production. `lynt serve --no-hot` turns it off.
