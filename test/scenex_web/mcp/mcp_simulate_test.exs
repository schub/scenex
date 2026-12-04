defmodule ScenexWeb.MCPSimulateTest do
  use ScenexWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Scenex.AccountsFixtures
  import Scenex.AuthoringFixtures

  alias Scenex.Accounts.Scope
  alias Scenex.Authoring
  alias Scenex.Authoring.ByKey
  alias Scenex.Connections

  setup do
    user = user_fixture()
    scope = Scope.for_user(user)
    scenario = scenario_fixture(user)

    {:ok, _} =
      ByKey.upsert(scenario, "value", [
        %{"key" => "trust", "name" => %{"en" => "Trust"}, "min" => 0, "max" => 10},
        %{
          "key" => "mood",
          "name" => %{"en" => "Mood"},
          "input_scope" => "per_participant",
          "steps" => [%{"emoji" => "🙁"}, %{"emoji" => "😐"}, %{"emoji" => "🙂"}]
        }
      ])

    {:ok, _} =
      ByKey.upsert(scenario, "group", [
        %{"key" => "Gov", "name" => %{"en" => "Gov"}, "initial_values" => %{"trust" => 5}},
        %{"key" => "Press", "name" => %{"en" => "Press"}, "initial_values" => %{"trust" => 9}}
      ])

    {:ok, _} =
      ByKey.upsert(scenario, "beat", [
        %{"key" => "Rain", "title" => %{"en" => "Rain"}},
        %{"key" => "Law", "title" => %{"en" => "Law"}, "kind" => "election"}
      ])

    {:ok, _} =
      ByKey.upsert(scenario, "option", [
        %{
          "beat" => "Rain",
          "group" => "Gov",
          "key" => "Dam",
          "name" => %{"en" => "Dam"},
          "effects" => [%{"value" => "trust", "delta" => 3}]
        },
        %{
          "beat" => "Rain",
          "group" => "Press",
          "key" => "Story",
          "name" => %{"en" => "Story"},
          "effects" => [%{"value" => "trust", "delta" => 2}]
        },
        %{
          "beat" => "Law",
          "key" => "Yes",
          "name" => %{"en" => "Yes"},
          "effects" => [%{"value" => "trust", "group" => "Gov", "delta" => -1}]
        }
      ])

    {:ok, _} =
      ByKey.update_scenario(scenario, %{
        "overall_index" => %{"formula" => "(trust + mood) / 2", "min" => 0, "max" => 10}
      })

    {:ok, _} =
      ByKey.upsert(scenario, "ending", [
        %{
          "key" => "Calm",
          "title" => %{"en" => "Calm"},
          "condition" => "global(trust) >= 8",
          "priority" => 2
        },
        %{"key" => "Storm", "title" => %{"en" => "Storm"}, "condition" => "global(trust) < 8"}
      ])

    {:ok, token, connection} = Connections.create_token(scope, %{name: "Sim"})
    {:ok, :read} = Connections.set_grant(scope, connection, scenario, :read)

    %{user: user, scenario: Authoring.get_scenario!(scenario.id), token: token}
  end

  defp simulate(token, args) do
    %{"result" => result} =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token)
      |> put_req_header("content-type", "application/json")
      |> post(
        ~p"/mcp",
        Jason.encode!(%{
          jsonrpc: "2.0",
          id: 1,
          method: "tools/call",
          params: %{name: "simulate", arguments: args}
        })
      )
      |> json_response(200)

    [%{"text" => text}] = result["content"]
    if result["isError"], do: {:error, text}, else: {:ok, Jason.decode!(text)}
  end

  test "reproduces the Dry Run's numbers for the same picks", ctx do
    %{conn: conn, user: user, scenario: scenario, token: token} = ctx

    {:ok, report} =
      simulate(token, %{
        scenario: scenario.id,
        picks: %{"Rain" => %{"Gov" => "Dam"}, "Law" => "Yes"},
        whatif: %{"mood" => 3}
      })

    # The same clicks on the Dry Run page.
    {:ok, lv, _} = conn |> log_in_user(user) |> live(~p"/scenarios/#{scenario.id}/simulate")

    for key <- ["Dam", "Yes"],
        do: lv |> element("button[phx-click=toggle_option]", key) |> render_click()

    [mood] = Authoring.list_value_dimensions(scenario) |> Enum.filter(&(&1.key == "mood"))
    lv |> form("#whatif-#{mood.id}", %{"value" => mood.id, "mean" => "3"}) |> render_change()

    # Gov 5+3-1 = 7, Press 9 → Trust 8; index (8 + 3) / 2 = 5.5
    assert report["board"] == %{"Gov" => %{"trust" => 7.0}, "Press" => %{"trust" => 9.0}}
    assert report["globals"]["trust"] == 8.0
    assert report["overall_index"]["score"] == 5.5
    assert lv |> element("#overall-index") |> render() =~ "5.5"
    assert render(lv) =~ "2/3 decisions made"
    assert report["undecided"] == 1

    assert report["endings"]["recommended"] == ["Calm"]
    assert lv |> element("#endings li", "Calm") |> render() =~ "recommended"

    assert [
             %{"beat" => "Rain", "picked" => %{"Gov" => "Dam"}},
             %{"beat" => "Law", "picked" => "Yes"}
           ] =
             report["decisions"]
  end

  test "a strategy fills the rest; several runs give distributions", %{scenario: s, token: token} do
    {:ok, careful} =
      simulate(token, %{scenario: s.id, strategy: "careful", whatif: %{"mood" => 2}})

    assert careful["undecided"] == 0
    assert careful["at_limits"] == [%{"group" => "Press", "value" => "trust", "at" => "max"}]

    {:ok, summary} =
      simulate(token, %{scenario: s.id, strategy: "random", runs: 50, whatif: %{"mood" => 2}})

    assert summary["runs"] == 50
    assert %{"min" => _, "avg" => _, "max" => _} = summary["overall_index"]
    assert summary["top_ending"] |> Map.values() |> Enum.sum() == 50
  end

  test "skip leaves beats out, picks included", %{scenario: s, token: token} do
    {:ok, report} =
      simulate(token, %{
        scenario: s.id,
        strategy: "careful",
        skip: ["Law"],
        picks: %{"Law" => "Yes"},
        whatif: %{"mood" => 2}
      })

    assert Enum.map(report["decisions"], & &1["beat"]) == ["Rain"]
    assert report["undecided"] == 1

    assert {:error, "skip: no beat \"Nope\""} = simulate(token, %{scenario: s.id, skip: ["Nope"]})
  end

  test "names bad input precisely", %{scenario: s, token: token} do
    assert {:error, "picks: no beat \"Nope\""} =
             simulate(token, %{scenario: s.id, picks: %{"Nope" => "x"}})

    assert {:error, "picks.Rain: Press has no option \"Dam\""} =
             simulate(token, %{scenario: s.id, picks: %{"Rain" => %{"Press" => "Dam"}}})

    assert {:error, "picks.Rain: an event takes {group key: option key}"} =
             simulate(token, %{scenario: s.id, picks: %{"Rain" => "Dam"}})

    assert {:error, "whatif: \"trust\" is not a hand-counted value"} =
             simulate(token, %{scenario: s.id, whatif: %{"trust" => 3}})

    assert {:error, "strategy must be" <> _} =
             simulate(token, %{scenario: s.id, strategy: "bold"})

    assert {:error, "runs must be" <> _} = simulate(token, %{scenario: s.id, runs: 10_000})
  end
end
