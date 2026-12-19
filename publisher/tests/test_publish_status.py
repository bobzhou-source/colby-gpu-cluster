"""Tests for the Colby GPU status publisher (standard library only)."""

from __future__ import annotations

from contextlib import redirect_stderr
import datetime as dt
import hashlib
import io
import json
import math
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile
import unittest
from unittest import mock


TESTS_DIR = Path(__file__).resolve().parent
PUBLISHER_DIR = TESTS_DIR.parent
FIXTURES_DIR = TESTS_DIR / "fixtures"

if str(PUBLISHER_DIR) not in sys.path:
    sys.path.insert(0, str(PUBLISHER_DIR))

import publish_status as ps  # noqa: E402  (path set up above)


SCHEMA = "colby-gpu-status/1"
NODE_KEYS = {
    "name",
    "state",
    "partitions",
    "gpus",
    "gpu_type",
    "gpus_total",
    "gpus_used",
    "cpus_total",
    "cpus_alloc",
    "cpus_idle",
    "mem_total_mb",
    "mem_alloc_mb",
    "reason",
}
JOB_KEYS = {
    "id",
    "user",
    "name",
    "state",
    "partition",
    "nodes",
    "gpus",
    "gres",
    "elapsed_s",
    "time_limit_s",
    "reason",
}
RESERVATION_KEYS = {"name", "nodes", "start", "end", "users"}
OPTIONAL_NODE_KEYS = {"gpu_usage_source", "last_busy_at", "last_job_end", "cpu_load", "mem_free_mb", "real_memory_mb", "boot_time"}
SACCT_CAPTURE = "n[15-16,22]|2026-10-05T12:40:00+00:00|COMPLETED\n"
CENSUS_TIME = "2026-10-05T13:00:00+00:00"


def read_fixture(name: str) -> str:
    return (FIXTURES_DIR / name).read_text(encoding="utf-8")


def fixture_status(**kwargs) -> dict:
    return ps.build_status(
        read_fixture("sinfo.txt"),
        read_fixture("squeue.txt"),
        read_fixture("scontrol-res.txt"),
        node_details_raw=read_fixture("scontrol-nodes.txt"),
        **kwargs,
    )


def run_cli(args: list[str], env: dict | None = None) -> subprocess.CompletedProcess:
    return subprocess.run(
        [sys.executable, str(PUBLISHER_DIR / "publish_status.py"), *args],
        capture_output=True,
        text=True,
        check=False,
        env=env,
        timeout=5,
    )


class TestGresParsing(unittest.TestCase):
    def test_total_from_plain_gres(self):
        self.assertEqual(ps.parse_gres("gpu:H200:4"), {"h200": ("H200", 4)})

    def test_total_from_socket_suffix(self):
        self.assertEqual(ps.parse_gres("gpu:h200:4(S:0-1)"), {"h200": ("h200", 4)})

    def test_used_from_idx_suffix(self):
        self.assertEqual(ps.parse_gres("gpu:H200:2(IDX:0-1)"), {"h200": ("H200", 2)})

    def test_used_from_empty_idx_list(self):
        self.assertEqual(ps.parse_gres("gpu:A100:0(IDX:N/A)"), {"a100": ("A100", 0)})

    def test_untyped_gres(self):
        self.assertEqual(ps.parse_gres("gpu:4"), {None: (None, 4)})

    def test_mig_profile_type(self):
        self.assertEqual(ps.parse_gres("gpu:1g.20gb:7"), {"1g.20gb": ("1g.20gb", 7)})

    def test_multiple_types_remain_distinct(self):
        self.assertEqual(
            ps.parse_gres("gpu:a100:2,gpu:h200:4"),
            {"a100": ("a100", 2), "h200": ("h200", 4)},
        )

    def test_null_and_empty(self):
        for value in (None, "", "(null)", "N/A", "cpu"):
            with self.subTest(value=value):
                self.assertEqual(ps.parse_gres(value), {})

    def test_comma_inside_suffix_is_not_a_separator(self):
        self.assertEqual(ps.parse_gres("gpu:h200:4(S:0-1,2)"), {"h200": ("h200", 4)})

    def test_squeue_tres_prefix(self):
        # Colby's `squeue %b` prints `gres/gpu:H200:2`; without this, every
        # node published `gpus_used: 0` on 2026-10-08.
        self.assertEqual(ps.parse_gres("gres/gpu:H200:2"), {"h200": ("H200", 2)})

    def test_tres_gpu_total_is_not_counted_again_as_a_typed_gpu(self):
        raw = "cpu=16,gres/gpu=4,gres/gpu:RTX_PRO_6000=3,gres/gpu:L40S=1"
        self.assertEqual(ps.parse_gres(raw), {
            "rtx_pro_6000": ("RTX_PRO_6000", 3), "l40s": ("L40S", 1),
        })


class TestStateMapping(unittest.TestCase):
    def test_known_states(self):
        cases = {
            "idle": "idle",
            "mix": "mixed",
            "mixed": "mixed",
            "alloc": "allocated",
            "comp": "completing",
            "drain": "drain",
            "drng": "draining",
            "drned": "drained",
            "down": "down",
            "resv": "reserved",
        }
        for raw, expected in cases.items():
            with self.subTest(raw=raw):
                self.assertEqual(ps.normalize_state(raw), expected)

    def test_compact_and_named_health_flags_are_preserved(self):
        cases = {
            "idle*": "idle*",
            "mix~": "mixed~",
            "alloc#": "allocated#",
            "drng%": "draining%",
            "drned!": "drained!",
            "down@": "down@",
            "resv^": "reserved^",
            "idle-": "idle-",
            "idle$": "idle$",
            "idle+": "idle+",
            "MIX+MAINT+FAIL+REBOOT_ISSUED": "mixed+maint+fail+reboot_issued",
            "BOOT": "boot",
            "MAINT": "maint",
            "FAILG": "failing",
        }
        for raw, expected in cases.items():
            with self.subTest(raw=raw):
                self.assertEqual(ps.normalize_state(raw), expected)

    def test_unknown_states_are_unknown(self):
        for raw in ("future", ""):
            with self.subTest(raw=raw):
                self.assertEqual(ps.normalize_state(raw), "unknown")


class TestDurationParsing(unittest.TestCase):
    def test_days(self):
        self.assertEqual(ps.parse_duration("1-02:03:04"), 93784)
        self.assertEqual(ps.parse_duration("7-00:00:00"), 604800)

    def test_hms(self):
        self.assertEqual(ps.parse_duration("02:03:04"), 7384)
        self.assertEqual(ps.parse_duration("2:00:00"), 7200)

    def test_ms(self):
        self.assertEqual(ps.parse_duration("03:04"), 184)
        self.assertEqual(ps.parse_duration("45:00"), 2700)

    def test_minutes_only(self):
        self.assertEqual(ps.parse_duration("45"), 2700)
        self.assertEqual(ps.parse_duration("0"), 0)

    def test_unlimited_and_null(self):
        for value in ("UNLIMITED", "unlimited", "INFINITE", "(null)", "N/A", "", None, "bogus"):
            with self.subTest(value=value):
                self.assertIsNone(ps.parse_duration(value))


