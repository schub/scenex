defmodule ScenexWeb.MCP.TelemetryTest do
  # async: false — telemetry handlers are global and the log level is
  # raised for the log assertions.
  use ScenexWeb.ConnCase, async: false

  import ExUnit.CaptureLog
  import Scenex.AccountsFixtures
  import Scenex.AuthoringFixtures

  alias Scenex.Accounts.Scope
  alias Scenex.Connections
  alias Scenex.PromEx.ScenexPlugin

  @events [[:scenex, :mcp, :tool_call], [:scenex, :mcp, :auth], [:scenex, :oauth, :event]]

  def forward(event, measurements, metadata, pid),
    do: send(pid, {:telemetry, event, measurements, metadata})

  setup do
    user = user_fixture()
    scope = Scope.for_user(user)
    scenario = scenario_fixture(user, %{key: "mars"})
    {:ok, token, connection} = Connections.create_token(scope, %{name: "Agent"})
    {:ok, _} = Connections.set_grant(scope, connection, scenario, :read)

    handler = "mcp-telemetry-test-#{System.unique_integer()}"
    :telemetry.attach_many(handler, @events, &__MODULE__.forward/4, self())
    on_exit(fn -> :telemetry.detach(handler) end)

    %{token: token, connection: connection, scenario: scenario}
  end

  defp call_tool(token, name, args) do
    build_conn()
    |> put_req_header("authorization", "Bearer " <> token)
    |> put_req_header("content-type", "application/json")
    |> post(
      ~p"/mcp",
      Jason.encode!(%{
        jsonrpc: "2.0",
        id: 1,
        method: "tools/call",
        params: %{name: name, arguments: args}
      })
    )
    |> json_response(200)
  end

  # Logged at info; the test config drops everything below warning before
  # any per-process level applies, so raise it for the call (async: false).
  defp capture_info(fun) do
    level = Logger.level()
    Logger.configure(level: :info)

    try do
      capture_log([level: :info], fun)
    after
      Logger.configure(level: level)
    end
  end

  describe "tool calls" do
    test "a successful call is reported and logged", ctx do
      log =
        capture_info(fn -> call_tool(ctx.token, "get_scenario", %{scenario: ctx.scenario.id}) end)

      assert_receive {:telemetry, [:scenex, :mcp, :tool_call], %{duration: duration}, meta}
      assert is_integer(duration) and duration >= 0

      assert %{tool: "get_scenario", result: :ok, error: nil} = meta
      assert meta.connection_id == ctx.connection.id
      assert meta.scenario_id == ctx.scenario.id

      assert log =~ "MCP get_scenario ok in "
      assert log =~ "connection=#{ctx.connection.id}"
      assert log =~ "scenario=#{ctx.scenario.id}"
    end

    test "a refused call carries the message the agent got", ctx do
      log =
        capture_info(fn ->
          result =
            call_tool(ctx.token, "simulate", %{
              scenario: ctx.scenario.id,
              picks: %{"nope" => "x"}
            })

          assert result["result"]["isError"]
        end)

      assert_receive {:telemetry, [:scenex, :mcp, :tool_call], _,
                      %{tool: "simulate", result: :error, error: "picks: no beat \"nope\""}}

      assert log =~ ~s(MCP simulate error in )
      assert log =~ ~s(: picks: no beat "nope")
    end

    test "a write without write access is an error, too", ctx do
      call_tool(ctx.token, "update_scenario", %{scenario: ctx.scenario.id, name: %{"en" => "X"}})

      assert_receive {:telemetry, [:scenex, :mcp, :tool_call], _,
                      %{tool: "update_scenario", result: :error, error: error}}

      assert is_binary(error)
    end

    test "arguments are never logged, nor an id that isn't one", ctx do
      log =
        capture_info(fn ->
          call_tool(ctx.token, "get_scenario", %{scenario: "secret-looking-thing"})
        end)

      assert_receive {:telemetry, [:scenex, :mcp, :tool_call], _, %{scenario_id: nil}}
      refute log =~ "secret-looking-thing"
    end

    test "an unknown tool reports nothing", ctx do
      body = call_tool(ctx.token, "no_such_tool", %{})
      assert body["error"]["code"] == -32_602
      refute_receive {:telemetry, [:scenex, :mcp, :tool_call], _, _}
    end
  end

  describe "authentication" do
    test "every request reports its credential kind and result", ctx do
      call_tool(ctx.token, "list_scenarios", %{})

      assert_receive {:telemetry, [:scenex, :mcp, :auth], %{count: 1},
                      %{kind: :token, result: :ok}}

      build_conn() |> post(~p"/mcp", %{jsonrpc: "2.0", id: 1, method: "ping"})
      assert_receive {:telemetry, [:scenex, :mcp, :auth], _, %{kind: :none, result: :rejected}}

      call_tool_unauthorized("sxa_not-a-token")
      assert_receive {:telemetry, [:scenex, :mcp, :auth], _, %{kind: :oauth, result: :rejected}}
    end
  end

  defp call_tool_unauthorized(token) do
    build_conn()
    |> put_req_header("authorization", "Bearer " <> token)
    |> post(~p"/mcp", %{jsonrpc: "2.0", id: 1, method: "ping"})
    |> response(401)
  end

  describe "OAuth" do
    test "registration and its limit are reported" do
      register = fn ->
        build_conn()
        |> put_req_header("content-type", "application/json")
        |> post(
          ~p"/oauth/register",
          Jason.encode!(%{client_name: "Claude", redirect_uris: ["https://claude.ai/cb"]})
        )
      end

      for _ <- 1..20, do: register.()
      assert_receive {:telemetry, [:scenex, :oauth, :event], %{count: 1}, %{event: :registered}}

      assert register.().status == 429
      assert_receive {:telemetry, [:scenex, :oauth, :event], _, %{event: :rate_limited}}
    end
  end

  describe "Prometheus export" do
    # The metric definitions through the same reporter PromEx uses, without
    # PromEx itself (disabled in test).
    setup do
      name = :"mcp_metrics_#{System.unique_integer([:positive])}"

      metrics =
        ScenexPlugin.mcp_metrics().metrics ++
          Enum.flat_map(ScenexPlugin.polling_metrics([]), & &1.metrics)

      start_supervised!({TelemetryMetricsPrometheus.Core, name: name, metrics: metrics})
      # It attaches its handlers after starting; wait until it has.
      _ = :sys.get_state(name)
      %{reporter: name}
    end

    test "tool calls, auth, OAuth and connections, without ids", ctx do
      call_tool(ctx.token, "get_scenario", %{scenario: ctx.scenario.id})
      call_tool(ctx.token, "simulate", %{scenario: ctx.scenario.id, picks: %{"nope" => "x"}})
      ScenexPlugin.measure_platform()

      text = TelemetryMetricsPrometheus.Core.scrape(ctx.reporter)

      assert text =~ ~s(scenex_mcp_tool_calls_total{result="ok",tool="get_scenario"} 1)
      assert text =~ ~s(scenex_mcp_tool_calls_total{result="error",tool="simulate"} 1)
      assert text =~ ~s(scenex_mcp_tool_call_duration_milliseconds_bucket{tool="get_scenario",le=)
      assert text =~ ~s(scenex_mcp_auth_total{kind="token",result="ok"} 2)
      assert text =~ ~s(scenex_platform_connections{kind="token"} )
      assert text =~ ~s(scenex_platform_connections_active{kind="oauth"} 0)
      assert text =~ "scenex_platform_oauth_clients_pending "

      for id <- [ctx.connection.id, ctx.scenario.id], do: refute(text =~ id)
      refute text =~ "connection_id"
    end
  end
end
