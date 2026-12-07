# Ops API and MCP — proposal

Status: proposal (2026-11-03), with the operator API and its MCP tools built (#50).
Nothing here is built unless it names an existing module, route or function.

Short answer: yes, Bitblocks would benefit from both, built in a set order.
First, one operations context in Elixir that returns data instead of printing it.
Then a public status endpoint, an operator API and an MCP server, all on top of that one context.
Each audience (operators, developers, support, sales) gets a different slice of the same facts.

---

## Why now

Our own BSV node was down from about 2026-07-10 until 2026-11-03.
Nobody was told.
The tip sat at 957,301 while the public chain moved to about 973,960, and we found out from a side note in an unrelated infra handoff.
Everything we needed to see it was already in the database: `max(height)`, the newest block's `inserted_at`, and failed fetches.

How we operate today:
- Each change goes through `bin/bitblocks rpc 'Bitblocks.Release.…'`, which is run inside AWS by the infra session, with the maintainer's approval.
- Results come back as printed text inside a handoff file.
- Oban prunes completed jobs after 60 seconds, so cron history is gone before anyone looks.
- The only alert we send is the reorg email (`Bitblocks.Notifications.reorg_alert/3`).

That works for rare, deliberate changes.
It doesn't work for questions we should be able to answer at any moment: is it healthy, how current is it, what's missing, who is using it.

---

## Principle: one context, many faces

This follows the CLI-first rule: the context API comes first, and every surface sits on top of it.

```
Bitblocks.Ops (structured data, tested)
├── bin/bitblocks rpc            operators, today's path, unchanged
├── /api/v1/status               public: anyone, no key
├── /api/v1/ops/*                operator API: admin-scoped key
├── MCP server (operator)        Claude sessions, infra agent, the maintainer
├── MCP server (chain data)     developers building on Bitblocks
└── alerts (SES email)           push, so nobody has to ask
```

`Bitblocks.Release` already holds the operations: `status`, `sync_status`, `gaps`, `audit_completeness`, `tx_store_check`, `chain_tiles_status`, `collection_sync_status`, `create_api_key` and more.
Most of them print text.
The first step is to move what they compute into `Bitblocks.Ops` and return maps; `Release` keeps printing, by formatting those maps.
Then every surface tells the same story, and tests cover the facts once.

Every write operation is recorded as a command (who, what, arguments, result), in line with the command-first rule.
That record is also the audit log.

---

## Audience 1: operators

Today that's the maintainer and the infra session.
Tomorrow, any Claude session that touches Bitblocks.

**Read tools** (safe; ship first):

| Tool | Answers |
|---|---|
| `health` | Is the node reachable, and its height against the public tip and ours? |
| `coverage` | Header gaps, blocks by `sync_state`, blocks where stored txs < `num_tx`, completeness above 600k (#1) |
| `sources` | Which source is active (our node, PublicNode, WhatsOnChain), recent rate-limit hits, fallback use |
| `queues` | Oban lanes: running, scheduled, retryable, discarded, with a few hours of history |
| `failed_blocks` | Blocks that hit the retry limit, with their last error |
| `projection_status` | Per-tenant lag and readiness (already at `/api/v1/projections/:id/status`) |
| `collections` | Trace state counts per collection (`current`, `unknown`, `ended`) |
| `chain_tiles` | Last build, tip height, stale tiles |

**Write tools** (gated; ship second):

| Tool | Wraps |
|---|---|
| `set_concurrency(n)` | `Sync.set_concurrency/1` (clamped to `Sync.concurrency_limit/0`) |
| `sync_headers(from, to)` | `Release.sync_headers/2` |
| `build_chain_tiles(mode)` | `Release.build_chain_tiles/0` |
| `sync_collection(id)` | `Release.sync_ordinal_collection/1` |

Rules for write tools:
- A dry run is the default: the tool says what it would enqueue, and a second call with `confirm: true` does it.
- Writes are rate-limited, and anything that touches more than a set number of blocks needs the maintainer's approval.
- Every write is recorded as a command.
- No raw RPC passthrough and no SQL.
  The node's credentials and the database stay behind named operations.

What this changes: today's incident becomes one `health` call, or one alert email.
An infra handoff shrinks from "run these five commands and paste the output" to "call `coverage` and act on it".

---

## Audience 2: developers (devux)

Developers want to build on chain data without running a node, and the API already covers much of that.
An MCP server over the **public** API lets them work with it from their editor or agent:

- `get_tx`, `get_block`, `merkle_proof`: wrap existing `/api/v1` routes.
- `decode_script`, `match_template`: wrap `/api/v1/script/*`.
- `outpoint_kind`: "is this an ordinal or a token?", from `/api/v1/outpoints/:txid/:vout`.
- `collection_item`: membership and ownership, from `/api/v1/collections/*`.
- `token`, `token_holders`, `address_tokens`: wrap `/api/v1/tokens/*` and `/api/v1/addresses/:address/tokens`.
- `projection_hydrate`, `projection_status`: for managed-service tenants (`MANAGED_SERVICES.md`).
- `tx_type` (next): uses the planned `/types` resource, once every tx is typed.

This server is a separate thing from the operator server, with a separate key scope.
It only reads, uses the caller's own API key and budget, and is safe to publish.

Developers also need a public, honest answer to "how current is this data?".
`/api/v1/status` should report the tip height, `indexed_through_height`, lag in blocks, completeness above 600k, and the time of the last block insert.
That one endpoint would have shown the node outage to anyone who looked.

---

## Audience 3: customer support

Support questions we can already expect:
- "Why do I get 429s?"
- "Why is my projection behind?"
- "Why does this item say `unknown`?"
- "Is this tx missing, or just not indexed yet?"

Support tools (operator scope, read-only):

| Tool | Answers |
|---|---|
| `key_usage(prefix)` | Requests, 429s and errors per key over time (needs per-key counters, which don't exist yet) |
| `explain_tx(txid)` | Indexed or not, in which block, that block's sync state, and why if it's missing |
| `explain_item(collection, outpoint)` | Trace state, last checked, last error (WhatsOnChain 500, ended, open doubt) |
| `projection_status(id)` | Lag, backfill progress, the snapshot cursor |

Each answer should be short enough to paste into a reply, with a link to the matching public page.
Answers should say what is known, what isn't, and when it will be.

---

## Audience 4: sales

Bitblocks sells freshness, completeness and proof, not storage.
The same facts back a sales conversation:

- **Coverage as a claim:** "Every block from genesis to tip, every tx above 600k, each txid list checked against its merkleroot."
  `coverage` and the audit make that a number, not a promise.
- **A status page with history:** uptime and lag over 90 days is what a prospect checks before signing.
  That needs the history we currently prune away.
- **Usage per tenant:** `key_usage` rolled up per month is the basis for pricing and for knowing when to upgrade someone.
- **Prospect demos:** with the developer MCP server, a prospect's own agent can query their data in minutes.
- **Managed services:** a projection's status and lag become the SLA terms (`MANAGED_SERVICES.md`).

---

## Alerts (the piece that would have caught this)

Asking is not enough; Bitblocks should say when something is wrong.
These go through the existing mailer (`Bitblocks.Notifications`, SES):

- Tip lag over N blocks for M minutes (for example, 6 blocks for 60 minutes).
- Node unreachable for M minutes.
- New blocks reaching `failed`.
- A source falling back from our node to a public one.
- A projection's lag over its limit.

Each alert names the `Ops` call that explains it.

### What `/api/v1/status` reports today

`Bitblocks.Ops.health/0` backs the endpoint and the alert cron (`OpsAlertWorker`, every five minutes, each problem emailed at most every six hours).
The same cron emails when the database passes 700 GB (`Ops.alert_db_size/1`, `:db_size_alarm_gb`); size is not part of `health`, so it never changes the public status.
It reads cached state only: the /syncing snapshot, the node info cache and our newest header row.

- `index.tip` is our newest header; `index.complete_through` is the promise from docs/SYNCING.md.
- `index.latest_block_at` is when our newest header row landed; `index.last_completed_at` is when the newest block reached `completed`.
- `node.blocks` is what the node has validated; `node.headers` is what it has heard of, and can run far ahead while it catches up.
- `lag.index_behind_node` is `node.blocks` minus `index.tip`: our header sync follows the node's validated chain, so that is the gap we can close.
- `lag.node_behind_network` is the public tip minus `node.blocks`, how far the node itself trails the network.
  `lag.node_headers_behind_network` is the same against `node.headers`.
- While the node is warming up ("Loading block index...", "Verifying blocks..."), `node.state` is `warming_up`, `node.message` says why, and the node's counts and lags are null rather than guessed.

`index_stalled` means no progress for an hour while there is work to do, and `index.stalled` says which kind:

- `headers`: our newest header is more than 6 blocks behind `node.blocks`, and no header has landed for an hour.
- `blocks`: blocks above `complete_through` wait, none has completed for an hour, and no block job is working on a block without failures.
  A single large block can take longer than an hour, so a clean job in progress counts as progress; a failing block also sends its own email (`Notifications.sync_stall_alert/3`).

A node catching up, with its headers far ahead of its blocks, is not a stall on our side while blocks keep completing.

`sync_paused` (with `index.paused: true`) means an admin paused the loop on /syncing (docs/SYNCING.md); it replaces `index_stalled` and sends no email.
`index.failed` counts blocks in `failed`, each retrying; nothing is parked.

/syncing and /status lead with the same answer in one paragraph (`BitblocksWeb.HealthLine`), so the pages, this endpoint and the alert emails agree.

---

## The operator API

Built for #50, so a session with no production shell can see for itself.
Read-only, for an API key holding the `ops_read` scope.

| Tool (MCP) | Endpoint | Answers | From |
|---|---|---|---|
| `sync_live` | `GET /api/v1/ops/sync` | Leader, worker slots, each block's stage and retries, the lowest failed blocks with their reasons, node load | `Ops.sync_live/0` |
| `block` | `GET /api/v1/ops/blocks/:height` | One block's story: header, `num_tx` against `stored_txs`, sync state and error, live job, last fetch, reorgs at that height | `Ops.block/1` |
| `node` | `GET /api/v1/ops/node` | State, height and headers, RPC and REST latency, our load | `Ops.node_report/0` |
| `errors` | `GET /api/v1/ops/errors?limit=` | Recent error log lines on this node, newest first | `Ops.errors/1` |

**The key.**
No key is a 401, a key without the scope is a 403, and a signed-in session doesn't count.
Keys hold no scopes by default, so no existing key gained this one.
Make a key on your own machine and register only its hash, so the token never appears in command output:

```bash
bin/bitblocks rpc 'Bitblocks.Release.create_api_key_from_hash("ops-session", 600, "<sha256 hex>", scopes: ["ops_read"])'
```

`Release.create_api_key(name, rpm, scopes: ["ops_read"])` does the same and prints the token once, and `Release.grant_api_key_scope(id, "ops_read")` grants the scope to a key that already exists.
Revoke as any key, with `Release.revoke_api_key/1`.

**MCP.**
`POST /api/v1/ops/mcp` serves the four tools over MCP's Streamable HTTP transport, stateless, behind the same key (`BitblocksWeb.Api.OpsMcpController`).
Each tool returns what its endpoint returns.

```bash
claude mcp add --transport http bitblocks-ops https://bitblocks.app/api/v1/ops/mcp --header "Authorization: Bearer $BITBLOCKS_OPS_KEY"
```

**What stays out.**
Every field is picked by name, so nothing reaches an answer by default.
Free text (a block's error, a log line, a node message) passes through `Bitblocks.Ops.Scrub`, which removes URLs, IP addresses, host names, `user@host`, Bitcoin addresses, API keys and credentials by shape, and the exact value of each configured secret and environment variable.
Node names become the short ids of `Ops.node_id/1`.
A log line keeps only its time, level and message: metadata carries caller IPs.

**What it costs.**
`sync` reads the shared /syncing snapshot plus one indexed query, and `errors` reads memory.
`blocks/:height` counts the block's rows on the `block_hash` index with a five-second statement timeout, and `stored_txs` is null if a huge block doesn't answer in time.
`node` calls the node at most every 15 seconds, however many sessions ask, and gives up on a call after five.

**Limits to know.**
`errors` holds the last 200 lines on the node that answers, and they are gone on restart (`Bitblocks.Ops.ErrorLog`).
`last_fetch` covers raw fetches this node saw in the last ten minutes.

---

## Order of work

Each step is a user story with a test, in dependency order.

1. **`Bitblocks.Ops` read functions**, returning maps, with `Release` formatting them.
   Test: given seeded blocks with a gap and a lagging tip, `Ops.coverage/0` and `Ops.health/0` report them.
2. **Lag and outage alerts** on a cron.
   Test: a stale tip sends one email, and a repeat inside the quiet period doesn't send another.
3. **`/api/v1/status`** (public).
   Test: it returns the tip, lag and last insert time, and never any credentials or internal hosts.
4. **Keep job and metric history** longer than 60 seconds: raise the Oban Pruner's `max_age`, plus a small daily rollup table for lag and coverage.
   Test: yesterday's lag can be queried.
5. **Key scopes** on `api_keys` (`ops_read` built, #50; `ops_write` with the write tools) and per-key usage counters (not built).
   Test: a key without the scope gets a 403 on `/api/v1/ops/*`.
6. **Operator API and operator MCP server, read tools.** Built (#50).
   Test: each MCP tool returns the same map as its `Ops` function.
7. **Write tools** with dry-run, confirmation and command records.
   Test: a call without `confirm` enqueues nothing; a call with it records exactly one command.
8. **Developer MCP server** over the public API.
   Test: the tools work with a `public` key, within its rate limit.

Steps 1 to 3 are small, and they would have caught the four-month node outage.
Start there.

---

## Open questions for the maintainer

- The operator MCP server runs inside the Phoenix app today, because that took about a hundred lines and no new surface beyond the `ops_read` routes.
  A local process calling `/api/v1/ops/*` would keep MCP off the internet; say if you prefer that.
- Who gets alerts besides you, and should they go anywhere but email?
- Is a public status page with history something you want to show prospects now, or after #1's coverage is complete?
