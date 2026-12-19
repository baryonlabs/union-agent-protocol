# Poppy (Personal Agent Protocol) — upstream proposals

Process: the repository does not take pull requests; open an issue (`upstream/poppy/CONTRIBUTING.md`). Security issues go through `SECURITY.md`, not public issues.

## POPPY-1: README still describes draft 0.2 as the latest — `draft`

**Problem.** `README.md` describes the versioned pages using 0.1 and 0.2 ("`/docs/0.2/spec` for draft 0.2 and `/docs/0.1/spec` for version 0.1, which is frozen"), while `content/versions/versions.json` lists 1.0 as published on 2026-11-14 and 1.1 as a draft. Readers of the repository (and AI tools summarising it) come away thinking 0.2 is current.

**Evidence.** `upstream/poppy/README.md` "Pages" section; `upstream/poppy/content/versions/versions.json`.

**Proposal.** Use 1.0 (latest published) and 1.1 (draft) as the examples in the README, or point to `versions.json` instead of naming versions.

## POPPY-2: spell out how `scope_hints` maps to MCP tool annotations — `draft`

**Problem.** §4.7 says scope hints "follow the `readOnlyHint` and `destructiveHint` annotations of MCP tools". The mapping is only exact for `changes: none` ↔ `readOnlyHint: true`. `destructiveHint: false` means "additive", which is not the same as `reversible` (an additive action such as sending a message is irreversible by §4.7's own examples). An implementer translating MCP tools into scopes, or the reverse, can easily map `destructiveHint: false` to `reversible` and under-protect the user.

**Evidence.** `upstream/poppy/content/versions/1.0/spec.mdx` §4.7; MCP `ToolAnnotations` in `upstream/mcp/schema/2026-07-28/schema.ts`.

**Proposal.** A short table in §4.7: `readOnlyHint: true` → `none`; any other combination → `irreversible` unless the server says more; note that MCP has no reversibility hint (see MCP-1 in mcp.md).
