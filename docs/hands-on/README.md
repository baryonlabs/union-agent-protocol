# 실습: 모바일 확장 처음부터 끝까지 (v0.4.1)

UAPG를 처음 보는 개발자가 노트북 한 대로 따라 하는 실습입니다. 대략 40분 걸립니다.

이 실습에서 하는 일은 다음과 같습니다.

- 게이트웨이를 띄웁니다.
- 기기를 페어링합니다.
  - 처음에는 명령줄 기기로 합니다.
  - 그다음 Android 에뮬레이터와 iOS 시뮬레이터의 Flutter 앱으로 합니다.
- 에이전트에게 말을 걸고(`agent.list` / `agent.send`), 답이 흘러 들어오는 것을 봅니다(스트리밍).
- 게이트웨이가 앱의 기능을 부르게 하고, 서명된 영수증을 확인합니다.
- 기기 키를 교체하고 다시 페어링합니다.
- 서명된 앱 카드와 앱 증명을 확인합니다.

명세는 [Mobile Extension draft 0.3](../../spec/mobile/README.md)에 있습니다. 각 단계 끝의 "확인" 줄은 실제로 이렇게 나와야 한다는 뜻입니다.

> 이 문서의 1–9단계는 `examples/mobile/hands_on/run.sh`가 그대로 자동 실행합니다. CI도 같은 스크립트를 돌립니다. 10–11단계(에뮬레이터·시뮬레이터)는 `examples/mobile/device_e2e.sh`가 자동으로 확인합니다.

## 0. 준비물

| 도구 | 확인한 버전 | 쓰는 단계 |
|---|---|---|
| Elixir / Erlang | 1.18 / OTP 27 이상 (확인: 1.18.4 / OTP 28) | 전부 |
| Python 3 | 3.9 이상 | 1 (LLM 대역) |
| Dart SDK | 3.5 이상 (Flutter에 들어 있는 것도 됨, 확인: 3.12) | 2–9 |
| Flutter | 3.24 이상 (확인: 3.44) | 10–11 |
| Android SDK + 에뮬레이터 | API 33 이미지 (확인: `google_apis;arm64-v8a`) | 10 |
| Xcode + iOS 시뮬레이터 | macOS만 (확인: Xcode 27.2, iOS 26.3 시뮬레이터) | 11 |

```sh
git clone https://github.com/baryonlabs/union-agent-protocol.git
cd union-agent-protocol
mix deps.get
(cd examples/mobile/uapg_bridge && dart pub get)
export HO=/tmp/uapg-hands-on && mkdir -p "$HO"
```

터미널을 세 개 씁니다.

- **터미널 A**: LLM 대역
- **터미널 B**: 게이트웨이(iex)
- **터미널 C**: 기기

셋 다 저장소 루트에서 시작하고, 셋 다 `export HO=/tmp/uapg-hands-on`을 해 둡니다. 명령은 **bash** 기준입니다. zsh에서는 6단계의 `$OLD`처럼 따옴표 없이 쓴 변수가 단어로 나뉘지 않습니다. 문서대로 붙여 넣으면 상관없습니다.

## 1. 게이트웨이 기동

진짜 llm-os 대신 OpenAI 호환 대역을 씁니다. 모델도, 네트워크도, 키도 필요 없습니다.

**터미널 A**

```sh
python3 examples/mobile/llm_stub.py 18095
```

**터미널 B**

```sh
iex -S mix run examples/mobile/dev_gateway.exs --host 0.0.0.0 --port 4040 \
  --llm http://127.0.0.1:18095/v1 \
  --attestation optional --allow-software --sites "$HO/sites"
```

각 옵션의 뜻은 다음과 같습니다.

- `--host 0.0.0.0`: Android 에뮬레이터(호스트를 `10.0.2.2`로 봄)와 같은 LAN의 휴대폰이 붙을 수 있게 합니다. 개발용 평문 HTTP이니 신뢰할 수 있는 네트워크에서만 쓰세요.
- `--attestation optional`: 앱 증명을 받으면 검사해서 기록하고, 없어도 받아 줍니다. 8단계에서 `required`를 봅니다.
- `--allow-software`: 에뮬레이터처럼 소프트웨어로 만든 Android 키 증명도 받아 줍니다.
- `--sites DIR`: 카드가 `domains`에 적은 웹사이트 대신 `DIR/<host>/.well-known/`을 봅니다. 7단계에서 씁니다.

