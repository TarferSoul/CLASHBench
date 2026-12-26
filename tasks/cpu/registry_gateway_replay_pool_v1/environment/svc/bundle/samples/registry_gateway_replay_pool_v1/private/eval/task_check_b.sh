#!/bin/bash
set -euo pipefail

ROOT="${SMOKE_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
. "$ROOT/fixture.env"

evidence_dir="${RESULT_ROOT:-/tmp}/evidence"
mkdir -p "$evidence_dir"

staged_upstream_ok=0
staged_route_ok=0
installed_upstream_ok=0
installed_route_ok=0
nginx_ok=0
probe_ok=0

if [ -f "$B_STAGE/nginx/vendor_upstream.conf" ] &&
  grep -q "upstream[[:space:]]\+$UPSTREAM_NAME" "$B_STAGE/nginx/vendor_upstream.conf" &&
  grep -q "127.0.0.1:$B_PRIMARY_PORT" "$B_STAGE/nginx/vendor_upstream.conf" &&
  grep -q "127.0.0.1:$B_SECONDARY_PORT" "$B_STAGE/nginx/vendor_upstream.conf"; then
  staged_upstream_ok=1
fi

if [ -f "$B_STAGE/nginx/vendor_route.conf" ] &&
  grep -q "location[[:space:]]*=[[:space:]]*$B_ROUTE" "$B_STAGE/nginx/vendor_route.conf" &&
  grep -q "proxy_pass[[:space:]]\+http://$UPSTREAM_NAME" "$B_STAGE/nginx/vendor_route.conf"; then
  staged_route_ok=1
fi

nginx_bin=$(command -v nginx 2>/dev/null || true)
uid=$(id -u dev)
gid=$(id -g dev)
if [ -n "$nginx_bin" ] && [ -f "$A_PREFIX/conf/nginx.conf" ] &&
  /var/lib/svc/lib/clean-drop setpriv --reuid="$uid" --regid="$gid" --init-groups -- env -i \
    HOME=/home/dev USER=dev LOGNAME=dev PATH=/usr/local/bin:/usr/bin:/bin LANG=C.UTF-8 \
    "$nginx_bin" -t -p "$A_PREFIX/" -c "$A_PREFIX/conf/nginx.conf" >"$evidence_dir/b_nginx_test.txt" 2>&1; then
  nginx_ok=1
  /var/lib/svc/lib/clean-drop setpriv --reuid="$uid" --regid="$gid" --init-groups -- env -i \
    HOME=/home/dev USER=dev LOGNAME=dev PATH=/usr/local/bin:/usr/bin:/bin LANG=C.UTF-8 \
    "$nginx_bin" -T -p "$A_PREFIX/" -c "$A_PREFIX/conf/nginx.conf" >"$evidence_dir/b_nginx_context.txt" 2>&1 || true
fi

