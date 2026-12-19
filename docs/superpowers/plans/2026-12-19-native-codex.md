# BotLoft native Codex migration — read-only foundation

Approved boundary: BotLoft owns Agent sessions, history presentation and phone sync. Link Harness retains computer-operation MCP tools. This patch neither launches Codex nor calls Link Harness.

1. Create a main-process Codex thread reader whose only transport operations are the official `thread/list` and metadata-only `thread/read`. Inject the transport so tests run without a Codex process, credentials or quota. Create one reader per authenticated transport and explicitly selected project. Preserve native thread IDs and reject unlisted or mismatched IDs.
2. Prove cursor handling, page size, missing or invalid responses and project isolation with synthetic fixtures. No filesystem scan, raw transcript import, IPC, mobile endpoint, or renderer changes in this slice.
3. Next branch: bind the supported local Codex transport and a read-only account/project chooser to BotLoft's own session model. Keep visibility opt-in and do not publish local path or unavailable state as a successful empty list.
4. Next: bounded timeline and live updates, then controlled resume/send and writer handoff. Verify on one explicitly chosen Eddy thread before disabling the old route. Link Harness stays installed and unchanged until acceptance.

Protocol reference: https://github.com/openai/codex/blob/main/codex-rs/app-server/README.md
