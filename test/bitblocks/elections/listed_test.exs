defmodule Bitblocks.Elections.ListedTest do
  @moduledoc """
  An organization runs many elections, so each is named by its title and the
  date voting closes, and `/elections` lists them newest date first
  (`docs/ELECTION_DOGFOOD.md`, "Dates and the list").
  """
  use Bitblocks.DataCase, async: false

  import Bitblocks.ElectionFixtures

  alias Bitblocks.{Elections, Release}
  alias Bitblocks.Elections.Listed

  setup do
    # Three elections by one administrator: 2026-12-15 (the scenario's own),
    # then next year's and last year's board.
    s =
      scenario(
        elections: [
          %{"date" => "2027-12-14"},
          %{"name" => "PBA Board", "date" => "2025-12-16"}
        ]
      )

    [next_year, last_year] = s.elections
    %{s: s, next_year: next_year, last_year: last_year}
  end

  test "the title and the slug carry the date" do
    fields = %{"name" => "PBA Board", "date" => "2026-12-15"}

    assert Elections.title(fields) == "PBA Board · 2026-12-15"
    assert Elections.slug(fields) == "pba-board-2026-12-15"

    assert Elections.slug(%{"name" => "Élection du conseil", "date" => "2026-12-15"}) ==
             "election-du-conseil-2026-12-15"

    assert Elections.slug(%{"name" => "理事会", "date" => "2026-12-15"}) == "election-2026-12-15"
  end

  test "two elections by the same administrator, on different dates, list newest first", %{
    s: s,
    next_year: next_year,
    last_year: last_year
  } do
    assert Elections.listed() == []

    for outpoint <- [s.election, last_year, next_year] do
      assert {:ok, %Listed{outpoint: ^outpoint}} = Elections.list_election(outpoint)
    end

    listed = Elections.listed()

    assert Enum.map(listed, & &1.outpoint) == [next_year, s.election, last_year]

    assert Enum.map(listed, &Date.to_iso8601(&1.date)) == [
             "2027-12-14",
             "2026-12-15",
             "2025-12-16"
           ]

    assert Enum.uniq(Enum.map(listed, & &1.administrator)) == [s.admin.address]

    assert Enum.map(listed, &Elections.title/1) == [
             "PBA Board · 2027-12-14",
             "PBA Board · 2026-12-15",
             "PBA Board · 2025-12-16"
           ]

    assert %Listed{opens_at_height: 12, closes_at_height: 15, height: 10} = hd(listed)
  end

  test "listing again keeps one row; unlisting leaves the others", %{s: s, next_year: next_year} do
    assert {:ok, _} = Release.list_election(s.election)
    assert {:ok, _} = Release.list_election(s.election)
    assert {:ok, _} = Release.list_election(next_year)
    assert length(Elections.listed()) == 2
    assert Elections.listed?(s.election)

    assert :ok = Release.unlist_election(s.election)
    refute Elections.listed?(s.election)
    assert Enum.map(Elections.listed(), & &1.outpoint) == [next_year]
  end

  test "an outpoint with no election record is refused, and nothing is listed" do
    missing = "#{random_hash()}.0"

    assert Elections.list_election(missing) == {:error, {:not_found, :election}}
    assert Elections.list_election("not an outpoint") == {:error, :invalid_outpoint}
    assert Elections.listed() == []
  end
end
