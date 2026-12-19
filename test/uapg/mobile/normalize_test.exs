defmodule Uapg.Mobile.NormalizeTest do
  use ExUnit.Case, async: true

  alias Uapg.Convert.McpA2a
  alias Uapg.Mobile.{AppCard, Normalize}
  alias Uapg.Model.UnionCapability, as: Cap
  import Uapg.Test.MobileFixtures

  test "card functions become capabilities usable as MCP tools and A2A skills" do
    {:ok, card} = AppCard.parse(android_card())

    assert [create, list, open] = Normalize.capabilities(card, endpoint: "device:dev_1")

    assert %Cap{
             id: "android:com.example.notes#createNote",
             name: "Create note",
             changes: :reversible,
             read_only: false,
             tags: ["mobile", "android", "appfunction"],
             source: %{protocol: :uapg_mobile, endpoint: "device:dev_1"}
           } = create

    # Reversible changes and reads pass; irreversible or unknown ones wait (PRD FR-4).
    refute Cap.needs_approval?(create)
    refute Cap.needs_approval?(list)
    assert %Cap{read_only: true, tags: ["mobile", "android", "deeplink"]} = open

    assert %{
             "name" => "android_com.example.notes_createNote",
             "inputSchema" => %{"required" => ["title"]}
           } =
             McpA2a.to_mcp_tool(create)

    assert {%{"id" => "android:com.example.notes#createNote", "tags" => ["mobile" | _]}, _lossy} =
             McpA2a.to_a2a_skill(create)
  end

  test "AppFunctions metadata becomes a valid card function" do
    meta = %{
      "id" => "com.example.notes.NoteFunctions#createNote",
      "packageName" => "com.example.notes",
      "description" => "Create a note",
      "parameters" => [
        %{"name" => "title", "isRequired" => true, "dataType" => %{"type" => "string"}},
        %{"name" => "pinned", "isRequired" => false, "dataType" => %{"type" => "boolean"}},
        %{
          "name" => "color",
          "isRequired" => false,
          "dataType" => %{"type" => "int", "enumValues" => [1, 2]}
        },
        %{
          "name" => "tags",
          "isRequired" => false,
          "dataType" => %{"type" => "array", "items" => %{"type" => "string"}}
        }
      ],
      "response" => %{"dataType" => %{"type" => "string"}}
    }

    f = Normalize.from_app_function(meta)

    assert %{
             "id" => "createNote",
             "binding" => %{
               "kind" => "appfunction",
               "functionId" => "com.example.notes.NoteFunctions#createNote"
             },
             "inputSchema" => %{
               "required" => ["title"],
               "properties" => %{
                 "pinned" => %{"type" => "boolean"},
                 "color" => %{"type" => "integer", "enum" => [1, 2]},
                 "tags" => %{"type" => "array", "items" => %{"type" => "string"}}
               }
             },
             "outputSchema" => %{"properties" => %{"value" => %{"type" => "string"}}}
           } = f

    card = android_card(%{"functions" => [f]})

    assert {:ok, %AppCard{functions: [%{id: "createNote", changes: :unknown}]}} =
             AppCard.parse(card)
  end

  test "App Intent descriptions become valid card functions" do
    intent = %{
      "intent" => "CreateTimerIntent",
      "title" => "Create timer",
      "schema" => "clock.createTimer",
      "requestsConfirmation" => true,
      "parameters" => [
        %{"name" => "duration", "type" => "double"},
        %{"name" => "label", "type" => "string", "optional" => true},
        %{"name" => "sound", "type" => "enum", "values" => ["bell", "chime"], "optional" => true}
      ]
    }

    f = Normalize.from_app_intent(intent)

    assert %{
             "id" => "CreateTimerIntent",
             "confirmation" => "device",
             "binding" => %{
               "kind" => "appintent",
               "intent" => "CreateTimerIntent",
               "schema" => "clock.createTimer"
             },
             "inputSchema" => %{
               "required" => ["duration"],
               "properties" => %{"sound" => %{"enum" => ["bell", "chime"]}}
             }
           } = f

    assert {:ok,
            %AppCard{
              functions: [%{confirmation: :device, binding: {:appintent, _, "clock.createTimer"}}]
            }} =
             AppCard.parse(Map.put(ios_card(), "functions", [f]))
  end

  test "verified-link apps become open-link capabilities that need approval" do
    caps = Normalize.link_capabilities("notes.example", %{assetlinks: assetlinks(), aasa: aasa()})

    assert [
             %Cap{id: "android:com.example.notes#open-link:notes.example", changes: :unknown},
             %Cap{id: "ios:ABCDE12345.com.example.notes#open-link:notes.example"}
           ] = caps

    assert Enum.all?(caps, &Cap.needs_approval?/1)
  end
end
