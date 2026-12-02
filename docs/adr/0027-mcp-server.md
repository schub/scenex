# 0027. An MCP server lets agents author scenarios and observe live shows

- **Status:** Accepted
- **Date:** 2026-12-02

## Context

Building a scenario is a lot of clicking: values, groups, timeline elements,
options, effects, endings, each in several languages. An AI agent could draft
and rebalance a scenario, but today the only way in is the browser UI. The
[Model Context Protocol](https://modelcontextprotocol.io) is the common way to
give an agent (Claude, Cursor, ChatGPT) tools against a system.

Two things make this an architecture decision rather than a feature: it is a
new way into the system with its own authentication, and agents acting in a
live session collide with [0006](0006-system-proposes-gm-disposes.md) and
[0007](0007-manual-before-automatic.md) — the GM triggers every beat and makes
every final call.

The typical author is a theatre maker using Claude Desktop, not a developer.
Connecting must not involve editing config files or installing Node, and the
author must be able to say exactly which scenarios an agent may touch.

## Decision

Add an MCP server to Scenex, in two phases.

**Inside the Phoenix app**, as a Streamable HTTP endpoint (e.g. `/mcp`), not
a separate service. Tools are thin wrappers over `Scenex.Authoring` and
`Scenex.Play`, so authorization (`can_edit?/2`, `get_user_role/2`) and the
invariants hold unchanged. A separate process writing to Postgres would
bypass both, and could not reach running sessions, which live in the app's
session processes.

### Access: one connection, per-scenario grants

- **OAuth from the start**, following the MCP authorization spec, so Claude
  Desktop (and other connector clients) connect by pasting the Scenex URL: the
  browser opens, the author logs in to Scenex and approves. Scenex is its own
  authorization server — it already has the users and the login.
- **Personal access tokens** for clients that take a header (Claude Code,
  Cursor, scripts): created and revoked by a user in their settings, stored
  hashed. Same permission model, no consent page.
- **Every connection (OAuth grant or token) carries a per-scenario table**:
  *no access*, *read* (read and simulate), or *write* (read and edit) — set on
  the consent page and changeable at any time under **Settings → Connected
  apps**, effective immediately; revoking cuts the connection.
  - A connection never gets more than its user: the effective permission is
    the stricter of the user's role on the scenario and the grant.
    *No access* means the scenario does not exist for the agent — it isn't
    even listed.
  - **"May create new scenarios"** is a separate switch. A scenario the
    connection creates belongs to its user, as if created in the UI, and is
    writable for that connection.
  - Scenarios shared with the user later start at *no access* for existing
    connections.
  - Phase 2 adds a fourth level per scenario: *read + watch live sessions*.

### Phase 1 — authoring

- **One tool per entity type** (`upsert_value`, `upsert_group`,
  `upsert_timeline_element`, `upsert_option`, `upsert_ending`, …) plus one
  `delete_entity(type, key)`, every entity identified by its `key`
  ([0023](0023-key-name-title-vocabulary.md)); join tables are written through
  the existing upsert helpers. Typed tools describe their own attributes and
  return precise validation errors; a generic `upsert_entity(type, key,
  attrs)` would leave the agent guessing the shape.
- **`create_scenario`**, behind the "may create" switch. **Deleting a whole
  scenario stays in the UI** — irreversible and owner-only.
- **Read a whole scenario as one document**; no whole-scenario import.
- **Simulate**: run the scenario through `Scenex.Engine.Sim` with given
  picks or a strategy and report where the values, the Overall Index and the
  recommended ending land, so an agent can build, simulate and rebalance in a
  loop without a live session ([0002](0002-pure-engine.md)).
- **Media: links only.** A tool lists the scenario's media with their
  permanent URLs ([0019](0019-permanent-media-urls.md)); uploading stays in
  the UI.
- **Reference material as a tool** (data model, formula and condition syntax,
  localized fields as `locale => string` maps), not only as MCP resources:
  Claude Desktop attaches resources only when the user picks them, so an agent
  would otherwise write formulas without knowing the syntax.

### Phase 2 — observe live shows, never act

An agent may read a running session's snapshot and give recommendations
(which beat next, which ending matches). It issues no `Scenex.Play` commands;
the human GM acts.

## Alternatives considered

- **Separate MCP server against the database or a REST API** — duplicates or
  bypasses authorization; a REST API would have to be built first anyway.
- **Personal access tokens only, OAuth later** — the original proposal. Claude
  Desktop's custom connectors take OAuth, not a pasted token; with tokens only,
  an author would have to edit `claude_desktop_config.json` and run a bridge
  (`mcp-remote`, which needs Node). Too high a bar for the people who author.
- **Broad scopes ("authoring" / "observe")** — a leaked or over-eager
  connection could edit every scenario its user can. Per-scenario grants cost
  one table and answer that directly.
- **A generic `upsert_entity(type, key, attrs)`** — fewer tools, but the agent
  has to know each type's shape and errors get vaguer.
- **Whole-scenario import in one call** — needs key resolution, merge-or-
  replace rules and partial-failure handling: copying
  ([0024](0024-shared-scenario-vs-copies.md)) built a second time. Entity
  tools are enough to draft and rebalance; import can be its own decision.
- **Media upload through MCP** — binaries as base64 in JSON-RPC, size limits,
  for the smallest share of authoring work; the UI uploads in seconds.
- **Agents edit only scenarios a human created** — "draft me a scenario about
  X" is the strongest use; an empty shell made by hand adds friction, not
  safety. The "may create" switch keeps it opt-in.
- **Agents control live sessions** — in rehearsals only, or in live shows when
  the GM delegates. Rejected for now: it is the GM's call by
  [0006](0006-system-proposes-gm-disposes.md), and the event log records no
  actor, so agent-issued events couldn't be told apart from the GM's.

## Consequences

- Scenarios can be drafted, translated and balanced by an agent; the simulate
  tool makes the engine's purity pay off a second time.
- Scenex becomes an OAuth authorization server: consent page, token issue,
  refresh and revocation, the discovery endpoints the MCP spec requires. More
  machinery than tokens alone, built once for every connector client.
- A second way in that must stay in step with the UI: every new authoring
  function needs a tool, or agents fall behind.
- Tokens are a new secret to protect; the per-scenario table limits what a
  leaked one can reach.
- The editor doesn't update live when an agent writes; an open editor tab
  needs a reload.
- No new dependency is decided here. Elixir MCP libraries (Hermes MCP, Anubis
  MCP) are young; the protocol is small JSON-RPC, so a hand-written endpoint is
  a real option. Choose when implementing — likewise for the OAuth pieces.
- Revisit live control if a real need appears; it would need an actor on
  `SessionEvent` first.

## Sources

- Conversation with Markus, 2026-11-10 (proposal).
- Conversation with Markus, 2026-12-01/02 (the open questions — tool
  granularity, import, media, creating scenarios, access — answered from the
  author's point of view in Claude Desktop; per-scenario read/write grants are
  Markus' requirement), [#3](https://github.com/schub/scenex/issues/3).
- `lib/scenex/authoring.ex`, `lib/scenex/play.ex`, `lib/scenex/engine/sim.ex`,
  `priv/repo/balance_mars_colony.exs` (balance loop an agent would replace).
