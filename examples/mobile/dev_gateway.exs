# A local UAPG gateway for trying the mobile example.
#
#   iex -S mix run examples/mobile/dev_gateway.exs [--port 4040] [--host 0.0.0.0]
#       [--llm http://127.0.0.1:18080/v1 --model MODEL]
#       [--attestation off|optional|required] [--allow-software]
#       [--android-root ROOT.pem]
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
      android_root: :string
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

{:ok, _} = Hub.start_link(name: DevHub, attestation: attestation)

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

{:ok, _} =
  Bandit.start_link(
    plug: {Uapg.Mobile.Plug, hub: DevHub, agents: agents},
    ip: ip,
    port: port,
    startup_log: false
  )

{:ok, code} = Hub.create_pairing(DevHub)
IO.puts("UAPG dev gateway on http://#{:inet.ntoa(ip)}:#{port}/uapg/mobile/rpc")
IO.puts("pairing code: #{code}  (agents: #{Enum.join(Map.keys(agents), ", ")})")

case opts[:e2e] do
  nil ->
    unless IEx.started?(), do: Process.sleep(:infinity)

  file ->
    File.write!(file, code)
    cap = "android:dev.baryonlabs.uapg_notes#createNote"

    device =
      Enum.find_value(1..((opts[:wait_s] || 10) * 10), fn _ ->
        Process.sleep(100)

        Enum.find_value(Hub.devices(DevHub), fn d ->
          if Enum.any?(d.apps, fn {ref, _} -> ref == "android:dev.baryonlabs.uapg_notes" end),
            do: d.device_id
        end)
      end) || raise "no device announced the notes card"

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
