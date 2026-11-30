defmodule Bitblocks.Repo.Migrations.CreateListedElections do
  @moduledoc """
  The elections `/elections` lists (`docs/ELECTION_DOGFOOD.md`, "Dates and
  the list"): one row per election an admin listed, copied from its record
  as gathering read it, so the list needs no scan of the chain.

  The record on chain stays the source: a row holds only what it said, and
  an outpoint's record never changes. Small (a few rows per organization a
  year), so its indexes are plain ones.
  """
  use Ecto.Migration

  def change do
    create table(:listed_elections) do
      # The election record's outpoint, <txid>.<vout>: the election's id.
      add(:outpoint, :string, null: false)
      # name and date as the record carries them; date is the day voting
      # closes as announced (UTC), a label for people.
      add(:name, :text, null: false)
      add(:date, :date, null: false)
      # The address whose AIP signature signs the election and its roll.
      add(:administrator, :string, null: false)
      add(:opens_at_height, :bigint, null: false)
      add(:closes_at_height, :bigint, null: false)
      # The block the election record confirmed in.
      add(:height, :bigint)

      timestamps(type: :utc_datetime_usec)
    end

    create(unique_index(:listed_elections, [:outpoint]))
    # The list's order: newest date first.
    create(index(:listed_elections, [:date]))
  end
end
