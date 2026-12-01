defmodule ScenexWeb.SimulateLiveTest do
  use ScenexWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Scenex.AuthoringFixtures

  alias Scenex.Authoring

  setup :register_and_log_in_user

  defp civitas_min(%{user: user}) do
    scenario = scenario_fixture(user)

    stability =
      value_dimension_fixture(scenario,
        key: "stability",
        name: %{"en" => "Stability"},
        aggregation: "avg",
        min: 0.0,
        max: 10.0
      )

    gov = group_fixture(scenario, key: "Gov", name: %{"en" => "Government"})
    Authoring.set_group_initial_value(gov, stability, 5.0)

    timeline_element =
      timeline_element_fixture(scenario,
        key: "Blackout",
        title: %{"en" => "Blackout"},
        position: 1
      )

    {:ok, option} =
      Authoring.create_decision_option(timeline_element, gov, %{
        key: "Crack down",
        name: %{"en" => "Crack down"}
      })

    Authoring.set_option_effect(option, stability, 2.0)

    %{
      scenario: scenario,
      stability: stability,
      gov: gov,
      timeline_element: timeline_element,
      option: option
    }
  end

  setup :civitas_min

  defp toggle_selector(element_id, slot, option_id) do
    ~s{button[phx-click=toggle_option][phx-value-timeline_element="#{element_id}"]} <>
      ~s{[phx-value-slot="#{slot}"][phx-value-option="#{option_id}"]}
  end

  test "shows the starting board", %{conn: conn, scenario: scenario} do
    {:ok, _lv, html} = live(conn, ~p"/scenarios/#{scenario.id}/simulate")

    assert html =~ "Dry run"
    assert html =~ "Government"
    assert html =~ "Stability"
    assert html =~ "Global"
  end

  test "picking an option applies its effect and toggling it off reverts", %{
    conn: conn,
    scenario: scenario,
    timeline_element: timeline_element,
    gov: gov,
    option: option
  } do
    {:ok, lv, _html} = live(conn, ~p"/scenarios/#{scenario.id}/simulate")

    sel = toggle_selector(timeline_element.id, gov.id, option.id)

    html = lv |> element(sel) |> render_click()
    assert html =~ "1/1 decisions made"
    # Government stability 5 + 2 = 7
    assert html =~ "7"

    html = lv |> element(sel) |> render_click()
    assert html =~ "0/1 decisions made"
  end

  test "reset clears all selections", %{
    conn: conn,
    scenario: scenario,
    timeline_element: timeline_element,
    gov: gov,
    option: option
  } do
    {:ok, lv, _html} = live(conn, ~p"/scenarios/#{scenario.id}/simulate")

    lv |> element(toggle_selector(timeline_element.id, gov.id, option.id)) |> render_click()
    html = lv |> element("button[phx-click=reset]") |> render_click()

    assert html =~ "0/1 decisions made"
  end

  test "an earlier decision unlocks a gated later option", %{
    conn: conn,
    scenario: scenario,
    gov: gov,
    timeline_element: element1,
    option: option1
  } do
    # Element 2 (after element 1) has an option gated on self(stability) >= 6.
    element2 =
      timeline_element_fixture(scenario,
        key: "Aftermath",
        title: %{"en" => "Aftermath"},
        position: 2
      )

    {:ok, gated} =
      Authoring.create_decision_option(element2, gov, %{
        key: "Push through",
        name: %{"en" => "Push through"},
        condition: "self(stability) >= 6"
      })

    {:ok, lv, html} = live(conn, ~p"/scenarios/#{scenario.id}/simulate")

    gated_sel = toggle_selector(element2.id, gov.id, gated.id)

    # Stability starts at 5 -> gate closed, button disabled with a lock.
    assert html =~ "🔒"
    assert lv |> element(gated_sel) |> render() =~ "disabled"

    # Picking element 1's +2 option raises stability to 7 -> gate opens.
    lv |> element(toggle_selector(element1.id, gov.id, option1.id)) |> render_click()

    refute lv |> element(gated_sel) |> render() =~ "disabled"
    assert lv |> element(gated_sel) |> render() =~ "✓"
  end

  test "declaring an election winner applies its outcome matrix", %{
    conn: conn,
    scenario: scenario,
    stability: stability,
    gov: gov
  } do
    media = group_fixture(scenario, key: "Media", name: %{"en" => "Media"})
    Authoring.set_group_initial_value(media, stability, 5.0)

    {:ok, election} =
      Authoring.create_timeline_element(scenario, %{
        key: "Emergency law",
        title: %{"en" => "Emergency law"},
        kind: :election,
        position: 2
      })

    {:ok, yes} =
      Authoring.create_decision_option(election, nil, %{
        key: "Yes",
        name: %{"en" => "Pass it"}
      })

    Authoring.set_option_effect(yes, stability, gov, 3.0)
    Authoring.set_option_effect(yes, stability, media, -2.0)

    {:ok, lv, html} = live(conn, ~p"/scenarios/#{scenario.id}/simulate")

    assert html =~ "declare the winning option"
    assert html =~ "Government: Stability +3"

    html = lv |> element(toggle_selector(election.id, "winner", yes.id)) |> render_click()

    # Gov 5+3=8, Media 5-2=3, global avg (8+3)/2 = 5.5
    assert html =~ "8"
    assert html =~ "3"
    assert html =~ "5.5"
  end

  test "adjudicating a sidequest applies the chosen bundle", %{
    conn: conn,
    scenario: scenario,
    stability: stability,
    gov: gov
  } do
    {:ok, sidequest} =
      Authoring.create_timeline_element(scenario, %{
        key: "Leak",
        title: %{"en" => "Leak"},
        kind: :sidequest,
        position: 2
      })

    {:ok, success} =
      Authoring.create_decision_option(sidequest, nil, %{
        key: "It worked",
        name: %{"en" => "It worked"},
        outcome: :success
      })

    Authoring.set_option_effect(success, stability, gov, 2.0)

    {:ok, lv, html} = live(conn, ~p"/scenarios/#{scenario.id}/simulate")

    assert html =~ "GM adjudicates"

    html = lv |> element(toggle_selector(sidequest.id, "outcome", success.id)) |> render_click()

    # Gov stability 5 + 2 = 7
    assert html =~ "7"
    assert html =~ "1/2 decisions made"
  end

  test "shows the overall index and its precise current band, updating live", %{
    conn: conn,
    scenario: scenario,
    timeline_element: timeline_element,
    gov: gov,
    option: option
  } do
    {:ok, _} =
      Authoring.update_scenario(scenario, %{
        overall_index_formula: "stability",
        overall_index_min: 0.0,
        overall_index_max: 10.0
      })

    {:ok, _} =
      Authoring.create_overall_index_band(scenario, %{name: %{"en" => "Breakdown"}, position: 0})

    {:ok, _} =
      Authoring.create_overall_index_band(scenario, %{name: %{"en" => "In Bloom"}, position: 1})

    {:ok, lv, html} = live(conn, ~p"/scenarios/#{scenario.id}/simulate")

    # Gov stability starts at 5 -> avg 5 -> worst band ("Breakdown").
    assert html =~ "Overall Index:"
    assert html =~ "Breakdown"

    # +2 stability -> avg 7 -> best band ("In Bloom").
    html =
      lv |> element(toggle_selector(timeline_element.id, gov.id, option.id)) |> render_click()

    assert html =~ "7"
    assert html =~ "In Bloom"
  end

  test "overall index section is silent without bands or without formula/range", %{
    conn: conn,
    scenario: scenario
  } do
    {:ok, _lv, html} = live(conn, ~p"/scenarios/#{scenario.id}/simulate")
    refute html =~ "Overall Index:"

    {:ok, _} =
      Authoring.update_scenario(scenario, %{
        overall_index_formula: "stability",
        overall_index_min: 0.0,
        overall_index_max: 10.0
      })

    {:ok, _lv2, html2} = live(conn, ~p"/scenarios/#{scenario.id}/simulate")
    assert html2 =~ "Overall Index:"
    assert html2 =~ "no bands defined yet"
  end

  test "endings are recommended by the current board", %{
    conn: conn,
    scenario: scenario,
    timeline_element: element,
    gov: gov,
    option: option
  } do
    {:ok, _stable} =
      Authoring.create_ending(scenario, %{
        key: "Stabilized",
        title: %{"en" => "Stabilized"},
        condition: "global(stability) >= 6"
      })

    {:ok, _open} =
      Authoring.create_ending(scenario, %{
        key: "Muddling through",
        title: %{"en" => "Muddling through"}
      })

    {:ok, lv, html} = live(conn, ~p"/scenarios/#{scenario.id}/simulate")

    # Start: stability 5 -> condition not met
    assert html =~ "not matching"
    assert html =~ "no condition"
    refute html =~ ">recommended<"

    # +2 stability -> global 7 -> recommended
    html = lv |> element(toggle_selector(element.id, gov.id, option.id)) |> render_click()
    assert html =~ "recommended"
  end

  test "the board, index and endings sit in an always-visible panel", %{
    conn: conn,
    scenario: scenario
  } do
    {:ok, _} = Authoring.create_ending(scenario, %{key: "Any", title: %{"en" => "Any"}})
    {:ok, lv, _html} = live(conn, ~p"/scenarios/#{scenario.id}/simulate")

    assert has_element?(lv, "#board-panel #board")
    assert has_element?(lv, "#board-panel #endings")
    assert has_element?(lv, "#beats #beat-" <> first_beat_id(scenario))
  end

  test "the timeline shows each beat's progress", %{
    conn: conn,
    scenario: scenario,
    timeline_element: timeline_element,
    gov: gov,
    option: option
  } do
    {:ok, lv, _html} = live(conn, ~p"/scenarios/#{scenario.id}/simulate")
    row = "#beat-row-#{timeline_element.id}"

    assert lv |> element(row) |> render() =~ "0/1"
    lv |> element(toggle_selector(timeline_element.id, gov.id, option.id)) |> render_click()
    assert lv |> element(row) |> render() =~ "1/1"
    assert lv |> element(row) |> render() =~ "✓"
  end

  test "the last click's change shows on the board", %{
    conn: conn,
    scenario: scenario,
    stability: stability,
    timeline_element: timeline_element,
    gov: gov,
    option: option
  } do
    {:ok, lv, _html} = live(conn, ~p"/scenarios/#{scenario.id}/simulate")
    cell = "#cell-#{stability.id}-#{gov.id}"

    refute lv |> element(cell) |> render() =~ "(+2)"
    lv |> element(toggle_selector(timeline_element.id, gov.id, option.id)) |> render_click()
    assert lv |> element(cell) |> render() =~ "(+2)"
    assert lv |> element("#global-#{stability.id}") |> render() =~ "(+2)"

    lv |> element(toggle_selector(timeline_element.id, gov.id, option.id)) |> render_click()
    assert lv |> element(cell) |> render() =~ "(-2)"
  end

  test "an option carries a preview of what clicking it would change", %{
    conn: conn,
    scenario: scenario,
    stability: stability,
    timeline_element: timeline_element,
    gov: gov,
    option: option
  } do
    {:ok, lv, _html} = live(conn, ~p"/scenarios/#{scenario.id}/simulate")
    button = toggle_selector(timeline_element.id, gov.id, option.id)

    assert preview(lv, button) == %{
             "cell-#{stability.id}-#{gov.id}" => "+2",
             "global-#{stability.id}" => "+2"
           }

    # Once picked, clicking again would take it back.
    lv |> element(button) |> render_click()
    assert preview(lv, button)["cell-#{stability.id}-#{gov.id}"] == "−2"
  end

  test "a what-if hand count feeds the overall index", %{conn: conn, scenario: scenario} do
    mood =
      value_dimension_fixture(scenario,
        key: "mood",
        name: %{"en" => "Mood"},
        input_scope: :per_participant,
        min: 1.0,
        max: 4.0
      )

    {:ok, _} =
      Authoring.update_scenario(scenario, %{
        overall_index_formula: "mood",
        overall_index_min: 1.0,
        overall_index_max: 4.0
      })

    {:ok, lv, html} = live(conn, ~p"/scenarios/#{scenario.id}/simulate")

    # No tally yet: the index can't be computed, the what-if says so.
    refute html =~ "Overall Index:"
    assert lv |> element("#whatif-#{mood.id}") |> render() =~ "not set"

    html =
      lv
      |> form("#whatif-#{mood.id}", %{"value" => mood.id, "mean" => "3.5"})
      |> render_change()

    assert html =~ "Overall Index:"
    assert lv |> element("#overall-index") |> render() =~ "3.5"

    lv |> element("#whatif-#{mood.id} button[phx-click=clear_whatif]") |> render_click()
    refute render(lv) =~ "Overall Index:"
  end

  test "switching the content language", %{conn: conn, scenario: scenario, gov: gov} do
    {:ok, _} = Authoring.update_group(gov, %{name: %{"en" => "Government", "de" => "Regierung"}})
    {:ok, lv, _html} = live(conn, ~p"/scenarios/#{scenario.id}/simulate")

    html = lv |> form("#locale-form", %{"locale" => "de"}) |> render_change()
    assert html =~ "Regierung"
  end

  defp first_beat_id(scenario) do
    [e | _] = Authoring.list_timeline_elements(scenario)
    e.id
  end

  defp preview(lv, selector) do
    [json] =
      lv
      |> element(selector)
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.attribute("data-preview")

    Jason.decode!(json)
  end
end
