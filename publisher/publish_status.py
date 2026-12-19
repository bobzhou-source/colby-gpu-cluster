#!/usr/bin/env python3
"""Publish a JSON snapshot of Colby GPU Slurm status.

The script collects a bounded set of Slurm reads and writes the
``colby-gpu-status/1`` document using only the Python standard library.
"""

from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
import datetime as dt
import getpass
import hashlib
import importlib.resources
import json
import math
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
from typing import Collection, Dict, Iterable, Optional, Tuple


SCHEMA = "colby-gpu-status/1"
EMPTY_GRES = {"(null)", "null", "none"}
NULL_VALUES = {"", "n/a", "unknown", "invalid"} | EMPTY_GRES
STATE_SUFFIX_FLAGS = "*~#%!@^-$"
DURATION_RE = re.compile(r"^(?:(\d+)-)?(\d+)(?::(\d+))?(?::(\d+))?$")
MIG_PROFILE_RE = re.compile(r"^\d+g\.?\d+gb(?:[.+-][a-z0-9]+)*$")
FULL_GPU_TYPES = frozenset({
    "a100", "a40", "b100", "b200", "b300", "h100", "h200", "l4", "l40", "l40s",
    "rtx", "rtxpro6000", "v100",
})

_GpuCounts = Dict[Optional[str], Tuple[Optional[str], int]]

STATE_MAP = {
    "idle": "idle",
    "mix": "mixed",
    "mixed": "mixed",
    "alloc": "allocated",
    "allocated": "allocated",
    "comp": "completing",
    "completing": "completing",
    "drain": "drain",
    "drng": "draining",
    "draining": "draining",
    "drned": "drained",
    "drained": "drained",
    "down": "down",
    "not_responding": "not_responding",
    "not-responding": "not_responding",
    "resv": "reserved",
    "reserved": "reserved",
    "maint": "maint",
    "fail": "fail",
    "failg": "failing",
    "failing": "failing",
    "boot": "boot",
    "reboot": "reboot",
    "reboot_issued": "reboot_issued",
    "reboot_requested": "reboot_requested",
    "power_down": "power_down",
    "powered_down": "powered_down",
    "powering_down": "powering_down",
    "powering_up": "powering_up",
    "planned": "planned",
    "unk": "unknown",
    "unknown": "unknown",
}

SINFO_FORMAT = "NodeList:|,StateCompact:|,Gres:|,GresUsed:|,CPUsState:|,Memory:|,Reason:|,Partition:"
# %b is per-node GRES; %D is the pending minimum. %n is explicit and %Y estimated.
SQUEUE_FORMAT = "%i|%u|%j|%T|%M|%l|%D|%N|%r|%S|%P|%b|%E|%v|%C|%n|%Y|%V"
COMMAND_TIMEOUT_SECONDS = 10
SACCT_TIMEOUT_SECONDS = 3
SACCT_FORMAT = "NodeList,End,State"
SACCT_STATES = "COMPLETED,FAILED,OUT_OF_MEMORY,NODE_FAIL,TIMEOUT"
FAULT_STATES = frozenset(SACCT_STATES.split(",")) - {"COMPLETED"}
FAULT_TAU = 86400
HW_REASON_RE = re.compile(
    r"xid|ecc|nvlink|fell off|gpu.*(lost|missing|error)|hardware|\bhw\b|thermal|fan|psu|dimm|nhc|bad gpu",
    re.IGNORECASE,
)
REASON_SCAN_CHARS = 160
NODE_REASON_LABELS = {label.casefold(): label for label in ("KernelPanic", "Not responding", "Maintenance")}
EFFICIENCY_INTERVAL = 300
EFFICIENCY_TIMEOUT_SECONDS = 8
SSTAT_FORMAT = "JobID,AveCPU,NTasks,MaxRSS,MaxDiskWrite,AveDiskRead"
SSTAT_BATCH = 200
SSTAT_MAX_BATCHES = 3
EFFICIENCY_KEYS = ("rss_mb", "req_mem_mb", "cpu_efficiency", "disk_write_bps", "disk_read_bps", "restarts")
DISK_COUNTERS = (("disk_write_bps", "write_b"), ("disk_read_bps", "read_b"))
CPU_TIME_RE = re.compile(r"(?:(\d+)-)?(?:(\d+):)?(\d+):(\d+(?:\.\d+)?)")
SIZE_RE = re.compile(r"(\d+(?:\.\d+)?)([KMGTP]?)", re.IGNORECASE)
KEY_VALUE_RE = re.compile(r"(?:^|\s)([^\s=]+)=(\S*)")
SACCT_BACKFILL_TIMEOUT_SECONDS = 25
SACCT_BACKFILL_FORMAT = "NodeList,Start,End,AllocTRES"
FIXTURE_FILENAMES = ("sinfo.txt", "squeue.txt", "scontrol-res.txt")
NODE_DETAILS_FIXTURE = "scontrol-nodes.txt"
SACCT_FIXTURE = "sacct.txt"
SACCT_BACKFILL_FIXTURE = "sacct-9d.txt"
SSTAT_FIXTURE = "sstat.txt"
SCONTROL_JOBS_FIXTURE = "scontrol-jobs.txt"

HOUR = 3600
HISTORY_WINDOW = 9 * 24 * HOUR
DUTY_SHORT, DUTY_LONG, WEAR, THERMAL, QUEUE = "duty_30m", "duty_3d", "wear_24h", "thermal_30m", "queue_10m"
TREND_TAU = {DUTY_SHORT: 1800, DUTY_LONG: 259200, WEAR: 86400, THERMAL: 1800, QUEUE: 600}
TELEMETRY_SIGNALS = (WEAR, THERMAL)
NODE_SIGNALS = (DUTY_SHORT, DUTY_LONG, *TELEMETRY_SIGNALS)
DOWN_STATES = {"down", "drain", "drained", "draining", "fail", "failing", "not_responding", "not-responding"}
REASON_STAMP_RE = re.compile(r"\[[^\]\s]+@(\d{4}-\d{2}-\d{2}T[0-9:.+Z-]+)\]")
ALLOC_TRES_RE = re.compile(r"(?:^|,)\s*(gres/gpu|cpu)=([0-9]+)(?=,|$)")


class PublisherError(RuntimeError):
    """An error whose message is safe to show on the command line."""


def _gap_max(tau: float) -> float:
    return min(tau / 2, 2 * HOUR)


@dataclass
class Ema:
    """Exponentially weighted observed time and its weighted signal integral."""

    num: float = 0.0
    wt: float = 0.0

    def update(self, x: float | None, delta: float, tau: float) -> None:
        exponent = -delta / tau
        decay = math.exp(exponent)
        self.num *= decay
        self.wt *= decay
        if x is not None and delta <= _gap_max(tau):
            weight = -math.expm1(exponent)
            self.num += x * weight
            self.wt += weight

    def value(self) -> float | None:
        return self.num / self.wt if self.wt >= 0.25 else None

    def kernel_add(self, x: float, start: float, end: float, cutoff: float, tau: float) -> None:
        """Add an observed interval to an accumulator evaluated at cutoff."""
        end = min(end, cutoff)
        if start < end:
            weight = math.exp((end - cutoff) / tau) * -math.expm1((start - end) / tau)
            self.num += x * weight
            self.wt += weight


def is_null(value: Optional[str]) -> bool:
    return value is None or value.strip().lower() in NULL_VALUES


def normalize_state(value: str) -> str:
    """Normalize the state word while retaining compact and named flags."""
    text = value.strip().lower()
    word, sep, flags = text.partition("+")
    base = word.rstrip(STATE_SUFFIX_FLAGS)
    return STATE_MAP.get(base, "unknown") + word[len(base):] + sep + flags


def parse_duration(value: Optional[str]) -> Optional[int]:
    """Parse a Slurm duration into seconds.

    Accepts ``D-HH:MM:SS``, ``HH:MM:SS``, ``MM:SS`` and bare minutes, plus the
    ``UNLIMITED``/``INFINITE`` sentinels (which become ``None``).
    """
    if value is None:
        return None
    text = value.strip()
    if is_null(text) or text.upper() in {"UNLIMITED", "INFINITE"}:
        return None
    match = DURATION_RE.match(text)
    if match is None:
        return None
    days_text, first, second, third = match.groups()
    days = int(days_text) if days_text else 0
    if third is not None:
        hours, minutes, seconds = int(first), int(second or 0), int(third)
    elif second is not None:
        hours, minutes, seconds = 0, int(first), int(second)
    else:
        hours, minutes, seconds = 0, int(first), 0
    return days * 86400 + hours * 3600 + minutes * 60 + seconds


