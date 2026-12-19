defmodule Uapg.HTTP do
  @moduledoc false
  # Thin wrapper over :httpc so the runtime needs nothing beyond OTP.
  # Redirects are not followed: discovery documents speak for the host that
  # serves them, and following redirects to other hosts is a policy decision
  # (Poppy 1.0 section 3 restricts it) that belongs above this layer.

  @type response :: {:ok, non_neg_integer(), %{String.t() => String.t()}, binary()}

  @spec get(String.t(), [{String.t(), String.t()}], keyword()) :: response | {:error, term()}
  def get(url, headers, opts), do: request(:get, url, headers, nil, opts)

  @spec post(String.t(), [{String.t(), String.t()}], binary(), keyword()) ::
          response | {:error, term()}
  def post(url, headers, body, opts), do: request(:post, url, headers, body, opts)

  defp request(method, url, headers, body, opts) do
    timeout = Keyword.get(opts, :timeout, 5_000)
    {ctype, headers} = pop_content_type(headers)
    hdrs = for {k, v} <- headers, do: {String.to_charlist(k), String.to_charlist(v)}

    req =
      case method do
        :get -> {String.to_charlist(url), hdrs}
        :post -> {String.to_charlist(url), hdrs, String.to_charlist(ctype), body}
      end

    http_opts = [timeout: timeout, connect_timeout: timeout, autoredirect: false] ++ ssl_opts(url)

    case :httpc.request(method, req, http_opts, body_format: :binary) do
      {:ok, {{_, status, _}, resp_headers, resp_body}} ->
        {:ok, status, normalize(resp_headers), resp_body}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc false
  # POST and fold the response body as it arrives (for server-sent events):
  # `fun.(chunk, acc)` returns the next acc. Returns `{:ok, status, acc}`
  # when the body has ended, or `{:error, reason}`. `:timeout` bounds the
  # whole exchange.
  @spec stream_post(String.t(), [{String.t(), String.t()}], binary(), keyword(), acc, (binary(),
                                                                                       acc ->
                                                                                         acc)) ::
          {:ok, non_neg_integer(), acc} | {:error, term()}
        when acc: term()
  def stream_post(url, headers, body, opts, acc, fun) do
    timeout = Keyword.get(opts, :timeout, 60_000)
    {ctype, headers} = pop_content_type(headers)
    hdrs = for {k, v} <- headers, do: {String.to_charlist(k), String.to_charlist(v)}
    req = {String.to_charlist(url), hdrs, String.to_charlist(ctype), body}
    http_opts = [timeout: timeout, connect_timeout: timeout, autoredirect: false] ++ ssl_opts(url)
    deadline = System.monotonic_time(:millisecond) + timeout

    case :httpc.request(:post, req, http_opts, sync: false, stream: :self, body_format: :binary) do
      {:ok, ref} -> stream_loop(ref, deadline, acc, fun)
      {:error, _} = e -> e
    end
  end

  defp stream_loop(ref, deadline, acc, fun) do
    left = max(deadline - System.monotonic_time(:millisecond), 0)

    receive do
      {:http, {^ref, :stream_start, _headers}} ->
        stream_loop(ref, deadline, acc, fun)

      {:http, {^ref, :stream, chunk}} ->
        stream_loop(ref, deadline, fun.(chunk, acc), fun)

      {:http, {^ref, :stream_end, _headers}} ->
        {:ok, 200, acc}

      # Not a 2xx: httpc delivers the whole response at once.
      {:http, {^ref, {{_, status, _}, _headers, _body}}} ->
        {:ok, status, acc}

      {:http, {^ref, {:error, reason}}} ->
        {:error, reason}
    after
      left ->
        :httpc.cancel_request(ref)
        {:error, :timeout}
    end
  end

  defp pop_content_type(headers) do
    case List.keytake(headers, "content-type", 0) do
      {{_, v}, rest} -> {v, rest}
      nil -> {"application/json", headers}
    end
  end

  defp ssl_opts("https://" <> _) do
    [
      ssl: [
        verify: :verify_peer,
        cacerts: :public_key.cacerts_get(),
        customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
      ]
    ]
  end

  defp ssl_opts(_), do: []

  defp normalize(headers) do
    Map.new(headers, fn {k, v} -> {k |> to_string() |> String.downcase(), to_string(v)} end)
  end
end
