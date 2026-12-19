defmodule Uapg.Discovery.Probes do
  @moduledoc """
  One probe per protocol. Each takes the normalized base URL (scheme://host[:port],
  no trailing slash) and returns `{:ok, finding}` or `{:error, reason}`.

  A finding is a map with at least `:protocol`, `:url` and `:version`, plus
  `:document` (the parsed discovery document) and protocol-specific fields.

  Sources:

    * Poppy 1.0 section 3: `/.well-known/poppy.json`; `organization.domain`
      must be the host that served it.
    * AI Catalog 0.9 (MCP SEP-2127 Server Cards, A2A): `/.well-known/ai-catalog.json`,
      entries of type `application/mcp-server-card+json` (card by `url` or
      inline `data`, whose `remotes[]` give MCP endpoints) and
      `application/a2a-agent-card+json` (card `url`).
    * A2A 1.0.1 section 8: `/.well-known/agent-card.json`.
    * UCP 2026-08-25 overview: business profile at `/.well-known/ucp`.
    * MCP 2026-07-28 Streamable HTTP: POST `server/discover` with
      `MCP-Protocol-Version` and `Mcp-Method` headers; on a 400 without a
      recognized modern error, or a 404 that is not a JSON-RPC error, fall back
      to the legacy `initialize` handshake (2025-11-25), as the spec's
      Backward Compatibility section describes.
    * OpenAPI: `/openapi.json`, a 3.x document.
    * Android Digital Asset Links: `/.well-known/assetlinks.json`, HTTP 200,
      `application/json`, apps with the App Links relation
      (developer.android.com/training/app-links/configure-assetlinks).
    * Apple associated domains: `/.well-known/apple-app-site-association`
      (developer.apple.com/documentation/xcode/supporting-associated-domains).
    * UAPG Mobile App Cards listed in an AI Catalog
      (`application/vnd.uapg.mobile-app-card+json`, spec/mobile/README.md §4.1).
  """

  alias Uapg.HTTP

  @mcp_modern "2026-07-28"
  @mcp_legacy "2025-11-25"
  # -32020 HeaderMismatch, -32021 MissingRequiredClientCapability,
  # -32022 UnsupportedProtocolVersion (MCP 2026-07-28 error allocation).
  @mcp_modern_errors [-32020, -32021, -32022]
  @client_info %{"name" => "uapg", "version" => Mix.Project.config()[:version]}

  @spec run(atom(), String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def run(:poppy, base, opts), do: poppy(base, opts)
  def run(:ai_catalog, base, opts), do: ai_catalog(base, opts)
  def run(:a2a, base, opts), do: a2a(base, opts)
  def run(:ucp, base, opts), do: ucp(base, opts)
  def run(:mcp, base, opts), do: mcp(base, opts)
  def run(:openapi, base, opts), do: openapi(base, opts)
  def run(:app_links, base, opts), do: app_links(base, opts)
  def run(:apple_app_site, base, opts), do: apple_app_site(base, opts)

  # --- Poppy -------------------------------------------------------------

  def poppy(base, opts) do
    url = base <> "/.well-known/poppy.json"

    with {:ok, doc} <- get_json(url, opts),
         %{"protocol_version" => v, "organization" => %{"domain" => domain}} <- doc,
         :ok <- same_host(domain, base) do
      {:ok,
       %{
         protocol: :poppy,
         url: url,
         version: v,
         document: doc,
         apis: Map.get(doc, "apis", []),
         scope_hints: get_in(doc, ["auth", "scope_hints"]) || %{}
       }}
    else
      {:error, _} = e -> e
      _ -> {:error, :not_poppy}
    end
  end

  defp same_host(domain, base) do
    if String.downcase(domain) == String.downcase(URI.parse(base).host || ""),
      do: :ok,
      else: {:error, {:domain_mismatch, domain}}
  end

  # --- A2A ---------------------------------------------------------------

  def a2a(base, opts), do: a2a_card(base <> "/.well-known/agent-card.json", opts)

  @doc "Fetch an A2A Agent Card from an exact URL (well-known or from a catalog)."
  def a2a_card(url, opts) do
    with {:ok, %{"name" => _} = card} <- get_json(url, opts) do
      {version, interfaces} =
        case card do
          %{"supportedInterfaces" => ifs} when is_list(ifs) ->
            {"1.x", ifs}

          %{"url" => u} ->
            {card["protocolVersion"] || "0.x",
             [%{"url" => u, "protocolBinding" => card["preferredTransport"] || "JSONRPC"}]}

          _ ->
            {"unknown", []}
        end

      {:ok,
       %{
         protocol: :a2a,
         url: url,
         version: version,
         document: card,
         interfaces: interfaces,
         skills: Map.get(card, "skills", [])
       }}
    else
      {:ok, _} -> {:error, :not_agent_card}
      e -> e
    end
  end

  # --- AI Catalog ----------------------------------------------------------

  @mcp_card "application/mcp-server-card+json"
  @a2a_card "application/a2a-agent-card+json"
  @max_cards 8

  def ai_catalog(base, opts) do
    url = base <> "/.well-known/ai-catalog.json"
    accept = "application/ai-catalog+json, application/json"

    case get_json(url, opts, accept) do
      {:ok, %{"specVersion" => v, "entries" => entries} = doc}
      when is_binary(v) and is_list(entries) ->
        entries = Enum.filter(entries, &is_map/1)

        {:ok,
         %{
           protocol: :ai_catalog,
           url: url,
           version: v,
           document: doc,
           entries:
             Enum.map(entries, &Map.take(&1, ["identifier", "type", "url", "displayName"])),
           mcp_endpoints: mcp_endpoints(entries, opts),
           mobile_app_cards: mobile_app_cards(entries, opts),
           a2a_cards: for(%{"type" => @a2a_card, "url" => u} <- entries, is_binary(u), do: u)
         }}

      {:ok, _} ->
        {:error, :not_ai_catalog}

      e ->
        e
    end
  end

  # Streamable HTTP endpoints from the MCP Server Cards a catalog lists,
  # inline (`data`) or fetched (`url`). A card that fails to load is skipped.
  defp mcp_endpoints(entries, opts) do
    entries
    |> Enum.filter(&(&1["type"] == @mcp_card))
    |> Enum.take(@max_cards)
    |> Enum.flat_map(fn
      %{"data" => %{} = card} ->
        remotes(card)

      %{"url" => u} when is_binary(u) ->
        with({:ok, card} <- get_json(u, opts, @mcp_card), do: remotes(card), else: (_ -> []))

      _ ->
        []
    end)
    |> Enum.uniq()
  end

  defp remotes(%{"remotes" => rs}) when is_list(rs) do
    for %{"type" => "streamable-http", "url" => u} <- rs,
        is_binary(u),
        not String.contains?(u, "{"),
        do: u
  end

  defp remotes(_), do: []

  # Mobile App Cards a catalog lists, inline or fetched. Invalid cards are skipped.
  @mobile_card Uapg.Mobile.AppCard.media_type()

  defp mobile_app_cards(entries, opts) do
    entries
    |> Enum.filter(&(&1["type"] == @mobile_card))
    |> Enum.take(@max_cards)
    |> Enum.flat_map(fn
      %{"data" => %{} = card} ->
        parsed_card(card)

      %{"url" => u} when is_binary(u) ->
        with(
          {:ok, card} <- get_json(u, opts, @mobile_card),
          do: parsed_card(card),
          else: (_ -> [])
        )

      _ ->
        []
    end)
  end

  defp parsed_card(card) do
    case Uapg.Mobile.AppCard.parse(card) do
      {:ok, c} -> [c]
      {:error, _} -> []
    end
  end

  # --- verified links (mobile apps) ----------------------------------------

  def app_links(base, opts) do
    url = base <> "/.well-known/assetlinks.json"

    case Uapg.Mobile.Links.assetlinks(base, opts) do
      nil ->
        {:error, :not_found}

      doc ->
        case Uapg.Mobile.Links.android_apps(doc) do
          [] ->
            {:error, :no_android_apps}

          apps ->
            {:ok, %{protocol: :app_links, url: url, version: "1", document: doc, apps: apps}}
        end
    end
  end

  def apple_app_site(base, opts) do
    url = base <> "/.well-known/apple-app-site-association"

    case Uapg.Mobile.Links.aasa(base, opts) do
      nil ->
        {:error, :not_found}

      doc ->
        apps = Uapg.Mobile.Links.ios_apps(doc)

        if apps == [] and not Map.has_key?(doc, "webcredentials") and
             not Map.has_key?(doc, "appclips") do
          {:error, :no_ios_apps}
        else
          {:ok, %{protocol: :apple_app_site, url: url, version: "1", document: doc, apps: apps}}
        end
    end
  end

  # --- UCP ---------------------------------------------------------------

  def ucp(base, opts) do
    url = base <> "/.well-known/ucp"

    case get_json(url, opts) do
      {:ok, %{"ucp" => %{"version" => v} = ucp} = doc} ->
        {:ok,
         %{
           protocol: :ucp,
           url: url,
           version: v,
           document: doc,
           services: Map.get(ucp, "services", %{})
         }}

      {:ok, _} ->
        {:error, :not_ucp}

      e ->
        e
    end
  end

  # --- OpenAPI -----------------------------------------------------------

  def openapi(base, opts) do
    url = base <> "/openapi.json"

    case get_json(url, opts) do
      {:ok, %{"openapi" => "3." <> _ = v} = doc} ->
        {:ok,
         %{
           protocol: :openapi,
           url: url,
           version: v,
           document: doc,
           title: get_in(doc, ["info", "title"])
         }}

      {:ok, _} ->
        {:error, :not_openapi}

      e ->
        e
    end
  end

  # --- MCP ---------------------------------------------------------------

  def mcp(base, opts), do: mcp_at(base <> Keyword.get(opts, :mcp_path, "/mcp"), opts)

  @doc "Probe an MCP Streamable HTTP endpoint at an exact URL."
  def mcp_at(url, opts) do
    case mcp_discover(url, opts) do
      {:ok, finding} -> {:ok, finding}
      {:fallback, _why} -> mcp_initialize(url, opts)
      {:error, _} = e -> e
    end
  end

  defp mcp_discover(url, opts) do
    body = %{
      "jsonrpc" => "2.0",
      "id" => "uapg-discover",
      "method" => "server/discover",
      "params" => %{
        "_meta" => %{
          "io.modelcontextprotocol/protocolVersion" => @mcp_modern,
          "io.modelcontextprotocol/clientInfo" => @client_info,
          "io.modelcontextprotocol/clientCapabilities" => %{}
        }
      }
    }

    headers =
      mcp_headers() ++ [{"mcp-protocol-version", @mcp_modern}, {"mcp-method", "server/discover"}]

    case HTTP.post(url, headers, JSON.encode!(body), opts) do
      {:ok, 200, h, resp} ->
        with {:ok, %{"result" => r}} <- rpc_response(h, resp, "uapg-discover") do
          {:ok,
           %{
             protocol: :mcp,
             url: url,
             version: @mcp_modern,
             era: :modern,
             supported_versions: r["supportedVersions"] || [],
             capabilities: r["capabilities"] || %{},
             server_info: get_in(r, ["_meta", "io.modelcontextprotocol/serverInfo"]),
             instructions: r["instructions"],
             ttl_ms: r["ttlMs"],
             document: r
           }}
        else
          {:ok, %{"error" => err}} -> {:error, {:mcp_error, err}}
          _ -> {:error, :bad_mcp_response}
        end

      {:ok, 400, h, resp} ->
        case rpc_response(h, resp, nil) do
          {:ok, %{"error" => %{"code" => code} = err}} when code in @mcp_modern_errors ->
            # A modern server that rejected this request. Do not fall back.
            {:error, {:mcp_modern_rejected, err}}

          _ ->
            {:fallback, :legacy_400}
        end

      {:ok, 404, h, resp} ->
        case rpc_response(h, resp, nil) do
          {:ok, %{"error" => %{"code" => -32601}}} -> {:fallback, :no_discover_method}
          {:ok, _} -> {:fallback, :legacy_404}
          _ -> {:error, :not_found}
        end

      {:ok, 405, _, _} ->
        {:error, :not_mcp}

      {:ok, status, _, _} ->
        {:error, {:http_status, status}}

      {:error, _} = e ->
        e
    end
  end

  defp mcp_initialize(url, opts) do
    body = %{
      "jsonrpc" => "2.0",
      "id" => "uapg-init",
      "method" => "initialize",
      "params" => %{
        "protocolVersion" => @mcp_legacy,
        "capabilities" => %{},
        "clientInfo" => @client_info
      }
    }

    case HTTP.post(url, mcp_headers(), JSON.encode!(body), opts) do
      {:ok, 200, h, resp} ->
        case rpc_response(h, resp, "uapg-init") do
          {:ok, %{"result" => %{"protocolVersion" => v} = r}} ->
            {:ok,
             %{
               protocol: :mcp,
               url: url,
               version: v,
               era: :legacy,
               supported_versions: [v],
               capabilities: r["capabilities"] || %{},
               server_info: r["serverInfo"],
               instructions: r["instructions"],
               # Legacy servers may have opened a session for this probe.
               session_id: h["mcp-session-id"],
               ttl_ms: nil,
               document: r
             }}

          _ ->
            {:error, :bad_mcp_response}
        end

      {:ok, status, _, _} ->
        {:error, {:http_status, status}}

      {:error, _} = e ->
        e
    end
  end

  defp mcp_headers do
    [{"content-type", "application/json"}, {"accept", "application/json, text/event-stream"}]
  end

  # The response body is one JSON object, or an SSE stream whose events carry
  # JSON-RPC messages; the one we want is the response with our id.
  defp rpc_response(headers, body, id) do
    if String.starts_with?(headers["content-type"] || "", "text/event-stream") do
      body
      |> sse_data()
      |> Enum.find_value(:error, fn data ->
        case JSON.decode(data) do
          {:ok, %{"id" => ^id} = msg} -> {:ok, msg}
          {:ok, %{"error" => _} = msg} when is_nil(id) -> {:ok, msg}
          _ -> nil
        end
      end)
    else
      case JSON.decode(body) do
        {:ok, %{} = msg} -> {:ok, msg}
        _ -> :error
      end
    end
  end

  @doc false
  # SSE: events are separated by a blank line; an event's data is its
  # `data:` lines joined with "\n". Lines starting with ":" are comments.
  def sse_data(body) do
    body
    |> String.replace("\r\n", "\n")
    |> String.split("\n\n", trim: true)
    |> Enum.map(fn event ->
      event
      |> String.split("\n")
      |> Enum.flat_map(fn
        "data:" <> rest -> [String.trim_leading(rest, " ")]
        _ -> []
      end)
      |> Enum.join("\n")
    end)
    |> Enum.reject(&(&1 == ""))
  end

  # --- shared --------------------------------------------------------------

  defp get_json(url, opts, accept \\ "application/json") do
    case HTTP.get(url, [{"accept", accept}], opts) do
      {:ok, 200, _h, body} ->
        case JSON.decode(body) do
          {:ok, %{} = doc} -> {:ok, doc}
          _ -> {:error, :invalid_json}
        end

      {:ok, 404, _, _} ->
        {:error, :not_found}

      {:ok, status, _, _} ->
        {:error, {:http_status, status}}

      {:error, _} = e ->
        e
    end
  end
end
