defmodule ScenexWeb.UserLive.ConnectionsTest do
  use ScenexWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Scenex.AccountsFixtures
  import Scenex.AuthoringFixtures

  alias Scenex.Accounts.Scope
  alias Scenex.{Authoring, Connections}

  setup :register_and_log_in_user

  defp create_token(lv, attrs \\ %{name: "Claude Code"}) do
    lv |> form("#token-form", connection: attrs) |> render_submit()

    [token] =
      lv
      |> element("#token-value")
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.attribute("value")

    token
  end

  # What an agent with this token sees right now, over the real endpoint.
  defp mcp_scenarios(token) do
    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token)
      |> put_req_header("content-type", "application/json")
      |> post(
        ~p"/mcp",
        Jason.encode!(%{
          jsonrpc: "2.0",
          id: 1,
          method: "tools/call",
          params: %{name: "list_scenarios", arguments: %{}}
        })
      )

    case conn.status do
      200 ->
        %{"result" => %{"content" => [%{"text" => text}]}} = json_response(conn, 200)
        text |> Jason.decode!() |> Map.fetch!("scenarios") |> Map.new(&{&1["key"], &1["access"]})

      401 ->
        :unauthorized
    end
  end

  defp connection_id(scope), do: hd(Connections.list_connections(scope)).id

  test "is linked from the navigation and starts empty", %{conn: conn} do
    {:ok, lv, html} = live(conn, ~p"/users/settings/connections")
    assert html =~ ~s(href="/users/settings/connections")
    assert render(lv) =~ "No connected apps yet."
  end

  test "creates a token, shown once with the Claude Code command", %{conn: conn, scope: scope} do
    {:ok, lv, _html} = live(conn, ~p"/users/settings/connections")
    token = create_token(lv, %{name: "Laptop", may_create: "true"})

    assert "sx_" <> _ = token
    assert render(lv) =~ "claude mcp add --transport http scenex"
    assert [%{name: "Laptop", may_create: true}] = Connections.list_connections(scope)

    # Gone after a reload.
    {:ok, lv, _html} = live(conn, ~p"/users/settings/connections")
    refute has_element?(lv, "#token-value")
    assert has_element?(lv, "#connection-#{connection_id(scope)}", "Laptop")
  end

  test "a grant change reaches the agent on its next call", %{
    conn: conn,
    scope: scope,
    user: user
  } do
    scenario = scenario_fixture(user, %{key: "mars", name: %{"en" => "Mars"}})
    {:ok, lv, _html} = live(conn, ~p"/users/settings/connections")
    token = create_token(lv)
    cid = connection_id(scope)
    button = fn level -> "#grant-#{cid}-#{scenario.id} button[phx-value-level=#{level}]" end

    assert mcp_scenarios(token) == %{}

    lv |> element(button.("read")) |> render_click()
    assert mcp_scenarios(token) == %{"mars" => "read"}

    lv |> element(button.("write")) |> render_click()
    assert mcp_scenarios(token) == %{"mars" => "write"}
    assert lv |> element(button.("write")) |> render() =~ "btn-primary"

    lv |> element(button.("none")) |> render_click()
    assert mcp_scenarios(token) == %{}
  end

  test "revoking locks the agent out at once", %{conn: conn, scope: scope} do
    {:ok, lv, _html} = live(conn, ~p"/users/settings/connections")
    token = create_token(lv)
    assert mcp_scenarios(token) == %{}

    lv |> element("#revoke-#{connection_id(scope)}") |> render_click()
    assert mcp_scenarios(token) == :unauthorized
    assert render(lv) =~ "No connected apps yet."
  end

  test "write can't be given on a scenario the user only views", %{
    conn: conn,
    scope: scope,
    user: user
  } do
    viewable = scenario_fixture(user_fixture(), %{key: "theirs"})
    {:ok, _} = Authoring.add_member(viewable, user, :viewer)
    {:ok, _token, connection} = Connections.create_token(scope, %{name: "Agent"})

    {:ok, lv, _html} = live(conn, ~p"/users/settings/connections")
    write = "#grant-#{connection.id}-#{viewable.id} button[phx-value-level=write]"

    assert lv |> element(write) |> render() =~ "disabled"
    assert render(lv) =~ "you can only view it"
  end

  test "toggles may create", %{conn: conn, scope: scope} do
    {:ok, _token, connection} = Connections.create_token(scope, %{name: "Agent"})
    {:ok, lv, _html} = live(conn, ~p"/users/settings/connections")

    lv |> element("#may-create-#{connection.id}") |> render_click()
    assert [%{may_create: true}] = Connections.list_connections(scope)
  end

  test "only shows the user's own connections", %{conn: conn} do
    other = Scope.for_user(user_fixture())
    {:ok, _token, _c} = Connections.create_token(other, %{name: "Someone else's"})

    {:ok, _lv, html} = live(conn, ~p"/users/settings/connections")
    refute html =~ "Someone else&#39;s"
  end

  describe "without a recent login" do
    @describetag token_authenticated_at: DateTime.add(DateTime.utc_now(:second), -11, :minute)

    test "the page works, but creating a token asks to log in again", %{conn: conn, scope: scope} do
      {:ok, lv, _html} = live(conn, ~p"/users/settings/connections")

      assert {:error, {:redirect, %{to: "/users/log-in"}}} =
               lv |> form("#token-form", connection: %{name: "X"}) |> render_submit()

      assert Connections.list_connections(scope) == []
    end
  end
end