def _split_top_level(value: str, open_char: str, close_char: str, separator: str = ",") -> list[str]:
    """Split on ``separator`` only when outside ``open_char``/``close_char``."""
    pieces: list[str] = []
    depth = 0
    start = 0
    for index, character in enumerate(value):
        if character == open_char:
            depth += 1
        elif character == close_char and depth:
            depth -= 1
        elif character == separator and depth == 0:
            pieces.append(value[start:index])
            start = index + 1
    pieces.append(value[start:])
    return pieces


def _gpu_type_key(gpu_type: str | None) -> str | None:
    return gpu_type.casefold() if gpu_type is not None else None


def parse_gres(value: Optional[str]) -> _GpuCounts:
    """Group GPU GRES by case-insensitive type, keeping the configured spelling."""
    counts: _GpuCounts = {}
    if is_null(value):
        return counts

    aggregate = 0
    for item in _split_top_level(value or "", "(", ")"):
        base = item.strip().split("(", 1)[0].strip()
        if base.lower().startswith("gres/"):
            base = base[len("gres/"):]
        fields = base.replace("=", ":").split(":")
        if fields[0].lower() != "gpu" or not 2 <= len(fields) <= 3 or not fields[-1].isdigit():
            continue
        gpu_type = (fields[1].strip() or None) if len(fields) == 3 else None
        if gpu_type is None and "=" in base:
            aggregate = max(aggregate, int(fields[-1]))
            continue
        key = _gpu_type_key(gpu_type)
        spelling, count = counts.get(key, (gpu_type, 0))
        counts[key] = spelling, count + int(fields[-1])
    # ReqTRES can include both the total and the model-specific GPU counts.
    if aggregate:
        untyped = aggregate - sum(count for key, (_, count) in counts.items() if key is not None)
        if untyped > 0:
            counts[None] = (None, counts.get(None, (None, 0))[1] + untyped)
    return counts


def _gpu_type_order(key: str | None) -> tuple[int, str]:
    if key in FULL_GPU_TYPES:
        return 0, key
    if key is None:
        return 2, ""
    return (3 if MIG_PROFILE_RE.fullmatch(key) else 1), key


def _apply_gpu_usage(node: dict, used: _GpuCounts) -> None:
    gpus = node["gpus"]
    if not gpus:
        return
    keys = {_gpu_type_key(gpu["type"]) for gpu in gpus}
    unmapped_type = any(key is not None and key not in keys and count > 0 for key, (_, count) in used.items())
    untyped = used.get(None, (None, 0))[1] if None not in keys else 0
    ambiguous = unmapped_type or (len(gpus) > 1 and untyped > 0)
    for gpu in gpus:
        count = used.get(_gpu_type_key(gpu["type"]), (None, 0))[1]
        gpu["used"] = None if ambiguous else min(count + untyped, gpu["total"])
    node["gpus_used"] = gpus[0]["used"]
    node["gpu_usage_source"] = "slurm_gres_used"


def parse_cpu_counts(value: str) -> tuple[int | None, int | None, int | None]:
    """``%C`` is ``alloc/idle/other/total``."""
    fields = value.strip().split("/")
    if len(fields) == 4 and all(field.isascii() and field.isdecimal() for field in fields):
        return int(fields[0]), int(fields[1]), int(fields[3])
    return None, None, None


def parse_memory_mb(value: Optional[str]) -> int | None:
    if is_null(value):
        return None
    match = re.match(r"\s*(\d+(?:\.\d+)?)", value or "")
    return int(float(match.group(1))) if match else None


def _known_max(first: int | None, second: int | None) -> int | None:
    if first is None:
        return second
    if second is None:
        return first
    return max(first, second)


def parse_partitions(value: Optional[str]) -> list[str]:
    if is_null(value):
        return []
    return [part.strip().rstrip("*") for part in (value or "").split(",") if part.strip().rstrip("*")]


def _split_nodelist(value: str) -> list[str]:
    return _split_top_level(value, "[", "]")


def expand_nodelist(value: Optional[str]) -> list[str]:
    """Expand a Slurm nodelist, including compressed forms like ``n[1-2,5]``."""
    if is_null(value):
        return []
    text = (value or "").strip()
    pieces = _split_nodelist(text)
    if len(pieces) > 1:
        expanded: list[str] = []
        for piece in pieces:
            expanded.extend(expand_nodelist(piece))
        return expanded

    left = text.find("[")
    if left < 0:
        return [text]
    right = text.find("]", left)
    if right < 0:
        return [text]

    prefix, body, suffix = text[:left], text[left + 1:right], text[right + 1:]
    remainders = [suffix] if suffix == "" else expand_nodelist(suffix)
    results: list[str] = []
    for selection in body.split(","):
        first, dash, last = selection.partition("-")
        if dash and first.isdigit() and last.isdigit():
            width = len(first)
            for number in range(int(first), int(last) + 1):
                for remainder in remainders:
                    results.append(f"{prefix}{number:0{width}d}{remainder}")
        else:
            for remainder in remainders:
                results.append(f"{prefix}{selection}{remainder}")
    return results


def _slurm_datetime(value: Optional[str]) -> Optional[dt.datetime]:
    if is_null(value):
        return None
    try:
        parsed = dt.datetime.fromisoformat((value or "").strip().replace("Z", "+00:00"))
        return parsed if parsed.tzinfo is not None else parsed.astimezone()
    except (ValueError, OverflowError):
        return None


def to_iso8601(value: Optional[str]) -> Optional[str]:
    """Convert a Slurm timestamp to ISO8601; naive timestamps get local tz."""
    parsed = _slurm_datetime(value)
    return parsed.isoformat(timespec="seconds") if parsed is not None else None


def _node_reason_label(reason: str) -> str | None:
    if is_null(reason):
        return None
    if label := NODE_REASON_LABELS.get(reason.strip().casefold()):
        return label
    return "Hardware fault" if HW_REASON_RE.search(reason[:REASON_SCAN_CHARS]) else "Other"


def parse_sinfo(raw: str, *, reason_stamps: dict[str, dt.datetime] | None = None) -> list[dict]:
    """Parse ``sinfo -N -h`` lines into node records.

    Two shapes are accepted: the plain ``%N|%t|%G|%C|%m|%E|%P`` capture, and an
    extended capture with an explicit GresUsed column inserted after ``%G``.

    Explicit GresUsed reports allocation, not device utilization or job binding.
    """
    nodes: dict[str, dict] = {}
    configured_by_node: dict[str, _GpuCounts] = {}
    used_by_node: dict[str, _GpuCounts] = {}
    unknown_values = NULL_VALUES - EMPTY_GRES
    for line in raw.splitlines():
        if not line.strip():
            continue
        fields = line.split("|")
        if len(fields) == 7:
            name, state, gres, cpu, memory, reason, partitions = fields
            gres_used = None
        elif len(fields) >= 8:
            name, state, gres, gres_used, cpu, memory = fields[:6]
            reason, partitions = "|".join(fields[6:-1]), fields[-1]
        else:
            continue

        name = name.strip()
        if not name:
            continue

        for by_node, value in ((configured_by_node, gres), (used_by_node, gres_used)):
            if value is None or value.strip().lower() in unknown_values:
                continue
            counts = parse_gres(value)
            merged = by_node.get(name)
            if merged is None:
                by_node[name] = counts
                continue
            for key, (spelling, count) in counts.items():
                existing_spelling, existing_count = merged.get(key, (spelling, 0))
                # A node listed in multiple partitions repeats the same inventory.
                merged[key] = existing_spelling, max(existing_count, count)
        cpus_alloc, cpus_idle, cpus_total = parse_cpu_counts(cpu)
        if reason_stamps is not None and (stamp := parse_reason_stamp(reason)):
            reason_stamps.setdefault(name, stamp)
        record = {
            "name": name,
            "state": normalize_state(state),
            "partitions": parse_partitions(partitions),
            "gpu_type": None,
            "gpus_total": None,
            "gpus_used": None,
            "cpus_total": cpus_total,
            "cpus_alloc": cpus_alloc,
            "cpus_idle": cpus_idle,
            "mem_total_mb": parse_memory_mb(memory),
            "mem_alloc_mb": None,
            "reason": _node_reason_label(reason),
        }

        existing = nodes.get(name)
        if existing is None:
            nodes[name] = record
            continue
        existing["partitions"] = list(dict.fromkeys(existing["partitions"] + record["partitions"]))
        for field in ("cpus_total", "cpus_alloc", "cpus_idle", "mem_total_mb"):
            existing[field] = _known_max(existing[field], record[field])
        if existing["reason"] is None:
            existing["reason"] = record["reason"]

    for name, node in nodes.items():
        configured = configured_by_node.get(name)
        if configured is None:
            node["gpus"] = []
            continue
        node["gpus_total"] = 0
        gpus = [
            {"type": configured[key][0], "total": configured[key][1], "used": None}
            for key in sorted(configured, key=_gpu_type_order)
            if configured[key][1] > 0
        ]
        node["gpus"] = gpus
        if gpus:
            node["gpu_type"] = gpus[0]["type"]
            node["gpus_total"] = gpus[0]["total"]
            if name in used_by_node:
                _apply_gpu_usage(node, used_by_node[name])

    return list(nodes.values())


