defmodule Uapg.Mobile.AgentTest do
  use ExUnit.Case, async: true
  alias Uapg.Mobile.Agent
  alias Uapg.Test.Stub

  test "OpenAICompat sends the key from the named environment variable, never from config" do
    var = "UAPG_TEST_KEY_#{System.unique_integer([:positive])}"
    System.put_env(var, "sk-test")
    on_exit(fn -> System.delete_env(var) end)

    stub =
      Stub.start(%{
        {"POST", "/v1/chat/completions"} => fn conn, _ ->
          [auth] = Plug.Conn.get_req_header(conn, "authorization")
          Stub.json(200, %{"choices" => [%{"message" => %{"content" => auth}}]})
        end
      })

    assert {:ok, %{"parts" => [%{"text" => "Bearer sk-test"}]}} =
             Agent.OpenAICompat.send_message(Agent.text_message("hi", "user"), %{},
               base_url: stub.url <> "/v1/",
               api_key_env: var
             )

    bad =
      Stub.start(%{
        {"POST", "/v1/chat/completions"} => fn _, _ -> Stub.json(200, %{"nope" => 1}) end
      })

    assert {:error, :bad_response} =
             Agent.OpenAICompat.send_message(Agent.text_message("hi"), %{},
               base_url: bad.url <> "/v1"
             )
  end

  test "text/1 joins text parts only" do
    assert Agent.text(%{"parts" => [%{"text" => "a"}, %{"data" => 1}, %{"text" => "b"}]}) ==
             "a\nb"

    assert Agent.text(%{}) == ""
  end
end
