"""Numerical and end-to-end proofs for the publisher's slow signals."""

from __future__ import annotations

import datetime as dt
import json
import math
from pathlib import Path
import random
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

FIXTURES = Path(__file__).resolve().parent / "fixtures"
if str(FIXTURES.parent.parent) not in sys.path:
    sys.path.insert(0, str(FIXTURES.parent.parent))

import publish_status as ps

CUTOFF = dt.datetime(2026, 12, 16, 12, tzinfo=dt.timezone.utc)
TAUS = (600, 1800, 86_400, 259_200)


def fixture(name):
    return (FIXTURES / name).read_text(encoding="utf-8")


def census(state, now=CUTOFF, *, nodes=None, jobs="", **kwargs):
    return ps.build_status(
        fixture("sinfo.txt") if nodes is None else nodes, jobs, "", state=state, now=now, **kwargs,
    )


def trend(status, name):
    return next(node for node in status["nodes"] if node["name"] == name).get("trend", {})


def telemetry_sample(name, stamp, *devices):
    return {
        "timestamp": stamp.isoformat(),
        "nodes": [{"node": name, "gpus": [{"index": i, **device} for i, device in enumerate(devices)]}],
    }


def read_json(path):
    return json.loads(path.read_text(encoding="utf-8"))


def publish(out, now=CUTOFF, *options):
    with (
        mock.patch.object(ps, "_timestamp", return_value=now.isoformat()),
        mock.patch.object(ps.subprocess, "run", side_effect=AssertionError("fixture contacted Slurm")),
    ):
        return ps.main(["--out", str(out), "--from-fixture-dir", str(FIXTURES), *options])


