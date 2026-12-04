defmodule Scenex.Authoring.DryRunTest do
  use Scenex.DataCase, async: true

  import Scenex.AccountsFixtures
  import Scenex.AuthoringFixtures

  alias Scenex.Authoring
  alias Scenex.Authoring.{ByKey, DryRun}

  # Two groups, Trust 0..10 starting at 5; the index is Trust's average.
  # Beat 1: each group can build (+2) or stall (-2). Beat 2: Gov's "Reform"
  # (+3) is gated on self(trust) >= 7.
  setup do
    scenario = scenario_fixture(user_fixture())

    {:ok, _} =
      ByKey.upsert(scenario, "value", [
        %{"key" => "trust", "name" => %{"en" => "Trust"}, "min" => 0, "max" => 10}
      ])

    {:ok, _} =
      ByKey.upsert(scenario, "group", [
        %{"key" => "Gov", "name" => %{"en" => "Gov"}, "initial_values" => %{"trust" => 5}},
        %{"key" => "Press", "name" => %{"en" => "Press"}, "initial_values" => %{"trust" => 5}}
      ])

    {:ok, _} =
      ByKey.upsert(scenario, "beat", [
        %{"key" => "One", "title" => %{"en" => "One"}},
        %{"key" => "Two", "title" => %{"en" => "Two"}}
      ])

    opt = fn beat, group, key, delta, extra ->
      Map.merge(
        %{
          "beat" => beat,
          "group" => group,
          "key" => key,
          "name" => %{"en" => key},
          "effects" => [%{"value" => "trust", "delta" => delta}]
        },
        extra
      )
    end

    {:ok, _} =
      ByKey.upsert(scenario, "option", [
        opt.("One", "Gov", "Gov builds", 2, %{}),
        opt.("One", "Gov", "Gov stalls", -2, %{}),
        opt.("One", "Press", "Press builds", 2, %{}),
        opt.("One", "Press", "Press stalls", -2, %{}),
        opt.("Two", "Gov", "Reform", 3, %{"condition" => "self(trust) >= 7"}),
        opt.("Two", "Gov", "Wait", 0, %{})
      ])

    {:ok, _} =
      ByKey.update_scenario(scenario, %{
        "overall_index" => %{
          "formula" => "trust",
          "min" => 0,
          "max" => 10,
          "bands" => [%{"en" => "Low"}, %{"en" => "High"}]
        }
      })

    scenario = Authoring.get_scenario!(scenario.id)
    %{dry: DryRun.load(scenario)}
  end

  defp option(dry, beat, group_key, key) do
    %{timeline_element: e, options: opts} =
      Enum.find(dry.timeline_elements, &(&1.timeline_element.key == beat))

    group = Enum.find(dry.groups, &(&1.key == group_key))
    {{e.id, group.id}, Enum.find(opts, &(&1.group_id == group.id and &1.key == key)).id}
  end

  test "run: the board, index, band and locks for some selections", %{dry: dry} do
    run = DryRun.run(dry, %{})
    assert run.overall_index == 5.0
    {_slot, reform} = option(dry, "Two", "Gov", "Reform")
    assert MapSet.member?(run.locked, reform)

    {slot, build} = option(dry, "One", "Gov", "Gov builds")
    run = DryRun.run(dry, %{slot => build})
    assert run.overall_index == 6.0
    refute MapSet.member?(run.locked, reform)
    assert DryRun.band(dry, 9.0, "en") == "High"
  end

  test "careful beats reckless, and only open options are played", %{dry: dry} do
    {:ok, careful, []} = DryRun.play(dry, %{}, :careful)
    {:ok, reckless, []} = DryRun.play(dry, %{}, :reckless)

    # Careful: both build (7, 7), then Gov reforms (10) → avg 8.5.
    assert DryRun.run(dry, careful).overall_index == 8.5
    # Reckless: both stall (3, 3); Reform is locked, Gov waits → avg 3.
    assert DryRun.run(dry, reckless).overall_index == 3.0
    {_slot, reform} = option(dry, "Two", "Gov", "Reform")
    refute reform in Map.values(reckless)
  end

  test "picks win over the strategy; a pick on a closed gate is skipped", %{dry: dry} do
    {stall_slot, stall} = option(dry, "One", "Gov", "Gov stalls")
    {reform_slot, reform} = option(dry, "Two", "Gov", "Reform")

    {:ok, selections, skipped} =
      DryRun.play(dry, %{stall_slot => stall, reform_slot => reform}, :careful)

    assert selections[stall_slot] == stall
    refute Map.has_key?(selections, reform_slot)
    assert [{_eid, _gid, ^reform}] = skipped
  end

  test "without a strategy, unpicked slots stay open", %{dry: dry} do
    assert {:ok, %{}, []} = DryRun.play(dry, %{}, nil)
  end

  test "scoring strategies need an Overall Index", %{dry: dry} do
    dry = %{dry | scenario: %{dry.scenario | overall_index_formula: nil}}
    assert DryRun.play(dry, %{}, :careful) == {:error, :needs_overall_index}
    assert {:ok, _, _} = DryRun.play(dry, %{}, :random)
  end
end