class TestNodeParsing(unittest.TestCase):
    def test_host_gauges_are_independent_of_allocations(self):
        details = ps.parse_node_details(
            "NodeName=g CPULoad=0.00 FreeMem=0 AllocMem=400 RealMemory=800 BootTime=2026-10-01T10:22:00Z\n"
            "NodeName=c CPULoad=17.23 FreeMem=912 RealMemory=900 Reason=old CPULoad=4 FreeMem=1\n"
            "NodeName=x CPULoad=N/A FreeMem=-1 RealMemory=0 BootTime=Unknown\n"
        )
        self.assertEqual(details["g"], {"cpu_load": 0, "mem_free_mb": 0, "mem_alloc_mb": 400,
                                        "real_memory_mb": 800, "boot_time": "2026-10-01T10:22:00+00:00"})
        self.assertEqual(details["c"], {"cpu_load": 17.23, "mem_free_mb": 912, "real_memory_mb": 900})
        self.assertEqual(details["x"], {})

    def test_seven_field_line(self):
        nodes = ps.parse_sinfo("n1|idle|gpu:h200:4|0/64/0/64|515000|(null)|gpu\n")
        self.assertEqual(len(nodes), 1)
        node = nodes[0]
        self.assertEqual(node["name"], "n1")
        self.assertEqual(node["state"], "idle")
        self.assertEqual(node["gpu_type"], "h200")
        self.assertEqual(node["gpus_total"], 4)
        self.assertIsNone(node["gpus_used"])
        self.assertEqual(node["gpus"], [{"type": "h200", "total": 4, "used": None}])
        self.assertEqual(node["cpus_alloc"], 0)
        self.assertEqual(node["cpus_total"], 64)
        self.assertEqual(node["mem_total_mb"], 515000)
        self.assertEqual(node["partitions"], ["gpu"])
        self.assertIsNone(node["reason"])
        self.assertNotIn("_gres_used_present", node)

    def test_eight_field_line_with_gres_used(self):
        nodes = ps.parse_sinfo("n2|mixed|gpu:h200:4|gpu:H200:2(IDX:0-1)|32/64/0/64|515000|(null)|gpu\n")
        self.assertEqual(nodes[0]["gpus_used"], 2)
        self.assertEqual(nodes[0]["gpus_total"], 4)
        self.assertEqual(nodes[0]["gpus"], [{"type": "h200", "total": 4, "used": 2}])

    def test_gres_used_provenance_requires_scheduler_measurement(self):
        raw = "n1|idle|gpu:h200:4|N/A|0/64/0/64|515000|(null)|gpu\n"
        raw += "n2|mixed|gpu:h200:4|gpu:h200:2|32/64/0/64|515000|(null)|gpu\n"
        n1, n2 = ps.parse_sinfo(raw)
        self.assertNotIn("gpu_usage_source", n1)
        self.assertIsNone(n1["gpus_used"])
        self.assertEqual(n2["gpu_usage_source"], "slurm_gres_used")

    def test_reason_and_flags(self):
        nodes = ps.parse_sinfo("n3|drng*|gpu:A100:2|gpu:A100:0|0/48/0/48|257000|KernelPanic|gpu\n")
        self.assertEqual(nodes[0]["state"], "draining*")
        self.assertEqual(nodes[0]["reason"], "KernelPanic")

    def test_partition_star_is_stripped(self):
        nodes = ps.parse_sinfo("n4|idle|(null)|0/16/0/16|64000|(null)|gpu*,debug\n")
        self.assertEqual(nodes[0]["partitions"], ["gpu", "debug"])
        self.assertEqual(nodes[0]["gpu_type"], None)
        self.assertEqual(nodes[0]["gpus_total"], 0)
        self.assertEqual(nodes[0]["gpus"], [])

    def test_blank_and_short_lines_ignored(self):
        self.assertEqual(ps.parse_sinfo("\n  \ngarbage|line\n"), [])

    def test_duplicate_node_lines_merge(self):
        raw = "n5|idle|gpu:h200:4|0/64/0/64|515000|(null)|gpu\nn5|mix|gpu:h200:4|gpu:h200:3|32/64/0/64|515000|(null)|debug\n"
        nodes = ps.parse_sinfo(raw)
        self.assertEqual(len(nodes), 1)
        self.assertEqual(nodes[0]["partitions"], ["gpu", "debug"])
        self.assertEqual(nodes[0]["gpus_used"], 3)

    def test_full_gpu_and_mig_have_separate_counts_even_when_mig_is_listed_first(self):
        nodes = ps.parse_sinfo(
            "n1|mixed|gpu:1g.20gb:7(S:0-1,2),gpu:A100:2|"
            "gpu:1g.20gb:5(IDX:0-4),gpu:a100:1(IDX:0)|32/64/0/64|515000|(null)|gpu\n"
        )
        node = nodes[0]
        self.assertEqual(
            node["gpus"],
            [{"type": "A100", "total": 2, "used": 1}, {"type": "1g.20gb", "total": 7, "used": 5}],
        )
        self.assertEqual((node["gpu_type"], node["gpus_total"], node["gpus_used"]), ("A100", 2, 1))

    def test_unknown_types_survive_and_undotted_mig_is_not_the_primary_full_gpu(self):
        nodes = ps.parse_sinfo(
            "n1|mixed|gpu:1g35gb:4,gpu:B200:2|gpu:1g35gb:2,gpu:B200:1|32/64/0/64|515000|(null)|gpu\n"
            "n2|mixed|gpu:1g35gb:4|gpu:1g35gb:2|32/64/0/64|515000|(null)|gpu\n"
        )
        self.assertEqual(
            nodes[0]["gpus"],
            [{"type": "B200", "total": 2, "used": 1}, {"type": "1g35gb", "total": 4, "used": 2}],
        )
        self.assertEqual(
            (nodes[0]["gpu_type"], nodes[0]["gpus_total"], nodes[0]["gpus_used"]), ("B200", 2, 1)
        )
        self.assertEqual(
            (nodes[1]["gpu_type"], nodes[1]["gpus_total"], nodes[1]["gpus_used"]), ("1g35gb", 4, 2)
        )

    def test_known_full_gpu_takes_precedence_over_auxiliary_gres(self):
        node, = ps.parse_sinfo(
            "n16|mixed|gpu:RTX:4,gpu:HEQ:12,gpu:1|gpu:RTX:2,gpu:HEQ:5|"
            "32/64/0/64|515000|(null)|gpu\n"
        )
        self.assertEqual((node["gpu_type"], node["gpus_total"], node["gpus_used"]), ("RTX", 4, 2))
        self.assertEqual(node["gpus"], [
            {"type": "RTX", "total": 4, "used": 2},
            {"type": "HEQ", "total": 12, "used": 5},
            {"type": None, "total": 1, "used": 0},
        ])


class TestNodelistExpansion(unittest.TestCase):
    def test_range(self):
        self.assertEqual(ps.expand_nodelist("n[15-16]"), ["n15", "n16"])

    def test_range_with_extra(self):
        self.assertEqual(ps.expand_nodelist("n[1-2,5]"), ["n1", "n2", "n5"])

    def test_zero_padding(self):
        self.assertEqual(ps.expand_nodelist("gpu[01-03]"), ["gpu01", "gpu02", "gpu03"])

    def test_unpadded_range_across_a_digit_boundary_and_compound_hostlist(self):
        self.assertEqual(ps.expand_nodelist("n[8-10],rack[1-2]n[01,03]"),
                         ["n8", "n9", "n10", "rack1n01", "rack1n03", "rack2n01", "rack2n03"])

    def test_simple_and_multiple_names(self):
        self.assertEqual(ps.expand_nodelist("n1"), ["n1"])
        self.assertEqual(ps.expand_nodelist("n1,n2"), ["n1", "n2"])

    def test_empty_and_null(self):
        self.assertEqual(ps.expand_nodelist(""), [])
        self.assertEqual(ps.expand_nodelist("(null)"), [])
        self.assertEqual(ps.expand_nodelist(None), [])


