defmodule Scenex.Authoring.DocumentTest do
  use Scenex.DataCase, async: true

  import Scenex.AccountsFixtures
  import Scenex.AuthoringFixtures

  alias Scenex.Authoring
  alias Scenex.Authoring.Document

  test "a scenario as one document, every reference by key" do
    scenario = scenario_fixture(user_fixture())
    stability = value_dimension_fixture(scenario, key: "stability", name: %{"en" => "Stability"})
    gov = group_fixture(scenario, key: "Gov", name: %{"en" => "Government"})
    media = group_fixture(scenario, key: "Media", name: %{"en" => "Media"})
    Authoring.set_group_initial_value(gov, stability, 5.0)

    event = timeline_element_fixture(scenario, key: "Blackout", position: 1)

    {:ok, crack} =
      Authoring.create_decision_option(event, gov, %{key: "Crack down", name: %{"en" => "Crack"}})

    Authoring.set_option_effect(crack, stability, 2.0)

    {:ok, vote} =
      Authoring.create_timeline_element(scenario, %{key: "Law", kind: :election, position: 2})

    {:ok, yes} =
      Authoring.create_decision_option(vote, nil, %{key: "Yes", name: %{"en" => "Yes"}})

    Authoring.set_option_effect(yes, stability, media, -1.0)

    doc = Document.build(scenario)

    assert doc.id == scenario.id
    assert [%{key: "stability", input_scope: :per_group, aggregation: "avg"}] = doc.values

    assert [%{key: "Gov", initial_values: %{"stability" => 5.0}}, %{key: "Media"} = m] =
             doc.groups

    refute Map.has_key?(m, :initial_values)

    assert [blackout, law] = doc.timeline
    assert %{key: "Blackout", kind: :event} = blackout

    assert [
             %{
               key: "Crack down",
               group: "Gov",
               effects: [%{value: "stability", delta: 2.0} = eff]
             }
           ] =
             blackout.options

    refute Map.has_key?(eff, :group)

    assert [%{key: "Yes", effects: [%{value: "stability", group: "Media", delta: -1.0}]} = y] =
             law.options

    refute Map.has_key?(y, :group)
    assert Jason.encode!(doc)
  end

  test "archived groups and their options are left out" do
    scenario = scenario_fixture(user_fixture())
    old = group_fixture(scenario, key: "Old")
    event = timeline_element_fixture(scenario, key: "Beat", position: 1)

    {:ok, _} =
      Authoring.create_decision_option(event, old, %{key: "Gone", name: %{"en" => "Gone"}})

    old |> Ecto.Changeset.change(archived_at: DateTime.utc_now(:second)) |> Repo.update!()

    doc = Document.build(scenario)
    refute Map.has_key?(doc, :groups)
    assert [%{key: "Beat"} = beat] = doc.timeline
    refute Map.has_key?(beat, :options)
  end

  test "locales limits every localized field" do
    scenario = scenario_fixture(user_fixture(), %{name: %{"en" => "Flood", "de" => "Flut"}})
    value_dimension_fixture(scenario, key: "trust", name: %{"en" => "Trust", "de" => "Vertrauen"})

    doc = Document.build(scenario, locales: ["de"])
    assert doc.name == %{"de" => "Flut"}
    assert [%{name: %{"de" => "Vertrauen"}}] = doc.values

    assert Document.build(scenario).name == %{"en" => "Flood", "de" => "Flut"}
  end
end
