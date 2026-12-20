#!/usr/bin/env bash
# On-device check: the Flutter app on an Android emulator (or phone) against
# the Elixir dev gateway. Run from the repository root with one device
# attached; DEVICE picks one (`flutter devices`).
set -euo pipefail

port="${PORT:-4041}"
stub_port="${STUB_PORT:-18099}"
code_file="$(mktemp -u)"
python3 -I examples/mobile/llm_stub.py "$stub_port" >/dev/null 2>&1 &
stub=$!
# Attestation is recorded, not required: an emulator's Keystore attests in
# software, under a root that is not Google's. ATTESTATION=required with a
# real phone checks the whole chain.
mix run examples/mobile/dev_gateway.exs --host 0.0.0.0 --port "$port" --e2e "$code_file" --wait-s 300 \
  --llm "http://127.0.0.1:$stub_port/v1" --attestation "${ATTESTATION:-optional}" --allow-software &
gw=$!
trap 'kill "$gw" "$stub" 2>/dev/null || true; rm -f "$code_file"' EXIT

for _ in $(seq 1 100); do [[ -s "$code_file" ]] && break; sleep 0.2; done
code="$(cat "$code_file")"

(cd examples/mobile/notes_app && flutter test integration_test ${DEVICE:+-d "$DEVICE"} \
  --dart-define=UAPG_CODE="$code" --dart-define=UAPG_CHAT=true \
  --dart-define=UAPG_ENDPOINT="${ENDPOINT:-http://10.0.2.2:$port/uapg/mobile/rpc}")
wait "$gw"
echo "device e2e: ok"
