"""Unit tests for scripts/laa/perf/metric_window.py (no private data or Bridge calls)."""

from __future__ import annotations

import datetime as dt
import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import metric_window as mw  # noqa: E402

JST = dt.timezone(dt.timedelta(hours=9))


def _epoch(iso_utc: str) -> int:
    return int(dt.datetime.fromisoformat(iso_utc.replace("Z", "+00:00")).timestamp())


def _daily_envelope(
    *,
    begin_utc: str,
    end_utc: str,
    received_at: str,
    meta_build: int,
    outer_build: int | None = None,
    fg: str = "10000 sec",
    bg: str = "2000 sec",
    cpu: str = "3000 sec",
    gpu: str = "12000 sec",
    peak_mem: str = "500000 kB",
    avg_susp_mem: str = "170000 kB",
    hang_key: str = "histogrammedAppHangTime",
    hang_buckets: dict | list | None = None,
    signpost_key: str = "histogrammedSignpostDurations",
    work_fmp_cpu: str = "500 ms",
    work_fmp_buckets: dict | None = None,
    includes_multiple: bool | None = None,
    device_type: str = "iPhone17,2",
    os_version: str = "iPhone OS 27.2.1 (24B156)",
    include_epoch_in_name: bool = True,
    file_hash: str = "abcdef012345",
) -> dict:
    b_dt = dt.datetime.fromisoformat(begin_utc.replace("Z", "+00:00"))
    e_dt = dt.datetime.fromisoformat(end_utc.replace("Z", "+00:00"))
    b_ep = int(b_dt.timestamp())
    e_ep = int(e_dt.timestamp())
    if hang_buckets is None:
        hang_buckets = {
            "0": {"bucketStart": "250 ms", "bucketEnd": "259 ms", "bucketCount": 10},
            "1": {"bucketStart": "320 ms", "bucketEnd": "329 ms", "bucketCount": 10},
            "2": {"bucketStart": "600 ms", "bucketEnd": "609 ms", "bucketCount": 2},
        }
    if work_fmp_buckets is None:
        work_fmp_buckets = {
            "0": {"bucketStart": "0 ms", "bucketEnd": "99 ms", "bucketCount": 20},
            "1": {"bucketStart": "100 ms", "bucketEnd": "199 ms", "bucketCount": 5},
        }
    payload: dict = {
        "appVersion": "0.1.15",
        "timeStampBegin": b_dt.astimezone(JST).strftime("%Y-%m-%d %H:%M:%S"),
        "timeStampEnd": e_dt.astimezone(JST).strftime("%Y-%m-%d %H:%M:%S"),
        "metaData": {
            "appBuildVersion": str(meta_build),
            "bundleIdentifier": "com.example.app",
            "deviceType": device_type,
            "osVersion": os_version,
            "platformArchitecture": "arm64e",
            "regionFormat": "JP",
        },
        "applicationTimeMetrics": {
            "cumulativeForegroundTime": fg,
            "cumulativeBackgroundTime": bg,
            "cumulativeBackgroundAudioTime": "10 sec",
        },
        "cpuMetrics": {
            "cumulativeCPUTime": cpu,
            "cumulativeCPUInstructions": "30000000000 kiloinstructions",
        },
        "gpuMetrics": {"cumulativeGPUTime": gpu},
        "memoryMetrics": {
            "peakMemoryUsage": peak_mem,
            "averageSuspendedMemory": {
                "averageValue": avg_susp_mem,
                "sampleCount": 120,
                "standardDeviation": 25000.0,
            },
        },
        "animationMetrics": {
            "hitchTimeRatio": "20 ms per s",
            "scrollHitchTimeRatio": "14 ms per s",
        },
        "diskIOMetrics": {"cumulativeLogicalWrites": "200000 kB"},
        "applicationResponsivenessMetrics": {
            hang_key: {"histogramNumBuckets": len(hang_buckets), "histogramValue": hang_buckets}
        },
        "signpostMetrics": [
            {
                "signpostCategory": "com.example.perf",
                "signpostName": "hortensia.work.fmp",
                "totalSignpostCount": sum(
                    b["bucketCount"]
                    for b in (work_fmp_buckets.values() if isinstance(work_fmp_buckets, dict) else work_fmp_buckets)
                ),
                "signpostIntervalData": {
                    "signpostCumulativeCPUTime": work_fmp_cpu,
                    "signpostAverageMemory": "200000 kB",
                    "signpostCumulativeLogicalWrites": "400 kB",
                    signpost_key: {
                        "histogramNumBuckets": len(work_fmp_buckets),
                        "histogramValue": work_fmp_buckets,
                    },
                },
            }
        ],
    }
    if includes_multiple is not None:
        payload["includesMultipleApplicationVersions"] = includes_multiple
    name = (
        f"metrics-{b_ep}-{e_ep}-{file_hash}.json"
        if include_epoch_in_name
        else "metrics-no-epoch.json"
    )
    return {
        "receivedAt": received_at,
        "deviceId": "dev_0000000000000001",
        "platform": "ios",
        "kind": "metrics",
        "appVersion": f"0.1.15 ({outer_build or meta_build})",
        "name": name,
        "payload": payload,
    }


