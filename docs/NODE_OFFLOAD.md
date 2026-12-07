# Node offload: what our BSV node can take off the database

A proposal, written 2026-12-02, for reaching block 600,000 sooner.
Nothing here is built yet.
Related: `docs/SYNCING.md` (the loop), `docs/TX_PIPELINE.md` (the steps), `docs/NODE_OPERATIONS.md` (the node's settings).

## The recommendation

SV Node cannot hand us the value of each previous output a block spends: it has no `getblock` level with prevouts, no RPC or REST route to its undo data, and its tx JSON carries no input values.
So the sync's biggest database read, the `sats_in` prevout lookup, has no node replacement, and the node's real help is a cross-check: `getblockstats` gives each block's total fee, computed by our own node, to compare with ours.
The two cheapest wins are on our side: move to db.m7g.xlarge for the run to 600,000 (its 6,000 baseline IOPS sits above the sync's sustained ~4,460), and make TxIngest's already-stored check optimistic, which removes about 6% of database execution time with no change to what is stored.
Then measure how many prevouts sit in the same job's blocks, and only if that share is high, carry their values in memory instead of reading them back.
Deferring `sats_in` and `fee` to a later backfill is not recommended: it keeps the same read and adds a non-HOT update of every row.

## The load we are trying to cut

From `pg_stat_statements`, 28.5 days from 2026-11-04, a blend of 3 and 4 sync slots:

| statement | origin | share of DB execution time | calls | mean | share of disk reads | buffer hit |
| --- | --- | --- | --- | --- | --- | --- |
| `SELECT i.txid, i.vout, t.outputs[i.vout+?] FROM unnest(…) JOIN transactions t …` | `Steps.SatsIn.stored_outputs/1` | 18.2% | 4.25 M | 152 ms | 19.1% (8,987 GiB) | 77.7% |
| `SELECT txid, block_hash, block_height FROM transactions WHERE txid = ANY($1)` | `TxIngest.existing_txids/2` | 6.3% | 2.13 M | 106 ms | about 5% | 69.7% |
| `gin_clean_pending_list` | `db/gin_pending.ex` | 14.9% (smaller since the three big GIN indexes were dropped) | | | | |
| `INSERT INTO spend_index …` | `record_spends` | about 15% | | | | |
| `INSERT INTO transactions …` | `TxIngest.insert/2` | about 15% | | | | |

The two reads together are about 24% of execution time and 24% of disk reads, which is most of the gap between the sustained ~4,460 IOPS and db.m7g.large's 3,600 baseline IOPS.
The instance is db.m7g.large: 8 GiB, EBS baseline 630 Mbps and 3,600 IOPS, burst to 40,000 IOPS ([AWS, general purpose instance specifications](https://docs.aws.amazon.com/ec2/latest/instancetypes/gp.html)), and it runs out of burst about 9 hours a day with 4 sync jobs.

Why each read happens, per chunk of 100 txs (`docs/TX_PIPELINE.md`):

- `existing_txids/2` asks which of the chunk's txids are already stored, so they are skipped, and moves rows left under an orphaned block (#34).
  It runs once per chunk, before anything is fetched or parsed (`FetchTransactionsWorker.store_chunk/3`).
- `SatsIn` needs the value of every output the chunk's inputs spend.
  Parents in the same chunk come from the chunk; the rest are one query per chunk, which detoasts each parent's whole `outputs` array to take one element.
  The `transactions` TOAST hit ratio was 73.9% in the 2026-11-26 profile, so most of that is disk.
- `fee` is sats in minus sats out, CPU only.
- `block_totals` is one aggregate on the `block_hash` index at completion; it isn't in the top 25.

## What SV Node supports

Checked against the source of [bitcoin-sv v1.2.3](https://github.com/bitcoin-sv/bitcoin-sv/releases/tag/v1.2.3) (released 2026-10-06, the current release); `getblockstats` is the same in v1.0.16.

| capability | in SV Node? | what it gives | source |
| --- | --- | --- | --- |
| `getblock` with prevouts (Bitcoin Core's verbosity 3) | **No** | Levels are 0 `RAW_BLOCK`, 1 `DECODE_HEADER`, 2 `DECODE_TRANSACTIONS`, 3 `DECODE_HEADER_AND_COINBASE`. SV's 3 is the header plus the coinbase, not prevouts. | [blockchain.cpp L1063–L1101, L1117–L1128](https://github.com/bitcoin-sv/bitcoin-sv/blob/v1.2.3/src/rpc/blockchain.cpp#L1063-L1128) |
| Core's verbosity 3 for contrast | (Core only) | Core 23.0 added `prevout` per input, read from undo data | [Bitcoin Core 23.0 release notes](https://github.com/bitcoin/bitcoin/blob/master/doc/release-notes/release-notes-23.0.md) |
| `getblockbyheight` | Yes | the same levels as `getblock`, by height | [blockchain.cpp L3799](https://github.com/bitcoin-sv/bitcoin-sv/blob/v1.2.3/src/rpc/blockchain.cpp#L3799) |
| `getblockstats` / `getblockstatsbyheight` | Yes | Per block: `totalfee`, `avgfee`, `minfee`, `maxfee`, `medianfee`, the feerates, `ins`, `outs`, `txs`, `total_out` (excluding coinbase), `total_size`, `subsidy`, `utxo_increase`, `utxo_size_inc`. Block totals only, no per-tx values. Amounts in BSV. | [help, L3193–L3265](https://github.com/bitcoin-sv/bitcoin-sv/blob/v1.2.3/src/rpc/blockchain.cpp#L3193-L3265) |
| … its fee fields | Only with `-txindex` | Each input's parent tx is read through the tx index from the block files, one `GetTransaction` per input, no undo data | [L3489–L3505](https://github.com/bitcoin-sv/bitcoin-sv/blob/v1.2.3/src/rpc/blockchain.cpp#L3489-L3505) |
| `getrawtransaction txid 1` with input values | **No** | Each `vin` is `txid`, `vout`, `scriptSig`, `sequence`; values are on `vout` only. Historical txs need `-txindex`. | [core_write.cpp L246–L282](https://github.com/bitcoin-sv/bitcoin-sv/blob/v1.2.3/src/core_write.cpp#L246-L282) |
| REST undo or "spent outputs" route | **No** | REST has `/rest/tx/`, `/rest/block/`, `/rest/block/notxdetails/`, `/rest/chaininfo`, `/rest/mempool/info`, `/rest/mempool/contents`, `/rest/headers/`, `/rest/headers/extended/`, `/rest/getutxos` | [rest.cpp L822–L831](https://github.com/bitcoin-sv/bitcoin-sv/blob/v1.2.3/src/rest.cpp#L822-L831) |
| `gettxout`, `gettxouts`, `/rest/getutxos` | Yes, current UTXO set only | A spent output answers `{"error": "missing"}`, so these are useless for a block already spent from | [gettxouts help, L2040–L2050](https://github.com/bitcoin-sv/bitcoin-sv/blob/v1.2.3/src/rpc/blockchain.cpp#L2040-L2050) |
| Undo data (`rev*.dat`) | On disk, **no RPC or REST reads it** | `CBlockUndo`: per tx, the coins it spent (value and script). Only validation reads it, for disconnecting blocks. | [undo.h](https://github.com/bitcoin-sv/bitcoin-sv/blob/v1.2.3/src/undo.h) |
| Spent index (which tx spends an outpoint) | **No** | SV has no `-spentindex` | |
| `getblockheader` | Yes | Levels 0 raw, 1 decoded, 2 `DECODE_HEADER_EXTENDED` (adds the coinbase and its merkle proof); no size | [L835–L946](https://github.com/bitcoin-sv/bitcoin-sv/blob/v1.2.3/src/rpc/blockchain.cpp#L835-L946) |
| `getmerkleproof`, `getmerkleproof2` | Yes | A tx's merkle proof; we already rebuild the merkleroot from the block's own bytes | [rawtransaction.cpp L2352, L2630–L2631](https://github.com/bitcoin-sv/bitcoin-sv/blob/v1.2.3/src/rpc/rawtransaction.cpp#L2630-L2631) |

**Does SV Node give prevouts per block? No.**
The only way to get a previous output's value from the node is to fetch the parent tx itself (`getrawtransaction` with `-txindex`), which is the same lookup we do in Postgres, moved over the network.

## Per step: replaceable or not

| step | from the node instead? | node cost | DB load removed | verdict |
| --- | --- | --- | --- | --- |
| `sats_in` per tx | Only by `getrawtransaction` of every distinct parent | One call per parent (tens of thousands for a busy block), whole parent bodies over the wire; at ~6 MB/s a block with 30,000 parents of ~500 bytes is ~30 MB of hex, about 5 s, plus a random read per parent on the node's disk | up to the 18.2% | **No.** It moves the read rather than removing it, and is slower |
| `fee` per tx | Comes from `sats_in` | | | **No**, same reason |
| `block_totals` fees | `getblockstats hash ["totalfee","total_out","subsidy","ins","outs","txs"]` | One call per block, a few hundred bytes back; on the node, one tx-index read per input (50,000 inputs is 50,000 random reads) | small: `block_totals` isn't in the top 25 | **As a check, not a source.** Ours stays per tx; the node's total confirms it |
| Miner reward | Already ours: the coinbase is in the raw bytes | | none | Keep |
| Already-stored check | **No**: it is a question about our database | | | Make it cheaper on our side (below): about 6.3% of time |
| `record_spends` | **No**: it is a write, and SV has no spent index | | | Keep |
| Raw block bytes | Already from the node (REST, `Chain.RawBlock`, `Chain.BlockStream`) | | | Keep |

### The levers, ranked

1. **db.m7g.xlarge for the run to 600,000.**
   16 GiB and 4 vCPU, EBS baseline 1,250 Mbps and 6,000 IOPS ([AWS](https://docs.aws.amazon.com/ec2/latest/instancetypes/gp.html)).
   The sync's sustained ~4,460 IOPS fits under that baseline, so the 9 hours a day without burst go away, and twice the memory raises the hit rate on the random-key btrees and the TOAST that `SatsIn` reads.
   About +$28 a week; block 600,000 is about 15 days out at today's pace, so roughly $60, and the class can come back down after.
   A class change on a single-AZ instance is a few minutes of downtime, so pick a quiet hour.
   No code.
2. **An optimistic already-stored check: about 6.3% of execution time and about 5% of disk reads.**
   A tx can only be already stored if some other path stored it first: an earlier run of this same job, a tip lane, a collection or ordinal lookup that stored single txs (`Bitblocks.Collections`, `Bitblocks.OrdinalCollections`), a reorg move, or a duplicate coinbase txid.
   So, per block, one probe: `SELECT EXISTS (SELECT 1 FROM transactions WHERE block_hash = $1)`, on the `block_hash` index.
   - When it finds rows, the block takes today's path, chunk by chunk.
   - When it finds none, chunks skip `existing_txids/2` and insert straight away.
     The insert is already `ON CONFLICT (txid) DO NOTHING`; with Postgres, Ecto returns the struct with a nil id when nothing was inserted ([Ecto.Repo.insert/2, upserts](https://hexdocs.pm/ecto/Ecto.Repo.html#c:insert/2)).
     A nil id means some path stored that txid first (a row with no block hash, or under an orphan): that tx's database transaction rolls back before any tx step runs, and the chunk is redone through today's `existing_txids/2`, which places or moves the row.
   - The streamed path's check of txs below its saved offset stays as it is.
   For the blocks between `complete_through` and 600,000, nearly every block has no rows yet, so 2.13 M calls become about one probe per block.
   Correctness doesn't rest on the probe: the unique txid index does, as it does today.
3. **Carry prevout values within a job: up to 18.2% × f of execution time, where f is the share of prevouts the job itself stored.**
   `SatsIn` already takes parents from its own chunk; a job could keep the output values of every tx it stored, for the whole block and for the rest of a small-block run (up to 50 blocks), and ask the database only for the rest.
   Every value in that map came from bytes that hashed to their txid, and a txid fixes its outputs, so it is our own data and needs no new provenance.
   Bound it (for example 250,000 outputs, a few tens of MB) so a streamed block can't grow it without limit.
   f is not measured yet; slice 0 below measures it before anything is built.
   At f = 0.3 it saves about 5.5% of execution time, at f = 0.6 about 11%.
4. **`getblockstats` as an audit, not a load cut.**
   It saves nothing on the database, and it costs the node one tx-index read per input, so it is run on a sample or a range on demand, not on every block, until the node's disk is checked.
   What it buys: an independent, consensus-backed confirmation that our `fees` are right, which today we only bound (`miner_reward <= subsidy + fees`).

### Not recommended

- **Deferring `sats_in` and `fee` to a backfill.**
  The backfill still reads every parent's output, so the read only moves.
  It also adds an UPDATE of every row; `transactions` pages are full, and only 4.5% of its updates were HOT in the 2026-11-26 profile, so each update writes a new tuple and a new entry in every index on a ~700 GB table, plus WAL and vacuum.
  The fee tallies would be unknown for weeks, and `/facts` would stop at the last block totalled.
- **Reading `rev*.dat` directly on the node box.**
  It would give every prevout per block with no parent lookups, but it means parsing the node's private file format (block index in LevelDB, `CBlockUndo`, its checksum) with code that breaks silently when the format changes.
  That is too clever for what it saves.
- **A block reader next to the node, for the uplink.**
  The uplink isn't a limit.
  The completed range below 432,613 is 85.1 GB of raw blocks for 168 M txs, about 506 bytes a tx; the 135.2 M txs to 600,000 are about 68 GB, about 3 hours in total at 6 MB/s.
  The sync stores about 9 M txs a day, about 4.5 GB, an average of about 53 KB/s against 6 MB/s.
  It becomes worth revisiting only if the database stops being the limit well above 600,000.

## Correctness and provenance

Our rule: answers come from our own data, and WhatsOnChain only for raw txs, checked against their txid.

- **Values we parsed ourselves** (lever 3) are our own data: each tx body hashed to its txid, inside a block whose merkleroot we rebuilt.
  A txid fixes its outputs, so a value carried in memory is the same value the database would return.
  No provenance change: `sats_in` keeps its version, and nothing about the output changes.
- **The optimistic check** (lever 2) changes no output either; it changes when we ask.
  The unique txid index stays the guarantee, and a conflict falls back to today's path.
- **Our node's `getblockstats`** (lever 4) is computed by our own node from blocks it validated, but by the node's code, not ours.
  Treat it as a second opinion, never as the value we store:
  - parse amounts from the JSON as exact satoshis (8 decimals, below 2^53, as `SatsIn.output_value/2` does);
  - compare `totalfee` with our `blocks.fees` and `total_out` with our `sats_out`; a match means two independent computations agree, a mismatch is logged at error level with the height, as `block_totals` does for a reward over its bound;
  - record what was compared: the block hash (it changes on a reorg), the node's version (`getnetworkinfo` `subversion`), the time, and match, mismatch or unavailable; in a `derivation_runs` row for a range, the way backfills record themselves (`docs/DERIVED_DATA.md`).
- **If node values were ever stored** (not proposed), each would need its source and node version beside it, and a way to recompute it from our own rows, so that a page never shows a number we can't reproduce.

## Build plan, in thin slices

Each slice is one pull request with its test, and can stop after any of them.

0. **Measure f (read-only, no code).**
   For a sample of completed blocks, how far back each input's parent sits:
   ```sql
   SELECT CASE
            WHEN p.block_height = c.block_height THEN 'same block'
            WHEN c.block_height - p.block_height < 50 THEN '1-49 back'
            WHEN c.block_height - p.block_height < 1000 THEN '50-999 back'
            ELSE '1000+ back' END AS distance,
          count(*)
   FROM transactions c
   JOIN spend_index s ON s.spending_txid = c.txid
   JOIN transactions p ON p.txid = s.txid
   WHERE c.block_height BETWEEN 420000 AND 420099
   GROUP BY 1;
   ```
   Run it on a quiet hour through infra, with a `statement_timeout`, over a sample near the front of the sync.
   Decides whether slice 4 is worth building.
1. **Resize to db.m7g.xlarge** (infra, the maintainer's go; no code).
   Test: CloudWatch read+write IOPS stays under 6,000 baseline and burst balance stops draining for a week; blocks a day from `blocks.tx_sync_completed_at` before and after.
2. **Optimistic already-stored check.**
   `TxIngest.insert/2` treats a nil id after `ON CONFLICT DO NOTHING` as `:already_stored` and rolls back before the tx steps; `FetchTransactionsWorker` probes once per block and skips `existing_txids/2` when the block has no rows.
   Tests: a block with no stored rows stores every tx with no `existing_txids` query (count queries with telemetry); a block where one tx is already stored under an orphaned hash still moves it and completes; a resumed run with rows under its own hash takes today's path; a tx stored with no block hash is placed.
3. **`Release.check_block_fees(from, to)`**, read-only against the node, writing a `derivation_runs` row.
   Tests: with a stubbed node, a match, a mismatch (logged with the height), a node without `-txindex` (reported as unavailable, not as a mismatch), and BSV amounts parsed to exact satoshis.
4. **Carry prevout values within a job**, only if slice 0 shows f is worth it.
   `SatsIn.run_chunk/2` takes a job-scoped map of output values beside the chunk's own, and the worker adds each stored chunk's outputs to it, bounded.
   Tests: a block whose second chunk spends its first chunk sends no lookup query for those inputs; a run's second block spends its first block's outputs with none either; values match `lookup/1` exactly on a fixture block; past the bound, it falls back to the query.

## What the maintainer needs to do on the node

Nothing is required for slices 0–2 and 4: they don't touch the node.

For slice 3, at home with the node (the checklist in the node's own ops notes):

- Confirm `-txindex` is on, as `docs/NODE_OPERATIONS.md` expects: `getblockstats <a historical hash> '["totalfee"]'` answers a number; with it off, it says "One or more of the selected stats requires -txindex enabled".
- Note the node's version from `getnetworkinfo` (`subversion`); `getblockstats` exists in v1.0.16 and v1.2.3, so no upgrade is needed for it.
- Time one `getblockstats` on a busy block (tens of thousands of inputs) and check the node's disk type and free space: its fee fields read a parent per input, so a slow disk means sampling rather than every block.
- No REST or config change: `rest=1` already serves the raw blocks, and no undo or prevout setting exists to turn on.
