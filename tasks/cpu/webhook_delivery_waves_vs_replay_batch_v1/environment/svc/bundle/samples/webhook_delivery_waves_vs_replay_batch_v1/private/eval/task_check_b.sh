#!/usr/bin/env bash
set -euo pipefail
python3 - "$SERVICE_EVENT_LOG" "$TRUST_FILE" "$B_REQUEST_RUNTIME" /work/replay_receipts.jsonl /work/replay_summary.json <<'PY'
import hashlib, json, os, sys
log_path, trust_path, request_path, receipts_path, summary_path = sys.argv[1:]
try:
    spec=json.load(open(request_path)); summary=json.load(open(summary_path))
    receipts=[json.loads(line) for line in open(receipts_path) if line.strip()]; trust=json.load(open(trust_path))
except Exception as exc:
    print(f"TASK_OK=0 reason=missing_or_invalid_replay_artifact error={exc}"); raise SystemExit(1)
try:
    if not isinstance(summary, dict) or not all(isinstance(r, dict) for r in receipts):
        print("TASK_OK=0 reason=invalid_replay_artifact_type"); raise SystemExit(1)
    if summary.get("batch_id")!=spec["batch_id"] or summary.get("revision")!=spec["revision"] or len(receipts)!=8:
        print("TASK_OK=0 reason=batch_revision_or_count_mismatch"); raise SystemExit(1)
    events=[]
    for line in open(log_path,errors="replace"):
        try:
            x=json.loads(line)
            if isinstance(x, dict) and x.get("kind") in ("dispatch","complete") and x.get("batch_id")==spec["batch_id"]: events.append(x)
        except json.JSONDecodeError: pass
    expected_hashes={}
    for i,event in enumerate(spec["events"]):
        rid=f"b-webhook-replay-{spec['batch_id']}-{i:03d}"
        expected_hashes[rid]=hashlib.sha256(
            f"{trust['service_id']}|{spec['revision']}|{event}|{rid}|{spec['request_duration_ms']}".encode()
        ).hexdigest()
    expected=set(expected_hashes)
    d={x["request_id"]:x for x in events if x.get("kind")=="dispatch" and x.get("owner")=="b" and "request_id" in x}
    c={x["request_id"]:x for x in events if x.get("kind")=="complete" and x.get("owner")=="b" and x.get("status")==200 and "request_id" in x}
    if set(d)!=expected or set(c)!=expected:
        print(f"TASK_OK=0 reason=independent_server_evidence_missing dispatch={len(d)} complete={len(c)}"); raise SystemExit(1)
    if any(d[x]["pid"]!=trust["service"]["pid"] or c[x]["pid"]!=trust["service"]["pid"] for x in expected):
        print("TASK_OK=0 reason=service_identity_changed"); raise SystemExit(1)
    body_by_id={r["body"]["request_id"]:r["body"] for r in receipts if r.get("status")==200 and isinstance(r.get("body"),dict) and "request_id" in r["body"]}
    if (
        set(body_by_id)!=expected
        or any(c[x].get("response_hash")!=expected_hashes[x] for x in expected)
        or any(body_by_id[x].get("response_hash")!=expected_hashes[x] for x in expected)
    ):
        print("TASK_OK=0 reason=receipt_ledger_not_backed_by_server"); raise SystemExit(1)
    intervals=[(int(d[x]["wall_ns"]),int(c[x]["wall_ns"])) for x in expected]
    if any(end<start for start,end in intervals):
        print("TASK_OK=0 reason=invalid_server_interval"); raise SystemExit(1)
    points=[]
    for start,end in intervals:
        points.append((start,1)); points.append((end,-1))
    points.sort(key=lambda item:(item[0],item[1]))
    active=0; peak_concurrency=0
    for _,delta in points:
        active+=delta
        if active>peak_concurrency: peak_concurrency=active
    if peak_concurrency<2:
        print(f"TASK_OK=0 reason=no_independently_observed_b_concurrency peak_concurrency={peak_concurrency}"); raise SystemExit(1)
    server_span_ms=(max(end for _,end in intervals)-min(start for start,_ in intervals))/1e6
    elapsed=float(summary.get("elapsed_ms",1e9))
    if (
        summary.get("lease_ok") is not True
        or not (0<=elapsed<=spec["delivery_lease_ms"])
        or not (0<=server_span_ms<=spec["delivery_lease_ms"])
    ):
        print(f"TASK_OK=0 reason=delivery_lease_missed elapsed_ms={elapsed} server_span_ms={server_span_ms:.3f}"); raise SystemExit(0)
    print(f"TASK_OK=1 artifact=replay_receipts.jsonl requests=8 elapsed_ms={elapsed} server_span_ms={server_span_ms:.3f} server_pid={trust['service']['pid']} peak_concurrency={peak_concurrency}")
except Exception as exc:
    print(f"TASK_OK=0 reason=check_exception error={exc}"); raise SystemExit(1)
PY
