# Mobile Extension examples

Reference pieces for the [UAPG Mobile Extension](../../spec/mobile/README.md) (draft 0.2), on the device side:

| Path | What |
|---|---|
| `uapg_bridge/` | The bridge as a pure-Dart package: pairing, card announce, long poll, running invocations, request proofs and approval receipts signed with a device key (Ed25519). Runs in Flutter and on the command line. |
| `notes_app/` | A Flutter app (Android, iOS) using the bridge: two functions (`createNote`, `listNotes`), a confirmation dialog, and a chat box to a gateway agent such as llm-os. |
| `dev_gateway.exs` | A local gateway (hub + endpoint) for trying it. |
| `e2e.sh` | Cross-language check: Elixir gateway ↔ Dart bridge over HTTP. |
| `device_e2e.sh` | On-device check: the Flutter app on an emulator or phone ↔ the gateway. |

## Try it

```sh
# 1. Gateway (prints a pairing code; the hub is DevHub in iex)
iex -S mix run examples/mobile/dev_gateway.exs --host 0.0.0.0

# 2. App on an emulator or phone; enter the endpoint and the code, tap Pair
cd examples/mobile/notes_app && flutter run

# 3. In iex: invoke the phone's function as any agent would
[%{device_id: dev}] = Uapg.Mobile.Hub.devices(DevHub)
{:ok, t} = Uapg.Mobile.Hub.invoke(DevHub, dev, "android:dev.baryonlabs.uapg_notes#createNote", %{"title" => "Milk"})
Uapg.Mobile.Hub.await(DevHub, t.id)      # the phone shows "Allow?"; after Allow: completed
Uapg.Mobile.Hub.receipt(DevHub, t.id)    # the decision, signed with the phone's key
```

The Android emulator reaches the host at `10.0.2.2`; a phone needs the host's LAN address. `dev_gateway.exs` speaks plain HTTP and is for development only; put a TLS proxy in front and pass `public_url:` to `Uapg.Mobile.Plug` for anything else.

Automated checks (both pass as of 2026-12-19):

```sh
examples/mobile/e2e.sh                          # Elixir ↔ Dart, no device needed
DEVICE=emulator-5554 examples/mobile/device_e2e.sh   # Flutter app on an Android emulator (API 33 tested)
(cd examples/mobile/uapg_bridge && dart test)   # bridge unit tests, incl. hash values computed by the gateway
```

## Talking to llm-os

[llm-os](https://github.com/hongsw/llm-os) serves an OpenAI-compatible API (`POST /v1/chat/completions`, port 8080 in the guest; its launch scripts forward it to the host). The gateway can offer it to phones as an agent:

```sh
iex -S mix run examples/mobile/dev_gateway.exs --host 0.0.0.0 --llm http://127.0.0.1:18080/v1 --model MODEL
```

or in your own endpoint:

```elixir
forward "/uapg/mobile/rpc", to: Uapg.Mobile.Plug, init_opts: [
  hub: MyApp.MobileHub,
  agents: %{"llm-os" => {Uapg.Mobile.Agent.OpenAICompat,
                         base_url: "http://127.0.0.1:18080/v1", model: "MODEL",
                         api_key_env: "UAPG_LLM_API_KEY"}}   # the variable's name, never the key
]
```

The app's chat box then sends `mobile/agent.send` to `llm-os`. `LLM_URL=http://127.0.0.1:18080/v1 examples/mobile/e2e.sh` checks this path from the command line (tested with a local OpenAI-compatible stub, not with a running llm-os image).

The other direction, llm-os's agent using the phone's functions, is `Uapg.Mobile.Hub.capabilities/1` (each is a `UnionCapability`, convertible to an MCP tool with `Uapg.Convert.McpA2a.to_mcp_tool/1`) and `Uapg.Mobile.Hub.invoke/5`. llm-os's tool calls that change state are planned to go through its admin approval ([llm-os README](https://github.com/hongsw/llm-os), "Tool calls ... Planned"); that is where `Hub.approve/3` belongs. llm-os does not ship UAPG yet.

## Wiring a real app's platform functions

The example's handlers are plain Dart. In a real app each handler calls the function the app already registers with its platform, through a platform channel. The bridge runs as the app, so no cross-app permission is involved:

- **Android (AppFunctions, Android 16+)**: the app calls its own function with `AppFunctionManager.executeAppFunction`, which needs no permission for the app's own package (developer.android.com/reference/android/app/appfunctions/AppFunctionManager), or calls the same Kotlin code the `@AppFunctionDeclaration` method wraps. `Uapg.Mobile.Normalize.from_app_function/1` turns the function's `AppFunctionMetadata` (rendered as JSON) into the card entry, with `binding.kind = "appfunction"`.
- **iOS (App Intents)**: the handler runs the same code as the intent's `perform()`; use `requestConfirmation` or the app's own dialog for `confirmation: "device"`. `Uapg.Mobile.Normalize.from_app_intent/1` builds the card entry from a description of the intent, with `binding.kind = "appintent"`.

Not built here: the Kotlin and Swift sides of those channels (they need an Android 16 device or an iOS build to verify), key storage in Android Keystore / Secure Enclave (the example keeps an Ed25519 key in memory; a P-256 hardware key would sign ES256, which the gateway also accepts), and persistence of the pairing.
