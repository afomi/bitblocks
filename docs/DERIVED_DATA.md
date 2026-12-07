# Derived data and its provenance

What Bitblocks adds to a transaction or block after ingesting it, which version of the code computed it, and how older rows are brought up to date.
This doc is authoritative for derived data; the code is `Bitblocks.Chain.TxPipeline` (the steps and their versions) and `Bitblocks.Derivations` (the run record).
`test/bitblocks/chain/derived_data_doc_test.exs` fails when the step table below lists anything other than `TxPipeline.steps/0` at their current versions.

Related: `docs/TX_PIPELINE.md` (what each step does, in order), `docs/TYPING_PIPELINE.md` (the typing steps to come), `docs/SYNCING.md` (how blocks and their txs arrive).

## The principle

Bitblocks holds two kinds of data.

**Ingested data** is what the chain says: block headers, txid lists and raw transaction bytes.
It is verified, not computed: a body must hash to its txid, and a block's txids must rebuild its merkleroot.
It never changes for a given block.

**Derived metadata** is what Bitblocks works out from it: output types, protocols, sats in and out, fees, burned sats, block totals.
It is value added after ingestion, and it depends on the code that computed it.
Better code gives better answers, so derived data can change while the chain does not.

So every derived value carries its provenance: what computed it, at which version, and when.
That is what lets a research claim stand up.
"Type X first appeared at block H" is only reproducible as "first seen at block H, computed by script analysis v7, over blocks verified complete through H".
A reader can then check the claim, rerun it, or see that a later version changes it.

## Versions

Every step of the pipeline has a `version/0`, a positive integer bumped whenever its output for the same input would change.
A **derivation** is a group of steps whose output a row records with one stamp.
Its version is the sum of its steps' versions, and so is a stage's (`TxPipeline.version/1`).

A sum reads at a glance ("tallies v4: four steps at v1"), and it only goes up.
A bump in any step, or a new step, raises it, so every row stamped with the old sum is below it.
Removing a step would lower it, so a removal also bumps a remaining step of the same derivation by at least the removed step's version.

### Steps

| Step | Stage | Version | Derivation | Writes |
| --- | --- | --- | --- | --- |
| `script_analysis` | chunk | 7 | `script_analysis` | `output_types`, `protocols`, `coinbase`, `output_script_hashes`, `output_template_hashes`, `aip_signers` |
| `sats_out` | chunk | 1 | `tallies` | `total_output_satoshis` |
| `burned` | chunk | 1 | `tallies` | `burned_satoshis` |
| `sats_in` | chunk | 1 | `tallies` | `total_input_satoshis` |
| `fee` | chunk | 1 | `tallies` | `fee_satoshis` |
| `classify_outputs` | chunk | 6 | `tx_types`, `type_counts` | `tx_types` |
| `record_spends` | tx | 1 | none | `spend_index` rows |
| `index_tokens` | tx | 3 | `token_recipients` | `protocol_instances`, the token index, with who holds each output and each BSV-21 transfer's validation status |
| `index_bitcom` | tx | 1 | none | `bitcom_commands` |
| `index_bap` | tx | 1 | none | `bap_records` |
| `index_timelocks` | tx | 1 | `timelocks` | `timelocks` rows |
| `index_c_files` | tx | 2 | `c_files` | `c_files` rows; for a BCat head, a `CFileBcatWorker` job |
| `block_totals` | block | 2 | `block_totals` | `blocks.sats_out`, `fees`, `miner_reward`, `subsidy`, `burned`, `fees_verified` |
| `type_counts` | block | 1 | `type_counts` | `blocks.type_counts` |

