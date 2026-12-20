#!/usr/bin/env bash
# The hands-on guide (docs/hands-on/README.md) as an automated check: the
# gateway, a stand-in llm-os, a signed card, and the command-line device
# through every step. Needs Elixir, Dart and Python 3. Run from the
# repository root.
set -euo pipefail

port="${PORT:-4042}"
stub_port="${STUB_PORT:-18097}"
dir="$(mktemp -d)"
pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true; rm -rf "$dir"' EXIT

python3 -I examples/mobile/llm_stub.py "$stub_port" >/dev/null 2>&1 &
pids+=($!)

(cd examples/mobile/uapg_bridge && dart pub get >/dev/null && \
  dart compile exe bin/uapg.dart -o "$dir/uapg" >/dev/null)

# Step 7's card: signed as did:web:notes.example, and a tampered copy.
mix run examples/mobile/sign_card.exs examples/mobile/hands_on/notes.card.json \
  "$dir/signed.json" --sites "$dir/sites"
sed 's/hands-on card/tampered card/' "$dir/signed.json" > "$dir/tampered.json"

HANDS_ON_DIR="$dir" UAPG_CLI="$dir/uapg" \
  mix run examples/mobile/dev_gateway.exs --port "$port" \
  --llm "http://127.0.0.1:$stub_port/v1" --attestation optional \
  --sites "$dir/sites" --script examples/mobile/hands_on/scenario.exs
