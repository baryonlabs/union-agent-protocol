# MCP — upstream proposals

Process: specification changes go through the [SEP process](https://modelcontextprotocol.io/community/sep-guidelines) (`upstream/mcp/CONTRIBUTING.md`). Before filing, search open SEP PRs and discussions for overlap; the repository only carries finalized SEPs.

## MCP-1: a way to say a tool's changes can be undone — `draft`

**Problem.** `ToolAnnotations` (2026-07-28 `schema.ts`) has `readOnlyHint`, `destructiveHint`, `idempotentHint`, `openWorldHint`. A client deciding whether to stop for human approval needs to know whether an action can be undone. `destructiveHint: false` only means "additive": sending a message, placing an order or paying are additive and still cannot be undone. So a careful client must treat every non-read-only tool as irreversible, and asks for approval far more often than needed.

**Evidence.**

- `upstream/mcp/schema/2026-07-28/schema.ts`, `ToolAnnotations`: no reversibility or personal-data hint.
- Poppy 1.0 §4.7 (`upstream/poppy/content/versions/1.0/spec.mdx`): `auth.scope_hints.changes` is `none | reversible | irreversible`, plus `personal_data`, and says the hints "follow the `readOnlyHint` and `destructiveHint` annotations of MCP tools". A gateway translating between the two has nothing to map `reversible` to or from.
- UAPG: `Uapg.Model.UnionCapability.changes_from_hints/2` has to map every non-read-only MCP tool to `:irreversible`.

**Proposal.** Add two optional hints to `ToolAnnotations`, with the same "hint, not a guarantee" wording as the others:

- `reversibleHint?: boolean` — if true, every change the tool makes can be undone by the same user through the same server (meaningful only when `readOnlyHint == false`). Default `false`.
- `personalDataHint?: boolean` — the tool reads or changes personal data of the user. Default `true` for non-read-only tools would be safest; open question.

Alternatively, a single `changes: "none" | "reversible" | "irreversible"` mirroring Poppy, which would make the two protocols map 1:1.

**Open questions.** Is "same user through the same server" the right scope for reversibility? Should this be an extension (`io.modelcontextprotocol/...`) rather than core?

## MCP-2: dual-era discovery leaves a legacy session open — `draft`, low priority

**Problem.** The 2026-07-28 Backward Compatibility rules (`basic/transports/streamable-http.mdx`, "Backward Compatibility") tell a dual-era client to try a modern request and fall back to `initialize`. A client that only wanted to *discover* the server (a gateway, a catalog crawler) now holds a legacy session (`Mcp-Session-Id`) it will never use. The spec does not say whether it should send `DELETE` to end it.

**Evidence.** `streamable-http.mdx` lines ~656–672 (fallback); 2025-11-25 transport for session termination via `DELETE`. UAPG `Uapg.Discovery.Probes.mcp_at/2` records `session_id` and currently does not close it.

**Proposal.** One sentence in the Backward Compatibility section: a client that falls back to `initialize` only to discover a server SHOULD terminate the session (HTTP `DELETE` with `Mcp-Session-Id`) when done. Or point discovery-only clients at Server Cards (SEP-2127), which need no session.

## MCP-3: saying that a tool asks its own user, and proving the answer — `draft`

**Problem.** On a phone, the MCP server is often the app itself (the MCP Kotlin and Swift SDKs run there; see docs/research.md, "모바일 확장 조사"), and the app asks the person holding the phone before it acts: Android AppFunctions leave confirmation to the app, App Intents have `requestConfirmation`. The client (an agent elsewhere) cannot see that. It either asks for approval a second time, or trusts that the server asked, with nothing to show for it later. `ToolAnnotations` describes what a tool does, not who confirms it, and a tool result carries no record of a confirmation.

**Evidence.**

- `upstream/mcp/schema/2026-07-28/schema.ts`, `ToolAnnotations`: four behaviour hints, nothing about confirmation by the server's own user.
- Elicitation lets a server ask the *client's* user; it does not cover a server that has its own user interface and its own person.
- UAPG Mobile Extension draft 0.2 (`spec/mobile/README.md` §3 `confirmation`, §8.2): the card says `confirmation: "device"`, and the device returns a receipt signed with a key bound at pairing, over the invocation id, a hash of the exact arguments, and the decision. The reference gateway refuses a completion without it and stores it with the task (`Uapg.Mobile.Hub`, `Uapg.Mobile.Proof`).

**Proposal.** Two optional, independent pieces:

- `ToolAnnotations.serverConfirmsHint?: boolean` — the server asks its own user before making changes. A client MAY then skip its own prompt for non-destructive tools. Hint, not a guarantee, like the others.
- A reserved `_meta` key on `CallToolResult`, e.g. `io.modelcontextprotocol/confirmation`, holding a compact JWS (`typ: "uapg-receipt+jwt"` shape: `{callId, argumentsHash, decision, iat}`) signed with a key the client learned out of band or from the server's identity. Canonical-JSON SHA-256 for `argumentsHash`, so both sides can recompute it.

**Open questions.** Which key: a per-server key published with a Server Card, or a per-session key? Whether a hash-of-arguments definition belongs in core or an extension. Whether the hint invites clients to skip prompts they should keep (a hostile server can claim anything; the receipt is what makes the claim checkable).