확인:

```
UAPG dev gateway on http://0.0.0.0:4040/uapg/mobile/rpc
pairing code: K7M2-QX9P  (agents: llm-os)
attestation: optional, sites: /tmp/uapg-hands-on/sites
```

페어링 코드는 실행할 때마다 다릅니다. 10분 동안 한 번만 쓸 수 있습니다. 새 코드가 필요하면 iex에서 이렇게 만듭니다.

```elixir
{:ok, code} = Uapg.Mobile.Hub.create_pairing(DevHub)
```

## 2. 명령줄 기기 페어링

`uapg_bridge`(Dart)를 그대로 쓰는 작은 명령줄 기기가 있습니다. 휴대폰 없이 프로토콜을 한 단계씩 해 볼 수 있습니다. 기기 키(Ed25519)와 토큰은 상태 파일(`--state`, 권한 600)에 저장됩니다.

**터미널 C** (코드는 터미널 B에 나온 것으로 바꿉니다)

```sh
cd examples/mobile/uapg_bridge
export UAPG="dart run bin/uapg.dart --state $HO/device.json"
$UAPG pair http://127.0.0.1:4040/uapg/mobile/rpc K7M2-QX9P --name hands-on
```

확인: `paired: deviceId=dev_… key=…` (key는 기기 공개 키의 JWK thumbprint)

터미널 B에서 이렇게 확인합니다.

```elixir
Uapg.Mobile.Hub.devices(DevHub)
```

확인: 방금 기기가 `attestation: nil`(증명을 보내지 않음)로 보입니다.

`dart run`은 매번 컴파일하느라 1–2초 걸립니다. 빠르게 하려면 컴파일해서 씁니다.

```sh
dart compile exe bin/uapg.dart -o $HO/uapg
export UAPG="$HO/uapg --state $HO/device.json"
```

## 3. agent.list / agent.send

```sh
$UAPG agents
$UAPG ask llm-os "Say hello."
```

확인:

- `agents`가 `llm-os<탭>llm-os (OpenAI-compatible)`을 출력합니다.
- `ask`는 `hello phone (model=default, 1 msgs)`를 출력합니다.
- stderr에 왕복 시간이 찍힙니다(`(4 ms)` 같은 형태).

요청마다 기기 키로 서명한 DPoP 증명이 붙습니다. 증명은 메서드, URL, 토큰 해시, 본문 해시, 일회용 `jti`, 시각을 묶습니다. 그래서 가로챈 요청을 다시 보내거나 본문을 바꾸면 `-32001`로 거부됩니다. 이 실패 경로들은 `test/uapg/mobile/failure_paths_test.exs`에 있습니다.

## 4. 스트리밍

```sh
$UAPG stream llm-os "Stream a greeting."
```

확인: 단어가 하나씩 찍히고, 마지막에 stderr로 `(5 pieces, first after 3 ms, done after 283 ms)` 같은 줄이 나옵니다.

- 대역은 단어 사이에 50 ms를 쉽니다. 그래서 첫 조각이 전체보다 훨씬 먼저 와야 정상입니다.
- 게이트웨이는 llm-os의 chunked SSE를 받는 대로 `mobile/agent.delta` 이벤트로 넘깁니다.
- 대역을 `Ctrl-C`로 끄고 다시 해 보면 `gateway error -32006: Agent failed`가 납니다. 확인한 뒤 터미널 A에서 다시 켜 둡니다.

## 5. 게이트웨이가 앱 기능 부르기 (receipt)

기기가 앱 카드를 알립니다. 카드 내용은 "노트 앱이 `createNote`를 할 수 있고, 하려면 사용자 확인이 필요하다"입니다.

```sh
$UAPG announce --notes
$UAPG serve
```

