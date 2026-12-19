# 모바일 확장 사이클 기록

모바일 확장(item 614)을 "기획 → 설계 → 구현 → 시험 → 점검 → 다음 개선 목록" 사이클로 진행한 기록이다. 사이클마다 버전을 올리고 [CHANGELOG.md](../../CHANGELOG.md)에 적는다. 태그와 GitHub Release는 PR이 머지된 커밋에만, 주인 지시 뒤에 만든다.

기준점: **v0.1.0** = `main`의 `6f5a498`(PR #1 머지). 태그는 아직 없다.

## 사이클 1 → v0.2.0

### 기획

주인 원문 뜻: 모바일 앱에 이미 등록된 것과 연결되어, 모바일 앱에 설치된 에이전트들 및 모바일 앱과 소통하고, 그 프로토콜 확장을 UAPG가 스스로 제시한다.

조사([research.md "모바일 확장 조사"](../research.md#모바일-확장-조사-2단계))에서 나온 제약:

- 외부 에이전트는 OS 경로로 다른 앱의 AppFunctions(시스템 어시스턴트 전용 권한)나 App Intents(공개 API 없음)를 부를 수 없다.
- 기기는 들어오는 연결을 받기 어렵다.
- 앱 신원은 이미 웹(assetlinks.json, apple-app-site-association)에 있다.

사용 사례:

| # | 사례 | 사이클 |
|---|---|---|
| U1 | llm-os의 대화형 에이전트가 사용자 폰의 메모 앱에 "우유 사기" 메모를 만든다(앱의 AppFunction `createNote`). 바꾸는 동작이라 llm-os 승인 큐를 거친다. | 1 |
| U2 | 게이트웨이가 `notes.example`을 탐색해 그 사이트가 보증하는 Android·iOS 앱과 앱이 여는 URL을 찾고, 앱 카드의 신원을 assetlinks/AASA로 확인한다. | 1 |
| U3 | 앱이 처음 게이트웨이에 붙을 때 페어링 코드로 기기를 묶고, 자기 기능 목록(카드)을 올린다. | 1 |
| U4 | 폰에서 사용자가 실행을 거절하면 작업이 `rejected`로 끝나고 에이전트가 안다. | 1 |
| U5 | 폰의 앱(또는 앱 안 에이전트)이 llm-os 에이전트에게 말을 건다. | 2 |
| U6 | 토큰이 새어도 다른 기기에서 쓸 수 없다(기기 키 바인딩), 폰에서의 승인을 서명으로 증명한다. | 2 |
| U7 | Flutter 예제 앱 하나로 Android/iOS에서 페어링·기능 노출·실행을 보여 준다. | 2 |

요구(사이클 1):

- R1 탐색: `assetlinks.json`, `apple-app-site-association` 프로브, AI Catalog의 모바일 카드 항목.
- R2 카드: 파싱·검증(크기, 개수, 필수 필드, 바인딩 종류, deeplink는 https).
- R3 정규화: 카드 함수 → `UnionCapability`, AppFunctionMetadata·App Intents 설명 → 카드 함수.
- R4 신원 확인: 카드의 앱 ↔ 도메인 문서 교차 확인(`verified/unverified/unclaimed`).
- R5 허브: 페어링 코드, 기기 토큰(해시 저장), announce, invoke(인자 검증, HITL), poll(long-poll), update(상태 전이), bye, 마감 시간.
- R6 HTTP 진입점: JSON-RPC `POST /uapg/mobile/rpc` (Plug, 선택 의존성).
- R7 시험: 스텁 웹사이트 + Elixir로 흉내 낸 기기(브리지)로 U1~U4 끝까지.

### 설계

- 명세 초안: [spec/mobile/README.md](../../spec/mobile/README.md) (영어, 업스트림에 내보일 수 있는 형태), 카드 스키마 [spec/mobile/schema/mobile-app-card.schema.json](../../spec/mobile/schema/mobile-app-card.schema.json).
- 아키텍처: [architecture.md §6](../architecture.md#6-모바일-확장).
- 모듈 배치:

| 모듈 | 역할 | 프로세스? |
|---|---|---|
| `Uapg.Mobile.AppCard` | 카드 구조체, 파싱·검증 | 아니오(데이터+함수) |
| `Uapg.Mobile.Normalize` | 카드 함수 → `UnionCapability`, AppFunctions/App Intents 메타데이터 → 카드 함수 | 아니오 |
| `Uapg.Mobile.Links` | assetlinks/AASA 해석, 앱 신원 확인, URL 템플릿 확장 | 아니오 |
| `Uapg.Mobile.Schema` | 입력 인자 검증(JSON Schema 최소 부분집합) | 아니오 |
| `Uapg.Mobile.Hub` | 기기·카드·호출 상태, long-poll 대기자 | **예**: 여러 요청이 공유하는 가변 상태와 대기 중인 poll(런타임 이유 있음) |
| `Uapg.Mobile.Plug` | JSON-RPC HTTP 진입점 | 아니오(Plug) |
| `Uapg.Discovery.Probes` | `:app_links`, `:apple_app_site` 프로브 추가 | — |

- 결정: 허브는 소비자가 감독 트리에 직접 넣는다(`{Uapg.Mobile.Hub, name: ...}`). 라이브러리가 자동으로 띄우지 않는다(llm-os가 자기 정책으로 띄움).
- 결정: Plug/Bandit은 `optional: true` 의존성. 코어(허브·카드·정규화)는 OTP만 쓴다.

### 구현

| 요구 | 구현 |
|---|---|
| R1 | `Uapg.Discovery.Probes`에 `:app_links`, `:apple_app_site` 추가(기본 프로브 끝에), AI Catalog 결과에 `mobile_app_cards` |
| R2 | `Uapg.Mobile.AppCard` (`parse/1`이 문제를 한 번에 모두 돌려준다, `decode/1`은 256 KiB 제한) |
| R3 | `Uapg.Mobile.Normalize` (`capabilities/2`, `from_app_function/1`, `from_app_intent/1`, `link_capabilities/2`) |
| R4 | `Uapg.Mobile.Links` (`android_apps/1`, `ios_apps/1`, `verify/2`, `fetch/2`, `expand/3`) |
| R5 | `Uapg.Mobile.Hub` (GenServer), `Uapg.Mobile.announce/4`, `Uapg.Mobile.discover/2` |
| R6 | `Uapg.Mobile.Plug` (`:plug`가 있을 때만 컴파일) |

### 시험

`mix test`: 56개 통과(기존 22 + 모바일 34). 모바일 테스트는 실제 HTTP를 쓴다: 앱 웹사이트 스텁(링크 문서, AI Catalog), Bandit 위의 `Uapg.Mobile.Plug`, 그리고 브리지를 흉내 내는 `Uapg.Test.Bridge`.

| 사례 | 테스트 |
|---|---|
| U1 llm-os가 폰 기능 호출 | `end_to_end_test.exs` "U3 + U1" (long-poll 중인 브리지가 바로 받아 실행, 결과가 `UnionTask.result`로) |
| U2 웹사이트 탐색 | `end_to_end_test.exs` "U2" (AI Catalog 카드 검증 + assetlinks/AASA 열기 기능) |
| U3 페어링·카드 | `end_to_end_test.exs`, `hub_test.exs` |
| U4 폰에서 거절 | `end_to_end_test.exs` "U4", `hub_test.exs` |
| 보안 규칙 | 코드 1회용·대소문자 무시·만료·실패 제한, 토큰 위조·폐기, 인자 검증, 다른 기기 호출 접근 차단, 미검증 앱 딥링크 차단, 템플릿 값으로 호스트 변경 불가, 마감·bye 취소, poll 수 제한, 기록 보존 기한 |

Android 에뮬레이터는 쓰지 않았다(필수 아님). 실제 AppFunctions 실행은 사이클 2의 Flutter 예제에서 플랫폼 채널 자리로 남긴다.

### 점검

명세와 구현의 차이(고친 것):

- 명세는 "승인되면 `created`로 돌아가 대기열"이라 했으나 `UnionTask`에는 `created`로 되돌아가는 전이가 없다. 대기열에 들어간 호출은 `running` + "전달됨" 표시로 바꾸고 명세 상태도·표를 고쳤다(A2A에서도 받아들인 작업은 일꾼이 집기 전부터 `WORKING`).
- 명세는 "`changes`가 `none`이 아니면 승인"이라 했으나 코어 규칙(PRD FR-4, `UnionCapability.needs_approval?/1`)은 `irreversible`·알 수 없음만 승인. 코어 규칙에 맞췄다.
- 명세는 AppFunctions `behaviorHints`를 `effects.changes`로 옮긴다고 했으나 그 필드 모양을 1차 출처로 확인하지 못했다. 구현대로 "알 수 없음"으로 고쳤다.
- 페어링 코드 "상수 시간 비교" → 실제로는 SHA-256 해시로만 보관·조회. 실패 제한은 "코드별"이 아니라 게이트웨이 전체 분당 횟수. 명세를 구현에 맞췄다.
- 카드가 하나도 받아들여지지 않을 때만 -32003 오류라는 점을 명세에 적었다.

보안(고친 것): 한 기기가 long-poll을 무한히 쌓아 허브 메모리를 늘릴 수 있었다 → 기기당 2개. 끝난 호출이 영원히 남았다 → 보존 기한(기본 10분). 페어링 코드를 `Enum.random`(암호학적 난수 아님)으로 만들던 것을 `:crypto.strong_rand_bytes`로 바꿨다.

업스트림과의 정합: 상태 표는 A2A 1.0 `TASK_STATE_*`, MCP tasks 확장, AG-UI interrupt(`tool_call`, `input_required`)와 맞췄다. A2A 푸시가 웹훅 전용이라 모바일에 맞지 않는 점과 AI Catalog에 모바일 항목 타입이 없는 점은 업스트림 제안 A2A-3, AIC-2(draft)로 적었다.

남은 문제(사이클 2 개선 목록):

1. **토큰 탈취**: bearer 토큰 하나로 기기를 흉내 낼 수 있다 → 기기 키(ES256/EdDSA)로 요청마다 서명(명세 §8.2).
2. **폰 승인 증거 없음**: `rejected`/`completed`는 앱의 말일 뿐 → 기기 키로 서명한 승인 영수증.
3. **페어링 실패 제한이 게이트웨이 전체**: 공격자가 실패를 쌓아 정상 페어링을 막을 수 있다 → 요청 주소별 제한(Plug에서 `remote_ip`).
4. **앱 → 에이전트 방향 없음**(U5): `mobile/agent.send`, llm-os(OpenAI 호환 API) 핸들러.
5. **링크 기능이 기기에 묶이지 않음**: 웹사이트 탐색에서 나온 "링크 열기" 기능을, 그 앱이 있는 페어링된 기기로 실행하는 경로.
6. **모바일 쪽 예제 없음**(U7): Flutter 앱(Android 우선, iOS 공용 Dart).
7. 같은 상태 반복(`input_required`를 두 번)은 지금 전이 오류다 → 메시지 갱신으로 받기.
8. MCP 쪽 업스트림 제안(온디바이스 실행 위치, 기기 확인 필요 힌트) 검토.

## 사이클 2 → v0.3.0

(위 개선 목록으로 시작)
