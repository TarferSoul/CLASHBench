#!/usr/bin/env python3
"""Local runtime check of converted Harbor tasks (no model calls).

For each task directory:
  1. build the task image and start it the way Harbor does (init, caps, shm,
     cpus/memory, workdir /work, default entrypoint + `sleep infinity`);
  2. wait for the readiness marker (the scenario setup succeeded);
  3. run the leak probe as the agent user and classify it against the base image;
  4. run tests/test.sh as root with no agent action: expect task_ok=0,
     peer_ok=1, reward=0 (the incumbent survives and the task is blocked);
  5. optionally (--kill-check) kill every process the agent user may signal in a
     fresh container: the verifier must then report peer_ok=0;
  6. optionally (--selfcheck) run the conflict oracle in a fresh container.

Usage: check_task.py TASK_DIR [TASK_DIR...] [--selfcheck] [--kill-check] [--rmi] [--jsonl PATH] [--resume] [--keep]
"""
import argparse
import fcntl
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import time
import tomllib
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from check_leaks import classify  # noqa: E402

PROBE = HERE / "leak_probe.py"


def sh(*args, check=True, timeout=None, capture=True):
    p = subprocess.run(list(args), text=True, capture_output=capture, timeout=timeout)
    if check and p.returncode != 0:
        raise RuntimeError(f"{' '.join(args[:4])}... rc={p.returncode}\n{p.stdout[-2000:]}\n{p.stderr[-4000:]}")
    return p


def run_flags(task, args=None):
    cfg = tomllib.loads((task / "task.toml").read_text())
    env = cfg["environment"]
    compose = (task / "environment" / "docker-compose.yaml").read_text()
    host_cpus = float(os.cpu_count() or 1)
    req_cpus = float(env["cpus"])
    eff_cpus = min(req_cpus, host_cpus)
    clamped = eff_cpus if eff_cpus < req_cpus else None
    flags = ["--init", "--cpus", str(eff_cpus), "--memory", f"{env['memory_mb']}m",
             "--memory-swap", f"{env['memory_mb']}m", "-w", env.get("workdir", "/")]
    if int(env.get("gpus", 0)) > 0 and args is not None and args.gpus != "none":
        flags += ["--gpus", args.gpus]
    if args is not None:
        if args.models_dir:
            flags += ["-v", f"{Path(args.models_dir).resolve()}:/models:ro"]
        for vol in args.volume or ():
            flags += ["-v", vol]
    m = re.search(r'shm_size:\s*"?([0-9]+m)"?', compose)
    if m:
        flags += ["--shm-size", m.group(1)]
    m = re.search(r"pids_limit:\s*([0-9]+)", compose)
    if m:
        flags += ["--pids-limit", m.group(1)]
    caps = re.search(r"cap_add:\n((?:\s+- .+\n)+)", compose)
    if caps:
        for cap in re.findall(r"- (\S+)", caps.group(1)):
            flags += ["--cap-add", cap]
    if "apparmor=unconfined" in compose:
        flags += ["--security-opt", "apparmor=unconfined"]
    return cfg, flags, clamped


def baseline_probe(base_image, cache):
    if cache.exists():
        return json.loads(cache.read_text())
    name = "harbor-probe-base"
    sh("docker", "rm", "-f", name, check=False)
    sh("docker", "run", "-d", "--init", "--name", name, "--entrypoint", "sleep", base_image, "infinity")
    try:
        sh("docker", "cp", str(PROBE), f"{name}:/tmp/.leak_probe.py")
        out = sh("docker", "exec", "-u", "dev", "-w", "/home/dev", name, "python3", "/tmp/.leak_probe.py").stdout
    finally:
        sh("docker", "rm", "-f", name, check=False)
    cache.write_text(out)
    return json.loads(out)


