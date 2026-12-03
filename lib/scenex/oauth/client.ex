defmodule Scenex.OAuth.Client do
  @moduledoc """
  An OAuth client — an MCP client such as Claude — registered by itself
  through dynamic client registration (RFC 7591). Public clients (PKCE, no
  secret) are the norm; a client asking for `client_secret_post` or
  `client_secret_basic` gets a secret, of which only the hash is kept.
  """
  use Ecto.Schema

  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  @timestamps_opts [type: :utc_datetime]

  schema "oauth_clients" do
    field :client_id, :string
    field :client_secret_hash, :binary, redact: true
    field :client_name, :string
    field :redirect_uris, {:array, :string}, default: []
    # Set when a user approves it; a client never approved is swept after a
    # grace period (`Scenex.OAuth.sweep/1`).
    field :approved_at, :utc_datetime
    # An HMAC of the registering IP, for the per-source limit — never the IP.
    field :registered_from, :binary, redact: true

    timestamps()
  end

  def changeset(client, attrs) do
    client
    |> cast(attrs, [:client_name, :redirect_uris])
    |> validate_required([:client_name, :redirect_uris])
    |> validate_length(:client_name, max: 100)
    |> validate_length(:redirect_uris, min: 1, max: 10)
    |> validate_change(:redirect_uris, fn :redirect_uris, uris ->
      case Enum.reject(uris, &allowed_redirect_uri?/1) do
        [] ->
          []

        bad ->
          [redirect_uris: "not allowed: #{Enum.join(bad, ", ")} (https, or http on localhost)"]
      end
    end)
  end

  @doc """
  OAuth 2.1: redirect URIs are https, or http on the loopback interface (for
  native apps such as Claude Code). No fragments.
  """
  def allowed_redirect_uri?(uri) when is_binary(uri) and byte_size(uri) <= 2000 do
    case URI.parse(uri) do
      %URI{fragment: nil, scheme: "https", host: host} when is_binary(host) and host != "" ->
        true

      %URI{fragment: nil, scheme: "http", host: host}
      when host in ~w(localhost 127.0.0.1 [::1] ::1) ->
        true

      _ ->
        false
    end
  end

  def allowed_redirect_uri?(_uri), do: false
end