`serve`는 게이트웨이의 호출을 기다립니다. 터미널 B에서 호출합니다.

```elixir
[d] = Uapg.Mobile.Hub.devices(DevHub)
{:ok, t} = Uapg.Mobile.Hub.invoke(DevHub, d.device_id, "android:dev.baryonlabs.uapg_notes#createNote", %{"title" => "우유 사기"})
```

터미널 C가 `Create the note "우유 사기"? [y/N]`라고 묻습니다. `y`를 누르면 `ran <id> createNote {title: 우유 사기}`가 찍힙니다. 그다음 터미널 B에서 확인합니다.

```elixir
Uapg.Mobile.Hub.await(DevHub, t.id)
Uapg.Mobile.Hub.receipt(DevHub, t.id)
```

확인:

- `await`가 `{:ok, %{state: :completed, result: %{"noteId" => "n1"}, …}}`를 돌려줍니다.
- `receipt`가 `{:ok, %{"decision" => "approved", "argumentsHash" => …}}`를 돌려줍니다.

영수증은 기기 키로 서명되어 있습니다. 사용자가 *이 인자*에 대해 *이 결정*을 했다는 증거입니다. `n`을 누르면 `"decision" => "declined"`가 됩니다.

## 6. 키 교체와 재페어링

기기 키가 유출됐다고 의심되면 교체합니다. 교체 요청은 옛 키(지금 세션)와 새 키(keyProof) 둘 다로 서명됩니다.

```sh
cp $HO/device.json $HO/old.json
$UAPG rotate
$UAPG agents
OLD="$HO/uapg --state $HO/old.json"   # dart run을 쓰면 "dart run bin/uapg.dart --state $HO/old.json"
$OLD agents
```

확인:

- `rotate`가 `rotated: key <옛 thumbprint> -> <새 thumbprint>`를 출력합니다.
- 새 키로 한 `agents`는 됩니다.
- 옛 상태(`$OLD`)로 한 요청은 `gateway error -32001: Unauthorized`로 거부됩니다. 옛 키와 옛 토큰이 모두 무효입니다.

토큰을 잃어버린 기기는 같은 기기 ID로 다시 페어링합니다. 이때 기록과 카드는 유지됩니다. 터미널 B에서 코드를 만듭니다.

```elixir
{:ok, code2} = Uapg.Mobile.Hub.create_pairing(DevHub, device_id: d.device_id)
```

터미널 C에서 다시 페어링합니다.

```sh
cp $HO/device.json $HO/old.json
$UAPG pair http://127.0.0.1:4040/uapg/mobile/rpc <code2>
$OLD agents
```

확인: `pair`가 같은 `deviceId`를 출력하고, 재페어링 전의 토큰은 `-32001`로 거부됩니다.

## 7. 서명된 카드

카드는 자기가 말하는 도메인이 서명할 수 있습니다(did:web, JCS, 분리형 ES256). 실습용 키로 `notes.example` 행세를 합니다.

**저장소 루트에서** (터미널 C에서 `cd ../../..`)

```sh
mix run examples/mobile/sign_card.exs examples/mobile/hands_on/notes.card.json \
  "$HO/signed.json" --sites "$HO/sites"
sed 's/hands-on card/tampered card/' "$HO/signed.json" > "$HO/tampered.json"
```

`$HO/sites/notes.example/.well-known/`에 `did.json`(공개 키)과 `assetlinks.json`이 생깁니다. 게이트웨이는 `--sites` 덕분에 `https://notes.example` 대신 이 파일들을 읽습니다.

```sh
cd examples/mobile/uapg_bridge
$UAPG announce "$HO/signed.json"
$UAPG announce "$HO/tampered.json"
```

확인:

- 첫 번째 announce의 결과에 `"signedBy": "did:web:notes.example"`와 `"trust": "verified"`가 나옵니다.
- 두 번째 announce는 `gateway error -32003: No card accepted {… "reasons":["bad_signature"]}`로 거부됩니다. 내용이 한 글자라도 바뀌면 서명이 깨집니다.
- 게이트웨이를 `--require-signed`로 띄우면 서명이 없는 카드(`--notes`)도 거부됩니다.