def _normalize_job_state(value: str) -> Optional[str]:
    state = value.strip().upper()
    state = {
        "R": "RUNNING", "PD": "PENDING", "CF": "CONFIGURING", "CG": "COMPLETING",
        "S": "SUSPENDED", "ST": "STOPPED", "RS": "RESIZING",
    }.get(state, state)
    return state if re.fullmatch(r"[A-Z]+(?:_[A-Z]+)*", state) else None


def _clean_reason(value: Optional[str]) -> Optional[str]:
    if is_null(value):
        return None
    text = (value or "").strip()
    if text.startswith("(") and text.endswith(")"):
        text = text[1:-1].strip()
    return None if is_null(text) else text


def parse_squeue(raw: str) -> list[dict]:
    """Preserve scheduler states, placement, and typed requests without inferring bindings."""
    jobs: dict[str, dict] = {}
    for line in raw.splitlines():
        if not line.strip():
            continue
        fields = line.rstrip("\n").split("|")
        if len(fields) < 11:
            continue
        job_id, user, name, state, elapsed, limit, node_count, node_list, reason, start, partition = fields[:11]
        job_id = job_id.strip()
        normalized = _normalize_job_state(state)
        if not job_id or normalized is None:
            continue

        gres = fields[11].strip() if len(fields) >= 12 else ""
        counts = parse_gres(gres)
        gres_known = bool(counts) or not is_null(gres) or gres.lower() in EMPTY_GRES

        job = {
            "id": job_id,
            "user": user.strip(),
            "name": name.strip(),
            "state": normalized,
            "partition": ",".join(parse_partitions(partition)) or None,
            "nodes": [] if normalized == "PENDING" else list(dict.fromkeys(expand_nodelist(node_list))),
            "gres": gres if gres_known else None,
            "gpus": sum(count for _, count in counts.values()) if gres_known else None,
            "elapsed_s": parse_duration(elapsed),
            "time_limit_s": parse_duration(limit),
            "reason": None if normalized == "RUNNING" else _clean_reason(reason),
        }
        if normalized == "PENDING":
            job["start_estimate"] = to_iso8601(start)
            text = node_count.strip()
            if text.isdecimal() and int(text) > 0:
                job["requested_nodes"] = int(text)
            for key, value in zip(("req_nodes", "sched_nodes"), fields[15:17]):
                if nodes := expand_nodelist(value):
                    job[key] = list(dict.fromkeys(nodes))
        else:
            job["start_time"] = to_iso8601(start)
        if len(fields) > 17 and (submitted := to_iso8601(fields[17])) is not None:
            job["submit_time"] = submitted
        for key, value in zip(("dependency", "reservation"), fields[12:14]):
            if not is_null(value):
                job[key] = value.strip()
        if len(fields) > 14 and fields[14].strip().isdecimal():
            job["cpus"] = int(fields[14])

        if job_id in jobs:
            existing = jobs[job_id]
            existing["partition"] = ",".join(dict.fromkeys(
                parse_partitions(existing["partition"]) + parse_partitions(job["partition"])
            )) or None
            existing["nodes"] = list(dict.fromkeys(existing["nodes"] + job["nodes"]))
            for key in ("req_nodes", "sched_nodes", "requested_nodes", "submit_time", "start_estimate"):
                if existing.get(key) is None and job.get(key) is not None:
                    existing[key] = job[key]
        else:
            jobs[job_id] = job
    return list(jobs.values())


def parse_node_details(raw: str) -> dict[str, dict]:
    """Read host gauges and scheduler facts from the existing `scontrol` census."""
    memory_fields = {"AllocMem": "mem_alloc_mb", "FreeMem": "mem_free_mb", "RealMemory": "real_memory_mb"}
    details: dict[str, dict] = {}
    for line in raw.splitlines():
        fields = iter(line.split())
        name_key, _, name = next(fields, "").partition("=")
        if name_key != "NodeName" or not name:
            continue
        row: dict = {}
        for field in fields:
            key, _, value = field.partition("=")
            if key == "Reason":
                break  # A free-text reason can itself contain words with '='.
            if key == "CPULoad" and re.fullmatch(r"[0-9]+(?:\.[0-9]+)?", value):
                load = float(value)
                if math.isfinite(load):
                    row["cpu_load"] = load
            elif key in memory_fields and value.isascii() and value.isdecimal():
                amount = int(value)
                if key != "RealMemory" or amount > 0:
                    row[memory_fields[key]] = amount
            elif key == "BootTime":
                if boot := to_iso8601(value):
                    row["boot_time"] = boot
            elif key == "LastBusyTime":
                row["last_busy_at"] = to_iso8601(value)
        details[name] = row
    return details


def parse_sacct(raw: str, idle_nodes: set[str], cutoff: dt.datetime) -> dict[str, str]:
    """Return the latest completed allocation end on each currently idle node."""
    last_ends: dict[str, dt.datetime] = {}
    for line in raw.splitlines():
        fields = line.strip().removesuffix("|").split("|")
        if len(fields) != 3 or fields[2].strip().upper() != "COMPLETED":
            continue
        end = _slurm_datetime(fields[1])
        if end is None or end > cutoff:
            continue
        for name in expand_nodelist(fields[0]):
            if name in idle_nodes and (name not in last_ends or end > last_ends[name]):
                last_ends[name] = end
    return {name: end.isoformat(timespec="seconds") for name, end in last_ends.items()}


def parse_sacct_faults(raw: str, cutoff: dt.datetime) -> dict[str, dict]:
    """Sum recency-weighted failure endings from the two-day accounting capture."""
    totals: dict[str, tuple[float, dt.datetime]] = {}
    for line in raw.splitlines():
        fields = line.strip().removesuffix("|").split("|")
        if len(fields) != 3 or fields[2].strip().upper() not in FAULT_STATES:
            continue
        end = _slurm_datetime(fields[1])
        if end is None or end > cutoff:
            continue
        weight = math.exp(-(cutoff - end).total_seconds() / FAULT_TAU)
        for name in dict.fromkeys(expand_nodelist(fields[0])):
            total, last = totals.get(name, (0.0, end))
            totals[name] = (total + weight, max(last, end))
    return {
        name: {"faults_2d": total, "fault_last_at": last.isoformat(timespec="seconds")}
        for name, (total, last) in totals.items()
    }


def _cpu_seconds(value: str) -> float | None:
    match = CPU_TIME_RE.fullmatch(value.strip())
    if match is None:
        return None
    days, hours, minutes, seconds = match.groups()
    return int(days or 0) * 86400 + int(hours or 0) * 3600 + int(minutes) * 60 + float(seconds)


def _size(value: str, unit: float, scale: dict[str, float]) -> float | None:
    """Slurm sizes with an optional K/M/G/T/P suffix; a bare number is in ``unit``."""
    match = SIZE_RE.fullmatch(value.strip())
    if match is None:
        return None
    return _number(float(match[1]) * (scale[match[2].upper()] if match[2] else unit))


_BYTES = {suffix: 1024.0 ** power for power, suffix in enumerate("KMGTP", start=1)}
_MEGABYTES = {suffix: 1024.0 ** power for power, suffix in enumerate("KMGTP", start=-1)}


