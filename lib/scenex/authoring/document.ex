defmodule Scenex.Authoring.Document do
  @moduledoc """
  A whole scenario as one plain, JSON-ready map — what an agent reads through
  the MCP server (ADR 0027).

  Every entity is identified by its `key` (ADR 0023) and every reference is a
  key, never an id: an option names its `group`, an effect its `value` and
  target `group`, an option its `labels`. Only the scenario itself carries its
  id, which is how tools address it. Localized fields stay `locale => string`
  maps. Archived groups (and their options) are left out — they only exist
  for old sessions.

  To keep the document small, fields that are `nil`, empty maps or empty
  lists are omitted, and `locales: [...]` limits every localized field to
  those languages (a big bilingual scenario is tens of thousands of tokens).
  """

  alias Scenex.Authoring
  alias Scenex.Authoring.Scenario

  @doc "The scenario as a document. Option: `locales` (default: all)."
  def build(%Scenario{} = scenario, opts \\ []) do
    t = localizer(opts[:locales])
    values = Authoring.list_value_dimensions(scenario)
    groups = Authoring.list_groups(scenario)
    labels = Authoring.list_labels(scenario)

    value_keys = Map.new(values, &{&1.id, &1.key})
    group_keys = Map.new(groups, &{&1.id, &1.key})
    label_keys = Map.new(labels, &{&1.id, &1.key})
    group_positions = Map.new(groups, &{&1.id, &1.position})

    compact(%{
      id: scenario.id,
      key: scenario.key,
      source_locale: scenario.source_locale,
      visibility: scenario.visibility,
      name: t.(scenario.name),
      tagline: t.(scenario.tagline),
      description: t.(scenario.description),
      director_notes: t.(scenario.director_notes),
      change_highlight_seconds: scenario.change_highlight_seconds,
      overall_index: overall_index(scenario, t),
      values: Enum.map(values, &value(&1, t)),
      groups: Enum.map(groups, &group(&1, value_keys, t)),
      labels: Enum.map(labels, &label(&1, t)),
      timeline:
        scenario
        |> Authoring.list_timeline_elements()
        |> Enum.map(&timeline_element(&1, value_keys, group_keys, label_keys, group_positions, t)),
      endings: scenario |> Authoring.list_endings() |> Enum.map(&ending(&1, t)),
      pages: scenario |> Authoring.list_pages() |> Enum.map(&page(&1, t))
    })
  end

  defp overall_index(scenario, t) do
    compact(%{
      name: t.(scenario.overall_index_name),
      description: t.(scenario.overall_index_description),
      formula: scenario.overall_index_formula,
      min: scenario.overall_index_min,
      max: scenario.overall_index_max,
      viz_min: scenario.overall_index_viz_min,
      viz_max: scenario.overall_index_viz_max,
      bands:
        scenario
        |> Authoring.list_overall_index_bands()
        |> Enum.map(&compact(%{position: &1.position, name: t.(&1.name)}))
    })
  end

  defp value(vd, t) do
    compact(%{
      key: vd.key,
      name: t.(vd.name),
      description: t.(vd.description),
      director_notes: t.(vd.director_notes),
      input_scope: vd.input_scope,
      aggregation: if(vd.input_scope == :per_group, do: vd.aggregation),
      min: vd.min,
      max: vd.max,
      default_value: vd.default_value,
      position: vd.position,
      steps:
        Enum.map(vd.steps, &compact(%{position: &1.position, emoji: &1.emoji, name: t.(&1.name)}))
    })
  end

  defp group(g, value_keys, t) do
    initial_values =
      for iv <- Authoring.list_group_initial_values(g),
          key = value_keys[iv.value_dimension_id],
          into: %{},
          do: {key, iv.initial}

    compact(%{
      key: g.key,
      name: t.(g.name),
      description: t.(g.description),
      director_notes: t.(g.director_notes),
      position: g.position,
      initial_values: initial_values
    })
  end

  defp label(l, t) do
    compact(%{
      key: l.key,
      name: t.(l.name),
      director_notes: t.(l.director_notes),
      color: l.color,
      icon: l.icon,
      position: l.position
    })
  end

  defp timeline_element(e, value_keys, group_keys, label_keys, group_positions, t) do
    options =
      e
      |> Authoring.list_decision_options()
      # An option of an archived group is gone with its group.
      |> Enum.filter(&(is_nil(&1.group_id) or Map.has_key?(group_keys, &1.group_id)))
      # Group by group in board order; whole-room options (no group) first.
      |> Enum.sort_by(&{group_positions[&1.group_id] || -1, &1.position})
      |> Enum.map(&option(&1, value_keys, group_keys, label_keys, t))

    compact(%{
      key: e.key,
      kind: e.kind,
      position: e.position,
      title: t.(e.title),
      description: t.(e.description),
      director_notes: t.(e.director_notes),
      deadline_seconds: e.deadline_seconds,
      options: options
    })
  end

  defp option(o, value_keys, group_keys, label_keys, t) do
    effects =
      for eff <- o.effects,
          value = value_keys[eff.value_dimension_id],
          is_nil(eff.group_id) or Map.has_key?(group_keys, eff.group_id) do
        compact(%{value: value, group: group_keys[eff.group_id], delta: eff.delta})
      end

    compact(%{
      key: o.key,
      group: group_keys[o.group_id],
      name: t.(o.name),
      director_notes: t.(o.director_notes),
      condition: o.condition,
      outcome: o.outcome,
      is_default: o.is_default || nil,
      position: o.position,
      labels: o.labels |> Enum.map(&label_keys[&1.id]) |> Enum.reject(&is_nil/1),
      effects: effects
    })
  end

  defp ending(e, t) do
    compact(%{
      key: e.key,
      title: t.(e.title),
      description: t.(e.description),
      director_notes: t.(e.director_notes),
      condition: e.condition,
      priority: e.priority
    })
  end

  defp page(p, t), do: compact(%{key: p.key, content: t.(p.content), position: p.position})

  defp localizer(nil), do: & &1
  defp localizer(locales), do: &Map.take(&1 || %{}, locales)

  defp compact(map) do
    map
    |> Enum.reject(fn {_k, v} -> v in [nil, %{}, []] end)
    |> Map.new()
  end
end
