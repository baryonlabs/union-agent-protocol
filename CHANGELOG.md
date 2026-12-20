# Changelog

All notable changes to this project are recorded here. Versions follow [Semantic Versioning](https://semver.org/); before 1.0 a minor version may break things.

Tags and GitHub Releases are made only on commits merged to `main`, on the owner's instruction. A version listed here without a tag is not released yet.

## [Unreleased]

### Fixed

- Correction to the 0.4.1 entry below: `:httpc` does not hold a whole chunked body until the end. Measured with `bench/httpc_chunk_lag.escript` (OTP 28, inets 9.4): when the first chunk arrives in the same read as the response headers, `:httpc` holds that chunk until the next one arrives and then hands both on together; the chunks after it arrive on time. If the connection drops before a second chunk, the first chunk is lost (`{error, socket_closed_remotely}`). Against a chunked SSE stub sending one event a second, curl showed the first event at 0 ms and `:httpc` at 1210 ms, merged with the second. The reason for replacing `:httpc` in `Uapg.HTTP.stream_post/6` still holds. `docs/mobile/measurements.md` has the numbers.

## [0.4.1] - unreleased (hands-on, tests, measurements)

### Added

- Hands-on guide, `docs/hands-on/README.md` (Korean): gateway, command-line device, agent list/send, streaming, invocation with a signed receipt, key rotation and re-pairing, signed cards, attestation, then the Android emulator and the iOS simulator. `examples/mobile/hands_on/run.sh` runs steps 1–9 and is part of CI.
- A command-line device, `examples/mobile/uapg_bridge/bin/uapg.dart` (`pair`, `status`, `agents`, `ask`, `stream`, `announce`, `serve`, `rotate`, `bye`). It keeps its state in a file.
- `examples/mobile/sign_card.exs`: signs a card as `did:web:<domain>` and writes `did.json` / `assetlinks.json` for `dev_gateway.exs --sites DIR`.
- `dev_gateway.exs`: `--sites DIR` (serves stand-in `.well-known` files, so signed cards and verified domains work offline), `--require-signed`, `--code-file`, `--script FILE.exs`.
- Failure-path tests (`test/uapg/mobile/failure_paths_test.exs`):
  - request proofs: expired, from the future, replayed, wrong method/URL/token/body, bad signature
  - receipts: wrong key, hash, invocation, age or decision
  - the key and token from before a rotation or re-pairing
  - streams: the device hangs up, the upstream drops, the upstream ends without `[DONE]`, and deltas arriving as they are produced
- Benchmark, `bench/`: a bench gateway and a client measuring:
  - proof and receipt signing and verification, card verification
  - pairing, `agent.send`, streaming (first delta, total, throughput), key rotation and signed-card announce round trips
  - memory and processes against the number of devices holding a long poll
  - `bench/llmos/` runs the gateway inside llm-os (Asterinas + BEAM) under QEMU
  - results, with machine, versions, iteration counts, median and p95, are in `bench/README.md` and `bench/results/`
- `docs/mobile/measurements.md`: what the hands-on, the tests and the measurements found, and proposals (cache `did.json` / `assetlinks.json`, file-descriptor limits, llm-os network issues).
- The device integration test also chats with the gateway's agent; `device_e2e.sh` starts a stand-in LLM for it.

### Changed

- Spec (draft 0.3, clarifications):
  - §6.2: announce `reasons` are short snake_case strings.
  - §6.5: a stream whose source ends early ends with an error, and a device closing the stream stops the agent.
- Announce `reasons` are now plain strings (`"bad_signature"`, `"not_attested"`) instead of inspected Elixir terms.
- `Uapg.Mobile.Agent`: a streaming agent's `emit` returns `:ok | {:error, term}`; on an error the agent stops.
- `examples/mobile/llm_stub.py` speaks HTTP/1.1 with a chunked body (like vLLM and llm-os) and takes `--delay` and `--words`. It prints its address on start.

### Fixed

- Streaming did not stream. `Uapg.HTTP.stream_post/6` used `:httpc`, which holds a chunked response body until the end, and loses it if the connection drops. So `mobile/agent.delta` events from `OpenAICompat` arrived all at once after the reply. It is now a small HTTP/1.1 client over `:gen_tcp` / `:ssl` that hands each chunk on as it arrives.
- A device closing a streamed `agent.send` crashed the request process with a `MatchError`, and the agent kept going.
- An upstream stream that ended without `[DONE]` or a `finish_reason` was taken as a complete reply; it is now error -32006.
- `iex -S mix run examples/mobile/dev_gateway.exs` lost its HTTP listener as soon as the script finished.
- `device_e2e.sh` waited only for the Android card, so it failed on iOS. The integration test failed on small screens, where the keyboard covered the log.
- iOS simulator debug builds failed in `lipo -verify_arch` on some Macs; `Debug.xcconfig` builds `arm64` only for the simulator (delete that line on an Intel Mac).

## [0.4.0] - 2026-12-20 (mobile extension, cycle 3)

### Added

- Spec: UAPG Mobile Extension draft 0.3. Every addition is optional for devices.
  - Signed Mobile App Cards (§3.2): a `signature` object in AI Catalog's `did-web-v1` shape (detached ES256 JWS over the RFC 8785 form; the signer must be one of the card's domains).
  - App attestation at pairing and key rotation (§8.3): formats `android-key` (Keystore key attestation), `apple-appattest` (App Attest) and `play-integrity` (owner-supplied decoder). One challenge definition binds the pairing code (or device id) and the device key.
  - `mobile/key.rotate` (§6.6) and re-pairing codes that keep the device id (§6.1).
  - Streamed `mobile/agent.send` replies as server-sent events (§6.5).
  - Error code -32008 (attestation required or failed).
