defmodule Uapg.Mobile.EndToEndTest do
  @moduledoc """
  The use cases of cycle 1 (docs/mobile/cycles.md U1–U4) over real HTTP:
  a gateway (Hub + Plug on Bandit), the app's website (link documents),
  and a simulated bridge.
  """
  use ExUnit.Case, async: true

  alias Uapg.Mobile
  alias Uapg.Mobile.Hub
  alias Uapg.Test.{Bridge, Stub}
  import Uapg.Test.MobileFixtures

  setup do
    hub = :"e2e_hub_#{System.unique_integer([:positive])}"
    start_supervised!({Hub, name: hub})
    site = Stub.start(link_routes())

    {:ok, server} =
      Bandit.start_link(
        plug: {Mobile.Plug, hub: hub, announce: [resolve: fn _ -> site.url end, timeout: 1_000]},
        ip: :loopback,
        port: 0,
        startup_log: false
      )

    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
    %{hub: hub, url: "http://127.0.0.1:#{port}/uapg/mobile/rpc"}
  end

  test "U3 + U1: pair, announce, agent invokes, phone runs it", %{hub: hub, url: url} do
    {:ok, code} = Hub.create_pairing(hub)

    assert %{"result" => %{"deviceId" => dev, "token" => token}} =
             Bridge.rpc(url, "mobile/pair", %{
               "code" => code,
               "device" => %{"name" => "Pixel 9", "platform" => "android"}
             })

    assert %{"error" => %{"code" => -32002}} = Bridge.rpc(url, "mobile/pair", %{"code" => code})

    assert %{
             "result" => %{
               "accepted" => [
                 %{
                   "appRef" => "android:com.example.notes",
                   "trust" => "verified",
                   "functions" => 3
                 }
               ]
             }
           } =
             Bridge.rpc(url, "mobile/announce", %{"cards" => [android_card()]}, token)

    # The agent side (e.g. llm-os) sees the phone's function as a capability...
    assert Enum.any?(Hub.capabilities(hub), &(&1.id == "android:com.example.notes#createNote"))

    # ...and invokes it while the bridge is waiting in a long poll.
    bridge =
      Task.async(fn ->
        Bridge.serve_once(
          url,
          token,
          %{"createNote" => fn %{"title" => t} -> {:ok, %{"noteId" => "n-" <> t}} end},
          5_000
        )
      end)

    Process.sleep(50)

    {:ok, task} =
      Hub.invoke(hub, dev, "android:com.example.notes#createNote", %{"title" => "milk"})

    assert [%{"invocationId" => id}] = Task.await(bridge, 10_000)
    assert id == task.id

    assert {:ok, %{state: :completed, result: %{"noteId" => "n-milk"}}} =
             Hub.await(hub, id, 2_000)
  end

  test "U4: the user declines on the phone", %{hub: hub, url: url} do
    {dev, token} = pair(hub, url)
    {:ok, task} = Hub.invoke(hub, dev, "android:com.example.notes#createNote", %{"title" => "x"})
    Bridge.serve_once(url, token, %{"createNote" => fn _ -> {:declined, :user} end}, 0)
    assert {:ok, %{state: :rejected}} = Hub.await(hub, task.id, 1_000)
  end

  test "auth and protocol errors", %{hub: hub, url: url} do
    assert %{"error" => %{"code" => -32001}} = Bridge.rpc(url, "mobile/poll", %{})
    assert %{"error" => %{"code" => -32001}} = Bridge.rpc(url, "mobile/poll", %{}, "forged")

    {_dev, token} = pair(hub, url)
    assert %{"error" => %{"code" => -32601}} = Bridge.rpc(url, "mobile/nope", %{}, token)

    assert %{"error" => %{"code" => -32602}} =
             Bridge.rpc(url, "mobile/announce", %{"cards" => "x"}, token)

    assert %{"error" => %{"code" => -32003, "data" => %{"rejected" => [_]}}} =
             Bridge.rpc(url, "mobile/announce", %{"cards" => [%{"uapgMobile" => "0.1"}]}, token)

    assert %{"error" => %{"code" => -32004}} =
             Bridge.rpc(
               url,
               "mobile/update",
               %{"invocationId" => "inv_x", "status" => "completed"},
               token
             )

    assert %{"result" => %{}} = Bridge.rpc(url, "mobile/bye", %{}, token)
    assert %{"error" => %{"code" => -32001}} = Bridge.rpc(url, "mobile/poll", %{}, token)

    assert {:ok, 405, _, _} = Uapg.HTTP.get(url, [], [])
    assert {:ok, 200, _, body} = Uapg.HTTP.post(url, [], "{", [])
    assert %{"error" => %{"code" => -32700}} = JSON.decode!(body)
  end

  test "U2: a website's apps and cards, from discovery" do
    card = android_card(%{"domains" => ["127.0.0.1"]})

    site =
      Stub.start(
        Map.merge(link_routes(), %{
          {"GET", "/.well-known/ai-catalog.json"} => fn _, _ ->
            Stub.json(200, %{
              "specVersion" => "0.9",
              "entries" => [
                %{
                  "identifier" => "urn:app:notes",
                  "type" => Mobile.AppCard.media_type(),
                  "data" => card
                },
                %{
                  "identifier" => "urn:app:bad",
                  "type" => Mobile.AppCard.media_type(),
                  "data" => %{"uapgMobile" => "0.1"}
                }
              ]
            })
          end
        })
      )

    assert {:ok,
            %{
              cards: [{%Mobile.AppCard{app_ref: "android:com.example.notes"}, :verified}],
              capabilities: caps
            }} =
             Mobile.discover(site.url, cache: false, timeout: 1_000)

    ids = Enum.map(caps, & &1.id)
    assert "android:com.example.notes#createNote" in ids
    assert "android:com.example.notes#open-link:127.0.0.1" in ids
    assert "ios:ABCDE12345.com.example.notes#open-link:127.0.0.1" in ids
  end

  defp pair(hub, url) do
    {:ok, code} = Hub.create_pairing(hub)

    %{"result" => %{"deviceId" => dev, "token" => token}} =
      Bridge.rpc(url, "mobile/pair", %{"code" => code})

    %{"result" => _} = Bridge.rpc(url, "mobile/announce", %{"cards" => [android_card()]}, token)
    {dev, token}
  end
end
