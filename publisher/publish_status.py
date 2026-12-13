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
NULL_VALUES = {"", "(null)", "null", "none", "n/a", "unknown", "invalid"}
STATE_FLAGS = "*~#%!@^-$+"
CPU_COUNT_RE = re.compile(r"^\d+/\d+/\d+/\d+$")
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
    "comp": "allocated",
    "completing": "allocated",
    "drain": "drain",
    "drng": "drain",
    "drned": "drain",
    "drained": "drain",
    "down": "down",
    "resv": "reserved",
    "reserved": "reserved",
}

SINFO_FORMAT = "%N|%t|%G|%C|%m|%E|%P"
SQUEUE_FORMAT = "%i|%u|%j|%T|%M|%l|%D|%N|%R|%S|%V|%b|%E|%v"
COMMAND_TIMEOUT_SECONDS = 10
FIXTURE_FILENAMES = ("sinfo.txt", "squeue.txt", "scontrol-res.txt")
NODE_DETAILS_FIXTURE = "scontrol-nodes.txt"


class PublisherError(RuntimeError):
    """An error whose message is safe to show on the command line."""


def is_null(value: Optional[str]) -> bool:
    return value is None or value.strip().lower() in NULL_VALUES


def normalize_state(value: str) -> str:
    """Map a Slurm state word (flags stripped) onto the contract vocabulary."""
    state = value.strip().translate(str.maketrans("", "", STATE_FLAGS)).lower()
    return STATE_MAP.get(state, "unknown")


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

    for item in _split_top_level(value or "", "(", ")"):
        base = item.strip().split("(", 1)[0].strip()
        if base.lower().startswith("gres/"):
            base = base[len("gres/"):]
        fields = base.split(":")
        if fields[0].lower() != "gpu" or len(fields) < 2 or not fields[-1].isdigit():
            continue
        gpu_type = (fields[-2].strip() or None) if len(fields) > 2 else None
        key = _gpu_type_key(gpu_type)
        spelling, count = counts.get(key, (gpu_type, 0))
        counts[key] = spelling, count + int(fields[-1])
    return counts


def _gpu_type_order(key: str | None) -> tuple[int, str]:
    if key in FULL_GPU_TYPES:
        return 0, key
    if key is None:
        return 2, ""
    return (3 if MIG_PROFILE_RE.fullmatch(key) else 1), key


def _apply_gpu_usage(node: dict, used: dict[str | None, int]) -> None:
    gpus = node["gpus"]
    if not gpus:
        return
    if len(gpus) == 1:
        gpu = gpus[0]
        key = _gpu_type_key(gpu["type"])
        gpu["used"] = sum(used.values()) if key is None else used.get(key, 0) + used.get(None, 0)
    else:
        # An untyped request could target any configured type on this node.
        for gpu in gpus:
            key = _gpu_type_key(gpu["type"])
            gpu["used"] = used.get(key, 0) if key is not None else 0
    node["gpus_used"] = gpus[0]["used"]


def parse_cpu_counts(value: str) -> tuple[int, int]:
    """``%C`` is ``alloc/idle/other/total`` -> ``(cpus_alloc, cpus_total)``."""
    fields = value.strip().split("/")
    if len(fields) != 4:
        return 0, 0
    try:
        return int(fields[0]), int(fields[3])
    except ValueError:
        return 0, 0


def parse_memory_mb(value: Optional[str]) -> int:
    if is_null(value):
        return 0
    match = re.match(r"\s*(\d+(?:\.\d+)?)", value or "")
    return int(float(match.group(1))) if match else 0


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
            width = max(len(first), len(last))
            for number in range(int(first), int(last) + 1):
                for remainder in remainders:
                    results.append(f"{prefix}{number:0{width}d}{remainder}")
        else:
            for remainder in remainders:
                results.append(f"{prefix}{selection}{remainder}")
    return results


