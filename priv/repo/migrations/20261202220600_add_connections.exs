defmodule Scenex.Repo.Migrations.AddConnections do
  use Ecto.Migration

  # ADR 0027: an agent's way in. A connection belongs to a user and sees
  # only the scenarios it holds a grant for (no row = no access).
  def change do
    create table(:connections, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :user_id, references(:users, type: :binary_id, on_delete: :delete_all), null: false
      add :name, :string, null: false
      add :kind, :string, null: false
      add :token_hash, :binary
      add :token_prefix, :string
      add :may_create, :boolean, null: false, default: false
      add :last_used_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create index(:connections, [:user_id])
    create unique_index(:connections, [:token_hash])

    create table(:connection_grants, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :connection_id, references(:connections, type: :binary_id, on_delete: :delete_all),
        null: false

      add :scenario_id, references(:scenarios, type: :binary_id, on_delete: :delete_all),
        null: false

      add :level, :string, null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:connection_grants, [:connection_id, :scenario_id])
    create index(:connection_grants, [:scenario_id])
  end
end
