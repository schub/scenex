defmodule ScenexWeb.OAuthController do
  @moduledoc """
  The machine side of Scenex's OAuth server (ADR 0027, `Scenex.OAuth`):
  discovery metadata (RFC 9728 for the MCP resource, RFC 8414 for the
  authorization server), dynamic client registration (RFC 7591) and the
  token endpoint. The consent page is `ScenexWeb.OAuthAuthorizeController`.

  All URLs derive from the request (`base_url/1`): behind the production
  proxy that is `https://<PHX_HOST>`, in development whatever host the
  client used.
  """
  use ScenexWeb, :controller

  alias Scenex.OAuth

  @doc "Scheme, host and (non-default) port of the request."
  def base_url(conn) do
    port =
      case {conn.scheme, conn.port} do
        {:https, 443} -> ""
        {:http, 80} -> ""
        {_, port} -> ":#{port}"
      end

    "#{conn.scheme}://#{conn.host}#{port}"
  end

  @doc "The MCP endpoint's resource URL."
  def resource_url(conn), do: base_url(conn) <> "/mcp"

  @doc "Where the protected-resource metadata for `/mcp` lives."
  def resource_metadata_url(conn),
    do: base_url(conn) <> "/.well-known/oauth-protected-resource/mcp"

  def protected_resource(conn, _params) do
    json(conn, %{
      resource: resource_url(conn),
      authorization_servers: [base_url(conn)],
      bearer_methods_supported: ["header"],
      scopes_supported: ["mcp"],
      resource_name: "Scenex"
    })
  end

  def authorization_server(conn, _params) do
    base = base_url(conn)

    json(conn, %{
      issuer: base,
      authorization_endpoint: base <> "/oauth/authorize",
      token_endpoint: base <> "/oauth/token",
      registration_endpoint: base <> "/oauth/register",
      response_types_supported: ["code"],
      grant_types_supported: ["authorization_code", "refresh_token"],
      code_challenge_methods_supported: ["S256"],
      token_endpoint_auth_methods_supported: ["none", "client_secret_post", "client_secret_basic"],
      scopes_supported: ["mcp"],
      authorization_response_iss_parameter_supported: true
    })
  end

  def register(conn, params) do
    case OAuth.register_client(Map.drop(params, ["_json"]), source(conn)) do
      {:ok, client, secret} ->
        body = %{
          client_id: client.client_id,
          client_id_issued_at: DateTime.to_unix(client.inserted_at),
          client_name: client.client_name,
          redirect_uris: client.redirect_uris,
          grant_types: ["authorization_code", "refresh_token"],
          response_types: ["code"],
          token_endpoint_auth_method:
            if(secret, do: params["token_endpoint_auth_method"], else: "none")
        }

        body =
          if secret,
            do: Map.merge(body, %{client_secret: secret, client_secret_expires_at: 0}),
            else: body

        conn |> no_store() |> put_status(201) |> json(body)

      {:error, :rate_limited} ->
        conn
        |> put_resp_header("retry-after", "3600")
        |> put_status(429)
        |> json(%{
          error: "temporarily_unavailable",
          error_description: "Too many registrations right now. Try again later."
        })

      {:error, error, description} ->
        conn |> put_status(400) |> json(%{error: error, error_description: description})
    end
  end

  def token(conn, params) do
    {client_id, secret} = client_credentials(conn, params)
    client = OAuth.get_client(client_id)

    cond do
      is_nil(client) or not OAuth.client_authenticated?(client, secret) ->
        conn
        |> put_resp_header("www-authenticate", ~s(Basic realm="scenex"))
        |> token_error(401, "invalid_client", "Unknown client or wrong credentials.")

      params["grant_type"] == "authorization_code" ->
        client
        |> OAuth.exchange_code(%{
          code: params["code"],
          redirect_uri: params["redirect_uri"],
          code_verifier: params["code_verifier"]
        })
        |> token_reply(conn)

      params["grant_type"] == "refresh_token" ->
        client |> OAuth.refresh(params["refresh_token"]) |> token_reply(conn)

      true ->
        token_error(
          conn,
          400,
          "unsupported_grant_type",
          "Use authorization_code or refresh_token."
        )
    end
  end

  # The registering sender for the per-source limit: a keyed hash of its IP,
  # so no IP address is ever stored.
  defp source(conn) do
    ip = conn.remote_ip |> :inet.ntoa() |> to_string()
    :crypto.mac(:hmac, :sha256, conn.secret_key_base, "oauth-register:" <> ip)
  end

  # Handled by ScenexWeb.Plugs.CORS before it gets here.
  def preflight(conn, _params), do: send_resp(conn, 204, "")

  defp token_reply({:ok, tokens}, conn) do
    conn
    |> no_store()
    |> json(Map.merge(tokens, %{token_type: "Bearer", scope: "mcp"}))
  end

  defp token_reply({:error, error}, conn),
    do: token_error(conn, 400, error, "The code or refresh token is invalid, used or expired.")

  defp token_error(conn, status, error, description) do
    conn
    |> no_store()
    |> put_status(status)
    |> json(%{error: error, error_description: description})
  end

  # client_secret_basic, or client_id (+ client_secret) in the body.
  defp client_credentials(conn, params) do
    with ["Basic " <> encoded] <- get_req_header(conn, "authorization"),
         {:ok, decoded} <- Base.decode64(encoded),
         [id, secret] <- String.split(decoded, ":", parts: 2) do
      {URI.decode_www_form(id), URI.decode_www_form(secret)}
    else
      _ -> {params["client_id"], params["client_secret"]}
    end
  end

  defp no_store(conn) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_header("pragma", "no-cache")
  end
end
