defmodule Uapg.Discovery do
  @moduledoc """
  FR-1, first slice: find out which agent protocols a site speaks.

  All probes run in parallel; findings come back in priority order
  (Poppy, AI Catalog, A2A, UCP, MCP, OpenAPI, then the mobile apps the
  site vouches for through Android App Links and Apple associated domains), which is the order
  a caller should prefer them in. If an AI Catalog lists MCP servers or A2A
  agents at other URLs, a second parallel wave probes those, and their
  findings carry `via: :ai_catalog`. The whole result is cached per base URL for
  `:ttl_ms` (default 5 minutes), or less if the MCP server's
  `server/discover` result asked for a shorter `ttlMs`.

  Options:

    * `:probes` - which protocols to try, in priority order
    * `:mcp_path` - MCP endpoint path (default `"/mcp"`)
    * `:timeout` - per-request timeout in ms (default 5000)
    * `:ttl_ms` - cache lifetime; `0` disables caching for this call
    * `:cache` - cache server, or `false` (default `Uapg.Discovery.Cache`)

  Not done yet (see docs/PRD.md FR-1): headless-browser fallback, AI
  Catalog signatures, honoring HTTP cache headers, following redirects,
  blocking private addresses.
  """

  alias Uapg.Discovery.{Cache, Probes}

  @default_probes [:poppy, :ai_catalog, :a2a, :ucp, :mcp, :openapi, :app_links, :apple_app_site]
  @default_ttl 300_000

  defmodule Result do
    @moduledoc "What discovery found at one base URL."
    @type t :: %__MODULE__{
            base_url: String.t(),
            found: [map()],
            errors: %{atom() => term()},
            cache: :hit | :miss | :off
          }
    defstruct [:base_url, found: [], errors: %{}, cache: :off]

    @doc "The finding for `protocol`, if any."
    def get(%__MODULE__{found: found}, protocol), do: Enum.find(found, &(&1.protocol == protocol))

    @doc "Protocols found, in priority order."
    def protocols(%__MODULE__{found: found}), do: Enum.map(found, & &1.protocol)
  end

  @spec discover(String.t(), keyword()) :: {:ok, Result.t()} | {:error, term()}
  def discover(base_url, opts \\ []) do
    with {:ok, base} <- normalize(base_url) do
      probes = Keyword.get(opts, :probes, @default_probes)
      ttl = Keyword.get(opts, :ttl_ms, @default_ttl)
      cache = Keyword.get(opts, :cache, Cache)
      key = {base, probes, Keyword.get(opts, :mcp_path, "/mcp")}

      if cache && ttl > 0 do
        case Cache.fetch(cache, key, fn ->
               {:ok, r} = run(base, probes, opts)
               {:ok, r, ttl_for(r, ttl)}
             end) do
          {:ok, r, hit} -> {:ok, %{r | cache: hit}}
          e -> e
        end
      else
        run(base, probes, opts)
      end
    end
  end

  defp run(base, probes, opts) do
    wave1 = parallel(Enum.map(probes, &{&1, {:probe, &1}}), base, opts)
    found1 = for {_p, {:ok, f}} <- wave1, do: f
    errors = for {p, {:error, e}} <- wave1, into: %{}, do: {p, e}

    wave2 =
      found1
      |> catalog_targets(found1)
      |> parallel(base, opts)

    found2 = for {_p, {:ok, f}} <- wave2, do: Map.put(f, :via, :ai_catalog)

    errors =
      Enum.reduce(wave2, errors, fn
        {{p, url}, {:error, e}}, acc ->
          Map.update(acc, :ai_catalog_targets, %{{p, url} => e}, &Map.put(&1, {p, url}, e))

        _, acc ->
          acc
      end)

    {:ok, %Result{base_url: base, found: sort(found1 ++ found2, probes), errors: errors}}
  end

  # Endpoints an AI Catalog points at that wave 1 has not already covered.
  defp catalog_targets(found, already) do
    seen = MapSet.new(already, & &1.url)

    case Enum.find(found, &(&1.protocol == :ai_catalog)) do
      nil ->
        []

      cat ->
        (for(u <- cat.mcp_endpoints, do: {{:mcp, u}, {:mcp_at, u}}) ++
           for(u <- cat.a2a_cards, do: {{:a2a, u}, {:a2a_card, u}}))
        |> Enum.reject(fn {{_p, u}, _} -> MapSet.member?(seen, u) end)
    end
  end

  defp parallel([], _base, _opts), do: []

  defp parallel(jobs, base, opts) do
    timeout = Keyword.get(opts, :timeout, 5_000)

    jobs
    |> Task.async_stream(fn {key, job} -> {key, call(job, base, opts)} end,
      ordered: true,
      max_concurrency: length(jobs),
      # The MCP probe may make two requests (discover, then initialize).
      timeout: timeout * 2 + 1_000,
      on_timeout: :kill_task
    )
    |> Enum.zip(jobs)
    |> Enum.map(fn
      {{:ok, res}, _job} -> res
      {{:exit, reason}, {key, _}} -> {key, {:error, {:exit, reason}}}
    end)
  end

  defp call({:probe, p}, base, opts), do: Probes.run(p, base, opts)
  defp call({:mcp_at, url}, _base, opts), do: Probes.mcp_at(url, opts)
  defp call({:a2a_card, url}, _base, opts), do: Probes.a2a_card(url, opts)

  defp sort(found, probes) do
    rank = probes |> Enum.with_index() |> Map.new()
    Enum.sort_by(found, &Map.get(rank, &1.protocol, length(probes)))
  end

  defp ttl_for(%Result{} = r, ttl) do
    case Result.get(r, :mcp) do
      %{ttl_ms: t} when is_integer(t) and t >= 0 -> min(t, ttl)
      _ -> ttl
    end
  end

  @doc false
  def normalize(url) do
    case URI.parse(url) do
      %URI{scheme: s, host: h, port: port}
      when s in ["http", "https"] and is_binary(h) and h != "" ->
        default = if s == "https", do: 443, else: 80
        {:ok, "#{s}://#{h}" <> if(port in [nil, default], do: "", else: ":#{port}")}

      _ ->
        {:error, {:invalid_base_url, url}}
    end
  end
end