def _telemetry_envelope(received_at: str, build: int, name: str = "metrics-ws-ring-v1.json") -> dict:
    return {
        "receivedAt": received_at,
        "deviceId": "dev_0000000000000001",
        "platform": "ios",
        "kind": "metrics",
        "appVersion": f"0.1.15 ({build})",
        "name": name,
        "payload": {"schema": 1, "events": []},
    }


def _instantaneous_disk_envelope(at_utc: str, received_at: str, build: int) -> dict:
    t = dt.datetime.fromisoformat(at_utc.replace("Z", "+00:00"))
    ep = int(t.timestamp())
    return {
        "receivedAt": received_at,
        "deviceId": "dev_0000000000000001",
        "platform": "ios",
        "kind": "metrics",
        "appVersion": f"0.1.15 ({build})",
        "name": f"metrics-{ep}-{ep}-112233445566.json",
        "payload": {
            "appVersion": "0.1.15",
            "timeStampBegin": t.astimezone(JST).strftime("%Y-%m-%d %H:%M:%S"),
            "timeStampEnd": t.astimezone(JST).strftime("%Y-%m-%d %H:%M:%S"),
            "metaData": {
                "appBuildVersion": str(build),
                "deviceType": "iPhone17,2",
                "osVersion": "iPhone OS 27.2.1 (24B156)",
            },
            "diskSpaceUsageMetrics": {
                "totalBinaryFileSize": "277000 kB",
                "totalDataFileSize": "240000 kB",
                "totalCacheFolderSize": "67000 kB",
            },
        },
    }


def _watchdog_diagnostic_envelope(at_utc: str, received_at: str, build: int) -> dict:
    t = dt.datetime.fromisoformat(at_utc.replace("Z", "+00:00"))
    ep = int(t.timestamp())
    return {
        "receivedAt": received_at,
        "deviceId": "dev_0000000000000001",
        "platform": "ios",
        "kind": "diagnostics",
        "appVersion": f"0.1.15 ({build})",
        "name": f"diagnostics-{ep}-{ep}-deadbeef1234.json",
        "payload": {
            "timeStampBegin": t.astimezone(JST).strftime("%Y-%m-%d %H:%M:%S"),
            "timeStampEnd": t.astimezone(JST).strftime("%Y-%m-%d %H:%M:%S"),
            "crashDiagnostics": [
                {
                    "version": "1.0.0",
                    "diagnosticMetaData": {
                        "appBuildVersion": str(build),
                        "appVersion": "0.1.15",
                        "deviceType": "iPhone17,2",
                        "osVersion": "iPhone OS 27.2.1 (24B156)",
                        "isTestFlightApp": True,
                        "exceptionType": 10,
                        "exceptionCode": 0,
                        "signal": 9,
                        "signpostData": [
                            {
                                "name": "hortensia.work.fmp",
                                "duration": "0.25 ms",
                                "beginTimeStamp": "2026-12-17 19:26:45",
                            }
                        ],
                        "terminationReason": (
                            "<RBSTerminateContext| domain:10 code:0x8BADF00D "
                            "explanation:[app<com.example.app>:1234] Failed to terminate gracefully after 5.0s\n"
                            "ProcessState: Running\n"
                            "WatchdogEvent: process-exit\n"
                            "WatchdogVisibility: Foreground\n"
                            "WatchdogCPUStatistics: (\n"
                            "\"Elapsed total CPU time (seconds): 18.660 (user 12.480, system 6.180), 52% CPU\",\n"
                            "\"Elapsed application CPU time (seconds): 5.965, 17% CPU\"\n"
                            ")\nThermalInfo: (\n\"Thermal State:   nominal\"\n)>"
                        ),
                    },
                    "callStackTree": {
                        "callStackPerThread": True,
                        "callStacks": [
                            {
                                "threadAttributed": True,
                                "callStackRootFrames": [
                                    {
                                        "binaryName": "AttributeGraph",
                                        "address": 7140827028,
                                        "subFrames": [
                                            {
                                                "binaryName": "SwiftUICore",
                                                "address": 7102974876,
                                                "subFrames": [],
                                            }
                                        ],
                                    }
                                ],
                            }
                        ],
                    },
                }
            ],
        },
    }


