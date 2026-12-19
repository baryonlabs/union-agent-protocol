defmodule Uapg do
  @moduledoc """
  Union Agent Protocol Gateway (UAPG).

  One interface over several agent protocols. This first slice covers:

    * `Uapg.Discovery` - probe a base URL for the protocols it speaks
      (Poppy, A2A, UCP, MCP, OpenAPI) in parallel, with a TTL cache.
    * `Uapg.Model.UnionTask` / `Uapg.Model.UnionCapability` - the
      normalized task state machine and capability record.
    * `Uapg.Convert.McpA2a` - MCP tool <-> A2A AgentSkill translation.
  """

  defdelegate discover(base_url, opts \\ []), to: Uapg.Discovery
end
