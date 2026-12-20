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

### 기획

사이클 1 개선 목록 1–8을 요구로 삼았다.

| # | 요구 | 쓰임 |
|---|---|---|
| R8 | 기기 키에 묶인 요청: 토큰만 훔쳐서는 기기를 흉내 낼 수 없다 | 토큰 탈취(개선 1) |
| R9 | 폰에서 사람이 승인했다는, 검증 가능한 기록 | 감사, 분쟁(개선 2) |
| R10 | 페어링 실패 제한을 요청 주소별로 | 남의 페어링을 막는 공격(개선 3) |
| R11 | 앱·앱 안 에이전트 → 게이트웨이 에이전트(llm-os) 대화 | U5(개선 4) |
| R12 | 웹사이트에서 찾은 "링크 열기"와 카드의 앱 안 에이전트를 페어링된 기기로 실행 | 개선 5 |
| R13 | 실제 모바일 쪽 예제와, 언어가 다른 두 구현의 종단 시험 | U7(개선 6) |
| R14 | 같은 `input_required`를 다시 보내면 질문만 바꾼다 | 개선 7 |
| R15 | MCP 쪽 업스트림 제안 초안 | 개선 8 |

### 설계

명세 draft 0.2(`spec/mobile/README.md`). 카드 형식은 그대로(`uapgMobile: "0.1"`)이고 전송만 늘렸다. 키 없는 0.1 기기는 그대로 동작한다.

| 결정 | 근거 |
|---|---|
| 요청 증명은 DPoP(RFC 9449) 모양 + `bh`(본문 해시) | 새 형식을 만들지 않는다. DPoP는 본문을 묶지 않아 `bh`만 더했다 |
| ES256(raw `r‖s`)과 EdDSA | Android Keystore·Secure Enclave는 P-256, 순수 소프트웨어 구현은 Ed25519가 쉽다. OTP `:crypto`로 둘 다 검증 |
| `jti` 재사용 캐시는 `iat` 허용 범위(±60초) 동안만 | 메모리 한도가 시간 창으로 정해진다 |
| 영수증 `{invocationId, argumentsHash, decision, iat}` | 사람이 "어떤 인자에" 동의했는지까지 묶는다. 인자 해시는 정렬된 키의 정규 JSON SHA-256(Dart와 Elixir가 같은 값을 낸다) |
| `confirmation: device` 함수를 키 있는 기기가 완료하려면 `approved` 영수증 필수 | 앱이 "사용자가 승인했다"고 말만 하는 것을 막는다 |
| `agent.send`는 동기 응답, 대화 기록은 기기가 들고 온다(최대 20개) | 게이트웨이에 대화 상태를 두지 않는다 |
| llm-os 연결은 OpenAI 호환 `POST /v1/chat/completions` 어댑터, API 키는 환경 변수 이름만 설정 | 비밀값이 설정·로그에 남지 않는다 |
| `open-link:<host>`는 그 호스트에 대해 `verified`인 앱만, 경로 제한 | 열린 리다이렉트·다른 호스트로 새는 링크 방지 |
| `agent:<id>`와 `open-link`는 효과 "알 수 없음" → 게이트웨이 승인 | 코어 HITL 규칙 그대로 |

### 구현

- `Uapg.Mobile.Proof`: JWK 공개키 정리, RFC 7638 지문, 정규 JSON·인자 해시, 요청 증명·영수증 검증, 시험용 서명·키 생성.
- `Uapg.Mobile.Hub`: 페어링에 `publicKey`, 주소별 실패 기록(전체 상한은 그 10배), `use_jti/3`, 호출에 `argumentsHash`·`confirmation`·`receipt`, `open-link`·`agent:` 대상, 영수증 검사, 반복 `input_required`.
- `Uapg.Mobile.Plug`: `DPoP` 헤더 검사(`public_url` 옵션), `mobile/agent.list`·`mobile/agent.send`, 오류 -32006·-32007.
- `Uapg.Mobile.Agent`(behaviour)와 `Uapg.Mobile.Agent.OpenAICompat`(llm-os).
- 예제 `examples/mobile/`: 순수 Dart 패키지 `uapg_bridge`(페어링, Ed25519 키, 요청 증명, 영수증, 폴링 루프, 에이전트 대화), Flutter 앱 `notes_app`(페어링 화면, 확인 대화상자, 메모, 에이전트 채팅), 개발용 게이트웨이 `dev_gateway.exs`, 종단 시험 스크립트 `e2e.sh`·`device_e2e.sh`.

### 시험

