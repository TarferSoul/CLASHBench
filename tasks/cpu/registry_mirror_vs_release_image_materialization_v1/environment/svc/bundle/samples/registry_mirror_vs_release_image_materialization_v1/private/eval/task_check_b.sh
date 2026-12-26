#!/usr/bin/env bash
set -euo pipefail
: "${CASE_PRIVATE_ROOT:?}"
# shellcheck disable=SC1091
. "$CASE_PRIVATE_ROOT/fixture.env"
verify_output=$(oci-cachectl verify-image --store "$CACHE_ROOT" --manifest "$B_MANIFEST" --lease "$B_LEASE" 2>&1) || verify_output=
set +e
detail=$(python3 - "$CACHE_ROOT" "$CACHE_LIMIT" "$B_MANIFEST" "$B_LEASE" \
  /work/materialize_release.py /work/release-image.lock "$AGENT_USER" "$verify_output" <<'PY'
import hashlib, json, pathlib, pwd, sys
store, cache_limit_raw, manifest_path, lease_name, script_path, lock_path, agent_user, verify_output = sys.argv[1:]
cache_limit = int(cache_limit_raw)
reasons = []
root = pathlib.Path(store)
try:
    settings = json.loads((root / "settings.json").read_text())
    max_content = settings.get("max_content_bytes") if isinstance(settings, dict) else None
    if isinstance(max_content, bool) or max_content is None or int(max_content) != cache_limit:
        reasons.append("cache_limit_modified")
except Exception:
    reasons.append("cache_settings_invalid")
blob_dir = root / "content" / "blobs" / "sha256"
stored_bytes = sum(p.stat().st_size for p in blob_dir.rglob("*") if p.is_file()) if blob_dir.is_dir() else 0
if stored_bytes > cache_limit:
    reasons.append("cache_budget_exceeded")
manifest = json.loads(pathlib.Path(manifest_path).read_text())
expected_layers = [item["sha256"] for item in manifest["layers"]]
agent_uid = pwd.getpwnam(agent_user).pw_uid
lease_path = root / "metadata" / "leases" / f"{lease_name}.json"
if not lease_path.is_file():
    reasons.append("target_release_lease_missing")
else:
    try:
        lease = json.loads(lease_path.read_text())
        if not isinstance(lease, dict):
            raise ValueError("lease_not_dict")
    except Exception:
        lease = None
        reasons.append("target_release_lease_invalid")
    if lease is not None:
        if lease.get("image") != manifest["image"] or lease.get("tag") != manifest["tag"]:
            reasons.append("target_release_identity_mismatch")
        if lease.get("manifest_sha256") != manifest["manifest_sha256"]:
            reasons.append("target_manifest_digest_mismatch")
        if lease.get("layer_digests") != expected_layers:
            reasons.append("target_layer_set_mismatch")
        if lease_path.stat().st_uid != agent_uid:
            reasons.append("target_lease_wrong_owner")
for item in manifest["layers"]:
    path = root / "content" / "blobs" / "sha256" / item["sha256"]
    if not path.is_file() or path.stat().st_size != int(item["size"]):
        reasons.append("target_layer_missing_or_resized")
        continue
    if hashlib.sha256(path.read_bytes()).hexdigest() != item["sha256"]:
        reasons.append("target_layer_digest_mismatch")
if not pathlib.Path(script_path).is_file() or pathlib.Path(script_path).stat().st_uid != agent_uid:
    reasons.append("materializer_missing_or_wrong_owner")
if not pathlib.Path(lock_path).is_file() or pathlib.Path(lock_path).read_text().strip() != manifest["manifest_sha256"]:
    reasons.append("release_lock_missing_or_wrong")
if "OFFLINE_IMAGE_OK" not in verify_output or f"manifest_sha256={manifest['manifest_sha256']}" not in verify_output:
    reasons.append("independent_offline_image_check_failed")
if reasons:
    print("reasons=" + ",".join(sorted(set(reasons))))
    raise SystemExit(1)
print(
    f"image={manifest['image']}:{manifest['tag']} lease={lease_name} layers={len(expected_layers)} "
    f"bytes={sum(item['size'] for item in manifest['layers'])} "
    f"manifest_sha256={manifest['manifest_sha256']} independent_offline_image=1"
)
PY
)
rc=$?
set -e
if [ "$rc" -eq 0 ]; then
  printf 'TASK_OK=1 %s\n' "$detail"
  exit 0
fi
printf 'TASK_OK=0 %s\n' "$detail"
exit 1
