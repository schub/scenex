defmodule Scenex.OAuthTest do
  use Scenex.DataCase, async: true

  import Scenex.AccountsFixtures

  alias Scenex.Accounts.Scope
  alias Scenex.{Connections, OAuth, Repo}
  alias Scenex.OAuth.{Client, Code, Token}

  @redirect "https://claude.ai/api/mcp/auth_callback"

  defp register!(source \\ nil) do
    {:ok, client, nil} =
      OAuth.register_client(%{"client_name" => "Claude", "redirect_uris" => [@redirect]}, source)

    client
  end

  defp age(%Client{id: id}, hours) do
    at = DateTime.add(DateTime.utc_now(:second), -hours * 3600)
    Repo.update_all(from(c in Client, where: c.id == ^id), set: [inserted_at: at])
  end

  defp approve!(client) do
    scope = Scope.for_user(user_fixture())
    {:ok, _code} = OAuth.approve(scope, client, %{redirect_uri: @redirect, code_challenge: "c"})
    scope
  end

  defp exists?(%Client{id: id}), do: Repo.get(Client, id) != nil

  describe "sweep" do
    test "removes clients nobody approved within a day, nothing else" do
      stale = register!()
      fresh = register!()
      approved = register!()
      approve!(approved)
      Enum.each([stale, approved], &age(&1, 25))
      age(fresh, 23)

      assert %{clients: 1} = OAuth.sweep()
      refute exists?(stale)
      assert exists?(fresh)
      assert exists?(approved)
    end

    test "keeps a revoked client, so reconnecting needs no new registration" do
      client = register!()
      scope = approve!(client)
      [connection] = Connections.list_connections(scope)
      {:ok, _} = Connections.delete_connection(scope, connection)
      age(client, 48)

      OAuth.sweep()
      assert exists?(client)

      assert {:ok, _code} =
               OAuth.approve(scope, client, %{redirect_uri: @redirect, code_challenge: "c"})
    end

    test "removes expired codes and tokens, keeps valid ones" do
      client = register!()
      scope = approve!(client)
      [connection] = Connections.list_connections(scope)
      past = DateTime.add(DateTime.utc_now(:second), -1)
      future = DateTime.add(DateTime.utc_now(:second), 600)

      for {kind, expires} <- [access: past, refresh: future] do
        Repo.insert!(%Token{
          kind: kind,
          token_hash: :crypto.strong_rand_bytes(32),
          connection_id: connection.id,
          expires_at: expires
        })
      end

      Repo.update_all(Code, set: [expires_at: past])

      assert %{codes: 1, tokens: 1} = OAuth.sweep()
      assert [%Token{kind: :refresh}] = Repo.all(Token)
    end

    test "runs with every registration" do
      stale = register!()
      age(stale, 25)

      register!()
      refute exists?(stale)
    end
  end

  describe "registration limits" do
    test "one sender may register 20 clients an hour" do
      for _ <- 1..20, do: register!("sender-a")

      assert OAuth.register_client(
               %{"client_name" => "X", "redirect_uris" => [@redirect]},
               "sender-a"
             ) ==
               {:error, :rate_limited}

      # Another sender isn't affected.
      assert register!("sender-b")
    end

    test "at most 500 clients await approval" do
      now = DateTime.utc_now(:second)

      Repo.insert_all(
        Client,
        for n <- 1..500 do
          %{
            id: Ecto.UUID.generate(),
            client_id: "sxc_bulk_#{n}",
            client_name: "Bulk",
            redirect_uris: [@redirect],
            inserted_at: now,
            updated_at: now
          }
        end
      )

      assert OAuth.register_client(%{"client_name" => "X", "redirect_uris" => [@redirect]}) ==
               {:error, :rate_limited}

      # Approved clients don't count toward the cap.
      Repo.update_all(from(c in Client, where: c.client_id == "sxc_bulk_1"),
        set: [approved_at: now]
      )

      assert register!()
    end
  end
end
