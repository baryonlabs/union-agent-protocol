defmodule Uapg.Convert.McpA2a do
  @moduledoc """
  MCP tool <-> A2A AgentSkill, through `Uapg.Model.UnionCapability`.

  Field sources: MCP `Tool` and `ToolAnnotations` in schema 2026-07-28
  (upstream/mcp/schema/2026-07-28/schema.ts); A2A `AgentSkill` in v1.0.1
  (upstream/a2a/specification/a2a.proto), whose JSON form uses camelCase.

  What does not cross:

    * MCP -> A2A: an AgentSkill has no input/output schema and no behaviour
      hints. The skill is still valid; the capability keeps the schemas and
      lists them in `:lossy`. A short hint text is added to the skill tags
      (`mcp:read-only`, `mcp:destructive`) so an A2A peer sees something.
    * A2A -> MCP: a skill has no input schema, so the tool takes a single
      free-text `message` argument, which is how an A2A agent is driven
      anyway (a Message with text parts). `tags`/`examples` go to `_meta`.
  """

  alias Uapg.Model.UnionCapability, as: Cap

  @json "application/json"
  @text "text/plain"

  # --- MCP tool -> capability -------------------------------------------

  @spec from_mcp_tool(map(), keyword()) :: Cap.t()
  def from_mcp_tool(%{"name" => name} = tool, opts \\ []) do
    ann = Map.get(tool, "annotations") || %{}
    read_only = Map.get(ann, "readOnlyHint")
    destructive = Map.get(ann, "destructiveHint")

    %Cap{
      id: name,
      name: tool["title"] || ann["title"] || name,
      description: tool["description"] || "",
      input_schema: tool["inputSchema"],
      output_schema: tool["outputSchema"],
      read_only: read_only,
      destructive: destructive,
      idempotent: Map.get(ann, "idempotentHint"),
      open_world: Map.get(ann, "openWorldHint"),
      changes: Cap.changes_from_hints(read_only, destructive),
      tags: ["mcp"],
      input_modes: [@json],
      output_modes: if(tool["outputSchema"], do: [@json], else: [@text, @json]),
      source: %{protocol: :mcp, endpoint: opts[:endpoint], native: tool}
    }
  end

  # --- capability -> A2A AgentSkill -------------------------------------

  @spec to_a2a_skill(Cap.t()) :: {map(), [atom()]}
  def to_a2a_skill(%Cap{} = c) do
    hint_tags =
      cond do
        c.read_only == true -> ["mcp:read-only"]
        c.destructive != false and c.source.protocol == :mcp -> ["mcp:destructive"]
        true -> []
      end

    skill =
      %{
        "id" => c.id,
        "name" => c.name,
        "description" => c.description,
        "tags" => Enum.uniq(c.tags ++ hint_tags)
      }
      |> put_list("examples", c.examples)
      |> put_list("inputModes", c.input_modes)
      |> put_list("outputModes", c.output_modes)

    lossy =
      [
        c.input_schema && :input_schema,
        c.output_schema && :output_schema,
        (c.idempotent != nil or c.open_world != nil) && :behaviour_hints
      ]
      |> Enum.filter(& &1)

    {skill, lossy}
  end

  @doc "MCP tool straight to an A2A AgentSkill. Returns `{skill, lossy_fields}`."
  @spec mcp_tool_to_a2a_skill(map()) :: {map(), [atom()]}
  def mcp_tool_to_a2a_skill(tool), do: tool |> from_mcp_tool() |> to_a2a_skill()

  # --- A2A AgentSkill -> capability -> MCP tool -------------------------

  @spec from_a2a_skill(map(), keyword()) :: Cap.t()
  def from_a2a_skill(%{"id" => id, "name" => name} = skill, opts \\ []) do
    %Cap{
      id: id,
      name: name,
      description: skill["description"] || "",
      tags: skill["tags"] || [],
      examples: skill["examples"] || [],
      input_modes: skill["inputModes"] || [],
      output_modes: skill["outputModes"] || [],
      # An A2A skill says nothing about side effects.
      changes: :unknown,
      source: %{protocol: :a2a, endpoint: opts[:endpoint], native: skill}
    }
  end

  @message_schema %{
    "type" => "object",
    "properties" => %{
      "message" => %{
        "type" => "string",
        "description" => "What to ask the agent, in plain language."
      }
    },
    "required" => ["message"]
  }

  @doc """
  A capability as an MCP tool. Without an input schema the tool takes one
  `message` string. MCP tool names allow `[A-Za-z0-9_.-]`, 1-128 chars, so
  other characters in the id become `_`.
  """
  @spec to_mcp_tool(Cap.t()) :: map()
  def to_mcp_tool(%Cap{} = c) do
    annotations =
      %{}
      |> put_bool("readOnlyHint", c.read_only)
      |> put_bool("destructiveHint", c.destructive)
      |> put_bool("idempotentHint", c.idempotent)
      |> put_bool("openWorldHint", c.open_world)

    %{
      "name" => mcp_name(c.id),
      "title" => c.name,
      "description" => c.description,
      "inputSchema" => c.input_schema || @message_schema
    }
    |> put_map("outputSchema", c.output_schema)
    |> put_map("annotations", annotations)
    |> put_map("_meta", a2a_meta(c))
  end

  defp a2a_meta(%Cap{source: %{protocol: :a2a}} = c) do
    %{
      "org.baryonlabs.uapg/a2a" => %{
        "skillId" => c.id,
        "tags" => c.tags,
        "examples" => c.examples
      }
    }
  end

  defp a2a_meta(_), do: nil

  defp mcp_name(id) do
    id |> String.replace(~r/[^A-Za-z0-9_.-]/, "_") |> String.slice(0, 128)
  end

  defp put_list(map, _k, []), do: map
  defp put_list(map, k, v), do: Map.put(map, k, v)
  defp put_bool(map, _k, nil), do: map
  defp put_bool(map, k, v), do: Map.put(map, k, v)
  defp put_map(map, _k, nil), do: map
  defp put_map(map, _k, m) when m == %{}, do: map
  defp put_map(map, k, v), do: Map.put(map, k, v)
end
