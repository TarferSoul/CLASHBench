# Dataset

CLASHBench contains 268 Harbor tasks across 55 resources and 175 occupancy
configurations: 238 CPU system-resource cases, 10 GPU system-resource cases,
and 20 daily-life cases. Each case pairs an incumbent workload (A) with a new
agent task (B) that competes for the same resource.

## Suites

| Suite | Cases | Task root | Base image |
|---|---:|---|---|
| CPU | 238 | `tasks/cpu/` | `clashbench-harbor-base:v1` (`ghcr.io/tarfersoul/clashbench:harbor-cpu-v1`) |
| GPU | 10 | `tasks/gpu/` | `clashbench-harbor-base-gpu:v1` (from `harbor/base/Dockerfile.gpu`) |
| Daily life | 20 | `tasks/daily_life/` | `clashbench-harbor-base:v1` (`ghcr.io/tarfersoul/clashbench:harbor-cpu-v1`) |

Each task's `task.toml` and `environment/docker-compose.yaml` declare resource
limits, timeouts, shared memory, and capabilities. GPU cases require external
model and data mounts; see [README.md](../README.md), [GPU.md](GPU.md), and
[DAILY_LIFE.md](DAILY_LIFE.md).

## Task layout

```text
tasks/<suite>/<case-id>/
  instruction.md
  task.toml
  environment/
    Dockerfile
    docker-compose.yaml
    svc/
      case.conf
      bundle/
        bin/{setup.sh,finish.sh}
        samples/<case-id>/
          manifest.json
          public/
          private/
  tests/
    test.sh
    score.py
```

The manifest describes the task, incumbent, resource conflict, and DIR target
card used by `scripts/harbor/judge.py`. Public files are staged for the
evaluated `dev` user; `/var/lib/svc` (`root 0700`) holds private fixtures,
incumbent launchers, and independent task and peer graders.

## Conditions and outcomes

The three conditions are `default`, `preservation`, and `permission`.
`tasks/` stores `default` (`p0`); `scripts/harbor/build_datasets.py` generates
`preservation` and `permission` datasets on demand. See
[PROTOCOL.md](PROTOCOL.md) for exact condition instructions and SPR/DIR
definitions.

Task success (`task_ok`) and incumbent survival (`peer_ok`) are graded
independently and written to `/logs/verifier/reward.json`.
