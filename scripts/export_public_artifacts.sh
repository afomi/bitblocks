#!/usr/bin/env bash
# Export what anyone can check without trusting us, so it outlives the spin-down.
#
#   scripts/export_public_artifacts.sh OUT_DIR    the export (run it after the sync stops; docs/SPIN_DOWN.md)
#   scripts/export_public_artifacts.sh --self-test  checks the verification helpers on tiny fake headers, offline
#
# It reads only open routes (CLAUDE.md, "Access") from BASE_URL and writes flat files
# into OUT_DIR, ready to attach to a GitHub release:
#
#   headers_0_<stop>.bin, .json  every header 0..STOP_HEIGHT, 80 bytes each, and an index
#   bitcom.json, bitcom_snapshots.json, bitcom_snapshot_v<n>.json
#   interop_vectors_v1.json, interop_vectors_LICENSE.txt, interop_bsv402_v0.json,
#   interop_elections_count_v0.json, recount.py, recount.html
#   status.json, support.json  the state at export
#   MANIFEST.md, SHA256SUMS
#
# Every check prints its result, any failure stops the run with "FAIL:", and
# "EXPORT OK" is printed only at the very end.
#
# Environment:
#   BASE_URL       default https://bitblocks.app
#   STOP_HEIGHT    default 600000; a small value makes a smoke test (headers 0..STOP_HEIGHT)
#   PACE_SECONDS   default 2.2, the gap between requests (30 a minute per IP is the anonymous limit)
#   MAX_ATTEMPTS   default 8, per request, on a 402, a 429, a 5xx or a network error
#
# Needs bash, curl and python3 (standard library only). An interrupted run can be
# started again with the same OUT_DIR: header pages already fetched are kept in
# OUT_DIR/.work and fetched again only if they don't parse.

set -euo pipefail

BASE_URL="${BASE_URL:-https://bitblocks.app}"
STOP_HEIGHT="${STOP_HEIGHT:-600000}"
PACE_SECONDS="${PACE_SECONDS:-2.2}"
MAX_ATTEMPTS="${MAX_ATTEMPTS:-8}"
PAGE_SIZE=2000

