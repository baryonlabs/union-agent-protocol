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

  `:attestation` is the app attestation policy (`Uapg.Mobile.Attestation`,
  draft 0.3 §8.3). With `mode: :required`, pairing and key rotation need
  passing evidence, and only cards for the attested app are accepted.

  Device tokens and pairing codes are kept only as SHA-256 hashes.
  Arguments and results are never logged.
  """
  use GenServer

  alias Uapg.Mobile.{AppCard, Attestation, Links, Normalize, Proof, Schema}
  alias Uapg.Model.{UnionCapability, UnionTask}

  @code_alphabet ~c"0123456789ABCDEFGHJKMNPQRSTVWXYZ"

  # Arguments of an "agent:<id>" invocation: one A2A-style message.
  @message_schema %{
    "type" => "object",
    "properties" => %{
      "message" => %{
        "type" => "object",
        "properties" => %{
          "role" => %{"enum" => ["user", "agent"]},
          "parts" => %{"type" => "array", "minItems" => 1, "maxItems" => 32}
        },
        "required" => ["parts"]
      }
    },
    "required" => ["message"],
    "additionalProperties" => false
  }

  # --- client API ----------------------------------------------------------

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.fetch!(opts, :name))
  end

  def child_spec(opts),
    do: %{id: Keyword.get(opts, :name, __MODULE__), start: {__MODULE__, :start_link, [opts]}}

  @doc """
  Create a one-time pairing code (40 bits, `XXXX-XXXX`) for the owner to show.
  With `device_id: id`, the code re-pairs that device (draft 0.3 §6.1): it
  keeps its id and cards and gets a new token and key, e.g. after the phone
  lost its key.
  """
  @spec create_pairing(GenServer.server(), keyword()) ::
          {:ok, String.t()} | {:error, :unknown_device}
  def create_pairing(hub, opts \\ []),
    do: GenServer.call(hub, {:create_pairing, opts[:device_id]})

  @doc """
  Redeem a pairing code. Returns the device id and its bearer token (shown
  once). If `device_info["publicKey"]` is a supported JWK (ES256 P-256 or
  Ed25519), the device is key-bound: every later request must carry a proof
  signed with it (`Uapg.Mobile.Proof`). `peer` (e.g. the client address)
  scopes the failed-attempt limit.
  """
  @spec pair(GenServer.server(), String.t(), map(), term()) ::
          {:ok,
           %{
             device_id: String.t(),
             token: String.t(),
             key_bound: boolean(),
             attestation: map() | nil
           }}
          | {:error, :invalid_code | :rate_limited | :unsupported_key | {:attestation, term()}}
  def pair(hub, code, device_info, peer \\ nil) do
    # Attestation is checked in the caller's process: it can be slow (and a
    # Play Integrity decoder calls Google), and needs no hub state.
    policy = GenServer.call(hub, :attestation_policy)
    jwk = Map.get(device_info, "publicKey")
    binding = Attestation.code_binding(to_string(code))
    att = attest(policy, device_info, jwk, &Attestation.challenge("pair", binding, &1))
    GenServer.call(hub, {:pair, code, device_info, peer, att})
  end

  @doc """
  Replace a device's key (draft 0.3 §6.6 `mobile/key.rotate`). `key_proof`
  is a JWS of type `uapg-key-rotate+jwt` signed with the new key, claiming
  `deviceId`, the old key's thumbprint `jkt` (null if the device had none)
  and a fresh `iat`. The caller has already authenticated the request with
  the old key. Returns a new token; the old one stops working.
  """
  @spec rotate_key(GenServer.server(), String.t(), map(), String.t(), keyword()) ::
          {:ok, %{token: String.t(), attestation: map() | nil}} | {:error, term()}
  def rotate_key(hub, device_id, new_jwk, key_proof, opts \\ []) do
    with {:ok, old, policy, attested_app} <- GenServer.call(hub, {:device_key, device_id}),
         {:ok, jwk} <- Proof.public_jwk(new_jwk),
         :ok <- check_rotation_proof(key_proof, jwk, device_id, old) do
      # A device that attested before stays the same app.
      info = %{"attestation" => opts[:attestation], "app" => attested_app || opts[:app]}
      att = attest(policy, info, jwk, &Attestation.challenge("rotate", device_id, &1))
      GenServer.call(hub, {:rotate, device_id, old, jwk, att})
    end
  end

  defp check_rotation_proof(proof, jwk, device_id, old) do
    now = System.system_time(:second)

    with {:ok, header, claims} <- Proof.verify(proof, jwk, "uapg-key-rotate+jwt"),
         true <- Proof.public_jwk(header["jwk"] || %{}) == {:ok, jwk} || {:error, :key_mismatch},
         true <- claims["deviceId"] == device_id || {:error, {:claim, "deviceId"}},
         true <- claims["jkt"] == (old && Proof.thumbprint(old)) || {:error, {:claim, "jkt"}},
         %{"iat" => iat} when is_integer(iat) <- claims,
         true <- abs(now - iat) <= 60 || {:error, :stale} do
      :ok
    else
      {:error, _} = e -> e
      _ -> {:error, :stale}
    end
  end

  # Verify attestation evidence if the policy asks for it. Returns nil (none
  # sent, or mode :off), {:ok, result} or {:error, reason}.
  defp attest(%{mode: :off}, _info, _jwk, _challenge), do: nil

  defp attest(policy, info, jwk, challenge) do
    case {Map.get(info, "attestation"), jwk} do
      {nil, _} ->
        nil

      {_, nil} ->
        {:error, :no_device_key}

      {ev, jwk} ->
        with {:ok, jwk} <- Proof.public_jwk(jwk),
             app when is_binary(app) <- Map.get(info, "app") || {:error, :no_app} do
          Attestation.verify(ev, app, jwk, challenge.(jwk), policy)
        end
    end
  end

  @doc "The device a token belongs to, and its public JWK if it is key-bound."
  @spec authenticate(GenServer.server(), String.t()) ::
          {:ok, String.t(), map() | nil} | {:error, :unauthorized}
  def authenticate(hub, token) when is_binary(token),
    do: GenServer.call(hub, {:auth, hash(token)})

  def authenticate(_hub, _), do: {:error, :unauthorized}

  @doc """
  Record a request proof's `jti` for a key-bound device; a `jti` seen
  within the proof window is a replay.
  """
  @spec use_jti(GenServer.server(), String.t(), String.t()) :: :ok | {:error, :replayed}
  def use_jti(hub, device_id, jti), do: GenServer.call(hub, {:use_jti, device_id, jti})

  @doc "The verified approval receipt the device sent for an invocation, if any."
  @spec receipt(GenServer.server(), String.t()) :: {:ok, map() | nil} | {:error, :not_found}
  def receipt(hub, invocation_id), do: GenServer.call(hub, {:receipt, invocation_id})

  @doc """
  Store verified cards for a device (see `Uapg.Mobile.announce/4`). Replaces
  by app ref. Returns the cards refused under the attestation policy and the
  app refs whose cards match the device's attested app.
  """
  @spec put_cards(GenServer.server(), String.t(), [{AppCard.t(), Links.trust()}]) ::
          {:ok, %{rejected: [{String.t(), atom()}], attested: [String.t()]}}
          | {:error, :unknown_device}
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
       attestation: Attestation.normalize(Keyword.get(opts, :attestation)),
       pairings: %{},
       failures: %{},
       devices: %{},
       tokens: %{},
       invs: %{},
       pollers: %{},
       awaiters: %{},
       seq: 0
     }}
  end

  @impl true
  def handle_call({:create_pairing, device_id}, _from, s)
      when device_id != nil and not is_map_key(s.devices, device_id),
      do: {:reply, {:error, :unknown_device}, s}

  def handle_call({:create_pairing, device_id}, _from, s) do
    # 32 symbols divide 256 evenly, so `rem` keeps the draw uniform.
    raw =
      for <<b <- :crypto.strong_rand_bytes(8)>>,
        into: "",
        do: <<Enum.at(@code_alphabet, rem(b, 32))>>

    code = String.slice(raw, 0, 4) <> "-" <> String.slice(raw, 4, 4)
    pairings = Map.put(prune(s.pairings), hash(raw), {now() + s.pairing_ttl, device_id})
    {:reply, {:ok, code}, %{s | pairings: pairings}}
  end

  def handle_call(:attestation_policy, _from, s), do: {:reply, s.attestation, s}

  def handle_call({:device_key, id}, _from, s) do
    case s.devices[id] do
      nil ->
        {:reply, {:error, :unknown_device}, s}

      d ->
        app =
          case d.attestation do
            %{status: :verified, result: %{app_ref: a}} -> a
            _ -> nil
          end

        {:reply, {:ok, d.jwk, s.attestation, app}, s}
    end
  end

  def handle_call({:rotate, id, old, jwk, att}, _from, s) do
    d = s.devices[id]

    cond do
      d == nil or d.jwk != old ->
        {:reply, {:error, :key_changed}, s}

      s.attestation.mode == :required and not match?({:ok, _}, att) ->
        {:reply, {:error, {:attestation, att_reason(att)}}, s}

      true ->
        token = rand(32)

        d = %{
          d
          | jwk: jwk,
            jtis: %{},
            token_hash: hash(token),
            attestation: att_record(att) || d.attestation
        }

        s = %{
          s
          | tokens: s.tokens |> Map.delete(s.devices[id].token_hash) |> Map.put(d.token_hash, id)
        }

        {:reply, {:ok, %{token: token, attestation: att_summary(att)}}, put_in(s.devices[id], d)}
    end
  end

  def handle_call({:pair, code, info, peer, att}, _from, s) do
    t = now()

    failures =
      for {p, ts} <- s.failures,
          recent = Enum.filter(ts, &(&1 > t - 60_000)),
          recent != [],
          into: %{},
          do: {p, recent}

    mine = Map.get(failures, peer, [])
    total = failures |> Map.values() |> Enum.map(&length/1) |> Enum.sum()
    key = code |> to_string() |> String.upcase() |> String.replace(~r/[\s-]/, "") |> hash()
    jwk = Map.get(info, "publicKey")

    cond do
      # Per peer, and a looser cap for the whole gateway.
      length(mine) >= s.max_failures or total >= s.max_failures * 10 ->
        {:reply, {:error, :rate_limited}, %{s | failures: failures}}

      not live?(s.pairings[key], t) ->
        {:reply, {:error, :invalid_code}, %{s | failures: Map.put(failures, peer, [t | mine])}}

      jwk != nil and match?({:error, _}, Proof.public_jwk(jwk)) ->
        {:reply, {:error, :unsupported_key}, %{s | failures: failures}}

      # A failed attestation never blocks in :optional mode; it is recorded.
      s.attestation.mode == :required and not match?({:ok, _}, att) ->
        {:reply, {:error, {:attestation, att_reason(att)}}, %{s | failures: failures}}

      true ->
        {_exp, rebind} = s.pairings[key]
        token = rand(32)
        jwk = if jwk, do: elem(Proof.public_jwk(jwk), 1)

        old = rebind && s.devices[rebind]
        id = if old, do: rebind, else: "dev_" <> rand(12)

        device = %{
          id: id,
          name: info |> Map.get("name", "") |> to_string() |> String.slice(0, 100),
          platform: Map.get(info, "platform"),
          token_hash: hash(token),
          jwk: jwk,
          jtis: %{},
          attestation: att_record(att),
          cards: if(old, do: old.cards, else: %{})
        }

        tokens = if old, do: Map.delete(s.tokens, old.token_hash), else: s.tokens

        s = %{
          s
          | pairings: Map.delete(s.pairings, key),
            devices: Map.put(s.devices, id, device),
            tokens: Map.put(tokens, device.token_hash, id),
            failures: failures
        }

        {:reply,
         {:ok,
          %{device_id: id, token: token, key_bound: jwk != nil, attestation: att_summary(att)}},
         s}
    end
  end

  def handle_call({:use_jti, device_id, jti}, _from, s) do
    case s.devices[device_id] do
      nil ->
        {:reply, {:error, :replayed}, s}

      d ->
        t = now()
        # Proofs are accepted for +-60 s, so remembering jtis for 2 min covers the window.
        jtis = Map.reject(d.jtis, fn {_, exp} -> exp <= t end)

        if Map.has_key?(jtis, jti) do
          {:reply, {:error, :replayed}, put_in(s.devices[device_id].jtis, jtis)}
        else
          {:reply, :ok, put_in(s.devices[device_id].jtis, Map.put(jtis, jti, t + 120_000))}
        end
    end
  end

  def handle_call({:receipt, id}, _from, s) do
    case s.invs[id] do
      nil -> {:reply, {:error, :not_found}, s}
      inv -> {:reply, {:ok, inv.receipt}, s}
    end
  end

  def handle_call({:auth, token_hash}, _from, s) do
    case s.tokens[token_hash] do
      nil -> {:reply, {:error, :unauthorized}, s}
      id -> {:reply, {:ok, id, s.devices[id].jwk}, s}
    end
  end

  def handle_call({:put_cards, device_id, cards}, _from, s) do
    case s.devices[device_id] do
      nil ->
        {:reply, {:error, :unknown_device}, s}

      d ->
        {ok, rejected} =
          Enum.reduce(cards, {[], []}, fn {card, trust}, {ok, rej} ->
            attested = attested?(card, d.attestation)

            if s.attestation.mode == :required and not attested,
              do: {ok, [{card.app_ref, :not_attested} | rej]},
              else: {[{card.app_ref, {%{card | attested: attested}, trust}} | ok], rej}
          end)

        d = %{d | cards: Map.merge(d.cards, Map.new(ok))}
        attested = for {ref, {%{attested: true}, _}} <- ok, do: ref
        reply = %{rejected: Enum.reverse(rejected), attested: attested}
        {:reply, {:ok, reply}, put_in(s.devices[device_id], d)}
    end
  end

  def handle_call(:capabilities, _from, s) do
    caps =
      for {id, d} <- s.devices,
          {_ref, {card, trust}} <- d.cards,
          cap <- Normalize.capabilities(card, endpoint: "device:" <> id) do
        update_in(
          cap.source.native,
          &Map.merge(&1, %{
            device_id: id,
            trust: trust,
            attested: card.attested,
            signed_by: card.signed_by
          })
        )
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
          key_bound: d.jwk != nil,
          attestation: d.attestation,
          apps: for({ref, {_c, trust}} <- d.cards, do: {ref, trust})
        }
      end

    {:reply, list, s}
  end

  def handle_call({:invoke, device_id, cap_id, args, opts}, _from, s) do
    with {:ok, d} <- fetch(s.devices, device_id, :unknown_device),
         [app_ref, fid] <- String.split(cap_id, "#", parts: 2),
         {:ok, {card, trust}} <- fetch(d.cards, app_ref, :unknown_capability),
         args = args || %{},
         {:ok, cap, url} <- target(card, trust, fid, args, device_id) do
      task = UnionTask.new(protocol: :uapg_mobile)
      ttl = Keyword.get(opts, :ttl_ms, s.inv_ttl)
      approved = Keyword.get(opts, :approved, false)

      inv = %{
        task: task,
        device_id: device_id,
        app_ref: app_ref,
        function: fid,
        args: args,
        args_hash: Proof.arguments_hash(args),
        confirmation: get_in(cap.source.native, [:confirmation]) || :none,
        receipt: nil,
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
         true <- inv.delivered || {:error, :invalid_transition},
         {:ok, receipt} <- check_receipt(s.devices[device_id], inv, status, payload) do
      inv = if receipt, do: %{inv | receipt: receipt}, else: inv
      s = put_in(s.invs[id], inv)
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

  # What an invocation runs: a declared function, "open-link:<host>" (open a
  # URL of a verified domain in the app, §4.1), or "agent:<id>" (a message to
  # an agent the card declares, §6.5). Returns the capability and the URL a
  # deeplink resolves to.
  defp target(card, trust, "open-link:" <> host, args, device_id) do
    with true <- (trust == :verified and host in card.domains) || {:error, :unverified_link},
         %{"path" => "/" <> _ = path} <- args,
         false <- String.starts_with?(path, "//") or String.contains?(path, ["\\", "\n", "\r"]),
         [cap | _] <-
           Enum.filter(
             Normalize.link_capabilities(host, link_docs(card, host)),
             &(&1.source.native.app_ref == card.app_ref)
           ) do
      {:ok, %{cap | source: %{cap.source | endpoint: "device:" <> device_id}},
       "https://" <> host <> path}
    else
      {:error, _} = e -> e
      _ -> {:error, {:invalid_arguments, [{"/path", :invalid}]}}
    end
  end

  defp target(card, _trust, "agent:" <> agent_id, args, device_id) do
    with %{} = agent <-
           Enum.find(card.agents, &(&1["id"] == agent_id)) || {:error, :unknown_capability},
         :ok <- validate(@message_schema, args) do
      cap = %UnionCapability{
        id: card.app_ref <> "#agent:" <> agent_id,
        name: agent_id,
        description: Map.get(agent, "description", ""),
        input_schema: @message_schema,
        changes: :unknown,
        tags: ["mobile", "agent"],
        source: %{protocol: :uapg_mobile, endpoint: "device:" <> device_id, native: %{}}
      }

      {:ok, cap, nil}
    end
  end

  defp target(card, trust, fid, args, device_id) do
    with %AppCard.Func{} = f <- AppCard.function(card, fid) || {:error, :unknown_capability},
         :ok <- validate(f.input_schema, args),
         {:ok, url} <- link_url(f.binding, args, card, trust) do
      cap = Normalize.capability(card, f, "device:" <> device_id)
      {:ok, update_in(cap.source.native, &Map.put(&1, :confirmation, f.confirmation)), url}
    end
  end

  # The app is already verified for `host`; describe it as a link document would.
  defp link_docs(%AppCard{platform: :android} = c, _host) do
    %{
      assetlinks: [
        %{
          "relation" => ["delegate_permission/common.handle_all_urls"],
          "target" => %{"namespace" => "android_app", "package_name" => c.app_id}
        }
      ]
    }
  end

  defp link_docs(%AppCard{platform: :ios} = c, _host),
    do: %{aasa: %{"applinks" => %{"details" => [%{"appIDs" => [c.app_id]}]}}}

  # A deeplink may only open a host the card's app is verified for (§8.1).
  defp link_url({:deeplink, template}, args, card, :verified),
    do: Links.expand(template, args, card.domains)

  defp link_url({:deeplink, _}, _args, _card, _trust), do: {:error, :unverified_link}
  defp link_url(_binding, _args, _card, _trust), do: {:ok, nil}

  # Draft 0.2 §8.2: a key-bound device that ran a `confirmation: device`
  # function reports the user's decision as a receipt signed with its key.
  # Completing such a function needs an "approved" receipt; any receipt sent
  # must verify and match the status.
  defp check_receipt(device, inv, status, payload) do
    receipt = payload["receipt"]
    needs = device.jwk != nil and inv.confirmation == :device and status == "completed"

    cond do
      is_nil(receipt) and needs and is_nil(inv.receipt) ->
        {:error, :receipt_required}

      is_nil(receipt) ->
        {:ok, nil}

      is_nil(device.jwk) ->
        {:error, :receipt_without_key}

      true ->
        case Proof.verify_receipt(receipt, device.jwk, inv.task.id, inv.args_hash) do
          {:ok, :approved, claims} when status in ["working", "completed"] -> {:ok, claims}
          {:ok, :declined, claims} when status == "rejected" -> {:ok, claims}
          {:ok, _, _} -> {:error, :receipt_mismatch}
          {:error, why} -> {:error, {:bad_receipt, why}}
        end
    end
  end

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

  # Asking the user again only replaces what the task waits for.
  defp transition(
         s,
         id,
         %{task: %{state: :waiting_user, waiting: %{approval: :device}} = t} = inv,
         :waiting_user,
         meta
       ) do
    t = %{t | waiting: meta}
    {{:ok, t}, put_in(s.invs[id], %{inv | task: t})}
  end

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
      "approvedBy" => inv.approved_by,
      "argumentsHash" => inv.args_hash,
      "confirmation" => Atom.to_string(inv.confirmation)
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
    Map.reject(pairings, fn {_, {exp, _}} -> exp <= t end)
  end

  defp live?({exp, _device}, t), do: exp > t
  defp live?(_, _), do: false

  # What the hub keeps about an attestation, and what the device is told.
  defp att_record(nil), do: nil
  defp att_record({:ok, r}), do: %{status: :verified, result: r}

  defp att_record({:error, {:untrusted_root, r}}),
    do: %{status: :failed, reason: :untrusted_root, result: r}

  defp att_record({:error, why}), do: %{status: :failed, reason: why}

  defp att_summary(nil), do: nil

  defp att_summary({:ok, r}),
    do: %{"status" => "verified", "format" => r.format, "level" => to_string(r.level)}

  defp att_summary({:error, {why, _}}) when is_atom(why),
    do: %{"status" => "failed", "reason" => to_string(why)}

  defp att_summary({:error, why}) when is_atom(why),
    do: %{"status" => "failed", "reason" => to_string(why)}

  defp att_summary({:error, why}), do: %{"status" => "failed", "reason" => inspect(why)}

  defp att_reason(nil), do: :missing
  defp att_reason({:error, {why, _}}) when is_atom(why), do: why
  defp att_reason({:error, why}), do: why

  # A card is attested when the device's verified attestation names its app
  # and, if both state signing certificates, they share one.
  defp attested?(card, %{status: :verified, result: %{app_ref: ref} = r}) do
    card.app_ref == ref and
      case {card.signing_certs, Map.get(r, :signing_digests, [])} do
        {[], _} ->
          true

        {_, []} ->
          true

        {certs, digests} ->
          not MapSet.disjoint?(MapSet.new(certs, &hex/1), MapSet.new(digests, &hex/1))
      end
  end

  defp attested?(_card, _att), do: false

  defp hex(d), do: d |> String.replace(":", "") |> String.downcase()

  defp now, do: System.monotonic_time(:millisecond)
  defp hash(s), do: :crypto.hash(:sha256, s)
  defp rand(n), do: Base.url_encode64(:crypto.strong_rand_bytes(n), padding: false)
end
