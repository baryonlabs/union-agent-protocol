defmodule Uapg.Mobile.AttestationTest do
  use ExUnit.Case, async: true

  alias Uapg.Mobile.Attestation
  alias Uapg.Mobile.Attestation.{AndroidKey, PlayIntegrity, X509}
  alias Uapg.Test.AttestFixtures, as: F

  @pkg "dev.baryonlabs.uapg_notes"
  @app "android:" <> @pkg

  setup do
    {_k, jwk, _} = key = F.p256()
    ch = Attestation.challenge("pair", Attestation.code_binding("ABCD-EFGH"), jwk)
    %{key: key, jwk: jwk, ch: ch}
  end

  describe "challenge" do
    test "binds purpose, binding and the key thumbprint", %{jwk: jwk, ch: ch} do
      assert byte_size(ch) == 32
      assert ch == Attestation.challenge("pair", Attestation.code_binding("abcd efgh"), jwk)
      refute ch == Attestation.challenge("rotate", Attestation.code_binding("ABCD-EFGH"), jwk)
      {_, other, _} = F.p256()
      refute ch == Attestation.challenge("pair", Attestation.code_binding("ABCD-EFGH"), other)
    end
  end

  describe "vendored roots" do
    test "Google's RSA and EC roots and Apple's root load" do
      assert length(Attestation.google_roots()) == 2
      assert [apple] = Attestation.apple_roots()

      assert :crypto.hash(:sha256, apple) |> Base.encode16() ==
               "1CB9823BA28BA6AD2D33A006941DE2AE4F513EF1D4E831B9F7E0FA7B6242C932"
    end
  end

  describe "android-key" do
    test "a TEE key for the app passes and reports what was proven", ctx do
      a = F.android(@pkg, ctx.ch, key: ctx.key)

      assert {:ok, r} =
               Attestation.verify(a.evidence, @app, ctx.jwk, ctx.ch, android_roots: [a.root])

      assert %{
               format: "android-key",
               app_ref: @app,
               level: :tee,
               boot: %{locked: true, state: :verified}
             } = r

      assert r.signing_digests == [Base.encode16(a.digest, case: :lower)]
    end

    test "a chain not anchored in a trusted root is reported but fails", ctx do
      a = F.android(@pkg, ctx.ch, key: ctx.key)

      assert {:error, {:untrusted_root, %{level: :tee}}} =
               Attestation.verify(a.evidence, @app, ctx.jwk, ctx.ch)
    end

    test "rejects another challenge, key, package or a tampered chain", ctx do
      a = F.android(@pkg, ctx.ch, key: ctx.key)
      p = [android_roots: [a.root]]
      {_, other_jwk, _} = F.p256()

      assert {:error, :challenge_mismatch} =
               Attestation.verify(a.evidence, @app, ctx.jwk, :crypto.hash(:sha256, "x"), p)

      assert {:error, :key_mismatch} = Attestation.verify(a.evidence, @app, other_jwk, ctx.ch, p)

      assert {:error, :package_mismatch} =
               Attestation.verify(a.evidence, "android:com.evil", ctx.jwk, ctx.ch, p)

      assert {:error, :app_mismatch} =
               Attestation.verify(a.evidence, "ios:T.b", ctx.jwk, ctx.ch, p)

      other = F.android(@pkg, ctx.ch, key: ctx.key)

      spliced = %{
        a.evidence
        | "chain" => [hd(a.evidence["chain"]), List.last(other.evidence["chain"])]
      }

      assert {:error, :bad_chain_signature} =
               Attestation.verify(spliced, @app, ctx.jwk, ctx.ch, p)
    end

    test "software keys only when allowed", ctx do
      a = F.android(@pkg, ctx.ch, key: ctx.key, level: 0, locked: false, boot_state: 2)
      p = [android_roots: [a.root]]
      assert {:error, :software_key} = Attestation.verify(a.evidence, @app, ctx.jwk, ctx.ch, p)

      assert {:ok, %{level: :software}} =
               Attestation.verify(a.evidence, @app, ctx.jwk, ctx.ch, p ++ [allow_software: true])
    end

    test "hardware keys need a locked, verified boot unless the policy relaxes it", ctx do
      a = F.android(@pkg, ctx.ch, key: ctx.key, level: 2, locked: false)
      p = [android_roots: [a.root]]
      assert {:error, :unverified_boot} = Attestation.verify(a.evidence, @app, ctx.jwk, ctx.ch, p)

      assert {:ok, %{level: :strongbox}} =
               Attestation.verify(
                 a.evidence,
                 @app,
                 ctx.jwk,
                 ctx.ch,
                 p ++ [require_verified_boot: false]
               )
    end

    test "revoked certificates fail", ctx do
      a = F.android(@pkg, ctx.ch, key: ctx.key)
      {:ok, inter} = a.evidence["chain"] |> List.last() |> Base.decode64()
      status = JSON.encode!(%{"entries" => %{X509.serial_hex(inter) => %{"status" => "REVOKED"}}})

      assert {:error, :revoked} =
               Attestation.verify(a.evidence, @app, ctx.jwk, ctx.ch,
                 android_roots: [a.root],
                 revoked: AndroidKey.revoked_serials(status)
               )
    end

    test "an app allowlist checks the signing certificate digest", ctx do
      a = F.android(@pkg, ctx.ch, key: ctx.key)

      colon =
        a.digest
        |> Base.encode16()
        |> String.graphemes()
        |> Enum.chunk_every(2)
        |> Enum.map_join(":", &Enum.join/1)

      p = [android_roots: [a.root]]

      assert {:ok, _} =
               Attestation.verify(
                 a.evidence,
                 @app,
                 ctx.jwk,
                 ctx.ch,
                 p ++ [apps: %{@app => [colon]}]
               )

      assert {:ok, _} =
               Attestation.verify(a.evidence, @app, ctx.jwk, ctx.ch, p ++ [apps: %{@app => []}])

      assert {:error, :signer_not_allowed} =
               Attestation.verify(
                 a.evidence,
                 @app,
                 ctx.jwk,
                 ctx.ch,
                 p ++ [apps: %{@app => [String.duplicate("ab", 32)]}]
               )

      assert {:error, :app_not_allowed} =
               Attestation.verify(
                 a.evidence,
                 @app,
                 ctx.jwk,
                 ctx.ch,
                 p ++ [apps: %{"android:x" => []}]
               )
    end

    test "expired chains fail", ctx do
      a = F.android(@pkg, ctx.ch, key: ctx.key)

      assert {:error, :certificate_expired} =
               Attestation.verify(a.evidence, @app, ctx.jwk, ctx.ch,
                 android_roots: [a.root],
                 now: ~U[2090-01-01 00:00:00Z]
               )
    end
  end

  describe "apple-appattest" do
    @team_app "ABCDE12345.dev.baryonlabs.uapgNotes"

    test "passes for the App ID and challenge", ctx do
      a = F.app_attest(@team_app, ctx.ch, extensions: %{"apple_validation_category_01" => 3})

      assert {:ok, r} =
               Attestation.verify(a.evidence, "ios:" <> @team_app, ctx.jwk, ctx.ch,
                 apple_roots: [a.root]
               )

      assert %{
               format: "apple-appattest",
               level: :secure_enclave,
               environment: :production,
               validation_category: 3
             } = r
    end

    test "checks nonce, App ID, counter, environment and root", ctx do
      p = [apple_roots: []]
      a = F.app_attest(@team_app, ctx.ch)

      assert {:error, {:untrusted_root, _}} =
               Attestation.verify(a.evidence, "ios:" <> @team_app, ctx.jwk, ctx.ch, p)

      check = fn opts, err, policy ->
        a = F.app_attest(@team_app, ctx.ch, opts)

        assert {:error, ^err} =
                 Attestation.verify(
                   a.evidence,
                   "ios:" <> @team_app,
                   ctx.jwk,
                   ctx.ch,
                   [apple_roots: [a.root]] ++ policy
                 )
      end

      check.([nonce: :crypto.hash(:sha256, "other")], :nonce_mismatch, [])
      check.([rp_app_id: "OTHER.app"], :app_mismatch, [])
      check.([counter: 1], :counter_not_zero, [])
      check.([aaguid: "appattestdevelop"], :wrong_environment, apple_environment: :production)

      a = F.app_attest(@team_app, ctx.ch)

      assert {:error, :nonce_mismatch} =
               Attestation.verify(
                 a.evidence,
                 "ios:" <> @team_app,
                 ctx.jwk,
                 :crypto.hash(:sha256, "x"),
                 apple_roots: [a.root]
               )
    end
  end

  describe "play-integrity" do
    test "checks the decoded verdict the owner's decoder returns", ctx do
      good = %{
        "requestDetails" => %{
          "requestPackageName" => @pkg,
          "requestHash" => Base.url_encode64(ctx.ch, padding: false)
        },
        "appIntegrity" => %{
          "appRecognitionVerdict" => "PLAY_RECOGNIZED",
          "packageName" => @pkg,
          "certificateSha256Digest" => [Base.url_encode64(<<1::256>>, padding: false)]
        },
        "deviceIntegrity" => %{"deviceRecognitionVerdict" => ["MEETS_DEVICE_INTEGRITY"]}
      }

      ev = %{"format" => "play-integrity", "token" => "opaque"}
      p = [play_integrity: fn "opaque", @pkg -> {:ok, good} end]

      assert {:ok, %{level: :play, signing_digests: [d]}} =
               Attestation.verify(ev, @app, ctx.jwk, ctx.ch, p)

      assert d == Base.encode16(<<1::256>>, case: :lower)

      assert {:error, :no_play_integrity_decoder} = Attestation.verify(ev, @app, ctx.jwk, ctx.ch)

      bad = put_in(good, ["deviceIntegrity", "deviceRecognitionVerdict"], [])
      assert {:error, :device_integrity} = PlayIntegrity.check(bad, @app, @pkg, ctx.ch)
      bad = put_in(good, ["appIntegrity", "appRecognitionVerdict"], "UNRECOGNIZED_VERSION")
      assert {:error, :app_not_recognized} = PlayIntegrity.check(bad, @app, @pkg, ctx.ch)
      assert {:error, :challenge_mismatch} = PlayIntegrity.check(good, @app, @pkg, <<0::256>>)
    end
  end

  test "unknown formats and junk are refused", ctx do
    assert {:error, :unsupported_format} =
             Attestation.verify(%{"format" => "x"}, @app, ctx.jwk, ctx.ch)

    assert {:error, :malformed} =
             Attestation.verify(
               %{"format" => "android-key", "chain" => ["%%"]},
               @app,
               ctx.jwk,
               ctx.ch
             )

    assert {:error, :malformed} =
             Attestation.verify(
               %{"format" => "apple-appattest", "keyId" => "AA==", "attestation" => "AA=="},
               "ios:a.b",
               ctx.jwk,
               ctx.ch
             )

    assert {:error, :malformed} = Attestation.verify("junk", @app, ctx.jwk, ctx.ch)
  end
end
