defmodule Uapg.Mobile do
  @moduledoc """
  UAPG Mobile Extension (draft 0.3, `spec/mobile/README.md`): reach the
  functions apps already register on a phone (Android AppFunctions, iOS App
  Intents, verified links) and the agents inside those apps.

  An outside agent cannot call another app's AppFunctions or App Intents
  through the OS (privileged permission / no public API; see
  docs/research.md). So a bridge inside the app connects out to the gateway,
  announces a Mobile App Card, and runs invocations with the app's own
  rights.

    * `Uapg.Mobile.Hub` - devices, cards, invocations (a process)
    * `Uapg.Mobile.Plug` - the JSON-RPC endpoint bridges talk to (needs `:plug`)
    * `announce/4` - parse and verify cards, then store them
    * `discover/2` - what a website says about its apps
  """

  alias Uapg.Mobile.{AppCard, CardSignature, Hub, Links, Normalize}

  @doc """
  Parse cards a device sent, verify each app against its domains'
  `assetlinks.json` / `apple-app-site-association`, and store the valid
  ones. Link documents are fetched in the caller's process, not the hub's.

  A card that carries a `signature` (draft 0.3 §3.2) is accepted only if the
  signature verifies; `require_signed: true` also rejects unsigned cards.
  When the hub requires app attestation, cards for apps the device did not
  attest are rejected.

  Options are passed to `Links.fetch/2` and `CardSignature.verify/2`
  (`:resolve`, `:timeout`), plus `:require_signed`.
  """
  @spec announce(GenServer.server(), String.t(), [term()], keyword()) ::
          {:ok, %{accepted: [map()], rejected: [map()]}} | {:error, :unknown_device}
  def announce(hub, device_id, cards, opts \\ []) when is_list(cards) do
    parsed =
      Enum.map(cards, fn c ->
        {c, if(too_large?(c), do: {:error, [:too_large]}, else: AppCard.parse(c))}
      end)

    parsed = Enum.map(parsed, fn {raw, r} -> {raw, check_signature(r, raw, opts)} end)
    ok = for {_raw, {:ok, card}} <- parsed, do: card
    docs = ok |> Enum.flat_map(& &1.domains) |> Links.fetch(opts)
    verified = Enum.map(ok, fn card -> {card, elem(Links.verify(card, docs), 0)} end)

    with {:ok, %{rejected: refused, attested: attested}} <-
           Hub.put_cards(hub, device_id, verified) do
      refused_refs = Map.new(refused)

      {:ok,
       %{
         accepted:
           for {card, trust} <- verified, not Map.has_key?(refused_refs, card.app_ref) do
             %{
               app_ref: card.app_ref,
               trust: trust,
               functions: length(card.functions),
               signed_by: card.signed_by,
               attested: card.app_ref in attested
             }
           end,
         rejected:
           for {raw, {:error, reasons}} <- parsed do
             %{app_ref: app_ref(raw), reasons: reasons}
           end ++ for({ref, why} <- refused, do: %{app_ref: ref, reasons: [why]})
       }}
    end
  end

  defp check_signature({:ok, card}, raw, opts) do
    case CardSignature.verify(raw, opts) do
      {:ok, signer} ->
        {:ok, %{card | signed_by: signer}}

      :unsigned ->
        if Keyword.get(opts, :require_signed, false),
          do: {:error, [:unsigned]},
          else: {:ok, card}

      {:error, why} ->
        {:error, [{:bad_signature, why}]}
    end
  end

  defp check_signature(other, _raw, _opts), do: other

  defp too_large?(card) do
    byte_size(JSON.encode!(card)) > AppCard.max_bytes()
  rescue
    _ -> true
  end

  defp app_ref(%{"app" => %{"platform" => p, "id" => id}}) when is_binary(p) and is_binary(id),
    do: "#{p}:#{id}"

  defp app_ref(_), do: nil

  @doc """
  What a website says about its mobile apps: Mobile App Cards listed in its
  AI Catalog (verified against the same host's link documents), and one
  "open link" capability per app its `assetlinks.json` /
  `apple-app-site-association` vouch for.
  """
  @spec discover(String.t(), keyword()) ::
          {:ok,
           %{
             cards: [{AppCard.t(), Links.trust()}],
             capabilities: [Uapg.Model.UnionCapability.t()],
             result: Uapg.Discovery.Result.t()
           }}
          | {:error, term()}
  def discover(base_url, opts \\ []) do
    probes = [:ai_catalog, :app_links, :apple_app_site]

    with {:ok, result} <- Uapg.Discovery.discover(base_url, Keyword.put(opts, :probes, probes)) do
      host = URI.parse(result.base_url).host

      docs = %{
        assetlinks: finding_doc(result, :app_links),
        aasa: finding_doc(result, :apple_app_site)
      }

      cards =
        case Uapg.Discovery.Result.get(result, :ai_catalog) do
          %{mobile_app_cards: cards} -> cards
          _ -> []
        end

      other_hosts = cards |> Enum.flat_map(& &1.domains) |> Enum.reject(&(&1 == host))
      all_docs = Map.put(Links.fetch(other_hosts, opts), host, docs)

      cards =
        for card <- cards,
            {:ok, card} <- [check_signature({:ok, card}, card.raw, opts)],
            do: {card, elem(Links.verify(card, all_docs), 0)}

      caps =
        Enum.flat_map(cards, fn {card, trust} ->
          card
          |> Normalize.capabilities(endpoint: result.base_url)
          |> Enum.map(&update_in(&1.source.native, fn n -> Map.put(n, :trust, trust) end))
        end) ++ Normalize.link_capabilities(host, docs)

      {:ok, %{cards: cards, capabilities: caps, result: result}}
    end
  end

  defp finding_doc(result, protocol) do
    case Uapg.Discovery.Result.get(result, protocol) do
      %{document: doc} -> doc
      _ -> nil
    end
  end
end
