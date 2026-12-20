# UAPG Mobile Extension (draft 0.3)

Status: **draft**, proposed by the UAPG project. Not adopted by any upstream protocol. The Mobile App Card keeps `uapgMobile: "0.1"`. Draft 0.2 added device-bound proofs, approval receipts, agent messages and link/agent invocations to the transport (§6, §8). Draft 0.3 adds an optional card `signature` (§3.2), app attestation at pairing (§8.3), key rotation and re-pairing (§6.1, §6.6), and streamed agent replies (§6.5). Every 0.3 addition is optional for the device: a 0.1 device (bearer token only, no key) and a 0.2 device still work against a 0.3 gateway, unless its owner turns on `required` attestation or `require_signed` cards.

This document specifies how mobile apps, the agents installed in them, and agents elsewhere (on-device, remote, or an agent OS such as llm-os) reach each other through a UAPG gateway, reusing what apps already register with their platform: Android AppFunctions, iOS App Intents, and verified links (Digital Asset Links, associated domains).

The key words MUST, MUST NOT, SHOULD, SHOULD NOT and MAY are to be read as in RFC 2119 / RFC 8174.

Background and primary sources: [docs/research.md, "모바일 확장 조사"](../../docs/research.md#모바일-확장-조사-2단계). The facts this design rests on:

1. **An outside agent cannot call another app's functions through the OS.** On Android, discovering and executing another app's AppFunctions needs `EXECUTE_APP_FUNCTIONS` (or, from API 37, `EXECUTE_APP_FUNCTIONS_SYSTEM` / `DISCOVER_APP_FUNCTIONS`), which "Android grants only to authorized system assistants"; an app can always call its own functions without a permission ([AppFunctions overview, FAQ](https://developer.android.com/ai/appfunctions), [AppFunctionManager](https://developer.android.com/reference/android/app/appfunctions/AppFunctionManager)). On iOS, App Intents are discovered by the system (Siri, Apple Intelligence, Shortcuts, Spotlight) from build-time metadata ([App Intents](https://developer.apple.com/documentation/appintents)); no public API lets one app list or perform another app's intents, and the public app-to-app path is a universal link carrying a little data in its query ([Allowing apps and websites to link to your content](https://developer.apple.com/documentation/xcode/allowing-apps-and-websites-to-link-to-your-content)). Apple MCP support in App Intents is reported in the press but not in Apple's documentation. So the app itself has to carry the bridge.
2. Phones rarely accept inbound connections. The device connects out.
3. The web already binds apps to domains (`assetlinks.json`, `apple-app-site-association`). Identity claims reuse that.

## 1. Roles

```mermaid
flowchart LR
  subgraph DEVICE["Phone"]
    APP["App<br/>AppFunctions / App Intents / deep links"]
    BRIDGE["UAPG Mobile Bridge<br/>(library inside the app)"]
    ODA["On-device agent<br/>(optional, in the app)"]
    APP --- BRIDGE
    ODA --- BRIDGE
  end
  subgraph GW["UAPG gateway"]
    HUB["Mobile Hub<br/>devices, cards, invocations"]
    DISC["Discovery<br/>ai-catalog, assetlinks, AASA"]
    HITL["HITL approvals"]
    DRV["Other drivers<br/>MCP, A2A, Poppy..."]
  end
  AGENTS["Agents<br/>llm-os, A2A agents, MCP clients"]
  WEB["App's website<br/>/.well-known/*"]

  BRIDGE -- "JSON-RPC over HTTPS<br/>(device connects out)" --> HUB
  DISC -- GET --> WEB
  HUB --- HITL
  AGENTS --> GW
  HUB --- DRV
```

- **App**: a mobile app with functions it already exposes to its platform.
- **Bridge**: a library inside the app. It pairs the device with a gateway, announces the app's Mobile App Card, receives invocations and runs them with the app's own rights, and sends back status and results. Because it runs as the app, Android needs no `EXECUTE_APP_FUNCTIONS` permission and iOS needs no cross-app intent API.
- **Gateway**: a UAPG instance. It keeps paired devices and their cards, turns card functions into `UnionCapability`s that any agent (MCP, A2A, llm-os) can use, and runs invocations as `UnionTask`s.
- **Agent**: anything that uses the gateway: llm-os's conversational agent, a remote A2A agent, an MCP client. An agent inside the app (**on-device agent**) may also talk to gateway agents through the bridge (§6.5).

## 2. Identifiers

| Thing | Form | Example |
|---|---|---|
| App reference (`appRef`) | `android:<packageName>` or `ios:<TeamID>.<bundleID>` | `android:com.example.notes`, `ios:ABCDE12345.com.example.notes` |
| Capability ID | `<appRef>#<function id>` | `android:com.example.notes#createNote` |
| Device ID | opaque string issued by the gateway | `dev_3q9...` |
| Invocation ID | opaque string issued by the gateway; equals the `UnionTask` id | `inv_...` |

## 3. Mobile App Card

Media type: `application/vnd.uapg.mobile-app-card+json`. JSON Schema: [schema/mobile-app-card.schema.json](schema/mobile-app-card.schema.json).

```json
{
  "uapgMobile": "0.1",
  "app": {
    "platform": "android",
    "id": "com.example.notes",
    "signingCertSha256": ["14:6D:E9:...:44:E5"],
    "name": "Notes",
    "version": "3.2.0"
  },
  "domains": ["notes.example"],
  "functions": [
    {
      "id": "createNote",
      "title": "Create note",
      "description": "Create a note with a title and body.",
      "inputSchema": {
        "type": "object",
        "properties": {"title": {"type": "string"}, "body": {"type": "string"}},
        "required": ["title"],
        "additionalProperties": false
      },
      "outputSchema": {"type": "object", "properties": {"noteId": {"type": "string"}}},
      "effects": {"changes": "reversible", "personalData": true},
      "confirmation": "device",
      "binding": {"kind": "appfunction", "functionId": "com.example.notes.NoteFunctions#createNote"}
    },
    {
      "id": "openNote",
      "description": "Open a note in the app.",
      "inputSchema": {"type": "object", "properties": {"id": {"type": "string"}}, "required": ["id"]},
      "effects": {"changes": "none"},
      "binding": {"kind": "deeplink", "url": "https://notes.example/n/{id}"}
    }
  ],
  "agents": [
    {"id": "assistant", "description": "The app's built-in assistant", "inputModes": ["text/plain"]}
  ]
}
```

Fields:

- `uapgMobile` (REQUIRED): `"0.1"`.
- `app` (REQUIRED): `platform` is `android` or `ios`. `id` is the package name (Android) or `<TeamID>.<bundleID>` (iOS; the same string AASA uses in `appIDs`). `signingCertSha256` (Android, RECOMMENDED) lists the uppercase colon-separated SHA-256 fingerprints of the signing certificate as in `assetlinks.json`. `name`, `version` OPTIONAL.
- `domains` (OPTIONAL): hosts whose `assetlinks.json` / `apple-app-site-association` vouch for this app (§4.3).
- `functions` (REQUIRED, may be empty): each has
  - `id` (REQUIRED): unique within the card, `[A-Za-z0-9_.-]{1,128}`.
  - `title`, `description`: human and model readable.
  - `inputSchema` (REQUIRED): JSON Schema 2020-12 for a JSON object. `outputSchema` OPTIONAL.
  - `effects` (OPTIONAL): `changes` is `none | reversible | irreversible` (the Poppy 1.0 `scope_hints.changes` scale); absent means unknown. `personalData` (boolean) says the result carries personal data. `openWorld` (boolean) as MCP's `openWorldHint`.
  - `confirmation` (OPTIONAL, default `none`): `device` means the app itself asks the user before running (Android user control / its own dialog, iOS `requestConfirmation`). It does not replace the gateway's HITL (§7).
  - `binding` (REQUIRED): how the bridge runs it.
    - `{"kind": "appfunction", "functionId": "<AppFunctionMetadata.id>"}`: the app calls its own AppFunction.
    - `{"kind": "appintent", "intent": "<AppIntent type name>", "schema": "<app schema, e.g. clock.createTimer>"?}`: the app performs its own App Intent.
    - `{"kind": "deeplink", "url": "<https URL template>"}`: open a verified link. Level-1 RFC 6570 templates (`{name}`); values are percent-encoded. The expanded URL MUST be `https` and its host MUST be in `domains`.
    - `{"kind": "handler"}`: app code registered with the bridge under the function `id`.
- `agents` (OPTIONAL): on-device agents the app hosts, reachable from gateway agents (§6.5).
- `signature` (OPTIONAL, draft 0.3): the website's signature over the card (§3.2).

A card MUST NOT contain secrets. A gateway MUST reject a card larger than 256 KiB or with more than 256 functions.

### 3.1 Mapping from platform metadata

The bridge (or a build step) writes the card from what the app already declares. Neither mapping is lossless; what is lost is listed.

| Card field | Android `AppFunctionMetadata` | iOS App Intent | App Actions `shortcuts.xml` |
|---|---|---|---|
| `id` | function name part of `id` | intent type name | capability `android:name` |
| `binding` | `appfunction`, `functionId` = `id` | `appintent`, `intent`, `schema` from `@AppIntent(schema:)` | `deeplink` from the capability's `<intent>` data URL |
| `description` | `description` (KDoc when `isDescribedByKDoc`) | `description` / `title` | — |
| `inputSchema` | `parameters` (type, required, description) | `@Parameter`s; `AppEntity` → `{type: string}` id; `AppEnum` → `enum` | `<parameter>` → string properties |
| `outputSchema` | `response` | `ReturnsValue<T>` | — |
| `effects.changes` | unknown (the shape of `behaviorHints`, added in 1.1.0-alpha02, is not verified yet); the developer states it | unknown unless the developer states it | unknown |
| `confirmation` | `device` when the app sets `PROPERTY_SUPPORTS_APP_FUNCTION_USER_CONTROL` or confirms itself | `device` when `perform()` calls `requestConfirmation` | `none` |
| lost | `scope`/activity binding (activity-scoped functions need a visible activity), `accessLevel`, `deprecation` | phrases (`AppShortcutsProvider`), `IntentDialog`, snippets, `DisplayRepresentation` images | BII semantics |

### 3.2 Signed cards (draft 0.3)

A card served from a website, or shipped in an app, can carry the signature of a domain that vouches for it, so a gateway can tell that the domain, not only the app, declared these functions. The shape reuses AI Catalog's signed Trust Manifests (`did:web` signer, `did-web-v1` profile, detached JWS over the RFC 8785 canonical form, [adding-trust guide](https://github.com/Agent-Card/ai-catalog/blob/main/docs/guides/adding-trust.md), [ADR-0028](https://github.com/Agent-Card/ai-catalog/blob/main/adr/0028-independent-trust-manifests-and-whole-object-signatures.md)), so one key and one `did.json` serve both.

```json
"signature": {
  "signer": "did:web:notes.example",
  "profile": "did-web-v1",
  "issuedAt": "2026-12-20T00:00:00Z",
  "expiresAt": "2027-06-20T00:00:00Z",
  "jws": "eyJhbGciOiJFUzI1NiIsImtpZCI6...fQ..MEUCIQ..."
}
```

- `jws` is a detached compact JWS (`<header>..<signature>`), `alg` `ES256` (raw `r‖s`). Its protected header has `typ: "uapg-mobile-app-card+jws"` and `kid: "<signer>#<fragment>"`.
- The payload is the RFC 8785 (JCS) serialization of the whole card with `signature` present but without `signature.jws`, so `signer`, `issuedAt` and `expiresAt` are signed too.
- `signer` MUST be `did:web:<host>` (no path), and `<host>` MUST be one of the card's `domains`: only a domain the card claims can vouch for it.
- The verifier fetches `https://<host>/.well-known/did.json`. The `kid` MUST name a verification method listed under `assertionMethod` whose `publicKeyJwk` is an EC P-256 key.
- `issuedAt` MUST NOT be in the future (60 s skew allowed); after `expiresAt` the signature is invalid.

A gateway MUST reject a card whose signature does not verify (`reasons` includes the failure, e.g. `bad_signature`, `signer_not_a_card_domain`, `expired`). It MAY reject unsigned cards (the reference gateway's `require_signed` option). A verified signer is reported as `signedBy` in the announce result (§6.2). A signature says who declared the card; it does not replace the `assetlinks.json` / AASA check that the app on the device is the one the domain means (§4.3), nor attestation that the build is genuine (§8.3).

## 4. Discovery

A gateway learns about mobile apps three ways. All three end in the same card.

### 4.1 From a website

1. `GET /.well-known/ai-catalog.json`; entries of type `application/vnd.uapg.mobile-app-card+json` give a card by `url` or inline `data`.
2. `GET /.well-known/assetlinks.json` and `GET /.well-known/apple-app-site-association`: apps the site vouches for, and the URL patterns they open. A site with verified links but no card still yields one **link capability per app**: open `https://<host><path>` in that app, with a `path` argument and unknown effects. It describes what the site vouches for; it runs only on a paired device that has the app (draft 0.2).

The rules of the source documents apply: HTTPS, no redirects, HTTP 200 only, `application/json` for assetlinks.

### 4.2 From the device

After pairing (§6.1) the bridge sends its cards with `mobile/announce`. This is the main path: it works for apps with no website and for functions the website does not list.

### 4.3 Verifying the app's identity

For each host in a card's `domains`, the gateway fetches that host's documents and sets the card's trust:

- Android: verified when `assetlinks.json` has a statement with relation `delegate_permission/common.handle_all_urls`, `target.namespace = "android_app"`, `target.package_name = app.id`, and, if the card lists `signingCertSha256`, at least one fingerprint in common.
- iOS: verified when `apple-app-site-association` lists `app.id` in some `applinks.details[].appIDs` (or the older `appID`).
- `verified` if every listed domain verifies, `unverified` if any does not, `unclaimed` if `domains` is empty.

Trust is shown to the user and to agents. It is not by itself a reason to refuse: a paired device is already trusted by its owner. A gateway MUST NOT run a `deeplink` binding whose host is not a verified domain of that card.

```mermaid
sequenceDiagram
  participant B as Bridge (app)
  participant H as Gateway hub
  participant W as notes.example
  B->>H: mobile/announce {cards}
  H->>W: GET /.well-known/assetlinks.json
  W-->>H: [{relation, target{package_name, sha256_cert_fingerprints}}]
  H->>H: package + fingerprint match → verified
  H-->>B: {accepted: [{appRef, trust: "verified", functions: 2}]}
  Note over H: card functions become UnionCapabilities<br/>id = android:com.example.notes#createNote
```

## 5. Normalization

Every card function becomes a `UnionCapability`:

| `UnionCapability` | From |
|---|---|
| `id` | capability ID (§2) |
| `name` | `title` or `id` |
| `description` | `description` |
| `input_schema`, `output_schema` | `inputSchema`, `outputSchema` |
| `changes` | `effects.changes`; absent → `:unknown` |
| `read_only` | `changes == "none"` |
| `open_world` | `effects.openWorld` |
| `tags` | `["mobile", platform, binding kind]` |
| `source` | `%{protocol: :uapg_mobile, endpoint: device id or card URL, native: function}` |

From there the existing converters apply, so a phone's function is also an MCP tool or an A2A skill.

## 6. Transport and methods

JSON-RPC 2.0 over HTTPS `POST {gateway}/uapg/mobile/rpc`, `Content-Type: application/json`. One request per HTTP request. The device always initiates.

Authentication: `Authorization: Bearer <device token>` on every method except `mobile/pair`. A device that sent a `publicKey` at pairing ("key-bound") MUST also send a `DPoP` header carrying a request proof (§8.2) on every authenticated request; the gateway rejects a key-bound device's request without a valid, unused proof with -32001. A token alone is then useless to a thief.

Errors use JSON-RPC error objects. Codes:

| Code | Meaning |
|---|---|
| -32001 | unauthorized (missing, unknown or revoked token) |
| -32002 | pairing code invalid, used or expired |
| -32003 | card rejected (see `data.reasons`) |
| -32004 | unknown invocation, or not this device's |
| -32005 | invalid status transition |
| -32006 | agent failed or unknown (`mobile/agent.send`) |
| -32007 | approval receipt required, invalid, or not matching the reported status (§8.2) |
| -32008 | app attestation required or failed (§8.3; draft 0.3) |
| -32602 | invalid params (JSON-RPC) |

### 6.1 `mobile/pair`

The gateway owner creates a one-time pairing code (shown as text or QR in the gateway's UI, e.g. llm-os admin). The user types or scans it into the app.

```json
{"jsonrpc":"2.0","id":1,"method":"mobile/pair",
 "params":{"code":"K7M2-QX9P","device":{"name":"Pixel 9","platform":"android"},
  "publicKey":{"kty":"OKP","crv":"Ed25519","x":"..."}}}
→ {"jsonrpc":"2.0","id":1,"result":{"deviceId":"dev_...","token":"...","keyBound":true,"pollWaitMs":25000}}
```

`publicKey` (OPTIONAL, draft 0.2) is a public JWK: `EC` `P-256` (ES256; Android Keystore, Secure Enclave) or `OKP` `Ed25519` (EdDSA). Private members (`d`) MUST NOT be sent; a gateway keeps only the public members. `keyBound` tells the device whether the gateway bound the token to that key.

Codes are single use, expire (default 10 minutes), are case-insensitive and ignore dashes and spaces, and are kept and looked up only as SHA-256 hashes. The token is shown once; the gateway stores only its SHA-256. Failed attempts are limited per peer address, with a higher gateway-wide cap (§8.1).

Draft 0.3 adds two OPTIONAL params and one result member:

- `app`: the app ref the bridge speaks for (`android:<package>` or `ios:<TeamID.bundleID>`).
- `attestation`: platform evidence that this app registered `publicKey` for this code (§8.3). It requires `publicKey` and `app`.
- `result.attestation`: what the gateway recorded, `{"status":"verified","format":"android-key","level":"tee"}` or `{"status":"failed","reason":"untrusted_root"}`, or `null` when nothing was sent. Under a `required` policy a missing or failing attestation is error -32008 instead.

**Re-pairing.** The owner can create a code for an existing device id (the reference hub's `create_pairing(hub, device_id: id)`). Pairing with it keeps the device id, its cards and its tasks, and replaces the token and key; the old token stops working. Use it when the device lost its key (reinstall, new phone with restored data) and cannot rotate (§6.6).

### 6.2 `mobile/announce`

`params: {"cards": [card, ...]}` → `result: {"accepted": [{"appRef", "trust", "functions", "signedBy", "attested"}], "rejected": [{"appRef", "reasons"}]}`. `signedBy` (draft 0.3) is the verified signer DID or `null` (§3.2). `attested` (draft 0.3) is true when the device's attestation names this app (for Android, also one of the card's `signingCertSha256`); under a `required` policy a card that is not attested is rejected with reason `not_attested`. A later announce for the same `appRef` replaces the earlier card. If no card is accepted and at least one is rejected, the response is error -32003 with the same object as `data`. Each entry of `reasons` is a short snake_case string (as in the examples above), not an implementation's error term, so devices can match on it.

### 6.3 `mobile/poll`

`params: {"waitMs": 0..25000}` → `result: {"invocations": [Invocation, ...]}`. The gateway holds the request open up to `waitMs` until at least one invocation is ready. A device holds at most two polls at once; a third releases the oldest with an empty list. Invocation:

```json
{"invocationId":"inv_...","appRef":"android:com.example.notes","function":"createNote",
 "arguments":{"title":"Milk"},"argumentsHash":"3q2-...","confirmation":"device",
 "deadline":"2026-12-19T13:00:00Z","approvedBy":"gateway"}
```

`url` is present for `deeplink` bindings and `open-link` invocations: the expanded, checked URL the bridge opens. `argumentsHash` (draft 0.2) is base64url SHA-256 of the canonical JSON of `arguments` (object keys sorted by code point, no whitespace, JSON string escaping); the bridge MUST recompute it before signing a receipt. `confirmation` is the card's value for the function (`none` or `device`).

Besides the functions in the card, draft 0.2 lets an agent invoke two derived targets on a paired device:

- `open-link:<host>` with `{"path": "/..."}`: open `https://<host><path>` in the app. Allowed only when the app's trust for that host is `verified` (§4.3). `path` MUST start with `/`, MUST NOT start with `//`, and MUST NOT contain `\`, CR or LF. Effects are unknown, so the gateway's approval applies.
- `agent:<id>` with a message (`{"role":"user","parts":[{"text":"..."}]}`): deliver a message to an agent the card lists in `agents`. Effects are unknown, so the gateway's approval applies. `approvedBy` is `null` when no approval was needed. A bridge MUST NOT run an invocation after its `deadline`, and MUST NOT run one for a function its card does not declare.

### 6.4 `mobile/update`

`params: {"invocationId", "status", "result"?, "error"?, "message"?, "receipt"?}` with `status` one of `working`, `input_required`, `completed`, `failed`, `rejected`. `result` is the function's output (JSON); `error` is `{"code", "message"}`; `message` is what the app asks the user (for `input_required`); `receipt` (draft 0.2) is the signed approval receipt (§8.2). A key-bound device that completes a `confirmation: "device"` invocation MUST include an `approved` receipt (in this update, or in an earlier `working` update for the same invocation). An `approved` receipt may accompany `working` or `completed`, a `declined` one only `rejected`; a device without a key MUST NOT send receipts. Otherwise the gateway answers -32007 and the invocation stays as it was.

### 6.5 Agent messages (draft 0.2)

The other direction: the app, or an agent inside it, talks to an agent the gateway hosts (for example an llm-os model).

- `mobile/agent.list` → `result: {"agents": [{"id", "description"}]}`.
- `mobile/agent.send` with `params: {"agent", "message", "contextId"?, "history"?}`. `message` is an A2A-shaped message, `{"role":"user","parts":[{"text":"..."}]}`; at least one text part is required. `history` is earlier messages of the same conversation, which the device keeps (a gateway uses at most the last 20). → `result: {"message": {"role":"agent","parts":[{"text":"..."}]}, "contextId"}`. An unknown agent, or one that fails, gives -32006.

By default the reply is synchronous: one request, one answer. A gateway agent that needs to call back into the device does so with an ordinary invocation, which goes through the same approval rules. The reference gateway's agent adapter speaks the OpenAI-compatible `POST /v1/chat/completions` that llm-os exposes.

**Streaming (draft 0.3).** A device that sends `"stream": true` in the params and `Accept: text/event-stream` on the request gets the reply as server-sent events: zero or more notifications

```
data: {"jsonrpc":"2.0","method":"mobile/agent.delta","params":{"text":"Hel","contextId":"c1"}}

```

followed by one event carrying the ordinary JSON-RPC response (`result` with the whole message, or `error`), after which the gateway closes the stream. The deltas concatenated equal the final message text. Without the `Accept` header the gateway ignores `stream` and answers with plain JSON, so a device can always send it. The request is authenticated and proven exactly like any other (§8.2); only the response is streamed. An agent that cannot stream sends its whole reply as one delta. The reference adapter streams from an OpenAI-compatible server (`"stream": true`, `data:` lines up to `[DONE]`). If the agent's own source ends before the reply is complete (for an OpenAI-compatible server: no `[DONE]` and no `finish_reason`), the final event is an `error` (-32006), not a `result`, and the deltas already sent are not a whole message. If the device closes the stream, the gateway stops the agent's work.

### 6.6 `mobile/key.rotate` (draft 0.3)

Replaces the device key without re-pairing. The request is an ordinary authenticated request, so it carries a DPoP proof made with the **old** key (or only the token, for a device that had no key). Params:

```json
{"publicKey": {"kty":"EC","crv":"P-256","x":"...","y":"..."},
 "keyProof": "<compact JWS>",
 "app": "android:com.example.notes", "attestation": {...}}
→ {"token": "...", "keyBound": true, "attestation": {"status": "verified", ...}}
```

`keyProof` is a JWS signed with the **new** key, header `typ: "uapg-key-rotate+jwt"`, `alg` as in §8.2 and `jwk` equal to `publicKey`, with claims `deviceId`, `jkt` (RFC 7638 thumbprint of the old key, or `null` if the device had none) and `iat` (within ±60 s). The two signatures together show that whoever held the old key also holds the new one. The gateway returns a new token; the old token and key stop working at once, and later proofs MUST use the new key.

`app` and `attestation` work as at pairing, with purpose `rotate` (§8.3). A device that was attested as one app stays that app: the gateway checks new evidence against the app it recorded, ignoring `app`. Under a `required` policy rotation without passing evidence is -32008. An invalid `keyProof` is -32001.

### 6.7 `mobile/bye`

Revokes the token and drops the device's cards. Pending invocations become `canceled`.

### 6.8 Local transport (informative)

When the gateway runs on the same device (an on-device agent host), the same JSON-RPC MAY run over loopback HTTP bound to `127.0.0.1` or over platform IPC (an Android bound service, an iOS App Group container). Pairing still applies: loopback is reachable by every app on the device.

## 7. State model

An invocation is a `UnionTask`.

```mermaid
stateDiagram-v2
  [*] --> created: invoke (arguments valid)
  created --> waiting_user: needs approval (irreversible / unknown)
  created --> running: queued (none / reversible)
  waiting_user --> running: approved → queued
  waiting_user --> rejected: denied
  running --> running: delivered by mobile/poll, working
  running --> waiting_user: input_required (device asks user)
  waiting_user --> running: working
  running --> completed: completed
  running --> failed: failed
  running --> rejected: rejected (user declined on device)
  waiting_user --> canceled: deadline passed / bye
  running --> canceled: deadline passed / bye
  completed --> [*]
  failed --> [*]
  rejected --> [*]
  canceled --> [*]
```

`created` lasts only while the gateway checks the call. A queued invocation is `running` with a separate "delivered" flag; this keeps `UnionTask`'s transitions (no way back to `created`) and matches A2A, where an accepted task is `WORKING` before any worker picks it up.

| Device `status` | `UnionTask` state | A2A 1.0 | MCP tasks ext. | AG-UI |
|---|---|---|---|---|
| (queued or delivered) | `running` | `TASK_STATE_WORKING` | `working` | run started |
| `working` | `running` | `TASK_STATE_WORKING` | `working` | — |
| `input_required` | `waiting_user` | `TASK_STATE_INPUT_REQUIRED` | `input_required` | interrupt `input_required` |
| gateway approval pending | `waiting_user` | `TASK_STATE_INPUT_REQUIRED` | `input_required` | interrupt `tool_call` |
| `completed` | `completed` | `TASK_STATE_COMPLETED` | `completed` | success |
| `failed` | `failed` | `TASK_STATE_FAILED` | `failed` | `RUN_ERROR` |
| `rejected` | `rejected` | `TASK_STATE_REJECTED` | `failed` | `RUN_ERROR` |
| deadline / bye | `canceled` | `TASK_STATE_CANCELED` | `cancelled` | cancelled |

Platform errors map to `failed` with `error.code`: AppFunctions `AppFunctionInvalidArgumentException` → `invalid_argument`, `AppFunctionElementNotFoundException` → `not_found`, a disabled function → `disabled`; App Intents errors → `intent_error`.

HITL: a capability whose `changes` is `irreversible` or unknown waits for approval at the gateway before it is queued (same rule as every UAPG capability, docs/PRD.md FR-4); `none` and `reversible` go straight to the queue. `confirmation: "device"` adds the app's own prompt on the phone; the two are independent.

```mermaid
sequenceDiagram
  participant A as Agent (llm-os)
  participant H as Gateway hub
  participant U as Owner (approval queue)
  participant B as Bridge (app)
  A->>H: invoke android:com.example.notes#createNote {title}
  H->>H: validate args against inputSchema
  H-->>A: UnionTask waiting_user (changes = irreversible)
  U->>H: approve
  B->>H: mobile/poll
  H-->>B: invocation (approvedBy: gateway)
  B->>B: requestConfirmation / user control, run AppFunction
  B->>H: mobile/update completed {noteId}
  H-->>A: UnionTask completed
```

## 8. Security

### 8.1 Base rules

- Pairing codes: at least 40 bits of entropy, single use, short expiry, stored hashed; failed pairing attempts are rate limited per peer address, with a gateway-wide cap (the reference implementation: 10 per minute per peer, 100 per minute in total).
- Device tokens: 256-bit random, stored hashed, revocable (`mobile/bye`, or by the owner).
- A gateway only invokes functions that the invoking device announced, with arguments that validate against `inputSchema` (type, `required`, `properties`, `enum`, `additionalProperties: false` at minimum).
- One device cannot read, update or cancel another device's invocations.
- `deeplink` bindings: `https` only, host in the card's verified `domains`, values percent-encoded. No other schemes (prevents a card from turning the gateway into an opener of arbitrary intents).
- Results of `personalData` functions are not logged by the gateway.
- Every invocation has a deadline (default 2 minutes); the bridge drops expired ones. Finished invocations are kept for a bounded time (reference: 10 minutes), and a device holds a bounded number of polls.

### 8.2 Device keys (draft 0.2)

**Request proofs.** A key-bound device sends `DPoP: <compact JWS>` on every authenticated request. The proof follows OAuth DPoP ([RFC 9449](https://www.rfc-editor.org/rfc/rfc9449)) with one added claim:

| Part | Value |
|---|---|
| header `typ` | `dpop+jwt` |
| header `alg` | `ES256` (signature is raw `r‖s`, 64 bytes) or `EdDSA` |
| header `jwk` | the public key sent at pairing; MUST equal it |
| `htm` | `POST` |
| `htu` | the RPC URL without query and fragment, as the gateway is reached (a gateway behind a proxy is configured with its public URL) |
| `iat` | seconds; within ±60 s of the gateway's clock |
| `jti` | 8 to 128 characters, unique; the gateway remembers used values for the `iat` window and rejects a repeat |
| `ath` | base64url SHA-256 of the bearer token |
| `bh` | base64url SHA-256 of the exact HTTP request body (UAPG addition, so a proof cannot be moved to another body) |

**Approval receipts.** When a function has `confirmation: "device"`, the bridge asks the user before running it and signs the answer with the same key: a compact JWS with header `typ: "uapg-receipt+jwt"` and claims `{invocationId, argumentsHash, decision: "approved"|"declined", iat}`. The gateway checks the signature against the device's key, that `invocationId` and `argumentsHash` match the invocation it queued, that `iat` is no older than 10 minutes, and that `decision` agrees with the status reported. It keeps the verified receipt with the invocation, so an audit log shows that a person on that device approved those exact arguments, not just that the app said so.

What this does not give: it proves the key, not the app. A rooted phone or a modified bridge holding the key can sign anything. App attestation (§8.3) closes part of that gap.

```mermaid
sequenceDiagram
  participant B as Bridge (key in Keystore / Secure Enclave)
  participant H as Gateway hub
  B->>H: mobile/pair {code, publicKey}
  H-->>B: {token, keyBound: true}
  B->>H: mobile/poll + Authorization: Bearer t + DPoP: proof(htm, htu, ath, bh, jti)
  H->>H: verify signature, key, ath, bh, iat window, jti unused
  H-->>B: invocation {arguments, argumentsHash, confirmation: device}
  B->>B: ask user; recompute argumentsHash
  B->>H: mobile/update completed + receipt{invocationId, argumentsHash, decision: approved}
  H->>H: verify receipt, store with task
```

### 8.3 App attestation (draft 0.3)

A device key (§8.2) shows that requests come from the device that paired. Attestation adds evidence from the platform that this key was registered by a genuine build of a named app, on a device the platform vouches for. It is sent once, at pairing (§6.1) and at key rotation (§6.6), as `attestation: {"format": ..., ...}`.

**Challenge.** All formats sign the same statement, computed by both sides without an extra round trip:

```
challenge = SHA-256("uapg-attest-v1" || 0x00 || purpose || 0x00 || binding [|| 0x00 || jkt])
```

- `purpose` is `pair` or `rotate`.
- `binding` for `pair` is the lowercase hex SHA-256 of the normalized pairing code (uppercase, without dashes and spaces): the code is the gateway's one-time value, and the device never sends it in clear twice. For `rotate`, `binding` is the device id.
- `jkt` is the RFC 7638 thumbprint of the device key being registered. It is **left out for `android-key`**: Keystore takes the challenge when it generates the key, before the key and its thumbprint exist, and there the attested key is the device key itself. App Attest and Play Integrity attest something else, so their challenge names the device key.

**Formats.**

| `format` | Evidence | The gateway checks |
|---|---|---|
| `android-key` | `chain`: the Keystore certificate chain of the device key, leaf first, base64 DER ([key attestation](https://developer.android.com/privacy-and-security/security-key-attestation)) | each certificate signed by the next, all valid now, none revoked (Google's status list); the root is a Google key attestation root; the leaf key equals `publicKey`; the `KeyDescription` extension (1.3.6.1.4.1.11129.2.1.17) has `attestationChallenge` = challenge, a security level of TrustedEnvironment or StrongBox, `attestationApplicationId` naming the package (and, if the policy lists them, an allowed signing certificate digest), and a `rootOfTrust` with a locked bootloader and verified boot |
| `apple-appattest` | `keyId`, `attestation` (base64 CBOR) from `DCAppAttestService.attestKey(_:clientDataHash:)` with `clientDataHash` = SHA-256(challenge) ([validating apps](https://developer.apple.com/documentation/devicecheck/validating-apps-that-connect-to-your-server)) | `fmt` `apple-appattest`; the `x5c` chain to Apple's App Attestation Root CA; nonce extension 1.2.840.113635.100.8.2 = SHA-256(authData ‖ clientDataHash); `keyId` = SHA-256 of the credential public key; `rpIdHash` = SHA-256 of `<TeamID>.<bundleID>`; counter 0; AAGUID `appattest` or `appattestdevelop` as the policy allows |
| `play-integrity` | `token` from a standard Play Integrity request with `requestHash` = base64url(challenge) ([standard requests](https://developer.android.com/google/play/integrity/standard)) | after decoding: `requestDetails.requestHash` and `requestPackageName`, `appIntegrity.appRecognitionVerdict` `PLAY_RECOGNIZED`, `deviceIntegrity` with `MEETS_DEVICE_INTEGRITY` ([verdicts](https://developer.android.com/google/play/integrity/verdicts)) |

Play Integrity tokens can only be decoded by Google's `decodeIntegrityToken`, called with a service account of the app's Cloud project (or by the app's own key, for locally decrypted tokens). A gateway that accepts this format is configured with a decoder by its owner; the reference implementation takes a function and creates no credentials.

**Policy.** The gateway owner chooses a mode:

- `off` (default): evidence is ignored.
- `optional`: evidence is verified and the result recorded (shown in `result.attestation` and the owner's device list), but never blocks.
- `required`: pairing and key rotation fail with -32008 without passing evidence, and the device's cards for any app other than the attested one are rejected (`not_attested`).

The owner can also restrict which apps pass (app ref → allowed signing certificate digests), accept Android software-level attestation (off by default: emulators and some devices attest in software under a non-Google root), relax the verified-boot check, and choose the App Attest environment.

**What it does not give.** Attestation is checked once per key. A device compromised after pairing keeps its key. A trusted root says the platform vouches for the device at that time, not that it still does; a gateway that needs fresher assurance asks for re-pairing. Android key attestation roots change (Google publishes a list; the reference gateway vendors the RSA root and the EC "Key Attestation CA1"; the post-quantum root is skipped until the runtime can read ML-DSA certificates).

```mermaid
sequenceDiagram
  participant A as App + bridge
  participant P as Platform (Keystore / App Attest)
  participant H as Gateway hub
  A->>A: challenge = H("uapg-attest-v1", "pair", H(code) [, jkt])
  A->>P: create key with challenge (Android) / attestKey(clientDataHash) (iOS)
  P-->>A: certificate chain / attestation object
  A->>H: mobile/pair {code, publicKey, app, attestation}
  H->>H: recompute challenge; verify chain to platform root, app id, key
  H-->>A: {token, keyBound, attestation: {status: verified, format, level}}
```

## 9. Relation to existing protocols

- **MCP**: a gateway MAY expose paired-device capabilities as MCP tools. `effects.changes` maps to `readOnlyHint` only for `none` (MCP has no "reversible", see docs/upstream-proposals/mcp.md MCP-1).
- **A2A**: as skills of the gateway's Agent Card. A2A push notifications need a client webhook, which a phone cannot host; this extension's poll is the workaround (docs/upstream-proposals/a2a.md A2A-3, draft).
- **AI Catalog**: the card media type is a third-party entry type (docs/upstream-proposals/ai-catalog.md AIC-2, draft). Card signatures (§3.2) reuse its `did-web-v1` trust profile.
- **Poppy**: `effects.changes` uses Poppy's `scope_hints.changes` scale on purpose.

## 10. Open questions

- Push wake-up (FCM/APNs) so a bridge need not poll while the app is in the background. Needs push credentials, which this project does not create.
- Whether a gateway on the device should speak to AppFunctions directly when it is itself a privileged assistant.
- Per-request App Attest assertions (`generateAssertion`) instead of one attestation per key; Play Integrity on every sensitive call.
- Signed cards with keys other than P-256 (`did-web-v1` allows more), and caching of `did.json` with revocation.
- Streaming the other way (an on-device agent's reply to a gateway agent), and cancelling a stream.
- Testing App Attest and hardware Keystore attestation on real devices: simulators and emulators cannot produce a trusted chain.
