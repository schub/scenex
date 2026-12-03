defmodule ScenexWeb.MCP.Tools.Simulate do
  @moduledoc """
  The `simulate` tool (ADR 0027): play a scenario through
  `Scenex.Authoring.DryRun` — the Dry Run page's own calculation — with
  given picks, a strategy for everything else, and assumed hand-count
  averages. One run reports the whole end state; several runs (for the
  random strategies) report distributions. Needs read access.
  """
  @behaviour ScenexWeb.MCP.Tools

  alias Scenex.Authoring.DryRun
  alias Scenex.Connections
  alias Scenex.Engine.Sim
  alias ScenexWeb.MCP.Tools

  @max_runs 500

  @impl true
  def definitions do
    [
      %{
        name: "simulate",
        title: "Simulate a show",
        description:
          "Play a scenario through like the Dry Run: given picks, a strategy for the rest, " <>
            "assumed hand counts. Reports the end board, Overall Index and endings.",
        inputSchema: %{
          type: "object",
          properties: %{
            scenario: %{type: "string", description: "Scenario id"},
            picks: %{
              type: "object",
              description:
                "Beat key → option key (vote, wildcard) or {group key: option key} (event)"
            },
            strategy: %{
              type: "string",
              enum: Enum.map(DryRun.strategies(), &to_string/1),
              description: "For slots without a pick; omit to leave them undecided"
            },
            whatif: %{
              type: "object",
              additionalProperties: %{type: "number"},
              description: "Hand-counted value key → assumed average"
            },
            skip: %{
              type: "array",
              items: %{type: "string"},
              description: "Beat keys the show leaves out"
            },
            runs: %{type: "integer", minimum: 1, maximum: @max_runs}
          },
          required: ["scenario"]
        },
        annotations: Tools.read_only()
      }
    ]
  end

  @impl true
  def call("simulate", args, scope) do
    with {:ok, scenario, _access} <- fetch(args, scope),
         dry = DryRun.load(scenario),
         {:ok, skip} <- resolve_skip(dry, args["skip"] || []),
         {:ok, picks} <- resolve_picks(dry, args["picks"] || %{}),
         {:ok, whatif} <- resolve_whatif(dry, args["whatif"] || %{}),
         {:ok, strategy} <- strategy(args["strategy"]),
         {:ok, runs} <- runs(args["runs"]) do
      results = for _ <- 1..runs, do: play(dry, picks, strategy, whatif, skip)

      case results do
        [{:error, message} | _] -> {:error, message}
        [{:ok, one}] -> {:ok, report(dry, one, strategy)}
        many -> {:ok, summary(dry, Enum.map(many, &elem(&1, 1)), strategy)}
      end
    end
  end

  def call(_name, _args, _scope), do: :unknown

  defp fetch(args, scope) do
    case Connections.get_scenario(scope, args["scenario"]) do
      {:ok, _scenario, _access} = ok ->
        ok

      {:error, :not_found} ->
        {:error, "No scenario with that id, or this connection has no access to it."}
    end
  end

  defp play(dry, picks, strategy, whatif, skip) do
    case DryRun.play(dry, picks, strategy, whatif, skip) do
      {:ok, selections, skipped} ->
        {:ok,
         %{run: DryRun.run(dry, selections, whatif), selections: selections, skipped: skipped}}

      {:error, :needs_overall_index} ->
        {:error,
         "The careful, reckless and mixed strategies score by the Overall Index, " <>
           "which this scenario doesn't have (formula, min and max). Use random or picks."}
    end
  end

  # ── Input: keys → ids ─────────────────────────────────────────────────

  defp resolve_picks(dry, picks) when is_map(picks) do
    Enum.reduce_while(picks, {:ok, %{}}, fn {beat_key, pick}, {:ok, acc} ->
      result =
        case Enum.find(dry.timeline_elements, &(&1.timeline_element.key == beat_key)) do
          nil -> {:error, "picks: no beat #{inspect(beat_key)}"}
          %{timeline_element: e, options: opts} -> resolve_pick(dry, e, opts, pick, acc)
        end

      case result do
        {:ok, acc} -> {:cont, {:ok, acc}}
        error -> {:halt, error}
      end
    end)
  end

  defp resolve_picks(_dry, _picks), do: {:error, "picks must be an object of beat key → pick"}

  defp resolve_pick(dry, %{kind: :event} = e, opts, picks, acc) when is_map(picks) do
    Enum.reduce_while(picks, {:ok, acc}, fn {group_key, option_key}, {:ok, acc} ->
      group = Enum.find(dry.groups, &(&1.key == group_key))
      option = group && Enum.find(opts, &(&1.group_id == group.id and &1.key == option_key))

      cond do
        is_nil(group) ->
          {:halt, {:error, "picks.#{e.key}: no group #{inspect(group_key)}"}}

        is_nil(option) ->
          {:halt, {:error, "picks.#{e.key}: #{group_key} has no option #{inspect(option_key)}"}}

        true ->
          {:cont, {:ok, Map.put(acc, {e.id, group.id}, option.id)}}
      end
    end)
  end

  defp resolve_pick(_dry, %{kind: :event} = e, _opts, _pick, _acc),
    do: {:error, "picks.#{e.key}: an event takes {group key: option key}"}

  defp resolve_pick(_dry, e, opts, option_key, acc) when is_binary(option_key) do
    case Enum.find(opts, &(&1.key == option_key)) do
      nil -> {:error, "picks.#{e.key}: no option #{inspect(option_key)}"}
      option -> {:ok, Map.put(acc, {e.id, DryRun.option_slot(e, option)}, option.id)}
    end
  end

  defp resolve_pick(_dry, e, _opts, _pick, _acc),
    do: {:error, "picks.#{e.key}: a vote or wildcard takes one option key"}

  defp resolve_skip(dry, keys) when is_list(keys) do
    Enum.reduce_while(keys, {:ok, MapSet.new()}, fn key, {:ok, acc} ->
      case Enum.find(dry.timeline_elements, &(&1.timeline_element.key == key)) do
        nil -> {:halt, {:error, "skip: no beat #{inspect(key)}"}}
        %{timeline_element: e} -> {:cont, {:ok, MapSet.put(acc, e.id)}}
      end
    end)
  end

  defp resolve_skip(_dry, _keys), do: {:error, "skip must be a list of beat keys"}

  defp resolve_whatif(dry, whatif) when is_map(whatif) do
    Enum.reduce_while(whatif, {:ok, %{}}, fn {key, mean}, {:ok, acc} ->
      case Enum.find(dry.participant_dims, &(&1.key == key)) do
        nil ->
          {:halt, {:error, "whatif: #{inspect(key)} is not a hand-counted value"}}

        _vd when not is_number(mean) ->
          {:halt, {:error, "whatif.#{key} must be a number"}}

        vd ->
          {lo, hi} = DryRun.whatif_range(vd)
          {:cont, {:ok, Map.put(acc, vd.id, mean |> max(lo) |> min(hi))}}
      end
    end)
  end

  defp resolve_whatif(_dry, _whatif),
    do: {:error, "whatif must be an object of value key → number"}

  defp strategy(nil), do: {:ok, nil}

  defp strategy(name) do
    case Enum.find(DryRun.strategies(), &(to_string(&1) == name)) do
      nil -> {:error, "strategy must be one of #{Enum.join(DryRun.strategies(), ", ")}"}
      strategy -> {:ok, strategy}
    end
  end

  defp runs(nil), do: {:ok, 1}
  defp runs(n) when is_integer(n) and n in 1..@max_runs, do: {:ok, n}
  defp runs(_n), do: {:error, "runs must be between 1 and #{@max_runs}"}

  # ── Output: ids → keys ────────────────────────────────────────────────

  defp report(dry, %{run: run, selections: selections, skipped: skipped}, strategy) do
    total = dry.decision_slots |> Map.values() |> Enum.map(&length/1) |> Enum.sum()

    %{
      strategy: strategy,
      decisions: decisions(dry, selections),
      undecided: total - map_size(selections),
      skipped:
        for {eid, slot, oid} <- skipped do
          %{
            beat: beat_key(dry, eid),
            slot: slot_name(dry, slot),
            option: option_key(dry, eid, oid),
            reason: "gate closed at this point"
          }
        end,
      board:
        Map.new(dry.groups, fn g ->
          {g.key, Map.new(dry.group_dims, &{&1.key, round2(Sim.get(run.sim, &1.id, g.id))})}
        end),
      globals: Map.new(dry.value_defs, &{&1.key, round2(run.globals[&1.id])}),
      at_limits: at_limits(dry, run.sim),
      overall_index: index(dry, run.overall_index),
      endings: endings(dry, run.ending_status)
    }
  end

  defp summary(dry, results, strategy) do
    scores = for %{run: %{overall_index: s}} <- results, is_number(s), do: s

    %{
      strategy: strategy,
      runs: length(results),
      overall_index:
        if(scores != [],
          do: %{
            min: round2(Enum.min(scores)),
            avg: round2(Enum.sum(scores) / length(scores)),
            max: round2(Enum.max(scores))
          }
        ),
      bands: count(for s <- scores, do: DryRun.band(dry, s, dry.scenario.source_locale)),
      top_ending:
        count(
          for %{run: run} <- results,
              do: List.first(endings(dry, run.ending_status).recommended) || "(none)"
        ),
      globals_avg:
        Map.new(dry.value_defs, fn vd ->
          values =
            for %{run: run} <- results, is_number(run.globals[vd.id]), do: run.globals[vd.id]

          {vd.key, if(values != [], do: round2(Enum.sum(values) / length(values)))}
        end),
      at_limits:
        count(
          for %{run: run} <- results,
              l <- at_limits(dry, run.sim),
              do: "#{l.group}.#{l.value} at #{l.at}"
        ),
      picks_skipped:
        count(
          for %{skipped: skipped} <- results,
              {eid, _slot, oid} <- skipped,
              do: option_key(dry, eid, oid)
        )
    }
  end

  defp decisions(dry, selections) do
    for %{timeline_element: e} <- dry.timeline_elements,
        eid = e.id,
        picks = for({{^eid, slot}, oid} <- selections, do: {slot, oid}),
        picks != [] do
      chosen =
        if e.kind == :event,
          do:
            Map.new(picks, fn {gid, oid} -> {slot_name(dry, gid), option_key(dry, e.id, oid)} end),
          else: picks |> hd() |> elem(1) |> then(&option_key(dry, e.id, &1))

      %{beat: e.key, kind: e.kind, picked: chosen}
    end
  end

  defp at_limits(dry, sim) do
    for g <- dry.groups,
        vd <- dry.group_dims,
        v = Sim.get(sim, vd.id, g.id),
        at = limit(v, vd),
        do: %{group: g.key, value: vd.key, at: at}
  end

  defp limit(v, %{max: max}) when is_number(max) and v >= max, do: "max"
  defp limit(v, %{min: min}) when is_number(min) and v <= min, do: "min"
  defp limit(_v, _vd), do: nil

  defp index(_dry, nil), do: nil

  defp index(dry, score),
    do: %{score: round2(score), band: DryRun.band(dry, score, dry.scenario.source_locale)}

  # Recommended endings by priority (higher first), as the console lists them.
  defp endings(dry, status) do
    by = fn wanted ->
      for e <- Enum.sort_by(dry.endings, &(-&1.priority)), status[e.id] == wanted, do: e.key
    end

    %{recommended: by.(:recommended), without_condition: by.(:open)}
  end

  defp beat_key(dry, eid),
    do:
      Enum.find_value(
        dry.timeline_elements,
        &(&1.timeline_element.id == eid && &1.timeline_element.key)
      )

  defp option_key(dry, eid, oid) do
    Enum.find_value(dry.timeline_elements, fn %{timeline_element: e, options: opts} ->
      e.id == eid && Enum.find_value(opts, &(&1.id == oid && &1.key))
    end)
  end

  defp slot_name(_dry, slot) when slot in [:winner, :outcome], do: to_string(slot)
  defp slot_name(dry, gid), do: Enum.find_value(dry.groups, &(&1.id == gid && &1.key))

  defp count(list), do: Enum.frequencies(list)

  defp round2(n) when is_number(n), do: Float.round(n * 1.0, 2)
  defp round2(nil), do: nil
end
