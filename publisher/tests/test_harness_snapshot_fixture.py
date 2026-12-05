"""Reproduce the Swift local snapshot fixture from offline scontrol stdout.

Run this file directly to check the fixture, or pass --regenerate to update it.
Use a sibling ml-experiment-harness checkout or set MLEH_HARNESS_CHECKOUT.
"""
from __future__ import annotations

import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

TESTS_DIR = Path(__file__).resolve().parent
APP_ROOT = TESTS_DIR.parent.parent
HARNESS_CHECKOUT = os.environ.get("MLEH_HARNESS_CHECKOUT")
HARNESS_SOURCE = Path(HARNESS_CHECKOUT or APP_ROOT.with_name("ml-experiment-harness")).expanduser() / "packages/harness/src"
SCONTROL_FIXTURE = TESTS_DIR / "fixtures/harness-scontrol-nodes.txt"
SWIFT_FIXTURE = APP_ROOT / "Tests/ColbyGPUClusterTests/Resources/harness-status.json"


def generated_snapshot() -> bytes:
    if not HARNESS_SOURCE.is_dir():
        raise FileNotFoundError(f"Missing harness source at {HARNESS_SOURCE}; set MLEH_HARNESS_CHECKOUT")
    with mock.patch.object(sys, "path", [str(HARNESS_SOURCE), *sys.path]):
        from ml_experiment_harness.providers.colby.cluster_snapshot import publish_cluster_snapshot
        from ml_experiment_harness.providers.colby.diagnostics import collect_watch_nodes
        from ml_experiment_harness.providers.colby.gpu_catalog import GPU_CATALOG_ENV, default_gpu_catalog_path

    def fixture_runner(argv):
        if tuple(argv) == ("scontrol", "show", "nodes", "-o"):
            return 0, SCONTROL_FIXTURE.read_text(encoding="utf-8"), ""
        if tuple(argv) == ("scontrol", "show", "config"):
            return 0, "GresTypes=gpu\n", ""
        if tuple(argv) == ("scontrol", "show", "partition", "-o"):
            return 0, "PartitionName=gpu Nodes=n[1-12] State=UP\n", ""
        raise AssertionError(f"Unexpected command: {argv!r}")

    with mock.patch.dict(os.environ, {GPU_CATALOG_ENV: str(default_gpu_catalog_path())}):
        # The real board-watch collector calls topology.parse_node_topology and
        # projects those rows to the private publisher's node contract.
        collected = collect_watch_nodes(fixture_runner)
    nodes = collected["nodes"] if isinstance(collected, dict) else collected
    fingerprint = collected.get("topology_fingerprint") if isinstance(collected, dict) else None
    with tempfile.TemporaryDirectory(prefix="harness-fixture-") as root:
        publish_cluster_snapshot(
            observed_at="2026-12-05T14:00:00Z", nodes=nodes, jobs=[], leases=[],
            jobs_scope="owned_queue", incomplete=[], topology_fingerprint=fingerprint,
            env={"MLEH_CLUSTER_STATUS_ROOT": root},
        )
        return (Path(root) / "cluster-status.json").read_bytes()


class TestHarnessSnapshotFixture(unittest.TestCase):
    @unittest.skipUnless(HARNESS_CHECKOUT or HARNESS_SOURCE.is_dir(), "requires a harness checkout")
    def test_checked_snapshot_matches_real_harness_output(self):
        self.assertEqual(
            SWIFT_FIXTURE.read_bytes(), generated_snapshot(),
            "Fixture drift: run publisher/tests/test_harness_snapshot_fixture.py --regenerate with Python.",
        )


if __name__ == "__main__":
    if sys.argv[1:] == ["--regenerate"]:
        SWIFT_FIXTURE.write_bytes(generated_snapshot())
    else:
        unittest.main()