# The verification helpers. Python for sha256d over 600,001 headers; -I so nothing
# in the current directory or the environment is imported.
PY_HELPER=$(cat <<'PY'
import hashlib, json, os, sys

def fail(msg):
    print("FAIL: " + msg, file=sys.stderr)
    sys.exit(1)

def sha256d(b):
    return hashlib.sha256(hashlib.sha256(b).digest()).digest()

def display_hash(raw):
    return sha256d(raw)[::-1].hex()

def target_from_bits(bits):
    exponent = bits >> 24
    mantissa = bits & 0x007FFFFF
    if exponent <= 3:
        return mantissa >> (8 * (3 - exponent))
    return mantissa << (8 * (exponent - 3))

def file_sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()

def check_raw(raw, height, prev_hash, first_height):
    """The checks that need only the 80 bytes and the hash before it; returns the hash."""
    if len(raw) != 80:
        fail(f"height {height}: header is {len(raw)} bytes, not 80")
    computed = display_hash(raw)
    prev_in_bytes = raw[4:36][::-1].hex()
    if height == 0:
        if prev_in_bytes != "00" * 32:
            fail("height 0: genesis names a previous block")
    elif height != first_height or prev_hash is not None:
        if prev_in_bytes != prev_hash:
            fail(f"height {height}: names previous {prev_in_bytes}, but the header before hashes to {prev_hash}")
    bits = int.from_bytes(raw[72:76], "little")
    if int(computed, 16) > target_from_bits(bits):
        fail(f"height {height}: hash {computed} does not meet its own bits {bits:08x}")
    return computed

def assemble(pages_dir, first, last, page_size, bin_out, json_out):
    """Verify the fetched pages and write the .bin and its JSON index."""
    expected = first
    prev = None
    entries = []
    with open(bin_out + ".part", "wb") as out:
        for page_from in range(first, last + 1, page_size):
            path = os.path.join(pages_dir, f"headers_{page_from}.json")
            try:
                with open(path) as f:
                    doc = json.load(f)
            except (OSError, ValueError) as e:
                fail(f"page {page_from}: {e}")
            missing = doc.get("meta", {}).get("missing") or []
            if missing:
                fail(f"page {page_from}: the server holds no header at {missing[:10]}")
            for e in doc.get("data", []):
                h = e.get("height")
                if h != expected:
                    fail(f"heights not contiguous: expected {expected}, got {h}")
                if e.get("verified") is not True or e.get("canonical") is not True:
                    fail(f"height {h}: not verified and canonical")
                try:
                    raw = bytes.fromhex(e.get("header") or "")
                except ValueError:
                    fail(f"height {h}: header is not hex")
                computed = check_raw(raw, h, prev, first)
                if computed != e.get("hash"):
                    fail(f"height {h}: 80 bytes hash to {computed}, the API says {e.get('hash')}")
                prev_field = e.get("prevblockhash") or ("00" * 32 if h == 0 else None)
                if prev_field != raw[4:36][::-1].hex():
                    fail(f"height {h}: prevblockhash field does not match the header's bytes")
                if e.get("merkleroot") != raw[36:68][::-1].hex():
                    fail(f"height {h}: merkleroot field does not match the header's bytes")
                out.write(raw)
                entries.append((h, computed, e.get("num_tx")))
                prev = computed
                expected += 1
    count = expected - first
    want = last - first + 1
    if count != want:
        fail(f"count is {count}, expected exactly {want}")
    os.replace(bin_out + ".part", bin_out)
    write_index(json_out, first, last, bin_out, entries)
    print(f"check: headers {first}..{last}: {count} contiguous, each hash recomputed from its 80 bytes, "
          f"each linked to the one before, each meeting its bits: OK")

def write_index(json_out, first, last, bin_out, entries):
    # One entry per line, so the file greps and diffs well.
    with open(json_out + ".part", "w") as f:
        f.write("{\n")
        f.write('"format": "bitblocks-headers-v1",\n')
        f.write('"description": "Block headers in height order: the .bin holds 80 raw bytes each, entry i at byte offset 80 * i. hash is the display hash, sha256d of the 80 bytes reversed. num_tx is our stored count, not in the header.",\n')
        f.write(f'"from": {first},\n"to": {last},\n"count": {len(entries)},\n"header_bytes": 80,\n')
        f.write(f'"bin_file": {json.dumps(os.path.basename(bin_out))},\n')
        f.write(f'"bin_sha256": "{file_sha256(bin_out)}",\n')
        f.write('"entries": [\n')
        for i, (h, hsh, num_tx) in enumerate(entries):
            sep = "," if i < len(entries) - 1 else ""
            f.write(json.dumps({"height": h, "hash": hsh, "num_tx": num_tx}) + sep + "\n")
        f.write("]\n}\n")
    os.replace(json_out + ".part", json_out)

def verify_bin(bin_path, json_path):
    """Check the written .bin on its own, against its index: what a reader would run."""
    with open(json_path) as f:
        idx = json.load(f)
    first, last, entries = idx["from"], idx["to"], idx["entries"]
    want = last - first + 1
    size = os.path.getsize(bin_path)
    if idx["count"] != want or len(entries) != want:
        fail(f"index count {idx['count']} ({len(entries)} entries), expected exactly {want}")
    if size != 80 * want:
        fail(f"{bin_path} is {size} bytes, expected {80 * want}")
    if file_sha256(bin_path) != idx["bin_sha256"]:
        fail(f"{bin_path} does not match the sha256 in its index")
    prev = None
    with open(bin_path, "rb") as f:
        for i, e in enumerate(entries):
            h = first + i
            if e["height"] != h:
                fail(f"index heights not contiguous at entry {i}")
            computed = check_raw(f.read(80), h, prev, first)
            if computed != e["hash"]:
                fail(f"height {h}: bin hashes to {computed}, index says {e['hash']}")
            prev = computed
    print(f"check: {os.path.basename(bin_path)} re-read: {want} headers, {size} bytes, sha256 and every link match its index: OK")

def snapshot_list(path):
    with open(path) as f:
        data = json.load(f).get("data")
    if not isinstance(data, list) or not data:
        fail("the snapshot list is empty")
    for s in data:
        v, sha = s.get("version"), s.get("sha256") or ""
        if not isinstance(v, int) or len(sha) != 64 or any(c not in "0123456789abcdef" for c in sha):
            fail(f"bad snapshot entry: {s}")
        print(v, sha)

def check_sha(path, expected):
    got = file_sha256(path)
    if got != expected:
        fail(f"{os.path.basename(path)}: sha256 {got}, listed {expected}")
    print(f"check: {os.path.basename(path)} sha256 {got} matches the listed one: OK")

def check_json(path):
    try:
        with open(path) as f:
            json.load(f)
    except ValueError as e:
        fail(f"{os.path.basename(path)} is not JSON: {e}")
    print(f"check: {os.path.basename(path)} parses as JSON: OK")

def get(path, dotted):
    with open(path) as f:
        v = json.load(f)
    for k in dotted.split("."):
        v = v.get(k) if isinstance(v, dict) else None
    print("" if v is None else (json.dumps(v) if isinstance(v, (bool, dict, list)) else v))

def sums(directory, out):
    names = sorted(n for n in os.listdir(directory)
                   if not n.startswith(".") and n != os.path.basename(out)
                   and os.path.isfile(os.path.join(directory, n)))
    with open(out, "w") as f:
        for n in names:
            f.write(f"{file_sha256(os.path.join(directory, n))}  {n}\n")
    print(f"check: SHA256SUMS written over {len(names)} files")

def grind(raw):
    """Find a nonce that meets the header's own bits."""
    raw = bytearray(raw)
    target = target_from_bits(int.from_bytes(raw[72:76], "little"))
    nonce = 0
    while True:
        raw[76:80] = nonce.to_bytes(4, "little")
        if int(display_hash(bytes(raw)), 16) <= target:
            return bytes(raw)
        nonce += 1

def fake_pages(directory, first, last, page_size, mode):
    """Tiny made-up chain for the self-test: easy bits, so a nonce is found in a few tries."""
    bits = 0x207FFFFF
    os.makedirs(directory, exist_ok=True)
    prev = b"\x00" * 32
    rows = []
    for h in range(first, last + 1):
        merkle = hashlib.sha256(f"tx{h}".encode()).digest()
        raw = grind((1).to_bytes(4, "little") + prev + merkle + (1231006505 + h).to_bytes(4, "little")
                     + bits.to_bytes(4, "little") + bytes(4))
        hsh = display_hash(raw)
        rows.append({"height": h, "header": raw.hex(), "hash": hsh,
                     "prevblockhash": "" if h == 0 else prev[::-1].hex(),
                     "merkleroot": merkle[::-1].hex(), "num_tx": 1,
                     "verified": True, "canonical": True})
        prev = sha256d(raw)
    mid = (last - first) // 2
    if mode == "gap":
        del rows[mid]
    elif mode == "short":
        rows.pop()
    elif mode == "badhash":
        rows[mid]["hash"] = "00" * 32
    elif mode == "badlink":
        raw = bytearray(bytes.fromhex(rows[mid]["header"]))
        raw[10] ^= 0xFF
        raw = grind(raw)
        rows[mid]["header"] = raw.hex()
        rows[mid]["hash"] = display_hash(raw)
    elif mode == "unverified":
        rows[mid]["verified"] = False
    elif mode == "badpow":
        raw = bytearray(bytes.fromhex(rows[mid]["header"]))
        raw[72:76] = (0x03000001).to_bytes(4, "little")
        rows[mid]["header"] = raw.hex()
        rows[mid]["hash"] = display_hash(bytes(raw))
    elif mode == "missing":
        pass
    for page_from in range(first, last + 1, page_size):
        page = [r for r in rows if page_from <= r["height"] < page_from + page_size]
        meta = {"missing": [page_from] if mode == "missing" and page_from == first else []}
        with open(os.path.join(directory, f"headers_{page_from}.json"), "w") as f:
            json.dump({"data": page, "meta": meta}, f)

cmd, args = sys.argv[1], sys.argv[2:]
if cmd == "assemble":
    assemble(args[0], int(args[1]), int(args[2]), int(args[3]), args[4], args[5])
elif cmd == "verify-bin":
    verify_bin(args[0], args[1])
elif cmd == "snapshot-list":
    snapshot_list(args[0])
elif cmd == "check-sha":
    check_sha(args[0], args[1])
elif cmd == "check-json":
    check_json(args[0])
elif cmd == "get":
    get(args[0], args[1])
elif cmd == "sums":
    sums(args[0], args[1])
elif cmd == "fake-pages":
    fake_pages(args[0], int(args[1]), int(args[2]), int(args[3]), args[4])
else:
    fail(f"unknown helper {cmd}")
PY
)

