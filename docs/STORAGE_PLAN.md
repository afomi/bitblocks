# Storage plan for bitblocks-db

Status: updated 2026-12-06, at the pause at block 600,000.
The 400,000-era decisions are settled or superseded (https://github.com/afomi/bitblocks/issues/96, closed); what is left is the shape the sync resumes in, decided before the restore ([Decisions before the sync resumes](#decisions-before-the-sync-resumes)).
Measurements: prod's of 2026-11-13 and 2026-11-15 (the per-column shares), and infra's at the stop, 2026-12-06.

Every figure names its source.
**Measured** means read from prod, the code or public chain data; **derived** means computed from measured figures, with the arithmetic shown; **est.** means an estimate no query has checked yet.
Infra's earlier measurements are restated in a comment on https://github.com/afomi/bitblocks/issues/96 (https://github.com/afomi/bitblocks/issues/96#issuecomment-6965455801), and the index drop in https://github.com/afomi/bitblocks/issues/92.
The short names below are infra's notes, kept in the main checkout's `.claude/inbox/` and not committed: `2026-11-13-measurements` is `from-infra-2026-11-13-storage-plan-measurements.md`, and `2026-11-15-q3` is `from-infra-2026-11-15-backfills-and-q3.md`.
Related: [TX_STORAGE.md](TX_STORAGE.md) (the tx store and its order of work), [RESTORE.md](RESTORE.md) (section 6, the restore from the dump), [SPIN_DOWN.md](SPIN_DOWN.md), [DERIVED_DATA.md](DERIVED_DATA.md), [SYNCING.md](SYNCING.md).

## Summary

- The sync stopped at **600,000** on 2026-12-06, complete through it: **295,428,250 txs** (measured: `sum(num_tx)` over heights 0 to 600,000 in the release `archive-600000`'s `headers_0_600000.json`).
- The database was **1,416 GB** at the stop (`bitblocks_prod`, infra, 2026-12-06): table data 1,128 GB (`transactions` 1,000 GB, `spend_index` 127 GB, everything else about 1 GB) and indexes 288 GB.
  That is **4.8 KB per stored tx** (1,416 GB over 295.4M, derived), against 5.3 KB on 2026-11-13; three unused GIN indexes were dropped between ([INDEXES.md](INDEXES.md)).
  It fit under the 2 TB storage max, as projected.
- The tx's own bytes, held as hex `raw` and again as hex scripts in the decoded `inputs` and `outputs` JSON, were **71% of a `transactions` row** on 2026-11-15 (Q3, 2026-11-15-q3): about 2.5 KB a tx, so roughly half the database (derived, section 1).
- The hold is a full `pg_dump` of that database in S3 Glacier Instant Retrieval, `raw`, `inputs` and `outputs` included, so it doesn't depend on the S3 block objects (decided 2026-12-03, [RESTORE.md](RESTORE.md) section 6, https://github.com/afomi/bitblocks/issues/55).
- At full tip, a row for every tx in today's shape is about **30 to 73 TB** (derived, section 2), $3,400 to $8,400 a month in gp3, and the top of that range is past RDS's 64 TiB limit.
  Even with the raw bytes, the JSON and the duplicate indexes gone, a row for every tx is about 17 TB.
- **Recommendation:** the restart is the one cheap moment to change shape, because RDS storage never shrinks and the restore creates a new instance anyway.
  Build A (raw bytes to S3 block objects), B (no decoded JSON) and the rest of D (the duplicate txid index and the `input_txids` column) before the restore, and restore into the new shape: about **590 GB instead of 1.4 TB** at 600,000 (derived, section 3), and about half the bytes per tx from then on.
  C (no row for bulk data-carrier txs) waits for a sample across 650,000 to 950,000, before the sync goes past 600,000.

## Measured on prod

### 2026-12-06: at the stop (infra)

Read on the quiet source with the hosts at 0, before the final dump (step 7 of infra's runbook).

- `complete_through` 600,000, `index.stopped` true; 646 failed blocks above the stop, left from June and July, retried when the sync resumes.
- **Database: 1,416 GB** (`bitblocks_prod`, PostgreSQL 16.13).
- Table data **1,128 GB**: `transactions` 1,000 GB, `spend_index` 127 GB; indexes **288 GB**.
- 295,428,250 txs in blocks 0 to 600,000 (`headers_0_600000.json`), so 4.8 KB a tx in all, 3.8 KB of table data and 1.0 KB of indexes (derived).
- `restore_check(unbounded: :exact)`: chain digest `bc6c55a805aa9bea6fa8f6e0f6fc8aa8ddeea91b8960dde55b866465009602ae` over 600,001 blocks; the fingerprints the restore must match are in https://github.com/afomi/bitblocks/issues/55.
- Not measured at the stop: per-column shares (Q3) above 400,000, and how many completed blocks have their S3 block object; both are measured again on the restored copy (Q3, and `Release.tx_store_reconcile/3`).

### Earlier measurements

The per-column shares and index figures below are from 2026-11-13 to 2026-11-17, at 349,000 to 379,000; sections 1 to 3 rest on them.

#### 2026-11-13: Q1, Q2, Q4, Q5, Q6 (2026-11-13-measurements)

Infra ran them read-only at about 19:40 UTC, at `complete_through` 348,921.

- **Database: 370 GB**, 69,840,462 txs in 353,645 completed blocks, so 5.3 KB per stored tx.
- `transactions` is 308 GB: heap 123 GB, TOAST 125 GB, indexes 60 GB, 71,942,781 live rows.
- `spend_index` is 60 GB (29 GB heap, 31 GB indexes), 158,824,192 rows, 405 bytes per row with its indexes (Q5).
- `blocks` is 1,665 MB; everything else is under 25 MB.
- RDS storage autoscaling is on: 433 GB allocated of a 1,000 GB max, gp3, db.m7g.large with 8 GB of RAM.
  RDS read about 393 GB used at 2026-11-12 19:27 UTC, against Postgres's 370 GB, a gap of about 23 GB between the two measures.
  Each step up is permanent until a dump and restore.
- Only **167,242 of 353,645 completed blocks (47%)** had their S3 block object (`raw_object_stored_at`), so 186,403 need one before any move that drops `raw`.
  The backfill chain for them shipped in 6503f6d (https://github.com/afomi/bitblocks/issues/94); blocks over 32 MB are counted and left for multipart upload.

#### 2026-11-15: Q3 and the corrected Q4 (2026-11-15-q3)

Run at about 16:43 UTC on a `TABLESAMPLE SYSTEM (0.05)` sample.
Q3, average bytes per column of a `transactions` row (`pg_column_size`, so after TOAST compression), by era of 100,000 blocks:

| Era (heights) | Rows sampled | Tx bytes | Row | `raw` | `inputs` | `outputs` | `input_txids` | `output_addresses` | Script hashes | Template hashes | `raw` % compressed |
|---|---|---|---|---|---|---|---|---|---|---|---|
| 0 to 99,999 | 109 | | 1,765 | 430 | 429 | 376 | | | 101 | 89 | 3.7 |
| 100,000 to 199,999 | 3,526 | | 2,742 | 789 | 725 | 389 | 161 | 111 | 176 | 93 | 68.5 |
| 200,000 to 299,999 | 15,438 | 475 | 2,931 | 848 | 764 | 375 | 172 | 117 | 189 | 90 | 94.1 |
| 300,000 to 399,999 | 19,323 | 599 | 3,501 | 1,022 | 881 | 494 | 199 | 161 | 275 | 92 | 92.6 |
| 400,000 and up | 2,090 | 6,719 | 5,169 | 1,673 | 1,615 | 1,380 | 117 | 53 | 178 | 159 | 10.7 |
| no height | 2,321 | | 2,373 | 715 | 504 | 840 | 94 | 69 | | | 30.1 |

What it shows (derived from the table):

- Over all 42,807 sampled rows, a row averages 3,249 bytes: `raw` 954 (29%), `inputs` and `outputs` 1,344 (41%), so **71% of the row is the tx's bytes as hex, twice over**.
  In 200,000 to 399,999 that share is 68%.
- `raw` costs 1.7 to 1.8 times the tx's bytes (848 over 475, 1,022 over 599): hex doubles it, and pglz wins back only 10 to 15%, though 93% of those values are compressed.
  With `inputs` and `outputs`, a tx costs about 4.0 to 4.2 times its own bytes before its metadata.
- Above 400,000 the rows are presumably tip blocks synced before the stop height (2026-11-15-q3); their `raw` averages 1,673 bytes against 6,719-byte txs, and only 10.7% of those values are compressed.
  `raw` is stored whatever the tx's size (`Chain.TxIngest`, `base_attrs/2`), so the gap is unexplained, and the low end of section 2 that rests on it is an estimate until the 650,000 to 950,000 sample.
- `size_bytes` is null below 200,000 and `input_count` and `output_count` are null above 99,999, so tx bytes come from `raw` there (`Release.backfill_tx_sizes/1` fills them).

Q4, corrected to fall back to `octet_length(raw) / 2` where `size_bytes` is null:

| Sampled | No `size_bytes` | No size at all | % bytes in OP_RETURN txs | % txs with OP_RETURN | % bytes in txs over 100 KB | % bytes in txs over 1 MB | Average tx bytes |
|---|---|---|---|---|---|---|---|
| 42,914 | 8,362 | 0 | 1.4 | 3.7 | 20.79 | 19.71 | 671 |

- OP_RETURN txs are 3.7% of rows and 1.4% of bytes below the stop height, so move C saves little there.
- About a fifth of the stored bytes sit in txs over 1 MB, the size `Transaction.raw_in_db_max_bytes/0` names (reported on, not enforced); a system sample reads whole pages, so a few large txs swing this figure.

#### 2026-11-16 and 2026-11-17

- 451 GB used on 2026-11-16 at about 05:40 UTC, RDS `UsedStorageGB`, the figure infra's 650 GB alarm reads (2026-11-15-q3, update of that time).
- About 563 GB used on 2026-11-17: infra reported "bitblocks-db: about 563 GB used" in its message on backfill chain 22's completion, about 22:59 UTC, relayed to the lead session; it isn't in an inbox note ([restated here](https://github.com/afomi/bitblocks/issues/96#issuecomment-6965455801)).
  Whether it is RDS used storage (like the 393 and 451 GB) or `pg_database_size` (like the 370 GB) is unconfirmed.
  The day between includes the tx_types apply (chain 18), which changed about 6.2M rows with non-HOT updates and left about 30 GB of dead versions until autovacuum reuses them (infra's estimate, 2026-11-15-q3), and the script_analysis backfill, whose non-HOT updates left dead versions too (not measured).
- Five indexes dropped by hand on prod on 2026-11-17 with the maintainer's go, `DROP INDEX CONCURRENTLY`, about **6.7 GB freed**, `transactions` from 21 indexes to 16 (https://github.com/afomi/bitblocks/issues/92):

  | Index | Size | Scans |
  |---|---|---|
  | `transactions_total_output_satoshis_index` | 1,913 MB | 0 |
  | `transactions_total_input_satoshis_index` | 1,839 MB | 0 |
  | `transactions_inserted_at_index` | 1,050 MB | 0 |
  | `transactions_output_count_index` | 936 MB | 0 |
  | `transactions_input_count_index` | 934 MB | 0 |

- `transactions_script_analysis_version_index` (1,025 MB) is **kept**: it had 392 scans by 2026-11-17, from that day's script_analysis backfill, which selects by version through it.
  The held migration for https://github.com/afomi/bitblocks/issues/92 must leave it out before it ships.
- Still at 0 scans on 2026-11-13 and kept on purpose: `transactions_output_script_hashes_index` (9,622 MB), which serves `/api/v1/script/:scripthash/*` and projection filters, and `transactions_aip_signers_index` (106 MB), which Qart's projection filters on.
- Since 2026-11-26 no code reads either of those two, nor the `input_txids` GIN; all three were dropped by hand on prod in early December ([INDEXES.md](INDEXES.md)).

## 1. What fills the database

At 2026-11-13, per stored tx (derived from Q1 and Q3: each part over 69,840,462 txs, and Q3's row shares applied to `transactions` heap and TOAST, 248 GB):

| Part | Size, 2026-11-13 | Bytes per tx | Duplicate of the tx's bytes? |
|---|---|---|---|
| `transactions.raw` | about 73 GB | about 1,040 | yes, as hex |
| `transactions.inputs`, `outputs` (one JSON string per vin and vout, scripts as hex) | about 103 GB | about 1,470 | yes, the scripts again, as hex |
| the rest of the row: `input_txids` (about 180), `output_addresses`, script and template hashes, txid, block hash, tallies, types, stamps, offsets | about 73 GB | about 1,040 | `input_txids` repeats `spend_index` |
| `transactions` indexes | 60 GB, 6.7 GB less since 2026-11-17 | about 860 | `txid_prefix_idx` (8.4 GB) near-duplicates the unique `txid` index (8.4 GB); the `input_txids` GIN (9.3 GB, 45 scans) repeats `spend_index` |
| `spend_index`, heap and indexes | 60 GB | about 860 | no |
| everything else | about 2 GB | about 30 | no |
| **total** | **370 GB** | **5,300** | |

So the tx's bytes are held twice over in hex, about 2.5 KB a tx and 47% of the database; the other 2.8 KB a tx is a fixed cost that any row for a tx carries.

Hot paths that stay: `spend_index_txid_vout` (19 GB) and `spend_index_spending_txid` (8.8 GB) answer spends; the unique `txid` index, `pkey` and `block_hash` serve every page (Q2, 2026-11-13-measurements).

## 2. Projected size at full tip, if nothing changes

Public chain totals: **7,524,524,627 txs** (`sum(num_tx)` over 973,549 headers, 2026-11-05) and **12.95 TB** of raw block files on our node, an upper bound on the tx bytes (measured, TX_STORAGE.md).

| Part | Formula (derived) | Size | gp3 a month at $115/TB |
|---|---|---|---|
| fixed cost per row | 7.52B × 2.8 KB (section 1) | about 21 TB | about $2,400 |
| `raw`, `inputs`, `outputs` | 12.95 TB × 0.69 (Q3, era 400,000 and up; est., see the Q3 notes) to × 4.0 (Q3, era 300,000 to 399,999) | about 9 (est.) to 52 TB | about $1,000 to $6,000 |
| **total** | | **about 30 (est.) to 73 TB** | **about $3,400 to $8,400** |

The range is wide because Q3 holds only 2,090 rows above 400,000, all from recent tip blocks; a sample across 650,000 to 950,000 would narrow it.
Either end is beyond a small budget, and 73 TB is past RDS's 64 TiB limit.

## 3. What moves out of Postgres

Each move sized at the stop (295.4M txs, at the 2026-11-13 bytes a tx; derived, and an underestimate above 400,000, where Q3's rows are larger) and at full tip (7.52B txs), at gp3's $115/TB a month:

| Move | Saves at 600,000 (derived) | Saves at full tip (derived) | Costs instead |
|---|---|---|---|
| A. `raw` to S3: blocks up to 32 MB are written as verified block objects (`blocks/<height>-<hash>.bin`), and `TxStore.raw/1` reads a tx back by range | 295.4M × 1,040 bytes, about **307 GB, $35 a month** | 12.95 TB × 1.75 (Q3 `raw` over tx bytes), about 23 TB, $2,600 a month; less if era 5's unexplained ratio holds (est.) | S3 at $0.023/GB for the block objects 0 to 600,000 (sized from `blocks.size` on the restored copy); 12.95 TB at tip is about $300 a month |
| B. Drop the decoded `inputs` and `outputs` JSON; parse from raw when a page needs it (`Chain.RawTx`), and keep a compact per-output summary only where an index needs it | 295.4M × 1,470 bytes, about **434 GB, $50 a month** | 12.95 TB × 2.3 (Q3), about 30 TB, $3,400 a month, with the same caveat | parse cost on read |
| C. No row for bulk data-carrier txs: a tx whose only outputs are OP_RETURN data and change, matching no indexed protocol, keeps its bytes in the block object and is found through a txid locator | at most 3.7% of rows (Q4) × 295.4M × 4.8 KB, about **52 GB, $6 a month** | about 18 TB if 60% of the remaining txs qualify (est., unmeasured), $2,100 a month | a txid locator: 7.52B × about 40 bytes, about 300 GB as sorted files in S3 ($7 a month) or about 600 GB with its index in Postgres ($70 a month) |
| D. The rest of the duplicates: `txid_prefix_idx` (117 bytes a row) and the `input_txids` column (about 180 bytes), which `spend_index` can answer once it is complete | 295.4M × 297 bytes, about **88 GB, $10 a month** | 7.52B × 297 bytes, about 2.2 TB, $260 a month | the `?txid=` prefix query moves to the unique index (check its collation first); `/graph`'s forward walk (`Chain.TxGraph`, `children/1`), the flow tiles (`Bitblocks.FlowTiles`) and `Chain`'s spend depth (`do_spend_depth/3`) move onto `spend_index`, after confirming `spend_index` is complete over the stored range |
| Done: five unused indexes (https://github.com/afomi/bitblocks/issues/92), and the `input_txids`, `output_script_hashes` and `aip_signers` GIN indexes ([INDEXES.md](INDEXES.md)) | 6.7 GB on 2026-11-17, then about 51 GB of indexes (141 to 90 GB) | | none: no reader |

With A, B and D, the database at 600,000 is about **590 GB** instead of 1,416 GB (1,416 less 307, 434 and 88, derived), $68 a month of gp3 against $163.
At full tip, A, B and D leave about 2.3 KB a row (5.3 KB less 2.5, 0.43 and 0.09), so about **17 TB** for a row per tx ($2,000 a month), or about **6.9 TB** ($790 a month) if C's 60% holds, plus about $300 a month in S3 (derived).
Within a 1 TB database the whole chain allows about 133 bytes a tx, less than a txid and its index.
The shape that fits is headers and block totals for every block, a txid locator for every tx, and full rows only for the txs an index serves (protocols, tokens, the addresses and scripts asked about).

Before any move:

- Every completed block needs its block object before `raw` leaves a row: 186,403 lacked one on 2026-11-13 (https://github.com/afomi/bitblocks/issues/94), and the count at 600,000 is unmeasured; `Release.tx_store_reconcile/3` on the restored copy confirms it.
- Blocks over 32 MB get no block object today; `Chain.BlockStream` already reads any block as a stream, so they can go to S3 as multipart uploads (not built). Below 600,000 there are few such blocks; above it they hold most of the bytes (est.).
- RDS allocated storage never shrinks: trimming rows in place frees space for new rows, not money.
  The saving becomes money only by restoring into a new, smaller instance, which is what the restart does.
- Trimming in place by `UPDATE` writes a new version of every row first, needing free space while it runs, and each non-HOT update inserts into every index on a table RAM can't hold (2026-11-15-q3); a restore that leaves the columns out avoids both.
- C and its 60% need measuring above 620,000, from our node: a sample of a few thousand blocks across 650,000 to 950,000.

## 4. The restart

The dump holds the database as it was at the stop, every column included ([RESTORE.md](RESTORE.md) section 6).
Two ways to bring it back:

| Restore | Database at 600,000 (derived) | gp3 a month | Needs first |
|---|---|---|---|
| As is | about 1,416 GB, allocated from about 1.5 TB | about $163 | nothing beyond RESTORE.md |
| In the new shape: A, B and D, restored with `raw`, `inputs` and `outputs` left out | about 590 GB | about $68 | A, B and D built and tested; every completed block's object in S3 (built from the restored copy's `raw` before it is dropped, or from the node) |

The second is a restore in two steps: restore the dump as is into a temporary instance, write the missing block objects from its `raw`, then copy into the new instance without the moved columns (`pg_dump --exclude-table-data=transactions` plus `\copy (SELECT <every column but raw, inputs, outputs> FROM transactions)`), and run `restore_check` on the result.
The fingerprints change with the columns, so the check that the copy is whole is the chain digest and the row counts, not the full fingerprint.

## Decisions before the sync resumes

Settled since the draft of 2026-11-17:

- **Stop height:** 600,000, with the storage max at 2 TB (decided 2026-11-19); reached 2026-12-06 at 1,416 GB.
- **`transactions_script_analysis_version_index`:** kept (2026-11-17); script_analysis backfills select by version through it.
- **How the hold lands:** a full dump in S3 Glacier Instant Retrieval, the instance deleted (decided 2026-12-03); the leaner dump that left the raw columns out was not used, since it depended on every block object.

Open, for the restart:

1. **Restore in the new shape, or as is.** Recommended: the new shape (section 4): about 590 GB instead of 1.4 TB, about $95 a month less, and every block after it about half the size.
   It costs building and testing A, B and D first, and a restore in two steps.
2. **Build A, B and D before the restore.** Recommended: yes, as one piece of work when funding arrives, since the restore is the moment their savings turn into money; built after, they free space but not money.
   B is the largest change: every reader of `inputs` and `outputs` parses from the raw bytes instead (up to 30 files under `lib/` by a loose grep).
3. **C, no row for bulk data-carrier txs.** Recommended: decide from the 650,000 to 950,000 sample, before the sync goes past 600,000.
4. **The next stop height.** Set from the new shape's bytes a tx and the instance's allocation, once 1 to 3 are decided; not before.

## SQL behind the numbers

Read-only, run by infra on prod through `app-db-query.sh` with the maintainer's OK: Q1, Q2, Q4 (first form), Q5 and Q6 on 2026-11-13, Q3 and the corrected Q4 on 2026-11-15.
Q3 and Q4 read a 0.05% sample (`TABLESAMPLE SYSTEM`), so they finish in seconds to minutes.

```sql
SET statement_timeout = '10min';
SET default_transaction_read_only = on;

-- Q1. The database, and the 15 largest tables: heap, TOAST, indexes, live and dead rows.
SELECT pg_size_pretty(pg_database_size(current_database())) AS database;

SELECT c.relname,
       pg_size_pretty(pg_total_relation_size(c.oid)) AS total,
       pg_size_pretty(pg_relation_size(c.oid)) AS heap,
       pg_size_pretty(coalesce(pg_total_relation_size(c.reltoastrelid), 0)) AS toast,
       pg_size_pretty(pg_indexes_size(c.oid)) AS indexes,
       s.n_live_tup, s.n_dead_tup
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
LEFT JOIN pg_stat_user_tables s ON s.relid = c.oid
WHERE n.nspname = 'public' AND c.relkind = 'r'
ORDER BY pg_total_relation_size(c.oid) DESC
LIMIT 15;

-- Q2. Every index on the two big tables, largest first, with how often each is used.
SELECT s.relname, s.indexrelname,
       pg_size_pretty(pg_relation_size(s.indexrelid)) AS size,
       s.idx_scan
FROM pg_stat_user_indexes s
WHERE s.relname IN ('transactions', 'spend_index')
ORDER BY pg_relation_size(s.indexrelid) DESC;

-- Q3. Bytes per column of a transactions row, by era of 100,000 blocks.
SELECT width_bucket(block_height, 0, 400000, 4) AS era,
       count(*) AS rows,
       round(avg(size_bytes)) AS tx_bytes,
       round(avg(pg_column_size(t.*))) AS row_bytes,
       round(avg(pg_column_size(raw))) AS raw,
       round(avg(pg_column_size(inputs))) AS inputs,
       round(avg(pg_column_size(outputs))) AS outputs,
       round(avg(pg_column_size(input_txids))) AS input_txids,
       round(avg(pg_column_size(output_addresses))) AS output_addresses,
       round(avg(pg_column_size(output_script_hashes))) AS script_hashes,
       round(avg(pg_column_size(output_template_hashes))) AS template_hashes,
       round(avg(pg_column_size(output_types))) AS output_types,
       round(avg(input_count), 2) AS ins,
       round(avg(output_count), 2) AS outs,
       round(100.0 * avg((pg_column_compression(raw) IS NOT NULL)::int), 1) AS raw_pct_compressed,
       round(100.0 * avg((raw_offset IS NOT NULL)::int), 1) AS pct_with_offsets
FROM transactions t TABLESAMPLE SYSTEM (0.05)
GROUP BY 1 ORDER BY 1;

-- Q4. Share of tx bytes in txs with an OP_RETURN output, and in txs over 100 KB and 1 MB.
-- size_bytes is null on most older rows, so the size falls back to the hex in raw.
WITH s AS (
  SELECT coalesce(size_bytes, octet_length(raw) / 2) AS bytes,
         output_types ? 'op_return' AS op_return,
         size_bytes IS NULL AS no_size,
         raw IS NULL AS no_raw
  FROM transactions TABLESAMPLE SYSTEM (0.05)
)
SELECT count(*) AS sampled,
       count(*) FILTER (WHERE no_size) AS no_size_bytes,
       count(*) FILTER (WHERE bytes IS NULL) AS no_size_at_all,
       round(100.0 * sum(bytes) FILTER (WHERE op_return) / nullif(sum(bytes), 0), 1) AS pct_bytes_op_return_txs,
       round(100.0 * avg(op_return::int), 1) AS pct_txs_op_return,
       round(100.0 * coalesce(sum(bytes) FILTER (WHERE bytes > 100000), 0) / nullif(sum(bytes), 0), 2) AS pct_bytes_over_100k,
       round(100.0 * coalesce(sum(bytes) FILTER (WHERE bytes > 1000000), 0) / nullif(sum(bytes), 0), 2) AS pct_bytes_over_1m,
       round(avg(bytes)) AS avg_tx_bytes
FROM s;

-- Q5. spend_index: rows, and bytes per row with its indexes.
SELECT reltuples::bigint AS rows,
       round(pg_total_relation_size('spend_index')::numeric / greatest(reltuples, 1)) AS bytes_per_row
FROM pg_class WHERE oid = 'spend_index'::regclass;

-- Q6. What the totals divide by, and how many completed blocks have their object in S3.
SELECT reltuples::bigint AS tx_rows_estimate FROM pg_class WHERE oid = 'transactions'::regclass;

SELECT count(*) FILTER (WHERE sync_state = 'completed') AS completed,
       count(*) FILTER (WHERE sync_state = 'completed' AND raw_object_stored_at IS NOT NULL) AS completed_with_object,
       sum(num_tx) FILTER (WHERE sync_state = 'completed') AS txs_in_completed
FROM blocks;
```

Rerunning Q1, Q3 and Q6 on the restored copy gives the bytes per tx and the per-column shares at 600,000, and Q6 again after https://github.com/afomi/bitblocks/issues/94 confirms every completed block has its object.
