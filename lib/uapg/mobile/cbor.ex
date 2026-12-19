defmodule Uapg.Mobile.Cbor do
  @moduledoc """
  A small CBOR (RFC 8949) decoder for App Attest attestation objects: maps,
  arrays, byte and text strings, integers, simple values. Tags are read and
  dropped; indefinite lengths and floats are refused.
  """

  import Bitwise

  @max_depth 16

  @spec decode(binary()) :: {:ok, term()} | {:error, :cbor}
  def decode(bin) do
    case item(bin, 0) do
      {:ok, v, ""} -> {:ok, v}
      _ -> {:error, :cbor}
    end
  catch
    :cbor -> {:error, :cbor}
  end

  @doc "Decode one item from the start of `bin`; returns it and the rest."
  @spec decode_prefix(binary()) :: {:ok, term(), binary()} | {:error, :cbor}
  def decode_prefix(bin) do
    item(bin, 0)
  catch
    :cbor -> {:error, :cbor}
  end

  defp item(_, d) when d > @max_depth, do: throw(:cbor)

  defp item(<<major::3, info::5, rest::binary>>, d) do
    {arg, rest} = arg(info, rest)

    case major do
      0 ->
        {:ok, arg, rest}

      1 ->
        {:ok, -1 - arg, rest}

      2 ->
        bytes(rest, arg)

      3 ->
        {:ok, s, rest} = bytes(rest, arg)
        if String.valid?(s), do: {:ok, s, rest}, else: throw(:cbor)

      4 ->
        {list, rest} = many(rest, arg, d)
        {:ok, list, rest}

      5 ->
        {list, rest} = many(rest, arg * 2, d)
        {:ok, list |> Enum.chunk_every(2) |> Map.new(fn [k, v] -> {k, v} end), rest}

      6 ->
        item(rest, d + 1)

      7 ->
        case info do
          20 -> {:ok, false, rest}
          21 -> {:ok, true, rest}
          22 -> {:ok, nil, rest}
          _ -> throw(:cbor)
        end
    end
  end

  defp item(_, _), do: throw(:cbor)

  defp arg(info, rest) when info < 24, do: {info, rest}
  defp arg(24, <<n, rest::binary>>), do: {n, rest}
  defp arg(25, <<n::16, rest::binary>>), do: {n, rest}
  defp arg(26, <<n::32, rest::binary>>), do: {n, rest}
  defp arg(27, <<n::64, rest::binary>>), do: {n, rest}
  defp arg(_, _), do: throw(:cbor)

  defp bytes(rest, n) do
    case rest do
      <<b::binary-size(n), rest::binary>> -> {:ok, b, rest}
      _ -> throw(:cbor)
    end
  end

  defp many(rest, n, _d) when n > byte_size(rest), do: throw(:cbor)

  defp many(rest, n, d) do
    Enum.reduce(1..n//1, {[], rest}, fn _, {acc, r} ->
      {:ok, v, r} = item(r, d + 1)
      {[v | acc], r}
    end)
    |> then(fn {acc, r} -> {Enum.reverse(acc), r} end)
  end

  @doc false
  # Encoder for tests (building attestation objects); same subset.
  def encode(n) when is_integer(n) and n >= 0, do: head(0, n)
  def encode(n) when is_integer(n), do: head(1, -1 - n)
  def encode({:bytes, b}), do: head(2, byte_size(b)) <> b
  def encode(s) when is_binary(s), do: head(3, byte_size(s)) <> s
  def encode(l) when is_list(l), do: head(4, length(l)) <> Enum.map_join(l, &encode/1)

  def encode(m) when is_map(m),
    do: head(5, map_size(m)) <> Enum.map_join(m, fn {k, v} -> encode(k) <> encode(v) end)

  def encode(true), do: <<0xF5>>
  def encode(false), do: <<0xF4>>
  def encode(nil), do: <<0xF6>>

  defp head(major, n) when n < 24, do: <<major <<< 5 ||| n>>
  defp head(major, n) when n < 0x100, do: <<major <<< 5 ||| 24, n>>
  defp head(major, n) when n < 0x10000, do: <<major <<< 5 ||| 25, n::16>>
  defp head(major, n) when n < 0x100000000, do: <<major <<< 5 ||| 26, n::32>>
  defp head(major, n), do: <<major <<< 5 ||| 27, n::64>>
end
