defmodule Uapg.ConvertTest do
  use ExUnit.Case, async: true

  alias Uapg.Convert.McpA2a
  alias Uapg.Model.UnionCapability

  # Shaped like MCP 2026-07-28 Tool (upstream/mcp/schema/2026-07-28/schema.ts).
  @weather %{
    "name" => "get_weather",
    "title" => "Weather",
    "description" => "Current weather for a city",
    "inputSchema" => %{
      "type" => "object",
      "properties" => %{"city" => %{"type" => "string"}},
      "required" => ["city"]
    },
    "outputSchema" => %{"type" => "object", "properties" => %{"tempC" => %{"type" => "number"}}},
    "annotations" => %{"readOnlyHint" => true, "openWorldHint" => true}
  }

  @refund %{
    "name" => "issue_refund",
    "description" => "Refund an order",
    "inputSchema" => %{"type" => "object", "properties" => %{"orderId" => %{"type" => "string"}}}
  }

  test "MCP tool -> A2A AgentSkill (A2A 1.0 JSON field names)" do
    {skill, lossy} = McpA2a.mcp_tool_to_a2a_skill(@weather)

    assert skill == %{
             "id" => "get_weather",
             "name" => "Weather",
             "description" => "Current weather for a city",
             "tags" => ["mcp", "mcp:read-only"],
             "inputModes" => ["application/json"],
             "outputModes" => ["application/json"]
           }

    # A2A AgentSkill requires id, name, description, tags.
    for k <- ~w(id name description tags), do: assert(Map.has_key?(skill, k))
    assert lossy == [:input_schema, :output_schema, :behaviour_hints]
  end

  test "a tool without hints is treated as needing approval" do
    cap = McpA2a.from_mcp_tool(@refund, endpoint: "http://127.0.0.1/mcp")
    assert cap.changes == :irreversible
    assert UnionCapability.needs_approval?(cap)
    assert cap.source.endpoint == "http://127.0.0.1/mcp"

    {skill, _} = McpA2a.to_a2a_skill(cap)
    assert "mcp:destructive" in skill["tags"]
    assert skill["outputModes"] == ["text/plain", "application/json"]
  end

  test "MCP -> capability -> MCP keeps the tool" do
    tool = @weather |> McpA2a.from_mcp_tool() |> McpA2a.to_mcp_tool()
    assert tool["name"] == "get_weather"
    assert tool["inputSchema"] == @weather["inputSchema"]
    assert tool["outputSchema"] == @weather["outputSchema"]
    assert tool["annotations"] == %{"readOnlyHint" => true, "openWorldHint" => true}
  end

  test "A2A skill -> MCP tool takes a free-text message and keeps tags in _meta" do
    skill = %{
      "id" => "travel/book flight",
      "name" => "Book a flight",
      "description" => "Books flights",
      "tags" => ["travel"],
      "examples" => ["Book SFO to ICN next Friday"]
    }

    cap = McpA2a.from_a2a_skill(skill)
    assert cap.changes == :unknown
    tool = McpA2a.to_mcp_tool(cap)

    assert tool["name"] == "travel_book_flight"
    assert tool["inputSchema"]["required"] == ["message"]
    refute Map.has_key?(tool, "annotations")

    assert tool["_meta"]["org.baryonlabs.uapg/a2a"] == %{
             "skillId" => "travel/book flight",
             "tags" => ["travel"],
             "examples" => ["Book SFO to ICN next Friday"]
           }
  end
end
