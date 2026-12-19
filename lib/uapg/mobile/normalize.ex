defmodule Uapg.Mobile.Normalize do
  @moduledoc """
  Mobile functions in and out of the normalized model (Mobile Extension §3.1, §5).

    * `capabilities/2`: card functions → `UnionCapability`, so a phone's
      function is usable as an MCP tool or an A2A skill through the existing
      converters.
    * `from_app_function/1`, `from_app_intent/1`: platform metadata → a card
      function (JSON), for bridges and build steps that write the card.
    * `link_capabilities/2`: a website's verified-link apps → one "open link"
      capability per app.

  Platform input formats. Neither platform publishes a JSON form of its
  metadata, so these functions take a JSON rendering whose field names follow
  the platform API:

    * AppFunctions (`androidx.appfunctions.metadata.AppFunctionMetadata`):
      `%{"id", "description", "parameters" => [%{"name", "isRequired",
      "description", "dataType" => %{"type", "items"?, "enumValues"?}}],
      "response" => %{"dataType" => ...}}`. Types: `string`, `int`, `long`,
      `float`, `double`, `boolean`, `bytes`, `array`, `object`.
    * App Intents: `%{"intent", "title", "description", "schema"?,
      "parameters" => [%{"name", "type", "optional", "values"?}],
      "requestsConfirmation"?}`. Types: `string`, `int`, `double`, `bool`,
      `date`, `url`, `entity` (an entity id), `enum` (with `values`).
  """

  alias Uapg.Mobile.AppCard
  alias Uapg.Mobile.AppCard.Func
  alias Uapg.Model.UnionCapability, as: Cap

  @doc "Every function of `card` as a `UnionCapability`. `:endpoint` names where it runs."
  @spec capabilities(AppCard.t(), keyword()) :: [Cap.t()]
  def capabilities(%AppCard{} = card, opts \\ []) do
    endpoint = Keyword.get(opts, :endpoint)
    Enum.map(card.functions, &capability(card, &1, endpoint))
  end

  @spec capability(AppCard.t(), Func.t(), String.t() | nil) :: Cap.t()
  def capability(%AppCard{} = card, %Func{} = f, endpoint) do
    %Cap{
      id: card.app_ref <> "#" <> f.id,
      name: f.title || f.id,
      description: f.description,
      input_schema: f.input_schema,
      output_schema: f.output_schema,
      tags: ["mobile", Atom.to_string(card.platform), binding_kind(f.binding)],
      read_only: f.changes == :none,
      destructive: if(f.changes == :irreversible, do: true),
      open_world: f.open_world,
      changes: f.changes,
      source: %{
        protocol: :uapg_mobile,
        endpoint: endpoint,
        native: %{app_ref: card.app_ref, function: f.id, binding: f.binding}
      }
    }
  end

  defp binding_kind({kind, _}), do: Atom.to_string(kind)
  defp binding_kind({kind, _, _}), do: Atom.to_string(kind)
  defp binding_kind(:handler), do: "handler"

  # --- AppFunctions ------------------------------------------------------

  @doc """
  A card function (JSON map) from an AppFunctions metadata rendering. The
  card `id` is the part of the AppFunction id after the last `#` (Jetpack
  ids look like `com.example.NoteFunctions#createNote`). `changes` stays
  unknown: the shape of `behaviorHints` (1.1.0-alpha02) is not verified yet.
  """
  @spec from_app_function(map()) :: map()
  def from_app_function(%{"id" => fid} = m) do
    params = Map.get(m, "parameters", [])

    %{
      "id" => fid |> String.split("#") |> List.last() |> safe_id(),
      "description" => m["description"] || "",
      "inputSchema" => %{
        "type" => "object",
        "properties" =>
          Map.new(params, fn p ->
            {p["name"], af_type(p["dataType"]) |> put_desc(p["description"])}
          end),
        "required" => for(p <- params, p["isRequired"] != false, do: p["name"]),
        "additionalProperties" => false
      },
      "binding" => %{"kind" => "appfunction", "functionId" => fid}
    }
    |> put_opt("outputSchema", m |> get_in(["response", "dataType"]) |> af_output())
  end

  defp af_type(%{"type" => t} = d) when t in ["int", "long"], do: enum(%{"type" => "integer"}, d)
  defp af_type(%{"type" => t}) when t in ["float", "double"], do: %{"type" => "number"}
  defp af_type(%{"type" => "boolean"}), do: %{"type" => "boolean"}
  defp af_type(%{"type" => "string"} = d), do: enum(%{"type" => "string"}, d)

  defp af_type(%{"type" => "bytes"}),
    do: %{"type" => "string", "contentEncoding" => "base64"}

  defp af_type(%{"type" => "array"} = d), do: %{"type" => "array", "items" => af_type(d["items"])}
  defp af_type(%{"type" => "object"}), do: %{"type" => "object"}
  defp af_type(_), do: %{}

  defp af_output(nil), do: nil
  defp af_output(%{"type" => "object"} = d), do: af_type(d)
  # Card output schemas describe an object; wrap anything else.
  defp af_output(d), do: %{"type" => "object", "properties" => %{"value" => af_type(d)}}

  defp enum(schema, %{"enumValues" => vals}) when is_list(vals), do: Map.put(schema, "enum", vals)
  defp enum(schema, _), do: schema

  # --- App Intents -------------------------------------------------------

  @doc "A card function (JSON map) from an App Intent description."
  @spec from_app_intent(map()) :: map()
  def from_app_intent(%{"intent" => intent} = m) do
    params = Map.get(m, "parameters", [])

    %{
      "id" => safe_id(intent),
      "title" => m["title"],
      "description" => m["description"] || "",
      "inputSchema" => %{
        "type" => "object",
        "properties" => Map.new(params, fn p -> {p["name"], ai_type(p)} end),
        "required" => for(p <- params, p["optional"] != true, do: p["name"]),
        "additionalProperties" => false
      },
      "binding" => %{"kind" => "appintent", "intent" => intent} |> put_opt("schema", m["schema"])
    }
    |> put_opt("confirmation", if(m["requestsConfirmation"] == true, do: "device"))
    |> Enum.reject(fn {_, v} -> is_nil(v) end)
    |> Map.new()
  end

  defp ai_type(%{"type" => "string"}), do: %{"type" => "string"}
  defp ai_type(%{"type" => "int"}), do: %{"type" => "integer"}
  defp ai_type(%{"type" => "double"}), do: %{"type" => "number"}
  defp ai_type(%{"type" => "bool"}), do: %{"type" => "boolean"}
  defp ai_type(%{"type" => "date"}), do: %{"type" => "string", "format" => "date-time"}
  defp ai_type(%{"type" => "url"}), do: %{"type" => "string", "format" => "uri"}

  defp ai_type(%{"type" => "entity"}),
    do: %{"type" => "string", "description" => "AppEntity identifier"}

  defp ai_type(%{"type" => "enum", "values" => vals}) when is_list(vals),
    do: %{"type" => "string", "enum" => vals}

  defp ai_type(_), do: %{}

  # --- verified links ------------------------------------------------------

  @doc """
  One capability per app a site's link documents vouch for: open a URL on
  `host` in that app. Takes the `%{assetlinks:, aasa:}` map `Links.fetch/2`
  returns. `changes` is unknown: a link can trigger anything the app does
  with it, so opening one goes through HITL like any unknown capability.
  """
  @spec link_capabilities(String.t(), map()) :: [Cap.t()]
  def link_capabilities(host, docs) do
    android =
      for a <- Uapg.Mobile.Links.android_apps(docs[:assetlinks]),
          do: link_cap(host, "android:" <> a.package, a.components)

    ios =
      for a <- Uapg.Mobile.Links.ios_apps(docs[:aasa]),
          do: link_cap(host, "ios:" <> a.app_id, a.components)

    Enum.uniq_by(android ++ ios, & &1.id)
  end

  defp link_cap(host, app_ref, components) do
    %Cap{
      id: app_ref <> "#open-link:" <> host,
      name: "Open #{host} link",
      description: "Open an https://#{host}/ URL in #{app_ref}.",
      input_schema: %{
        "type" => "object",
        "properties" => %{"path" => %{"type" => "string", "description" => "Path and query"}},
        "required" => ["path"]
      },
      tags: ["mobile", "deeplink"],
      changes: :unknown,
      source: %{
        protocol: :uapg_mobile,
        endpoint: "https://" <> host,
        native: %{app_ref: app_ref, components: components}
      }
    }
  end

  defp safe_id(s), do: s |> String.replace(~r/[^A-Za-z0-9_.-]/, "_") |> String.slice(0, 128)

  defp put_desc(schema, d) when is_binary(d), do: Map.put(schema, "description", d)
  defp put_desc(schema, _), do: schema

  defp put_opt(map, _k, nil), do: map
  defp put_opt(map, k, v), do: Map.put(map, k, v)
end
