# Editors

`lynt lsp` is a language server: it shows the errors of `lynt check` while you type, for the file together with the rest of its project, and
completes the names of guards and declarations. Any editor that can start a language server can use it. `lynt` must be on your `PATH`.

## Neovim

Neovim 0.11 or newer:

```lua
-- ~/.config/nvim/init.lua
vim.filetype.add({ extension = { lynt = 'lynt', ltcl = 'lynt' } })
vim.lsp.config('lynt', { cmd = { 'lynt', 'lsp' }, filetypes = { 'lynt' }, root_markers = { 'lyn.json' } })
vim.lsp.enable('lynt')
```

Colors come from the syntax for Tcl: `:set syntax=tcl`.

## Helix

```toml
# ~/.config/helix/languages.toml
[language-server.lynt]
command = "lynt"
args = ["lsp"]

[[language]]
name = "lynt"
scope = "source.lynt"
file-types = ["lynt", "ltcl"]
roots = ["lyn.json"]
language-servers = ["lynt"]
```

## VS Code

The [Lyn extension](https://github.com/lynjsx/lyn-editors) colours `.lynt` files, shows errors as you type and completes names. Download the
`.vsix` file of its [latest release](https://github.com/lynjsx/lyn-editors/releases?q=vscode-v&expanded=true) and run **Extensions: Install from
VSIX**. It starts `lynt lsp`, so `lynt` has to be on your `PATH`.

It doesn't know `.ltcl` files yet: add `"files.associations": {"*.ltcl": "lynt"}` to your settings for the colours.

## Is it running?

```bash
printf 'Content-Length: 58\r\n\r\n{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}' | lynt lsp
# {"jsonrpc":"2.0","id":1,"result":{"serverInfo":{"name":"lyn-tcl-lsp","version":"0.3.0"},…
```

## What it doesn't do

No definitions, hover texts or renaming. Plain `.tcl` files aren't checked.
