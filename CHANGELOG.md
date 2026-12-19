# Changelog

All notable changes to this project are recorded here. Versions follow [Semantic Versioning](https://semver.org/); before 1.0 a minor version may break things.

Tags and GitHub Releases are made only on commits merged to `main`, on the owner's instruction. A version listed here without a tag is not released yet.

## [Unreleased]

## [0.2.0] - unreleased (mobile extension, cycle 1)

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
