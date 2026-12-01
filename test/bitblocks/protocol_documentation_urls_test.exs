defmodule Bitblocks.ProtocolDocumentationUrlsTest do
  # The registry's documentation links (/types, /api/v1/protocols) point at
  # pages we serve or publish, never at a domain that isn't ours.
  use Bitblocks.DataCase, async: true

  test "no seeded protocol links to bitblocks.dev" do
    %{rows: rows} =
      Bitblocks.Repo.query!(
        "SELECT address, documentation_url FROM protocols WHERE documentation_url LIKE '%bitblocks.dev%'"
      )

    assert rows == []
  end

  test "BSV20 and the order book link to their docs in this repository" do
    %{rows: rows} =
      Bitblocks.Repo.query!(
        "SELECT address, documentation_url FROM protocols WHERE address IN ('bsv20', 'orderbook') ORDER BY address"
      )

    for [_address, url] <- rows do
      assert url =~ "https://github.com/afomi/bitblocks/blob/develop/docs/"
    end
  end
end
