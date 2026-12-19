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

  @doc "A message with one text part."
  @spec text_message(String.t(), String.t()) :: message()
  def text_message(text, role \\ "agent"), do: %{"role" => role, "parts" => [%{"text" => text}]}
end
