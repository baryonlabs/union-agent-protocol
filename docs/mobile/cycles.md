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

### 구현·시험·점검

(구현 뒤 채운다)

## 사이클 2 → v0.3.0

(사이클 1 점검의 개선 목록으로 시작)