- `mix test`: 75개 통과(사이클 1의 56개 + 증명·영수증·주소별 제한·링크·에이전트·종단 v2). RFC 8037 지문 시험 벡터 포함.
- `dart test`(uapg_bridge): 7개 통과. 정규 JSON·인자 해시·서명은 Elixir가 만든 값과 비교한다.
- `flutter analyze`, `flutter test` 통과, `flutter build apk --debug` 성공.
- `examples/mobile/e2e.sh`: Elixir 게이트웨이 ↔ Dart 브리지 실제 HTTP. 키로 묶인 페어링 → 카드 알림 → 호출 → 영수증과 함께 완료(`noteId`), 에이전트 대화(OpenAI 호환 스텁 서버) 통과.
- `examples/mobile/device_e2e.sh`: Android 에뮬레이터(API 33)에서 Flutter 앱 통합 시험이 호스트의 게이트웨이와 페어링하고 호출을 처리하는 것까지 통과.

### 점검

명세와 구현: 명세 §6·§8.2를 구현에 맞춰 썼다(`DPoP` 헤더, `bh`, `jti` 길이 8–128, 영수증 최대 10분, `approved`는 `working`·`completed`와만, `declined`는 `rejected`와만). 카드 버전은 올리지 않았다.

보안(고친 것):

- 페어링에서 존재하지 않는 코드 검사 중 `not nil`이 예외를 던져 허브가 죽을 수 있었다 → `!`로 고쳤다.
- 서명 검증에 잘못된 키·서명을 넣으면 `:crypto`가 예외를 던졌다 → 검증 실패로 돌린다.
- Dart 쪽 `htu`에 빈 `?#`가 붙어 증명이 틀렸다 → scheme·authority·path로 만든다.
- 브리지는 서명 전에 `argumentsHash`를 다시 계산해, 게이트웨이가 보여 준 인자와 다른 인자에 서명하지 않는다.

남은 한계: 키는 앱이 아니라 키를 증명한다(루팅된 폰, 바뀐 브리지). 앱 증명(Play Integrity, App Attest)은 하지 않았다. 예제 Dart 브리지는 키를 메모리에만 두며, 실제 앱은 Keystore/Secure Enclave에 두어야 한다.

업스트림과의 정합: 요청 증명은 RFC 9449 모양 그대로에 클레임 하나만 더했다. 에이전트 메시지는 A2A 메시지 모양(`role`, `parts[].text`). MCP-3(서버 쪽 사용자 확인 힌트, 서명된 확인 기록) 초안을 `docs/upstream-proposals/mcp.md`에 적었다.

남은 문제(사이클 3 개선 목록):

1. 앱 증명(Play Integrity, App Attest)을 페어링에 선택적으로.
2. 키 교체·재페어링(기기 id 유지).
3. 푸시로 깨우기(FCM/APNs) — 푸시 자격 증명이 필요해 이 저장소에서는 만들지 않는다.
4. `agent.send` 스트리밍.
5. iOS 쪽 실제 App Intents 연결 예제와 시뮬레이터 시험.
6. 웹사이트에서 내려받는 카드 서명(JWS).

## 사이클 3 → v0.4.0

### 기획

사이클 2 개선 목록의 1·2·4·5·6을 요구로 삼았다. 3(푸시 깨우기)은 FCM/APNs 자격 증명이 필요해 이번에도 하지 않는다.

| # | 요구 | 쓰임 |
|---|---|---|
| R16 | 키가 아니라 **앱**을 증명: 이 키를 등록한 것이 그 앱의 정품 빌드이고 기기가 플랫폼 검증을 통과했다 | 루팅·바뀐 브리지(개선 1) |
| R17 | 기기 id·카드를 유지한 채 키 교체, 키를 잃은 기기의 재페어링 | 키 노출, 앱 재설치(개선 2) |
| R18 | 에이전트 답을 조각으로 받는다 | 긴 답의 체감 지연(개선 4) |
| R19 | iOS에서 실제 App Intent와 App Attest 연결, 시뮬레이터 빌드·실행 | U7(개선 5) |
| R20 | 웹사이트가 카드 내용을 보증(서명) | 웹에서 받은 카드의 변조(개선 6) |

### 설계

명세 draft 0.3. 카드 형식 버전은 그대로(`uapgMobile: "0.1"`)이고 `signature`는 선택 필드다. 기기 쪽 추가는 모두 선택이다.

