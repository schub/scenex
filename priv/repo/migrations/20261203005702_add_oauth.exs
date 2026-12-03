defmodule Scenex.Repo.Migrations.AddOauth do
  use Ecto.Migration

  # ADR 0027: Scenex as its own OAuth authorization server for MCP clients.
  def change do
    # Registered by the client itself (dynamic client registration).
    create table(:oauth_clients, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :client_id, :string, null: false
      add :client_secret_hash, :binary
      add :client_name, :string, null: false
      add :redirect_uris, {:array, :text}, null: false, default: []

      timestamps(type: :utc_datetime)
    end

    create unique_index(:oauth_clients, [:client_id])

    alter table(:connections) do
      add :oauth_client_id, references(:oauth_clients, type: :binary_id, on_delete: :delete_all)
    end

    create index(:connections, [:oauth_client_id])

    # Short-lived, single use; PKCE challenge stored for the token exchange.
    create table(:oauth_codes, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :code_hash, :binary, null: false

      add :connection_id, references(:connections, type: :binary_id, on_delete: :delete_all),
        null: false

      add :redirect_uri, :text, null: false
      add :code_challenge, :string, null: false
      add :expires_at, :utc_datetime, null: false
      add :used_at, :utc_datetime

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(:oauth_codes, [:code_hash])

    # Access and refresh tokens; revoking the connection deletes them.
    create table(:oauth_tokens, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :kind, :string, null: false
      add :token_hash, :binary, null: false

      add :connection_id, references(:connections, type: :binary_id, on_delete: :delete_all),
        null: false

      add :expires_at, :utc_datetime, null: false

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(:oauth_tokens, [:token_hash])
    create index(:oauth_tokens, [:connection_id])
  end
end
