#!/usr/bin/env bash
# Build what the llm-os guest downloads at boot: the compiled uapg beams as
# a tar and bench/server.exs, served on 127.0.0.1:18200 (the guest reaches it
# as 10.0.2.2:18200). Run from the repository root; Ctrl-C stops the server.
set -euo pipefail
www="${WWW:-$(mktemp -d)}"
mix compile >/dev/null
# COPYFILE_DISABLE: macOS tar would otherwise add ._ AppleDouble files.
COPYFILE_DISABLE=1 tar cf "$www/uapg.tar" -C _build/dev/lib/uapg ebin
cp bench/server.exs "$www/server.exs"
echo "serving $www on 127.0.0.1:18200"
exec python3 -I -m http.server 18200 --bind 127.0.0.1 --directory "$www"
