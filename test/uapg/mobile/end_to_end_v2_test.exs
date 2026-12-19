defmodule Uapg.Mobile.EndToEndV2Test do
  @moduledoc """
  Cycle 2 use cases over real HTTP: a key-bound phone (U6) and a phone
  talking to an OpenAI-compatible agent such as llm-os (U5).
  """
  use ExUnit.Case, async: true

  alias Uapg.Mobile
  alias Uapg.Mobile.{Hub, Proof}
  alias Uapg.Test.{Bridge, Stub}
  import Uapg.Test.MobileFixtures

  setup do
    hub = :"e2e2_hub_#{System.unique_integer([:positive])}"
    start_supervised!({Hub, name: hub})
    site = Stub.start(link_routes())

    # Stands in for llm-os: POST /v1/chat/completions, OpenAI-compatible.
    llm =
      Stub.start(%{
        {"POST", "/v1/chat/completions"} => fn conn, body ->
          %{"messages" => msgs, "model" => "qwen"} = JSON.decode!(body)
          last = List.last(msgs)
          auth = Plug.Conn.get_req_header(conn, "authorization")

          Stub.json(200, %{
            "choices" => [
              %{
                "message" => %{
                  "role" => "assistant",
                  "content" => "echo(#{length(msgs)}): #{last["content"]} #{inspect(auth)}"
                }
              }
            ]
          })
        end
      })

    agents = %{
      "llm-os" =>
        {Mobile.Agent.OpenAICompat,
         base_url: llm.url <> "/v1",
         model: "qwen",
         system: "You are llm-os.",
         description: "llm-os"},
      "down" => {Mobile.Agent.OpenAICompat, base_url: "http://127.0.0.1:1/v1", timeout: 300}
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
    %{hub: hub, url: "http://127.0.0.1:#{port}/uapg/mobile/rpc", llm: llm}
  end

  defp pair(hub, url, key) do
    {:ok, code} = Hub.create_pairing(hub)
    {_, jwk} = Proof.jwk_of(key)

    %{"result" => %{"deviceId" => dev, "token" => token, "keyBound" => true}} =
      Bridge.rpc(url, "mobile/pair", %{"code" => code, "publicKey" => jwk})

    {dev, token}
  end

  test "U6: a key-bound phone signs every request; a stolen token alone is useless", %{
    hub: hub,
    url: url
  } do
    key = Proof.generate(:p256)
    {dev, token} = pair(hub, url, key)
    auth = {token, key}

    assert %{"result" => %{"accepted" => [_]}} =
             Bridge.rpc(url, "mobile/announce", %{"cards" => [android_card()]}, auth)

    # Token without a proof, or with someone else's key, or for another URL.
    assert %{"error" => %{"code" => -32001}} = Bridge.rpc(url, "mobile/poll", %{}, token)

    assert %{"error" => %{"code" => -32001}} =
             Bridge.rpc(url, "mobile/poll", %{}, {token, Proof.generate(:p256)})

    assert %{"error" => %{"code" => -32001}} =
             Bridge.rpc(url, "mobile/poll", %{}, auth, %{"htu" => "http://other/rpc"})

    # A replayed proof is refused.
    body =
      JSON.encode!(%{"jsonrpc" => "2.0", "id" => 1, "method" => "mobile/poll", "params" => %{}})

    proof = Bridge.proof(url, token, body, key)

    headers = [
      {"content-type", "application/json"},
      {"authorization", "Bearer " <> token},
      {"dpop", proof}
    ]

    assert {:ok, 200, _, first} = Uapg.HTTP.post(url, headers, body, [])
    assert %{"result" => _} = JSON.decode!(first)
    assert {:ok, 200, _, second} = Uapg.HTTP.post(url, headers, body, [])
    assert %{"error" => %{"code" => -32001}} = JSON.decode!(second)

    # The phone asks the user, signs the decision, the gateway keeps the receipt.
    {:ok, task} =
      Hub.invoke(hub, dev, "android:com.example.notes#createNote", %{"title" => "milk"})

    %{"result" => %{"invocations" => [inv]}} =
      Bridge.rpc(url, "mobile/poll", %{"waitMs" => 0}, auth)

    assert %{"error" => %{"code" => -32007}} =
             Bridge.rpc(
               url,
               "mobile/update",
               %{"invocationId" => task.id, "status" => "completed"},
               auth
             )

    assert %{"result" => %{"state" => "completed"}} =
             Bridge.rpc(
               url,
               "mobile/update",
               %{
                 "invocationId" => task.id,
                 "status" => "completed",
                 "result" => %{"noteId" => "n1"},
                 "receipt" => Bridge.receipt(inv, "approved", key)
               },
               auth
             )

    assert {:ok, %{"decision" => "approved"}} = Hub.receipt(hub, task.id)
  end

  test "U5: the phone talks to llm-os through the gateway", %{hub: hub, url: url} do
    key = Proof.generate(:ed25519)
    {_dev, token} = pair(hub, url, key)
    auth = {token, key}

    assert %{"result" => %{"agents" => agents}} = Bridge.rpc(url, "mobile/agent.list", %{}, auth)
    assert %{"id" => "llm-os", "description" => "llm-os"} in agents

    history = [
      %{"role" => "user", "parts" => [%{"text" => "hi"}]},
      %{"role" => "agent", "parts" => [%{"text" => "hello"}]}
    ]

    assert %{
             "result" => %{
               "message" => %{"role" => "agent", "parts" => [%{"text" => text}]},
               "contextId" => "c1"
             }
           } =
             Bridge.rpc(
               url,
               "mobile/agent.send",
               %{
                 "agent" => "llm-os",
                 "contextId" => "c1",
                 "history" => history,
                 "message" => %{"role" => "user", "parts" => [%{"text" => "how much memory?"}]}
               },
               auth
             )

    # system + 2 history + 1 new; no API key configured, so no authorization header.
    assert text == "echo(4): how much memory? []"

    assert %{"error" => %{"code" => -32602}} =
             Bridge.rpc(
               url,
               "mobile/agent.send",
               %{"agent" => "nobody", "message" => %{"parts" => [%{"text" => "x"}]}},
               auth
             )

    assert %{"error" => %{"code" => -32006}} =
             Bridge.rpc(
               url,
               "mobile/agent.send",
               %{"agent" => "down", "message" => %{"parts" => [%{"text" => "x"}]}},
               auth
             )
  end
end
