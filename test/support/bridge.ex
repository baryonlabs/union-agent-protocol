defmodule Uapg.Test.Bridge do
  @moduledoc """
  A stand-in for the bridge inside a mobile app: speaks the Mobile Extension
  JSON-RPC over real HTTP, as the Flutter example does.
  """
  alias Uapg.HTTP

  def rpc(url, method, params, token \\ nil) do
    auth = if token, do: [{"authorization", "Bearer " <> token}], else: []
    body = JSON.encode!(%{"jsonrpc" => "2.0", "id" => 1, "method" => method, "params" => params})

    case HTTP.post(url, [{"content-type", "application/json"} | auth], body, timeout: 30_000) do
      {:ok, 200, _h, resp} -> JSON.decode!(resp)
      other -> other
    end
  end

  @doc "Poll once and run every invocation with `handlers` (function id → fun(args))."
  def serve_once(url, token, handlers, wait_ms \\ 1_000) do
    %{"result" => %{"invocations" => invs}} =
      rpc(url, "mobile/poll", %{"waitMs" => wait_ms}, token)

    for %{"invocationId" => id, "function" => f, "arguments" => args} <- invs do
      update =
        case Map.fetch(handlers, f) do
          {:ok, fun} ->
            case fun.(args) do
              {:ok, result} ->
                %{"status" => "completed", "result" => result}

              {:declined, _} ->
                %{"status" => "rejected"}

              {:error, code} ->
                %{"status" => "failed", "error" => %{"code" => code, "message" => code}}
            end

          :error ->
            %{"status" => "failed", "error" => %{"code" => "not_found", "message" => f}}
        end

      rpc(url, "mobile/update", Map.put(update, "invocationId", id), token)
    end

    invs
  end
end
