defmodule Uapg.Mobile.Schema do
  @moduledoc """
  Argument validation against a card function's `inputSchema`.

  Not a full JSON Schema 2020-12 validator: it checks the subset the Mobile
  Extension requires a gateway to enforce (§8.1) plus a few common
  keywords. Keywords it does not know are ignored, so an unsupported
  constraint is not enforced; the app must still validate its own input.

  Supported: `type` (string or list), `enum`, `const`, `properties`,
  `required`, `additionalProperties` (boolean or schema), `items`,
  `minLength`, `maxLength`, `minimum`, `maximum`, `minItems`, `maxItems`.
  """

  @type error :: {path :: String.t(), reason :: term()}

  @spec validate(map(), term()) :: :ok | {:error, [error()]}
  def validate(schema, value) do
    case check(schema, value, "") do
      [] -> :ok
      errs -> {:error, errs}
    end
  end

  defp check(schema, _value, _path) when not is_map(schema), do: []

  defp check(schema, value, path) do
    type_errs = type(schema["type"], value, path)

    # Only look inside a value of the expected type, so one wrong type gives one error.
    if type_errs != [] do
      type_errs
    else
      enum(schema, value, path) ++
        const(schema, value, path) ++
        object(schema, value, path) ++
        array(schema, value, path) ++
        string(schema, value, path) ++
        number(schema, value, path)
    end
  end

  defp type(nil, _v, _p), do: []

  defp type(types, v, p) when is_list(types),
    do: if(Enum.any?(types, &type?(&1, v)), do: [], else: [{p, {:type, types}}])

  defp type(t, v, p), do: if(type?(t, v), do: [], else: [{p, {:type, t}}])

  defp type?("object", v), do: is_map(v)
  defp type?("array", v), do: is_list(v)
  defp type?("string", v), do: is_binary(v)
  defp type?("integer", v), do: is_integer(v) or (is_float(v) and v == Float.round(v))
  defp type?("number", v), do: is_number(v)
  defp type?("boolean", v), do: is_boolean(v)
  defp type?("null", v), do: is_nil(v)
  defp type?(_, _), do: true

  defp enum(%{"enum" => vals}, v, p) when is_list(vals),
    do: if(v in vals, do: [], else: [{p, :enum}])

  defp enum(_, _, _), do: []

  defp const(%{"const" => c}, v, p), do: if(c == v, do: [], else: [{p, :const}])
  defp const(_, _, _), do: []

  defp object(s, v, p) when is_map(v) do
    props = Map.get(s, "properties", %{})
    props = if is_map(props), do: props, else: %{}

    missing =
      for k <- List.wrap(s["required"]),
          is_binary(k),
          not Map.has_key?(v, k),
          do: {join(p, k), :required}

    nested =
      Enum.flat_map(v, fn {k, val} ->
        case Map.fetch(props, k) do
          {:ok, sub} -> check(sub, val, join(p, k))
          :error -> additional(s["additionalProperties"], k, val, p)
        end
      end)

    missing ++ nested
  end

  defp object(_, _, _), do: []

  defp additional(false, k, _val, p), do: [{join(p, k), :additional_property}]
  defp additional(%{} = sub, k, val, p), do: check(sub, val, join(p, k))
  defp additional(_, _, _, _), do: []

  defp array(s, v, p) when is_list(v) do
    n = length(v)

    bounds =
      min_max(s["minItems"], s["maxItems"], n, p, :min_items, :max_items)

    items =
      case s["items"] do
        %{} = sub ->
          v |> Enum.with_index() |> Enum.flat_map(fn {x, i} -> check(sub, x, join(p, i)) end)

        _ ->
          []
      end

    bounds ++ items
  end

  defp array(_, _, _), do: []

  defp string(s, v, p) when is_binary(v),
    do: min_max(s["minLength"], s["maxLength"], String.length(v), p, :min_length, :max_length)

  defp string(_, _, _), do: []

  defp number(s, v, p) when is_number(v),
    do: min_max(s["minimum"], s["maximum"], v, p, :minimum, :maximum)

  defp number(_, _, _), do: []

  defp min_max(min, max, n, p, min_err, max_err) do
    lo = if is_number(min) and n < min, do: [{p, min_err}], else: []
    hi = if is_number(max) and n > max, do: [{p, max_err}], else: []
    lo ++ hi
  end

  defp join(p, k), do: "#{p}/#{k}"
end
