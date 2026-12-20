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

  `send_message/3` waits for the whole reply; `stream_message/4` asks for
  `"stream": true` and passes each `choices[0].delta.content` on as it
  arrives (OpenAI-style server-sent events, ending with `data: [DONE]`).
  Tool calls are not offered here; phone functions reach llm-os the other
  way, as capabilities of the hub.
  """
  @behaviour Uapg.Mobile.Agent

  alias Uapg.HTTP
  alias Uapg.Mobile.Agent

  @impl true
  def send_message(message, context, opts) do
    {url, headers, body} = request(message, context, opts, false)

    case HTTP.post(url, headers, JSON.encode!(body), timeout: Keyword.get(opts, :timeout, 60_000)) do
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

  @impl true
  def stream_message(message, context, opts, emit) do
    {url, headers, body} = request(message, context, opts, true)
    headers = headers ++ [{"accept", "text/event-stream"}]

    # acc: {line buffer, reply pieces (reversed), finished?}. Stops reading
    # when `emit` reports that the device has gone.
    fold = fn chunk, {buf, pieces, done} ->
      {lines, rest} = split_lines(buf <> chunk)

      case Enum.reduce_while(lines, {:cont, pieces, done}, &sse_line(&1, &2, emit)) do
        {:cont, pieces, done} -> {rest, pieces, done}
        {:halt, pieces, done} -> {:halt, {rest, pieces, done}}
      end
    end

    case HTTP.stream_post(
           url,
           headers,
           JSON.encode!(body),
           [timeout: Keyword.get(opts, :timeout, 60_000)],
           {"", [], false},
           fold
         ) do
      {:ok, 200, {_buf, pieces, true}} ->
        {:ok, Agent.text_message(IO.iodata_to_binary(Enum.reverse(pieces)))}

      # The server closed the stream without `[DONE]` or a finish reason:
      # the reply may be cut off.
      {:ok, 200, _} ->
        {:error, :incomplete_stream}

      {:halted, _} ->
        {:error, :device_gone}

      {:ok, status, _} ->
        {:error, {:http_status, status}}

      {:error, _} = e ->
        e
    end
  end

  defp split_lines(buf) do
    parts = String.split(buf, "\n")
    {Enum.drop(parts, -1), List.last(parts)}
  end

  # One SSE line of an OpenAI-style stream: `data: {...chunk...}` or
  # `data: [DONE]`. A chunk with a `finish_reason` also ends the reply.
  defp sse_line("data:" <> data, {:cont, pieces, done}, emit) do
    case String.trim(data) do
      "[DONE]" ->
        {:cont, {:cont, pieces, true}}

      json ->
        case JSON.decode(json) do
          {:ok, %{"choices" => [choice | _]}} when is_map(choice) ->
            done = done or is_binary(choice["finish_reason"])

            case choice do
              %{"delta" => %{"content" => t}} when is_binary(t) and t != "" ->
                case emit.(t) do
                  {:error, _} -> {:halt, {:halt, [t | pieces], done}}
                  _ -> {:cont, {:cont, [t | pieces], done}}
                end

              _ ->
                {:cont, {:cont, pieces, done}}
            end

          _ ->
            {:cont, {:cont, pieces, done}}
        end
    end
  end

  defp sse_line(_line, acc, _emit), do: {:cont, acc}

  defp request(message, context, opts, stream?) do
    base = Keyword.fetch!(opts, :base_url) |> String.trim_trailing("/")

    messages =
      List.wrap(if s = opts[:system], do: %{"role" => "system", "content" => s}) ++
        Enum.map(Map.get(context, :history, []) ++ [message], &to_openai/1)

    body = %{"model" => Keyword.get(opts, :model, "default"), "messages" => messages}
    body = if stream?, do: Map.put(body, "stream", true), else: body

    headers =
      [{"content-type", "application/json"}] ++
        case opts[:api_key_env] && System.get_env(opts[:api_key_env]) do
          key when is_binary(key) and key != "" -> [{"authorization", "Bearer " <> key}]
          _ -> []
        end

    {base <> "/chat/completions", headers, body}
  end

  defp to_openai(%{"role" => "agent"} = m),
    do: %{"role" => "assistant", "content" => Agent.text(m)}

  defp to_openai(m), do: %{"role" => "user", "content" => Agent.text(m)}
end
