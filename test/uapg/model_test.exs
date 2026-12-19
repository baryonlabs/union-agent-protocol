defmodule Uapg.ModelTest do
  use ExUnit.Case, async: true

  alias Uapg.Model.{UnionCapability, UnionTask}

  describe "UnionTask state machine" do
    test "a HITL round trip: running -> waiting_user -> running -> completed" do
      t = UnionTask.new(protocol: :a2a)
      assert t.state == :created
      {:ok, t} = UnionTask.transition(t, :running)
      {:ok, t} = UnionTask.transition(t, :waiting_user, %{message: "Approve the refund?"})
      assert t.waiting == %{message: "Approve the refund?"}
      {:ok, t} = UnionTask.transition(t, :running)
      assert t.waiting == nil
      {:ok, t} = UnionTask.transition(t, :completed)
      assert UnionTask.terminal?(t)
      assert length(t.history) == 4
    end

    test "terminal states do not move" do
      {:ok, t} = UnionTask.new() |> UnionTask.transition(:canceled)

      for to <- UnionTask.states() do
        assert {:error, {:invalid_transition, :canceled, ^to}} = UnionTask.transition(t, to)
      end
    end

    test "A2A 1.0 and 0.x state names map both ways" do
      assert {:ok, :waiting_auth} = UnionTask.from_a2a_state("TASK_STATE_AUTH_REQUIRED")
      assert {:ok, :waiting_user} = UnionTask.from_a2a_state("input-required")
      assert {:ok, :rejected} = UnionTask.from_a2a_state("TASK_STATE_REJECTED")
      assert :error = UnionTask.from_a2a_state("TASK_STATE_UNSPECIFIED")

      for s <- UnionTask.states() do
        assert {:ok, ^s} = s |> UnionTask.to_a2a_state() |> UnionTask.from_a2a_state()
      end
    end

    test "MCP results and tasks-extension statuses" do
      assert {:ok, :waiting_user} =
               UnionTask.from_mcp(%{"resultType" => "input_required", "inputRequests" => %{}})

      assert {:ok, :running} = UnionTask.from_mcp(%{"resultType" => "task"})

      assert {:ok, :completed} =
               UnionTask.from_mcp(%{"resultType" => "complete", "content" => []})

      assert {:ok, :failed} = UnionTask.from_mcp(%{"resultType" => "complete", "isError" => true})
      # Pre-2026-07-28 servers omit resultType: treat as complete.
      assert {:ok, :completed} = UnionTask.from_mcp(%{"content" => []})
      assert {:ok, :canceled} = UnionTask.from_mcp(%{"status" => "cancelled"})
      assert :error = UnionTask.from_mcp(%{"resultType" => "something_new"})
    end

    test "AG-UI RUN_FINISHED outcomes" do
      t = UnionTask.new(id: "t1")
      {:ok, t} = UnionTask.transition(t, :running)
      assert UnionTask.to_agui_outcome(t) == nil

      {:ok, w} =
        UnionTask.transition(t, :waiting_auth, %{
          message: "Sign in to Example",
          interrupt_id: "i1"
        })

      assert UnionTask.to_agui_outcome(w) == %{
               "type" => "interrupt",
               "interrupts" => [
                 %{
                   "id" => "i1",
                   "reason" => "uapg:auth_required",
                   "message" => "Sign in to Example"
                 }
               ]
             }

      {:ok, q} = UnionTask.transition(t, :waiting_user, %{message: "Which size?"})
      assert [%{"reason" => "input_required"}] = UnionTask.to_agui_outcome(q)["interrupts"]

      {:ok, a} =
        UnionTask.transition(t, :waiting_user, %{
          tool_call_id: "call_1",
          message: "Approve refund?"
        })

      assert [%{"reason" => "tool_call", "toolCallId" => "call_1"}] =
               UnionTask.to_agui_outcome(a)["interrupts"]

      {:ok, c} = UnionTask.transition(t, :canceled)
      assert UnionTask.to_agui_outcome(c) == %{"type" => "cancelled"}
      {:ok, f} = UnionTask.transition(t, :failed)
      assert {:run_error, _} = UnionTask.to_agui_outcome(f)
    end
  end

  describe "UnionCapability approval" do
    test "only read-only is free of approval" do
      assert UnionCapability.changes_from_hints(true, nil) == :none
      assert UnionCapability.changes_from_hints(false, false) == :irreversible
      assert UnionCapability.changes_from_hints(nil, nil) == :irreversible

      refute UnionCapability.needs_approval?(%UnionCapability{id: "a", name: "a", changes: :none})

      assert UnionCapability.needs_approval?(%UnionCapability{
               id: "a",
               name: "a",
               changes: :unknown
             })
    end
  end
end
