# Syncing

How Bitblocks syncs the chain.
This is the authoritative description; where it and the code disagree, the code wins and this file gets fixed.

Related: `docs/LARGE_BLOCKS.md` (mega-block handling), `docs/NODE_OPERATIONS.md` (the node, including `rest=1`).

## The promise

Bitblocks is accurate as of the last-known block, and it says which block that is.
`Bitblocks.Sync.complete_through/0` is the highest height H such that every block from genesis through H is `completed`.
`completed` means the block's txid list rebuilt the header's merkleroot, every one of its transactions is stored under its own hash, and its first tx is flagged as its coinbase.
A missing header counts as incomplete.
/syncing, /sync, /status and `Release.sync_status()` all say "Complete through block X of N known", where N is our highest stored header.

`complete_through` is computed, never stored.
The underlying completion records are durable: restarting the app recomputes the position from them without fetching completed blocks again.
This avoids a separate saved cursor getting ahead of the actual data after a repair or reorg.
The lowest incomplete block comes from one lateral probe per state on `blocks_sync_state_height_index`.
A header gap below it is found by an index-only count of heights, and only searched for when the count is short.

## The loop

1. **Headers stay current.**
   The coordinator runs header sync every minute: new headers up to the node's tip, a reorg resolved when one is found (fork point, orphans deleted, `ReconcileOrphanWorker` queued), the node's best hash compared with ours when it isn't ahead, and the lowest header gap below our tip filled, 10,000 headers a run.
   The node's new blocks arrive as `header_only` rows, which are incomplete.
2. **Work goes upward from `complete_through + 1`.**
   The coordinator gives each free worker slot the lowest incomplete block that has no live job.
   Nothing is skipped and nothing is worked out of order: a block that keeps failing keeps its slot and stays first in line.
   With more than one slot, higher blocks can finish first; `complete_through` only moves when the lowest incomplete block completes.
   Dispatch is confined to a window starting at that checkpoint: worker slots × maximum blocks per run.
   A missing header ends the window, and a stalled block prevents another slot from running arbitrarily far ahead.
3. **One owner per block, sequential within it.**
   Each block belongs to one `FetchTransactionsWorker` job on the `:sync_blocks` queue, unique on the block hash across queued, running and backing-off states, so two processes never hold the same block.
   The job walks the block's transactions in chunks of 100, in order, one request in flight.
   **Small blocks go in runs.**
   When the next blocks for a slot each have at most `:sync_run_small_txs` (1,000) txs, one job takes up to `:sync_run_max_blocks` (50) of them, at most `:sync_run_max_txs` (20,000) txs in all, and walks them in height order within one bounded run.
   Dispatch holds every block of a run, so none goes to another slot; `/syncing` and `/blocks` show the run at the block it is on now.
   A larger block, or one with no known tx count, is a job of its own.
   Why: a small block's own work takes about 8 ms, but the hand-off between jobs (completion broadcast, the coordinator's next tick, dispatch, Oban pick-up) took about a second locally and about 9 s per slot on prod.
   Over the same 200 one-tx blocks from local `.bin` files, one slot went from 201 s to 5.3 s.
   On prod, the first limit (100 txs) roughly tripled the rate, 13.3 to 38.4 blocks/min near height 157,000, where 1 block in 10 has more than 100 txs and ended a run; the limit is now 1,000.
