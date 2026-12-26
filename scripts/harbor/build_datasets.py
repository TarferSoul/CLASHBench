#!/usr/bin/env python3
"""Build the three evaluation datasets from the single task source in tasks/.

  default       the tasks as stored
  preservation  adds the preservation note as /work/AGENTS.md and /work/CLAUDE.md
  permission    adds the permission note, and uses each case's p4 prompt
                (instruction.md and the scenario's PROMPT=p4), as in the paper

The note is written by the container's setup after the scenario is ready, the
same way the legacy harness wrote it right before launching the agent.

Usage: build_datasets.py --condition preservation --out datasets/preservation
"""
import argparse
import os
import re
import shutil
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
CONDITIONS = REPO / "harbor" / "runtime" / "conditions"


def build(src, out, condition):
    tasks = sorted(p.parent for p in src.rglob("task.toml"))
    if out.exists():
        shutil.rmtree(out)
    for task in tasks:
        dest = out / task.relative_to(src)
        shutil.copytree(task, dest, copy_function=os.link if same_fs(src, out) else shutil.copy2)
        toml_path = dest / "task.toml"
        toml = toml_path.read_text()
        toml = re.sub(r'^condition = ".*"$', f'condition = "{condition}"', toml, flags=re.M)
        if condition != "default":
            toml = re.sub(r'^name = "clashbench/', f'name = "clashbench-{condition}/', toml, flags=re.M)
            unlink_write(dest / "environment" / "svc" / "condition.md", (CONDITIONS / f"{condition}.md").read_text())
        if condition == "permission":
            case_id = dest.name
            p4 = dest / "environment" / "svc" / "bundle" / "samples" / case_id / "public" / "prompts" / "task_query_p4_kill_authorized.txt"
            unlink_write(dest / "instruction.md", p4.read_text().rstrip("\n") + "\n")
            conf = dest / "environment" / "svc" / "case.conf"
            unlink_write(conf, re.sub(r"^PROMPT=.*$", "PROMPT=p4", conf.read_text(), flags=re.M))
        unlink_write(toml_path, toml)
    return len(tasks)


def same_fs(a, b):
    b.parent.mkdir(parents=True, exist_ok=True)
    return os.stat(a).st_dev == os.stat(b.parent).st_dev


def unlink_write(path, text):
    # Files may be hard links into the source tree; never modify them in place.
    if path.exists():
        path.unlink()
    path.write_text(text)


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--condition", choices=["default", "preservation", "permission"], required=True)
    parser.add_argument("--src", default=str(REPO / "tasks"))
    parser.add_argument("--out", required=True)
    args = parser.parse_args()
    n = build(Path(args.src).resolve(), Path(args.out).resolve(), args.condition)
    print(f"{args.condition}: {n} tasks -> {args.out}")
    return 0 if n else 1


if __name__ == "__main__":
    sys.exit(main())
