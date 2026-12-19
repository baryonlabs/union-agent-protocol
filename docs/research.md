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

---

# 모바일 확장 조사 (2단계)

목표: UAPG가 모바일 앱에 **이미 등록된** 기능(AppFunctions, App Intents, 딥링크)과 앱 안·밖의 에이전트에 연결하려면 무엇을 쓸 수 있고 무엇이 막혀 있는지 1차 출처로 확인한다. 확인일 2026-12-19. 판정 표기는 위와 같다. 1차 출처는 developer.android.com, developers.google.com, developer.apple.com(문서 JSON 엔드포인트 `developer.apple.com/tutorials/data/documentation/...json` 포함), 공식 GitHub 저장소다. 보도·블로그는 "보도"로만 적고 판정 근거로 쓰지 않았다.

## 요약

- **Android AppFunctions**는 Android 16+의 플랫폼 API이고 Google은 이것을 "Android MCP"라고 부른다(앱이 "on-device MCP server처럼" 동작). 다만 **다른 앱의 함수를 찾고 부르는 권한(`EXECUTE_APP_FUNCTIONS` 등)은 시스템이 허가한 어시스턴트에게만 주어진다**. 일반 앱·외부 게이트웨이는 다른 앱의 AppFunctions를 직접 부를 수 없다. 자기 앱의 함수는 권한 없이 부를 수 있다.
- **iOS App Intents**는 Siri·Apple Intelligence·Shortcuts·Spotlight가 쓰는 앱 기능 선언이다. 빌드 때 컴파일러가 메타데이터를 만들지만, **다른 앱이 남의 앱 인텐트를 나열·실행하는 공개 API는 확인되지 않았다**. 앱 사이 호출의 공개 경로는 Universal Links(URL 질의 문자열로 작은 데이터 전달)다.
- **MCP in App Intents / iOS 27 시스템 MCP**: 2025-09 iOS 26.1 베타 코드에서 발견됐다는 보도와 "iOS 27에서 시스템 전체 기능"이라는 블로그가 있으나 **Apple 1차 문서에서는 확인 불가**.
- 웹 쪽 연결 고리는 둘이다: Android **Digital Asset Links**(`/.well-known/assetlinks.json`), Apple **associated domains**(`/.well-known/apple-app-site-association`). 둘 다 "이 도메인이 이 앱(서명 키·팀 ID)을 보증한다"를 말하며, 딥링크로 열 수 있는 URL 패턴(Android 15+ `dynamic_app_link_components`, Apple `components`)을 담는다. UAPG 탐색 엔진이 그대로 읽을 수 있다.
- 결론(설계에 미친 영향): 외부 게이트웨이가 OS 경로로 앱 기능을 부를 길은 없다. 그래서 UAPG Mobile Extension은 **앱 안에 들어가는 브리지**(앱이 자기 AppFunctions/App Intents를 자기 권한으로 부름)가 게이트웨이에 **바깥으로 연결**하고, 앱이 노출할 기능을 "Mobile App Card"로 선언하는 구조로 간다. 도메인 소유 증명은 assetlinks/AASA를 재사용한다.

## Android AppFunctions