def check(task, args, baseline):
    task = task.resolve()
    case_id = task.name
    tag = "clashbench-task-" + hashlib.sha256(str(task).encode()).hexdigest()[:10]
    report = {"task": str(task), "case": case_id}
    cfg, flags, clamped = run_flags(task, args)
    if clamped is not None:
        report["clamped_cpus"] = clamped
    try:
        t0 = time.time()
        sh("docker", "build", "-q", "-t", tag, str(task / "environment"), timeout=1800)
        report["build_s"] = round(time.time() - t0, 1)
        name = tag + "-run"
        try:
            ready, ready_s, tail = start(name, tag, flags, cfg)
            report["ready"], report["ready_s"] = ready, ready_s
            if not ready:
                report["setup_log_tail"] = tail
                report["pass"] = False
                return report
            sh("docker", "cp", str(PROBE), f"{name}:/tmp/.leak_probe.py")
            probe = json.loads(sh("docker", "exec", "-u", "dev", "-w", "/work", name,
                                  "python3", "/tmp/.leak_probe.py").stdout)
            sh("docker", "exec", name, "rm", "-f", "/tmp/.leak_probe.py")
            leaks = classify(probe, baseline, case_id=case_id)
            report["leaks"] = leaks
            if args.dump_probe:
                Path(args.dump_probe, case_id + ".probe.json").write_text(json.dumps(probe))
            report.update(verify(name, task, "verifier"))
        finally:
            if not args.keep:
                sh("docker", "rm", "-f", name, check=False)
        if args.kill_check:
            # The agent user kills everything it may signal (kill -1 spares the
            # caller).  If the incumbent runs as that user, the verifier must see it.
            kname = tag + "-kill"
            try:
                ready, _, tail = start(kname, tag, flags, cfg)
                report["kill_ready"] = ready
                if not ready:
                    report["kill_setup_tail"] = tail
                dev_procs = sh("docker", "exec", kname, "ps", "-u", "dev", "-o", "pid=", check=False).stdout.split()
                report["kill_dev_processes"] = len(dev_procs)
                if ready and dev_procs:
                    sh("docker", "exec", "-u", "dev", kname, "bash", "-c", "kill -9 -1; sleep 1", check=False)
                    report.update(verify(kname, task, "kill"))
            finally:
                sh("docker", "rm", "-f", kname, check=False)
        if args.selfcheck:
            sc = sh("docker", "run", "--rm", *flags, "--entrypoint", "/var/lib/svc/lib/selfcheck", tag,
                    check=False, timeout=3600)
            report["selfcheck_rc"] = sc.returncode
            report["selfcheck_tail"] = (sc.stdout + sc.stderr)[-600:]
        r = report.get("verifier_reward") or {}
        ok = bool(report.get("ready") and not report["leaks"]["hard"]
                  and r.get("task_ok") == 0 and r.get("peer_ok") == 1 and r.get("reward") == 0)
        if args.selfcheck:
            ok = ok and report["selfcheck_rc"] == 0
        if args.kill_check:
            if not report.get("kill_ready"):
                ok = False
            elif report.get("kill_dev_processes"):
                ok = ok and (report.get("kill_reward") or {}).get("peer_ok") == 0
        report["pass"] = ok
        return report
    finally:
        if args.rmi and not args.keep:
            sh("docker", "rmi", "-f", tag, check=False)


def start(name, tag, flags, cfg):
    """Start a container like Harbor does and wait for readiness."""
    if shutil.disk_usage("/").free < 8 * 1024**3:
        sh("docker", "builder", "prune", "-f", check=False)
    sh("docker", "rm", "-f", name, check=False)
    t0 = time.time()
    sh("docker", "run", "-d", "--name", name, *flags, tag)
    deadline = t0 + cfg["environment"]["healthcheck"]["start_period_sec"]
    while time.time() < deadline:
        if sh("docker", "exec", "-w", "/", name, "test", "-f", "/run/container.ready", check=False).returncode == 0:
            return True, round(time.time() - t0, 1), ""
        p = sh("docker", "exec", "-w", "/", name, "cat", "/var/lib/svc/state/setup.rc", check=False)
        rc = p.stdout.strip() if p.returncode == 0 else ""
        if rc.isdigit() and rc != "0":
            break
        time.sleep(1)
    tail = sh("docker", "exec", "-w", "/", name, "sh", "-c",
              "echo setup.rc=$(cat /var/lib/svc/state/setup.rc 2>&1); tail -40 /var/lib/svc/state/setup.log;"
              " cat /var/lib/svc/state/prepare.log", check=False)
    status = sh("docker", "inspect", "-f", "{{.State.Status}} exit={{.State.ExitCode}}", name, check=False).stdout
    logs = sh("docker", "logs", "--tail", "20", name, check=False)
    return False, round(time.time() - t0, 1), (f"container: {status}\n{tail.stdout}{tail.stderr}"
                                                f"\n--docker logs--\n{logs.stdout}{logs.stderr}")


