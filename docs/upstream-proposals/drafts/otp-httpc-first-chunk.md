# Erlang/OTP: `httpc` stream mode holds the first chunk that arrives with the headers

- **올릴 곳**: https://github.com/erlang/otp/issues/new/choose → "Bug report" 템플릿
- **규칙**: 버그는 GitHub 이슈로 받습니다(보안 문제만 별도 경로, 이것은 해당 없음). 코드는 Apache-2.0이고 CLA는 없습니다. PR을 낸다면 `maint` 브랜치 기준이고 테스트가 필요합니다(`CONTRIBUTING.md`). 이 초안은 이슈만 다룹니다.
- **중복 확인(2026-12-21)**: "httpc stream chunked", "httpc chunk delayed", "httpc stream first chunk"로 검색했을 때 같은 보고는 없었습니다. 관련된 것은 [#11357](https://github.com/erlang/otp/issues/11357)(streamed 응답의 status 노출)과 [#12466](https://github.com/erlang/otp/pull/12466)(close-delimited 본문)뿐입니다. 올리기 직전에 다시 찾을 것.
- **근거(우리 공개 저장소)**:
  - 재현 스크립트: https://github.com/baryonlabs/union-agent-protocol/blob/fix/httpc-chunk-lag-wording/bench/httpc_chunk_lag.escript
  - 수치: https://github.com/baryonlabs/union-agent-protocol/blob/fix/httpc-chunk-lag-wording/docs/mobile/measurements.md (§1.1)
  - 우회한 코드: `lib/uapg/http.ex`의 `stream_post/6`, v0.4.1 커밋 [256a88a](https://github.com/baryonlabs/union-agent-protocol/commit/256a88a)
  - 머지 뒤 위 브랜치 링크는 커밋 해시 링크로 바꿀 것.

## 한국어 요약

`httpc:request/4`를 `[{sync,false},{stream,self}]`로 부르고 서버가 chunked로 답할 때의 버그입니다. 응답 헤더와 첫 조각이 한 번의 TCP 읽기로 들어오면 `stream_start`는 바로 오지만, 첫 조각은 두 번째 조각이 올 때까지 붙잡혀 있다가 함께 옵니다. 그 뒤 조각은 제때 옵니다. 두 번째 조각 전에 서버가 연결을 닫으면 `{error, socket_closed_remotely}`만 오고 첫 조각은 사라집니다. 헤더를 첫 이벤트와 함께 flush하는 SSE 서버(LLM 서버 다수)에서 첫 토큰이 한 간격 늦어집니다. OTP만 쓰는 escript로 세 번 중 세 번 재현했습니다. 원인으로 보이는 코드 경로를 적었지만, 추정이라고 표시했습니다.

---

## Body (English, for the Bug report template)

**Describe the bug**

With `httpc:request/4` in asynchronous stream mode (`[{sync, false}, {stream, self}]`), a chunked response body is not delivered as it arrives when the first chunk comes in the same TCP read as the response headers. `stream_start` is delivered at once, but the first chunk is held until the second chunk arrives; then both are delivered in one `stream` message. Later chunks are delivered on time.

If the server closes the connection before sending a second chunk, the client receives `{error, socket_closed_remotely}` and the first chunk, which had been fully received, is never delivered.

When the headers and the first chunk arrive in separate reads, the first chunk is not held.

This matters for Server-Sent Events from servers that flush the headers together with the first event, which many LLM inference servers do: the first token reaches the application one event interval late, and a one-event reply only arrives with the end of the stream.

**To Reproduce**

A self-contained escript (no network access; a local `gen_tcp` server writes the headers and the first chunk in one `gen_tcp:send/2`, then four more chunks 1 s apart):

```erlang
#!/usr/bin/env escript
-mode(compile).

main(Args) ->
    {Delay, Drop} = case Args of
                        [D, "drop"] -> {list_to_integer(D), true};
                        [D] -> {list_to_integer(D), false};
                        _ -> {1000, false}
                    end,
    {ok, _} = application:ensure_all_started(inets),
    {ok, L} = gen_tcp:listen(0, [binary, {active, false}, {reuseaddr, true}]),
    {ok, Port} = inet:port(L),
    T0 = erlang:monotonic_time(millisecond),
    Self = self(),
    spawn_link(fun() -> serve(L, Delay, Drop, T0, Self) end),
    Url = "http://127.0.0.1:" ++ integer_to_list(Port) ++ "/",
    {ok, Ref} = httpc:request(get, {Url, []}, [], [{sync, false}, {stream, self}]),
    loop(Ref, T0).

serve(L, Delay, Drop, T0, Parent) ->
    {ok, S} = gen_tcp:accept(L),
    {ok, _Request} = gen_tcp:recv(S, 0),
    Head = <<"HTTP/1.1 200 OK\r\ncontent-type: text/plain\r\n"
             "transfer-encoding: chunked\r\n\r\n">>,
    lists:foreach(
      fun(N) ->
              Data = <<"chunk ", (integer_to_binary(N))/binary, "\n">>,
              Chunk = [integer_to_list(byte_size(Data), 16), "\r\n", Data, "\r\n"],
              ok = gen_tcp:send(S, case N of 1 -> [Head, Chunk]; _ -> Chunk end),
              Parent ! {sent, N, ms(T0)},
              timer:sleep(Delay)
      end, lists:seq(1, case Drop of true -> 1; false -> 5 end)),
    case Drop of
        true -> ok = gen_tcp:close(S), Parent ! {sent, closed, ms(T0)};
        false -> ok = gen_tcp:send(S, <<"0\r\n\r\n">>), Parent ! {sent, last, ms(T0)}
    end,
    timer:sleep(500),
    gen_tcp:close(S).

loop(Ref, T0) ->
    receive
        {sent, N, At} -> io:format("~6b ms  server sent  ~p~n", [At, N]), loop(Ref, T0);
        {http, {Ref, stream_start, _}} -> io:format("~6b ms  client got   stream_start~n", [ms(T0)]), loop(Ref, T0);
        {http, {Ref, stream, Bin}} -> io:format("~6b ms  client got   ~p~n", [ms(T0), Bin]), loop(Ref, T0);
        {http, {Ref, stream_end, _}} -> io:format("~6b ms  client got   stream_end~n", [ms(T0)]);
        {http, {Ref, Other}} -> io:format("~6b ms  client got   ~p~n", [ms(T0), Other])
    after 30000 -> io:format("timeout~n")
    end.

ms(T0) -> erlang:monotonic_time(millisecond) - T0.
```

Run `escript repro.escript` and `escript repro.escript 1000 drop`.

Output (the first chunk is held; in the `drop` case it is lost):

```
$ escript repro.escript
    88 ms  server sent  1
    96 ms  client got   stream_start
  1094 ms  server sent  2
  1095 ms  client got   <<"chunk 1\nchunk 2\n">>
  2095 ms  server sent  3
  2105 ms  client got   <<"chunk 3\n">>
  3097 ms  server sent  4
  3100 ms  client got   <<"chunk 4\n">>
  4098 ms  server sent  5
  4098 ms  client got   <<"chunk 5\n">>
  5099 ms  server sent  last
  5126 ms  client got   <<>>
  5128 ms  client got   stream_end

$ escript repro.escript 1000 drop
   249 ms  server sent  1
   258 ms  client got   stream_start
  1262 ms  server sent  closed
  1266 ms  client got   {error,socket_closed_remotely}
```

Reproduced in 3 of 3 runs. Against a chunked SSE server sending one event per second, `curl -N` showed the first event at 0 ms; `httpc` delivered it about 1 s later, merged with the second event, and the remaining events on time.

**Expected behavior**

Each chunk is delivered as a `stream` message soon after it is fully received: `chunk 1` at about the time the server sent it, not one interval later. In the `drop` case, `chunk 1` is delivered before the error.

**Affected versions**

OTP 28 (erts-16.0.3), inets 9.4, on macOS (Apple silicon). Other versions not tested.

**Additional context**

Possible cause (from reading the source, not verified with a fix): in `httpc_handler.erl`, the body bytes that arrive with the headers go through `handle_http_body/2`. For a chunked body it calls `http_chunk:decode/3`; when that returns `{Module, Function, Args}` (the body is not complete), the handler stores the continuation and waits for more socket data, without streaming the chunks already decoded. They are only passed on in `handle_info` when the next data arrives (the path that takes decoded chunks out of the continuation's accumulated body). A fix might stream the decoded part right after the initial decode, as the later path does.

We worked around this by using a small HTTP/1.1 client over `gen_tcp`/`ssl` for streaming requests.
