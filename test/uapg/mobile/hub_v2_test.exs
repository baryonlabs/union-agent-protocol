defmodule Uapg.Mobile.HubV2Test do
  @moduledoc "Draft 0.2 hub features: device keys, receipts, links, agent messages."
  use ExUnit.Case, async: true

  alias Uapg.Mobile
  alias Uapg.Mobile.{Hub, Proof}
  alias Uapg.Test.{Bridge, Stub}
  import Uapg.Test.MobileFixtures

  setup do
    name = :"hub2_#{System.unique_integer([:positive])}"
    start_supervised!({Hub, name: name, max_failed_pairings: 2})
    site = Stub.start(link_routes())
    %{hub: name, announce: [resolve: fn _ -> site.url end, timeout: 1_000]}
  end

  defp paired(ctx, key \\ nil, card \\ nil) do
    card =
      card ||
        android_card(%{"agents" => [%{"id" => "assistant", "description" => "In-app helper"}]})

    {:ok, code} = Hub.create_pairing(ctx.hub)
    info = if key, do: %{"publicKey" => elem(Proof.jwk_of(key), 1)}, else: %{}
    {:ok, %{device_id: dev, key_bound: bound}} = Hub.pair(ctx.hub, code, info)
    assert bound == (key != nil)
    {:ok, _} = Mobile.announce(ctx.hub, dev, [card], ctx.announce)
    dev
  end

  test "a key-bound device must send an approved receipt to complete a device-confirmed function",
       ctx do
    key = Proof.generate(:p256)
    dev = paired(ctx, key)

    {:ok, _} =
      Hub.invoke(ctx.hub, dev, "android:com.example.notes#createNote", %{"title" => "Milk"})

    {:ok, [inv]} = Hub.poll(ctx.hub, dev, 0)
    assert %{"confirmation" => "device", "argumentsHash" => hash} = inv
    assert hash == Proof.arguments_hash(%{"title" => "Milk"})
    id = inv["invocationId"]

    assert {:error, :receipt_required} = Hub.update(ctx.hub, dev, id, "completed")

    assert {:error, :receipt_mismatch} =
             Hub.update(ctx.hub, dev, id, "completed", %{
               "receipt" => Bridge.receipt(inv, "declined", key)
             })

    other = Proof.generate(:p256)

    assert {:error, {:bad_receipt, _}} =
             Hub.update(ctx.hub, dev, id, "completed", %{
               "receipt" => Bridge.receipt(inv, "approved", other)
             })

    receipt = Bridge.receipt(inv, "approved", key)

    assert {:ok, %{state: :completed}} =
             Hub.update(ctx.hub, dev, id, "completed", %{"receipt" => receipt, "result" => %{}})

    assert {:ok, %{"decision" => "approved", "invocationId" => ^id}} = Hub.receipt(ctx.hub, id)
  end

  test "a declined receipt rejects; functions without device confirmation need none", ctx do
    key = Proof.generate(:ed25519)
    dev = paired(ctx, key)
    {:ok, _} = Hub.invoke(ctx.hub, dev, "android:com.example.notes#createNote", %{"title" => "x"})
    {:ok, [inv]} = Hub.poll(ctx.hub, dev, 0)

    assert {:ok, %{state: :rejected}} =
             Hub.update(ctx.hub, dev, inv["invocationId"], "rejected", %{
               "receipt" => Bridge.receipt(inv, "declined", key)
             })

    {:ok, _} = Hub.invoke(ctx.hub, dev, "android:com.example.notes#listNotes", %{})
    {:ok, [inv2]} = Hub.poll(ctx.hub, dev, 0)

    assert {:ok, %{state: :completed}} =
             Hub.update(ctx.hub, dev, inv2["invocationId"], "completed")
  end

  test "devices without a key cannot send receipts, and unsupported keys cannot pair", ctx do
    dev = paired(ctx)
    {:ok, _} = Hub.invoke(ctx.hub, dev, "android:com.example.notes#createNote", %{"title" => "x"})
    {:ok, [inv]} = Hub.poll(ctx.hub, dev, 0)

    assert {:error, :receipt_without_key} =
             Hub.update(ctx.hub, dev, inv["invocationId"], "completed", %{"receipt" => "a.b.c"})

    {:ok, code} = Hub.create_pairing(ctx.hub)

    assert {:error, :unsupported_key} =
             Hub.pair(ctx.hub, code, %{"publicKey" => %{"kty" => "RSA"}})
  end

  test "failed pairings are limited per peer", ctx do
    for _ <- 1..2,
        do: assert({:error, :invalid_code} = Hub.pair(ctx.hub, "AAAA-AAAA", %{}, :attacker))

    assert {:error, :rate_limited} = Hub.pair(ctx.hub, "AAAA-AAAA", %{}, :attacker)
    # Someone else can still pair.
    {:ok, code} = Hub.create_pairing(ctx.hub)
    assert {:ok, _} = Hub.pair(ctx.hub, code, %{}, :owner)
  end

  test "jtis cannot be reused", ctx do
    dev = paired(ctx, Proof.generate(:ed25519))
    assert :ok = Hub.use_jti(ctx.hub, dev, "jti-aaaaaaaa")
    assert {:error, :replayed} = Hub.use_jti(ctx.hub, dev, "jti-aaaaaaaa")
    assert :ok = Hub.use_jti(ctx.hub, dev, "jti-bbbbbbbb")
  end

  test "open-link invocations run on a device that has the verified app", ctx do
    dev = paired(ctx)
    cap = "android:com.example.notes#open-link:notes.example"
    {:ok, task} = Hub.invoke(ctx.hub, dev, cap, %{"path" => "/n/1?x=y"})
    # A link can do anything the app does with it: unknown effects, so approval first.
    assert task.state == :waiting_user
    {:ok, _} = Hub.approve(ctx.hub, task.id)

    assert {:ok,
            [%{"function" => "open-link:notes.example", "url" => "https://notes.example/n/1?x=y"}]} =
             Hub.poll(ctx.hub, dev, 0)

    assert {:error, {:invalid_arguments, _}} =
             Hub.invoke(ctx.hub, dev, cap, %{"path" => "//evil.example/"})

    assert {:error, {:invalid_arguments, _}} = Hub.invoke(ctx.hub, dev, cap, %{"path" => "n/1"})

    assert {:error, :unverified_link} =
             Hub.invoke(ctx.hub, dev, "android:com.example.notes#open-link:other.example", %{
               "path" => "/"
             })
  end

  test "gateway agents can message an agent inside the app", ctx do
    dev = paired(ctx)
    msg = %{"role" => "user", "parts" => [%{"text" => "summarize my notes"}]}

    {:ok, task} =
      Hub.invoke(ctx.hub, dev, "android:com.example.notes#agent:assistant", %{"message" => msg})

    assert task.state == :waiting_user
    {:ok, _} = Hub.approve(ctx.hub, task.id)

    assert {:ok, [%{"function" => "agent:assistant", "arguments" => %{"message" => ^msg}}]} =
             Hub.poll(ctx.hub, dev, 0)

    reply = %{"message" => %{"role" => "agent", "parts" => [%{"text" => "3 notes"}]}}

    assert {:ok, %{state: :completed, result: ^reply}} =
             Hub.update(ctx.hub, dev, task.id, "completed", %{"result" => reply})

    assert {:error, :unknown_capability} =
             Hub.invoke(ctx.hub, dev, "android:com.example.notes#agent:nobody", %{
               "message" => msg
             })

    assert {:error, {:invalid_arguments, _}} =
             Hub.invoke(ctx.hub, dev, "android:com.example.notes#agent:assistant", %{
               "message" => %{"parts" => []}
             })
  end

  test "asking the user again replaces the question", ctx do
    dev = paired(ctx)
    {:ok, task} = Hub.invoke(ctx.hub, dev, "android:com.example.notes#listNotes", %{})
    {:ok, [_]} = Hub.poll(ctx.hub, dev, 0)
    {:ok, _} = Hub.update(ctx.hub, dev, task.id, "input_required", %{"message" => "Folder?"})

    assert {:ok, %{waiting: %{message: "Which folder?"}}} =
             Hub.update(ctx.hub, dev, task.id, "input_required", %{"message" => "Which folder?"})
  end
end