class TestEstimator(unittest.TestCase):
    def test_piecewise_constant_against_one_second_reference(self):
        for tau in TAUS:
            with self.subTest(tau=tau):
                rng = random.Random(33)
                ema = ps.Ema()
                num = wt = 0.0
                for _ in range(0, 5 * tau, 60):
                    x = rng.random()
                    ema.update(x, 60, tau)
                    for _ in range(60):
                        num += (x - num) / tau
                        wt += (1 - wt) / tau
                    if wt >= 0.26:
                        self.assertAlmostEqual(ema.value(), num / wt, delta=1e-3)
                self.assertAlmostEqual(ema.wt, wt, delta=1e-3)

    def test_random_backfill_intervals_against_midpoint_integral(self):
        cutoff = 1_800_000_000
        for tau in TAUS:
            with self.subTest(tau=tau):
                rng = random.Random(34)
                ema = ps.Ema()
                num = wt = 0.0
                for i in range(1, 9):
                    start = cutoff - i * tau // 4 + rng.randrange(tau // 10)
                    end = start + rng.randrange(tau // 12, tau // 8)
                    x = rng.random()
                    ema.kernel_add(x, start, end, cutoff, tau)
                    mass = math.fsum(math.exp((s + 0.5 - cutoff) / tau) for s in range(start, end)) / tau
                    num += x * mass
                    wt += mass
                self.assertAlmostEqual(ema.num, num, delta=1e-4)
                self.assertAlmostEqual(ema.wt, wt, delta=1e-4)
                self.assertAlmostEqual(ema.value(), num / wt, delta=1e-4)

    def test_warm_response_and_half_life(self):
        tau = 1800
        ema = ps.Ema(num=0.0, wt=1.0)
        half = tau * math.log(2)
        for change, expected in ((half, 0.5), (tau - half, 0.632)):
            for _ in range(2):  # Both parts of each hold must be within gap_max.
                ema.update(1.0, change / 2, tau)
            self.assertAlmostEqual(ema.value(), expected, delta=1e-3)

    def test_cold_start_uses_held_gpu_and_cpu_fractions(self):
        state = {}
        gpu = "n1|mix|gpu:a100:5|gpu:a100:3|8/24/0/32|1000|(null)|gpu"
        cpu = "cpu1|mix|(null)|(null)|8/24/0/32|1000|(null)|normal"
        for minute in (0, 8):
            status = census(state, CUTOFF + dt.timedelta(minutes=minute), nodes=f"{gpu}\n{cpu}")
            self.assertNotIn("trend", status["nodes"][0])
            self.assertNotIn("trend", status["nodes"][1])
        # The new readings start their hold now, not during the minute just integrated.
        status = census(state, CUTOFF + dt.timedelta(minutes=9), nodes=f"{gpu.replace('a100:3', 'a100:0')}\n{cpu}")
        self.assertEqual(trend(status, "n1")["duty_30m"], 0.6)
        self.assertEqual(trend(status, "cpu1")["duty_30m"], 0.25)

    def test_gap_forgets_without_inventing_observations(self):
        tau = 86_400
        ema = ps.Ema(num=0.6, wt=1.0)
        ema.update(0.6, 3 * 3600, tau)  # Below tau/2, but above the 2h cap.
        self.assertAlmostEqual(ema.wt, math.exp(-0.125))
        self.assertAlmostEqual(ema.value(), 0.6)
        ema.update(None, 3600, tau)  # Small gap with a missing source is still unobserved.
        self.assertAlmostEqual(ema.wt, math.exp(-1 / 6))
        ema.update(None, (1.38 - 1 / 6) * tau, tau)
        self.assertAlmostEqual(ema.value(), 0.6)
        ema.update(None, 0.02 * tau, tau)
        self.assertAlmostEqual(ema.wt, math.exp(-1.4))
        self.assertIsNone(ema.value())


class TestPublisherTrends(unittest.TestCase):
    def test_backfill_splits_gpu_allocations_clips_running_and_counts_idle(self):
        state = {}
        status = census(
            state, CUTOFF + dt.timedelta(hours=1), backfill_raw=fixture("sacct-9d.txt"),
            observed_at={"nodes": (CUTOFF + dt.timedelta(minutes=30)).isoformat(), "jobs": CUTOFF.isoformat()},
        )
        history = status["coverage"]["history"]
        self.assertEqual(history["status"], "complete")
        self.assertEqual(dt.datetime.fromisoformat(history["observed_at"]), CUTOFF)
        wt = 1 - math.exp(-3)
        older = math.exp(-2) - math.exp(-3)
        n16_num = 0.5 * older + 0.25 * (1 - math.exp(-2))
        self.assertEqual(trend(status, "n15")["duty_3d"], round(0.5 * older / wt, 3))
        self.assertEqual(trend(status, "n16")["duty_3d"], round(n16_num / wt, 3))
        self.assertEqual(trend(status, "n20")["duty_3d"], 0.0)  # AllocTRES has no gres/gpu.
        self.assertEqual(trend(status, "cpu1")["duty_3d"], 0.25)
        # The stored weight, unlike the normalized ratio, ages for the hour
        # between the accounting cutoff and the sidecar's timestamp.
        self.assertAlmostEqual(state["nodes"]["n16"]["duty_3d"][1], wt * math.exp(-1 / 72))

    def test_backfill_timeout_retries_then_skips_warm_history_until_stale(self):
        results = []

        def run(command, *, timeout, **kwargs):
            self.assertEqual(command[0], "sacct")
            self.assertEqual(timeout, 25)
            self.assertTrue({"--allusers", "--allocations", "-X", "--noheader", "--parsable2"} <= set(command))
            self.assertIn("now-9days", " ".join(command))
            self.assertIn("NodeList,Start,End,AllocTRES", " ".join(command))
            results.append(command)
            raw = fixture("sacct-9d.txt")
            if len(results) == 1:
                raise subprocess.TimeoutExpired(command, timeout, output=raw)
            return subprocess.CompletedProcess(command, 0, stdout=raw, stderr="")

        with (
            tempfile.TemporaryDirectory() as directory,
            mock.patch("shutil.which", return_value="/usr/bin/sacct"),
            mock.patch.object(ps.subprocess, "run", side_effect=run),
            mock.patch.object(ps, "collect_live", return_value=(fixture("sinfo.txt"), "", "", None, None, {})),
        ):
            out = Path(directory) / "status.json"
            for minutes, calls in ((0, 1), (10, 2), (70, 2), (440, 3)):
                now = CUTOFF + dt.timedelta(minutes=minutes)
                with self.subTest(minutes=minutes), mock.patch.object(ps, "_timestamp", return_value=now.isoformat()):
                    self.assertEqual(ps.main(["--out", str(out)]), 0)
                    self.assertEqual(len(results), calls)
                    status = read_json(out)
                    self.assertEqual(status["coverage"]["history"]["status"], "complete" if minutes else "unavailable")
                    self.assertEqual("duty_3d" in trend(status, "n16"), bool(minutes))
                    if minutes == 70:
                        # The one-hour incremental hold moves duty from .272 toward .5.
                        self.assertEqual(trend(status, "n16")["duty_3d"], 0.276)

    def test_down_reason_seed_persists_and_recovery_resets(self):
        state = {}
        seed = dt.datetime.fromisoformat("2026-12-15T08:02:11-05:00")
        node = "n1|{}|gpu:a100:4|gpu:a100:0|0/32/0/32|1000|maintenance|gpu"
        for minute, word in ((0, "drain"), (5, "down*"), (10, "fail"), (15, "idle*"), (20, "idle")):
            stamp = seed.astimezone().replace(tzinfo=None) if not minute else CUTOFF
            details = f"NodeName=n1 CPUs=32 Reason=maintenance [operator@{stamp.isoformat()}]"
            status = census(
                state, CUTOFF + dt.timedelta(minutes=minute), nodes=node.format(word), node_details_raw=details,
            )
            if word == "idle":
                self.assertNotIn("down_since", trend(status, "n1"))
            else:
                self.assertEqual(dt.datetime.fromisoformat(trend(status, "n1")["down_since"]), seed)
        now = CUTOFF + dt.timedelta(minutes=30)
        status = census(state, now, nodes=node.format("down"))
        self.assertEqual(dt.datetime.fromisoformat(trend(status, "n1")["down_since"]), now)
        first_sight = census({}, now, nodes=node.format("down"))
        self.assertEqual(dt.datetime.fromisoformat(trend(first_sight, "n1")["down_since"]), now)

    def test_queue_normalizes_typed_pending_requests_and_caps_input(self):
        nodes = "n1|mix|gpu:a100:24|gpu:a100:12|8/24/0/32|1000|(null)|gpu"
        for request, expected in ((4, 0.5), (30, 2.0)):
            with self.subTest(request=request):
                state = {}
                jobs = "\n".join(
                    f"{i}|alice|job|PENDING|0:00|1:00|1||Resources||gpu|gres/gpu:a100:{request}" for i in range(3)
                )
                jobs += "\n4|alice|job|RUNNING|0:01|1:00|1|n1|||gpu|gres/gpu:a100:40"
                first = census(state, nodes=nodes, jobs=jobs)
                self.assertNotIn("queue_10m", first.get("cluster_trend", {}))
                status = census(state, CUTOFF + dt.timedelta(minutes=3), nodes=nodes, jobs=jobs)
                self.assertEqual(status["cluster_trend"]["queue_10m"], expected)
                census(state, CUTOFF + dt.timedelta(minutes=6), nodes=nodes)
                status = census(state, CUTOFF + dt.timedelta(minutes=9), nodes=nodes)
                queued = (1 - math.exp(-0.6)) * math.exp(-0.3)
                self.assertEqual(status["cluster_trend"]["queue_10m"], round(expected * queued / (1 - math.exp(-0.9)), 3))

    def test_corrupt_unknown_version_or_skewed_sidecar_starts_cold(self):
        for defect in ("corrupt", "version", "clock skew"):
            with self.subTest(defect=defect), tempfile.TemporaryDirectory() as directory:
                out = Path(directory) / "status.json"
                state = out.with_name("test-state.json")
                options = ("--state", str(state))
                self.assertEqual(publish(out, CUTOFF, *options), 0)
                self.assertEqual(publish(out, CUTOFF + dt.timedelta(minutes=10), *options), 0)
                self.assertEqual(trend(read_json(out), "n16")["duty_30m"], 0.5)
                now = CUTOFF + dt.timedelta(minutes=20)
                if defect == "corrupt":
                    state.write_text('{"v":1,"nodes":', encoding="utf-8")
                elif defect == "version":
                    state.write_text(json.dumps({**read_json(state), "v": 123}), encoding="utf-8")
                else:
                    now = CUTOFF + dt.timedelta(minutes=5)
                self.assertEqual(publish(out, now, *options), 0)
                self.assertNotIn("duty_30m", trend(read_json(out), "n16"))
                self.assertEqual(read_json(state)["v"], 1)

    def test_missing_node_cannot_resume_its_old_hold(self):
        state = {}
        census(state)
        warm = census(state, CUTOFF + dt.timedelta(minutes=10))
        self.assertEqual(trend(warm, "n16")["duty_30m"], 0.5)
        without = "\n".join(line for line in fixture("sinfo.txt").splitlines() if not line.startswith("n16|"))
        census(state, CUTOFF + dt.timedelta(minutes=11), nodes=without)
        returned = census(state, CUTOFF + dt.timedelta(minutes=12))
        self.assertNotIn("duty_30m", trend(returned, "n16"))

    def test_writer_failure_preserves_previous_status_and_sidecar(self):
        dump = json.dump
        for marker in ("schema", "v"):
            with self.subTest(marker=marker), tempfile.TemporaryDirectory() as directory:
                out = Path(directory) / "status.json"
                state = out.with_name("test-state.json")
                options = ("--state", str(state))
                self.assertEqual(publish(out, CUTOFF, *options), 0)
                before = out.read_bytes(), state.read_bytes()

                def partial_write(value, stream, **kwargs):
                    if marker in value:
                        stream.write('{"incomplete":')
                        stream.flush()
                        raise OSError("disk full after partial JSON write")
                    return dump(value, stream, **kwargs)

                now = CUTOFF + dt.timedelta(minutes=10)
                with mock.patch.object(ps.json, "dump", side_effect=partial_write):
                    self.assertNotEqual(publish(out, now, *options), 0)
                self.assertEqual((out.read_bytes(), state.read_bytes()), before)
                self.assertEqual(set(out.parent.iterdir()), {out, state})
                self.assertEqual(publish(out, now, *options), 0)
                self.assertEqual(trend(read_json(out), "n16")["duty_30m"], 0.5)

    def test_golden_fixture_without_telemetry_preserves_schema_and_omits_metrics(self):
        with tempfile.TemporaryDirectory() as directory:
            out = Path(directory) / "status.json"
            state = out.with_name("test-state.json")
            self.assertEqual(publish(out, CUTOFF, "--state", str(state)), 0)
            status = read_json(out)
            self.assertEqual(status["schema"], "colby-gpu-status/1")
            self.assertEqual(status["coverage"]["telemetry"]["status"], "unavailable")
            self.assertEqual(trend(status, "n15")["duty_3d"], 0.045)
            for node in status["nodes"]:
                self.assertTrue({"wear_24h", "thermal_30m", "last_active_at"}.isdisjoint(node.get("trend", {})))

    def test_last_active_at_is_latest_observed_sample_where_any_gpu_is_active(self):
        telemetry = {"samples": [
            telemetry_sample("n16", CUTOFF, {"utilization_percent": 0}, {"utilization_percent": 5}),
            telemetry_sample("n16", CUTOFF + dt.timedelta(minutes=1), {"utilization_percent": 100}),
            telemetry_sample("n16", CUTOFF - dt.timedelta(minutes=20), {"utilization_percent": 80}),
        ]}
        status = census({}, telemetry=telemetry)
        self.assertEqual(trend(status, "n16")["last_active_at"], CUTOFF.isoformat())

    def test_last_active_at_ignores_reserved_idle_gpus_even_with_reported_power(self):
        nodes = "n15|reserved|gpu:h200:4|gpu:h200:4|0/64/0/64|515000|(null)|gpu"
        active_at = CUTOFF - dt.timedelta(hours=18)
        telemetry = {"samples": [
            telemetry_sample("n15", active_at, {"utilization_percent": 90}),
            telemetry_sample("n15", CUTOFF, *[{"utilization_percent": 0, "power_draw_watts": 160}] * 4),
        ]}
        state = {}
        for now in (CUTOFF, CUTOFF + dt.timedelta(minutes=1)):
            status = census(state, now, nodes=nodes, telemetry=telemetry)
            self.assertEqual(status["nodes"][0]["gpus_used"], 4)
            self.assertEqual(trend(status, "n15")["last_active_at"], active_at.isoformat())

    def test_last_active_at_is_omitted_when_history_never_shows_activity(self):
        telemetry = {"samples": [
            telemetry_sample("n15", CUTOFF, {"utilization_percent": 4.99, "power_draw_watts": 300}),
            telemetry_sample("n15", CUTOFF - dt.timedelta(minutes=10), {"power_draw_watts": 149.99}),
        ]}
        status = census({}, telemetry=telemetry)
        self.assertNotIn("last_active_at", trend(status, "n15"))

    def test_last_active_at_uses_board_power_when_utilization_is_missing(self):
        active_at = CUTOFF - dt.timedelta(minutes=10)
        telemetry = {"samples": [
            telemetry_sample("n15", active_at, {"utilization_percent": None, "power_draw_watts": 150}),
            telemetry_sample("n15", CUTOFF, {"power_draw_watts": 149.99}),
        ]}
        status = census({}, telemetry=telemetry)
        self.assertEqual(trend(status, "n15")["last_active_at"], active_at.isoformat())

    def test_last_active_at_uses_each_devices_model_on_mixed_nodes(self):
        nodes = "n1|mixed|gpu:a100:1,gpu:l4:1|gpu:l4:1|0/64/0/64|515000|(null)|gpu"
        active_at = CUTOFF - dt.timedelta(minutes=10)
        telemetry = {"samples": [
            telemetry_sample("n1", active_at, {"name": "NVIDIA L4", "power_draw_watts": 18}),
            telemetry_sample("n1", CUTOFF, {"power_draw_watts": 24}),
        ]}
        status = census({}, nodes=nodes, telemetry=telemetry)
        self.assertEqual(trend(status, "n1")["last_active_at"], active_at.isoformat())

    def test_power_uses_normalized_board_rating_or_temperature_alone(self):
        telemetry = {"samples": [
            {"timestamp": (CUTOFF - dt.timedelta(minutes=minutes)).isoformat(),
             "nodes": [{"node": "n16", "gpus": [{"index": 0, "utilization_percent": 5,
                                                 "temperature_celsius": 38, "power_draw_watts": 560}]}]}
            for minutes in (10, 0)
        ]}
        for model, expected in (("h200", 0.887), ("RTX-Pro_6000", 0.887), ("unknown", 0.06)):
            with self.subTest(model=model):
                nodes = f"n16|mixed|gpu:{model}:1|gpu:{model}:1|32/64/0/64|515000|(null)|gpu"
                status = census({}, nodes=nodes, telemetry=telemetry)
                self.assertEqual(trend(status, "n16")["thermal_30m"], expected)

    def test_telemetry_uses_all_samples_max_temperature_and_no_replay(self):
        with tempfile.TemporaryDirectory() as directory:
            out = Path(directory) / "status.json"
            state = out.with_name("status.json.ema.json")
            options = ("--telemetry", str(FIXTURES / "telemetry-samples.json"), "--anonymize-users")
            self.assertEqual(publish(out, CUTOFF, *options), 0)
            status = read_json(out)
            self.assertEqual(status["coverage"]["telemetry"]["status"], "partial")
            self.assertEqual(dt.datetime.fromisoformat(status["coverage"]["telemetry"]["observed_at"]), CUTOFF)
            # Durations before census in minutes. Utilization is averaged across devices;
            # a thermal gap over 15m excludes the first four intervals entirely.
            intervals = (
                (480, 360, 0.1), (360, 240, 0.3), (240, 120, 0.5),
                (120, 20, 0.7), (20, 10, 0.8), (10, 0, 0.9),
            )
            wear = sum(x * (math.exp(-end / 1440) - math.exp(-start / 1440)) for start, end, x in intervals)
            wear /= 1 - math.exp(-480 / 1440)
            thermal = (math.exp(-1 / 3) - math.exp(-2 / 3)) + 0.6 * (1 - math.exp(-1 / 3))
            thermal /= 1 - math.exp(-2 / 3)
            self.assertEqual(trend(status, "n16")["wear_24h"], round(wear, 3))
            self.assertEqual(trend(status, "n16")["thermal_30m"], round(thermal, 3))
            self.assertNotIn("wear_24h", trend(status, "n15"))
            previous_weight = read_json(state)["nodes"]["n16"]["wear_24h"][1]
            self.assertEqual(publish(out, CUTOFF + dt.timedelta(minutes=10), *options), 0)
            self.assertAlmostEqual(
                read_json(state)["nodes"]["n16"]["wear_24h"][1], previous_weight * math.exp(-10 / 1440),
            )
            self.assertEqual(trend(read_json(out), "n16")["wear_24h"], round(wear, 3))
            self.assertEqual(publish(out, CUTOFF + dt.timedelta(hours=6), "--state", str(state)), 0)
            status = read_json(out)
            self.assertEqual(status["coverage"]["telemetry"]["status"], "unavailable")
            self.assertTrue({"wear_24h", "thermal_30m"}.isdisjoint(trend(status, "n16")))
