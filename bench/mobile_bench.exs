# Benchmark client (bench/README.md). Talks to a running bench gateway
# (bench/server.exs) over HTTP, as phones would, and prints a Markdown table.
#
#   mix run bench/mobile_bench.exs --url http://127.0.0.1:4070 \
#     [--label NAME] [--out results.json] [--scale 1.0] \
#     [--sessions 0,100,250,500,1000] [--upstream]
#   mix run bench/mobile_bench.exs --report results.json   # table only
#
# Every number is measured here, from the client: each round trip includes
# the client's own signing (a DPoP proof, ~0.1 ms, measured separately as
# proof_sign) and the HTTP client. Requests are sequential unless noted.

System.put_env("UAPG_BENCH_CLIENT", "1")
Code.require_file("server.exs", __DIR__)

defmodule UapgBench.Client do
  alias Uapg.HTTP
  alias Uapg.Mobile.Proof
  alias UapgBench.Stats

  def run(opts) do
    base = String.trim_trailing(opts[:url], "/")
    rpc = base <> "/uapg/mobile/rpc"
    scale = opts[:scale] || 1.0
    n = fn k -> max(5, round(k * scale)) end
    results = %{"label" => opts[:label] || base, "url" => base, "client" => system()}

    step("micro (in the gateway)")
    {:ok, 200, _, micro} = post_json(base <> "/bench/micro", %{"n" => n.(2000)})
    results = Map.put(results, "micro", JSON.decode!(micro))

    step("pairing round trip")
    pairs = pair_many(base, rpc, n.(200))
    results = put_in(results, ["pair_ms"], Stats.summary(Enum.map(pairs, & &1.ms)))
    dev = hd(pairs)

    step("agent.send round trip")
    msg = %{"agent" => "bench", "message" => text("hi")}

    send_ms =
      for _ <- 1..n.(300) do
        ms(fn -> %{"result" => _} = call(rpc, dev, "mobile/agent.send", msg) end)
      end

    results = Map.put(results, "agent_send_ms", Stats.summary(send_ms))

    step("agent.send streamed (100 pieces x 16 B)")
    streams = for _ <- 1..n.(100), do: stream(rpc, dev, "bench")
    results = Map.put(results, "stream_bench", stream_summary(streams))

    results =
      if opts[:upstream] do
        step("agent.send streamed through OpenAICompat (upstream)")
        ups = for _ <- 1..n.(50), do: stream(rpc, dev, "upstream")
        Map.put(results, "stream_upstream", stream_summary(ups))
      else
        results
      end

    step("key rotation round trip")

    {rot_ms, dev} =
      Enum.map_reduce(1..n.(200), dev, fn _, d ->
        new = Proof.generate(:ed25519)
        {t, d} = :timer.tc(fn -> rotate(rpc, d, new) end)
        {t / 1000, d}
      end)

    results = Map.put(results, "rotate_ms", Stats.summary(rot_ms))

    step("announce a signed card (signature + did.json + assetlinks over HTTP)")
    {:ok, 200, _, card} = HTTP.get(base <> "/bench/card", [], timeout: 5_000)
    card = JSON.decode!(card)

    ann_ms =
      for _ <- 1..n.(100) do
        ms(fn ->
          %{"result" => %{"accepted" => [%{"signedBy" => "did:web:notes.example"}]}} =
            call(rpc, dev, "mobile/announce", %{"cards" => [card]})
        end)
      end

    results = Map.put(results, "announce_signed_ms", Stats.summary(ann_ms))

    step("memory with N devices each holding a long poll")
    sessions = opts[:sessions] |> String.split(",") |> Enum.map(&String.to_integer/1)
    results = Map.put(results, "sessions", sessions(base, rpc, sessions))

    results
  end

  defp step(s), do: IO.puts(:stderr, "-- " <> s)

  defp system do
    %{
      "otp" => System.otp_release(),
      "elixir" => System.version(),
      "os" => :os.type() |> Tuple.to_list() |> Enum.join("/"),
      "schedulers" => System.schedulers_online()
    }
  end

  defp ms(fun), do: elem(:timer.tc(fun), 0) / 1000

  defp text(t), do: %{"role" => "user", "parts" => [%{"text" => t}]}

  defp post_json(url, m),
    do: HTTP.post(url, [{"content-type", "application/json"}], JSON.encode!(m), timeout: 600_000)

  defp codes(base, k) do
    {:ok, 200, _, b} = post_json(base <> "/bench/codes", %{"n" => k})
    JSON.decode!(b)["codes"]
  end

  def pair_many(base, rpc, k) do
    for code <- codes(base, k) do
      key = Proof.generate(:ed25519)
      {_, jwk} = Proof.jwk_of(key)
      body = %{"code" => code, "publicKey" => jwk, "device" => %{"name" => "bench"}}

      {t, {:ok, 200, _, resp}} =
        :timer.tc(fn ->
          HTTP.post(rpc, [{"content-type", "application/json"}], rpc_body("mobile/pair", body),
            timeout: 30_000
          )
        end)

      %{"result" => %{"deviceId" => id, "token" => token}} = JSON.decode!(resp)
      %{id: id, token: token, key: key, ms: t / 1000}
    end
  end

  defp rpc_body(method, params),
    do: JSON.encode!(%{"jsonrpc" => "2.0", "id" => 1, "method" => method, "params" => params})

  def proof(url, token, body, key) do
    Proof.sign(
      %{"typ" => "dpop+jwt"},
      %{
        "jti" => Base.url_encode64(:crypto.strong_rand_bytes(12), padding: false),
        "htm" => "POST",
        "htu" => url,
        "iat" => System.system_time(:second),
        "ath" => Proof.digest(token),
        "bh" => Proof.digest(body)
      },
      key
    )
  end

  defp headers(url, dev, body, extra \\ []) do
    [
      {"content-type", "application/json"},
      {"authorization", "Bearer " <> dev.token},
      {"dpop", proof(url, dev.token, body, dev.key)}
      | extra
    ]
  end

  def call(rpc, dev, method, params) do
    body = rpc_body(method, params)
    {:ok, 200, _, resp} = HTTP.post(rpc, headers(rpc, dev, body), body, timeout: 30_000)
    JSON.decode!(resp)
  end

  # Time to the first delta and to the end of the stream; bytes of reply text.
  defp stream(rpc, dev, agent) do
    body =
      rpc_body("mobile/agent.send", %{"agent" => agent, "stream" => true, "message" => text("hi")})

    t0 = System.monotonic_time(:microsecond)

    fold = fn chunk, {first, bytes, pieces} ->
      now = System.monotonic_time(:microsecond)
      deltas = length(String.split(chunk, "mobile/agent.delta")) - 1
      texts = Regex.scan(~r/"text":"([^"]*)"/, chunk) |> Enum.map(fn [_, t] -> byte_size(t) end)
      first = if first == nil and deltas > 0, do: now - t0, else: first
      {first, bytes + Enum.sum(texts), pieces + deltas}
    end

    {:ok, 200, {first, bytes, pieces}} =
      HTTP.stream_post(
        rpc,
        headers(rpc, dev, body, [{"accept", "text/event-stream"}]),
        body,
        [timeout: 60_000],
        {nil, 0, 0},
        fold
      )

    total = System.monotonic_time(:microsecond) - t0
    %{first_ms: first / 1000, total_ms: total / 1000, bytes: bytes, pieces: pieces}
  end

  defp stream_summary(s) do
    %{
      "first_delta_ms" => Stats.summary(Enum.map(s, & &1.first_ms)),
      "total_ms" => Stats.summary(Enum.map(s, & &1.total_ms)),
      "pieces" => Stats.summary(Enum.map(s, & &1.pieces)),
      # Reply text after the first delta, per second of streaming.
      "pieces_per_s" =>
        Stats.summary(
          Enum.map(s, fn x ->
            Float.round((x.pieces - 1) / max((x.total_ms - x.first_ms) / 1000, 1.0e-6), 0)
          end)
        )
    }
  end

  defp rotate(rpc, dev, new) do
    {_, new_jwk} = Proof.jwk_of(new)
    {_, old_jwk} = Proof.jwk_of(dev.key)

    kp =
      Proof.sign(
        %{"typ" => "uapg-key-rotate+jwt", "jwk" => new_jwk},
        %{
          "deviceId" => dev.id,
          "jkt" => Proof.thumbprint(old_jwk),
          "iat" => System.system_time(:second)
        },
        new
      )

    %{"result" => %{"token" => t}} =
      call(rpc, dev, "mobile/key.rotate", %{"publicKey" => new_jwk, "keyProof" => kp})

    %{dev | token: t, key: new}
  end

  # For each N (ascending), pair devices up to N, have each hold one long
  # poll on its own connection, then read the gateway's memory. Polls are
  # released (sockets closed) before the next N.
  defp sessions(base, rpc, ns) do
    uri = URI.parse(rpc)

    Enum.reduce_while(ns, {[], []}, fn k, {rows, devs} ->
      try do
        devs =
          devs ++ if(k > length(devs), do: pair_many(base, rpc, k - length(devs)), else: [])

        {:ok, 200, _, before} = HTTP.get(base <> "/bench/stats", [], timeout: 30_000)
        {t, socks} = :timer.tc(fn -> Enum.map(Enum.take(devs, k), &open_poll(uri, rpc, &1)) end)
        Process.sleep(1_000)
        held = HTTP.get(base <> "/bench/stats", [], timeout: 30_000)
        Enum.each(socks, &:gen_tcp.close/1)
        {:ok, 200, _, held} = held
        Process.sleep(500)
        held = JSON.decode!(held)
        IO.puts(:stderr, "   #{k}: #{inspect(held)}")

        row = %{
          "sessions" => k,
          "open_ms" => round(t / 1000),
          "idle" => JSON.decode!(before),
          "held" => held
        }

        {:cont, {rows ++ [row], devs}}
      rescue
        e ->
          # The gateway stopped answering: record it and stop the sweep.
          IO.puts(:stderr, "   #{k}: failed: #{Exception.message(e)}")
          {:halt, {rows ++ [%{"sessions" => k, "error" => Exception.message(e)}], devs}}
      end
    end)
    |> elem(0)
  end

  defp open_poll(uri, rpc, dev) do
    body = rpc_body("mobile/poll", %{"waitMs" => 25_000})
    {:ok, s} = :gen_tcp.connect(String.to_charlist(uri.host), uri.port, [:binary, active: false])

    :ok =
      :gen_tcp.send(s, [
        "POST #{uri.path} HTTP/1.1\r\nhost: #{uri.host}:#{uri.port}\r\n",
        for({k, v} <- headers(rpc, dev, body), do: [k, ": ", v, "\r\n"]),
        "content-length: #{byte_size(body)}\r\n\r\n",
        body
      ])

    s
  end

  # --- report -----------------------------------------------------------

  def markdown(r) do
    m = r["micro"]

    row = fn name, s, unit ->
      "| #{name} | #{s["n"]} | #{fmt(s["median"])} | #{fmt(s["p95"])} | #{unit} |"
    end

    micro_rows =
      for {alg, label} <- [{"ed25519", "EdDSA"}, {"p256", "ES256"}],
          {k, name} <- [
            {"proof_sign", "request proof: sign"},
            {"proof_verify", "request proof: verify"},
            {"receipt_sign", "receipt: sign"},
            {"receipt_verify", "receipt: verify"}
          ] do
        row.("#{name} (#{label})", m["proof"][alg][k], "µs")
      end

    stream_rows = fn key, label ->
      case r[key] do
        nil ->
          []

        s ->
          [
            row.("#{label}: first delta", s["first_delta_ms"], "ms"),
            row.("#{label}: whole reply", s["total_ms"], "ms"),
            row.("#{label}: pieces per second after the first", s["pieces_per_s"], "1/s")
          ]
      end
    end

    lines =
      [
        "| Measurement | n | median | p95 | unit |",
        "|---|---|---|---|---|"
      ] ++
        micro_rows ++
        [
          row.("arguments hash (JCS-like canonical JSON + SHA-256)", m["arguments_hash"], "µs"),
          row.("card signature verify (did.json given)", m["card_verify"], "µs"),
          row.("pairing round trip", r["pair_ms"], "ms"),
          row.("agent.send round trip", r["agent_send_ms"], "ms")
        ] ++
        stream_rows.("stream_bench", "streamed agent.send, 100 x 16 B") ++
        stream_rows.("stream_upstream", "streamed via OpenAICompat") ++
        [
          row.("key rotation round trip", r["rotate_ms"], "ms"),
          row.(
            "announce signed card (verify + did.json + assetlinks fetch)",
            r["announce_signed_ms"],
            "ms"
          )
        ]

    sessions =
      [
        "",
        "| Devices holding a long poll | open all, ms | BEAM memory MB | processes | RSS MB | added per session, KB |",
        "|---|---|---|---|---|---|"
      ] ++
        for s <- r["sessions"] do
          if s["error"] do
            "| #{s["sessions"]} | failed: #{s["error"]} | | | | |"
          else
            h = s["held"]
            i = s["idle"]

            # Against the same step's reading just before the polls opened,
            # so leftovers of earlier steps do not count.
            per =
              if s["sessions"] > 0,
                do: fmt((h["memoryTotal"] - i["memoryTotal"]) / 1024 / s["sessions"]),
                else: "—"

            rss = if h["rssKb"], do: fmt(h["rssKb"] / 1024), else: "n/a"

            "| #{s["sessions"]} | #{s["open_ms"]} | #{fmt(h["memoryTotal"] / 1_048_576)} | #{h["processes"]} | #{rss} | #{per} |"
          end
        end

    Enum.join(lines ++ sessions, "\n")
  end

  defp fmt(x) when is_float(x), do: :erlang.float_to_binary(x, decimals: 2)
  defp fmt(x), do: to_string(x)
end

{opts, _} =
  OptionParser.parse!(System.argv(),
    strict: [
      url: :string,
      label: :string,
      out: :string,
      scale: :float,
      sessions: :string,
      upstream: :boolean,
      report: :string
    ]
  )

opts = Keyword.put_new(opts, :sessions, "0,100,250,500,1000")

r =
  case opts[:report] do
    nil -> UapgBench.Client.run(opts)
    file -> file |> File.read!() |> JSON.decode!()
  end

if opts[:out], do: File.write!(opts[:out], JSON.encode!(r))
IO.puts(UapgBench.Client.markdown(r))