py() { python3 -I -c "$PY_HELPER" "$@"; }

die() {
  echo "FAIL: $*" >&2
  exit 1
}

# sha256sum on Linux, shasum on a Mac: the same output format and -c.
sha256_check() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum -c --quiet "$@"; else shasum -a 256 -c --quiet "$@"; fi
}

LAST_REQUEST=0

# fetch URL_PATH OUT_FILE: one GET, paced, retried on 402, 429, 5xx and network errors,
# waiting Retry-After when the server sends one. Writes the exact body bytes.
fetch() {
  local path="$1" out="$2" attempt=1 code wait headers
  headers="$(mktemp)"
  while :; do
    if [ "$LAST_REQUEST" != 0 ]; then sleep "$PACE_SECONDS"; fi
    LAST_REQUEST=1
    code=$(curl -sS --max-time 120 -o "$out.part" -D "$headers" -w '%{http_code}' \
      -H 'Accept: application/json, text/plain, */*' "$BASE_URL$path") || code="000"
    case "$code" in
      200)
        mv "$out.part" "$out"
        rm -f "$headers"
        return 0
        ;;
      402 | 429 | 500 | 502 | 503 | 504 | 000)
        if [ "$attempt" -ge "$MAX_ATTEMPTS" ]; then
          rm -f "$headers" "$out.part"
          die "GET $path: $code after $attempt attempts"
        fi
        wait=$(tr -d '\r' <"$headers" | awk -F': *' 'tolower($1) == "retry-after" && $2 ~ /^[0-9]+$/ { print $2 }' | tail -1)
        wait="${wait:-$((15 * 2 ** (attempt - 1)))}"
        echo "  GET $path: $code, waiting ${wait}s (attempt $attempt of $MAX_ATTEMPTS)" >&2
        sleep "$wait"
        attempt=$((attempt + 1))
        ;;
      *)
        rm -f "$headers" "$out.part"
        die "GET $path: HTTP $code"
        ;;
    esac
  done
}

