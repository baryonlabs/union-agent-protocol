defmodule Uapg.Mobile.ProofTest do
  use ExUnit.Case, async: true
  alias Uapg.Mobile.Proof

  defp req(body \\ ~s({"a":1})),
    do: %{method: "POST", url: "https://gw.example/uapg/mobile/rpc", token: "tok", body: body}

  defp proof(key, overrides \\ %{}, header \\ %{"typ" => "dpop+jwt"}) do
    r = req()

    claims =
      Map.merge(
        %{
          "jti" => "jti-123456",
          "htm" => r.method,
          "htu" => r.url,
          "iat" => System.system_time(:second),
          "ath" => Proof.digest(r.token),
          "bh" => Proof.digest(r.body)
        },
        overrides
      )

    Proof.sign(header, claims, key)
  end

  for alg <- [:ed25519, :p256] do
    test "#{alg}: a good proof verifies and returns its jti" do
      key = Proof.generate(unquote(alg))
      {_, jwk} = Proof.jwk_of(key)
      assert {:ok, ^jwk} = Proof.public_jwk(jwk)
      assert {:ok, "jti-123456"} = Proof.verify_request(proof(key), jwk, req())
    end

    test "#{alg}: tampering is caught" do
      key = Proof.generate(unquote(alg))
      {_, jwk} = Proof.jwk_of(key)
      {_, other} = Proof.jwk_of(Proof.generate(unquote(alg)))

      assert {:error, {:claim, "bh"}} = Proof.verify_request(proof(key), jwk, req(~s({"a":2})))

      assert {:error, {:claim, "htu"}} =
               Proof.verify_request(proof(key, %{"htu" => "https://evil/"}), jwk, req())

      assert {:error, {:claim, "ath"}} =
               Proof.verify_request(proof(key), jwk, %{req() | token: "stolen"})

      assert {:error, :stale} = Proof.verify_request(proof(key, %{"iat" => 1}), jwk, req())

      assert {:error, :bad_typ} =
               Proof.verify_request(proof(key, %{}, %{"typ" => "jwt"}), jwk, req())

      # Signed by another key: fails on the signature or on the header key.
      assert {:error, _} = Proof.verify_request(proof(key), other, req())

      [h, p, sig] = String.split(proof(key), ".")
      forged = Base.url_encode64(JSON.encode!(%{"htm" => "POST"}), padding: false)

      assert {:error, :bad_signature} =
               Proof.verify(h <> "." <> forged <> "." <> sig, jwk, "dpop+jwt")

      assert {:error, :malformed} = Proof.verify(h <> "." <> p, jwk, "dpop+jwt")
    end
  end

  test "rejects unsupported keys and alg confusion" do
    assert {:error, :unsupported_key} =
             Proof.public_jwk(%{"kty" => "RSA", "n" => "x", "e" => "AQAB"})

    assert {:error, :unsupported_key} =
             Proof.public_jwk(%{"kty" => "OKP", "crv" => "Ed25519", "x" => "short"})

    {_, ec} = Proof.jwk_of(Proof.generate(:p256))
    ed = Proof.generate(:ed25519)
    # An EdDSA-signed token checked against a P-256 key.
    assert {:error, _} = Proof.verify(proof(ed), ec, "dpop+jwt")
    # A JWK whose point is not on the curve does not crash verification.
    bad = %{ec | "x" => Base.url_encode64(<<1::256>>, padding: false)}
    assert {:error, _} = Proof.verify(proof(Proof.generate(:p256)), bad, "dpop+jwt")
  end

  test "thumbprints follow RFC 7638's example" do
    # RFC 8037 appendix A.3: the Ed25519 example key's thumbprint.
    jwk = %{
      "kty" => "OKP",
      "crv" => "Ed25519",
      "x" => "11qYAYKxCrfVS_7TyWQHOg7hcvPapiMlrwIaaPcHURo"
    }

    assert Proof.thumbprint(jwk) == "kPrK_qmxVWaYVA9wwBF6Iuo3vVzz7TxHCTwXBygrS4k"
  end

  test "receipts bind the decision to the invocation and its arguments" do
    key = Proof.generate(:p256)
    {_, jwk} = Proof.jwk_of(key)
    hash = Proof.arguments_hash(%{"b" => [1, %{"y" => 2, "x" => 1}], "a" => "é"})
    assert hash == Proof.arguments_hash(%{"a" => "é", "b" => [1, %{"x" => 1, "y" => 2}]})
    now = System.system_time(:second)

    r = fn claims ->
      Proof.sign(
        %{"typ" => "uapg-receipt+jwt"},
        Map.merge(
          %{
            "invocationId" => "inv1",
            "argumentsHash" => hash,
            "decision" => "approved",
            "iat" => now
          },
          claims
        ),
        key
      )
    end

    assert {:ok, :approved, _} = Proof.verify_receipt(r.(%{}), jwk, "inv1", hash)

    assert {:ok, :declined, _} =
             Proof.verify_receipt(r.(%{"decision" => "declined"}), jwk, "inv1", hash)

    assert {:error, {:claim, "invocationId"}} = Proof.verify_receipt(r.(%{}), jwk, "inv2", hash)

    assert {:error, {:claim, "argumentsHash"}} =
             Proof.verify_receipt(r.(%{}), jwk, "inv1", "other")

    assert {:error, :stale} = Proof.verify_receipt(r.(%{"iat" => now - 3600}), jwk, "inv1", hash)

    assert {:error, :bad_decision} =
             Proof.verify_receipt(r.(%{"decision" => "maybe"}), jwk, "inv1", hash)
  end
end
