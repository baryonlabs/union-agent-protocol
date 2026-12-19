# A2UI — upstream proposals

Process: GitHub issues on `a2ui-project/a2ui`; contributions need the Google CLA (`upstream/a2ui/CONTRIBUTING.md`).

## A2UI-1: tag specification versions — `draft`, low priority

**Problem.** Releases are tagged per SDK (`cli-v0.7.0`, `python/a2ui-agent-sdk/v0.14.1`, ...). The specification's own version (v1.0 current) is only visible in `specification/versions.json`, so a tracker cannot ask "which commit is spec v1.0".

**Evidence.** `gh api repos/a2ui-project/a2ui/releases` (2026-12-19); `upstream/a2ui/specification/versions.json`. UAPG's `scripts/sync-upstreams.sh` reads `versions.json` for this reason.

**Proposal.** Tag `spec/v1.0` (and later versions) at the commit where a version becomes `current`.
