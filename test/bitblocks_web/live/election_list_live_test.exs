defmodule BitblocksWeb.ElectionListLiveTest do
  @moduledoc """
  Elections named by title and date (https://github.com/afomi/bitblocks/issues/136):
  `/elections` lists an organization's elections as a dated series, newest
  first, and an admin lists one from its page. The admin gate is off in the
  suite (config/test.exs); the last describe turns it on.
  """
  use BitblocksWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Bitblocks.ElectionFixtures

  alias Bitblocks.Elections

  # A listed election's element id: its outpoint with "." as "-".
  defp dom(outpoint), do: String.replace(outpoint, ".", "-")

  describe "an administrator's elections" do
    setup do
      s = scenario(elections: [%{"date" => "2027-12-14"}])
      [next_year] = s.elections
      %{s: s, next_year: next_year}
    end

    test "/elections says when none are listed", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/elections")

      assert has_element?(view, "#elections-none", "No elections are listed yet.")
    end

    test "two elections by one administrator, on different dates, list newest first",
         %{conn: conn, s: s, next_year: next_year} do
      {:ok, _} = Elections.list_election(s.election)
      {:ok, _} = Elections.list_election(next_year)

      {:ok, view, html} = live(conn, ~p"/elections")

      refute has_element?(view, "#elections-none")
      assert has_element?(view, "#listed-#{dom(next_year)} a", "PBA Board · 2027-12-14")
      assert has_element?(view, "#listed-#{dom(s.election)} a", "PBA Board · 2026-12-15")
      assert has_element?(view, ~s(#listed-#{dom(next_year)} a[href="/elections/#{next_year}"]))
      assert has_element?(view, "#listed-#{dom(s.election)}", s.admin.address)

      {newer, _} = :binary.match(html, "PBA Board · 2027-12-14")
      {older, _} = :binary.match(html, "PBA Board · 2026-12-15")
      assert newer < older
    end

    test "the page's title and heading carry the date", %{conn: conn, s: s} do
      {:ok, view, html} = live(conn, ~p"/elections/#{s.election}")

      assert page_title(view) =~ "PBA Board · 2026-12-15"
      assert has_element?(view, "h1", "PBA Board · 2026-12-15")
      assert has_element?(view, "#election-date", "Voting closes on 2026-12-15, as announced.")
      assert has_element?(view, "#ballot-query-hint", "Checked against PBA Board · 2026-12-15.")
      assert html =~ "The block heights below decide which ballots are in time."
    end

    test "an admin lists it from its page, and takes it off again", %{conn: conn, s: s} do
      {:ok, view, _html} = live(conn, ~p"/elections/#{s.election}")

      assert has_element?(view, "#election-listing-status", "Not listed on /elections.")
      view |> element("#election-list") |> render_click()

      assert has_element?(
               view,
               "#election-listing-status",
               "Listed on /elections as PBA Board · 2026-12-15."
             )

      assert Elections.listed?(s.election)

      {:ok, index, _html} = live(build_conn(), ~p"/elections")
      assert has_element?(index, "#listed-#{dom(s.election)}", "PBA Board · 2026-12-15")

      view |> element("#election-unlist") |> render_click()
      assert has_element?(view, "#election-list", "List on /elections")
      refute Elections.listed?(s.election)
    end
  end

  describe "with the admin gate on" do
    setup do
      previous = Application.get_env(:bitblocks, :admin_auth)
      Application.put_env(:bitblocks, :admin_auth, enabled: true)

      on_exit(fn ->
        if previous,
          do: Application.put_env(:bitblocks, :admin_auth, previous),
          else: Application.delete_env(:bitblocks, :admin_auth)
      end)

      %{s: scenario()}
    end

    test "a visitor can't list an election", %{conn: conn, s: s} do
      {:ok, view, _html} = live(conn, ~p"/elections/#{s.election}")

      assert has_element?(view, "h1", "PBA Board · 2026-12-15")
      refute has_element?(view, "#election-listing")

      render_click(view, "list", %{})
      refute Elections.listed?(s.election)
    end
  end
end
