# AG-UI — upstream proposals

Process: open a GitHub issue first (`upstream/ag-ui/CONTRIBUTING.md`).

## AGUI-1: a core interrupt reason for "needs sign-in" — `draft`

**Problem.** Interrupt `reason` core values are `tool_call`, `input_required` and `confirmation` (`docs/concepts/interrupts.mdx`, "Reason taxonomy"); anything else must be namespaced (`<framework>:<name>`). A run that pauses because the user must sign in or grant access is common across the protocols AG-UI fronts: A2A has `TASK_STATE_AUTH_REQUIRED`, Poppy 1.0 has sign-in during a conversation (§8.11), MCP answers 401 and starts an authorization flow. Each framework now picks its own custom reason, so a client cannot show one consistent "Sign in to continue" UI.

**Evidence.** `upstream/ag-ui/docs/concepts/interrupts.mdx` lines ~169–190; A2A `TASK_STATE_AUTH_REQUIRED` in `upstream/a2a/specification/a2a.proto`. UAPG `Uapg.Model.UnionTask.to_agui_outcome/1` has to emit `uapg:auth_required`.

**Proposal.** Add `auth_required` as a core value: "The run needs the user to sign in or grant access before it can continue." Typical companion fields: a URL to open (in `metadata` or a new optional `authUrl`), and the resource/issuer being authorized. The resume payload is just an acknowledgement; credentials never travel through AG-UI.
