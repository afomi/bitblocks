defmodule Bitblocks.Repo.Migrations.FixProtocolDocumentationUrls do
  use Ecto.Migration

  # Two seed migrations (20260521212330 and 20260630000001) gave the BSV20 and
  # open order book protocols documentation links on bitblocks.dev, a domain
  # that isn't ours and doesn't serve these pages. Point them at the docs in
  # this repository, which /types and /api/v1/protocols link to.
  @docs "https://github.com/afomi/bitblocks/blob/develop/docs"

  def up do
    execute("""
    UPDATE protocols
    SET documentation_url = '#{@docs}/BSV20_TOKENS.md', updated_at = now()
    WHERE documentation_url = 'https://bitblocks.dev/docs/bsv20-tokens'
    """)

    execute("""
    UPDATE protocols
    SET documentation_url = '#{@docs}/ORDER_BOOK_PROTOCOL.md', updated_at = now()
    WHERE documentation_url = 'https://bitblocks.dev/docs/order-book-protocol'
    """)
  end

  def down, do: :ok
end
