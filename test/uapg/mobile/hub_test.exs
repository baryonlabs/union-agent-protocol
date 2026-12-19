defmodule Uapg.Mobile.HubTest do
  use ExUnit.Case, async: true

  alias Uapg.Mobile
  alias Uapg.Mobile.Hub
  alias Uapg.Model.UnionTask
  alias Uapg.Test.Stub
  import Uapg.Test.MobileFixtures

  setup do
    name = :"hub_#{System.unique_integer([:positive])}"
    start_supervised!({Hub, name: name, invocation_ttl_ms: 5_000, max_failed_pairings: 3})
    site = Stub.start(link_routes())
    %{hub: name, site: site, announce: [resolve: fn _ -> site.url end, timeout: 1_000]}
  end

  defp paired(%{hub: hub, announce: announce}, card \\ android_card()) do
    {:ok, code} = Hub.create_pairing(hub)

    {:ok, %{device_id: dev, token: token}} =
      Hub.pair(hub, code, %{"name" => "Pixel", "platform" => "android"})

    {:ok, _} = Mobile.announce(hub, dev, [card], announce)
    {dev, token}
  end

  # createNote with no declared effects: unknown, so it needs approval.
  defp unknown_effects_card do
    [create | rest] = android_card()["functions"]
    android_card(%{"functions" => [Map.delete(create, "effects") | rest]})
  end

  test "pairing codes are single use and tokens authenticate", %{hub: hub} do
    {:ok, code} = Hub.create_pairing(hub)
    assert code =~ ~r/^[0-9A-Z]{4}-[0-9A-Z]{4}$/
    # Codes are case- and dash-insensitive when typed.
    typed = code |> String.downcase() |> String.replace("-", " ")
    assert {:ok, %{device_id: dev, token: token}} = Hub.pair(hub, typed, %{"name" => "Pixel"})
    assert {:error, :invalid_code} = Hub.pair(hub, code, %{})
    assert {:ok, ^dev, nil} = Hub.authenticate(hub, token)
    assert {:error, :unauthorized} = Hub.authenticate(hub, token <> "x")
    assert :ok = Hub.bye(hub, dev)
    assert {:error, :unauthorized} = Hub.authenticate(hub, token)
  end

  test "failed pairings are rate limited", %{hub: hub} do
    {:ok, code} = Hub.create_pairing(hub)
    for _ <- 1..3, do: assert({:error, :invalid_code} = Hub.pair(hub, "AAAA-AAAA", %{}))
    assert {:error, :rate_limited} = Hub.pair(hub, code, %{})
  end

  test "expired pairing codes do not work" do
    name = :"hub_exp_#{System.unique_integer([:positive])}"
    start_supervised!({Hub, name: name, pairing_ttl_ms: 0}, id: :exp)
    {:ok, code} = Hub.create_pairing(name)
    assert {:error, :invalid_code} = Hub.pair(name, code, %{})
  end

  test "announce verifies the app and exposes its functions", %{hub: hub} = ctx do
    {dev, _} = paired(ctx)
    ios = ios_card() |> put_in(["domains"], ["other.example"])
    # other.example serves no link documents.
    resolve = fn
      "notes.example" -> ctx.site.url
      _ -> "http://127.0.0.1:1"
    end

    {:ok, r} =
      Mobile.announce(hub, dev, [ios, %{"uapgMobile" => "0.1"}], resolve: resolve, timeout: 300)

    assert [%{app_ref: "ios:ABCDE12345.com.example.notes", trust: :unverified}] = r.accepted
    assert [%{app_ref: nil, reasons: [:missing_uapg_mobile_or_app]}] = r.rejected

    caps = Hub.capabilities(hub)

    assert Enum.any?(
             caps,
             &(&1.id == "android:com.example.notes#createNote" and
                 &1.source.native.trust == :verified)
           )

    assert Enum.any?(caps, &(&1.id == "ios:ABCDE12345.com.example.notes#CreateNoteIntent"))
    assert [%{device_id: ^dev, name: "Pixel"}] = Hub.devices(hub)
  end

  test "invoke → poll → update → completed", %{hub: hub} = ctx do
    {dev, _} = paired(ctx)

    {:ok, task} =
      Hub.invoke(hub, dev, "android:com.example.notes#createNote", %{"title" => "Milk"})

    # Reversible: no gateway approval needed.
    assert task.state == :running

    assert {:ok, [inv]} = Hub.poll(hub, dev, 0)

    assert %{
             "invocationId" => id,
             "function" => "createNote",
             "arguments" => %{"title" => "Milk"}
           } = inv

    assert id == task.id
    assert {:ok, []} = Hub.poll(hub, dev, 0)

    waiter = Task.async(fn -> Hub.await(hub, id, 2_000) end)
    assert {:ok, %{state: :running}} = Hub.update(hub, dev, id, "working")

    assert {:ok, %{state: :completed}} =
             Hub.update(hub, dev, id, "completed", %{"result" => %{"noteId" => "n1"}})

    assert {:ok, %UnionTask{state: :completed, result: %{"noteId" => "n1"}}} = Task.await(waiter)
    assert {:error, :invalid_transition} = Hub.update(hub, dev, id, "failed")
  end

  test "a held poll returns as soon as an invocation arrives", %{hub: hub} = ctx do
    {dev, _} = paired(ctx)
    poller = Task.async(fn -> Hub.poll(hub, dev, 2_000) end)
    Process.sleep(50)
    {:ok, task} = Hub.invoke(hub, dev, "android:com.example.notes#listNotes", %{})
    assert {:ok, [%{"invocationId" => id}]} = Task.await(poller)
    assert id == task.id
    # An empty held poll times out with nothing.
    assert {:ok, []} = Hub.poll(hub, dev, 30)
  end

  test "a device holds at most two polls; finished invocations are forgotten later" do
    name = :"hub_cap_#{System.unique_integer([:positive])}"
    start_supervised!({Hub, name: name, retention_ms: 20}, id: :cap)
    site = Stub.start(link_routes())
    {dev, _} = paired(%{hub: name, announce: [resolve: fn _ -> site.url end, timeout: 1_000]})

    # Started one after another so the hub sees them in this order.
    polls =
      for _ <- 1..3 do
        t = Task.async(fn -> Hub.poll(name, dev, 2_000) end)
        Process.sleep(30)
        t
      end

    first = hd(polls)
    # The third poll releases the first one at once.
    assert {:ok, []} = Task.await(first, 500)

    {:ok, t} = Hub.invoke(name, dev, "android:com.example.notes#listNotes", %{})
    results = Enum.map(tl(polls), &Task.await(&1, 3_000))
    assert Enum.any?(results, &match?({:ok, [%{"invocationId" => _}]}, &1))
    {:ok, _} = Hub.cancel(name, t.id)
    Process.sleep(60)
    assert {:error, :not_found} = Hub.get(name, t.id)
  end

  test "irreversible or unknown effects wait for gateway approval", %{hub: hub} = ctx do
    {dev, _} = paired(ctx, unknown_effects_card())
    {:ok, task} = Hub.invoke(hub, dev, "android:com.example.notes#createNote", %{"title" => "x"})

    assert %UnionTask{state: :waiting_user, waiting: %{reason: "tool_call"}} = task

    assert %{"type" => "interrupt", "interrupts" => [%{"reason" => "tool_call"}]} =
             UnionTask.to_agui_outcome(task)

    assert {:ok, []} = Hub.poll(hub, dev, 0)

    assert {:ok, %{state: :running}} = Hub.approve(hub, task.id, "owner")
    assert {:ok, [%{"approvedBy" => "owner"}]} = Hub.poll(hub, dev, 0)
    assert {:error, :not_awaiting_approval} = Hub.approve(hub, task.id)

    {:ok, t2} = Hub.invoke(hub, dev, "android:com.example.notes#createNote", %{"title" => "y"})
    assert {:ok, %{state: :rejected, error: :denied}} = Hub.deny(hub, t2.id)
    assert {:ok, []} = Hub.poll(hub, dev, 0)

    {:ok, t3} =
      Hub.invoke(hub, dev, "android:com.example.notes#createNote", %{"title" => "z"},
        approved: true
      )

    assert t3.state == :running
  end

  test "the device can ask the user, and the user can decline on the phone", %{hub: hub} = ctx do
    {dev, _} = paired(ctx)

    {:ok, task} =
      Hub.invoke(hub, dev, "android:com.example.notes#createNote", %{"title" => "Milk"})

    {:ok, [_]} = Hub.poll(hub, dev, 0)

    assert {:ok,
            %{
              state: :waiting_user,
              waiting: %{reason: "input_required", message: "Which folder?"}
            }} =
             Hub.update(hub, dev, task.id, "input_required", %{"message" => "Which folder?"})

    assert {:ok, %{state: :running}} = Hub.update(hub, dev, task.id, "working")

    assert {:ok, %{state: :rejected, error: %{"code" => "rejected_by_user"}}} =
             Hub.update(hub, dev, task.id, "rejected")
  end

  test "arguments are validated and only declared functions run", %{hub: hub} = ctx do
    {dev, _} = paired(ctx)
    cap = "android:com.example.notes#createNote"

    assert {:error, {:invalid_arguments, errs}} =
             Hub.invoke(hub, dev, cap, %{"body" => 1, "x" => 1})

    assert {"/title", :required} in errs
    assert {"/x", :additional_property} in errs

    assert {:error, :unknown_capability} =
             Hub.invoke(hub, dev, "android:com.example.notes#rmrf", %{})

    assert {:error, :unknown_capability} =
             Hub.invoke(hub, dev, "android:com.other#createNote", %{})

    assert {:error, :unknown_capability} = Hub.invoke(hub, dev, "no-hash", %{})
    assert {:error, :unknown_device} = Hub.invoke(hub, "dev_nope", cap, %{"title" => "x"})
  end

  test "deep links expand only for verified apps", %{hub: hub} = ctx do
    {dev, _} = paired(ctx)
    {:ok, _} = Hub.invoke(hub, dev, "android:com.example.notes#openNote", %{"id" => "a/b"})
    assert {:ok, [%{"url" => "https://notes.example/n/a%2Fb"}]} = Hub.poll(hub, dev, 0)

    # Same card, but the site no longer vouches for the app.
    {dev2, _} =
      paired(%{ctx | announce: [resolve: fn _ -> "http://127.0.0.1:1" end, timeout: 200]})

    assert {:error, :unverified_link} =
             Hub.invoke(hub, dev2, "android:com.example.notes#openNote", %{"id" => "1"})
  end

  test "devices cannot touch each other's invocations", %{hub: hub} = ctx do
    {dev1, _} = paired(ctx)
    {dev2, _} = paired(ctx)
    {:ok, task} = Hub.invoke(hub, dev1, "android:com.example.notes#listNotes", %{})
    assert {:ok, []} = Hub.poll(hub, dev2, 0)
    assert {:error, :unknown_invocation} = Hub.update(hub, dev2, task.id, "completed")
    # Not delivered yet: the owner cannot complete it either.
    assert {:error, :invalid_transition} = Hub.update(hub, dev1, task.id, "completed")
  end

  test "deadlines cancel invocations; bye cancels the rest", %{hub: hub} = ctx do
    {dev, _} = paired(ctx)
    {:ok, t1} = Hub.invoke(hub, dev, "android:com.example.notes#listNotes", %{}, ttl_ms: 20)
    assert {:ok, %{state: :canceled, error: :deadline}} = Hub.await(hub, t1.id, 1_000)

    {:ok, t2} = Hub.invoke(hub, dev, "android:com.example.notes#listNotes", %{})
    poller = Task.async(fn -> Hub.poll(hub, "dev_other", 100) end)
    assert {:error, :unknown_device} = Task.await(poller)
    :ok = Hub.bye(hub, dev)
    assert {:ok, %{state: :canceled, error: :device_unpaired}} = Hub.get(hub, t2.id)
    assert Hub.capabilities(hub) == []
  end
end
