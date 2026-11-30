defmodule Bitblocks.Elections.Listed do
  @moduledoc """
  An election `/elections` lists: its outpoint, and the name, date,
  administrator and window its record carries, copied when an admin listed
  it (`Bitblocks.Elections.list/1`). The record on chain stays the source.
  """
  use Ecto.Schema

  @type t :: %__MODULE__{}

  schema "listed_elections" do
    field :outpoint, :string
    field :name, :string
    # The day voting closes as announced, UTC: a label for people.
    field :date, :date
    field :administrator, :string
    field :opens_at_height, :integer
    field :closes_at_height, :integer
    field :height, :integer

    timestamps(type: :utc_datetime_usec)
  end
end