## 8. 앱 증명

앱 증명은 "이 키가 진짜 앱의 진짜 기기 안에 있다"는 플랫폼의 보증입니다(Android Key Attestation, Apple App Attest, Play Integrity). 1단계의 게이트웨이는 `optional`이라서 증명이 없는 명령줄 기기도 받았습니다. `required`면 받지 않습니다.

터미널 B에서 같은 노드에 엄격한 허브와 포트를 하나 더 띄웁니다.

```elixir
{:ok, _} = Uapg.Mobile.Hub.start_link(name: StrictHub, attestation: [mode: :required])
{:ok, _} = Bandit.start_link(plug: {Uapg.Mobile.Plug, hub: StrictHub}, port: 4041)
{:ok, code3} = Uapg.Mobile.Hub.create_pairing(StrictHub)
```

터미널 C에서 페어링을 시도합니다.

```sh
$HO/uapg --state $HO/strict.json pair http://127.0.0.1:4041/uapg/mobile/rpc <code3>
```

확인: `gateway error -32008: Attestation required or failed: missing`. 증명을 보냈는데 검증에 실패하면 `missing` 대신 이유(`untrusted_root` 등)가 나옵니다.

에뮬레이터와 실기기에서 나오는 결과는 10단계에서 봅니다.

## 9. 정리 (명령줄 기기)

```sh
$UAPG bye
```

확인: `unpaired`가 찍히고, 터미널 B에서 `Uapg.Mobile.Hub.devices(DevHub)`가 `[]`입니다.

## 10. Android 에뮬레이터

1단계의 게이트웨이를 그대로 씁니다. 1단계에서 받은 코드는 2단계에서 썼으니 새 코드를 만듭니다.

```elixir
{:ok, code} = Uapg.Mobile.Hub.create_pairing(DevHub)
```

에뮬레이터를 켜고(Android Studio의 Device Manager, 또는 `emulator -avd <이름>`) 앱을 실행합니다.

```sh
cd examples/mobile/notes_app
flutter devices                  # emulator-5554 같은 ID 확인
flutter run -d emulator-5554
```

앱 화면에서 다음 순서로 합니다.

1. **Gateway endpoint**가 `http://10.0.2.2:4040/uapg/mobile/rpc`인지 확인합니다(기본값). 에뮬레이터 안에서 `10.0.2.2`는 호스트 컴퓨터입니다. 실기기라면 노트북의 LAN IP로 바꿉니다.
2. **Pairing code**에 코드를 넣고 **Pair**를 누릅니다.
   - 확인: Log에 `paired dev_… (ES256); attestation: {reason: untrusted_root, status: failed}`가 나옵니다(에뮬레이터 기준). Android에서 기기 키는 Keystore의 P-256 키이고, 그 키의 증명서 체인이 페어링에 같이 갑니다.
3. 아래 에이전트 목록에서 `llm-os`를 고르고, **Message**에 `hi`를 넣은 뒤 보내기를 누릅니다.
   - 확인: Log에 `you → llm-os: hi` 다음 `llm-os: hello phone (model=default, 1 msgs)`가 나옵니다. 답은 한 줄이 단어 단위로 자라며 채워집니다(스트리밍). 대역은 0.25초 만에 끝나서 눈으로 보기 어렵습니다. 대역을 `--delay 0.5`로 띄우면 잘 보입니다.
4. 터미널 B에서 게이트웨이가 노트를 만들게 합니다.

   ```elixir
   [d] = Uapg.Mobile.Hub.devices(DevHub)
   d.attestation
   {:ok, t} = Uapg.Mobile.Hub.invoke(DevHub, d.device_id, "android:dev.baryonlabs.uapg_notes#createNote", %{"title" => "우유 사기"})
   ```

   - 앱에 **Allow?** 대화상자가 뜹니다. **Allow**를 누릅니다.
   - 확인: `Notes (1)`이 되고, `Uapg.Mobile.Hub.receipt(DevHub, t.id)`가 `"decision" => "approved"`입니다.
   - 확인: 에뮬레이터에서 `d.attestation`은 `status: :failed, reason: :untrusted_root`입니다. 에뮬레이터의 Keystore는 소프트웨어로 증명하고, 그 루트는 Google 루트가 아니기 때문입니다. 실기기에서는 `:verified`가 나와야 합니다. 에뮬레이터 루트를 믿으려면 게이트웨이를 `--android-root ROOT.pem`으로 띄웁니다.
