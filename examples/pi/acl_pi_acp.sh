#!/bin/sh
# Launch the pi-acp bridge for an allegro-claude ACP session.
#
# Allegro prepends its own tools bin directory to PATH. The `node` found
# there cannot load outside Allegro, and pi-acp's shebang is
# `#!/usr/bin/env node`, so pin a PATH that resolves a normal node plus
# the npm/pip user bin directories before exec'ing the adapter.
PATH=/usr/local/bin:/usr/bin:/bin
for d in "$HOME/.npm-global/bin" "$HOME/.local/bin" "$HOME/bin"; do
  [ -d "$d" ] && PATH="$PATH:$d"
done
export PATH

if ! command -v pi-acp >/dev/null 2>&1; then
  echo "acl_pi_acp.sh: pi-acp not found; run: npm install -g pi-acp" >&2
  exit 127
fi

exec pi-acp "$@"
