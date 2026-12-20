# AG-UI: a core interrupt reason `auth_required`

- **올릴 곳**: https://github.com/ag-ui-protocol/ag-ui/issues/new (기능 제안 이슈)
- **규칙**:
  - 라이선스는 MIT이고 CLA는 없습니다.
  - `CONTRIBUTING.md`는 큰 변경 전에 먼저 연락하라고 합니다. 순서는 이슈를 먼저 열고, 해당 영역의 코드 오너를 태그하고, 로드맵에서 다뤄지는 흐름입니다.
  - 그래서 PR이 아니라 이슈로 시작합니다. 태그할 오너는 올리기 직전에 `CODEOWNERS`에서 `docs/concepts/` 담당을 확인할 것.
  - `docs/concepts/interrupts.mdx`의 "Reason taxonomy"는 `core:` 접두사를 앞으로의 명세 추가용으로 예약해 둡니다. 맨 이름(`auth_required`)과 `core:auth_required` 중 무엇이 맞는지는 메인테이너에게 묻습니다.
- **중복 확인(2026-12-21)**: "auth_required", "interrupt reason auth", "sign in interrupt"로 이슈·PR을 찾았지만 같은 제안은 없었습니다. 올리기 직전에 다시 찾을 것.
- **근거**:
  - AG-UI `docs/concepts/interrupts.mdx` "Reason taxonomy": 핵심 값은 `tool_call`, `input_required`, `confirmation`이고, 나머지는 `<framework>:<name>`입니다.
  - A2A `TASK_STATE_AUTH_REQUIRED`(`specification/a2a.proto`), MCP 인가 흐름(401 응답, URL 모드 elicitation).
  - 우리 공개 저장소: [`lib/uapg/model/union_task.ex`](https://github.com/baryonlabs/union-agent-protocol/blob/52da6d0/lib/uapg/model/union_task.ex)의 `to_agui_outcome/1`이 A2A 상태를 `uapg:auth_required`로 내보냅니다. 상위 항목은 [ag-ui.md](../ag-ui.md) AGUI-1입니다.

## 한국어 요약

AG-UI의 interrupt `reason`에는 "사용자가 로그인하거나 권한을 줘야 계속할 수 있음"을 나타내는 핵심 값이 없습니다. AG-UI가 앞단에 서는 프로토콜들은 모두 이 상태를 갖고 있습니다(A2A `TASK_STATE_AUTH_REQUIRED`, MCP 인가 흐름). 그런데 지금은 프레임워크마다 자기 이름(`uapg:auth_required`, `langgraph:...` 등)을 붙여야 해서, 클라이언트가 일관된 "로그인하고 계속하기" UI를 그릴 수 없습니다. 핵심 값 `auth_required`(또는 `core:auth_required`)를 더하자는 제안입니다. 함께 올 수 있는 필드(열 URL, 인가 대상)는 예시로만 적습니다. 자격 증명은 AG-UI로 오가지 않는다는 점을 분명히 합니다.

---

## Body (English)

**Title:** Interrupts: add a core reason for "the run needs the user to sign in"

**Summary.** Add `auth_required` (or `core:auth_required`, if the reserved prefix is the intended form) to the core interrupt reasons: *the run cannot continue until the user signs in or grants access to a resource.*

**Why.** The core reasons today are `tool_call`, `input_required` and `confirmation` (`docs/concepts/interrupts.mdx`, "Reason taxonomy"). Anything else is namespaced `<framework>:<name>`. Pausing for sign-in is common in the agents AG-UI fronts:

- A2A has a task state for it, `TASK_STATE_AUTH_REQUIRED`.
- MCP servers answer 401 and start an authorization flow; URL-mode elicitation sends the user to a page to finish it.
- Agent frameworks that call third-party APIs on the user's behalf need the same thing.

Because there is no core value, each integration picks its own name. Ours, a gateway that maps A2A tasks to AG-UI, emits `uapg:auth_required`. A client that wants to show one "Sign in to continue" prompt has to know every framework's name for it. `input_required` is close but does not tell the client that the answer is a sign-in step outside the chat rather than text or a form.

**Proposal.**

- Add `auth_required` to the core reason list: "The run needs the user to sign in, or to grant access, before it can continue."
- Suggested (optional) fields, in `metadata` or as optional properties: a URL the client should open, and the resource or issuer being authorized, so the client can say "Sign in to *Example Calendar*".
- Resuming carries only an acknowledgement, or nothing. Credentials and tokens never travel through AG-UI; the sign-in happens between the user and the authorization server.

**Questions.**

- Bare `auth_required` or `core:auth_required`?
- Should the URL and resource be named fields, or stay in `metadata` for now?

Happy to send a docs PR for `interrupts.mdx` if this direction is acceptable.

Reference: our mapping from A2A states to AG-UI outcomes, `to_agui_outcome/1` in https://github.com/baryonlabs/union-agent-protocol/blob/52da6d0/lib/uapg/model/union_task.ex.

*(Drafted with AI assistance and reviewed by me.)*
