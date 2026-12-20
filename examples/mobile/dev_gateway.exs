# A local UAPG gateway for trying the mobile example.
#
#   iex -S mix run examples/mobile/dev_gateway.exs [--port 4040] [--host 0.0.0.0]
#       [--llm http://127.0.0.1:18080/v1 --model MODEL]
#       [--attestation off|optional|required] [--allow-software]
#       [--android-root ROOT.pem] [--code-file FILE]
#       [--sites DIR] [--require-signed] [--script FILE.exs]
#
# Prints a pairing code. In iex, the hub is `DevHub`:
#
#   Uapg.Mobile.Hub.devices(DevHub)
#   Uapg.Mobile.Hub.capabilities(DevHub)
#   {:ok, t} = Uapg.Mobile.Hub.invoke(DevHub, device_id, "android:dev.baryonlabs.uapg_notes#createNote", %{"title" => "Milk"})
#   Uapg.Mobile.Hub.await(DevHub, t.id)
#
# `--e2e FILE` runs the cross-language check instead: it writes the pairing
# code to FILE, waits for a device to announce the notes card, invokes
# createNote, checks the device's signed receipt, and exits 0 or 1.
#
# `--attestation` sets the app attestation policy (spec §8.3). Trusted roots
# are Google's and Apple's (priv/attestation/); `--android-root` adds one,
# e.g. the software attestation root an emulator uses. `--allow-software`
# accepts software-level Android keys. `Hub.devices(DevHub)` shows what each
# device's attestation proved, or why it failed.
#
# `--sites DIR` stands in for the websites cards name in `domains`: the
# gateway serves `DIR/<host>/.well-known/*` at `/sites/<host>/.well-known/*`
# and looks there (instead of `https://<host>`) for `assetlinks.json`,
# `apple-app-site-association` and `did.json`, so signed cards (spec §3.2)
# and verified domains work offline. `--require-signed` rejects unsigned
# cards. `--code-file FILE` also writes the pairing code to FILE.
# `--script FILE.exs` runs FILE once the gateway is up (with `DevHub`,
# `endpoint` and `code` bound) and exits with its result: `:ok` is 0.
#
# Development only: plain HTTP, and `--host 0.0.0.0` exposes it to your LAN
# (needed for a phone or the Android emulator, which reaches the host at
# 10.0.2.2). Put a TLS reverse proxy in front for anything else.

alias Uapg.Mobile.Hub

{opts, _} =
  OptionParser.parse!(System.argv(),
    strict: [
      port: :integer,
      host: :string,
      llm: :string,
      model: :string,
      e2e: :string,
      wait_s: :integer,
      attestation: :string,
      allow_software: :boolean,
      android_root: :string,
      code_file: :string,
      sites: :string,
      require_signed: :boolean,
      script: :string
    ]
  )

port = opts[:port] || 4040
{:ok, ip} = (opts[:host] || "127.0.0.1") |> String.to_charlist() |> :inet.parse_address()

extra_roots =
  case opts[:android_root] do
    nil -> []
    file -> for {:Certificate, der, _} <- :public_key.pem_decode(File.read!(file)), do: der
  end

attestation = [
  mode: String.to_existing_atom(opts[:attestation] || "off"),
  allow_software: opts[:allow_software] || false,
  android_roots: Uapg.Mobile.Attestation.google_roots() ++ extra_roots
]

# Unlinked: under `iex -S mix run` this script's process exits once the
# script is done, and a linked supervisor (Bandit) would exit with it.
{:ok, hub} = Hub.start_link(name: DevHub, attestation: attestation)
Process.unlink(hub)

agents =
  case opts[:llm] do
    nil ->
      %{}

    url ->
      %{
        "llm-os" =>
          {Uapg.Mobile.Agent.OpenAICompat,
           base_url: url,
           model: opts[:model] || "default",
           description: "llm-os (OpenAI-compatible)",
           api_key_env: "UAPG_LLM_API_KEY"}
      }
  end

