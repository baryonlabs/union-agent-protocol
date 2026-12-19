# PRD: Union Agent Protocol Gateway (UAPG)

상태: 초안 v0.2 (2026-12-19). 주인이 붙여 넣은 원문 PRD의 구조(비전 → 사용자 → FR-1~4 → NFR → 로드맵)를 유지하고, [research.md](research.md)의 검증 결과와 llm-os와의 관계를 반영해 다시 썼다. 원문과 달라진 곳은 각 절의 "원문 대비"에 적었다.

## 1. 비전

상대가 어떤 에이전트 프로토콜을 쓰든, 한 인터페이스로 **찾고(탐색) → 맞추고(정규화) → 부르고(드라이버) → 사람에게 묻고(HITL) → 보여준다(UI 이벤트)**. Apache-2.0(추천, [licenses.md](licenses.md)) 오픈소스 라이브러리.

이 저장소의 두 번째 목적은 **업스트림을 따라가고 개선을 제안하는 것**이다. 각 프로토콜의 공식 저장소를 `upstream/`에 submodule로 고정하고(`scripts/sync-upstreams.sh`로 추적), 구현하며 찾은 명세 빈틈·모호함·최적화 거리를 근거와 함께 [`docs/upstream-proposals/`](upstream-proposals/)에 쌓는다. 업스트림에 이슈·PR을 실제로 올리는 것은 주인 승인 뒤에 한다.

## 2. 사용자

| 사용자 | 바라는 것 |
|---|---|
| **llm-os (첫 소비자)** | OS 안의 대화형 에이전트(followups-agent류를 OS 레벨로 내린 것)가 바깥 에이전트·서비스(MCP 서버, A2A 에이전트, Poppy 회사, UCP 상점)와 프로토콜 구분 없이 일한다. llm-os 앱이 mix 의존성으로 가져가 같은 BEAM에서 돌린다. |
| 개인 AI 비서 개발자 | 사용자를 대신해 여러 회사·서비스에 로그인하고 일을 처리한다(Poppy·UCP·AP2). |
| 커머스·기업 운영자 | 자기 에이전트 하나를 여러 프로토콜(A2A, MCP, Poppy 대화, AG-UI)로 동시에 노출한다. |
| 멀티 에이전트 오케스트레이터 | MCP 도구와 A2A 에이전트를 같은 목록으로 다룬다. |

원문 대비: llm-os를 첫 소비자로 명시했다. 원문의 "Docker 사이드카"는 2차 배포 형태로 내렸다(§6).

## 3. 기능 요구사항

### FR-1 유니버설 자동 탐색

기본 URL 하나를 받아, 그 사이트가 말하는 프로토콜을 **병렬로** 찾고 우선순위대로 돌려준다. 결과는 TTL 캐시.

| 순서 | 프로토콜 | 탐색 방법(검증된 위치) | 시제품 |
|---|---|---|---|
| 1 | Poppy 1.0 | `GET /.well-known/poppy.json`, `organization.domain` = 응답 호스트 확인 | ✅ |
| 1' | AI Catalog 0.9 | `GET /.well-known/ai-catalog.json` → MCP Server Card(`remotes[]`)·A2A 카드 URL을 2차 파동으로 병렬 프로브 | ✅ |
| 2 | A2A 1.0 (0.x 호환) | `GET /.well-known/agent-card.json` | ✅ |
| 3 | UCP v2026-08-25 | `GET /.well-known/ucp` (비즈니스 프로필) | ✅ |
| 4 | MCP 2026-07-28 → 2025-11-25 | `POST {mcp_path} server/discover`; 400(현대 오류 아님)/404면 `initialize`로 폴백 | ✅ |
| 5 | OpenAPI 3.x | `GET /openapi.json` | ✅ |
| 6 | agents.json 등 | 1차 출처 미확인 — AI Catalog로 대체 | — |
| 7 | 헤드리스 브라우저 | 위가 모두 없을 때 | ⏳ (Phase 3) |

- TTL: 기본 5분, MCP `server/discover`의 `ttlMs`가 더 짧으면 그것. HTTP 캐시 헤더 반영은 다음 단계.
- 보안: http/https만, 리다이렉트 따르지 않음(Poppy 1.0 §3의 리다이렉트 제한을 상위 계층에서 정책으로 다루기 위해), 사설·루프백 주소 차단은 다음 단계(llm-os 정책과 함께).
- 원문 대비: 원문의 "agents.json"은 AI Catalog로 바꿨다(MCP SEP-2127이 MCP 서버 탐색을 이것으로 정함). 원문은 순차 폴백(poppy → agent-card → UCP/agents.json → MCP → openapi → 브라우저)이었다. 병렬로 바꿔 지연을 가장 느린 한 요청으로 묶었고, 순서는 결과 우선순위로만 남겼다. MCP는 원문 작성 시점의 `initialize`가 아니라 2026-07-28의 `server/discover`가 먼저다.

