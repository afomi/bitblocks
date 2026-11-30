# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

When rendering html code, render each attribute on a separate line.
When rendering markdown in .md files, render each sentence on a separate line. (to improve diffs)

## Commits and pushes

In this repo, Claude may commit and push without asking.
This overrides the global "never run `git commit` or `git push`" rule, for this repo only.
A push to `develop` deploys to production (`.github/workflows/aws-deploy.yml`), so run the tests first and confirm the deploy finished.
A push touching only `.md` files, `docs/` or `.claude/` runs neither CI nor the deploy (#93); run the deploy workflow by hand if such a change must reach prod.
Do not commit `.claude/` or `WORKSPACE_BITBLOCKS_AUDIT.md`.

## Project Overview

Bitblocks is a Phoenix/Elixir application that syncs and displays Bitcoin SV blockchain data.
It connects to a Bitcoin SV node via RPC to fetch blocks and transactions, stores them in a PostgreSQL database, and provides a web interface to browse blockchain data.

## Development Commands

**Setup:**
```bash
mix setup  # Install deps, create DB, migrate, setup assets
```

**Running the server:**
```bash
mix phx.server              # Start Phoenix server
iex -S mix phx.server       # Start with IEx console
```

**Database:**
```bash
mix ecto.create             # Create database
mix ecto.migrate            # Run migrations
mix ecto.reset              # Drop, create, and migrate DB
```

**Testing:**
```bash
mix test                    # Run test suite
```

Each checkout or worktree gets its own test database (`bitblocks_test_<8 hex>`) and endpoint port (40000–48999), derived from a hash of its absolute path (`config/test_checkout.exs`, #85).
So suites run at once from different worktrees don't collide, and `mix test` creates and migrates that database itself.
`MIX_TEST_PARTITION=_name` and `TEST_PORT=nnnn` still override both.
Two runs in the same checkout still share them; give one an override.

**Assets:**
```bash
mix assets.build            # Build Tailwind and esbuild
mix assets.deploy           # Build and minify for production
```

## Architecture

### Bitcoin RPC Integration

- `BitcoinsvCli` (lib/bitcoinsv_cli.ex) - Wraps Bitcoin SV RPC calls
  - Configuration loaded from config files (`:rpc_user`, `:rpc_password`, `:bitcoin_url`)
  - Handles authentication, timeouts, and error cases
  - Key methods: `getblockhash/1`, `getblock/1-2`, `getrawtransaction/1-2`

### Blockchain Sync

**Three-Phase Sync Strategy** (see docs/SYSTEM_ARCHITECTURE.md for RPC sizing details):

1. **Phase 1: Header-Only Sync (getblockheader)** - DEFAULT
   - Uses `getblockheader(hash, true)` to fetch header metadata (~400 bytes)
   - ~5,750,000x smaller than `getblock` verbosity 0 (which downloads entire 2.3 GB block!)
   - ~225,000x smaller than `getblock` verbosity 1 for blocks with 2.8M transactions
   - Returns: hash, height, version, prev/merkleroot, time, bits, nonce, tx count, chainwork
   - Sets `sync_state = "header_only"`
   - Perfect for rapid blockchain sync and chain tip monitoring

2. **Phase 2: Transaction IDs (Verbosity 1)**
   - Uses `getblock(hash, 1)` to fetch JSON with txid array (~128 MB for 4M tx blocks)
   - Adds: txid array, chainwork, difficulty, next block hash
   - Sets `sync_state = "header_synced"`
   - Memory optimization: doesn't store tx arrays >10k transactions

3. **Phase 3: Full Transactions (Individual Calls)**
   - Uses `getrawtransaction(txid, 1)` for each transaction
   - Fetched on-demand for transactions being viewed
   - Sets `sync_state = "completed"`

**The sync loop** (authoritative: `docs/SYNCING.md`):

- Bitblocks is accurate as of the last-known block, and says which one: `Bitblocks.Sync.complete_through/0` is the highest H such that every block 0..H is `completed` (merkleroot rebuilt, every tx stored).
- Work goes strictly upward from `complete_through + 1`, one owner per block, never skipped. Small blocks (at most 1,000 txs each) go in runs of up to 50 blocks or 20,000 txs per job, so the hand-off between jobs is paid once per run.
- `Bitblocks.Sync.Coordinator` leads, on the Oban leader node only: header sync to the node's tip with reorgs (every minute), dispatch of the lowest incomplete blocks to worker slots, the concurrency setting, and the `{:sync_overview, _}` broadcast that `SyncProgress` shares with /syncing.
- `Bitblocks.Workers.SyncWorker` (cron, every minute) only keeps the coordinator alive.
- `Bitblocks.Workers.FetchTransactionsWorker` is the block job: queue `:sync_blocks`, unique on the block hash, one worker slot; a run job (`args.run`, from `Sync.dispatch/1`) walks its small blocks in height order.
  - Blocks up to 32 MB are fetched once as raw bytes (`Chain.RawBlock`: node REST `/rest/block/<hash>.bin`, else `getblock(hash, 0)`) and parsed locally; txids derived from the bytes must rebuild the header's merkleroot.
    Larger blocks (or one REST refuses as over the cap) stream from REST (`Chain.BlockStream`, #66) through the same `TxIngest.store_chunk/2` chunks; each run re-reads from the first byte, checks txs below the offset saved in meta (`stream: %{hash, offset}`) and stores from it, and only a run whose whole-block merkleroot verified completes the block.
    A block over `:block_stream_max_block_bytes` (4 GiB, `BLOCK_STREAM_MAX_BLOCK_BYTES`) or a tx over `:block_stream_max_tx_bytes` fails loudly; a stream that never starts (no REST) falls back to the txid list (`Chain.TxidSource`) and per-chunk bodies (`Chain.TxSources`); `:sync_block_stream, false` turns streaming off.
  - Sequential within a block; bounded runs (`:tx_fetch_run_ms`, 30 s) that snooze and resume from the offset saved in the job's meta.
  - A failure marks the block `failed` and backs off 1, 2, 4 … minutes, capped at an hour; never gives up. The seventh failure in a row (over an hour) sends one `Notifications.sync_stall_alert/3`.
- Concurrency: admin-set on /syncing, persisted in `sync_settings`, clamped to `Sync.concurrency_limit/0` (CPU cores x `:sync_jobs_per_core`, 2, since a block job mostly waits on the node and the database; `pool_size` minus `:sync_pool_reserve`, `:sync_rpc_limit` / `SYNC_RPC_LIMIT`). Default `:sync_workers`: 1 in dev and test, 2 in prod.
- Pause: admin-set on /syncing, the `paused` column of `sync_settings` (`Sync.set_paused/1`); the coordinator dispatches nothing new while it is set, across restarts and deploys, and blocks already dispatched finish.
- Stop height: `:sync_stop_at_height` (`Sync.stop_height/0`; prod 600,000 since 2026-11-19 (400,000 before), with the database's storage max at 2 TB, `SYNC_STOP_AT_HEIGHT` overrides, `none` clears): no block above it is dispatched, headers carry on, and `/api/v1/status` says `index.stopped` rather than stalled once reached.
- Tip lane (#139, `Bitblocks.TipLane`, `docs/SYNCING.md`): one projection's slice kept current at the tip, ahead of the sync. Dormant until `Release.start_tip_lane/2`. Each block from its `from_height` is read once (raw, else streamed, same checks), and only txs matching the projection plus spends of the slice's outputs are stored, through `TxIngest.store_chunk/2`; it never marks a block `completed` or moves `complete_through`, and the sync later skips those rows as stored. Coverage is computed from `tip_lane_blocks` (a block read under its current hash; a reorged one is rewound and read again). `TipLaneWorker`, queue `:tip_lane` (concurrency 1), every minute, writer only; while a lane runs the sync dispatches into at most `concurrency_limit - 1` slots (never fewer than one) and the lane reads only while a slot is free. `/api/v1/projections/:id/status` gains `tip_lane_through_height` and `tip_lane`.
- One writer (#39, `Bitblocks.NodeRole`): `NODE_ROLE=reader` starts a read-only web node with no Oban queues, plugins or leadership and no coordinator. Unset is a writer. Leadership lives in the database and dispatch counts live jobs there, so more instances never mean more RPC streams. `/syncing`, `/status` and `this_node` on `GET /api/v1/status` say whether this node is the sync writer and whether rate limits are shared or per node.
- `Bitblocks.Workers.SyncHeadersWorker` holds the header logic (`sync_tip/0`, `sync_range/2`, reorg handling) and still runs a manual range job.

**After a tx comes in** (authoritative: `docs/TX_PIPELINE.md`):

- `Bitblocks.Chain.TxPipeline.steps/0` is the ordered list of what happens to every stored tx, and the one place to add a step (one module plus one line).
- Chunk steps run before the insert, in `Chain.TxIngest.store_chunk/2`: `script_analysis`, `sats_out`, `burned`, `sats_in` (previous outputs from stored txs, one query per chunk; nil when one isn't stored), `fee`, `classify_outputs` (every output typed against `priv/data/tx_types/types.json` by `Bitblocks.TxTypes.Classifier`, unmatched as `custom`; the tx's set of types in `transactions.tx_types`, #49).
- Tx steps run after it: `record_spends`, `index_tokens`, `index_bitcom`, `index_bap` (BAP records with a valid AIP signature, `docs/BAP.md`), `index_timelocks` (one `timelocks` row per script time lock: 1Sat Lock, CLTV, CSV, with whether it binds and whether only on one branch, #76), `index_c_files` (one `c_files` row per B:// file, keyed by the sha256 of its bytes, its C:// address, #147; a BCat head enqueues `Workers.CFileBcatWorker` on `:derived`, which assembles the file from chunks checked against their txids and indexes it by the sha256 of the whole file, kind `bcat`, or records why not in `c_file_misses`, #155).
- A tx already stored when its block is fetched is skipped, so it meets no step; `Chain.TxPipeline.CatchUp` (`CatchUpBlockWorker`, queue `:derived`) brings such a block's rows up to version after it completes.
- The block steps run once the block is `completed`: `block_totals` (`sats_out`, `fees`, `miner_reward`, `subsidy`, `burned`, and `fees_verified`: `miner_reward <= subsidy + fees`), then `type_counts` (`blocks.type_counts`, txs per type, which `/types` sums through `Bitblocks.TxTypes.Counts`).
- A failing step is logged and reported (telemetry `[:bitblocks, :tx_pipeline, :step_failed]`) and never loses the stored tx.
- Read-time facts, never stored: `Chain.output_status/1` (spent, unspent, unknown or unspendable per output; unspent only when the index reaches the tip, see `Bitblocks.Chain.Utxos`) and `Chain.nft_facts/1` (inscription, Run jig or Rare Candy item lock, and collection membership).
- `Release.backfill_tx_tallies(from, to, apply: true)` fills the tally columns for blocks completed before the steps; dry run by default.

- **Derived data** (authoritative: `docs/DERIVED_DATA.md`): everything `Chain.TxPipeline` adds after ingestion carries its provenance.
  Each step has a `version/0`; rows stamp the version that computed them (`transactions.script_analysis_version`, `transactions.tallies_version`, `transactions.tx_types_version`, `blocks.tallies_version`, `blocks.type_counts_version`, `c_files.version`, and `blocks.tx_types_version` for a whole block: the tx types backfill writes only rows whose types change).
  Backfills pick rows below the current version, stamp them, and record each run (dry runs too) in `derivation_runs`; `GET /content/bcat/:txid         — a BCat file, its chunks joined in order, each checked against the txid its head names; ?download=1; a short file is an error naming missing_chunks (up to 256 chunks, 32 MB)
GET /api/v1/status/derivations` shows the versions and latest runs.

- `Bitblocks.Workers.ChainTilesWorker` — builds chain-scrubber tiles (`Bitblocks.ChainTiles`) on the `:chain_tiles` lane (concurrency 1), reading `blocks` only. Cron every 5 minutes in incremental mode: a no-op until `Release.build_chain_tiles()` has run once, and when no block changed. See `docs/CHAIN_SCRUBBER.md`.

### Data Layer

- `Bitblocks.Chain` (lib/bitblocks/chain.ex) - Context module for blockchain data
  - CRUD operations for blocks and transactions
  - `get_block!/1` - Finds block by height (integer) or hash (string)
  - `get_transaction!/1` - Finds transaction by txid
  - `list_blocks/0` - Returns up to 1000 blocks ordered by height
  - `list_transactions/0` - Returns up to 500 transactions

**Schemas:**
- `Bitblocks.Chain.Block` - Stores block metadata with state machine for sync phases
  - **sync_state** values: `pending`, `header_only`, `header_synced`, `txs_queued`, `txs_syncing`, `completed`, `failed`
  - Transitions managed by Machinery state machine
  - Fields: hash, height, merkleroot, difficulty, tx array (empty for `header_only` state), etc.
- `Bitblocks.Chain.Transaction` - Stores transaction data (txid, raw hex, block_hash, inputs/outputs as arrays)

### Web Layer

- Phoenix LiveView for interactive UI
- Routes (lib/bitblocks_web/router.ex):
  - `/` - home; `/status` - status page (sign-in required)
  - `/blocks` - List blocks
  - `/blocks/:id` - Show block by height or hash; the row renders at once, and txids load 50 per page after connect, every read bounded and under a 5 s statement timeout, a slow one saying so (`Chain.BlockTxids.load/5`)
  - `/transactions` - List transactions (admin only)
  - `/transactions/:id` - Show transaction by txid; "Who had to agree" reads a bare multisig lock in plain words ("Locked to 2 of these 3 keys") and, on a spend, which keys signed, each signature checked against the input's sighash in key order (`Bitblocks.Multisig`, previous outputs from the same one-query `SatsIn.stored_outputs/1` as input values)
  - `/sign-in`, `/auth/github`, `/auth/github/callback`, `DELETE /auth/logout` - GitHub sign-in (`BitblocksWeb.UserAuth`, `BitblocksWeb.AuthController`)
  - `/metanet` - Metanet DAG explorer (enter txid, navigate tree)
  - `/order-book` - Open Order Book (browse BSV-20 token listings)
  - `/tokens` and `/tokens/:id` - BSV-20/BSV-21 token index (supply, holders); read-only, minting lives in qart
  - `/collections` and `/collections/:id` - BSV NFT collections index and show (`:id` is a slug or origin outpoint; one view for every collection)
  - `/types` and `/types/:id` - transaction types glossary (#49): pattern, spend, spec and real examples per type, from `priv/data/tx_types/types.json` (`Bitblocks.TxTypes`); `/types` shows the four layers, the protocol registry (`/protocols` redirects to it), each type's tx count and first block, summed from `blocks.type_counts` over the blocks verified complete and typed, and says which range that is (`Bitblocks.TxTypes.Counts`, refreshed every 10 minutes); `/types/:id` adds first height, date and txid and txs per 10,000 blocks (#51)
  - `/pricing` - the plans, `#crawlers` (where the crawler 402 links) and `#downloads` (#111): a free quote for a bulk download of a block range, size in GiB and file count from `blocks.size` over blocks `0..complete_through`, blocks with no stored size named rather than guessed, raw block files (`.bin`) only, tx JSON and data packs "(coming)"; $1.00 per GiB in prod (`config :bitblocks, Bitblocks.Downloads, price_usd_per_gib: "1.00"` in config/prod.exs; unset in dev and test, so "Price on request"), shown on exact quotes with its arithmetic (`billable_gib`, bytes / GiB rounded half up to 0.01 and at least 0.01, x the rate, to the cent), a quote with a missing size stays "at least" and "Price on request"; the estimate is live as the form changes (debounced, still one quote a second per socket: one asked inside it waits, the latest runs, `:downloads_quote_interval_ms`), with named ranges (`Downloads.presets/1`: first 100,000, everything we hold, the halving and fork eras, each cut at `complete_through`) and the size of each 50,000-block band (`Downloads.size_bands/1`, one aggregate per band over `blocks`, cached 10 minutes); notes say what a file is, how to check it and what isn't covered; "Contact us" mails the quote (`Bitblocks.Downloads`); "Pay" buys it with Stripe Checkout once configured (docs/STRIPE.md, dormant with no key or webhook secret, admins only in test mode), for a signed-in user, only for an exact price of at least $0.50 over blocks all in the tx store (`Bitblocks.Downloads.Purchases`; a range with blocks not in the store says how many); `#usage` shows a signed-in user their own use over 24 hours, as themselves and through their key, by endpoint class (`Bitblocks.Usage.caller_usage/2`), with no API price yet; `#plans` and `#plan` are monthly plans (#112, `BitblocksWeb.PlanComponents`): absent until `BILLING_PLANS` and Stripe are configured (admins only in test mode), "Choose" opens Checkout in subscription mode for the plan's Stripe Price, and "Your plan" shows status, renewal, this period's use against the allowance (shown, not enforced) and "Manage billing" (the customer portal)
  - `/pricing#cloud` (https://github.com/afomi/bitblocks/issues/113): "Cloud services" (managed projections, filtered databases, dedicated instances), each with "Request a quote", and a form that reads a filter the way the projection API takes it (`Bitblocks.CloudQuote.parse/1`, checked by `Projection.changeset/2`, with its JSON and definition hash) and estimates it on "Estimate": the projection's own query over blocks `from_height..complete_through`, counted to a cap of 10,000 under a 2-second `statement_timeout` (`CloudQuote.estimate/3`; no new index); no price, "Request a quote" mails `enterprise@bitblocks.app` with the spec and estimate (`BitblocksWeb.PricingLive.CloudQuote`, a LiveComponent)
  - `/pricing#consulting` (https://github.com/afomi/bitblocks/issues/114): one line, "Contact us" mails `enterprise@bitblocks.app` with the subject "Consulting enquiry"; consulting stays out of the billing code
  - `/facts` - what the chain doesn't announce (#70): miner rewards left unclaimed, burned sats and a supply audit, summed from the block totals over the blocks complete and totalled, naming that range (`Bitblocks.Facts`, refreshed every 10 minutes; `docs/TX_PIPELINE.md`)
  - `/bitcom` and `/bitcom/:address` - live Bitcom registry (unwriter's Bitcom): namespaces, on-chain ownership proof, files, routes, usage
  - `/files` - the B:// files in the stored chain, newest stored first, each with name, type, size and C:// address (sha256), read from the tx as the page loads (`Bitblocks.Bitcom.Files`); files open at `/b/:txid`, and each C:// address at `/c/:sha256`; "Find a file" (https://github.com/afomi/bitblocks/issues/175, unwriter's C.TXT) searches the C:// index of B:// and BCat files instead, reading `c_files` only (`Bitblocks.CFiles.Search`): `?q=` part of a filename (ILIKE, at most 100 characters), `?type=` image | text | json | html | other, `?cursor=` keyset, newest block first, 25 a page under a 2 s `statement_timeout`; a 64-hex `q` the index holds goes straight to `/c/:sha256`; the page says how far the index reaches (blocks 0 to `indexed_through_height`, or files from the earliest indexed block on until the backfill covers block 0) and never calls a miss proof a file doesn't exist
  - `/downloads/:id` - a bought download, its buyer only (anyone else a 404): "Waiting for payment confirmation" until Stripe's signed `checkout.session.completed`, live; then "Paid" while each file's sha256 is computed once from the tx store (`DownloadPrepareWorker`, `block_object_digests`), then the files anchored to block hashes with sha256s, links signed on each load (S3 presigned, 15 minutes, free for 30 days), the manifest JSON (pinned by its sha256), a bash script that downloads, checks and skips files already there (that is resume), and "Resume", which re-signs links from a block; "Refunded", "Expired", "Failed" and "Checkout expired" close them. `GET /downloads/:id/manifest.json` and `/downloads/:id/links.tsv?from=` take the buyer's session or the script's 7-day token. `POST /webhooks/stripe` verifies `Stripe-Signature` over the raw body (5-minute tolerance) and handles each event once by id (`stripe_events`)
  - `/elections` and `/elections/:outpoint` - public live count (https://github.com/afomi/bitblocks/issues/136, https://github.com/afomi/bitblocks/issues/137): an election named by its record's outpoint, the tally, which ballots counted and why one did not, current to a named block; "Did my ballot count?" takes a ballot's txid or an address and answers from that same count (`ElectionCount.lookup/2`): "Counted" with links to its merkle proof and its block's header, the rule's reason in a sentence, an address's ballots in chain order, and "Waiting for a block" with how far our index reaches for a txid we don't hold. Bitblocks reads the chain and does not cast a vote. No wallet. Admins also get "Build the archive" (https://github.com/afomi/bitblocks/issues/136 step 5, `BitblocksWeb.ElectionArchive`): disabled with `Archive.plan/2`'s refusal ("Builds once block N is 6 deep: X blocks to go.") until the close is 6 deep, then `Archive.build/3` into a temp dir under `:election_archive_timeout_ms` (20 s), listing each file's sha256 and `archive_sha256`; an optional result txid shows only on the archive page. "Download the archive (.zip)" is `GET /elections/:outpoint/archive.zip?sha256=`, admin only, rebuilt and zipped byte-identically under `election-<txid>-<vout>/`, a 409 if it no longer hashes to the one shown. The archive's `index.html` (`Bitblocks.Elections.ArchivePage`, from `count.json`: tally, winners, `archive_sha256`, result txid or "Result record not published yet", "Recount it yourself") and copies of `recount.py` and `recount.html` sit beside `MANIFEST.sha256`, not in it (the page shows the hash taken over the manifest); static HTML and CSS, no script, no network (https://github.com/afomi/bitblocks/issues/138)
  - `/elections/new` - admin only (https://github.com/afomi/bitblocks/issues/136): define an election (title, seats, votes per member, candidates as `id: Name` or a name, the roll's P2PKH addresses, the window in block heights from today's tip, "About a week" = 6 blocks to confirm then 1,008), checked with the count's own rules and refusals in plain words beside each field (`Bitblocks.Elections.Draft`); then the records as they'll be published (`Bitblocks.Elections.Compose`): the roll first, a B:// `roll.json` with its sha256, then the election, a template until the roll's txid or outpoint is pasted; each with its fields, unsigned output script hex, the bytes AIP signs, and a BRC-100 `createAction` (record as output 0, `randomizeOutputs: false`) that "Sign in your wallet" copies. The wallet adds the AIP signature over every field; Bitblocks never signs or sends. Declared before the public scope, so `new` isn't read as an outpoint
  - `/elections/recount.py` and `/elections/recount.html` - static files: the election recount tool, one Python 3 file that recounts an archive offline, and its guide (https://github.com/afomi/bitblocks/issues/138, `docs/ELECTION_DOGFOOD.md`, "The recount")
  - `/start`, `/start/api`, `/start/guidance`, `/start/interop` - public builder onboarding, API reference, our dated views and a BEEF check by hand, see `docs/DEMOS_CAMPAIGN.md`
  - `/syncing` - signed-in live sync view: blocks fetching on each lane with synced and processed x of y, recent completions, tips and blocks by sync_state, from one shared snapshot (`Bitblocks.SyncProgress`; `docs/SYNCING.md`); admins also get the operator panel there: pause, worker slots, node load, failed blocks, the audit. `/sync` redirects to it
  - `/chain-scrubber` - admin only: scrub the chain genesis to tip in three.js from precomputed tiles (`docs/CHAIN_SCRUBBER.md`); `/chain-scrubber/tiles/manifest` and `/chain-scrubber/tiles/:level/:idx` serve the tiles from ETS with no DB query
  - `/tx-graph` - admin only: the transaction flow space, a block range in three.js with every input as an arc to the output it spends, scrubbed by a playhead (`docs/TX_FLOW.md`); data from `/chain-scrubber/flow?from=&to=` (`Bitblocks.ChainFlow`), and past 50,000 txs one node per block from the flow tiles (`Bitblocks.FlowTiles`, ETS, `/chain-scrubber/flow-tiles/*`)
  - `/usage` - admin only: requests, response bytes, database time and upstream calls by endpoint class and caller, over a day, a week or 30 days, from the hourly rollups (`Bitblocks.Usage`, `docs/USAGE_METERING.md`, #61); measured, nobody charged
  - `/burns` - admin only: the blocks that burned sats (`blocks.burned`), most first or newest first, each opening to its stored txs by `burned_satoshis` (`Bitblocks.Burns`)
  - `/annotations` - admin only: CRUD for chain annotations (forks, upgrades, halvings, mintings, milestones, world events), placed by height, txid or date (`Bitblocks.Annotations`); drawn on both scenes
  - `/dev/dashboard` - LiveDashboard (dev only)

**Access (`BitblocksWeb.UserAuth`):**
- Public: home, `/blocks`, block and transaction detail, the beta features, `/reorgs`, `/facts`, `/about`, `/content`, `/start`, `/elections`, `/elections/recount.*`.
- API key or signed in: all of `/api/v1` and `/bitcom.json` (`BitblocksWeb.Plugs.RequireCaller`, #12). Open with neither: `/api/v1/status`, `/api/v1/price/bsv` and `/api/v1/support`, which other sites' browsers and the deploy check read, `/api/v1/elections/:outpoint` and its `/ballots/:query`, the live count, `/api/v1/headers`, which a light client checks merkle roots against, and the Bitcom registry exports (`/bitcom.json`, `/api/v1/bitcom/snapshots`), meant to be checked without trusting us.
- CORS (`BitblocksWeb.Plugs.OpenCors`, in the endpoint before the rate limiter): every route piped through `:open_api`, `:public_api` or `:public_csv` is open to all origins, the same way.
  `OPTIONS` is a 204 naming the path's methods and the headers we read (`accept`, `authorization`, `content-type`, `x-api-key`, and BRC-121's five `x-bsv-*`), and costs no rate budget; every other response, a 429 included, exposes `Retry-After`, `x-ratelimit-*` and the `x-bsv-*` terms and receipt; never `allow-credentials`, since these routes take no cookies from other sites.
  Other routes get no CORS headers.
- AI crawlers with no key or session (`RateLimiter.AiCrawlers`, by user agent; not Googlebot or Bingbot): one budget per crawler family across all its IPs, and past it a 402 pointing at `/pricing#crawlers` (#107).
- Everyone with no key and no session, crawler or not, also shares one site-wide budget (`RATE_LIMIT_ANONYMOUS_SITE_PER_MINUTE`, 300), and past it gets the same 402: reading at scale takes a key, a key is free to get, and heavy use is paid.
  The 402 is a doorway (`BitblocksWeb.PaymentRequiredHTML`): sign in with GitHub, a free key by signing a challenge (`/start`), plans (`/pricing#crawlers`), and x402 for agents and BSV (BRC-121) for wallets, each when on.
  The doorway pages are never refused past a shared budget: the homepage `/` (an exact match), `/pricing`, `/contact`, `/terms`, `/sign-in`, `/auth/*`, `/start*`, `/api/v1/status*`, `/api/v1/keys*`, `/webhooks/*` (`RateLimiter.always_open?/1`).
  They don't spend the shared anonymous budget; a crawler family's budget still counts them but serves them past it, and the IP's own budget still guards them.
- Signed in with GitHub: `/status`, `/syncing`, and the raw tx download.
- Admin: everything in the router's `:admin` scope, including the `/transactions` list, plus the chain-scrubber tiles.
  An admin is a GitHub user whose row is marked admin (`users.admin`, keyed by their GitHub numeric id; set with `bin/bitblocks rpc 'Bitblocks.Release.set_admin("afomi", true)'`).
  Sign-in asks GitHub for the public profile only; admin is read from the row on each request, so a grant or revoke takes effect on the next page load.
- GitHub sign-in needs `GITHUB_CLIENT_ID` and `GITHUB_CLIENT_SECRET`; unset, the sign-in page says it isn't configured.
  In prod both come from the AWS Secrets Manager secret `bitblocks/prod`, which `.github/scripts/deploy.sh` writes to `/opt/bitblocks.env` on every deploy.
- config/test.exs turns the gate off for the suite; `test/bitblocks_web/user_auth_test.exs` turns it on.

**Request Logging:**
- `BitblocksWeb.Plugs.RequestLogger` (lib/bitblocks_web/plugs/request_logger.ex) - Logs all requests with metadata
  - Captures IP address (from X-Forwarded-For header or remote_ip)
  - Logs user agent, referer, path, query string, status code, and duration
  - Detects suspicious patterns (path traversal, injection attempts, probes for common vulnerabilities)
  - Warns on 404s and other client errors
  - Tracks high request rates from individual IPs
  - All logs include timestamps in ISO8601 format for easy parsing and reporting

## Configuration

Bitcoin SV node connection is configured in config files:
- Development: config/dev.exs
- Production: config/runtime.exs or config/prod.exs
- Settings: `:bitcoin_url`, `:rpc_user`, `:rpc_password`

Database runs on PostgreSQL (default: localhost, user/pass: postgres/postgres)

Dev server runs on http://127.0.0.1:4000

## Sync Workflow

The sync loop runs by itself (docs/SYNCING.md); there is nothing to start, retry or repair by hand after an outage.

```bash
# Where it stands: complete through block X of N known, the target block
bin/bitblocks rpc 'Bitblocks.Release.sync_status()'

# Store headers for a range by hand (the loop also fills header gaps)
bin/bitblocks rpc 'Bitblocks.Release.sync_headers(0, 100_000)'

# Refill completed blocks short of transactions, by range: from the node through the
# pipeline, keeping rows already stored. Dry run first; below complete_through it pulls that back.
bin/bitblocks rpc 'Bitblocks.Release.reopen_short_blocks(120_160, 120_160)'
bin/bitblocks rpc 'Bitblocks.Release.reopen_short_blocks(120_160, 120_160, apply: true)'

# Completed blocks with no coinbase flagged (a coinbase the strict decoder rejected, before 2026-11-28):
# flags the one row that spends the null outpoint; then backfill_tx_tallies over the range. Dry run first.
bin/bitblocks rpc 'Bitblocks.Release.flag_coinbases(401_000, 440_000) |> IO.inspect()'
bin/bitblocks rpc 'Bitblocks.Release.flag_coinbases(401_000, 440_000, apply: true) |> IO.inspect()'

# Check gaps and status
bin/bitblocks rpc 'Bitblocks.Release.gaps()'
bin/bitblocks rpc 'Bitblocks.Release.sync_status()'
bin/bitblocks rpc 'Bitblocks.Release.status()'

# Derived data (docs/DERIVED_DATA.md): bring rows below the current version up to it.
# Dry run first; apply in ascending ranges; a dry run then reports 0 below version.
bin/bitblocks rpc 'Bitblocks.Release.backfill_tx_tallies(0, 10_000)'
bin/bitblocks rpc 'Bitblocks.Release.backfill_tx_tallies(0, 10_000, apply: true)'
# Rows stamped with sats in unknown, once the sync stores what they spend (#100): dry run first, then add apply: true
bin/bitblocks rpc 'Bitblocks.Release.backfill_tx_tallies(944_540, 957_679, revisit_unknown: true)'
bin/bitblocks rpc 'Bitblocks.Release.backfill_script_analysis(0, 10_000)'
bin/bitblocks rpc 'Bitblocks.Release.backfill_tx_types(0, 10_000)'
bin/bitblocks rpc 'Bitblocks.Release.derivation_runs()'

# The same backfills as Oban jobs, one range at a time: no open connection, carries on across a deploy
bin/bitblocks rpc 'Bitblocks.Release.start_backfill("tx_steps", 0, 10_000)'
bin/bitblocks rpc 'Bitblocks.Release.start_backfill("tx_steps", 0, 10_000, apply: true)'
bin/bitblocks rpc 'Bitblocks.Release.start_tx_sizes_backfill(apply: true)'
bin/bitblocks rpc 'Bitblocks.Release.backfill_status()'
bin/bitblocks rpc 'Bitblocks.Release.backfill_status(1)'
bin/bitblocks rpc 'Bitblocks.Release.pause_backfill(1)'
bin/bitblocks rpc 'Bitblocks.Release.resume_backfill(1)'
bin/bitblocks rpc 'Bitblocks.Release.cancel_backfill(1)'

# Each tx's size_bytes and raw_in_db on older rows (docs/TX_STORAGE.md): dry run first
bin/bitblocks rpc 'Bitblocks.Release.backfill_tx_sizes()'
bin/bitblocks rpc 'Bitblocks.Release.backfill_tx_sizes(apply: true)'

# A reorg's orphaned tx rows (#34): dry run first, then add apply: true
bin/bitblocks rpc 'Bitblocks.Release.reconcile_orphaned_block("<orphan hash>")'

# Protocol rows left under an orphan reconciled before the rewinds (#73): dry run first, then add apply: true
bin/bitblocks rpc 'Bitblocks.Release.sweep_earlier_reorgs()'

# Block objects in the tx store (docs/TX_STORAGE.md): dry run first, then add apply: true
bin/bitblocks rpc 'Bitblocks.Release.store_block_objects(0, 9_999)'
bin/bitblocks rpc 'Bitblocks.Release.start_backfill("block_objects", 0, 366_000, apply: true)'

# BSV-21 transfer validation (#41): dry run first, then add apply: true
bin/bitblocks rpc 'Bitblocks.Release.revalidate_token_transfers()'

# A tip lane for one projection (#139, docs/SYNCING.md): dry run first (blocks to read, what it keeps, the sync's slots), then apply: true
bin/bitblocks rpc 'Bitblocks.Release.start_tip_lane(1, from_height: 975_000) |> IO.inspect()'
bin/bitblocks rpc 'Bitblocks.Release.start_tip_lane(1, from_height: 975_000, apply: true) |> IO.inspect()'
bin/bitblocks rpc 'Bitblocks.Release.tip_lane_status(1) |> IO.inspect()'
# Stop it; its rows stay
bin/bitblocks rpc 'Bitblocks.Release.stop_tip_lane(1) |> IO.inspect()'

# An election (#136, docs/ELECTION_DOGFOOD.md): the live count, read only, current to the block it names; projection: counts a tip lane
bin/bitblocks rpc 'Bitblocks.Release.election_count("<txid>.0") |> IO.inspect(limit: :infinity)'
bin/bitblocks rpc 'Bitblocks.Release.election_count("<txid>.0", projection: 1) |> IO.inspect(limit: :infinity)'
# Its archive once closes_at_height is 6 deep (refused before, naming the blocks left): dry run first, then apply: true writes the files
bin/bitblocks rpc 'Bitblocks.Release.build_election_archive("<txid>.0", "/tmp/pba-2026") |> IO.inspect()'
bin/bitblocks rpc 'Bitblocks.Release.build_election_archive("<txid>.0", "/tmp/pba-2026", apply: true) |> IO.inspect()'

# Bitcom registry snapshot (#21): writes a new version if the registry changed; a daily cron does the same
bin/bitblocks rpc 'Bitblocks.Release.bitcom_snapshot()'

# Historical Bitcom commands from WhatsOnChain address history (#24): dry run first (docs/BITCOM.md)
bin/bitblocks rpc 'Bitblocks.Release.discover_bitcom("<address>") |> IO.inspect()'
bin/bitblocks rpc 'Bitblocks.Release.discover_bitcom("<address>", apply: true)'

# The shapes behind `custom`, ranked (#51): reads raw bytes in the range, stores nothing
bin/bitblocks rpc 'Bitblocks.Release.type_candidates(0, 100_000) |> IO.inspect(limit: :infinity)'

# Name one (#51), in a source tree, for a pull request: drafts the type and its real vector; dry run first
mix tx_types.propose <id> --txid <example txid> --template-hash <hash> --title "…"
mix tx_types.propose <id> --txid <example txid> --template-hash <hash> --title "…" --apply

# Who holds each token output (#69, docs/BSV20_TOKENS.md): dry run first, then add apply: true
bin/bitblocks rpc 'Bitblocks.Release.backfill_token_recipients(0, 980_000)'
bin/bitblocks rpc 'Bitblocks.Release.start_backfill("token_recipients", 0, 980_000)'

# BAP records on stored rows (docs/BAP.md): dry run first, then add apply: true
bin/bitblocks rpc 'Bitblocks.Release.backfill_bap(600_000, 650_000)'
bin/bitblocks rpc 'Bitblocks.Release.import_bap(["<txid>"]) |> IO.inspect()'

# Script time locks into timelocks (#76): inserts only, never touches transactions; dry run first, then add apply: true
bin/bitblocks rpc 'Bitblocks.Release.backfill_timelocks(0, 980_000)'
bin/bitblocks rpc 'Bitblocks.Release.start_backfill("timelocks", 0, 980_000, apply: true)'

# The C:// index of B:// and BCat files into c_files (#147, #155): the B:// partial index, then a block walk for BCat heads,
# each assembled from verified chunks; writes only rows that change; dry run first (assembles nothing), then add apply: true
bin/bitblocks rpc 'Bitblocks.Release.backfill_c_files(0, 400_000)'
# Rows by kind, how far the index reaches, and the BCat heads not indexed, by reason (read-only)
bin/bitblocks rpc 'Bitblocks.Release.c_files_status()'

# Chain-scrubber tiles (#48): full build once, then the cron keeps them current
bin/bitblocks rpc 'Bitblocks.Release.build_chain_tiles()'
bin/bitblocks rpc 'Bitblocks.Release.chain_tiles_status()'

# Flow tiles for the /tx-graph far view (#67): once, then the cron follows complete_through
bin/bitblocks rpc 'Bitblocks.Release.build_flow_tiles()'
bin/bitblocks rpc 'Bitblocks.Release.flow_tiles_status()'

# The tx store (CDN) counted against the chain: declared, stored, in the store, sampled (read-only)
bin/bitblocks rpc 'Bitblocks.Release.tx_store_reconcile(0, 9_999)'

# x402 crawler payments (docs/STRIPE.md): status (names keys, never values), and settled payments not yet in Stripe (a 10-minute cron does the same)
bin/bitblocks rpc 'Bitblocks.Release.x402_status()'
# BSV 402 (docs/BSV_402.md): on or off and what's missing (names BSV402_* variables, never values), our public identity key,
# payments by status (accepted, confirmed, settled 6 deep, dropped, conflicted; BsvPaymentWorker each minute), the oldest open one, sender keys denied
bin/bitblocks rpc 'Bitblocks.Release.bsv402_status()'
# Paid downloads' Checkout (docs/STRIPE.md): mode, which variables are set (never values), purchases by status
bin/bitblocks rpc 'Bitblocks.Release.downloads_checkout_status()'
# Monthly plans (docs/STRIPE.md#monthly-plans): plans configured, keys set (never values), events delivered, subscriptions by status
bin/bitblocks rpc 'Bitblocks.Release.plans_status()'
bin/bitblocks rpc 'Bitblocks.Release.x402_reconcile()'
# Before X402_FACILITATOR=cdp (Base mainnet): one live /verify to CDP with a throwaway authorization, to confirm it accepts our JWT; dry run first
bin/bitblocks rpc 'Bitblocks.Release.x402_cdp_verify_check()'
bin/bitblocks rpc 'Bitblocks.Release.x402_cdp_verify_check(apply: true)'
# The deposit address, once, by hand: dry run first; apply prints only the address, which goes in X402_PAY_TO, not the repo
bin/bitblocks rpc 'Bitblocks.Release.x402_create_deposit_address(network: "base")'
bin/bitblocks rpc 'Bitblocks.Release.x402_create_deposit_address(network: "base", apply: true)'

# API keys: list with scopes (never the key), then grant one by id; unbudgeted takes a key out of the rate budget, still metered
bin/bitblocks rpc 'Bitblocks.Release.list_api_keys() |> IO.inspect()'
bin/bitblocks rpc 'Bitblocks.Release.grant_api_key_scope(<key id>, "unbudgeted")'

# Measured usage, nobody charged (#61, docs/USAGE_METERING.md): by endpoint class and caller, over the last N hours (default 24)
bin/bitblocks rpc 'Bitblocks.Release.usage_report()'
bin/bitblocks rpc 'Bitblocks.Release.usage_report(hours: 720, limit: 50)'
```

`/syncing` shows the loop live; admins also get the worker-slot control and the load on our node there.

### API

The API takes a key or a signed-in session, apart from the open routes under Access above; anything else is a 401.
Logged-out callers get `RATE_LIMIT_PER_MINUTE` (default 30) requests per minute per IP, for pages and the open routes.
All of them together, whatever their IP or user agent, share `RATE_LIMIT_ANONYMOUS_SITE_PER_MINUTE` (default 300, about four times the normal human peak; 0 turns it off), checked after the IP's or crawler family's own budget; past it, the 402 below, x402 offer included, and the per-IP 429 stays the guard against one address.
Signed-in users and key holders are never counted against it.
These limits count per node until the Erlang cluster is connected (`this_node.rate_limit_scope` on `/api/v1/status`).
Logged-in users get `RATE_LIMIT_SIGNED_IN_PER_MINUTE` (600) per user, and admins `RATE_LIMIT_ADMIN_PER_MINUTE` (3,000) per user.
This covers HTTP requests, not events over an open LiveView socket.
An AI company without a key gets `RATE_LIMIT_AI_CRAWLER_PER_MINUTE` (10) per family, shared by all its IPs and by its crawlers and user-triggered fetchers (`ChatGPT-User`, `Claude-User`, `Perplexity-User`, `meta-externalfetcher`) together; a person's one question through an assistant is covered by the shared anonymous budget and the free key, and `RATE_LIMIT_AI_FETCHER_PER_MINUTE` is deprecated (read only when the crawler variable is unset); over it, a 402 with `Retry-After` and a body (JSON under `/api/`, text elsewhere) naming the key header and `/pricing#crawlers`; refusals are logged at info, counted by telemetry `[:bitblocks, :ai_crawler, :throttled]`, and shown per family in `Release.status()`.
Over a shared budget, the doorway pages under Access still answer; the 402 is JSON under `/api/` (its old shape plus `ways_in`), a short page for a browser, plain text otherwise.
With x402 on (`X402_ENABLED` and `X402_PAY_TO`, `Bitblocks.Payments.X402`, docs/STRIPE.md "Turning x402 on"), the 402 also carries a `PAYMENT-REQUIRED` offer for a route the caller could read for free, a retry with `PAYMENT-SIGNATURE` is settled, claimed once in `x402_payments`, recorded in Stripe and served with `PAYMENT-RESPONSE`, a refused payment gets the 402 again and an unavailable facilitator a 503; paid attempts have two caps of their own, per IP (`X402_PAID_PER_IP_PER_MINUTE`) and site-wide (`X402_PAID_SITE_PER_MINUTE`; `X402_PAID_PER_FAMILY_PER_MINUTE` is deprecated, read only when that is unset). `Release.x402_status()` says what's missing.
On Base mainnet the facilitator is CDP's (`X402_FACILITATOR=cdp`, x402_ex v0.1.3's per-request JWT), used only with `CDP_API_KEY_ID` and `CDP_API_KEY_SECRET` both set and only on `eip155:8453`, else x402 stays off and the status names what's missing; each value is read per call, never held in config or logged; CDP's claim forms are unconfirmed until `Release.x402_cdp_verify_check(apply: true)` is accepted.
With BSV 402 on (`BSV402_ENABLED`, `BSV402_IDENTITY_KEY` and `BSV402_PRICE_SATS`, all three, `Bitblocks.Payments.Bsv402`, docs/BSV_402.md), the same 402 also carries BRC-121's `x-bsv-sats` and `x-bsv-server` for a route the caller could read for free, beside the x402 offer; a retry with `x-bsv-beef`, `x-bsv-sender`, `x-bsv-nonce`, `x-bsv-time` and `x-bsv-vout` is checked (a BRC-29 output to our key, at least the price, `x-bsv-time` within 30 s, Atomic BEEF proven against our headers), claimed once in `bsv_payments` (unique txid), sent to our node (`sendrawtransaction`; already known counts) and served with `x-bsv-payment-satoshis-paid` and `x-bsv-txid`, metered as caller `bsv:<sender key>`; the same payment for the same request is served again, not charged twice; a refusal is the 402 again with `x-bsv-refused: <reason>`, a BEEF over 12,000 bytes a 413, our node or database unavailable a 503; paid attempts share x402's two caps. Enabled but missing the key or the price, it stays off; `Release.bsv402_status()` says what's missing.
Keyed callers send `Authorization: Bearer bbk_…` (or `x-api-key`) and get their key's own budget; past it, a 429, or with BSV 402 on and a route under `/api/v1` the key opens, the same 402 with BRC-121's terms (body `error: "api_key_rate_limited"`, `budget: "api_key"`; x402's offer too when on), and a retry with the same key and the five `x-bsv-*` headers is checked the same way and served outside the key's budget, metered under the key, its `bsv_payments` row's caller `key:<id>`; it still meets the paid caps (BSV 402 slice B, qart's server, docs/BSV_402.md); create one with `bin/bitblocks rpc 'Bitblocks.Release.create_api_key("qart", 1200)'` (printed once), or register one made elsewhere from its sha256 with `Release.create_api_key_from_hash/3`, so the key never appears in command output. An unknown or revoked key is a 401.
A signed-in user can take one trial key from `/start`, 60 requests a minute and no scopes (`ApiKeys.issue_trial/1`, `replace_trial/1`, #59).
A monthly plan (#112, `Bitblocks.Billing`, docs/STRIPE.md#monthly-plans) raises every key the user owns, and any they make later, to the plan's `requests_per_minute` without changing the key; only Stripe's signed webhooks move it, through the one dedupe (`Bitblocks.Payments.StripeEvents`), and it returns to the trial's 60 when Stripe ends the subscription or gives up on payment (past due keeps it).
Plans are `BILLING_PLANS` in the secret, never in the repo; unset, `/pricing` shows no plans.
A wallet or agent can take one with no account by signing a challenge (#121): `GET /api/v1/keys/challenge`, then `POST /api/v1/keys` with `challenge`, `signature` (Bitcoin Signed Message, base64) and, best, `address`; the key is bound to the signing address, one active key each (signing again replaces it), the trial budget, no scopes; redeeming is limited per IP and site-wide (`ApiKeys.issue_signed/4`, `BitblocksWeb.Api.KeyController`).
The message's last line is `Expires: <ISO 8601>`, rebuilt from the challenge token, which still enforces the expiry; both routes work from a browser on any site (CORS under Access above).
A key can hold scopes, none by default: `ops_read` opens `/api/v1/ops/*`, given with `scopes: ["ops_read"]` on either create function or `Release.grant_api_key_scope/2`. A key without it gets a 403.
`unbudgeted`, granted the same way, takes a key out of the rate budget (qart's own key): never counted, never a 429 or a 402, no `x-ratelimit-*` headers, still metered under the key; revoked, it is a 401 like any other.
`Release.list_api_keys/0` lists keys with their scopes (never the key), which is how to find a key's id by its name.

```
GET /api/v1/blocks              — paginated block list
GET /api/v1/blocks/latest       — most recent block
GET /api/v1/blocks/:id          — block by height or hash
GET /api/v1/txs                 — transactions newest confirmation first, keyset cursor `<height>:<txid>` (?protocol=Twetch, ?type=<type id>, ?block_hash=, ?txid=<hex prefix>); meta.complete is false while any block in range is not completed; with ?type, meta.typed_through_height says how far types are current; an unknown type is a 400
GET /api/v1/txs/:txid           — single transaction by txid; confirmed (true | false) and confirmation: confirmed | unverified | orphaned (`Chain.confirmations/1`), also on the list
GET /api/v1/txs/:txid/proof     — merkle proof for a transaction
GET /api/v1/txs/:txid/beef      — BRC-62 BEEF as hex: the tx with its own BUMP, its parents first (up to 25; parents_missing, complete); same errors as /proof
GET /api/v1/txs/:txid/beef      — BEEF (BRC-62) as hex, the tx last with its own BUMP, its parents ahead of it; ?format=atomic for Atomic BEEF (BRC-95), the tx and its BUMP alone; at most 16 MB, else a 413 naming /raw and /proof
POST /api/v1/beef/verify        — checks a BEEF V1, V2 or Atomic BEEF from anyone against our headers (octet-stream, or {"beef": "<hex>"}; 4 MB): each tx proven | anchored | unknown | failed, at what height and root, with reasons. The claim is inclusion in a block; no script runs, and an unknown height is unknown (docs/MERKLE_PROOFS.md); data.statement offers the BRC-237 payment evidence statement it supports (made | refused | unavailable; canonical bytes and sha256), distance only; a made one carries signature, BRC-77 over the canonical bytes by our identity key, for anyone or for ?verifier= / "verifier" (an identity key), null while STATEMENT_SIGNING_KEY is unset (`Interop.StatementSignature`, docs/INTEROP_KIT.md)
GET /api/v1/keys/challenge      — open: a message to sign (ending `Expires: <ISO 8601>`) and a challenge token, good five minutes, plus expires_at (#121)
POST /api/v1/keys               — open: {challenge, signature, address?} → 201 with a key bound to the signer, shown once; 401 bad, expired or wrong signer, 409 challenge used, 429 past the limit
GET /api/v1/headers/:height     — open: one header: raw 80 bytes as hex, hash, height, merkleroot, verified, canonical; rely on it only when both are true
GET /api/v1/headers             — open: ?from=&limit= up to 2,000 headers by the height index; meta.tip_height says what they cover, meta.missing what we lack below it
GET /interop/vectors/v1.json    — open test vectors for BEEF and BUMP, each with its expected outcome (docs/INTEROP_KIT.md); licence at /interop/vectors/LICENSE.txt
GET /interop/bsv402/v0.json     — open test vectors for a server taking BRC-121 payments: test keys, made-up headers, each payment's headers, what is already claimed, the stubbed node's answer and the expected status, outcome and reason (docs/BSV_402.md, section 6); `keyed` holds the same through the plug for a caller with an API key past its budget: the 402 with terms, the paid retry, a replay, a bad key's 401
GET /interop/elections/count/v0.json — open test vectors for the election counting rule (`Bitblocks.Elections.Count`, a pure function), a draft until the first election record is published: input (election and roll by outpoint, number_elected, votes_allowed), each ballot counted or the rule it failed (rule_order), tally, winners, and a vector for every refusal; ties for the last seats by lot from the closing block's hash in display order (docs/ELECTION_DOGFOOD.md)
GET /api/v1/elections/:outpoint — open: the live count (`Elections.gather/2` then `Elections.count/1`, the same as `/elections/:outpoint`): data.election, name, number_elected, votes_allowed, opens_at_height, closes_at_height, candidates (id, name, votes, elected), ballots (txid, signer, counted, status counted or the rule, replaced_by), counted, not_counted, final, current_to (height, hash), undecided; meta.complete_through, covered_through, app. 400 invalid outpoint, 404 not found, 422 a record we cannot count, each `{error: message}` (https://github.com/afomi/bitblocks/issues/136, https://github.com/afomi/bitblocks/issues/137)
GET /api/v1/elections/:outpoint/ballots/:query — open: one member's answer from the same count, `:query` a ballot's txid or a P2PKH address (`ElectionCount.lookup/2`): kind txid gives ballot; kind address gives on_roll, counting (the txid that counts, or null), headline, reason and ballots in chain order; each ballot has txid, status (counted, a rule, or not_indexed | not_in_block | not_a_ballot for a txid the count doesn't hold), counted, headline, reason, signer, choices, height, position, block_hash, replaced_by and proof (the merkle proof that climbs to our header's root, null outside a block we hold); data also has election, roll_txid, opens_at_height, closes_at_height, current_to and final; no WhatsOnChain. 400 a query that is neither, else the count's errors (https://github.com/afomi/bitblocks/issues/137)
GET /api/v1/txs/:txid/bob       — the tx as BOB (unwriter's tapes and cells, as BPU splits them: OP_RETURN closes a tape, a `|` stands alone), read from its bytes or WhatsOnChain's; blk once we store its chained block (`Bitblocks.Bob`)
GET /api/v1/txs/:txid/raw       — the tx's exact bytes (octet-stream), or ?format=hex for lowercase hex, verified against the txid, immutable; the CDN origin (docs/TX_STORAGE.md)
GET /content/:outpoint          — inscription body parsed from the raw tx on the fly (1Sat convention; immutable, nosniff, sandbox CSP)
GET /content/bcat/:txid         — a BCat file, its chunks joined in order, each checked against the txid its head names; ?download=1; a short file is an error naming missing_chunks (up to 256 chunks, 32 MB)
GET /api/v1/status/derivations  — each pipeline step's version, stage and derivation versions, latest backfill runs
GET /api/v1/ops/sync            — ops_read key: leader, worker slots, each block's stage and retries, failed blocks with reasons (docs/OPS_API_AND_MCP.md)
GET /api/v1/ops/blocks/:height  — ops_read key: one block's story: header, num_tx against stored_txs, last fetch, errors, reorgs
GET /api/v1/ops/node            — ops_read key: node height and headers, RPC and REST latency, our load
GET /api/v1/ops/errors          — ops_read key: recent error log lines, secrets and addresses removed (?limit=)
POST /api/v1/ops/mcp            — ops_read key: the same four tools over MCP (Streamable HTTP, JSON)
GET /api/v1/price/bsv           — cached BSV spot price (USD) from CoinGecko
GET /api/v1/usage               — your own key's (or session's) measured usage over ?hours= (1–720, default 24): totals and each endpoint class (read, raw_export, stream, proof, ops, page) with per-request means; measured, not billed (docs/USAGE_METERING.md)
GET /api/v1/support             — sponsorship numbers for the off-site page: monthly costs, target, BSV received from our own data: the index through complete_through, then our own read of newer blocks for the donation address (Support.Scan, from scan_from_height); received_through_height, received_pending_from_height, received_note, received_sources (index, scan); received_sats_30d nil with received_30d_reason until our data reaches the last 30 days (CORS *)
GET /api/v1/stream/blocks       — SSE stream: `block_updated` (height, hash, sync_state; each new header and state change) and `reorg` (fork_point, fork_height, orphans)
GET /api/v1/metanet/:txid       — Metanet node with parent, children, MURL path
GET /api/v1/metanet/:txid/children — children of a Metanet node
GET /api/v1/metanet/roots       — Metanet root nodes (orphans)
GET /api/v1/protocols           — registered protocols
GET /api/v1/protocols/:addr/feed — parsed protocol feed (e.g. Twetch posts), same order, cursor and meta as /api/v1/txs; an item that does not parse has parse_error
GET /api/v1/order-book/listings — open listings, none whose token outpoint is in spend_index; status active only when known unspent, else unknown (Chain.Utxos rule); signature_checked: false; meta.indexed_through_height, meta.tip_height (filters: token_id, seller, min_price, max_price)
GET /api/v1/order-book/listings/:txid — single listing detail (status spent when a stored tx spends its token outpoint)
GET /api/v1/order-book/tokens/:token_id — listings for a token
GET /api/v1/order-book/sellers/:address — listings by seller
GET /api/v1/order-book/stats    — order book aggregate statistics
GET /api/v1/stream/order-book   — SSE stream of order book events
GET /api/v1/tokens              — indexed BSV-20/BSV-21 tokens (filters: standard, sym)
GET /api/v1/tokens/:id          — token by token_id (<txid>_<vout>) or ticker; recipient, recipient_status (known | unknown), lock (p2pkh | cosign | other), cosigner; a cosign lock's recipient is its owner
GET /api/v1/tokens/:id/holders  — holder balances for a token: the mint and validated transfers only (#41), with transfer counts by status
GET /api/v1/tokens/:id/transfers — transfer history for a token
GET /api/v1/tokens/stats        — token aggregate statistics
GET /api/v1/stream/tokens       — SSE stream of new tokens / transfers
GET /api/v1/addresses/:address/balance — status exact | partial | unknown, indexed_through_height, tip_height; confirmed only when exact, else unknown (sats with no settled spent-ness). Rule: Bitblocks.Chain.Utxos
GET /api/v1/addresses/:address/history — every confirmed tx touching it, newest first (?limit= 50, max 200; ?cursor=<height>:<txid>): txid, height, net_sats (nil with net_sats_reason when an input's value is unknown), source local | whatsonchain; meta status (Chain.Utxos rule), indexed_through_height, tip_height, next_cursor, sources. Our index through complete_through, WhatsOnChain above it (Woc.AddressHistory: bounded, 5-minute cache, unavailable with a reason past its bound)
GET /api/v1/addresses/:address/utxos — data: known-unspent outputs only (empty unless exact); unknown: outputs whose spent-ness isn't settled; meta.status, meta.indexed_through_height
GET /api/v1/utxo/:txid/:vout/owner — address, spent (true | false | null), status, source: local | whatsonchain (local first; WoC only when local is unknown or the tx isn't stored)
GET /api/v1/woc/address/:address/balance|unspent — WoC shapes, served only when exact; otherwise a 503 with status and indexed_through_height
GET /api/v1/addresses/:address/tokens — unspent BSV-20/21 outputs held by an address (?standard=bsv-21, ?token_id=)
GET /api/v1/types               — transaction types, each with its page URL and counts (txs, first_seen_height, first_seen_txid, first_seen_time, per_10000_blocks); top-level counts names the range they cover (CORS *)
GET|POST|PATCH|DELETE /api/v1/annotations[/:id] — admin only: chain annotations (?from=&to=, ?kind=); writes must be application/json
GET /api/v1/types/:id           — one type with its latest examples from the index (status ok | coming | unavailable)
GET /api/v1/types/export        — the research export (#51): txs per type per 10,000-block bucket and each type's first seen, over the range verified complete and typed, with the release, types.json sha256, versions, latest runs and rows_sha256 (the CSV body's); /api/v1/types/export.csv for the rows
GET /api/v1/bitcom              — Bitcom registry export, every namespace with re-verifiable txids (also at /bitcom.json)
GET /api/v1/bitcom/:address     — one Bitcom namespace: tier, proof, files, routes
GET /api/v1/bitcom/snapshots    — versioned registry snapshots, newest first, each with its sha256 (CORS *)
GET /api/v1/bitcom/snapshots/:version — one snapshot's exact bytes (or latest); sha256sum of the body matches the listed hash
GET /api/v1/bit/:address/*path  — resolves bit://<address>/<path> to providers' endpoints; returned, never fetched
GET /b/:txid                    — a B:// file parsed from its tx on the fly (immutable, nosniff, sandbox CSP)
GET /c/:sha256                  — public: a B:// or BCat file by its C:// address (sha256 of its bytes; for BCat, of the whole file), from the c_files index (#147, #155), hashed again before it is served (a BCat file assembled again, never redirected or streamed unchecked; same headers as /b); a hash not indexed is a 404 with indexed_through_height (null until the backfill covers block 0), complete_through and bcat_unassembled
GET /api/v1/c/:sha256           — every stored copy of that file, oldest first: kind (b | bcat), txid, vout, block_height, media_type, size, filename, chunks, b_url or bcat_url; file_url; 404 not_indexed with the same meta
GET /api/v1/files              — find a file in the C:// index (#175), `c_files` only: ?q= (part of a filename, or a 64-hex address), ?type= image | text | json | html | other, ?cursor=; data as /api/v1/c/:sha256 shows a location plus c_url and file_url, newest block first, 25 a page; meta: next_cursor, indexed_through_height, earliest_indexed_height, complete_through, bcat_unassembled, source; a bad type or cursor is a 400, a timeout a 503
GET /api/v1/projections/:id     — managed projection (#29): tenant, source (transactions | bitcom_commands), filter, definition hash, hydrate_url (/txs or /commands); a filter names at least one indexed column (output_addresses, protocols, output_template_hashes), and output_script_hashes and aip_signers only narrow it, refused alone at creation (docs/INDEXES.md)
GET /api/v1/projections/:id/txs — hydrate: matching confirmed txs on the stored chain, oldest first, frozen at a snapshot (?cursor=, ?limit=); meta.complete is true while a page lies within meta.stable_through_height; when it turns false, hold the cursor and come back
GET /api/v1/projections/:id/commands — hydrate for a bitcom_commands projection (#29 Tenant 3): the Bitcom command log, valid and invalid, each command with txid, output_index, block_height, block_hash, actor, namespace, command, args, valid and reason, ordered by (block_height, txid, output_index), with the same cursor, snapshot and meta; served only while its tx stands under the stored block at that height; /txs and /commands answer a 400 naming each other for the wrong source
GET /api/v1/projections/:id/status — index_state ready | backfilling (ready: the stable prefix reaches our tip and the node's), stable_through_height, tip_height, node_tip_height, lag_blocks; with a tip lane (#139), the blocks it read count as indexed, plus tip_lane_through_height and tip_lane (state, behind_blocks, waiting_on)
GET /api/v1/projections/:id/follow — SSE follow (#29 step 6): from ?after_height= (hydrate's snapshot_height), else Last-Event-ID, else our tip; catches up, then each completed block: `tx` (hydrate's shape), `checkpoint` (id = resume_height, the last height with every block above the position completed), `reorg` (rewind_height); a bitcom_commands projection sends `command` (/commands' shape) for `tx`; at least once, dedupe on {txid, block_hash}, or {txid, output_index, block_hash} for commands; over 1,000 blocks or matches behind is a 409: hydrate first
GET /api/v1/collections/:id       — collection summary + verification (:id = a known slug: grand-tardinians, rexxies, pixmoji, glossy-spheres, planetary-skies, astro-apes, oni-society, fox-syndicate; or a 1Sat collection origin outpoint)
GET /api/v1/collections/:id/items — items in mint order: origin, name, traits, current_outpoint, owner, trace_state: current | ended | partial | unknown | untraced (current and ended are settled; ended is final: the trail truly ends, e.g. a Run jig spent outside Run), trace_error + trace_checked_at for a failed last attempt that kept the last known state (?cursor=, ?limit=); spends from our spend index only, WhatsOnChain for raw txs checked against their txid, so an item that may have moved above meta.indexed_through_height (with meta.tip_height) is partial or untraced with a reason naming that block (docs/WOC_USE.md, #95)
POST /api/v1/collections/:id/items/lookup — {"outpoints": [...]} up to 200, answered in order from the index (no re-trace)
GET /api/v1/collections/:id/items/:outpoint — one item by origin or current outpoint; member (true | false | "unknown"; false only after a finished chain walk with every trace settled: current or ended), spent (null unless settled; always true when ended), ownership, owner (?refresh=1 re-traces)
GET /api/v1/outpoints/:txid/:vout — is this outpoint an ordinal/token? answer: yes | no | unknown (spend only on "no")
GET /api/v1/bap/:bap_id         — BAP identity (docs/BAP.md): first_record, rotations, current_address, current_profile, rejected, as_of
GET /api/v1/bap/:bap_id/attestations — what the identity attested, each marked revoked or not
GET /api/v1/bap?address=        — the identities an address signs for
GET /api/v1/downloads/quote     — the free bulk download quote (#111): ?from=&to=&data=raw&format=bin → files, bytes, gib, bytes_exact, sizes_missing (and their lowest heights), not_in_store, complete_through, billable_gib, price_usd_per_gib and price_usd (strings; price "quoted", or null with price "on_request" and price_reason no_price_set | sizes_missing), contact; meta.pricing states the arithmetic, meta.file and meta.check what a file is and how to check it; a range above complete_through is a 422 naming it; tx_json and data_pack are a 422 "coming"
GET /api/v1/downloads/sizes     — the size of each 50,000-block band to complete_through (from, to, blocks, bytes, bytes_exact, sizes_missing, billable_gib, price_usd), cached 10 minutes; meta: complete_through, price_usd_per_gib, pricing, presets (the named ranges, each cut at complete_through)
GET /api/v1/hodlocker/posts/:txid — what the indexed time locks back a HodLocker post with (#76): satoshis, locked_satoshis (still locked at meta.tip_height), locks, txs, likes, first and last unlock height; read from `timelocks`, so a range not yet backfilled is missing, and meta.indexed_through_height says how far the backfill reaches (null until it covers block 0 on)
GET /api/v1/script/:scripthash/history — a 400: script hash lookups aren't indexed (docs/INDEXES.md); the body has error, scripthash and address_endpoints (/api/v1/addresses/:address/history and /utxos, for a P2PKH or P2PK script); a malformed scripthash is the usual "Invalid scripthash" 400
GET /api/v1/script/:scripthash/unspent — a 400, the same
POST /api/v1/script/decode      — decode script hex into a descriptor (type, fields, asm, matched template)
GET /api/v1/script/templates    — registered script templates
POST /api/v1/script/templates   — register a script template
GET /api/v1/script/templates/:template_hash — template detail
GET /api/v1/script/templates/:template_hash/history — txs matching a template
```

## Database Schema Notes

- Indexes on `transactions` (authoritative: `docs/INDEXES.md`): the `input_txids`, `output_script_hashes` and `aip_signers` GIN indexes have no reader and are ready to drop, by hand on prod; the columns are still written.

- Blocks table has indexes on height and tx arrays (see migration 20241217061442)
- Transaction inputs/outputs stored as string arrays (not fully parsed)
- Block size fields use bigint to handle large blocks
- Blocks link via `prevblockhash` and `nextblockhash` fields