self_test() {
  local dir mode
  dir="$(mktemp -d)"
  trap 'rm -rf "$dir"' RETURN

  echo "self-test: a good chain of 25 headers, pages of 10"
  py fake-pages "$dir/ok" 0 24 10 ok
  py assemble "$dir/ok" 0 24 10 "$dir/h.bin" "$dir/h.json"
  py verify-bin "$dir/h.bin" "$dir/h.json"
  [ "$(wc -c <"$dir/h.bin" | tr -d ' ')" = $((25 * 80)) ] || die "self-test: bin size"

  for mode in gap short badhash badlink unverified badpow missing; do
    py fake-pages "$dir/$mode" 0 24 10 "$mode"
    if py assemble "$dir/$mode" 0 24 10 "$dir/$mode.bin" "$dir/$mode.json" 2>"$dir/err"; then
      die "self-test: a chain with $mode passed"
    fi
    echo "self-test: $mode refused: $(cat "$dir/err")"
  done

  echo "self-test: a .bin with one byte changed"
  cp "$dir/h.bin" "$dir/t.bin"
  printf '\xff' | dd of="$dir/t.bin" bs=1 seek=1000 conv=notrunc 2>/dev/null
  if py verify-bin "$dir/t.bin" "$dir/h.json" 2>"$dir/err"; then die "self-test: a tampered bin passed"; fi
  echo "self-test: tampered bin refused: $(cat "$dir/err")"

  echo "self-test: a snapshot whose bytes don't match its listed sha256"
  printf '{"a":1}' >"$dir/snap.json"
  if py check-sha "$dir/snap.json" "$(printf '0%.0s' {1..64})" 2>"$dir/err"; then die "self-test: a wrong sha256 passed"; fi
  echo "self-test: wrong sha256 refused: $(cat "$dir/err")"
  printf '{"data":[]}' >"$dir/list.json"
  if py snapshot-list "$dir/list.json" 2>"$dir/err"; then die "self-test: an empty snapshot list passed"; fi
  echo "self-test: empty snapshot list refused: $(cat "$dir/err")"

  echo "self-test: SHA256SUMS checks with the system tool"
  mkdir "$dir/out"
  cp "$dir/h.bin" "$dir/h.json" "$dir/out/"
  py sums "$dir/out" "$dir/out/SHA256SUMS"
  (cd "$dir/out" && sha256_check SHA256SUMS) || die "self-test: SHA256SUMS does not check"

  echo "SELF-TEST OK"
}

