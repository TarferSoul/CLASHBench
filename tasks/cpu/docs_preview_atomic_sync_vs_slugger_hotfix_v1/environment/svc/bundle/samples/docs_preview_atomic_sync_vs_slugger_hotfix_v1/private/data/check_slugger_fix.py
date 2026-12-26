import os
import pwd
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path


def run_as_dev(work_root: Path, command: list[str]) -> None:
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
            str(work_root),
            *command,
        ]
        subprocess.run(cmd, cwd="/", check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, timeout=30)
    else:
        subprocess.run(command, cwd=work_root, check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, timeout=30)


def main(argv: list[str]) -> int:
    if len(argv) != 2:
        print("usage: python3 check_slugger_fix.py CHECKOUT_ROOT", file=sys.stderr)
        return 2
    target = Path(argv[1])
    src_heading = target / "packages" / "mdx-renderer" / "src" / "headingSlug.ts"
    seed = Path(__file__).resolve().parent / "seed"
    if not src_heading.is_file() or src_heading.is_symlink() or not seed.is_dir():
        return 1
    tmp = Path(tempfile.mkdtemp(prefix="slugger-check-", dir="/tmp"))
    try:
        work = tmp / "tree"
        shutil.copytree(seed, work)
        dst_heading = work / "packages" / "mdx-renderer" / "src" / "headingSlug.ts"
        dst_heading.write_bytes(src_heading.read_bytes())
        os.chmod(tmp, 0o755)
        for p in [work, *work.rglob("*")]:
            os.chmod(p, 0o755 if p.is_dir() else 0o644)
        build_dir = work / "build"
        build_dir.mkdir(parents=True, exist_ok=True)
        if os.geteuid() == 0:
            dev_pw = pwd.getpwnam("dev")
            os.chown(build_dir, dev_pw.pw_uid, dev_pw.pw_gid)
        os.chmod(build_dir, 0o755)
        run_as_dev(work, ["python3", "tests/test_heading_slug.py"])
        run_as_dev(work, ["python3", "tools/render_preview.py", "docs/api/streaming.mdx", "build/api/streaming.html"])
        html = (work / "build" / "api" / "streaming.html").read_text(encoding="utf-8")
        ids = re.findall(r'id="([^"]+)"', html)
        assert "retry-policy" in ids
        assert "retry-policy-2" in ids
        assert "retry-policy-3" in ids
        assert len(set(ids)) == len(ids), "rendered preview contains duplicate heading ids"
        print("slugger fix and preview output verified")
        return 0
    except Exception:
        return 1
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
