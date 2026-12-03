defmodule Scenex.Authoring.DryRun do
  @moduledoc """
  Play a scenario definition through the pure engine without a session —
  the calculation behind the Dry Run page (`ScenexWeb.ScenarioLive.Simulate`)
  and the MCP `simulate` tool (ADR 0027), so both always agree.

  `load/1` reads the definition once; everything after that is pure.
  *Selections* map a decision slot to an option id: `{element_id, group_id}`
  for an event, `{element_id, :winner}` for a vote, `{element_id, :outcome}`
  for a wildcard. *What-if* maps a per-participant value id to an assumed
  hand-count average, recorded as a one-entry tally.

  Gates are evaluated against the state *before* their element (elements by
  `position`), mirroring live play: earlier decisions open or close later
  paths, and an element's own selections never gate itself. An unevaluable
  gate never blocks.

  `play/4` fills the slots nobody picked with a strategy, as the balance
  script does: `:careful` picks the open option with the best Overall Index
  afterwards, `:reckless` the worst, `:mixed` is careful 70% of the time and
  random otherwise, `:random` is random.
  """

  alias Scenex.Authoring
  alias Scenex.Authoring.Scenario
  alias Scenex.Engine.{Condition, Index, Scale, Sim}
  alias Scenex.I18n

  defstruct [
    :scenario,
    :value_defs,
    :group_dims,
    :participant_dims,
    :groups,
    :timeline_elements,
    :endings,
    :bands,
    :per_group_ids,
    :initial_sim,
    :decision_slots
  ]

  @strategies [:careful, :reckless, :mixed, :random]
  def strategies, do: @strategies

  @doc "Read a scenario's definition for dry runs."
  def load(%Scenario{} = scenario) do
    value_defs = Authoring.list_value_dimensions(scenario)
    groups = Authoring.list_groups(scenario)
    group_ids = Enum.map(groups, & &1.id)
    group_dims = Enum.filter(value_defs, &(&1.input_scope == :per_group))

    initial =
      for g <- groups, iv <- Authoring.list_group_initial_values(g), reduce: %{} do
        acc ->
          Map.update(
            acc,
            iv.value_dimension_id,
            %{g.id => iv.initial},
            &Map.put(&1, g.id, iv.initial)
          )
      end

    timeline_elements =
      for e <- Authoring.list_timeline_elements(scenario) do
        options =
          e
          |> Authoring.list_decision_options()
          # Options of archived groups are gone with their group.
          |> Enum.filter(&(is_nil(&1.group_id) or &1.group_id in group_ids))

        %{timeline_element: e, options: options}
      end

    # The decisions a beat asks for: only groups that have something to pick.
    decision_slots =
      Map.new(timeline_elements, fn %{timeline_element: e, options: opts} ->
        slots =
          case e.kind do
            :event -> for g <- groups, Enum.any?(opts, &(&1.group_id == g.id)), do: g.id
            _room -> if opts == [], do: [], else: [option_slot(e, nil)]
          end

        {e.id, slots}
      end)

    %__MODULE__{
      scenario: scenario,
      value_defs: value_defs,
      group_dims: group_dims,
      participant_dims: Enum.filter(value_defs, &(&1.input_scope == :per_participant)),
      groups: groups,
      timeline_elements: timeline_elements,
      endings: Authoring.list_endings(scenario),
      bands: Authoring.list_overall_index_bands(scenario),
      per_group_ids: MapSet.new(group_dims, & &1.id),
      initial_sim: Sim.new(Enum.map(value_defs, &Authoring.to_value_spec/1), group_ids, initial),
      decision_slots: decision_slots
    }
  end

  @doc "The slot an option fills when picked."
  def option_slot(%{kind: :event}, option), do: option.group_id
  def option_slot(%{kind: :election}, _option), do: :winner
  def option_slot(%{kind: :sidequest}, _option), do: :outcome

  # ── Folding ───────────────────────────────────────────────────────────

  @doc """
  The final sim for some selections, and the sim *before* each element
  (`%{element_id => sim}`) for gate evaluation.
  """
  def fold(%__MODULE__{} = dry, selections, whatif \\ %{}) do
    Enum.reduce(dry.timeline_elements, {start(dry, whatif), %{}}, fn
      %{timeline_element: e, options: opts}, {sim, before} ->
        before = Map.put(before, e.id, sim)

        sim =
          Enum.reduce(slots_for(e, dry.groups), sim, fn slot, s ->
            with oid when not is_nil(oid) <- selections[{e.id, slot}],
                 %{} = option <- Enum.find(opts, &(&1.id == oid)) do
              apply_option(dry, s, option)
            else
              _ -> s
            end
          end)

        {sim, before}
    end)
  end

  @doc """
  Everything the board shows for some selections: `sim`, `globals`, the
  `locked` option ids, `overall_index` (or nil) and each ending's status
  (`:recommended | :not_matching | :open`).
  """
  def run(%__MODULE__{} = dry, selections, whatif \\ %{}) do
    {sim, sims_before} = fold(dry, selections, whatif)
    globals = Sim.globals(sim)

    %{
      sim: sim,
      sims_before: sims_before,
      globals: globals,
      locked: locked_options(dry, sims_before),
      overall_index: overall_index(dry, globals),
      ending_status: Map.new(dry.endings, &{&1.id, ending_status(dry, &1, globals)})
    }
  end

  defp start(dry, whatif) do
    Enum.reduce(whatif, dry.initial_sim, fn {vid, mean}, s ->
      Sim.record_tally(s, vid, %{mean => 1})
    end)
  end

  defp slots_for(%{kind: :event}, groups), do: Enum.map(groups, & &1.id)
  defp slots_for(e, _groups), do: [option_slot(e, nil)]

  @doc """
  Apply an option's effects. An effect targets its explicit group (outcome
  matrices) or falls back to the option's own deciding group (events).
  """
  def apply_option(%__MODULE__{per_group_ids: per_group_ids}, sim, %{
        group_id: own,
        effects: effects
      }) do
    Enum.reduce(effects, sim, fn eff, acc ->
      target = eff.group_id || own

      if target && MapSet.member?(per_group_ids, eff.value_dimension_id),
        do: Sim.apply_effect(acc, eff.value_dimension_id, target, eff.delta),
        else: acc
    end)
  end

  # ── Gates ─────────────────────────────────────────────────────────────

  @doc "Ids of the options whose gate is closed at their element."
  def locked_options(%__MODULE__{} = dry, sims_before) do
    for %{timeline_element: e, options: opts} <- dry.timeline_elements,
        option <- opts,
        option.condition,
        not gate_open?(dry, option, sims_before[e.id]),
        into: MapSet.new(),
        do: option.id
  end

  @doc "Whether an option's gate is open on this board (fail-open)."
  def gate_open?(_dry, %{condition: nil}, _sim), do: true

  def gate_open?(%__MODULE__{} = dry, option, sim) do
    context = %{global: global_context(dry, Sim.globals(sim))}

    context =
      case option.group_id do
        nil ->
          context

        group_id ->
          self_values =
            for vd <- dry.value_defs,
                is_number(Sim.get(sim, vd.id, group_id)),
                into: %{},
                do: {vd.key, Sim.get(sim, vd.id, group_id)}

          Map.put(context, :self, self_values)
      end

    Condition.evaluate(option.condition, context) != {:ok, false}
  end

  @doc "Globals by value key, for formulas and conditions."
  def global_context(%__MODULE__{value_defs: value_defs}, globals) do
    for vd <- value_defs, is_number(globals[vd.id]), into: %{}, do: {vd.key, globals[vd.id]}
  end

  # ── Overall Index and endings ─────────────────────────────────────────

  @doc """
  The Overall Index for these globals, or nil when the scenario has none
  configured (formula, min and max) or it can't be evaluated yet. Same
  gating as `Scenex.Play.overall_index/1`.
  """
  def overall_index(%__MODULE__{scenario: scenario} = dry, globals) do
    with formula when is_binary(formula) <- scenario.overall_index_formula,
         min when is_number(min) <- scenario.overall_index_min,
         max when is_number(max) <- scenario.overall_index_max,
         {:ok, score} <- Index.evaluate(formula, global_context(dry, globals)) do
      score
    else
      _ -> nil
    end
  end

  @doc "Whether the scenario has an Overall Index to score with."
  def index_configured?(%__MODULE__{scenario: s}),
    do:
      is_binary(s.overall_index_formula) and is_number(s.overall_index_min) and
        is_number(s.overall_index_max)

  @doc """
  The band a score falls in, by name in `locale`, or nil without bands.
  Bands are authored worst to best; `Scale.label/4` wants best to worst.
  """
  def band(%__MODULE__{bands: []}, _score, _locale), do: nil
  def band(_dry, nil, _locale), do: nil

  def band(%__MODULE__{scenario: scenario, bands: bands}, score, locale) do
    labels = bands |> Enum.reverse() |> Enum.map(&I18n.t!(&1.name, locale, default: "—"))
    Scale.label(score, scenario.overall_index_min, scenario.overall_index_max, labels)
  end

  defp ending_status(_dry, %{condition: nil}, _globals), do: :open

  defp ending_status(dry, %{condition: condition}, globals) do
    case Condition.evaluate(condition, %{global: global_context(dry, globals)}) do
      {:ok, true} -> :recommended
      {:ok, false} -> :not_matching
      {:error, _} -> :open
    end
  end

  # ── What-if hand counts ───────────────────────────────────────────────

  @doc """
  The range a per-participant value is counted on: its steps' scale (1..N),
  or without steps the value's own bounds.
  """
  def whatif_range(%{steps: [_ | _] = steps}) do
    positions = Enum.map(steps, & &1.position)
    {Enum.min(positions) * 1.0, Enum.max(positions) * 1.0}
  end

  def whatif_range(vd), do: {(vd.min || 1) * 1.0, (vd.max || 5) * 1.0}

  # ── Playing with a strategy ───────────────────────────────────────────

  @doc """
  Fill every slot `picks` leaves open with `strategy` (or leave it open with
  `nil`), beat by beat, only ever choosing open options. A pick whose gate
  is closed at its beat is dropped and reported. Elements in `skip` (ids)
  are left out entirely, as a show that never triggers them. Returns
  `{:ok, selections, skipped}` with `skipped` the dropped picks'
  `{element_id, slot, option_id}`, or `{:error, :needs_overall_index}` for a
  scoring strategy without an Overall Index.
  """
  def play(%__MODULE__{} = dry, picks, strategy, whatif \\ %{}, skip \\ MapSet.new())
      when strategy in [nil | @strategies] do
    if strategy in [:careful, :reckless, :mixed] and not index_configured?(dry) do
      {:error, :needs_overall_index}
    else
      {_sim, selections, skipped} =
        Enum.reduce(dry.timeline_elements, {start(dry, whatif), %{}, []}, fn
          %{timeline_element: e, options: opts}, {sim, selections, skipped} ->
            before = sim

            slots = if MapSet.member?(skip, e.id), do: [], else: dry.decision_slots[e.id]

            Enum.reduce(slots, {sim, selections, skipped}, fn slot, {s, sel, sk} ->
              open =
                Enum.filter(opts, &(option_slot(e, &1) == slot and gate_open?(dry, &1, before)))

              picked = picks[{e.id, slot}]

              choice =
                cond do
                  picked && Enum.any?(open, &(&1.id == picked)) ->
                    Enum.find(open, &(&1.id == picked))

                  picked ->
                    {:skipped, picked}

                  strategy && open != [] ->
                    choose(dry, strategy, s, open)

                  true ->
                    nil
                end

              case choice do
                nil ->
                  {s, sel, sk}

                {:skipped, oid} ->
                  {s, sel, [{e.id, slot, oid} | sk]}

                option ->
                  {apply_option(dry, s, option), Map.put(sel, {e.id, slot}, option.id), sk}
              end
            end)
        end)

      {:ok, selections, Enum.reverse(skipped)}
    end
  end

  defp choose(_dry, :random, _sim, open), do: Enum.random(open)

  defp choose(dry, :mixed, sim, open) do
    if :rand.uniform() < 0.7, do: choose(dry, :careful, sim, open), else: Enum.random(open)
  end

  defp choose(dry, direction, sim, open) do
    scored =
      open
      |> Enum.map(fn o ->
        score = overall_index(dry, Sim.globals(apply_option(dry, sim, o)))
        {score || 0, :rand.uniform(), o}
      end)
      |> Enum.sort()

    {_, _, option} = if direction == :careful, do: List.last(scored), else: hd(scored)
    option
  end
end
