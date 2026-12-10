# Spin-down placeholder

What bitblocks.app shows while the app is spun down after block 600,000, what we export first so it can still be checked, and how to switch back.
Status: live since 2026-12-06: bitblocks.app serves the page, and the artifacts are released at https://github.com/afomi/bitblocks/releases/tag/archive-600000.
Infra runs the spin-down from its own runbook; the hold is a verified database dump in S3, restored by [RESTORE.md](RESTORE.md) section 6.
Related: [STORAGE_PLAN.md](STORAGE_PLAN.md) and [NODE_OFFLOAD.md](NODE_OFFLOAD.md) (the figures the page cites).

## The public artifacts, exported before the hosts go down

What anyone can check without trusting us should outlive the pause, so it goes to a GitHub release, not only into the private dump.
`scripts/export_public_artifacts.sh` reads only open routes from `https://bitblocks.app` and writes, flat, into one directory:

- every header from 0 to 600,000 as `headers_0_600000.bin` (80 bytes each, in height order) and `headers_0_600000.json` (each height's hash and `num_tx`, and the `.bin`'s sha256), from `GET /api/v1/headers`;
- the Bitcom registry, `/bitcom.json`, and `/api/v1/bitcom/snapshots` with each version's exact bytes;
- the interop vectors (`/interop/vectors/v1.json` and its licence, `/interop/bsv402/v0.json`, `/interop/elections/count/v0.json`), and `/elections/recount.py` and `/elections/recount.html`;
- `/api/v1/status` and `/api/v1/support`, the state at export;
- `MANIFEST.md` (each file, its route, the export time, `complete_through` and the release sha) and `SHA256SUMS` over all of them.

It fails loudly on any check, and prints `EXPORT OK` only at the end.
The checks: the headers are contiguous, exactly 600,001, each verified and canonical, each hash recomputed from its 80 bytes, each meeting its own bits and naming the hash before it; the `.bin` is read back against its index; each Bitcom snapshot hashes to its listed sha256; every JSON file parses; `SHA256SUMS` checks with the system's own tool.
It paces requests 2.2 seconds apart, under the anonymous 30 a minute, and on a 402 or 429 waits the `Retry-After` the server sends; the whole run is about 320 requests, about 15 minutes.
`scripts/export_public_artifacts.sh --self-test` checks the helpers offline on a tiny made-up chain, and `test/bitblocks/export_public_artifacts_test.exs` runs it in CI.

**When:** after the sync stops at 600,000 (infra's step 1), and before the hosts go to 0, while the app still answers.
The script refuses to run while `complete_through` is below 600,000.

```bash
OUT=~/bitblocks-archive-600000        # any empty directory outside the repo
scripts/export_public_artifacts.sh "$OUT"
(cd "$OUT" && shasum -a 256 -c SHA256SUMS)
```

An interrupted run can start again with the same directory: the header pages already fetched are kept in `$OUT/.work`, and removed on success.

**Publish it** as the release `archive-600000`, with every file as an asset (the maintainer or the coordinating session, not a background agent):

```bash
gh release create archive-600000 "$OUT"/* --repo afomi/bitblocks --target develop \
  --title "Archive at block 600,000" --notes-file "$OUT/MANIFEST.md"
gh release view archive-600000 --repo afomi/bitblocks --json assets --jq ".assets | length"   # 17 with three Bitcom snapshots
```

Then download the assets into an empty directory and check `SHA256SUMS` there, so what's published is what was checked.
The release must exist before DNS moves to the page: the page's footer links to https://github.com/afomi/bitblocks/releases/tag/archive-600000 for the headers, the vectors and the Bitcom snapshots.

## The page

One file: `priv/static/hold/index.html`.
It is self-contained: inline CSS, no fonts, no images and no cookies, so it opens from a file and from any static host.
Every external URL in it is a plain `<a href>` (the sponsor page, `/pricing`, GitHub docs, the `archive-600000` release and `mailto:`).
It follows the reader's light or dark setting; there is no toggle.

"What's still running" shows that our node still follows the chain while the indexer is paused.
One small inline script makes the page's only requests: `https://cdn.bitblocks.app/node.json`, which the node box writes each minute (chain, blocks, best block and its time, `written_at`), and `tip.json`, the block archive's height.
It says "online, at block N, mined M minutes ago" while `node.json` is under ten minutes old, and when it last heard from the node otherwise.
Without the script, or if either read fails, the page reads the same, with plain links to the two files.
The writer is `cdn_archive.py status` in the block archive's own repository; the CDN serves both files with a 60-second cache and lets `https://bitblocks.app` read them.

The live app does not serve it: `hold` is not in `BitblocksWeb.static_paths/0`, so `Plug.Static` skips it and `/hold/index.html` is a 404.
`test/bitblocks_web/hold_page_test.exs` checks that, and that the page loads nothing from another origin.

## Placeholders to fill

The page's figures, as the maintainer chose them on 2026-12-03 from infra's spin-down numbers (Cost Explorer for November, the AWS Pricing API, live resource sizes):

| Figure | On the page | Source |
| --- | --- | --- |
| A month of running: database, hosts and storage | about $450–500 | infra, November actuals and today's sizes |
| A month of our BSV node | about $1,000 | the sponsorship config's full-node line |
| A month spun down: the archive only | about $5 | a verified database dump in S3 Glacier (the hold the maintainer chose: option C) |
| The node's whole chain on disk | about 13 TB | 12.95 TB of block files on 2026-11-05 ([TX_STORAGE.md](TX_STORAGE.md)); refresh with `du -sh` on the node |
| The database through 600,000 | about 1.4 TiB | infra's projection from the last 72 hours of growth |
| Two months of runway, the ask | $3,000 | cloud plus node, the maintainer's figure |
| Donation address | the address `/api/v1/support` serves as `bsv_address` | [DONATION_ADDRESS.md](DONATION_ADDRESS.md) |

The hold is option C: the database is dumped (verified) to S3 and the instance deleted, so a restore rebuilds every index and takes about a day.
The page says so.

Before it goes up, `grep -n '{{' priv/static/hold/index.html` prints nothing.

## Serving it while the app is down

Infra chose S3 and CloudFront (2026-12-03): its own bucket and distribution, the existing certificate, and the apex and `www` pointed at it (`www` answers a 301 to the apex).
`/` answers 200 with the page; every other path answers the page with a **404**, so old links still show a person the page, and crawlers and API clients get an honest status.
Infra's runbook has the steps and their checks.
The other options weighed were the load balancer's fixed response (its body is capped at 1,024 bytes, too small for the page) and a static host behind the load balancer (it keeps a host running).

Confirm it: `curl -sI https://bitblocks.app/` answers 200 with `text/html`, the body's sha256 equals the file's, and the body contains "Complete through block 600,000".

## Switching back

1. Restore the database from the dump ([RESTORE.md](RESTORE.md) section 6), point the app at it and scale the hosts up.
2. Confirm the app answers on its own: `GET /api/v1/status` gives `index.complete_through` of 600,000.
3. Point the domain back at the app's load balancer (`hold_page_live = false` in infra, two applies).
4. Confirm `curl -s https://bitblocks.app/api/v1/status` is the app's JSON, not the page.
5. Tear down the bucket and distribution that served the page, and read back that they are gone.
   The `archive-600000` release stays: it is the public record of the pause.