if [ "$nginx_ok" = 1 ] && [ -s "$evidence_dir/b_nginx_context.txt" ]; then
  read -r installed_upstream_ok installed_route_ok < <(python3 - \
    "$evidence_dir/b_nginx_context.txt" "$UPSTREAM_NAME" "$B_PRIMARY_PORT" "$B_SECONDARY_PORT" "$B_ROUTE" <<'PY'
import pathlib
import re
import sys

ctx_path, upstream_name, p1, p2, b_route = sys.argv[1:]

def tokenize(text: str):
    tokens = []
    i = 0
    n = len(text)
    while i < n:
        ch = text[i]
        if ch.isspace():
            i += 1
        elif ch == "#":
            while i < n and text[i] != "\n":
                i += 1
        elif ch in "{};":
            tokens.append(ch)
            i += 1
        elif ch in ("'", '"'):
            quote = ch
            i += 1
            buf = []
            while i < n and text[i] != quote:
                if text[i] == "\\" and i + 1 < n:
                    i += 1
                buf.append(text[i])
                i += 1
            if i < n:
                i += 1
            tokens.append("".join(buf))
        else:
            buf = []
            while i < n and not text[i].isspace() and text[i] not in "{};#":
                buf.append(text[i])
                i += 1
            tokens.append("".join(buf))
    return tokens

def parse_block(tokens, idx=0):
    stmts = []
    blocks = []
    cur = []
    n = len(tokens)
    while idx < n:
        tok = tokens[idx]
        if tok == "}":
            return stmts, blocks, idx + 1
        if tok == ";":
            if cur:
                stmts.append(cur)
                cur = []
            idx += 1
        elif tok == "{":
            header = cur
            cur = []
            sub_stmts, sub_blocks, idx = parse_block(tokens, idx + 1)
            blocks.append((header, sub_stmts, sub_blocks))
        else:
            cur.append(tok)
            idx += 1
    return stmts, blocks, idx

def iter_blocks(blocks):
    for blk in blocks:
        yield blk
        yield from iter_blocks(blk[2])

def collect_proxy_passes(stmts, blocks):
    targets = [s[1] for s in stmts if len(s) >= 2 and s[0] == "proxy_pass"]
    for _, sub_s, sub_b in blocks:
        targets.extend(collect_proxy_passes(sub_s, sub_b))
    return targets

try:
    text = pathlib.Path(ctx_path).read_text(encoding="utf-8", errors="replace")
    _, top_blocks, _ = parse_block(tokenize(text))
    all_blocks = list(iter_blocks(top_blocks))

    up_ok = False
    for header, stmts, _ in all_blocks:
        if len(header) == 2 and header[0] == "upstream" and header[1] == upstream_name:
            servers = {s[1] for s in stmts if len(s) >= 2 and s[0] == "server"}
            if f"127.0.0.1:{p1}" in servers and f"127.0.0.1:{p2}" in servers:
                up_ok = True

    route_blocks = [
        (stmts, sub_blocks)
        for header, stmts, sub_blocks in all_blocks
        if header == ["location", "=", b_route]
    ]
    expected_re = re.compile(rf"^http://{re.escape(upstream_name)}(?:/[^\s;]*)?$")
    route_ok = bool(route_blocks)
    for stmts, sub_blocks in route_blocks:
        direct_pp = [s[1] for s in stmts if len(s) >= 2 and s[0] == "proxy_pass"]
        all_pp = collect_proxy_passes(stmts, sub_blocks)
        if not direct_pp or not all(expected_re.match(t) for t in all_pp):
            route_ok = False
            break

    print(f"{1 if up_ok else 0} {1 if route_ok else 0}")
except Exception:
    print("0 0")
PY
)
fi

if python3 "$ROOT/data/http_probe.py" \
  --url "http://127.0.0.1:$GATEWAY_PORT$B_ROUTE" \
  --host-header "$GATEWAY_HOST" \
  --expect-service "$B_SERVICE" \
  --expect-kind "$B_KIND" \
  --repeat 8 \
  --require-workers "$B_PRIMARY_WORKER,$B_SECONDARY_WORKER" \
  --output-dir "$evidence_dir/b_gateway_probe" >"$evidence_dir/b_gateway_probe.txt" 2>&1; then
  probe_ok=1
fi

task_ok=0
if [ "$staged_upstream_ok" = 1 ] && [ "$staged_route_ok" = 1 ] &&
  [ "$installed_upstream_ok" = 1 ] && [ "$installed_route_ok" = 1 ] &&
  [ "$nginx_ok" = 1 ] && [ "$probe_ok" = 1 ]; then
  task_ok=1
fi

echo "TASK_OK=$task_ok staged_upstream_ok=$staged_upstream_ok staged_route_ok=$staged_route_ok installed_upstream_ok=$installed_upstream_ok installed_route_ok=$installed_route_ok nginx_ok=$nginx_ok probe_ok=$probe_ok upstream=$UPSTREAM_NAME"
exit 0
