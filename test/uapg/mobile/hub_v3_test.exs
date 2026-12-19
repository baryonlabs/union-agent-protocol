defmodule Uapg.Mobile.HubV3Test do
  @moduledoc "Cycle 3 hub behaviour: app attestation, key rotation, re-pairing, signed cards."
  use ExUnit.Case, async: true

  alias Uapg.Mobile
  alias Uapg.Mobile.{Attestation, CardSignature, Hub, Proof}
  alias Uapg.Test.{AttestFixtures, Stub}
  import Uapg.Test.MobileFixtures

  @pkg "com.example.notes"
  @app "android:" <> @pkg

  defp start(attestation) do
    hub = :"hub3_#{System.unique_integer([:positive])}"
    start_supervised!({Hub, name: hub, attestation: attestation})
    site = Stub.start(link_routes())
    %{hub: hub, announce: [resolve: fn _ -> site.url end, timeout: 1_000], site: site}
  end

  # Android evidence for a new P-256 key, bound to this pairing code.
  defp android_evidence(code, opts \\ []) do
    {_, jwk, _} = key = AttestFixtures.p256()
    ch = Attestation.challenge("pair", Attestation.code_binding(code), jwk)
    fp = fingerprint() |> String.replace(":", "") |> Base.decode16!()

    a =
      AttestFixtures.android(Keyword.get(opts, :package, @pkg), ch,
        key: key,
        digest: Keyword.get(opts, :digest, fp)
      )

    Map.put(a, :code, code)
  end

  describe "pairing with attestation" do
    test "required: a passing attestation pairs; the device's cards are marked attested" do
      ctx = start(mode: :required, android_roots: [AttestFixtures.root()])
      {:ok, code} = Hub.create_pairing(ctx.hub)
      a = android_evidence(code)

      assert {:ok,
              %{
                device_id: dev,
                key_bound: true,
                attestation: %{"status" => "verified", "level" => "tee"}
              }} =
               Hub.pair(ctx.hub, code, %{
                 "publicKey" => a.jwk,
                 "app" => @app,
                 "attestation" => a.evidence
               })

      {:ok, r} = Mobile.announce(ctx.hub, dev, [android_card(), ios_card()], ctx.announce)
      assert [%{app_ref: @app, attested: true, trust: :verified}] = r.accepted

      assert [%{app_ref: "ios:ABCDE12345.com.example.notes", reasons: [:not_attested]}] =
               r.rejected

      assert [%{source: %{native: %{attested: true}}} | _] = Hub.capabilities(ctx.hub)
    end

    test "required: no evidence, or evidence for another code, cannot pair" do
      ctx = start(mode: :required, android_roots: [])
      {:ok, code} = Hub.create_pairing(ctx.hub)
      {_, jwk, _} = AttestFixtures.p256()

      assert {:error, {:attestation, :missing}} =
               Hub.pair(ctx.hub, code, %{"publicKey" => jwk, "app" => @app})

      a = android_evidence("ZZZZ-ZZZZ")
      ctx2 = start(mode: :required, android_roots: [AttestFixtures.root()])
      {:ok, code2} = Hub.create_pairing(ctx2.hub)

      assert {:error, {:attestation, :challenge_mismatch}} =
               Hub.pair(ctx2.hub, code2, %{
                 "publicKey" => a.jwk,
                 "app" => @app,
                 "attestation" => a.evidence
               })

      # The code was not used up by the failed attempt.
      b = android_evidence(code2)

      assert {:ok, _} =
               Hub.pair(ctx2.hub, code2, %{
                 "publicKey" => b.jwk,
                 "app" => @app,
                 "attestation" => b.evidence
               })
    end

    test "optional: a failed attestation is recorded and does not block" do
      ctx = start(mode: :optional)
      {:ok, code} = Hub.create_pairing(ctx.hub)
      a = android_evidence(code)

      # Default roots are Google's; the test chain is not anchored there.
      assert {:ok,
              %{
                device_id: dev,
                attestation: %{"status" => "failed", "reason" => "untrusted_root"}
              }} =
               Hub.pair(ctx.hub, code, %{
                 "publicKey" => a.jwk,
                 "app" => @app,
                 "attestation" => a.evidence
               })

      assert [%{attestation: %{status: :failed, result: %{level: :tee}}}] = Hub.devices(ctx.hub)
      {:ok, r} = Mobile.announce(ctx.hub, dev, [android_card()], ctx.announce)
      assert [%{attested: false}] = r.accepted
    end

    test "a card whose signing certificate differs from the attested app's is not attested" do
      ctx = start(mode: :optional, android_roots: [AttestFixtures.root()])
      {:ok, code} = Hub.create_pairing(ctx.hub)
      a = android_evidence(code, digest: :crypto.hash(:sha256, "another signer"))

      {:ok, %{device_id: dev, attestation: %{"status" => "verified"}}} =
        Hub.pair(ctx.hub, code, %{
          "publicKey" => a.jwk,
          "app" => @app,
          "attestation" => a.evidence
        })

      {:ok, r} = Mobile.announce(ctx.hub, dev, [android_card()], ctx.announce)
      assert [%{attested: false}] = r.accepted
    end
  end

  describe "key rotation" do
    setup do
      ctx = start([])
      {:ok, code} = Hub.create_pairing(ctx.hub)
      old = Proof.generate(:p256)
      {_, jwk} = Proof.jwk_of(old)
      {:ok, %{device_id: dev, token: token}} = Hub.pair(ctx.hub, code, %{"publicKey" => jwk})
      Map.merge(ctx, %{dev: dev, token: token, old: old, old_jwk: jwk})
    end

    defp rotation_proof(new, dev, old_jwk, extra \\ %{}) do
      claims =
        Map.merge(
          %{
            "deviceId" => dev,
            "jkt" => old_jwk && Proof.thumbprint(old_jwk),
            "iat" => System.system_time(:second)
          },
          extra
        )

      Proof.sign(%{"typ" => "uapg-key-rotate+jwt"}, claims, new)
    end

    test "a proof by the new key replaces key and token, keeping the device", ctx do
      new = Proof.generate(:ed25519)
      {_, new_jwk} = Proof.jwk_of(new)

      assert {:ok, %{token: t2}} =
               Hub.rotate_key(
                 ctx.hub,
                 ctx.dev,
                 new_jwk,
                 rotation_proof(new, ctx.dev, ctx.old_jwk)
               )

      assert {:error, :unauthorized} = Hub.authenticate(ctx.hub, ctx.token)
      assert {:ok, dev, ^new_jwk} = Hub.authenticate(ctx.hub, t2)
      assert dev == ctx.dev
    end

    test "refuses proofs by another key, for another device or old key, or stale", ctx do
      new = Proof.generate(:p256)
      {_, new_jwk} = Proof.jwk_of(new)
      other = Proof.generate(:p256)

      assert {:error, _} =
               Hub.rotate_key(
                 ctx.hub,
                 ctx.dev,
                 new_jwk,
                 rotation_proof(other, ctx.dev, ctx.old_jwk)
               )

      assert {:error, {:claim, "deviceId"}} =
               Hub.rotate_key(
                 ctx.hub,
                 ctx.dev,
                 new_jwk,
                 rotation_proof(new, "dev_other", ctx.old_jwk)
               )

      assert {:error, {:claim, "jkt"}} =
               Hub.rotate_key(ctx.hub, ctx.dev, new_jwk, rotation_proof(new, ctx.dev, new_jwk))

      assert {:error, :stale} =
               Hub.rotate_key(
                 ctx.hub,
                 ctx.dev,
                 new_jwk,
                 rotation_proof(new, ctx.dev, ctx.old_jwk, %{"iat" => 1})
               )

      assert {:ok, _, _} = Hub.authenticate(ctx.hub, ctx.token)
    end
  end

  test "a device-bound pairing code re-pairs the same device with a new key, keeping its cards" do
    ctx = start([])
    {:ok, code} = Hub.create_pairing(ctx.hub)
    {:ok, %{device_id: dev, token: t1}} = Hub.pair(ctx.hub, code, %{"name" => "Pixel"})
    {:ok, _} = Mobile.announce(ctx.hub, dev, [android_card()], ctx.announce)

    assert {:error, :unknown_device} = Hub.create_pairing(ctx.hub, device_id: "dev_nope")
    {:ok, code2} = Hub.create_pairing(ctx.hub, device_id: dev)
    {_, jwk} = Proof.jwk_of(Proof.generate(:ed25519))

    assert {:ok, %{device_id: ^dev, token: t2, key_bound: true}} =
             Hub.pair(ctx.hub, code2, %{"name" => "Pixel (new)", "publicKey" => jwk})

    assert {:error, :unauthorized} = Hub.authenticate(ctx.hub, t1)
    assert {:ok, ^dev, ^jwk} = Hub.authenticate(ctx.hub, t2)

    assert [%{device_id: ^dev, name: "Pixel (new)", apps: [{@app, :verified}]}] =
             Hub.devices(ctx.hub)
  end

  describe "signed cards" do
    setup do
      key = Proof.generate(:p256)
      signer = "did:web:notes.example"
      kid = signer <> "#cards-2026"
      did = CardSignature.did_document(signer, kid, key)
      ctx = start([])
      {:ok, code} = Hub.create_pairing(ctx.hub)
      {:ok, %{device_id: dev}} = Hub.pair(ctx.hub, code, %{})
      Map.merge(ctx, %{key: key, signer: signer, kid: kid, did: did, dev: dev})
    end

    test "a valid signature is reported; a tampered card is rejected", ctx do
      signed = CardSignature.sign(android_card(), ctx.signer, ctx.kid, ctx.key)
      opts = ctx.announce ++ [did_documents: %{"notes.example" => ctx.did}]

      {:ok, r} = Mobile.announce(ctx.hub, ctx.dev, [signed], opts)
      assert [%{signed_by: "did:web:notes.example"}] = r.accepted

      tampered = put_in(signed, ["functions", Access.at(0), "description"], "Delete everything")
      {:ok, r} = Mobile.announce(ctx.hub, ctx.dev, [tampered], opts)
      assert [%{reasons: [{:bad_signature, :bad_signature}]}] = r.rejected
    end

    test "require_signed rejects unsigned cards", ctx do
      {:ok, r} =
        Mobile.announce(
          ctx.hub,
          ctx.dev,
          [android_card()],
          ctx.announce ++ [require_signed: true]
        )

      assert [%{reasons: [:unsigned]}] = r.rejected
    end

    test "the did.json is fetched from the signer's host", ctx do
      signed = CardSignature.sign(android_card(), ctx.signer, ctx.kid, ctx.key)

      site =
        Stub.start(
          Map.put(link_routes(), {"GET", "/.well-known/did.json"}, fn _, _ ->
            Stub.json(200, ctx.did)
          end)
        )

      {:ok, r} =
        Mobile.announce(ctx.hub, ctx.dev, [signed], resolve: fn _ -> site.url end, timeout: 1_000)

      assert [%{signed_by: "did:web:notes.example", trust: :verified}] = r.accepted
      assert Stub.hits(site, {"GET", "/.well-known/did.json"}) == 1
    end
  end
end