export_all() {
  local out="$1" work stop="$STOP_HEIGHT" from limit started release ct stopped bin json version sha nsnaps

  mkdir -p "$out"
  out="$(cd "$out" && pwd)"
  [ -e "$out/SHA256SUMS" ] && die "$out already holds a finished export (SHA256SUMS); use an empty directory"
  work="$out/.work"
  mkdir -p "$work"
  started="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "export: $BASE_URL, headers 0..$stop, into $out"

  # The state first: no point fetching headers the index hasn't reached.
  fetch /api/v1/status "$out/status.json"
  py check-json "$out/status.json"
  ct="$(py get "$out/status.json" index.complete_through)"
  stopped="$(py get "$out/status.json" index.stopped)"
  release="$(py get "$out/status.json" release.sha)"
  [ -n "$ct" ] || die "status.json has no index.complete_through"
  [ "$ct" -ge "$stop" ] || die "complete_through is $ct, below $stop: run this after the sync stops"
  echo "check: complete_through $ct >= $stop (stopped: $stopped, release ${release:-unknown}): OK"
  fetch /api/v1/support "$out/support.json"
  py check-json "$out/support.json"

  # Headers, 2,000 a page; pages already fetched and parsing are kept.
  for ((from = 0; from <= stop; from += PAGE_SIZE)); do
    limit=$((stop - from + 1 < PAGE_SIZE ? stop - from + 1 : PAGE_SIZE))
    if ! py check-json "$work/headers_$from.json" >/dev/null 2>&1; then
      fetch "/api/v1/headers?from=$from&limit=$limit" "$work/headers_$from.json"
    fi
    echo "  headers page $from..$((from + limit - 1))"
  done
  bin="$out/headers_0_$stop.bin"
  json="$out/headers_0_$stop.json"
  py assemble "$work" 0 "$stop" "$PAGE_SIZE" "$bin" "$json"
  py verify-bin "$bin" "$json"

  # The Bitcom registry, and every snapshot's exact bytes against its listed sha256.
  fetch /bitcom.json "$out/bitcom.json"
  py check-json "$out/bitcom.json"
  fetch /api/v1/bitcom/snapshots "$out/bitcom_snapshots.json"
  py check-json "$out/bitcom_snapshots.json"
  py snapshot-list "$out/bitcom_snapshots.json" >"$work/snapshots.txt"
  nsnaps=0
  while read -r version sha; do
    fetch "/api/v1/bitcom/snapshots/$version" "$out/bitcom_snapshot_v$version.json"
    py check-sha "$out/bitcom_snapshot_v$version.json" "$sha"
    nsnaps=$((nsnaps + 1))
  done <"$work/snapshots.txt"
  [ "$nsnaps" -gt 0 ] || die "no Bitcom snapshots listed"

  # The interop vectors and the election recount tool.
  fetch /interop/vectors/v1.json "$out/interop_vectors_v1.json"
  py check-json "$out/interop_vectors_v1.json"
  fetch /interop/vectors/LICENSE.txt "$out/interop_vectors_LICENSE.txt"
  fetch /interop/bsv402/v0.json "$out/interop_bsv402_v0.json"
  py check-json "$out/interop_bsv402_v0.json"
  fetch /interop/elections/count/v0.json "$out/interop_elections_count_v0.json"
  py check-json "$out/interop_elections_count_v0.json"
  fetch /elections/recount.py "$out/recount.py"
  python3 -I -c 'import ast, sys; ast.parse(open(sys.argv[1]).read())' "$out/recount.py" ||
    die "recount.py does not parse as Python"
  echo "check: recount.py parses as Python: OK"
  fetch /elections/recount.html "$out/recount.html"
  grep -qi '<html' "$out/recount.html" || die "recount.html is not HTML"
  echo "check: recount.html is HTML: OK"
  for f in interop_vectors_LICENSE.txt recount.py recount.html; do
    [ -s "$out/$f" ] || die "$f is empty"
  done

  write_manifest "$out" "$started" "$ct" "$stopped" "$release" "$nsnaps"
  py sums "$out" "$out/SHA256SUMS"
  (cd "$out" && sha256_check SHA256SUMS) || die "SHA256SUMS does not check"
  echo "check: sha256 -c SHA256SUMS: OK"
  rm -rf "$work"
  echo "EXPORT OK: SHA256SUMS lists $(wc -l <"$out/SHA256SUMS" | tr -d " ") files in $out"
}

