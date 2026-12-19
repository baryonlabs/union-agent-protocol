defmodule Uapg.Mobile.Attestation do
  @moduledoc """
  App attestation at pairing and key rotation (Mobile Extension draft 0.3
  §8.3): evidence from the platform that the key a device registers belongs
  to a genuine build of a named app.

  Formats (`evidence["format"]`):

    * `"android-key"` - Android Keystore key attestation. The device key
      itself is attested: its certificate chain ends in a Google attestation
      root, and its attestation extension names the app package and signing
      certificate digests. `Uapg.Mobile.Attestation.AndroidKey`.
    * `"apple-appattest"` - App Attest. A separate Secure Enclave key is
      attested for the app's App ID; the challenge binds it to the device
      key. `Uapg.Mobile.Attestation.AppAttest`.
    * `"play-integrity"` - a Play Integrity token. Decoding needs Google
      credentials, so the gateway owner supplies the decoder.
      `Uapg.Mobile.Attestation.PlayIntegrity`.

  Every format proves the same statement, bound by `challenge/3`: "this app
  (`app`), on this device, registered this key for this pairing".

  Policy (a map or keyword list, given to the hub as `:attestation`):

    * `:mode` - `:off` (default), `:optional` (record the result, never
      block), `:required` (pairing and key rotation fail without a passing
      attestation; cards for other apps are rejected).
    * `:android_roots`, `:apple_roots` - trusted roots as DER; default the
      vendored ones in `priv/attestation/`.
    * `:apps` - `%{app_ref => [signing certificate SHA-256, ...]}`; when set,
      only these apps pass (digests apply to Android; `[]` means any
      signer). App refs are `android:<package>`, `ios:<TEAMID.bundle>`.
    * `:allow_software` - accept Android software-level attestation (false).
    * `:require_verified_boot` - Android: locked bootloader and verified
      boot for hardware-level keys (true).
    * `:apple_environment` - `:production`, `:development` or `:any` (default).
    * `:revoked` - a set of revoked certificate serials (lowercase hex), see
      `Uapg.Mobile.Attestation.AndroidKey.revoked_serials/1`.
    * `:play_integrity` - `fn token, package -> {:ok, payload} | {:error, _}`.
    * `:now` - a `DateTime`, for tests.
  """

  alias Uapg.Mobile.Attestation.{AndroidKey, AppAttest, PlayIntegrity, X509}
  alias Uapg.Mobile.Proof

  @google_pem "priv/attestation/google_key_attestation_roots.pem"
  @apple_pem "priv/attestation/apple_app_attestation_root_ca.pem"
  @external_resource @google_pem
  @external_resource @apple_pem
  @google_roots X509.pem_certs(File.read!(@google_pem))
  @apple_roots X509.pem_certs(File.read!(@apple_pem))

  @type result :: %{
          required(:format) => String.t(),
          required(:app_ref) => String.t(),
          required(:level) => atom(),
          optional(atom()) => term()
        }

  @doc "Google's key attestation roots that OTP can read (DER)."
  def google_roots, do: @google_roots

  @doc "Apple's App Attestation Root CA (DER)."
  def apple_roots, do: @apple_roots

  @doc """
  The 32-byte challenge an attestation must carry:
  `SHA-256("uapg-attest-v1" || 0 || purpose || 0 || binding [|| 0 || jkt])`,
  where `purpose` is `"pair"` (binding: SHA-256 of the normalized pairing
  code, hex) or `"rotate"` (binding: the device id), and `jkt` is the RFC
  7638 thumbprint of the device key being registered. Both sides can
  compute it without an extra round trip; the pairing code is the gateway's
  one-time value.

  `jkt` is left out (`jwk = nil`) for `"android-key"`: Keystore takes the
  challenge when it generates the key, before a thumbprint exists, and the
  attested key is the device key itself. App Attest and Play Integrity
  attest something else, so their challenge names the device key.
  """
  @spec challenge(String.t(), String.t(), map() | nil) :: binary()
  def challenge(purpose, binding, jwk) when purpose in ["pair", "rotate"] do
    parts = ["uapg-attest-v1", purpose, binding] ++ if(jwk, do: [Proof.thumbprint(jwk)], else: [])
    :crypto.hash(:sha256, Enum.join(parts, <<0>>))
  end

  @doc "The pairing binding for `challenge/3`: hex SHA-256 of the normalized code."
  @spec code_binding(String.t()) :: String.t()
  def code_binding(code) do
    norm = code |> String.upcase() |> String.replace(~r/[\s-]/, "")
    :crypto.hash(:sha256, norm) |> Base.encode16(case: :lower)
  end

  @doc """
  Verify `evidence` for `app` (the app ref the device claims to be) and the
  device key `jwk`. `challenge` is `{purpose, binding}` (the challenge is
  then derived per format, see `challenge/3`) or the 32 bytes themselves.
  Returns what was proven.
  """
  @spec verify(map(), String.t(), map(), {String.t(), String.t()} | binary(), map() | keyword()) ::
          {:ok, result()} | {:error, term()}
  def verify(evidence, app, jwk, challenge, policy \\ %{})

  def verify(%{"format" => format} = ev, app, jwk, challenge, policy) when is_binary(app) do
    p = normalize(policy)

    ch = fn with_key? ->
      case challenge do
        {purpose, binding} -> challenge(purpose, binding, if(with_key?, do: jwk))
        bytes when is_binary(bytes) -> bytes
      end
    end

    result =
      case format do
        "android-key" -> AndroidKey.verify(ev, app, jwk, ch.(false), p)
        "apple-appattest" -> AppAttest.verify(ev, app, ch.(true), p)
        "play-integrity" -> PlayIntegrity.verify(ev, app, ch.(true), p)
        _ -> {:error, :unsupported_format}
      end

    with {:ok, r} <- result, :ok <- allowed(r, p.apps), do: {:ok, r}
  end

  def verify(_, _, _, _, _), do: {:error, :malformed}

  @doc "Fill a policy's defaults."
  @spec normalize(map() | keyword() | nil) :: map()
  def normalize(nil), do: normalize(%{})
  def normalize(policy) when is_list(policy), do: normalize(Map.new(policy))

  def normalize(policy) when is_map(policy) do
    Map.merge(
      %{
        mode: :off,
        android_roots: @google_roots,
        apple_roots: @apple_roots,
        apps: nil,
        allow_software: false,
        require_verified_boot: true,
        apple_environment: :any,
        revoked: MapSet.new(),
        play_integrity: nil,
        now: nil
      },
      policy
    )
  end

  @doc false
  def now(%{now: %DateTime{} = t}), do: t
  def now(_), do: DateTime.utc_now()

  defp allowed(_r, nil), do: :ok

  defp allowed(r, apps) do
    case Map.fetch(apps, r.app_ref) do
      :error ->
        {:error, :app_not_allowed}

      {:ok, []} ->
        :ok

      {:ok, digests} ->
        want = MapSet.new(digests, &normalize_digest/1)
        have = MapSet.new(Map.get(r, :signing_digests, []), &normalize_digest/1)

        if MapSet.disjoint?(want, have), do: {:error, :signer_not_allowed}, else: :ok
    end
  end

  # "AB:CD:..." (assetlinks style), hex, or raw bytes -> lowercase hex.
  defp normalize_digest(d) when byte_size(d) == 32, do: Base.encode16(d, case: :lower)
  defp normalize_digest(d), do: d |> String.replace(":", "") |> String.downcase()
end