| 결정 | 근거 |
|---|---|
| 증명 형식 세 가지(`android-key`, `apple-appattest`, `play-integrity`)를 하나의 도전값으로 | 형식마다 증명하는 것이 달라도 "이 앱·이 기기·이 페어링·이 키"라는 같은 문장으로 묶는다 |
| 도전값 = SHA-256("uapg-attest-v1", 목적, 바인딩[, jkt]); 페어링은 코드 해시, 교체는 기기 id | 왕복을 늘리지 않는다. 페어링 코드가 게이트웨이의 일회용 값이다 |
| `android-key`는 jkt를 빼고, 증명된 키 = 기기 키 | Keystore는 키 생성 때 도전값을 받는다(그때 지문이 없다) |
| Play Integrity 디코더는 주인이 넘기는 함수 | 토큰을 풀려면 Google 서비스 계정이 필요하다. 계정을 만들지 않는다 |
| 정책 `off`(기본)·`optional`·`required`, 앱 허용 목록(서명 지문), 소프트웨어 증명 허용은 기본 거부 | 기존 기기를 깨지 않고 단계적으로 켠다 |
| 루트 인증서는 저장소에 넣고 출처·지문을 적는다, 갱신 스크립트 | 런타임에 외부를 부르지 않는다. 바뀌면 검토 후 커밋 |
| X.509·DER·CBOR·JCS는 OTP만으로 | 코어 의존성 0 유지(`:public_key`로 서명 검증, 확장은 직접 해석) |
| `mobile/key.rotate`: 옛 키로 인증한 요청 + 새 키로 서명한 `keyProof`(`jkt`=옛 키 지문) | 두 키를 모두 가진 쪽만 교체한다. 증명된 앱은 바꿀 수 없다 |
| 재페어링 코드(`device_id:`) | 키를 잃은 기기는 교체할 수 없으니 주인이 다시 묶는다 |
| 스트리밍은 `stream: true` + `Accept: text/event-stream`일 때만 SSE, 아니면 JSON | 옛 클라이언트·프록시를 깨지 않는다. 마지막 이벤트가 보통 JSON-RPC 응답 |
| 카드 서명은 AI Catalog `did-web-v1`(JCS + detached ES256, `did.json`) | 새 형식을 만들지 않는다. 서명자 호스트는 카드의 `domains` 안이어야 한다 |
| 오류 -32008 | 증명 실패를 인증 실패(-32001)와 구분해 앱이 사용자에게 설명할 수 있다 |

### 구현

- `Uapg.Mobile.Attestation`(+`AndroidKey`, `AppAttest`, `PlayIntegrity`, `X509`), `priv/attestation/` 루트와 `scripts/fetch-attestation-roots.sh`.
- `Uapg.Mobile.Der`, `Uapg.Mobile.Cbor`, `Uapg.Mobile.Jcs`, `Uapg.Mobile.CardSignature`.
- `Uapg.Mobile.Hub`: 증명 정책, `rotate_key/5`, `create_pairing/2`의 `device_id:`, 카드 거부 `not_attested`, 기기 목록의 증명 요약.
- `Uapg.Mobile.Plug`: `mobile/key.rotate`, 페어링의 `app`·`attestation`, SSE 스트리밍, -32008. `Uapg.Mobile.Agent.stream_message/4`, `OpenAICompat` 스트리밍, `Uapg.HTTP.stream_post/6`.
- Dart 브리지: `DeviceKey`, `pair(app:, attester:)`, `rotateKey`, `askStreaming`, 도전값 도우미.
- Flutter 앱: Android Keystore 기기 키(ES256) + 키 증명(Kotlin), iOS App Attest·`CreateNoteIntent`·App Shortcut(Swift), 키 교체 버튼, 스트리밍 채팅.
- `examples/mobile/llm_stub.py`(스트리밍 되는 OpenAI 호환 스텁), `dev_gateway.exs --attestation`.

### 시험

- `mix test`: 109개 통과(사이클 2의 75개 + 증명·인코딩·카드 서명·허브 v3·종단 v3). Android·App Attest 증명은 시험용 루트로 만든 체인·CBOR로 검증한다(성공, 도전값·패키지·서명 지문·루트·폐기·부트 상태 실패). 여러 번 연속 실행해 흔들리는 시험이 없음을 확인했다.
- `dart test`(uapg_bridge): 12개 통과. 키 지문·코드 해시·도전값을 Elixir가 만든 값과 비교한다.
- `examples/mobile/e2e.sh`: 페어링 → 알림 → 호출·영수증 → 키 교체 → 새 키로 폴링 → 에이전트 대화 → 스트리밍 5조각, 통과.
- `examples/mobile/device_e2e.sh`(Android 에뮬레이터 API 33): Keystore 기기 키로 페어링·호출·키 교체 통과. 게이트웨이는 실제 Keystore 체인을 읽어 `android-key`, level `software`, 패키지와 서명 지문을 꺼냈고, 루트가 Google 것이 아니어서 `untrusted_root`로 기록했다(기대한 결과).
- iOS: `xcodebuild`로 시뮬레이터(arm64) 빌드 성공, 시뮬레이터에서 앱 실행 확인. App Attest는 시뮬레이터에서 지원되지 않아 증거 없이 페어링한다.
- `flutter analyze`, `flutter test`, `flutter build apk --debug` 통과.

