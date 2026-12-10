defmodule BitblocksWeb.HoldPageTest do
  @moduledoc """
  The spin-down placeholder (docs/SPIN_DOWN.md) is one static file that infra
  serves while the app is down, so it must render with no network (its one
  script only fills in status), and the live app must not serve it.
  """
  use BitblocksWeb.ConnCase, async: true

  @path "priv/static/hold/index.html"

  defp page, do: File.read!(@path)

  test "the live app does not serve the placeholder", %{conn: conn} do
    refute "hold" in BitblocksWeb.static_paths()
    conn = get(conn, "/hold/index.html")
    assert conn.status == 404
  end

  test "it loads nothing from another origin" do
    refute page() =~ ~r/<script[^>]*\bsrc=/i
    refute page() =~ ~r/<(img|iframe|source|video|audio|object|embed)\b/i
    refute page() =~ ~r/@import|url\(/i

    # The only <link> is the empty data: favicon, which stops the browser asking for /favicon.ico.
    links = Regex.scan(~r/<link\b[^>]*>/is, page())
    assert length(links) == 1
    assert hd(hd(links)) =~ ~s(href="data:,")
  end

  test "its one script reads only the node's status and the archive's tip" do
    assert [[script]] = Regex.scan(~r/<script>(.*?)<\/script>/is, page(), capture: :all_but_first)
    assert length(Regex.scan(~r/<script/i, page())) == 1
    assert Regex.scan(~r/https?:\/\/[^"]*/, script) == [["https://cdn.bitblocks.app/"]]

    assert Regex.scan(~r/get\("([^"]+)"\)/, script, capture: :all_but_first) == [
             ["node.json"],
             ["tip.json"]
           ]

    refute script =~ ~r/innerHTML|document\.write|eval\(/
  end

  test "without the script, it names what still runs and links to the status" do
    assert page() =~ ~s(href="https://cdn.bitblocks.app/node.json")
    assert page() =~ ~s(href="https://cdn.bitblocks.app/tip.json")
    assert page() =~ "<strong>The indexer</strong> is paused at block 600,000."
  end

  test "every external URL is a plain link" do
    for [attr] <- Regex.scan(~r/\b\w+="https?:\/\/[^"]*"/, page()) do
      assert String.starts_with?(attr, "href="), "#{attr} is not a link"
    end
  end

  test "it names where the index paused and what it asks for" do
    assert page() =~ "Complete through block 600,000"
    assert page() =~ "The ask: two months of runway"
  end

  test "the headers, vectors and Bitcom snapshots point at the archive release" do
    release = ~s(href="https://github.com/afomi/bitblocks/releases/tag/archive-600000")
    assert length(String.split(page(), release)) - 1 == 3
    refute page() =~ "/interop/vectors/v1.json</code> when we're back"
  end
end
