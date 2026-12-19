defmodule Uapg.Mobile.AppCardTest do
  use ExUnit.Case, async: true

  alias Uapg.Mobile.AppCard
  alias Uapg.Mobile.AppCard.Func
  import Uapg.Test.MobileFixtures

  test "parses an Android card" do
    assert {:ok, %AppCard{} = c} = AppCard.parse(android_card())
    assert c.platform == :android
    assert c.app_ref == "android:com.example.notes"
    assert c.domains == ["notes.example"]

    assert [
             %Func{
               id: "createNote",
               changes: :reversible,
               personal_data: true,
               confirmation: :device,
               binding: {:appfunction, "com.example.notes.NoteFunctions#createNote"}
             },
             %Func{id: "listNotes", changes: :none, binding: :handler},
             %Func{id: "openNote", binding: {:deeplink, "https://notes.example/n/{id}"}}
           ] = c.functions
  end

  test "parses an iOS card" do
    assert {:ok, %AppCard{platform: :ios, app_ref: "ios:ABCDE12345.com.example.notes"} = c} =
             AppCard.parse(ios_card())

    assert [%Func{changes: :unknown, binding: {:appintent, "CreateNoteIntent", nil}}] =
             c.functions
  end

  test "reports every problem at once" do
    bad =
      android_card(%{
        "app" => %{
          "platform" => "android",
          "id" => "not a package",
          "signingCertSha256" => ["xx"]
        },
        "domains" => ["bad host/"],
        "functions" => [
          %{
            "id" => "a b",
            "inputSchema" => %{"type" => "string"},
            "binding" => %{"kind" => "nope"}
          },
          %{
            "id" => "open",
            "inputSchema" => %{},
            "binding" => %{"kind" => "deeplink", "url" => "intent://evil"}
          },
          %{"id" => "dup", "inputSchema" => %{}, "binding" => %{"kind" => "handler"}},
          %{"id" => "dup", "inputSchema" => %{}, "binding" => %{"kind" => "handler"}}
        ]
      })

    assert {:error, errs} = AppCard.parse(bad)
    assert {:app_id, "not a package"} in errs
    assert {:signing_cert, "xx"} in errs
    assert {:domain, "bad host/"} in errs
    assert {{:function, 0}, {:id, "a b"}} in errs
    assert {{:function, 0}, :input_schema} in errs
    assert {{:function, 0}, {:binding, %{"kind" => "nope"}}} in errs
    assert {{:function, 1}, {:deeplink_not_https, "intent://evil"}} in errs
    assert {:duplicate_function, "dup"} in errs
  end

  test "rejects unknown versions, wrong shapes and oversized JSON" do
    assert {:error, [{:unsupported_version, "9"}]} = AppCard.parse(%{"uapgMobile" => "9"})
    assert {:error, [:not_an_object]} = AppCard.parse([])
    assert {:error, [:too_large]} = AppCard.decode(String.duplicate(" ", 300_000))
    assert {:error, [:invalid_json]} = AppCard.decode("{")
    assert {:ok, _} = AppCard.decode(JSON.encode!(android_card()))
  end

  test "caps the number of functions" do
    many =
      for i <- 1..257,
          do: %{"id" => "f#{i}", "inputSchema" => %{}, "binding" => %{"kind" => "handler"}}

    assert {:error, [{:functions, :too_many}]} =
             AppCard.parse(android_card(%{"functions" => many}))
  end
end
