if Code.ensure_loaded?(Plug) do
  defmodule Uapg.Mobile.Plug do
    @moduledoc """
    The JSON-RPC endpoint mobile bridges talk to (`spec/mobile/README.md` §6):
    `POST /uapg/mobile/rpc`.

        # In a Plug router or Phoenix endpoint:
        forward "/uapg/mobile/rpc", to: Uapg.Mobile.Plug, init_opts: [hub: MyApp.MobileHub]

        # Standalone (development), with Bandit:
        Bandit.start_link(plug: {Uapg.Mobile.Plug, hub: MyApp.MobileHub}, port: 4040)

    Used standalone, it answers only `opts[:path]` (default
    `"/uapg/mobile/rpc"`); under `forward` it answers the forwarded path.
    Options: `:hub` (required), `:path`, `:announce` (options for
    `Uapg.Mobile.announce/4`), `:max_body` (default 300 KB), `:agents`
    (`%{id => {module, opts}}`, see `Uapg.Mobile.Agent`), `:public_url`
    (the URL devices use, for proof checking behind a proxy).

    `mobile/agent.send` with `"stream": true` and `Accept: text/event-stream`
    answers with server-sent events, as MCP's Streamable HTTP does: one
    `mobile/agent.delta` notification per piece of reply text, then the
    JSON-RPC response (draft 0.3 §6.5).

    Only compiled when `:plug` is available; the rest of UAPG needs only OTP.
    """
    @behaviour Plug
    import Plug.Conn

    alias Uapg.Mobile.{Hub, Proof}

    # JSON-RPC error codes, spec/mobile/README.md §6.
    @unauthorized -32001
    @bad_code -32002
    @card_rejected -32003
    @unknown_invocation -32004
    @bad_transition -32005
    @agent_failed -32006
    @receipt -32007
    @attestation -32008
    @invalid_params -32602

    @impl true
    def init(opts) do
      %{
        hub: Keyword.fetch!(opts, :hub),
        path: Keyword.get(opts, :path, "/uapg/mobile/rpc"),
        announce: Keyword.get(opts, :announce, []),
        max_body: Keyword.get(opts, :max_body, 300_000),
        agents:
          Map.new(Keyword.get(opts, :agents, %{}), fn {id, {mod, aopts}} -> {id, {mod, aopts}} end),
        public_url: Keyword.get(opts, :public_url)
      }
    end

    @impl true
    def call(%Plug.Conn{method: "POST"} = conn, o) do
      if conn.path_info == [] or conn.request_path == o.path do
        rpc(conn, o)
      else
        send_resp(conn, 404, "") |> halt()
      end
    end

    def call(conn, _o),
      do: conn |> put_resp_header("allow", "POST") |> send_resp(405, "") |> halt()

    defp rpc(conn, o) do
      case read_body(conn, length: o.max_body) do
        {:ok, body, conn} ->
          case JSON.decode(body) do
            {:ok, %{"jsonrpc" => "2.0", "method" => m} = req} when is_binary(m) ->
              params = Map.get(req, "params", %{})
              params = if is_map(params), do: params, else: %{}
              reply(conn, req["id"], dispatch(m, params, conn, body, o))

            {:ok, _} ->
              reply(conn, nil, {:error, -32600, "Invalid Request"})

            {:error, _} ->
              reply(conn, nil, {:error, -32700, "Parse error"})
          end

        {:more, _, conn} ->
          conn |> send_resp(413, "") |> halt()

        {:error, _} ->
          conn |> send_resp(400, "") |> halt()
      end
    end

    defp dispatch("mobile/pair", %{"code" => code} = p, conn, _body, o) when is_binary(code) do
      device = if is_map(p["device"]), do: p["device"], else: %{}

      device =
        Map.merge(device, Map.take(p, ["publicKey", "app", "attestation"]))

      case Hub.pair(o.hub, code, device, conn.remote_ip) do
        {:ok, %{device_id: id, token: t, key_bound: bound} = r} ->
          {:ok,
           %{
             "deviceId" => id,
             "token" => t,
             "keyBound" => bound,
             "attestation" => r.attestation,
             "pollWaitMs" => 25_000
           }}

        {:error, {:attestation, why}} ->
          {:error, @attestation, "Attestation required or failed: #{why}"}

        {:error, :rate_limited} ->
          {:error, @bad_code, "Too many pairing attempts"}

        {:error, :unsupported_key} ->
          {:error, @invalid_params, "publicKey must be a P-256 or Ed25519 JWK"}

        {:error, _} ->
          {:error, @bad_code, "Pairing code invalid, used or expired"}
      end
    end

    defp dispatch("mobile/pair", _p, _conn, _body, _o),
      do: {:error, @invalid_params, "code required"}

    defp dispatch(method, params, conn, body, o) do
      with {:ok, device_id} <- authenticate(conn, body, o) do
        accepts =
          conn
          |> get_req_header("accept")
          |> Enum.any?(&String.contains?(&1, "text/event-stream"))

        authed(method, params, device_id, Map.put(o, :conn_accepts_sse, accepts))
      end
    end

    # Server-sent events: deltas as notifications, then the response.
    defp stream_agent(conn, id, mod, msg, ctx, opts, context_id) do
      conn =
        conn
        |> put_resp_header("content-type", "text/event-stream")
        |> put_resp_header("cache-control", "no-store")
        |> send_chunked(200)

      emit = fn text ->
        note = %{
          "jsonrpc" => "2.0",
          "method" => "mobile/agent.delta",
          "params" => %{"text" => text, "contextId" => context_id}
        }

        case chunk(conn, "data: " <> JSON.encode!(note) <> "\n\n") do
          {:ok, _} -> :ok
          {:error, _} = e -> e
        end
      end

      final =
        case Uapg.Mobile.Agent.stream(mod, msg, ctx, opts, emit) do
          {:ok, reply} ->
            %{
              "jsonrpc" => "2.0",
              "id" => id,
              "result" => %{"message" => reply, "contextId" => context_id}
            }

          {:error, _} ->
            %{
              "jsonrpc" => "2.0",
              "id" => id,
              "error" => %{"code" => @agent_failed, "message" => "Agent failed"}
            }
        end

      # The device may have gone; there is no one left to tell.
      _ = chunk(conn, "data: " <> JSON.encode!(final) <> "\n\n")
      halt(conn)
    end

    defp authed("mobile/announce", %{"cards" => cards}, device_id, o) when is_list(cards) do
      case Uapg.Mobile.announce(o.hub, device_id, cards, o.announce) do
        {:ok, r} -> announced(r)
        {:error, _} -> {:error, @unauthorized, "Unauthorized"}
      end
    end

    defp authed("mobile/poll", p, device_id, o) do
      wait = p |> Map.get("waitMs", 0) |> clamp(0, 25_000)

      case Hub.poll(o.hub, device_id, wait) do
        {:ok, invs} -> {:ok, %{"invocations" => invs}}
        {:error, _} -> {:error, @unauthorized, "Unauthorized"}
      end
    end

    defp authed("mobile/update", %{"invocationId" => id, "status" => st} = p, device_id, o)
         when is_binary(id) and is_binary(st) do
      case Hub.update(o.hub, device_id, id, st, p) do
        {:ok, task} ->
          {:ok, %{"state" => Atom.to_string(task.state)}}

        {:error, :unknown_invocation} ->
          {:error, @unknown_invocation, "Unknown invocation"}

        {:error, :receipt_required} ->
          {:error, @receipt, "A signed approval receipt is required"}

        {:error, {:bad_receipt, _}} ->
          {:error, @receipt, "Invalid approval receipt"}

        {:error, :receipt_mismatch} ->
          {:error, @receipt, "Receipt decision does not match status"}

        {:error, :receipt_without_key} ->
          {:error, @receipt, "Device has no key for receipts"}

        {:error, {:unknown_status, _}} ->
          {:error, @invalid_params, "Unknown status"}

        {:error, _} ->
          {:error, @bad_transition, "Invalid status transition"}
      end
    end

    defp authed(
           "mobile/key.rotate",
           %{"publicKey" => %{} = jwk, "keyProof" => proof} = p,
           device_id,
           o
         )
         when is_binary(proof) do
      opts = [attestation: p["attestation"], app: p["app"]]

      case Hub.rotate_key(o.hub, device_id, jwk, proof, opts) do
        {:ok, %{token: t, attestation: att}} ->
          {:ok, %{"token" => t, "keyBound" => true, "attestation" => att}}

        {:error, {:attestation, why}} ->
          {:error, @attestation, "Attestation required or failed: #{why}"}

        {:error, :unsupported_key} ->
          {:error, @invalid_params, "publicKey must be a P-256 or Ed25519 JWK"}

        {:error, _} ->
          {:error, @unauthorized, "Invalid key proof"}
      end
    end

    defp authed("mobile/agent.list", _p, _device_id, o) do
      {:ok,
       %{
         "agents" =>
           for {id, {_mod, opts}} <- o.agents do
             %{"id" => id, "description" => Keyword.get(opts, :description, "")}
           end
       }}
    end

    defp authed("mobile/agent.send", %{"agent" => id, "message" => %{} = msg} = p, device_id, o)
         when is_binary(id) do
      ctx = %{
        device_id: device_id,
        context_id: p["contextId"],
        history: if(is_list(p["history"]), do: Enum.take(p["history"], -20), else: [])
      }

      with {:ok, {mod, opts}} <- Map.fetch(o.agents, id),
           text when text != "" <- Uapg.Mobile.Agent.text(msg) do
        if p["stream"] == true and o.conn_accepts_sse do
          {:stream, &stream_agent(&1, &2, mod, msg, ctx, opts, p["contextId"])}
        else
          case mod.send_message(msg, ctx, opts) do
            {:ok, reply} -> {:ok, %{"message" => reply, "contextId" => p["contextId"]}}
            {:error, _} -> {:error, @agent_failed, "Agent failed"}
          end
        end
      else
        :error -> {:error, @invalid_params, "Unknown agent"}
        "" -> {:error, @invalid_params, "message needs a text part"}
        {:error, _} -> {:error, @agent_failed, "Agent failed"}
      end
    end

    defp authed("mobile/bye", _p, device_id, o) do
      :ok = Hub.bye(o.hub, device_id)
      {:ok, %{}}
    end

    defp authed(m, _p, _device_id, _o)
         when m in ["mobile/announce", "mobile/update", "mobile/agent.send", "mobile/key.rotate"],
         do: {:error, @invalid_params, "Invalid params"}

    defp authed(_m, _p, _device_id, _o), do: {:error, -32601, "Method not found"}

    # Reasons on the wire are short strings: `not_attested`,
    # `bad_signature`, `missing: app` (spec §6.2). A signature failure is
    # reported by its cause (`bad_signature`, `expired`, ...).
    defp reason({:bad_signature, why}) when is_atom(why), do: Atom.to_string(why)
    defp reason(r) when is_atom(r), do: Atom.to_string(r)
    defp reason({k, v}) when is_atom(k), do: "#{k}: #{reason_value(v)}"
    defp reason(r), do: inspect(r)

    defp reason_value(v) when is_binary(v) or is_atom(v) or is_number(v), do: to_string(v)
    defp reason_value(v), do: inspect(v)

    defp announced(r) do
      result = %{
        "accepted" =>
          for(
            a <- r.accepted,
            do: %{
              "appRef" => a.app_ref,
              "trust" => a.trust,
              "functions" => a.functions,
              "signedBy" => a.signed_by,
              "attested" => a.attested
            }
          ),
        "rejected" =>
          for(
            x <- r.rejected,
            do: %{"appRef" => x.app_ref, "reasons" => Enum.map(x.reasons, &reason/1)}
          )
      }

      if r.accepted == [] and r.rejected != [],
        do: {:error, @card_rejected, "No card accepted", result},
        else: {:ok, result}
    end

    # Bearer token, plus a proof signed with the device key when the device
    # registered one at pairing (draft 0.2 §8.2). The proof's htu is the URL
    # the device called: `:public_url` when behind a proxy, else this request's.
    defp authenticate(conn, body, o) do
      with ["Bearer " <> token] <- get_req_header(conn, "authorization"),
           token = String.trim(token),
           {:ok, id, jwk} <- Hub.authenticate(o.hub, token),
           :ok <- check_proof(conn, jwk, id, token, body, o) do
        {:ok, id}
      else
        {:error, :proof, why} -> {:error, @unauthorized, "Invalid proof: #{inspect(why)}"}
        _ -> {:error, @unauthorized, "Unauthorized"}
      end
    end

    defp check_proof(_conn, nil, _id, _token, _body, _o), do: :ok

    defp check_proof(conn, jwk, id, token, body, o) do
      req = %{method: "POST", url: o.public_url || proof_url(conn), token: token, body: body}

      with [proof] <- get_req_header(conn, "dpop"),
           {:ok, jti} <- Proof.verify_request(proof, jwk, req),
           :ok <- Hub.use_jti(o.hub, id, jti) do
        :ok
      else
        [] -> {:error, :proof, :missing}
        {:error, why} -> {:error, :proof, why}
        _ -> {:error, :proof, :malformed}
      end
    end

    defp proof_url(conn) do
      default = if conn.scheme == :https, do: 443, else: 80
      port = if conn.port == default, do: "", else: ":#{conn.port}"
      "#{conn.scheme}://#{conn.host}#{port}#{conn.request_path}"
    end

    defp clamp(n, lo, hi) when is_integer(n), do: n |> max(lo) |> min(hi)
    defp clamp(_, lo, _hi), do: lo

    defp reply(conn, id, {:stream, fun}), do: fun.(conn, id)

    defp reply(conn, id, result) do
      body =
        case result do
          {:ok, r} ->
            %{"jsonrpc" => "2.0", "id" => id, "result" => r}

          {:error, code, msg} ->
            %{"jsonrpc" => "2.0", "id" => id, "error" => %{"code" => code, "message" => msg}}

          {:error, code, msg, data} ->
            %{
              "jsonrpc" => "2.0",
              "id" => id,
              "error" => %{"code" => code, "message" => msg, "data" => data}
            }
        end

      conn
      |> put_resp_content_type("application/json")
      |> send_resp(200, JSON.encode!(body))
      |> halt()
    end
  end
end
