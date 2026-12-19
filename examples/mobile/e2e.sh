#!/usr/bin/env bash
# Cross-language check: the Elixir gateway and the Dart bridge over real HTTP.
# Pairing with a device key, a confirmed invocation with a signed receipt,
# key rotation, and an agent reply, whole and streamed. Uses a local stand-in
# for llm-os unless LLM_URL points at a real one. Needs Elixir, Dart, Python 3.
# Run from the repository root.
set -euo pipefail

port="${PORT:-4041}"
code_file="$(mktemp -u)"
pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true; rm -f "$code_file"' EXIT

if [[ -z "${LLM_URL:-}" ]]; then
  stub_port="${STUB_PORT:-18099}"
  python3 -I examples/mobile/llm_stub.py "$stub_port" &
  pids+=($!)
  LLM_URL="http://127.0.0.1:$stub_port/v1"
fi

mix run examples/mobile/dev_gateway.exs --port "$port" --e2e "$code_file" \
  --llm "$LLM_URL" --model "${LLM_MODEL:-default}" &
gw=$!
pids+=("$gw")

(cd examples/mobile/uapg_bridge && dart pub get >/dev/null && \
  dart run bin/e2e.dart "http://127.0.0.1:$port/uapg/mobile/rpc" "$code_file" --ask llm-os)
wait "$gw"
echo "e2e: ok"
