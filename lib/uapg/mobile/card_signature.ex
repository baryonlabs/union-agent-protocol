defmodule Uapg.Mobile.CardSignature do
  @moduledoc """
  Signed Mobile App Cards (draft 0.3 §3.2): the website that vouches for an
  app also vouches for what its card declares.

  The shape follows AI Catalog's signed Trust Manifests
  (`upstream/ai-catalog/docs/guides/adding-trust.md`): a `signature` object
  with `signer` (a `did:web` DID), `profile` `"did-web-v1"`, `issuedAt`,
  optional `expiresAt`, and a detached ES256 `jws` over the RFC 8785
  canonical form of the whole card without `signature.jws`. The protected
  header has `typ: "uapg-mobile-app-card+jws"` and `kid: "<signer>#<key>"`.

  The verifier fetches `https://<host>/.well-known/did.json`, requires the
  key to be a P-256 `publicKeyJwk` listed under `assertionMethod`, and
  requires the signer's host to be one of the card's `domains`, so only a
  domain the card claims can vouch for it.
  """

  alias Uapg.HTTP
  alias Uapg.Mobile.{Jcs, Proof}

  @typ "uapg-mobile-app-card+jws"
  @profile "did-web-v1"

  @doc """
  Sign `card` (a decoded card map) as `signer` (`"did:web:<host>"`) with the
  P-256 key `key` (`{:p256, priv, pub}`) under `kid` (`"<signer>#<fragment>"`).
  Options: `:issued_at`, `:expires_at` (`DateTime`).
  """
  @spec sign(map(), String.t(), String.t(), tuple(), keyword()) :: map()
  def sign(card, signer, kid, {:p256, _, _} = key, opts \\ []) do
    sig =
      %{
        "signer" => signer,
        "profile" => @profile,
        "issuedAt" => iso(Keyword.get(opts, :issued_at, DateTime.utc_now()))
      }
      |> then(fn s ->
        case opts[:expires_at] do
          nil -> s
          t -> Map.put(s, "expiresAt", iso(t))
        end
      end)

    unsigned = Map.put(card, "signature", sig)
    header = enc(JSON.encode!(%{"alg" => "ES256", "kid" => kid, "typ" => @typ}))
    input = header <> "." <> enc(Jcs.encode(unsigned))
    jws = header <> ".." <> enc(Proof.raw_signature(key, input))
    Map.put(unsigned, "signature", Map.put(sig, "jws", jws))
  end

  @doc "A minimal `did.json` for `signer` publishing `key` under `kid`, for sites and tests."
  @spec did_document(String.t(), String.t(), tuple()) :: map()
  def did_document(signer, kid, key) do
    {"ES256", jwk} = Proof.jwk_of(key)

    %{
      "@context" => ["https://www.w3.org/ns/did/v1"],
      "id" => signer,
      "verificationMethod" => [
        %{"id" => kid, "type" => "JsonWebKey2020", "controller" => signer, "publicKeyJwk" => jwk}
      ],
      "assertionMethod" => [kid]
    }
  end

  @doc """
  Verify a card map's signature. Returns `:unsigned`, `{:ok, signer}` or
  `{:error, reason}`. Options: `:resolve` and `:timeout` as for
  `Uapg.Mobile.Links.fetch/2`, `:did_documents` (`%{host => doc}`, skips
  fetching), `:now`.
  """
  @spec verify(map(), keyword()) :: :unsigned | {:ok, String.t()} | {:error, term()}
  def verify(card, opts \\ [])

  def verify(%{"signature" => %{"jws" => jws, "signer" => signer} = sig} = card, opts)
      when is_binary(jws) and is_binary(signer) do
    now = Keyword.get(opts, :now, DateTime.utc_now())

    with "did-web-v1" <- sig["profile"] || {:error, :unsupported_profile},
         {:ok, host} <- did_web_host(signer),
         true <- host in domains(card) || {:error, :signer_not_a_card_domain},
         [h64, "", s64] <- String.split(jws, "."),
         {:ok, header} <- decode_json(h64),
         %{"alg" => "ES256", "typ" => @typ, "kid" => kid} when is_binary(kid) <- header,
         true <- String.starts_with?(kid, signer <> "#") || {:error, :kid_not_signer},
         :ok <- times(sig, now),
         {:ok, doc} <- did_document_for(host, opts),
         {:ok, jwk} <- assertion_key(doc, signer, kid),
         unsigned = Map.put(card, "signature", Map.delete(sig, "jws")),
         input = h64 <> "." <> enc(Jcs.encode(unsigned)),
         {:ok, s} <- b64(s64),
         :ok <- check(input, s, jwk) do
      {:ok, signer}
    else
      {:error, _} = e -> e
      _ -> {:error, :malformed_signature}
    end
  end

  def verify(%{"signature" => _}, _opts), do: {:error, :malformed_signature}
  def verify(_card, _opts), do: :unsigned

  @doc "`did:web:<host>` (port percent-encoded, no path) to its host."
  @spec did_web_host(String.t()) :: {:ok, String.t()} | {:error, :unsupported_did}
  def did_web_host("did:web:" <> rest) do
    host = rest |> String.replace("%3A", ":") |> String.replace("%3a", ":") |> String.downcase()

    if host != "" and not String.contains?(rest, [":", "/", "@", "?", "#"]) and
         Regex.match?(~r/^[a-z0-9.-]+(:[0-9]{1,5})?$/, host),
       do: {:ok, host},
       else: {:error, :unsupported_did}
  end

  def did_web_host(_), do: {:error, :unsupported_did}

  defp domains(%{"domains" => d}) when is_list(d),
    do: Enum.map(d, &String.downcase(to_string(&1)))

  defp domains(_), do: []

  defp times(sig, now) do
    with {:ok, issued, _} <- DateTime.from_iso8601(to_string(sig["issuedAt"])),
         :ok <- not_future(issued, now) do
      case sig["expiresAt"] do
        nil ->
          :ok

        e ->
          case DateTime.from_iso8601(to_string(e)) do
            {:ok, exp, _} ->
              if DateTime.compare(exp, now) == :gt, do: :ok, else: {:error, :expired}

            _ ->
              {:error, :malformed_signature}
          end
      end
    else
      {:error, :not_yet_valid} = e -> e
      _ -> {:error, :malformed_signature}
    end
  end

  defp not_future(issued, now) do
    if DateTime.compare(issued, DateTime.add(now, 60)) == :gt,
      do: {:error, :not_yet_valid},
      else: :ok
  end

  defp did_document_for(host, opts) do
    case Keyword.get(opts, :did_documents) do
      %{} = docs ->
        fetch_result(Map.get(docs, host))

      nil ->
        resolve = Keyword.get(opts, :resolve, &("https://" <> &1))
        base = resolve.(host)

        with {:ok, 200, _h, body} <-
               HTTP.get(base <> "/.well-known/did.json", [],
                 timeout: Keyword.get(opts, :timeout, 5_000)
               ),
             {:ok, %{} = doc} <- JSON.decode(body) do
          {:ok, doc}
        else
          _ -> {:error, :did_unavailable}
        end
    end
  end

  defp fetch_result(%{} = doc), do: {:ok, doc}
  defp fetch_result(_), do: {:error, :did_unavailable}

  # The key must be a verification method of this DID and authorized for assertions.
  defp assertion_key(%{"id" => signer} = doc, signer, kid) do
    frag = String.replace_prefix(kid, signer, "")
    same = fn id -> id == kid or id == frag end

    authorized =
      Enum.any?(List.wrap(doc["assertionMethod"]), fn
        id when is_binary(id) -> same.(id)
        %{"id" => id} -> same.(id)
        _ -> false
      end)

    method =
      Enum.find(
        List.wrap(doc["verificationMethod"]) ++
          Enum.filter(List.wrap(doc["assertionMethod"]), &is_map/1),
        &(is_map(&1) and same.(&1["id"]))
      )

    case {authorized, method} do
      {true, %{"publicKeyJwk" => %{"kty" => "EC", "crv" => "P-256"} = jwk}} ->
        Proof.public_jwk(jwk)

      {true, _} ->
        {:error, :unsupported_key}

      _ ->
        {:error, :key_not_authorized}
    end
  end

  defp assertion_key(_doc, _signer, _kid), do: {:error, :did_mismatch}

  defp check(input, sig, jwk) do
    case Proof.verify_signature("ES256", jwk, input, sig) do
      :ok -> :ok
      _ -> {:error, :bad_signature}
    end
  end

  defp decode_json(s) do
    with {:ok, b} <- b64(s),
         {:ok, %{} = m} <- JSON.decode(b),
         do: {:ok, m},
         else: (_ -> {:error, :malformed_signature})
  end

  defp b64(s) do
    case Base.url_decode64(s, padding: false) do
      {:ok, b} -> {:ok, b}
      :error -> {:error, :malformed_signature}
    end
  end

  defp iso(%DateTime{} = t), do: t |> DateTime.truncate(:second) |> DateTime.to_iso8601()
  defp enc(b), do: Base.url_encode64(b, padding: false)
end
