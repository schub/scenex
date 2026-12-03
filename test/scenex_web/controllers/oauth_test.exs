defmodule ScenexWeb.OAuthTest do
  use ScenexWeb.ConnCase, async: true

  import Scenex.AuthoringFixtures

  alias Scenex.{Connections, Repo}
  alias Scenex.OAuth.Code

  @redirect "https://claude.ai/api/mcp/auth_callback"
  @verifier String.duplicate("v", 43) <> "erifier-for-pkce"

  setup :register_and_log_in_user

  defp challenge(verifier \\ @verifier),
    do: :crypto.hash(:sha256, verifier) |> Base.url_encode64(padding: false)

  defp register(attrs \\ %{}) do
    body = Map.merge(%{client_name: "Claude", redirect_uris: [@redirect]}, attrs)

    build_conn()
    |> put_req_header("content-type", "application/json")
    |> post(~p"/oauth/register", Jason.encode!(body))
  end

  defp client_id! do
    %{"client_id" => id} = register() |> json_response(201)
    id
  end

  defp authorize_params(client_id, extra \\ %{}) do
    Map.merge(
      %{
        "client_id" => client_id,
        "redirect_uri" => @redirect,
        "response_type" => "code",
        "code_challenge" => challenge(),
        "code_challenge_method" => "S256",
        "state" => "xyz",
        "resource" => "http://www.example.com/mcp"
      },
      extra
    )
  end

  # The user allows on the consent page; returns the code from the redirect.
  defp allow(conn, client_id, grants, extra \\ %{}) do
    conn =
      post(
        conn,
        ~p"/oauth/authorize",
        Map.merge(
          %{"oauth" => authorize_params(client_id), "decision" => "allow", "grants" => grants},
          extra
        )
      )

    location = redirected_to(conn, 302)
    assert String.starts_with?(location, @redirect <> "?")
    query = URI.decode_query(URI.parse(location).query)
    assert query["state"] == "xyz"
    assert query["iss"] == "http://www.example.com"
    query["code"]
  end

  defp token(params) do
    build_conn() |> post(~p"/oauth/token", params)
  end

  defp exchange(client_id, code, verifier \\ @verifier) do
    token(%{
      "grant_type" => "authorization_code",
      "client_id" => client_id,
      "code" => code,
      "redirect_uri" => @redirect,
      "code_verifier" => verifier
    })
  end

  defp mcp_scenarios(access_token) do
    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> access_token)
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

  describe "discovery" do
    test "an unauthenticated MCP call points to the metadata" do
      conn = post(build_conn(), ~p"/mcp", %{jsonrpc: "2.0", id: 1, method: "ping"})
      assert conn.status == 401
      [header] = get_resp_header(conn, "www-authenticate")

      assert header =~
               ~s(resource_metadata="http://www.example.com/.well-known/oauth-protected-resource/mcp")
    end

    test "protected resource and authorization server metadata" do
      resource =
        build_conn() |> get("/.well-known/oauth-protected-resource/mcp") |> json_response(200)

      assert resource["resource"] == "http://www.example.com/mcp"
      assert resource["authorization_servers"] == ["http://www.example.com"]

      server =
        build_conn() |> get("/.well-known/oauth-authorization-server") |> json_response(200)

      assert server["issuer"] == "http://www.example.com"
      assert server["authorization_endpoint"] == "http://www.example.com/oauth/authorize"
      assert server["registration_endpoint"] == "http://www.example.com/oauth/register"
      assert server["code_challenge_methods_supported"] == ["S256"]
    end

    test "CORS preflight is answered" do
      conn = build_conn() |> put_req_header("origin", "http://localhost:6274") |> options("/mcp")
      assert conn.status == 204
      assert get_resp_header(conn, "access-control-allow-origin") == ["*"]
      assert [headers] = get_resp_header(conn, "access-control-allow-headers")
      assert headers =~ "authorization"
    end
  end

  describe "registration" do
    test "a public client gets a client id and no secret" do
      body = register() |> json_response(201)
      assert "sxc_" <> _ = body["client_id"]
      assert body["token_endpoint_auth_method"] == "none"
      refute Map.has_key?(body, "client_secret")
    end

    test "too many registrations from one sender get 429" do
      for _ <- 1..20, do: assert(register() |> json_response(201))

      conn = register()
      assert %{"error" => "temporarily_unavailable"} = json_response(conn, 429)
      assert get_resp_header(conn, "retry-after") == ["3600"]
    end

    test "redirect URIs must be https or loopback" do
      assert %{"error" => "invalid_redirect_uri"} =
               register(%{redirect_uris: ["http://evil.example/cb"]}) |> json_response(400)

      assert register(%{redirect_uris: ["http://127.0.0.1:33418/callback"]}) |> json_response(201)

      assert register(%{redirect_uris: ["http://localhost:6274/oauth/callback"]})
             |> json_response(201)
    end
  end

  describe "the consent page" do
    test "shows the client and the user's scenarios", %{conn: conn, user: user} do
      scenario_fixture(user, %{key: "mars", name: %{"en" => "Mars Colony"}})

      html =
        conn |> get(~p"/oauth/authorize?#{authorize_params(client_id!())}") |> html_response(200)

      assert html =~ "Connect Claude?"
      assert html =~ "Mars Colony"
      assert html =~ "claude.ai"
    end

    test "never redirects to an unknown client or address", %{conn: conn} do
      assert conn
             |> get(~p"/oauth/authorize?#{authorize_params("sxc_nope")}")
             |> html_response(400) =~
               "isn&#39;t registered"

      params = authorize_params(client_id!(), %{"redirect_uri" => "https://evil.example/cb"})

      assert conn |> get(~p"/oauth/authorize?#{params}") |> html_response(400) =~
               "doesn&#39;t know"
    end

    test "requires PKCE (sent back to the client as an error)", %{conn: conn} do
      params = authorize_params(client_id!(), %{"code_challenge" => ""})
      location = conn |> get(~p"/oauth/authorize?#{params}") |> redirected_to(302)
      assert location =~ "error=invalid_request"
      assert location =~ "state=xyz"
    end

    test "sends a logged-out user to log in and back", %{} do
      params = authorize_params(client_id!())
      conn = build_conn() |> get(~p"/oauth/authorize?#{params}")
      assert redirected_to(conn) == ~p"/users/log-in"
      assert get_session(conn, :user_return_to) =~ "/oauth/authorize?"
    end

    @tag token_authenticated_at: DateTime.add(DateTime.utc_now(:second), -11, :minute)
    test "asks for a recent login", %{conn: conn} do
      conn = get(conn, ~p"/oauth/authorize?#{authorize_params(client_id!())}")
      assert redirected_to(conn) == ~p"/users/log-in"
      assert get_session(conn, :user_return_to) =~ "/oauth/authorize?"
    end

    test "cancel returns access_denied", %{conn: conn} do
      conn =
        post(conn, ~p"/oauth/authorize", %{
          "oauth" => authorize_params(client_id!()),
          "decision" => "deny"
        })

      assert redirected_to(conn, 302) =~ "error=access_denied"
    end
  end

  describe "the whole flow" do
    test "consent → code → tokens → MCP, refresh, and revoke", %{
      conn: conn,
      user: user,
      scope: scope
    } do
      mars = scenario_fixture(user, %{key: "mars"})
      _flood = scenario_fixture(user, %{key: "flood"})
      client_id = client_id!()

      code = allow(conn, client_id, %{mars.id => "write"}, %{"may_create" => "true"})

      # One :oauth connection, named after the client, with exactly the grants chosen.
      assert [%{kind: :oauth, name: "Claude", may_create: true} = connection] =
               Connections.list_connections(scope)

      assert Connections.grants(connection) == %{mars.id => :write}

      # Wrong verifier fails; the right one works once.
      assert %{"error" => "invalid_grant"} =
               exchange(client_id, code, String.duplicate("x", 43)) |> json_response(400)

      tokens = exchange(client_id, code) |> json_response(200)
      assert tokens["token_type"] == "Bearer"
      assert "sxa_" <> _ = tokens["access_token"]
      assert %{"error" => "invalid_grant"} = exchange(client_id, code) |> json_response(400)

      assert mcp_scenarios(tokens["access_token"]) == %{"mars" => "write"}

      # Refresh rotates: new tokens work, the old refresh token doesn't.
      refreshed =
        token(%{
          "grant_type" => "refresh_token",
          "client_id" => client_id,
          "refresh_token" => tokens["refresh_token"]
        })
        |> json_response(200)

      assert mcp_scenarios(refreshed["access_token"]) == %{"mars" => "write"}

      assert %{"error" => "invalid_grant"} =
               token(%{
                 "grant_type" => "refresh_token",
                 "client_id" => client_id,
                 "refresh_token" => tokens["refresh_token"]
               })
               |> json_response(400)

      # Revoking under Connected apps locks it out at once.
      {:ok, _} = Connections.delete_connection(scope, connection)
      assert mcp_scenarios(refreshed["access_token"]) == :unauthorized

      assert %{"error" => "invalid_grant"} =
               token(%{
                 "grant_type" => "refresh_token",
                 "client_id" => client_id,
                 "refresh_token" => refreshed["refresh_token"]
               })
               |> json_response(400)
    end

    test "approving again reuses the connection and replaces its grants", %{
      conn: conn,
      user: user,
      scope: scope
    } do
      mars = scenario_fixture(user, %{key: "mars"})
      flood = scenario_fixture(user, %{key: "flood"})
      client_id = client_id!()

      allow(conn, client_id, %{mars.id => "read"})

      html =
        conn |> get(~p"/oauth/authorize?#{authorize_params(client_id)}") |> html_response(200)

      assert html =~ "Reconnect Claude?"

      allow(conn, client_id, %{flood.id => "write"})
      assert [connection] = Connections.list_connections(scope)
      assert Connections.grants(connection) == %{flood.id => :write}
    end

    test "a code expires and only works for its own client", %{conn: conn} do
      client_id = client_id!()
      code = allow(conn, client_id, %{})

      assert %{"error" => "invalid_client"} =
               exchange("sxc_someone_else", code) |> json_response(401)

      other = client_id!()
      assert %{"error" => "invalid_grant"} = exchange(other, code) |> json_response(400)

      Repo.update_all(Code, set: [expires_at: DateTime.add(DateTime.utc_now(:second), -1)])
      assert %{"error" => "invalid_grant"} = exchange(client_id, code) |> json_response(400)
    end

    test "a confidential client must send its secret", %{conn: conn} do
      %{"client_id" => client_id, "client_secret" => secret} =
        register(%{token_endpoint_auth_method: "client_secret_post"}) |> json_response(201)

      code = allow(conn, client_id, %{})

      assert %{"error" => "invalid_client"} = exchange(client_id, code) |> json_response(401)

      basic = Base.encode64("#{client_id}:#{secret}")

      assert build_conn()
             |> put_req_header("authorization", "Basic " <> basic)
             |> post(~p"/oauth/token", %{
               "grant_type" => "authorization_code",
               "code" => code,
               "redirect_uri" => @redirect,
               "code_verifier" => @verifier
             })
             |> json_response(200)
    end

    test "a viewer can't grant write", %{conn: conn, user: user} do
      theirs = scenario_fixture(Scenex.AccountsFixtures.user_fixture(), %{key: "theirs"})
      {:ok, _} = Scenex.Authoring.add_member(theirs, user, :viewer)
      client_id = client_id!()

      conn =
        post(conn, ~p"/oauth/authorize", %{
          "oauth" => authorize_params(client_id),
          "decision" => "allow",
          "grants" => %{theirs.id => "write"}
        })

      assert redirected_to(conn) =~ "/oauth/authorize?"
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "more access than you have"
    end
  end
end
