defmodule ScenexWeb.MCP.Server do
  @moduledoc """
  The MCP protocol (ADR 0027): one JSON-RPC 2.0 message in, at most one
  response out. Transport and authentication live in
  `ScenexWeb.MCPController`; the tools in `ScenexWeb.MCP.Tools`.

  Stateless: no MCP session ids, no server-initiated messages, no batches.
  Every call runs with the connection's scope, so `Scenex.Connections`
  decides what it may see.
  """

  alias Scenex.Accounts.Scope
  alias ScenexWeb.MCP.{Prompts, Tools}

  @protocol_versions ["2025-11-25", "2025-06-18", "2025-03-26"]

  # Sent once on connect; the agent reads it without asking. Keep it short —
  # details belong in the authoring guide.
  @instructions """
  Scenex authors and runs live, facilitator-led megagames for theatre. A scenario \
  has values (the metrics), groups (the teams), a timeline of beats (event: each group \
  picks; vote: the whole room picks; wildcard: one player's task, judged by the GM), \
  endings and scoreboard pages. You only see the scenarios this connection was granted. \
  Every entity has a key: for authors and the GM only, never shown to the audience. \
  Audience text is in localized fields (locale -> text; the scenario's source_locale \
  always filled). Call get_authoring_guide before explaining or writing formulas, \
  conditions or scenario content. After changing numbers, check them with simulate. \
  Show the user your plan before larger changes.\
  """

  @type response :: {:reply, map()} | :noreply

  @doc "Handle one decoded JSON-RPC message."
  @spec handle(term(), %Scope{}) :: response()
  def handle(%{"jsonrpc" => "2.0", "method" => method, "id" => id} = message, scope) do
    case request(method, message["params"] || %{}, scope) do
      {:ok, result} -> {:reply, %{jsonrpc: "2.0", id: id, result: result}}
      {:error, code, text} -> {:reply, error(id, code, text)}
    end
  end

  # A notification (no id) never gets a response.
  def handle(%{"jsonrpc" => "2.0", "method" => _method}, _scope), do: :noreply

  def handle(_message, _scope), do: {:reply, error(nil, -32_600, "Invalid request")}

  defp request("initialize", params, _scope) do
    {:ok,
     %{
       protocolVersion: negotiate(params["protocolVersion"]),
       capabilities: %{tools: %{listChanged: false}, prompts: %{listChanged: false}},
       serverInfo: %{name: "scenex", title: "Scenex", version: version()},
       instructions: @instructions
     }}
  end

  defp request("ping", _params, _scope), do: {:ok, %{}}

  defp request("tools/list", _params, _scope), do: {:ok, %{tools: Tools.definitions()}}

  defp request("tools/call", %{"name" => name} = params, scope) when is_binary(name) do
    case Tools.call(name, params["arguments"] || %{}, scope) do
      :unknown -> {:error, -32_602, "Unknown tool: #{name}"}
      result -> {:ok, result}
    end
  end

  defp request("tools/call", _params, _scope), do: {:error, -32_602, "Missing tool name"}

  defp request("prompts/list", _params, _scope), do: {:ok, %{prompts: Prompts.list()}}

  defp request("prompts/get", %{"name" => name} = params, _scope) when is_binary(name) do
    case Prompts.get(name, params["arguments"] || %{}) do
      {:ok, prompt} -> {:ok, prompt}
      {:error, message} -> {:error, -32_602, message}
    end
  end

  defp request(method, _params, _scope), do: {:error, -32_601, "Method not found: #{method}"}

  # The client's version if we speak it, else our latest (the client decides
  # whether it can live with that).
  defp negotiate(version) when version in @protocol_versions, do: version
  defp negotiate(_version), do: hd(@protocol_versions)

  defp version, do: :scenex |> Application.spec(:vsn) |> to_string()

  @doc "A JSON-RPC error response."
  def error(id, code, message),
    do: %{jsonrpc: "2.0", id: id, error: %{code: code, message: message}}
end
