defmodule Uapg.Mobile.Proof do
  @moduledoc """
  Device-bound proofs (Mobile Extension draft 0.2, §8.2): the device's key
  signs each request and each approval it reports.

    * Request proofs are DPoP proof JWTs (RFC 9449 §4.2: `typ: dpop+jwt`,
      `alg`, `jwk` header; `jti`, `htm`, `htu`, `iat`, `ath` claims) with one
      added claim, `bh`: base64url SHA-256 of the request body, so a proof
      cannot be replayed with a different body.
    * Approval receipts are JWS (`typ: uapg-receipt+jwt`) over
      `invocationId`, `argumentsHash`, `decision`, `iat`.

  Algorithms: `ES256` (P-256, what Android Keystore and the Secure Enclave
  hold) and `EdDSA` (Ed25519, RFC 8037). Verification uses `:crypto` only.
  Private keys never reach the gateway; `sign/3` exists for tests and
  Elixir-based bridges.
  """

  @skew_s 60

  @type jwk :: map()

  # --- keys ----------------------------------------------------------------

  @doc "Check a public JWK is one we accept, and return it with only its public members."
  @spec public_jwk(term()) :: {:ok, jwk()} | {:error, :unsupported_key}
  def public_jwk(%{"kty" => "EC", "crv" => "P-256", "x" => x, "y" => y})
      when is_binary(x) and is_binary(y) do
    with {:ok, <<_::binary-32>>} <- b64(x), {:ok, <<_::binary-32>>} <- b64(y) do
      {:ok, %{"kty" => "EC", "crv" => "P-256", "x" => x, "y" => y}}
    else
      _ -> {:error, :unsupported_key}
    end
  end

  def public_jwk(%{"kty" => "OKP", "crv" => "Ed25519", "x" => x}) when is_binary(x) do
    case b64(x) do
      {:ok, <<_::binary-32>>} -> {:ok, %{"kty" => "OKP", "crv" => "Ed25519", "x" => x}}
      _ -> {:error, :unsupported_key}
    end
  end

  def public_jwk(_), do: {:error, :unsupported_key}

  @doc "RFC 7638 JWK thumbprint (base64url SHA-256)."
  @spec thumbprint(jwk()) :: String.t()
  def thumbprint(%{"kty" => "EC"} = k),
    do: digest(~s({"crv":"#{k["crv"]}","kty":"EC","x":"#{k["x"]}","y":"#{k["y"]}"}))

  def thumbprint(%{"kty" => "OKP"} = k),
    do: digest(~s({"crv":"#{k["crv"]}","kty":"OKP","x":"#{k["x"]}"}))

  @doc "base64url (no padding) SHA-256 of `data`."
  @spec digest(iodata()) :: String.t()
  def digest(data), do: Base.url_encode64(:crypto.hash(:sha256, data), padding: false)

  @doc """
  Hash of invocation arguments as the gateway sends them (`argumentsHash`):
  SHA-256 of the canonical JSON (object keys sorted, no whitespace).
  """
  @spec arguments_hash(term()) :: String.t()
  def arguments_hash(args), do: args |> canonical() |> digest()

  @doc false
  def canonical(m) when is_map(m) do
    inner =
      m
      |> Enum.sort_by(fn {k, _} -> to_string(k) end)
      |> Enum.map_join(",", fn {k, v} -> JSON.encode!(to_string(k)) <> ":" <> canonical(v) end)

    "{" <> inner <> "}"
  end

  def canonical(l) when is_list(l), do: "[" <> Enum.map_join(l, ",", &canonical/1) <> "]"
  def canonical(v), do: JSON.encode!(v)

  # --- request proofs ------------------------------------------------------

  @doc """
  Verify a request proof against the device's registered key.

  `req` has `:method`, `:url` (the URL the device used, without query or
  fragment), `:token` (the bearer token, for `ath`), `:body`. Returns the
  proof's `jti` so the caller can reject reuse.
  """
  @spec verify_request(String.t(), jwk(), map(), keyword()) ::
          {:ok, String.t()} | {:error, term()}
  def verify_request(proof, jwk, req, opts \\ []) do
    now = Keyword.get(opts, :now, System.system_time(:second))

    with {:ok, header, claims} <- verify(proof, jwk, "dpop+jwt"),
         :ok <- same_key(header, jwk),
         :ok <- claim(claims, "htm", req.method),
         :ok <- claim(claims, "htu", req.url),
         :ok <- claim(claims, "ath", digest(req.token)),
         :ok <- claim(claims, "bh", digest(req.body)),
         :ok <- fresh(claims, now),
         %{"jti" => jti} when is_binary(jti) and byte_size(jti) in 8..128 <- claims do
      {:ok, jti}
    else
      {:error, _} = e -> e
      _ -> {:error, :bad_jti}
    end
  end

  # The header's jwk must be the key registered at pairing.
  defp same_key(%{"jwk" => k}, jwk) do
    case public_jwk(k) do
      {:ok, k} -> if thumbprint(k) == thumbprint(jwk), do: :ok, else: {:error, :wrong_key}
      e -> e
    end
  end

  defp same_key(_, _), do: {:error, :missing_jwk}

  # --- approval receipts -----------------------------------------------------

  @doc """
  Verify an approval receipt for `invocation_id` whose arguments hash to
  `args_hash`. Returns `:approved` or `:declined`.
  """
  @spec verify_receipt(String.t(), jwk(), String.t(), String.t(), keyword()) ::
          {:ok, :approved | :declined, map()} | {:error, term()}
  def verify_receipt(receipt, jwk, invocation_id, args_hash, opts \\ []) do
    now = Keyword.get(opts, :now, System.system_time(:second))
    max_age = Keyword.get(opts, :max_age_s, 600)

    with {:ok, _header, claims} <- verify(receipt, jwk, "uapg-receipt+jwt"),
         :ok <- claim(claims, "invocationId", invocation_id),
         :ok <- claim(claims, "argumentsHash", args_hash),
         %{"iat" => iat} when is_integer(iat) <- claims,
         true <- iat <= now + @skew_s and iat >= now - max_age do
      case claims["decision"] do
        "approved" -> {:ok, :approved, claims}
        "declined" -> {:ok, :declined, claims}
        _ -> {:error, :bad_decision}
      end
    else
      {:error, _} = e -> e
      _ -> {:error, :stale}
    end
  end

  # --- JWS -------------------------------------------------------------------

  @doc "Verify a compact JWS with `jwk` and check its `typ`. Returns header and claims."
  @spec verify(String.t(), jwk(), String.t()) :: {:ok, map(), map()} | {:error, term()}
  def verify(jws, jwk, typ) when is_binary(jws) do
    with [h64, p64, s64] <- String.split(jws, "."),
         {:ok, header} <- decode_part(h64),
         {:ok, claims} <- decode_part(p64),
         {:ok, sig} <- b64(s64),
         ^typ <- header["typ"] || {:error, :bad_typ},
         :ok <- safe_check_sig(header["alg"], jwk, h64 <> "." <> p64, sig) do
      {:ok, header, claims}
    else
      {:error, _} = e -> e
      t when is_binary(t) -> {:error, :bad_typ}
      _ -> {:error, :malformed}
    end
  end

  def verify(_, _, _), do: {:error, :malformed}

  @doc "Check a raw JWS signature (`ES256` raw r||s, or `EdDSA`) over `input` with `jwk`."
  @spec verify_signature(String.t(), jwk(), binary(), binary()) :: :ok | {:error, term()}
  def verify_signature(alg, jwk, input, sig), do: safe_check_sig(alg, jwk, input, sig)

  # :crypto raises on keys that are not valid curve points.
  defp safe_check_sig(alg, jwk, input, sig) do
    check_sig(alg, jwk, input, sig)
  rescue
    _ -> {:error, :bad_signature}
  end

  defp check_sig("ES256", %{"kty" => "EC", "crv" => "P-256", "x" => x, "y" => y}, input, sig)
       when byte_size(sig) == 64 do
    <<r::binary-32, s::binary-32>> = sig
    {:ok, xb} = b64(x)
    {:ok, yb} = b64(y)

    der = :public_key.der_encode(:"ECDSA-Sig-Value", {:"ECDSA-Sig-Value", int(r), int(s)})

    if :crypto.verify(:ecdsa, :sha256, input, der, [<<4>> <> xb <> yb, :secp256r1]),
      do: :ok,
      else: {:error, :bad_signature}
  end

  defp check_sig("EdDSA", %{"kty" => "OKP", "crv" => "Ed25519", "x" => x}, input, sig) do
    {:ok, pub} = b64(x)

    if :crypto.verify(:eddsa, :none, input, sig, [pub, :ed25519]),
      do: :ok,
      else: {:error, :bad_signature}
  end

  defp check_sig(_alg, _jwk, _input, _sig), do: {:error, :alg_mismatch}

  @doc """
  Sign a compact JWS. `key` is `{:ed25519, priv, pub}` or `{:p256, priv, pub}`
  (raw keys as `:crypto.generate_key/2` returns them). For tests and
  Elixir bridges; a phone signs with its platform key store.
  """
  @spec sign(map(), map(), tuple()) :: String.t()
  def sign(header, claims, key) do
    {alg, jwk} = jwk_of(key)
    header = header |> Map.put("alg", alg) |> Map.put_new("jwk", jwk)
    input = enc(JSON.encode!(header)) <> "." <> enc(JSON.encode!(claims))
    input <> "." <> enc(raw_sig(key, input))
  end

  @doc "Generate a key pair for tests: `{:ed25519 | :p256, priv, pub}`."
  def generate(:ed25519) do
    {pub, priv} = :crypto.generate_key(:eddsa, :ed25519)
    {:ed25519, priv, pub}
  end

  def generate(:p256) do
    {pub, priv} = :crypto.generate_key(:ecdh, :secp256r1)
    {:p256, priv, pub}
  end

  @doc "The public JWK for a key from `generate/1`."
  def jwk_of({:ed25519, _priv, pub}),
    do: {"EdDSA", %{"kty" => "OKP", "crv" => "Ed25519", "x" => enc(pub)}}

  def jwk_of({:p256, _priv, <<4, x::binary-32, y::binary-32>>}),
    do: {"ES256", %{"kty" => "EC", "crv" => "P-256", "x" => enc(x), "y" => enc(y)}}

  @doc "The raw JWS signature of `input` with a key from `generate/1`."
  def raw_signature(key, input), do: raw_sig(key, input)

  defp raw_sig({:ed25519, priv, _}, input),
    do: :crypto.sign(:eddsa, :none, input, [priv, :ed25519])

  defp raw_sig({:p256, priv, _}, input) do
    der = :crypto.sign(:ecdsa, :sha256, input, [priv, :secp256r1])
    {:"ECDSA-Sig-Value", r, s} = :public_key.der_decode(:"ECDSA-Sig-Value", der)
    <<r::unsigned-big-256, s::unsigned-big-256>>
  end

  # --- helpers ---------------------------------------------------------------

  defp claim(claims, name, expected) do
    if Map.get(claims, name) == expected, do: :ok, else: {:error, {:claim, name}}
  end

  defp fresh(%{"iat" => iat}, now) when is_integer(iat) do
    if abs(now - iat) <= @skew_s, do: :ok, else: {:error, :stale}
  end

  defp fresh(_, _), do: {:error, :stale}

  defp decode_part(p) do
    with {:ok, bin} <- b64(p), {:ok, %{} = m} <- JSON.decode(bin) do
      {:ok, m}
    else
      _ -> {:error, :malformed}
    end
  end

  defp b64(s) when is_binary(s) do
    case Base.url_decode64(s, padding: false) do
      {:ok, b} -> {:ok, b}
      :error -> {:error, :malformed}
    end
  end

  defp b64(_), do: {:error, :malformed}

  defp enc(b), do: Base.url_encode64(b, padding: false)
  defp int(b), do: :binary.decode_unsigned(b)
end
