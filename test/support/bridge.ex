defmodule Uapg.Test.Bridge do
  @moduledoc """
  A stand-in for the bridge inside a mobile app: speaks the Mobile Extension
  JSON-RPC over real HTTP, as the Flutter example does.
  """
  alias Uapg.HTTP

  @doc """
  `token` is nil, a bearer token, or `{token, key}` for a key-bound device
  (`key` from `Uapg.Mobile.Proof.generate/1`): then a DPoP-style proof is sent.
  """
  def rpc(url, method, params, token \\ nil, extra_claims \\ %{}) do
    body = JSON.encode!(%{"jsonrpc" => "2.0", "id" => 1, "method" => method, "params" => params})

    auth =
      case token do
        nil ->
          []

        {t, key} ->
          [{"authorization", "Bearer " <> t}, {"dpop", proof(url, t, body, key, extra_claims)}]

        t ->
          [{"authorization", "Bearer " <> t}]
      end

    case HTTP.post(url, [{"content-type", "application/json"} | auth], body, timeout: 30_000) do
      {:ok, 200, _h, resp} -> JSON.decode!(resp)
      other -> other
    end
  end

  def proof(url, token, body, key, extra \\ %{}) do
    alias Uapg.Mobile.Proof

    claims =
      Map.merge(
        %{
          "jti" => Base.url_encode64(:crypto.strong_rand_bytes(12), padding: false),
          "htm" => "POST",
          "htu" => url,
          "iat" => System.system_time(:second),
          "ath" => Proof.digest(token),
          "bh" => Proof.digest(body)
        },
        extra
      )

    Proof.sign(%{"typ" => "dpop+jwt"}, claims, key)
  end

  def receipt(invocation, decision, key) do
    Uapg.Mobile.Proof.sign(
      %{"typ" => "uapg-receipt+jwt"},
      %{
        "invocationId" => invocation["invocationId"],
        "argumentsHash" => invocation["argumentsHash"],
        "decision" => decision,
        "iat" => System.system_time(:second)
      },
      key
    )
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
