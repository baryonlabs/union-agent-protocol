#!/usr/bin/env bash
# Follow the upstream protocol repositories pinned under upstream/.
#
#   scripts/sync-upstreams.sh            # report what changed upstream, change nothing
#   scripts/sync-upstreams.sh --apply    # also move the submodules to the new commits
#   scripts/sync-upstreams.sh mcp a2a    # only these
#
# For each protocol it prints the pinned and latest commit, the commits that
# touch the spec paths listed in upstream/manifest.tsv, and the newest
# release tag. With --apply, commit the result with the printed summary.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

apply=0
only=()
for a in "$@"; do
  case "$a" in
    --apply) apply=1 ;;
    -h|--help) sed -n '2,11p' "$0"; exit 0 ;;
    *) only+=("$a") ;;
  esac
done

while IFS=$'\t' read -r name repo branch paths tagre _license; do
  [[ -z "$name" || "$name" == \#* ]] && continue
  if ((${#only[@]})); then
    want=0
    for o in "${only[@]}"; do [[ "$o" == "$name" ]] && want=1; done
    ((want)) || continue
  fi
  dir="upstream/$name"
  echo "== $name ($repo@$branch)"
  # The pinned commit is the one this repository records (the index).
  old=$(git rev-parse ":$dir" 2>/dev/null || git rev-parse "HEAD:$dir")
  git submodule update --init --depth 1 -- "$dir" >/dev/null 2>&1 \
    || { echo "   cannot check out $dir at ${old:0:12}"; continue; }
  since=$(git -C "$dir" log -1 --format=%cI "$old")
  # Fetch only the history since the pinned commit, so old..new resolves.
  git -C "$dir" fetch --quiet --shallow-since="$since" origin "$branch"
  new=$(git -C "$dir" rev-parse FETCH_HEAD)

  if [[ "$old" == "$new" ]]; then
    echo "   up to date at ${old:0:12}"
  else
    total=$(git -C "$dir" rev-list --count "$old..$new")
    echo "   ${old:0:12} -> ${new:0:12}  ($total commits)"
    # shellcheck disable=SC2086
    spec=$(git -C "$dir" log --oneline --no-merges "$old..$new" -- $paths | head -20)
    if [[ -n "$spec" ]]; then
      echo "   spec changes ($paths):"
      while IFS= read -r line; do echo "     $line"; done <<<"$spec"
    else
      echo "   no commits under: $paths"
    fi
    if ((apply)); then
      git -C "$dir" checkout --quiet "$new"
      echo "   applied: $dir now at ${new:0:12}"
    fi
  fi

  if [[ "$tagre" != "-" ]]; then
    tag=$(git -C "$dir" ls-remote --tags --refs origin | awk '{sub("refs/tags/","",$2); print $2}' \
      | grep -E "$tagre" | sort -V | tail -1 || true)
    echo "   newest release tag: ${tag:-none}"
  fi
  # Protocols that version the spec in a file rather than by tag.
  case "$name" in
    a2ui) vf="$dir/specification/versions.json" ;;
    poppy) vf="$dir/content/versions/versions.json" ;;
    *) vf="" ;;
  esac
  if [[ -n "$vf" && -f "$vf" ]] && command -v python3 >/dev/null; then
    python3 -I - "$vf" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
vs = d["versions"] if isinstance(d, dict) else d
out = [f'{v.get("version") or v.get("id")}:{v.get("status") or ("published " + v["published"] if v.get("published") else "draft")}' for v in vs]
print("   spec versions (pinned commit): " + ", ".join(out))
PY
  fi
done < upstream/manifest.tsv

if ((apply)); then
  echo
  echo "Review with: git diff --submodule=log upstream/"
fi
