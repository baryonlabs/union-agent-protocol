defmodule Uapg.Mobile.FailurePathsTest do
  @moduledoc """
  Failure paths over real HTTP (v0.4.1): proofs that are expired, reused,
  badly signed or made for another request; receipts that do not match; the
  key a device had before rotation; and streams cut off at either end.
  """
  use ExUnit.Case, async: true

  alias Uapg.HTTP
  alias Uapg.Mobile
  alias Uapg.Mobile.{Hub, Proof}
  alias Uapg.Test.Bridge
  import Uapg.Test.MobileFixtures

  defmodule Slow do
    # Streams up to 200 pieces, 10 ms apart, and tells the test when it
    # stops and why.
    @behaviour Uapg.Mobile.Agent
    @impl true
    def send_message(_m, _c, _o), do: {:ok, Uapg.Mobile.Agent.text_message("x")}

    @impl true
    def stream_message(_m, _c, opts, emit) do
      result =
        Enum.reduce_while(1..200, 0, fn i, _ ->
          Process.sleep(10)

          case emit.("piece #{i} ") do
            :ok -> {:cont, i}
            {:error, why} -> {:halt, {:stopped, i, why}}
          end
        end)

      send(opts[:test], {:slow_agent, result})

      case result do
        {:stopped, _, _} -> {:error, :device_gone}
        _ -> {:ok, Uapg.Mobile.Agent.text_message("all")}
      end
    end
  end

  setup do
    hub = :"fail_hub_#{System.unique_integer([:positive])}"
    start_supervised!({Hub, name: hub})
    upstream = start_upstream()

    agents = %{
      "slow" => {Slow, test: self()},
      "llm-os" => {Mobile.Agent.OpenAICompat, base_url: upstream.url <> "/v1", timeout: 5_000}
    }

    {:ok, server} =
      Bandit.start_link(
        plug: {Mobile.Plug, hub: hub, agents: agents},
        ip: :loopback,
        port: 0,
        startup_log: false
      )

    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
    url = "http://127.0.0.1:#{port}/uapg/mobile/rpc"
    key = Proof.generate(:ed25519)
    {dev, token} = pair(hub, url, key)
    %{hub: hub, url: url, port: port, key: key, dev: dev, token: token, upstream: upstream}
  end

  defp pair(hub, url, key, opts \\ []) do
    {:ok, code} = Hub.create_pairing(hub, opts)
    {_, jwk} = Proof.jwk_of(key)

    %{"result" => %{"deviceId" => dev, "token" => token}} =
      Bridge.rpc(url, "mobile/pair", %{"code" => code, "publicKey" => jwk})

    {dev, token}
  end

  defp unauthorized?(%{"error" => %{"code" => -32001}}), do: true
  defp unauthorized?(_), do: false

  defp poll_body,
    do: JSON.encode!(%{"jsonrpc" => "2.0", "id" => 1, "method" => "mobile/poll", "params" => %{}})

  defp post(url, token, body, proof) do
    headers = [
      {"content-type", "application/json"},
      {"authorization", "Bearer " <> token},
      {"dpop", proof}
    ]

    {:ok, 200, _, resp} = HTTP.post(url, headers, body, timeout: 5_000)
    JSON.decode!(resp)
  end

  describe "request proofs" do
    test "expired, future, reused, badly signed or for another request: -32001", ctx do
      %{url: url, token: t, key: key} = ctx
      body = poll_body()
      now = System.system_time(:second)

      for extra <- [
            %{"iat" => now - 120},
            %{"iat" => now + 120},
            %{"htm" => "GET"},
            %{"htu" => url <> "/other"},
            %{"ath" => Proof.digest("another token")},
            %{"bh" => Proof.digest("another body")},
            %{"jti" => "short"}
          ] do
        assert unauthorized?(post(url, t, body, Bridge.proof(url, t, body, key, extra))),
               "accepted a proof with #{inspect(extra)}"
      end

      # A signature that does not match: flip one character in the middle.
      [h, c, s] = String.split(Bridge.proof(url, t, body, key), ".")
      mid = div(byte_size(s), 2)
      <<pre::binary-size(mid), ch, post::binary>> = s
      flipped = <<pre::binary, if(ch == ?A, do: ?B, else: ?A), post::binary>>
      assert unauthorized?(post(url, t, body, Enum.join([h, c, flipped], ".")))

      # The same proof twice: the second is a replay.
      proof = Bridge.proof(url, t, body, key)
      assert %{"result" => _} = post(url, t, body, proof)
      assert unauthorized?(post(url, t, body, proof))

      # A proof for one body cannot carry another.
      other =
        JSON.encode!(%{"jsonrpc" => "2.0", "id" => 2, "method" => "mobile/bye", "params" => %{}})

      assert unauthorized?(post(url, t, other, Bridge.proof(url, t, body, key)))
      assert [_] = Hub.devices(ctx.hub)
    end
  end

  describe "approval receipts" do
    test "another key, other arguments, too old, or the wrong decision: -32007", ctx do
      %{hub: hub, url: url, token: t, key: key, dev: dev} = ctx
      auth = {t, key}

      %{"result" => %{"accepted" => [_]}} =
        Bridge.rpc(url, "mobile/announce", %{"cards" => [android_card()]}, auth)

      {:ok, task} =
        Hub.invoke(hub, dev, "android:com.example.notes#createNote", %{"title" => "a"})

      %{"result" => %{"invocations" => [inv]}} = Bridge.rpc(url, "mobile/poll", %{}, auth)
      now = System.system_time(:second)

      receipt = fn claims, k ->
        Proof.sign(
          %{"typ" => "uapg-receipt+jwt"},
          Map.merge(
            %{
              "invocationId" => inv["invocationId"],
              "argumentsHash" => inv["argumentsHash"],
              "decision" => "approved",
              "iat" => now
            },
            claims
          ),
          k
        )
      end

      complete = fn r ->
        Bridge.rpc(
          url,
          "mobile/update",
          %{
            "invocationId" => task.id,
            "status" => "completed",
            "result" => %{"noteId" => "n1"},
            "receipt" => r
          },
          auth
        )
      end

      for r <- [
            receipt.(%{}, Proof.generate(:ed25519)),
            receipt.(%{"argumentsHash" => Proof.arguments_hash(%{"title" => "b"})}, key),
            receipt.(%{"invocationId" => "inv_other"}, key),
            receipt.(%{"iat" => now - 11 * 60}, key),
            receipt.(%{"decision" => "declined"}, key)
          ] do
        assert %{"error" => %{"code" => -32007}} = complete.(r)
      end

      assert %{"result" => %{"state" => "completed"}} = complete.(receipt.(%{}, key))
    end
  end

  describe "key rotation" do
    test "after rotating, the old key and the old token are refused, and the rotation cannot be replayed",
         ctx do
      %{url: url, token: t, key: old, dev: dev} = ctx
      new = Proof.generate(:p256)
      {_, new_jwk} = Proof.jwk_of(new)
      {_, old_jwk} = Proof.jwk_of(old)

      key_proof =
        Proof.sign(
          %{"typ" => "uapg-key-rotate+jwt", "jwk" => new_jwk},
          %{
            "deviceId" => dev,
            "jkt" => Proof.thumbprint(old_jwk),
            "iat" => System.system_time(:second)
          },
          new
        )

      params = %{"publicKey" => new_jwk, "keyProof" => key_proof}

      assert %{"result" => %{"token" => t2}} =
               Bridge.rpc(url, "mobile/key.rotate", params, {t, old})

      assert unauthorized?(Bridge.rpc(url, "mobile/poll", %{}, {t2, old}))
      assert unauthorized?(Bridge.rpc(url, "mobile/poll", %{}, {t, new}))
      assert unauthorized?(Bridge.rpc(url, "mobile/poll", %{}, {t, old}))
      assert %{"result" => _} = Bridge.rpc(url, "mobile/poll", %{}, {t2, new})

      # The same rotation again: its jkt names a key the device no longer has.
      assert unauthorized?(Bridge.rpc(url, "mobile/key.rotate", params, {t2, new}))

      # A rotation proof that is too old.
      newer = Proof.generate(:ed25519)
      {_, newer_jwk} = Proof.jwk_of(newer)

      stale =
        Proof.sign(
          %{"typ" => "uapg-key-rotate+jwt", "jwk" => newer_jwk},
          %{
            "deviceId" => dev,
            "jkt" => Proof.thumbprint(new_jwk),
            "iat" => System.system_time(:second) - 300
          },
          newer
        )

      assert Bridge.rpc(
               url,
               "mobile/key.rotate",
               %{"publicKey" => newer_jwk, "keyProof" => stale},
               {t2, new}
             )
             |> unauthorized?()
    end

    test "re-pairing replaces the token; the old one is refused", ctx do
      %{hub: hub, url: url, token: t, key: key, dev: dev} = ctx
      new = Proof.generate(:ed25519)
      assert {^dev, t2} = pair(hub, url, new, device_id: dev)
      assert %{"error" => %{"code" => -32001}} = Bridge.rpc(url, "mobile/poll", %{}, {t, key})
      assert %{"result" => _} = Bridge.rpc(url, "mobile/poll", %{}, {t2, new})
    end
  end

  describe "streams" do
    test "a device that hangs up mid-stream stops the agent; the gateway keeps serving", ctx do
      %{url: url, port: port, token: t, key: key} = ctx
      body = stream_body("slow")

      {:ok, sock} = :gen_tcp.connect(~c"127.0.0.1", port, [:binary, active: false])

      :ok =
        :gen_tcp.send(sock, [
          "POST /uapg/mobile/rpc HTTP/1.1\r\nhost: 127.0.0.1:#{port}\r\n",
          "content-type: application/json\r\naccept: text/event-stream\r\n",
          "authorization: Bearer #{t}\r\ndpop: #{Bridge.proof(url, t, body, key)}\r\n",
          "content-length: #{byte_size(body)}\r\n\r\n",
          body
        ])

      assert read_until(sock, "mobile/agent.delta") =~ "piece 1"
      :ok = :gen_tcp.close(sock)

      assert_receive {:slow_agent, {:stopped, n, _why}}, 3_000
      assert n < 200

      assert %{"result" => %{"agents" => [_, _]}} =
               Bridge.rpc(url, "mobile/agent.list", %{}, {t, key})
    end

    test "an upstream that drops or ends early gives deltas, then error -32006", ctx do
      %{url: url, token: t, key: key, upstream: up} = ctx

      for mode <- [:drop, :no_done] do
        Agent.update(up.mode, fn _ -> mode end)
        events = stream(url, t, key, "llm-os")
        {deltas, [final]} = Enum.split(events, -1)
        assert [%{"params" => %{"text" => "Hel"}} | _] = deltas
        assert %{"error" => %{"code" => -32006}} = final, "#{mode}: #{inspect(final)}"
      end

      Agent.update(up.mode, fn _ -> :ok end)
      events = stream(url, t, key, "llm-os")

      assert %{"result" => %{"message" => %{"parts" => [%{"text" => "Hello"}]}}} =
               List.last(events)
    end
  end

  test "a chunked upstream reaches the device as it arrives, not when it ends", ctx do
    %{url: url, port: port, token: t, key: key, upstream: up} = ctx
    Agent.update(up.mode, fn _ -> :slow end)
    body = stream_body("llm-os")
    {:ok, sock} = :gen_tcp.connect(~c"127.0.0.1", port, [:binary, active: false])

    :ok =
      :gen_tcp.send(sock, [
        "POST /uapg/mobile/rpc HTTP/1.1\r\nhost: 127.0.0.1:#{port}\r\n",
        "content-type: application/json\r\naccept: text/event-stream\r\n",
        "authorization: Bearer #{t}\r\ndpop: #{Bridge.proof(url, t, body, key)}\r\n",
        "content-length: #{byte_size(body)}\r\n\r\n",
        body
      ])

    first = read_until(sock, ~s("text":"Hel"))
    t1 = System.monotonic_time(:millisecond)
    refute first =~ ~s("result")
    assert read_until(sock, ~s("result"), first) =~ ~s("text":"Hello")
    assert System.monotonic_time(:millisecond) - t1 >= 300
    :gen_tcp.close(sock)
  end

  defp stream_body(agent) do
    JSON.encode!(%{
      "jsonrpc" => "2.0",
      "id" => 9,
      "method" => "mobile/agent.send",
      "params" => %{
        "agent" => agent,
        "stream" => true,
        "message" => %{"role" => "user", "parts" => [%{"text" => "hi"}]}
      }
    })
  end

  defp stream(url, t, key, agent) do
    body = stream_body(agent)

    headers = [
      {"content-type", "application/json"},
      {"accept", "text/event-stream"},
      {"authorization", "Bearer " <> t},
      {"dpop", Bridge.proof(url, t, body, key)}
    ]

    {:ok, 200, _, resp} = HTTP.post(url, headers, body, timeout: 10_000)
    for "data: " <> d <- String.split(resp, "\n"), do: JSON.decode!(d)
  end

  defp read_until(sock, needle, acc \\ "") do
    {:ok, data} = :gen_tcp.recv(sock, 0, 3_000)
    acc = acc <> data
    if acc =~ needle, do: acc, else: read_until(sock, needle, acc)
  end

  # An OpenAI-compatible server over raw TCP, so it can misbehave: `:ok`
  # streams "Hel", "lo" and [DONE] (chunked); `:slow` waits 400 ms before
  # "lo"; `:drop` closes the connection after the first event; `:no_done`
  # ends the body cleanly without [DONE].
  defp start_upstream do
    {:ok, mode} = Agent.start_link(fn -> :ok end)
    {:ok, ls} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(ls)
    pid = spawn_link(fn -> accept_loop(ls, mode) end)
    :ok = :gen_tcp.controlling_process(ls, pid)
    %{url: "http://127.0.0.1:#{port}", mode: mode}
  end

  defp accept_loop(ls, mode) do
    {:ok, s} = :gen_tcp.accept(ls)
    _ = read_request(s, "")
    event = fn t -> sse_chunk(JSON.encode!(%{"choices" => [%{"delta" => %{"content" => t}}]})) end

    :gen_tcp.send(s, [
      "HTTP/1.1 200 OK\r\ncontent-type: text/event-stream\r\n",
      "transfer-encoding: chunked\r\n\r\n",
      event.("Hel")
    ])

    case Agent.get(mode, & &1) do
      :drop ->
        Process.sleep(200)

      :slow ->
        Process.sleep(400)
        :gen_tcp.send(s, [event.("lo"), sse_chunk("[DONE]"), "0\r\n\r\n"])

      :no_done ->
        :gen_tcp.send(s, [event.("lo"), "0\r\n\r\n"])

      :ok ->
        :gen_tcp.send(s, [event.("lo"), sse_chunk("[DONE]"), "0\r\n\r\n"])
    end

    :gen_tcp.close(s)
    accept_loop(ls, mode)
  end

  defp sse_chunk(data) do
    payload = "data: " <> data <> "\n\n"
    [Integer.to_string(byte_size(payload), 16), "\r\n", payload, "\r\n"]
  end

  defp read_request(s, acc) do
    {:ok, data} = :gen_tcp.recv(s, 0, 5_000)
    acc = acc <> data

    case String.split(acc, "\r\n\r\n", parts: 2) do
      [head, body] ->
        [_, len] = Regex.run(~r/content-length: (\d+)/i, head)
        if byte_size(body) >= String.to_integer(len), do: acc, else: read_request(s, acc)

      _ ->
        read_request(s, acc)
    end
  end
end