### FR-2 정규화 코어 모델

| 모델 | 내용 | 시제품 |
|---|---|---|
| `UnionTask` | 상태 `created → running → waiting_user / waiting_auth → completed / failed / canceled / rejected`. A2A 1.0 `TASK_STATE_*`(0.x 소문자 포함), MCP `resultType`(complete/input_required/task)과 tasks 확장 상태, AG-UI `RUN_FINISHED.outcome`(interrupt/success/cancelled)로 변환. | ✅ |
| `UnionCapability` | MCP Tool과 A2A AgentSkill의 합집합: JSON Schema 2020-12 입출력, 태그·예시·미디어 타입, MCP 행동 힌트, Poppy식 `changes`(none/reversible/irreversible). 변환으로 잃는 필드를 `lossy`에 기록. | ✅ |
| `UnionIdentity` / `UnionAuth` | 사용자·에이전트 신원, 토큰(audience 격리), DPoP 키, Poppy Session. | Phase 2 |
| `UnionCommerce` | UCP Cart/Checkout/Order, AP2 Mandate. | Phase 2 |
| `UnionUIEvent` | AG-UI 31종 이벤트와 A2UI 봉투 사이의 공통 표현. | Phase 1 후반 |

원문 대비: A2A 1.0에 있는 `canceled`, `rejected`를 별도 종료 상태로 넣었다(원문은 빠뜨림). AG-UI는 SSE 전용, A2UI는 JSONL 전용이라는 원문 가정을 버리고 전송 중립으로 설계한다.

### FR-3 양방향 드라이버

- **Outbound**(UAPG가 클라이언트): A2A, MCP(현대·레거시), Poppy(API·대화), UCP, OpenAPI. 드라이버는 `Uapg.Driver` behaviour(예정)를 구현하는 모듈이다.
- **Inbound**(UAPG가 서버): llm-os의 에이전트 하나를 A2A Agent Card + MCP 서버 + AG-UI 스트림으로 동시에 노출. llm-os에는 이미 OpenAI 호환 API와 도구 루프가 있으므로, Inbound는 그 위에 얹는다.
- 첫 변환 쌍: **MCP 도구 ↔ A2A AgentSkill** (시제품 ✅). A2A 스킬은 입력 스키마가 없으므로 MCP 쪽에서는 `message` 문자열 하나를 받는 도구가 된다.

### FR-4 보안·HITL

- `UnionCapability.changes`가 `irreversible`이거나 알 수 없으면(`unknown`) 실행 전에 멈추고 사람 승인을 받는다. MCP 힌트로는 "되돌릴 수 있음"을 표현할 수 없어서 `readOnlyHint: true`만 승인 없이 통과한다(업스트림 제안 거리, [mcp.md](upstream-proposals/mcp.md)).
- A2A `INPUT_REQUIRED`/`AUTH_REQUIRED`, MCP `input_required`, Poppy 로그인 필요는 모두 `UnionTask`의 waiting 상태가 되고, AG-UI `interrupt` outcome으로 UI에 나간다. interrupt `reason`은 AG-UI 분류를 따른다: 사람 입력은 `input_required`, 도구 하나의 승인은 `tool_call`, 로그인은 AG-UI에 핵심 값이 없어 네임스페이스를 붙인 `uapg:auth_required`. 재개는 AG-UI `resume`.
- llm-os는 이미 "상태를 바꾸는 도구는 관리자 승인 뒤"(M4-2) 규칙이 있다. UAPG의 HITL은 그 승인 흐름에 연결한다(같은 승인 큐를 쓰고 별도 UI를 만들지 않는다).
- 토큰은 audience(`resource`)별로 분리하고 다른 서비스에 보내지 않는다(Poppy 1.0 §4.5, MCP 인가 규칙과 같음). 비밀은 저장소·로그에 남기지 않는다.

## 4. 비기능 요구사항

