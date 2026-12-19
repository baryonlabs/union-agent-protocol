# AI Catalog — upstream proposals

Process: GitHub issues and discussions on `Agent-Card/ai-catalog`; the spec is a v1.0 release candidate and asks for implementation feedback (`upstream/ai-catalog/README.md`).

## AIC-1: entry types for Poppy and UCP discovery documents — `draft`

**Problem.** A site that speaks several agent protocols publishes several well-known documents: `/.well-known/ai-catalog.json`, `/.well-known/poppy.json` (Poppy 1.0 §3), `/.well-known/ucp` (UCP business profile), `/.well-known/agent-card.json`. The catalog's registered types cover MCP Server Cards, A2A Agent Cards and agent skills/plugins, but not Poppy or UCP documents, so a client still needs one request per protocol.

**Evidence.** `upstream/ai-catalog/specification/ai-catalog.md`, "Integrated Ecosystem & Third-Party Types" (lines ~296–304). UAPG `Uapg.Discovery` probes six well-known URLs in parallel for this reason.

**Proposal.** Register (or list as recognized third-party types) media types for a Poppy `poppy.json` and a UCP profile, so one catalog fetch can point at all of a site's agent entry points. Coordination with the Poppy and UCP maintainers needed on the media type names; Poppy 1.0 §3 also requires the document to be served at its well-known path for the domain binding to hold, so a catalog entry could only point there, not replace it.
