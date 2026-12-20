# Union Agent Protocol

Union Agent Protocol Gateway (UAPG): one bridge across agent protocols (MCP, A2A, AG-UI and others), with each upstream protocol tracked as a remote so changes can be followed and improvements proposed back.

Status: early. An Elixir library with discovery, translation, and a first mobile driver (the Mobile Extension hub and endpoint).

## What is here

| Path | What |
|---|---|
| `lib/` | The Elixir library (`:uapg`): discovery, normalized models, MCP ↔ A2A translation |
| `upstream/` | Each upstream protocol repository as a git submodule, pinned to a commit ([manifest](upstream/manifest.tsv)) |
| `scripts/sync-upstreams.sh` | Shows what changed upstream since the pinned commit; `--apply` moves the pins |
| `docs/research.md` | Every protocol claim checked against primary sources (Korean) |
| `docs/PRD.md`, `docs/architecture.md` | Requirements and Mermaid diagrams (Korean) |
| `docs/licenses.md` | Upstream licenses and the license recommendation for this repository |
| `docs/upstream-proposals/` | Spec gaps found while implementing, with evidence, to propose upstream |
| `spec/mobile/` | UAPG Mobile Extension (draft): this project's own protocol proposal for mobile apps |
| `examples/mobile/` | Dart bridge package, Flutter example app, development gateway, end-to-end scripts |
| `CHANGELOG.md` | Versions |

Tracked upstreams: [MCP](https://github.com/modelcontextprotocol/modelcontextprotocol) (+ [Server Card extension](https://github.com/modelcontextprotocol/ext-server-card)), [A2A](https://github.com/a2aproject/A2A), [AG-UI](https://github.com/ag-ui-protocol/ag-ui), [A2UI](https://github.com/a2ui-project/a2ui), [UCP](https://github.com/Universal-Commerce-Protocol/ucp), [AP2](https://github.com/google-agentic-commerce/AP2), [Poppy (Personal Agent Protocol)](https://github.com/personal-agent-protocol/personal-agent-protocol), [AI Catalog](https://github.com/Agent-Card/ai-catalog).

## Library

```elixir
# mix.exs
{:uapg, github: "baryonlabs/union-agent-protocol"}
```

```elixir
{:ok, result} = Uapg.discover("https://shop.example")
Uapg.Discovery.Result.protocols(result)
#=> [:poppy, :ai_catalog, :a2a, :mcp]

{skill, lossy} = Uapg.Convert.McpA2a.mcp_tool_to_a2a_skill(mcp_tool)
```

- `Uapg.Discovery` probes `/.well-known/assetlinks.json`, `/.well-known/apple-app-site-association` (mobile apps a site vouches for), `/.well-known/poppy.json`, `/.well-known/ai-catalog.json` (and the MCP Server Cards and A2A cards it lists), `/.well-known/agent-card.json`, `/.well-known/ucp`, MCP `server/discover` (falling back to `initialize` for pre-2026-07-28 servers) and `/openapi.json`, all in parallel, with a TTL cache.
- `Uapg.Model.UnionTask` is one task state machine mapped to A2A 1.0 task states, MCP 2026-07-28 results and the tasks extension, and AG-UI 1.0 run outcomes (interrupts for human-in-the-loop).
- `Uapg.Model.UnionCapability` is the superset of an MCP tool and an A2A AgentSkill, recording what a translation loses.

### Mobile extension

UAPG proposes its own extension for mobile apps: [UAPG Mobile Extension, draft 0.3](spec/mobile/README.md). An outside agent cannot call another app's Android AppFunctions or iOS App Intents through the OS, so a bridge inside the app connects out to the gateway, announces a Mobile App Card, and runs invocations with the app's own rights. The card's app identity is checked against the site's `assetlinks.json` / `apple-app-site-association`. A device can bind its token to a key, so every request carries a signed proof and every on-phone approval comes back as a signed receipt; the app (or an agent in it) can also talk to an agent the gateway hosts, such as an llm-os model. Draft 0.3 adds app attestation at pairing (Android key attestation, App Attest, Play Integrity), key rotation, cards signed by the app's website (AI Catalog's `did-web-v1` profile), and streamed agent replies. To try it end to end with a Dart bridge or the Flutter example app, see [examples/mobile](examples/mobile/README.md); for a step-by-step walk-through (gateway, command-line device, Android emulator, iOS simulator), see the [hands-on guide](docs/hands-on/README.md) (Korean). Measurements of the gateway, on a laptop and inside llm-os, are in [bench/](bench/README.md).

```elixir
# in your supervision tree
{Uapg.Mobile.Hub, name: MyApp.MobileHub}
# the endpoint bridges talk to (needs :plug)
forward "/uapg/mobile/rpc", to: Uapg.Mobile.Plug, init_opts: [hub: MyApp.MobileHub]

{:ok, code} = Uapg.Mobile.Hub.create_pairing(MyApp.MobileHub)   # show to the user
Uapg.Mobile.Hub.capabilities(MyApp.MobileHub)                    # phone functions as UnionCapabilities
{:ok, task} = Uapg.Mobile.Hub.invoke(MyApp.MobileHub, device_id, "android:com.example.notes#createNote", %{"title" => "Milk"})
{:ok, %{state: :completed}} = Uapg.Mobile.Hub.await(MyApp.MobileHub, task.id)
```

The runtime needs nothing beyond OTP (`:httpc`, `:ssl`); `:plug`/`:bandit` are optional, for the mobile endpoint. Tests run against local stub servers:

```sh
mix deps.get && mix test
```

## Relationship to llm-os

[llm-os](https://github.com/hongsw/llm-os) (Asterinas kernel + BEAM/Elixir + llama.cpp) is the first consumer. Its conversational agent will use UAPG as a mix dependency, in the same BEAM, to work with outside MCP servers, A2A agents and Poppy/UCP services, and route approvals through llm-os's existing admin-approval flow. See [docs/architecture.md](docs/architecture.md) §2. llm-os does not ship UAPG in its image yet.

## Upstreams

```sh
git clone --recurse-submodules --shallow-submodules https://github.com/baryonlabs/union-agent-protocol
scripts/sync-upstreams.sh          # report upstream changes since the pinned commits
scripts/sync-upstreams.sh --apply  # move the pins, then review with git diff --submodule=log
```

The submodules are references, not vendored code: their contents stay under their own licenses ([docs/licenses.md](docs/licenses.md)).

## License

Apache-2.0 is the recommended license ([docs/licenses.md](docs/licenses.md)); the final choice is the owner's.

---

한국어 요약: UAPG는 MCP·A2A·AG-UI 등 에이전트 프로토콜을 하나의 인터페이스로 잇는 Elixir 라이브러리다. 각 프로토콜의 공식 저장소를 `upstream/`에 submodule로 고정해 변화를 따라가고, 구현하며 찾은 개선점을 `docs/upstream-proposals/`에 모은다. 첫 소비자는 llm-os다. 검증·설계 문서는 `docs/`에 한국어로 있다.
