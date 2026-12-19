#!/usr/bin/env bash
# Refresh the vendored attestation trust anchors (priv/attestation/) and print
# their fingerprints. Compare them with priv/attestation/README.md and the
# vendors' pages before committing.
set -euo pipefail

dir="$(cd "$(dirname "$0")/.." && pwd)/priv/attestation"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

curl -fsSL https://android.googleapis.com/attestation/root -o "$tmp/google.json"
python3 -I -c 'import json,sys; print("\n".join(json.load(open(sys.argv[1]))))' "$tmp/google.json" \
  > "$dir/google_key_attestation_roots.pem"
curl -fsSL https://www.apple.com/certificateauthority/Apple_App_Attestation_Root_CA.pem \
  -o "$dir/apple_app_attestation_root_ca.pem"

for f in "$dir"/*.pem; do
  echo "== $(basename "$f")"
  awk '/BEGIN CERT/{n++} {print > ("'"$tmp"'/c" n ".pem")}' "$f"
  for c in "$tmp"/c*.pem; do
    openssl x509 -in "$c" -noout -subject -fingerprint -sha256 2>/dev/null || echo "(unreadable by this openssl)"
  done
  rm -f "$tmp"/c*.pem
done
