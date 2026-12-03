defmodule Scenex.OAuth.Token do
  @moduledoc """
  An OAuth access token (an hour) or refresh token (30 days, rotated on
  every use) of one connection. Only the hash is stored; revoking the
  connection deletes its tokens.
  """
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  @timestamps_opts [type: :utc_datetime, updated_at: false]

  schema "oauth_tokens" do
    field :kind, Ecto.Enum, values: [:access, :refresh]
    field :token_hash, :binary, redact: true
    field :expires_at, :utc_datetime

    belongs_to :connection, Scenex.Connections.Connection

    timestamps()
  end
end
