defmodule Uapg.Model.UnionCapability do
  @moduledoc """
  One thing a remote agent or service can do, independent of protocol.

  The superset of an MCP tool and an A2A AgentSkill: MCP contributes the
  JSON Schema 2020-12 input/output schemas and behaviour hints, A2A
  contributes tags, examples and media types. Converting to a protocol that
  cannot carry a field records it in `:lossy`, so a caller can tell what the
  far side will not see.

  Behaviour hints follow MCP tool annotations. `:changes` follows Poppy 1.0
  `scope_hints.changes` (`:none | :reversible | :irreversible`) and is what
  the HITL gate reads: an `:irreversible` capability needs approval.
  """

  @type changes :: :none | :reversible | :irreversible | :unknown

  @type t :: %__MODULE__{
          id: String.t(),
          name: String.t(),
          description: String.t(),
          input_schema: map() | nil,
          output_schema: map() | nil,
          tags: [String.t()],
          examples: [String.t()],
          input_modes: [String.t()],
          output_modes: [String.t()],
          read_only: boolean() | nil,
          destructive: boolean() | nil,
          idempotent: boolean() | nil,
          open_world: boolean() | nil,
          changes: changes(),
          source: %{protocol: atom(), endpoint: String.t() | nil, native: map()},
          lossy: [atom()]
        }

  @enforce_keys [:id, :name]
  defstruct [
    :id,
    :name,
    :input_schema,
    :output_schema,
    :read_only,
    :destructive,
    :idempotent,
    :open_world,
    description: "",
    tags: [],
    examples: [],
    input_modes: [],
    output_modes: [],
    changes: :unknown,
    source: %{protocol: nil, endpoint: nil, native: %{}},
    lossy: []
  ]

  @doc """
  Derive `:changes` from MCP tool hints. Only `readOnlyHint: true` gives a
  definite answer (`:none`). MCP has no way to say a change can be undone:
  `destructiveHint: false` means "additive", and an additive action such as
  sending a message or paying cannot be undone either. So every other case
  is `:irreversible`, the safe reading (see docs/upstream-proposals/mcp.md).
  """
  @spec changes_from_hints(boolean() | nil, boolean() | nil) :: changes()
  def changes_from_hints(true, _destructive), do: :none
  def changes_from_hints(_read_only, _destructive), do: :irreversible

  @doc "True when running this capability must stop for a person's approval."
  @spec needs_approval?(t()) :: boolean()
  def needs_approval?(%__MODULE__{changes: c}), do: c in [:irreversible, :unknown]
end
