defmodule Uapg.Mobile.CardSignatureTest do
  use ExUnit.Case, async: true

  alias Uapg.Mobile.{CardSignature, Jcs, Proof}
  import Uapg.Test.MobileFixtures

  @signer "did:web:notes.example"
  @kid @signer <> "#k1"

  setup do
    key = Proof.generate(:p256)
    %{key: key, docs: %{"notes.example" => CardSignature.did_document(@signer, @kid, key)}}
  end

  test "signs the JCS form of the card without the jws, as a detached ES256 JWS", ctx do
    signed = CardSignature.sign(android_card(), @signer, @kid, ctx.key)
    %{"signature" => %{"jws" => jws, "profile" => "did-web-v1", "signer" => @signer}} = signed
    [h, "", _s] = String.split(jws, ".")

    assert %{"alg" => "ES256", "kid" => @kid, "typ" => "uapg-mobile-app-card+jws"} =
             h |> Base.url_decode64!(padding: false) |> JSON.decode!()

    assert {:ok, @signer} = CardSignature.verify(signed, did_documents: ctx.docs)
    # Member order does not matter: JCS sorts.
    shuffled = signed |> Enum.reverse() |> Map.new()
    assert {:ok, @signer} = CardSignature.verify(shuffled, did_documents: ctx.docs)
    assert Jcs.encode(shuffled) == Jcs.encode(signed)
    assert :unsigned = CardSignature.verify(android_card())
  end

  test "rejects a signer outside the card's domains, a foreign kid, or an unauthorized key",
       ctx do
    other =
      CardSignature.sign(
        android_card(),
        "did:web:evil.example",
        "did:web:evil.example#k",
        ctx.key
      )

    assert {:error, :signer_not_a_card_domain} =
             CardSignature.verify(other, did_documents: ctx.docs)

    foreign = CardSignature.sign(android_card(), @signer, "did:web:evil.example#k", ctx.key)
    assert {:error, :kid_not_signer} = CardSignature.verify(foreign, did_documents: ctx.docs)

    signed = CardSignature.sign(android_card(), @signer, @kid, ctx.key)
    doc = Map.put(ctx.docs["notes.example"], "assertionMethod", [])

    assert {:error, :key_not_authorized} =
             CardSignature.verify(signed, did_documents: %{"notes.example" => doc})

    wrong = CardSignature.did_document(@signer, @kid, Proof.generate(:p256))

    assert {:error, :bad_signature} =
             CardSignature.verify(signed, did_documents: %{"notes.example" => wrong})

    assert {:error, :did_unavailable} = CardSignature.verify(signed, did_documents: %{})
  end

  test "checks issuedAt and expiresAt", ctx do
    exp =
      CardSignature.sign(android_card(), @signer, @kid, ctx.key,
        expires_at: ~U[2020-01-01 00:00:00Z]
      )

    assert {:error, :expired} = CardSignature.verify(exp, did_documents: ctx.docs)

    future =
      CardSignature.sign(android_card(), @signer, @kid, ctx.key,
        issued_at: ~U[2090-01-01 00:00:00Z]
      )

    assert {:error, :not_yet_valid} = CardSignature.verify(future, did_documents: ctx.docs)
  end

  test "did:web hosts" do
    assert {:ok, "notes.example"} = CardSignature.did_web_host("did:web:notes.example")
    assert {:ok, "localhost:8443"} = CardSignature.did_web_host("did:web:localhost%3A8443")
    assert {:error, _} = CardSignature.did_web_host("did:web:notes.example:users:alice")
    assert {:error, _} = CardSignature.did_web_host("did:key:z6Mk")
    assert {:error, _} = CardSignature.did_web_host("did:web:")
  end
end
