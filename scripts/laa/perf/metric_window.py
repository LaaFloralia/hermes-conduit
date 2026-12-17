#!/usr/bin/env python3
"""Deterministic MetricKit 24-hour daily-window validator and comparator.

Reads local MetricKit device-report envelopes (or raw MXMetricPayload /
MXDiagnosticPayload JSON files), validates 24-hour intervals, build attribution,
positive foreground duration, strict measurement units, hang histograms,
signpost counts/durations, and diagnostic/watchdog separation.

Security & privacy contract:
- Read-only against device reports and signpost JSONL logs.
- Only allowlisted numeric metrics, bucket bounds, timestamps, build numbers,
  diagnostic classifications, and binary-name summaries are emitted.
- Raw payloads, raw call stacks, hex addresses, tokens, and free-text outside
  sanitized termination summaries are never copied into output artifacts.
- Missing, instantaneous, partial, duplicate, non-positive foreground, or mixed
  pre-cutoff windows NEVER produce a synthetic pass.
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import math
import re
import sys
from collections import Counter, defaultdict
from pathlib import Path
from typing import Any

DAILY_MIN_SECONDS = 23 * 3600  # 82,800s (allows 1h DST transition)
DAILY_MAX_SECONDS = 25 * 3600  # 90,000s (allows 1h DST transition)
INSTANTANEOUS_MAX_SECONDS = 60.0
DEFAULT_MIN_FOREGROUND_SECONDS = 60.0
CARRYOVER_LOOKBACK_SECONDS = 7 * 86400

_NAME_EPOCH_RE = re.compile(
    r"^(metrics|diagnostics)-(\d{9,12})-(\d{9,12})-([0-9a-fA-F]+)\.json$"
)
_STRICT_NUMBER_RE = re.compile(
    r"^[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?$"
)
_BUILD_IN_PARENS_RE = re.compile(r"\((\d+)\)")
_PURE_DIGITS_RE = re.compile(r"^\d+$")
_TZ_OFFSET_RE = re.compile(r"^([+-])(\d{2}):?(\d{2})$")

_DURATION_FACTORS_SEC = {
    "": 1.0,
    "s": 1.0,
    "sec": 1.0,
    "secs": 1.0,
    "second": 1.0,
    "seconds": 1.0,
    "ms": 1e-3,
    "msec": 1e-3,
    "millisecond": 1e-3,
    "milliseconds": 1e-3,
    "us": 1e-6,
    "µs": 1e-6,
    "μs": 1e-6,
    "usec": 1e-6,
    "microsecond": 1e-6,
    "microseconds": 1e-6,
    "min": 60.0,
    "mins": 60.0,
    "minute": 60.0,
    "minutes": 60.0,
    "h": 3600.0,
    "hr": 3600.0,
    "hrs": 3600.0,
    "hour": 3600.0,
    "hours": 3600.0,
}

# MetricKit uses Apple's UnitInformationStorage (decimal SI: 1 kB = 1,000 B).
_STORAGE_FACTORS_KB = {
    "b": 1e-3,
    "byte": 1e-3,
    "bytes": 1e-3,
    "kb": 1.0,
    "mb": 1_000.0,
    "gb": 1_000_000.0,
    "tb": 1_000_000_000.0,
    "kib": 1.024,
    "mib": 1_048.576,
    "gib": 1_073_741.824,
    "tib": 1_099_511_627.776,
}

_KI_FACTORS = {
    "kiloinstructions": 1.0,
    "kiloinstruction": 1.0,
    "ki": 1.0,
    "instructions": 1e-3,
    "instruction": 1e-3,
}

_DAILY_SECTION_KEYS = (
    "applicationTimeMetrics",
    "cpuMetrics",
    "gpuMetrics",
    "memoryMetrics",
    "applicationResponsivenessMetrics",
)

_DIAGNOSTIC_LIST_KEYS = (
    "crashDiagnostics",
    "hangDiagnostics",
    "cpuExceptionDiagnostics",
    "diskWriteExceptionDiagnostics",
    "appLaunchDiagnostics",
)


def parse_tz_offset(spec: str | None) -> dt.timezone:
    """Parse timezone offset string ('UTC', 'Z', '+09:00', '+0900', '-07:00')."""
    if not spec or spec.strip().upper() in ("UTC", "Z"):
        return dt.timezone.utc
    m = _TZ_OFFSET_RE.match(spec.strip())
    if not m:
        raise ValueError(f"Unsupported timezone offset: {spec!r}")
    sign = 1 if m.group(1) == "+" else -1
    hours, mins = int(m.group(2)), int(m.group(3))
    if hours > 23 or mins > 59:
        raise ValueError(f"Out-of-range timezone offset: {spec!r}")
    return dt.timezone(dt.timedelta(seconds=sign * (hours * 3600 + mins * 60)))


def format_tz_offset(offset_seconds: int) -> str:
    sign = "+" if offset_seconds >= 0 else "-"
    rem = abs(offset_seconds)
    hours, rem = divmod(rem, 3600)
    mins = rem // 60
    return f"{sign}{hours:02d}:{mins:02d}"


def parse_iso_utc(value: Any) -> dt.datetime | None:
    """Parse ISO-8601 timestamp with explicit timezone into UTC datetime."""
    if not isinstance(value, str):
        return None
    text = value.strip()
    if not text:
        return None
    try:
        parsed = dt.datetime.fromisoformat(text.replace("Z", "+00:00"))
    except ValueError:
        return None
    if parsed.tzinfo is None:
        return None
    return parsed.astimezone(dt.timezone.utc)


def parse_mx_timestamp(
    value: Any, default_tz: dt.timezone | None = None
) -> tuple[dt.datetime | None, bool]:
    """Parse MetricKit timestamp string.

    Returns `(datetime_in_utc, had_explicit_tz)`.
    Supports ISO-8601 (`2026-12-16T00:00:00Z`), Apple space-separated with offset
    (`2026-10-17 00:00:00 +0000`), and naive local timestamps
    (`2026-12-16 00:00:00`, interpreted using `default_tz` if supplied).
    """
    if not isinstance(value, str):
        return None, False
    text = value.strip()
    if not text:
        return None, False

    # Try ISO-8601 / space-separated with offset first.
    normalized = text.replace("Z", "+00:00")
    m_space_tz = re.match(
        r"^(\d{4}-\d{2}-\d{2}[ T]\d{2}:\d{2}:\d{2}(?:\.\d+)?)\s+([+-]\d{2}):?(\d{2})$",
        normalized,
    )
    if m_space_tz:
        iso = f"{m_space_tz.group(1).replace(' ', 'T')}{m_space_tz.group(2)}:{m_space_tz.group(3)}"
        try:
            return dt.datetime.fromisoformat(iso).astimezone(dt.timezone.utc), True
        except ValueError:
            return None, False

    try:
        parsed = dt.datetime.fromisoformat(normalized)
    except ValueError:
        return None, False

    if parsed.tzinfo is not None:
        return parsed.astimezone(dt.timezone.utc), True

    if default_tz is None:
        return parsed.replace(tzinfo=dt.timezone.utc), False
    return parsed.replace(tzinfo=default_tz).astimezone(dt.timezone.utc), False


def _split_measurement(value: Any) -> tuple[float, str] | None:
    """Strictly parse a finite non-negative measurement '<number> [unit]' or number."""
    if isinstance(value, bool) or value is None:
        return None
    if isinstance(value, (int, float)):
        num = float(value)
        if not math.isfinite(num) or num < 0:
            return None
        return num, ""
    if not isinstance(value, str):
        return None
    text = value.strip()
    if not text:
        return None
    parts = text.split(None, 1)
    num_str = parts[0]
    if not _STRICT_NUMBER_RE.fullmatch(num_str):
        return None
    try:
        num = float(num_str)
    except ValueError:
        return None
    if not math.isfinite(num) or num < 0:
        return None
    unit = parts[1].strip() if len(parts) > 1 else ""
    return num, unit


def parse_duration_seconds(value: Any, default_unit: str = "sec") -> float | None:
    parsed = _split_measurement(value)
    if parsed is None:
        return None
    num, unit = parsed
    unit_key = (unit or default_unit).lower()
    factor = _DURATION_FACTORS_SEC.get(unit_key)
    if factor is None:
        return None
    return num * factor


def parse_duration_ms(value: Any, default_unit: str = "ms") -> float | None:
    sec = parse_duration_seconds(value, default_unit=default_unit)
    return None if sec is None else sec * 1000.0


def parse_storage_kb(value: Any, default_unit: str = "kB") -> float | None:
    parsed = _split_measurement(value)
    if parsed is None:
        return None
    num, unit = parsed
    unit_key = (unit or default_unit).lower()
    factor = _STORAGE_FACTORS_KB.get(unit_key)
    if factor is None:
        return None
    return num * factor


def parse_kiloinstructions(value: Any) -> float | None:
    parsed = _split_measurement(value)
    if parsed is None:
        return None
    num, unit = parsed
    unit_key = (unit or "kiloinstructions").lower()
    factor = _KI_FACTORS.get(unit_key)
    if factor is None:
        return None
    return num * factor


def parse_hitch_ratio_ms_per_s(value: Any) -> float | None:
    parsed = _split_measurement(value)
    if parsed is None:
        return None
    num, unit = parsed
    norm = re.sub(r"\s+", " ", unit.lower()).strip()
    if norm in ("", "ms per s", "ms/s", "ms per sec", "ms/sec"):
        return num
    if norm in ("s per s", "sec per sec", "s/s"):
        return num * 1000.0
    return None


def parse_build_number(value: Any) -> int | None:
    """Extract numeric build from '2612161409' or '0.1.15 (2612161409)'."""
    if isinstance(value, int) and not isinstance(value, bool) and value > 0:
        return value
    if not isinstance(value, str):
        return None
    text = value.strip()
    if not text:
        return None
    if _PURE_DIGITS_RE.fullmatch(text):
        return int(text)
    m = _BUILD_IN_PARENS_RE.search(text)
    if m:
        return int(m.group(1))
    return None


def resolve_platform(raw_platform: Any, meta: dict[str, Any] | None) -> str:
    """Resolve true OS platform from MetricKit metadata (Mac Catalyst != iOS)."""
    meta = meta if isinstance(meta, dict) else {}
    os_ver = str(meta.get("osVersion") or "").strip().lower()
    dev_type = str(meta.get("deviceType") or "").strip()
    if os_ver.startswith("macos") or dev_type.startswith("Mac"):
        return "macos"
    if os_ver.startswith(("iphone", "ios")) or dev_type.startswith("iPhone"):
        return "ios"
    if os_ver.startswith("ipad") or dev_type.startswith("iPad"):
        return "ipados"
    if os_ver.startswith("watch") or dev_type.startswith("Watch"):
        return "watchos"
    if isinstance(raw_platform, str) and raw_platform.strip():
        return raw_platform.strip().lower()
    return "unknown"


def parse_histogram_buckets(node: Any) -> tuple[list[dict[str, Any]], list[str]]:
    """Parse Apple MXHistogram JSON (dict-keyed or list-shaped) into sorted buckets."""
    errors: list[str] = []
    if not isinstance(node, dict):
        return [], errors
    raw_val = node.get("histogramValue")
    if raw_val is None:
        return [], errors

    raw_buckets: list[Any]
    if isinstance(raw_val, dict):
        def _sort_key(item: tuple[str, Any]) -> tuple[int, Any]:
            try:
                return (0, int(item[0]))
            except (TypeError, ValueError):
                return (1, str(item[0]))
        raw_buckets = [b for _, b in sorted(raw_val.items(), key=_sort_key)]
    elif isinstance(raw_val, list):
        raw_buckets = raw_val
    else:
        errors.append("histogramValue_invalid_type")
        return [], errors

    buckets: list[dict[str, Any]] = []
    for idx, bucket in enumerate(raw_buckets):
        if not isinstance(bucket, dict):
            errors.append(f"bucket_{idx}_not_object")
            continue
        count = bucket.get("bucketCount")
        start_ms = parse_duration_ms(bucket.get("bucketStart"))
        end_ms = parse_duration_ms(bucket.get("bucketEnd"))
        if (
            not isinstance(count, int)
            or isinstance(count, bool)
            or count < 0
            or start_ms is None
            or end_ms is None
            or end_ms < start_ms
        ):
            errors.append(f"bucket_{idx}_invalid_fields")
            continue
        if count == 0:
            continue
        buckets.append(
            {
                "start_ms": round(start_ms, 3),
                "end_ms": round(end_ms, 3),
                "midpoint_ms": round((start_ms + end_ms) / 2.0, 3),
                "count": count,
            }
        )
    buckets.sort(key=lambda b: (b["start_ms"], b["end_ms"]))
    return buckets, errors


def _bucket_at_quantile(buckets: list[dict[str, Any]], q: float) -> dict[str, Any] | None:
    total = sum(b["count"] for b in buckets)
    if total <= 0:
        return None
    # Nearest-rank index (1-based) over expanded ordered buckets.
    rank = max(1, min(total, math.ceil(total * q)))
    seen = 0
    for b in buckets:
        seen += b["count"]
        if rank <= seen:
            return b
    return buckets[-1]


def _format_bucket_range(bucket: dict[str, Any] | None) -> str | None:
    if not bucket:
        return None
    s, e = bucket["start_ms"], bucket["end_ms"]
    s_txt = str(int(s)) if float(s).is_integer() else f"{s:.1f}"
    e_txt = str(int(e)) if float(e).is_integer() else f"{e:.1f}"
    return f"{s_txt}-{e_txt}ms"


def summarize_histogram(
    buckets: list[dict[str, Any]], foreground_sec: float | None = None
) -> dict[str, Any]:
    total = sum(b["count"] for b in buckets)
    if total == 0:
        return {
            "total": 0,
            "per_fg_hour": 0.0 if (foreground_sec and foreground_sec > 0) else None,
            "ge_500ms": 0,
            "ge_1000ms": 0,
            "ge_2000ms": 0,
            "p50_bucket": None,
            "p95_bucket": None,
            "max_bucket": None,
            "p50_midpoint_ms": None,
            "p95_midpoint_ms": None,
            "max_end_ms": None,
        }
    p50 = _bucket_at_quantile(buckets, 0.50)
    p95 = _bucket_at_quantile(buckets, 0.95)
    mx = buckets[-1]
    per_fg_hour = (
        round(total / (foreground_sec / 3600.0), 2)
        if (foreground_sec and foreground_sec > 0)
        else None
    )
    return {
        "total": total,
        "per_fg_hour": per_fg_hour,
        "ge_500ms": sum(b["count"] for b in buckets if b["start_ms"] >= 500.0),
        "ge_1000ms": sum(b["count"] for b in buckets if b["start_ms"] >= 1000.0),
        "ge_2000ms": sum(b["count"] for b in buckets if b["start_ms"] >= 2000.0),
        "p50_bucket": _format_bucket_range(p50),
        "p95_bucket": _format_bucket_range(p95),
        "max_bucket": _format_bucket_range(mx),
        "p50_midpoint_ms": p50["midpoint_ms"] if p50 else None,
        "p95_midpoint_ms": p95["midpoint_ms"] if p95 else None,
        "max_end_ms": mx["end_ms"],
    }


def extract_interval(
    raw: dict[str, Any], payload: dict[str, Any], default_tz: dt.timezone
) -> dict[str, Any]:
    """Resolve exact UTC interval, duration, timezone offset, and consistency."""
    name = raw.get("name") if isinstance(raw.get("name"), str) else ""
    epoch_match = _NAME_EPOCH_RE.match(name)
    epoch_begin: int | None = None
    epoch_end: int | None = None
    if epoch_match:
        epoch_begin = int(epoch_match.group(2))
        epoch_end = int(epoch_match.group(3))

    raw_begin = payload.get("timeStampBegin")
    raw_end = payload.get("timeStampEnd")
    json_begin, begin_has_tz = parse_mx_timestamp(raw_begin, default_tz=default_tz)
    json_end, end_has_tz = parse_mx_timestamp(raw_end, default_tz=default_tz)

    errors: list[str] = []
    tz_offset_seconds = int(default_tz.utcoffset(None).total_seconds())  # type: ignore[union-attr]
    source = "none"

    if epoch_begin is not None and epoch_end is not None:
        begin_utc = dt.datetime.fromtimestamp(epoch_begin, dt.timezone.utc)
        end_utc = dt.datetime.fromtimestamp(epoch_end, dt.timezone.utc)
        duration_sec = float(epoch_end - epoch_begin)
        source = "filename_epoch"

        # Cross-validate JSON timestamps against filename epoch seconds.
        if isinstance(raw_begin, str) and isinstance(raw_end, str):
            naive_begin, b_has_tz = parse_mx_timestamp(raw_begin, default_tz=dt.timezone.utc)
            naive_end, e_has_tz = parse_mx_timestamp(raw_end, default_tz=dt.timezone.utc)
            if naive_begin is None or naive_end is None:
                errors.append("unparseable_json_timestamps")
            else:
                json_dur = (naive_end - naive_begin).total_seconds()
                if abs(json_dur - duration_sec) > 60.0:
                    errors.append("epoch_json_duration_mismatch")
                if not b_has_tz and not e_has_tz:
                    # Infer exact device local UTC offset from naive local string vs UTC epoch.
                    inferred = round((naive_begin - begin_utc).total_seconds() / 60.0) * 60
                    if -12 * 3600 <= inferred <= 14 * 3600:
                        tz_offset_seconds = int(inferred)
                elif b_has_tz and abs((naive_begin - begin_utc).total_seconds()) > 60.0:
                    errors.append("epoch_json_begin_mismatch")
    elif json_begin is not None and json_end is not None:
        begin_utc = json_begin
        end_utc = json_end
        duration_sec = (end_utc - begin_utc).total_seconds()
        source = "json_explicit_tz" if (begin_has_tz and end_has_tz) else "json_default_tz"
    else:
        return {
            "begin_utc": None,
            "end_utc": None,
            "begin_epoch": None,
            "end_epoch": None,
            "duration_sec": None,
            "tz_offset": format_tz_offset(tz_offset_seconds),
            "tz_offset_seconds": tz_offset_seconds,
            "local_begin": raw_begin if isinstance(raw_begin, str) else None,
            "local_end": raw_end if isinstance(raw_end, str) else None,
            "source": "missing",
            "errors": ["missing_timestamps"],
        }

    local_tz = dt.timezone(dt.timedelta(seconds=tz_offset_seconds))
    if duration_sec < 0:
        errors.append("negative_interval")

    return {
        "begin_utc": begin_utc.strftime("%Y-%m-%dT%H:%M:%SZ"),
        "end_utc": end_utc.strftime("%Y-%m-%dT%H:%M:%SZ"),
        "begin_epoch": int(begin_utc.timestamp()),
        "end_epoch": int(end_utc.timestamp()),
        "duration_sec": round(duration_sec, 3),
        "tz_offset": format_tz_offset(tz_offset_seconds),
        "tz_offset_seconds": tz_offset_seconds,
        "local_begin": begin_utc.astimezone(local_tz).strftime("%Y-%m-%d %H:%M:%S"),
        "local_end": end_utc.astimezone(local_tz).strftime("%Y-%m-%d %H:%M:%S"),
        "source": source,
        "errors": errors,
    }


def _extract_top_binaries(call_stack_tree: Any) -> dict[str, Any]:
    """Sanitize callStackTree into attributed-thread binary name counts only (no addresses/stacks)."""
    if not isinstance(call_stack_tree, dict):
        return {"thread_count": 0, "attributed_thread_frames": 0, "attributed_top_binaries": {}}
    stacks = call_stack_tree.get("callStacks")
    if not isinstance(stacks, list):
        return {"thread_count": 0, "attributed_thread_frames": 0, "attributed_top_binaries": {}}
    binary_counts: Counter[str] = Counter()
    attributed_frames = 0

    def _walk(node: Any, depth: int = 0) -> None:
        nonlocal attributed_frames
        if not isinstance(node, dict) or depth > 128:
            return
        attributed_frames += 1
        bname = node.get("binaryName")
        if isinstance(bname, str) and bname.strip():
            binary_counts[bname.strip()[:80]] += 1
        for sub in node.get("subFrames") or []:
            _walk(sub, depth + 1)

    for st in stacks:
        if isinstance(st, dict) and st.get("threadAttributed"):
            for rf in st.get("callStackRootFrames") or []:
                _walk(rf, 0)
            break

    return {
        "thread_count": len(stacks),
        "attributed_thread_frames": attributed_frames,
        "attributed_top_binaries": dict(binary_counts.most_common(10)),
    }


def _parse_termination_summary(reason: Any) -> dict[str, Any]:
    """Extract sanitized structured watchdog/termination indicators from terminationReason."""
    if not isinstance(reason, str) or not reason.strip():
        return {"is_watchdog": False}
    text = reason
    is_watchdog = "0x8BADF00D" in text or "WatchdogEvent:" in text
    out: dict[str, Any] = {"is_watchdog": is_watchdog}
    m_code = re.search(r"code:(0x[0-9A-Fa-f]+)", text)
    if m_code:
        out["termination_code"] = m_code.group(1)
    m_event = re.search(r"WatchdogEvent:\s*([A-Za-z0-9_.-]+)", text)
    if m_event:
        out["watchdog_event"] = m_event.group(1)
    m_vis = re.search(r"WatchdogVisibility:\s*([A-Za-z0-9_.-]+)", text)
    if m_vis:
        out["watchdog_visibility"] = m_vis.group(1)
    m_state = re.search(r"ProcessState:\s*([A-Za-z0-9_.-]+)", text)
    if m_state:
        out["process_state"] = m_state.group(1)
    m_thermal = re.search(r"Thermal State:\s*([A-Za-z0-9_.-]+)", text)
    if m_thermal:
        out["thermal_state"] = m_thermal.group(1)
    m_grace = re.search(r"Failed to terminate gracefully after ([0-9.]+s)", text)
    if m_grace:
        out["grace_timeout"] = m_grace.group(1)
    m_tot_cpu = re.search(r"Elapsed total CPU time \(seconds\):\s*([0-9.]+).*?(\d+%\s*CPU)", text)
    if m_tot_cpu:
        out["elapsed_total_cpu_sec"] = float(m_tot_cpu.group(1))
        out["elapsed_total_cpu_pct"] = m_tot_cpu.group(2)
    m_app_cpu = re.search(r"Elapsed application CPU time \(seconds\):\s*([0-9.]+).*?(\d+%\s*CPU)", text)
    if m_app_cpu:
        out["elapsed_app_cpu_sec"] = float(m_app_cpu.group(1))
        out["elapsed_app_cpu_pct"] = m_app_cpu.group(2)
    return out


def parse_diagnostic_record(
    path: Path, raw: dict[str, Any], payload: dict[str, Any], default_tz: dt.timezone
) -> dict[str, Any]:
    """Parse one MXDiagnosticPayload into sanitized summary & watchdog records."""
    interval = extract_interval(raw, payload, default_tz=default_tz)
    outer_build = parse_build_number(raw.get("appVersion"))
    counts = {
        key: len(payload[key]) if isinstance(payload.get(key), list) else 0
        for key in _DIAGNOSTIC_LIST_KEYS
    }
    entries: list[dict[str, Any]] = []
    meta_platform: str | None = None

    for key in _DIAGNOSTIC_LIST_KEYS:
        items = payload.get(key)
        if not isinstance(items, list):
            continue
        for item in items:
            if not isinstance(item, dict):
                continue
            dm = item.get("diagnosticMetaData")
            dm = dm if isinstance(dm, dict) else {}
            item_platform = resolve_platform(None, dm)
            if meta_platform is None and item_platform != "unknown":
                meta_platform = item_platform
            build = parse_build_number(dm.get("appBuildVersion")) or outer_build
            term = _parse_termination_summary(dm.get("terminationReason"))
            if key == "crashDiagnostics":
                if term.get("is_watchdog"):
                    if term.get("watchdog_event") == "process-exit":
                        diag_type = "watchdog_process_exit"
                    else:
                        diag_type = "watchdog_other"
                else:
                    diag_type = "crash_other"
            elif key == "cpuExceptionDiagnostics":
                diag_type = "cpu_exception"
            elif key == "hangDiagnostics":
                diag_type = "hang_diagnostic"
            elif key == "diskWriteExceptionDiagnostics":
                diag_type = "disk_write_exception"
            else:
                diag_type = "slow_launch_diagnostic"

            signpost_summary: list[dict[str, Any]] = []
            for sp in dm.get("signpostData") or []:
                if not isinstance(sp, dict):
                    continue
                sp_name = sp.get("name")
                dur_ms = parse_duration_ms(sp.get("duration"))
                if isinstance(sp_name, str):
                    signpost_summary.append(
                        {
                            "name": sp_name[:80],
                            "duration_ms": round(dur_ms, 3) if dur_ms is not None else None,
                            "begin": sp.get("beginTimeStamp"),
                        }
                    )

            entry: dict[str, Any] = {
                "list_key": key,
                "diagnostic_type": diag_type,
                "build": build,
                "app_version": dm.get("appVersion") or raw.get("appVersion"),
                "os_version": dm.get("osVersion"),
                "device_type": dm.get("deviceType"),
                "is_testflight": dm.get("isTestFlightApp"),
                "exception_type": dm.get("exceptionType"),
                "exception_code": dm.get("exceptionCode"),
                "signal": dm.get("signal"),
                "total_cpu_sec": parse_duration_seconds(dm.get("totalCPUTime")),
                "total_sampled_sec": parse_duration_seconds(dm.get("totalSampledTime")),
                "hang_duration_sec": parse_duration_seconds(dm.get("hangDuration")),
                "watchdog": term if term.get("is_watchdog") else None,
                "stack_summary": _extract_top_binaries(item.get("callStackTree")),
                "signpost_events": signpost_summary,
            }
            entries.append(entry)

    platform = meta_platform or resolve_platform(raw.get("platform"), None)
    return {
        "file_id": path.name,
        "received_at": raw.get("receivedAt"),
        "platform": platform,
        "outer_build": outer_build,
        "interval": interval,
        "counts": counts,
        "entries": entries,
    }


def parse_metric_record(
    path: Path,
    raw: dict[str, Any],
    payload: dict[str, Any],
    default_tz: dt.timezone,
    *,
    min_window_seconds: float = DAILY_MIN_SECONDS,
    max_window_seconds: float = DAILY_MAX_SECONDS,
    min_foreground_seconds: float = DEFAULT_MIN_FOREGROUND_SECONDS,
) -> dict[str, Any]:
    """Parse and strictly validate one metrics file."""
    name = raw.get("name") if isinstance(raw.get("name"), str) else ""
    meta = payload.get("metaData") if isinstance(payload.get("metaData"), dict) else {}
    platform = resolve_platform(raw.get("platform"), meta)
    outer_build = parse_build_number(raw.get("appVersion"))
    meta_build = parse_build_number(meta.get("appBuildVersion"))

    has_daily_sections = any(k in payload for k in _DAILY_SECTION_KEYS)
    has_disk_space_only = "diskSpaceUsageMetrics" in payload and not has_daily_sections

    # Sidecar telemetry (ws-ring, chat-turn) carries no MetricKit window.
    if (
        name.startswith(("metrics-ws-ring-", "metrics-chat-turn-"))
        or (
            not has_daily_sections
            and not has_disk_space_only
            and "timeStampBegin" not in payload
            and "timeStampEnd" not in payload
        )
    ):
        return {
            "file_id": path.name,
            "name": name,
            "received_at": raw.get("receivedAt"),
            "platform": platform,
            "outer_build": outer_build,
            "meta_build": meta_build,
            "window_class": "telemetry",
            "rejection_reasons": ["telemetry_sidecar"],
        }

    interval = extract_interval(raw, payload, default_tz=default_tz)
    dur = interval["duration_sec"]
    rejection_reasons: list[str] = list(interval["errors"])

    if has_disk_space_only or (dur is not None and 0 <= dur <= INSTANTANEOUS_MAX_SECONDS):
        disk_space = payload.get("diskSpaceUsageMetrics")
        return {
            "file_id": path.name,
            "name": name,
            "received_at": raw.get("receivedAt"),
            "platform": platform,
            "outer_build": outer_build,
            "meta_build": meta_build,
            "interval": interval,
            "window_class": "instantaneous",
            "rejection_reasons": ["instantaneous_payload"],
            "disk_space_kb": {
                "binary_kb": parse_storage_kb((disk_space or {}).get("totalBinaryFileSize")),
                "data_kb": parse_storage_kb((disk_space or {}).get("totalDataFileSize")),
                "cache_kb": parse_storage_kb((disk_space or {}).get("totalCacheFolderSize")),
            }
            if isinstance(disk_space, dict)
            else None,
        }

    if dur is None or dur < 0:
        return {
            "file_id": path.name,
            "name": name,
            "received_at": raw.get("receivedAt"),
            "platform": platform,
            "outer_build": outer_build,
            "meta_build": meta_build,
            "interval": interval,
            "window_class": "partial",
            "rejection_reasons": rejection_reasons or ["invalid_interval"],
        }

    is_partial_interval = not (min_window_seconds <= dur <= max_window_seconds)
    if is_partial_interval:
        rejection_reasons.append(f"interval_out_of_24h_range:{dur:.0f}s")

    unit_errors: list[str] = []

    def _parse_field(section: dict[str, Any], key: str, fn: Any, label: str) -> float | None:
        if key not in section or section[key] is None:
            return None
        val = fn(section[key])
        if val is None:
            unit_errors.append(f"invalid_unit:{label}")
        return val

    atm = payload.get("applicationTimeMetrics") if isinstance(payload.get("applicationTimeMetrics"), dict) else {}
    cpu = payload.get("cpuMetrics") if isinstance(payload.get("cpuMetrics"), dict) else {}
    gpu = payload.get("gpuMetrics") if isinstance(payload.get("gpuMetrics"), dict) else {}
    mem = payload.get("memoryMetrics") if isinstance(payload.get("memoryMetrics"), dict) else {}
    anim = payload.get("animationMetrics") if isinstance(payload.get("animationMetrics"), dict) else {}
    disk = payload.get("diskIOMetrics") if isinstance(payload.get("diskIOMetrics"), dict) else {}
    net = payload.get("networkTransferMetrics") if isinstance(payload.get("networkTransferMetrics"), dict) else {}
    resp = (
        payload.get("applicationResponsivenessMetrics")
        if isinstance(payload.get("applicationResponsivenessMetrics"), dict)
        else {}
    )
    launch = (
        payload.get("applicationLaunchMetrics")
        if isinstance(payload.get("applicationLaunchMetrics"), dict)
        else {}
    )
    exits = (
        payload.get("applicationExitMetrics")
        if isinstance(payload.get("applicationExitMetrics"), dict)
        else {}
    )

    fg_sec = _parse_field(atm, "cumulativeForegroundTime", parse_duration_seconds, "cumulativeForegroundTime")
    bg_sec = _parse_field(atm, "cumulativeBackgroundTime", parse_duration_seconds, "cumulativeBackgroundTime")
    bg_audio_sec = _parse_field(
        atm, "cumulativeBackgroundAudioTime", parse_duration_seconds, "cumulativeBackgroundAudioTime"
    )
    cpu_sec = _parse_field(cpu, "cumulativeCPUTime", parse_duration_seconds, "cumulativeCPUTime")
    cpu_ki = _parse_field(cpu, "cumulativeCPUInstructions", parse_kiloinstructions, "cumulativeCPUInstructions")
    gpu_sec = _parse_field(gpu, "cumulativeGPUTime", parse_duration_seconds, "cumulativeGPUTime")
    peak_mem_kb = _parse_field(mem, "peakMemoryUsage", parse_storage_kb, "peakMemoryUsage")

    avg_susp_node = mem.get("averageSuspendedMemory") if isinstance(mem.get("averageSuspendedMemory"), dict) else {}
    avg_susp_kb = _parse_field(avg_susp_node, "averageValue", parse_storage_kb, "averageSuspendedMemory")
    avg_susp_samples = avg_susp_node.get("sampleCount") if isinstance(avg_susp_node.get("sampleCount"), int) else None

    hitch_ms_s = _parse_field(anim, "hitchTimeRatio", parse_hitch_ratio_ms_per_s, "hitchTimeRatio")
    scroll_hitch_ms_s = _parse_field(
        anim, "scrollHitchTimeRatio", parse_hitch_ratio_ms_per_s, "scrollHitchTimeRatio"
    )
    disk_writes_kb = _parse_field(disk, "cumulativeLogicalWrites", parse_storage_kb, "cumulativeLogicalWrites")
    cell_dl_kb = _parse_field(net, "cumulativeCellularDownload", parse_storage_kb, "cumulativeCellularDownload")
    cell_ul_kb = _parse_field(net, "cumulativeCellularUpload", parse_storage_kb, "cumulativeCellularUpload")
    wifi_dl_kb = _parse_field(net, "cumulativeWifiDownload", parse_storage_kb, "cumulativeWifiDownload")
    wifi_ul_kb = _parse_field(net, "cumulativeWifiUpload", parse_storage_kb, "cumulativeWifiUpload")

    hang_node = resp.get("histogrammedAppHangTime") or resp.get("histogrammedApplicationHangTime")
    hang_buckets, hang_errs = parse_histogram_buckets(hang_node)
    unit_errors.extend(f"hang:{e}" for e in hang_errs)
    hang_summary = summarize_histogram(hang_buckets, foreground_sec=fg_sec)

    resume_buckets, resume_errs = parse_histogram_buckets(launch.get("histogrammedResumeTime"))
    unit_errors.extend(f"resume:{e}" for e in resume_errs)
    resume_summary = summarize_histogram(resume_buckets, foreground_sec=None)

    signposts_out: dict[str, dict[str, Any]] = {}
    raw_signposts = payload.get("signpostMetrics")
    if isinstance(raw_signposts, list):
        for item in raw_signposts:
            if not isinstance(item, dict):
                continue
            sp_name = item.get("signpostName")
            if not isinstance(sp_name, str) or not sp_name.strip():
                continue
            sp_count = item.get("totalSignpostCount")
            sp_data = item.get("signpostIntervalData")
            sp_entry: dict[str, Any] = {
                "category": item.get("signpostCategory"),
                "count": sp_count if isinstance(sp_count, int) and not isinstance(sp_count, bool) else None,
            }
            if isinstance(sp_data, dict):
                sp_cpu_ms = _parse_field(
                    sp_data,
                    "signpostCumulativeCPUTime",
                    parse_duration_ms,
                    f"signpost.{sp_name}.cpu",
                )
                sp_mem_kb = _parse_field(
                    sp_data,
                    "signpostAverageMemory",
                    parse_storage_kb,
                    f"signpost.{sp_name}.mem",
                )
                sp_writes_kb = _parse_field(
                    sp_data,
                    "signpostCumulativeLogicalWrites",
                    parse_storage_kb,
                    f"signpost.{sp_name}.writes",
                )
                # Apple MetricKit JSON uses plural histogrammedSignpostDurations (accept singular too).
                dur_node = sp_data.get("histogrammedSignpostDurations") or sp_data.get(
                    "histogrammedSignpostDuration"
                )
                sp_buckets, sp_errs = parse_histogram_buckets(dur_node)
                unit_errors.extend(f"signpost.{sp_name}:{e}" for e in sp_errs)
                sp_entry.update(
                    {
                        "cpu_ms": round(sp_cpu_ms, 3) if sp_cpu_ms is not None else None,
                        "avg_memory_kb": round(sp_mem_kb, 3) if sp_mem_kb is not None else None,
                        "logical_writes_kb": round(sp_writes_kb, 3) if sp_writes_kb is not None else None,
                        "durations": summarize_histogram(sp_buckets, foreground_sec=None),
                    }
                )
            signposts_out[sp_name] = sp_entry

    fg_valid = fg_sec is not None and fg_sec > 0
    if not fg_valid:
        rejection_reasons.append("non_positive_or_missing_foreground")
    elif fg_sec < min_foreground_seconds:
        rejection_reasons.append(f"short_foreground_sample:{fg_sec:.1f}s<{min_foreground_seconds:.0f}s")

    if unit_errors:
        rejection_reasons.extend(unit_errors)

    # Core metrics needed for comparable normalization.
    missing_core = []
    if cpu_sec is None:
        missing_core.append("missing_cpu")
    if gpu_sec is None:
        missing_core.append("missing_gpu")
    if peak_mem_kb is None:
        missing_core.append("missing_peak_memory")
    if missing_core:
        rejection_reasons.extend(missing_core)

    if is_partial_interval or interval["errors"]:
        window_class = "partial"
    elif not fg_valid or (fg_sec is not None and fg_sec < min_foreground_seconds):
        window_class = "invalid_foreground"
    elif unit_errors or missing_core:
        window_class = "incomplete_or_invalid_units"
    else:
        window_class = "daily"

    cpu_per_fg = round(cpu_sec / fg_sec, 4) if (fg_valid and cpu_sec is not None) else None
    gpu_per_fg = round(gpu_sec / fg_sec, 4) if (fg_valid and gpu_sec is not None) else None

    return {
        "file_id": path.name,
        "name": name,
        "received_at": raw.get("receivedAt"),
        "platform": platform,
        "_device_key": raw.get("deviceId") if isinstance(raw.get("deviceId"), str) else path.parent.name,
        "outer_build": outer_build,
        "meta_build": meta_build,
        "app_version": payload.get("appVersion") or raw.get("appVersion"),
        "device_type": meta.get("deviceType"),
        "os_version": meta.get("osVersion"),
        "includes_multiple_app_versions": payload.get("includesMultipleApplicationVersions"),
        "interval": interval,
        "window_class": window_class,
        "rejection_reasons": rejection_reasons,
        "metrics": {
            "foreground_sec": round(fg_sec, 3) if fg_sec is not None else None,
            "foreground_hours": round(fg_sec / 3600.0, 4) if fg_sec is not None else None,
            "background_sec": round(bg_sec, 3) if bg_sec is not None else None,
            "background_audio_sec": round(bg_audio_sec, 3) if bg_audio_sec is not None else None,
            "cpu_sec": round(cpu_sec, 3) if cpu_sec is not None else None,
            "cpu_per_fg": cpu_per_fg,
            "cpu_kiloinstructions": round(cpu_ki, 3) if cpu_ki is not None else None,
            "gpu_sec": round(gpu_sec, 3) if gpu_sec is not None else None,
            "gpu_per_fg": gpu_per_fg,
            "peak_memory_kb": round(peak_mem_kb, 3) if peak_mem_kb is not None else None,
            "avg_suspended_memory_kb": round(avg_susp_kb, 3) if avg_susp_kb is not None else None,
            "avg_suspended_memory_samples": avg_susp_samples,
            "hitch_ms_per_s": round(hitch_ms_s, 3) if hitch_ms_s is not None else None,
            "scroll_hitch_ms_per_s": round(scroll_hitch_ms_s, 3) if scroll_hitch_ms_s is not None else None,
            "disk_logical_writes_kb": round(disk_writes_kb, 3) if disk_writes_kb is not None else None,
            "cellular_download_kb": round(cell_dl_kb, 3) if cell_dl_kb is not None else None,
            "cellular_upload_kb": round(cell_ul_kb, 3) if cell_ul_kb is not None else None,
            "wifi_download_kb": round(wifi_dl_kb, 3) if wifi_dl_kb is not None else None,
            "wifi_upload_kb": round(wifi_ul_kb, 3) if wifi_ul_kb is not None else None,
            "hangs": hang_summary,
            "resume": resume_summary,
            "exits": {
                "background": exits.get("backgroundExitData") if isinstance(exits.get("backgroundExitData"), dict) else {},
                "foreground": exits.get("foregroundExitData") if isinstance(exits.get("foregroundExitData"), dict) else {},
            },
            "signposts": signposts_out,
        },
    }


def collect_build_sightings(
    files: list[Path],
    target_platform: str,
    default_tz: dt.timezone,
) -> list[dict[str, Any]]:
    """Collect chronological (utc_epoch, build) sightings for build-attribution proof."""
    sightings: list[dict[str, Any]] = []
    for path in files:
        try:
            raw = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, UnicodeDecodeError, ValueError):
            continue
        if not isinstance(raw, dict):
            continue
        payload = raw.get("payload") if isinstance(raw.get("payload"), dict) else raw
        meta = payload.get("metaData") if isinstance(payload.get("metaData"), dict) else {}
        diag_meta = None
        for k in _DIAGNOSTIC_LIST_KEYS:
            items = payload.get(k)
            if isinstance(items, list) and items and isinstance(items[0], dict):
                diag_meta = items[0].get("diagnosticMetaData")
                break
        platform = resolve_platform(raw.get("platform"), meta or diag_meta)
        if target_platform != "all" and platform != target_platform:
            continue

        device_key = raw.get("deviceId") if isinstance(raw.get("deviceId"), str) else path.parent.name

        # Outer appVersion at receivedAt proves which build was running on the device at upload time.
        rcv_dt = parse_iso_utc(raw.get("receivedAt"))
        outer_build = parse_build_number(raw.get("appVersion"))
        if rcv_dt is not None and outer_build is not None:
            sightings.append(
                {
                    "epoch": int(rcv_dt.timestamp()),
                    "utc": rcv_dt.strftime("%Y-%m-%dT%H:%M:%SZ"),
                    "build": outer_build,
                    "source": "envelope_receivedAt",
                    "file_id": path.name,
                    "device_key": device_key,
                }
            )

        # Diagnostic occurrence timestamp + diagnosticMetaData.appBuildVersion.
        if isinstance(diag_meta, dict):
            diag_build = parse_build_number(diag_meta.get("appBuildVersion"))
            interval = extract_interval(raw, payload, default_tz=default_tz)
            if diag_build is not None and interval["begin_epoch"] is not None:
                sightings.append(
                    {
                        "epoch": interval["begin_epoch"],
                        "utc": interval["begin_utc"],
                        "build": diag_build,
                        "source": "diagnostic_timestamp",
                        "file_id": path.name,
                        "device_key": device_key,
                    }
                )

        # Instantaneous diskSpaceUsageMetrics timestamp + metaData.appBuildVersion.
        if "diskSpaceUsageMetrics" in payload and not any(k in payload for k in _DAILY_SECTION_KEYS):
            meta_build = parse_build_number(meta.get("appBuildVersion"))
            interval = extract_interval(raw, payload, default_tz=default_tz)
            if meta_build is not None and interval["begin_epoch"] is not None:
                sightings.append(
                    {
                        "epoch": interval["begin_epoch"],
                        "utc": interval["begin_utc"],
                        "build": meta_build,
                        "source": "disk_snapshot",
                        "file_id": path.name,
                        "device_key": device_key,
                    }
                )

    sightings.sort(key=lambda s: (s["epoch"], s["file_id"], s["source"]))
    return sightings


def evaluate_build_attribution(
    record: dict[str, Any],
    sightings: list[dict[str, Any]],
    min_build: int,
    *,
    strict_single_build: bool = False,
) -> dict[str, Any]:
    """Audit whether a daily window contains strictly builds >= min_build."""
    interval = record.get("interval") or {}
    begin_ep = interval.get("begin_epoch")
    end_ep = interval.get("end_epoch")
    meta_build = record.get("meta_build")
    includes_multiple = record.get("includes_multiple_app_versions") is True
    device_key = record.get("_device_key")

    scoped_sightings = (
        [s for s in sightings if s.get("device_key") == device_key]
        if device_key is not None
        else sightings
    )

    in_window = [
        s for s in scoped_sightings
        if begin_ep is not None and end_ep is not None and begin_ep <= s["epoch"] < end_ep
    ]
    prior = [
        s for s in scoped_sightings
        if begin_ep is not None and (begin_ep - CARRYOVER_LOOKBACK_SECONDS) <= s["epoch"] < begin_ep
    ]
    carryover = prior[-1] if prior else None

    observed_builds = sorted(
        {b for b in ([meta_build] + [s["build"] for s in in_window]) if b is not None}
    )
    pre_cutoff_in_window = sorted({b for b in observed_builds if b < min_build})

    reasons: list[str] = []
    if meta_build is None:
        status = "missing_build"
        reasons.append("missing_meta_appBuildVersion")
    elif meta_build < min_build:
        status = "pre_cutoff"
        reasons.append(f"meta_build_{meta_build}_below_cutoff_{min_build}")
    elif pre_cutoff_in_window:
        status = "mixed_pre_cutoff"
        reasons.append(f"in_window_pre_cutoff_builds:{pre_cutoff_in_window}")
    elif carryover is not None and carryover["build"] < min_build:
        # Device entered the calendar day running a build below cutoff.
        status = "mixed_carryover_pre_cutoff"
        reasons.append(f"carryover_build_{carryover['build']}_below_cutoff_{min_build}")
    elif includes_multiple:
        if strict_single_build:
            status = "mixed_multiple_versions"
            reasons.append("includesMultipleApplicationVersions_true")
        elif carryover is not None and carryover["build"] >= min_build and in_window:
            status = "pure_post_cutoff_multi_build"
        else:
            status = "mixed_unverified_versions"
            reasons.append("includesMultipleApplicationVersions_without_carryover_proof")
    else:
        if strict_single_build and len(observed_builds) > 1:
            status = "mixed_multiple_versions"
            reasons.append(f"multiple_builds_observed:{observed_builds}")
        elif len(observed_builds) > 1:
            status = "pure_post_cutoff_multi_build"
        else:
            status = "pure_post_cutoff"

    qualifies = status in ("pure_post_cutoff", "pure_post_cutoff_multi_build")
    return {
        "min_build": min_build,
        "meta_build": meta_build,
        "outer_build": record.get("outer_build"),
        "includes_multiple_app_versions": includes_multiple,
        "carryover_build": carryover["build"] if carryover else None,
        "carryover_utc": carryover["utc"] if carryover else None,
        "observed_builds_in_window": observed_builds,
        "pre_cutoff_builds_in_window": pre_cutoff_in_window,
        "in_window_sighting_count": len(in_window),
        "status": status,
        "qualifies": qualifies,
        "reasons": reasons,
    }


def summarize_signpost_jsonl(
    jsonl_path: Path,
    target_platform: str,
    tz: dt.timezone,
    since_local_date: str | None = None,
) -> dict[str, Any]:
    """Summarize supplemental Bridge signpost JSONL by local day (never a daily MX pass)."""
    if not jsonl_path.is_file():
        return {"available": False, "can_establish_daily_pass": False, "days": {}}

    grouped: dict[tuple[str, str, str], list[float]] = defaultdict(list)
    malformed = 0
    for line in jsonl_path.read_text(encoding="utf-8", errors="replace").splitlines():
        if not line.strip():
            continue
        try:
            row = json.loads(line)
        except ValueError:
            malformed += 1
            continue
        if not isinstance(row, dict):
            malformed += 1
            continue
        plat = str(row.get("platform") or "").lower()
        if target_platform != "all" and plat != target_platform:
            continue
        ts = parse_iso_utc(row.get("ts"))
        dur = row.get("duration_ms")
        surf = row.get("surface")
        outcome = str(row.get("outcome") or "unknown")
        if (
            ts is None
            or not isinstance(surf, str)
            or not isinstance(dur, (int, float))
            or isinstance(dur, bool)
            or not math.isfinite(dur)
            or dur < 0
        ):
            malformed += 1
            continue
        day = ts.astimezone(tz).strftime("%Y-%m-%d")
        if since_local_date and day < since_local_date:
            continue
        grouped[(day, surf, outcome)].append(float(dur))

    days: dict[str, dict[str, Any]] = {}
    for (day, surf, outcome), vals in sorted(grouped.items()):
        vals.sort()
        n = len(vals)
        p50 = vals[n // 2] if n % 2 == 1 else (vals[n // 2 - 1] + vals[n // 2]) / 2.0
        p95 = vals[min(n - 1, math.ceil(n * 0.95) - 1)]
        days.setdefault(day, {})[f"{surf}:{outcome}"] = {
            "surface": surf,
            "outcome": outcome,
            "n": n,
            "sum_ms": round(sum(vals), 1),
            "p50_ms": round(p50, 2),
            "p95_ms": round(p95, 2),
            "max_ms": round(vals[-1], 2),
            "ge_500ms": sum(1 for v in vals if v >= 500.0),
        }

    return {
        "available": True,
        "can_establish_daily_pass": False,
        "tz_offset": format_tz_offset(int(tz.utcoffset(None).total_seconds())),  # type: ignore[union-attr]
        "malformed_lines": malformed,
        "days": days,
    }


def _pct_delta(new: float | None, old: float | None) -> float | None:
    if new is None or old is None or old == 0:
        return None
    return round(((new - old) / old) * 100.0, 2)


def compute_deltas(candidate: dict[str, Any], baseline: dict[str, Any]) -> dict[str, Any]:
    cm = candidate["metrics"]
    bm = baseline["metrics"]
    c_fmp = (cm.get("signposts") or {}).get("hortensia.work.fmp") or {}
    b_fmp = (bm.get("signposts") or {}).get("hortensia.work.fmp") or {}
    return {
        "foreground_sec_pct": _pct_delta(cm["foreground_sec"], bm["foreground_sec"]),
        "cpu_sec_pct": _pct_delta(cm["cpu_sec"], bm["cpu_sec"]),
        "cpu_per_fg_pct": _pct_delta(cm["cpu_per_fg"], bm["cpu_per_fg"]),
        "gpu_sec_pct": _pct_delta(cm["gpu_sec"], bm["gpu_sec"]),
        "gpu_per_fg_pct": _pct_delta(cm["gpu_per_fg"], bm["gpu_per_fg"]),
        "peak_memory_kb_pct": _pct_delta(cm["peak_memory_kb"], bm["peak_memory_kb"]),
        "avg_suspended_memory_kb_pct": _pct_delta(
            cm["avg_suspended_memory_kb"], bm["avg_suspended_memory_kb"]
        ),
        "hangs_total_pct": _pct_delta(cm["hangs"]["total"], bm["hangs"]["total"]),
        "hangs_per_fg_hour_pct": _pct_delta(
            cm["hangs"]["per_fg_hour"], bm["hangs"]["per_fg_hour"]
        ),
        "hangs_ge_500ms_pct": _pct_delta(cm["hangs"]["ge_500ms"], bm["hangs"]["ge_500ms"]),
        "hangs_ge_2000ms_diff": cm["hangs"]["ge_2000ms"] - bm["hangs"]["ge_2000ms"],
        "hitch_ms_per_s_pct": _pct_delta(cm["hitch_ms_per_s"], bm["hitch_ms_per_s"]),
        "scroll_hitch_ms_per_s_pct": _pct_delta(
            cm["scroll_hitch_ms_per_s"], bm["scroll_hitch_ms_per_s"]
        ),
        "disk_logical_writes_kb_pct": _pct_delta(
            cm["disk_logical_writes_kb"], bm["disk_logical_writes_kb"]
        ),
        "work_fmp_cpu_ms_pct": _pct_delta(c_fmp.get("cpu_ms"), b_fmp.get("cpu_ms")),
    }


def evaluate_regression_checks(
    candidate: dict[str, Any],
    baseline: dict[str, Any],
    *,
    max_gpu_per_fg_increase_pct: float = 10.0,
    max_cpu_per_fg_increase_pct: float = 10.0,
    max_peak_memory_increase_pct: float = 10.0,
    max_hangs_per_fg_hour_increase_pct: float = 10.0,
) -> dict[str, Any]:
    """Determine whether tracked regressions persist vs baseline in a qualifying daily window."""
    deltas = compute_deltas(candidate, baseline)
    cm = candidate["metrics"]
    c_fmp = (cm.get("signposts") or {}).get("hortensia.work.fmp") or {}
    c_fmp_dur = c_fmp.get("durations") or {}
    regressions: list[dict[str, Any]] = []

    if deltas["gpu_per_fg_pct"] is not None and deltas["gpu_per_fg_pct"] > max_gpu_per_fg_increase_pct:
        regressions.append(
            {
                "metric": "gpu_per_fg",
                "baseline": baseline["metrics"]["gpu_per_fg"],
                "candidate": cm["gpu_per_fg"],
                "delta_pct": deltas["gpu_per_fg_pct"],
                "threshold_pct": max_gpu_per_fg_increase_pct,
            }
        )
    if deltas["cpu_per_fg_pct"] is not None and deltas["cpu_per_fg_pct"] > max_cpu_per_fg_increase_pct:
        regressions.append(
            {
                "metric": "cpu_per_fg",
                "baseline": baseline["metrics"]["cpu_per_fg"],
                "candidate": cm["cpu_per_fg"],
                "delta_pct": deltas["cpu_per_fg_pct"],
                "threshold_pct": max_cpu_per_fg_increase_pct,
            }
        )
    if (
        deltas["peak_memory_kb_pct"] is not None
        and deltas["peak_memory_kb_pct"] > max_peak_memory_increase_pct
    ):
        regressions.append(
            {
                "metric": "peak_memory_kb",
                "baseline": baseline["metrics"]["peak_memory_kb"],
                "candidate": cm["peak_memory_kb"],
                "delta_pct": deltas["peak_memory_kb_pct"],
                "threshold_pct": max_peak_memory_increase_pct,
            }
        )
    if (
        deltas["hangs_per_fg_hour_pct"] is not None
        and deltas["hangs_per_fg_hour_pct"] > max_hangs_per_fg_hour_increase_pct
    ):
        regressions.append(
            {
                "metric": "hangs_per_fg_hour",
                "baseline": baseline["metrics"]["hangs"]["per_fg_hour"],
                "candidate": cm["hangs"]["per_fg_hour"],
                "delta_pct": deltas["hangs_per_fg_hour_pct"],
                "threshold_pct": max_hangs_per_fg_hour_increase_pct,
            }
        )
    if cm["hangs"]["ge_2000ms"] > baseline["metrics"]["hangs"]["ge_2000ms"]:
        regressions.append(
            {
                "metric": "hangs_ge_2000ms",
                "baseline": baseline["metrics"]["hangs"]["ge_2000ms"],
                "candidate": cm["hangs"]["ge_2000ms"],
                "max_bucket": cm["hangs"]["max_bucket"],
            }
        )
    if (c_fmp_dur.get("ge_500ms") or 0) > 0:
        regressions.append(
            {
                "metric": "work_fmp_ge_500ms",
                "candidate_ge_500ms": c_fmp_dur.get("ge_500ms"),
                "max_bucket": c_fmp_dur.get("max_bucket"),
                "cpu_ms": c_fmp.get("cpu_ms"),
            }
        )

    return {
        "deltas_vs_baseline": deltas,
        "regressions": regressions,
        "passed": len(regressions) == 0,
    }


def _audit_missing_calendar_days(
    daily_records: list[dict[str, Any]],
    sightings: list[dict[str, Any]],
    min_build: int,
    now_utc: dt.datetime,
    default_tz: dt.timezone,
) -> list[dict[str, Any]]:
    """Audit calendar days after the latest delivered daily window up to today."""
    if not daily_records:
        return []
    latest = daily_records[-1]
    iv = latest.get("interval") or {}
    end_ep = iv.get("end_epoch")
    tz_off = iv.get("tz_offset_seconds", int(default_tz.utcoffset(None).total_seconds()))  # type: ignore[union-attr]
    if end_ep is None:
        return []
    device_key = latest.get("_device_key")
    scoped_sightings = (
        [s for s in sightings if s.get("device_key") == device_key]
        if device_key is not None
        else sightings
    )

    local_tz = dt.timezone(dt.timedelta(seconds=tz_off))
    now_ep = int(now_utc.timestamp())
    out: list[dict[str, Any]] = []
    cursor_ep = end_ep
    while cursor_ep < now_ep and len(out) < 7:
        next_ep = cursor_ep + 86400
        in_win = [s for s in scoped_sightings if cursor_ep <= s["epoch"] < next_ep]
        prior = [s for s in scoped_sightings if (cursor_ep - CARRYOVER_LOOKBACK_SECONDS) <= s["epoch"] < cursor_ep]
        carry = prior[-1] if prior else None
        builds = sorted({s["build"] for s in in_win})
        pre = [b for b in builds if b < min_build]
        closed = now_ep >= next_ep
        if not closed:
            if pre or (carry and carry["build"] < min_build):
                status = "in_progress_mixed_pre_cutoff"
            else:
                status = "in_progress_pure_post_cutoff"
        else:
            if pre or (carry and carry["build"] < min_build):
                status = "undelivered_and_mixed_pre_cutoff"
            else:
                status = "undelivered_pure_post_cutoff"
        b_dt = dt.datetime.fromtimestamp(cursor_ep, dt.timezone.utc)
        e_dt = dt.datetime.fromtimestamp(next_ep, dt.timezone.utc)
        out.append(
            {
                "local_window": f"{b_dt.astimezone(local_tz).strftime('%Y-%m-%d %H:%M:%S')}..{e_dt.astimezone(local_tz).strftime('%Y-%m-%d %H:%M:%S')} {format_tz_offset(tz_off)}",
                "begin_utc": b_dt.strftime("%Y-%m-%dT%H:%M:%SZ"),
                "end_utc": e_dt.strftime("%Y-%m-%dT%H:%M:%SZ"),
                "window_closed": closed,
                "carryover_build": carry["build"] if carry else None,
                "observed_builds": builds,
                "pre_cutoff_builds": pre,
                "sighting_count": len(in_win),
                "status": status,
                "can_qualify_for_pure_pass": not pre and not (carry and carry["build"] < min_build),
            }
        )
        cursor_ep = next_ep
    return out


def analyze_reports(
    reports_dir: Path,
    *,
    min_build: int,
    baseline_id: str | None = None,
    mixed_id: str | None = None,
    platform: str = "ios",
    tz_offset: str = "+09:00",
    signposts_path: Path | None = None,
    signposts_since: str | None = None,
    min_window_seconds: float = DAILY_MIN_SECONDS,
    max_window_seconds: float = DAILY_MAX_SECONDS,
    min_foreground_seconds: float = DEFAULT_MIN_FOREGROUND_SECONDS,
    strict_single_build: bool = False,
    now_utc: dt.datetime | None = None,
) -> dict[str, Any]:
    """Run complete MetricKit daily-window validation, build attribution, and comparison."""
    now = now_utc or dt.datetime.now(dt.timezone.utc)
    if now.tzinfo is None:
        now = now.replace(tzinfo=dt.timezone.utc)
    default_tz = parse_tz_offset(tz_offset)

    if not reports_dir.exists():
        files: list[Path] = []
    else:
        direct = sorted(reports_dir.glob("*.json"))
        nested = sorted(reports_dir.glob("*/*.json")) if not direct else []
        files = direct or nested

    sightings = collect_build_sightings(files, target_platform=platform, default_tz=default_tz)

    daily_candidates: list[dict[str, Any]] = []
    instantaneous: list[dict[str, Any]] = []
    partial_or_invalid: list[dict[str, Any]] = []
    telemetry_count = 0
    diagnostics: list[dict[str, Any]] = []
    watchdogs: list[dict[str, Any]] = []
    unreadable_files: list[str] = []
    other_platform_count = 0

    for path in files:
        try:
            raw = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, UnicodeDecodeError, ValueError):
            unreadable_files.append(path.name)
            continue
        if not isinstance(raw, dict):
            unreadable_files.append(path.name)
            continue

        payload = raw.get("payload") if isinstance(raw.get("payload"), dict) else raw
        kind = raw.get("kind")
        if kind is None:
            kind = "diagnostics" if any(k in payload for k in _DIAGNOSTIC_LIST_KEYS) else "metrics"

        if kind == "diagnostics":
            diag = parse_diagnostic_record(path, raw, payload, default_tz=default_tz)
            if platform != "all" and diag["platform"] != platform:
                other_platform_count += 1
                continue
            diagnostics.append(diag)
            for entry in diag["entries"]:
                if entry["watchdog"]:
                    watchdogs.append(
                        {
                            "file_id": diag["file_id"],
                            "received_at": diag["received_at"],
                            "timestamp_utc": diag["interval"]["begin_utc"],
                            "local_timestamp": diag["interval"]["local_begin"],
                            "build": entry["build"],
                            "app_version": entry["app_version"],
                            "diagnostic_type": entry["diagnostic_type"],
                            "exception_type": entry["exception_type"],
                            "exception_code": entry["exception_code"],
                            "signal": entry["signal"],
                            "watchdog": entry["watchdog"],
                            "stack_summary": entry["stack_summary"],
                            "signpost_events": entry["signpost_events"],
                        }
                    )
            continue

        rec = parse_metric_record(
            path,
            raw,
            payload,
            default_tz=default_tz,
            min_window_seconds=min_window_seconds,
            max_window_seconds=max_window_seconds,
            min_foreground_seconds=min_foreground_seconds,
        )
        if platform != "all" and rec["platform"] != platform:
            other_platform_count += 1
            continue

        wclass = rec["window_class"]
        if wclass == "telemetry":
            telemetry_count += 1
        elif wclass == "instantaneous":
            instantaneous.append(rec)
        elif wclass == "daily":
            daily_candidates.append(rec)
        else:
            partial_or_invalid.append(rec)

    # Deduplicate daily windows sharing identical (device, platform, begin_epoch, end_epoch).
    by_key: dict[tuple[Any, ...], list[dict[str, Any]]] = defaultdict(list)
    for rec in daily_candidates:
        iv = rec["interval"]
        key = (
            rec.get("_device_key"),
            rec["platform"],
            iv["begin_epoch"] if iv["begin_epoch"] is not None else iv["local_begin"],
            iv["end_epoch"] if iv["end_epoch"] is not None else iv["local_end"],
        )
        by_key[key].append(rec)

    deduped_daily: list[dict[str, Any]] = []
    duplicate_windows: list[dict[str, Any]] = []
    for _, group in sorted(by_key.items(), key=lambda kv: (kv[0][2] or 0, kv[0][3] or 0, str(kv[0][0] or ""))):
        group.sort(key=lambda r: (r.get("received_at") or "", r["file_id"]))
        canonical = group[0]
        deduped_daily.append(canonical)
        for dup in group[1:]:
            duplicate_windows.append(
                {
                    "kept_file_id": canonical["file_id"],
                    "duplicate_file_id": dup["file_id"],
                    "begin_utc": dup["interval"]["begin_utc"],
                    "end_utc": dup["interval"]["end_utc"],
                    "meta_build": dup["meta_build"],
                }
            )

    deduped_daily.sort(
        key=lambda r: (
            r["interval"]["begin_epoch"] or 0,
            r["interval"]["end_epoch"] or 0,
            r["file_id"],
        )
    )

    for rec in deduped_daily:
        rec["build_attribution"] = evaluate_build_attribution(
            rec, sightings, min_build=min_build, strict_single_build=strict_single_build
        )

    def _find_by_id(target: str | None) -> dict[str, Any] | None:
        if not target:
            return None
        target_name = Path(target).name
        for r in deduped_daily:
            if r["file_id"] == target_name or r["file_id"].startswith(target_name):
                return r
        return None

    baseline_rec = _find_by_id(baseline_id)
    mixed_rec = _find_by_id(mixed_id)
    qualifying = [r for r in deduped_daily if r["build_attribution"]["qualifies"]]
    candidate_rec = qualifying[-1] if qualifying else None

    # Rejected post-cutoff / post-baseline daily candidates (e.g. Dec 17 mixed window when it arrives).
    baseline_end = (baseline_rec or {}).get("interval", {}).get("end_epoch")
    rejected_daily = [
        {
            "file_id": r["file_id"],
            "interval": r["interval"],
            "meta_build": r["meta_build"],
            "build_attribution": r["build_attribution"],
        }
        for r in deduped_daily
        if not r["build_attribution"]["qualifies"]
        and (baseline_end is None or (r["interval"]["begin_epoch"] or 0) >= baseline_end)
    ]

    missing_days = _audit_missing_calendar_days(
        deduped_daily, sightings, min_build=min_build, now_utc=now, default_tz=default_tz
    )
    # Strip internal device scoping key so private device IDs never appear in sanitized outputs.
    for rec in deduped_daily:
        rec.pop("_device_key", None)

    # Diagnostic type summary (separate from daily metrics).
    diag_totals: Counter[str] = Counter()
    for d in diagnostics:
        for e in d["entries"]:
            diag_totals[e["diagnostic_type"]] += 1

    post_cutoff_diags = [
        d for d in diagnostics if any((e["build"] or 0) >= min_build for e in d["entries"])
    ]
    post_cutoff_cpu_or_hang_diags = [
        e
        for d in post_cutoff_diags
        for e in d["entries"]
        if e["diagnostic_type"] in ("cpu_exception", "hang_diagnostic")
    ]

    # Compare baseline vs mixed (preserved observation) and baseline vs qualifying candidate.
    mixed_vs_baseline = (
        compute_deltas(mixed_rec, baseline_rec) if (mixed_rec and baseline_rec) else None
    )

    if candidate_rec is None:
        verdict = "pending"
        a11_pass = False
        verdict_reason = "missing_qualifying_24h_daily_payload_at_or_after_min_build"
        candidate_eval = None
    elif baseline_rec is None:
        verdict = "pending"
        a11_pass = False
        verdict_reason = "missing_baseline_daily_payload"
        candidate_eval = None
    else:
        candidate_eval = evaluate_regression_checks(candidate_rec, baseline_rec)
        if post_cutoff_cpu_or_hang_diags:
            candidate_eval["passed"] = False
            candidate_eval["regressions"].append(
                {
                    "metric": "post_cutoff_cpu_or_hang_diagnostics",
                    "count": len(post_cutoff_cpu_or_hang_diags),
                }
            )
        if candidate_eval["passed"]:
            verdict = "pass"
            a11_pass = True
            verdict_reason = "qualifying_24h_daily_window_passed_all_checks"
        else:
            verdict = "regression"
            a11_pass = False
            verdict_reason = "persistent_regression_in_qualifying_24h_daily_window"

    effective_sp_since = signposts_since
    if effective_sp_since is None and deduped_daily:
        earliest_local = deduped_daily[0]["interval"].get("local_begin")
        if isinstance(earliest_local, str) and len(earliest_local) >= 10:
            effective_sp_since = earliest_local[:10]

    supplemental_signposts = (
        summarize_signpost_jsonl(
            signposts_path,
            target_platform=platform,
            tz=default_tz,
            since_local_date=effective_sp_since,
        )
        if signposts_path
        else {"available": False, "can_establish_daily_pass": False, "days": {}}
    )

    return {
        "schema": "laa.metrickit-window-comparison.v1",
        "generated_at_utc": now.strftime("%Y-%m-%dT%H:%M:%SZ"),
        "platform": platform,
        "min_build": min_build,
        "verdict": verdict,
        "a11_pass": a11_pass,
        "verdict_reason": verdict_reason,
        "inventory": {
            "files_scanned": len(files),
            "other_platform_skipped": other_platform_count,
            "unreadable_files": unreadable_files,
            "daily_valid_windows": len(deduped_daily),
            "qualifying_pure_windows": len(qualifying),
            "duplicate_windows": len(duplicate_windows),
            "instantaneous_payloads": len(instantaneous),
            "partial_or_invalid_windows": len(partial_or_invalid),
            "telemetry_sidecars": telemetry_count,
            "diagnostic_payloads": len(diagnostics),
        },
        "baseline": baseline_rec,
        "prior_mixed": mixed_rec,
        "prior_mixed_deltas_vs_baseline": mixed_vs_baseline,
        "qualifying_candidate": candidate_rec,
        "candidate_evaluation": candidate_eval,
        "all_daily_windows": deduped_daily,
        "rejected_post_baseline_daily_windows": rejected_daily,
        "duplicate_windows": duplicate_windows,
        "instantaneous_payloads": [
            {
                "file_id": r["file_id"],
                "received_at": r["received_at"],
                "meta_build": r["meta_build"],
                "outer_build": r["outer_build"],
                "interval": r["interval"],
                "disk_space_kb": r.get("disk_space_kb"),
            }
            for r in instantaneous
        ],
        "partial_or_invalid_windows": [
            {
                "file_id": r["file_id"],
                "window_class": r["window_class"],
                "rejection_reasons": r["rejection_reasons"],
                "interval": r.get("interval"),
                "meta_build": r.get("meta_build"),
            }
            for r in partial_or_invalid
        ],
        "missing_or_upcoming_calendar_days": missing_days,
        "diagnostics": {
            "totals_by_type": dict(sorted(diag_totals.items())),
            "records": diagnostics,
        },
        "watchdog_evidence": watchdogs,
        "supplemental_signposts": supplemental_signposts,
    }


def _fmt(val: Any, suffix: str = "", digits: int | None = None) -> str:
    if val is None:
        return "—"
    if isinstance(val, float) and digits is not None:
        return f"{val:.{digits}f}{suffix}"
    if isinstance(val, (int, float)) and not isinstance(val, bool):
        return f"{val:,.0f}{suffix}" if float(val).is_integer() else f"{val:,.2f}{suffix}"
    return f"{val}{suffix}"


def _fmt_pct(val: float | None) -> str:
    if val is None:
        return "—"
    sign = "+" if val > 0 else ""
    return f"{sign}{val:.1f}%"


def render_markdown(report: dict[str, Any]) -> str:
    """Render a concise, reviewer-ready sanitized Markdown comparison report."""
    lines: list[str] = []
    lines.append(f"# Hortensia 24h MetricKit Comparison (`min_build >= {report['min_build']}`)")
    lines.append("")
    lines.append(f"- Generated (UTC): `{report['generated_at_utc']}`")
    lines.append(f"- Platform: `{report['platform']}`")
    lines.append(f"- Verdict: **`{report['verdict'].upper()}`** (`a11_pass={report['a11_pass']}`, `{report['verdict_reason']}`)")
    inv = report["inventory"]
    lines.append(
        f"- Inventory: `daily={inv['daily_valid_windows']}` (`qualifying={inv['qualifying_pure_windows']}`), "
        f"`instantaneous={inv['instantaneous_payloads']}`, `partial/invalid={inv['partial_or_invalid_windows']}`, "
        f"`duplicates={inv['duplicate_windows']}`, `diagnostics={inv['diagnostic_payloads']}`, "
        f"`telemetry={inv['telemetry_sidecars']}`"
    )
    lines.append("")

    # Main comparison table across all delivered daily windows + qualifying candidate slot.
    cols: list[tuple[str, dict[str, Any] | None]] = []
    for rec in report["all_daily_windows"]:
        day = (rec["interval"]["local_begin"] or "?")[:10]
        tag = "baseline" if report["baseline"] and rec["file_id"] == report["baseline"]["file_id"] else (
            "mixed" if report["prior_mixed"] and rec["file_id"] == report["prior_mixed"]["file_id"] else (
                "qualifying" if report["qualifying_candidate"] and rec["file_id"] == report["qualifying_candidate"]["file_id"] else rec["build_attribution"]["status"]
            )
        )
        cols.append((f"`{rec['meta_build']}` ({day}, {tag})", rec))
    if report["qualifying_candidate"] is None:
        cols.append((f"`>={report['min_build']}` pure 24h", None))

    lines.append("## Daily MetricKit Comparison")
    lines.append("")
    header = "| Metric | " + " | ".join(label for label, _ in cols) + " | Mixed vs Baseline |"
    sep = "|---|" + "---:|" * len(cols) + "---:|"
    lines.append(header)
    lines.append(sep)

    mdelta = report.get("prior_mixed_deltas_vs_baseline") or {}

    def _row(label: str, getter: Any, delta_str: str = "—") -> None:
        vals = []
        for _, rec in cols:
            vals.append("PENDING" if rec is None else getter(rec))
        lines.append(f"| {label} | " + " | ".join(vals) + f" | {delta_str} |")

    _row("File ID", lambda r: f"`{r['file_id']}`")
    _row("Build attribution", lambda r: f"`{r['build_attribution']['status']}` ({','.join(str(b) for b in r['build_attribution']['observed_builds_in_window'])})")
    _row("Interval (s)", lambda r: _fmt(r["interval"]["duration_sec"], "s"))
    _row("Foreground time", lambda r: f"{_fmt(r['metrics']['foreground_sec'], 's', 1)} ({_fmt(r['metrics']['foreground_hours'], 'h', 4)})", _fmt_pct(mdelta.get("foreground_sec_pct")))
    _row("Background / Audio", lambda r: f"{_fmt(r['metrics']['background_sec'], 's', 0)} / {_fmt(r['metrics']['background_audio_sec'], 's', 0)}")
    _row("CPU time", lambda r: _fmt(r["metrics"]["cpu_sec"], "s", 1), _fmt_pct(mdelta.get("cpu_sec_pct")))
    _row("CPU / fg", lambda r: _fmt(r["metrics"]["cpu_per_fg"], "", 4), _fmt_pct(mdelta.get("cpu_per_fg_pct")))
    _row("GPU time", lambda r: _fmt(r["metrics"]["gpu_sec"], "s", 1), _fmt_pct(mdelta.get("gpu_sec_pct")))
    _row("GPU / fg", lambda r: _fmt(r["metrics"]["gpu_per_fg"], "", 4), _fmt_pct(mdelta.get("gpu_per_fg_pct")))
    _row("Peak memory", lambda r: _fmt(r["metrics"]["peak_memory_kb"], " kB"), _fmt_pct(mdelta.get("peak_memory_kb_pct")))
    _row("Avg suspended memory", lambda r: _fmt(r["metrics"]["avg_suspended_memory_kb"], " kB"), _fmt_pct(mdelta.get("avg_suspended_memory_kb_pct")))
    _row("Total hangs", lambda r: _fmt(r["metrics"]["hangs"]["total"]), _fmt_pct(mdelta.get("hangs_total_pct")))
    _row("Hangs / fg-hour", lambda r: _fmt(r["metrics"]["hangs"]["per_fg_hour"], "", 2), _fmt_pct(mdelta.get("hangs_per_fg_hour_pct")))
    _row("Hangs >=500ms / >=1000ms / >=2000ms", lambda r: f"{r['metrics']['hangs']['ge_500ms']} / {r['metrics']['hangs']['ge_1000ms']} / {r['metrics']['hangs']['ge_2000ms']}", _fmt_pct(mdelta.get("hangs_ge_500ms_pct")))
    _row("Hang p50 / p95 / max", lambda r: f"{r['metrics']['hangs']['p50_bucket']} / {r['metrics']['hangs']['p95_bucket']} / {r['metrics']['hangs']['max_bucket']}")
    _row("Hitch / Scroll hitch (ms/s)", lambda r: f"{_fmt(r['metrics']['hitch_ms_per_s'])} / {_fmt(r['metrics']['scroll_hitch_ms_per_s'])}", f"{_fmt_pct(mdelta.get('hitch_ms_per_s_pct'))} / {_fmt_pct(mdelta.get('scroll_hitch_ms_per_s_pct'))}")
    _row("Disk logical writes", lambda r: _fmt(r["metrics"]["disk_logical_writes_kb"], " kB"), _fmt_pct(mdelta.get("disk_logical_writes_kb_pct")))
    _row(
        "`hortensia.work.fmp` (n / CPU / max)",
        lambda r: (
            lambda sp: f"n={sp.get('count', '—')} / {_fmt(sp.get('cpu_ms'), 'ms')} / {(sp.get('durations') or {}).get('max_bucket', '—')}"
        )((r["metrics"].get("signposts") or {}).get("hortensia.work.fmp") or {}),
        _fmt_pct(mdelta.get("work_fmp_cpu_ms_pct")),
    )
    lines.append("")

    if report["missing_or_upcoming_calendar_days"]:
        lines.append("## Missing / Upcoming Calendar Windows (Build-Timeline Audit)")
        lines.append("")
        lines.append("| Local Window | Closed | Carryover Build | Observed Builds | Pre-Cutoff Builds | Status | Can Qualify Pure |")
        lines.append("|---|---|---|---|---|---|---|")
        for day in report["missing_or_upcoming_calendar_days"]:
            lines.append(
                f"| `{day['local_window']}` | `{day['window_closed']}` | `{day['carryover_build']}` | "
                f"`{day['observed_builds']}` | `{day['pre_cutoff_builds']}` | `{day['status']}` | `{day['can_qualify_for_pure_pass']}` |"
            )
        lines.append("")

    lines.append("## Watchdog Diagnostics (Recorded Separately From Daily Metrics)")
    lines.append("")
    if not report["watchdog_evidence"]:
        lines.append("- None observed for this platform.")
    else:
        for wd in report["watchdog_evidence"]:
            w = wd["watchdog"]
            lines.append(
                f"- `{wd['file_id']}` (build `{wd['build']}`, `{wd['local_timestamp']}`, received `{wd['received_at']}`): "
                f"type=`{wd['diagnostic_type']}`, code=`{w.get('termination_code')}`, "
                f"event=`{w.get('watchdog_event')}`, visibility=`{w.get('watchdog_visibility')}`, "
                f"timeout=`{w.get('grace_timeout')}`, appCPU=`{w.get('elapsed_app_cpu_sec')}s ({w.get('elapsed_app_cpu_pct')})`, "
                f"thermal=`{w.get('thermal_state')}`, topBinaries=`{wd['stack_summary']['attributed_top_binaries']}`"
            )
    lines.append("")

    lines.append("## All Diagnostics Summary By Type")
    lines.append("")
    lines.append(f"- Totals: `{report['diagnostics']['totals_by_type']}`")
    lines.append("")

    supp = report["supplemental_signposts"]
    if supp.get("available"):
        lines.append("## Supplemental JSONL Signposts (Leading Indicator Only — Cannot Establish Daily Pass)")
        lines.append("")
        lines.append("| Local Day | Surface | Outcome | n | sum_ms | p50_ms | p95_ms | max_ms | >=500ms |")
        lines.append("|---|---|---|---:|---:|---:|---:|---:|---:|")
        for day, entries in sorted(supp["days"].items()):
            for _, row in sorted(entries.items()):
                lines.append(
                    f"| `{day}` | `{row['surface']}` | `{row['outcome']}` | {row['n']} | "
                    f"{row['sum_ms']} | {row['p50_ms']} | {row['p95_ms']} | {row['max_ms']} | {row['ge_500ms']} |"
                )
        lines.append("")

    return "\n".join(lines) + "\n"


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Validate and compare MetricKit 24-hour daily windows with strict build attribution."
    )
    parser.add_argument("--reports-dir", type=Path, required=True, help="Device reports directory")
    parser.add_argument("--min-build", type=int, required=True, help="Minimum qualifying build number (inclusive)")
    parser.add_argument("--baseline", type=str, default=None, help="Baseline daily report filename or prefix")
    parser.add_argument("--mixed", type=str, default=None, help="Prior mixed daily report filename or prefix")
    parser.add_argument("--platform", type=str, default="ios", choices=("ios", "macos", "ipados", "watchos", "all"))
    parser.add_argument("--tz-offset", type=str, default="+09:00", help="Default local timezone offset")
    parser.add_argument("--signposts", type=Path, default=None, help="Optional supplemental signpost JSONL path")
    parser.add_argument("--signposts-since", type=str, default=None, help="Minimum local YYYY-MM-DD for supplemental signposts")
    parser.add_argument("--min-foreground-seconds", type=float, default=DEFAULT_MIN_FOREGROUND_SECONDS)
    parser.add_argument("--strict-single-build", action="store_true")
    parser.add_argument("--json-out", type=Path, default=None)
    parser.add_argument("--md-out", type=Path, default=None)
    parser.add_argument("--watchdog-out", type=Path, default=None)
    args = parser.parse_args(argv)

    report = analyze_reports(
        args.reports_dir,
        min_build=args.min_build,
        baseline_id=args.baseline,
        mixed_id=args.mixed,
        platform=args.platform,
        tz_offset=args.tz_offset,
        signposts_path=args.signposts,
        signposts_since=args.signposts_since,
        min_foreground_seconds=args.min_foreground_seconds,
        strict_single_build=args.strict_single_build,
    )

    if args.json_out:
        args.json_out.parent.mkdir(parents=True, exist_ok=True)
        args.json_out.write_text(json.dumps(report, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    if args.md_out:
        args.md_out.parent.mkdir(parents=True, exist_ok=True)
        args.md_out.write_text(render_markdown(report), encoding="utf-8")
    if args.watchdog_out:
        args.watchdog_out.parent.mkdir(parents=True, exist_ok=True)
        watchdog_doc = {
            "schema": "laa.metrickit-watchdog-evidence.v1",
            "generated_at_utc": report["generated_at_utc"],
            "platform": report["platform"],
            "min_build": report["min_build"],
            "diagnostic_totals_by_type": report["diagnostics"]["totals_by_type"],
            "watchdog_records": report["watchdog_evidence"],
        }
        args.watchdog_out.write_text(
            json.dumps(watchdog_doc, indent=2, ensure_ascii=False) + "\n", encoding="utf-8"
        )

    print(
        f"verdict={report['verdict']} a11_pass={report['a11_pass']} "
        f"reason={report['verdict_reason']} "
        f"daily={report['inventory']['daily_valid_windows']} "
        f"qualifying={report['inventory']['qualifying_pure_windows']} "
        f"watchdogs={len(report['watchdog_evidence'])}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
