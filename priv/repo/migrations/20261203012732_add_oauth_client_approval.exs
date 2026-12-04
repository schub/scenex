defmodule Scenex.Repo.Migrations.AddOauthClientApproval do
  use Ecto.Migration

  # #52: never-approved clients are swept after a grace period; registration
  # is limited per source (an HMAC of the IP, never the IP itself).
  def up do
    alter table(:oauth_clients) do
      add :approved_at, :utc_datetime
      add :registered_from, :binary
    end

    # Clients someone already approved keep counting as approved.
    execute """
    UPDATE oauth_clients SET approved_at = now()
    WHERE EXISTS (SELECT 1 FROM connections c WHERE c.oauth_client_id = oauth_clients.id)
    """

    create index(:oauth_clients, [:approved_at, :inserted_at])
    create index(:oauth_clients, [:registered_from, :inserted_at])
  end

  def down do
    alter table(:oauth_clients) do
      remove :approved_at
      remove :registered_from
    end
  end
end
