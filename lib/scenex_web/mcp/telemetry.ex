defmodule ScenexWeb.MCP.Telemetry do
  @moduledoc """
  What the MCP server reports (ADR 0027, metrics per ADR 0026). Every tool
  call emits one `:telemetry` event; the log line below and the Prometheus
  metrics in `Scenex.PromEx.ScenexPlugin` are both built from it, so they
  can't disagree.

    * `[:scenex, :mcp, :tool_call]` — measurements `%{duration}` (native
      time units); metadata `%{tool, result, error, connection_id,
      scenario_id}`. `result` is `:ok`, `:error` (the tool refused, with
      the message the agent got in `error`) or `:exception` (it crashed).
      Unknown tool names emit nothing, so `tool` stays one of ours.
    * `[:scenex, :mcp, :auth]` — measurements `%{count: 1}`; metadata
      `%{kind, result}` for every request to `/mcp`: `kind` is `:oauth`
      (an `sxa_` token), `:token` (a personal access token) or `:none` (no
      bearer token); `result` is `:ok` or `:rejected`.

  OAuth emits its own `[:scenex, :oauth, :event]` (`Scenex.OAuth`).

  `attach_logger/0` (called on application start) logs each tool call on
  one line — tool, result, duration, connection, scenario and the error
  text — at `info`, or `error` for a crash. Arguments and tokens are never
  logged; ids are, in the log only, never as metric labels.
  """

  require Logger

  alias Scenex.Accounts.Scope

  @tool_call [:scenex, :mcp, :tool_call]
  @auth [:scenex, :mcp, :auth]
  @max_error 500

  @doc """
  Run a tool through `fun` and report it. `fun` returns the tool's result
  (`{:ok, _}`, `{:text, _}`, `{:error, message}`) or `:unknown`, which is
  passed through without a report. A raise is reported and re-raised.
  """
  def tool_call(name, arguments, %Scope{} = scope, fun) do
    start = System.monotonic_time()

    result =
      try do
        fun.()
      rescue
        exception ->
          emit_tool_call(name, arguments, scope, start, :exception, Exception.message(exception))
          reraise exception, __STACKTRACE__
      end

    case result do
      :unknown -> :unknown
      {:error, message} -> emit_tool_call(name, arguments, scope, start, :error, message)
      _ok -> emit_tool_call(name, arguments, scope, start, :ok, nil)
    end

    result
  end

  defp emit_tool_call(name, arguments, scope, start, result, error) do
    :telemetry.execute(
      @tool_call,
      %{duration: System.monotonic_time() - start},
      %{
        tool: name,
        result: result,
        error: error && String.slice(error, 0, @max_error),
        connection_id: scope.connection && scope.connection.id,
        scenario_id: scenario_id(arguments)
      }
    )
  end

  # Only a well-formed id goes into the log; anything else the agent sent is
  # left out rather than echoed.
  defp scenario_id(%{"scenario" => id}) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> id
      :error -> nil
    end
  end

  defp scenario_id(_arguments), do: nil

  @doc "Report how a request to `/mcp` authenticated."
  def auth(kind, result) when kind in [:oauth, :token, :none] and result in [:ok, :rejected],
    do: :telemetry.execute(@auth, %{count: 1}, %{kind: kind, result: result})

  # ── Log ───────────────────────────────────────────────────────────────

  @doc "Log every tool call (idempotent)."
  def attach_logger do
    :telemetry.detach(__MODULE__)
    :telemetry.attach(__MODULE__, @tool_call, &__MODULE__.log/4, nil)
  end

  @doc false
  def log(@tool_call, %{duration: duration}, meta, _config) do
    level = if meta.result == :exception, do: :error, else: :info

    Logger.log(level, fn ->
      ms = System.convert_time_unit(duration, :native, :microsecond) / 1000

      [
        "MCP ",
        meta.tool,
        " ",
        Atom.to_string(meta.result),
        " in ",
        :erlang.float_to_binary(ms, decimals: 1),
        "ms",
        if(meta.connection_id, do: [" connection=", meta.connection_id], else: []),
        if(meta.scenario_id, do: [" scenario=", meta.scenario_id], else: []),
        if(meta.error, do: [": ", meta.error], else: [])
      ]
    end)
  end
end