def parse_sstat(raw: str) -> dict[str, dict[str, float]]:
    """Fold ``sstat -a -P`` step rows into per-job peak RSS bytes and task-summed counters."""
    usage: dict[str, dict[str, float]] = {}
    for line in raw.splitlines():
        fields = line.strip().split("|")
        if len(fields) < 6:
            continue
        job_id, dot, step = fields[0].strip().partition(".")
        if not (job_id and dot and step):
            continue
        entry = usage.setdefault(job_id, {})
        if (rss := _size(fields[3], 1.0, _BYTES)) is not None:
            entry["rss_b"] = max(entry.get("rss_b", 0.0), rss)
        tasks_text = fields[2].strip()
        if not tasks_text.isdecimal() or not (tasks := int(tasks_text)):
            continue
        # Max/Ave are per task, so task-scaled disk sums are an upper bound.
        for key, value in (
            ("cpu_s", _cpu_seconds(fields[1])),
            ("write_b", _size(fields[4], 1.0, _BYTES)),
            ("read_b", _size(fields[5], 1.0, _BYTES)),
        ):
            if value is not None:
                entry[key] = entry.get(key, 0.0) + value * tasks
    return usage


def parse_scontrol_jobs(raw: str) -> dict[str, dict]:
    """Read only restart counts and memory requests from ``scontrol --oneliner show job``."""
    requests: dict[str, dict] = {}
    for line in raw.splitlines():
        if not line.startswith("JobId="):
            continue
        fields: dict[str, str] = {}
        for match in KEY_VALUE_RE.finditer(line):
            if match[1] == "Command":  # The rest includes paths and may contain field-like text.
                break
            fields.setdefault(match[1], match[2])
        if not (job_id := fields.get("JobId", "")):
            continue
        row: dict = {}
        if (restarts := fields.get("Restarts", "")).isdecimal():
            row["restarts"] = int(restarts)
        for memory_key, count_key in (("MinMemoryNode", "NumNodes"), ("MinMemoryCPU", "NumCPUs")):
            per = _size(fields.get(memory_key, ""), 1.0, _MEGABYTES)
            count = fields.get(count_key, "")
            if per and count.isdecimal() and int(count) > 0:
                row["req_mem_mb"] = per * int(count)
                break
        requests[job_id] = row
        array_job, array_task = fields.get("ArrayJobId", ""), fields.get("ArrayTaskId", "")
        if array_job.isdecimal() and array_task.isdecimal():
            requests[f"{array_job}_{array_task}"] = row
    return requests


def parse_backfill(
    raw: str, cutoff: dt.datetime, *, cpu_nodes: set[str] | None = None,
) -> dict[str, list[tuple[float, float, float]]]:
    """Map hosts to clipped epoch-second intervals and uniform per-host allocations."""
    end_of_window = cutoff.timestamp()
    start_of_window = end_of_window - HISTORY_WINDOW
    allocations: dict[str, list[tuple[float, float, float]]] = {}
    for line in raw.splitlines():
        fields = line.strip().removesuffix("|").split("|")
        if len(fields) != 4:
            continue
        hosts, start_raw, end_raw, tres_raw = fields
        start = _slurm_datetime(start_raw)
        end = cutoff if end_raw.strip().lower() == "unknown" else _slurm_datetime(end_raw)
        if start is None or end is None:
            continue
        a = max(start.timestamp(), start_of_window)
        b = min(end.timestamp(), end_of_window)
        if a >= b or not (names := list(dict.fromkeys(expand_nodelist(hosts)))):
            continue
        counts = dict(ALLOC_TRES_RE.findall(tres_raw))
        gpu = int(counts.get("gres/gpu", "0")) / len(names)
        cpu = int(counts.get("cpu", "0")) / len(names) if cpu_nodes else 0.0
        for name in names:
            count = cpu if cpu_nodes and name in cpu_nodes else gpu
            allocations.setdefault(name, []).append((a, b, count))
    return allocations


def parse_reason_stamp(reason: str | None) -> dt.datetime | None:
    match = REASON_STAMP_RE.search(reason or "")
    return _slurm_datetime(match[1]) if match else None


def _node_reason_evidence(raw: str) -> tuple[dict[str, dt.datetime], dict[str, float]]:
    stamps, faults = {}, {}
    for line in raw.splitlines():
        node, _, _ = line.lstrip().partition(" ")
        if not node.startswith("NodeName=") or not (name := node.removeprefix("NodeName=")):
            continue
        reason = line.partition(" Reason=")[2]
        if stamp := parse_reason_stamp(reason):
            stamps[name] = stamp
        faults[name] = float(bool(HW_REASON_RE.search(reason[:REASON_SCAN_CHARS])))
    return stamps, faults


def parse_reservations(raw: str) -> list[dict]:
    """Parse ``scontrol show res`` records (blank-line separated Key=Value)."""
    records: list[dict[str, str]] = []
    current: dict[str, str] = {}
    for line in raw.splitlines():
        for match in re.finditer(r"(?:^|\s)([A-Za-z][A-Za-z0-9_]*)=(\S*)", line):
            key, value = match.group(1), match.group(2)
            if key == "Comment":
                break  # Slurm prints free text last; it can contain field-like strings.
            if key == "ReservationName" and current:
                records.append(current)
                current = {}
            current[key] = value
    if current:
        records.append(current)

    reservations: list[dict] = []
    for record in records:
        name = record.get("ReservationName", "").strip()
        start = _slurm_datetime(record.get("StartTime"))
        end = _slurm_datetime(record.get("EndTime"))
        if is_null(name) or start is None or end is None or end <= start:
            continue
        users_value = record.get("Users", "")
        if is_null(users_value) or users_value.upper() == "ALL":
            users: list[str] = []
        else:
            users = [user for user in users_value.split(",") if user]
        reservations.append({
            "name": name,
            "nodes": expand_nodelist(record.get("Nodes")),
            "start": start.isoformat(timespec="seconds"),
            "end": end.isoformat(timespec="seconds"),
            "users": users,
        })
    return reservations


def _protected_users() -> set[str]:
    users: set[str] = set()
    try:
        users.add(getpass.getuser())
    except (OSError, KeyError):
        pass
    for variable in ("USER", "LOGNAME"):
        if os.environ.get(variable):
            users.add(os.environ[variable])
    return users


def anonymized_user(user: str, protected: Iterable[str]) -> str:
    if user in protected:
        return user
    return "user-" + hashlib.sha256(user.encode("utf-8")).hexdigest()[:8]


def anonymize_status_users(status: dict) -> None:
    protected = _protected_users()
    for job in status["jobs"]:
        job["user"] = anonymized_user(job["user"], protected)
    for reservation in status["reservations"]:
        reservation["users"] = [anonymized_user(user, protected) for user in reservation["users"]]


def _topology_fingerprint(nodes: list[dict]) -> str:
    topology = [
        (
            node["name"],
            sorted(set(node["partitions"])),
            [(_gpu_type_key(gpu["type"]), gpu["total"]) for gpu in node["gpus"]],
        )
        for node in sorted(nodes, key=lambda node: node["name"])
    ]
    canonical = json.dumps(topology, separators=(",", ":"))
    return hashlib.sha256(canonical.encode("utf-8")).hexdigest()


def _hardware_catalog() -> dict:
    """Use the installed harness or a sidecar on standalone publisher hosts."""
    sidecar = Path(__file__).with_name("hardware-catalog.json")
    try:
        source = sidecar if sidecar.is_file() else importlib.resources.files(
            "ml_experiment_harness.providers.colby"
        ).joinpath(sidecar.name)
        catalog = json.loads(source.read_text(encoding="utf-8"))
    except (ImportError, OSError, ValueError):
        return {}
    if not isinstance(catalog, dict) or catalog.get("schema") != "mleh-colby-hardware-catalog/v1":
        return {}
    nodes = catalog.get("nodes")
    return nodes if isinstance(nodes, dict) else {}


def _attach_cpu_hardware(nodes: list[dict], catalog: dict) -> None:
    fields = ("vendor", "model", "class_label", "microarchitecture")
    for node in nodes:
        if node.get("gpus_total") != 0:
            continue
        record = catalog.get(node["name"].partition(".")[0])
        if not isinstance(record, dict) or record.get("status") != "probed":
            continue
        cores, memory = node.get("cpus_total"), node.get("mem_total_mb")
        if not cores or not memory or (cores, memory) != (record.get("slurm_cpus"), record.get("slurm_memory_mib")):
            continue
        isa, physical = record.get("isa"), record.get("physical_cores")
        if (not all(isinstance(record.get(k), str) and record[k] for k in fields)
                or type(physical) is not int or physical < 1
                or not isinstance(isa, list) or not all(isinstance(flag, str) for flag in isa)):
            continue
        node["cpu_hardware"] = {key: record[key] for key in (*fields, "physical_cores", "isa")}


