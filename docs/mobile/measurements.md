# v0.4.1 실습·테스트·실측에서 나온 것

v0.4.0을 기준으로 다음 세 가지를 하면서 찾은 문제와 제안을 모았습니다.

- 실습 문서([docs/hands-on](../hands-on/README.md))를 처음부터 따라 했습니다.
- 실패 경로 테스트를 보강했습니다.
- 실측([bench](../../bench/README.md))을 했습니다.

숫자는 모두 `bench/results/*.json`에 있는 실측값입니다. *추정*이라고 쓴 것은 그 실측에서 계산한 것입니다.

## 1. 0.4.1에서 고친 것

| 무엇이 | 어떻게 찾았나 | 고친 곳 |
|---|---|---|
| **스트리밍의 첫 조각이 늦게 나감.** `:httpc`의 stream 모드는 응답 헤더와 같은 읽기에 들어온 첫 chunked 조각을 다음 조각이 올 때까지 붙잡았다가 함께 넘깁니다. 그 뒤 조각은 제때 넘깁니다. 다음 조각 전에 연결이 끊기면 붙잡은 조각을 잃습니다. 그래서 vLLM·llm-os처럼 chunked SSE를 보내는 서버 앞에서 첫 `mobile/agent.delta`가 늦었고, 조각이 하나뿐인 짧은 응답은 끝에 가서야 나갔습니다. (처음에는 "끝까지 모았다가 넘김"으로 적었으나 틀렸습니다. 아래 §1.1에서 다시 쟀습니다.) 예전 stub은 HTTP/1.0으로 응답해서 연결을 닫는 것으로 본문 끝을 알렸고, chunked를 쓰지 않았습니다. 그래서 e2e에서 드러나지 않았습니다. | 실패 경로 테스트(400 ms 간격 upstream)에서 첫 delta와 결과의 간격이 0이었습니다. | `Uapg.HTTP.stream_post/6`를 `:gen_tcp`/`:ssl` 위의 작은 HTTP/1.1 클라이언트로 바꿨습니다(chunked, content-length, close 지원, 접기 함수에서 중단 가능). `llm_stub.py`도 chunked로 보내게 했습니다. |
| **기기가 스트림 도중에 끊으면 요청 프로세스가 `MatchError`로 죽음.** 에이전트도 계속 돌았습니다. | 실패 경로 테스트 | emit이 `{:error, _}`를 돌려주면 에이전트가 멈춥니다(`Uapg.Mobile.Agent` 계약에 명시). 마지막 청크의 실패는 무시합니다. |
| **upstream이 `[DONE]` 없이 끝나도 정상 응답으로 처리함.** | 실패 경로 테스트 | `[DONE]`이나 `finish_reason`이 없으면 `-32006`으로 끝냅니다. 명세 §6.5에 한 문장을 더했습니다. |
| **announce의 `reasons`가 Elixir 값의 inspect 문자열이었음.** 예를 들어 `":not_attested"`, `"{:bad_signature, :bad_signature}"`였습니다. | 실습 7단계 | `"bad_signature"`, `"not_attested"`처럼 짧은 문자열로 바꿨습니다. 명세 §6.2에 형식을 적었습니다. |
| `iex -S mix run dev_gateway.exs`로 띄우면 HTTP 리스너가 바로 사라짐 | 실습 1단계 | 허브와 Bandit의 링크를 끊었습니다. |
| 명령줄 기기가 명령을 마치고도 15초 뒤에야 끝남(keep-alive). 상태 파일을 못 쓰는 경로면 페어링 코드만 소모함. | 실습 2단계 | 바로 끝나게 했고, 상태 파일을 쓸 수 있는지 먼저 확인합니다. |
| `device_e2e.sh`가 iOS 앱의 카드(`ios:…`)를 기다리지 않음. 통합 테스트가 작은 화면에서 키보드에 가려 실패함. | 실습 11단계(iOS 시뮬레이터) | 두 참조를 다 받게 했고, 테스트에서 키보드를 닫고 버튼을 화면 안으로 스크롤합니다. 통합 테스트에 에이전트 대화(스트리밍)도 넣었습니다. |
| 실습용 stub 포트 18080이 흔히 쓰이는 포트라서 충돌함 | 실습 1단계 | 문서는 18095를 쓰고, stub이 뜨면 주소를 출력합니다. |

