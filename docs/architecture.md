# UAPG 아키텍처

[PRD.md](PRD.md)의 구조를 그림으로 옮긴 것이다. ✅는 이 저장소에 이미 있는 것, ⏳는 계획이다.

llm-os 쪽 그림은 llm-os 저장소의 [docs/architecture.md](https://github.com/hongsw/llm-os/blob/docs/architecture-mermaid/docs/architecture.md)([PR #35](https://github.com/hongsw/llm-os/pull/35))에 있다. 아래 §2는 그 문서의 "3. 모듈 구성"에 UAPG가 들어갈 자리를 그린 것이다.

## 1. 구성도

```mermaid
flowchart TB
    subgraph CONSUMER["소비자 (예: llm-os)"]
      AGENT["대화형 에이전트<br/>도구 루프"]
      APPROVE["승인 큐 (HITL)"]
      UI["화면 (Flutter · 웹)"]
    end

    subgraph UAPG["UAPG (Elixir 라이브러리)"]
      API["Uapg 공개 API"]
      subgraph DISC["FR-1 탐색 ✅"]
        DISCOVERY["Uapg.Discovery<br/>병렬 프로브 · 우선순위"]
        PROBES["Probes<br/>poppy · ai-catalog · a2a · ucp · mcp · openapi"]
        CACHE["Discovery.Cache<br/>ETS TTL"]
      end
      subgraph CORE["FR-2 정규화 코어"]
        TASK["UnionTask ✅<br/>상태 머신"]
        CAP["UnionCapability ✅"]
        IDENT["UnionIdentity/Auth ⏳"]
        COMM["UnionCommerce ⏳"]
        UIEV["UnionUIEvent ⏳"]
      end
      subgraph DRV["FR-3 드라이버"]
        CONV["Convert.McpA2a ✅<br/>MCP 도구 ↔ A2A 스킬"]
        OUT["Outbound ⏳<br/>MCP · A2A · Poppy · UCP · OpenAPI"]
        INB["Inbound ⏳<br/>A2A 카드 · MCP 서버 · AG-UI"]
      end
      HITL["FR-4 HITL 게이트 ⏳"]
      HTTP["Uapg.HTTP (:httpc) ✅"]
    end

    subgraph REMOTE["바깥 에이전트·서비스"]
      R_MCP["MCP 서버"]
      R_A2A["A2A 에이전트"]
      R_POPPY["Poppy 회사"]
      R_UCP["UCP 상점"]
      R_API["OpenAPI 서비스"]
    end

    AGENT --> API
    API --> DISCOVERY --> PROBES --> HTTP
    DISCOVERY <--> CACHE
    API --> OUT --> HTTP
    OUT --> CONV
    CONV --> CAP
    OUT --> TASK
    TASK --> HITL --> APPROVE
    TASK --> UIEV --> UI
    INB --> API
    HTTP --> R_MCP & R_A2A & R_POPPY & R_UCP & R_API
```

## 2. llm-os 안에서의 위치

llm-os 앱이 mix 의존성으로 UAPG를 가져가 같은 `beam.smp` 안에서 부른다. 런타임 의존성이 OTP 표준뿐이라 llm-os 이미지의 "추가 NIF 금지" 제약에 걸리지 않는다. 아직 llm-os 이미지에는 넣지 않았다.

```mermaid
flowchart LR
    subgraph BEAM["beam.smp (llm-os)"]
      ROUTER["LlmOs.Router<br/>/v1/chat/completions · tools · approvals"]
      CTRL["LlmOs.Control · ToolLoop · Tools"]
      ENGINE["LlmOs.Engine<br/>llama.cpp NIF"]
      GW["LlmOs.Gateway + Upstream<br/>(OpenAI 호환 상류)"]
      subgraph U["uapg (mix dep)"]
        UD["Discovery"]
        UT["UnionTask · UnionCapability"]
        UC["Convert · 드라이버"]
      end
    end

    EXT["바깥 MCP · A2A · Poppy · UCP"]
    FL["Flutter 화면"]

    ROUTER --> CTRL
    CTRL -->|"모델이 고른 도구"| ENGINE
    CTRL -->|"원격 기능 목록 · 호출"| UC
    UC --> UD
    UC --> UT
    UT -->|"승인 필요 (M4-2 승인 큐)"| ROUTER
    UC -->|"HTTPS"| EXT
    FL -->|"HTTP over /tmp/llmos.sock"| ROUTER
    ENGINE ~~~ GW
```

| 경계 | 무엇이 오가나 |
|---|---|
| `LlmOs.ToolLoop` → UAPG | 함수 호출. 원격 기능은 `UnionCapability` 목록으로 받아 llm-os 도구 정의로 바꾼다 |
| UAPG → llm-os 승인 | `UnionTask`가 `waiting_user`/`waiting_auth`가 되면 llm-os의 기존 관리자 승인 흐름(M4-2)에 올린다 |
| UAPG → 바깥 | HTTPS. 토큰은 audience별로 분리, 저장소·로그에 남기지 않음 |

## 3. 데이터 흐름: 탐색 → 정규화 → 드라이버 → HITL → UI 이벤트

```mermaid
sequenceDiagram
    autonumber
    participant A as 에이전트 (llm-os)
    participant D as Uapg.Discovery
    participant C as Discovery.Cache
    participant S as 원격 사이트
    participant N as 정규화 (Capability/Task)
    participant R as 드라이버 (A2A/MCP)
    participant H as HITL 게이트
    participant U as UI (AG-UI 이벤트)

    A->>D: discover("https://shop.example")
    D->>C: 캐시 조회
    alt 캐시 적중
      C-->>D: Result
    else 캐시 없음
      par 병렬 프로브
        D->>S: GET /.well-known/poppy.json
      and
        D->>S: GET /.well-known/ai-catalog.json
      and
        D->>S: GET /.well-known/agent-card.json
      and
        D->>S: GET /.well-known/ucp
      and
        D->>S: POST /mcp server/discover
      and
        D->>S: GET /openapi.json
      end
      S-->>D: 찾은 문서들
      opt 카탈로그가 다른 URL의 MCP·A2A를 가리킴
        D->>S: 2차 파동: Server Card remotes[] · Agent Card URL 병렬 프로브
      end
      D->>C: 저장 (TTL = min(기본, MCP ttlMs))
    end
    D-->>A: Result (우선순위 순)
    A->>N: MCP 도구 · A2A 스킬 → UnionCapability
    N-->>A: 통합 기능 목록 (상위 K개)
    A->>R: 기능 실행 요청
    R->>N: UnionTask 생성 (created → running)
    alt changes = irreversible / unknown
      N->>H: 승인 필요
      H->>U: RUN_FINISHED outcome interrupt
      U-->>H: resume (승인)
      H->>R: 진행
    end
    R->>S: SendMessage (A2A) / tools/call (MCP)
    S-->>R: INPUT_REQUIRED / input_required
    R->>N: running → waiting_user
    N->>U: interrupt (사용자에게 묻기)
    U-->>R: resume (답)
    R->>S: 답을 실어 재요청
    S-->>R: COMPLETED / resultType complete
    R->>N: → completed
    N->>U: RUN_FINISHED outcome success
```

## 4. UnionTask 상태도

```mermaid
stateDiagram-v2
    [*] --> created
    created --> running
    created --> waiting_user
    created --> waiting_auth
    created --> rejected
    created --> canceled
    created --> failed
    running --> waiting_user: A2A INPUT_REQUIRED / MCP input_required
    running --> waiting_auth: A2A AUTH_REQUIRED / Poppy 로그인 필요
    running --> completed
    running --> failed
    running --> canceled
    running --> rejected
    waiting_user --> running: AG-UI resume
    waiting_user --> waiting_auth
    waiting_user --> completed
    waiting_user --> canceled
    waiting_user --> failed
    waiting_user --> rejected
    waiting_auth --> running: 로그인 끝
    waiting_auth --> waiting_user
    waiting_auth --> canceled
    waiting_auth --> failed
    waiting_auth --> rejected
    completed --> [*]
    failed --> [*]
    canceled --> [*]
    rejected --> [*]
```

| UnionTask | A2A 1.0 | MCP 2026-07-28 | AG-UI 1.0 |
|---|---|---|---|
| `created` | `TASK_STATE_SUBMITTED` | — | — |
| `running` | `TASK_STATE_WORKING` | `resultType: task`, tasks `working` | 이벤트 스트림 진행 중 |
| `waiting_user` | `TASK_STATE_INPUT_REQUIRED` | `resultType: input_required`, tasks `input_required` | `outcome: interrupt` |
| `waiting_auth` | `TASK_STATE_AUTH_REQUIRED` | (HTTP 401 + 인가 흐름) | `outcome: interrupt` |
| `completed` | `TASK_STATE_COMPLETED` | `resultType: complete` | `outcome: success` |
| `failed` | `TASK_STATE_FAILED` | `isError: true`, tasks `failed` | `RUN_ERROR` |
| `canceled` | `TASK_STATE_CANCELED` | tasks `cancelled` | `outcome: cancelled` |
| `rejected` | `TASK_STATE_REJECTED` | — | `RUN_ERROR` |

## 5. 업스트림 추적

```mermaid
flowchart LR
    UP["업스트림 저장소<br/>MCP · A2A · AG-UI · A2UI · UCP · AP2 · Poppy<br/>AI Catalog · MCP Server Card"]
    SUB["upstream/&lt;protocol&gt;<br/>git submodule (커밋 고정)"]
    SYNC["scripts/sync-upstreams.sh<br/>새 커밋 · 명세 경로 변경 · 최신 태그"]
    RES["docs/research.md<br/>판정 갱신"]
    CODE["lib/ 구현 · 테스트"]
    PROP["docs/upstream-proposals/&lt;protocol&gt;.md"]
    OWNER{"주인 승인"}
    ISSUE["업스트림 이슈 · PR · SEP"]

    UP --> SYNC --> SUB
    SYNC --> RES --> CODE
    CODE -->|"명세 빈틈 · 모호함 · 최적화"| PROP --> OWNER --> ISSUE --> UP
```

## 6. 모바일 확장

명세는 [spec/mobile/README.md](../spec/mobile/README.md)(UAPG Mobile Extension 초안), 조사는 [research.md "모바일 확장 조사"](research.md#모바일-확장-조사-2단계), 사이클 기록은 [mobile/cycles.md](mobile/cycles.md).

외부 에이전트는 OS 경로로 다른 앱의 AppFunctions·App Intents를 부를 수 없다(시스템 어시스턴트 전용 권한, 공개 API 없음). 그래서 **앱 안 브리지가 바깥으로 연결**하고, 앱이 자기 권한으로 자기 기능을 실행한다. 게이트웨이는 그 기능을 `UnionCapability`로 바꿔 모든 에이전트에 똑같이 내놓는다.

```mermaid
flowchart TB
    subgraph PHONE["폰"]
      APP["앱<br/>AppFunctions · App Intents · 딥링크"]
      BR["UAPG Mobile Bridge<br/>(앱 안 라이브러리, Flutter 예제)"]
      APP --- BR
    end

    subgraph UAPG["UAPG"]
      subgraph MOB["Uapg.Mobile"]
        PLUG["Mobile.Plug<br/>POST /uapg/mobile/rpc"]
        HUB["Mobile.Hub (GenServer)<br/>기기 · 카드 · 호출 · long-poll"]
        CARD["AppCard<br/>파싱·검증"]
        NORM["Normalize<br/>카드 함수 → UnionCapability"]
        LINKS["Links<br/>assetlinks · AASA 신원 확인"]
        SCHEMA["Schema<br/>인자 검증"]
        PROOF["Proof<br/>요청 증명(DPoP+bh) · 승인 영수증"]
        AG["Agent behaviour<br/>OpenAICompat (llm-os), 스트리밍"]
        ATT["Attestation<br/>android-key · App Attest · Play Integrity"]
        CSIG["CardSignature<br/>did:web 서명 카드 (JCS)"]
      end
      DISC["Discovery<br/>+ app_links · apple_app_site 프로브<br/>+ ai-catalog 모바일 카드"]
      TASK["UnionTask"]
      CAP["UnionCapability"]
      HITL["HITL 게이트"]
    end

    SITE["앱의 웹사이트<br/>/.well-known/assetlinks.json<br/>/.well-known/apple-app-site-association<br/>/.well-known/ai-catalog.json"]
    AGENT["에이전트<br/>llm-os · A2A · MCP 클라이언트"]

    BR -- "JSON-RPC (기기가 연결 시작)<br/>pair · announce · poll · update · key.rotate · agent.send(SSE)" --> PLUG --> HUB
    PLUG --> PROOF
    PLUG --> AG
    HUB --> ATT
    HUB --> CSIG
    HUB --> CARD --> NORM --> CAP
    HUB --> LINKS --> DISC --> SITE
    HUB --> SCHEMA
    HUB --> TASK --> HITL
    AGENT -- "invoke(capability, args)" --> HUB
```

draft 0.2부터 기기는 페어링 때 공개키를 보낼 수 있고, 그러면 모든 요청에 서명된 증명(`DPoP` 헤더)을, 폰에서 사람이 승인한 호출에는 서명된 영수증을 붙인다. 앱(또는 앱 안 에이전트)은 `mobile/agent.send`로 게이트웨이의 에이전트(llm-os의 OpenAI 호환 API)와 대화한다.

draft 0.3은 세 가지를 더한다. 페어링·키 교체 때 플랫폼의 **앱 증명**(Android Keystore 키 증명, App Attest, Play Integrity)으로 "이 앱의 정품 빌드가 이 키를 등록했다"를 확인하고(정책 `off`·`optional`·`required`), 웹사이트가 **서명한 카드**(AI Catalog `did-web-v1`)를 검증하며, 에이전트 답을 **SSE로 흘려보낸다**. 증명 검증과 서명 검증은 호출한 요청 프로세스에서 순수 함수로 돌고, 허브는 결과만 기록한다.

허브만 프로세스다. 여러 HTTP 요청이 같은 기기·호출 상태를 공유하고, `mobile/poll`이 호출이 생길 때까지 기다려야 하기 때문이다. 카드·정규화·신원 확인·인자 검증은 순수 함수다.
