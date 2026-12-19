#!/usr/bin/env bash
# Cross-language check: the Elixir gateway and the Dart bridge over real HTTP.
# Needs Elixir and Dart. Run from the repository root.
set -euo pipefail

port="${PORT:-4041}"
code_file="$(mktemp -u)"
llm_args=()
ask_args=()
if [[ -n "${LLM_URL:-}" ]]; then
  llm_args=(--llm "$LLM_URL" --model "${LLM_MODEL:-default}")
  ask_args=(--ask llm-os)
fi

mix run examples/mobile/dev_gateway.exs --port "$port" --e2e "$code_file" "${llm_args[@]}" &
gw=$!
trap 'kill "$gw" 2>/dev/null || true; rm -f "$code_file"' EXIT

(cd examples/mobile/uapg_bridge && dart pub get >/dev/null && \
  dart run bin/e2e.dart "http://127.0.0.1:$port/uapg/mobile/rpc" "$code_file" "${ask_args[@]}")
wait "$gw"
echo "e2e: ok"
