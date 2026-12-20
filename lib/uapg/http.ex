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
  # `fun.(chunk, acc)` returns the next acc, or `{:halt, acc}` to stop
  # reading (the connection is closed). Returns `{:ok, status, acc}` when
  # the body has ended (for a non-2xx status without reading the body),
  # `{:halted, acc}`, or `{:error, reason}`. `:timeout` bounds the whole
  # exchange.
  #
  # Not :httpc: in stream mode, a chunk that arrives in the same read as the
  # response headers is held until the next chunk arrives, and is lost if the
  # connection drops first (bench/httpc_chunk_lag.escript). So the first
  # reply text from a chunked server (vLLM, llm-os) would arrive late. This
  # speaks HTTP/1.1 over :gen_tcp / :ssl, one request per connection, and
  # hands on each chunk as it is complete.
  @spec stream_post(String.t(), [{String.t(), String.t()}], binary(), keyword(), acc, (binary(),
                                                                                       acc ->
                                                                                         acc
                                                                                         | {:halt,
                                                                                            acc})) ::
          {:ok, non_neg_integer(), acc} | {:halted, acc} | {:error, term()}
        when acc: term()
  def stream_post(url, headers, body, opts, acc, fun) do
    deadline = System.monotonic_time(:millisecond) + Keyword.get(opts, :timeout, 60_000)
    uri = URI.parse(url)
    {ctype, headers} = pop_content_type(headers)

    with {:ok, mod, sock} <- connect(uri, deadline) do
      try do
        path = (uri.path || "/") <> if(uri.query, do: "?" <> uri.query, else: "")
        port = if uri.port in [80, 443], do: "", else: ":#{uri.port}"

        head = [
          "POST #{path} HTTP/1.1\r\n",
          "host: #{uri.host}#{port}\r\n",
          "content-type: #{ctype}\r\n",
          "content-length: #{byte_size(body)}\r\n",
          "connection: close\r\n",
          for({k, v} <- headers, do: [k, ": ", v, "\r\n"]),
          "\r\n"
        ]

        with :ok <- mod.send(sock, [head, body]),
             {:ok, status, resp_headers, rest} <- read_head(mod, sock, "", deadline) do
          if status in 200..299 do
            case read_body(mod, sock, framing(resp_headers), rest, deadline, acc, fun) do
              {:ok, acc} -> {:ok, status, acc}
              other -> other
            end
          else
            {:ok, status, acc}
          end
        end
      after
        mod.close(sock)
      end
    end
  end

  defp connect(%URI{scheme: scheme, host: host, port: port}, deadline)
       when scheme in ["http", "https"] and is_binary(host) do
    opts = [:binary, active: false, packet: :raw]

    {mod, opts} =
      if scheme == "https",
        do: {:ssl, opts ++ Keyword.fetch!(ssl_opts("https://"), :ssl)},
        else: {:gen_tcp, opts}

    case mod.connect(String.to_charlist(host), port, opts, left(deadline)) do
      {:ok, sock} -> {:ok, mod, sock}
      {:error, _} = e -> e
    end
  end

  defp connect(_uri, _deadline), do: {:error, :unsupported_url}

  defp left(deadline), do: max(deadline - System.monotonic_time(:millisecond), 0)

  defp recv(mod, sock, deadline) do
    case mod.recv(sock, 0, left(deadline)) do
      {:ok, data} -> {:ok, data}
      {:error, :closed} -> :closed
      {:error, _} = e -> e
    end
  end

  # Status line and headers; returns what was read past them.
  defp read_head(mod, sock, buf, deadline) do
    case String.split(buf, "\r\n\r\n", parts: 2) do
      [head, rest] ->
        [status_line | lines] = String.split(head, "\r\n")

        with ["HTTP/1." <> _, code | _] <- String.split(status_line, " ", parts: 3),
             {status, ""} <- Integer.parse(code) do
          hdrs =
            for line <- lines, [k, v] = String.split(line, ":", parts: 2), into: %{} do
              {String.downcase(String.trim(k)), String.trim(v)}
            end

          {:ok, status, hdrs, rest}
        else
          _ -> {:error, :bad_response}
        end

      [_] when byte_size(buf) > 65_536 ->
        {:error, :bad_response}

      [_] ->
        case recv(mod, sock, deadline) do
          {:ok, data} -> read_head(mod, sock, buf <> data, deadline)
          :closed -> {:error, :closed}
          e -> e
        end
    end
  end

  defp framing(h) do
    cond do
      String.contains?(String.downcase(h["transfer-encoding"] || ""), "chunked") -> :chunked
      n = h["content-length"] -> {:length, String.to_integer(n)}
      true -> :close
    end
  rescue
    ArgumentError -> :close
  end

  defp read_body(mod, sock, :chunked, buf, deadline, acc, fun),
    do: chunked(mod, sock, buf, deadline, acc, fun)

  defp read_body(_mod, _sock, {:length, 0}, _buf, _deadline, acc, _fun), do: {:ok, acc}

  defp read_body(mod, sock, {:length, n}, buf, deadline, acc, fun) when buf != "" do
    take = binary_part(buf, 0, min(n, byte_size(buf)))

    case fun.(take, acc) do
      {:halt, acc} -> {:halted, acc}
      acc -> read_body(mod, sock, {:length, n - byte_size(take)}, "", deadline, acc, fun)
    end
  end

  defp read_body(mod, sock, framing, "", deadline, acc, fun) do
    case recv(mod, sock, deadline) do
      {:ok, data} when framing == :close ->
        case fun.(data, acc) do
          {:halt, acc} -> {:halted, acc}
          acc -> read_body(mod, sock, :close, "", deadline, acc, fun)
        end

      {:ok, data} ->
        read_body(mod, sock, framing, data, deadline, acc, fun)

      :closed when framing == :close ->
        {:ok, acc}

      :closed ->
        {:error, :closed}

      e ->
        e
    end
  end

  defp read_body(mod, sock, :close, buf, deadline, acc, fun) do
    case fun.(buf, acc) do
      {:halt, acc} -> {:halted, acc}
      acc -> read_body(mod, sock, :close, "", deadline, acc, fun)
    end
  end

  # Chunked transfer coding (RFC 9112 §7.1): `size[;ext] CRLF data CRLF`,
  # ending with a zero-size chunk (trailers are ignored).
  defp chunked(mod, sock, buf, deadline, acc, fun) do
    with [line, rest] <- String.split(buf, "\r\n", parts: 2),
         {size, _ext} <- Integer.parse(line |> String.split(";") |> hd() |> String.trim(), 16) do
      cond do
        size == 0 ->
          {:ok, acc}

        byte_size(rest) >= size + 2 ->
          <<data::binary-size(size), "\r\n", rest::binary>> = rest

          case fun.(data, acc) do
            {:halt, acc} -> {:halted, acc}
            acc -> chunked(mod, sock, rest, deadline, acc, fun)
          end

        true ->
          more(mod, sock, buf, deadline, acc, fun)
      end
    else
      [_] when byte_size(buf) < 1024 -> more(mod, sock, buf, deadline, acc, fun)
      _ -> {:error, :bad_chunk}
    end
  end

  defp more(mod, sock, buf, deadline, acc, fun) do
    case recv(mod, sock, deadline) do
      {:ok, data} -> chunked(mod, sock, buf <> data, deadline, acc, fun)
      :closed -> {:error, :closed}
      e -> e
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
