defmodule Scenex.Connections do
  @moduledoc """
  Agent connections (ADR 0027): how an agent gets in, and which scenarios it
  may touch.

  A `Scenex.Connections.Connection` belongs to a user and acts as that user —
  narrowed by its per-scenario grants: `:read` (read and simulate), `:write`
  (read and edit), or no grant at all (the scenario doesn't exist for the
  agent). The effective access is always the stricter of the user's own role
  (`Scenex.Authoring.get_user_role/2`) and the grant, so a connection never
  gets more than its user, and losing a role narrows every connection at once.

  An agent's request runs with `Scenex.Accounts.Scope.for_connection/1`; ask
  `access/2` (or `can_read?/2`, `can_write?/2`) before every read or write.
  A browser scope (`connection: nil`) is unaffected — only the role counts.

  Managing connections — creating tokens, setting grants, revoking — is the
  user's business, from a browser scope only: a connection can never widen
  its own (or another's) grants.

  Scenarios shared with the user later start at no access for every existing
  connection (there is simply no grant row). Scenarios a connection creates
  (`create_scenario/2`, needs `may_create`) get a `:write` grant for it.
  """

  import Ecto.Query, warn: false

  alias Scenex.Accounts.{Scope, User}
  alias Scenex.Authoring
  alias Scenex.Authoring.{Scenario, ScenarioMembership}
  alias Scenex.Connections.{Connection, Grant}
  alias Scenex.Repo

  @token_prefix "sx_"
  @rand_size 32
  @shown_prefix_length 10

  @type access :: :none | :read | :write

  # ── Managing connections (the user, from a browser scope) ─────────────

  @doc "The user's connections, newest first, with their grants."
  def list_connections(%Scope{user: %User{} = user, connection: nil}) do
    Repo.all(
      from c in Connection,
        where: c.user_id == ^user.id,
        order_by: [desc: c.inserted_at],
        preload: [:grants]
    )
  end

  @doc "One of the user's connections, or nil."
  def get_connection(%Scope{user: %User{} = user, connection: nil}, id) do
    Repo.one(from c in Connection, where: c.id == ^id and c.user_id == ^user.id)
  end

  @doc """
  Create a personal access token. Returns `{:ok, token, connection}` — the
  token is shown to the user this once and never stored in the clear.
  """
  def create_token(%Scope{user: %User{} = user, connection: nil}, attrs) do
    token =
      @token_prefix <> Base.url_encode64(:crypto.strong_rand_bytes(@rand_size), padding: false)

    %Connection{
      user_id: user.id,
      kind: :token,
      token_hash: hash(token),
      token_prefix: String.slice(token, 0, @shown_prefix_length)
    }
    |> Connection.changeset(attrs)
    |> Repo.insert()
    |> case do
      {:ok, connection} -> {:ok, token, connection}
      {:error, _} = error -> error
    end
  end

  def create_token(%Scope{}, _attrs), do: {:error, :unauthorized}

  @doc """
  The user's connection for an OAuth client, created on first approval and
  reused when the client is approved again. Named after the client.
  """
  def oauth_connection(
        %Scope{user: %User{} = user, connection: nil},
        %Scenex.OAuth.Client{} = client
      ) do
    case Repo.get_by(Connection, user_id: user.id, oauth_client_id: client.id) do
      nil ->
        Repo.insert(%Connection{
          user_id: user.id,
          kind: :oauth,
          oauth_client_id: client.id,
          name: client.client_name
        })

      connection ->
        {:ok, connection}
    end
  end

  @doc "Rename a connection or switch `may_create`."
  def update_connection(%Scope{} = scope, %Connection{} = connection, attrs) do
    with :ok <- manage(scope, connection) do
      connection |> Connection.changeset(attrs) |> Repo.update()
    end
  end

  def change_connection(%Connection{} = connection, attrs \\ %{}),
    do: Connection.changeset(connection, attrs)

  @doc "Revoke a connection: it stops working immediately, its grants go with it."
  def delete_connection(%Scope{} = scope, %Connection{} = connection) do
    with :ok <- manage(scope, connection), do: Repo.delete(connection)
  end

  @doc """
  Set what a connection may do with a scenario: `:none`, `:read` or
  `:write`. Upserts the grant (`:none` removes it). A level above the user's
  own role is refused with `{:error, :exceeds_role}` — a viewer can't hand out
  write.
  """
  def set_grant(%Scope{} = scope, %Connection{} = connection, %Scenario{} = scenario, level)
      when level in [:none, :read, :write] do
    with :ok <- manage(scope, connection),
         :ok <- within_role(scenario, scope.user, level) do
      put_grant(connection, scenario, level)
    end
  end

  @doc "A connection's grants as `%{scenario_id => :read | :write}`."
  def grants(%Connection{} = connection) do
    Repo.all(
      from g in Grant, where: g.connection_id == ^connection.id, select: {g.scenario_id, g.level}
    )
    |> Map.new()
  end

  defp manage(%Scope{user: %User{id: user_id}, connection: nil}, %Connection{user_id: user_id}),
    do: :ok

  defp manage(_scope, _connection), do: {:error, :unauthorized}

  defp within_role(_scenario, _user, :none), do: :ok

  defp within_role(scenario, user, level) do
    if rank(level) <= rank(role_access(Authoring.get_user_role(scenario, user))),
      do: :ok,
      else: {:error, :exceeds_role}
  end

  defp put_grant(connection, scenario, :none) do
    Repo.delete_all(
      from g in Grant,
        where: g.connection_id == ^connection.id and g.scenario_id == ^scenario.id
    )

    {:ok, :none}
  end

  defp put_grant(connection, scenario, level) do
    %Grant{}
    |> Grant.changeset(%{connection_id: connection.id, scenario_id: scenario.id, level: level})
    |> Repo.insert(
      on_conflict: {:replace, [:level, :updated_at]},
      conflict_target: [:connection_id, :scenario_id]
    )
    |> case do
      {:ok, _grant} -> {:ok, level}
      {:error, _} = error -> error
    end
  end

  # ── Using a connection (the agent) ────────────────────────────────────

  @doc """
  The scope for a presented personal access token, or `:error`. Marks the
  connection as used.
  """
  def verify_token(@token_prefix <> _ = token) do
    query =
      from c in Connection,
        where: c.kind == :token and c.token_hash == ^hash(token),
        preload: [:user]

    case Repo.one(query) do
      nil ->
        :error

      connection ->
        {:ok, connection |> mark_used() |> Scope.for_connection()}
    end
  end

  def verify_token(_token), do: :error

  @doc "Record use of a connection, writing at most once a minute (agents call in bursts)."
  def mark_used(%Connection{last_used_at: last} = connection) do
    now = DateTime.utc_now(:second)

    if is_nil(last) or DateTime.diff(now, last) >= 60 do
      Repo.update_all(from(c in Connection, where: c.id == ^connection.id),
        set: [last_used_at: now]
      )

      %{connection | last_used_at: now}
    else
      connection
    end
  end

  @doc """
  What the scope may do with a scenario: `:none`, `:read` or `:write` —
  the user's role, narrowed by the connection's grant if there is one.
  """
  @spec access(%Scope{}, %Scenario{}) :: access()
  def access(%Scope{user: user, connection: nil}, %Scenario{} = scenario),
    do: role_access(Authoring.get_user_role(scenario, user))

  def access(%Scope{user: user, connection: %Connection{} = connection}, %Scenario{} = scenario) do
    grant =
      Repo.one(
        from g in Grant,
          where: g.connection_id == ^connection.id and g.scenario_id == ^scenario.id,
          select: g.level
      )

    narrow(role_access(Authoring.get_user_role(scenario, user)), grant || :none)
  end

  def can_read?(scope, scenario), do: access(scope, scenario) in [:read, :write]
  def can_write?(scope, scenario), do: access(scope, scenario) == :write

  @doc """
  The scenario with `id` if the scope may at least read it:
  `{:ok, scenario, :read | :write}`, else `{:error, :not_found}` — the same
  answer for a scenario that doesn't exist and one without access, so a
  connection can't probe for scenarios it wasn't granted.
  """
  def get_scenario(%Scope{} = scope, id) do
    with {:ok, uuid} <- Ecto.UUID.cast(id || ""),
         %Scenario{} = scenario <- Repo.get(Scenario, uuid),
         access when access != :none <- access(scope, scenario) do
      {:ok, scenario, access}
    else
      _ -> {:error, :not_found}
    end
  end

  @doc """
  The scenarios the scope can see, as `[{scenario, :read | :write}]`, most
  recently changed first. Through a connection: only granted ones.
  """
  def list_scenarios(%Scope{user: user, connection: nil}) do
    user
    |> Authoring.list_scenarios_for_user()
    |> Enum.map(&{&1, role_access(Authoring.get_user_role(&1, user))})
  end

  def list_scenarios(%Scope{user: user, connection: %Connection{} = connection}) do
    Repo.all(
      from s in Scenario,
        join: g in Grant,
        on: g.scenario_id == s.id and g.connection_id == ^connection.id,
        left_join: m in ScenarioMembership,
        on: m.scenario_id == s.id and m.user_id == ^user.id,
        where: not is_nil(m.id) or s.visibility == :published,
        order_by: [desc: s.updated_at],
        select: {s, g.level, m.role}
    )
    |> Enum.map(fn {scenario, grant, role} ->
      {scenario, narrow(role_access(role || :viewer), grant)}
    end)
  end

  @doc """
  Create a scenario owned by the scope's user. Through a connection this
  needs `may_create`, and the connection gets `:write` on the new scenario.
  """
  def create_scenario(%Scope{user: user, connection: nil}, attrs),
    do: Authoring.create_scenario(user, attrs)

  def create_scenario(%Scope{connection: %Connection{may_create: false}}, _attrs),
    do: {:error, :unauthorized}

  def create_scenario(%Scope{user: user, connection: %Connection{} = connection}, attrs) do
    Repo.transaction(fn ->
      with {:ok, scenario} <- Authoring.create_scenario(user, attrs),
           {:ok, :write} <- put_grant(connection, scenario, :write) do
        scenario
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  # ── Levels ────────────────────────────────────────────────────────────

  defp role_access(role) when role in [:owner, :author], do: :write
  defp role_access(:viewer), do: :read
  defp role_access(nil), do: :none

  defp narrow(a, b), do: if(rank(a) <= rank(b), do: a, else: b)

  defp rank(:none), do: 0
  defp rank(:read), do: 1
  defp rank(:write), do: 2

  defp hash(token), do: :crypto.hash(:sha256, token)
end
