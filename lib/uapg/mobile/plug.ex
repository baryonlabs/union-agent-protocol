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
    `Uapg.Mobile.announce/4`), `:max_body` (default 300 KB).

    Only compiled when `:plug` is available; the rest of UAPG needs only OTP.
    """
    @behaviour Plug
    import Plug.Conn

    alias Uapg.Mobile.Hub

    # JSON-RPC error codes, spec/mobile/README.md §6.
    @unauthorized -32001
    @bad_code -32002
    @card_rejected -32003
    @unknown_invocation -32004
    @bad_transition -32005
    @invalid_params -32602

    @impl true
    def init(opts) do
      %{
        hub: Keyword.fetch!(opts, :hub),
        path: Keyword.get(opts, :path, "/uapg/mobile/rpc"),
        announce: Keyword.get(opts, :announce, []),
        max_body: Keyword.get(opts, :max_body, 300_000)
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
              reply(conn, req["id"], dispatch(m, params, conn, o))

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

    defp dispatch("mobile/pair", %{"code" => code} = p, _conn, o) when is_binary(code) do
      device = if is_map(p["device"]), do: p["device"], else: %{}

      case Hub.pair(o.hub, code, device) do
        {:ok, %{device_id: id, token: t}} ->
          {:ok, %{"deviceId" => id, "token" => t, "pollWaitMs" => 25_000}}

        {:error, :rate_limited} ->
          {:error, @bad_code, "Too many pairing attempts"}

        {:error, _} ->
          {:error, @bad_code, "Pairing code invalid, used or expired"}
      end
    end

    defp dispatch("mobile/pair", _p, _conn, _o), do: {:error, @invalid_params, "code required"}

    defp dispatch(method, params, conn, o) do
      with {:ok, device_id} <- authenticate(conn, o) do
        authed(method, params, device_id, o)
      end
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
        {:ok, task} -> {:ok, %{"state" => Atom.to_string(task.state)}}
        {:error, :unknown_invocation} -> {:error, @unknown_invocation, "Unknown invocation"}
        {:error, {:unknown_status, _}} -> {:error, @invalid_params, "Unknown status"}
        {:error, _} -> {:error, @bad_transition, "Invalid status transition"}
      end
    end

    defp authed("mobile/bye", _p, device_id, o) do
      :ok = Hub.bye(o.hub, device_id)
      {:ok, %{}}
    end

    defp authed(m, _p, _device_id, _o)
         when m in ["mobile/announce", "mobile/update"],
         do: {:error, @invalid_params, "Invalid params"}

    defp authed(_m, _p, _device_id, _o), do: {:error, -32601, "Method not found"}

    defp announced(r) do
      result = %{
        "accepted" =>
          for(
            a <- r.accepted,
            do: %{"appRef" => a.app_ref, "trust" => a.trust, "functions" => a.functions}
          ),
        "rejected" =>
          for(
            x <- r.rejected,
            do: %{"appRef" => x.app_ref, "reasons" => Enum.map(x.reasons, &inspect/1)}
          )
      }

      if r.accepted == [] and r.rejected != [],
        do: {:error, @card_rejected, "No card accepted", result},
        else: {:ok, result}
    end

    defp authenticate(conn, o) do
      with ["Bearer " <> token] <- get_req_header(conn, "authorization"),
           {:ok, id} <- Hub.authenticate(o.hub, String.trim(token)) do
        {:ok, id}
      else
        _ -> {:error, @unauthorized, "Unauthorized"}
      end
    end

    defp clamp(n, lo, hi) when is_integer(n), do: n |> max(lo) |> min(hi)
    defp clamp(_, lo, _hi), do: lo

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
