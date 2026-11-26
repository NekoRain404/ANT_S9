#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Compare sampled oscilloscope data with explicitly supplied bench limits."""
import argparse
import csv
import hashlib
import io
import json
import math
from pathlib import Path
import sys


VOLTAGE_KEYS = ('min_voltage_v', 'vil_max_v', 'switching_v', 'vih_min_v', 'max_voltage_v')
TIME_KEYS = ('period_min_ns', 'period_max_ns', 'half_cycle_min_ns', 'half_cycle_max_ns',
             'max_period_pk_pk_ns', 'max_sample_gap_ns')
COUNT_KEY = 'min_cycles_per_polarity'


def bounded_read(path, max_bytes):
    with path.open('rb') as source:
        data = source.read(max_bytes + 1)
    if len(data) > max_bytes:
        raise ValueError(f'{path.name} exceeds {max_bytes} bytes; select one contiguous record')
    return data


def unique_object(pairs):
    data = dict(pairs)
    if len(data) != len(pairs):
        raise ValueError('duplicate key in the bench limits')
    return data


def parse_limits(raw):
    limits = json.loads(raw, object_pairs_hook=unique_object)
    if not isinstance(limits, dict) or limits.keys() != {*VOLTAGE_KEYS, *TIME_KEYS, COUNT_KEY}:
        raise ValueError('limits must contain exactly the documented keys')
    for k in VOLTAGE_KEYS + TIME_KEYS:
        if type(limits[k]) not in (int, float) or not math.isfinite(limits[k]):
            raise ValueError(f'{k} must be a finite number')
    low, vil, switching, vih, high = (limits[k] for k in VOLTAGE_KEYS)
    if not low <= vil < switching < vih <= high:
        raise ValueError('voltage limits must satisfy min <= VIL < switching < VIH <= max')
    for k in ('period', 'half_cycle'):
        if not 0 < limits[f'{k}_min_ns'] <= limits[f'{k}_max_ns']:
            raise ValueError(f'{k} requires 0 < min <= max')
    if not 0 < limits['max_sample_gap_ns'] <= limits['half_cycle_min_ns'] / 4:
        raise ValueError('max_sample_gap_ns must be positive and at most one quarter of the minimum half-cycle')
    if limits['max_period_pk_pk_ns'] <= 0:
        raise ValueError('max_period_pk_pk_ns must be positive')
    if type(limits[COUNT_KEY]) is not int or limits[COUNT_KEY] < 2:
        raise ValueError(f'{COUNT_KEY} must be an integer >= 2')
    return limits


class Stats:
    def __init__(self):
        self.n = 0
        self.mean = 0.0
        self.lo = math.inf
        self.hi = -math.inf

    def push(self, value):
        self.n += 1
        self.mean += (value - self.mean) / self.n
        self.lo = min(self.lo, value)
        self.hi = max(self.hi, value)

    def report(self):
        if self.n == 0:
            return {'count': 0, 'min': None, 'max': None, 'mean': None, 'peak_to_peak': None}
        return {'count': self.n, 'min': self.lo, 'max': self.hi, 'mean': self.mean,
                'peak_to_peak': self.hi - self.lo}