class TestSqueueParsing(unittest.TestCase):
    def test_running_and_pending(self):
        jobs = ps.parse_squeue(read_fixture("squeue.txt"))
        by_id = {job["id"]: job for job in jobs}
        self.assertEqual(by_id["1001"]["state"], "RUNNING")
        self.assertEqual(by_id["1001"]["nodes"], ["n15", "n16"])
        self.assertEqual(by_id["1001"]["gpus"], 4)
        self.assertEqual(by_id["1001"]["elapsed_s"], 93784)
        self.assertEqual(by_id["1001"]["time_limit_s"], 604800)
        self.assertIsNotNone(by_id["1001"]["start_time"])
        self.assertNotIn("start_estimate", by_id["1001"])

        self.assertEqual(by_id["1004"]["state"], "PENDING")
        self.assertEqual(by_id["1004"]["nodes"], [])
        self.assertEqual(by_id["1004"]["reason"], "Resources")
        self.assertEqual(by_id["1004"]["start_estimate"], ps.to_iso8601("2026-10-06T09:00:00"))
        self.assertEqual(by_id["1004"]["requested_nodes"], 2)
        self.assertEqual(by_id["1004"]["req_nodes"], ["n15", "n16"])
        self.assertEqual(by_id["1004"]["sched_nodes"], ["n16", "n22"])
        self.assertEqual(by_id["1004"]["submit_time"], "2026-10-05T14:15:00-04:00")
        self.assertNotIn("start_time", by_id["1004"])
        self.assertIsNone(by_id["1005"]["time_limit_s"])
        self.assertNotIn("req_nodes", by_id["1005"])
        self.assertNotIn("sched_nodes", by_id["1005"])

    def test_compact_state_keeps_begin_time_and_reason_without_allocating_nodes(self):
        line = ("9|me|bench|PD|0:00|30:00|1|n99|(BeginTime)|2026-12-10T20:00:00Z|gpu|"
                "gres/gpu:RTX_PRO_6000:3|||16|None|n15|2026-12-10T14:25:00-05:00")
        job, = ps.parse_squeue(line)
        self.assertEqual(job["nodes"], [])
        self.assertEqual(job["gpus"], 3)
        self.assertEqual(job["reason"], "BeginTime")
        self.assertEqual(job["start_estimate"], "2026-12-10T20:00:00+00:00")
        self.assertEqual(job["sched_nodes"], ["n15"])
        self.assertNotIn("req_nodes", job)

    def test_retains_scheduler_dependency_and_reservation(self):
        line = "42|alice|eval|PENDING|0:00|1:00:00|1||Dependency|N/A|gpu|gpu:1|afterok:41|workshop"
        job, = ps.parse_squeue(line)
        self.assertEqual(job["dependency"], "afterok:41")
        self.assertEqual(job["reservation"], "workshop")

    def test_short_lines_are_ignored_and_allocated_nonrunning_states_are_preserved(self):
        self.assertEqual(ps.parse_squeue("1001|alice\n"), [])
        cpu = "1|a|j|COMPLETING|0:01|1:00:00|1|c1|c1|2026-10-05T00:00:00|normal|(null)\n"
        job, = ps.parse_squeue(cpu + cpu.replace("|normal|", "|debug|"))
        self.assertEqual((job["state"], job["partition"], job["nodes"], job["gpus"]),
                         ("COMPLETING", "normal,debug", ["c1"], 0))

    def test_missing_gres_is_unknown_not_a_cpu_request(self):
        line = "1|a|j|RUNNING|0:01|1:00:00|1|n1|n1|2026-10-05T00:00:00|gpu\n"
        job, = ps.parse_squeue(line)
        self.assertIsNone(job["gpus"])
        self.assertIsNone(job["gres"])


class TestReservationParsing(unittest.TestCase):
    def test_records(self):
        reservations = ps.parse_reservations(read_fixture("scontrol-res.txt"))
        self.assertEqual(len(reservations), 2)
        first = reservations[0]
        self.assertEqual(set(first), RESERVATION_KEYS)
        self.assertEqual(first["name"], "workshop")
        self.assertEqual(first["nodes"], ["n21", "n22"])
        self.assertEqual(first["users"], ["alice", "bwong"])
        for key in ("start", "end"):
            parsed = dt.datetime.fromisoformat(first[key])
            self.assertIsNotNone(parsed.utcoffset())

    def test_blank_input(self):
        self.assertEqual(ps.parse_reservations(""), [])

    def test_multiline_reservation_uses_timed_window_not_comment_tokens(self):
        raw = """ReservationName=night StartTime=2026-11-01T01:30:00-04:00
   EndTime=2026-11-01T01:15:00-05:00 Duration=00:45:00
   Nodes=n[8-10] Users=ALL
   Comment=Watch Nodes=n99
ReservationName=invalid StartTime=Unknown EndTime=Unknown Nodes=n99"""
        record, = ps.parse_reservations(raw)
        self.assertEqual(record["nodes"], ["n8", "n9", "n10"])
        self.assertEqual(dt.datetime.fromisoformat(record["end"]) - dt.datetime.fromisoformat(record["start"]),
                         dt.timedelta(minutes=45))


class TestAtomicWrite(unittest.TestCase):
    def test_writes_and_leaves_no_temp_files(self):
        with tempfile.TemporaryDirectory() as directory:
            destination = Path(directory) / "status.json"
            ps.atomic_write_json(destination, {"schema": SCHEMA})
            self.assertEqual(sorted(os.listdir(directory)), ["status.json"])
            self.assertEqual(json.loads(destination.read_text(encoding="utf-8"))["schema"], SCHEMA)

    def test_overwrites_existing_file(self):
        with tempfile.TemporaryDirectory() as directory:
            destination = Path(directory) / "status.json"
            destination.write_text("stale", encoding="utf-8")
            ps.atomic_write_json(destination, {"schema": SCHEMA, "nodes": []})
            payload = json.loads(destination.read_text(encoding="utf-8"))
            self.assertEqual(payload["nodes"], [])
            self.assertEqual(sorted(os.listdir(directory)), ["status.json"])

    def test_failure_leaves_no_temp_files(self):
        with tempfile.TemporaryDirectory() as directory:
            destination = Path(directory) / "status.json"
            with self.assertRaises(TypeError):
                ps.atomic_write_json(destination, {"bad": object()})
            self.assertEqual(os.listdir(directory), [])

    def test_nested_destination_is_created(self):
        with tempfile.TemporaryDirectory() as directory:
            destination = Path(directory) / "nested" / "deeper" / "status.json"
            ps.atomic_write_json(destination, {"schema": SCHEMA})
            self.assertTrue(destination.is_file())

    def test_public_mode_is_set_before_replace_without_widening_directories(self):
        with tempfile.TemporaryDirectory() as directory:
            destination = Path(directory) / "private" / "status.json"
            real_replace = os.replace

            def check_then_replace(source, target):
                self.assertEqual(stat.S_IMODE(Path(source).stat().st_mode), 0o644)
                real_replace(source, target)

            previous_umask = os.umask(0o077)
            try:
                with mock.patch.object(ps.os, "replace", side_effect=check_then_replace):
                    ps.atomic_write_json(destination, {"schema": SCHEMA})
            finally:
                os.umask(previous_umask)

            self.assertEqual(stat.S_IMODE(destination.stat().st_mode), 0o644)
            self.assertEqual(stat.S_IMODE(destination.parent.stat().st_mode), 0o700)
            self.assertEqual(stat.S_IMODE(Path(directory).stat().st_mode), 0o700)


