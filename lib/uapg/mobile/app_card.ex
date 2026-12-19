defmodule Uapg.Mobile.AppCard do
  @moduledoc """
  A Mobile App Card (UAPG Mobile Extension draft 0.1, `spec/mobile/README.md` §3):
  what an app on a phone lets agents do, and who the app is.

  `parse/1` validates a decoded card and returns the struct, or every
  problem found (not just the first), so a bridge developer can fix them in
  one pass.
  """

  defmodule Func do
    @moduledoc "One function a card declares."
    @type binding ::
            {:appfunction, String.t()}
            | {:appintent, String.t(), String.t() | nil}
            | {:deeplink, String.t()}
            | :handler

    @type t :: %__MODULE__{
            id: String.t(),
            title: String.t() | nil,
            description: String.t(),
            input_schema: map(),
            output_schema: map() | nil,
            changes: :none | :reversible | :irreversible | :unknown,
            personal_data: boolean(),
            open_world: boolean() | nil,
            confirmation: :none | :device,
            binding: binding()
          }
    @enforce_keys [:id, :input_schema, :binding]
    defstruct [
      :id,
      :title,
      :input_schema,
      :output_schema,
      :open_world,
      :binding,
      description: "",
      changes: :unknown,
      personal_data: false,
      confirmation: :none
    ]
  end

  @type platform :: :android | :ios
  @type t :: %__MODULE__{
          platform: platform(),
          app_id: String.t(),
          app_ref: String.t(),
          name: String.t() | nil,
          app_version: String.t() | nil,
          signing_certs: [String.t()],
          domains: [String.t()],
          functions: [Func.t()],
          agents: [map()],
          signed_by: String.t() | nil,
          attested: boolean(),
          raw: map()
        }
  @enforce_keys [:platform, :app_id, :app_ref]
  defstruct [
    :platform,
    :app_id,
    :app_ref,
    :name,
    :app_version,
    signing_certs: [],
    domains: [],
    functions: [],
    agents: [],
    signed_by: nil,
    attested: false,
    raw: %{}
  ]

  @media_type "application/vnd.uapg.mobile-app-card+json"
  @version "0.1"
  @max_bytes 256 * 1024
  @max_functions 256

  def media_type, do: @media_type
  def max_bytes, do: @max_bytes

  @android_pkg ~r/^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+$/
  @ios_app_id ~r/^[A-Z0-9]{10}\.[A-Za-z0-9][A-Za-z0-9.-]*$/
  @fingerprint ~r/^([0-9A-F]{2}:){31}[0-9A-F]{2}$/
  @function_id ~r/^[A-Za-z0-9_.-]{1,128}$/
  @host ~r/^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)*$/

  @doc "Decode and parse a card from JSON text, enforcing the size limit."
  @spec decode(binary()) :: {:ok, t()} | {:error, [term()]}
  def decode(json) when byte_size(json) > @max_bytes, do: {:error, [:too_large]}

  def decode(json) do
    case JSON.decode(json) do
      {:ok, map} -> parse(map)
      {:error, _} -> {:error, [:invalid_json]}
    end
  end

  @doc "Validate a decoded card."
  @spec parse(term()) :: {:ok, t()} | {:error, [term()]}
  def parse(%{"uapgMobile" => @version, "app" => %{} = app} = card) do
    {platform, errs} = platform(app)
    app_id = app["id"]
    errs = errs ++ check_app_id(platform, app_id)
    certs = Map.get(app, "signingCertSha256", [])
    errs = errs ++ check_certs(certs)
    domains = Map.get(card, "domains", [])
    errs = errs ++ check_domains(domains)
    {functions, ferrs} = functions(Map.get(card, "functions"))
    agents = Map.get(card, "agents", [])
    errs = errs ++ ferrs ++ if(is_list(agents), do: [], else: [{:agents, :not_a_list}])

    case errs do
      [] ->
        {:ok,
         %__MODULE__{
           platform: platform,
           app_id: app_id,
           app_ref: "#{platform}:#{app_id}",
           name: app["name"],
           app_version: app["version"],
           signing_certs: certs,
           domains: Enum.map(domains, &String.downcase/1),
           functions: functions,
           agents: agents,
           raw: card
         }}

      _ ->
        {:error, errs}
    end
  end

  def parse(%{"uapgMobile" => v}) when v != @version, do: {:error, [{:unsupported_version, v}]}
  def parse(%{}), do: {:error, [:missing_uapg_mobile_or_app]}
  def parse(_), do: {:error, [:not_an_object]}

  @doc "The function with `id`, if the card declares it."
  @spec function(t(), String.t()) :: Func.t() | nil
  def function(%__MODULE__{functions: fs}, id), do: Enum.find(fs, &(&1.id == id))

  # --- app ---------------------------------------------------------------

  defp platform(%{"platform" => "android"}), do: {:android, []}
  defp platform(%{"platform" => "ios"}), do: {:ios, []}
  defp platform(app), do: {nil, [{:platform, app["platform"]}]}

  defp check_app_id(:android, id) when is_binary(id),
    do: if(byte_size(id) <= 255 and id =~ @android_pkg, do: [], else: [{:app_id, id}])

  defp check_app_id(:ios, id) when is_binary(id),
    do: if(byte_size(id) <= 255 and id =~ @ios_app_id, do: [], else: [{:app_id, id}])

  defp check_app_id(nil, _), do: []
  defp check_app_id(_, id), do: [{:app_id, id}]

  defp check_certs(certs) when is_list(certs) do
    for c <- certs, not (is_binary(c) and c =~ @fingerprint), do: {:signing_cert, c}
  end

  defp check_certs(c), do: [{:signing_cert, c}]

  defp check_domains(domains) when is_list(domains) do
    for d <- domains, not (is_binary(d) and byte_size(d) <= 253 and d =~ @host), do: {:domain, d}
  end

  defp check_domains(d), do: [{:domain, d}]

  # --- functions -----------------------------------------------------------

  defp functions(list) when is_list(list) and length(list) > @max_functions,
    do: {[], [{:functions, :too_many}]}

  defp functions(list) when is_list(list) do
    {fs, errs} =
      list
      |> Enum.with_index()
      |> Enum.map_reduce([], fn {f, i}, acc ->
        case function_from(f) do
          {:ok, fun} -> {fun, acc}
          {:error, es} -> {nil, acc ++ Enum.map(es, &{{:function, i}, &1})}
        end
      end)

    fs = Enum.reject(fs, &is_nil/1)
    dups = fs |> Enum.frequencies_by(& &1.id) |> Enum.filter(fn {_, n} -> n > 1 end)
    {fs, errs ++ for({id, _} <- dups, do: {:duplicate_function, id})}
  end

  defp functions(_), do: {[], [{:functions, :not_a_list}]}

  defp function_from(%{} = f) do
    errs =
      []
      |> add_unless(is_binary(f["id"]) and f["id"] =~ @function_id, {:id, f["id"]})
      |> add_unless(object_schema?(f["inputSchema"]), :input_schema)
      |> add_unless(is_nil(f["outputSchema"]) or is_map(f["outputSchema"]), :output_schema)

    {binding, berrs} = parse_binding(f["binding"])
    {changes, cerrs} = changes(get_in(f, ["effects", "changes"]))
    {confirmation, kerrs} = confirmation(f["confirmation"])
    errs = errs ++ berrs ++ cerrs ++ kerrs

    if errs == [] do
      {:ok,
       %Func{
         id: f["id"],
         title: f["title"],
         description: f["description"] || "",
         input_schema: f["inputSchema"],
         output_schema: f["outputSchema"],
         changes: changes,
         personal_data: get_in(f, ["effects", "personalData"]) == true,
         open_world: get_in(f, ["effects", "openWorld"]),
         confirmation: confirmation,
         binding: binding
       }}
    else
      {:error, errs}
    end
  end

  defp function_from(_), do: {:error, [:not_an_object]}

  defp object_schema?(%{"type" => "object"}), do: true
  defp object_schema?(%{} = s), do: not Map.has_key?(s, "type")
  defp object_schema?(_), do: false

  defp parse_binding(%{"kind" => "appfunction", "functionId" => id})
       when is_binary(id) and id != "",
       do: {{:appfunction, id}, []}

  defp parse_binding(%{"kind" => "appintent", "intent" => i} = b) when is_binary(i) and i != "",
    do: {{:appintent, i, b["schema"]}, []}

  defp parse_binding(%{"kind" => "deeplink", "url" => "https://" <> _ = u}),
    do: {{:deeplink, u}, []}

  defp parse_binding(%{"kind" => "deeplink", "url" => u}), do: {nil, [{:deeplink_not_https, u}]}
  defp parse_binding(%{"kind" => "handler"}), do: {:handler, []}
  defp parse_binding(b), do: {nil, [{:binding, b}]}

  defp changes(nil), do: {:unknown, []}
  defp changes("none"), do: {:none, []}
  defp changes("reversible"), do: {:reversible, []}
  defp changes("irreversible"), do: {:irreversible, []}
  defp changes(c), do: {:unknown, [{:changes, c}]}

  defp confirmation(nil), do: {:none, []}
  defp confirmation("none"), do: {:none, []}
  defp confirmation("device"), do: {:device, []}
  defp confirmation(c), do: {:none, [{:confirmation, c}]}

  defp add_unless(errs, true, _), do: errs
  defp add_unless(errs, false, e), do: errs ++ [e]
end
