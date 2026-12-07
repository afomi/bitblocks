# Docs Index

Entry point for `docs/`.
Docs fall into three categories.
**Current system** docs describe implemented, verifiable behavior — when they disagree with the code, the code wins and the doc should be fixed.
**Design & vision** docs are aspirational: proposals, product framing, and future architecture that is not (or only partially) built — do not treat them as descriptions of the running system.
**Protocol references** are background material on Bitcoin/BSV formats and external ecosystems, independent of what bitblocks implements.
Docs marked *(mixed)* are mostly aspirational but contain sections that accurately describe current code; the note says which.

## Current system

- `../DESIGN.md` — the site's design rules: light by default with `dark:` variants, dark backgrounds only for three.js scenes, AA colour pairs, the beta badge, HEEx markup style.
- `SYSTEM_ARCHITECTURE.md` — background services, job queues, and async work that keep the index in sync.
- `SYNCING.md` — single source of truth for how Bitblocks syncs the chain (code-authoritative).
- `SYNC_PIPELINE.md` — process map of the running sync pipeline.
- `INDEXES.md` — which indexes on `transactions` the code reads, the GIN indexes ready to drop, what reads instead, and the drop SQL for infra.
- `DERIVED_DATA.md` — ingested data vs derived metadata: every derived field with its step, version, cost and backfill; the per-row version stamps; the `derivation_runs` record; and how to verify a backfill.
- `TX_PIPELINE.md` — what happens after a tx comes in: the ordered steps of `Chain.TxPipeline` (analysis, sats in and out, fee, burned, spends, tokens, Bitcom, block totals), the read-time facts, and how to add a step.
- `NODE_OPERATIONS.md` — what bitblocks needs from the SV node, and a runbook for one; the production box itself is in `~/workspace/docker-bitcoinsv/CLAUDE.md`, "Production box".
- `PERFORMANCE.md` — RPC- and HTTP-layer optimizations under the sync jobs.
- `MEMORY_OPTIMIZATION.md` — diagnosing and fixing BEAM memory pressure in the running app.
- `LARGE_BLOCKS.md` — handling multi-million-tx blocks and hundreds-of-MB RPC responses.
- `blog/` — dated articles for readers outside the team; `blog/2026-11-12-big-blocks-big-transactions.md` is how block 971,525 (146 MB, 367 txs) stuck the donation scan and what reading BSV at its real size takes (#66).
- `LARGE_SCALE_DB.md` — running Bitblocks against a 20TB+ PostgreSQL database.
- `STORAGE_PLAN.md` — updated at the stop (2026-12-06): what fills the database per tx, measured at 600,000; size at full tip; what moves out of Postgres; the restart in the new shape and the decisions before the sync resumes; the read-only SQL behind the numbers.
- `SPIN_DOWN.md` — the pause after block 600,000: the public-artifacts export (`scripts/export_public_artifacts.sh`) and its `archive-600000` release, the static placeholder page (`priv/static/hold/index.html`, final 2026-12-03), how infra serves it, and switching back.
- `RESTORE.md` — the archive and restore runbook (https://github.com/afomi/bitblocks/issues/55): what an archive holds, rehearsing a restore into a throwaway RDS instance, `Release.restore_check/1` to compare it with the source, teardown, the final archive, bringing it back, its cost and time, and section 6, restoring from the spin-down's dump (the hold since December 2026).
- `IP_BLOCKING.md` — blocking abusive IPs, including the auto-ban feature.
- `MERKLE_PROOFS.md` — the `/api/v1/txs/:txid/proof` endpoint and `MerkleVerifier` internals.
- `INTEROP_KIT.md` — the interoperability kit: open test vectors at `/interop/vectors/v1.json`, the check page, what a sender and receiver do, and the known gaps.
- `THREAT-MODEL.md` — Microsoft-SDL threat model for the public-facing explorer/indexer; most controls are implemented (see BACKLOG Completed → Security).
- `USAGE_METERING.md` — usage metering (#61): requests, response bytes, database time and upstream calls by caller and endpoint class, rolled up hourly, read with `Release.usage_report/1`, `/usage` and `GET /api/v1/usage`; measured, nobody charged.
- `SITEMAP.md` — all routes, grouped by access level and function.
- `field-notes/` — dated, single-claim research notes from reading the chain with Bitblocks (see its README).
- `WOC_USE.md` — WhatsOnChain as a raw-tx source only: the rule, collection tracing from our own spend index, every other WhatsOnChain use with what our index would answer instead, and the tracked-outputs proposal.
- `BSV20_TOKENS.md` — the implemented BSV-20/BSV-21 token indexer (read side of the DEX).
- `BAP.md` — the BAP identity index (#32): the rules for valid, accepted, rotation and newest, and how to read it.
- `BITCOM.md` — the live Bitcom registry: command log, tiers, `/bitcom` pages, JSON export.
- `CHAIN_SCRUBBER.md` — the admin three.js chain scrubber (#48): tile pyramid, rollup rules, measured budget, rest read, loss annotations, ops commands.
- `TX_STORAGE.md` — proposal: every tx in the CDN packed by block, metadata for every tx in Postgres, raw bytes in the row only up to a size threshold.
- `TX_FLOW.md` — the admin transaction flow space (`/tx-graph`): fixed placement, the playhead, the flow payload; and chain annotations (`/annotations`, `/api/v1/annotations`).
- `DONATION_ADDRESS.md` — bitblocks' BSV donation address: derivation (wallet, new hardened account), xpub verification, spending rules.
- `ORDER_BOOK_PROTOCOL.md` — the Open Order Book protocol spec and its implemented indexing/query surface.
- `MINING_PROXY.md` — the Elixir block-template server; written as a design doc but the steps are implemented (`Bitblocks.MiningProxy`, `getblocktemplate`, `/api/v1/mining/*`).
- `OBSERVATIONS.md` — dated snapshot (2026-03-28) of observations, challenges, and opportunities across bitblocks/qart.
- `REFACTORING_SUMMARY.md` — record of a past DRY refactoring pass.
- `SUMMARY.md` — record of a past enhancement session (telemetry, monitoring, etc.).
- `IMAGE_PROMPTS.md` — prompts used to generate the illustrations in `priv/static/images/`.

## Design & vision (aspirational)

- `BSV_402.md` — design (2026-11-23): paying Bitblocks in satoshis per request, BRC-121 adopted as is and carried in x402's BSV `exact` envelope beside USDC; the flow, what each side keeps, seams, attack vectors, test vectors and the build plan.
- `ACCOUNT_MODEL.md` — account-based model over the UTXO ledger: indexer-level account views (Layer 1) plus sCrypt/OP_PUSH_TX stateful covenants (Layer 2), aimed at Ethereum-developer DX.
- `ADOPTION_SPECTRUM.md` — framework for ledger use cases from Pay to Prove and what each means for an explorer.
- `BITBLOCK.md` — vision: a "Bitblock" as a filtered chain instance (same codebase, subset database, git-like sparse checkout).
- `CAPABILITIES_AND_SERVICES.md` — design notes on on-chain data services, anchored in git mechanics and Unix philosophy.
- `CHAIN_LENS.md` — the lens pattern: full chain + filter = subset chain, with time↔height translation.
- `COMPOSABLE_PRIMITIVES.md` — maps Bitcoin's primitives (keypair, outpoint, scripts, covenants) toward a composition-first interface paradigm.
- `COMPOSABLE_STREAMS.md` — schema-named domain-object streams: define, write (qart), index (bitblocks), subscribe.
- `ELECTION_DOGFOOD.md` — an election anyone can recount: the Public Blockchain Association's board vote, then Modular City's; records, counting rule, static archive (https://github.com/afomi/bitblocks/issues/140).
- `CUSTOM_INDEXING.md` — *(mixed)* accurate on the current parsing pipeline (`TransactionParser`, `ProtocolRegistry`, `ProtocolParser`); aspirational on schema-driven views as a paid product.
- `DATA_DICTIONARY_SPEC.md` — proposed versioned catalog of transaction/script/envelope formats backed by on-chain examples; derivative of transaction-pack definitions (content-hash keyed).
- `USE_CASES.md` — draft use cases for Bitblocks as full-chain support for other applications: application registry, cross-app identity UX, and hydration (initial + ongoing).
- `MANAGED_SERVICES.md` — prototype scenario for shared managed projections (hosted filter + hydrate/follow/webhook) over the full index; four portfolio tenants mapped to Planaria use cases.
- `OPS_API_AND_MCP.md` — proposal: one `Bitblocks.Ops` context behind a public status endpoint, an operator API and MCP, a developer MCP and lag alerts; for operators, developers, support and sales.
- `TYPING_PIPELINE.md` — plan: full coverage, then strong typing in batches, with exact first-seen heights and adoption curves (#49, #50, #51).
- `DATA_MANAGEMENT_CONSIDERATIONS.md` — proposal for tiered, importable chain dataset packs instead of full local sync.
- `EVENT_DRIVEN_OBJECT_ORIENTED_BITCOIN.md` — sketch for representing CRUD actions as immutable Bitcoin events (Bitcom + AIP + schemas).
- `NEXT_GEN_BLOCK_EXPLORER.md` — works backward from a 2032-scale explorer: intent-centric, entity-centric, operational intelligence.
- `PAYMENT_CHANNELS.md` — charging satoshis per API request via off-chain payment channels.
- `PROVENANCE.md` — on-chain attribution for AI training data: hash vs body vs identity trade-offs, pseudonymous authorship, training-run manifests, and where credit/compensation calculation actually happens.
- `REUSABLE_SCRIPTS.md` — content-addressed script functions: store once, reference by hash, verify at spend time.
- `TX_CDN.md` — the chain as an immutable, content-addressed CDN origin with zero cache invalidation.
- `TX_METADATA.md` — *(mixed)* the layered tx-metadata model behind the Progressive TX Metadata work; its phase status table is stale (all six phases have since shipped — see BACKLOG Completed).
- `UNWRITER_SYNTHESIS.md` — lessons from _unwriter's Unix-philosophy stack (TXO/BOB, Bitquery, tape) applied as feedback to Bitblocks.
- `UNWRITER_APPS.md` — table of every app on [unwriter.net](https://unwriter.net/) mapped to Bitblocks terminology (filter / map / hydrate / follow), plus core stack pieces the unofficial timeline omits.
- `VALIDATION_ORACLES.md` — off-chain validation with signed attestations enforced by on-chain covenants.

## Protocol references

- `BITCOIN_URL.md` — Bitcoin URI schemes for payments and QR-code point-of-sale flows across chains.
- `OUTPOINT.md` — the `<txid>_<vout>` outpoint format and how inputs reference outputs.
- `EXTERNAL_APIS.md` — live-probed reference of WhatsOnChain and GorillaPool API shapes to guide Bitblocks' own API.
- `MINING.md` — how BSV mining works and the template/hashing split architecture (background for the mining proxy).
- `NODE_MODES.md` — archival, pruned, SPV, and the other node postures, with fully synced treated as a tip state rather than a disk mode.
- `OP_PUSH_TX.md` — the sighash-preimage technique that lets a locking script inspect and constrain its spending transaction; intermediate-level, for developers and designers.
- `SCRIPT_RUNTIME.md` — the script execution model from first principles (stack machine, predicate-not-program) and BSV's introspection/meta-programming capabilities across three scopes: within a tx, across existing txs, in the mempool; written for readers from OOP/FP/logic-programming backgrounds, with intuition pumps.
- `SPV_TUTORIAL.md` — Simplified Payment Verification from whitepaper §8 up: what it is, the four ingredients, a worked payment example, obvious and non-obvious uses (proof-carrying payments/BEEF, in-script SPV, portable receipts), and the failure/misuse/abuse catalog.
- `LINEAGE_PROOF_WALKTHROUGH.md` — opcode-level walkthrough of an inductive token lineage proof (backtrace covenant): stack traces for each stage, forgery analysis, the recursion tax, and the symmetry with bitblocks' indexer-enforced BSV-20 validation.
- `PSBT_FOR_DESIGNERS.md` — PSBTs explained in product terms for designers.
- `PSBT_VISUAL_PATTERNS.md` — visual metaphors and trust affordances for PSBT workflows.
- `VAPOR_TIMESTAMP_NOTES.md` — visual reference for the Vapor node cooperative timestamping flow.

## Other

- `bitblocks.tldr` — tldraw canvas (diagram source), not a prose doc.