- `Uapg.Mobile.Attestation` with `AndroidKey`, `AppAttest`, `PlayIntegrity` and an X.509 helper. Policy modes `:off`, `:optional`, `:required`; app allowlist with signing digests; Google revocation list support.
- Trusted roots in `priv/attestation/`: Google's key attestation roots (RSA, EC "Key Attestation CA1") and Apple's App Attestation Root CA, with sources and fingerprints, plus `scripts/fetch-attestation-roots.sh` to refresh them.
- `Uapg.Mobile.CardSignature` (sign, verify, `did.json` resolution). `Uapg.Mobile.announce/4` verifies signatures and can require them (`require_signed`).
- Small dependency-free decoders: `Uapg.Mobile.Der`, `Uapg.Mobile.Cbor`, and `Uapg.Mobile.Jcs` (RFC 8785).
- `Uapg.Mobile.Agent.stream_message/4` (optional callback) and streaming in `Uapg.Mobile.Agent.OpenAICompat`. `Uapg.HTTP.stream_post/6`.
- Examples:
  - Dart bridge: `DeviceKey` abstraction, `pair(app:, attester:)`, `rotateKey`, `askStreaming`, and the attestation challenge helpers, checked against values from Elixir.
  - Flutter app: on Android the device key lives in Android Keystore and carries key attestation; on iOS the app sends App Attest evidence and exposes `createNote` as an App Intent with an App Shortcut. Adds key rotation and streamed chat.
  - `examples/mobile/llm_stub.py`: an OpenAI-compatible stub with streaming, used by `e2e.sh`.
- Cycle 3 record in `docs/mobile/cycles.md`.

### Changed

- `Uapg.Mobile.Hub.create_pairing/2` takes options (`device_id:` for re-pairing); the hub takes an `:attestation` policy.
- `Uapg.Mobile.Hub.put_cards` reports cards refused under the attestation policy. Capabilities and `devices/1` carry `attested`, `signed_by` and the device's attestation summary.
- The announce result includes `signedBy` and `attested` per card.
- The Flutter example targets iOS 15.0 (the lowest the current Xcode accepts); the App Intent needs iOS 16 and is skipped below that.

### Fixed

- A hub test depended on the order in which two polls arrived and failed now and then.
- Non-object JSON-RPC `params` are treated as empty instead of failing the match.

