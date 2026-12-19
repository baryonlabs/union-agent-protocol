# AI Catalog — upstream proposals

Process: GitHub issues and discussions on `Agent-Card/ai-catalog`; the spec is a v1.0 release candidate and asks for implementation feedback (`upstream/ai-catalog/README.md`).

## AIC-1: entry types for Poppy and UCP discovery documents — `draft`

**Problem.** A site that speaks several agent protocols publishes several well-known documents: `/.well-known/ai-catalog.json`, `/.well-known/poppy.json` (Poppy 1.0 §3), `/.well-known/ucp` (UCP business profile), `/.well-known/agent-card.json`. The catalog's registered types cover MCP Server Cards, A2A Agent Cards and agent skills/plugins, but not Poppy or UCP documents, so a client still needs one request per protocol.

**Evidence.** `upstream/ai-catalog/specification/ai-catalog.md`, "Integrated Ecosystem & Third-Party Types" (lines ~296–304). UAPG `Uapg.Discovery` probes six well-known URLs in parallel for this reason.

**Proposal.** Register (or list as recognized third-party types) media types for a Poppy `poppy.json` and a UCP profile, so one catalog fetch can point at all of a site's agent entry points. Coordination with the Poppy and UCP maintainers needed on the media type names; Poppy 1.0 §3 also requires the document to be served at its well-known path for the domain binding to hold, so a catalog entry could only point there, not replace it.

## AIC-2: an entry type for mobile app capability cards — `draft`

**Problem.** An AI Catalog lists MCP servers, A2A agents and agent skills, all reached over the network. A site whose main way to act for users is its mobile app (functions registered as Android AppFunctions or iOS App Intents) has no entry type to say "my app on your phone can do these things", and nothing connects that claim to the app identity the site already publishes in `/.well-known/assetlinks.json` and `/.well-known/apple-app-site-association`.

**Evidence.** `upstream/ai-catalog/specification/ai-catalog.md` "Integrated Ecosystem & Third-Party Types" (lines ~296–305) lists only network-reachable types. UAPG's Mobile Extension defines `application/vnd.uapg.mobile-app-card+json` and verifies the card's app against the site's link documents (`spec/mobile/README.md` §3, §4.3; `Uapg.Mobile.Links.verify/2`, tested in `test/uapg/mobile/links_test.exs`).

**Proposal.** List a mobile app card type as a recognized third-party type, or define a generic `application/mobile-app-capabilities+json` with: platform app identity (Android package + signing-cert SHA-256, iOS `<TeamID>.<bundleID>`), declared functions with JSON Schema input, and the rule that a consumer verifies the identity against the publishing host's link documents. UAPG would rename its type to whatever is agreed.
