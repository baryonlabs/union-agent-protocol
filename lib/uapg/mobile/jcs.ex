defmodule Uapg.Mobile.Jcs do
  @moduledoc """
  JSON Canonicalization Scheme (RFC 8785), used for signed Mobile App Cards
  as AI Catalog uses it for signed Trust Manifests: object members sorted by
  their UTF-16 code units, no whitespace, ECMAScript string escaping and
  number formatting.
  """

  @spec encode(term()) :: String.t()
  def encode(m) when is_map(m) do
    body =
      m
      |> Enum.map(fn {k, v} -> {to_string(k), v} end)
      |> Enum.sort_by(fn {k, _} -> utf16(k) end)
      |> Enum.map_join(",", fn {k, v} -> string(k) <> ":" <> encode(v) end)

    "{" <> body <> "}"
  end

  def encode(l) when is_list(l), do: "[" <> Enum.map_join(l, ",", &encode/1) <> "]"
  def encode(true), do: "true"
  def encode(false), do: "false"
  def encode(nil), do: "null"
  def encode(s) when is_binary(s), do: string(s)
  def encode(a) when is_atom(a), do: string(Atom.to_string(a))
  def encode(n) when is_integer(n), do: Integer.to_string(n)
  def encode(f) when is_float(f), do: number(f)

  defp utf16(s), do: :unicode.characters_to_binary(s, :utf8, :utf16)

  defp string(s) do
    escaped =
      for <<c::utf8 <- s>>, into: "" do
        case c do
          ?" ->
            "\\\""

          ?\\ ->
            "\\\\"

          ?\b ->
            "\\b"

          ?\t ->
            "\\t"

          ?\n ->
            "\\n"

          ?\f ->
            "\\f"

          ?\r ->
            "\\r"

          c when c < 0x20 ->
            ("\\u" <> String.pad_leading(Integer.to_string(c, 16), 4, "0")) |> String.downcase()

          c ->
            <<c::utf8>>
        end
      end

    "\"" <> escaped <> "\""
  end

  # ECMAScript Number::toString on the shortest round-trip digits.
  defp number(f) when f == 0, do: "0"
  defp number(f) when f < 0, do: "-" <> number(-f)

  defp number(f) do
    {digits, n} = digits(:erlang.float_to_binary(f, [:short]))
    k = String.length(digits)

    cond do
      k <= n and n <= 21 ->
        digits <> String.duplicate("0", n - k)

      0 < n and n <= 21 ->
        String.slice(digits, 0, n) <> "." <> String.slice(digits, n..-1//1)

      -6 < n and n <= 0 ->
        "0." <> String.duplicate("0", -n) <> digits

      true ->
        {d1, rest} = String.split_at(digits, 1)
        e = n - 1

        d1 <>
          if(rest == "", do: "", else: "." <> rest) <>
          "e" <> if(e >= 0, do: "+", else: "-") <> Integer.to_string(abs(e))
    end
  end

  # "123.45" or "1.5e-7" -> {significant digits, n} with value = 0.digits * 10^n.
  defp digits(s) do
    {mant, exp} =
      case String.split(s, "e") do
        [m, e] -> {m, String.to_integer(e)}
        [m] -> {m, 0}
      end

    [int, frac] = String.split(mant, ".")
    all = int <> frac
    lead = String.length(all) - String.length(String.trim_leading(all, "0"))
    digits = all |> String.trim_leading("0") |> String.trim_trailing("0")
    {digits, String.length(int) + exp - lead}
  end
end
