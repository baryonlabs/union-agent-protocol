defmodule Uapg.DiscoveryTest do
  use ExUnit.Case, async: true

  alias Uapg.Discovery
  alias Uapg.Discovery.{Cache, Result}
  alias Uapg.Test.Stub

  @agent_card %{
    "name" => "Stub Agent",
    "description" => "A local stand-in",
    "version" => "1.0.0",
    "supportedInterfaces" => [%{"url" => "http://127.0.0.1/a2a", "protocolBinding" => "JSONRPC"}],
    "capabilities" => %{},
    "skills" => [
      %{"id" => "echo", "name" => "Echo", "description" => "Echoes", "tags" => ["demo"]}
    ]
  }

  @openapi %{
    "openapi" => "3.1.0",
    "info" => %{"title" => "Stub API", "version" => "1"},
    "paths" => %{}
  }

  defp modern_mcp(ttl \\ 3_600_000) do
    fn _conn, body ->
      %{"method" => "server/discover", "id" => id} = JSON.decode!(body)

      Stub.sse([
        %{
          "jsonrpc" => "2.0",
          "id" => id,
          "result" => %{
            "resultType" => "complete",
            "supportedVersions" => ["2026-07-28"],
            "capabilities" => %{"tools" => %{}},
            "_meta" => %{
              "io.modelcontextprotocol/serverInfo" => %{
                "name" => "stub-mcp",
                "version" => "0.0.1"
              }
            },
            "ttlMs" => ttl,
            "cacheScope" => "public"
          }
        }
      ])
    end
  end

  defp opts(extra \\ []), do: Keyword.merge([cache: false, timeout: 1_000], extra)

  test "finds every protocol a site speaks, in priority order" do
    stub =
      Stub.start(%{
        {"GET", "/.well-known/poppy.json"} => fn _, _ ->
          Stub.json(200, %{
            "protocol_version" => "1.0",
            "organization" => %{"name" => "Stub", "domain" => "127.0.0.1"},
            "auth" => %{
              "scope_hints" => %{
                "orders:write" => %{"changes" => "irreversible", "personal_data" => true}
              }
            },
            "apis" => [%{"type" => "mcp", "url" => "https://127.0.0.1/mcp"}]
          })
        end,
        {"GET", "/.well-known/ai-catalog.json"} => fn _, _ ->
          Stub.json(200, %{"specVersion" => "0.9", "entries" => []})
        end,
        {"GET", "/.well-known/agent-card.json"} => fn _, _ -> Stub.json(200, @agent_card) end,
        {"GET", "/.well-known/ucp"} => fn _, _ ->
          Stub.json(200, %{"ucp" => %{"version" => "2026-08-25", "services" => %{}}})
        end,
        {"POST", "/mcp"} => modern_mcp(),
        {"GET", "/openapi.json"} => fn _, _ -> Stub.json(200, @openapi) end,
        {"GET", "/.well-known/assetlinks.json"} => fn _, _ ->
          Stub.json(200, [
            %{
              "relation" => ["delegate_permission/common.handle_all_urls"],
              "target" => %{
                "namespace" => "android_app",
                "package_name" => "com.example.notes",
                "sha256_cert_fingerprints" => []
              }
            }
          ])
        end,
        {"GET", "/.well-known/apple-app-site-association"} => fn _, _ ->
          Stub.json(200, %{
            "applinks" => %{"details" => [%{"appIDs" => ["ABCDE12345.com.example.notes"]}]}
          })
        end
      })

    assert {:ok, %Result{} = r} = Discovery.discover(stub.url, opts())

    assert Result.protocols(r) ==
             [:poppy, :ai_catalog, :a2a, :ucp, :mcp, :openapi, :app_links, :apple_app_site]

    assert r.errors == %{}

    assert %{version: "1.x", skills: [%{"id" => "echo"}]} = Result.get(r, :a2a)

    assert %{scope_hints: %{"orders:write" => %{"changes" => "irreversible"}}} =
             Result.get(r, :poppy)

    assert %{era: :modern, version: "2026-07-28", server_info: %{"name" => "stub-mcp"}} =
             Result.get(r, :mcp)

    assert %{version: "3.1.0", title: "Stub API"} = Result.get(r, :openapi)
  end

  test "MCP probe sends the 2026-07-28 request headers and _meta" do
    stub = Stub.start(%{{"POST", "/mcp"} => modern_mcp()})
    {:ok, _} = Discovery.discover(stub.url, opts(probes: [:mcp]))

    [req] = Stub.requests(stub)
    assert req.headers["mcp-protocol-version"] == "2026-07-28"
    assert req.headers["mcp-method"] == "server/discover"
    assert req.headers["accept"] =~ "text/event-stream"
    meta = JSON.decode!(req.body)["params"]["_meta"]
    assert meta["io.modelcontextprotocol/protocolVersion"] == "2026-07-28"
    assert meta["io.modelcontextprotocol/clientInfo"]["name"] == "uapg"
  end

  test "legacy MCP server: falls back to initialize" do
    stub =
      Stub.start(%{
        {"POST", "/mcp"} => fn _, body ->
          case JSON.decode!(body) do
            %{
              "method" => "initialize",
              "id" => id,
              "params" => %{"protocolVersion" => "2025-11-25"}
            } ->
              Stub.json(
                200,
                %{
                  "jsonrpc" => "2.0",
                  "id" => id,
                  "result" => %{
                    "protocolVersion" => "2025-11-25",
                    "capabilities" => %{"tools" => %{}},
                    "serverInfo" => %{"name" => "old-mcp", "version" => "1"}
                  }
                },
                [{"mcp-session-id", "sess-1"}]
              )

            _ ->
              # What many legacy servers answer to anything before initialize.
              {400, [], "Bad Request: No valid session ID provided"}
          end
        end
      })

    {:ok, r} = Discovery.discover(stub.url, opts(probes: [:mcp]))

    assert %{
             era: :legacy,
             version: "2025-11-25",
             session_id: "sess-1",
             server_info: %{"name" => "old-mcp"}
           } =
             Result.get(r, :mcp)

    assert Stub.hits(stub, {"POST", "/mcp"}) == 2
  end

  test "modern MCP server rejecting the version: no fallback to initialize" do
    stub =
      Stub.start(%{
        {"POST", "/mcp"} => fn _, _ ->
          Stub.json(400, %{
            "jsonrpc" => "2.0",
            "id" => "uapg-discover",
            "error" => %{
              "code" => -32022,
              "message" => "Unsupported protocol version",
              "data" => %{"supported" => ["2027-01-01"]}
            }
          })
        end
      })

    {:ok, r} = Discovery.discover(stub.url, opts(probes: [:mcp]))
    assert {:mcp_modern_rejected, %{"code" => -32022}} = r.errors.mcp
    assert Stub.hits(stub, {"POST", "/mcp"}) == 1
  end

  test "missing protocols are reported as errors, the rest still found" do
    stub =
      Stub.start(%{
        {"GET", "/.well-known/agent-card.json"} => fn _, _ -> Stub.json(200, @agent_card) end,
        {"GET", "/openapi.json"} => fn _, _ -> Stub.json(200, @openapi) end
      })

    {:ok, r} = Discovery.discover(stub.url, opts())
    assert Result.protocols(r) == [:a2a, :openapi]
    assert r.errors.poppy == :not_found
    assert r.errors.ai_catalog == :not_found
    assert r.errors.ucp == :not_found
    assert r.errors.mcp == :not_found
  end

  test "AI Catalog: MCP Server Cards and A2A cards elsewhere are probed in a second wave" do
    stub =
      Stub.start(%{
        {"GET", "/.well-known/ai-catalog.json"} => fn conn, _ ->
          base = "http://127.0.0.1:#{conn.port}"

          Stub.json(200, %{
            "specVersion" => "0.9",
            "entries" => [
              # Inline Server Card (MCP SEP-2127) with one usable remote and
              # one templated remote, which needs user input and is skipped.
              %{
                "identifier" => "urn:air:127.0.0.1:mcp:weather",
                "type" => "application/mcp-server-card+json",
                "data" => %{
                  "name" => "com.example/weather",
                  "version" => "1.0.0",
                  "description" => "Weather",
                  "remotes" => [
                    %{"type" => "streamable-http", "url" => base <> "/weather/mcp"},
                    %{"type" => "streamable-http", "url" => base <> "/{tenant}/mcp"}
                  ]
                }
              },
              # Server Card fetched by URL.
              %{
                "identifier" => "urn:air:127.0.0.1:mcp:docs",
                "type" => "application/mcp-server-card+json",
                "url" => base <> "/docs/mcp/server-card"
              },
              %{
                "identifier" => "urn:air:127.0.0.1:research:a2a",
                "type" => "application/a2a-agent-card+json",
                "url" => base <> "/agents/research.json"
              },
              %{
                "identifier" => "x",
                "type" => "application/agent-skills+zip",
                "url" => base <> "/s.zip"
              }
            ]
          })
        end,
        {"GET", "/docs/mcp/server-card"} => fn conn, _ ->
          Stub.json(200, %{
            "name" => "com.example/docs",
            "version" => "1",
            "description" => "Docs",
            "remotes" => [
              %{"type" => "streamable-http", "url" => "http://127.0.0.1:#{conn.port}/docs/mcp"}
            ]
          })
        end,
        {"POST", "/weather/mcp"} => modern_mcp(),
        {"POST", "/docs/mcp"} => modern_mcp(),
        {"GET", "/agents/research.json"} => fn _, _ -> Stub.json(200, @agent_card) end
      })

    {:ok, r} = Discovery.discover(stub.url, opts())
    assert Result.protocols(r) == [:ai_catalog, :a2a, :mcp, :mcp]

    via = for f <- r.found, f[:via] == :ai_catalog, do: {f.protocol, URI.parse(f.url).path}

    assert Enum.sort(via) == [
             {:a2a, "/agents/research.json"},
             {:mcp, "/docs/mcp"},
             {:mcp, "/weather/mcp"}
           ]

    assert [%{"type" => "application/mcp-server-card+json"} | _] =
             Result.get(r, :ai_catalog).entries

    [card_req] =
      for req <- Stub.requests(stub), req.key == {"GET", "/docs/mcp/server-card"}, do: req

    assert card_req.headers["accept"] == "application/mcp-server-card+json"
    # The templated remote was not called.
    assert Stub.hits(stub, {"POST", "/{tenant}/mcp"}) == 0
  end

  test "a poppy.json naming another domain is not used" do
    stub =
      Stub.start(%{
        {"GET", "/.well-known/poppy.json"} => fn _, _ ->
          Stub.json(200, %{
            "protocol_version" => "1.0",
            "organization" => %{"domain" => "evil.example"}
          })
        end
      })

    {:ok, r} = Discovery.discover(stub.url, opts(probes: [:poppy]))
    assert r.found == []
    assert r.errors.poppy == {:domain_mismatch, "evil.example"}
  end

  test "a slow probe times out without holding up the others" do
    stub =
      Stub.start(%{
        {"GET", "/.well-known/agent-card.json"} => fn _, _ -> Stub.json(200, @agent_card) end,
        {"GET", "/openapi.json"} => fn _, _ ->
          Process.sleep(1_500)
          Stub.json(200, @openapi)
        end
      })

    {:ok, r} = Discovery.discover(stub.url, opts(probes: [:a2a, :openapi], timeout: 200))
    assert Result.protocols(r) == [:a2a]
    assert Map.has_key?(r.errors, :openapi)
  end

  test "rejects non-HTTP base URLs and normalizes the rest" do
    assert {:error, {:invalid_base_url, _}} = Discovery.discover("file:///etc/passwd", opts())
    assert {:ok, "https://a.example"} = Discovery.normalize("https://a.example:443/some/path")
    assert {:ok, "http://a.example:8080"} = Discovery.normalize("http://a.example:8080/")
  end

  describe "TTL cache" do
    setup do
      {:ok, now} = Agent.start_link(fn -> 0 end)
      name = :"cache_#{System.unique_integer([:positive])}"
      start_supervised!({Cache, name: name, clock: fn -> Agent.get(now, & &1) end})
      %{cache: name, advance: fn ms -> Agent.update(now, &(&1 + ms)) end}
    end

    test "second call is served from cache until the TTL passes", %{
      cache: cache,
      advance: advance
    } do
      stub =
        Stub.start(%{
          {"GET", "/.well-known/agent-card.json"} => fn _, _ -> Stub.json(200, @agent_card) end
        })

      o = [cache: cache, probes: [:a2a], ttl_ms: 1_000, timeout: 1_000]

      assert {:ok, %{cache: :miss}} = Discovery.discover(stub.url, o)
      assert {:ok, %{cache: :hit}} = Discovery.discover(stub.url <> "/ignored/path", o)
      assert Stub.hits(stub, {"GET", "/.well-known/agent-card.json"}) == 1

      advance.(1_001)
      assert {:ok, %{cache: :miss}} = Discovery.discover(stub.url, o)
      assert Stub.hits(stub, {"GET", "/.well-known/agent-card.json"}) == 2
    end

    test "an MCP ttlMs shorter than ttl_ms wins", %{cache: cache, advance: advance} do
      stub = Stub.start(%{{"POST", "/mcp"} => modern_mcp(100)})
      o = [cache: cache, probes: [:mcp], ttl_ms: 60_000, timeout: 1_000]

      assert {:ok, %{cache: :miss}} = Discovery.discover(stub.url, o)
      advance.(50)
      assert {:ok, %{cache: :hit}} = Discovery.discover(stub.url, o)
      advance.(51)
      assert {:ok, %{cache: :miss}} = Discovery.discover(stub.url, o)
    end
  end

  test "SSE parsing joins multi-line data and skips comments" do
    body = ": c\nevent: message\ndata: {\"a\":\ndata: 1}\n\ndata: x\n\n"
    assert Uapg.Discovery.Probes.sse_data(body) == ["{\"a\":\n1}", "x"]
  end
end
