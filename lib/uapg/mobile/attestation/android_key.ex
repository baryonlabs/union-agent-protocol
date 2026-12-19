defmodule Uapg.Mobile.Attestation.AndroidKey do
  @moduledoc """
  Android Keystore key attestation (`"android-key"`), following
  [Verify hardware-backed key pairs with key attestation](https://developer.android.com/privacy-and-security/security-key-attestation)
  and the extension schema in
  [AOSP Key and ID attestation](https://source.android.com/docs/security/features/keystore/attestation#schema).

  Evidence: `%{"format" => "android-key", "chain" => [base64 DER, ...]}`,
  leaf first, as `KeyStore.getCertificateChain(alias)` returns it for a key
  generated with `setAttestationChallenge(challenge)`.

  Checks: the chain's signatures and validity; that it ends at a trusted
  root; no certificate is on the revocation list; the leaf key is the
  device key; the attestation challenge; the security level; the app
  package in `attestationApplicationId`; for hardware keys, a locked
  bootloader with verified boot.
  """

  alias Uapg.Mobile.Attestation
  alias Uapg.Mobile.Attestation.X509
  alias Uapg.Mobile.{Der, Proof}

  @oid {1, 3, 6, 1, 4, 1, 11129, 2, 1, 17}
  @levels %{0 => :software, 1 => :tee, 2 => :strongbox}
  @boot %{0 => :verified, 1 => :self_signed, 2 => :unverified, 3 => :failed}

  @spec verify(map(), String.t(), map(), binary(), map()) ::
          {:ok, Attestation.result()} | {:error, term()}
  def verify(%{"chain" => [_ | _] = chain64}, "android:" <> package = app, jwk, challenge, p) do
    with {:ok, chain} <- decode64(chain64),
         {:ok, anchor} <- X509.verify_chain(chain, p.android_roots, Attestation.now(p)),
         :ok <- not_revoked(chain, p.revoked),
         [leaf | _] = chain,
         :ok <- same_key(leaf, jwk),
         {:ok, kd} <- key_description(leaf),
         true <- kd.challenge == challenge || {:error, :challenge_mismatch},
         true <- (kd.level != :software or p.allow_software) || {:error, :software_key},
         true <- package in kd.packages || {:error, :package_mismatch},
         :ok <- boot(kd, p) do
      r = %{
        format: "android-key",
        app_ref: app,
        level: kd.level,
        signing_digests: kd.digests,
        boot: kd.boot,
        attestation_version: kd.version
      }

      if anchor == :trusted, do: {:ok, r}, else: {:error, {:untrusted_root, r}}
    else
      {:error, _} = e -> e
      _ -> {:error, :malformed}
    end
  end

  def verify(%{"chain" => _}, _app, _jwk, _challenge, _p), do: {:error, :app_mismatch}
  def verify(_, _, _, _, _), do: {:error, :malformed}

  @doc """
  Revoked or suspended serials from Google's status list
  (`https://android.googleapis.com/attestation/status`, JSON). Pass the
  result as the policy's `:revoked`.
  """
  @spec revoked_serials(map() | String.t()) :: MapSet.t()
  def revoked_serials(json) when is_binary(json), do: json |> JSON.decode!() |> revoked_serials()
  def revoked_serials(%{"entries" => e}) when is_map(e), do: e |> Map.keys() |> MapSet.new()
  def revoked_serials(_), do: MapSet.new()

  @doc """
  Parse a leaf certificate's KeyDescription. Exposed for diagnostics.
  """
  @spec key_description(binary()) :: {:ok, map()} | {:error, term()}
  def key_description(leaf) do
    with ext when is_binary(ext) <- X509.extension(leaf, @oid) || {:error, :no_attestation},
         {:ok, {:universal, true, 16, body}} <- Der.decode(ext),
         {:ok, [v, lvl, _kmv, _kml, ch, _uid, sw, hw | _]} <- Der.children(body),
         {:universal, _, 2, vb} <- v,
         {:universal, _, 10, lb} <- lvl,
         {:universal, _, 4, challenge} <- ch,
         {:ok, sw} <- auth_list(sw),
         {:ok, hw} <- auth_list(hw),
         {:ok, packages, digests} <- app_id(sw[709] || hw[709]) do
      {:ok,
       %{
         version: Der.int(vb),
         level: Map.get(@levels, Der.int(lb), :unknown),
         challenge: challenge,
         packages: packages,
         digests: digests,
         boot: root_of_trust(hw[704])
       }}
    else
      {:error, _} = e -> e
      _ -> {:error, :bad_key_description}
    end
  end

  defp auth_list({:universal, true, 16, body}) do
    with {:ok, items} <- Der.children(body) do
      {:ok, for({:context, true, tag, v} <- items, into: %{}, do: {tag, v})}
    end
  end

  defp auth_list(_), do: {:error, :bad_key_description}

  # attestationApplicationId: OCTET STRING holding
  # SEQUENCE { SET OF SEQUENCE { package OCTET STRING, version INTEGER },
  #            SET OF OCTET STRING (signing certificate SHA-256) }
  defp app_id(nil), do: {:error, :no_application_id}

  defp app_id(explicit) do
    with {:ok, {:universal, _, 4, inner}} <- Der.decode(explicit),
         {:ok, {:universal, true, 16, body}} <- Der.decode(inner),
         {:ok, [{:universal, true, 17, infos}, {:universal, true, 17, sigs} | _]} <-
           Der.children(body),
         {:ok, infos} <- Der.children(infos),
         {:ok, sigs} <- Der.children(sigs) do
      packages =
        for {:universal, true, 16, info} <- infos,
            {:ok, [{:universal, _, 4, name} | _]} <- [Der.children(info)],
            do: name

      {:ok, packages, for({:universal, _, 4, d} <- sigs, do: Base.encode16(d, case: :lower))}
    else
      _ -> {:error, :bad_application_id}
    end
  end

  # RootOfTrust ::= SEQUENCE { verifiedBootKey, deviceLocked BOOLEAN,
  #                            verifiedBootState ENUMERATED, ... }
  defp root_of_trust(nil), do: nil

  defp root_of_trust(explicit) do
    with {:ok, {:universal, true, 16, body}} <- Der.decode(explicit),
         {:ok, [_key, {:universal, _, 1, <<locked>>}, {:universal, _, 10, st} | _]} <-
           Der.children(body) do
      %{locked: locked != 0, state: Map.get(@boot, Der.int(st), :unknown)}
    else
      _ -> nil
    end
  end

  defp boot(%{level: :software}, _p), do: :ok
  defp boot(_kd, %{require_verified_boot: false}), do: :ok
  defp boot(%{boot: %{locked: true, state: :verified}}, _p), do: :ok
  defp boot(_, _), do: {:error, :unverified_boot}

  defp same_key(leaf, %{"kty" => "EC", "crv" => "P-256"} = jwk) do
    with {:ok, <<4, x::binary-32, y::binary-32>>} <- X509.ec_point(leaf) do
      if Proof.public_jwk(jwk) ==
           {:ok, %{"kty" => "EC", "crv" => "P-256", "x" => enc(x), "y" => enc(y)}},
         do: :ok,
         else: {:error, :key_mismatch}
    end
  end

  defp same_key(_leaf, _jwk), do: {:error, :key_mismatch}

  defp not_revoked(chain, revoked) do
    if Enum.any?(chain, &MapSet.member?(revoked, X509.serial_hex(&1))),
      do: {:error, :revoked},
      else: :ok
  end

  defp decode64(list) do
    Enum.reduce_while(list, {:ok, []}, fn
      s, {:ok, acc} when is_binary(s) ->
        case Base.decode64(s) do
          {:ok, b} -> {:cont, {:ok, acc ++ [b]}}
          :error -> {:halt, {:error, :malformed}}
        end

      _, _ ->
        {:halt, {:error, :malformed}}
    end)
  end

  defp enc(b), do: Base.url_encode64(b, padding: false)
end
