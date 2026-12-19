# publisher

`publish_status.py` is a dependency-free Python 3 publisher that turns live Slurm
state into a single JSON document for the Colby GPU Cluster macOS app (and any
other consumer of the `colby-gpu-status/1` contract). It uses the standard
library only — no `pip install`, no third-party imports.

## What it does

On each invocation it reads these Slurm views, with a 10-second timeout on
each command except the optional accounting queries:

| Command | Purpose |
|---|---|
| `sinfo --all -N -h --Format …` | CPU and GPU nodes, states, GresUsed, CPU counts, memory, reasons and partitions |
| `squeue --all -h -o '%i\|%u\|%j\|%T\|%M\|%l\|%D\|%N\|%R\|%S\|%P\|%b\|%E\|%v\|%C'` | jobs, actual partitions, start or expected start, requests, dependencies and reservations |
| `scontrol show res` | reservations |
| `scontrol --oneliner show nodes` | `AllocMem`, `LastBusyTime`, `CPULoad`, `FreeMem`, `RealMemory` and `BootTime` when reported |
| `sacct` | recent job end times for idle nodes, when accounting is available (3-second timeout) |

Raw stdout is parsed and written as one JSON object:

```json
{
  "schema": "colby-gpu-status/1",
  "cluster": "Colby HPC",
  "generated_at": "2026-10-05T14:30:00-04:00",
  "coverage": {
    "nodes": {"status": "complete", "observed_at": "2026-10-05T14:29:58-04:00"},
    "jobs": {"status": "complete", "observed_at": "2026-10-05T14:29:59-04:00"},
    "reservations": {"status": "complete", "observed_at": "2026-10-05T14:30:00-04:00"},
    "node_details": {"status": "complete", "observed_at": "2026-10-05T14:30:00-04:00"}
  },
  "topology_fingerprint": "sha256-of-normalized-node-gres-and-partitions",
  "nodes": [{"name": "n15", "state": "mixed", "partitions": ["gpu"], "gpu_type": "h200",
             "gpus_total": 4, "gpus_used": 2, "gpu_usage_source": "slurm_gres_used",
             "cpus_total": 64, "cpus_alloc": 32, "cpus_idle": 32,
             "gpus": [{"type": "h200", "total": 4, "used": 2}],
             "mem_total_mb": 515000, "mem_alloc_mb": 128000, "reason": null}],
  "jobs": [{"id": "1001", "user": "alice", "name": "train-h200", "state": "RUNNING",
            "partition": "gpu", "nodes": ["n15", "n16"], "gpus": 4, "gres": "gpu:h200:4", "elapsed_s": 93784,
            "time_limit_s": 604800, "start_time": "2026-10-04T12:26:56-04:00", "reason": null}],
  "reservations": [{"name": "workshop", "nodes": ["n21", "n22"],
                    "start": "2026-10-15T14:00:00-04:00",
                    "end": "2026-10-15T18:00:00-04:00", "users": ["alice", "bwong"]}]
}
```

Parsing notes:

* Node-state aliases are normalized, but compact and named Slurm flags are
  retained, such as `idle*`, `idle-` and `mixed+maint`. Draining and drained
  nodes, failures and reboots are distinguishable.
* Each distinct GPU/MIG type has its own `nodes[].gpus` total and used count;
  mixed `gpu:A100:1,gpu:1g.20gb:4` is never counted as five A100s.
  `gpu_type`/`gpus_total`/`gpus_used` retain only the primary full GPU
  (or the primary slice for MIG-only nodes). Untyped GRES has `type: null`.
  Socket/IDX suffixes and `(null)` are tolerated.
* Compressed nodelists (`n[1-2,5]`) are expanded.
* Slurm durations (`D-HH:MM:SS`, `HH:MM:SS`, `MM:SS`, `MM`, `UNLIMITED`) are
  converted to seconds; `UNLIMITED` becomes `null`.
* All timestamps are emitted as ISO8601 with a timezone offset (naive Slurm
  timestamps are interpreted as local time).
* `GresUsed` measures allocation on a node. `used` is `null` when allocation
  is unreported or cannot be attributed to that type. Job `gres` preserves
  requested types/counts; it never implies device binding or measured usage.
* `mem_alloc_mb` is Slurm's per-node `AllocMem`, not OS free or used memory;
  `null` is unknown and `0` is measured zero. `last_busy_at` is present when
  the scheduler reports node idle history.
* On both CPU and GPU hosts, `cpu_load` is the reported load average, not
  utilization. `mem_free_mb` is OS free memory; `real_memory_mb` is configured
  Slurm memory. Their difference is not job usage. `boot_time` is ISO8601.
  These optional fields use `coverage.node_details`; unavailable readings
  are omitted and measured zero is preserved.
* Optional `last_job_end` gives the most recent known job end for an idle
  node. If accounting is unavailable or returns no usable history, the field
  is omitted and the snapshot still publishes.
* `coverage` describes each view independently. A failed optional read is
  `unavailable` with no timestamp, not a new observation of zero activity.
  A restricted census is `partial` and names the requested partitions.
* `topology_fingerprint` is a SHA-256 of normalized node names, GRES types and
  totals, and partitions; utilization and ordering do not change it.

## Trend keys

