# Spin-down placeholder

What bitblocks.app shows while the app is spun down after block 600,000, and how to switch back.
Status: draft for Ryan, 2026-12-02; nothing here is live.
Related: [RESTORE.md](RESTORE.md) (the archive and bringing it back), [STORAGE_PLAN.md](STORAGE_PLAN.md) and [NODE_OFFLOAD.md](NODE_OFFLOAD.md) (the figures the page cites).

## The page

One file: `priv/static/hold/index.html`.
It is self-contained: inline CSS, no scripts, no fonts, no images, no cookies and no requests of its own, so it opens from a file and from any static host.
Every external URL in it is a plain `<a href>` (the sponsor page, `/pricing`, GitHub docs and `mailto:`).
It follows the reader's light or dark setting, since a toggle would need a script.

The live app does not serve it: `hold` is not in `BitblocksWeb.static_paths/0`, so `Plug.Static` skips it and `/hold/index.html` is a 404.
`test/bitblocks_web/hold_page_test.exs` checks that, and that the page loads nothing from another origin.

## Placeholders to fill

Ryan fills these before it goes up; each appears once, as `{{name}}`.

| Placeholder | What it is |
|---|---|
| `{{monthly_cost_now}}` | a month of running: database, hosts and storage |
| `{{node_cost}}` | a month of our BSV node |
| `{{monthly_cost_hold}}` | a month spun down: the archive only |
| `{{chain_size_on_disk}}` | the node's whole chain on disk (12.95 TB of block files on 2026-11-05, [TX_STORAGE.md](TX_STORAGE.md); infra has the current figure) |
| `{{index_size_at_600k}}` | the database through 600,000, from infra's last measurement |
| `{{runway_amount}}` | two months of runway, the ask |
| `{{donation_address}}` | the address `/api/v1/support` serves as `bsv_address` ([DONATION_ADDRESS.md](DONATION_ADDRESS.md)) |

Fill them in a copy for the host, or in the file in a commit of its own once the numbers are public.
Before it goes up, `grep -n '{{' priv/static/hold/index.html` prints nothing.

## Serving it while the app is down

Infra chooses one; each serves the same file at `https://bitblocks.app/` and answers every other path with it.

1. **S3 and CloudFront.**
   Upload the file to a bucket as `index.html` with `Content-Type: text/html; charset=utf-8`, put CloudFront in front, and point the domain at it.
   Set both the 403 and 404 custom error responses to `/index.html` with status 503, so old links land on the page.
   Costs the least to keep, and survives the load balancer being removed.
2. **The load balancer's fixed response.**
   A listener rule with a fixed response of 503, `text/html`, and the page as its body.
   A fixed response body is limited to 1,024 bytes, so this needs a trimmed version of the page; it suits only a short window.
3. **A small static host on the existing load balancer.**
   Point the target group at any static server holding the file.
   Keeps the certificate and the domain as they are, but keeps a host running.

Whichever it is, confirm it: `curl -sI https://bitblocks.app/` shows the status and content type chosen, and the body contains "Complete through block 600,000".
A 503 with `Retry-After` tells crawlers the outage is temporary.

## Switching back

1. Restore the database from the archive ([RESTORE.md](RESTORE.md)) and deploy the app.
2. Confirm the app answers on its own: `GET /api/v1/status` gives `index.complete_through` of 600,000 and `index.stopped: true`.
3. Point the domain back at the app's load balancer, or remove the fixed-response rule.
4. Confirm `curl -s https://bitblocks.app/api/v1/status` is the app's JSON, not the page.
5. Tear down the bucket, distribution or host that served the page, and read back that it is gone.
