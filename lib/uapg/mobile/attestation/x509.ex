defmodule Uapg.Mobile.Attestation.X509 do
  @moduledoc false
  # Certificate helpers shared by the attestation verifiers: decode, check a
  # chain's signatures and validity, find extensions. Path building is
  # deliberately simple: the chain is given leaf first, each certificate is
  # signed by the next, and the last one is a trusted root or is signed by one.

  require Record

  @hrl "public_key/include/public_key.hrl"
  Record.defrecordp(:cert, :OTPCertificate, Record.extract(:OTPCertificate, from_lib: @hrl))
  Record.defrecordp(:tbs, :OTPTBSCertificate, Record.extract(:OTPTBSCertificate, from_lib: @hrl))

  Record.defrecordp(
    :spki,
    :OTPSubjectPublicKeyInfo,
    Record.extract(:OTPSubjectPublicKeyInfo, from_lib: @hrl)
  )

  Record.defrecordp(
    :alg,
    :PublicKeyAlgorithm,
    Record.extract(:PublicKeyAlgorithm, from_lib: @hrl)
  )

  Record.defrecordp(:validity, :Validity, Record.extract(:Validity, from_lib: @hrl))
  Record.defrecordp(:ext, :Extension, Record.extract(:Extension, from_lib: @hrl))
  Record.defrecordp(:ecpt, :ECPoint, Record.extract(:ECPoint, from_lib: @hrl))

  @type der :: binary()

  @doc "Decode PEM text into DER certificates, skipping ones OTP cannot read."
  @spec pem_certs(String.t()) :: [der()]
  def pem_certs(pem) do
    for {:Certificate, der, _} <- :public_key.pem_decode(pem), decodable?(der), do: der
  end

  defp decodable?(der) do
    _ = :public_key.pkix_decode_cert(der, :otp)
    true
  rescue
    _ -> false
  catch
    _, _ -> false
  end

  @doc """
  Verify `chain` (leaf first). Returns `{:ok, :trusted}` when it ends in, or
  is signed by, one of `roots`, `{:ok, :untrusted}` when it is internally
  consistent but anchored elsewhere.
  """
  @spec verify_chain([der()], [der()], DateTime.t()) ::
          {:ok, :trusted | :untrusted} | {:error, term()}
  def verify_chain([], _roots, _now), do: {:error, :empty_chain}

  def verify_chain(chain, roots, now) do
    with {:ok, decoded} <- decode_all(chain),
         :ok <- all_valid(decoded, now),
         :ok <- linked(Enum.zip(chain, decoded)) do
      last = List.last(chain)

      cond do
        last in roots ->
          {:ok, :trusted}

        Enum.any?(roots, fn r -> signed_by?(last, r) end) ->
          {:ok, :trusted}

        true ->
          {:ok, :untrusted}
      end
    end
  end

  defp decode_all(chain) do
    {:ok, Enum.map(chain, &:public_key.pkix_decode_cert(&1, :otp))}
  rescue
    _ -> {:error, :bad_certificate}
  catch
    _, _ -> {:error, :bad_certificate}
  end

  defp all_valid(decoded, now) do
    t = DateTime.to_unix(now)

    if Enum.all?(decoded, fn c ->
         {from, to} = period(c)
         from <= t and t <= to
       end),
       do: :ok,
       else: {:error, :certificate_expired}
  end

  defp linked([_]), do: :ok

  defp linked([{der, _} | [{issuer, _} | _] = rest]) do
    if signed_by?(der, issuer), do: linked(rest), else: {:error, :bad_chain_signature}
  end

  @doc "Whether `der` carries a valid signature by `issuer_der`'s key."
  def signed_by?(der, issuer_der) do
    :public_key.pkix_verify(der, public_key(issuer_der))
  rescue
    _ -> false
  catch
    _, _ -> false
  end

  @doc "The certificate's public key in the form `:public_key` verifies with."
  def public_key(der) do
    cert(tbsCertificate: t) = :public_key.pkix_decode_cert(der, :otp)

    spki(algorithm: alg(parameters: params), subjectPublicKey: key) =
      tbs(t, :subjectPublicKeyInfo)

    case key do
      ecpt() -> {key, params}
      other -> other
    end
  end

  @doc "An EC P-256 certificate key as the uncompressed point `<<4, x::32, y::32>>`."
  @spec ec_point(der()) :: {:ok, binary()} | {:error, :not_p256}
  def ec_point(der) do
    case public_key(der) do
      {ecpt(point: <<4, _::binary-64>> = p), {:namedCurve, {1, 2, 840, 10045, 3, 1, 7}}} ->
        {:ok, p}

      _ ->
        {:error, :not_p256}
    end
  rescue
    _ -> {:error, :not_p256}
  end

  @doc "The raw value of the extension with `oid`, or nil."
  @spec extension(der(), tuple()) :: binary() | nil
  def extension(der, oid) do
    cert(tbsCertificate: t) = :public_key.pkix_decode_cert(der, :otp)

    case tbs(t, :extensions) do
      exts when is_list(exts) ->
        Enum.find_value(exts, fn
          ext(extnID: ^oid, extnValue: v) when is_binary(v) -> v
          _ -> nil
        end)

      _ ->
        nil
    end
  end

  @doc "The serial number as lowercase hex without leading zeros (Google's status list key)."
  @spec serial_hex(der()) :: String.t()
  def serial_hex(der) do
    cert(tbsCertificate: t) = :public_key.pkix_decode_cert(der, :otp)
    tbs(t, :serialNumber) |> Integer.to_string(16) |> String.downcase()
  end

  defp period(cert(tbsCertificate: t)) do
    validity(notBefore: a, notAfter: b) = tbs(t, :validity)
    {secs(a), secs(b)}
  end

  defp secs({:utcTime, s}) do
    <<yy::binary-2, rest::binary>> = to_string(s)
    y = String.to_integer(yy)
    secs({:generalTime, Integer.to_string(if(y >= 50, do: 1900 + y, else: 2000 + y)) <> rest})
  end

  defp secs({:generalTime, s}) do
    <<y::binary-4, mo::binary-2, d::binary-2, h::binary-2, mi::binary-2, se::binary-2, _::binary>> =
      to_string(s)

    [y, mo, d, h, mi, se] = Enum.map([y, mo, d, h, mi, se], &String.to_integer/1)
    {:ok, ndt} = NaiveDateTime.new(y, mo, d, h, mi, se)
    ndt |> DateTime.from_naive!("Etc/UTC") |> DateTime.to_unix()
  end
end