Each run keeps its history in `<out>.ema.json` (override with `--state PATH`). Use a
separate path per cluster and partition scope. Keep it between runs. `--telemetry PATH`
reads the GPU cache in sample order; it is optional. The status schema stays
`colby-gpu-status/1`. Missing signals are **unknown**, not zero.

| JSON field | Time constant | Input |
|---|---:|---|
| `nodes[].trend.duty_30m` | 30 min | Allocated GPUs / total, or allocated CPU cores / total on CPU nodes |
| `nodes[].trend.duty_3d` | 3 days | Same, seeded from nine days of Slurm accounting |
| `nodes[].trend.wear_24h` | 24 h | Measured GPU utilization fraction |
| `nodes[].trend.thermal_30m` | 30 min | Higher of hottest device (35–85 °C scaled to 0–1) and 95% of peak device watts divided by rated board watts, capped at 1. Unknown boards use temperature alone. |
| `nodes[].trend.last_active_at` | — | ISO8601 timestamp of the latest cached sample with any GPU at 5% utilization or more, or drawing at least 25% of its rated board power when utilization is missing. Omitted if no sample shows activity. Slurm allocations and reservations are not activity. |
| `nodes[].trend.down_since` | — | Start of the current outage, seeded from the Slurm reason timestamp when available |
| `cluster_trend.queue_10m` | 10 min | Pending GPUs / total GPUs, capped at 2 |

Averages hold the last observation for intervals up to half a time constant
(at most two hours). Longer gaps lose weight instead of counting as idle.
Values are normalized by observed weight and omitted below 25%. On cold start,
low history weight or after six hours away, a separate `sacct` query can take up
to 25 seconds. If unavailable, the three-day average builds from new observations.
Check `coverage.history` and `coverage.telemetry` for availability.

Fixture mode stays stateless unless `--state` or `--telemetry` is supplied.

## Usage

```bash
# default: writes ./status.json for all CPU and GPU partitions, cluster "Colby HPC"
python3 publish_status.py

# explicit destination and cluster label
python3 publish_status.py --out /var/www/html/colby-gpu-status/status.json --cluster "Colby HPC"

# deliberately publish a scoped census
python3 publish_status.py --partition debug
```

Options: `--out PATH`, `--cluster NAME`, `--partition NAME[,NAME…]`,
`--anonymize-users`, `--from-fixture-dir DIR`.

The output is written atomically: a temporary file in the destination directory
is made mode `0644` before replacing `--out`. Directory permissions are unchanged.
A failed or timed-out `sinfo` or `squeue` exits nonzero without replacing the
output. A failure or timeout while reading reservations or allocated memory
logs a warning and still publishes; unavailable reservations are emitted as `[]`.
Missing required fixtures and output write failures also exit nonzero.

### `--anonymize-users`

Every username other than the invoking user (`$USER` / `getpass.getuser()`) is
replaced with a deterministic `user-<8 hex chars of sha256>` label in both
`jobs[].user` and `reservations[].users`. The publisher's own user is preserved so
the app can still highlight the current user's jobs. Use this when the JSON is
served to a wider audience and other users' names should not be exposed.

### `--from-fixture-dir DIR` (dev flag)

Reads captured command output verbatim from `DIR` instead of contacting a
cluster, so the publisher and the app can be exercised with no Slurm access:

```
DIR/sinfo.txt         # output of the sinfo command
DIR/squeue.txt        # output of the squeue command
DIR/scontrol-res.txt  # output of scontrol show res
DIR/scontrol-nodes.txt  # optional output of scontrol --oneliner show nodes
DIR/sacct.txt           # optional accounting history for idle nodes
```

```bash
python3 publish_status.py --from-fixture-dir tests/fixtures --out /tmp/status.json
```

The fixture capture in `tests/fixtures` includes an optional GresUsed column
(fourth field of each `sinfo.txt` line) to exercise the used-GPU parsing path
offline. Both the plain and the extended line shapes are accepted.

## Tests

Standard library `unittest`; the suite never contacts a cluster or the network.

```bash
# from the repo root
python3 -m unittest discover -s publisher/tests -v

# from this directory
python3 -m unittest discover -s tests -v
# or simply
python3 -m unittest
```

## Scheduling

The app expects a fresh document roughly every minute.

### cron

```cron
* * * * * cd /path/to/publisher && /usr/bin/python3 publish_status.py --out /var/www/html/colby-gpu-status/status.json
```

### systemd

`/etc/systemd/system/colby-gpu-status.service`

```ini
[Unit]
Description=Publish Colby GPU Slurm status JSON

[Service]
Type=oneshot
WorkingDirectory=/path/to/publisher
ExecStart=/usr/bin/python3 /path/to/publisher/publish_status.py --out /var/www/html/colby-gpu-status/status.json
User=slurm-publisher
```

`/etc/systemd/system/colby-gpu-status.timer`

```ini
[Unit]
Description=Refresh Colby GPU status every minute

[Timer]
OnBootSec=30
OnUnitActiveSec=60
AccuracySec=5
Persistent=true

[Install]
WantedBy=timers.target
```

Enable with `systemctl enable --now colby-gpu-status.timer`.

If the JSON is published to a world-readable location, run with
`--anonymize-users` so only the publishing account's username appears.
