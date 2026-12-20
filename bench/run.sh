#!/usr/bin/env bash
# Run the mobile benchmark on this machine: the bench gateway and the LLM
# stand-in in their own processes, the client in a third. Results go to
# bench/results/<label>.json and the table to stdout. Run from the repository
# root. SCALE=0.2 for a quick run.
set -euo pipefail
label="${LABEL:-host-$(uname -s | tr '[:upper:]' '[:lower:]')-$(uname -m)}"
port="${PORT:-4070}"
stub_port="${STUB_PORT:-18096}"
pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true' EXIT
ulimit -n 8192 2>/dev/null || true

python3 -I examples/mobile/llm_stub.py "$stub_port" --delay 0 --words 100 >/dev/null 2>&1 &
pids+=($!)
UAPG_BENCH_LLM="http://127.0.0.1:$stub_port/v1" mix run bench/server.exs "$port" &
pids+=($!)
for _ in $(seq 1 100); do
  curl -s -o /dev/null "http://127.0.0.1:$port/bench/stats" && break
  sleep 0.2
done

mkdir -p bench/results
mix run bench/mobile_bench.exs --url "http://127.0.0.1:$port" --label "$label" \
  --out "bench/results/$label.json" --scale "${SCALE:-1.0}" \
  --sessions "${SESSIONS:-0,100,250,500,1000}" --upstream
