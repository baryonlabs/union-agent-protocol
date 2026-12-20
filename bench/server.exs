# Benchmark gateway (bench/README.md). A mobile hub and endpoint, plus a few
# control routes the client (bench/mobile_bench.exs) uses:
#
#   POST /bench/codes  {"n": N}           -> {"codes": [...]}   pairing codes
#   GET  /bench/stats                      -> memory, processes, RSS, devices
#   POST /bench/micro  {"n": N}           -> proof/receipt/card timings here
#   GET  /bench/card                       -> a card signed as notes.example
#   GET  /sites/notes.example/.well-known/{did.json,assetlinks.json}
#
# Agents: "bench" streams `pieces` pieces of `piece_bytes` bytes from memory
# (gateway cost only); "upstream" is an OpenAI-compatible server when
# UAPG_BENCH_LLM is set (e.g. examples/mobile/llm_stub.py).
#
#   mix run bench/server.exs [PORT]          # on a host, then waits
#
# It does not depend on Mix, so it also runs where only the compiled `uapg`
# modules are loaded (inside llm-os, bench/llmos.md): there it is evaluated
# and `UapgBench.Server.start(port)` is called.

defmodule UapgBench.Stats do
  @moduledoc false
  # Median, p95, mean of a list of numbers (microseconds or milliseconds).
  def summary(xs) do
    s = Enum.sort(xs)
    n = length(s)
    pick = fn q -> Enum.at(s, min(n - 1, max(0, ceil(q * n) - 1))) end

    %{
      "n" => n,
      "median" => pick.(0.5),
      "p95" => pick.(0.95),
      "mean" => Float.round(Enum.sum(s) / max(n, 1), 1),
      "min" => List.first(s),
      "max" => List.last(s)
    }
  end

  def time_us(n, fun) do
    for _ <- 1..10, do: fun.()
    for _ <- 1..n, do: elem(:timer.tc(fun), 0)
  end
end

defmodule UapgBench.Agent do
  @moduledoc false
  @behaviour Uapg.Mobile.Agent
  alias Uapg.Mobile.Agent

  @impl true
  def send_message(_m, _c, o),
    do: {:ok, Agent.text_message(String.duplicate("x", Keyword.get(o, :bytes, 32)))}

  @impl true
  def stream_message(_m, _c, o, emit) do
    n = Keyword.get(o, :pieces, 100)
    piece = String.duplicate("y", Keyword.get(o, :piece_bytes, 16))

    case Enum.reduce_while(1..n, :ok, fn _, _ ->
           case emit.(piece) do
             :ok -> {:cont, :ok}
             e -> {:halt, e}
           end
         end) do
      :ok -> {:ok, Agent.text_message(String.duplicate(piece, n))}
      _ -> {:error, :device_gone}
    end
  end
end