def to_iso8601(value: Optional[str]) -> Optional[str]:
    """Convert a Slurm timestamp to ISO8601; naive timestamps get local tz."""
    if is_null(value):
        return None
    text = (value or "").strip()
    try:
        parsed = dt.datetime.fromisoformat(text.replace("Z", "+00:00"))
    except ValueError:
        return None
    if parsed.tzinfo is None:
        parsed = parsed.astimezone()
    return parsed.isoformat(timespec="seconds")


def parse_sinfo(raw: str, gres_used_present: Optional[dict[str, bool]] = None) -> list[dict]:
    """Parse ``sinfo -N -h`` lines into node records.

    Two shapes are accepted: the plain ``%N|%t|%G|%C|%m|%E|%P`` capture, and an
    extended capture with an explicit GresUsed column inserted after ``%G``.

    When ``gres_used_present`` is supplied it is filled with ``name -> bool``,
    recording which nodes reported an explicit GresUsed value.
    """
    nodes: dict[str, dict] = {}
    configured_by_node: dict[str, _GpuCounts] = {}
    used_by_node: dict[str, _GpuCounts] = {}
    for line in raw.splitlines():
        if not line.strip():
            continue
        fields = line.rstrip("\n").split("|")
        if len(fields) == 7:
            name, state, gres, cpu, memory, reason, partitions = fields
            gres_used, has_gres_used = "", False
        elif len(fields) >= 8:
            name, state, gres, gres_used, cpu, memory, reason, partitions = fields[:8]
            has_gres_used = True
        else:
            continue

        name = name.strip()
        if not name:
            continue

        for by_node, value in ((configured_by_node, gres), (used_by_node, gres_used)):
            counts = parse_gres(value)
            merged = by_node.get(name)
            if merged is None:
                by_node[name] = counts
                continue
            for key, (spelling, count) in counts.items():
                existing_spelling, existing_count = merged.get(key, (spelling, 0))
                # A node listed in multiple partitions repeats the same inventory.
                merged[key] = existing_spelling, max(existing_count, count)
        cpus_alloc, cpus_total = parse_cpu_counts(cpu)
        record = {
            "name": name,
            "state": normalize_state(state),
            "partitions": parse_partitions(partitions),
            "gpu_type": None,
            "gpus_total": 0,
            "gpus_used": 0,
            "cpus_total": cpus_total,
            "cpus_alloc": cpus_alloc,
            "mem_total_mb": parse_memory_mb(memory),
            "mem_alloc_mb": 0,
            "reason": None if is_null(reason) else reason.strip(),
        }

        if gres_used_present is not None:
            gres_used_present[name] = gres_used_present.get(name, False) or has_gres_used
        existing = nodes.get(name)
        if existing is None:
            nodes[name] = record
            continue
        existing["partitions"] = list(dict.fromkeys(existing["partitions"] + record["partitions"]))
        existing["cpus_total"] = max(existing["cpus_total"], record["cpus_total"])
        existing["cpus_alloc"] = max(existing["cpus_alloc"], record["cpus_alloc"])
        existing["mem_total_mb"] = max(existing["mem_total_mb"], record["mem_total_mb"])
        if existing["reason"] is None:
            existing["reason"] = record["reason"]

    for name, node in nodes.items():
        configured = configured_by_node[name]
        gpus = [
            {"type": configured[key][0], "total": configured[key][1], "used": 0}
            for key in sorted(configured, key=_gpu_type_order)
        ]
        node["gpus"] = gpus
        if gpus:
            node["gpu_type"] = gpus[0]["type"]
            node["gpus_total"] = gpus[0]["total"]
            if used_by_node[name]:
                _apply_gpu_usage(node, {key: count for key, (_, count) in used_by_node[name].items()})

    return list(nodes.values())


def _normalize_job_state(value: str) -> Optional[str]:
    state = value.strip().upper()
    state = {"R": "RUNNING", "PD": "PENDING"}.get(state, state)
    return state if state in {"RUNNING", "PENDING"} else None


