defmodule Uapg.Mobile.Attestation.AppAttest do
  @moduledoc """
  App Attest attestation objects (`"apple-appattest"`), following Apple's
  [Validating apps that connect to your server](https://developer.apple.com/documentation/devicecheck/validating-apps-that-connect-to-your-server).

  Evidence: `%{"format" => "apple-appattest", "keyId" => base64,
  "attestation" => base64 CBOR}` from `DCAppAttestService.generateKey()` and
  `attestKey(_:clientDataHash:)`, where `clientDataHash` is SHA-256 of the
  32-byte challenge (`Uapg.Mobile.Attestation.challenge/3`).

  The App Attest key is a second key, kept in the Secure Enclave and usable
  only for App Attest. It is bound to the device's request key through the
  challenge, which contains that key's thumbprint.
  """

  alias Uapg.Mobile.Attestation
  alias Uapg.Mobile.Attestation.X509
  alias Uapg.Mobile.{Cbor, Der}

  @nonce_oid {1, 2, 840, 113_635, 100, 8, 2}
  @prod "appattest" <> <<0, 0, 0, 0, 0, 0, 0>>
  @dev "appattestdevelop"

  @spec verify(map(), String.t(), binary(), map()) ::
          {:ok, Attestation.result()} | {:error, term()}
  def verify(%{"keyId" => kid64, "attestation" => att64}, "ios:" <> app_id = app, challenge, p)
      when is_binary(kid64) and is_binary(att64) do
    with {:ok, key_id} <- b64(kid64),
         {:ok, att} <- b64(att64),
         {:ok,
          %{
            "fmt" => "apple-appattest",
            "attStmt" => %{"x5c" => [_ | _] = x5c},
            "authData" => auth
          }} <-
           Cbor.decode(att),
         {:ok, anchor} <- X509.verify_chain(x5c, p.apple_roots, Attestation.now(p)),
         [leaf | _] = x5c,
         nonce = :crypto.hash(:sha256, auth <> :crypto.hash(:sha256, challenge)),
         :ok <- nonce(leaf, nonce),
         {:ok, point} <- X509.ec_point(leaf),
         true <- :crypto.hash(:sha256, point) == key_id || {:error, :key_id_mismatch},
         {:ok, a} <- auth_data(auth),
         true <- a.rp_id_hash == :crypto.hash(:sha256, app_id) || {:error, :app_mismatch},
         true <- a.counter == 0 || {:error, :counter_not_zero},
         {:ok, env} <- environment(a.aaguid, p.apple_environment),
         true <- a.credential_id == key_id || {:error, :credential_mismatch} do
      r =
        %{
          format: "apple-appattest",
          app_ref: app,
          level: :secure_enclave,
          environment: env,
          key_id: kid64
        }
        |> put_if(:validation_category, a.extensions["apple_validation_category_01"])
        |> put_if(:bundle_version, a.extensions["apple_bundle_version_01"])

      if anchor == :trusted, do: {:ok, r}, else: {:error, {:untrusted_root, r}}
    else
      {:error, _} = e -> e
      {:ok, _} -> {:error, :malformed}
      _ -> {:error, :malformed}
    end
  end

  def verify(%{"keyId" => _}, _app, _challenge, _p), do: {:error, :app_mismatch}
  def verify(_, _, _, _), do: {:error, :malformed}

  # The credCert extension is SEQUENCE { [1] EXPLICIT OCTET STRING nonce }.
  defp nonce(leaf, want) do
    with ext when is_binary(ext) <- X509.extension(leaf, @nonce_oid),
         {:ok, {:universal, true, 16, body}} <- Der.decode(ext),
         {:ok, [{:context, true, 1, inner}]} <- Der.children(body),
         {:ok, {:universal, false, 4, ^want}} <- Der.decode(inner) do
      :ok
    else
      _ -> {:error, :nonce_mismatch}
    end
  end

  # rpIdHash(32) flags(1) counter(4) aaguid(16) credIdLen(2) credId, then the
  # COSE key and, when flag ED (0x80) is set, an extensions map.
  defp auth_data(
         <<rp::binary-32, flags, counter::32, aaguid::binary-16, len::16, cred::binary-size(len),
           rest::binary>>
       ) do
    with {:ok, _cose, rest} <- Cbor.decode_prefix(rest) do
      ext =
        case {Bitwise.band(flags, 0x80), Cbor.decode(rest)} do
          {0x80, {:ok, %{} = m}} -> m
          _ -> %{}
        end

      {:ok,
       %{rp_id_hash: rp, counter: counter, aaguid: aaguid, credential_id: cred, extensions: ext}}
    end
  end

  defp auth_data(_), do: {:error, :bad_auth_data}

  defp environment(@prod, env) when env in [:production, :any], do: {:ok, :production}
  defp environment(@dev, env) when env in [:development, :any], do: {:ok, :development}
  defp environment(_, _), do: {:error, :wrong_environment}

  defp put_if(m, _k, nil), do: m
  defp put_if(m, k, v), do: Map.put(m, k, v)

  defp b64(s) do
    case Base.decode64(s) do
      {:ok, b} -> {:ok, b}
      :error -> {:error, :malformed}
    end
  end
end