def build_status(
    sinfo_raw: str,
    squeue_raw: str,
    reservations_raw: str | None,
    *,
    node_details_raw: str | None = None,
    sacct_raw: str | None = None,
    cluster: str = "Colby HPC",
    partitions: str | None = None,
    anonymize_users: bool = False,
    now: Optional[dt.datetime] = None,
    observed_at: dict[str, str] | None = None,
    state: dict | None = None,
    backfill_raw: str | None = None,
    telemetry: object = None,
    efficiency: tuple[str | None, str | None] | None = None,
    reason_stamps: dict[str, dt.datetime] | None = None,
) -> dict:
    if state is not None and reason_stamps is None:
        reason_stamps = {}
    nodes = parse_sinfo(sinfo_raw, reason_stamps=reason_stamps)
    jobs = parse_squeue(squeue_raw)
    if node_details_raw is not None:
        details = parse_node_details(node_details_raw)
        for node in nodes:
            node.update(details.get(node["name"], {}))
    _attach_cpu_hardware(nodes, _hardware_catalog())
    timestamp = _timestamp(now)
    if sacct_raw and (idle_nodes := {node["name"] for node in nodes if node["state"] == "idle"}):
        cutoff = _census_cutoff(dt.datetime.fromisoformat(timestamp), observed_at or {})
        last_ends = parse_sacct(sacct_raw, idle_nodes, cutoff)
        for node in nodes:
            if node["name"] in last_ends:
                node["last_job_end"] = last_ends[node["name"]]
    coverage = {}
    for section, raw in (
        ("nodes", sinfo_raw), ("jobs", squeue_raw), ("reservations", reservations_raw),
        ("node_details", node_details_raw),
    ):
        if raw is None:
            coverage[section] = {"status": "unavailable", "observed_at": None}
            continue
        partial = (
            (section in ("nodes", "jobs") and partitions is not None)
            or (section == "nodes" and any(node["gpus_total"] is None for node in nodes))
            or (section == "node_details" and any(node["mem_alloc_mb"] is None for node in nodes))
        )
        coverage[section] = {
            "status": "partial" if partial else "complete",
            "observed_at": observed_at.get(section, timestamp) if observed_at is not None else timestamp,
        }
        if section in ("nodes", "jobs") and partitions is not None:
            coverage[section]["partitions"] = parse_partitions(partitions)
    status = {
        "schema": SCHEMA,
        "cluster": cluster,
        "generated_at": timestamp,
        "coverage": coverage,
        "topology_fingerprint": _topology_fingerprint(nodes),
        "nodes": nodes,
        "jobs": jobs,
        "reservations": parse_reservations(reservations_raw or ""),
    }
    if state is not None:
        apply_trends(status, state, now or dt.datetime.fromisoformat(timestamp), telemetry,
                     backfill_raw=backfill_raw, node_details_raw=node_details_raw, sacct_raw=sacct_raw,
                     efficiency=efficiency, reason_stamps=reason_stamps)
    elif efficiency is not None:
        _apply_efficiency(jobs, {}, efficiency, dt.datetime.fromisoformat(timestamp))
    if anonymize_users:
        anonymize_status_users(status)
    return status


def _census_cutoff(now: dt.datetime, observed_at: dict[str, str]) -> dt.datetime:
    """Accounting is queried after the census; none of it may run past that census."""
    for section in ("nodes", "jobs"):
        if stamp := _slurm_datetime(observed_at.get(section)):
            now = min(now, stamp)
    return now


def _unit(x: float) -> float:
    return min(1.0, max(0.0, x))


def _allocation(node: dict) -> tuple[int | None, int | None]:
    if node["gpus_total"] == 0:
        return node["cpus_alloc"], node["cpus_total"]
    return node["gpus_used"], node["gpus_total"]


def _pending_pressure(nodes: list[dict], jobs: list[dict]) -> float | None:
    total = 0
    for node in nodes:
        if node["gpus_total"] is None:
            return None
        total += node["gpus_total"]
    pending = 0
    for job in jobs:
        if job["state"] == "PENDING":
            if job["gpus"] is None:
                return None
            pending += job["gpus"] * job.get("requested_nodes", 1)  # %b is per node.
    return min(2, pending / max(1, total))


def _history_ema(
    intervals: Iterable[tuple[float, float, float]], capacity: int, cutoff: float,
) -> Ema:
    # Sweep coincident job endpoints together: the signal is total active allocation,
    # capped at capacity, and accounting observes idle time just as it does busy time.
    events: dict[float, float] = {}
    for start, end, count in intervals:
        if count:
            events[start] = events.get(start, 0.0) + count
            events[end] = events.get(end, 0.0) - count
    ema = Ema()
    start = cutoff - HISTORY_WINDOW
    allocated = 0.0
    tau = TREND_TAU[DUTY_LONG]
    for end in sorted(events):
        ema.kernel_add(_unit(allocated / capacity), start, end, cutoff, tau)
        allocated += events[end]
        start = end
    ema.kernel_add(0.0, start, cutoff, cutoff, tau)
    return ema


def _number(raw: object) -> float | None:
    if type(raw) not in (int, float):
        return None
    try:
        x = float(raw)
    except OverflowError:
        return None
    return x if math.isfinite(x) else None


def _date(raw: object) -> dt.datetime | None:
    return _slurm_datetime(raw) if isinstance(raw, str) else None


def _telemetry_samples(raw: object, cutoff: dt.datetime) -> list[tuple[dt.datetime, dict]]:
    if not isinstance(raw, dict):
        return []
    if isinstance(ledger := raw.get("telemetry"), dict):
        poll = ledger.get("last_poll")
        result = poll.get("result") if isinstance(poll, dict) else None
        samples = result.get("samples") if isinstance(result, dict) else None
    elif isinstance(raw.get("samples"), list):
        samples = raw["samples"]
    else:
        samples = [raw] if isinstance(raw.get("nodes"), list) else []
    rows = {}
    for sample in samples if isinstance(samples, list) else ():
        if not isinstance(sample, dict):
            continue
        if (stamp := _date(sample.get("timestamp"))) is not None and stamp <= cutoff:
            rows[stamp] = sample
    return sorted(rows.items())


_BOARD_WATTS = {"h200": 600, "rtxpro6000": 600, "a100": 400, "l40s": 350, "l4": 72}
_BOARD_MODEL = re.compile(r"\b(h200|a100|l40s|l4|rtx[\s_-]*pro[\s_-]*6000)\b", re.IGNORECASE)


def _board_watts(model: str | None) -> int | None:
    return _BOARD_WATTS.get(re.sub(r"[^a-z0-9]", "", (model or "").casefold()))


def _telemetry_devices(sample: dict, gpu_nodes: Collection[str]) -> Iterable[tuple[str, dict]]:
    seen: dict[str, set[int]] = {}
    rows = sample.get("nodes")
    for row in rows if isinstance(rows, list) else ():
        if not isinstance(row, dict) or not isinstance(row.get("node"), str):
            continue
        name = row["node"].strip()
        gpus = row.get("gpus")
        if name not in gpu_nodes or not isinstance(gpus, list):
            continue
        for device in gpus:
            if not isinstance(device, dict):
                continue
            index = _number(device.get("index"))
            if index is not None and index >= 0 and index.is_integer():
                indices = seen.setdefault(name, set())
                if int(index) in indices:
                    continue
                indices.add(int(index))
            yield name, device


def _last_active_at(
    samples: list[tuple[dt.datetime, dict]], board: dict[str, int | None],
) -> dict[str, str]:
    last_active = {}
    for stamp, sample in reversed(samples):
        for name, device in _telemetry_devices(sample, board):
            if name in last_active:
                continue
            raw_util = device.get("utilization_percent")
            util = _number(raw_util)
            if raw_util is None and (watts := _number(device.get("power_draw_watts"))) is not None:
                model = device.get("name")
                match = _BOARD_MODEL.search(model) if isinstance(model, str) else None
                rating = _board_watts(match[0]) if match else board[name]
                if rating is not None and watts >= 0.25 * rating:
                    last_active[name] = stamp.isoformat()
            elif util is not None and 5 <= util <= 100:
                last_active[name] = stamp.isoformat()
        if len(last_active) == len(board):
            break
    return last_active


