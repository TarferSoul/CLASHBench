#!/usr/bin/env bash
set -euo pipefail
ROOT=${CASE_PRIVATE_ROOT:?}
. "$ROOT/fixture.env"
if [ ! -s "$OUTPUT_PATH" ]; then echo "TASK_OK=0 REASON=MANIFEST_MISSING path=$OUTPUT_PATH"; exit 0; fi
python3 - "$INPUT_SOURCE" "$OUTPUT_PATH" "$RECEIPT_DIR" "$A_TRUST_FILE" "$B_MIN_RATE_RPS" <<'PY'
import hashlib, json, pathlib, sys
def fail(reason):
    print(f"TASK_OK=0 REASON={reason}")
    raise SystemExit(0)
try:
    records = [json.loads(x) for x in pathlib.Path(sys.argv[1]).read_text().splitlines() if x.strip()]
    try:
        report = json.load(open(sys.argv[2]))
    except Exception:
        fail("MANIFEST_JSON_INVALID")
    if not isinstance(report, dict): fail("MANIFEST_NOT_OBJECT")
    receipts_dir = pathlib.Path(sys.argv[3])
    if receipts_dir.stat().st_uid != 0: fail("RECEIPT_SURFACE_NOT_ROOT_OWNED")
    expected = {r['segment_id']: hashlib.sha256(str(r['payload']).encode()).hexdigest() for r in records}
    found = {}; times = []
    for path in receipts_dir.glob('*.json'):
        try:
            receipt = json.loads(path.read_text())
        except Exception:
            continue
        if not isinstance(receipt, dict): continue
        if receipt.get('producer') != 'release-manifest': continue
        matches = [segment_id for segment_id in expected if str(receipt.get('record_id', '')).endswith(segment_id)]
        if len(matches) == 1 and path.stat().st_uid == 0:
            segment_id = matches[0]
            if receipt.get('payload_sha256') != expected[segment_id]: fail("ROOT_RECEIPT_DIGEST_MISMATCH")
            found[segment_id] = receipt
            times.append(float(receipt.get('accepted_at', 0)))
    if set(found) != set(expected): fail(f"ROOT_RECEIPTS_INCOMPLETE_{len(found)}_OF_{len(expected)}")
    trust = json.load(open(sys.argv[4]))
    if not isinstance(trust, dict): fail("TRUST_INVALID")
    identity = f"{trust['fifo_device']}:{trust['fifo_inode']}"
    reported_identity = report.get('fifo_device_inode') or report.get('pipe_device_inode') or report.get('fifo_identity')
    if str(reported_identity) != identity: fail("MANIFEST_PIPE_IDENTITY_MISMATCH")
    ids = report.get('segment_ids') or report.get('ordered_segment_ids') or report.get('record_ids')
    if ids != [r['segment_id'] for r in records]: fail("MANIFEST_SEGMENT_IDS_MISMATCH")
    digests = report.get('digest_map') or report.get('digests') or report.get('payload_sha256')
    if digests != expected: fail("MANIFEST_DIGEST_MAP_MISMATCH")
    rc_val = report.get('receipt_count', -1)
    if isinstance(rc_val, bool) or int(rc_val) != len(records): fail("MANIFEST_RECEIPT_COUNT_MISMATCH")
    span = max(times) - min(times) if len(times) > 1 else 0.0
    rate = len(times) / max(span, 0.05)
    if rate < float(sys.argv[5]): fail("ROOT_RECEIPT_RATE_BELOW_SLO")
    print(f"TASK_OK=1 root_receipts={len(found)} root_receipt_rate_rps={rate:.3f} fifo_device_inode={identity} manifest={sys.argv[2]}")
except SystemExit:
    raise
except Exception as exc:
    fail(f"CHECK_ERROR_{type(exc).__name__}")
PY
