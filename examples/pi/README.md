# Wiring pi into Allegro

[pi](https://github.com/earendil-works/pi) has no native ACP mode. The
[`pi-acp`](https://www.npmjs.com/package/pi-acp) adapter bridges ACP to
`pi --mode rpc`, so allegro-claude can drive pi the same way it drives any
other ACP agent.

## 1. Install the adapter

```bash
npm install -g pi-acp
```

## 2. Register the model

Copy `allegro.ilinit` to `~/pcbenv/allegro.ilinit` (or append it to an
existing one) and fix the paths. It registers one `Pi (ACP)` entry whose
`driver` is the wrapper script below, plus the optional `model` field that
becomes ACP `session/set_model`.

## 3. Use the launcher wrapper

Copy `acl_pi_acp.sh` next to the ilinit, `chmod +x` it, and point the
`driver` at it. The wrapper exists because Allegro puts its own `bin`
directory first on `PATH`; that `node` cannot load outside Allegro, and
`pi-acp`'s shebang is `#!/usr/bin/env node`.

## 4. Give pi the allegro tools

Unlike most ACP agents, `pi-acp` accepts the `mcpServers` sent in
`session/new` but does not forward them to pi. Configure the allegro MCP
server on pi's side instead, in one of:

- `<launch-dir>/.mcp.json` - project scope, searched from the directory
  Allegro was started in, upward (copy `.mcp.json` here)
- `~/.pi/mcp.json` - user scope, applies to every pi session

The server script is staged by allegro-claude at
`~/.local/share/allegro_claude/allegro_mcp.py`; use its absolute path in
the config. The per-session tag is passed through the environment
(`ACL_SESSION_TAG`), so no extra arguments are needed.

Start Allegro from the directory that contains `.mcp.json`:

```bash
cd /path/to/project
allegro design.brd
```

then run `claude` (the command name is historical) in the Allegro command
line. Set `ACL_AUTOSTART` to open the panel automatically:

```bash
ACL_AUTOSTART="count the nets" allegro design.brd
```