defmodule UapgBench.Server do
  @moduledoc false
  @behaviour Plug
  import Plug.Conn
  alias Uapg.Mobile.{CardSignature, Hub, Proof}
  alias UapgBench.Stats

  @hub UapgBench.Hub
  @host "notes.example"

  # `self_url` is how the gateway reaches itself for the site documents. In
  # llm-os pass the guest's address: Asterinas (llm-os 215f2c2) refuses
  # connections to 127.0.0.1 on a socket bound to 0.0.0.0.
  def start(port, ip \\ {0, 0, 0, 0}, self_url \\ nil) do
    {:ok, _} = Hub.start_link(name: @hub)
    key = Proof.generate(:p256)
    signer = "did:web:" <> @host
    kid = signer <> "#bench"
    did = CardSignature.did_document(signer, kid, key)
    card = CardSignature.sign(card(), signer, kid, key)
    base = self_url || "http://127.0.0.1:#{port}"

    agents =
      %{"bench" => {UapgBench.Agent, pieces: 100, piece_bytes: 16}}
      |> then(fn a ->
        case System.get_env("UAPG_BENCH_LLM") do
          nil -> a
          url -> Map.put(a, "upstream", {Uapg.Mobile.Agent.OpenAICompat, base_url: url})
        end
      end)

    rpc =
      Uapg.Mobile.Plug.init(
        hub: @hub,
        agents: agents,
        announce: [resolve: &(base <> "/sites/" <> &1), timeout: 2_000]
      )

    :persistent_term.put(__MODULE__, %{rpc: rpc, did: did, card: card, key: key})

    {:ok, _} =
      Bandit.start_link(plug: __MODULE__, ip: ip, port: port, startup_log: false)

    IO.puts(
      "UAPG bench gateway on #{base} (otp #{System.otp_release()}, elixir #{System.version()})"
    )

    :ok
  end

  defp card do
    %{
      "uapgMobile" => "0.1",
      "app" => %{
        "platform" => "android",
        "id" => "dev.baryonlabs.uapg_notes",
        "signingCertSha256" => [String.duplicate("AB:", 31) <> "AB"]
      },
      "domains" => [@host],
      "functions" => [
        %{
          "id" => "createNote",
          "inputSchema" => %{
            "type" => "object",
            "properties" => %{"title" => %{"type" => "string"}},
            "required" => ["title"]
          },
          "effects" => %{"changes" => "reversible"},
          "confirmation" => "device",
          "binding" => %{"kind" => "handler"}
        }
      ]
    }
  end

  @impl true
  def init(o), do: o

  @impl true
  def call(conn, _o) do
    st = :persistent_term.get(__MODULE__)

    case {conn.method, conn.path_info} do
      {"POST", ["bench", "codes"]} ->
        {:ok, body, conn} = read_body(conn)
        n = JSON.decode!(body)["n"] || 1
        codes = for _ <- 1..n, do: elem(Hub.create_pairing(@hub), 1)
        json(conn, %{"codes" => codes})

      {"GET", ["bench", "stats"]} ->
        :erlang.garbage_collect()
        json(conn, stats())

      {"POST", ["bench", "micro"]} ->
        {:ok, body, conn} = read_body(conn)
        json(conn, micro(JSON.decode!(body)["n"] || 1000, st))

      {"GET", ["bench", "card"]} ->
        json(conn, st.card)

      {"GET", ["sites", @host, ".well-known", "did.json"]} ->
        json(conn, st.did)

      {"GET", ["sites", @host, ".well-known", "assetlinks.json"]} ->
        json(conn, [
          %{
            "relation" => ["delegate_permission/common.handle_all_urls"],
            "target" => %{
              "namespace" => "android_app",
              "package_name" => "dev.baryonlabs.uapg_notes",
              "sha256_cert_fingerprints" => st.card["app"]["signingCertSha256"]
            }
          }
        ])

      {"GET", ["sites" | _]} ->
        send_resp(conn, 404, "")

      _ ->
        Uapg.Mobile.Plug.call(conn, st.rpc)
    end
  end

  defp json(conn, m),
    do: conn |> put_resp_content_type("application/json") |> send_resp(200, JSON.encode!(m))

  def stats do
    mem = :erlang.memory()

    %{
      "memoryTotal" => mem[:total],
      "memoryProcesses" => mem[:processes],
      "memoryBinary" => mem[:binary],
      "processes" => :erlang.system_info(:process_count),
      "ports" => :erlang.system_info(:port_count),
      "rssKb" => rss_kb(),
      "devices" => length(Hub.devices(@hub))
    }
  end

  # VmRSS from /proc (Linux, Asterinas if it has it), else ps (macOS), else nil.
  defp rss_kb do
    with {:ok, s} <- File.read("/proc/self/status"),
         [_, kb] <- Regex.run(~r/VmRSS:\s+(\d+) kB/, s) do
      String.to_integer(kb)
    else
      _ ->
        try do
          {out, 0} = System.cmd("ps", ["-o", "rss=", "-p", System.pid()])
          out |> String.trim() |> String.to_integer()
        rescue
          _ -> nil
        end
    end
  end

  # In-process timings (microseconds): what each request costs the gateway's CPU.
  def micro(n, st) do
    url = "http://gw/uapg/mobile/rpc"
    body = ~s({"jsonrpc":"2.0","id":1,"method":"mobile/poll","params":{}})
    token = "t" |> String.duplicate(43)
    args = %{"title" => "Milk", "body" => String.duplicate("b", 200)}
    hash = Proof.arguments_hash(args)

    proofs =
      for alg <- [:ed25519, :p256], into: %{} do
        key = Proof.generate(alg)
        {_, jwk} = Proof.jwk_of(key)
        req = %{method: "POST", url: url, token: token, body: body}

        sign = fn ->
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

        proof = sign.()

        receipt = fn ->
          Proof.sign(
            %{"typ" => "uapg-receipt+jwt"},
            %{
              "invocationId" => "inv_1",
              "argumentsHash" => hash,
              "decision" => "approved",
              "iat" => System.system_time(:second)
            },
            key
          )
        end

        r = receipt.()

        {alg,
         %{
           "proof_sign" => Stats.summary(Stats.time_us(n, sign)),
           "proof_verify" =>
             Stats.summary(
               Stats.time_us(n, fn -> {:ok, _} = Proof.verify_request(proof, jwk, req) end)
             ),
           "receipt_sign" => Stats.summary(Stats.time_us(n, receipt)),
           "receipt_verify" =>
             Stats.summary(
               Stats.time_us(n, fn ->
                 {:ok, :approved, _} = Proof.verify_receipt(r, jwk, "inv_1", hash)
               end)
             )
         }}
      end

    did = %{@host => st.did}

    %{
      "proof" => proofs,
      "arguments_hash" => Stats.summary(Stats.time_us(n, fn -> Proof.arguments_hash(args) end)),
      "card_verify" =>
        Stats.summary(
          Stats.time_us(n, fn ->
            {:ok, _} = CardSignature.verify(st.card, did_documents: did)
          end)
        ),
      "system" => %{
        "otp" => System.otp_release(),
        "elixir" => System.version(),
        "schedulers" => System.schedulers_online()
      }
    }
  end
end

if (Code.ensure_loaded?(Mix) and Mix.Project.get()) && !System.get_env("UAPG_BENCH_CLIENT") do
  port = String.to_integer(List.first(System.argv()) || "4070")
  :ok = UapgBench.Server.start(port, {127, 0, 0, 1})
  Process.sleep(:infinity)
end