### 1.1 `:httpc`가 chunked 조각을 넘기는 때 (2026-12-21 재측정)

v0.4.1 CHANGELOG와 위 표의 처음 설명("`:httpc`가 chunked 본문을 끝까지 모았다가 넘김")은 틀렸습니다. 다시 잰 결과입니다. 환경은 macOS, OTP 28(erts-16.0.3), inets 9.4입니다.

**`llm_stub.py`(HTTP/1.1 chunked SSE, 조각 사이 1.0 s).** 같은 요청을 curl `-N`과 `:httpc.request(..., sync: false, stream: :self)`로 보냈습니다. `:httpc` 쪽 시각은 연결 전부터 쟀습니다(`stream_start`가 209 ms). 그래서 curl보다 약 210 ms 뒤로 밀려 있습니다.

| 조각 | curl 도착 | `:httpc` 도착 |
|---|---|---|
| 1 | 0 ms | 1210 ms (조각 2와 한 메시지, 110 B) |
| 2 | 995 ms | 1210 ms |
| 3 | 2004 ms | 2217 ms |
| 4 | 3012 ms | 3235 ms |
| 5 | 4013 ms | 4244 ms |
| `[DONE]` | 5022 ms | 5249 ms (`stream_end`와 함께) |

첫 조각만 약 1초(조각 간격만큼) 늦고, 나머지는 210 ms 차이 그대로입니다.

**최소 재현: [`bench/httpc_chunk_lag.escript`](../../bench/httpc_chunk_lag.escript).** OTP만 씁니다. 로컬 `gen_tcp` 서버가 헤더와 첫 조각을 한 번에 쓰고, 이어서 1초 간격으로 조각 4개를 더 씁니다.

```
$ escript bench/httpc_chunk_lag.escript
    88 ms  server sent  1
    96 ms  client got   stream_start
  1094 ms  server sent  2
  1095 ms  client got   <<"chunk 1\nchunk 2\n">>
  2095 ms  server sent  3
  2105 ms  client got   <<"chunk 3\n">>
  ...
$ escript bench/httpc_chunk_lag.escript 1000 drop
   249 ms  server sent  1
   258 ms  client got   stream_start
  1262 ms  server sent  closed
  1266 ms  client got   {error,socket_closed_remotely}
```

- 세 번 돌려 세 번 같았습니다.
- 헤더와 첫 조각이 다른 읽기로 들어오면 붙잡히지 않았습니다. 그래서 서버가 헤더를 첫 이벤트와 함께 내보내는지에 따라 다릅니다.
- 원인은 inets `httpc_handler.erl`로 보입니다(추정). 헤더를 처리한 뒤 같은 읽기에 남은 본문은 `handle_http_body/2`에서 `http_chunk:decode`를 거칩니다. 디코드가 끝나지 않으면 이미 풀린 조각을 넘기지 않고 다음 소켓 데이터를 기다립니다. 이미 풀린 조각은 다음 데이터가 왔을 때 `do_handle_info`에서 넘어갑니다.

게이트웨이를 `:gen_tcp`/`:ssl` 클라이언트로 바꾼 결정은 그대로 유효합니다. 첫 토큰 지연과 끊김 때의 손실은 여전히 고칠 이유입니다. 업스트림 보고 초안은 [drafts/otp-httpc-first-chunk.md](../upstream-proposals/drafts/otp-httpc-first-chunk.md)에 있습니다(게시하지 않음).

## 2. 실측을 보고 하는 제안 (구현하지 않음)

### 2.1 서명된 카드 검증: `did.json`·`assetlinks.json` 캐시

| | 서명 검증만 (did.json 미리 줌) | announce 전체 (가져오기 포함) |
|---|---|---|
| 호스트 | 72 µs | 0.65 ms |
| llm-os 게스트 (TCG) | 1.1 ms | 15 ms |

announce 시간은 대부분 사이트 파일을 HTTP로 가져오는 데 씁니다. 그런데 이 측정은 같은 기계 안의 로컬 HTTP에서 잰 것입니다. 실제 `https://<domain>`이라면 TLS와 인터넷 왕복이 더해져 수십–수백 ms가 될 것입니다(*추정*). 같은 앱의 기기가 여럿이면 같은 파일을 매번 다시 가져옵니다.

