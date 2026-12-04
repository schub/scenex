defmodule ScenexWeb.Plugs.CORS do
  @moduledoc """
  Open CORS for the machine endpoints (MCP, OAuth discovery, registration,
  token) so browser-based MCP clients work too. Safe because these accept
  bearer tokens or client credentials, never cookies. Answers preflight
  `OPTIONS` requests itself.
  """
  import Plug.Conn

  def init(opts), do: opts

  def call(conn, _opts) do
    conn =
      conn
      |> put_resp_header("access-control-allow-origin", "*")
      |> put_resp_header("access-control-allow-methods", "GET, POST, DELETE, OPTIONS")
      |> put_resp_header(
        "access-control-allow-headers",
        "authorization, content-type, mcp-protocol-version, mcp-session-id, last-event-id"
      )
      |> put_resp_header("access-control-expose-headers", "www-authenticate, mcp-session-id")
      |> put_resp_header("access-control-max-age", "86400")

    if conn.method == "OPTIONS", do: conn |> send_resp(204, "") |> halt(), else: conn
  end
end
