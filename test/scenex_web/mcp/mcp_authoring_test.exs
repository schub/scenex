defmodule ScenexWeb.MCPAuthoringTest do
  use ScenexWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Scenex.AccountsFixtures
  import Scenex.AuthoringFixtures

  alias Scenex.Accounts.Scope
  alias Scenex.{Authoring, Connections}

  setup do
    user = user_fixture()
    scope = Scope.for_user(user)
    {:ok, token, connection} = Connections.create_token(scope, %{name: "Writer"})
    %{user: user, scope: scope, token: token, connection: connection}
  end

  defp rpc(token, method, params) do
    build_conn()
    |> put_req_header("authorization", "Bearer " <> token)
    |> put_req_header("content-type", "application/json")
    |> post(~p"/mcp", Jason.encode!(%{jsonrpc: "2.0", id: 1, method: method, params: params}))
    |> json_response(200)
  end

  defp call(token, name, args) do
    %{"result" => result} = rpc(token, "tools/call", %{name: name, arguments: args})
    [%{"text" => text}] = result["content"]
    if result["isError"], do: {:error, text}, else: {:ok, Jason.decode!(text)}
  end

  test "builds a playable scenario from nothing", ctx do
    %{scope: scope, token: token, connection: connection, user: user} = ctx
    {:ok, _} = Connections.update_connection(scope, connection, %{may_create: true})

    assert {:ok, %{"id" => id, "key" => "Flood"}} =
             call(token, "create_scenario", %{
               key: "Flood",
               name: %{en: "The Flood"},
               tagline: %{en: "When the river rises"}
             })

    s = %{scenario: id}

    assert {:ok, _} =
             call(
               token,
               "upsert_values",
               Map.put(s, :items, [
                 %{key: "trust", name: %{en: "Trust"}, min: 0, max: 10}
               ])
             )

    assert {:ok, _} =
             call(
               token,
               "upsert_groups",
               Map.put(s, :items, [
                 %{key: "Gov", name: %{en: "Government"}, initial_values: %{trust: 5}},
                 %{key: "Press", name: %{en: "Press"}, initial_values: %{trust: 5}}
               ])
             )

    assert {:ok, _} =
             call(
               token,
               "upsert_beats",
               Map.put(s, :items, [%{key: "Rain", title: %{en: "Rain"}}])
             )

    assert {:ok, %{"results" => [_, _]}} =
             call(
               token,
               "upsert_options",
               Map.put(s, :items, [
                 %{
                   beat: "Rain",
                   key: "Dam",
                   group: "Gov",
                   name: %{en: "Build a dam"},
                   effects: [%{value: "trust", delta: 2}]
                 },
                 %{
                   beat: "Rain",
                   key: "Story",
                   group: "Press",
                   name: %{en: "Run the story"},
                   effects: [%{value: "trust", delta: -1}]
                 }
               ])
             )

    assert {:ok, %{"warnings" => []}} =
             call(
               token,
               "update_scenario",
               Map.put(s, :overall_index, %{
                 name: %{en: "Cohesion"},
                 formula: "trust",
                 min: 0,
                 max: 10,
                 bands: [%{en: "Broken"}, %{en: "Holding"}]
               })
             )

    scenario = Authoring.get_scenario!(id)
    assert Authoring.is_owner?(scenario, user)
    assert {:ok, doc} = call(token, "get_scenario", s)
    assert [%{"options" => [%{"key" => "Dam"}, %{"key" => "Story"}]}] = doc["timeline"]
    assert doc["overall_index"]["formula"] == "trust"

    # The dry run can play it straight away.
    {:ok, lv, _html} =
      build_conn()
      |> log_in_user(user)
      |> live(~p"/scenarios/#{id}/simulate")

    assert render(lv) =~ "0/2 decisions made"

    assert {:ok, %{"action" => "deleted"}} =
             call(
               token,
               "delete_entity",
               Map.merge(s, %{type: "option", key: "Story", beat: "Rain"})
             )
  end

  test "creating needs the switch", %{token: token} do
    assert {:error, "This connection may not create scenarios."} =
             call(token, "create_scenario", %{key: "X", name: %{en: "X"}})
  end

  test "read access can't write; no access looks like nothing", ctx do
    %{scope: scope, token: token, connection: connection, user: user} = ctx
    readable = scenario_fixture(user)
    hidden = scenario_fixture(user)
    {:ok, :read} = Connections.set_grant(scope, connection, readable, :read)

    item = %{items: [%{key: "G", name: %{en: "G"}}]}

    assert {:error, "This connection may only read this scenario."} =
             call(token, "upsert_groups", Map.put(item, :scenario, readable.id))

    assert {:error, "No scenario with that id" <> _} =
             call(token, "upsert_groups", Map.put(item, :scenario, hidden.id))

    assert {:error, _} =
             call(token, "delete_entity", %{scenario: readable.id, type: "group", key: "G"})

    assert Authoring.list_groups(readable) == []
  end

  test "a failing item rolls back the call and says why", ctx do
    %{scope: scope, token: token, connection: connection, user: user} = ctx
    scenario = scenario_fixture(user)
    {:ok, :write} = Connections.set_grant(scope, connection, scenario, :write)

    assert {:error, ~s{item 2 ("B"): name is required for a new group}} =
             call(token, "upsert_groups", %{
               scenario: scenario.id,
               items: [%{key: "A", name: %{en: "A"}}, %{key: "B"}]
             })

    assert Authoring.list_groups(scenario) == []
  end

  test "lists 14 tools and 3 prompts", %{token: token} do
    %{"result" => %{"tools" => tools}} = rpc(token, "tools/list", %{})
    assert length(tools) == 14

    assert ~w(create_scenario update_scenario upsert_values upsert_groups upsert_labels upsert_beats
              upsert_options upsert_endings upsert_pages delete_entity) --
             Enum.map(tools, & &1["name"]) == []

    %{"result" => %{"prompts" => prompts}} = rpc(token, "prompts/list", %{})

    assert Enum.map(prompts, & &1["name"]) ==
             ~w(draft_scenario balance_scenario translate_scenario)
  end

  test "a prompt fills in its arguments", %{token: token} do
    %{"result" => %{"messages" => [%{"role" => "user", "content" => %{"text" => text}}]}} =
      rpc(token, "prompts/get", %{
        name: "translate_scenario",
        arguments: %{scenario: "Mars", language: "Polish"}
      })

    assert text =~ ~s(Translate the scenario "Mars")
    assert text =~ "into Polish"

    assert %{"error" => %{"message" => "Missing argument(s): language"}} =
             rpc(token, "prompts/get", %{
               name: "translate_scenario",
               arguments: %{scenario: "Mars"}
             })
  end
end
