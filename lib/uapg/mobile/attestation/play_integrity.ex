defmodule Uapg.Mobile.Attestation.PlayIntegrity do
  @moduledoc """
  Play Integrity verdicts (`"play-integrity"`).

  Evidence: `%{"format" => "play-integrity", "token" => token}` from a
  standard request whose `requestHash` is the base64url (no padding) of the
  32-byte challenge.

  The token is encrypted; only Google's `decodeIntegrityToken` endpoint, called
  with a service account of the app's Cloud project, decodes it
  ([Standard API requests](https://developer.android.com/google/play/integrity/standard)).
  This project creates no such account, so the gateway owner passes the
  decoder as the policy's `:play_integrity` function. This module checks the
  decoded payload ([Integrity verdicts](https://developer.android.com/google/play/integrity/verdicts)):
  `requestDetails.requestHash` and `requestPackageName`, `appIntegrity`
  `PLAY_RECOGNIZED` for the package, and `MEETS_DEVICE_INTEGRITY`.

  Unlike key attestation this does not attest the device key itself; the
  key is bound only through its thumbprint in the challenge.
  """

  alias Uapg.Mobile.Attestation

  @spec verify(map(), String.t(), binary(), map()) ::
          {:ok, Attestation.result()} | {:error, term()}
  def verify(%{"token" => token}, "android:" <> package = app, challenge, p)
      when is_binary(token) do
    case p.play_integrity do
      decode when is_function(decode, 2) ->
        with {:ok, payload} <- decode.(token, package) do
          check(payload, app, package, challenge)
        end

      _ ->
        {:error, :no_play_integrity_decoder}
    end
  end

  def verify(%{"token" => _}, _app, _challenge, _p), do: {:error, :app_mismatch}
  def verify(_, _, _, _), do: {:error, :malformed}

  @doc "Check a decoded integrity payload against the expected app and challenge."
  @spec check(map(), String.t(), String.t(), binary()) ::
          {:ok, Attestation.result()} | {:error, term()}
  def check(payload, app, package, challenge) do
    rd = payload["requestDetails"] || %{}
    ai = payload["appIntegrity"] || %{}
    di = payload["deviceIntegrity"] || %{}
    want = Base.url_encode64(challenge, padding: false)

    cond do
      rd["requestHash"] != want ->
        {:error, :challenge_mismatch}

      rd["requestPackageName"] != package or ai["packageName"] != package ->
        {:error, :package_mismatch}

      ai["appRecognitionVerdict"] != "PLAY_RECOGNIZED" ->
        {:error, :app_not_recognized}

      "MEETS_DEVICE_INTEGRITY" not in List.wrap(di["deviceRecognitionVerdict"]) ->
        {:error, :device_integrity}

      true ->
        {:ok,
         %{
           format: "play-integrity",
           app_ref: app,
           level: :play,
           signing_digests: Enum.map(List.wrap(ai["certificateSha256Digest"]), &url_digest_hex/1),
           device_verdicts: List.wrap(di["deviceRecognitionVerdict"])
         }}
    end
  end

  # Play reports digests as base64url; policies use hex.
  defp url_digest_hex(d) do
    case Base.url_decode64(d, padding: false) do
      {:ok, b} -> Base.encode16(b, case: :lower)
      :error -> d
    end
  end
end
