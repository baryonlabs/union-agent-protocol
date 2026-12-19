defmodule Uapg.Test.MobileFixtures do
  @moduledoc "Mobile App Cards and link documents shared by the mobile tests."

  @fp "14:6D:E9:83:C5:73:06:50:D8:EE:B9:95:2F:34:FC:64:16:A0:83:42:E6:1D:BE:A8:8A:04:96:B2:3F:CF:44:E5"
  def fingerprint, do: @fp

  def android_card(overrides \\ %{}) do
    Map.merge(
      %{
        "uapgMobile" => "0.1",
        "app" => %{
          "platform" => "android",
          "id" => "com.example.notes",
          "signingCertSha256" => [@fp],
          "name" => "Notes"
        },
        "domains" => ["notes.example"],
        "functions" => [
          %{
            "id" => "createNote",
            "title" => "Create note",
            "description" => "Create a note.",
            "inputSchema" => %{
              "type" => "object",
              "properties" => %{"title" => %{"type" => "string"}, "body" => %{"type" => "string"}},
              "required" => ["title"],
              "additionalProperties" => false
            },
            "effects" => %{"changes" => "reversible", "personalData" => true},
            "confirmation" => "device",
            "binding" => %{
              "kind" => "appfunction",
              "functionId" => "com.example.notes.NoteFunctions#createNote"
            }
          },
          %{
            "id" => "listNotes",
            "description" => "List note titles.",
            "inputSchema" => %{"type" => "object", "properties" => %{}},
            "effects" => %{"changes" => "none"},
            "binding" => %{"kind" => "handler"}
          },
          %{
            "id" => "openNote",
            "description" => "Open a note.",
            "inputSchema" => %{
              "type" => "object",
              "properties" => %{"id" => %{"type" => "string"}},
              "required" => ["id"]
            },
            "effects" => %{"changes" => "none"},
            "binding" => %{"kind" => "deeplink", "url" => "https://notes.example/n/{id}"}
          }
        ]
      },
      overrides
    )
  end

  def ios_card do
    %{
      "uapgMobile" => "0.1",
      "app" => %{"platform" => "ios", "id" => "ABCDE12345.com.example.notes"},
      "domains" => ["notes.example"],
      "functions" => [
        %{
          "id" => "CreateNoteIntent",
          "inputSchema" => %{"type" => "object"},
          "binding" => %{"kind" => "appintent", "intent" => "CreateNoteIntent"}
        }
      ]
    }
  end

  def assetlinks(package \\ "com.example.notes", fps \\ [@fp]) do
    [
      %{
        "relation" => ["delegate_permission/common.handle_all_urls"],
        "target" => %{
          "namespace" => "android_app",
          "package_name" => package,
          "sha256_cert_fingerprints" => fps
        }
      },
      %{
        "relation" => ["delegate_permission/common.get_login_creds"],
        "target" => %{"namespace" => "web", "site" => "https://notes.example"}
      }
    ]
  end

  def aasa(app_id \\ "ABCDE12345.com.example.notes") do
    %{
      "applinks" => %{
        "details" => [%{"appIDs" => [app_id], "components" => [%{"/" => "/n/*"}]}]
      },
      "webcredentials" => %{"apps" => [app_id]}
    }
  end

  @doc "Stub routes serving both link documents."
  def link_routes(assetlinks \\ assetlinks(), aasa \\ aasa()) do
    %{
      {"GET", "/.well-known/assetlinks.json"} => fn _, _ ->
        Uapg.Test.Stub.json(200, assetlinks)
      end,
      {"GET", "/.well-known/apple-app-site-association"} => fn _, _ ->
        Uapg.Test.Stub.json(200, aasa)
      end
    }
  end
end
