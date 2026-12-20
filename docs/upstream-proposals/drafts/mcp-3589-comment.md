# MCP #3589: comment with a working "signed human confirmation" design

- **올릴 곳**: https://github.com/modelcontextprotocol/modelcontextprotocol/issues/3589 ("Elicitation `accept` & app-only tools don't distinguish human from client confirmation"). 열린 이슈이고, 라벨은 documentation, 댓글은 14개입니다(2026-12-21).
- **규칙**:
  - 명세와 코드는 Apache-2.0, 명세가 아닌 문서는 CC-BY 4.0입니다. CLA는 없습니다.
  - 저장소의 `AGENTS.md`는 AI 에이전트가 이슈·PR·토론을 만드는 것을 막습니다. 예외는 사용자가 메인테이너이거나 머지된 PR이 3개를 넘는 경우입니다. 그래서 **주인이 직접, 자기 계정으로** 올립니다. AI 도움을 받아 쓴 글이라고 밝히는 것을 권합니다.
  - 명세를 바꾸는 일은 SEP로 가고, Working Group의 후원이 필요합니다. 이 댓글은 SEP가 아니라 이슈 토론에 근거를 보태는 것입니다.
- **관련 SEP**: SEP-2848(대역 외 승인, 증거는 서버에 남음), SEP-2817, SEP-2787(닫힘), SEP-1932(DPoP, 본문 바인딩은 일부러 뺌), SEP-1913(`outcomes`). 올리기 직전에 상태를 다시 볼 것.
- **근거(우리 공개 저장소)**:
  - 명세 §3 `confirmation`, §6.3 `argumentsHash`, §8.2 receipts, §8.3 attestation: https://github.com/baryonlabs/union-agent-protocol/blob/52da6d0/spec/mobile/README.md
  - 검증 코드: [`lib/uapg/mobile/proof.ex`](https://github.com/baryonlabs/union-agent-protocol/blob/52da6d0/lib/uapg/mobile/proof.ex), [`lib/uapg/mobile/hub.ex`](https://github.com/baryonlabs/union-agent-protocol/blob/52da6d0/lib/uapg/mobile/hub.ex)
  - 실패 경로 테스트: [`test/uapg/mobile/failure_paths_test.exs`](https://github.com/baryonlabs/union-agent-protocol/blob/52da6d0/test/uapg/mobile/failure_paths_test.exs)
  - 비용 측정: [`bench/README.md`](https://github.com/baryonlabs/union-agent-protocol/blob/52da6d0/bench/README.md)
  - 커밋: c3515c2(proof·receipt), 6659477(attestation, 키 교체), 256a88a(실패 경로 테스트·측정), 머지 52da6d0

## 한국어 요약

이 이슈는 elicitation의 `accept`나 앱 전용 도구가 "사람이 확인했다"와 "클라이언트가 자동으로 승인했다"를 구분하지 못한다는 문제를 다룹니다. 우리는 휴대폰 앱이 MCP 서버(또는 그에 준하는 도구 제공자)일 때 이 문제를 구현으로 풀어 봤습니다. 카드에 `confirmation: "device"`를 적고, 기기가 페어링 때 등록한 키로 승인 영수증(JWS)에 서명합니다. 영수증은 호출 id, 인자의 정규 JSON 해시, 결정, 발급 시각을 담습니다. 게이트웨이는 서명, 호출 id, 인자 해시, 10분 나이 제한, 결정과 보고된 상태의 일치를 검사합니다. 키가 진짜 앱 빌드에서 나왔는지는 플랫폼 attestation으로 보탭니다. 이 댓글은 그 설계와 테스트, 비용 수치를 근거로 보태고, SEP-2848과 어떻게 다른지(증거가 서버가 아니라 호출자 쪽 감사 기록에 남음)를 적습니다. 무엇을 MCP에 넣자는 결론은 내리지 않고 질문으로 끝냅니다.

---

## Body (English)

We hit this distinction from the other side and built one way to make it checkable, in case a working data point helps the discussion.

**Setting.** In our case the tool provider is a phone app (UAPG Mobile Extension, a draft spec with a reference gateway, Apache-2.0). The app asks the person holding the phone before acting, as Android AppFunctions and App Intents expect. The caller is an agent elsewhere, so it has the same problem as this issue: an "accepted" result does not show whether a person saw the request, and which arguments they saw.

**What we did.**

1. The tool's card declares `confirmation: "device"`: the provider itself asks its user.
2. At pairing, the device registers a key (Ed25519 or P-256). Optionally, platform attestation (Android Key Attestation, Apple App Attest or Play Integrity) shows the key was made by a genuine build of the named app.
3. Each invocation carries `argumentsHash`: base64url SHA-256 of the canonical JSON of the arguments (keys sorted by code point, no whitespace). The device recomputes it from what it shows the user.
4. After the user answers, the device returns a compact JWS, `typ: "uapg-receipt+jwt"`, claims `{invocationId, argumentsHash, decision: "approved" | "declined", iat}`, signed with the device key.
5. The gateway rejects the completion unless the signature verifies against that device's key, `invocationId` and `argumentsHash` match what it queued, `iat` is at most 10 minutes old, and `decision` agrees with the reported status. It stores the verified receipt with the task, so an audit can show that a person on that device approved those exact arguments.

**Tests.** Each rule has a failure test that checks the request is refused: a receipt signed by another key, for other arguments, for another invocation, 11 minutes old, or with a decision that contradicts the status. Keys from before a rotation are refused too.

**Cost.** Measured on an Apple M4 Pro: signing or verifying a receipt takes 20–45 µs median (ES256 and EdDSA), small next to one network round trip.

**How it relates to the proposals here.** As we read SEP-2848, out-of-band approval keeps the evidence on the server. Here the evidence travels back to the caller and can be verified there, without trusting the server's word. SEP-1932 (DPoP) binds requests to a key but deliberately leaves out the body. The receipt binds the human decision to a hash of the exact arguments, which is the part #3589 is about.

**Open questions for MCP** (we are not proposing a shape yet):

- Should an elicitation or tool result be able to carry a verifiable confirmation record (for example under a reserved `_meta` key), with the arguments hash defined by the spec so both sides compute the same value?
- Where does the verifying key come from: a key in a server card, a per-session key, or out of scope?
- Is a hint like "this server asks its own user before acting" useful on its own? It is only a claim; the signed record is what makes it checkable.

Spec text: §3, §6.3, §8.2 and §8.3 of https://github.com/baryonlabs/union-agent-protocol/blob/52da6d0/spec/mobile/README.md. Tests: `test/uapg/mobile/failure_paths_test.exs` in the same repository.

*(Drafted with AI assistance and reviewed by me.)*
