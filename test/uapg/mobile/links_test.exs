defmodule Uapg.Mobile.LinksTest do
  use ExUnit.Case, async: true

  alias Uapg.Mobile.{AppCard, Links}
  alias Uapg.Test.Stub
  import Uapg.Test.MobileFixtures

  test "reads apps from assetlinks.json (App Links relation only) and AASA" do
    assert [%{package: "com.example.notes", fingerprints: [_]}] = Links.android_apps(assetlinks())

    dynamic = [
      %{
        "relation" => ["delegate_permission/common.handle_all_urls"],
        "relation_extensions" => %{
          "delegate_permission/common.handle_all_urls" => %{
            "dynamic_app_link_components" => [%{"/" => "/n/*"}]
          }
        },
        "target" => %{"namespace" => "android_app", "package_name" => "a.b"}
      }
    ]

    assert [%{package: "a.b", fingerprints: [], components: [%{"/" => "/n/*"}]}] =
             Links.android_apps(dynamic)

    assert [%{app_id: "ABCDE12345.com.example.notes", components: [_]}] = Links.ios_apps(aasa())
    # Older AASA files use a single appID.
    old = %{"applinks" => %{"details" => [%{"appID" => "T.app", "paths" => ["*"]}]}}
    assert [%{app_id: "T.app"}] = Links.ios_apps(old)
    assert Links.android_apps(%{"not" => "a list"}) == []
  end

  test "verifies an Android card: package and fingerprint" do
    {:ok, card} = AppCard.parse(android_card())
    ok = %{"notes.example" => %{assetlinks: assetlinks(), aasa: nil}}
    assert {:verified, %{"notes.example" => :ok}} = Links.verify(card, ok)

    wrong_key = %{
      "notes.example" => %{assetlinks: assetlinks("com.example.notes", ["AA:BB"]), aasa: nil}
    }

    assert {:unverified, %{"notes.example" => :fingerprint_mismatch}} =
             Links.verify(card, wrong_key)

    other_pkg = %{"notes.example" => %{assetlinks: assetlinks("com.evil"), aasa: nil}}

    assert {:unverified, %{"notes.example" => :package_not_listed}} =
             Links.verify(card, other_pkg)

    assert {:unverified, %{"notes.example" => :no_assetlinks}} = Links.verify(card, %{})

    {:ok, unclaimed} = AppCard.parse(android_card(%{"domains" => []}))
    assert {:unclaimed, %{}} = Links.verify(unclaimed, %{})
  end

  test "verifies an iOS card against AASA appIDs" do
    {:ok, card} = AppCard.parse(ios_card())
    assert {:verified, _} = Links.verify(card, %{"notes.example" => %{aasa: aasa()}})

    assert {:unverified, %{"notes.example" => :app_id_not_listed}} =
             Links.verify(card, %{"notes.example" => %{aasa: aasa("ZZZZZ99999.other")}})
  end

  test "fetches link documents, honoring the content-type rule for assetlinks" do
    stub = Stub.start(link_routes())
    docs = Links.fetch(["notes.example"], resolve: fn _ -> stub.url end, timeout: 1_000)
    assert %{"notes.example" => %{assetlinks: [_, _], aasa: %{"applinks" => _}}} = docs

    text =
      Stub.start(%{
        {"GET", "/.well-known/assetlinks.json"} => fn _, _ ->
          {200, [{"content-type", "text/plain"}], JSON.encode!(assetlinks())}
        end,
        {"GET", "/.well-known/apple-app-site-association"} => fn _, _ ->
          {301, [{"location", "https://elsewhere.example/aasa"}], ""}
        end
      })

    assert %{"h" => %{assetlinks: nil, aasa: nil}} =
             Links.fetch(["h"], resolve: fn _ -> text.url end, timeout: 1_000)
  end

  test "expands link templates only onto allowed https hosts" do
    hosts = ["notes.example"]

    assert {:ok, "https://notes.example/n/a%2Fb%20c"} =
             Links.expand("https://notes.example/n/{id}", %{"id" => "a/b c"}, hosts)

    assert {:ok, "https://notes.example/n/7"} =
             Links.expand("https://notes.example/n/{id}", %{"id" => 7}, hosts)

    assert {:error, {:missing_template_value, "id", _}} =
             Links.expand("https://notes.example/n/{id}", %{}, hosts)

    assert {:error, :url_not_allowed} =
             Links.expand("https://evil.example/{id}", %{"id" => "x"}, hosts)

    # A value cannot change the host: it is percent-encoded.
    assert {:ok, "https://notes.example/x%40evil.example"} =
             Links.expand("https://notes.example/{u}", %{"u" => "x@evil.example"}, hosts)

    assert {:error, :url_not_allowed} =
             Links.expand("https://{h}/n", %{"h" => "evil.example"}, hosts)
  end
end
