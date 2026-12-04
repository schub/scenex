defmodule ScenexWeb.OAuthAuthorizeController do
  @moduledoc """
  The consent page of Scenex's OAuth server (ADR 0027): an MCP client such
  as Claude sends the user here; they choose per scenario what it may do
  (no access / read / write) and whether it may create scenarios, and
  allow or cancel. Allowing (`Scenex.OAuth.approve/3`) sends them back to
  the client with a code.

  An unknown client or unregistered redirect URI gets an error page, never a
  redirect. Like creating an access token, approving needs a recent login.
  """
  use ScenexWeb, :controller

  alias Scenex.{Accounts, Connections, OAuth}

  @authorize_params ~w(client_id redirect_uri response_type code_challenge code_challenge_method state scope resource)

  def new(conn, params) do
    with {:ok, client} <- client_and_redirect(params),
         :ok <- request_ok(params),
         :ok <- recent_login(conn) do
      scope = conn.assigns.current_scope
      existing = OAuth.existing_connection(scope, client)

      render(conn, :new,
        page_title: "Connect #{client.client_name}",
        client: client,
        redirect_host: URI.parse(params["redirect_uri"]).host,
        scenarios: scenarios(scope),
        grants:
          if(existing, do: Map.new(existing.grants, &{&1.scenario_id, &1.level}), else: %{}),
        may_create: (existing && existing.may_create) || false,
        reconnect?: not is_nil(existing),
        form: Phoenix.Component.to_form(Map.take(params, @authorize_params), as: :oauth)
      )
    else
      error -> handle_error(conn, params, error)
    end
  end

  def create(conn, %{"oauth" => params} = all) do
    with {:ok, client} <- client_and_redirect(params),
         :ok <- request_ok(params),
         :ok <- recent_login(conn) do
      if all["decision"] == "allow" do
        allow(conn, client, params, all)
      else
        back(conn, params, %{error: "access_denied", error_description: "The user cancelled."})
      end
    else
      error -> handle_error(conn, params, error)
    end
  end

  defp allow(conn, client, params, all) do
    grants =
      for {scenario_id, level} <- all["grants"] || %{},
          level in ~w(read write),
          into: %{},
          do: {scenario_id, String.to_existing_atom(level)}

    case OAuth.approve(conn.assigns.current_scope, client, %{
           redirect_uri: params["redirect_uri"],
           code_challenge: params["code_challenge"],
           grants: grants,
           may_create: all["may_create"] == "true"
         }) do
      {:ok, code} ->
        back(conn, params, %{code: code, iss: ScenexWeb.OAuthController.base_url(conn)})

      {:error, :exceeds_role} ->
        conn
        |> put_flash(:error, "You can't give more access than you have yourself.")
        |> redirect(to: ~p"/oauth/authorize?#{Map.take(params, @authorize_params)}")
    end
  end

  # ── Checks ────────────────────────────────────────────────────────────

  # Until the redirect URI is known to belong to the client, errors are shown
  # here — redirecting to an unverified URI would make Scenex an open redirector.
  defp client_and_redirect(params) do
    case OAuth.get_client(params["client_id"]) do
      nil ->
        {:page, "This app isn't registered with Scenex. Start connecting again from the app."}

      client ->
        if OAuth.redirect_uri?(client, params["redirect_uri"]),
          do: {:ok, client},
          else:
            {:page,
             "The app sent an address Scenex doesn't know for it. Start connecting again from the app."}
    end
  end

  defp request_ok(params) do
    cond do
      params["response_type"] != "code" ->
        {:redirect, "unsupported_response_type", "Only response_type=code is supported."}

      params["code_challenge_method"] != "S256" or params["code_challenge"] in [nil, ""] ->
        {:redirect, "invalid_request", "PKCE with code_challenge_method=S256 is required."}

      true ->
        :ok
    end
  end

  defp recent_login(conn) do
    if Accounts.sudo_mode?(conn.assigns.current_scope.user, -10), do: :ok, else: :login
  end

  defp handle_error(conn, _params, {:page, message}) do
    conn |> put_status(400) |> render(:error, page_title: "Can't connect", message: message)
  end

  defp handle_error(conn, params, {:redirect, error, description}),
    do: back(conn, params, %{error: error, error_description: description})

  defp handle_error(conn, params, :login) do
    conn
    |> put_session(:user_return_to, ~p"/oauth/authorize?#{Map.take(params, @authorize_params)}")
    |> put_flash(:info, "Log in again to connect an app.")
    |> redirect(to: ~p"/users/log-in")
  end

  # Back to the client's redirect URI, keeping its own query and the state.
  defp back(conn, params, reply) do
    uri = URI.parse(params["redirect_uri"])
    reply = if params["state"], do: Map.put(reply, :state, params["state"]), else: reply

    query =
      URI.decode_query(uri.query || "")
      |> Map.merge(Map.new(reply, fn {k, v} -> {to_string(k), v} end))

    redirect(conn, external: URI.to_string(%{uri | query: URI.encode_query(query)}))
  end

  defp scenarios(scope) do
    scope
    |> Connections.list_scenarios()
    |> Enum.sort_by(fn {s, _} ->
      String.downcase(Scenex.I18n.t!(s.name, s.source_locale, default: s.key))
    end)
  end
end
