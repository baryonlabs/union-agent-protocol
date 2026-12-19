defmodule Uapg.Mobile.Hub do
  @moduledoc """
  The gateway side of the Mobile Extension (`spec/mobile/README.md` §6–§8):
  paired devices, their app cards, and invocations of card functions.

  A process because many HTTP requests share this state, and `poll/4` has to
  wait until an invocation exists. Start one in your supervision tree:

      children = [{Uapg.Mobile.Hub, name: MyApp.MobileHub}]

  Invocations are `Uapg.Model.UnionTask`s. A capability that is not
  read-only waits in `:waiting_user` for `approve/3` before it is sent to
  the device (PRD FR-4); pass `approved: true` to `invoke/5` when the
  caller has already approved it (e.g. llm-os's admin queue).

  Options: `:name` (required), `:pairing_ttl_ms` (10 min),
  `:invocation_ttl_ms` (2 min), `:max_poll_ms` (25 s),
  `:max_failed_pairings` per minute (10), `:retention_ms` how long a
  finished invocation stays readable (10 min). A device may hold at most
  two polls at once; an extra poll releases the oldest with no invocations.

  Device tokens and pairing codes are kept only as SHA-256 hashes.
  Arguments and results are never logged.
  """
  use GenServer

  alias Uapg.Mobile.{AppCard, Links, Normalize, Schema}
  alias Uapg.Model.{UnionCapability, UnionTask}

  @code_alphabet ~c"0123456789ABCDEFGHJKMNPQRSTVWXYZ"

  # --- client API ----------------------------------------------------------

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.fetch!(opts, :name))
  end

  def child_spec(opts),
    do: %{id: Keyword.get(opts, :name, __MODULE__), start: {__MODULE__, :start_link, [opts]}}

  @doc "Create a one-time pairing code (40 bits, `XXXX-XXXX`) for the owner to show."
  @spec create_pairing(GenServer.server()) :: {:ok, String.t()}
  def create_pairing(hub), do: GenServer.call(hub, :create_pairing)

  @doc "Redeem a pairing code. Returns the device id and its bearer token (shown once)."
  @spec pair(GenServer.server(), String.t(), map()) ::
          {:ok, %{device_id: String.t(), token: String.t()}}
          | {:error, :invalid_code | :rate_limited}
  def pair(hub, code, device_info), do: GenServer.call(hub, {:pair, code, device_info})

  @spec authenticate(GenServer.server(), String.t()) ::
          {:ok, String.t()} | {:error, :unauthorized}
  def authenticate(hub, token) when is_binary(token),
    do: GenServer.call(hub, {:auth, hash(token)})

  def authenticate(_hub, _), do: {:error, :unauthorized}

  @doc "Store verified cards for a device (see `Uapg.Mobile.announce/4`). Replaces by app ref."
  @spec put_cards(GenServer.server(), String.t(), [{AppCard.t(), Links.trust()}]) ::
          :ok | {:error, :unknown_device}
  def put_cards(hub, device_id, cards), do: GenServer.call(hub, {:put_cards, device_id, cards})

  @doc "Every paired device's card functions as capabilities."
  @spec capabilities(GenServer.server()) :: [UnionCapability.t()]
  def capabilities(hub), do: GenServer.call(hub, :capabilities)

  @spec devices(GenServer.server()) :: [map()]
  def devices(hub), do: GenServer.call(hub, :devices)

  @doc """
  Invoke `capability_id` (`<appRef>#<function>`) on `device_id`.
  Options: `approved: true` skips the gateway approval step,
  `ttl_ms` overrides the deadline.
  """
  @spec invoke(GenServer.server(), String.t(), String.t(), map(), keyword()) ::
          {:ok, UnionTask.t()} | {:error, term()}
  def invoke(hub, device_id, capability_id, args, opts \\ []),
    do: GenServer.call(hub, {:invoke, device_id, capability_id, args, opts})

  @spec approve(GenServer.server(), String.t(), String.t()) ::
          {:ok, UnionTask.t()} | {:error, term()}
  def approve(hub, invocation_id, by \\ "gateway"),
    do: GenServer.call(hub, {:approve, invocation_id, by})

  @spec deny(GenServer.server(), String.t(), term()) :: {:ok, UnionTask.t()} | {:error, term()}
  def deny(hub, invocation_id, reason \\ :denied),
    do: GenServer.call(hub, {:deny, invocation_id, reason})

  @spec cancel(GenServer.server(), String.t()) :: {:ok, UnionTask.t()} | {:error, term()}
  def cancel(hub, invocation_id), do: GenServer.call(hub, {:cancel, invocation_id})

  @doc """
  Wait up to `wait_ms` for invocations for this device; returns at most
  `max`, in the order they were made, as wire maps (§6.3).
  """
  @spec poll(GenServer.server(), String.t(), non_neg_integer(), pos_integer()) ::
          {:ok, [map()]} | {:error, :unknown_device}
  def poll(hub, device_id, wait_ms, max \\ 10) do
    GenServer.call(hub, {:poll, device_id, wait_ms, max}, wait_ms + 5_000)
  end

  @doc "A device reports progress or the outcome of one of its invocations (§6.4)."
  @spec update(GenServer.server(), String.t(), String.t(), String.t(), map()) ::
          {:ok, UnionTask.t()} | {:error, term()}
  def update(hub, device_id, invocation_id, status, payload \\ %{}),
    do: GenServer.call(hub, {:update, device_id, invocation_id, status, payload})

  @spec get(GenServer.server(), String.t()) :: {:ok, UnionTask.t()} | {:error, :not_found}
  def get(hub, invocation_id), do: GenServer.call(hub, {:get, invocation_id})

  @doc "Wait until the invocation reaches a terminal state."
  @spec await(GenServer.server(), String.t(), timeout()) ::
          {:ok, UnionTask.t()} | {:error, :not_found}
  def await(hub, invocation_id, timeout \\ 30_000),
    do: GenServer.call(hub, {:await, invocation_id}, timeout)

  @doc "Unpair: revoke the token, drop the cards, cancel open invocations."
  @spec bye(GenServer.server(), String.t()) :: :ok
  def bye(hub, device_id), do: GenServer.call(hub, {:bye, device_id})

  # --- server ----------------------------------------------------------------

  @impl true
  def init(opts) do
    {:ok,
     %{
       pairing_ttl: Keyword.get(opts, :pairing_ttl_ms, 600_000),
       inv_ttl: Keyword.get(opts, :invocation_ttl_ms, 120_000),
       max_poll: Keyword.get(opts, :max_poll_ms, 25_000),
       max_failures: Keyword.get(opts, :max_failed_pairings, 10),
       retention: Keyword.get(opts, :retention_ms, 600_000),
       pairings: %{},
       failures: [],
       devices: %{},
       tokens: %{},
       invs: %{},
       pollers: %{},
       awaiters: %{},
       seq: 0
     }}
  end

  @impl true
  def handle_call(:create_pairing, _from, s) do
    # 32 symbols divide 256 evenly, so `rem` keeps the draw uniform.
    raw =
      for <<b <- :crypto.strong_rand_bytes(8)>>,
        into: "",
        do: <<Enum.at(@code_alphabet, rem(b, 32))>>

    code = String.slice(raw, 0, 4) <> "-" <> String.slice(raw, 4, 4)
    pairings = Map.put(prune(s.pairings), hash(raw), now() + s.pairing_ttl)
    {:reply, {:ok, code}, %{s | pairings: pairings}}
  end

  def handle_call({:pair, code, info}, _from, s) do
    t = now()
    failures = Enum.filter(s.failures, &(&1 > t - 60_000))
    key = code |> to_string() |> String.upcase() |> String.replace(~r/[\s-]/, "") |> hash()

    cond do
      length(failures) >= s.max_failures ->
        {:reply, {:error, :rate_limited}, %{s | failures: failures}}

      (exp = s.pairings[key]) && exp > t ->
        id = "dev_" <> rand(12)
        token = rand(32)

        device = %{
          id: id,
          name: info |> Map.get("name", "") |> to_string() |> String.slice(0, 100),
          platform: Map.get(info, "platform"),
          token_hash: hash(token),
          cards: %{}
        }

        s = %{
          s
          | pairings: Map.delete(s.pairings, key),
            devices: Map.put(s.devices, id, device),
            tokens: Map.put(s.tokens, device.token_hash, id),
            failures: failures
        }

        {:reply, {:ok, %{device_id: id, token: token}}, s}

      true ->
        {:reply, {:error, :invalid_code}, %{s | failures: [t | failures]}}
    end
  end

  def handle_call({:auth, token_hash}, _from, s) do
    case s.tokens[token_hash] do
      nil -> {:reply, {:error, :unauthorized}, s}
      id -> {:reply, {:ok, id}, s}
    end
  end

  def handle_call({:put_cards, device_id, cards}, _from, s) do
    case s.devices[device_id] do
      nil ->
        {:reply, {:error, :unknown_device}, s}

      d ->
        new = Map.new(cards, fn {card, trust} -> {card.app_ref, {card, trust}} end)
        d = %{d | cards: Map.merge(d.cards, new)}
        {:reply, :ok, put_in(s.devices[device_id], d)}
    end
  end

  def handle_call(:capabilities, _from, s) do
    caps =
      for {id, d} <- s.devices,
          {_ref, {card, trust}} <- d.cards,
          cap <- Normalize.capabilities(card, endpoint: "device:" <> id) do
        update_in(cap.source.native, &Map.merge(&1, %{device_id: id, trust: trust}))
      end

    {:reply, caps, s}
  end

  def handle_call(:devices, _from, s) do
    list =
      for {id, d} <- s.devices do
        %{
          device_id: id,
          name: d.name,
          platform: d.platform,
          apps: for({ref, {_c, trust}} <- d.cards, do: {ref, trust})
        }
      end

    {:reply, list, s}
  end

  def handle_call({:invoke, device_id, cap_id, args, opts}, _from, s) do
    with {:ok, d} <- fetch(s.devices, device_id, :unknown_device),
         [app_ref, fid] <- String.split(cap_id, "#", parts: 2),
         {:ok, {card, trust}} <- fetch(d.cards, app_ref, :unknown_capability),
         %AppCard.Func{} = f <- AppCard.function(card, fid) || {:error, :unknown_capability},
         args = args || %{},
         :ok <- validate(f.input_schema, args),
         {:ok, url} <- link_url(f.binding, args, card, trust) do
      cap = Normalize.capability(card, f, "device:" <> device_id)
      task = UnionTask.new(protocol: :uapg_mobile)
      ttl = Keyword.get(opts, :ttl_ms, s.inv_ttl)
      approved = Keyword.get(opts, :approved, false)

      inv = %{
        task: task,
        device_id: device_id,
        app_ref: app_ref,
        function: fid,
        args: args,
        url: url,
        deadline: DateTime.add(DateTime.utc_now(), ttl, :millisecond),
        delivered: false,
        approved_by: if(approved, do: "caller"),
        seq: s.seq
      }

      Process.send_after(self(), {:expire, task.id}, ttl)
      s = %{s | seq: s.seq + 1}

      {task, inv} =
        if UnionCapability.needs_approval?(cap) and not approved do
          {:ok, t} =
            UnionTask.transition(task, :waiting_user, %{
              reason: "tool_call",
              tool_call_id: task.id,
              message: "Approve #{cap_id} on #{d.name}?",
              approval: :gateway
            })

          {t, %{inv | task: t}}
        else
          {:ok, t} = UnionTask.transition(task, :running, %{queued: true})
          {t, %{inv | task: t}}
        end

      s = put_in(s.invs[task.id], inv)
      {:reply, {:ok, task}, deliver(s, device_id)}
    else
      {:error, _} = e -> {:reply, e, s}
      [_] -> {:reply, {:error, :unknown_capability}, s}
    end
  end

  def handle_call({:approve, id, by}, _from, s) do
    with {:ok, inv} <- fetch(s.invs, id, :not_found),
         %{state: :waiting_user, waiting: %{approval: :gateway}} <- inv.task,
         {:ok, t} <- UnionTask.transition(inv.task, :running, %{approved_by: by}) do
      s = put_in(s.invs[id], %{inv | task: t, approved_by: to_string(by)})
      {:reply, {:ok, t}, deliver(s, inv.device_id)}
    else
      {:error, _} = e -> {:reply, e, s}
      _ -> {:reply, {:error, :not_awaiting_approval}, s}
    end
  end

  def handle_call({:deny, id, reason}, _from, s) do
    with {:ok, inv} <- fetch(s.invs, id, :not_found),
         %{state: :waiting_user, waiting: %{approval: :gateway}} <- inv.task do
      {reply, s} = finish(s, id, :rejected, %{error: reason})
      {:reply, reply, s}
    else
      {:error, _} = e -> {:reply, e, s}
      _ -> {:reply, {:error, :not_awaiting_approval}, s}
    end
  end

  def handle_call({:cancel, id}, _from, s) do
    {reply, s} = finish(s, id, :canceled, %{error: :canceled})
    {:reply, reply, s}
  end

  def handle_call({:poll, device_id, wait_ms, max}, from, s) do
    if Map.has_key?(s.devices, device_id) do
      {ready, s} = take_ready(s, device_id, max)

      cond do
        ready != [] or wait_ms <= 0 ->
          {:reply, {:ok, ready}, s}

        true ->
          ref = make_ref()
          Process.send_after(self(), {:poll_timeout, device_id, ref}, min(wait_ms, s.max_poll))

          held = Map.get(s.pollers, device_id, []) ++ [{from, max, ref}]

          held =
            if length(held) > 2 do
              [{old, _, _} | rest] = held
              GenServer.reply(old, {:ok, []})
              rest
            else
              held
            end

          pollers = Map.put(s.pollers, device_id, held)

          {:noreply, %{s | pollers: pollers}}
      end
    else
      {:reply, {:error, :unknown_device}, s}
    end
  end

  def handle_call({:update, device_id, id, status, payload}, _from, s) do
    with {:ok, inv} <- fetch(s.invs, id, :unknown_invocation),
         true <- inv.device_id == device_id || {:error, :unknown_invocation},
         true <- inv.delivered || {:error, :invalid_transition} do
      {reply, s} = apply_status(s, id, inv, status, payload)
      {:reply, reply, s}
    else
      {:error, _} = e -> {:reply, e, s}
    end
  end

  def handle_call({:get, id}, _from, s) do
    case s.invs[id] do
      nil -> {:reply, {:error, :not_found}, s}
      inv -> {:reply, {:ok, inv.task}, s}
    end
  end

  def handle_call({:await, id}, from, s) do
    case s.invs[id] do
      nil ->
        {:reply, {:error, :not_found}, s}

      %{task: t} ->
        if UnionTask.terminal?(t) do
          {:reply, {:ok, t}, s}
        else
          {:noreply, %{s | awaiters: Map.update(s.awaiters, id, [from], &[from | &1])}}
        end
    end
  end

  def handle_call({:bye, device_id}, _from, s) do
    case s.devices[device_id] do
      nil ->
        {:reply, :ok, s}

      d ->
        open =
          for {id, %{device_id: ^device_id, task: t}} <- s.invs,
              not UnionTask.terminal?(t),
              do: id

        s =
          Enum.reduce(open, s, fn id, acc ->
            {_, acc} = finish(acc, id, :canceled, %{error: :device_unpaired})
            acc
          end)

        for {from, _max, _ref} <- Map.get(s.pollers, device_id, []),
            do: GenServer.reply(from, {:ok, []})

        {:reply, :ok,
         %{
           s
           | devices: Map.delete(s.devices, device_id),
             tokens: Map.delete(s.tokens, d.token_hash),
             pollers: Map.delete(s.pollers, device_id)
         }}
    end
  end

  @impl true
  def handle_info({:expire, id}, s) do
    case s.invs[id] do
      %{task: t} ->
        if UnionTask.terminal?(t) do
          {:noreply, s}
        else
          {_, s} = finish(s, id, :canceled, %{error: :deadline})
          {:noreply, s}
        end

      nil ->
        {:noreply, s}
    end
  end

  def handle_info({:forget, id}, s) do
    {:noreply, %{s | invs: Map.delete(s.invs, id), awaiters: Map.delete(s.awaiters, id)}}
  end

  def handle_info({:poll_timeout, device_id, ref}, s) do
    {mine, rest} =
      s.pollers |> Map.get(device_id, []) |> Enum.split_with(fn {_, _, r} -> r == ref end)

    for {from, _, _} <- mine, do: GenServer.reply(from, {:ok, []})
    {:noreply, %{s | pollers: Map.put(s.pollers, device_id, rest)}}
  end

  # --- internals -------------------------------------------------------------

  defp validate(schema, args) when is_map(args) do
    case Schema.validate(schema, args) do
      :ok -> :ok
      {:error, errs} -> {:error, {:invalid_arguments, errs}}
    end
  end

  defp validate(_schema, _args), do: {:error, {:invalid_arguments, [{"", {:type, "object"}}]}}

  # A deeplink may only open a host the card's app is verified for (§8.1).
  defp link_url({:deeplink, template}, args, card, :verified),
    do: Links.expand(template, args, card.domains)

  defp link_url({:deeplink, _}, _args, _card, _trust), do: {:error, :unverified_link}
  defp link_url(_binding, _args, _card, _trust), do: {:ok, nil}

  defp apply_status(s, id, inv, status, payload) do
    case status do
      "working" ->
        transition(s, id, inv, :running, %{})

      "input_required" ->
        transition(s, id, inv, :waiting_user, %{
          reason: "input_required",
          message: payload["message"],
          approval: :device
        })

      "completed" ->
        finish(s, id, :completed, %{result: payload["result"]})

      "failed" ->
        finish(s, id, :failed, %{error: payload["error"] || %{"code" => "failed"}})

      "rejected" ->
        finish(s, id, :rejected, %{error: payload["error"] || %{"code" => "rejected_by_user"}})

      _ ->
        {{:error, {:unknown_status, status}}, s}
    end
  end

  defp transition(s, _id, %{task: %{state: st} = t}, st, _meta) when st == :running,
    do: {{:ok, t}, s}

  defp transition(s, id, inv, to, meta) do
    case UnionTask.transition(inv.task, to, meta) do
      {:ok, t} -> {{:ok, t}, put_in(s.invs[id], %{inv | task: t})}
      {:error, _} -> {{:error, :invalid_transition}, s}
    end
  end

  defp finish(s, id, to, fields) do
    with {:ok, inv} <- fetch(s.invs, id, :not_found),
         {:ok, t} <- UnionTask.transition(inv.task, to, Map.take(fields, [:error])) do
      t = struct(t, fields)
      Process.send_after(self(), {:forget, id}, s.retention)
      for from <- Map.get(s.awaiters, id, []), do: GenServer.reply(from, {:ok, t})

      s = %{
        s
        | invs: Map.put(s.invs, id, %{inv | task: t}),
          awaiters: Map.delete(s.awaiters, id)
      }

      {{:ok, t}, s}
    else
      {:error, {:invalid_transition, _, _}} -> {{:error, :invalid_transition}, s}
      {:error, _} = e -> {e, s}
    end
  end

  # Hand ready invocations to a waiting poll, if any.
  defp deliver(s, device_id) do
    case Map.get(s.pollers, device_id, []) do
      [] ->
        s

      [{from, max, _ref} | rest] ->
        {ready, s} = take_ready(s, device_id, max)

        if ready == [] do
          s
        else
          GenServer.reply(from, {:ok, ready})
          deliver(%{s | pollers: Map.put(s.pollers, device_id, rest)}, device_id)
        end
    end
  end

  defp take_ready(s, device_id, max) do
    ready =
      s.invs
      |> Map.values()
      |> Enum.filter(
        &(&1.device_id == device_id and not &1.delivered and &1.task.state == :running)
      )
      |> Enum.sort_by(& &1.seq)
      |> Enum.take(max)

    invs =
      Enum.reduce(ready, s.invs, fn inv, acc ->
        Map.put(acc, inv.task.id, %{inv | delivered: true})
      end)

    {Enum.map(ready, &wire/1), %{s | invs: invs}}
  end

  defp wire(inv) do
    %{
      "invocationId" => inv.task.id,
      "appRef" => inv.app_ref,
      "function" => inv.function,
      "arguments" => inv.args,
      "deadline" => DateTime.to_iso8601(inv.deadline),
      "approvedBy" => inv.approved_by
    }
    |> then(fn m -> if inv.url, do: Map.put(m, "url", inv.url), else: m end)
  end

  defp fetch(map, key, err) do
    case Map.fetch(map, key) do
      {:ok, v} -> {:ok, v}
      :error -> {:error, err}
    end
  end

  defp prune(pairings) do
    t = now()
    Map.reject(pairings, fn {_, exp} -> exp <= t end)
  end

  defp now, do: System.monotonic_time(:millisecond)
  defp hash(s), do: :crypto.hash(:sha256, s)
  defp rand(n), do: Base.url_encode64(:crypto.strong_rand_bytes(n), padding: false)
end