def _clean_reason(value: Optional[str]) -> Optional[str]:
    if is_null(value):
        return None
    text = (value or "").strip()
    if text.startswith("(") and text.endswith(")"):
        text = text[1:-1].strip()
    return text or None


def parse_squeue(
    raw: str,
    partition: str,
    running_gpu_usage: Optional[dict[str, dict[str | None, int]]] = None,
) -> list[dict]:
    """Parse jobs and optionally aggregate running requests by node and GPU type."""
    jobs: list[dict] = []
    for line in raw.splitlines():
        if not line.strip():
            continue
        fields = line.rstrip("\n").split("|")
        if len(fields) < 11:
            continue
        job_id, user, name, state, elapsed, limit, _node_count, node_list, reason, start, expected = fields[:11]
        normalized = _normalize_job_state(state)
        if normalized is None:
            continue

        counts = parse_gres(fields[11] if len(fields) >= 12 else None)
        running_nodes = expand_nodelist(node_list) if normalized == "RUNNING" else []
        if running_gpu_usage is not None and counts:
            for node in running_nodes:
                used = running_gpu_usage.setdefault(node, {})
                for key, (_, count) in counts.items():
                    used[key] = used.get(key, 0) + count

        job = {
            "id": job_id.strip(),
            "user": user.strip(),
            "name": name.strip(),
            "state": normalized,
            "partition": partition,
            "nodes": running_nodes,
            "gpus": sum(count for _, count in counts.values()),
            "elapsed_s": parse_duration(elapsed),
            "time_limit_s": parse_duration(limit),
            "reason": None if normalized == "RUNNING" else _clean_reason(reason),
        }
        if normalized == "RUNNING":
            job["start_time"] = to_iso8601(start)
        else:
            job["start_estimate"] = to_iso8601(expected)
            for key, value in zip(("dependency", "reservation"), fields[12:14]):
                value = value.strip()
                if value not in ("", "(null)", "N/A"):
                    job[key] = value
        jobs.append(job)
    return jobs


def parse_node_alloc_memory(raw: str) -> dict[str, int]:
    """Read scheduler-allocated MB from ``scontrol --oneliner show nodes``."""
    memory_by_node: dict[str, int] = {}
    for line in raw.splitlines():
        fields = iter(line.split())
        name_key, _, name = next(fields, "").partition("=")
        if name_key != "NodeName" or not name:
            continue
        for field in fields:
            key, _, value = field.partition("=")
            if key == "Reason":
                break  # A free-text reason can itself contain words with '='.
            if key == "AllocMem":
                if value.isascii() and value.isdecimal():
                    memory_by_node[name] = int(value)
                break
    return memory_by_node