def measure(raw, limits):
    raw_rows = csv.reader(io.StringIO(raw.decode('utf-8-sig'), newline=''), strict=True)
    if next(raw_rows, None) != ['time_s', 'voltage_v']:
        raise ValueError('expected CSV header time_s,voltage_v')
    _, vil, switching, vih, _ = (limits[k] for k in VOLTAGE_KEYS)
    periods = {p: Stats() for p in ('rising', 'falling')}
    widths = {p: Stats() for p in ('high', 'low')}
    runs = {p: 0 for p in widths}
    last_edge = {'rising': None, 'falling': None}
    gaps, levels = Stats(), Stats()
    origin = prev_t = prev_v = side = crossing = None
    level_run = level_run_max = 0
    for row in raw_rows:
        if len(row) != 2:
            raise ValueError(f'CSV line {raw_rows.line_num} must have exactly two columns')
        t, voltage = map(float, row)
        if not (math.isfinite(t) and math.isfinite(voltage)):
            raise ValueError(f'non-finite reading on CSV line {raw_rows.line_num}; expected finite values')
        if origin is None:
            origin = t
        t = (t - origin) * 1e9  # nanoseconds relative to first reading
        if not math.isfinite(t):
            raise ValueError('invalid normalized trace time')
        levels.push(voltage)
        new_side = voltage >= switching
        if prev_t is not None:
            gap = t - prev_t
            if gap <= 0:
                raise ValueError(f'time must be strictly increasing on CSV line {raw_rows.line_num}')
            if gap > limits['max_sample_gap_ns']:
                raise ValueError(f'sample gap {gap:g} ns exceeds the supplied limit on CSV line {raw_rows.line_num}')
            gaps.push(gap)
            if side != new_side:
                dv = voltage - prev_v
                if not math.isfinite(dv):
                    raise ValueError('voltage span cannot be interpolated')
                now = prev_t + (switching - prev_v) / dv * gap
                edge = 'rising' if new_side else 'falling'
                old_edge = last_edge[edge]
                if old_edge is not None:
                    periods[edge].push(now - old_edge)
                if crossing is not None:  # first and last partial half-cycles do not count
                    name = 'high' if side else 'low'
                    widths[name].push(now - crossing)
                    if level_run_max < 2:
                        runs[name] += 1
                last_edge[edge] = crossing = now
                level_run = level_run_max = 0
        good_level = (voltage >= vih) if new_side else (voltage <= vil)
        level_run = level_run + 1 if good_level else 0
        level_run_max = max(level_run, level_run_max)
        prev_t, prev_v, side = t, voltage, new_side

    if gaps.n == 0:
        raise ValueError('CSV must contain at least two samples')
    failures = []
    if levels.lo < limits['min_voltage_v'] or levels.hi > limits['max_voltage_v']:
        failures.append('voltage outside supplied limits')
    for edge, result in periods.items():
        if result.n < limits[COUNT_KEY]:
            failures.append(f'too few complete {edge} periods')
        if result.n and (result.lo < limits['period_min_ns'] or result.hi > limits['period_max_ns']):
            failures.append(f'{edge} period outside supplied limits')
        if result.n and result.hi - result.lo > limits['max_period_pk_pk_ns']:
            failures.append(f'{edge} period peak-to-peak exceeds supplied limit')
    for polarity, result in widths.items():
        if result.n and (result.lo < limits['half_cycle_min_ns'] or result.hi > limits['half_cycle_max_ns']):
            failures.append(f'{polarity} width outside supplied limits')
        if runs[polarity]:
            failures.append(f'{polarity} half-cycle without two consecutive qualified samples')

    return {
        'result': 'trace-outside-supplied-limits' if failures else 'trace-within-supplied-limits',
        'failures': failures,
        'sample_count': levels.n,
        'observed_voltage_v': {'min': levels.lo, 'max': levels.hi},
        'largest_sample_gap_ns': gaps.hi,
        'rising_period_ns': periods['rising'].report(),
        'falling_period_ns': periods['falling'].report(),
        'high_width_ns': widths['high'].report(),
        'low_width_ns': widths['low'].report(),
        'unqualified_half_cycles': runs,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('csv', type=Path, help='one contiguous raw record with time_s,voltage_v header')
    parser.add_argument('limits', type=Path, help='reviewed JSON limits; no electrical defaults')
    args = parser.parse_args()
    try:
        limits_raw = bounded_read(args.limits, 8192)
        limits = parse_limits(limits_raw)
        trace = bounded_read(args.csv, 64 * 1024 * 1024)
        report = measure(trace, limits)
        report.update(trace_sha256=hashlib.sha256(trace).hexdigest(),
                      limits_sha256=hashlib.sha256(limits_raw).hexdigest(), limits=limits)
        print(json.dumps(report, indent=2, allow_nan=False))
    except (OSError, ValueError, csv.Error, OverflowError, RecursionError) as exc:
        print(f'Invalid clock evidence input: {exc}', file=sys.stderr)
        return 2
    return bool(report['failures'])


if __name__ == '__main__':
    sys.exit(main())