class TestContract(unittest.TestCase):
    def setUp(self):
        self.status = fixture_status()

    def test_top_level_shape(self):
        self.assertEqual(
            set(self.status),
            {"schema", "cluster", "generated_at", "topology_fingerprint", "nodes", "jobs", "reservations", "coverage"},
        )
        self.assertEqual(self.status["schema"], SCHEMA)
        self.assertEqual(self.status["cluster"], "Colby HPC")
        self.assertRegex(self.status["topology_fingerprint"], r"^[0-9a-f]{64}$")
        generated = dt.datetime.fromisoformat(self.status["generated_at"])
        self.assertIsNotNone(generated.utcoffset())

    def test_cluster_is_configurable(self):
        self.assertEqual(fixture_status(cluster="Test Cluster")["cluster"], "Test Cluster")

    def test_nodes_are_contract_valid(self):
        nodes = self.status["nodes"]
        self.assertTrue(nodes)
        for node in nodes:
            with self.subTest(node=node.get("name")):
                self.assertEqual(set(node) - OPTIONAL_NODE_KEYS, NODE_KEYS)
                self.assertIsInstance(node["partitions"], list)
                self.assertIsInstance(node["gpus"], list)
                for gpu in node["gpus"]:
                    self.assertEqual(set(gpu), {"type", "total", "used"})
                    self.assertTrue(gpu["type"] is None or isinstance(gpu["type"], str))
                    self.assertIsInstance(gpu["total"], int)
                    self.assertTrue(gpu["used"] is None or isinstance(gpu["used"], int))
                self.assertIsInstance(node["gpus_total"], int)
                self.assertTrue(node["gpus_used"] is None or isinstance(node["gpus_used"], int))
                self.assertIsInstance(node["cpus_total"], int)
                self.assertIsInstance(node["cpus_alloc"], int)
                self.assertIsInstance(node["mem_total_mb"], int)
                self.assertTrue(node["mem_alloc_mb"] is None or isinstance(node["mem_alloc_mb"], int))
                self.assertTrue(node["gpu_type"] is None or isinstance(node["gpu_type"], str))
                self.assertTrue(node["reason"] is None or isinstance(node["reason"], str))

    def test_fixture_has_expected_nodes(self):
        by_name = {node["name"]: node for node in self.status["nodes"]}
        self.assertGreater(by_name["n15"]["gpus_total"], 0)
        self.assertEqual(by_name["n20"]["gpu_type"], "A100")
        self.assertEqual(by_name["n20"]["gpus_used"], 2)
        self.assertEqual(by_name["n21"]["state"], "draining*")
        self.assertEqual(by_name["n21"]["reason"], "KernelPanic")
        self.assertEqual(by_name["n30"]["gpu_type"], "1g.20gb")
        self.assertEqual(by_name["n30"]["gpus_total"], 7)
        self.assertTrue(any(node["gpus_total"] > 0 for node in self.status["nodes"]))

    def test_cpu_catalog_requires_a_probed_matching_host_and_only_publishes_hardware(self):
        node = dict(name="compute.local", gpus_total=0, cpus_total=16, mem_total_mb=64000)
        public = dict(vendor="GenuineIntel", model="Xeon E5", class_label="E5", microarchitecture="Broadwell-EP",
                      physical_cores=16, isa=["avx2"])
        probe = dict(public, status="probed", slurm_cpus=16, slurm_memory_mib=64000, job_id="private")
        for change in ({"status": "unknown"}, {"slurm_cpus": 8}, {"slurm_memory_mib": 62000}, {"isa": None}):
            ps._attach_cpu_hardware([node], {"compute": dict(probe, **change)})
            self.assertNotIn("cpu_hardware", node)
        gpu = dict(node, gpus_total=1)
        ps._attach_cpu_hardware([node, gpu], {"compute": probe})
        self.assertNotIn("cpu_hardware", gpu)
        self.assertEqual(node["cpu_hardware"], public)

    def test_census_includes_cpu_capacity_and_distinguishes_zero_from_missing_ram(self):
        by_name = {node["name"]: node for node in self.status["nodes"]}
        self.assertEqual(by_name["cpu1"]["partitions"], ["normal", "debug"])
        self.assertEqual(by_name["cpu1"]["mem_alloc_mb"], 32000)
        self.assertEqual(by_name["cpu1"]["cpus_idle"], 24)
        self.assertEqual(by_name["n16"]["mem_total_mb"], 515000)
        self.assertEqual(by_name["n16"]["mem_alloc_mb"], 128000)
        self.assertEqual(by_name["n20"]["mem_alloc_mb"], 64000)
        self.assertEqual(by_name["n15"]["mem_alloc_mb"], 0)
        self.assertEqual(by_name["n15"]["last_busy_at"], "2026-10-05T12:30:00+00:00")
        for name in ("n21", "n22", "n30", "n31"):
            with self.subTest(node=name):
                self.assertIsNone(by_name[name]["mem_alloc_mb"])
        self.assertEqual(self.status["coverage"]["node_details"]["status"], "partial")

    def test_accounting_keeps_the_most_recent_valid_completed_end_only_on_idle_hosts(self):
        accounting = (
            SACCT_CAPTURE
            + "n15|2026-10-05T13:59:00+01:00|COMPLETED|\n"
            + "n15|2026-10-05T12:55:00+00:00|COMPLETED\n"
            + "n15|2026-10-05T15:00:00+02:00|FAILED\n"
            + "n15|2026-10-05T13:00:01+00:00|COMPLETED\n"
            + "n15|Unknown|COMPLETED\n"
            + "n15|garbage|COMPLETED\n"
            + "n15|2026-10-05T13:00:00+00:00\n"
        )
        status = fixture_status(
            sacct_raw=accounting,
            observed_at={"nodes": CENSUS_TIME},
            now=dt.datetime(2026, 10, 5, 13, 1, tzinfo=dt.timezone.utc),
        )
        self.assertEqual(
            {node["name"]: node["last_job_end"] for node in status["nodes"] if "last_job_end" in node},
            {"n15": "2026-10-05T13:59:00+01:00"},
        )
        n15 = next(node for node in status["nodes"] if node["name"] == "n15")
        self.assertEqual(n15["last_busy_at"], "2026-10-05T12:30:00+00:00")

    def test_jobs_are_contract_valid(self):
        states = {job["state"] for job in self.status["jobs"]}
        self.assertIn("RUNNING", states)
        self.assertIn("PENDING", states)
        for job in self.status["jobs"]:
            with self.subTest(job=job.get("id")):
                self.assertIn(job["state"], {"RUNNING", "PENDING", "COMPLETING"})
                self.assertTrue(JOB_KEYS.issubset(job))
                self.assertIsInstance(job["gpus"], int)
                self.assertIsInstance(job["nodes"], list)
                self.assertTrue(job["elapsed_s"] is None or isinstance(job["elapsed_s"], int))
                self.assertTrue(job["time_limit_s"] is None or isinstance(job["time_limit_s"], int))
                self.assertTrue(job["reason"] is None or isinstance(job["reason"], str))
                if job["state"] == "RUNNING":
                    self.assertEqual(job["reason"], None)

    def test_scoped_census_is_partial_and_never_relabels_job_partitions(self):
        status = fixture_status(partitions="normal,debug")
        jobs = {job["id"]: job for job in status["jobs"]}
        self.assertEqual(jobs["1008"]["partition"], "normal,debug")
        self.assertEqual(jobs["1008"]["gpus"], 0)
        self.assertEqual(jobs["1007"]["nodes"], ["cpu1"])
        self.assertEqual(jobs["1001"]["partition"], "gpu")
        self.assertEqual(status["coverage"]["jobs"]["status"], "partial")
        self.assertEqual(status["coverage"]["nodes"]["partitions"], ["normal", "debug"])

    def test_reservations_are_contract_valid(self):
        reservations = self.status["reservations"]
        self.assertEqual(len(reservations), 2)
        for reservation in reservations:
            with self.subTest(reservation=reservation.get("name")):
                self.assertEqual(set(reservation), RESERVATION_KEYS)
                self.assertIsInstance(reservation["nodes"], list)
                self.assertIsInstance(reservation["users"], list)
                for key in ("start", "end"):
                    self.assertIsNotNone(dt.datetime.fromisoformat(reservation[key]).utcoffset())

    def test_multinode_job_requests_do_not_invent_node_usage_or_device_binding(self):
        sinfo = (
            "n1|mixed|gpu:B200:2|32/64/0/64|515000|(null)|gpu\n"
            "n2|mixed|gpu:B200:2,gpu:1g35gb:4|32/64/0/64|515000|(null)|gpu\n"
        )
        squeue = "1|alice|a|RUNNING|1:00|1:00:00|2|n[1-2]|n[1-2]|N/A|gpu|gres/gpu:B200:1\n"
        census = ps.build_status(sinfo, squeue, "")
        self.assertTrue(all(node["gpus_used"] is None for node in census["nodes"]))
        job, = census["jobs"]
        self.assertEqual(job["gres"], "gres/gpu:B200:1")
        self.assertNotIn("allocated_gpus", job)

    def test_untyped_observed_gres_does_not_imply_type_specific_usage_on_a_mixed_host(self):
        node, = ps.parse_sinfo(
            "n1|mixed|gpu:B200:2,gpu:1g35gb:4|gpu:1,gpu:B200:1|32/64/0/64|515000|(null)|gpu\n"
        )
        self.assertEqual([gpu["used"] for gpu in node["gpus"]], [None, None])

    def test_explicit_gres_used_wins_even_when_zero(self):
        sinfo = "n1|mixed|gpu:A100:2,gpu:1g.20gb:7|(null)|32/64/0/64|515000|(null)|gpu\n"
        squeue = "1|alice|a|RUNNING|1:00|1:00:00|1|n1|n1|N/A|N/A|gpu:A100:1,gpu:1g.20gb:2\n"
        node = ps.build_status(sinfo, squeue, "")["nodes"][0]
        self.assertEqual(
            node["gpus"],
            [{"type": "A100", "total": 2, "used": 0}, {"type": "1g.20gb", "total": 7, "used": 0}],
        )

    def test_fingerprint_ignores_order_and_utilization_but_detects_topology_changes(self):
        def fingerprint(sinfo):
            return ps.build_status(sinfo, "", "")["topology_fingerprint"]

        initial = (
            "n1|mixed|gpu:B200:2,gpu:1g35gb:4|gpu:B200:1|32/64/0/64|515000|(null)|gpu*,debug\n"
            "n2|idle|gpu:2|(null)|0/64/0/64|515000|(null)|gpu\n"
        )
        equivalent = (
            "n2|alloc|gpu:2|gpu:2|64/64/0/64|515000|(null)|gpu\n"
            " n1 |idle|gpu:1g35gb:4,gpu:b200:2(S:0-1)|(null)|0/64/0/64|515000|(null)|debug*,gpu\n"
            "n1|idle|gpu:b200:2,gpu:1g35gb:4|(null)|0/64/0/64|515000|(null)|gpu\n"
        )
        expected = fingerprint(initial)
        self.assertEqual(expected, fingerprint(equivalent))
        for old, new in (
            ("n1|", "n3|"),
            ("debug", "other"),
            ("1g35gb", "1g70gb"),
            ("1g35gb:4", "1g35gb:5"),
        ):
            with self.subTest(change=(old, new)):
                self.assertNotEqual(expected, fingerprint(initial.replace(old, new)))


