#!/usr/bin/env escript
%% httpc stream mode and chunked bodies: when does each chunk arrive?
%%
%%   escript bench/httpc_chunk_lag.escript [DelayMs [drop]]   (default 1000)
%%
%% A local gen_tcp server answers one request with a chunked body: five
%% chunks, DelayMs apart, then the terminating zero-length chunk. A client
%% using httpc:request/4 with [{sync, false}, {stream, self}] prints when
%% each stream message arrives, next to when the server sent the chunk it
%% carries. Self-contained: OTP only, no network access.
%%
%% The first chunk is written together with the response headers (one
%% gen_tcp:send), as servers that flush headers with the first event do.
%%
%% Observed (OTP 28, inets 9.4): stream_start arrives at once, but the first
%% chunk is held until the second chunk arrives (DelayMs later); the chunks
%% after it arrive on time. When the headers and the first chunk arrive in
%% separate reads, the first chunk is not held. With `drop` the server sends
%% only the first chunk and then closes the connection: the client gets
%% {error, socket_closed_remotely} and never sees the first chunk. See
%% docs/mobile/measurements.md.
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
    loop(Ref, T0),
    io:format("OTP ~s, inets ~s~n",
              [erlang:system_info(otp_release), vsn(inets)]).

serve(L, Delay, Drop, T0, Parent) ->
    {ok, S} = gen_tcp:accept(L),
    {ok, _Request} = gen_tcp:recv(S, 0),
    Head = <<"HTTP/1.1 200 OK\r\ncontent-type: text/plain\r\n"
             "transfer-encoding: chunked\r\n\r\n">>,
    lists:foreach(
      fun(N) ->
              Data = <<"chunk ", (integer_to_binary(N))/binary, "\n">>,
              Chunk = [integer_to_list(byte_size(Data), 16), "\r\n", Data, "\r\n"],
              %% The first chunk goes out in the same write as the headers,
              %% as a server that flushes headers with the first event does.
              ok = gen_tcp:send(S, case N of 1 -> [Head, Chunk]; _ -> Chunk end),
              Parent ! {sent, N, ms(T0)},
              timer:sleep(Delay)
      end, lists:seq(1, case Drop of true -> 1; false -> 5 end)),
    case Drop of
        true ->
            ok = gen_tcp:close(S),
            Parent ! {sent, closed, ms(T0)};
        false ->
            ok = gen_tcp:send(S, <<"0\r\n\r\n">>),
            Parent ! {sent, last, ms(T0)}
    end,
    timer:sleep(500),
    gen_tcp:close(S).

loop(Ref, T0) ->
    receive
        {sent, N, At} ->
            io:format("~6b ms  server sent  ~p~n", [At, N]),
            loop(Ref, T0);
        {http, {Ref, stream_start, _Headers}} ->
            io:format("~6b ms  client got   stream_start~n", [ms(T0)]),
            loop(Ref, T0);
        {http, {Ref, stream, Bin}} ->
            io:format("~6b ms  client got   ~p~n", [ms(T0), Bin]),
            loop(Ref, T0);
        {http, {Ref, stream_end, _Headers}} ->
            io:format("~6b ms  client got   stream_end~n", [ms(T0)]);
        {http, {Ref, Other}} ->
            io:format("~6b ms  client got   ~p~n", [ms(T0), Other])
    after 30000 ->
            io:format("timeout~n")
    end.

ms(T0) -> erlang:monotonic_time(millisecond) - T0.

vsn(App) ->
    {ok, V} = application:get_key(App, vsn),
    V.
