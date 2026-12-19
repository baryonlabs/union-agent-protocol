defmodule Uapg.Mobile.EndToEndV3Test do
  @moduledoc """
  Cycle 3 over real HTTP: an attested phone, key rotation, and a streamed
  agent reply from an OpenAI-compatible server (llm-os).
  """
  use ExUnit.Case, async: true

  alias Uapg.HTTP
  alias Uapg.Mobile
  alias Uapg.Mobile.{Attestation, Hub, Proof}
  alias Uapg.Test.{AttestFixtures, Bridge, Stub}
  import Uapg.Test.MobileFixtures

  setup do
    hub = :"e2e3_hub_#{System.unique_integer([:positive])}"

    start_supervised!(
      {Hub, name: hub, attestation: [mode: :required, android_roots: [AttestFixtures.root()]]}
    )

    site = Stub.start(link_routes())

    # llm-os stand-in that streams: OpenAI chat.completion.chunk events.
    llm =
      Stub.start(%{
        {"POST", "/v1/chat/completions"} => fn _conn, body ->
          %{"stream" => true, "messages" => msgs} = JSON.decode!(body)
          words = ["Hello", ", ", "phone", "! (", "#{length(msgs)}", ")"]

          events =
            Enum.map_join(words, "", fn w ->
              "data: " <>
                JSON.encode!(%{"choices" => [%{"delta" => %{"content" => w}}]}) <> "\n\n"
            end) <> "data: [DONE]\n\n"

          {200, [{"content-type", "text/event-stream"}], events}
        end
      })

    agents = %{
      "llm-os" => {Mobile.Agent.OpenAICompat, base_url: llm.url <> "/v1", system: "s"},
      "plain" => {Uapg.Mobile.EndToEndV3Test.Plain, []}
    }

    {:ok, server} =
      Bandit.start_link(
        plug:
          {Mobile.Plug,
           hub: hub, agents: agents, announce: [resolve: fn _ -> site.url end, timeout: 1_000]},
        ip: :loopback,
        port: 0,
        startup_log: false
      )

    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
    %{hub: hub, url: "http://127.0.0.1:#{port}/uapg/mobile/rpc"}
  end

  defmodule Plain do
    @behaviour Uapg.Mobile.Agent
    @impl true
    def send_message(_m, _ctx, _o), do: {:ok, Uapg.Mobile.Agent.text_message("whole reply")}
  end

  # Pair as an attested Android app whose Keystore key is `key`.
  defp attested_pair(hub, url) do
    {:ok, code} = Hub.create_pairing(hub)
    {k, jwk, _} = AttestFixtures.p256()
    ch = Attestation.challenge("pair", Attestation.code_binding(code), jwk)
    fp = fingerprint() |> String.replace(":", "") |> Base.decode16!()
    a = AttestFixtures.android("com.example.notes", ch, key: {k, jwk, nil}, digest: fp)
    {:ECPrivateKey, _, priv, _, pub, _} = k
    key = {:p256, priv, pub}

    r =
      Bridge.rpc(url, "mobile/pair", %{
        "code" => code,
        "publicKey" => jwk,
        "app" => "android:com.example.notes",
        "attestation" => a.evidence
      })

    {r, key, jwk}
  end

  test "an attested phone pairs, announces, and rotates its key", %{hub: hub, url: url} do
    {%{"result" => %{"deviceId" => dev, "token" => token, "attestation" => att}}, key, jwk} =
      attested_pair(hub, url)

    assert %{"status" => "verified", "format" => "android-key", "level" => "tee"} = att

    %{"result" => %{"accepted" => [acc], "rejected" => [rej]}} =
      Bridge.rpc(url, "mobile/announce", %{"cards" => [android_card(), ios_card()]}, {token, key})

    assert %{"appRef" => "android:com.example.notes", "attested" => true, "signedBy" => nil} = acc
    assert %{"reasons" => [":not_attested"]} = rej

    # Rotate to a key generated with a new attestation for "rotate".
    {k2, jwk2, _} = AttestFixtures.p256()
    ch = Attestation.challenge("rotate", dev, jwk2)
    fp = fingerprint() |> String.replace(":", "") |> Base.decode16!()
    a2 = AttestFixtures.android("com.example.notes", ch, key: {k2, jwk2, nil}, digest: fp)

    proof =
      AttestFixtures.sign_es256(
        %{"typ" => "uapg-key-rotate+jwt"},
        %{
          "deviceId" => dev,
          "jkt" => Proof.thumbprint(jwk),
          "iat" => System.system_time(:second)
        },
        k2
      )

    %{"result" => %{"token" => token2, "attestation" => %{"status" => "verified"}}} =
      Bridge.rpc(
        url,
        "mobile/key.rotate",
        %{"publicKey" => jwk2, "keyProof" => proof, "attestation" => a2.evidence},
        {token, key}
      )

    {:ECPrivateKey, _, p2, _, pub2, _} = k2
    key2 = {:p256, p2, pub2}
    assert %{"error" => %{"code" => -32001}} = Bridge.rpc(url, "mobile/poll", %{}, {token, key})
    assert %{"error" => %{"code" => -32001}} = Bridge.rpc(url, "mobile/poll", %{}, {token2, key})

    assert %{"result" => %{"invocations" => []}} =
             Bridge.rpc(url, "mobile/poll", %{}, {token2, key2})
  end

  test "required attestation: pairing without it fails with -32008", %{hub: hub, url: url} do
    {:ok, code} = Hub.create_pairing(hub)
    {_, jwk, _} = AttestFixtures.p256()

    assert %{"error" => %{"code" => -32008}} =
             Bridge.rpc(url, "mobile/pair", %{
               "code" => code,
               "publicKey" => jwk,
               "app" => "android:com.example.notes"
             })
  end

  test "agent.send streams deltas as server-sent events, then the response", %{hub: hub, url: url} do
    {%{"result" => %{"token" => token}}, key, _} = attested_pair(hub, url)

    for {agent, want} <- [
          {"llm-os", ["Hello", ", ", "phone", "! (", "2", ")"]},
          {"plain", ["whole reply"]}
        ] do
      body =
        JSON.encode!(%{
          "jsonrpc" => "2.0",
          "id" => 7,
          "method" => "mobile/agent.send",
          "params" => %{
            "agent" => agent,
            "stream" => true,
            "message" => %{"role" => "user", "parts" => [%{"text" => "hi"}]}
          }
        })

      headers = [
        {"content-type", "application/json"},
        {"accept", "application/json, text/event-stream"},
        {"authorization", "Bearer " <> token},
        {"dpop", Bridge.proof(url, token, body, key)}
      ]

      {:ok, 200, h, resp} = HTTP.post(url, headers, body, timeout: 5_000)
      assert h["content-type"] =~ "text/event-stream"

      events =
        for "data: " <> d <- String.split(resp, "\n"), do: JSON.decode!(d)

      {deltas, [final]} = Enum.split(events, -1)
      assert Enum.map(deltas, & &1["params"]["text"]) == want
      assert Enum.all?(deltas, &(&1["method"] == "mobile/agent.delta"))
      assert %{"id" => 7, "result" => %{"message" => %{"parts" => [%{"text" => text}]}}} = final
      assert text == Enum.join(want)
    end

    # Without the Accept header the same call answers plain JSON.
    %{"result" => %{"message" => %{"parts" => [%{"text" => "whole reply"}]}}} =
      Bridge.rpc(
        url,
        "mobile/agent.send",
        %{"agent" => "plain", "stream" => true, "message" => %{"parts" => [%{"text" => "hi"}]}},
        {token, key}
      )
  end
end