- **구현 제안**: 도메인별 `did.json`과 `assetlinks.json`/AASA를 `Cache-Control`(없으면 짧은 기본값, 예: 5분)만큼 캐시합니다. 가져오기에 실패하면 캐시의 마지막 값을 짧게 더 씁니다. 키 교체에 대비해, 서명 검증이 `kid`를 못 찾으면 캐시를 무시하고 한 번 더 가져옵니다.
- **명세 제안(§3.2, §4.3)**: "게이트웨이는 이 문서들을 HTTP 캐시 규칙에 따라 캐시해도 된다(MAY). 서명 키를 못 찾으면 다시 가져와야 한다(SHOULD)."

### 2.2 동시 세션의 메모리와 파일 기술자

- 롱폴을 하나 잡은 기기마다 BEAM 메모리가 14–24 KB(호스트), 15–26 KB(게스트) 늘었고, 프로세스는 1–1.7개 늘었습니다.
- 기기 1만 대가 동시에 롱폴을 잡으면 BEAM 메모리는 약 150–250 MB가 더 듭니다(*추정*, 선형 외삽). 실제로 잰 것은 호스트 2000대, 게스트 500대까지입니다.
- 이 범위에서 먼저 걸리는 것은 메모리보다 OS의 파일 기술자 한도입니다. 셸에 따라 기본 `ulimit -n`이 256처럼 낮을 수 있습니다.
- **문서 제안**: 운영 문서에 "기기 수 + 여유분만큼 `ulimit -n`을 올린다"를 적습니다. `bench/run.sh`는 8192로 올립니다.
- **구현 제안(선택)**: 허브 옵션에 동시 롱폴 상한을 둡니다. 넘으면 롱폴 대신 즉시 빈 응답을 주고, 기기가 `retryAfterMs`만큼 쉬게 합니다.

### 2.3 서명·검증 비용

- 요청 proof 검증은 호스트에서 48 µs(EdDSA·ES256 비슷)입니다. 코어 하나가 검증만 한다면 초당 약 2만 건입니다(*추정*). 페어링(0.12 ms)과 `agent.send`(0.23 ms) 왕복도 작습니다. 지금은 고칠 것이 없습니다.
- OTP에서 ES256 서명(21 µs)이 EdDSA 서명(40 µs)보다 빨랐습니다. receipt는 기기가 서명하므로 게이트웨이 부하와는 상관이 없습니다.

### 2.4 스트리밍

- 게이트웨이를 거친 SSE 처리량은 호스트에서 초당 약 20만 조각(직접 에이전트), 약 13만 조각(OpenAICompat 경유)입니다.
- LLM의 토큰 속도(초당 수십–수백)보다 훨씬 커서 병목이 아닙니다.
- 첫 delta 지연은 0.41 ms(직접), 0.75 ms(OpenAICompat 경유)입니다.

### 2.5 llm-os(Asterinas)에 알릴 것 (외부에 게시하지 않음)

QEMU TCG(q35, 2 vCPU, 3072 MB, llm-os 215f2c2)에서 게이트웨이를 돌리다가 다음을 봤습니다. 자세한 내용은 [bench/README.md](../../bench/README.md#게스트에서-본-문제-llm-os-쪽-원인-미확정)에 있습니다.

1. `0.0.0.0`에 bind한 서버에 게스트 안에서 `127.0.0.1`로 접속하면 거부됩니다(게스트 IP로는 됨).
2. 부하 뒤에 `bigtcp: failed to send a network packet: Busy`가 나고 TCP가 멈춥니다(4번 부팅 중 2번).
3. 클라이언트가 닫은 연결이 게스트 BEAM에서 닫히지 않는 것으로 보입니다(포트 수가 줄지 않음).

재현 순서와 스크립트는 `bench/llmos/`에 있습니다. llm-os 쪽 이슈로 올릴지는 주인이 정합니다.

## 3. 아직 못 잰 것

- **KVM 위의 llm-os.** 빌드 호스트의 메모리가 부족해서 공유 서비스를 지키려고 띄우지 않았습니다. TCG 수치만 있습니다.
- **llm-os 게스트 안의 OpenAICompat 스트리밍.**
- **실제 휴대폰과 무선 네트워크의 왕복.** 에뮬레이터와 시뮬레이터에서는 기능만 확인했고, 시간은 재지 않았습니다.
- **TLS 뒤의 수치.** 벤치는 평문 HTTP입니다.
