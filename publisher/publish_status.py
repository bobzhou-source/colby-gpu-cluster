#!/usr/bin/env python3
"""Publish a JSON snapshot of Colby GPU Slurm status.

The script collects a bounded set of Slurm reads and writes the
``colby-gpu-status/1`` document using only the Python standard library.
"""

from __future__ import annotations

import argparse
import datetime as dt
import getpass
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
from typing import Dict, Iterable, Optional, Tuple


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
FIXTURE_FILENAMES = ("sinfo.txt", "squeue.txt", "scontrol-res.txt")
NODE_DETAILS_FIXTURE = "scontrol-nodes.txt"
SACCT_FIXTURE = "sacct.txt"


class PublisherError(RuntimeError):
    """An error whose message is safe to show on the command line."""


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


def parse_sinfo(raw: str) -> list[dict]:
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
            "reason": None if is_null(reason) else reason.strip(),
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
    """Read optional allocation and idle-history fields in one `scontrol` census."""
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
            if key == "AllocMem" and value.isascii() and value.isdecimal():
                row["mem_alloc_mb"] = int(value)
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
) -> dict:
    nodes = parse_sinfo(sinfo_raw)
    jobs = parse_squeue(squeue_raw)
    if node_details_raw is not None:
        details = parse_node_details(node_details_raw)
        for node in nodes:
            node.update(details.get(node["name"], {}))
    timestamp = _timestamp(now)
    if sacct_raw and (idle_nodes := {node["name"] for node in nodes if node["state"] == "idle"}):
        # The accounting query runs after the census; it cannot seed an interval beyond that census.
        cutoff = dt.datetime.fromisoformat(timestamp)
        if observed_at is not None:
            for section in ("nodes", "jobs"):
                if stamp := _slurm_datetime(observed_at.get(section)):
                    cutoff = min(cutoff, stamp)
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
    if anonymize_users:
        anonymize_status_users(status)
    return status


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
         "--starttime=now-2days", "--state=COMPLETED", f"--format={SACCT_FORMAT}"],
        required=False, timeout=SACCT_TIMEOUT_SECONDS,
    )
    return sinfo or "", squeue or "", reservations, node_details, sacct, observed_at


def collect_fixtures(directory: Path) -> tuple[str, str, str, str | None, str | None]:
    """Read captured output; node details and accounting fixtures are optional."""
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
    return nodes, jobs, reservations, read(NODE_DETAILS_FIXTURE, optional=True), read(SACCT_FIXTURE, optional=True)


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


def parse_args(argv: Optional[list[str]] = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Publish Colby GPU Slurm status as JSON.")
    parser.add_argument("--out", type=Path, default=Path("status.json"), help="output JSON path (default: ./status.json)")
    parser.add_argument("--cluster", default="Colby HPC", help="cluster display name (default: Colby HPC)")
    parser.add_argument("--partition", help="restrict coverage to these comma-separated Slurm partitions (default: all)")
    parser.add_argument("--anonymize-users", action="store_true", help="hash users other than the invoking user")
    parser.add_argument("--from-fixture-dir", type=Path, help="dev flag: read sinfo/squeue/scontrol captures from DIR")
    return parser.parse_args(argv)


def main(argv: Optional[list[str]] = None) -> int:
    args = parse_args(argv)
    try:
        observed_at = None
        if args.from_fixture_dir is None:
            sinfo_raw, squeue_raw, reservations_raw, node_details_raw, sacct_raw, observed_at = collect_live(args.partition)
        else:
            sinfo_raw, squeue_raw, reservations_raw, node_details_raw, sacct_raw = collect_fixtures(args.from_fixture_dir)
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
        )
        atomic_write_json(args.out, status)
    except (PublisherError, OSError, ValueError) as error:
        print(f"publish_status.py: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
