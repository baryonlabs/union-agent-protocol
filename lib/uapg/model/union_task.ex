defmodule Uapg.Model.UnionTask do
  @moduledoc """
  The normalized task: one state machine for work that may run over A2A,
  MCP (results and the `io.modelcontextprotocol/tasks` extension) or Poppy,
  and be shown through AG-UI.

  States:

    * `:created`      - accepted locally, not yet sent or started
    * `:running`      - the remote side is working
    * `:waiting_user` - paused for a person: A2A `TASK_STATE_INPUT_REQUIRED`,
                        MCP `input_required`, or a local HITL approval
    * `:waiting_auth` - paused for credentials: A2A `TASK_STATE_AUTH_REQUIRED`,
                        or a sign-in the gateway must drive (Poppy, OAuth)
    * `:completed`, `:failed`, `:canceled`, `:rejected` - terminal

  `:rejected` and `:canceled` are not in the PRD draft's state list; A2A 1.0
  has both as distinct terminal states, so the union keeps them apart.
  """

  @states [
    :created,
    :running,
    :waiting_user,
    :waiting_auth,
    :completed,
    :failed,
    :canceled,
    :rejected
  ]
  @terminal [:completed, :failed, :canceled, :rejected]

  @transitions %{
    created: [:running, :waiting_user, :waiting_auth, :canceled, :rejected, :failed],
    running: [:waiting_user, :waiting_auth, :completed, :failed, :canceled, :rejected],
    waiting_user: [:running, :waiting_auth, :completed, :canceled, :failed, :rejected],
    waiting_auth: [:running, :waiting_user, :canceled, :failed, :rejected],
    completed: [],
    failed: [],
    canceled: [],
    rejected: []
  }

  @type state ::
          :created
          | :running
          | :waiting_user
          | :waiting_auth
          | :completed
          | :failed
          | :canceled
          | :rejected

  @type t :: %__MODULE__{
          id: String.t(),
          state: state(),
          protocol: atom() | nil,
          remote_id: String.t() | nil,
          waiting: map() | nil,
          result: term(),
          error: term(),
          trace_id: String.t() | nil,
          history: [{state(), state(), map()}]
        }

  defstruct [
    :id,
    :protocol,
    :remote_id,
    :waiting,
    :result,
    :error,
    :trace_id,
    state: :created,
    history: []
  ]

  @spec states() :: [state()]
  def states, do: @states

  @spec terminal?(t() | state()) :: boolean()
  def terminal?(%__MODULE__{state: s}), do: terminal?(s)
  def terminal?(s) when is_atom(s), do: s in @terminal

  @spec new(keyword()) :: t()
  def new(opts \\ []) do
    struct!(__MODULE__, Keyword.put_new_lazy(opts, :id, &gen_id/0))
  end

  @doc """
  Move to `to`. `meta` is recorded in history; for the waiting states it is
  also kept in `:waiting` (what the task waits for, e.g. an interrupt message
  or an auth URL) and cleared when the task leaves them.
  """
  @spec transition(t(), state(), map()) ::
          {:ok, t()} | {:error, {:invalid_transition, state(), state()}}
  def transition(%__MODULE__{state: from} = task, to, meta \\ %{}) do
    if to in Map.fetch!(@transitions, from) do
      waiting = if to in [:waiting_user, :waiting_auth], do: meta, else: nil
      {:ok, %{task | state: to, waiting: waiting, history: [{from, to, meta} | task.history]}}
    else
      {:error, {:invalid_transition, from, to}}
    end
  end

  # --- A2A ---------------------------------------------------------------

  @a2a %{
    "TASK_STATE_SUBMITTED" => :created,
    "TASK_STATE_WORKING" => :running,
    "TASK_STATE_INPUT_REQUIRED" => :waiting_user,
    "TASK_STATE_AUTH_REQUIRED" => :waiting_auth,
    "TASK_STATE_COMPLETED" => :completed,
    "TASK_STATE_FAILED" => :failed,
    "TASK_STATE_CANCELED" => :canceled,
    "TASK_STATE_REJECTED" => :rejected
  }

  # A2A 0.x used lower-case kebab names on the wire.
  @a2a_legacy %{
    "submitted" => :created,
    "working" => :running,
    "input-required" => :waiting_user,
    "auth-required" => :waiting_auth,
    "completed" => :completed,
    "failed" => :failed,
    "canceled" => :canceled,
    "rejected" => :rejected
  }

  @doc "Map an A2A TaskState (1.0 `TASK_STATE_*` or 0.x kebab-case) to a union state."
  @spec from_a2a_state(String.t()) :: {:ok, state()} | :error
  def from_a2a_state(s) when is_binary(s) do
    case Map.get(@a2a, s) || Map.get(@a2a_legacy, s) do
      nil -> :error
      state -> {:ok, state}
    end
  end

  @doc "Map a union state to the A2A 1.0 TaskState name."
  @spec to_a2a_state(state()) :: String.t()
  def to_a2a_state(state) do
    {name, _} = Enum.find(@a2a, fn {_, v} -> v == state end)
    name
  end

  # --- MCP ---------------------------------------------------------------

  @doc """
  Map an MCP result to a union state. Handles the 2026-07-28 `resultType`
  (`complete`, `input_required`, and `task` from the tasks extension) and the
  tasks extension's `status` values. A result without `resultType` comes from
  an earlier server and counts as `complete`, as the spec requires.
  """
  @spec from_mcp(map()) :: {:ok, state()} | :error
  def from_mcp(%{"status" => status}) when is_binary(status) do
    case status do
      "working" -> {:ok, :running}
      "input_required" -> {:ok, :waiting_user}
      "completed" -> {:ok, :completed}
      "failed" -> {:ok, :failed}
      "cancelled" -> {:ok, :canceled}
      _ -> :error
    end
  end

  def from_mcp(%{"resultType" => "input_required"}), do: {:ok, :waiting_user}
  def from_mcp(%{"resultType" => "task"}), do: {:ok, :running}
  def from_mcp(%{"resultType" => "complete"} = r), do: {:ok, complete_or_error(r)}
  def from_mcp(%{"resultType" => _}), do: :error
  def from_mcp(%{} = r), do: {:ok, complete_or_error(r)}

  # A tools/call result with isError is still a protocol-level "complete".
  defp complete_or_error(%{"isError" => true}), do: :failed
  defp complete_or_error(_), do: :completed

  # --- AG-UI -------------------------------------------------------------

  @doc """
  The AG-UI 1.0 `RUN_FINISHED` outcome for a task the UI is watching.
  Waiting states become an `interrupt` outcome the client answers by
  starting a new run with `resume`. Returns `nil` for non-final, running
  states, which have no RUN_FINISHED yet. Failures are a `RUN_ERROR`
  event in AG-UI, not an outcome, so they return `{:run_error, message}`.

  The interrupt `reason` follows AG-UI's taxonomy
  (upstream/ag-ui/docs/concepts/interrupts.mdx): `waiting_user` is the core
  value `input_required`, or `tool_call` when `:tool_call_id` is given (an
  approval for one tool call). AG-UI has no core value for "needs sign-in",
  so `waiting_auth` uses the namespaced custom reason `uapg:auth_required`
  (see docs/upstream-proposals/ag-ui.md). `:reason` in the waiting meta
  overrides both.
  """
  @spec to_agui_outcome(t()) :: map() | {:run_error, String.t()} | nil
  def to_agui_outcome(%__MODULE__{state: s} = t) when s in [:waiting_user, :waiting_auth] do
    w = t.waiting || %{}

    interrupt =
      %{"id" => Map.get(w, :interrupt_id, t.id), "reason" => agui_reason(s, w)}
      |> put_present("message", Map.get(w, :message))
      |> put_present("toolCallId", Map.get(w, :tool_call_id))
      |> put_present("responseSchema", Map.get(w, :response_schema))

    %{"type" => "interrupt", "interrupts" => [interrupt]}
  end

  def to_agui_outcome(%__MODULE__{state: :completed}), do: %{"type" => "success"}
  def to_agui_outcome(%__MODULE__{state: :canceled}), do: %{"type" => "cancelled"}

  def to_agui_outcome(%__MODULE__{state: s} = t) when s in [:failed, :rejected],
    do: {:run_error, inspect(t.error || s)}

  def to_agui_outcome(%__MODULE__{}), do: nil

  defp agui_reason(_state, %{reason: r}) when is_binary(r), do: r
  defp agui_reason(:waiting_user, %{tool_call_id: id}) when is_binary(id), do: "tool_call"
  defp agui_reason(:waiting_user, _), do: "input_required"
  defp agui_reason(:waiting_auth, _), do: "uapg:auth_required"

  defp put_present(map, _k, nil), do: map
  defp put_present(map, k, v), do: Map.put(map, k, v)

  defp gen_id, do: Base.url_encode64(:crypto.strong_rand_bytes(12), padding: false)
end
