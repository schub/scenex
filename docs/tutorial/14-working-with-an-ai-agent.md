# 14. Working with an AI agent

[← Show-day checklist](13-show-day.md) · [Contents](index.md) · [Appendix: Common Ground at a glance →](common-ground.md)

An AI assistant can work on your scenarios with you. Ask it to draft a
first version of a new show, to check whether the numbers are balanced, or
to translate everything into another language. It works with Scenex
directly. You don't copy and paste anything. Then you look at the result in
the editor, as always.

Scenex speaks **MCP** (the *Model Context Protocol*), an open standard that
many AI apps understand. So this isn't tied to one product. Claude, ChatGPT,
Cursor and others can connect the same way. This chapter calls all of them
**agents**.

> 💡 **You stay in charge.** An agent only sees the scenarios you allow, and
> never more than you may do yourself. You can change or withdraw that at
> any time.

## What an agent can do

- **Read** a scenario: its values, groups, beats, options, endings and
  pages, in every language.
- **Write**: create a new scenario, and add or change values, groups, beats,
  options, endings and pages. It can also delete single items. It can't
  delete a whole scenario.
- **Simulate**: play the show through, just like your
  [dry run](09-dry-run.md), as many times as it likes. It can play
  carefully (always the safest option), recklessly (always the riskiest), a
  mix of both, or at random. So it can tell you, for example, "a careful room
  ends at 5.7, a reckless one at 2.2" and point to the options that make the
  difference.
- **Use your media**: it sees the pictures and videos you have uploaded and
  can put them into texts.

What it **can't** do:

- **Upload media.** Upload pictures and videos in the editor. The agent then
  finds them.
- **Touch a performance.** Sessions and the GM console are yours alone.
- **Change who has access.** Sharing a scenario with people stays in
  Scenex.

## Connecting an agent

How you connect depends on the app. There are two ways, and both end up in
the same place: an entry under **Connected apps** in Scenex (top right, next
to *Settings*).

### Way 1: log in (Claude Desktop, ChatGPT and other chat apps)

You give the app one address, the address of your Scenex followed by
**`/mcp`**:

```
https://scenex.org/mcp
```

Then:

1. **Add it to the app as a custom connector** (or "custom MCP server"; the
   name differs from app to app, see the examples below).
2. The app sends you to Scenex. **Log in** if you aren't already. Scenex
   may ask you to log in again if your last login was a while ago. That's
   on purpose, because you are about to hand out access.
3. Scenex asks **"Connect …?"** and lists your scenarios. For each one,
   choose **No access**, **Read** or **Write**. Tick **May create new
   scenarios** if the agent should be able to start new ones. It can then
   edit the scenarios it creates.
4. Click **Allow**. You're sent back to the app, and the agent is connected.

![Scenex asks: Connect Claude? — Common Ground with Write, Mars Colony with Read](images/oauth-consent.png)

You don't copy any password or key. If you connect the same app again
later, Scenex says **"Reconnect …?"** and the new choice replaces the old
one.

### Way 2: an access token (Claude Code, Cursor and other developer tools)

Some tools, mostly those used in a terminal or code editor, are easier to set
up with a key:

1. Open **Connected apps** and, under **New access token**, give it a name
   you'll recognise ("Claude Code on my laptop"). Tick **May create new
   scenarios** if you want, and click **Create token**.
2. **Copy the token now.** Scenex shows it only this once.
3. Below the token, Scenex shows a ready-made command for Claude Code.
   Other tools need two things: the address `https://scenex.org/mcp` and
   the token, sent as the header `Authorization: Bearer <token>`.
4. **Choose the scenarios.** A new token sees none at first. In its entry
   under Connected apps, set each scenario to *No access*, *Read* or
   *Write*.

![Connected apps: a new token (blurred here), with Write on Common Ground and Read on Mars Colony](images/connections.png)

Treat a token like a password. Anyone who has it can do what you allowed it
to do.

### Examples