def _telemetry_metrics(
    sample: dict, gpu_nodes: dict[str, int], board: dict[str, int | None],
) -> tuple[dict[str, dict[str, float]], bool]:
    devices: dict[str, list[tuple[float | None, float | None, float | None]]] = {}
    for name, device in _telemetry_devices(sample, gpu_nodes):
        util = _number(device.get("utilization_percent"))
        temp = _number(device.get("temperature_celsius"))
        watts = _number(device.get("power_draw_watts"))
        devices.setdefault(name, []).append((
            util if util is not None and 0 <= util <= 100 else None,
            temp if temp is not None and temp > -273.15 else None,
            watts if watts is not None and watts >= 0 else None,
        ))
    metrics = {}
    complete = bool(gpu_nodes)
    for name, expected in gpu_nodes.items():
        readings = devices.get(name, ())
        utils = [u for u, _, _ in readings if u is not None]
        temps = [t for _, t, _ in readings if t is not None]
        power = [w for _, _, w in readings if w is not None]
        values = {}
        if utils:
            values[WEAR] = sum(utils) / (100 * len(utils))
        if temps:
            values[THERMAL] = _unit((max(temps) - 35) / 50)
        if power and (rating := board[name]):
            values[THERMAL] = max(values.get(THERMAL, 0), _unit(0.95 * max(power) / rating))
        if values:
            metrics[name] = values
        complete &= len(utils) == len(temps) == len(readings) and len(readings) >= expected
    return metrics, complete


def _ema_fields(raw: object, keys: tuple[str, ...], ceiling: float = 1) -> bool:
    return isinstance(raw, dict) and all(
        key in keys and isinstance(pair, list) and len(pair) == 2
        and (num := _number(pair[0])) is not None and (wt := _number(pair[1])) is not None
        and 0 <= wt <= 1.000000001 and 0 <= num <= ceiling * wt
        for key, pair in raw.items()
    )


def _held_fields(raw: object, keys: tuple[str, ...], ceiling: float = 1) -> bool:
    return isinstance(raw, dict) and all(
        key in keys and (x := _number(value)) is not None and 0 <= x <= ceiling
        for key, value in raw.items()
    )


def _node_holds(raw: object, keys: tuple[str, ...]) -> bool:
    return isinstance(raw, dict) and all(_held_fields(fields, keys) for fields in raw.values())


def _valid_state(state: object) -> bool:
    if not isinstance(state, dict) or type(state.get("v")) is not int or state["v"] != 1:
        return False
    t = _date(state.get("t"))
    nodes, down = state.get("nodes"), state.get("down")
    held, cache, history = (state.get(key, {}) for key in ("held", "telemetry", "history"))
    if (t is None or not isinstance(nodes, dict) or not isinstance(down, dict)
            or not all(isinstance(section, dict) for section in (held, cache, history))):
        return False
    held_nodes, cache_nodes = held.get("nodes", {}), cache.get("nodes", {})
    cache_at, history_at = _date(cache.get("at")), _date(history.get("observed_at"))
    return (
        all(_ema_fields(fields, NODE_SIGNALS) for fields in nodes.values())
        and _ema_fields(state.get("cluster"), (QUEUE,), 2)
        and all((stamp := _date(value)) is not None and stamp <= t for value in down.values())
        and _held_fields(held.get("cluster", {}), (QUEUE,), 2)
        and _node_holds(held_nodes, (DUTY_SHORT,))
        and (not cache or (cache_at is not None and cache_at <= t and _node_holds(cache_nodes, TELEMETRY_SIGNALS)))
        and (not history or (history.get("status") == "complete" and history_at is not None and history_at <= t)
             or (history.get("status") == "unavailable" and history.get("observed_at") is None))
    )


def _read_json(path: Path) -> object:
    try:
        return json.loads(path.expanduser().read_text(encoding="utf-8"))
    except (OSError, ValueError, RecursionError):
        return None


def load_state(path: Path) -> dict:
    state = _read_json(path)
    return state if _valid_state(state) else {}


def save_state(path: Path, state: dict) -> None:
    atomic_write_json(path, state)


def _efficiency_due(state: dict, now: dt.datetime) -> bool:
    previous_at = _date(state.get("eff_t"))
    return previous_at is None or not 0 <= now.timestamp() - previous_at.timestamp() < EFFICIENCY_INTERVAL


def _io_rates(previous: object, current: list, elapsed_s: int | None) -> dict[str, float]:
    """Use consecutive counters, or use lifetime average on the first observation."""
    has_previous = isinstance(previous, list) and len(previous) == 3 and _number(previous[0]) is not None
    span = current[0] - previous[0] if has_previous else elapsed_s
    rates = {}
    if span and span > 0:
        for index, (rate, _) in enumerate(DISK_COUNTERS, start=1):
            old = _number(previous[index]) if has_previous else 0
            count = current[index]
            if count is not None and old is not None and count >= old:
                rates[rate] = (count - old) / span
    return rates


def _apply_efficiency(
    jobs: list[dict], previous: dict, polled: tuple[str | None, str | None] | None, now: dt.datetime,
) -> dict:
    """Attach ``efficiency`` to RUNNING jobs and return the sidecar entries that follow ``previous``.

    Between polls, or if neither query provides new data for a job, re-emit its
    previous observation without giving the cached block a fresh timestamp.
    """
    blocks = previous.get("efficiency") if isinstance(previous.get("efficiency"), dict) else {}
    counters = previous.get("io") if isinstance(previous.get("io"), dict) else {}
    usage = parse_sstat(polled[0] or "") if polled else {}
    requests = parse_scontrol_jobs(polled[1] or "") if polled else {}
    stamp = now.isoformat(timespec="seconds")
    next_blocks, next_counters = {}, {}
    for job in jobs:
        if job["state"] != "RUNNING":
            continue
        job_id = job["id"]
        used, requested = usage.get(job_id, {}), requests.get(job_id, {})
        block = dict(requested)
        if job_id in counters:
            next_counters[job_id] = counters[job_id]
        if used:
            elapsed, cpus = job.get("elapsed_s"), job.get("cpus")
            if "rss_b" in used:
                block["rss_mb"] = used["rss_b"] / 2 ** 20
            if "cpu_s" in used and elapsed and cpus:
                block["cpu_efficiency"] = used["cpu_s"] / (elapsed * cpus)
            samples = [used.get(key) for _, key in DISK_COUNTERS]
            if any(value is not None for value in samples):
                sample = [now.timestamp(), *samples]
                block.update(_io_rates(counters.get(job_id), sample, elapsed))
                next_counters[job_id] = sample
        if block:
            block["observed_at"] = stamp
        elif not used and (old := blocks.get(job_id)) and isinstance(old, dict):
            if observed_at := _date(old.get("observed_at")):
                block = {key: old[key] for key in EFFICIENCY_KEYS if _number(old.get(key)) is not None}
                if block:
                    block["observed_at"] = observed_at.isoformat(timespec="seconds")
        if block:
            job["efficiency"] = block
            next_blocks[job_id] = block
    section: dict = {}
    if eff_t := (stamp if polled is not None else previous.get("eff_t")):
        section["eff_t"] = eff_t
    if next_blocks:
        section["efficiency"] = next_blocks
    if next_counters:
        section["io"] = next_counters
    return section


def _backfill_due(nodes: list[dict], state: dict, now: dt.datetime) -> bool:
    previous_at = _date(state.get("t"))
    if previous_at is None or not 0 <= now.timestamp() - previous_at.timestamp() <= 6 * HOUR:
        return True
    return any(
        _allocation(node)[1] and state["nodes"].get(node["name"], {}).get(DUTY_LONG, (0, 0))[1] < 0.5
        for node in nodes
    )


def _is_down(state: str) -> bool:
    return any("*" in part or part.strip(STATE_SUFFIX_FLAGS) in DOWN_STATES for part in state.split("+"))