def _cpu_exception_envelope(at_utc: str, received_at: str, build: int) -> dict:
    t = dt.datetime.fromisoformat(at_utc.replace("Z", "+00:00"))
    ep = int(t.timestamp())
    return {
        "receivedAt": received_at,
        "deviceId": "dev_0000000000000001",
        "platform": "ios",
        "kind": "diagnostics",
        "appVersion": f"0.1.15 ({build})",
        "name": f"diagnostics-{ep}-{ep + 153}-cafe00001111.json",
        "payload": {
            "timeStampBegin": t.astimezone(JST).strftime("%Y-%m-%d %H:%M:%S"),
            "timeStampEnd": (t + dt.timedelta(seconds=153)).astimezone(JST).strftime("%Y-%m-%d %H:%M:%S"),
            "cpuExceptionDiagnostics": [
                {
                    "diagnosticMetaData": {
                        "appBuildVersion": str(build),
                        "deviceType": "iPhone17,2",
                        "osVersion": "iPhone OS 27.2.1 (24B156)",
                        "totalCPUTime": "90 sec",
                        "totalSampledTime": "153 sec",
                    }
                }
            ],
        },
    }


class UnitParsingTests(unittest.TestCase):
    def test_duration_and_storage_units_and_rejections(self) -> None:
        self.assertAlmostEqual(mw.parse_duration_seconds("250 ms"), 0.25)
        self.assertAlmostEqual(mw.parse_duration_seconds("2 min"), 120.0)
        self.assertAlmostEqual(mw.parse_duration_seconds("1.5 hr"), 5400.0)
        self.assertAlmostEqual(mw.parse_duration_seconds("500 µs"), 0.0005)
        self.assertAlmostEqual(mw.parse_duration_ms("2.5 sec"), 2500.0)
        self.assertAlmostEqual(mw.parse_storage_kb("534722 kB"), 534722.0)
        self.assertAlmostEqual(mw.parse_storage_kb("12 MB"), 12000.0)
        self.assertAlmostEqual(mw.parse_storage_kb("1 GiB"), 1_073_741.824)
        self.assertAlmostEqual(mw.parse_storage_kb("500 B"), 0.5)
        self.assertAlmostEqual(mw.parse_kiloinstructions("1000 instructions"), 1.0)
        self.assertAlmostEqual(mw.parse_hitch_ratio_ms_per_s("14 ms per s"), 14.0)

        # Strict rejection of locale commas, unknown units, booleans, negative, NaN.
        for bad in ("10,5 sec", "1,500 kB", "3 parsecs", "-5 sec", "NaN sec", True, None, ""):
            self.assertIsNone(mw.parse_duration_seconds(bad))
        for bad in ("1,500 kB", "12abc kB", "-1 MB", False, None):
            self.assertIsNone(mw.parse_storage_kb(bad))

    def test_build_number_extraction(self) -> None:
        self.assertEqual(mw.parse_build_number("2612161409"), 2612161409)
        self.assertEqual(mw.parse_build_number("0.1.15 (2612161409)"), 2612161409)
        self.assertIsNone(mw.parse_build_number("0.1.15"))
        self.assertIsNone(mw.parse_build_number(True))