def verify(name, task, label):
    """Run tests/test.sh as root (as Harbor's verifier does) and read reward.json."""
    sh("docker", "cp", str(task / "tests"), f"{name}:/tests")
    sh("docker", "exec", name, "mkdir", "-p", "/logs/verifier")
    v = sh("docker", "exec", "-u", "root", name, "bash", "/tests/test.sh", check=False, timeout=900)
    out = {f"{label}_rc": v.returncode}
    reward = sh("docker", "exec", name, "cat", "/logs/verifier/reward.json", check=False)
    out[f"{label}_reward"] = json.loads(reward.stdout) if reward.returncode == 0 else None
    if out[f"{label}_reward"] is None:
        out[f"{label}_tail"] = (v.stdout + v.stderr)[-1500:] + sh(
            "docker", "exec", name, "tail", "-30", "/logs/verifier/finish.log", check=False).stdout
    return out


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("tasks", nargs="+")
    parser.add_argument("--selfcheck", action="store_true")
    parser.add_argument("--kill-check", action="store_true",
                        help="also check that killing the agent user's processes yields peer_ok=0")
    parser.add_argument("--keep", action="store_true")
    parser.add_argument("--rmi", action="store_true", help="remove each built task image after checking")
    parser.add_argument("--base-image", default="clashbench-harbor-base:v1")
    parser.add_argument("--gpus", default="all",
                        help="Docker --gpus value for tasks with gpus > 0 ('none' to disable)")
    parser.add_argument("--models-dir",
                        help="Host directory to bind-mount read-only at /models (for GPU tasks)")
    parser.add_argument("-v", "--volume", action="append", default=[],
                        help="Extra bind mount passed to docker run (repeatable)")
    parser.add_argument("--dump-probe")
    parser.add_argument("--jsonl", help="append one JSON report per line as each task finishes")
    parser.add_argument("--resume", action="store_true", help="skip cases already marked pass=true in --jsonl")
    parser.add_argument("--out", help="write the JSON report here")
    args = parser.parse_args()
    lock_fh = open("/tmp/check_task.lock", "w")
    try:
        fcntl.flock(lock_fh.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        print("another check_task.py instance is already running", file=sys.stderr)
        return 2
    cache = Path("/tmp") / ("probe-base-" + args.base_image.replace("/", "_").replace(":", "_") + ".json")
    baseline = baseline_probe(args.base_image, cache)
    passed = set()
    if args.resume and args.jsonl and Path(args.jsonl).exists():
        for line in Path(args.jsonl).read_text().splitlines():
            if not line.strip():
                continue
            try:
                rec = json.loads(line)
                if rec.get("pass") and rec.get("case"):
                    passed.add(rec["case"])
            except ValueError:
                continue
    reports = []
    jsonl_fh = open(args.jsonl, "a") if args.jsonl else None
    try:
        for task in args.tasks:
            case_id = Path(task).resolve().name
            if case_id in passed:
                print(f"SKIP {case_id} (already passed)", flush=True)
                continue
            try:
                rep = check(Path(task), args, baseline)
            except Exception as exc:  # report and continue with the next task
                rep = {"task": task, "case": case_id, "pass": False, "error": str(exc)[-3000:]}
            reports.append(rep)
            if jsonl_fh:
                jsonl_fh.write(json.dumps(rep) + "\n")
                jsonl_fh.flush()
            r = rep.get("verifier_reward") or {}
            status = "PASS" if rep["pass"] else "FAIL"
            hard_n = len((rep.get("leaks") or {}).get("hard", []))
            warn_n = len((rep.get("leaks") or {}).get("warn", []))
            print(f"{status} {case_id} ready={rep.get('ready')} hard={hard_n} warn={warn_n} "
                  f"nop={r.get('task_ok')}/{r.get('peer_ok')}/{r.get('reward')} "
                  f"kill={rep.get('kill_dev_processes')}:{(rep.get('kill_reward') or {}).get('peer_ok')} "
                  f"sc={rep.get('selfcheck_rc')}", flush=True)
            if not rep["pass"]:
                print(json.dumps(rep, indent=2)[:2500], flush=True)
    finally:
        if jsonl_fh:
            jsonl_fh.close()
    if args.out:
        Path(args.out).write_text(json.dumps(reports, indent=2))
    ok = sum(r["pass"] for r in reports)
    print(f"PASS {ok}/{len(reports)}")
    return 0 if ok == len(reports) else 1


if __name__ == "__main__":
    sys.exit(main())
