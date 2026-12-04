defmodule ScenexWeb.MCP.Tools do
  @moduledoc """
  The MCP tools (ADR 0027), gathered from one module per area so parallel
  work stays out of each other's files. Each module implements
  `definitions/0` (name, short description, JSON Schema) and `call/3`,
  returning `{:ok, data}` (sent as JSON text), `{:text, string}`,
  `{:error, message}` (a tool error the agent can act on) or `:unknown`.

  Keep descriptions to a sentence: every definition is in the agent's
  context on every turn. Explanations belong in the authoring guide.
  """

  alias Scenex.Accounts.Scope

  @callback definitions() :: [map()]
  @callback call(name :: String.t(), arguments :: map(), scope :: %Scope{}) ::
              {:ok, term()} | {:text, String.t()} | {:error, String.t()} | :unknown

  @modules [
    ScenexWeb.MCP.Tools.Read,
    ScenexWeb.MCP.Tools.Authoring,
    ScenexWeb.MCP.Tools.Simulate
  ]

  def definitions, do: Enum.flat_map(@modules, & &1.definitions())

  @doc """
  Call a tool; the MCP `tools/call` result, or `:unknown`. Every call of a
  known tool is reported (`ScenexWeb.MCP.Telemetry`).
  """
  def call(name, arguments, scope) do
    result =
      ScenexWeb.MCP.Telemetry.tool_call(name, arguments, scope, fn ->
        Enum.reduce_while(@modules, :unknown, fn module, :unknown ->
          case module.call(name, arguments, scope) do
            :unknown -> {:cont, :unknown}
            result -> {:halt, result}
          end
        end)
      end)

    if result == :unknown, do: :unknown, else: result(result)
  end

  defp result({:ok, data}), do: content(Jason.encode!(data), false)
  defp result({:text, text}), do: content(text, false)
  defp result({:error, message}), do: content(message, true)

  defp content(text, error?), do: %{content: [%{type: "text", text: text}], isError: error?}

  @doc "The JSON Schema for a tool taking only a scenario id."
  def scenario_input do
    %{
      type: "object",
      properties: %{scenario: %{type: "string", description: "Scenario id (from list_scenarios)"}},
      required: ["scenario"]
    }
  end

  @doc "Annotations for a tool that only reads."
  def read_only, do: %{readOnlyHint: true, openWorldHint: false}
end