## [0.3.0] - unreleased (mobile extension, cycle 2)

### Added

- Spec: UAPG Mobile Extension draft 0.2. Device-bound request proofs (`DPoP` header, RFC 9449 shape plus a body hash `bh`), signed approval receipts, `mobile/agent.list` / `mobile/agent.send`, `open-link:<host>` and `agent:<id>` invocations, `argumentsHash` and `confirmation` on invocations, error codes -32006 and -32007. The card format is unchanged.
- `Uapg.Mobile.Proof`: JWK handling, RFC 7638 thumbprints, canonical-JSON argument hashes, verification of request proofs and receipts (ES256, EdDSA).
- `Uapg.Mobile.Agent` behaviour and `Uapg.Mobile.Agent.OpenAICompat` (llm-os and other OpenAI-compatible servers; the API key is read from an environment variable named in the config).
- Examples (`examples/mobile/`): pure Dart bridge package `uapg_bridge`, Flutter app `notes_app`, a development gateway script, and end-to-end scripts for host and Android emulator.
- Upstream proposal draft MCP-3 (server-side user confirmation hint and signed confirmation record).
- Cycle 2 record in `docs/mobile/cycles.md`.

### Changed

- `Uapg.Mobile.Hub.pair/4` takes the peer address; failed pairings are limited per peer, with a gateway-wide cap ten times higher.
- `Uapg.Mobile.Hub` authentication returns the device's key; a key-bound device must send a proof on every request.
- A repeated `input_required` update replaces the question instead of failing.

### Fixed

- Pairing with an unknown code could crash the hub (`not nil`).
- Malformed keys or signatures raised in `:crypto` instead of failing verification.

## [0.2.0] - 2026-12-19 (mobile extension, cycle 1)

### Added

- Research: how mobile apps expose functions and agents today (Android AppFunctions, App Actions, iOS App Intents, Universal Links / App Links, MCP and A2A on mobile), checked against primary sources (`docs/research.md`, second part).
- Spec: UAPG Mobile Extension draft 0.1 (`spec/mobile/README.md`) and the Mobile App Card JSON Schema.
- Design: `docs/architecture.md` §6, cycle record `docs/mobile/cycles.md`.
- `Uapg.Mobile.AppCard`: parse and validate Mobile App Cards.
- `Uapg.Mobile.Links`: read `assetlinks.json` and `apple-app-site-association`, verify a card's app identity against them, expand deep-link templates onto verified hosts only.
- `Uapg.Mobile.Normalize`: card functions → `UnionCapability`; AppFunctions metadata and App Intent descriptions → card functions; verified-link apps → "open link" capabilities.
- `Uapg.Mobile.Schema`: argument validation (JSON Schema subset).
- `Uapg.Mobile.Hub`: pairing codes, hashed device tokens, cards, invocations as `UnionTask`s with gateway HITL, long poll, deadlines.
- `Uapg.Mobile.Plug`: the JSON-RPC endpoint (`mobile/pair`, `announce`, `poll`, `update`, `bye`).
- `Uapg.Mobile.announce/4`, `Uapg.Mobile.discover/2`.
- Discovery: `:app_links` and `:apple_app_site` probes; AI Catalog findings carry `mobile_app_cards`.
- Upstream proposal drafts A2A-3 (task updates without a webhook) and AIC-2 (mobile app card entry type).

### Changed

- Discovery probes `assetlinks.json` and `apple-app-site-association` by default, so a default `discover/2` makes two more requests.
- `:plug` and `:bandit` are optional dependencies (were test-only). The core still needs only OTP.

## [0.1.0] - 2026-12-19 (`6f5a498`, PR #1; not tagged yet)

### Added

- Verified protocol research, upstream submodules, PRD and architecture.
- `Uapg.Discovery` (Poppy, AI Catalog, A2A, UCP, MCP, OpenAPI probes, TTL cache), `Uapg.Model.UnionTask`, `Uapg.Model.UnionCapability`, `Uapg.Convert.McpA2a`.