class MetricWindowValidationTests(unittest.TestCase):
    def _write(self, folder: Path, name: str, obj: dict) -> Path:
        p = folder / name
        p.write_text(json.dumps(obj), encoding="utf-8")
        return p

    def test_missing_window_remains_explicitly_pending_even_with_good_signposts(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self._write(
                root,
                "baseline.json",
                _daily_envelope(
                    begin_utc="2026-12-14T15:00:00Z",
                    end_utc="2026-12-15T15:00:00Z",
                    received_at="2026-12-15T18:30:33Z",
                    meta_build=2612151330,
                    outer_build=2612151446,
                    fg="11210 sec",
                    cpu="4317 sec",
                    gpu="14991 sec",
                    peak_mem="534722 kB",
                ),
            )
            self._write(
                root,
                "mixed.json",
                _daily_envelope(
                    begin_utc="2026-12-15T15:00:00Z",
                    end_utc="2026-12-16T15:00:00Z",
                    received_at="2026-12-16T17:39:00Z",
                    meta_build=2612160528,
                    fg="11905 sec",
                    cpu="3706 sec",
                    gpu="20222 sec",
                    peak_mem="594355 kB",
                ),
            )
            # Good supplemental signposts on Dec 17 must NEVER turn missing daily payload into a pass.
            sp = root / "signposts.jsonl"
            sp.write_text(
                json.dumps(
                    {
                        "ts": "2026-12-17T08:00:00Z",
                        "platform": "ios",
                        "surface": "hortensia.work.fmp",
                        "duration_ms": 0.4,
                        "outcome": "ok",
                    }
                )
                + "\n",
                encoding="utf-8",
            )
            rep = mw.analyze_reports(
                root,
                min_build=2612161409,
                baseline_id="baseline.json",
                mixed_id="mixed.json",
                signposts_path=sp,
                now_utc=dt.datetime(2026, 12, 17, 23, 30, tzinfo=dt.timezone.utc),
            )
            self.assertEqual(rep["verdict"], "pending")
            self.assertFalse(rep["a11_pass"])
            self.assertIsNone(rep["qualifying_candidate"])
            self.assertFalse(rep["supplemental_signposts"]["can_establish_daily_pass"])
            # Exact JST offset recovery and foreground-normalized ratios verified.
            self.assertEqual(rep["baseline"]["interval"]["tz_offset"], "+09:00")
            self.assertAlmostEqual(rep["baseline"]["metrics"]["gpu_per_fg"], 1.3373, places=4)
            self.assertAlmostEqual(rep["prior_mixed"]["metrics"]["gpu_per_fg"], 1.6986, places=4)
            self.assertAlmostEqual(rep["prior_mixed_deltas_vs_baseline"]["gpu_per_fg_pct"], 27.02, places=1)

    def test_instantaneous_disk_payload_is_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self._write(
                root,
                "baseline.json",
                _daily_envelope(
                    begin_utc="2026-12-14T15:00:00Z",
                    end_utc="2026-12-15T15:00:00Z",
                    received_at="2026-12-15T18:30:33Z",
                    meta_build=2612151330,
                ),
            )
            self._write(
                root,
                "disk_post.json",
                _instantaneous_disk_envelope(
                    at_utc="2026-12-17T13:48:23Z",
                    received_at="2026-12-17T16:00:00Z",
                    build=2612171116,
                ),
            )
            rep = mw.analyze_reports(root, min_build=2612161409, baseline_id="baseline.json")
            self.assertEqual(rep["verdict"], "pending")
            self.assertFalse(rep["a11_pass"])
            self.assertEqual(rep["inventory"]["instantaneous_payloads"], 1)
            self.assertEqual(rep["inventory"]["qualifying_pure_windows"], 0)

    def test_mixed_window_detected_via_in_window_telemetry_and_carryover_and_flag(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self._write(
                root,
                "baseline.json",
                _daily_envelope(
                    begin_utc="2026-12-14T15:00:00Z",
                    end_utc="2026-12-15T15:00:00Z",
                    received_at="2026-12-15T18:30:33Z",
                    meta_build=2612151330,
                ),
            )
            # Dec 17 daily payload reports meta_build=2612171116 (>= 2612161409),
            # BUT build 2612160528 was still active at 2026-12-16T17:39:00Z (02:39 JST Dec 17)!
            self._write(
                root,
                "pre_cutoff_telem.json",
                _telemetry_envelope("2026-12-16T17:39:00Z", build=2612160528),
            )
            self._write(
                root,
                "post_cutoff_telem.json",
                _telemetry_envelope("2026-12-16T17:49:36Z", build=2612161409),
            )
            self._write(
                root,
                "dec17_daily.json",
                _daily_envelope(
                    begin_utc="2026-12-16T15:00:00Z",
                    end_utc="2026-12-17T15:00:00Z",
                    received_at="2026-12-17T21:36:36Z",
                    meta_build=2612171116,
                    gpu="9000 sec",
                ),
            )
            rep = mw.analyze_reports(root, min_build=2612161409, baseline_id="baseline.json")
            self.assertEqual(rep["verdict"], "pending")
            self.assertFalse(rep["a11_pass"])
            self.assertEqual(len(rep["rejected_post_baseline_daily_windows"]), 1)
            attr = rep["rejected_post_baseline_daily_windows"][0]["build_attribution"]
            self.assertEqual(attr["status"], "mixed_pre_cutoff")
            self.assertEqual(attr["pre_cutoff_builds_in_window"], [2612160528])

        # Also verify includesMultipleApplicationVersions=True without carryover proof is rejected.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self._write(
                root,
                "multi_unverified.json",
                _daily_envelope(
                    begin_utc="2026-12-17T15:00:00Z",
                    end_utc="2026-12-18T15:00:00Z",
                    received_at="2026-12-18T18:00:00Z",
                    meta_build=2612171957,
                    includes_multiple=True,
                ),
            )
            rep = mw.analyze_reports(root, min_build=2612161409)
            self.assertEqual(rep["verdict"], "pending")
            self.assertEqual(
                rep["all_daily_windows"][0]["build_attribution"]["status"],
                "mixed_unverified_versions",
            )

    def test_duplicate_windows_are_deduplicated_deterministically(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            env1 = _daily_envelope(
                begin_utc="2026-12-17T15:00:00Z",
                end_utc="2026-12-18T15:00:00Z",
                received_at="2026-12-18T17:30:00Z",
                meta_build=2612171957,
                file_hash="aaaaaaaaaaaa",
            )
            env2 = _daily_envelope(
                begin_utc="2026-12-17T15:00:00Z",
                end_utc="2026-12-18T15:00:00Z",
                received_at="2026-12-18T18:30:00Z",
                meta_build=2612171957,
                file_hash="bbbbbbbbbbbb",
            )
            self._write(root, "dup_a.json", env1)
            self._write(root, "dup_b.json", env2)
            rep = mw.analyze_reports(root, min_build=2612161409)
            self.assertEqual(rep["inventory"]["daily_valid_windows"], 1)
            self.assertEqual(rep["inventory"]["duplicate_windows"], 1)
            self.assertEqual(rep["duplicate_windows"][0]["kept_file_id"], "dup_a.json")
            self.assertEqual(rep["duplicate_windows"][0]["duplicate_file_id"], "dup_b.json")

    def test_partial_and_zero_foreground_and_short_foreground_windows_are_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            # 6-hour partial window
            self._write(
                root,
                "partial_6h.json",
                _daily_envelope(
                    begin_utc="2026-12-17T15:00:00Z",
                    end_utc="2026-12-17T21:00:00Z",
                    received_at="2026-12-17T22:00:00Z",
                    meta_build=2612171957,
                ),
            )
            # 24h window with 0 sec foreground
            self._write(
                root,
                "zero_fg.json",
                _daily_envelope(
                    begin_utc="2026-12-18T15:00:00Z",
                    end_utc="2026-12-19T15:00:00Z",
                    received_at="2026-12-19T17:00:00Z",
                    meta_build=2612171957,
                    fg="0 sec",
                ),
            )
            # 24h window with 15 sec foreground (< 60s min sample)
            self._write(
                root,
                "short_fg.json",
                _daily_envelope(
                    begin_utc="2026-12-19T15:00:00Z",
                    end_utc="2026-12-20T15:00:00Z",
                    received_at="2026-12-20T17:00:00Z",
                    meta_build=2612171957,
                    fg="15 sec",
                ),
            )
            # 24h window with malformed locale unit
            self._write(
                root,
                "bad_unit.json",
                _daily_envelope(
                    begin_utc="2026-12-20T15:00:00Z",
                    end_utc="2026-12-21T15:00:00Z",
                    received_at="2026-12-21T17:00:00Z",
                    meta_build=2612171957,
                    gpu="12,500 sec",
                ),
            )
            rep = mw.analyze_reports(root, min_build=2612161409)
            self.assertEqual(rep["verdict"], "pending")
            self.assertFalse(rep["a11_pass"])
            self.assertEqual(rep["inventory"]["daily_valid_windows"], 0)
            self.assertEqual(rep["inventory"]["partial_or_invalid_windows"], 4)
            by_id = {r["file_id"]: r for r in rep["partial_or_invalid_windows"]}
            self.assertEqual(by_id["partial_6h.json"]["window_class"], "partial")
            self.assertEqual(by_id["zero_fg.json"]["window_class"], "invalid_foreground")
            self.assertEqual(by_id["short_fg.json"]["window_class"], "invalid_foreground")
            self.assertEqual(by_id["bad_unit.json"]["window_class"], "incomplete_or_invalid_units")

    def test_watchdog_recorded_separately_and_sanitized(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self._write(
                root,
                "wd.json",
                _watchdog_diagnostic_envelope(
                    at_utc="2026-12-17T10:27:09Z",
                    received_at="2026-12-17T10:27:13Z",
                    build=2612171116,
                ),
            )
            self._write(
                root,
                "cpu_exc.json",
                _cpu_exception_envelope(
                    at_utc="2026-12-15T23:21:02Z",
                    received_at="2026-12-15T23:23:40Z",
                    build=2612151446,
                ),
            )
            rep = mw.analyze_reports(root, min_build=2612161409)
            self.assertEqual(
                rep["diagnostics"]["totals_by_type"],
                {"cpu_exception": 1, "watchdog_process_exit": 1},
            )
            self.assertEqual(len(rep["watchdog_evidence"]), 1)
            wd = rep["watchdog_evidence"][0]
            self.assertEqual(wd["build"], 2612171116)
            self.assertEqual(wd["diagnostic_type"], "watchdog_process_exit")
            self.assertEqual(wd["watchdog"]["termination_code"], "0x8BADF00D")
            self.assertEqual(wd["watchdog"]["watchdog_event"], "process-exit")
            self.assertEqual(wd["watchdog"]["watchdog_visibility"], "Foreground")
            self.assertEqual(
                wd["stack_summary"]["attributed_top_binaries"],
                {"AttributeGraph": 1, "SwiftUICore": 1},
            )
            # Ensure no raw memory address leaked into sanitized output.
            serialized = json.dumps(rep)
            self.assertNotIn("7140827028", serialized)
            self.assertNotIn("7102974876", serialized)

    def test_platform_isolation_excludes_mac_catalyst_from_ios(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self._write(
                root,
                "mac_daily.json",
                _daily_envelope(
                    begin_utc="2026-12-17T15:00:00Z",
                    end_utc="2026-12-18T15:00:00Z",
                    received_at="2026-12-18T13:21:00Z",
                    meta_build=2612172131,
                    device_type="Mac18,5",
                    os_version="macOS 27.3 (26C5047e)",
                ),
            )
            mac_diag = _watchdog_diagnostic_envelope(
                at_utc="2026-12-17T10:27:09Z",
                received_at="2026-12-17T10:27:13Z",
                build=2612172131,
            )
            mac_diag["payload"]["crashDiagnostics"][0]["diagnosticMetaData"]["deviceType"] = "Mac18,5"
            mac_diag["payload"]["crashDiagnostics"][0]["diagnosticMetaData"]["osVersion"] = "macOS 27.3 (26C5047e)"
            self._write(root, "mac_diag.json", mac_diag)
            rep = mw.analyze_reports(root, min_build=2612161409, platform="ios")
            self.assertEqual(rep["verdict"], "pending")
            self.assertEqual(rep["inventory"]["daily_valid_windows"], 0)
            self.assertEqual(rep["inventory"]["diagnostic_payloads"], 0)
            self.assertEqual(rep["inventory"]["other_platform_skipped"], 2)

    def test_epoch_json_duration_mismatch_is_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            env = _daily_envelope(
                begin_utc="2026-12-17T15:00:00Z",
                end_utc="2026-12-18T15:00:00Z",
                received_at="2026-12-18T17:30:00Z",
                meta_build=2612171957,
            )
            # Corrupt JSON end timestamp to claim only 2 hours while filename claims 24 hours.
            env["payload"]["timeStampEnd"] = "2026-12-18 02:00:00"
            self._write(root, "mismatch.json", env)
            rep = mw.analyze_reports(root, min_build=2612161409)
            self.assertEqual(rep["verdict"], "pending")
            self.assertEqual(rep["inventory"]["daily_valid_windows"], 0)
            self.assertEqual(rep["inventory"]["partial_or_invalid_windows"], 1)
            self.assertIn(
                "epoch_json_duration_mismatch",
                rep["partial_or_invalid_windows"][0]["rejection_reasons"],
            )

    def test_parent_directory_scopes_sightings_by_device(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            iphone_dir = root / "dev_0000000000000001"
            mac_dir = root / "dev_0000000000000002"
            iphone_dir.mkdir()
            mac_dir.mkdir()
            self._write(
                iphone_dir,
                "baseline.json",
                _daily_envelope(
                    begin_utc="2026-12-14T15:00:00Z",
                    end_utc="2026-12-15T15:00:00Z",
                    received_at="2026-12-15T18:30:33Z",
                    meta_build=2612151330,
                ),
            )
            self._write(iphone_dir, "carry.json", _telemetry_envelope("2026-12-17T11:57:54Z", build=2612171116))
            self._write(
                iphone_dir,
                "pure.json",
                _daily_envelope(
                    begin_utc="2026-12-17T15:00:00Z",
                    end_utc="2026-12-18T15:00:00Z",
                    received_at="2026-12-18T17:40:00Z",
                    meta_build=2612171957,
                ),
            )
            # Another device (Mac Catalyst with outer platform="ios" and old build) must NOT contaminate iPhone's window.
            mac_telem = _telemetry_envelope("2026-12-17T20:00:00Z", build=2612150000)
            mac_telem["deviceId"] = "dev_0000000000000002"
            self._write(mac_dir, "mac_telem.json", mac_telem)

            rep = mw.analyze_reports(root, min_build=2612161409, baseline_id="baseline.json", platform="ios")
            self.assertEqual(rep["verdict"], "pass")
            self.assertTrue(rep["a11_pass"])
            self.assertNotIn("dev_0000000000000001", json.dumps(rep))
            self.assertNotIn("dev_0000000000000002", json.dumps(rep))

    def test_post_cutoff_cpu_exception_fails_even_if_daily_metrics_pass(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self._write(
                root,
                "baseline.json",
                _daily_envelope(
                    begin_utc="2026-12-14T15:00:00Z",
                    end_utc="2026-12-15T15:00:00Z",
                    received_at="2026-12-15T18:30:33Z",
                    meta_build=2612151330,
                ),
            )
            self._write(root, "carry.json", _telemetry_envelope("2026-12-17T11:57:54Z", build=2612171116))
            self._write(
                root,
                "pure.json",
                _daily_envelope(
                    begin_utc="2026-12-17T15:00:00Z",
                    end_utc="2026-12-18T15:00:00Z",
                    received_at="2026-12-18T17:40:00Z",
                    meta_build=2612171957,
                ),
            )
            self._write(
                root,
                "cpu_exc_post.json",
                _cpu_exception_envelope(
                    at_utc="2026-12-18T02:00:00Z",
                    received_at="2026-12-18T02:05:00Z",
                    build=2612171957,
                ),
            )
            rep = mw.analyze_reports(root, min_build=2612161409, baseline_id="baseline.json")
            self.assertEqual(rep["verdict"], "regression")
            self.assertFalse(rep["a11_pass"])
            reg_metrics = {r["metric"] for r in rep["candidate_evaluation"]["regressions"]}
            self.assertIn("post_cutoff_cpu_or_hang_diagnostics", reg_metrics)

    def test_qualifying_pure_24h_pass_and_regression_verdicts_and_cli(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self._write(
                root,
                "baseline.json",
                _daily_envelope(
                    begin_utc="2026-12-14T15:00:00Z",
                    end_utc="2026-12-15T15:00:00Z",
                    received_at="2026-12-15T18:30:33Z",
                    meta_build=2612151330,
                    fg="11210 sec",
                    cpu="4317 sec",
                    gpu="14991 sec",
                    peak_mem="534722 kB",
                ),
            )
            # Carryover sighting proves device entered Dec 18 already on >= 2612161409.
            self._write(root, "carry.json", _telemetry_envelope("2026-12-17T11:57:54Z", build=2612171116))
            self._write(root, "in_win.json", _telemetry_envelope("2026-12-17T21:36:36Z", build=2612171122))
            # Qualifying pure 24h daily payload using alternate hang key + array buckets + singular signpost key.
            self._write(
                root,
                "pure_pass.json",
                _daily_envelope(
                    begin_utc="2026-12-17T15:00:00Z",
                    end_utc="2026-12-18T15:00:00Z",
                    received_at="2026-12-18T17:40:00Z",
                    meta_build=2612171957,
                    fg="12000 sec",
                    cpu="3500 sec",
                    gpu="12000 sec",
                    peak_mem="490000 kB",
                    hang_key="histogrammedApplicationHangTime",
                    hang_buckets=[
                        {"bucketStart": "250 ms", "bucketEnd": "259 ms", "bucketCount": 12},
                        {"bucketStart": "320 ms", "bucketEnd": "329 ms", "bucketCount": 8},
                    ],
                    signpost_key="histogrammedSignpostDuration",
                    includes_multiple=True,
                ),
            )
            json_out = root / "out" / "comparison.json"
            md_out = root / "out" / "comparison.md"
            wd_out = root / "out" / "watchdog.json"
            rc = mw.main(
                [
                    "--reports-dir",
                    str(root),
                    "--min-build",
                    "2612161409",
                    "--baseline",
                    "baseline.json",
                    "--json-out",
                    str(json_out),
                    "--md-out",
                    str(md_out),
                    "--watchdog-out",
                    str(wd_out),
                ]
            )
            self.assertEqual(rc, 0)
            rep = json.loads(json_out.read_text(encoding="utf-8"))
            self.assertEqual(rep["verdict"], "pass")
            self.assertTrue(rep["a11_pass"])
            self.assertEqual(
                rep["qualifying_candidate"]["build_attribution"]["status"],
                "pure_post_cutoff_multi_build",
            )
            self.assertEqual(rep["qualifying_candidate"]["metrics"]["hangs"]["total"], 20)
            self.assertTrue(md_out.is_file() and wd_out.is_file())

            # Now replace candidate with persistent GPU/memory/hang regression -> verdict == "regression".
            self._write(
                root,
                "pure_pass.json",
                _daily_envelope(
                    begin_utc="2026-12-17T15:00:00Z",
                    end_utc="2026-12-18T15:00:00Z",
                    received_at="2026-12-18T17:40:00Z",
                    meta_build=2612171957,
                    fg="12000 sec",
                    cpu="3500 sec",
                    gpu="21000 sec",  # gpu/fg = 1.75 (+30.9% vs 1.3373)
                    peak_mem="610000 kB",  # +14.1%
                    hang_buckets={
                        "0": {"bucketStart": "250 ms", "bucketEnd": "259 ms", "bucketCount": 10},
                        "1": {"bucketStart": "3480 ms", "bucketEnd": "3489 ms", "bucketCount": 1},
                    },
                    work_fmp_buckets={
                        "0": {"bucketStart": "0 ms", "bucketEnd": "99 ms", "bucketCount": 10},
                        "1": {"bucketStart": "2100 ms", "bucketEnd": "2199 ms", "bucketCount": 1},
                    },
                ),
            )
            rep_reg = mw.analyze_reports(root, min_build=2612161409, baseline_id="baseline.json")
            self.assertEqual(rep_reg["verdict"], "regression")
            self.assertFalse(rep_reg["a11_pass"])
            reg_metrics = {r["metric"] for r in rep_reg["candidate_evaluation"]["regressions"]}
            self.assertEqual(
                reg_metrics,
                {"gpu_per_fg", "peak_memory_kb", "hangs_ge_2000ms", "work_fmp_ge_500ms"},
            )


if __name__ == "__main__":
    unittest.main()
