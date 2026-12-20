# Hot Reloading

`lynt serve` watches the app. Save a file, and the open pages show the change. They keep the scroll position and the state of their
components. Only a component that stands inside another one with state starts again.

| Change | What happens |
| --- | --- |
| `.lynt` files | Compiled again, and open pages are updated in place |
| Stylesheets in `public/` | Only the stylesheets are loaded again |
| `.tcl` files, `lyn.json`, `.env` | Start `lynt serve` again. Sign-ins are lost, because sessions are in its memory |

A file with an error shows the message on the page, with its file and line. Save the fix, and the page comes back.

Pages ask `/_lyn/hmr` every two seconds. It answers this computer only, and doesn't exist in production. `lynt serve --no-hot` turns it off.

## Debug in VS Code

`lynt new` writes a `.vscode/` folder, so you can click in the margin of a `.lynt` file and stop there. Open the folder of the app in VS Code
and pick **Lyn: browser only** in the **Run and Debug** view. It starts `lynt serve`, or uses the one that runs already, and opens Chrome on
`http://127.0.0.1:8080`.

- Breakpoints stop in event handlers and in `fn`. Each statement has a line to stop on.
- They don't stop in the Tcl lines of a component or in server functions. There are no server options, because no Tcl debugger for VS Code has
  been checked with `.lynt` files. Use `puts` there, which writes to the terminal of `lynt serve`, and [Studio](studio.md).
- If Chrome's DevTools are open as well, both stop at the same breakpoint. Close DevTools, or continue in both.
- The task runs `lynt`, so it has to be on the `PATH` that VS Code has. Otherwise write the full path in `tasks.json`.
- If another program has port 8080, the task says so and stops. Choose another port in both files.
- Pages of the dev server carry the source maps for this. They name the `.lynt` file by its path and hold none of its text, so DevTools alone
  can't show it: the editor can. Pages without hot reloading (`--no-hot`, production) have no source maps.

`"debug.allowBreakpointsEverywhere"` lets you set breakpoints in `.lynt` files. For an app that has no `.vscode` folder yet, add these three
files. `.vscode/launch.json`:

```json
{
  "version": "0.2.0",
  "configurations": [
    {
      "name": "Lyn: browser only",
      "type": "chrome",
      "request": "launch",
      "url": "http://127.0.0.1:8080",
      "webRoot": "${workspaceFolder}",
      "skipFiles": ["**/_lyn/**"],
      "preLaunchTask": "lynt serve"
    }
  ]
}
```

`.vscode/tasks.json`:

```json
{
  "version": "2.0.0",
  "tasks": [
    {
      "label": "lynt serve",
      "type": "shell",
      "command": "lynt serve --reuse",
      "options": { "cwd": "${workspaceFolder}" },
      "isBackground": true,
      "problemMatcher": {
        "owner": "lyn",
        "pattern": { "regexp": "^(__lyn_none__)(\\d+)(.*)$", "file": 1, "line": 2, "message": 3 },
        "background": {
          "activeOnStart": true,
          "beginsPattern": "^__lyn_none__$",
          "endsPattern": "^Lyn-Tcl (already )?serving "
        }
      }
    }
  ]
}
```

`.vscode/settings.json`:

```json
{
  "debug.allowBreakpointsEverywhere": true
}
```
