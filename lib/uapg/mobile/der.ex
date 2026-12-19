defmodule Uapg.Mobile.Der do
  @moduledoc """
  A small DER reader: just enough to walk the Android key attestation
  extension and the App Attest nonce extension. Certificates themselves are
  decoded with `:public_key`.

  An element is `{class, constructed?, tag, value}`; `class` is
  `:universal`, `:application`, `:context` or `:private`.
  """

  import Bitwise

  @type element :: {atom(), boolean(), non_neg_integer(), binary()}

  @doc "Read one element; returns it and the bytes after it."
  @spec read(binary()) :: {:ok, element(), binary()} | {:error, :der}
  def read(<<b, rest::binary>>) do
    class = Enum.at([:universal, :application, :context, :private], b >>> 6)

    with {:ok, tag, rest} <- tag(b &&& 0x1F, rest),
         {:ok, len, rest} <- len(rest),
         <<v::binary-size(len), rest::binary>> <- rest do
      {:ok, {class, (b &&& 0x20) != 0, tag, v}, rest}
    else
      _ -> {:error, :der}
    end
  end

  def read(_), do: {:error, :der}

  @doc "Read exactly one element, with nothing after it."
  @spec decode(binary()) :: {:ok, element()} | {:error, :der}
  def decode(bin) do
    case read(bin) do
      {:ok, el, ""} -> {:ok, el}
      _ -> {:error, :der}
    end
  end

  @doc "The elements inside a constructed value (a SEQUENCE's or SET's body)."
  @spec children(binary()) :: {:ok, [element()]} | {:error, :der}
  def children(bin), do: children(bin, [])

  defp children("", acc), do: {:ok, Enum.reverse(acc)}

  defp children(bin, acc) do
    case read(bin) do
      {:ok, el, rest} -> children(rest, [el | acc])
      e -> e
    end
  end

  @doc "An INTEGER or ENUMERATED body as an integer (two's complement)."
  @spec int(binary()) :: integer()
  def int(<<>>), do: 0

  def int(<<first, _::binary>> = b) do
    n = :binary.decode_unsigned(b)
    if first >= 0x80, do: n - (1 <<< (8 * byte_size(b))), else: n
  end

  defp tag(0x1F, rest), do: high_tag(rest, 0)
  defp tag(t, rest), do: {:ok, t, rest}

  defp high_tag(<<1::1, b::7, rest::binary>>, acc), do: high_tag(rest, (acc <<< 7) + b)
  defp high_tag(<<0::1, b::7, rest::binary>>, acc), do: {:ok, (acc <<< 7) + b, rest}
  defp high_tag(_, _), do: {:error, :der}

  defp len(<<0::1, n::7, rest::binary>>), do: {:ok, n, rest}

  defp len(<<1::1, k::7, rest::binary>>) when k in 1..4 do
    case rest do
      <<n::unsigned-big-size(k * 8), rest::binary>> -> {:ok, n, rest}
      _ -> {:error, :der}
    end
  end

  defp len(_), do: {:error, :der}
end
