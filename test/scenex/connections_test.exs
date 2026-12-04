defmodule Scenex.ConnectionsTest do
  use Scenex.DataCase, async: true

  import Scenex.AccountsFixtures
  import Scenex.AuthoringFixtures

  alias Scenex.Accounts.Scope
  alias Scenex.Authoring
  alias Scenex.Connections
  alias Scenex.Connections.Connection

  setup do
    user = user_fixture()
    %{user: user, scope: Scope.for_user(user)}
  end

  defp token_fixture(scope, attrs \\ %{}) do
    {:ok, token, connection} = Connections.create_token(scope, Enum.into(attrs, %{name: "Agent"}))
    {token, connection}
  end

  defp agent_scope(token) do
    {:ok, scope} = Connections.verify_token(token)
    scope
  end

  # A scenario on which `user` has `role` (nil = none; :public = not a member,
  # but the scenario is published).
  defp scenario_with_role(user, role) do
    owner = if role == :owner, do: user, else: user_fixture()
    scenario = scenario_fixture(owner)

    case role do
      r when r in [:author, :viewer] ->
        {:ok, _} = Authoring.add_member(scenario, user, r)
        scenario

      :public ->
        {:ok, scenario} = Authoring.update_scenario(scenario, %{visibility: :published})
        scenario

      _ ->
        scenario
    end
  end

  describe "personal access tokens" do
    test "are shown once and verify to a scope acting as the user", %{scope: scope, user: user} do
      {token, connection} = token_fixture(scope)

      assert "sx_" <> _ = token
      assert connection.kind == :token
      assert String.starts_with?(token, connection.token_prefix)
      refute connection.token_hash == token

      assert {:ok, %Scope{user: %{id: user_id}, connection: %Connection{id: conn_id}}} =
               Connections.verify_token(token)

      assert user_id == user.id
      assert conn_id == connection.id
      assert Repo.get!(Connection, connection.id).last_used_at
    end

    test "unknown, malformed and revoked tokens don't verify", %{scope: scope} do
      {token, connection} = token_fixture(scope)

      assert Connections.verify_token("sx_nope") == :error
      assert Connections.verify_token("not a token") == :error
      assert Connections.verify_token(nil) == :error

      assert {:ok, _} = Connections.delete_connection(scope, connection)
      assert Connections.verify_token(token) == :error
    end

    test "need a name", %{scope: scope} do
      assert {:error, changeset} = Connections.create_token(scope, %{name: "  "})
      assert "can't be blank" in errors_on(changeset).name
    end
  end

  describe "effective access is the stricter of role and grant" do
    # role on the scenario → grant on the connection → expected access
    @matrix [
      {:owner, :none, :none},
      {:owner, :read, :read},
      {:owner, :write, :write},
      {:author, :none, :none},
      {:author, :read, :read},
      {:author, :write, :write},
      {:viewer, :none, :none},
      {:viewer, :read, :read},
      {:public, :none, :none},
      {:public, :read, :read}
    ]

    for {role, grant, expected} <- @matrix do
      test "#{role} + #{grant} grant → #{expected}", %{scope: scope, user: user} do
        scenario = scenario_with_role(user, unquote(role))
        {token, connection} = token_fixture(scope)

        assert {:ok, unquote(grant)} =
                 Connections.set_grant(scope, connection, scenario, unquote(grant))

        agent = agent_scope(token)
        assert Connections.access(agent, scenario) == unquote(expected)
        assert Connections.can_read?(agent, scenario) == (unquote(expected) != :none)
        assert Connections.can_write?(agent, scenario) == (unquote(expected) == :write)

        listed =
          for {s, access} <- Connections.list_scenarios(agent), into: %{}, do: {s.id, access}

        if unquote(expected) == :none,
          do: refute(Map.has_key?(listed, scenario.id)),
          else: assert(listed[scenario.id] == unquote(expected))
      end
    end

    test "a grant can't exceed the user's role", %{scope: scope, user: user} do
      {_token, connection} = token_fixture(scope)

      assert Connections.set_grant(scope, connection, scenario_with_role(user, :viewer), :write) ==
               {:error, :exceeds_role}

      assert Connections.set_grant(scope, connection, scenario_with_role(user, :public), :write) ==
               {:error, :exceeds_role}

      assert Connections.set_grant(scope, connection, scenario_with_role(user, nil), :read) ==
               {:error, :exceeds_role}
    end

    test "losing the role narrows the connection at once", %{scope: scope, user: user} do
      scenario = scenario_with_role(user, :author)
      {token, connection} = token_fixture(scope)
      {:ok, :write} = Connections.set_grant(scope, connection, scenario, :write)
      agent = agent_scope(token)

      [membership] =
        scenario |> Authoring.list_members() |> Enum.filter(&(&1.user_id == scope.user.id))

      {:ok, _} = Authoring.remove_member(membership)

      assert Connections.access(agent, scenario) == :none
      assert Connections.list_scenarios(agent) == []
    end

    test "a grant change takes effect on the next call", %{scope: scope, user: user} do
      scenario = scenario_with_role(user, :owner)
      {token, connection} = token_fixture(scope)
      agent = agent_scope(token)

      assert Connections.access(agent, scenario) == :none
      {:ok, :read} = Connections.set_grant(scope, connection, scenario, :read)
      assert Connections.access(agent, scenario) == :read
      {:ok, :write} = Connections.set_grant(scope, connection, scenario, :write)
      assert Connections.access(agent, scenario) == :write
      {:ok, :none} = Connections.set_grant(scope, connection, scenario, :none)
      assert Connections.access(agent, scenario) == :none
      assert Connections.grants(connection) == %{}
    end

    test "a newly shared scenario starts at no access", %{scope: scope, user: user} do
      {token, _connection} = token_fixture(scope)
      scenario = scenario_with_role(user, :author)

      assert Connections.access(agent_scope(token), scenario) == :none
    end

    test "grants are per connection", %{scope: scope, user: user} do
      scenario = scenario_with_role(user, :owner)
      {token_a, a} = token_fixture(scope, name: "A")
      {token_b, _b} = token_fixture(scope, name: "B")
      {:ok, :write} = Connections.set_grant(scope, a, scenario, :write)

      assert Connections.access(agent_scope(token_a), scenario) == :write
      assert Connections.access(agent_scope(token_b), scenario) == :none
    end

    test "a browser scope is governed by the role alone", %{scope: scope, user: user} do
      assert Connections.access(scope, scenario_with_role(user, :owner)) == :write
      assert Connections.access(scope, scenario_with_role(user, :viewer)) == :read
      assert Connections.access(scope, scenario_with_role(user, nil)) == :none
    end
  end

  describe "managing connections" do
    test "an agent can't manage connections, not even its own", %{scope: scope, user: user} do
      scenario = scenario_with_role(user, :owner)
      {token, connection} = token_fixture(scope)
      agent = agent_scope(token)

      assert Connections.set_grant(agent, connection, scenario, :write) == {:error, :unauthorized}

      assert Connections.update_connection(agent, connection, %{may_create: true}) ==
               {:error, :unauthorized}

      assert Connections.delete_connection(agent, connection) == {:error, :unauthorized}
      assert Connections.create_token(agent, %{name: "Another"}) == {:error, :unauthorized}
      assert Connections.access(agent, scenario) == :none
    end

    test "a user can't manage someone else's connection", %{scope: scope, user: user} do
      scenario = scenario_with_role(user, :owner)
      {_token, connection} = token_fixture(scope)
      other = Scope.for_user(user_fixture())

      assert Connections.set_grant(other, connection, scenario, :read) == {:error, :unauthorized}
      assert Connections.delete_connection(other, connection) == {:error, :unauthorized}
      assert Connections.get_connection(other, connection.id) == nil
      assert Connections.list_connections(other) == []
    end

    test "lists the user's connections with their grants", %{scope: scope, user: user} do
      scenario = scenario_with_role(user, :owner)
      {_token, connection} = token_fixture(scope)
      {:ok, :read} = Connections.set_grant(scope, connection, scenario, :read)

      assert [%Connection{id: id, grants: [grant]}] = Connections.list_connections(scope)
      assert id == connection.id
      assert grant.scenario_id == scenario.id
      assert Connections.grants(connection) == %{scenario.id => :read}
    end

    test "deleting a scenario removes its grants", %{scope: scope, user: user} do
      scenario = scenario_with_role(user, :owner)
      {_token, connection} = token_fixture(scope)
      {:ok, :write} = Connections.set_grant(scope, connection, scenario, :write)

      {:ok, _} = Authoring.delete_scenario(user, scenario)
      assert Connections.grants(connection) == %{}
    end
  end

  describe "creating scenarios through a connection" do
    test "needs may_create", %{scope: scope} do
      {token, _connection} = token_fixture(scope)

      assert Connections.create_scenario(agent_scope(token), %{key: "Flood"}) ==
               {:error, :unauthorized}
    end

    test "the user owns it and the connection may write it", %{scope: scope, user: user} do
      {token, connection} = token_fixture(scope, may_create: true)
      agent = agent_scope(token)

      assert {:ok, scenario} = Connections.create_scenario(agent, %{key: "Flood"})
      assert Authoring.is_owner?(scenario, user)
      assert Connections.access(agent, scenario) == :write
      assert Connections.grants(connection) == %{scenario.id => :write}
    end

    test "an invalid scenario creates nothing", %{scope: scope} do
      {token, connection} = token_fixture(scope, may_create: true)

      assert {:error, %Ecto.Changeset{}} = Connections.create_scenario(agent_scope(token), %{})
      assert Connections.grants(connection) == %{}
    end
  end
end
