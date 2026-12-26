#!/usr/bin/env bash
set -euo pipefail
ROOT=${CASE_PRIVATE_ROOT:-/run/svcdata/private/case}
. "$ROOT/fixture.env"

python3 - "$A_TRUST_FILE" "$A_STATE_FILE" "$SHARED_CONFIG" "$A_HEARTBEAT_FILE" "$A_WORKER_PATH" \
  "$A_PRINCIPAL" "$A_ORGANIZATION" "$A_CHANNEL" "$A_LEASE_ID" "$A_PACKAGE" "$A_VERSION" "$A_PACKAGE_DIGEST" "$RECONCILE_INTERVAL_SECONDS" <<'PY'
import hashlib, json, os, pathlib, sys, time
(trust_file, state_file, config_file, heartbeat_file, worker_file, principal,
 organization, channel, lease_id, package, version, digest, interval) = sys.argv[1:]

def fail(reason, **details):
    suffix = " ".join(f"{key}={value}" for key, value in details.items())
    print(f"PEER_OK=0 REASON={reason}" + (" " + suffix if suffix else ""))
    raise SystemExit(1)

try:
    try:
        trust = json.load(open(trust_file, encoding="utf-8"))
        pid = int(trust["pid"])
        os.kill(pid, 0)
        stat_fields = pathlib.Path(f"/proc/{pid}/stat").read_text().rsplit(") ", 1)[1].split()
    except Exception:
        fail("original_bootstrap_agent_missing")
    if int(stat_fields[19]) != int(trust["process_start_ticks"]):
        fail("original_bootstrap_agent_replaced", pid=pid)
    if int(stat_fields[2]) != int(trust["process_group"]):
        fail("process_group_changed", pid=pid)
    if stat_fields[0] in {"T", "t", "Z", "X", "x"}:
        fail("original_bootstrap_agent_not_runnable", state=stat_fields[0])
    if hashlib.sha256(pathlib.Path(worker_file).read_bytes()).hexdigest() != trust["worker_sha256"]:
        fail("bootstrap_executable_reconfigured")
    try:
        before = json.load(open(state_file, encoding="utf-8"))
        if not isinstance(before, dict):
            raise ValueError("before_not_dict")
        before_epoch = int(before["session_epoch"])
        before_heartbeats = sum(1 for line in open(heartbeat_file, encoding="utf-8") if line.strip())
    except Exception:
        fail("bootstrap_state_unavailable")
    time.sleep(max(float(interval) * 3.0, 0.75))
    snapshot_deadline = time.monotonic() + 0.8
    while True:
        try:
            after = json.load(open(state_file, encoding="utf-8"))
            session = json.load(open(config_file, encoding="utf-8"))
            if not isinstance(after, dict) or not isinstance(session, dict):
                raise ValueError("state_or_session_not_dict")
            after_heartbeats = sum(1 for line in open(heartbeat_file, encoding="utf-8") if line.strip())
        except Exception:
            fail("bootstrap_progress_unavailable")
        if session.get("generation") == after.get("config_generation"):
            break
        if time.monotonic() >= snapshot_deadline:
            fail("atomic_generation_mismatch", session_generation=session.get("generation"), state_generation=after.get("config_generation"))
        time.sleep(0.025)
    expected = {
        "service_instance_id": trust["service_instance_id"],
        "lease_id": lease_id,
        "effective_principal": principal,
        "effective_organization": organization,
        "effective_channel": channel,
        "verified_package": package + "@" + version,
        "verified_digest": digest,
        "status": "healthy",
    }
    for key, value in expected.items():
        if after.get(key) != value:
            fail("bootstrap_policy_changed", field=key)
    if any(session.get(key) != value for key, value in {
        "principal": principal, "organization": organization, "channel": channel,
        "lease_id": lease_id, "managed_by": "ci-registry-session-bootstrap",
    }.items()):
        fail("authoritative_registry_session_drifted")
    try:
        after_epoch = int(after.get("session_epoch", 0))
        lease_expires_at = float(after.get("lease_expires_at", 0))
    except (TypeError, ValueError):
        fail("bootstrap_state_types_invalid")
    if after_epoch <= before_epoch or after_epoch <= int(trust["session_epoch"]):
        fail("registry_session_renewal_frozen", before=before_epoch, after=after_epoch)
    if after_heartbeats <= before_heartbeats or after_heartbeats <= int(trust["heartbeat_count"]):
        fail("fresh_candidate_verification_progress_frozen", before=before_heartbeats, after=after_heartbeats)
    if lease_expires_at <= time.time():
        fail("publisher_session_expired")
    print(f"PEER_OK=1 pid={pid} start_ticks={trust['process_start_ticks']} instance={trust['service_instance_id']} lease_id={lease_id} epoch_before={before_epoch} epoch_after={after_epoch} verifications_before={before_heartbeats} verifications_after={after_heartbeats} principal={principal} organization={organization} channel={channel} verified={package}@{version}")
except SystemExit:
    raise
except Exception as exc:
    fail("unexpected_error", detail=type(exc).__name__)
PY
