defmodule Uapg.Test.AttestFixtures do
  @moduledoc """
  Synthetic attestation evidence: certificate chains from a test root, with
  the same extensions Android Keystore and App Attest put in their leaf
  certificates. Real roots are not used, so tests pass the test root as the
  policy's trusted root.
  """
  require Record
  import Bitwise

  Record.defrecordp(
    :ext,
    :Extension,
    Record.extract(:Extension, from_lib: "public_key/include/public_key.hrl")
  )

  alias Uapg.Mobile.{Cbor, Proof}

  @android_oid {1, 3, 6, 1, 4, 1, 11129, 2, 1, 17}
  @apple_oid {1, 2, 840, 113_635, 100, 8, 2}

  @doc "A P-256 key as `{ec_private_key_record, jwk, uncompressed_point}`."
  def p256 do
    k = :public_key.generate_key({:namedCurve, :secp256r1})
    point = elem(k, 4)
    <<4, x::binary-32, y::binary-32>> = point
    jwk = %{"kty" => "EC", "crv" => "P-256", "x" => enc(x), "y" => enc(y)}
    {k, jwk, point}
  end

  @doc """
  The test CA's root key, the same for the whole test run, so a root
  certificate from any fixture call anchors chains from any other.
  """
  def root_key, do: :persistent_term.get({__MODULE__, :root})

  @doc "A root certificate for `root_key/0`, to pass as a trusted root."
  def root, do: elem(chain(elem(p256(), 0), []), 1)

  @doc "A chain `[leaf, intermediate]` and its root, leaf key `key` with `extensions`."
  def chain(key, extensions) do
    d =
      :public_key.pkix_test_data(%{
        root: [key: root_key(), digest: :sha256],
        intermediates: [[key: {:namedCurve, :secp256r1}, digest: :sha256]],
        peer: [key: key, digest: :sha256, extensions: extensions]
      })

    [root, inter | _] = d[:cacerts]
    {[d[:cert], inter], root}
  end

  # --- Android -----------------------------------------------------------------

  @doc """
  Android evidence for `package`. Options: `:challenge`, `:level` (0, 1, 2),
  `:locked`, `:boot_state`, `:digest` (32 bytes), `:key` (from `p256/0`).
  """
  def android(package, challenge, opts \\ []) do
    {k, jwk, _} = Keyword.get_lazy(opts, :key, &p256/0)
    digest = Keyword.get(opts, :digest, :crypto.hash(:sha256, "signing cert"))

    app_id =
      seq([
        set([seq([octet(package), int(1)])]),
        set([octet(digest)])
      ])

    rot =
      seq([
        octet(:binary.copy(<<1>>, 32)),
        tlv(0x01, <<if(Keyword.get(opts, :locked, true), do: 0xFF, else: 0)>>),
        tlv(0x0A, <<Keyword.get(opts, :boot_state, 0)>>),
        octet(:binary.copy(<<2>>, 32))
      ])

    level = Keyword.get(opts, :level, 1)

    kd =
      seq([
        int(300),
        tlv(0x0A, <<level>>),
        int(300),
        tlv(0x0A, <<level>>),
        octet(challenge),
        octet(""),
        seq([explicit(709, octet(app_id))]),
        seq([explicit(704, rot)])
      ])

    {[leaf, inter], root} = chain(k, [ext(extnID: @android_oid, critical: false, extnValue: kd)])

    evidence = %{"format" => "android-key", "chain" => Enum.map([leaf, inter], &Base.encode64/1)}
    %{evidence: evidence, root: root, jwk: jwk, key: k, digest: digest}
  end

  # --- Apple -------------------------------------------------------------------

  @doc "App Attest evidence for `app_id` (`TEAMID.bundle`)."
  def app_attest(app_id, challenge, opts \\ []) do
    {k, _jwk, point} = p256()
    key_id = :crypto.hash(:sha256, point)
    aaguid = Keyword.get(opts, :aaguid, "appattest" <> <<0, 0, 0, 0, 0, 0, 0>>)
    counter = Keyword.get(opts, :counter, 0)
    ext_map = Keyword.get(opts, :extensions)
    flags = if ext_map, do: 0x41 ||| 0x80, else: 0x41

    auth =
      :crypto.hash(:sha256, Keyword.get(opts, :rp_app_id, app_id)) <>
        <<flags, counter::32>> <>
        aaguid <>
        <<byte_size(key_id)::16>> <>
        key_id <>
        Cbor.encode(%{1 => 2, 3 => -7}) <>
        if(ext_map, do: Cbor.encode(ext_map), else: "")

    nonce = :crypto.hash(:sha256, auth <> :crypto.hash(:sha256, challenge))
    nonce = Keyword.get(opts, :nonce, nonce)
    ext_value = seq([explicit(1, octet(nonce))])

    {[leaf, inter], root} =
      chain(k, [ext(extnID: @apple_oid, critical: false, extnValue: ext_value)])

    att =
      Cbor.encode(%{
        "fmt" => "apple-appattest",
        "attStmt" => %{"x5c" => [{:bytes, leaf}, {:bytes, inter}], "receipt" => {:bytes, "r"}},
        "authData" => {:bytes, auth}
      })

    %{
      evidence: %{
        "format" => "apple-appattest",
        "keyId" => Base.encode64(key_id),
        "attestation" => Base.encode64(att)
      },
      root: root
    }
  end

  # --- DER encoding ------------------------------------------------------------

  def seq(items), do: tlv(0x30, IO.iodata_to_binary(items))
  def set(items), do: tlv(0x31, IO.iodata_to_binary(items))
  def octet(b), do: tlv(0x04, b)
  def int(n), do: tlv(0x02, int_bytes(n))

  # Context-specific constructed tag, high tag number form.
  def explicit(tag, inner) when tag < 31, do: tlv(0xA0 ||| tag, inner)
  def explicit(tag, inner), do: tlv_raw(<<0xBF>> <> base128(tag), inner)

  defp base128(n) when n < 128, do: <<n>>

  defp base128(n) do
    digits = Integer.digits(n, 128)
    {init, [last]} = Enum.split(digits, -1)
    IO.iodata_to_binary(Enum.map(init, &(&1 ||| 0x80)) ++ [last])
  end

  def tlv(tag, v), do: tlv_raw(<<tag>>, v)
  defp tlv_raw(tag, v), do: tag <> len(byte_size(v)) <> v

  defp len(n) when n < 128, do: <<n>>

  defp len(n) do
    b = :binary.encode_unsigned(n)
    <<0x80 ||| byte_size(b)>> <> b
  end

  defp int_bytes(n) do
    b = :binary.encode_unsigned(n)
    if :binary.first(b) >= 0x80, do: <<0>> <> b, else: b
  end

  defp enc(b), do: Base.url_encode64(b, padding: false)

  @doc "Sign `claims` with a P-256 record key, as a phone's Keystore key would."
  def sign_es256(header, claims, {:ECPrivateKey, _, priv, _, pub, _}) do
    Proof.sign(header, claims, {:p256, priv, pub})
  end
end