defmodule DevGateway.Sites do
  @moduledoc false
  # Serves DIR/<host>/.well-known/<file> at /sites/<host>/.well-known/<file>;
  # everything else goes to the mobile endpoint.
  @behaviour Plug
  import Plug.Conn

  def init(opts), do: opts

  def call(%Plug.Conn{method: "GET", path_info: ["sites", host, ".well-known", file]} = conn, o) do
    path = Path.join([o[:dir] || "/nonexistent", host, ".well-known", file])

    if (o[:dir] && host =~ ~r/^[a-z0-9.-]+$/) and file =~ ~r/^[a-z0-9.-]+$/ and
         File.regular?(path) do
      conn |> put_resp_content_type("application/json") |> send_resp(200, File.read!(path))
    else
      send_resp(conn, 404, "")
    end
  end

  def call(conn, o), do: Uapg.Mobile.Plug.call(conn, o[:rpc])
end

base = "http://#{:inet.ntoa(ip)}:#{port}"
local = "http://127.0.0.1:#{port}"

announce =
  case opts[:sites] do
    nil -> []
    _dir -> [resolve: &(local <> "/sites/" <> &1), timeout: 2_000]
  end ++ [require_signed: opts[:require_signed] || false]

rpc = Uapg.Mobile.Plug.init(hub: DevHub, agents: agents, announce: announce)

{:ok, listener} =
  Bandit.start_link(
    plug: {DevGateway.Sites, dir: opts[:sites] && Path.expand(opts[:sites]), rpc: rpc},
    ip: ip,
    port: port,
    startup_log: false
  )

Process.unlink(listener)

{:ok, code} = Hub.create_pairing(DevHub)
IO.puts("UAPG dev gateway on #{base}/uapg/mobile/rpc")
IO.puts("pairing code: #{code}  (agents: #{Enum.join(Map.keys(agents), ", ")})")

IO.puts(
  "attestation: #{attestation[:mode]}" <>
    if(opts[:sites], do: ", sites: #{opts[:sites]}", else: "")
)

if opts[:code_file], do: File.write!(opts[:code_file], code)

case {opts[:e2e], opts[:script]} do
  {nil, script} when is_binary(script) ->
    binding = [endpoint: "#{local}/uapg/mobile/rpc", code: code]
    {result, _} = Code.eval_string(File.read!(script), binding, file: script)
    System.halt(if result == :ok, do: 0, else: 1)

  {nil, nil} ->
    unless IEx.started?(), do: Process.sleep(:infinity)

  {file, _} ->
    File.write!(file, code)
    # The notes app announces itself per platform (uapg_bridge notes_card.dart).
    notes_refs = ["android:dev.baryonlabs.uapg_notes", "ios:ABCDE12345.dev.baryonlabs.uapgNotes"]

    {device, app_ref} =
      Enum.find_value(1..((opts[:wait_s] || 10) * 10), fn _ ->
        Process.sleep(100)

        Enum.find_value(Hub.devices(DevHub), fn d ->
          Enum.find_value(d.apps, fn {ref, _} -> if ref in notes_refs, do: {d.device_id, ref} end)
        end)
      end) || raise "no device announced the notes card"

    cap = app_ref <> "#createNote"
    {:ok, task} = Hub.invoke(DevHub, device, cap, %{"title" => "우유 사기"})
    {:ok, done} = Hub.await(DevHub, task.id, 60_000)
    {:ok, receipt} = Hub.receipt(DevHub, task.id)

    IO.puts(
      "task #{done.state} result=#{inspect(done.result)} receipt=#{inspect(receipt && receipt["decision"])}"
    )

    case Enum.find(Hub.devices(DevHub), &(&1.device_id == device)) do
      %{attestation: nil} ->
        IO.puts("attestation: none sent")

      %{attestation: %{status: st} = a} ->
        IO.puts(
          "attestation: #{st} #{inspect(Map.get(a, :reason))} #{inspect(Map.get(a, :result))}"
        )

      _ ->
        :ok
    end

    # Let the device rotate its key, talk to the agent and say bye.
    Enum.find(1..200, fn _ ->
      Process.sleep(100)
      not Enum.any?(Hub.devices(DevHub), &(&1.device_id == device))
    end)

    System.halt(if done.state == :completed and receipt["decision"] == "approved", do: 0, else: 1)
end
