defmodule Scenex.Connections.Grant do
  @moduledoc """
  What one connection may do with one scenario: `:read` (read and simulate)
  or `:write` (read and edit). No row means no access — the scenario doesn't
  exist for that connection. Written through `Scenex.Connections.set_grant/4`.
  """
  use Ecto.Schema

  import Ecto.Changeset

  alias Scenex.Authoring.Scenario
  alias Scenex.Connections.Connection

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  @timestamps_opts [type: :utc_datetime]

  @levels [:read, :write]
  def levels, do: @levels

  schema "connection_grants" do
    field :level, Ecto.Enum, values: @levels

    belongs_to :connection, Connection
    belongs_to :scenario, Scenario

    timestamps()
  end

  def changeset(grant, attrs) do
    grant
    |> cast(attrs, [:connection_id, :scenario_id, :level])
    |> validate_required([:connection_id, :scenario_id, :level])
    |> assoc_constraint(:connection)
    |> assoc_constraint(:scenario)
    |> unique_constraint([:connection_id, :scenario_id])
  end
end
