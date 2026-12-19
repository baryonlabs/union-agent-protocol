# 프로토콜 검증 (1단계)

주인이 붙여 넣은 딥리서치·PRD 원문(다른 AI가 쓴 것으로 보임)의 사실 주장을 1차 출처로 확인한 결과다.
확인일 2026-12-19. 1차 출처는 공식 명세 사이트, 공식 GitHub 저장소(이 저장소의 `upstream/` submodule로 고정), 릴리스 태그다.
원문이 든 2차 출처(discuss.pytorch.kr, apievangelist, workos 블로그, speakeasy, agent2agent.info)는 판정 근거로 쓰지 않았다.

판정: **확인됨** = 1차 출처와 일치, **다름** = 존재하지만 내용이 다름, **확인 불가** = 1차 출처에서 찾지 못함.

## 요약

- 원문이 든 프로토콜은 **모두 실제로 존재한다**. 존재하지 않는 프로토콜은 없었다. 그래서 7개 모두 `upstream/` 아래 submodule로 연결했다.
- 원문이 놓친 것: 원문의 "agents.json" 자리에는 MCP·A2A 등이 함께 만드는 **AI Catalog**(`/.well-known/ai-catalog.json`, v0.9 = 1.0 RC)가 있고, MCP는 이를 통한 서버 탐색(**SEP-2127 Server Cards**, Final)을 정했다. 탐색 엔진에 넣었고 submodule로도 연결했다.
- 크게 다른 것은 버전 표기와 전송 방식이다. A2A는 원문의 v0.2.5가 아니라 **v1.0.1**이 최신이고, UCP는 "v1.0"이 아니라 **날짜 버전(v2026-08-25)** 을 쓴다.
- Poppy 1.0에서 DPoP는 필수가 아니라 회사가 고르는 선택 사항이다(0.x 초안에서는 필수였다). 원문의 "OpenAPI용 DPoP, MCP용 Bearer"는 0.2 초안의 규칙이다.
- AG-UI는 SSE 전용이 아니고, A2UI도 JSONL 전용이 아니다. 둘 다 전송 계층에 중립이다.
- agentgateway 격차 분석 3개 중 (3) "OpenAPI 폴백 부재"는 **틀렸다**. agentgateway는 OpenAPI 문서를 MCP 도구로 노출하는 기능이 있다. (1)·(2)는 코드 검색 기준으로 맞다.

## 프로토콜별 판정

### Poppy (Personal Agent Protocol)