| 항목 | 목표 | 비고 |
|---|---|---|
| 변환 오버헤드 | 홉당 10ms 이내(p95, 네트워크 제외) | 원문 유지. 측정 하네스는 Phase 1에서. |
| 추적 | W3C `traceparent` 전파, OpenTelemetry | MCP 2026-07-28은 `_meta`에 `traceparent`를 싣는 규칙을 정했다. A2A는 서비스 파라미터(HTTP 헤더). |
| 컨텍스트 압축 | 의도 기반 상위 K개 기능만 모델에 노출 | llm-os의 작은 로컬 모델(0.5B~7B)에 특히 중요. |
| 런타임 의존성 | OTP 표준만(`:httpc`, `:ssl`) | llm-os 이미지는 추가 NIF를 못 싣는다. 테스트에만 Bandit/Plug. |
| 장애 격리 | 프로브·드라이버 하나의 실패·지연이 다른 것을 막지 않음 | `Task.async_stream` + 타임아웃(시제품에서 검증). |

## 5. 코어 언어

**결정: Elixir** (주인 결정 2026-12-19). llm-os와 같은 BEAM에서 mix 의존성으로 돈다.

결정 전에 비교한 기록:

| | Elixir (채택) | Rust | Go |
|---|---|---|---|
| llm-os 통합 | 같은 BEAM, 함수 호출. 프로세스 감독·핫 리로드 그대로. | NIF(이미지 제약상 beam.smp에 정적 링크해야 함) 또는 별도 프로세스 + IPC. | 별도 프로세스 + IPC. |
| 동시성 모델 | 프로브·드라이버·HITL 대기를 가벼운 프로세스로 표현. 긴 대기(사람 승인)에 잘 맞음. | async 런타임, 성능 최고. | goroutine, 단순. |
| 생태계 | MCP·A2A 공식 SDK 없음 → 명세에서 직접 구현(오히려 업스트림 추적 목적에 맞음). | MCP 공식 SDK, agentgateway가 Rust. | MCP 공식 SDK. |
| 단일 바이너리·사이드카 | 릴리스로 가능하나 무거움. | 가장 쉬움. | 쉬움. |

Rust/Go가 유리한 지점(사이드카 배포, 공식 SDK)은 Phase 3의 "독립 실행 게이트웨이"가 필요해질 때 다시 본다. 그때도 코어 모델(FR-2)은 JSON 스키마로 고정해 언어와 분리한다.

## 6. 배포 형태

1. **라이브러리** (지금): `{:uapg, github: "baryonlabs/union-agent-protocol"}`. 런타임 의존성 없음. llm-os는 아직 이미지에 넣지 않는다.
2. **독립 게이트웨이** (Phase 3): 같은 코드를 OTP 릴리스로 묶어 HTTP로 Inbound를 노출. 필요하면 컨테이너.

## 7. 로드맵

| 단계 | 기간(가설) | 내용 |
|---|---|---|
| Phase 0 (이 PR) | — | 검증(research), 라이선스, submodule 추적, PRD·아키텍처, 탐색 엔진 일부, UnionTask·UnionCapability, MCP↔A2A 스킬 변환. |
| Phase 1 | 1~2개월 | MCP 클라이언트 드라이버(현대 우선, 레거시 호환: tools/list·tools/call·MRTR), A2A 클라이언트(JSON-RPC 바인딩, SendMessage·GetTask·스트리밍), AG-UI 이벤트 출력, llm-os 도구 루프 연결, CLI 인스펙터(`mix uapg.inspect URL`). |
| Phase 2 | 3~4개월 | Poppy 1.0 클라이언트(세션 JWT, 선택적 DPoP, scope_hints로 HITL), UCP 체크아웃, AP2 Mandate, Inbound(A2A Agent Card + MCP 서버로 llm-os 에이전트 노출). |
| Phase 3 | 5~6개월 | OpenAPI 드라이버, 헤드리스 브라우저 폴백, 독립 게이트웨이 릴리스, 추가 프로토콜(ANP, Agora, x402 등 — 각각 검증 후). |

원문 대비: 각 단계 첫머리에 "업스트림 변경 확인(`sync-upstreams.sh`) → research.md 갱신"을 넣는다. Poppy 1.1은 초안이라 Phase 2는 1.0 기준이다.

## 8. 열린 질문

- 레거시 MCP `initialize` 프로브가 연 세션을 닫을지(HTTP DELETE). 지금은 닫지 않는다.
- 사설 주소 차단 정책을 UAPG가 가질지, 소비자(llm-os)가 가질지.
- LICENSE 최종 결정(추천 Apache-2.0).