class TestAnonymization(unittest.TestCase):
    def expected_mask(self, name: str) -> str:
        return "user-" + hashlib.sha256(name.encode("utf-8")).hexdigest()[:8]

    def test_helper_is_deterministic(self):
        protected = {"alice"}
        self.assertEqual(ps.anonymized_user("alice", protected), "alice")
        self.assertEqual(ps.anonymized_user("bwong", protected), self.expected_mask("bwong"))
        self.assertEqual(ps.anonymized_user("bwong", protected), self.expected_mask("bwong"))
        self.assertEqual(len(self.expected_mask("bwong")), len("user-") + 8)

    def test_cli_anonymize_masks_other_users_only(self):
        env = dict(os.environ, USER="alice", LOGNAME="alice")
        with tempfile.TemporaryDirectory() as directory:
            destination = Path(directory) / "status.json"
            result = run_cli(
                [
                    "--from-fixture-dir",
                    str(FIXTURES_DIR),
                    "--out",
                    str(destination),
                    "--anonymize-users",
                ],
                env=env,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            payload = json.loads(destination.read_text(encoding="utf-8"))
            users = {job["user"] for job in payload["jobs"]}
            self.assertIn("alice", users)
            self.assertIn(self.expected_mask("bwong"), users)
            self.assertNotIn("bwong", users)
            reservation_users = [user for res in payload["reservations"] for user in res["users"]]
            self.assertIn(self.expected_mask("cdiaz"), reservation_users)
            self.assertNotIn("cdiaz", reservation_users)
            for node in payload["nodes"]:
                self.assertEqual(set(node) - OPTIONAL_NODE_KEYS, NODE_KEYS)

    def test_cli_without_flag_keeps_names(self):
        with tempfile.TemporaryDirectory() as directory:
            destination = Path(directory) / "status.json"
            result = run_cli(["--from-fixture-dir", str(FIXTURES_DIR), "--out", str(destination)])
            self.assertEqual(result.returncode, 0, result.stderr)
            payload = json.loads(destination.read_text(encoding="utf-8"))
            self.assertIn("bwong", {job["user"] for job in payload["jobs"]})


class TestFixtureModeCli(unittest.TestCase):
    def test_end_to_end(self):
        with tempfile.TemporaryDirectory() as directory:
            destination = Path(directory) / "status.json"
            result = run_cli(["--from-fixture-dir", str(FIXTURES_DIR), "--out", str(destination)])
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stderr, "")
            payload = json.loads(destination.read_text(encoding="utf-8"))
            self.assertEqual(payload["schema"], SCHEMA)
            by_name = {node["name"]: node for node in payload["nodes"]}
            self.assertEqual(by_name["n16"]["mem_alloc_mb"], 128000)
            self.assertTrue(payload["nodes"])
            states = {job["state"] for job in payload["jobs"]}
            self.assertEqual(states, {"RUNNING", "PENDING", "COMPLETING"})
            self.assertTrue(any(node["gpus_total"] > 0 for node in payload["nodes"]))
            self.assertEqual(sorted(os.listdir(directory)), ["status.json"])

    def test_legacy_fixture_directory_without_node_details_still_publishes(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for filename in ("sinfo.txt", "squeue.txt", "scontrol-res.txt"):
                (root / filename).write_text(read_fixture(filename), encoding="utf-8")
            destination = root / "status.json"
            result = run_cli(["--from-fixture-dir", directory, "--out", str(destination)])
            self.assertEqual(result.returncode, 0, result.stderr)
            payload = json.loads(destination.read_text(encoding="utf-8"))
            self.assertTrue(payload["nodes"])
            self.assertEqual({node["mem_alloc_mb"] for node in payload["nodes"]}, {None})
            self.assertEqual(payload["coverage"]["node_details"], {"status": "unavailable", "observed_at": None})

    def test_missing_fixture_reports_clear_error(self):
        with tempfile.TemporaryDirectory() as directory:
            destination = Path(directory) / "status.json"
            result = run_cli(["--from-fixture-dir", directory, "--out", str(destination)])
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("sinfo.txt", result.stderr)
            self.assertFalse(destination.exists())

    def test_missing_fixture_dir_reports_clear_error(self):
        with tempfile.TemporaryDirectory() as directory:
            result = run_cli(
                ["--from-fixture-dir", str(Path(directory) / "nope"), "--out", str(Path(directory) / "s.json")]
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("sinfo.txt", result.stderr)

    def test_default_cluster_name_in_main(self):
        with tempfile.TemporaryDirectory() as directory:
            destination = Path(directory) / "status.json"
            result = run_cli(
                ["--from-fixture-dir", str(FIXTURES_DIR), "--out", str(destination), "--cluster", "Colby Test"]
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(
                json.loads(destination.read_text(encoding="utf-8"))["cluster"], "Colby Test"
            )


class TestMainInProcess(unittest.TestCase):
    def test_fixture_mode_uses_accounting_capture_without_running_subprocesses(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            destination = root / "status.json"
            for filename in ("sinfo.txt", "squeue.txt", "scontrol-res.txt"):
                (root / filename).write_text(read_fixture(filename), encoding="utf-8")
            (root / "sacct.txt").write_text(SACCT_CAPTURE, encoding="utf-8")
            with (
                mock.patch.object(ps.subprocess, "run", side_effect=AssertionError("cluster command must not run")),
                mock.patch.object(ps, "_timestamp", return_value=CENSUS_TIME),
            ):
                code = ps.main(["--from-fixture-dir", directory, "--out", str(destination)])
            self.assertEqual(code, 0)
            nodes = {node["name"]: node for node in json.loads(destination.read_text())["nodes"]}
            self.assertEqual(nodes["n15"]["last_job_end"], "2026-10-05T12:40:00+00:00")
            self.assertNotIn("last_job_end", nodes["n16"])

    def run_live(self, destination, failure_source=None, failure_kind=None):
        captures = {
            ("sinfo",): "sinfo.txt",
            ("squeue",): "squeue.txt",
            ("scontrol", "show", "res"): "scontrol-res.txt",
            ("scontrol", "--oneliner", "show", "nodes"): "scontrol-nodes.txt",
            ("scontrol", "--oneliner", "show", "job"): "scontrol-jobs.txt",
            ("sstat",): "sstat.txt",
            ("sacct",): "sacct.txt",
        }

        def fake_run(command, *, timeout, **kwargs):
            self.assertGreater(timeout, 0)
            self.assertLessEqual(timeout, 15)
            if command[0] in ("sinfo", "squeue"):
                self.assertIn("--all", command)
                self.assertNotIn("-p", command)
            if command[0] == "squeue":
                self.assertIn("%S", command[-1])
                self.assertIn("%P", command[-1])
                self.assertTrue({"%D", "%n", "%Y", "%V"} <= set(command[-1].split("|")))
                self.assertEqual(kwargs["env"]["SLURM_TIME_FORMAT"], "%Y-%m-%dT%H:%M:%S%z")
            if command[0] == "sacct":
                self.assertLessEqual(timeout, 3)
                self.assertIn("--starttime=now-2days", command)
                self.assertIn("--allocations", command)
            key = tuple(command if command[0] == "scontrol" else command[:1])
            fixture = captures[key]
            output = SACCT_CAPTURE if fixture == "sacct.txt" else read_fixture(fixture)
            if fixture == failure_source:
                if failure_kind == "empty":
                    return subprocess.CompletedProcess(command, 0, stdout="", stderr="")
                if failure_kind == "timeout":
                    raise subprocess.TimeoutExpired(command, timeout, output=output.encode("utf-8"))
                if failure_kind == "launch":
                    raise OSError("unavailable")
                return subprocess.CompletedProcess(command, 2, stdout=output, stderr="permission denied")
            return subprocess.CompletedProcess(command, 0, stdout=output, stderr="")

        with (
            mock.patch.object(ps.subprocess, "run", side_effect=fake_run),
            mock.patch.object(ps, "_timestamp", return_value=CENSUS_TIME),
            redirect_stderr(io.StringIO()) as stderr,
        ):
            code = ps.main(["--out", str(destination)])
        return code, stderr.getvalue()

    def test_optional_accounting_failures_leave_live_scheduler_evidence_intact(self):
        for failure, diagnostic in (
            (None, ""), ("empty", ""), ("exit", "permission denied"),
            ("timeout", "timed out"), ("launch", "unavailable"),
        ):
            with self.subTest(failure=failure), tempfile.TemporaryDirectory() as directory:
                destination = Path(directory) / "status.json"
                code, stderr = self.run_live(destination, "sacct.txt" if failure else None, failure)
                self.assertEqual(code, 0, stderr)
                if diagnostic:
                    self.assertIn("sacct ", stderr)
                    self.assertIn(diagnostic, stderr)
                else:
                    self.assertEqual(stderr, "")
                status = json.loads(destination.read_text())
                self.assertTrue(status["jobs"])
                self.assertTrue(status["reservations"])
                nodes = {node["name"]: node for node in status["nodes"]}
                n15 = nodes["n15"]
                self.assertEqual(n15["last_busy_at"], "2026-10-05T12:30:00+00:00")
                if failure is None:
                    self.assertEqual(n15["last_job_end"], "2026-10-05T12:40:00+00:00")
                else:
                    self.assertNotIn("last_job_end", n15)

    def test_required_failure_or_timeout_keeps_previous_snapshot(self):
        for source, failure, diagnostic in (
            ("sinfo.txt", "exit", "permission denied"),
            ("sinfo.txt", "timeout", "timed out"),
            ("squeue.txt", "timeout", "timed out"),
        ):
            with self.subTest(source=source, failure=failure), tempfile.TemporaryDirectory() as directory:
                destination = Path(directory) / "status.json"
                destination.write_bytes(b'{"schema":"colby-gpu-status/1","nodes":[]}\n')
                before = destination.read_bytes()
                code, stderr = self.run_live(destination, source, failure)
                self.assertNotEqual(code, 0)
                self.assertIn(Path(source).stem, stderr)
                self.assertIn(diagnostic, stderr)
                self.assertEqual(destination.read_bytes(), before)

    def test_reservation_failure_publishes_nodes_and_jobs_without_partial_reservations(self):
        for failure, diagnostic in (("exit", "permission denied"), ("timeout", "timed out"), ("launch", "unavailable")):
            with self.subTest(failure=failure), tempfile.TemporaryDirectory() as directory:
                destination = Path(directory) / "status.json"
                code, stderr = self.run_live(destination, "scontrol-res.txt", failure)
                self.assertEqual(code, 0, stderr)
                self.assertIn("scontrol show res", stderr)
                self.assertIn(diagnostic, stderr)
                payload = json.loads(destination.read_text(encoding="utf-8"))
                by_name = {node["name"]: node for node in payload["nodes"]}
                self.assertEqual(by_name["n16"]["mem_alloc_mb"], 128000)
                self.assertTrue(payload["jobs"])
                self.assertEqual(payload["reservations"], [])
                self.assertEqual(payload["coverage"]["reservations"], {"status": "unavailable", "observed_at": None})
                for section in ("nodes", "jobs"):
                    coverage = payload["coverage"][section]
                    self.assertEqual(coverage["status"], "complete")
                    self.assertIsNotNone(dt.datetime.fromisoformat(coverage["observed_at"]).utcoffset())

    def test_memory_query_timeout_keeps_reservations_and_reports_unknown_ram(self):
        with tempfile.TemporaryDirectory() as directory:
            destination = Path(directory) / "status.json"
            code, stderr = self.run_live(destination, "scontrol-nodes.txt", "timeout")
            self.assertEqual(code, 0, stderr)
            self.assertIn("scontrol --oneliner show nodes: timed out", stderr)
            payload = json.loads(destination.read_text(encoding="utf-8"))
            self.assertTrue(payload["nodes"])
            self.assertEqual({node["mem_alloc_mb"] for node in payload["nodes"]}, {None})
            self.assertTrue(payload["reservations"])
            self.assertEqual(payload["coverage"]["node_details"], {"status": "unavailable", "observed_at": None})


class TestW43Telemetry(unittest.TestCase):
    now = dt.datetime.fromisoformat(CENSUS_TIME)

    def test_widened_accounting_keeps_last_job_end_bytes_and_decays_faults(self):
        wide = read_fixture("sacct.txt")
        state = {}

        def last_ends(status):
            return json.dumps({
                node["name"]: node["last_job_end"] for node in status["nodes"] if "last_job_end" in node
            }).encode()

        baseline = fixture_status(now=self.now, sacct_raw=SACCT_CAPTURE)
        initial = fixture_status(now=self.now, sacct_raw=wide, state=state)
        self.assertEqual(last_ends(baseline), b'{"n15": "2026-10-05T12:40:00+00:00"}')
        self.assertEqual(last_ends(initial), last_ends(baseline))
        by_node = {node["name"]: node["trend"] for node in initial["nodes"]}
        self.assertAlmostEqual(by_node["n15"]["faults_2d"], 1 + math.exp(-1) + math.exp(-2))
        self.assertAlmostEqual(by_node["n16"]["faults_2d"], 1 + math.exp(-1 / 24))
        self.assertEqual(dt.datetime.fromisoformat(by_node["n15"]["fault_last_at"]), self.now)
        self.assertEqual(by_node["n21"]["faults_2d"], 0.0)
        self.assertNotIn("fault_last_at", by_node["n21"])

        later = fixture_status(
            now=self.now + dt.timedelta(seconds=300), state=state,
            sacct_raw=wide.replace("n15|2026-10-05T13:00:01+00:00|FAILED\n", ""),
        )
        n15 = next(node["trend"] for node in later["nodes"] if node["name"] == "n15")
        self.assertAlmostEqual(n15["faults_2d"], by_node["n15"]["faults_2d"] * math.exp(-300 / 86400))
        unavailable = fixture_status(now=self.now, state={})
        self.assertNotIn("faults_2d", unavailable["nodes"][0]["trend"])

    def test_efficiency_fixture_census_reports_only_observed_values(self):
        status = fixture_status(now=self.now, state={}, efficiency=(
            read_fixture("sstat.txt"), read_fixture("scontrol-jobs.txt"),
        ))
        jobs = {job["id"]: job for job in status["jobs"]}
        by_job = {job_id: job["efficiency"] for job_id, job in jobs.items() if "efficiency" in job}
        self.assertEqual(set(by_job), {"1001", "1002", "1003", "1006"})
        self.assertEqual(by_job["1001"], {
            "rss_mb": 1536.0, "req_mem_mb": 131072.0, "restarts": 2,
            "cpu_efficiency": (150.5 + 3600 * 2) / (93_784 * 32),
            "disk_write_bps": (2 * 2 ** 30) / 93_784, "disk_read_bps": (4 * 2 ** 30) / 93_784,
            "observed_at": ps._timestamp(self.now),
        })
        self.assertEqual(by_job["1002"]["req_mem_mb"], 49_152)
        self.assertAlmostEqual(by_job["1002"]["cpu_efficiency"], (3 * 86400 + 3600) * 4 / (12_005 * 24))
        self.assertEqual(by_job["1002"]["disk_write_bps"], 0)
        self.assertEqual(by_job["1003"], {
            "rss_mb": 32_000_000 / 2 ** 20, "disk_read_bps": 12_000 / 2700,
            "observed_at": ps._timestamp(self.now),
        })
        self.assertEqual(by_job["1006"]["req_mem_mb"], 1.25 * 1024 * 1024)
        self.assertEqual(ps.parse_scontrol_jobs(read_fixture("scontrol-jobs.txt"))["1009_6"], {
            "req_mem_mb": 1024,
        })

    def test_sidecar_io_deltas_omit_reset_directions_and_prune_finished_jobs(self):
        state = {}
        usage = ("1001.0|00:00:01|1|1G|{}|{}\n").format
        sinfo = read_fixture("sinfo.txt")
        queue = read_fixture("squeue.txt")

        def observe(second, write, read, squeue=queue):
            result = ps.build_status(
                sinfo, squeue, "", state=state, now=self.now + dt.timedelta(seconds=second),
                efficiency=(usage(write, read), None),
            )
            return next((job.get("efficiency") for job in result["jobs"] if job["id"] == "1001"), None)

        first = observe(0, 12000, 18000)
        self.assertAlmostEqual(first["disk_write_bps"], 12000 / 93_784)
        second = observe(300, 100, 21000)
        self.assertNotIn("disk_write_bps", second)
        self.assertEqual(second["disk_read_bps"], 10)
        third = observe(600, 1600, 110)
        self.assertEqual(third["disk_write_bps"], 5)
        self.assertNotIn("disk_read_bps", third)
        self.assertEqual(state["io"]["1001"], [self.now.timestamp() + 600, 1600, 110])
        finished = queue.replace("1001|alice|train-h200|RUNNING", "1001|alice|train-h200|COMPLETING")
        self.assertIsNone(observe(900, 1600, 110, finished))
        self.assertNotIn("1001", state.get("io", {}))
        self.assertNotIn("1001", state.get("efficiency", {}))

    def test_w43_rpc_budget_gate_and_cached_observed_at(self):
        jobs = [str(i) for i in range(1001, 1606)]
        queue = "".join(
            f"{job}|alice|train|RUNNING|10:00|1:00:00|1|n16|n16|N/A|gpu|gpu:h200:1|(null)|(null)|4\n"
            for job in jobs
        )
        queue += "2000|alice|next|PENDING|0:00|1:00:00|1||Dependency|N/A|gpu|gpu:h200:1|afterok:1001\n"

        def response(command, **kwargs):
            if command[0] == "squeue":
                return queue
            if command[0] == "sinfo":
                return read_fixture("sinfo.txt")
            if command[-1] == "nodes":
                return read_fixture("scontrol-nodes.txt")
            if command[-1] == "res":
                return read_fixture("scontrol-res.txt")
            if command[0] == "sacct":
                return read_fixture("sacct.txt")
            if command[-1] == "job":
                return read_fixture("scontrol-jobs.txt")
            if command[0] == "sstat":
                return {
                    "1001": "1001.0|00:01:00|1|1G|1000|2000",
                    "1201": "1201.0|00:01:00|1|2G|3000|4000",
                }.get(command[-1].split(",")[0])
            raise AssertionError(command)

        with tempfile.TemporaryDirectory() as directory:
            out = Path(directory, "status.json")
            with mock.patch.object(ps.shutil, "which", return_value=None):
                first = None
                for second, due in ((0, True), (299, False), (300, True)):
                    with self.subTest(second=second):
                        stamp = self.now + dt.timedelta(seconds=second)
                        with (
                            mock.patch.object(ps, "_timestamp", return_value=stamp.isoformat()),
                            mock.patch.object(ps, "_run_slurm", side_effect=response) as run,
                        ):
                            self.assertEqual(ps.main(["--out", str(out)]), 0)
                        accounting = [call for call in run.call_args_list if call.args[0][0] == "sacct"]
                        self.assertEqual(len(accounting), 1)
                        self.assertIn("--state=COMPLETED,FAILED,OUT_OF_MEMORY,NODE_FAIL,TIMEOUT", accounting[0].args[0])
                        usage = [call for call in run.call_args_list if call.args[0][0] == "sstat"]
                        details = [call for call in run.call_args_list if call.args[0][-2:] == ["show", "job"]]
                        self.assertEqual(len(usage), 3 if due else 0)
                        self.assertEqual(len(details), 1 if due else 0)
                        self.assertCountEqual(
                            [call.args[0][-1].split(",") for call in usage],
                            [jobs[i:i + 200] for i in range(0, 600, 200)] if due else [],
                        )
                        for call in accounting + usage + details:
                            self.assertIs(call.kwargs["required"], False)
                            self.assertLessEqual(call.kwargs["timeout"], 8)
                        by_job = {job["id"]: job for job in json.loads(out.read_text())["jobs"]}
                        self.assertEqual(by_job["1201"]["efficiency"]["rss_mb"], 2048)
                        self.assertEqual(by_job["2000"]["dependency"], "afterok:1001")
                        self.assertNotIn("efficiency", by_job["2000"])
                        block = by_job["1001"]["efficiency"]
                        if second == 0:
                            first = block
                        elif second == 299:
                            self.assertEqual(block, first)
                        else:
                            self.assertEqual(dt.datetime.fromisoformat(block["observed_at"]), stamp)
                            self.assertEqual(block["disk_write_bps"], 0)

    def test_optional_efficiency_failures_still_publish_and_gate_retries(self):
        with tempfile.TemporaryDirectory() as directory:
            target = Path(directory, "status.json")
            code, stderr = TestMainInProcess().run_live(target, "sstat.txt", "timeout")
            self.assertEqual(code, 0, stderr)
            self.assertIn("sstat", stderr)
            self.assertIn("timed out after 8s", stderr)
            block = json.loads(target.read_text())["jobs"][0]["efficiency"]
            self.assertEqual(block["req_mem_mb"], 131_072)
            self.assertNotIn("disk_write_bps", block)
            state = ps.load_state(Path(f"{target}.ema.json"))
            self.assertFalse(ps._efficiency_due(state, self.now + dt.timedelta(seconds=299)))
            target = Path(directory, "status2.json")
            code, stderr = TestMainInProcess().run_live(target, "scontrol-jobs.txt", "exit")
            self.assertEqual(code, 0, stderr)
            self.assertIn("scontrol --oneliner show job", stderr)
            block = json.loads(target.read_text())["jobs"][0]["efficiency"]
            self.assertEqual(block["rss_mb"], 1536)
            self.assertNotIn("req_mem_mb", block)

    def test_fixture_mode_loads_optional_efficiency_and_redacts_private_fields(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name in ("sinfo.txt", "squeue.txt", "scontrol-res.txt", "sacct.txt", "scontrol-jobs.txt", "sstat.txt"):
                (root / name).write_text(read_fixture(name))
            (root / "sinfo.txt").write_text(
                read_fixture("sinfo.txt").replace(
                    "Not responding", "GPU lost SECRET_SINFO [SECRET_OWNER@2026-10-05T10:00:00+00:00]",
                )
            )
            details = read_fixture("scontrol-nodes.txt").replace(
                "Reason=KernelPanic logged AllocMem=9000 during reboot",
                "Reason=GPU FELL OFF SECRET_NODE cmdline=SECRET_REASON AllocMem=9000 during reboot",
            ).replace("NodeName=n22 ", "NodeName=n22 Reason=maintenance SECRET_MAINT ")
            (root / "scontrol-nodes.txt").write_text(details)
            out = root / "status.json"
            argv = ["--from-fixture-dir", directory, "--out", str(out)]
            with (
                mock.patch.object(ps, "_timestamp", return_value=CENSUS_TIME),
                mock.patch.object(ps.subprocess, "run", side_effect=AssertionError("fixture contacted Slurm")),
            ):
                self.assertEqual(ps.main(argv), 0)
                self.assertEqual(json.loads(out.read_text())["jobs"][0]["efficiency"]["rss_mb"], 1536)
                self.assertEqual(ps.main([*argv, "--state", str(root / "sidecar.json")]), 0)
            published = out.read_text()
            self.assertNotRegex(published, r'"(?:args|process_name|cmdline|run_id)"|SECRET_|/private/')
            nodes = {node["name"]: node for node in json.loads(published)["nodes"]}
            self.assertEqual(nodes["n21"]["trend"]["hw_fault"], 1.0)
            self.assertEqual(nodes["n22"]["trend"]["hw_fault"], 0.0)
            self.assertEqual(nodes["n15"]["trend"]["hw_fault"], 0.0)
            self.assertIsNone(nodes["n21"]["mem_alloc_mb"])
            self.assertEqual(nodes["n31"]["reason"], "Hardware fault")
            self.assertEqual(nodes["n31"]["trend"]["down_since"], "2026-10-05T10:00:00+00:00")


class TestHelpers(unittest.TestCase):
    def test_memory_parsing(self):
        self.assertEqual(ps.parse_memory_mb("515000"), 515000)
        self.assertEqual(ps.parse_memory_mb("64000M"), 64000)
        self.assertIsNone(ps.parse_memory_mb("(null)"))
        self.assertIsNone(ps.parse_memory_mb("garbage"))

    def test_cpu_count_parsing(self):
        self.assertEqual(ps.parse_cpu_counts("16/40/8/64"), (16, 40, 64))
        self.assertEqual(ps.parse_cpu_counts("0/64/0/64"), (0, 64, 64))
        self.assertEqual(ps.parse_cpu_counts("bogus"), (None, None, None))

    def test_iso_conversion(self):
        converted = ps.to_iso8601("2026-10-05T14:30:00")
        self.assertIsNotNone(dt.datetime.fromisoformat(converted).utcoffset())
        self.assertEqual(ps.to_iso8601("N/A"), None)
        self.assertEqual(ps.to_iso8601("(null)"), None)
        self.assertEqual(ps.to_iso8601(""), None)
        self.assertEqual(ps.to_iso8601("not-a-time"), None)

    def test_iso_conversion_keeps_offset(self):
        self.assertEqual(ps.to_iso8601("2026-10-05T14:30:00+02:00"), "2026-10-05T14:30:00+02:00")


if __name__ == "__main__":
    unittest.main()
