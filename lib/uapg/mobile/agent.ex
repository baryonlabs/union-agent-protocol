defmodule Uapg.Mobile.Agent do
  @moduledoc """
  A gateway-side agent a phone can talk to (`mobile/agent.send`, Mobile
  Extension draft 0.2 §6.5).

  Messages use A2A's shape: `%{"role" => "user" | "agent", "parts" =>
  [%{"text" => ...} | ...]}`. `context` carries `:device_id`, `:context_id`
  (a conversation id the device chose, or nil) and `:history` (earlier
  messages of that conversation, oldest first, if the caller keeps them).

  Configure agents on the endpoint:

      plug Uapg.Mobile.Plug,
        hub: MyApp.MobileHub,
        agents: %{
          "llm-os" => {Uapg.Mobile.Agent.OpenAICompat,
                       base_url: "http://127.0.0.1:18080/v1", model: "default",
                       description: "llm-os on this machine"}
        }
  """

  @type message :: %{String.t() => term()}

  @callback send_message(message(), context :: map(), opts :: keyword()) ::
              {:ok, message()} | {:error, term()}

  @doc """
  Optional (draft 0.3 §6.5): like `send_message/3`, but call `emit` with each
  piece of reply text as it is produced, then return the whole reply.
  Endpoints fall back to `send_message/3` for agents without it.

  `emit` returns `:ok`, or `{:error, reason}` once the device has gone
  (it closed the stream); the agent should then stop work and return an
  error.
  """
  @callback stream_message(
              message(),
              context :: map(),
              opts :: keyword(),
              emit :: (String.t() -> :ok | {:error, term()})
            ) ::
              {:ok, message()} | {:error, term()}

  @optional_callbacks stream_message: 4

  @doc "The text of a message's text parts, joined with newlines."
  @spec text(message()) :: String.t()
  def text(%{"parts" => parts}) when is_list(parts) do
    parts
    |> Enum.flat_map(fn
      %{"text" => t} when is_binary(t) -> [t]
      _ -> []
    end)
    |> Enum.join("\n")
  end

  def text(_), do: ""

  @doc """
  Run `module`'s agent, streaming when it can: `emit` gets reply text pieces.
  An agent without `stream_message/4` emits its whole reply once.
  """
  @spec stream(module(), message(), map(), keyword(), (String.t() -> :ok | {:error, term()})) ::
          {:ok, message()} | {:error, term()}
  def stream(module, message, context, opts, emit) do
    Code.ensure_loaded(module)

    if function_exported?(module, :stream_message, 4) do
      module.stream_message(message, context, opts, emit)
    else
      with {:ok, reply} <- module.send_message(message, context, opts) do
        emit.(text(reply))
        {:ok, reply}
      end
    end
  end

  @doc "A message with one text part."
  @spec text_message(String.t(), String.t()) :: message()
  def text_message(text, role \\ "agent"), do: %{"role" => role, "parts" => [%{"text" => text}]}
end
