# Hot Reloading

`lynt serve` watches the app. Save a file, and the open pages show the change. They keep the scroll position and the state of their
components. Only a component that stands inside another one with state starts again.

| Change | What happens |
| --- | --- |
| `.lynt` and `.ltcl` files | Compiled again, and open pages are updated in place |
| Stylesheets in `public/` | Only the stylesheets are loaded again |
| `.tcl` files, `lyn.json`, `.env` | Start `lynt serve` again. Sign-ins are lost, because sessions are in its memory |

A file with an error shows the message on the page, with its file and line, and so does an error while the page is made. The line is that of
the statement in the `.lynt` file: for an error in a Tcl procedure of another file, of the statement that called it. Server functions, and
addresses that are asked for JSON, name it too. Save the fix, and the page comes back. Only a browser on [this computer](security.md#your-development-server) gets the message, without passwords and keys; anybody
else gets "500 Internal Server Error". The terminal has all of it.

Pages ask `/_lyn/hmr` every two seconds. It answers [this computer](security.md#your-development-server) only, and doesn't exist in
production. `lynt serve --no-hot` turns it off.
