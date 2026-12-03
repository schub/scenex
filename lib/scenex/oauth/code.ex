defmodule Scenex.OAuth.Code do
  @moduledoc "An authorization code: single use, ten minutes, bound to its PKCE challenge."
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  @timestamps_opts [type: :utc_datetime, updated_at: false]

  schema "oauth_codes" do
    field :code_hash, :binary, redact: true
    field :redirect_uri, :string
    field :code_challenge, :string
    field :expires_at, :utc_datetime
    field :used_at, :utc_datetime

    belongs_to :connection, Scenex.Connections.Connection

    timestamps()
  end
end
