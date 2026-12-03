defmodule Scenex.Connections.Connection do
  @moduledoc """
  One way in for an agent (ADR 0027): a personal access token (`:token`) or
  an OAuth client the user approved (`:oauth`, see `Scenex.OAuth`). Belongs
  to a user and acts as that user —
  but only on the scenarios it holds a `Scenex.Connections.Grant` for.

  A token is shown once at creation; only its SHA-256 hash is stored, plus a
  short prefix so the user can tell their tokens apart. `may_create` lets the
  connection create new scenarios (which it may then write).
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias Scenex.Accounts.User
  alias Scenex.Connections.Grant

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  @timestamps_opts [type: :utc_datetime]

  schema "connections" do
    field :name, :string
    field :kind, Ecto.Enum, values: [:token, :oauth]
    field :token_hash, :binary, redact: true
    field :token_prefix, :string
    field :may_create, :boolean, default: false
    field :last_used_at, :utc_datetime

    belongs_to :user, User
    belongs_to :oauth_client, Scenex.OAuth.Client
    has_many :grants, Grant

    timestamps()
  end

  @doc "What the user may set: the name and whether it may create scenarios."
  def changeset(connection, attrs) do
    connection
    |> cast(attrs, [:name, :may_create])
    |> update_change(:name, &String.trim/1)
    |> validate_required([:name])
    |> validate_length(:name, max: 80)
  end
end