def parse_reservations(raw: str) -> list[dict]:
    """Parse ``scontrol show res`` records (blank-line separated Key=Value)."""
    records: list[dict[str, str]] = []
    current: dict[str, str] = {}
    for match in re.finditer(r"(?:^|\s)([A-Za-z][A-Za-z0-9_]*)=(\S+)", raw):
        key, value = match.group(1), match.group(2)
        if key == "ReservationName" and current:
            records.append(current)
            current = {}
        current[key] = value
    if current:
        records.append(current)

    reservations: list[dict] = []
    for record in records:
        name = record.get("ReservationName", "").strip()
        start = to_iso8601(record.get("StartTime"))
        end = to_iso8601(record.get("EndTime"))
        if not name or start is None or end is None:
            continue
        users_value = record.get("Users", "")
        if is_null(users_value) or users_value.upper() == "ALL":
            users: list[str] = []
        else:
            users = [user for user in users_value.split(",") if user]
        reservations.append({
            "name": name,
            "nodes": expand_nodelist(record.get("Nodes")),
            "start": start,
            "end": end,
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
    reservations_raw: str,
    *,
    node_details_raw: str = "",
    cluster: str = "Colby HPC",
    partition: str = "gpu",
    anonymize_users: bool = False,
    now: Optional[dt.datetime] = None,
) -> dict:
    gres_used_present: dict[str, bool] = {}
    nodes = parse_sinfo(sinfo_raw, gres_used_present)
    running_gpu_usage: dict[str, dict[str | None, int]] = {}
    jobs = parse_squeue(squeue_raw, partition, running_gpu_usage)
    for node in nodes:
        name = node["name"]
        if not gres_used_present[name] and name in running_gpu_usage:
            _apply_gpu_usage(node, running_gpu_usage[name])
    if node_details_raw:
        memory_by_node = parse_node_alloc_memory(node_details_raw)
        for node in nodes:
            node["mem_alloc_mb"] = memory_by_node.get(node["name"], 0)
    timestamp = now or dt.datetime.now()
    status = {
        "schema": SCHEMA,
        "cluster": cluster,
        "generated_at": timestamp.astimezone().isoformat(timespec="seconds"),
        "topology_fingerprint": _topology_fingerprint(nodes),
        "nodes": nodes,
        "jobs": jobs,
        "reservations": parse_reservations(reservations_raw),
    }
    if anonymize_users:
        anonymize_status_users(status)
    return status


def _run_slurm(command: list[str], *, required: bool = True) -> str:
    try:
        completed = subprocess.run(
            command, capture_output=True, text=True, check=False, timeout=COMMAND_TIMEOUT_SECONDS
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
    return ""


def collect_live(partition: str) -> tuple[str, str, str, str]:
    """Collect required node/job data and best-effort reservation/memory data."""
    sinfo = _run_slurm(["sinfo", "-p", partition, "-N", "-h", "-o", SINFO_FORMAT])
    squeue = _run_slurm(["squeue", "-p", partition, "-h", "-o", SQUEUE_FORMAT])
    reservations = _run_slurm(["scontrol", "show", "res"], required=False)
    node_details = _run_slurm(["scontrol", "--oneliner", "show", "nodes"], required=False)
    return sinfo, squeue, reservations, node_details


def collect_fixtures(directory: Path) -> tuple[str, str, str, str]:
    """Read captured output; legacy fixture directories may omit node details."""
    contents: list[str] = []
    for filename in (*FIXTURE_FILENAMES, NODE_DETAILS_FIXTURE):
        path = directory / filename
        try:
            contents.append(path.read_text(encoding="utf-8"))
        except FileNotFoundError as error:
            if filename == NODE_DETAILS_FIXTURE:
                contents.append("")
                continue
            raise PublisherError(f"missing fixture file: {path}") from error
        except OSError as error:
            raise PublisherError(f"could not read fixture file {path}: {error}") from error
    return contents[0], contents[1], contents[2], contents[3]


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
    parser.add_argument("--partition", default="gpu", help="Slurm partition to query (default: gpu)")
    parser.add_argument("--anonymize-users", action="store_true", help="hash users other than the invoking user")
    parser.add_argument("--from-fixture-dir", type=Path, help="dev flag: read sinfo/squeue/scontrol captures from DIR")
    return parser.parse_args(argv)


def main(argv: Optional[list[str]] = None) -> int:
    args = parse_args(argv)
    try:
        if args.from_fixture_dir is None:
            sinfo_raw, squeue_raw, reservations_raw, node_details_raw = collect_live(args.partition)
        else:
            sinfo_raw, squeue_raw, reservations_raw, node_details_raw = collect_fixtures(args.from_fixture_dir)
        status = build_status(
            sinfo_raw,
            squeue_raw,
            reservations_raw,
            node_details_raw=node_details_raw,
            cluster=args.cluster,
            partition=args.partition,
            anonymize_users=args.anonymize_users,
        )
        atomic_write_json(args.out, status)
    except (PublisherError, OSError, ValueError) as error:
        print(f"publish_status.py: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
