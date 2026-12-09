# Bitblocks — Plan

Tasks live in GitHub Issues: https://github.com/afomi/bitblocks/issues
Labels carry status: `now` (single active thread), `next`, `deferred`; `needs-ryan` plus one kind, `attention` (decide) or `hands-on` (walk through), marks what waits on the maintainer (`needs-decision` is retired); `from-inbox` marks handoff-sourced work, `ops` a prod step.
This file links issues and doesn't restate them; when it and an issue disagree, the issue wins, and the code wins over both.
Docs entrypoint: `docs/INDEX.md`.
Design rules (authoritative for every page's look and markup): [DESIGN.md](DESIGN.md).
Completed-work history (pre-Issues): `product-cycle/BACKLOG.md`.

## Where it stands (2026-12-08)

Bitblocks is paused at block 600,000, and the spin-down is complete.
The sync stopped there on 2026-12-06 at 08:15Z: every block 0 to 600,000 with its merkle root rebuilt and every tx stored.
The public artifacts are released, checked, at https://github.com/afomi/bitblocks/releases/tag/archive-600000.
The hosts are at 0 and bitblocks.app serves the hold page.
Bitblocks stays spun down until funding or paying clients arrive.

- **The hold** is a verified `pg_dump --format=directory` in the private archive bucket, stored as `GLACIER_IR`, with a sha256 manifest and `restore_check` fingerprints from the quiet source.
  A rehearsal restored it to an exact match through 600,000 in about 25 hours, and then the database, its snapshots and the throwaway boxes were deleted (2026-12-08, https://github.com/afomi/bitblocks/issues/55).
  What remains: the archive, the tx store, the secret, the images, the zone and the domain, about $6–7 a month.
- **The page:** bitblocks.app serves a static placeholder, `priv/static/hold/index.html`, that asks for two months of runway ([docs/SPIN_DOWN.md](docs/SPIN_DOWN.md)).
- **The tx CDN** outlived the database: cdn.bitblocks.app still serves block objects from about 181,600 to 600,000, with a few holes.

Restarting needs three things:

1. Funding or paying clients: the page's ask, the sponsorship (https://github.com/afomi/bitblocks/issues/26) and the paid lines below.
2. The restore: [docs/RESTORE.md](docs/RESTORE.md) section 6, about a day, as measured (section 6.9).
3. The storage plan beyond 600,000: [docs/STORAGE_PLAN.md](docs/STORAGE_PLAN.md) (raw bytes to block objects, no decoded copies, no duplicate indexes), so the sync resumes in that shape rather than at today's size per tx.

The sync loop is in [docs/SYNCING.md](docs/SYNCING.md).

## Now

**Whether the tx CDN keeps syncing past 600,000, with no database.**
The maintainer is considering it, so people can build BEEF from the block objects.
bitblocks' design and cost went to infra on 2026-12-08: a Postgres-free writer on the node box, writing each block 6 deep with a per-block `.idx` (txid, offset, length), about 12.7 TB past 600,000, about $55 a month at rest in Intelligent-Tiering, with CloudFront egress the risk to guard.
Waiting on the maintainer's yes or no, through infra; on yes, infra sends the hole list and a scoped credential, and bitblocks builds the writer.

Deploys are held until a restore: a push to `develop` that isn't docs-only runs the deploy.
develop is ahead of what last deployed (c7b6c45): https://github.com/afomi/bitblocks/pull/237, https://github.com/afomi/bitblocks/pull/238, https://github.com/afomi/bitblocks/pull/239 and https://github.com/afomi/bitblocks/pull/240 merged with `[skip ci]` on 2026-12-08.
The restart ships them: run the deploy workflow by hand (workflow_dispatch) once the hosts are back.

Parked with the pause, ready to resume: the election dogfood ([docs/ELECTION_DOGFOOD.md](docs/ELECTION_DOGFOOD.md), epic https://github.com/afomi/bitblocks/issues/140).
Still open (https://github.com/afomi/bitblocks/issues/136, https://github.com/afomi/bitblocks/issues/138): a wallet ballot (https://github.com/afomi/bitblocks/issues/137), one `app` name for the record format, and MIT or CC0 for the election vectors.

The live Bitcom registry ([docs/BITCOM.md](docs/BITCOM.md)) is done but for the funded address, https://github.com/afomi/bitblocks/issues/58.

## Waiting on the maintainer, for the restart

Carried from the 2026-11-30 session handoff; none of these can move while bitblocks is down.

- BSV 402 on: `BSV402_ENABLED`, `BSV402_IDENTITY_KEY` (a new dedicated key), `BSV402_PRICE_SATS`, then the live-wallet check in [docs/BSV_402.md](docs/BSV_402.md) (slice 3); qart's key decisions, https://github.com/afomi/qart/issues/182.
- x402 live: CDP keys and one accepted `Release.x402_cdp_verify_check(apply: true)`, recorded in x402_ex's `docs/SPEC_NOTES.md` (below, under Next).
- The JS dependency PRs held for supply-chain caution: https://github.com/afomi/bitblocks/pull/183, https://github.com/afomi/bitblocks/pull/185, https://github.com/afomi/bitblocks/pull/187.
- Elections: who owns `ocd-election/` ids, and real residents or test voters for Modular City; signing records needs qart's path.
- After the restart: backup retention to 1 day (the rehearsal has passed); read a week of `throttled_anonymous` against the per-family crawler counts and recommend dropping the per-company quotas if the shared budget catches crawlers alone; confirm `/files` lists its first B:// file (https://github.com/afomi/bitblocks/issues/147, https://github.com/afomi/bitblocks/issues/155, https://github.com/afomi/bitblocks/issues/175); and whether insert cancels still cluster (https://github.com/afomi/bitblocks/issues/212).

## Ops, each one prod step from done

- Derived data to version, then the audit: https://github.com/afomi/bitblocks/issues/1 (`tx_steps` and `tx_types` done; tallies left)
- The node runbook: https://github.com/afomi/bitblocks/issues/54
- Stripe webhook deliveries while Checkout is dormant: https://github.com/afomi/bitblocks/issues/143 (the endpoint, in the maintainer's Stripe Dashboard)

## Needs decision

- A Bitblocks-owned funded address: https://github.com/afomi/bitblocks/issues/58
- Pricing: https://github.com/afomi/bitblocks/issues/61, after a week of usage rollups (about 2026-11-26)
- Sponsorship: the visibledao.com/bitblocks page is built; left are its launch, then `sponsor_url`: https://github.com/afomi/bitblocks/issues/26
- The WhatsOnChain uses still pending in `docs/WOC_USE.md`: https://github.com/afomi/bitblocks/issues/95

## Next

- Payments: four lines (consulting is done), one Stripe account ([docs/STRIPE.md](docs/STRIPE.md)) and one Stripe groundwork.
  The groundwork is built once, before the first line that needs it: a Stripe client over Req, a customer per user, Checkout, the customer portal, and signature-checked webhooks idempotent on the event id.
  Built: Checkout (one payment, or a subscription), the customer portal, a customer per user (Stripe's, held on the user's plan subscription), and signature-checked webhooks idempotent on the event id through one dispatcher (`Bitblocks.Payments.Stripe`, `Bitblocks.Payments.StripeEvents`, `stripe_events`), over x402_ex's HTTP client.
  jurisdictional's `Jurisdictional.Billing` is the reference; agree with jurisdictional whether it becomes a shared library, as x402_ex did.
  1. AI crawlers pay per request, through x402 (below).
  2. Bulk downloads: one quoted, paid, resumable download of a block range: https://github.com/afomi/bitblocks/issues/111
     The free quote is built (`Bitblocks.Downloads`, `/pricing#downloads`, `GET /api/v1/downloads/quote`, `GET /api/v1/downloads/sizes`), raw block files only.
     The price is $1.00 per GiB (decided 2026-11-19; `price_usd_per_gib` in config/prod.exs), published on `/pricing` with its arithmetic, a live estimate, named ranges and the size of each 50,000-block band.
     Checkout, the signed webhook, `/downloads/<id>`, signed links and the resume script are built (`Bitblocks.Downloads.Purchases`, `Bitblocks.Payments.Stripe`), dormant until the maintainer adds Checkout to the sandbox key and sets the sandbox webhook secret: [docs/STRIPE.md](docs/STRIPE.md#bulk-downloads-checkout).
     Until then "Contact us" mails the quote; next is the maintainer's test-mode payment, then live mode.
  3. Monthly plans: three tiers and a custom high-volume plan, moving a user's keys to the tier: https://github.com/afomi/bitblocks/issues/112
     The maintainer sets the tier prices before launch; drafts stay out of this public repo.
     Built dormant (`Bitblocks.Billing`, `/pricing#plans` and `#plan`): plans are config (`BILLING_PLANS`, a JSON array in the secret, each with its Stripe Price id), and with none set `/pricing` reads as before.
     "Choose" opens Checkout in subscription mode; signed webhooks move every key the user owns to the plan's limit without changing it, keep it through past due, and return it to the trial's when Stripe ends the subscription, in any order.
     "Your plan" shows status, renewal, this period's use against the allowance (shown, not enforced) and "Manage billing".
     Next, the maintainer's steps: [docs/STRIPE.md](docs/STRIPE.md#monthly-plans), then a test-mode subscription and cancel.
     Not built: the email on downgrade, alerts at 80% and 100% beyond the page, a hard ceiling at the allowance, and the custom plan's admin-set limits.
  4. Cloud services: managed projections, filtered databases and dedicated instances, quoted and billed monthly: https://github.com/afomi/bitblocks/issues/113
     The quote request is built (2026-11-19, `/pricing#cloud`, `Bitblocks.CloudQuote`): the filter as the projection API takes it, a capped estimate over blocks to `complete_through`, and "Request a quote" by mail to enterprise@bitblocks.app.
     No price is set; quotes from `/admin/quotes`, subscriptions and `/account/services` come with the groundwork.
  Lines 3 and 4 price from per-key use counting, which is measured now ([docs/USAGE_METERING.md](docs/USAGE_METERING.md), https://github.com/afomi/bitblocks/issues/61).
- Paid crawler access (x402), through the shared `x402_ex` library (https://github.com/afomi/x402_ex):
  - The deposit address, one per app, lives only in the secret as `X402_PAY_TO`, never in this public repo.
  - The maintainer's steps, from the deposit address to live mode: [docs/STRIPE.md, "Turning x402 on"](docs/STRIPE.md#turning-x402-on); `Release.x402_status()` says what's missing.
  - Live mode waits on the maintainer: Stripe's crypto approval, CDP keys (`CDP_API_KEY_ID`, `CDP_API_KEY_SECRET`) and one accepted live `/verify` (`Release.x402_cdp_verify_check(apply: true)`), a price the maintainer sets, and their go.
    x402_ex v0.1.3 signs CDP requests; bitblocks wires it as `X402_FACILITATOR=cdp`, Base mainnet only (https://github.com/afomi/bitblocks/pull/223).
    Then infra lifts the ALB Meta rule.
- Interop, a BRC-237 statement and one live payment: https://github.com/afomi/bitblocks/issues/64
- REVIVE unwriter's stack: https://github.com/afomi/bitblocks/issues/25
- Managed projections: https://github.com/afomi/bitblocks/issues/29
- Tx store: https://github.com/afomi/bitblocks/issues/33
- Also open: https://github.com/afomi/bitblocks/issues/68 · https://github.com/afomi/bitblocks/issues/75 · https://github.com/afomi/bitblocks/issues/83 · https://github.com/afomi/bitblocks/issues/147 · https://github.com/afomi/bitblocks/issues/155 · https://github.com/afomi/bitblocks/issues/168 · https://github.com/afomi/bitblocks/issues/175 · https://github.com/afomi/bitblocks/issues/212

## Deferred

https://github.com/afomi/bitblocks/issues/81 · https://github.com/afomi/bitblocks/issues/84
