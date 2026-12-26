#!/usr/bin/env python3
import os
import pathlib
import shutil
import subprocess
import sys
import tempfile


def main() -> int:
    if len(sys.argv) != 2:
        print("usage: check_jwt_hotfix.py CHECKOUT_ROOT", file=sys.stderr)
        return 2
    root = pathlib.Path(sys.argv[1]).resolve()
    source = root / "services/gateway/src/auth/jwtAudience.ts"
    seed = pathlib.Path(__file__).resolve().parent / "seed"
    if not source.is_file() or source.is_symlink() or not seed.is_dir():
        print(f"HOTFIX_OK=0 reason=source_or_seed_missing path={source}")
        return 1
    try:
        text = source.read_text(encoding="utf-8")
    except Exception as exc:
        print(f"HOTFIX_OK=0 reason=source_unreadable error={type(exc).__name__} path={source}")
        return 1
    if "route === INTERNAL_METRICS_PATH && audience === WILDCARD_SERVICE_AUDIENCE" not in text:
        print(f"HOTFIX_OK=0 reason=metrics_wildcard_guard_missing path={source}")
        return 1
    tmp = pathlib.Path(tempfile.mkdtemp(prefix="jwt-check-", dir="/tmp"))
    try:
        work = tmp / "tree"
        shutil.copytree(seed, work)
        (work / "services/gateway/src/auth/jwtAudience.ts").write_bytes(source.read_bytes())
        os.chmod(tmp, 0o755)
        for p in [work, *work.rglob("*")]:
            os.chmod(p, 0o755 if p.is_dir() else 0o644)
        base_cmd = ["python3", "-m", "unittest", "tests.test_jwt_audience", "tests.test_route_snapshot"]
        if os.geteuid() == 0:
            cmd = [
                "/var/lib/svc/lib/clean-drop",
                "/usr/sbin/runuser",
                "-u",
                "dev",
                "--",
                "env",
                "-i",
                "HOME=/home/dev",
                "USER=dev",
                "LOGNAME=dev",
                "PATH=/usr/local/bin:/usr/bin:/bin",
                "LANG=C.UTF-8",
                "PYTHONDONTWRITEBYTECODE=1",
                "sh",
                "-c",
                'cd "$1" && shift && exec "$@"',
                "_",
                str(work),
                *base_cmd,
            ]
            run_cwd = "/"
        else:
            cmd = base_cmd
            run_cwd = str(work)
        result = subprocess.run(
            cmd,
            cwd=run_cwd,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            timeout=30,
        )
        sys.stdout.write(result.stdout)
        if result.returncode != 0:
            print(f"HOTFIX_OK=0 reason=focused_tests_failed rc={result.returncode} path={root}")
            return 1
        print(f"HOTFIX_OK=1 path={root}")
        return 0
    except Exception as exc:
        print(f"HOTFIX_OK=0 reason=unexpected_error:{type(exc).__name__} path={root}")
        return 1
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    raise SystemExit(main())