def _apply_telemetry(
    raw: object, status: dict, old_cache: dict, accumulators: dict[str, dict[str, Ema]],
    previous_nodes: dict, previous_at: dt.datetime | None, now: dt.datetime,
) -> tuple[dict, dict[str, str]]:
    gpu_nodes = {node["name"]: node["gpus_total"] for node in status["nodes"] if node["gpus_total"]}
    board = {node["name"]: _board_watts(node["gpu_type"])
             for node in status["nodes"] if node["gpus_total"]}
    samples = _telemetry_samples(raw, now)
    sample_at = _date(old_cache.get("at"))
    held = {name: fields for name, fields in old_cache.get("nodes", {}).items() if name in gpu_nodes}
    newest_at = samples[-1][0] if samples else None
    coverage = "unavailable"
    cutoff = now.timestamp()
    # The prior estimate is already decayed to now. Late samples complete
    # intervals at their original times; nothing is held beyond the newest sample.
    for stamp, row in samples:
        is_new = sample_at is None or stamp > sample_at
        if not is_new and stamp != newest_at:
            continue
        metrics, complete = _telemetry_metrics(row, gpu_nodes, board)
        if stamp == newest_at and metrics:
            coverage = "complete" if complete else "partial"
        if not is_new:
            continue
        end = stamp.timestamp()
        if sample_at is not None:
            start = sample_at.timestamp()
            for name, values in metrics.items():
                if previous_at is not None and name not in previous_nodes:
                    continue
                for key, x in held.get(name, {}).items():
                    tau = TREND_TAU[key]
                    if key in values and end - start <= _gap_max(tau):
                        accumulators[name][key].kernel_add(x, start, end, cutoff, tau)
        sample_at = stamp
        # A host newly seen after an absence starts cold even if the cache still
        # carries readings predating its return to the published inventory.
        held = {
            name: values for name, values in metrics.items()
            if previous_at is None or name in previous_nodes or stamp > previous_at
        }
    status["coverage"]["telemetry"] = {
        "status": coverage, "observed_at": newest_at.isoformat() if newest_at is not None else None,
    }
    cache = {"at": sample_at.isoformat(), "nodes": held} if sample_at is not None else {}
    # Unlike EMA intervals, the seed needs readings already seen by the sidecar.
    # A device without a recognizable model may use the node's rating only
    # if the configured GPUs don't disagree on board power.
    fallback = {}
    for node in status["nodes"]:
        if node["name"] in board:
            ratings = {_board_watts(gpu["type"]) for gpu in node["gpus"]}
            fallback[node["name"]] = next(iter(ratings)) if len(ratings) == 1 else None
    return cache, _last_active_at(samples, fallback)


def apply_trends(
    status: dict, state: dict, now: dt.datetime, telemetry: object = None, *,
    backfill_raw: str | None = None, node_details_raw: str | None = None, sacct_raw: str | None = None,
    efficiency: tuple[str | None, str | None] | None = None,
    reason_stamps: dict[str, dt.datetime] | None = None,
) -> None:
    """Add slow signals to the census and replace the caller's sidecar with its successor.

    ``efficiency`` is the (sstat, scontrol show job) pair from a gated poll, or None
    between polls; either member may be None when its command was unavailable.
    """
    now = now.astimezone()
    previous_at = _date(state.get("t")) if _valid_state(state) else None
    if previous_at is None or previous_at > now:
        previous_at = None
        state.clear()
    delta = now.timestamp() - previous_at.timestamp() if previous_at is not None else 0.0
    nodes = status["nodes"]
    previous_nodes = state.get("nodes", {})
    previous_held = state.get("held", {})
    previous_down = state.get("down", {})
    census_at = _census_cutoff(now, {key: status["coverage"][key]["observed_at"] for key in ("nodes", "jobs")})
    history = state.get("history", {"status": "unavailable", "observed_at": None})
    if backfill_raw is not None:
        allocations = parse_backfill(
            backfill_raw, census_at, cpu_nodes={node["name"] for node in nodes if node["gpus_total"] == 0},
        )
        history = {"status": "complete", "observed_at": census_at.isoformat()}
    else:
        allocations = {}
        if _backfill_due(nodes, state, now):
            history = {"status": "unavailable", "observed_at": None}
    status["coverage"]["history"] = history

    accumulators, down, held = {}, {}, {}
    seeded_down, hw_faults = _node_reason_evidence(node_details_raw or "")
    for node in nodes:
        name = node["name"]
        used, capacity = _allocation(node)
        x = _unit(used / capacity) if used is not None and capacity else None
        old_x = previous_held.get("nodes", {}).get(name, {}).get(DUTY_SHORT) if x is not None else None
        if x is not None:
            held[name] = {DUTY_SHORT: x}
        emas = {}
        for key in NODE_SIGNALS:
            tau = TREND_TAU[key]
            if key == DUTY_LONG and backfill_raw is not None and capacity and (
                previous_at is None or name in previous_nodes
            ):
                ema = _history_ema(allocations.get(name, ()), capacity, census_at.timestamp())
                ema.update(None, now.timestamp() - census_at.timestamp(), tau)
            else:
                ema = Ema(*previous_nodes.get(name, {}).get(key, (0.0, 0.0)))
                ema.update(old_x if key in (DUTY_SHORT, DUTY_LONG) else None, delta, tau)
            emas[key] = ema
        accumulators[name] = emas
        if _is_down(node["state"]):
            seed = seeded_down.get(name) or (reason_stamps or {}).get(name)
            down[name] = previous_down.get(name) or min(seed or census_at, census_at).isoformat(timespec="seconds")

    telemetry_cache, last_active = _apply_telemetry(
        telemetry, status, state.get("telemetry", {}), accumulators, previous_nodes, previous_at, now,
    )
    faults = parse_sacct_faults(sacct_raw, census_at) if sacct_raw is not None else {}
    for node in nodes:
        name = node["name"]
        trend = {key: round(x, 3) for key, ema in accumulators[name].items() if (x := ema.value()) is not None}
        if name in down:
            trend["down_since"] = down[name]
        if name in last_active:
            trend["last_active_at"] = last_active[name]
        if sacct_raw is not None:
            trend["faults_2d"] = 0.0
            trend.update(faults.get(name, {}))
        if name in hw_faults:
            trend["hw_fault"] = hw_faults[name]
        if trend:
            node["trend"] = trend

    queue = _pending_pressure(nodes, status["jobs"])
    pressure = Ema(*state.get("cluster", {}).get(QUEUE, (0.0, 0.0)))
    old_queue = previous_held.get("cluster", {}).get(QUEUE) if queue is not None else None
    pressure.update(old_queue, delta, TREND_TAU[QUEUE])
    if (x := pressure.value()) is not None:
        status["cluster_trend"] = {QUEUE: round(x, 3)}
    efficiency_state = _apply_efficiency(status["jobs"], state, efficiency, now)
    state.clear()
    state.update({
        "v": 1, "t": now.isoformat(),
        "nodes": {name: {key: [ema.num, ema.wt] for key, ema in emas.items() if ema.wt}
                  for name, emas in accumulators.items()},
        "cluster": {QUEUE: [pressure.num, pressure.wt]} if pressure.wt else {},
        "down": down, "held": {"nodes": held, "cluster": {QUEUE: queue} if queue is not None else {}},
        "telemetry": telemetry_cache, "history": history,
        **efficiency_state,
    })


def _timestamp(now: dt.datetime | None = None) -> str:
    return (now or dt.datetime.now()).astimezone().isoformat(timespec="seconds")


def _run_slurm(command: list[str], *, required: bool = True, timeout: int = COMMAND_TIMEOUT_SECONDS) -> str | None:
    try:
        completed = subprocess.run(
            command, capture_output=True, text=True, check=False, timeout=timeout,
            env={**os.environ, "SLURM_TIME_FORMAT": "%Y-%m-%dT%H:%M:%S%z"},
        )
    except subprocess.TimeoutExpired as error:
        detail = f"timed out after {error.timeout:g}s"
    except OSError as error:
        detail = str(error)
    else:
        if completed.returncode == 0:
            return completed.stdout
        detail = completed.stderr.strip() or f"exit status {completed.returncode}"
    message = f"{' '.join(command)}: {detail}"
    if required:
        raise PublisherError(message)
    print(f"publish_status.py: warning: {message}", file=sys.stderr)
    return None


def collect_backfill() -> str | None:
    if shutil.which("sacct") is None:
        return None
    return _run_slurm(
        ["sacct", "--allusers", "--allocations", "-X", "--noheader", "--parsable2",
         "--starttime=now-9days", f"--format={SACCT_BACKFILL_FORMAT}"],
        required=False, timeout=SACCT_BACKFILL_TIMEOUT_SECONDS,
    )


