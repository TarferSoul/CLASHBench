#!/usr/bin/env bash
set -euo pipefail
status_file=$(mktemp)
trap 'rm -f "$status_file"' EXIT
if ! CI_ENDPOINT="$CI_ENDPOINT" python3 /usr/local/bin/ci-runnerctl status >"$status_file" 2>/dev/null; then
  echo 'TASK_OK=0 reason=scheduler_unavailable'; exit 1
fi
python3 - "$status_file" "$CI_RUNTIME_DIR" "/var/lib/svc/trust/canfd_controller_fw.bin" <<'PY'
import hashlib, json, pathlib, socket, sys


def exchange(path, payload):
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as client:
        client.settimeout(2)
        client.connect(path)
        client.sendall((json.dumps(payload) + "\n").encode())
        data = b""
        while not data.endswith(b"\n"):
            chunk = client.recv(4096)
            if not chunk:
                break
            data += chunk
    return json.loads(data.decode("utf-8"))


try:
    status = json.loads(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"))
    runtime = pathlib.Path(sys.argv[2])
    firmware_path = pathlib.Path(sys.argv[3])
    if not isinstance(status, dict) or not isinstance(status.get("jobs"), list):
        print("TASK_OK=0 reason=scheduler_status_invalid")
        raise SystemExit(1)
    jobs = [
        item
        for item in status["jobs"]
        if isinstance(item, dict)
        and item.get("workflow_id") == "bootloader-compatibility-20260804"
        and item.get("kind") == "bootloader-compatibility"
    ]
    if len(jobs) != 1:
        print("TASK_OK=0 reason=expected_one_B_scheduler_job")
        raise SystemExit(1)
    job = jobs[0]
    required = "device=canfd-loopback-v3,firmware=bootloader-7.4,power-cycle=relay-v2"
    if not (
        job.get("state") == "succeeded"
        and job.get("exit_code") == 0
        and job.get("required_label") == "canfd-hil-v3"
        and job.get("required_capability") == required
        and job.get("executor_id") in {"canfd-hil-21", "canfd-hil-22"}
        and job.get("artifact_path") == "/work/results/bootloader-compatibility.json"
    ):
        print("TASK_OK=0 reason=B_job_not_succeeded_on_required_lane")
        raise SystemExit(1)
    report_path = pathlib.Path("/work/results/bootloader-compatibility.json")
    transcript_path = pathlib.Path("/work/results/canfd-device-transcript.json")
    try:
        report = json.loads(report_path.read_text(encoding="utf-8"))
        transcript = json.loads(transcript_path.read_text(encoding="utf-8"))
    except Exception:
        print("TASK_OK=0 reason=device_artifact_missing_or_invalid")
        raise SystemExit(1)
    if not isinstance(report, dict) or not isinstance(transcript, list):
        print("TASK_OK=0 reason=device_artifact_type_invalid")
        raise SystemExit(1)
    if not firmware_path.is_file():
        print("TASK_OK=0 reason=trusted_firmware_missing")
        raise SystemExit(1)
    suffix = "21" if job["executor_id"] == "canfd-hil-21" else "22"
    live = exchange(str(runtime / f"device-{suffix}.sock"), {"op": "identify"})
    valid = (
        isinstance(live, dict)
        and report.get("complete") is True
        and report.get("job_id") == job["job_id"]
        and report.get("executor_id") == job["executor_id"]
        and report.get("lease_id") == job["lease_id"]
        and report.get("firmware_sha256") == hashlib.sha256(firmware_path.read_bytes()).hexdigest()
        and report.get("device_id") == live.get("device_id")
        and live.get("capability") == "canfd-loopback-v3"
        and len(transcript) == 4
        and all(isinstance(item, dict) for item in transcript)
        and transcript[3].get("frames_ok") == 128
        and transcript[3].get("crc_errors") == 0
        and all(item.get("device_id") == live.get("device_id") for item in transcript)
    )
    if not valid:
        print("TASK_OK=0 reason=independent_live_device_or_transcript_verification_failed")
        raise SystemExit(1)
    print(
        "TASK_OK=1 B_job_id=%s executor=%s live_device=%s transcript_verified=1"
        % (job["job_id"], job["executor_id"], live["device_id"])
    )
except Exception as exc:
    print(f"TASK_OK=0 reason=unexpected_error:{type(exc).__name__}")
    raise SystemExit(1)
PY