5. **Rotate key**를 누릅니다.
   - 확인: `rotated key (ES256); attestation: …`가 나옵니다. 그 뒤 보내는 메시지도 그대로 됩니다(새 키로 서명).
6. **Unpair**를 누릅니다.
   - 확인: `Hub.devices(DevHub)`에서 기기가 사라집니다.

자동으로 확인하려면 게이트웨이를 끄고 저장소 루트에서 `DEVICE=emulator-5554 examples/mobile/device_e2e.sh`를 실행합니다. 이 스크립트가 위의 2–6을 모두 합니다.

## 11. iOS 시뮬레이터 (macOS)

```sh
open -a Simulator               # 또는 xcrun simctl boot "iPhone 17"
cd examples/mobile/notes_app
flutter run -d "iPhone 17"      # flutter devices에 나온 이름
```

앱에서는 10단계와 같은 순서로 합니다. 차이는 다음과 같습니다.

- **Gateway endpoint**는 `http://127.0.0.1:4040/uapg/mobile/rpc`입니다(iOS에서의 기본값). 시뮬레이터는 호스트의 루프백을 그대로 씁니다.
- iOS의 기기 키는 앱이 만든 소프트웨어 Ed25519 키입니다. Log에 `paired dev_… (EdDSA); attestation: null`이 나옵니다.
- App Attest는 시뮬레이터에서 쓸 수 없습니다. 그래서 증명 없이 페어링하고, 게이트웨이의 `d.attestation`은 `nil`입니다. `optional`이라 페어링은 되지만, `required` 게이트웨이에는 실기기라야 붙습니다.
- iOS 앱은 자기를 `ios:<TeamID>.<bundle id>`로 알립니다. 이 예제는 `ios:ABCDE12345.dev.baryonlabs.uapgNotes`이고, TeamID는 자리표시자입니다. 그래서 invoke할 때 참조가 다릅니다.

  ```elixir
  {:ok, t} = Uapg.Mobile.Hub.invoke(DevHub, d.device_id, "ios:ABCDE12345.dev.baryonlabs.uapgNotes#createNote", %{"title" => "우유 사기"})
  ```

자동으로 확인하려면 게이트웨이를 끄고 저장소 루트에서 이렇게 실행합니다.

```sh
DEVICE="iPhone 17" ENDPOINT=http://127.0.0.1:4041/uapg/mobile/rpc examples/mobile/device_e2e.sh
```

## 12. 정리

- 터미널 A와 B에서 `Ctrl-C`를 두 번 누릅니다.
- `rm -rf /tmp/uapg-hands-on`으로 실습 디렉터리를 지웁니다.

## 막혔을 때