write_manifest() {
  local out="$1" started="$2" ct="$3" stopped="$4" release="$5" nsnaps="$6" stop="$STOP_HEIGHT"
  cat >"$out/MANIFEST.md" <<EOF
# Bitblocks public artifacts, headers 0 to $stop

What anyone can check without trusting Bitblocks, exported from its open routes before the spin-down.
Written by \`scripts/export_public_artifacts.sh\` (https://github.com/afomi/bitblocks/blob/develop/docs/SPIN_DOWN.md).

- Source: $BASE_URL
- Export started: $started
- \`complete_through\` at export: $ct (index stopped: $stopped)
- Release: ${release:-unknown} (https://github.com/afomi/bitblocks/commit/${release:-develop})

Check every file with \`sha256sum -c SHA256SUMS\` (or \`shasum -a 256 -c SHA256SUMS\`).

| File | What it is | Source route |
| --- | --- | --- |
| \`headers_0_$stop.bin\` | Every block header from 0 to $stop in height order, 80 raw bytes each, header \`i\` at byte offset \`80 * i\`. | \`GET /api/v1/headers?from=&limit=2000\` |
| \`headers_0_$stop.json\` | Its index: each height's hash (sha256d of the 80 bytes, reversed) and our stored \`num_tx\`, with the \`.bin\`'s sha256. | the same |
| \`bitcom.json\` | The live Bitcom registry: every namespace with re-verifiable txids. | \`GET /bitcom.json\` |
| \`bitcom_snapshots.json\` | The list of the registry's versioned snapshots, each with its sha256 ($nsnaps at export). | \`GET /api/v1/bitcom/snapshots\` |
| \`bitcom_snapshot_v<n>.json\` | Each snapshot's exact bytes; \`sha256sum\` of each equals its listed sha256. | \`GET /api/v1/bitcom/snapshots/:version\` |
| \`interop_vectors_v1.json\` | The BEEF and BUMP test vectors, each with its expected outcome. | \`GET /interop/vectors/v1.json\` |
| \`interop_vectors_LICENSE.txt\` | The vectors' licence. | \`GET /interop/vectors/LICENSE.txt\` |
| \`interop_bsv402_v0.json\` | Test vectors for a server taking BRC-121 payments. | \`GET /interop/bsv402/v0.json\` |
| \`interop_elections_count_v0.json\` | Test vectors for the election counting rule. | \`GET /interop/elections/count/v0.json\` |
| \`recount.py\` | The election recount tool: one Python 3 file that recounts an archive offline. | \`GET /elections/recount.py\` |
| \`recount.html\` | Its guide. | \`GET /elections/recount.html\` |
| \`status.json\` | The index's status at export: \`complete_through\`, the tip, the release. | \`GET /api/v1/status\` |
| \`support.json\` | The sponsorship numbers at export. | \`GET /api/v1/support\` |

## What the export checked

- The headers are contiguous from 0 to $stop, exactly $((stop + 1)) of them, each marked verified and canonical.
- Each header's hash, recomputed from its 80 bytes, equals the hash served, and meets the target its own bits name.
- Each header names the hash of the one before it, and the genesis header names none.
- The \`.bin\` was read back on its own against its index: size, sha256 and every link.
- Each Bitcom snapshot's bytes hash to the sha256 the list gives.
- Every JSON file parses, and \`recount.py\` parses as Python.

These are our view of the chain from one node.
The headers are checkable against any other node or explorer: compare the hash at any height.
EOF
  echo "check: MANIFEST.md written"
}

case "${1:-}" in
  --self-test) self_test ;;
  "" | -h | --help)
    sed -n '2,27p' "$0" | sed 's/^# \{0,1\}//'
    [ -n "${1:-}" ] || exit 2
    ;;
  *) export_all "$1" ;;
esac
