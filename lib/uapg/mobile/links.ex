defmodule Uapg.Mobile.Links do
  @moduledoc """
  Verified links: which apps a website vouches for, and checking a Mobile
  App Card's app identity against that (Mobile Extension §4.3).

  Sources:

    * Android Digital Asset Links, `/.well-known/assetlinks.json`: a list of
      statements; App Links use relation
      `delegate_permission/common.handle_all_urls` and an `android_app`
      target with `package_name` and `sha256_cert_fingerprints`. Android 15+
      dynamic App Links add `relation_extensions[...].dynamic_app_link_components`.
      (developer.android.com/training/app-links/verify-android-applinks)
    * Apple associated domains, `/.well-known/apple-app-site-association`:
      `applinks.details[].appIDs` (older files: `appID`) and `components`.
      (developer.apple.com/documentation/xcode/supporting-associated-domains)
  """

  alias Uapg.HTTP
  alias Uapg.Mobile.AppCard

  @handle_all_urls "delegate_permission/common.handle_all_urls"

  @type android_app :: %{package: String.t(), fingerprints: [String.t()], components: [map()]}
  @type ios_app :: %{app_id: String.t(), components: [map()]}
  @type trust :: :verified | :unverified | :unclaimed

  @doc "Android apps an `assetlinks.json` statement list vouches for (App Links relation only)."
  @spec android_apps(term()) :: [android_app()]
  def android_apps(statements) when is_list(statements) do
    for %{"relation" => rels, "target" => %{"namespace" => "android_app"} = t} = st <- statements,
        is_list(rels),
        @handle_all_urls in rels,
        is_binary(t["package_name"]) do
      %{
        package: t["package_name"],
        fingerprints:
          t |> Map.get("sha256_cert_fingerprints", []) |> List.wrap() |> Enum.map(&upcase/1),
        components:
          get_in(st, ["relation_extensions", @handle_all_urls, "dynamic_app_link_components"]) ||
            []
      }
    end
  end

  def android_apps(_), do: []

  @doc "iOS apps an `apple-app-site-association` file lists for universal links."
  @spec ios_apps(term()) :: [ios_app()]
  def ios_apps(%{"applinks" => %{"details" => details}}) when is_list(details) do
    for %{} = d <- details,
        id <- List.wrap(d["appIDs"] || d["appID"]),
        is_binary(id) do
      %{app_id: id, components: List.wrap(d["components"])}
    end
  end

  def ios_apps(_), do: []

  @doc """
  Check a card's app identity against the link documents of its domains.

  `docs` maps each host to `%{assetlinks: doc | nil, aasa: doc | nil}`
  (what `fetch/2` returns). Returns the overall trust and a reason per
  domain.
  """
  @spec verify(AppCard.t(), %{String.t() => map()}) :: {trust(), %{String.t() => term()}}
  def verify(%AppCard{domains: []}, _docs), do: {:unclaimed, %{}}

  def verify(%AppCard{domains: domains} = card, docs) do
    reasons = Map.new(domains, fn host -> {host, verify_host(card, Map.get(docs, host, %{}))} end)
    trust = if Enum.all?(reasons, fn {_, r} -> r == :ok end), do: :verified, else: :unverified
    {trust, reasons}
  end

  defp verify_host(%AppCard{platform: :android} = card, %{assetlinks: doc}) when is_list(doc) do
    case Enum.filter(android_apps(doc), &(&1.package == card.app_id)) do
      [] ->
        :package_not_listed

      apps ->
        listed = Enum.flat_map(apps, & &1.fingerprints)
        claimed = Enum.map(card.signing_certs, &upcase/1)

        if claimed == [] or Enum.any?(claimed, &(&1 in listed)),
          do: :ok,
          else: :fingerprint_mismatch
    end
  end

  defp verify_host(%AppCard{platform: :ios} = card, %{aasa: %{} = doc}) do
    if Enum.any?(ios_apps(doc), &(&1.app_id == card.app_id)), do: :ok, else: :app_id_not_listed
  end

  defp verify_host(%AppCard{platform: :android}, _), do: :no_assetlinks
  defp verify_host(%AppCard{platform: :ios}, _), do: :no_aasa

  @doc """
  Fetch the link documents for each host. `:resolve` (a 1-arity fun from
  host to base URL, default `"https://" <> host`) is for tests and private
  deployments. Hosts are fetched in parallel; a failed fetch gives `nil`.
  """
  @spec fetch([String.t()], keyword()) :: %{String.t() => map()}
  def fetch(hosts, opts \\ []) do
    resolve = Keyword.get(opts, :resolve, &("https://" <> &1))
    timeout = Keyword.get(opts, :timeout, 5_000)

    hosts
    |> Enum.uniq()
    |> Task.async_stream(
      fn host ->
        base = resolve.(host)
        {host, %{assetlinks: assetlinks(base, opts), aasa: aasa(base, opts)}}
      end,
      timeout: timeout * 2 + 1_000,
      on_timeout: :kill_task,
      max_concurrency: 8
    )
    |> Enum.flat_map(fn
      {:ok, pair} -> [pair]
      {:exit, _} -> []
    end)
    |> Map.new()
  end

  @doc """
  `assetlinks.json` at `base`, or `nil`. HTTP 200 and `application/json`
  only, as the Digital Asset Links rules require; redirects are not followed.
  """
  def assetlinks(base, opts) do
    with {:ok, 200, h, body} <- HTTP.get(base <> "/.well-known/assetlinks.json", [], opts),
         true <- String.starts_with?(h["content-type"] || "", "application/json"),
         {:ok, list} when is_list(list) <- JSON.decode(body) do
      list
    else
      _ -> nil
    end
  end

  @doc "`apple-app-site-association` at `base`, or `nil`. HTTP 200 only, no redirects."
  def aasa(base, opts) do
    with {:ok, 200, _h, body} <-
           HTTP.get(base <> "/.well-known/apple-app-site-association", [], opts),
         {:ok, %{} = doc} <- JSON.decode(body) do
      doc
    else
      _ -> nil
    end
  end

  @doc """
  Expand a level-1 RFC 6570 template (`{name}`) with percent-encoded
  values, and check the result is an `https` URL on one of `hosts`.
  """
  @spec expand(String.t(), map(), [String.t()]) :: {:ok, String.t()} | {:error, term()}
  def expand(template, args, hosts) do
    with {:ok, url} <- substitute(template, args),
         %URI{scheme: "https", host: host} when is_binary(host) <- URI.parse(url),
         true <- String.downcase(host) in hosts do
      {:ok, url}
    else
      {:error, _} = e -> e
      _ -> {:error, :url_not_allowed}
    end
  end

  defp substitute(template, args) do
    Regex.split(~r/\{[A-Za-z0-9_]+\}/, template, include_captures: true)
    |> Enum.reduce_while({:ok, ""}, fn
      "{" <> rest = part, {:ok, acc} ->
        name = String.trim_trailing(rest, "}")

        case Map.fetch(args, name) do
          {:ok, v} when is_binary(v) or is_number(v) or is_boolean(v) ->
            {:cont, {:ok, acc <> URI.encode(to_string(v), &URI.char_unreserved?/1)}}

          _ ->
            {:halt, {:error, {:missing_template_value, name, part}}}
        end

      part, {:ok, acc} ->
        {:cont, {:ok, acc <> part}}
    end)
  end

  defp upcase(s) when is_binary(s), do: String.upcase(s)
  defp upcase(s), do: s
end