| 원문 주장 | 판정 | 1차 출처의 실제 내용 | 출처 |
|---|---|---|---|
| PAP v1.0 / v1.1 | 확인됨(단서) | 1.0은 2026-11-14 공개. 1.1은 **초안**이며 명세가 "구현하지 말고 1.0으로 만들라"고 적는다. 0.1~0.4 초안이 앞서 있다. 저장소 README는 아직 0.2를 최신으로 적고 있어 README만 보면 틀리게 읽힌다. | [versions.json](https://github.com/personal-agent-protocol/personal-agent-protocol/blob/main/content/versions/versions.json), [1.0 spec](https://personalagentprotocol.org/docs/1.0/spec), [1.1 draft](https://personalagentprotocol.org/docs/1.1/spec) |
| 디스커버리 `https://{domain}/.well-known/poppy.json` (scope_hints, apis, agent, web) | 확인됨 | 1.0 §3. `auth.scope_hints`(`changes`: none/reversible/irreversible, `personal_data`), `agent.protocols`, `web.browser_session_endpoint`, `tasks.endpoint`, `apis[]`(type `openapi` 또는 `mcp`). `organization.domain`이 문서를 준 호스트와 같아야 한다. | 1.0 spec §3, §3.1, §4.7 |
| HTTPS REST+JSON, 내부 API는 openapi 또는 mcp 위임 | 확인됨 | `apis[].type`은 `openapi`(3.0/3.1)와 `mcp`. 대화는 Poppy 자체 메시지 형식(§8). | 1.0 spec §7, §8.1 |
| OAuth 2.0 + RFC 8414/9728 | 확인됨 | 발급자 메타데이터 RFC 8414, 서비스별 토큰은 RFC 9728 보호 리소스 메타데이터와 RFC 8707 `resource`. | 1.0 spec §3.2, §4.5 |
| OpenAPI용 DPoP, MCP용 Bearer | **다름** | 1.0 §4.5: DPoP 바인딩은 **회사의 선택**("as in OAuth"), 개인 에이전트는 SHOULD 지원. MCP 서버가 DPoP를 못 받으면 Bearer. "OpenAPI는 DPoP 필수"는 0.2 초안의 규칙이다. | 1.0 spec §4.5; [0.2 spec](https://personalagentprotocol.org/docs/0.2/spec) §4.3 |
| Poppy-Session 서명 헤더 | 확인됨 | 1.0 §5.2 Session 헤더(요청마다 새 JWT, `htm`/`htu`/`ath`). | 1.0 spec §5.2–5.3 |
| 채널 간 통합 세션(tasks 엔드포인트, browser_session_endpoint) | 확인됨 | Session이 웹·API·대화를 묶는다. `tasks.endpoint`, `web.browser_session_endpoint` 존재. | 1.0 spec §3, §5, §6, §9 |
| (출처) Sierra·Meta AI가 만듦 | 확인 불가(부분) | 공식 소개 페이지의 협력사 목록에 Meta, OpenAI, Sierra 등이 있으나 "저자"로 적혀 있지는 않다. | [introduction](https://personalagentprotocol.org/docs/introduction) |

라이선스: Apache-2.0, 단 "Personal Agent Protocol"·"Poppy" 이름과 로고는 제외. 저장소는 PR을 받지 않고 이슈로 기여를 받는다.

### MCP (Model Context Protocol)

| 원문 주장 | 판정 | 1차 출처의 실제 내용 | 출처 |
|---|---|---|---|
| 2025-06-18 ~ 2026-07-28 | 확인됨 | 릴리스 태그 2025-06-18, 2025-11-25, 2026-07-28(2026-07-28 공개). | [releases](https://github.com/modelcontextprotocol/modelcontextprotocol/releases), `upstream/mcp/schema/` |
| `server/discover`(2026-07) | 확인됨 | 서버는 MUST 구현. `supportedVersions`, `capabilities`, `instructions`, `ttlMs`, `cacheScope`. | [2026-07-28 changelog](https://modelcontextprotocol.io/specification/2026-07-28/changelog) 주요 변경 3, `schema/2026-07-28/schema.ts` |
| JSON-RPC 2.0, stdio 또는 Streamable HTTP(POST/GET+SSE) | **다름(2026-07-28)** | 2026-07-28에서 HTTP GET 엔드포인트가 없어지고 `subscriptions/listen`(POST 응답 스트림)으로 바뀌었다. SSE 재개(`Last-Event-ID`)도 제거. POST에는 `MCP-Protocol-Version`, `Mcp-Method` 헤더가 필수. 2025판까지는 원문대로다. | changelog 주요 변경 4, 9, 부가 변경 4; `basic/transports/streamable-http.mdx` |
| HTTP OAuth/OIDC, stdio는 환경변수 | 확인됨 | 인가는 HTTP 전송에만 적용, stdio는 환경에서 자격 증명. | `basic/authorization` |
| 2025판 `Mcp-Session-Id`, 2026-07판 stateless(`_meta`) | 확인됨 | `initialize` 핸드셰이크와 `Mcp-Session-Id` 제거. 요청마다 `_meta`에 `io.modelcontextprotocol/protocolVersion`, `clientCapabilities`. | changelog 주요 변경 1, 2 |
| Tasks는 확장 | 확인됨 | `io.modelcontextprotocol/tasks` 공식 확장으로 이동, `tasks/get`·`tasks/update`·`tasks/cancel`, 상태 working/input_required/completed/cancelled/failed. | changelog 주요 변경 6, `docs/seps/2663-tasks-extension.mdx` |
| (원문에 없음) 엔드포인트 탐색 | — | `server/discover`는 엔드포인트를 이미 알 때 쓴다. 도메인에서 MCP 서버를 **찾는** 방법은 SEP-2127 MCP Server Cards(Final, Extensions Track): `/.well-known/ai-catalog.json`의 `application/mcp-server-card+json` 항목 → Server Card의 `remotes[]`(streamable-http URL). 권장 카드 위치는 `<streamable-http-url>/server-card`. 명세 원본은 [ext-server-card](https://github.com/modelcontextprotocol/ext-server-card)(v0.9.0). | `docs/seps/2127-mcp-server-cards.mdx`, `upstream/mcp-server-card/docs/discovery.md` |
| (원문에 없음) | — | 2026-07-28은 서버→클라이언트 요청 대신 **MRTR**(`resultType: "input_required"`)을 쓴다. UnionTask의 `WAITING_USER` 매핑에 직접 쓰인다. Roots·Sampling·Logging은 deprecated. | changelog 주요 변경 7, 8 |

라이선스: MIT→Apache-2.0 전환 중. 새 명세 기여는 Apache-2.0, 문서는 CC-BY-4.0, 재허가 동의가 없는 옛 기여는 MIT.

### A2A (Agent2Agent)

| 원문 주장 | 판정 | 1차 출처의 실제 내용 | 출처 |
|---|---|---|---|
| v0.2.5 / latest | **다름** | 최신은 **v1.0.1**(2026-05-28), v1.0.0은 2026-03-12. v0.2.5는 2025년 판이다. | [releases](https://github.com/a2aproject/A2A/releases) |
| `/.well-known/agent-card.json` (AgentSkill, AgentCapabilities) | 확인됨 | v1.0.1 명세 §8. AgentSkill 필수 필드 `id`, `name`, `description`, `tags`; 선택 `examples`, `inputModes`, `outputModes`, `securityRequirements`. AgentCard는 `supportedInterfaces[]`(url + protocolBinding)를 갖는다(0.x의 단일 `url`을 대체). | `upstream/a2a/specification/a2a.proto`, `docs/specification.md` |
| JSON-RPC 2.0, gRPC, HTTP/REST, protobuf 데이터 모델 | 확인됨 | 바인딩 JSON-RPC, gRPC, HTTP+JSON/REST. 정규 데이터 모델은 `a2a.proto`. | specification.md §3, §9–11 |
| SecurityScheme(OAuth2, Bearer, mTLS) | 확인됨 | APIKey, HTTPAuth(Bearer 등), OAuth2, OpenIdConnect, MutualTLS. | a2a.proto `SecurityScheme` |
| TaskState submitted→working→input/auth-required→completed/failed | 확인됨(불완전) | v1.0은 `TASK_STATE_*` 이름(SUBMITTED, WORKING, INPUT_REQUIRED, AUTH_REQUIRED, COMPLETED, FAILED, **CANCELED, REJECTED**). 원문은 canceled·rejected를 빠뜨렸고, 0.x의 소문자 이름(`input-required`)은 1.0 JSON에서 쓰지 않는다. | a2a.proto `enum TaskState` |
| (거버넌스) | — | 리눅스 재단 프로젝트이며 Agentic AI Foundation 프로젝트 목록에도 있다. | [README](https://github.com/a2aproject/A2A), [aaif.io/projects](https://aaif.io/projects/) |

### UCP (Universal Commerce Protocol)

| 원문 주장 | 판정 | 1차 출처의 실제 내용 | 출처 |
|---|---|---|---|
| UCP v1.0 | **다름** | 날짜 버전을 쓴다: v2026-01-11, v2026-01-23, v2026-04-08, **v2026-08-25**(최신). "1.0"이라는 버전은 없다. | [releases](https://github.com/Universal-Commerce-Protocol/ucp/releases) |
| 상점 도메인 디스커버리, Merchant Center 피드 | **다름** | 디스커버리는 비즈니스 프로필 `/.well-known/ucp`. Merchant Center는 Google 쪽 연동 문서(developers.google.com/merchant/ucp)이고 프로토콜의 디스커버리 수단이 아니다. | `docs/specification/overview/index.md` "Business Profile" |
| REST/JSON-RPC (Catalog, Cart, Checkout, Order, Booking) | 확인됨(보완) | 서비스마다 전송 바인딩: REST(OpenAPI), MCP(OpenRPC), A2A(Agent Card), Embedded(OpenRPC). 기능 Catalog, Cart, Checkout, Order, Location, 그리고 lodging/booking. | overview, `docs/specification/shopping/*`, `lodging/booking` |
| OAuth 2.0 계정 연동, 결제는 AP2 | 확인됨 | identity-linking 문서, AP2 Mandates 확장(`payment/extensions/ap2-mandates.md`). | `docs/documentation/ucp-and-ap2.md` |
| 장바구니→체크아웃→주문/반품 | 확인됨 | Cart, Checkout, Order 기능. | shopping 명세 |
| (거버넌스) | — | 운영위원회 영구 멤버 Google, Shopify, 2026-04 Stripe 합류. | `docs/documentation/announcements.md` |

### AP2 (Agent Payments Protocol)

| 원문 주장 | 판정 | 1차 출처의 실제 내용 | 출처 |
|---|---|---|---|
| AP2 v0.2 | 확인됨 | v0.2.0 (2026-04-28), "Human Not Present 흐름"이 중심. v0.1.0은 2025-09-16. | [releases](https://github.com/google-agentic-commerce/AP2/releases) |
| UCP/A2A 페이로드 내 결제 확장 | 확인됨 | "A2A, MCP, UCP의 확장으로 설계". | `docs/overview.md` |
| 암호학적 위임장(Mandate), VC | 확인됨 | Checkout Mandate, Payment Mandate, 검증 가능한 디지털 자격 증명(VDC). | `docs/ap2/checkout_mandate.md`, `payment_mandate.md` |
| 불변 감사 추적 | 확인됨(표현 차이) | 서명된 Mandate를 분쟁 증거로 쓴다는 설명. "불변 감사 로그"라는 별도 구성요소가 있는 것은 아니다. | `docs/overview.md` |

### AG-UI (Agent–User Interaction)

| 원문 주장 | 판정 | 1차 출처의 실제 내용 | 출처 |
|---|---|---|---|
| SSE 31종 표준 이벤트 | 확인됨(전송은 다름) | spec 1.0 스키마의 `EventType`은 정확히 **31종**. 다만 SSE 전용이 아니다: HTTP·WebSocket 위의 이벤트 프로토콜이며 전송은 구현이 고른다. 1.0에서 `THINKING_*`는 빠지고 `REASONING_*`로 대체. | `upstream/ag-ui/docs/spec/1.0/schema.json` `$defs.EventType`, `docs/introduction.mdx` |
| HITL 일시정지/재개 | 확인됨 | `RUN_FINISHED.outcome = {type: "interrupt", interrupts: [...]}`, 재개는 `resume`을 담은 새 run. interrupt `reason`의 핵심 값은 `tool_call`, `input_required`, `confirmation`이고 나머지는 `<framework>:<name>`으로 네임스페이스를 붙인다. 로그인 필요(auth)를 뜻하는 핵심 값은 없다. | schema.json `RunFinishedInterruptOutcome`, `docs/concepts/interrupts.mdx` "Reason taxonomy" |
| 버전 | — | 저장소는 날짜 태그(`release/2026-12-18`)로 SDK를 낸다. 명세 버전은 `docs/spec/1.0`. | releases |

라이선스: MIT.

### A2UI

| 원문 주장 | 판정 | 1차 출처의 실제 내용 | 출처 |
|---|---|---|---|
| A2UI v1.0 | 확인됨 | `specification/versions.json`에서 v1.0이 `current`. 저장소는 `google/A2UI`에서 `a2ui-project/a2ui`로 옮겨졌다. | [versions.json](https://github.com/a2ui-project/a2ui/blob/main/specification/versions.json) |
| JSONL 선언적 UI | **다름(부분)** | 메시지는 JSON 봉투(createSurface, updateComponents, updateDataModel, deleteSurface 등)이고 **전송 중립**이다. JSONL은 프레이밍 방법 중 하나일 뿐. 바인딩: AG-UI(표준), A2A 확장, MCP 확장(`a2ui://` 리소스). | `specification/v1_0/docs/a2ui_protocol.md` "Transport decoupling" |
| `@path` 바인딩 | 확인됨 | `{"@path": "..."}` JSON Pointer 데이터 바인딩, `{"@call": ...}` 함수 호출. | a2ui_protocol.md "Common types" |

### AI Catalog (원문에 없음, 원문의 "agents.json" 자리)

| 항목 | 판정 | 1차 출처의 내용 | 출처 |
|---|---|---|---|
| 존재·상태 | 확인됨 | "MCP, A2A 등 여러 AI 프로토콜 구성원이 함께 만드는 공통 카탈로그 표준". v0.9가 1.0 릴리스 후보(`specVersion: "0.9"`), 태그 v0.9.0. | [README](https://github.com/Agent-Card/ai-catalog), [ai-catalog.io](https://ai-catalog.io/) |
| 디스커버리 | 확인됨 | `/.well-known/ai-catalog.json`(`application/ai-catalog+json`). 문서는 `specVersion`, `entries[]`; 항목은 `identifier`, `type`, `url` 또는 `data`. 타입 예: `application/mcp-server-card+json`, `application/a2a-agent-card+json`, `application/agent-skills+zip`. 서명(JWS)·다이제스트 지원. | `specification/ai-catalog.md` |
| 라이선스 | — | 코드 Apache-2.0, 명세·문서 CC-BY-4.0. | `LICENSE.md` |

원문의 "agents.json"은 이번 검증에서 1차 출처를 찾지 않았다(여러 비공식 제안이 같은 이름을 쓴다). 탐색 엔진은 AI Catalog를 쓴다.

### agentgateway

| 원문 주장 | 판정 | 1차 출처의 실제 내용 | 출처 |
|---|---|---|---|
| 리눅스 재단 Agentic AI Foundation 산하 | 확인됨 | README "Linux Foundation project", aaif.io 프로젝트 목록에 agentgateway가 있다(MCP, A2A, AGENTS.md, goose 등과 함께). | [README](https://github.com/agentgateway/agentgateway), [aaif.io/projects](https://aaif.io/projects/) |
| MCP·A2A·LLM 트래픽 라우팅 | 확인됨 | LLM Gateway(OpenAI 호환), MCP Gateway(도구 연합, stdio/HTTP/SSE/Streamable HTTP, **OpenAPI 통합**, OAuth), A2A Gateway, 추론 라우팅, 가드레일, JWT/API 키/OAuth, CEL RBAC, OpenTelemetry. 최신 v1.8.1, v1.9.0-alpha.1. | README, releases |

격차 분석 재검토(소스 `e561e52`, 2026-12-18 기준 코드 검색):

| 원문의 격차 주장 | 판정 | 근거 |
|---|---|---|
| (1) B2C 인증·권한 위임 번역(Poppy scope_hints, DPoP, AP2 Mandate) 부재 | 대체로 맞음 | `dpop`, `poppy`, `ap2`, `ucp` 문자열이 코드에 없다. 단 **RFC 8693 토큰 교환과 RFC 7523 JWT bearer**로 백엔드 토큰을 얻는 기능은 있다(`crates/agentgateway/src/http/auth/oauth/`). "위임 번역 전체 부재"가 아니라 "Poppy·DPoP·AP2 특화 부재"가 정확하다. |
| (2) A2A input/auth-required ↔ Poppy OAuth URL ↔ AG-UI 인터럽트 변환 부재 | 맞음 | AG-UI 관련 코드가 없다. A2A 처리(`src/a2a/mod.rs`, 360줄)는 메서드 분류와 Agent Card URL 재작성뿐이고 상태 의미 변환은 없다. MCP 쪽은 2026-07-28 `input_required`를 그대로 중계한다(`src/mcp/handler.rs`). |
| (3) 미지원 사이트의 OpenAPI/헤드리스 브라우저 폴백 부재 | **절반 틀림** | OpenAPI는 있다: `McpTargetSpec::OpenAPI`가 OpenAPI 문서를 MCP 도구로 노출한다(`src/types/local.rs`). 없는 것은 **자동 탐색**(설정 없이 사이트를 찾아 붙이는 것)과 헤드리스 브라우저다. |
| (원문에 없음) A2A↔MCP 프로토콜 변환 | 부재 | MCP 도구를 A2A 스킬로, 또는 그 반대로 바꾸는 코드는 찾지 못했다. 각 프로토콜을 같은 프로토콜로 중계한다. |

정리하면 agentgateway는 "운영자가 설정한 백엔드를 같은 프로토콜로 안전하게 중계하는 프록시"이고, UAPG가 메울 자리는 **자동 탐색, 프로토콜 간 의미 변환(작업 상태·기능·UI 이벤트), 개인 에이전트 쪽 인증(Poppy·DPoP·AP2)** 이다. 둘은 경쟁보다 조합(UAPG 뒤에 agentgateway를 둘 수 있음)에 가깝다.

## upstream/에 넣은 것과 넣지 않은 것

넣음(존재 확인됨): MCP, A2A, AG-UI, A2UI, UCP, AP2, Poppy, 그리고 탐색용 AI Catalog와 MCP Server Card 확장. 고정 커밋과 라이선스는 [`upstream/manifest.tsv`](../upstream/manifest.tsv)와 [licenses.md](licenses.md).

넣지 않음:

- **agentgateway**: 프로토콜이 아니라 구현(프록시)이다. 비교 대상으로만 둔다.
- **agents.json, ANP, Agora, x402**: 원문 로드맵에 이름만 나온다. 이번 검증 범위가 아니어서 존재·상태를 확인하지 않았다. 드라이버를 만들기 전에 같은 방식으로 검증한 뒤 추가한다.

## 다시 확인하는 방법

```sh
scripts/sync-upstreams.sh          # 각 업스트림의 새 커밋, 명세 경로 변경, 최신 태그
```

이 문서의 판정은 위 스크립트가 보여주는 고정 커밋 기준이다. 업스트림이 바뀌면 표를 갱신한다.
