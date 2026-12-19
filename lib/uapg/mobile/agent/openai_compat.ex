defmodule Uapg.Mobile.Agent.OpenAICompat do
  @moduledoc """
  A `Uapg.Mobile.Agent` backed by any OpenAI-compatible chat API, such as
  llm-os (`POST /v1/chat/completions`, hongsw/llm-os README "API").

  Options:

    * `:base_url` (required) - up to and including `/v1`
    * `:model` (default `"default"`)
    * `:system` - a system prompt
    * `:api_key_env` - name of an environment variable holding a bearer
      key. The key itself is never put in configuration or logs.
    * `:timeout` (default 60 s)

  Non-streaming: the reply comes back whole, which is what a phone's
  JSON-RPC call waits for. Tool calls are not offered here; phone
  functions reach llm-os the other way, as capabilities of the hub.
  """
  @behaviour Uapg.Mobile.Agent

  alias Uapg.HTTP
  alias Uapg.Mobile.Agent

  @impl true
  def send_message(message, context, opts) do
    base = Keyword.fetch!(opts, :base_url) |> String.trim_trailing("/")

    messages =
      List.wrap(if s = opts[:system], do: %{"role" => "system", "content" => s}) ++
        Enum.map(Map.get(context, :history, []) ++ [message], &to_openai/1)

    body = %{"model" => Keyword.get(opts, :model, "default"), "messages" => messages}

    headers =
      [{"content-type", "application/json"}] ++
        case opts[:api_key_env] && System.get_env(opts[:api_key_env]) do
          key when is_binary(key) and key != "" -> [{"authorization", "Bearer " <> key}]
          _ -> []
        end

    case HTTP.post(base <> "/chat/completions", headers, JSON.encode!(body),
           timeout: Keyword.get(opts, :timeout, 60_000)
         ) do
      {:ok, 200, _h, resp} ->
        case JSON.decode(resp) do
          {:ok, %{"choices" => [%{"message" => %{"content" => text}} | _]}}
          when is_binary(text) ->
            {:ok, Agent.text_message(text)}

          _ ->
            {:error, :bad_response}
        end

      {:ok, status, _, _} ->
        {:error, {:http_status, status}}

      {:error, _} = e ->
        e
    end
  end

  defp to_openai(%{"role" => "agent"} = m),
    do: %{"role" => "assistant", "content" => Agent.text(m)}

  defp to_openai(m), do: %{"role" => "user", "content" => Agent.text(m)}
end