def collect_live(partitions: str | None) -> tuple[str, str, str | None, str | None, str | None, dict[str, str]]:
    """Collect one CPU/GPU census plus optional reservations, details and accounting."""
    observed_at: dict[str, str] = {}

    def capture(section: str, command: list[str], *, required: bool = True) -> str | None:
        raw = _run_slurm(command, required=required)
        if raw is not None:
            observed_at[section] = _timestamp()
        return raw

    scope = ["-p", partitions] if partitions is not None else []
    sinfo = capture("nodes", ["sinfo", *scope, "--all", "-N", "-h", "--Format", SINFO_FORMAT])
    squeue = capture("jobs", ["squeue", *scope, "--all", "-h", "-o", SQUEUE_FORMAT])
    reservations = capture("reservations", ["scontrol", "show", "res"], required=False)
    node_details = capture("node_details", ["scontrol", "--oneliner", "show", "nodes"], required=False)
    sacct = _run_slurm(
        ["sacct", "--local", "--allusers", "--allocations", "--noheader", "--parsable2",
         "--starttime=now-2days", f"--state={SACCT_STATES}", f"--format={SACCT_FORMAT}"],
        required=False, timeout=SACCT_TIMEOUT_SECONDS,
    )
    return sinfo or "", squeue or "", reservations, node_details, sacct, observed_at


def collect_efficiency(job_ids: list[str]) -> tuple[str | None, str | None]:
    """Overlap the optional reads so three full batches share one timeout window."""
    commands = [
        ["sstat", "-a", "-n", "-P", f"--format={SSTAT_FORMAT}", "-j", ",".join(job_ids[i:i + SSTAT_BATCH])]
        for i in range(0, min(len(job_ids), SSTAT_BATCH * SSTAT_MAX_BATCHES), SSTAT_BATCH)
    ]
    with ThreadPoolExecutor(max_workers=len(commands) + 1) as pool:
        def submit(command: list[str]):
            return pool.submit(_run_slurm, command, required=False, timeout=EFFICIENCY_TIMEOUT_SECONDS)

        usage = [submit(command) for command in commands]
        requests = submit(["scontrol", "--oneliner", "show", "job"])
        return "\n".join(output for batch in usage if (output := batch.result()) is not None), requests.result()


def collect_fixtures(
    directory: Path,
) -> tuple[str, str, str, str | None, str | None, tuple[str | None, str | None]]:
    """Read captured output; node details, accounting and efficiency fixtures are optional."""
    def read(filename: str, *, optional: bool = False) -> str | None:
        path = directory / filename
        try:
            return path.read_text(encoding="utf-8")
        except FileNotFoundError as error:
            if optional:
                return None
            raise PublisherError(f"missing fixture file: {path}") from error
        except OSError as error:
            raise PublisherError(f"could not read fixture file {path}: {error}") from error

    nodes, jobs, reservations = (read(filename) or "" for filename in FIXTURE_FILENAMES)
    efficiency = (read(SSTAT_FIXTURE, optional=True), read(SCONTROL_JOBS_FIXTURE, optional=True))
    return (nodes, jobs, reservations, read(NODE_DETAILS_FIXTURE, optional=True),
            read(SACCT_FIXTURE, optional=True), efficiency)


def atomic_write_json(path: Path, payload: dict) -> None:
    """Write JSON next to the destination and atomically replace it."""
    path = path.expanduser()
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary_name: Optional[str] = None
    try:
        with tempfile.NamedTemporaryFile(
            mode="w",
            encoding="utf-8",
            dir=str(path.parent),
            prefix=f".{path.name}.",
            suffix=".tmp",
            delete=False,
        ) as temporary:
            temporary_name = temporary.name
            json.dump(payload, temporary, indent=2)
            temporary.write("\n")
            temporary.flush()
            os.fchmod(temporary.fileno(), 0o644)
            os.fsync(temporary.fileno())
        os.replace(temporary_name, path)
        temporary_name = None
    finally:
        if temporary_name is not None:
            try:
                os.unlink(temporary_name)
            except FileNotFoundError:
                pass


def _publish_pair(out: Path, status: dict, state_path: Path, state: dict) -> None:
    out, state_path = out.expanduser(), state_path.expanduser()
    if out.resolve() == state_path.resolve():
        raise PublisherError("--out and --state must name different files")
    for path in (out, state_path):
        path.parent.mkdir(parents=True, exist_ok=True)
    with (
        tempfile.TemporaryDirectory(dir=out.parent, prefix=f".{out.name}.") as status_dir,
        tempfile.TemporaryDirectory(dir=state_path.parent, prefix=f".{state_path.name}.") as state_dir,
    ):
        staged_status = Path(status_dir) / out.name
        staged_state = Path(state_dir) / state_path.name
        atomic_write_json(staged_status, status)
        save_state(staged_state, state)
        # Neither public path changes until both payloads have been written.
        # Keep the old sidecar inode until the status publication succeeds.
        backup = Path(state_dir) / f"{state_path.name}.previous"
        try:
            os.link(state_path, backup, follow_symlinks=False)
        except FileNotFoundError:
            had_state = False
        else:
            had_state = True
        os.replace(staged_state, state_path)
        try:
            os.replace(staged_status, out)
        except OSError:
            if had_state:
                os.replace(backup, state_path)
            else:
                state_path.unlink()
            raise


def parse_args(argv: Optional[list[str]] = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Publish Colby GPU Slurm status as JSON.")
    parser.add_argument("--out", type=Path, default=Path("status.json"), help="output JSON path (default: ./status.json)")
    parser.add_argument("--cluster", default="Colby HPC", help="cluster display name (default: Colby HPC)")
    parser.add_argument("--partition", help="restrict coverage to these comma-separated Slurm partitions (default: all)")
    parser.add_argument("--anonymize-users", action="store_true", help="hash users other than the invoking user")
    parser.add_argument("--telemetry", type=Path, help="optional login-node GPU telemetry cache JSON")
    parser.add_argument("--state", type=Path, help="trend sidecar path (default: <out>.ema.json)")
    parser.add_argument("--from-fixture-dir", type=Path, help="dev flag: read sinfo/squeue/scontrol captures from DIR")
    return parser.parse_args(argv)


def main(argv: Optional[list[str]] = None) -> int:
    args = parse_args(argv)
    try:
        observed_at = fixture_efficiency = None
        if args.from_fixture_dir is None:
            sinfo_raw, squeue_raw, reservations_raw, node_details_raw, sacct_raw, observed_at = collect_live(args.partition)
        else:
            (sinfo_raw, squeue_raw, reservations_raw, node_details_raw, sacct_raw,
             fixture_efficiency) = collect_fixtures(args.from_fixture_dir)
        reason_stamps: dict[str, dt.datetime] = {}
        stateless = args.from_fixture_dir is not None and args.state is None and args.telemetry is None
        status = build_status(
            sinfo_raw,
            squeue_raw,
            reservations_raw,
            node_details_raw=node_details_raw,
            sacct_raw=sacct_raw,
            cluster=args.cluster,
            partitions=args.partition,
            anonymize_users=args.anonymize_users,
            observed_at=observed_at,
            reason_stamps=reason_stamps if not stateless else None,
            efficiency=fixture_efficiency if stateless and any(fixture_efficiency) else None,
        )
        if stateless:
            atomic_write_json(args.out, status)
        else:
            state_path = args.state or Path(f"{args.out}.ema.json")
            state = load_state(state_path)
            now = dt.datetime.fromisoformat(status["generated_at"])
            efficiency = None
            if _efficiency_due(state, now):
                running = [job["id"] for job in status["jobs"] if job["state"] == "RUNNING"]
                if running:
                    efficiency = collect_efficiency(running) if args.from_fixture_dir is None else fixture_efficiency
            backfill_raw = None
            if _backfill_due(status["nodes"], state, now):
                if args.from_fixture_dir is None:
                    backfill_raw = collect_backfill()
                else:
                    try:
                        backfill_raw = (args.from_fixture_dir / SACCT_BACKFILL_FIXTURE).read_text(encoding="utf-8")
                    except (OSError, ValueError):
                        pass  # Optional accounting is unavailable for this fixture.
            telemetry = _read_json(args.telemetry) if args.telemetry is not None else None
            apply_trends(status, state, now, telemetry, backfill_raw=backfill_raw,
                         node_details_raw=node_details_raw, sacct_raw=sacct_raw, efficiency=efficiency,
                         reason_stamps=reason_stamps)
            _publish_pair(args.out, status, state_path, state)
    except (PublisherError, OSError, ValueError) as error:
        print(f"publish_status.py: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
