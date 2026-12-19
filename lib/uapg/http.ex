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