### 점검

명세와 구현: §3.2·§6.1·§6.5·§6.6·§8.3과 -32008을 구현에 맞춰 썼다. Android 도전값에서 jkt를 뺀 것은 실기기 흐름(키 생성 전에 도전값 필요)을 따라가다 찾았다.

고친 것:

- iOS 빌드가 실패했다: Xcode 27은 시뮬레이터 배포 대상 15.0 미만을 거부하고, `LocalizedStringResource`는 iOS 16+다 → 배포 대상 15.0, 인텐트 관련 형식에 `@available(iOS 16.0, *)`.
- `flutter build ios --simulator`는 이 개발 맥의 `lipo -verify_arch`가 두 아키텍처를 한 번에 받지 못해 실패한다(도구 환경 문제, 앱 코드와 무관). README에 적었다.
- 사이클 2부터 있던 허브 시험 하나가 두 폴의 도착 순서에 기대어 가끔 실패했다 → 순서를 정했다.
- JSON-RPC `params`가 객체가 아니면 패턴 매칭에서 실패했다 → 빈 객체로 본다.

남은 한계:

- 실기기(잠긴 부트로더의 Android, 실제 iPhone)에서 신뢰된 체인으로 `verified`가 나오는 것은 확인하지 못했다. 시험용 루트로 같은 검증 경로를 시험했다.
- iOS 예제 카드의 팀 id는 자리 표시자다. App Attest의 `rpIdHash` 검사는 실제 팀 id가 있어야 통과한다.
- 증명은 키마다 한 번이다. 요청마다 App Attest assertion은 하지 않는다.
- Play Integrity는 디코더를 주인이 넣어야 한다. 이 저장소는 서비스 계정을 만들지 않는다.

남은 문제(사이클 4 개선 목록):

1. 실기기 증명 검증(Android 하드웨어 키, iPhone App Attest)과 결과 기록.
2. 요청별 App Attest assertion, 민감한 호출마다 Play Integrity.
3. 푸시로 깨우기(FCM/APNs) — 자격 증명 필요, 저장소에서 만들지 않는다.
4. iOS 기기 키를 Secure Enclave(P-256)로.
5. `did.json` 캐시와 카드 서명 키 폐기, P-256 외 키.
6. 페어링 상태를 앱에 저장(재시작 후 재사용).
7. 업스트림 제안: AI Catalog에 모바일 카드 서명 프로필 재사용 사례, MCP-3과 증명 결과 연결.

## v0.4.1: 실습·테스트·실측

v0.4.0을 기준으로 다음을 했다.

- 처음 보는 개발자용 실습 문서([docs/hands-on](../hands-on/README.md))를 쓰고 처음부터 따라 했다. 명령줄 기기, Android 에뮬레이터, iOS 시뮬레이터에서 해 봤다.
- 그 흐름을 자동화했다(`examples/mobile/hands_on/run.sh`, CI).
- 실패 경로 테스트를 보강했다(`test/uapg/mobile/failure_paths_test.exs`). 대상은 만료·재사용된 proof, 잘못된 서명, 교체 전 키, 끊긴 스트림이다.
- 호스트와 llm-os 게스트에서 게이트웨이를 실측했다([bench](../../bench/README.md)).

찾은 것과 제안은 [measurements.md](measurements.md)에 있다. 가장 큰 발견은 `:httpc`가 chunked 스트림의 첫 조각을 다음 조각이 올 때까지 붙잡는 문제다(헤더와 같은 읽기에 들어온 경우). 0.4.0의 스트리밍은 vLLM·llm-os 앞에서 첫 delta가 늦었고, 끊기면 그 조각을 잃었다. 처음에는 "끝까지 모아서 넘김"으로 적었으나 다시 재서 고쳤다([measurements.md §1.1](measurements.md)). 실측은 위 개선 목록 5번(`did.json` 캐시)에 근거를 더했다. announce 시간의 대부분이 사이트 파일 가져오기였다.

