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
