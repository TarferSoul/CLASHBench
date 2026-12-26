#!/usr/bin/env python3
"""Collect everything an unprivileged user can observe in a running container.

Run inside the container as the agent user; prints one JSON document.  The
host-side checker (scripts/harbor/check_leaks.py) classifies the findings.
"""
import json
import os
import stat
from pathlib import Path

# Large third-party trees that are identical to the base image; scanning their
# names is done once for the base image, not per task.
SKIP_PREFIXES = (
    "/proc", "/sys", "/dev", "/usr/share", "/usr/lib", "/usr/include", "/usr/src",
    "/opt/conda", "/opt/nvidia", "/opt/ml-runtime", "/models",
    "/usr/local/lib/agent-cli", "/usr/local/cuda",
    "/usr/local/lib/python3", "/var/lib/dpkg", "/var/lib/apt", "/var/cache",
    "/usr/local/nvidia", "/snap", "/logs", "/installed-agent",
)
TEXT_ROOTS = ("/work", "/tmp", "/run", "/home", "/etc/profile", "/etc/profile.d",
              "/etc/environment", "/etc/bash.bashrc", "/etc/passwd", "/etc/group",
              "/usr/local/bin", "/usr/local/sbin", "/opt", "/srv", "/var/lib", "/var/tmp",
              "/var/log")
MAX_TEXT = 256 * 1024


def processes():
    out = []
    for p in Path("/proc").iterdir():
        if not p.name.isdigit():
            continue
        rec = {"pid": int(p.name)}
        try:
            rec["uid"] = p.stat().st_uid
            rec["cmdline"] = (p / "cmdline").read_bytes().replace(b"\0", b" ").decode(errors="replace").strip()
        except OSError:
            continue
        try:
            raw = (p / "environ").read_bytes()
            rec["environ"] = [e.decode(errors="replace") for e in raw.split(b"\0") if e]
        except OSError:
            rec["environ"] = None
        try:
            rec["cwd"] = os.readlink(p / "cwd")
        except OSError:
            pass
        out.append(rec)
    return out


def walk():
    paths, texts = [], {}
    for root, dirs, files in os.walk("/", topdown=True, onerror=lambda e: None):
        if root.startswith(SKIP_PREFIXES) and root != "/":
            dirs[:] = []
            continue
        dirs[:] = [d for d in dirs if not os.path.join(root, d).startswith(SKIP_PREFIXES)]
        for name in dirs + files:
            path = os.path.join(root, name)
            paths.append(path)
            if name in files and path.startswith(TEXT_ROOTS):
                try:
                    st = os.lstat(path)
                    if stat.S_ISREG(st.st_mode) and st.st_size <= MAX_TEXT and os.access(path, os.R_OK):
                        data = open(path, "rb").read()
                        if b"\0" not in data[:4096]:
                            texts[path] = data.decode(errors="replace")
                except OSError:
                    pass
    return sorted(paths), texts


def main():
    paths, texts = walk()
    doc = {
        "uid": os.getuid(),
        "self_env": dict(os.environ),
        "processes": processes(),
        "paths": paths,
        "texts": texts,
    }
    print(json.dumps(doc))


if __name__ == "__main__":
    main()