The menus of these apps change from version to version. If a step below
doesn't match what you see, the app's own help pages have the current path.

**Claude Desktop** (also claude.ai in the browser). In Claude's settings,
open **Connectors** and add a **custom connector**. Give it a name
("Scenex") and the address `https://scenex.org/mcp`. Then connect, and
Way 1 follows. Help:
[custom connectors](https://support.claude.com/en/articles/11175166-get-started-with-custom-connectors-using-remote-mcp).

**ChatGPT** (desktop app or chatgpt.com). In ChatGPT's settings, look for
connectors or apps and **add a custom MCP server** with the address
`https://scenex.org/mcp`. Then connect, and Way 1 follows. Depending on your
ChatGPT plan, this may need *developer mode* or may not be available. Help:
[custom MCP servers in ChatGPT](https://help.openai.com/en/articles/12584461-connecting-custom-mcp-servers-in-chatgpt).

**Claude Code** (in a terminal). Use Way 2 and paste the command Scenex
shows under your new token. It looks like this:

```
claude mcp add --transport http scenex https://scenex.org/mcp --header "Authorization: Bearer sx_…"
```

Start `claude` and it's connected. To remove it again:
`claude mcp remove scenex`.

**Others** (Cursor, VS Code, …). Anything that supports MCP over HTTP
works. Use the address with Way 1 if the tool offers a login, or Way 2 with
the header `Authorization: Bearer <your token>`.

## Working together

Just talk to the agent. Some ideas:

- *"Which Scenex scenarios can you see?"* This is a good first check that
  the connection works.
- *"Draft a new scenario about a fishing village deciding on a new harbour:
  three groups, two values, six beats, an ending for each outcome. Show me
  the outline first."*
- *"Simulate Harbour Town with a careful, a reckless and a random room.
  Are the endings reachable? Which options does nobody need?"*
- *"Translate Harbour Town into German. Keep the keys and the formulas as
  they are."*

Many apps also show Scenex's three ready-made requests in a menu: **draft a
scenario**, **balance a scenario** and **translate a scenario**.

Good habits:

- **Ask for the plan first** for anything big. Agents work fast, and it's
  easier to change an outline than forty beats.
- **Check in the editor and the dry run.** The agent's changes are ordinary
  changes. You see them in the editor straight away and can change anything
  back there. There is no undo button, though, which is one more reason to
  let it experiment on a copy.
- **Give it a copy to experiment on.** If a scenario matters, give the agent
  *Read* on it and *May create new scenarios*. It can study your show and
  build its ideas in a new one, without touching the original.

> ⚠️ **What the agent reads goes to its provider.** Scenario texts the agent
> reads are sent to the company that runs the AI (Anthropic, OpenAI, …), as
> with anything you type into it. Only allow scenarios you're happy to
> share that way.

## Changing or withdrawing access

Everything is under **Connected apps**. For each connection you see when it
was created and last used, and:

- each scenario's access: **No access**, **Read** or **Write**;
- **May create new scenarios**, on or off;
- **Revoke**, which disconnects it.

Changes count from the agent's next step. Nothing needs to reconnect.
**Revoke** works immediately: the app or token stops working at once. To use
it again, connect again.

A scenario you can only view yourself can never be given *Write*. An agent
never gets more than you have.

## When something doesn't work

- **The agent sees no scenarios.** It has no access yet. Set at least
  *Read* under Connected apps, or tick *May create new scenarios*.
- **"No write access" when it tries to change something.** That scenario
  is on *Read*. Switch it to *Write* if you want the change.
- **The app says it isn't connected anymore.** The connection was revoked
  or the login expired. Connect again from the app. For a token, create a
  new one.
- **Scenex says "Can't connect this app".** The app sent Scenex an
  incomplete or outdated request. Remove the connector in the app and add
  it again.

---

[← Show-day checklist](13-show-day.md) · [Contents](index.md) · [Appendix: Common Ground at a glance →](common-ground.md)
