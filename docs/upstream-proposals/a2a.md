# A2A — upstream proposals

Process: GitHub issues and pull requests on `a2aproject/A2A` (`upstream/a2a/CONTRIBUTING.md`). Search existing issues and discussions first — schema-on-skills has likely been discussed.

## A2A-1: optional input/output schema on AgentSkill — `draft`

**Problem.** `AgentSkill` (v1.0.1 `specification/a2a.proto`) has `id`, `name`, `description`, `tags`, `examples`, `input_modes`, `output_modes`, `security_requirements`, but no schema for structured input or output. When a gateway exposes an MCP tool as an A2A skill, the tool's JSON Schema is lost; the A2A client can only send free text and hope the agent parses it. Going the other way, an A2A skill can only become an MCP tool with a single free-text argument.

**Evidence.** `upstream/a2a/specification/a2a.proto`, `message AgentSkill`. UAPG `Uapg.Convert.McpA2a.to_a2a_skill/1` returns `lossy: [:input_schema, :output_schema, ...]` for every MCP tool that has schemas; `to_mcp_tool/1` gives A2A skills a `{"message": string}` schema.

**Proposal.** Optional `input_schema` / `output_schema` (`google.protobuf.Struct` holding a JSON Schema 2020-12 document) on `AgentSkill`, applying to a `DataPart` in the request/response message when `application/json` is among the skill's modes. No change for text-only skills.

## A2A-2: side-effect hints on AgentSkill — `draft`

**Problem.** A client (or a gateway doing human-in-the-loop) cannot tell from an Agent Card whether a skill only reads or changes things, so it cannot decide up front whether to ask the user. `TASK_STATE_INPUT_REQUIRED` lets the *agent* ask, but only after the call started.

**Evidence.** `AgentSkill` has no such field. MCP has `ToolAnnotations`; Poppy 1.0 has `scope_hints.changes`. UAPG sets `changes: :unknown` for every A2A skill and therefore requires approval for all of them.

**Proposal.** An optional hints object on `AgentSkill` aligned with MCP `ToolAnnotations` (`read_only`, `destructive`, `idempotent`, `open_world`) and, if MCP-1 lands, reversibility. Same "hints, not guarantees" caveat.

## A2A-3: task updates for clients that cannot host a webhook (mobile) — `draft`

**Problem.** A2A's push notifications are "server-initiated HTTP POST requests to a client-provided webhook URL" (`upstream/a2a/docs/specification.md` §1 and §4.3; `TaskPushNotificationConfig.url` is REQUIRED in `specification/a2a.proto`). A phone app cannot host a reachable webhook: it sits behind carrier NAT and the OS suspends it in the background. Its options today are a held stream (`SubscribeToTask`), which the OS also cuts in the background, or polling `GetTask` per task. Neither wakes a suspended app, and per-task polling does not scale to many tasks.

**Evidence.** UAPG's Mobile Extension had to add its own device-initiated long poll for this reason (`spec/mobile/README.md` §6.3). Platform push (FCM, APNs) is how mobile apps are woken, but it needs a device token, not a URL. Research: `docs/research.md` "모바일에서 도는 MCP·A2A".

**Proposal.** Two options for discussion:

1. Allow a push config whose target is a platform push token, e.g. `{"url": "fcm://<token>"}` or a separate `pushTarget` oneof (`webhook` | `fcm` | `apns`), with the agent (or a relay it trusts) sending a content-free wake-up, after which the client calls `GetTask`/`ListTasks`. Content-free keeps task data out of the push provider.
2. Document polling with `ListTasks` and its `status_timestamp_after` filter (`a2a.proto` `ListTasksRequest`, field 7) as the supported pattern for clients without a webhook, so one poll covers all of a client's tasks. This already exists in 1.0; the gap is guidance, plus a long-poll hint so the server can hold the call until something changes.

Check existing issues about mobile clients and push before filing.
