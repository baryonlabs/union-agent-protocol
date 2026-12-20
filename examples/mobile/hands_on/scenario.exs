# The hands-on guide (docs/hands-on/README.md), steps 2-8, as one script.
# Run by examples/mobile/hands_on/run.sh through `dev_gateway.exs --script`,
# so `DevHub`, `endpoint` and `code` come from the running gateway. Each
# step does what the guide tells a person to type, with the command-line
# device (uapg_bridge/bin/uapg.dart) in place of the phone.
#
# Environment: UAPG_CLI (the compiled CLI), HANDS_ON_DIR (scratch dir with
# signed.json and tampered.json).

alias Uapg.Mobile.Hub

dir = System.fetch_env!("HANDS_ON_DIR")
cli_bin = System.fetch_env!("UAPG_CLI")
state = Path.join(dir, "device.json")

cli = fn args, st ->
  {out, rc} = System.cmd(cli_bin, ["--state", st | args], stderr_to_stdout: true)
  IO.write(Enum.map(String.split(out, "\n", trim: true), &"    | #{&1}\n"))
  {out, rc}
end

ok! = fn {out, rc}, what ->
  if rc != 0, do: raise("#{what}: exit #{rc}: #{out}")
  out
end

fail! = fn {out, rc}, what, expect ->
  if rc == 0 or not String.contains?(out, expect),
    do: raise("#{what}: expected failure #{expect}, got exit #{rc}: #{out}")

  out
end

step = fn n, title -> IO.puts("\n== step #{n}: #{title}") end

# Step 2: pair.
step.(2, "pair the command-line device")
out = ok!.(cli.(["pair", endpoint, code, "--name", "hands-on"], state), "pair")
[_, device] = Regex.run(~r/deviceId=(\S+)/, out)
[%{device_id: ^device, attestation: nil}] = Hub.devices(DevHub)

# Step 3: agents.
step.(3, "agent.list and agent.send")
"llm-os" <> _ = ok!.(cli.(["agents"], state), "agents")
ok!.(cli.(["ask", "llm-os", "Say hello."], state), "ask")

# Step 4: streaming.
step.(4, "streamed reply")
out = ok!.(cli.(["stream", "llm-os", "Stream a greeting."], state), "stream")
[_, pieces] = Regex.run(~r/\((\d+) pieces/, out)
if String.to_integer(pieces) < 2, do: raise("stream: only #{pieces} piece(s)")

# Step 7 (signed cards) comes before invoking, because the card is what the
# gateway invokes.
step.(7, "signed card: verified, then tampered")
out = ok!.(cli.(["announce", Path.join(dir, "signed.json")], state), "announce signed")

unless out =~ ~s("signedBy": "did:web:notes.example") and out =~ ~s("trust": "verified"),
  do: raise("signed card not verified: #{out}")

fail!.(cli.(["announce", Path.join(dir, "tampered.json")], state), "tampered", "bad_signature")

# Step 5: invoke a function on the device, approve it there.
step.(5, "invoke createNote; the device approves and signs a receipt")
cap = "android:dev.baryonlabs.uapg_notes#createNote"
server = Task.async(fn -> cli.(["serve", "--yes", "--wait", "20"], state) end)
{:ok, task} = Hub.invoke(DevHub, device, cap, %{"title" => "Milk"})
{:ok, %{state: :completed, result: %{"noteId" => "n1"}}} = Hub.await(DevHub, task.id, 30_000)
{:ok, %{"decision" => "approved"}} = Hub.receipt(DevHub, task.id)
ok!.(Task.await(server, 30_000), "serve")

# Step 6: key rotation and re-pairing.
step.(6, "rotate the key; the old key stops working; re-pair")
old = Path.join(dir, "old-device.json")
File.cp!(state, old)
ok!.(cli.(["rotate"], state), "rotate")
fail!.(cli.(["agents"], old), "old key after rotation", "-32001")
ok!.(cli.(["agents"], state), "new key")

{:ok, code2} = Hub.create_pairing(DevHub, device_id: device)
File.cp!(state, old)
out = ok!.(cli.(["pair", endpoint, code2], state), "re-pair")
unless out =~ "deviceId=#{device}", do: raise("re-pair changed the device id: #{out}")
fail!.(cli.(["agents"], old), "token before re-pairing", "-32001")
ok!.(cli.(["agents"], state), "after re-pair")

# Step 8: attestation required. A second gateway with mode :required; the
# command-line device has no platform to attest with, so it is refused.
step.(8, "attestation required: a device without evidence cannot pair")
{:ok, _} = Hub.start_link(name: StrictHub, attestation: [mode: :required])
strict = StrictHub

{:ok, srv} =
  Bandit.start_link(
    plug: {Uapg.Mobile.Plug, hub: strict},
    ip: {127, 0, 0, 1},
    port: 0,
    startup_log: false
  )

{:ok, {_, port}} = ThousandIsland.listener_info(srv)
{:ok, code3} = Hub.create_pairing(strict)
strict_url = "http://127.0.0.1:#{port}/uapg/mobile/rpc"
fail!.(cli.(["pair", strict_url, code3], Path.join(dir, "strict.json")), "required", "-32008")

step.(9, "bye")
ok!.(cli.(["bye"], state), "bye")
[] = Hub.devices(DevHub)

IO.puts("\nhands-on scenario: ok")
:ok
