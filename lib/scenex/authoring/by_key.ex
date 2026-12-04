defmodule Scenex.Authoring.ByKey do
  @moduledoc """
  Write a scenario's content addressed by key instead of id — the write side
  of `Scenex.Authoring.Document`, behind the MCP authoring tools (ADR 0027).
  Callers authorize first (`Scenex.Connections.can_write?/2`); this module
  only writes, through the regular `Scenex.Authoring` functions and their
  changesets.

  Items are maps with string keys, as JSON delivers them.

    * **Upsert by key.** An existing entity changes only the fields given; a
      missing one is created (and needs its required fields). `new_key`
      renames. A new entity without `position` goes to the end.
    * **Localized fields merge per locale**: `%{"de" => "…"}` adds German and
      keeps the rest; `""` or `null` removes that locale.
    * **Nested lists replace when given**: a value's `steps`, an option's
      `effects` and `labels`, the Overall Index `bands`. A group's
      `initial_values` merge per value key.
    * **All or nothing**: `upsert/3` writes a whole list in one transaction;
      the first failing item rolls everything back and names itself.
    * Unknown fields are refused, so a typo can't silently do nothing.

  Some writes succeed but deserve a word to the agent (a renamed value key,
  an Overall Index formula naming an unknown value); those come back as
  `warnings`.
  """

  import Ecto.Query, warn: false

  alias Scenex.Authoring

  alias Scenex.Authoring.{
    DecisionOption,
    Ending,
    Group,
    Label,
    OptionEffect,
    OverallIndexBand,
    Page,
    Scenario,
    TimelineElement,
    ValueDimension,
    ValueDimensionStep
  }

  alias Scenex.Engine.Index
  alias Scenex.Repo

  @types ~w(value group label beat option ending page)
  def types, do: @types

  @localized ~w(name tagline description director_notes title content)

  @fields %{
    "value" =>
      ~w(name description director_notes input_scope aggregation min max default_value position),
    "group" => ~w(name description director_notes position),
    "label" => ~w(name director_notes color icon position),
    "beat" => ~w(title description director_notes position kind deadline_seconds),
    "option" => ~w(name director_notes condition outcome is_default position),
    "ending" => ~w(title description director_notes condition priority),
    "page" => ~w(content position)
  }

  # Audience text a new entity can't do without. The changesets check it
  # only when it changes, and a missing field on create is no change.
  @required_on_create %{
    "value" => "name",
    "group" => "name",
    "label" => "name",
    "beat" => "title",
    "option" => "name",
    "ending" => "title"
  }

  # Beyond the plain fields: references and nested lists, handled per type.
  @extra %{
    "value" => ~w(steps),
    "group" => ~w(initial_values),
    "option" => ~w(beat group labels effects)
  }

  @scenario_fields ~w(key name tagline description director_notes source_locale change_highlight_seconds)
  @index_fields %{
    "name" => "overall_index_name",
    "description" => "overall_index_description",
    "formula" => "overall_index_formula",
    "min" => "overall_index_min",
    "max" => "overall_index_max",
    "viz_min" => "overall_index_viz_min",
    "viz_max" => "overall_index_viz_max"
  }

  # ── Entities ──────────────────────────────────────────────────────────

  @doc """
  Create or update every item of one type, all or nothing. Returns
  `{:ok, %{results: [%{key, action}], warnings: [...]}}` or
  `{:error, message}` naming the failing item.
  """
  def upsert(%Scenario{} = scenario, type, items) when type in @types and is_list(items) do
    Repo.transaction(fn ->
      items
      |> Enum.with_index(1)
      |> Enum.reduce(%{results: [], warnings: []}, fn {item, n}, acc ->
        case upsert_item(scenario, type, item) do
          {:ok, result, warnings} ->
            %{acc | results: [result | acc.results], warnings: acc.warnings ++ warnings}

          {:error, message} ->
            Repo.rollback("item #{n}#{key_hint(item)}: #{message}")
        end
      end)
      |> Map.update!(:results, &Enum.reverse/1)
    end)
  end

  def upsert(_scenario, type, _items) when type not in @types,
    do: {:error, "unknown type #{inspect(type)}"}

  def upsert(_scenario, _type, _items), do: {:error, "items must be a list"}

  defp key_hint(%{"key" => key}) when is_binary(key), do: " (#{inspect(key)})"
  defp key_hint(_item), do: ""

  defp upsert_item(scenario, type, %{"key" => key} = item) when is_binary(key) and key != "" do
    with :ok <- known_fields(item, type) do
      do_upsert(scenario, type, item)
    end
  end

  defp upsert_item(_scenario, _type, %{}), do: {:error, "key is required"}
  defp upsert_item(_scenario, _type, _item), do: {:error, "must be an object"}

  defp known_fields(item, type) do
    allowed = ["key", "new_key"] ++ @fields[type] ++ Map.get(@extra, type, [])

    case Map.keys(item) -- allowed do
      [] -> :ok
      unknown -> {:error, "unknown field(s) #{Enum.join(unknown, ", ")}"}
    end
  end

  defp do_upsert(scenario, "value", item) do
    existing = get(scenario, ValueDimension, item["key"])

    with {:ok, vd} <-
           save(
             existing,
             item,
             "value",
             &Authoring.create_value_dimension(scenario, &1),
             &Authoring.update_value_dimension/2,
             position: next_position(ValueDimension, scenario)
           ),
         :ok <- put_steps(vd, item) do
      warnings =
        if existing && item["new_key"] && item["new_key"] != existing.key,
          do: [
            "value #{existing.key} is now #{item["new_key"]}: update the formulas and conditions that use the old key"
          ],
          else: []

      {:ok, result(existing, vd.key), warnings}
    end
  end

  defp do_upsert(scenario, "group", item) do
    existing = get(scenario, Group, item["key"])

    with {:ok, group} <-
           save(
             existing,
             item,
             "group",
             &Authoring.create_group(scenario, &1),
             &Authoring.update_group/2,
             position: next_position(Group, scenario)
           ),
         :ok <- put_initial_values(scenario, group, item) do
      {:ok, result(existing, group.key), []}
    end
  end

  defp do_upsert(scenario, "label", item) do
    existing = get(scenario, Label, item["key"])

    with {:ok, label} <-
           save(
             existing,
             item,
             "label",
             &Authoring.create_label(scenario, &1),
             &Authoring.update_label/2,
             position: next_position(Label, scenario)
           ) do
      {:ok, result(existing, label.key), []}
    end
  end

  defp do_upsert(scenario, "beat", item) do
    existing = get(scenario, TimelineElement, item["key"])

    with :ok <- kind_change_allowed(existing, item),
         {:ok, beat} <-
           save(
             existing,
             item,
             "beat",
             &Authoring.create_timeline_element(scenario, &1),
             &Authoring.update_timeline_element/2,
             position: next_position(TimelineElement, scenario)
           ) do
      {:ok, result(existing, beat.key), []}
    end
  end

  defp do_upsert(scenario, "option", item) do
    with {:ok, beat} <- fetch_beat(scenario, item["beat"]),
         {:ok, group} <- option_group(scenario, item) do
      existing = get_option(beat, item["key"])

      group_attrs =
        if Map.has_key?(item, "group"), do: %{"group_id" => group && group.id}, else: %{}

      with {:ok, option} <-
             save(
               existing,
               item,
               "option",
               &Authoring.create_decision_option(beat, group, &1),
               &Authoring.update_decision_option(
                 %{&1 | timeline_element: beat},
                 Map.merge(&2, group_attrs)
               ),
               position: next_option_position(beat)
             ),
           :ok <- put_labels(scenario, option, item),
           :ok <- put_effects(scenario, beat, option, item) do
        {:ok, result(existing, option.key), []}
      end
    end
  end

  defp do_upsert(scenario, "ending", item) do
    existing = get(scenario, Ending, item["key"])

    with {:ok, ending} <-
           save(
             existing,
             item,
             "ending",
             &Authoring.create_ending(scenario, &1),
             &Authoring.update_ending/2
           ) do
      {:ok, result(existing, ending.key), []}
    end
  end

  defp do_upsert(scenario, "page", item) do
    existing = get(scenario, Page, item["key"])

    with {:ok, page} <-
           save(
             existing,
             item,
             "page",
             &Authoring.create_page(scenario, &1),
             &Authoring.update_page/2,
             position: next_position(Page, scenario)
           ) do
      {:ok, result(existing, page.key), []}
    end
  end

  defp result(nil, key), do: %{key: key, action: :created}
  defp result(_existing, key), do: %{key: key, action: :updated}

  # Create or update through the context, from the item's plain fields.
  defp save(existing, item, type, create, update, opts \\ []) do
    attrs = attrs(existing, item, @fields[type])

    result =
      case existing do
        nil ->
          required = @required_on_create[type]

          cond do
            item["new_key"] ->
              {:error, :nothing_to_rename}

            required && not Map.has_key?(attrs, required) ->
              {:error, {:required, required}}

            true ->
              attrs
              |> Map.put("key", item["key"])
              |> put_default_position(opts[:position])
              |> create.()
          end

        existing ->
          attrs = if item["new_key"], do: Map.put(attrs, "key", item["new_key"]), else: attrs
          update.(existing, attrs)
      end

    case result do
      {:ok, entity} -> {:ok, entity}
      {:error, :nothing_to_rename} -> {:error, "no #{type} with this key to rename"}
      {:error, {:required, field}} -> {:error, "#{field} is required for a new #{type}"}
      {:error, %Ecto.Changeset{} = changeset} -> {:error, errors(changeset)}
    end
  end

  defp attrs(existing, item, fields) do
    for field <- fields, Map.has_key?(item, field), into: %{} do
      if field in @localized,
        do:
          {field,
           merge_localized(
             existing && Map.get(existing, String.to_existing_atom(field)),
             item[field]
           )},
        else: {field, item[field]}
    end
  end

  # Per-locale merge; "" or nil removes that locale. A non-map is passed
  # through for the changeset to reject.
  defp merge_localized(current, given) when is_map(given) do
    Enum.reduce(given, current || %{}, fn
      {locale, text}, acc when text in [nil, ""] -> Map.delete(acc, locale)
      {locale, text}, acc -> Map.put(acc, locale, text)
    end)
  end

  defp merge_localized(_current, given), do: given

  defp put_default_position(attrs, nil), do: attrs
  defp put_default_position(attrs, position), do: Map.put_new(attrs, "position", position)

  defp kind_change_allowed(%TimelineElement{} = beat, %{"kind" => kind}) do
    if to_string(beat.kind) != to_string(kind) and Authoring.list_decision_options(beat) != [],
      do: {:error, "kind can't change while the beat has options — delete them first"},
      else: :ok
  end

  defp kind_change_allowed(_beat, _item), do: :ok

  # ── Nested parts ──────────────────────────────────────────────────────

  defp put_steps(_vd, item) when not is_map_key(item, "steps"), do: :ok

  defp put_steps(vd, %{"steps" => steps}) when is_list(steps) do
    Repo.delete_all(from s in ValueDimensionStep, where: s.value_dimension_id == ^vd.id)

    steps
    |> Enum.with_index(1)
    |> Enum.reduce_while(:ok, fn {step, position}, :ok ->
      attrs = %{
        emoji: step_field(step, "emoji"),
        name: step_field(step, "name") || %{},
        position: position
      }

      case Authoring.create_value_dimension_step(vd, attrs) do
        {:ok, _} -> {:cont, :ok}
        {:error, cs} -> {:halt, {:error, "step #{position}: #{errors(cs)}"}}
      end
    end)
  end

  defp put_steps(_vd, _item), do: {:error, "steps must be a list"}

  defp step_field(step, field) when is_map(step), do: step[field]
  defp step_field(_step, _field), do: nil

  defp put_initial_values(_scenario, _group, item) when not is_map_key(item, "initial_values"),
    do: :ok

  defp put_initial_values(scenario, group, %{"initial_values" => values}) when is_map(values) do
    Enum.reduce_while(values, :ok, fn {value_key, initial}, :ok ->
      with {:ok, vd} <- fetch_value(scenario, value_key),
           true <-
             is_number(initial) || {:error, "initial value for #{value_key} must be a number"},
           {:ok, _} <- Authoring.set_group_initial_value(group, vd, initial) do
        {:cont, :ok}
      else
        {:error, %Ecto.Changeset{} = cs} -> {:halt, {:error, errors(cs)}}
        {:error, message} -> {:halt, {:error, message}}
      end
    end)
  end

  defp put_initial_values(_scenario, _group, _item),
    do: {:error, "initial_values must be an object of value key → number"}

  defp option_group(scenario, %{"group" => key}) when is_binary(key) do
    case get(scenario, Group, key) do
      nil -> {:error, "no group #{inspect(key)}"}
      group -> {:ok, group}
    end
  end

  defp option_group(_scenario, _item), do: {:ok, nil}

  defp put_labels(_scenario, _option, item) when not is_map_key(item, "labels"), do: :ok

  defp put_labels(scenario, option, %{"labels" => keys}) when is_list(keys) do
    labels = Enum.map(keys, &{&1, is_binary(&1) && get(scenario, Label, &1)})

    case for {key, nil} <- labels, do: key do
      [] ->
        {:ok, _} = Authoring.set_option_labels(option, Enum.map(labels, &elem(&1, 1)))
        :ok

      missing ->
        {:error, "no label(s) #{Enum.map_join(missing, ", ", &inspect/1)}"}
    end
  end

  defp put_labels(_scenario, _option, _item), do: {:error, "labels must be a list of label keys"}

  defp put_effects(_scenario, _beat, _option, item) when not is_map_key(item, "effects"), do: :ok

  defp put_effects(scenario, beat, option, %{"effects" => effects}) when is_list(effects) do
    Repo.delete_all(from e in OptionEffect, where: e.decision_option_id == ^option.id)

    effects
    |> Enum.with_index(1)
    |> Enum.reduce_while(:ok, fn {effect, n}, :ok ->
      case put_effect(scenario, beat, option, effect) do
        :ok -> {:cont, :ok}
        {:error, message} -> {:halt, {:error, "effect #{n}: #{message}"}}
      end
    end)
  end

  defp put_effects(_scenario, _beat, _option, _item), do: {:error, "effects must be a list"}

  defp put_effect(scenario, beat, option, %{"value" => value_key, "delta" => delta} = effect)
       when is_number(delta) do
    with {:ok, vd} <- fetch_value(scenario, value_key),
         :ok <- per_group(vd),
         {:ok, target} <- effect_target(scenario, beat.kind, effect["group"]) do
      if delta == 0 do
        :ok
      else
        case Authoring.set_option_effect(option, vd, target, delta) do
          {:ok, _} -> :ok
          {:error, cs} -> {:error, errors(cs)}
        end
      end
    end
  end

  defp put_effect(_scenario, _beat, _option, _effect),
    do: {:error, "needs value (a value key) and delta (a number)"}

  defp per_group(%ValueDimension{input_scope: :per_group}), do: :ok

  defp per_group(vd),
    do: {:error, "#{vd.key} is counted by hand in the room; options can't change it"}

  # Event effects hit the deciding group; vote and wildcard effects name theirs.
  defp effect_target(_scenario, :event, nil), do: {:ok, nil}

  defp effect_target(_scenario, :event, _key),
    do: {:error, "event effects always hit the deciding group — leave out group"}

  defp effect_target(_scenario, _kind, nil),
    do: {:error, "vote and wildcard effects need the target group"}

  defp effect_target(scenario, _kind, key) do
    case is_binary(key) && get(scenario, Group, key) do
      nil -> {:error, "no group #{inspect(key)}"}
      false -> {:error, "group must be a group key"}
      group -> {:ok, group}
    end
  end

  # ── Delete ────────────────────────────────────────────────────────────

  @doc """
  Delete one entity by key (`beat` is needed for an option). A group a
  session played with is archived instead. `{:ok, :deleted | :archived}`.
  """
  def delete(scenario, type, key, beat_key \\ nil)

  def delete(scenario, "option", key, beat_key) do
    with {:ok, beat} <- fetch_beat(scenario, beat_key) do
      case get_option(beat, key) do
        nil -> {:error, "no option #{inspect(key)} in beat #{inspect(beat_key)}"}
        option -> deleted(Authoring.delete_decision_option(option))
      end
    end
  end

  def delete(scenario, "group", key, _beat_key) do
    case get(scenario, Group, key) do
      nil ->
        {:error, "no group #{inspect(key)}"}

      group ->
        case Authoring.delete_group(group) do
          {:ok, %Group{archived_at: %DateTime{}}} -> {:ok, :archived}
          other -> deleted(other)
        end
    end
  end

  def delete(scenario, type, key, _beat_key) when type in @types do
    case get(scenario, schema(type), key) do
      nil -> {:error, "no #{type} #{inspect(key)}"}
      entity -> deleted(Repo.delete(entity))
    end
  end

  def delete(_scenario, type, _key, _beat_key), do: {:error, "unknown type #{inspect(type)}"}

  defp deleted({:ok, _}), do: {:ok, :deleted}
  defp deleted({:error, cs}), do: {:error, errors(cs)}

  defp schema("value"), do: ValueDimension
  defp schema("label"), do: Label
  defp schema("beat"), do: TimelineElement
  defp schema("ending"), do: Ending
  defp schema("page"), do: Page

  # ── The scenario itself ───────────────────────────────────────────────

  @doc """
  Update the scenario's own fields and its Overall Index (`overall_index`:
  `name`, `description`, `formula`, `min`, `max`, `viz_min`, `viz_max`, and
  `bands` — the band names worst to best, replacing all bands).
  Visibility is not writable here: publishing is the user's decision.
  """
  def update_scenario(%Scenario{} = scenario, item) when is_map(item) do
    index = item["overall_index"] || %{}

    with :ok <- known_scenario_fields(item, index) do
      Repo.transaction(fn ->
        attrs =
          Map.merge(
            attrs(scenario, Map.take(item, @scenario_fields), @scenario_fields),
            index_attrs(scenario, index)
          )

        with {:ok, scenario} <- Authoring.update_scenario(scenario, attrs),
             :ok <- put_bands(scenario, index) do
          %{key: scenario.key, warnings: index_warnings(scenario)}
        else
          {:error, %Ecto.Changeset{} = cs} -> Repo.rollback(errors(cs))
          {:error, message} -> Repo.rollback(message)
        end
      end)
    end
  end

  defp known_scenario_fields(item, index) do
    unknown =
      (Map.keys(item) -- ["overall_index" | @scenario_fields]) ++
        Enum.map(Map.keys(index) -- ["bands" | Map.keys(@index_fields)], &"overall_index.#{&1}")

    if unknown == [],
      do: :ok,
      else: {:error, "unknown field(s) #{Enum.join(unknown, ", ")}"}
  end

  defp index_attrs(scenario, index) do
    for {field, column} <- @index_fields, Map.has_key?(index, field), into: %{} do
      if field in ["name", "description"],
        do:
          {column,
           merge_localized(Map.get(scenario, String.to_existing_atom(column)), index[field])},
        else: {column, index[field]}
    end
  end

  defp put_bands(_scenario, index) when not is_map_key(index, "bands"), do: :ok

  defp put_bands(scenario, %{"bands" => bands}) when is_list(bands) do
    Repo.delete_all(from b in OverallIndexBand, where: b.scenario_id == ^scenario.id)

    bands
    |> Enum.with_index()
    |> Enum.reduce_while(:ok, fn {name, position}, :ok ->
      case Authoring.create_overall_index_band(scenario, %{name: name, position: position}) do
        {:ok, _} -> {:cont, :ok}
        {:error, cs} -> {:halt, {:error, "band #{position + 1}: #{errors(cs)}"}}
      end
    end)
  end

  defp put_bands(_scenario, _index),
    do: {:error, "overall_index.bands must be a list of names, worst to best"}

  # The changeset checks the formula's syntax only; name unknown keys here.
  defp index_warnings(%Scenario{overall_index_formula: formula} = scenario)
       when is_binary(formula) and formula != "" do
    keys = Repo.all(from v in ValueDimension, where: v.scenario_id == ^scenario.id, select: v.key)

    case Index.validate(formula, keys: keys) do
      {:error, {:unknown_value_key, key}} ->
        ["overall_index.formula uses #{inspect(key)}, which is not a value key (yet)"]

      _ ->
        []
    end
  end

  defp index_warnings(_scenario), do: []

  # ── Lookups ───────────────────────────────────────────────────────────

  defp get(scenario, Group, key) when is_binary(key) do
    Repo.one(
      from g in Group,
        where: g.scenario_id == ^scenario.id and g.key == ^key and is_nil(g.archived_at)
    )
  end

  defp get(scenario, schema, key) when is_binary(key),
    do: Repo.get_by(schema, scenario_id: scenario.id, key: key)

  defp get(_scenario, _schema, _key), do: nil

  defp get_option(beat, key) when is_binary(key),
    do: Repo.get_by(DecisionOption, timeline_element_id: beat.id, key: key)

  defp get_option(_beat, _key), do: nil

  defp fetch_beat(scenario, key) do
    case get(scenario, TimelineElement, key) do
      nil when is_binary(key) -> {:error, "no beat #{inspect(key)}"}
      nil -> {:error, "beat (the beat's key) is required"}
      beat -> {:ok, beat}
    end
  end

  defp fetch_value(scenario, key) do
    case get(scenario, ValueDimension, key) do
      nil -> {:error, "no value #{inspect(key)}"}
      vd -> {:ok, vd}
    end
  end

  defp next_position(schema, scenario) do
    max =
      Repo.one(from x in schema, where: x.scenario_id == ^scenario.id, select: max(x.position))

    (max || 0) + 1
  end

  defp next_option_position(beat) do
    max =
      Repo.one(
        from o in DecisionOption,
          where: o.timeline_element_id == ^beat.id,
          select: max(o.position)
      )

    (max || 0) + 1
  end

  defp errors(%Ecto.Changeset{} = changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {message, opts} ->
      Enum.reduce(opts, message, fn {k, v}, acc ->
        String.replace(acc, "%{#{k}}", to_string(inspect_value(v)))
      end)
    end)
    |> Enum.map_join("; ", fn {field, messages} ->
      "#{field} #{Enum.join(List.wrap(messages), ", ")}"
    end)
  end

  defp inspect_value(v) when is_binary(v) or is_number(v) or is_atom(v), do: v
  defp inspect_value(v), do: inspect(v)
end
