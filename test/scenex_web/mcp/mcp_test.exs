defmodule ScenexWeb.MCPTest do
  use ScenexWeb.ConnCase, async: true

  import Scenex.AccountsFixtures
  import Scenex.AuthoringFixtures

  alias Scenex.Accounts.Scope
  alias Scenex.{Connections, Media, Repo}

  setup do
    user = user_fixture()
    scope = Scope.for_user(user)
    {:ok, token, connection} = Connections.create_token(scope, %{name: "Test agent"})
    %{user: user, scope: scope, token: token, connection: connection}
  end

  defp rpc(conn, token, method, params \\ %{}, id \\ 1) do
    conn
    |> put_req_header("authorization", "Bearer " <> token)
    |> put_req_header("content-type", "application/json")
    |> put_req_header("accept", "application/json, text/event-stream")
    |> post(~p"/mcp", Jason.encode!(%{jsonrpc: "2.0", id: id, method: method, params: params}))
  end

  defp call_tool(conn, token, name, args \\ %{}) do
    %{"result" => result} =
      conn |> rpc(token, "tools/call", %{name: name, arguments: args}) |> json_response(200)

    result
  end

  defp tool_json(result) do
    refute result["isError"]
    [%{"type" => "text", "text" => text}] = result["content"]
    Jason.decode!(text)
  end

  describe "transport and authentication" do
    test "rejects a request without a valid token", %{conn: conn} do
      conn = post(conn, ~p"/mcp", %{jsonrpc: "2.0", id: 1, method: "ping"})
      assert json_response(conn, 401)
      assert [~s(Bearer realm="scenex") <> _] = get_resp_header(conn, "www-authenticate")

      conn = build_conn() |> rpc("sx_wrong", "ping")
      assert json_response(conn, 401)
    end

    test "a revoked token stops working", %{conn: conn, scope: scope, token: token, connection: c} do
      {:ok, _} = Connections.delete_connection(scope, c)
      assert conn |> rpc(token, "ping") |> json_response(401)
    end

    test "GET has no stream", %{conn: conn} do
      assert conn |> get(~p"/mcp") |> response(405)
    end

    test "a notification gets 202 and no body", %{conn: conn, token: token} do
      conn =
        conn
        |> put_req_header("authorization", "Bearer " <> token)
        |> put_req_header("content-type", "application/json")
        |> post(~p"/mcp", Jason.encode!(%{jsonrpc: "2.0", method: "notifications/initialized"}))

      assert response(conn, 202) == ""
    end

    test "batches and unknown methods are JSON-RPC errors", %{conn: conn, token: token} do
      batch =
        conn
        |> put_req_header("authorization", "Bearer " <> token)
        |> put_req_header("content-type", "application/json")
        |> post(~p"/mcp", Jason.encode!([%{jsonrpc: "2.0", id: 1, method: "ping"}]))
        |> json_response(200)

      assert batch["error"]["code"] == -32_600

      assert %{"error" => %{"code" => -32_601}} =
               build_conn() |> rpc(token, "resources/list") |> json_response(200)
    end
  end

  describe "initialize" do
    test "negotiates the version and sends instructions", %{conn: conn, token: token} do
      %{"result" => result} =
        conn
        |> rpc(token, "initialize", %{
          protocolVersion: "2025-06-18",
          capabilities: %{},
          clientInfo: %{name: "test", version: "1"}
        })
        |> json_response(200)

      assert result["protocolVersion"] == "2025-06-18"
      assert result["capabilities"]["tools"]
      assert result["serverInfo"]["name"] == "scenex"
      assert result["instructions"] =~ "get_authoring_guide"

      %{"result" => result} =
        build_conn()
        |> rpc(token, "initialize", %{protocolVersion: "1999-01-01"})
        |> json_response(200)

      assert result["protocolVersion"] == "2025-11-25"
    end
  end

  describe "tools" do
    test "lists the read tools, marked read-only", %{conn: conn, token: token} do
      %{"result" => %{"tools" => tools}} = conn |> rpc(token, "tools/list") |> json_response(200)
      read = ~w(list_scenarios get_scenario list_media get_authoring_guide)
      read_tools = Enum.filter(tools, &(&1["name"] in read))

      assert Enum.map(read_tools, & &1["name"]) == read
      assert Enum.all?(read_tools, &(&1["annotations"]["readOnlyHint"] == true))
    end

    test "list_scenarios shows only granted scenarios", ctx do
      %{conn: conn, user: user, scope: scope, token: token, connection: c} = ctx
      granted = scenario_fixture(user, %{key: "Granted", name: %{"en" => "Granted one"}})
      _hidden = scenario_fixture(user, %{key: "Hidden"})
      {:ok, :read} = Connections.set_grant(scope, c, granted, :read)

      assert %{"scenarios" => [s]} = conn |> call_tool(token, "list_scenarios") |> tool_json()
      assert s["id"] == granted.id
      assert s["name"] == "Granted one"
      assert s["access"] == "read"
    end

    test "get_scenario returns the document, or the same error for no access as for unknown",
         ctx do
      %{conn: conn, user: user, scope: scope, token: token, connection: c} = ctx
      granted = scenario_fixture(user, %{key: "Granted"})
      value_dimension_fixture(granted, key: "trust", name: %{"en" => "Trust"})
      hidden = scenario_fixture(user, %{key: "Hidden"})
      {:ok, :write} = Connections.set_grant(scope, c, granted, :write)

      doc = conn |> call_tool(token, "get_scenario", %{scenario: granted.id}) |> tool_json()
      assert doc["key"] == "Granted"
      assert doc["access"] == "write"
      assert [%{"key" => "trust"}] = doc["values"]

      no_access = build_conn() |> call_tool(token, "get_scenario", %{scenario: hidden.id})

      unknown =
        build_conn() |> call_tool(token, "get_scenario", %{scenario: Ecto.UUID.generate()})

      garbage = build_conn() |> call_tool(token, "get_scenario", %{scenario: "nope"})

      assert no_access["isError"]
      assert no_access == unknown
      assert unknown == garbage
    end

    test "list_media gives the permanent URLs", ctx do
      %{conn: conn, user: user, scope: scope, token: token, connection: c} = ctx
      scenario = scenario_fixture(user)
      {:ok, :read} = Connections.set_grant(scope, c, scenario, :read)

      {:ok, file} =
        Repo.insert(%Media.MediaFile{
          scenario_id: scenario.id,
          uploaded_by_id: user.id,
          filename: "flood.jpg",
          content_type: "image/jpeg",
          size: 1234
        })

      assert %{"media" => [m]} =
               conn |> call_tool(token, "list_media", %{scenario: scenario.id}) |> tool_json()

      assert m["url"] == "/media/#{file.id}/flood.jpg"
      assert m["kind"] == "image"
    end

    test "get_authoring_guide returns the guide", %{conn: conn, token: token} do
      result = call_tool(conn, token, "get_authoring_guide")
      refute result["isError"]
      [%{"text" => text}] = result["content"]
      assert text =~ "# Scenex authoring guide"
      assert text =~ "Supported locales: en"
    end

    test "an unknown tool is a protocol error", %{conn: conn, token: token} do
      assert %{"error" => %{"code" => -32_602}} =
               conn |> rpc(token, "tools/call", %{name: "drop_tables"}) |> json_response(200)
    end
  end
end
