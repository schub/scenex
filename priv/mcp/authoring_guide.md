# Scenex authoring guide

Scenex runs live, facilitator-led megagames for theatre. A **scenario** is
the authored game; a GM runs it live as a **session**. This guide explains
the scenario document (`get_scenario`) and the small languages used in it.

## Rules that always hold

- **Keys** identify every entity. They are for authors and the GM, never
  shown to the audience, never translated. Unique within their scope
  (values, groups, labels, beats, endings, pages: per scenario; options:
  per beat). **Value keys are slugs** (`^[a-z][a-z0-9_]*$`) because formulas
  reference them; all other keys are free text.
- **Audience text is localized**: a map of locale → text, e.g.
  `{"en": "Stability", "de": "Stabilität"}`. The scenario's `source_locale`
  must always be filled; other locales fall back to it. Vocabulary: `name`
  is what a thing is called, `title` the headline of content with a body,
  `description` the long Markdown body. `director_notes` are for the GM only.
- **Long texts are Markdown.** Media is embedded by its permanent URL from
  `list_media`: `![alt](/media/<id>/<filename>)` — an image, or a video/audio
  player for those files.
- **Nothing happens automatically in a live show.** The GM triggers every
  beat and makes every final call; conditions, deadline defaults and ending
  matches are recommendations.

## The parts of a scenario

**values** — the metrics the game tracks (Stability, Supplies, …).
- `input_scope: per_group`: each group has its own number, clamped to
  `min`..`max`, starting at the group's `initial_values`. The **global**
  value is derived by the `aggregation` formula — never stored.
- `input_scope: per_participant`: counted in the room by show of hands on a
  scale 1..N; `steps` (worst = position 1 → best) give each step an emoji.
  The global is the average of the latest count.

**groups** — the teams at the tables, in board order (`position`), each
with `initial_values` (value key → number).

**labels** — presentation-only tags for options (`color`, `icon`); no
effect on the numbers.

**timeline** — the beats, in `position` order. The GM triggers them; an
optional `deadline_seconds` runs on the game clock. Three kinds (the UI
says Event / Vote / Wildcard):

| kind | who decides | options |
|---|---|---|
| `event` | each group on its own | every option has a `group`; its effects hit **that group** (effects without `group`) |
| `election` (Vote) | every player, together for the room | options have no `group`; each effect names its target `group` (outcome matrix) |
| `sidequest` (Wildcard) | one player's task, judged by the GM | exactly the outcomes `success` / `failure`; effects name their target `group` |

An option's `effects` are `{value, group?, delta}`: the delta added to that
value (clamped). Only per-group values can be affected. `is_default` marks
the option applied when a deadline lapses (the GM confirms). `condition`
gates an option: unmet options stay visible but greyed out (event options
may use `self(…)` and `global(…)`, election options `global(…)` only,
sidequest outcomes none).

**endings** — final scenes. An optional `condition` over global values
recommends an ending against the final board; `priority` orders the
recommendations (higher first). The GM picks.

**pages** — full-screen scoreboard slides (Markdown `content`), shown by
the GM at any time; they never touch the numbers.

**overall_index** — one headline score rolled up from the globals:
`formula`, its range `min`..`max`, and `bands` (worst = position 0 → best)
naming stretches of that range. `viz_min`/`viz_max` only narrow the gauge.

## Writing

- **One tool per kind of entity** (`upsert_values`, `upsert_groups`,
  `upsert_labels`, `upsert_beats`, `upsert_options`, `upsert_endings`,
  `upsert_pages`), each taking a list of `items`. A whole list is applied
  **all or nothing**: the first failing item rolls everything back and the
  error names it.
- **Upsert by key**: an existing entity changes only the fields you send; a
  new one needs its display text (`name`, or `title` for beats and endings).
  Rename with `new_key`. Omit `position` to append at the end.
- **Localized fields merge per locale**: sending `{"de": "…"}` adds or
  replaces German and leaves the other languages alone; `""` or `null`
  removes that language.
- **Lists replace when sent**: a value's `steps`, an option's `effects` and
  `labels`, the Overall Index `bands`. Send the complete list. A group's
  `initial_values` merge per value key.
- **Options** name their `beat` (and, for events, their `group`). Effects:
  `{value, delta}` on events, `{value, group, delta}` on votes and
  wildcards. Mark at most one option per group (per beat, for a vote) as
  `is_default`.
- Order of work: values and groups first, then labels and beats, then
  options, then endings and `update_scenario` for the Overall Index —
  formulas and conditions can only name values that exist.
- `delete_entity` removes one entity by key (an option also needs its
  `beat`; deleting a beat deletes its options). A group a session already
  played with is archived instead of deleted.
- Not possible here: deleting a whole scenario, publishing it, uploading
  media. The user does that in Scenex.

## Checking with simulate

`simulate` plays a scenario through exactly like the Dry Run page:

- `picks`: beat key → option key (vote, wildcard) or `{group key: option key}`
  (event). A pick whose gate is closed at that point is skipped and reported.
- `strategy` for every slot without a pick: `careful` (the option with the
  best Overall Index afterwards), `reckless` (the worst), `mixed` (careful 70%
  of the time, else random), `random`. Without one, unpicked slots stay
  undecided. The scoring strategies need an Overall Index.
- `whatif`: an assumed average for a hand-counted value (e.g. `{"morale": 3}`)
  — without it the value has no global, and formulas using it can't be
  evaluated.
- `runs` (up to 500) for `mixed` and `random`: the report then gives the
  spread of the Overall Index and bands, how often each ending is the top
  recommendation, average globals, and how often values hit their limits.

- `skip`: beat keys the show leaves out — a real show may skip beats or
  play only one of two variants. Everything else is played, in timeline
  order. A skipped beat's picks are ignored.

## Formula languages

**Aggregation** (a value's `aggregation`: per-group numbers → global):
`min`, `max`, `avg` (or `average`), `median`, `sum`, numbers, `+ - * /`,
parentheses. Examples: `avg`, `(avg + min) / 2`, `sum / 2`.

**Condition** (option gates, ending recommendations): exactly one
comparison (`>= <= > < == !=`) between two expressions over `self(key)`
(the deciding group's value), `global(key)`, numbers, `+ - * /`,
parentheses. No `and`/`or`. Examples: `self(resources) >= 3`,
`global(risk) < 8`, `(global(trust) + global(safety)) / 2 > 5`.

**Overall Index formula**: value keys stand for their globals at their own
scale; numbers, `+ - * /`, parentheses. Normalise values on different
scales yourself. Examples: `stability`, `(life_support + supplies) / 2`,
`stability/10 + resources/100`.