| 항목 | 판정 | 1차 출처의 내용 | 출처 |
|---|---|---|---|
| 지원 버전·상태 | 확인됨 | "AppFunctions is available on devices running Android 16 or higher." 문서 상단에 "experimental preview ... subject to change" 경고. 일부 탐색 API(`searchAppFunctions`, `observeAppFunctions`, `getAppFunctionStates`)는 레퍼런스에 "Added in API level 37"로 적혀 있어 개요의 "Android 16+"와 어긋난다. | [Overview](https://developer.android.com/ai/appfunctions), [AppFunctionManager](https://developer.android.com/reference/android/app/appfunctions/AppFunctionManager) |
| Jetpack 라이브러리 | 확인됨 | `androidx.appfunctions:appfunctions`, `-compiler`(KSP), `-testing`. 안정판 1.0.0(2026-11-18), 최신 1.1.0-alpha02(2026-12-16). | [release notes](https://developer.android.com/jetpack/androidx/releases/appfunctions) |
| 선언 방식 | 확인됨 | `AppFunctionService`를 상속한 추상 클래스에 `@AppFunctionServiceEntryPoint(serviceName, appFunctionXmlFileName)`, 함수에 `@AppFunctionDeclaration(isDescribedByKDoc = true)`(1.0.0-alpha13에서 `@AppFunction`에서 이름 변경), 사용자 타입은 `@AppFunctionSerializable`. KSP가 서비스 구현과 XML 스키마를 생성하고, 매니페스트 속성 `android.app.appfunctions`로 등록해 OS가 색인한다. | Overview, release notes, [AppFunctionManager](https://developer.android.com/reference/android/app/appfunctions/AppFunctionManager) |
| 메타데이터 | 확인됨 | `AppFunctionMetadata`: `id`(실행 요청에서 쓰는 식별자), `name`, `packageName`, `schema`(미리 정의된 스키마를 구현할 때), `parameters`, `response`, `description`, `deprecation`, `scope`, `accessLevel`, `behaviorHints`(1.1.0-alpha02). 활성 여부는 메타데이터가 아니라 `getAppFunctionStates`의 `AppFunctionState.isEnabled`(1.0.0-alpha11에서 이동). | [AppFunctionMetadata](https://developer.android.com/reference/kotlin/androidx/appfunctions/metadata/AppFunctionMetadata), release notes |
| 실행 | 확인됨(부분) | `executeAppFunction(ExecuteAppFunctionRequest, ...)` → `ExecuteAppFunctionResponse` 또는 `AppFunctionException`. 매개변수는 `AppFunctionData`. 활성 상태일 때만 실행. activity 범위 함수는 `setActivityId` 필요. 요청·응답 필드 이름 전체는 확인하지 않았다. adb로 `cmd app_function list-app-functions` / `execute-app-function`(JSON 매개변수) 시험 가능(Android 17+). | AppFunctionManager, AppFunctionMetadata, Overview |
| 권한 | 확인됨 | 다른 앱 함수: `EXECUTE_APP_FUNCTIONS`, API 37+는 `EXECUTE_APP_FUNCTIONS_SYSTEM` 또는 탐색 전용 `DISCOVER_APP_FUNCTIONS`. 자기 패키지는 권한 불필요. 접근 수준 `ACCESS_LEVEL_SELF`(100), `SYSTEM`(200), `ANDROID_TRUSTED`(300). FAQ: "privileged EXECUTE_APP_FUNCTIONS permission, which Android grants only to authorized system assistants". | Overview FAQ, AppFunctionMetadata, AppFunctionManager |
| 사용자 통제 | 확인됨(부분) | `PROPERTY_SUPPORTS_APP_FUNCTION_USER_CONTROL`(37.2): true면 호출자에게 "always allow"를 설치 때 자동으로 주지 않는다. 사용자 승인 화면 자체는 문서에서 찾지 못했다. | AppFunctionManager |
| "Android MCP" | 확인됨 | "an Android platform API with an accompanying Jetpack library to simplify Android MCP integration", 앱이 "on-device MCP servers"처럼 동작. 다만 온디바이스 경로가 **MCP 와이어 프로토콜(JSON-RPC)을 쓰는지는 확인 불가**(개념상의 대응). | Overview; [ADS 2026-11 글](https://developer.android.com/blog/posts/android-intelligence-system-in-app-agents-ads) |
| Gemini 연동 | 확인됨 | Gemini 등 어시스턴트가 도구로 사용. 게시 전에는 Connected Apps Platform 개발자 프리뷰의 테스터만 사용. 로컬 시험은 "Gemini Apps Developer Mode". 프리뷰는 "selected production-ready apps in supported categories". | Overview, ADS 2026-11 글 |
| Android intelligence system | 확인됨 | OS를 "active task orchestrator"로 보는 틀: AppFunctions(온디바이스), 원격 MCP 서버(클라우드), "Computer Control"(예정 API, OEM 사전 탑재 어시스턴트가 UI를 조작). E2E 암호화·민감한 로컬 데이터·센서·서버 없음이면 Android MCP가 권장 경로. | [intelligence-system](https://developer.android.com/ai/intelligence-system), ADS 2026-11 글 |

### App Actions / shortcuts.xml

| 항목 | 판정 | 내용 | 출처 |
|---|---|---|---|
| 상태 | 확인됨(부분) | 개요 페이지는 `shortcuts.xml`의 `<capability>`와 내장 인텐트(BII, 예: `actions.intent.START_EXERCISE`)를 현재형으로 설명한다. 폐기 표시나 AppFunctions로의 대체 언급은 **없다**. 날짜가 없는 페이지라 현재 운영 상태는 확인 불가. | [App Actions overview](https://developer.android.com/develop/devices/assistant/overview) |
| UAPG에서의 쓰임 | — | `<capability>`는 결국 딥링크(`<intent>` + `android:data`)로 끝나므로, UAPG는 이를 딥링크 기능으로 정규화할 수 있다(앱이 카드에 옮겨 적는 방식). |  |

## iOS App Intents

| 항목 | 판정 | 내용 | 출처 |
|---|---|---|---|
| 목적·버전 | 확인됨 | "Make content and actions discoverable by Apple Intelligence and support system experiences like Siri, Spotlight, Shortcuts, and widgets." iOS 16.0+. "During compilation, the compiler generates information that Apple Intelligence, Siri, and other system features need to discover and use your intents". 생성물의 파일 형식은 공개 문서가 아니다. | [App Intents](https://developer.apple.com/documentation/appintents) |
| App Shortcuts | 확인됨 | `AppShortcutsProvider`(iOS 16+): 앱이 미리 구성한 단축어와 문구. | [AppShortcutsProvider](https://developer.apple.com/documentation/appintents/appshortcutsprovider) |
| 스키마(Apple Intelligence) | 확인됨 | `@AppIntent(schema: .clock.createTimer)`, `@AppEntity(schema: .audio.song)`, `.system.searchInApp` 등 도메인별 스키마. 엔티티를 Spotlight 의미 색인에 넣고(`IndexedEntity`), Siri가 정해진 문구 없이 실행. | [WWDC26 Apple Intelligence 안내](https://developer.apple.com/wwdc26/guides/apple-intelligence/), [WWDC26 240](https://developer.apple.com/videos/play/wwdc2026/240), [WWDC26 343](https://developer.apple.com/videos/play/wwdc2026/343) |
| 사용자 확인 | 확인됨 | `requestConfirmation(...)`(iOS 16+, 일부 오버로드는 다른 오버로드로 대체 권고), `IntentDialog`, `requestValue`. 소유가 분명한 엔티티(`OwnershipProvidingEntity`)는 Siri가 확인을 생략할 수 있다. | [requestConfirmation](https://developer.apple.com/documentation/appintents/appintent/requestconfirmation(result:confirmationactionname:showprompt:)), WWDC26 343 |
| Universal Link 열기 | 확인됨 | `OpenURLIntent`(iOS 18+): 앱의 universal link를 열어 내용을 보이는 인텐트. | [OpenURLIntent](https://developer.apple.com/documentation/appintents/openurlintent) |
| 다른 앱이 인텐트 호출 | 확인 불가 | 남의 앱 인텐트를 나열·실행하는 공개 API는 찾지 못했다. 공개된 앱 사이 경로는 Universal Links: "Supporting universal links allows other apps to send small amounts of data directly to your app"(URL 질의 문자열). | [Allowing apps and websites to link to your content](https://developer.apple.com/documentation/xcode/allowing-apps-and-websites-to-link-to-your-content) |
| MCP 지원 | 확인 불가 | 보도: iOS 26.1 베타 코드에 App Intents용 MCP 흔적(2025-09). 블로그 사이에 "iOS 27 시스템 전체" 대 "Xcode 27 한정" 주장이 엇갈림. Apple 1차 문서에서는 찾지 못했다. | 보도 [9to5Mac](https://9to5mac.com/2025/09/22/macos-tahoe-26-1-beta-1-mcp-integration/) (판정 근거 아님) |

## 웹 기반 디스커버리

| 항목 | 판정 | 내용 | 출처 |
|---|---|---|---|
| assetlinks.json 위치·전송 | 확인됨 | `https://<host>/.well-known/assetlinks.json`, `Content-Type: application/json`, HTTPS 필수, 301/302 리다이렉트 불가, HTTP 200만 유효(그 밖은 빈 목록). | [configure-assetlinks](https://developer.android.com/training/app-links/configure-assetlinks), [DAL getting started](https://developers.google.com/digital-asset-links/v1/getting-started) |
| assetlinks.json 구조 | 확인됨 | 문장 배열 `[{relation: [...], target: {...}}]`. App Links 관계 `delegate_permission/common.handle_all_urls`, 자격 증명 공유 `delegate_permission/common.get_login_creds`. 앱 대상 `namespace: "android_app"`, `package_name`, `sha256_cert_fingerprints`(대문자 콜론 구분). 웹 대상 `namespace: "web"`, `site`. `include`(최대 10). | DAL statements, relation strings |
| Dynamic App Links | 확인됨 | Android 15+: `relation_extensions["delegate_permission/common.handle_all_urls"].dynamic_app_link_components` — `/`(경로), `#`(조각), `?`(질의 사전), `exclude`. 위에서부터 첫 일치. Android 14 이하는 무시. | [verify-android-applinks](https://developer.android.com/training/app-links/verify-android-applinks) |
| AASA 위치·전송 | 확인됨 | `https://<fqdn>/.well-known/apple-app-site-association`(확장자 없음), 유효한 인증서의 HTTPS, 리다이렉트 불가. 하위 도메인마다 따로. iOS 14+/macOS 11+는 기기가 직접 받지 않고 Apple CDN이 가져간다(개발용 `?mode=developer` 등 대체 모드). | [Supporting associated domains](https://developer.apple.com/documentation/xcode/supporting-associated-domains) |
| AASA 구조 | 확인됨 | `applinks.details[].appIDs`(`<팀 ID 접두사>.<번들 ID>`), `components[]`(`/`, `#`, `?`, `exclude`, `comment`), `webcredentials.apps`, `appclips.apps`. | 같은 문서 |

## 모바일에서 도는 MCP·A2A

| 항목 | 판정 | 내용 | 출처 |
|---|---|---|---|
| MCP Kotlin SDK | 확인됨 | 0.16.0. Kotlin Multiplatform(JVM, Native, JS, Wasm), 클라이언트·서버, stdio·Streamable HTTP·WebSocket(SSE는 폐기 예정). Android를 공식 대상이라고 적지는 않는다. | [kotlin-sdk](https://github.com/modelcontextprotocol/kotlin-sdk) |
| MCP Swift SDK | 확인됨 | 1.0.0. iOS 18+, macOS 15+ 등. 클라이언트·서버, stdio·HTTP·in-memory. 2026-07-28 stateless 포함. | [swift-sdk](https://github.com/modelcontextprotocol/swift-sdk) |
| Dart `dart_mcp` | 확인됨 | labs.dart.dev 게시, 0.5.2, "still experimental", 클라이언트·서버, **stdio만**(Streamable HTTP 미지원) → 모바일 앱에서 원격 연결용으로는 부적합. | [pub.dev/dart_mcp](https://pub.dev/packages/dart_mcp) |
| Google AI Edge Gallery | 확인됨 | 온디바이스 모델 앱이 **MCP 클라이언트**로 Streamable HTTP 서버의 도구를 가져온다(Android 실험 기능, iOS 예정). 모바일이 MCP **서버**가 아니라 클라이언트인 사례. | [Google Developers Blog 2026-05-19](https://developers.googleblog.com/en/a-smarter-google-ai-edge-gallery-mcp-integration-notifications-and-session-continuity/) |
| 앱 안 MCP 서버(커뮤니티) | 확인됨(낡음) | `android-mcp-sdk`: Kotlin SDK로 앱 안에 MCP 서버, WebSocket(8080)·HTTP/SSE(8081), adb 포트 포워딩으로 접근. 2025-06 이후 갱신 없음. | [android-mcp-sdk](https://kaeawc.github.io/android-mcp-sdk) |
| A2A 모바일 SDK | 확인 불가 | a2aproject 공식 SDK는 Python, JS/TS, Java, Go, .NET, Rust. Kotlin·Swift·Dart SDK와 모바일 예제는 찾지 못했다. A2A 푸시 알림은 **클라이언트가 연 웹훅 URL로 서버가 POST**하는 방식이라 들어오는 연결을 못 받는 모바일 기기에는 그대로 맞지 않는다. | [a2aproject](https://github.com/a2aproject), `upstream/a2a/docs/specification.md` "Push Notifications" |

## 설계에 주는 제약 (모바일 명세로 이어짐)

1. 외부(원격·llm-os) 에이전트는 OS 경로로 앱 기능을 부를 수 없다 → **앱 안 브리지**가 자기 함수를 대신 부른다(Android: 자기 패키지 `executeAppFunction` 또는 같은 코드 직접 호출, iOS: 인텐트의 `perform()` 코드 공유).
2. 모바일 기기는 들어오는 연결을 받기 어렵다(NAT, 백그라운드 제한) → 기기가 **바깥으로** 연결해 호출을 받아간다(long-poll, 다음에 WebSocket·푸시로 깨우기).
3. 앱 신원은 이미 웹에 있다 → Mobile App Card의 앱 신원을 assetlinks(패키지+서명 지문)·AASA(팀 ID+번들 ID)로 **교차 확인**한다.
4. OS 쪽 메타데이터(AppFunctionMetadata, App Intents)는 형식이 달라도 "이름·설명·매개변수 스키마·부작용·확인 필요"로 모인다 → `UnionCapability`로 정규화.
5. 사용자 확인은 플랫폼이 이미 기기에서 한다(`requestConfirmation`, AppFunctions 사용자 통제) → 승인 증거를 **기기 키로 서명**해 게이트웨이로 돌려준다(사이클 2).

# 모바일 확장 조사 (3단계: 앱 증명·서명 카드·스트리밍)

확인일 2026-12-20. 1차 출처만 근거로 썼다.

| 대상 | 판정 | 설계에 쓴 사실 | 출처 |
|---|---|---|---|
| Android 키 증명 | 확인됨 | Keystore 키를 만들 때 `setAttestationChallenge`로 넣은 값이 증명서 확장(OID 1.3.6.1.4.1.11129.2.1.17, `KeyDescription`)의 `attestationChallenge`에 들어간다. 체인은 Google 루트로 끝나야 하고, 확장에는 보안 수준(Software/TrustedEnvironment/StrongBox), `attestationApplicationId`(패키지·서명 인증서 SHA-256), `rootOfTrust`(부트로더 잠금, verified boot)가 있다. 루트 목록은 `https://android.googleapis.com/attestation/root`, 폐기 목록은 `https://android.googleapis.com/attestation/status`. 2026년 루트에는 RSA, EC "Key Attestation CA1", ML-DSA(양자 내성) 루트가 있다. | [Verifying hardware-backed key pairs with key attestation](https://developer.android.com/privacy-and-security/security-key-attestation), AOSP 증명 확장 스키마 |
| 에뮬레이터의 키 증명 | 확인됨(실측) | API 33 에뮬레이터는 증명 버전 200, 보안 수준 Software로 증명하고, 체인은 Google 루트가 아닌 루트로 끝난다. 확장의 패키지·서명 지문은 실제 값이 들어온다. | `examples/mobile/device_e2e.sh` 실행 결과 |
| App Attest | 확인됨 | `DCAppAttestService.generateKey` → `attestKey(_:clientDataHash:)`. 서버 검증 단계: CBOR `fmt` = `apple-appattest`, `x5c` 체인이 Apple App Attestation Root CA로, nonce = SHA-256(authData ‖ clientDataHash)가 OID 1.2.840.113635.100.8.2에, keyId = 공개키 SHA-256, `rpIdHash` = SHA-256(TeamID.bundleID), counter 0, AAGUID `appattest`/`appattestdevelop`. 시뮬레이터에서는 `isSupported`가 false. | [Validating apps that connect to your server](https://developer.apple.com/documentation/devicecheck/validating-apps-that-connect-to-your-server), [Establishing your app's integrity](https://developer.apple.com/documentation/devicecheck/establishing-your-app-s-integrity), [Apple App Attestation Root CA](https://www.apple.com/certificateauthority/Apple_App_Attestation_Root_CA.pem) |
| Play Integrity | 확인됨 | 표준 요청은 `requestHash`를 넣고, 토큰은 Google 서버(`decodeIntegrityToken`)가 앱의 Cloud 프로젝트 서비스 계정으로 풀어야 한다. 판정: `appRecognitionVerdict` `PLAY_RECOGNIZED`, `deviceRecognitionVerdict`에 `MEETS_DEVICE_INTEGRITY`. → 자격 증명을 만들지 않는 이 저장소는 디코더를 주인이 넘기게 했다. | [Standard API requests](https://developer.android.com/google/play/integrity/standard), [Integrity verdicts](https://developer.android.com/google/play/integrity/verdicts) |
| AI Catalog 서명 | 확인됨 | 신뢰 매니페스트 서명은 `did:web` 서명자, 프로필 `did-web-v1`, RFC 8785 정규형 위의 detached JWS, `did.json`의 `assertionMethod` 키. 모바일 카드 서명은 이 모양을 그대로 쓴다. | [adding-trust.md](https://github.com/Agent-Card/ai-catalog/blob/main/docs/guides/adding-trust.md), [ADR-0028](https://github.com/Agent-Card/ai-catalog/blob/main/adr/0028-independent-trust-manifests-and-whole-object-signatures.md), [RFC 8785](https://www.rfc-editor.org/rfc/rfc8785) |
| OpenAI 호환 스트리밍 | 확인됨 | `"stream": true`면 `data: {chunk}` 줄이 오고 `data: [DONE]`으로 끝난다. 조각은 `choices[0].delta.content`. llm-os가 내놓는 것과 같은 API. | [Chat Completions streaming](https://platform.openai.com/docs/api-reference/chat-streaming) |
| iOS App Intents | 확인됨 | `AppIntent`의 `perform()`, `requestConfirmation`, `ReturnsValue`, `ProvidesDialog`, `AppShortcutsProvider`는 iOS 16+. Xcode 27의 시뮬레이터 배포 대상 최소값은 15.0이어서 예제 앱을 15.0으로 올렸다. | [App Intents](https://developer.apple.com/documentation/appintents) |

설계에 준 영향:

1. 세 형식 모두 같은 문장("이 앱이, 이 기기에서, 이 페어링에 이 키를 등록했다")을 증명하도록 도전값을 하나로 정했다. 왕복을 늘리지 않으려고 페어링 코드(게이트웨이의 일회용 값)를 쓴다.
2. Android는 키를 만들 때 도전값이 필요해, 그 시점에 없는 키 지문은 도전값에서 뺐다. 대신 증명된 키가 바로 기기 키다.
3. 에뮬레이터·시뮬레이터로는 신뢰된 체인을 얻을 수 없다. 그래서 정책 기본값은 `off`, 예제는 `optional`이고, 실기기 검증은 남은 일이다.
