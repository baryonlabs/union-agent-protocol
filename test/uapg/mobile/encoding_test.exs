defmodule Uapg.Mobile.EncodingTest do
  use ExUnit.Case, async: true

  alias Uapg.Mobile.{Cbor, Der, Jcs}

  describe "Jcs (RFC 8785)" do
    test "sorts by UTF-16 code units and formats numbers like ECMAScript" do
      # RFC 8785 §3.2.3 sorting example (subset).
      input = %{
        "\u20ac" => "Euro Sign",
        "\r" => "Carriage Return",
        "1" => "One",
        "\u{1F600}" => "Emoji",
        "\u0080" => "Control"
      }

      assert Jcs.encode(input) ==
               ~s({"\\r":"Carriage Return","1":"One","\u0080":"Control","\u20ac":"Euro Sign","\u{1F600}":"Emoji"})

      assert Jcs.encode([1.0e21, 1.0e20, 0.000001, 1.0e-7, -0.0, 4.5, 333_333_333.3333333]) ==
               "[1e+21,100000000000000000000,0.000001,1e-7,0,4.5,333333333.3333333]"

      assert Jcs.encode(%{"a" => [true, nil, "\u0001\"\\/"]}) ==
               ~s({"a":[true,null,"\\u0001\\"\\\\/"]})
    end
  end

  describe "Cbor" do
    test "round-trips the subset and refuses junk" do
      v = %{
        "fmt" => "x",
        "n" => -7,
        "big" => 70_000,
        "l" => [1, true, nil],
        "b" => {:bytes, <<0, 1>>}
      }

      assert {:ok, d} = Cbor.decode(Cbor.encode(v))

      assert d["b"] == <<0, 1>> and d["n"] == -7 and d["big"] == 70_000 and
               d["l"] == [1, true, nil]

      assert {:error, :cbor} = Cbor.decode(<<0x5A, 0xFF, 0xFF, 0xFF, 0xFF>>)
      assert {:error, :cbor} = Cbor.decode(<<0x9F>>)
      assert {:error, :cbor} = Cbor.decode(Cbor.encode(1) <> <<0>>)
      assert {:ok, 1, <<0>>} = Cbor.decode_prefix(<<1, 0>>)
    end
  end

  describe "Der" do
    test "reads high tag numbers, long lengths and signed integers" do
      long = :binary.copy(<<7>>, 300)
      bin = <<0xBF, 0x85, 0x45, 0x82, 0x01, 0x30>> <> <<0x04, 0x82, 0x01, 0x2C>> <> long
      assert {:ok, {:context, true, 709, inner}} = Der.decode(bin)
      assert {:ok, {:universal, false, 4, ^long}} = Der.decode(inner)
      assert Der.int(<<0xFF>>) == -1 and Der.int(<<0x00, 0xFF>>) == 255
      assert {:error, :der} = Der.decode(<<0x04, 0x05, 1>>)
    end
  end
end