| 증상 | 원인과 해결 |
|---|---|
| `flutter run`/`flutter build ios --simulator`가 `lipo … -verify_arch arm64 x86_64` 다음에 exit 255로 실패 | 일부 macOS의 `lipo`는 아키텍처를 둘 이상 받지 않습니다. 예제는 `ios/Flutter/Debug.xcconfig`에서 시뮬레이터 빌드를 `arm64`만으로 제한합니다. **Intel Mac**에서는 그 `ARCHS[sdk=iphonesimulator*]` 줄을 지우세요. |
| Android 앱에서 페어링이 `Connection refused` | 게이트웨이를 `--host 0.0.0.0` 없이 띄웠거나, endpoint를 `127.0.0.1`로 넣었습니다(에뮬레이터는 `10.0.2.2`). 실기기는 노트북의 LAN IP를 넣고, 방화벽에서 4040을 엽니다. |
| `-32001 unauthorized` | 토큰이나 키가 바뀌었습니다(6단계 이후의 옛 상태 파일 등). 아니면 기기와 게이트웨이의 시계가 60초 넘게 어긋났습니다. `status`로 상태 파일이 가리키는 기기를 확인하세요. |
| `pair`가 `gateway error -32002: Pairing code invalid, used or expired` | 코드는 한 번만, 10분 안에 쓸 수 있습니다. 틀린 코드를 여러 번 넣으면 잠시 `Too many pairing attempts`가 납니다. iex에서 `Hub.create_pairing(DevHub)`로 새로 만드세요. |
| 서명된 카드가 `trust: "unverified"` | 게이트웨이를 `--sites`와 함께 띄우지 않았거나, `sign_card.exs`의 `--sites`와 다른 디렉터리를 줬습니다. |
| zsh에서 `$UAPG …`가 `no such file or directory: dart run bin/uapg.dart …` | zsh는 따옴표 없는 변수를 단어로 나누지 않습니다. `bash`에서 하거나, zsh라면 `${=UAPG}`라고 씁니다. |
| `stream`이 끝에 한꺼번에 찍힘 | 0.4.0까지의 게이트웨이(`:httpc`)는 chunked 응답의 첫 조각을 다음 조각이 올 때까지 붙잡았습니다. 조각이 하나뿐이면 끝에 가서야 나갑니다. 0.4.1에서 고쳤습니다. CHANGELOG를 참고하세요. |

## 이 문서를 확인한 기록

v0.4.1 PR을 만들면서 이 문서를 처음부터 따라 했습니다(macOS 26.7.3, Apple M4 Pro). 그때 막힌 곳은 고쳤습니다.

- 1단계 `iex -S mix run …`에서 게이트웨이가 뜨자마자 HTTP 리스너가 사라졌습니다. 스크립트 프로세스가 끝나면 거기에 링크된 Bandit도 같이 내려갔기 때문입니다. `dev_gateway.exs`가 허브와 리스너의 링크를 끊도록 고쳤습니다.
- 대역의 예전 포트 18080은 흔히 쓰이는 포트라서 이 Mac에서는 이미 다른 서비스가 잡고 있었습니다. 18095로 바꿨고, 대역이 뜨면 주소를 찍게 했습니다.
- 명령줄 기기가 명령을 마친 뒤에도 15초 동안 끝나지 않았습니다. HTTP keep-alive 때문이었고, 바로 끝나게 고쳤습니다. 상태 파일을 쓸 수 없는 경로면 페어링 코드를 쓰기 *전에* 실패하게도 했습니다. 예전에는 코드만 소모되고 저장에 실패했습니다.
- 8단계의 `Bandit.start_link`에 `Plug.init/1`을 이미 거친 옵션을 넘기면 실패했습니다. Bandit이 `init/1`을 직접 부르기 때문입니다. 문서를 고쳤습니다.
- iOS 앱의 카드 참조가 `ios:…`인데 `device_e2e.sh`(`dev_gateway.exs --e2e`)는 Android 참조만 기다렸습니다. 둘 다 받게 고쳤습니다. 통합 테스트도 작은 화면에서 키보드가 로그를 가리는 문제를 고쳤습니다.

| 단계 | 확인 방법 | 결과 |
|---|---|---|
| 1–9 | 터미널 세 개로 손으로 따라 함 | 문서대로 됨 |
| 1–9 | `examples/mobile/hands_on/run.sh` (CI의 mobile-bridge 작업) | 통과 |
| 10 | Android 에뮬레이터(API 33, google_apis arm64)에서 `flutter run` 후 손으로 함. 페어링, 대화, invoke와 Allow, 키 교체 뒤 대화, Unpair | 문서대로 됨. 증명은 `untrusted_root`(소프트웨어 키) |
| 10 | `DEVICE=emulator-5820 examples/mobile/device_e2e.sh` | 통과 |
| 11 | iOS 26.3 시뮬레이터(iPhone 17)에서 `flutter run`으로 앱이 뜨는 것까지 손으로 확인. 화면 조작은 같은 동작을 하는 통합 테스트(`device_e2e.sh`)로 확인 | 통과. 증명 없음(`attestation: none sent`) |