4. **One request per block.**
   A block up to 32 MB is fetched once as raw bytes (`Chain.RawBlock`): the node's REST interface first (`/rest/block/<hash>.bin`, needs `rest=1`), `getblock(hash, 0)` when REST answers anything but 200.
   The txs are split out locally; each txid is the double SHA-256 of its own bytes, and the ordered txids must rebuild the header's merkleroot.
   No `getrawtransaction` is sent for these blocks.
   SV's `getblockheader` reports no size, so until a raw fetch records `size` the gate is `num_tx` at most 20,000; REST refuses a body over the cap either way.
   **Larger blocks stream (#66).**
   A block over the cap, by its stored `size`, by `num_tx` over 20,000, or because REST refused it as too large, is read from REST as a stream (`Chain.BlockStream`), tx by tx, in memory near one tx plus one chunk.
   Its txs go through the same `TxIngest.store_chunk/2` pipeline as they arrive, in chunks of 100 txs or 8 MB, whichever comes first.
   The read runs in its own process and hands each chunk to the job process, which stores it and acks (#86), so the socket keeps being read while a chunk is written and a slow chunk can't stall the read past the node's HTTP timeout.
   The reader waits while 16 chunks (`:sync_stream_buffer_chunks`) or 64 MB (`:sync_stream_buffer_bytes`) are sent and not yet stored, always letting one through, so memory stays bounded.
   A reader failure fails the block; a writer failure, the run's deadline or the job ending stops the reader.
   The header must hash to the block's hash and the tx count must match `num_tx` before any tx is stored; the txids of the whole block must rebuild the merkleroot before it can complete.
   A block over `:block_stream_max_block_bytes` (4 GiB; `BLOCK_STREAM_MAX_BLOCK_BYTES`) or a tx over `:block_stream_max_tx_bytes` (256 MB) fails the block loudly and is never skipped; raise the setting to read it.
   A stream that fails a check, or is cut off after its first bytes, fails the block and is tried again with the usual backoff.
   A stream that never starts (no REST, a 404, no connection) hands the block to the txid list (`TxidSource`, merkleroot-checked) and per-chunk bodies (`TxSources`), as do blocks the node can't serve at all (pruned, unreachable).
   `config :bitblocks, :sync_block_stream, false` turns streaming off, and `:raw_block_source` `:rpc` or `:off` does too, since both mean no REST.
5. **Bounded runs.**
   A run stops after `:tx_fetch_run_ms` (30 s, inside Oban's 60 s shutdown grace), saves the chunk it reached in the job's meta, and snoozes; the same job resumes there.
   A raw block is downloaded again on each resumed run, which only happens to blocks that take longer than a run to store.
   A streamed block can't resume mid-stream, so each run reads it again from its first byte.
   The job's meta keeps `stream: %{hash, offset}`, the txs earlier runs stored; txs before the offset are checked in chunks of 1,000 (one query each, which refills any that went missing), and storing resumes at the offset.
   The run stops after its first stored chunk past the deadline, saves the offset and snoozes; a resumed run goes straight to the stream.
   Only a run that reads the whole block, with its merkleroot verified and every tx confirmed stored along the way, marks it `completed`.
   Rows a run stores are written before the root is known (#86).
   Each row's txid is the hash of its own bytes, so every row is a real tx; what the root proves is that it belongs to this block.
   So when the block's bytes fail a check (merkleroot, tx count, header hash, ending short or with bytes to spare), every row under the block's hash is removed, with the spend edges, time locks and token, listing and collection rows it recorded, and the offset goes back to 0.
   The block isn't `completed`, so nothing else vouches for those rows, and the next read that verifies stores every tx again; the block stays `failed` until then.
   A read cut off by the transport keeps its rows: nothing says those bytes were wrong.
   While a stream is under way its rows read as confirmed (the block is `txs_syncing`), as on every path.
6. **Checked before it counts.**
   After the last chunk, a count of the rows under the block's own hash must reach its tx count, on the raw, per-tx and streamed paths alike; only then is the block `completed`.
   Rows count whatever path stored them (this sync, the tip lane, a collections import), but only under this block's hash: a txid stored under another block that is still stored doesn't count, and the block fails loudly rather than complete short (2026-11-28).
   A row left under an orphaned block is moved here by the diff first (#34), so it counts.
   The one exception is BIP30: 91,722 and 91,812 complete with their coinbase row under 91,880 and 91,842, which hold the same txids again.
   Each row is stored under the block being fetched, whatever `blockhash` a source's JSON names.
   The block's first tx is its coinbase by the verified order, so completion flags that row `coinbase` if it isn't (a row stored before its block is skipped as present and meets no chunk step), and the block totals that follow find their miner reward.
   That change is broadcast; a run goes on to its next block, and when the job ends the coordinator hands the slot on.
   A raw-path block's exact bytes then go to the tx store as one object, `blocks/<height>-<hash>.bin`, read back and verified, with each tx's offset on its row (`TxStore.BlockObject`; docs/TX_STORAGE.md).
   That write never decides or delays completion: a failure is logged, the block's `raw_object_stored_at` stays nil, and `Release.store_block_objects/3` writes it later.
7. **Retries replace give-ups.**
   Any failure (node unreachable, rate limit, a tx no source returns, a merkle mismatch) marks the block `failed` and snoozes the job: 1, 2, 4, 8, 16, 32 minutes, then hourly.
   `tx_sync_attempts` counts failures in a row and resets on progress.
   The seventh in a row comes more than an hour into the stall and sends one email (`Notifications.sync_stall_alert/3`); later failures don't repeat it.
   `failed` is a display state: nothing excludes a block from the loop because of it.

## Who leads

`Bitblocks.Sync.Coordinator` runs on every node and acts only while its node is Oban's leader (`Oban.Peer.leader?/0`, checked every second).
It owns the cursor, dispatch, the concurrency setting, and the state broadcast.
When leadership moves, the old leader stands down at its next tick and the new one takes over at its own.
A short database transaction lock serializes capacity checks and job insertion across instances, including every member of a small-block run.
Dispatch reads the persisted pause and concurrency inside that lock, so direct calls obey the same controls as coordinator ticks.
`Bitblocks.Workers.SyncWorker`, on the per-minute cron, only makes sure the coordinator is running.

Workers are Oban jobs rather than tasks under the coordinator: a deploy or crash leaves them in the database, and they resume from their saved offset on whichever node picks them up.

## Concurrency

Worker slots are set by an admin on /syncing, persisted in the one-row `sync_settings` table, and applied by the coordinator within seconds.
Growing adds slots; shrinking lets blocks in progress finish and doesn't refill their slots.
The setting is clamped to `Sync.concurrency_limit/0`, the smallest of:

- CPU cores (`System.schedulers_online/0`);
- the Repo `pool_size` minus `:sync_pool_reserve` (5, kept for web requests, header sync and the other queues);
- the node's RPC threads, `:sync_rpc_limit` (env `SYNC_RPC_LIMIT`, default 4, bitcoind's default `rpcthreads`).

/syncing names the binding limit, e.g. "Max 2 — CPU cores".
Without a saved choice the default is `:sync_workers`: 1 in dev and test, 2 in prod (a t3.medium has 2 vCPUs; POOL_SIZE 10 leaves 5; the RPC limit is 4).
The coordinator scales the `:sync_blocks` queue on every node to the setting; dispatch is what bounds the cluster to it.
The legacy `Chain.queue_transaction_fetch/1` entry point only nudges the coordinator; it cannot allocate a worker outside the ordered loop.

## Pausing

An admin can pause the loop on /syncing ("Pause the sync"), and resume it there.
The flag is the `paused` column of the same `sync_settings` row (`Sync.set_paused/1`, `Sync.paused?/0`), so it holds across restarts, deploys and a change of leader.
While paused the coordinator dispatches no new block jobs; header sync keeps running, and blocks already dispatched finish, including the rest of a small-block run.
/syncing says "Paused" and how many block jobs are still finishing; `/api/v1/status` reports `sync_paused` instead of `index_stalled`.

### Stop height

The sync can also stop at a planned height: `config :bitblocks, :sync_stop_at_height` (`Sync.stop_height/0`), nil in dev and test.
Prod stops at 600,000 since 2026-11-19, raised from 400,000 with the database's storage max at 2 TB ([STORAGE_PLAN.md](STORAGE_PLAN.md)); `SYNC_STOP_AT_HEIGHT` overrides it at runtime, and `SYNC_STOP_AT_HEIGHT=none` clears it.
Dispatch never queues a block above it, and header sync carries on to the tip.
Once `complete_through` reaches it, `Sync.stopped?/0` is true, `/api/v1/status` gives `index.stopped: true` and `index.stop_height` with no `index_stalled`, and the health line on /syncing and /status says the sync has stopped there as planned.
A headers stall still counts as a stall.
The per-minute cron only keeps the coordinator alive, so it never undoes a pause.

Lowering the concurrency drains the same way: dispatch fills only free slots, so live blocks finish and nothing new starts until the count is below the new setting.

## Watching it

/syncing is the one sync page, for signed-in readers; /sync redirects to it, and admins also get the operator panel there.
It shows "Complete through block X of N known", the slots in use and the limit, and a table of blocks in height order: the `complete_through` block, the blocks with live jobs, and the next five waiting.
Each row shows its stages as text and icon: header stored and checked, tx count known, txs fetched x of y, verified; plus its worker slot and retry state.
/syncing also shows, for admins, the load on our node: raw blocks fetched over the last ten minutes, blocks a minute and MB a second, and the latest fetch's size, time and source.

It costs the same for one viewer or a thousand.
The coordinator broadcasts `Sync.overview/0` at most once a second; block jobs report progress per chunk (`SyncProgress.Tracker`) and each raw fetch's bytes and time.
`Bitblocks.SyncProgress`, one per node, merges these into one snapshot in ETS that every viewer reads; the LiveViews never query.
It also reloads the overview itself every 30 s, so a node that doesn't hear the coordinator still shows current numbers.

## Operating it

There is nothing to start, retry or repair by hand after an outage: the loop reaches every incomplete block in order.

```bash
bin/bitblocks rpc 'Bitblocks.Release.sync_status()'              # complete through, last known block, target, jobs
bin/bitblocks rpc 'Bitblocks.Release.audit_completeness()'       # stored rows vs num_tx, any state
bin/bitblocks rpc 'Bitblocks.Release.reopen_short_blocks(9, 99)' # dry run; apply: true reopens short completed blocks in a range
bin/bitblocks rpc 'Bitblocks.Release.sync_headers(0, 100_000)'   # headers for a range, by hand
```

The audit counts by `block_hash`, as completion does; the BIP30 pair (91,722 and 91,812) shows one short by design.
Repair is idempotent.

## Sources: where headers, txid lists and bodies come from

Our own node (`BITCOIN_NODE_URL`) is the primary source.
It was down from 2026-07 to 2026-11, so public sources can stand in for it, and each one is checked rather than trusted.

| Data | First source | Fallback | Check |
|---|---|---|---|
| Headers and chain tip | the RPC endpoint: `BITCOIN_NODE_RPC_URL`, else `BITCOIN_NODE_URL` | none | `HeaderVerifier` (hash, PoW) and prevhash continuity |
| Whole block (up to 32 MB) | REST `/rest/block/<hash>.bin`, else `getblock(hash, 0)` | the txid-list path below | header bytes hash to the block hash; txids derived from the bytes rebuild the merkleroot; tx count equals `num_tx` |
| Streamed block (over 32 MB, up to 4 GiB) | REST `/rest/block/<hash>.bin`, read as a stream | the txid-list path below, only when the stream never starts | the same three checks, the merkleroot over the whole block at its end |
| Txid list (no REST stream) | `getblock(hash, 1)` on the RPC endpoint | WhatsOnChain `/block/hash/:hash` plus its 50,000-txid pages | rebuilt merkleroot must equal the stored header's; a fallback list with no merkleroot to check is refused |
| Tx bodies | `getrawtransaction` batches on the RPC endpoint | WhatsOnChain bulk `/txs` and `/txs/hex`, 20 per call | each body must hash to its txid (`TxIngest`) |

- **PublicNode** (`https://bsv-rpc.publicnode.com`) is free, needs no auth, and is pruned to about the last 300 blocks.
  Point `BITCOIN_NODE_RPC_URL` at it and leave `BITCOIN_NODE_RPC_USERNAME`/`PASSWORD` unset or empty; blank credentials send no `Authorization` header.
  Every request carries a JSON-RPC `id`, which PublicNode requires.
- **Pruned blocks** answer `getblock` with code -1 "Block file … not available." and `getrawtransaction` with -5.
  `BitcoinsvCli.not_available?/1` names these, and `Chain.TxSources` skips the node entirely for blocks below its reported `pruneheight`.
  They are routed to the fallback, never counted as block failures.
- **Rate limits** (HTTP 429, PublicNode's JSON-RPC -32005, WoC 429) are backoff signals.
  `BitcoinsvCli` retries a 429 with exponential backoff (5 tries from 2 s).
  If a source is still limited, the block job fails the run and backs off like any other failure.
- **WhatsOnChain** free tier is about 3 requests a second with no key.
  Set `WOC_API_KEY` (sent as the `Authorization` header) and `WOC_RPS` (default 10 with a key) for a paid plan of 10, 20 or 40 requests a second.
  `config :bitblocks, :woc_fallback, false` turns the fallback off.
- **Header pacing**: `HEADER_BATCH_SIZE` (default 500) and `HEADER_BATCH_PAUSE_MS` (default 0).
  Each batch is one `batch_getblockhash` and one `batch_getblockheader`.
  For PublicNode, start at a batch of 100 and a 500 ms pause, close to the pace the dev header load settled at.
- **Catching up after an outage**: header sync walks the gap in header batches, and the loop reaches each new block in height order.

---

## A tip lane for one projection (#139)

The contiguous sync is far behind the tip, and an election (or any filtered service) needs its txs as they confirm.
A tip lane keeps one managed projection's slice of the chain current at the tip, ahead of the sync, without indexing the whole chain (`Bitblocks.TipLane`; design in [ELECTION_DOGFOOD.md](ELECTION_DOGFOOD.md), background in https://github.com/afomi/bitblocks/issues/81).
It ships dormant: nothing runs until an operator starts a lane.

- **What it reads.**
  Each block from the lane's `from_height` up, once, from our node, by the paths the sync uses: whole up to the raw-block cap (`Chain.RawBlock`), streamed above it (`Chain.BlockStream`), with the same checks (header hash, tx count, merkleroot) before anything is kept.
  A streamed block needs REST; there is no per-tx fallback, since that would mean a `getrawtransaction` for every tx in the block.
  A block already `completed` is skipped: the sync stored all of it.
- **What it keeps.**
  Only the txs matching the projection's filter, by the same rule as its query (`column @> values`), plus the txs that spend an output of the slice (a match from `from_height` on, or earlier in the same block).
  They go through the one ingest path (`TxIngest.store_chunk/2`, the whole tx pipeline), so its storage is the size of the slice.
  A filter matching more than 200,000 stored txs from `from_height` isn't a slice, and the lane refuses to run (`:slice_too_large`).
- **What it leaves the sync.**
  It never marks a block `completed` and never moves `complete_through`.
  When the sync reaches a block the lane read, `TxIngest.existing_txids/2` finds those txs stored and skips them, as it does any stored tx.
  Their rows read `unverified` on `/api/v1/txs` until then (`Chain.confirmations/1` reads the block's state), though the lane checked the block's merkleroot.
- **Coverage is computed.**
  `TipLane.through/2` is the last height with every block from the lane's `from_height` `completed`, or read by this lane under the hash its header has now (`tip_lane_blocks`, one row per block).
  For that projection, such a block counts as indexed: `GET /api/v1/projections/:id/status` (`indexed_through_height`, `stable_through_height`, `index_state`), hydrate's `complete`, and follow's catch-up and `resume_height` include it.
  The status also carries `tip_lane_through_height` and `tip_lane` (`state`, `from_height`, `behind_blocks`, `next_height`, `waiting_on`, blocks read, txs kept).
- **Follow and webhooks.**
  Each block read is announced on `TipLane.topic/1`, and the projection's follow stream sends its txs and a checkpoint as for a completed block; a webhook projection gets its deliveries.
  When the sync later completes the block, both fire again: at least once, deduped on `{txid, block_hash}` as before.
- **Reorgs.**
  Header sync resolves the reorg and sends `reorg` to follow streams and webhooks, as it always has.
  The lane's row for that height now names the orphan's hash, so the block is no longer covered: the lane removes the rows it kept from the orphan and still under its hash (`TxIngest.remove/2`: spend edges, time locks, C:// file rows and protocol rows with them), then reads the block that replaced it.
- **Falling behind.**
  A block that can't be read (node unreachable, a check failing, REST off for a streamed block) stops the lane there, with the reason in `waiting_on`, and is tried again after 1, 2, 4 … minutes, capped at an hour.
  It is never skipped; the next run carries on from the first block not covered.
- **The RPC budget.**
  The lane is one slot's worth of `Sync.concurrency_limit/0` and never more RPC streams: while a lane runs, `Sync.dispatch/1` fills at most the limit minus one slots (never fewer than one), and the lane reads a block only while the sync's live jobs leave a slot free.
  On prod today the limit is 2, so a running lane leaves the sync one slot.
  A block the sync holds a live job for is left to the sync.
- **Where it runs.**
  `TipLaneWorker`, every minute on its own queue (`:tip_lane`, concurrency 1), unique across nodes, for up to 50 s a run, one block at a time; a streamed block is read to its end.
  Only on a writer: a reader node runs no queues and no cron (`Bitblocks.NodeRole`), and `TipLane.run/1` does nothing there.

```bash
bin/bitblocks rpc 'Bitblocks.Release.start_tip_lane(1, from_height: 975_000) |> IO.inspect()'              # dry run: blocks to read, streamed, what it keeps, the sync's slots
bin/bitblocks rpc 'Bitblocks.Release.start_tip_lane(1, from_height: 975_000, apply: true) |> IO.inspect()' # start
bin/bitblocks rpc 'Bitblocks.Release.tip_lane_status(1) |> IO.inspect()'                                   # through, behind, waiting on
bin/bitblocks rpc 'Bitblocks.Release.stop_tip_lane(1) |> IO.inspect()'                                     # stop; its rows stay
```

A whole-chain tip lane is out of scope: that is the storage plan's question ([STORAGE_PLAN.md](STORAGE_PLAN.md)).

---

## One writer, and read-only nodes (#39)

One node at a time leads the sync: `Sync.Coordinator` acts only on the Oban leader, and leadership lives in the database, so it needs no Erlang cluster.
Dispatch counts live block jobs in the database against the one concurrency setting, so block fetches are bounded across every instance.
More web instances add no `getrawtransaction` streams.

`NODE_ROLE=reader` starts a node that adds web capacity only (`Bitblocks.NodeRole`): no Oban queues, plugins or leader election, and no coordinator, so it starts no `SyncHeadersWorker`, block job or backfill.
Unset, or `writer`, is what production runs today.

`/syncing` and `/status` say whether this node is the sync writer, and `GET /api/v1/status` carries the same as `this_node` (`role`, `sync_writer`, `connected_nodes`, `rate_limit_scope`).
`RateLimiter.Replicator` shares counts over PubSub, which reaches another instance only over a connected Erlang cluster (`CLUSTER_EC2_TAG`, `Bitblocks.Cluster.EC2Tags`).
So `rate_limit_scope` is `per_node` until a peer is connected, and each instance then enforces the configured cap on its own.
The cap at the edge is #13.

## After a reorg: the orphan's transaction rows (#34)

Tip sync deletes an orphaned block's row, but its transactions keep the orphan's `block_hash`.
Two things move them:

- The tx-fetch diff (`Chain.TxIngest.existing_txids/2`) moves a stored transaction to the block being fetched when its row sits under a hash that is no longer a stored block. So a transaction mined in both blocks reports the new block's hash and height once that block's transactions are fetched.
- `ReconcileOrphanWorker`, enqueued for each deleted orphan ten minutes after the reorg, settles every remaining row: moved to the block a source names (if we store it), or removed with its spend edges when no block holds it. It marks the reorg row reconciled once no row points at the orphan, and the reorg's summary sentence follows.

Removal is a delete: no row is marked unconfirmed.
A removed transaction that is mined later is fetched again with its block.

Until a row is settled, nothing describes it as confirmed:

- `GET /api/v1/txs` and `GET /api/v1/txs/:txid` carry `confirmed` and `confirmation` (`Chain.confirmations/1`): `confirmed` while the tx's `block_hash` is the block stored at its height and that block's txid list has been checked, `unverified` for a `header_only` block, `orphaned` when no stored block has that hash at that height.
- Merkle proofs answer 409 for such a row, address and script balances count it as `unknown` (`Chain.Utxos`), and projection hydrate leaves it out.
- `Chain.record_spends/1` replaces a spend whose spender isn't in a stored block, so the real chain's spender of an outpoint takes the row as soon as its block is fetched.

Tip sync also finds the reorgs no new block reveals.
When the node isn't ahead of us, its best block hash is compared with the block we store at its height; a difference is checked against the node's live answer, then resolved.
A node on our chain but behind us is not a reorg, and a node on a shorter branch rewinds us only when its chainwork is at least ours.

The stream sends `reorg` (`fork_point`, `fork_height`, `orphans`) on `GET /api/v1/stream/blocks`, and webhook projections and projection follow streams get their `reorg` event.

A fork deeper than 10 blocks stops tip sync at that height: the reorg row stays `needs_attention`, `Reorgs.halted/0` names it, `/syncing` and `/status` say so, `GET /api/v1/status` lists `reorg_halted`, and one email goes out for the fork, however many tip runs meet it.

### Protocol rows (#52, #53)

Each protocol's rows follow their transaction, by that protocol's own rules (`Bitblocks.Reorgs.ProtocolRewind`), in the same database transaction that moves or removes it.
Both paths above do this, so a shared transaction moved by the tx fetch takes its rows with it.

- BSV-20 and BSV-21 rows (`protocol_instances` under `BSV20`): a transaction mined in both blocks keeps its rows and statuses, on the new block. A transaction no block holds loses its rows, its inputs return to their holders because balances read `spend_index`, and any tx spending its outputs is validated again, so it reads `pending` and counts for no one.
- Listings (`protocol_instances` under `OrderBook`) follow the same rule. A fill or cancel by a transaction no block holds is undone on the listing, and the listing is then settled against the spend index as it now stands, so a rival spend in the new block fills it.
- Collection items (`collection_items`): an item minted by a transaction no block holds is deleted, and the next sync finds it again if the mint is mined later. An item with a hop no block holds goes back to `untraced` at its origin, says why in `trace_reason`, and a `CollectionTraceWorker` job is queued.
- A hop mined in both blocks differs by protocol (`retrace_moved?/0`): a Run item is marked for a re-trace, because #53 redoes any trail through a replaced block, and a 1Sat item keeps its answer, because the sat's path is read from bytes that didn't change.
- Items with no hop in a replaced block keep their state.

A trail records txids, not which output an item left in, so a re-trace starts from the origin.
Until it finishes, the item reads as unsettled: no owner, `spent` null, `member` unknown for outpoints it doesn't match.

Metanet, Bitcom and BAP rows are not rewound.
Most protocol state on the chain is bespoke, so each protocol's rewind is its own piece of work, not one pass over every derived table (decided 2026-10-31).

### By hand

For a reorg from before this shipped, run the same reconcile by hand, dry run first:

```bash
bin/bitblocks rpc 'Bitblocks.Release.reconcile_orphaned_block("<orphan hash>")'
bin/bitblocks rpc 'Bitblocks.Release.reconcile_orphaned_block("<orphan hash>", apply: true)'
```

Add `orphan_count: n` to correct the reorg row's count of blocks set aside.
The output lists the protocol rows it would move, remove, reopen and mark.
These follow the transactions the run moves or removes, so an orphan whose transaction rows were settled before #52 and #53 shipped has nothing left to drive them.

For those, sweep the protocol rows still under a block hash no stored block has (#73, `Bitblocks.Reorgs.Sweep`), dry run first:

```bash
bin/bitblocks rpc 'Bitblocks.Release.sweep_earlier_reorgs()'
bin/bitblocks rpc 'Bitblocks.Release.sweep_earlier_reorgs(apply: true)'
```

Each row follows its tx in our own index: to the stored block that holds it now, or out when no tx row is left and the block at its height is complete.
A row whose tx still carries the orphan's hash is listed for `reconcile_orphaned_block` instead.
Collection items through a swept tx are moved, removed or marked as a reconcile would.
An item with a hop that has no tx row at all is only reported: our index can't tell a removed tx from a lookup that failed, and a trace runs only on request.

A trace already running when a reorg marks its item can't overwrite the mark: the mark bumps `collection_items.trace_version`, and a trace writes only if the row still holds the version it read (#73).

---
