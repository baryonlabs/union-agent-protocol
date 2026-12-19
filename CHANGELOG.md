# Changelog

All notable changes to this project are recorded here. Versions follow [Semantic Versioning](https://semver.org/); before 1.0 a minor version may break things.

Tags and GitHub Releases are made only on commits merged to `main`, on the owner's instruction. A version listed here without a tag is not released yet.

## [Unreleased]

## [0.2.0] - unreleased (mobile extension, cycle 1)

### Added

- Research: how mobile apps expose functions and agents today (Android AppFunctions, App Actions, iOS App Intents, Universal Links / App Links, MCP and A2A on mobile), checked against primary sources (`docs/research.md`, second part).
- Spec: UAPG Mobile Extension draft 0.1 (`spec/mobile/README.md`) and the Mobile App Card JSON Schema.
- Design: `docs/architecture.md` §6, cycle record `docs/mobile/cycles.md`.

## [0.1.0] - 2026-12-19 (`6f5a498`, PR #1; not tagged yet)

### Added

- Verified protocol research, upstream submodules, PRD and architecture.
- `Uapg.Discovery` (Poppy, AI Catalog, A2A, UCP, MCP, OpenAPI probes, TTL cache), `Uapg.Model.UnionTask`, `Uapg.Model.UnionCapability`, `Uapg.Convert.McpA2a`.
