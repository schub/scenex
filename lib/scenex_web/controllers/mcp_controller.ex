defmodule ScenexWeb.MCPController do
  @moduledoc """
  The MCP endpoint (ADR 0027): Streamable HTTP at `/mcp`. A client POSTs one
  JSON-RPC message and gets a JSON response (or `202` for a notification).
  No server-initiated stream, so `GET` is `405`.

  Authentication: `Authorization: Bearer <token>` — an OAuth access token
  (`Scenex.OAuth`) or a personal access token (`Scenex.Connections`). A
  missing or bad token gets `401` pointing to the OAuth metadata, which is
  how a client such as Claude discovers it should log in. The protocol
  itself is `ScenexWeb.MCP.Server`.
  """
  use ScenexWeb, :controller

  alias Scenex.{Connections, OAuth}
  alias ScenexWeb.MCP.Server

  def handle(conn, _params) do
    with {:ok, scope} <- authenticate(conn) do
      case Server.handle(message(conn), scope) do
        {:reply, response} -> json(conn, response)
        :noreply -> send_resp(conn, 202, "")
      end
    else
      :error ->
        conn
        |> put_resp_header(
          "www-authenticate",
          ~s(Bearer realm="scenex", error="invalid_token", resource_metadata="#{ScenexWeb.OAuthController.resource_metadata_url(conn)}")
        )
        |> put_status(401)
        |> json(%{error: "A valid Scenex access token is required."})
    end
  end

  def method_not_allowed(conn, _params) do
    conn
    |> put_resp_header("allow", "POST")
    |> send_resp(405, "")
  end

  defp authenticate(conn) do
    case get_req_header(conn, "authorization") do
      ["Bearer " <> token] -> verify(String.trim(token))
      _ -> :error
    end
  end

  # OAuth access tokens (sxa_…) or personal access tokens (sx_…).
  defp verify("sxa_" <> _ = token), do: OAuth.verify_access_token(token)
  defp verify(token), do: Connections.verify_token(token)

  # Plug.Parsers puts a JSON array (a batch, which we don't take) under "_json".
  defp message(%{body_params: %{"_json" => _batch}}), do: :batch
  defp message(%{body_params: params}), do: params
end
