defmodule Scenex.OAuth do
  @moduledoc """
  Scenex as its own OAuth 2.1 authorization server for MCP clients (ADR
  0027), so an author connects Claude Desktop by pasting the Scenex URL,
  logging in and approving — no token to copy.

  The flow, as the MCP authorization spec has it:

    1. The client registers itself (`register_client/1`, RFC 7591).
    2. The user approves on the consent page; `approve/3` creates or
       updates their `:oauth` connection with the chosen per-scenario grants
       (`Scenex.Connections`) and issues a single-use code bound to the
       client's PKCE challenge (S256 only).
    3. The client exchanges the code (`exchange_code/2`) for an access token
       (an hour) and a refresh token (30 days, rotated on every
       `refresh/2`).
    4. The MCP endpoint accepts the access token (`verify_access_token/1`),
       acting as the connection — narrowed by its grants like any other.

  Revoking the connection (Connected apps) deletes its codes and tokens, so
  the client is locked out at once. Tokens and codes are stored as SHA-256
  hashes only.

  Registration needs no login, so it is bounded: every registration first
  sweeps clients nobody approved within a day and expired codes and tokens
  (`sweep/1`), one sender may register 20 clients an hour, and at most 500
  clients may await approval at once.

  Telemetry: `[:scenex, :oauth, :event]` with `%{count: 1}` and `%{event:
  :registered | :rate_limited | :approved | :token_issued | :refreshed}`.
  """

  import Ecto.Query, warn: false

  alias Scenex.Accounts.Scope
  alias Scenex.Connections
  alias Scenex.Connections.Connection
  alias Scenex.OAuth.{Client, Code, Token}
  alias Scenex.Repo

  @code_ttl 10 * 60
  @access_ttl 60 * 60
  @refresh_ttl 30 * 24 * 60 * 60

  # Registration is open (every MCP client registers itself before anyone
  # logs in), so it is bounded: a client nobody approves is swept after a
  # day, one source may register a few per hour, and the number of
  # never-approved clients has a hard cap.
  @unapproved_ttl 24 * 60 * 60
  @per_source_per_hour 20
  @max_unapproved 500

  def access_token_ttl, do: @access_ttl

  # ── Clients ───────────────────────────────────────────────────────────

  @doc """
  Register a client from its RFC 7591 metadata. Returns `{:ok, client,
  secret}` (`secret` nil for a public client), `{:error, error, description}`
  with an RFC 7591 error code, or `{:error, :rate_limited}` when `source`
  (an opaque id of the sender, e.g. a keyed hash of its IP) registered too
  many clients in the last hour, or too many clients await approval.

  Sweeps stale clients, codes and tokens first (`sweep/1`).
  """
  def register_client(params, source \\ nil)

  def register_client(params, source) when is_map(params) do
    auth_method = params["token_endpoint_auth_method"] || "none"
    sweep()

    cond do
      rate_limited?(source) ->
        emit(:rate_limited)
        {:error, :rate_limited}

      auth_method not in ~w(none client_secret_post client_secret_basic) ->
        {:error, "invalid_client_metadata",
         "token_endpoint_auth_method #{auth_method} is not supported"}

      not Enum.all?(params["grant_types"] || [], &(&1 in ~w(authorization_code refresh_token))) ->
        {:error, "invalid_client_metadata",
         "only authorization_code and refresh_token are supported"}

      true ->
        secret = if auth_method != "none", do: random("sxs_")

        %Client{
          client_id: random("sxc_"),
          client_secret_hash: secret && hash(secret),
          registered_from: source
        }
        |> Client.changeset(%{
          client_name: params["client_name"] || "Unnamed app",
          redirect_uris: List.wrap(params["redirect_uris"])
        })
        |> Repo.insert()
        |> case do
          {:ok, client} ->
            emit(:registered)
            {:ok, client, secret}

          {:error, changeset} ->
            {:error, error_code(changeset), changeset_message(changeset)}
        end
    end
  end

  def register_client(_params, _source),
    do: {:error, "invalid_client_metadata", "expected a JSON object"}

  defp rate_limited?(source) do
    hour_ago = DateTime.add(DateTime.utc_now(:second), -3600)

    by_source =
      is_binary(source) and
        Repo.aggregate(
          from(c in Client, where: c.registered_from == ^source and c.inserted_at > ^hour_ago),
          :count
        ) >= @per_source_per_hour

    by_source or
      Repo.aggregate(from(c in Client, where: is_nil(c.approved_at)), :count) >= @max_unapproved
  end

  @doc """
  Delete what nobody needs any more: clients never approved within a day of
  registering, and expired codes and tokens. Clients someone approved stay,
  even after their connection is revoked — reconnecting works without
  registering again. Returns the number of rows deleted per kind.
  """
  def sweep(now \\ DateTime.utc_now(:second)) do
    {clients, _} =
      Repo.delete_all(
        from c in Client,
          where: is_nil(c.approved_at) and c.inserted_at < ^DateTime.add(now, -@unapproved_ttl)
      )

    {codes, _} = Repo.delete_all(from c in Code, where: c.expires_at <= ^now)
    {tokens, _} = Repo.delete_all(from t in Token, where: t.expires_at <= ^now)

    %{clients: clients, codes: codes, tokens: tokens}
  end

  defp error_code(changeset) do
    if Keyword.has_key?(changeset.errors, :redirect_uris),
      do: "invalid_redirect_uri",
      else: "invalid_client_metadata"
  end

  def get_client(client_id) when is_binary(client_id),
    do: Repo.get_by(Client, client_id: client_id)

  def get_client(_client_id), do: nil

  @doc "Whether `uri` is one of the client's registered redirect URIs (exact match)."
  def redirect_uri?(%Client{redirect_uris: uris}, uri), do: uri in uris

  @doc "Whether a client authenticates correctly: no secret for a public one."
  def client_authenticated?(%Client{client_secret_hash: nil}, _secret), do: true

  def client_authenticated?(%Client{client_secret_hash: stored}, secret) when is_binary(secret),
    do: Plug.Crypto.secure_compare(stored, hash(secret))

  def client_authenticated?(_client, _secret), do: false

  # ── Consent ───────────────────────────────────────────────────────────

  @doc "The user's existing connection for this client, if they approved it before."
  def existing_connection(%Scope{user: user}, %Client{} = client) do
    Repo.one(
      from c in Connection,
        where: c.user_id == ^user.id and c.oauth_client_id == ^client.id,
        preload: [:grants]
    )
  end

  @doc """
  The user approves the client: their connection for it gets exactly the
  given grants (`%{scenario_id => :none | :read | :write}`, only scenarios
  the user can see) and `may_create`, and a code is issued for
  `redirect_uri` and the PKCE `code_challenge`. Returns `{:ok, code}`.
  """
  def approve(%Scope{connection: nil} = scope, %Client{} = client, params) do
    %{redirect_uri: redirect_uri, code_challenge: challenge} = params

    Repo.transaction(fn ->
      Repo.update_all(from(c in Client, where: c.id == ^client.id),
        set: [approved_at: DateTime.utc_now(:second)]
      )

      with {:ok, connection} <- Connections.oauth_connection(scope, client),
           {:ok, connection} <-
             Connections.update_connection(scope, connection, %{may_create: !!params[:may_create]}),
           :ok <- put_grants(scope, connection, params[:grants] || %{}) do
        code = random("sxo_")

        Repo.insert!(%Code{
          code_hash: hash(code),
          connection_id: connection.id,
          redirect_uri: redirect_uri,
          code_challenge: challenge,
          expires_at: in_seconds(@code_ttl)
        })

        code
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
    |> tap(&(match?({:ok, _}, &1) && emit(:approved)))
  end

  # Every scenario the user can see gets the chosen level; anything not
  # chosen is no access. A level above the user's role is refused.
  defp put_grants(scope, connection, grants) do
    Enum.reduce_while(Connections.list_scenarios(scope), :ok, fn {scenario, _own}, :ok ->
      level = Map.get(grants, scenario.id, :none)

      case Connections.set_grant(scope, connection, scenario, level) do
        {:ok, _} -> {:cont, :ok}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  # ── Tokens ────────────────────────────────────────────────────────────

  @doc """
  Exchange a code for tokens. `params`: `client`, `code`, `redirect_uri`,
  `code_verifier`. A code works once, within ten minutes, for the client and
  redirect URI it was issued to, and only with the verifier matching its
  challenge. `{:ok, tokens}` or `{:error, "invalid_grant"}`.
  """
  def exchange_code(%Client{} = client, params) do
    now = DateTime.utc_now(:second)

    query =
      from c in Code,
        join: conn in assoc(c, :connection),
        where: c.code_hash == ^hash(params[:code] || "") and conn.oauth_client_id == ^client.id,
        preload: [connection: conn]

    with %Code{used_at: nil} = code <- Repo.one(query),
         true <- DateTime.compare(code.expires_at, now) == :gt,
         true <- code.redirect_uri == params[:redirect_uri],
         true <- pkce_ok?(code.code_challenge, params[:code_verifier]),
         {1, _} <-
           Repo.update_all(from(c in Code, where: c.id == ^code.id and is_nil(c.used_at)),
             set: [used_at: now]
           ) do
      emit(:token_issued)
      {:ok, issue_tokens(code.connection)}
    else
      _ -> {:error, "invalid_grant"}
    end
  end

  @doc "Trade a refresh token for new tokens; the old refresh token stops working."
  def refresh(%Client{} = client, refresh_token) when is_binary(refresh_token) do
    query =
      from t in Token,
        join: conn in assoc(t, :connection),
        where:
          t.kind == :refresh and t.token_hash == ^hash(refresh_token) and
            conn.oauth_client_id == ^client.id and t.expires_at > ^DateTime.utc_now(:second),
        preload: [connection: conn]

    case Repo.one(query) do
      nil ->
        {:error, "invalid_grant"}

      token ->
        Repo.transaction(fn ->
          Repo.delete!(token)
          issue_tokens(token.connection)
        end)
        |> tap(&(match?({:ok, _}, &1) && emit(:refreshed)))
    end
  end

  def refresh(_client, _token), do: {:error, "invalid_grant"}

  defp issue_tokens(%Connection{} = connection) do
    access = random("sxa_")
    refresh = random("sxr_")

    Repo.insert!(%Token{
      kind: :access,
      token_hash: hash(access),
      connection_id: connection.id,
      expires_at: in_seconds(@access_ttl)
    })

    Repo.insert!(%Token{
      kind: :refresh,
      token_hash: hash(refresh),
      connection_id: connection.id,
      expires_at: in_seconds(@refresh_ttl)
    })

    # Expired leftovers of this connection go while we're here.
    Repo.delete_all(
      from t in Token,
        where: t.connection_id == ^connection.id and t.expires_at <= ^DateTime.utc_now(:second)
    )

    %{access_token: access, refresh_token: refresh, expires_in: @access_ttl}
  end

  @doc "The scope for a presented access token, or `:error`."
  def verify_access_token("sxa_" <> _ = token) do
    query =
      from c in Connection,
        join: t in Token,
        on: t.connection_id == c.id,
        where:
          t.kind == :access and t.token_hash == ^hash(token) and
            t.expires_at > ^DateTime.utc_now(:second),
        preload: [:user]

    case Repo.one(query) do
      nil -> :error
      connection -> {:ok, connection |> Connections.mark_used() |> Scope.for_connection()}
    end
  end

  def verify_access_token(_token), do: :error

  # ── Helpers ───────────────────────────────────────────────────────────

  # PKCE, S256 only: BASE64URL(SHA256(verifier)) == challenge.
  defp pkce_ok?(challenge, verifier)
       when is_binary(verifier) and byte_size(verifier) in 43..128 do
    computed = :crypto.hash(:sha256, verifier) |> Base.url_encode64(padding: false)
    Plug.Crypto.secure_compare(computed, challenge)
  end

  defp pkce_ok?(_challenge, _verifier), do: false

  defp random(prefix),
    do: prefix <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

  defp hash(value), do: :crypto.hash(:sha256, value)

  # See the moduledoc; counted by Scenex.PromEx.ScenexPlugin.
  defp emit(event),
    do: :telemetry.execute([:scenex, :oauth, :event], %{count: 1}, %{event: event})

  defp in_seconds(seconds), do: DateTime.add(DateTime.utc_now(:second), seconds)

  defp changeset_message(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {message, _} -> message end)
    |> Enum.map_join("; ", fn {field, messages} -> "#{field} #{Enum.join(messages, ", ")}" end)
  end
end