The `script_analysis` step's version is `TransactionParser.script_analysis_version/0`, and `classify_outputs`'s is `TxTypes.Classifier.version/0`: one number each, kept beside the code it versions.
v7 (#49) names each opcode byte once in `output_template_hashes` (`Bitblocks.Script.opcode_name/1`: `OP_1`, `OP_NOP2`, `OP_NOP3`).
Before it, a shape holding byte 81, 177 or 178 got whichever name `BSV.OpCode` picked at boot, so one shape could carry two hashes.
On the dev DB, 1,186 of 7,641 decodable txs hold such a shape (13 shapes), and 65 of them were stamped with a hash v7 no longer produces.
Until the v7 backfill has run, `TxTypes.template_hash_variants/1` still matches both names.
`classify_outputs` v2 (#49) adds the `p2pk` and `p2sh` types, so early coinbases stop reading `custom`.
`classify_outputs` v3 (#78) adds `stas`, matched by the STAS contract bytes (`Bitblocks.Stas`).
`classify_outputs` v4 (#75) adds `hodlocker` to a tx whose MAP record names the app hodlocker.com (`Bitblocks.HodLocker`).
`classify_outputs` v5 (#76) adds `nlocktime` to a tx whose own lock time binds (nonzero, with at least one input's sequence below `0xffffffff`) and sits more than 2,016 blocks, or 14 days, before the block it was mined in (`Bitblocks.NLockTime`).
The second rule leaves out the anti-fee-sniping lock that Bitcoin Core put on every payment from 2015, which the next block already meets.
It is the only type that reads the tx's block, so `classify_outputs` and the tx types backfill pass it.
Sampled on WhatsOnChain over blocks 400,000 to 540,000 (6,051 txs read), 1,019 txs carry a binding lock time, and 1 of them is typed; the rest sit 1 to 1,532 blocks below their block.
So, like v3 and v4, v5 changes few rows; read the dry run's `types_changed` before applying it.
`classify_outputs` v6 (#78) types STAS-20 outputs `stas` too: a second STAS contract, 1,288 bytes, from the STAS SDK (2023).
STAS-20 starts at block 787,411, so v6 changes no row below that; the tx types backfill over that range is an operator step, run once sync reaches it.
`block_totals` v2 stamps a block only once its coinbase is known; v1 stamped blocks whose rows hadn't been through script analysis, leaving `miner_reward` and `fees_verified` nil and the coinbase counted in `sats_out`.
A block left unstamped stays below the version, so the tally backfill finds it again after script analysis has run, and reports it under `reward_unknown` until then.
Three blocks can never hold their coinbase row: genesis, whose coinbase the node doesn't serve as a tx, and 91,722 and 91,812, whose coinbase txids 91,880 and 91,842 hold again (BIP30).
Each paid exactly 50 BTC, so `block_totals` takes that known reward for them (`Steps.BlockTotals.unstored_coinbase/0`) and stamps them like any block; the tallies acceptance has no exceptions.
No version bump: only blocks that were unstamped change.
Until 2026-11-28 a coinbase the strict decoder rejected (a miner tag output holding a truncated push) was analysed by the tolerant parser and stored with `coinbase` false at the current version, so a plain script analysis backfill never revisits it.
`Release.flag_coinbases/3` finds completed blocks with no flagged row and flags the one row whose bytes spend the null outpoint, dry run first; the tally backfill over the same range then writes their totals.
The catch-up after completion (`CatchUp.needed?/1`) also picks up a block whose rows are current and whose coinbase is flagged but whose totals are below the version, as when the block steps fail at completion.
`index_tokens` v3 (#69) reads the lock on either side of the inscription envelope, names a cosign lock's owner, and records holders on classic deploys and mints too.
`index_timelocks` v1 (#76) writes one `timelocks` row per script time lock, stamped `timelocks.version`; it never writes to `transactions`.
Its backfill reads raw bytes only for txs with an output script analysis left `unknown` (or none analysed), on the `block_hash` index, and inserts the rows not yet stored at the version.
A row below the version is rewritten in place: the table is small, so that costs little.
Its acceptance check is a dry run with `rows_below_version` 0 and `no_raw` 0; a candidate whose bytes moved to the tx store counts under `no_raw` and isn't read.
`index_c_files` v1 (https://github.com/afomi/bitblocks/issues/147) writes one `c_files` row per B:// file output, keyed by the sha256 of its bytes, stamped `c_files.version`; it never writes to `transactions`.
Its backfill walks the txs tagged `B://` through their partial index (`transactions_b_protocol_id_index`) in id order, keeping those mined in the range, so it never walks blocks or adds an index to `transactions`.
Bytes come from the row, else the tx store, never WhatsOnChain; a tagged tx with bytes in neither counts under `no_raw`.
It writes only the file rows missing at the version, so a rerun after a full apply writes nothing.
Applied runs from block 0 set `CFiles.indexed_through/1`, which `/c/:sha256` and `GET /api/v1/c/:sha256` report as `indexed_through_height`; until one has run it is null, and a miss says the index hasn't been backfilled.
`index_c_files` v2 (https://github.com/afomi/bitblocks/issues/155) adds BCat files: `c_files.kind` is `b` or `bcat`, and a BCat row sits at its head's txid and output, with `chunks` and the assembled `size`.
A BCat file's address is the sha256 of the whole file, so it is indexed only once every chunk was found (our database or tx store, else WhatsOnChain as a raw tx) and checked against the txid its head names.
Assembling reads up to 256 chunks and 32 MB, so the step only enqueues `Workers.CFileBcatWorker` on the `:derived` queue, unique on the head; the job does the work.
A head that doesn't assemble gets no row; its reason (`missing_chunks`, with the chunk txids, `unavailable`, `too_large`, `no_chunks`) goes in `c_file_misses`, and the job retries only `unavailable`.
The backfill adds a second pass for BCat: there is no index for the BCat tag, and none is added to `transactions`, so it walks the range's blocks and reads each block's BCat heads on the `block_hash` index, as `backfill_bap` does.
It writes only rows that change: a B:// row v1 wrote is the row v2 would write (same output, address and kind), so it keeps its stamp of 1, and a BCat head already indexed is not assembled again.
The applied run at v2 is what vouches for the range: `CFiles.indexed_through/1` counts only runs at the current version, so the v1 runs no longer count.
A dry run assembles and fetches nothing; it counts the heads to assemble under `rows_below_version`, and the heads already tried and missed under `details.bcat_unindexed`.
Its acceptance check is a dry run with `rows_below_version` 0 and `no_raw` 0; `Release.c_files_status()` lists what stayed unindexed and why.

### Derivations

| Derivation | Steps | Version | Stamped in | Backfill |
| --- | --- | --- | --- | --- |
| `script_analysis` | `script_analysis` | 7 | `transactions.script_analysis_version` | `Release.backfill_script_analysis/3` |
| `tallies` | `sats_out`, `burned`, `sats_in`, `fee` | 4 | `transactions.tallies_version` | `Release.backfill_tx_tallies/3` |
| `block_totals` | `block_totals` | 2 | `blocks.tallies_version` | `Release.backfill_tx_tallies/3` |
| `tx_types` | `classify_outputs` | 6 | `transactions.tx_types_version` | `Release.backfill_tx_types/3` |
| `type_counts` | `classify_outputs`, `type_counts` | 7 | `blocks.type_counts_version` | `Release.backfill_tx_types/3` |
| `token_recipients` | `index_tokens` | 3 | `protocol_instances.recipient_version` | `Release.backfill_token_recipients/3` |
| `timelocks` | `index_timelocks` | 1 | `timelocks.version` | `Release.backfill_timelocks/3` |
| `c_files` | `index_c_files` | 2 | `c_files.version` | `Release.backfill_c_files/3` |

Stage versions today: chunk 17, tx 9, block 3.
`GET /api/v1/status/derivations` answers all of these live.

`type_counts` sums the classifier's version with its own, because a block's counts change when the classifier does: a classifier bump marks every block's counts below the version too, and the one backfill re-types the txs and rewrites the counts.
A block is stamped only when every one of its txs is typed at the current version, so `/types` can say exactly which blocks its counts cover.

### Types: a block stamp, and only changed rows written

Every `UPDATE` on `transactions` writes a whole new row version and an entry in every one of its indexes, so a backfill that restamps every row costs as much as rewriting the table.
A classifier bump usually changes the types of very few txs (v3 added `stas`, v4 `hodlocker`), so the tx types backfill writes only the rows whose types change.
Coverage is recorded per block instead, in `blocks.tx_types_version`.

**A tx is typed at version N when its own `tx_types_version` is N, or its block's `tx_types_version` is N.**
Everything that asks "is this tx typed at the current version" reads it that way: the backfill's own picking and its `rows_below_version`, `Steps.TypeCounts` (and so `blocks.type_counts`, `/types` and `TxTypes.Counts`), `Chain.TxPipeline.CatchUp.needed?/1` and `TxTypes.Candidates`.
The "typed" examples on `/types/:id` read blocks by `type_counts`, so they follow.

Why a new column rather than `blocks.type_counts_version`: that stamp is the sum of the classifier's version and `type_counts`'s own, so a bump of the counting step alone would mark every block's txs untyped and send the backfill to reclassify every raw tx.
`blocks.tx_types_version` says one thing, the classifier version of every tx in the block, and `type_counts_version` keeps meaning the counts.

How the backfill uses it:

- A block whose `tx_types_version` is current is skipped without reading its txs.
- In a block below it, each tx whose own stamp is below is classified; a tx whose types differ is written with its types and its own stamp, and a tx whose types match is left as it is.
- Once every picked tx has decoded, the block is stamped, and its counts rewritten.
- A tx that doesn't decode keeps its stamp, and its block can't be stamped, so in that block the unchanged rows get their own stamps instead (usually none).
- `type_counts` at completion stamps `blocks.tx_types_version` too, whenever it stamps `type_counts_version`, and clears both when a tx of the block is untyped.

So `rows_changed` counts the tx rows written (in a dry run, to write), `details.types_changed` the rows whose types change, and `details.blocks_typed` the blocks stamped.
`/api/v1/status/derivations` names the block stamp as `block_stamp` on the `tx_types` derivation.

### Where the stamps are written

- **At ingest** (`Chain.TxIngest.store_chunk/2`): `script_analysis` and `classify_outputs` stamp each tx that decodes, and the pipeline stamps `tallies_version` on every row once all four tally steps ran.
  A tally step that raises leaves the chunk's rows unstamped, so the backfill picks them up.
- **At completion**: `block_totals` stamps `blocks.tallies_version` in the same update that writes the totals, and `type_counts` stamps `blocks.type_counts_version` and `blocks.tx_types_version` when every tx of the block is typed.
- **By a backfill**: every row it picks gets the current version in the same statement that writes its values.
  The tx types backfill is the exception: it writes only the rows whose types change and stamps the block for the rest (above).

A row with a nil stamp (computed before versions existed, or not computed) or an older one is what a backfill picks up.

### When

A tx's tallies date is the row's `updated_at`: set when it was stored, and when the tallies backfill stamps it.
The script analysis backfill never sets `updated_at`.
Moving a tx off an orphaned block after a reorg also sets it (#34), so read the date as "computed on or before".
The tx page shows "Tallies v4 · computed 2026-11-05 · Script analysis v7"; the block page shows "Totals v1".

A backfill run is dated exactly, in `derivation_runs`.

## Every derived field

| Field | Step | Source | Stamp | Cost to compute | Backfill |
| --- | --- | --- | --- | --- | --- |
| `transactions.output_types` | `script_analysis` | raw bytes | `script_analysis_version` | CPU: one decode per tx | `Release.backfill_script_analysis/3` |
| `transactions.protocols` | `script_analysis` | raw bytes | `script_analysis_version` | CPU, same decode | `Release.backfill_script_analysis/3` |
| `transactions.coinbase` | `script_analysis` | raw bytes | `script_analysis_version` | CPU, same decode | `Release.backfill_script_analysis/3` |
| `transactions.output_script_hashes` | `script_analysis` | raw bytes | `script_analysis_version` | CPU: a SHA-256 per output | `Release.backfill_script_analysis/3` |
| `transactions.output_template_hashes` | `script_analysis` | raw bytes | `script_analysis_version` | CPU: a skeleton hash per output | `Release.backfill_script_analysis/3` |
| `transactions.aip_signers` | `script_analysis` | raw bytes | `script_analysis_version` | CPU: signature checks on AIP-tagged txs only | `Release.backfill_script_analysis/3` |
| `transactions.tx_types` | `classify_outputs` | raw bytes, against `types.json` | `tx_types_version` | CPU: one tolerant decode, a pattern match per output | `Release.backfill_tx_types/3` |
| `transactions.total_output_satoshis` | `sats_out` | raw bytes | `tallies_version` | CPU: a byte walk | `Release.backfill_tx_tallies/3` |
| `transactions.burned_satoshis` | `burned` | raw bytes | `tallies_version` | CPU: a byte walk | `Release.backfill_tx_tallies/3` |
| `transactions.total_input_satoshis` | `sats_in` | each input's previous output, stored | `tallies_version` | one indexed lookup per page of txs | `Release.backfill_tx_tallies/3` |
| `transactions.fee_satoshis` | `fee` | sats in and sats out | `tallies_version` | CPU only | `Release.backfill_tx_tallies/3` |
| `blocks.sats_out`, `fees`, `miner_reward`, `subsidy`, `burned`, `fees_verified` | `block_totals` | the block's tx rows | `blocks.tallies_version` | one aggregate on the `block_hash` index | `Release.backfill_tx_tallies/3` |
| `blocks.type_counts` | `type_counts` | the block's `tx_types` | `blocks.type_counts_version` | one aggregate on the `block_hash` index | `Release.backfill_tx_types/3` |
| `spend_index` rows | `record_spends` | the tx's inputs | none yet | one insert per input | none: written at ingest only |
| `protocol_instances` (tokens) | `index_tokens` | BSV-20/21 inscriptions; for a transfer, the token rows its spent outpoints hold | none yet | none for untagged txs; a few indexed lookups per transfer | transfer statuses: `Release.revalidate_token_transfers/1` |
| `parsed_data` `recipient`, `lock`, `cosigner` (tokens) | `index_tokens` | the output's lock, from raw bytes | `recipient_version` | CPU: one decode per tx with a row below the version | `Release.backfill_token_recipients/3` |
| `bitcom_commands` | `index_bitcom` | Bitcom `$` commands | none yet | none for untagged txs | re-indexed by `Release.backfill_script_analysis/3` |
| `bap_records` | `index_bap` | BAP records with a valid AIP signature | `version` | none for a tx with no AIP signer | `Release.backfill_bap/3` |
| `timelocks` | `index_timelocks` | output scripts: 1Sat Lock, CLTV, CSV (`Bitblocks.ScriptLocks`) | `version` | none for a tx whose outputs script analysis typed; a decode for one with an `unknown` output | `Release.backfill_timelocks/3` |
| `c_files` | `index_c_files` | B:// file outputs (`Bitcom.BFile`), their bytes hashed; BCat files assembled from their chunks (`Bitblocks.Bcat`), the whole file hashed | `version` | none for a tx tagged neither `B://` nor BCat; a decode and a sha256 for a B:// tx; one job insert for a BCat head, whose job reads up to 256 chunks and 32 MB on `:derived` | `Release.backfill_c_files/3` |

The tx steps write rows in other tables keyed by txid, so most have versions but no per-row stamp yet.
When one of them changes its output, it gains a stamp column and a backfill in the same change.

`input_txids` and `output_addresses` are extracted from the node's JSON at insert (`TxIngest`), outside the pipeline, and carry no version.

## A version bump triggers a backfill

1. Change the step, bump its `version/0`, and update the tables above (the doc test fails until you do).
2. Deploy.
   New rows are stamped with the new version as they come in, and every older row is now below it.
3. Dry run over the completed range, `0..complete_through` (`Release.sync_status()` prints it), and read the counts.
4. The maintainer approves prod data changes: send them the dry-run output.
5. Apply in ascending height ranges.
   Ascending matters for the tallies: a range's previous outputs must be stored before it.
6. Verify: the dry run over the whole range reports 0 rows below the version.

A backfill picks rows by version, so it is idempotent and resumable.
A rerun after a full apply finds nothing, and a run stopped partway resumes from the rows still below the version.
`force: true` recomputes every row in a range, whatever its stamp.

### The commands

```bash
# Tallies and block totals of completed blocks, dry run, then apply
bin/bitblocks rpc 'Bitblocks.Release.backfill_tx_tallies(0, 10_000)'
bin/bitblocks rpc 'Bitblocks.Release.backfill_tx_tallies(0, 10_000, apply: true)'

# Tallies stamped with sats in unknown, once the txs they spend are stored (#100), dry run, then apply
bin/bitblocks rpc 'Bitblocks.Release.backfill_tx_tallies(944_540, 957_679, revisit_unknown: true)'
bin/bitblocks rpc 'Bitblocks.Release.backfill_tx_tallies(944_540, 957_679, apply: true, revisit_unknown: true)'

# Script analysis of stored txs by block_height, dry run, then apply
bin/bitblocks rpc 'Bitblocks.Release.backfill_script_analysis(0, 10_000)'
bin/bitblocks rpc 'Bitblocks.Release.backfill_script_analysis(0, 10_000, apply: true)'

# Transaction types of completed blocks, and their per-block counts (#49)
bin/bitblocks rpc 'Bitblocks.Release.backfill_tx_types(0, 10_000)'
bin/bitblocks rpc 'Bitblocks.Release.backfill_tx_types(0, 10_000, apply: true)'

# Who holds each token output (#69), dry run, then apply
bin/bitblocks rpc 'Bitblocks.Release.backfill_token_recipients(0, 980_000)'
bin/bitblocks rpc 'Bitblocks.Release.backfill_token_recipients(0, 980_000, apply: true)'

# Script time locks into the timelocks table (#76), dry run, then apply; inserts only
bin/bitblocks rpc 'Bitblocks.Release.backfill_timelocks(0, 980_000)'
bin/bitblocks rpc 'Bitblocks.Release.start_backfill("timelocks", 0, 980_000, apply: true)'

# The C:// index of B:// and BCat files (#147, #155), dry run, then apply; writes c_files and c_file_misses only
bin/bitblocks rpc 'Bitblocks.Release.backfill_c_files(0, 400_000)'
bin/bitblocks rpc 'Bitblocks.Release.backfill_c_files(0, 400_000, apply: true)'
bin/bitblocks rpc 'Bitblocks.Release.c_files_status()'

# The runs, newest first
bin/bitblocks rpc 'Bitblocks.Release.derivation_runs()'
```

`Release.analyze_transactions/1` still works: it applies script analysis over every stored tx, paged by id, and records its run.

### Bounded batches

- The tallies backfill walks completed blocks in height order, `block_batch` (100) at a time, and each block's txs by id, `tx_batch` (1,000) at a time.
- The tx types backfill walks completed blocks the same way, `block_batch` (100) at a time, each block's txs by id, `tx_batch` (1,000) at a time.
- The script analysis backfill walks the stored blocks in the range, `block_batch` (100) at a time, and each block's txs on the `block_hash` index, paged by id, `batch_size` (500) at a time.
  It selects through the block because older rows have a NULL `block_height`, and it fills that column on each row it writes.
- Each page is one short transaction under `SET LOCAL statement_timeout` (`statement_timeout_ms`, default 60,000).
- A page also stops at `:derivation_page_raw_bytes` of raw (64 MB; `page_raw_bytes:`), or one tx larger than that, whatever `tx_batch` says (https://github.com/afomi/bitblocks/issues/123).
  The page reads each row's size first and then only the raw it needs (`Derivations.fill_raw/2`), and collects the job's garbage before each page, so the last page's bytes don't linger.
  The tallies, tx types, script analysis and time locks backfills page this way.
- After each page it writes, it sleeps `pause_ms` (default 50, `config :bitblocks, :derivation_pause_ms`).
  Most updates on `transactions` are not HOT (the table carries many indexes, and pages are full), so each one leaves a dead tuple per index; the pause lets autovacuum keep up.
  Raise it if tip sync slows, or lower `tx_batch`.

### Cost

The tallies backfill reads every tx row in its range once, for the block sums, but reads raw bytes only for the rows it picks.
So a rerun over a finished range costs one index scan per block and no raw reads.
The script analysis backfill reads only the rows below the version, on the `script_analysis_version` and `block_height` indexes.
The tx types backfill skips a block stamped at the version without reading its txs; in any other block it reads every tx row's stamp, and raw bytes only for the rows below the version; on the dev DB, typing all 7,647 txs (412 MB of hex) takes 2.7 s of CPU.
It writes only the rows whose types change, plus one row per block.
Neither needs a new index on `transactions`.

## `derivation_runs`

Every backfill run writes one row, dry runs included (`Bitblocks.Derivations.Run`, migration `20261105100002_create_derivation_runs`):

| Column | Meaning |
| --- | --- |
| `derivation` | `tallies`, `script_analysis`, `tx_types`, `tx_steps`, `tx_size`, `bap`, `token_recipients`, `timelocks` or `c_files` |
| `version` | the version the run brought rows up to |
| `from_height`, `to_height` | the inclusive height range; nil for a run over every stored tx |
| `applied` | false for a dry run |
| `rows_examined` | rows the run read |
| `rows_changed` | rows it stamped, or in a dry run would stamp; for tx types, the tx rows it wrote (only those whose types change, see above) |
| `rows_below_version` | rows in the range still below the version when it finished: 0 for a complete applied run |
| `blocks_examined` | blocks it walked (tallies) |
| `details` | per-derivation counts: `values_changed`, `sats_in_unknown`, `blocks_changed`, `revisited`, `filled`, `still_unknown` (with `revisit_unknown: true`), `blocks_below_version`, `unverified`; `undecodable` for script analysis; `types_changed`, `undecodable`, `blocks_typed`, `blocks_changed`, `blocks_below_version` for tx types; `recipients_filled`, `cosign`, `unknown_lock`, `no_raw` for token recipients; `locks_found`, `one_sat_lock`, `cltv`, `csv`, `enforced`, `conditional`, `no_raw` for time locks |
| `outcome` | `running`, `ok`, `partial`, `failed`, `halted` or `abandoned` |
| `error` | what stopped a partial or failed run |
| `command` | the command as typed |
| `chain_id` | the backfill chain that ran this range; nil for a run started by hand |
| `started_at`, `finished_at` | when it ran |

`running` means in flight, or the process died before finishing.
`partial` means an error stopped it after at least one batch: those batches stay applied, and a rerun picks up the rest.
`failed` means it stopped before finishing any batch.
`halted` means its node was shutting down and it stopped cleanly at a batch boundary: those batches stay applied, and its backfill chain carries on after the checkpoint (see Backfill chains).
`abandoned` means it was `running` when its process died (a deploy restart, say) and an operator closed it: its applied batches stay applied, and a rerun of the range picks up the rest.
A block that completes over rows stored by an earlier sync gets a catch-up job (`Chain.TxPipeline.CatchUp`, queue `:derived`): the sync skips a stored txid, so those rows never meet the chunk steps, and the job runs the backfills over that one block, with no run record.
`Release.backfill_tx_steps/3` does the same for the `:tx` steps over a range, on rows that never recorded a spend (derivation `tx_steps`, stamped by no column; run script analysis over the range first).
Close such runs by id, dry run first, with `bin/bitblocks rpc 'Bitblocks.Release.close_abandoned_derivation_runs(ids: [1, 2])'`, then `bin/bitblocks rpc 'Bitblocks.Release.close_abandoned_derivation_runs([ids: [1, 2]], apply: true)'`; `started_before: ~U[2026-11-05 00:00:00Z]` names them by start time instead.

Read them with `Release.derivation_runs/1`, or `GET /api/v1/status/derivations` (the latest 20, with each error cut to its first line and any URL or IP address removed).

## Backfill chains

A backfill can run as a chain of Oban jobs, one range at a time, so it needs no open connection and carries on across a deploy (`Bitblocks.BackfillChains`, `Workers.BackfillChainWorker`, queue `:backfills`).
Each range is an ordinary backfill run with its own `derivation_runs` row, so the checks below read the same.

```bash
# Dry run first; the counts stay in derivation_runs, so they survive a restart
bin/bitblocks rpc 'Bitblocks.Release.start_backfill("tx_steps", 0, 180_830)'
bin/bitblocks rpc 'Bitblocks.Release.backfill_status(1)'
bin/bitblocks rpc 'Bitblocks.Release.start_backfill("tx_steps", 0, 180_830, apply: true)'

# Every stored tx, by id
bin/bitblocks rpc 'Bitblocks.Release.start_tx_sizes_backfill(apply: true)'

# Block objects in the tx store for completed blocks without one (docs/TX_STORAGE.md)
bin/bitblocks rpc 'Bitblocks.Release.start_backfill("block_objects", 0, 366_000, apply: true)'

bin/bitblocks rpc 'Bitblocks.Release.backfill_status()'
bin/bitblocks rpc 'Bitblocks.Release.pause_backfill(1)'
bin/bitblocks rpc 'Bitblocks.Release.resume_backfill(1)'
bin/bitblocks rpc 'Bitblocks.Release.cancel_backfill(1)'
```

One job takes `step:` of the range: 10,000 heights or 1,000,000 ids.
A pause or cancel lands when the range in flight finishes.
Each derivation has one active chain at a time, so a second start is refused.

**The checkpoint.**
After each batch the job saves `checkpoint_height` on the chain row, in the same update as the heartbeat: the highest height (tx id for `tx_size`) whose batch is committed.
The run's counts so far go into its `derivation_runs` row in the same transaction.
A job that takes a range with a checkpoint inside it starts at the checkpoint plus one, after a hand-off, a crash or a Lifeline rescue alike.
Moving `next_from` on to the next range clears it.
`token_recipients` pages by instance id rather than height, so it has no checkpoint: it starts its range over, and rows already at the version drop out.

**Bounded batches** (https://github.com/afomi/bitblocks/issues/115).
A batch is what a deploy waits for, so `Bitblocks.Derivations` keeps each one near `:derivation_batch_ms` (20 s; `batch_ms:` on a chain).
Each batch has a deadline, checked between blocks and between the committed pages of a block.
How many blocks a batch reads and how many txs a page takes are sized from the last one: over the target, at least halve; under half of it, grow by a quarter; in between, hold.
Pages aim at `:derivation_page_ms` (2 s; `page_ms:`), and neither size goes above the configured `block_batch` or `tx_batch`.
`tx_steps`, `script_analysis`, `timelocks` and `bap` also stop inside a dense block: the checkpoint is then `checkpoint_height` with `checkpoint_tx_id`, and the next job resumes inside that block, after that tx.
`tallies` and `tx_types` sum or stamp a block whole, so their batches end between blocks only.
A halted run's `to_height` is the last block it finished whole (the block before the checkpoint's, when it stopped inside one), or nil when it finished none, so the runs of a range tile it with no overlap and no gap.

**Rolling the code back.**
Code older than https://github.com/afomi/bitblocks/pull/119 ignores `checkpoint_tx_id` and would skip the rest of that block.
Before deploying such code, run:

```sql
UPDATE derivation_chains
SET checkpoint_height = checkpoint_height - 1, checkpoint_tx_id = NULL
WHERE checkpoint_tx_id IS NOT NULL;
```

The chain then redoes that block from its start, and redoing it writes nothing new (docs/RESTORE.md, section 4).

**Across a deploy.**
On SIGTERM, `Bitblocks.Application.prep_stop/1` sets `Bitblocks.Shutdown` before the supervision tree stops, so the flag is up for all of Oban's 60 s `shutdown_grace_period`.
The batch in flight ends after the page it is on.
The job then stops: its run reads `halted`, with `to_height` cut to the checkpoint, the heartbeat is cleared, `handed_off_at` is stamped, and the job snoozes for 5 seconds.
It is never left `executing` for Lifeline, so the other node, or the new one, takes the range within seconds, from the checkpoint.
A job that starts on a node already stopping snoozes the same way.
A `token_recipients` dry run doesn't hand off, since a rerun would count its rows again; it takes the crash path below.

**The watchdog.**
A single page, statement or streamed block can still outlast the window, so the backfill runs in a runner process the job links and waits on.
45 s after the flag (`:backfill_watchdog_ms`), the job kills the runner, which rolls its open transaction back: only the runner ever sends a COMMIT, and the pool disconnects a dead holder's connection.
Postgrex's disconnect cancels the statement in flight and closes the session, so its locks are freed at once.
As a second line, the job cancels a statement still running in that same transaction itself, and its log line says which it found.
Then it hands off at the last committed checkpoint as above; the run reads `halted` with an error naming the watchdog.
Writes the stopped batch committed after its last checkpoint stay applied and are not redone, though their counts are lost.
`BackfillChains`'s moduledoc has the mechanism in full.

**Across a crash.**
A job on a node that dies outright takes its runner with it.
Only the batch in flight is lost: the checkpoint never moves past work that wasn't committed.
The heartbeat goes stale after 15 minutes, one copy claims the range (one conditional update), closes the dead run as `abandoned`, and carries on from the checkpoint.

**The counts.**
Each run's counts stop at its checkpoint, and the next run of the range starts after it, so the status sums every finished run (`ok`, `halted`, `partial`, `abandoned`) and counts the range once.
A run abandoned before checkpoints existed holds zeros, and its range reran in full.
`backfill_status(id)` shows the checkpoint of the range in flight and when the chain last handed off.

**A range longer than 30 minutes.**
Lifeline also rescues a job that is still alive, so a process linked to the job beats `heartbeat_at` on the chain every minute, and each batch beats it too.
A rescued copy that finds a beat under 15 minutes old snoozes, and stops once `next_from` has moved on.

**When a range keeps failing.**
A range that errors is retried with a growing wait, up to 20 attempts, which restarts also spend.
Then the chain reads `failed`, with the error, and `resume_backfill/1` carries on from the same range, after its checkpoint.
`rows_below_version` is the check.

## Verifying a backfill

Each run ends by printing, and recording, the rows it changed and the rows still below the version in its range.

```
APPLIED: tx tallies for completed blocks 0..10000, v4, derivation run #12
  ...
  0 transaction(s) and 0 block(s) below the version in the range
  outcome: ok
```

The acceptance check is a fresh dry run over the whole range: it must report 0 transactions and 0 blocks below the version, with outcome ok.
Then `Release.derivation_runs()` shows that dry run as the latest, with `below version 0`.

Two kinds of row are stamped without a full answer, by design:

- A tx whose sats in is unknown (a previous output isn't stored) is stamped: the version computed it as unknown from what was stored.
  The run counts these under `sats_in_unknown`, and its fee and its block's `fees` and `fees_verified` stay nil.
  A plain run never picks it again, since it is at the version; a revisit run does (below).
- A tx that doesn't decode keeps its old script analysis stamp, so it stays below the version; the run counts these under `undecodable`.
  So the script analysis acceptance check is rows below the version equal to `undecodable`, every one of them a decode failure.
  These are real txs whose scripts `BSV.Tx.from_binary` can't parse as opcodes (on dev, 6 of 4,527, all `:decode_raised`); an analyzer that reads outputs by bytes would stamp them, with a version bump.
- A token output under a lock that names no address is stamped with `lock: "other"`: the version computed it as unknown, and the run counts these under `unknown_lock`.
  A token output whose tx can't be read keeps its old stamp and counts under `no_raw`, so the acceptance check for token recipients is rows below the version equal to `no_raw`.

### Revisiting sats in unknown

A range above `complete_through` spends from blocks the sync hasn't stored yet, so a tallies run there stamps many rows with sats in unknown (the dry run over 944,540..957,679 counted 1,082,474).
Run it again with `revisit_unknown: true` after the sync passes the range those rows spend from; a dry run's `filled` count says whether it has.
It also picks the rows stamped at exactly the current version whose `total_input_satoshis` is nil and that aren't coinbases, recomputes them from what is stored now, and writes the ones it now knows (`filled`).
A row whose previous tx still isn't stored is left exactly as it was, values and stamp (`still_unknown`); `revisited` is the two together.
A block is rewritten when any of its rows filled, or when its `fees` is nil though every one of its rows now has a fee.
It walks the same rows as a plain run, block by block on the `block_hash` index, under the same statement timeout, and needs no new index.
What it adds is a raw read and a previous-output lookup for every row with sats in unknown in the range, on every such run, so it is an option rather than the default.
A row stamped by a newer version (old code running during a rolling deploy, or after a rollback) is left alone, so a revisit never lowers a stamp.
Dry run first, as always, and apply when `filled` is worth it.
`start_backfill("tallies", from, to, revisit_unknown: true, apply: true)` runs it as a chain.
`force: true` recomputes them too, along with every other row in the range.
