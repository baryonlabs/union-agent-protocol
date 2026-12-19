defmodule Uapg.Test.Stub do
  @moduledoc """
  A local HTTP server standing in for a remote agent site.

  Routes map `{method, path}` to `fn conn, body -> {status, headers, body} end`.
  Every request is counted, so tests can check what was (not) called.
  """
  import Plug.Conn

  def start(routes) do
    {:ok, agent} = Agent.start_link(fn -> %{routes: routes, hits: %{}, requests: []} end)

    {:ok, server} =
      Bandit.start_link(plug: {__MODULE__, agent}, ip: :loopback, port: 0, startup_log: false)

    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)
    %{url: "http://127.0.0.1:#{port}", agent: agent, server: server}
  end

  def hits(%{agent: a}, key), do: Agent.get(a, &Map.get(&1.hits, key, 0))
  def requests(%{agent: a}), do: Agent.get(a, &Enum.reverse(&1.requests))

  def json(status, map, headers \\ []),
    do: {status, [{"content-type", "application/json"} | headers], JSON.encode!(map)}

  def sse(messages) do
    body =
      Enum.map_join(messages, "", fn m ->
        ": keepalive\nevent: message\ndata: #{JSON.encode!(m)}\n\n"
      end)

    {200, [{"content-type", "text/event-stream"}], body}
  end

  def init(agent), do: agent

  def call(conn, agent) do
    {:ok, body, conn} = read_body(conn)
    key = {conn.method, conn.request_path}

    route =
      Agent.get_and_update(agent, fn s ->
        req = %{key: key, headers: Map.new(conn.req_headers), body: body}

        {Map.get(s.routes, key),
         %{s | hits: Map.update(s.hits, key, 1, &(&1 + 1)), requests: [req | s.requests]}}
      end)

    case route do
      nil ->
        send_resp(conn, 404, "")

      fun ->
        {status, headers, resp} = fun.(conn, body)
        conn |> merge_resp_headers(headers) |> send_resp(status, resp)
    end
  end
end
