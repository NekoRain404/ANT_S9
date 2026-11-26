# SPDX-License-Identifier: GPL-2.0-only
"""Synthetic inputs test the bench report; none are physical clock evidence."""
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

TOOL = Path(__file__).resolve().parents[1] / 'tools' / 'check-clock-trace.py'
# Deliberately arbitrary synthetic limits, not an electrical recommendation.
LIMITS = dict(min_voltage_v=-0.15, vil_max_v=0.7, switching_v=1.5, vih_min_v=2.4,
              max_voltage_v=3.3, period_min_ns=9.0, period_max_ns=11.0,
              half_cycle_min_ns=4.2, half_cycle_max_ns=5.8, max_period_pk_pk_ns=0.15,
              max_sample_gap_ns=0.25, min_cycles_per_polarity=8)


def trace(*, high_ns=5, offsets=None, overshoot=False, gap=False, cycles=12):
    # 0.1 ns spacing and 0.6 ns linear edges, with the offset applied to both edges.
    edges = [(i * 10 + (offsets or {}).get(i, 0) + dt, after)
             for i in range(-1, cycles + 1) for dt, after in ((0, 3.0), (high_ns, 0.0))]
    lines = ['time_s,voltage_v\n']
    for i in range(-24, cycles * 100 + 21):
        if gap and 200 <= i < 210:
            continue
        t = i / 10 + 0.035
        lo = 0.0
        for edge, hi in edges:
            if t < edge - 0.3:
                break
            if t < edge + 0.3:
                lo += (hi - lo) * (t - edge + 0.3) / 0.6
                break
            lo = hi
        if overshoot and i == 20:
            lo = 3.65
        lines.append(f'{t*1e-9:.13g},{lo:.8f}\n')
    return ''.join(lines)


class ClockTraceTest(unittest.TestCase):
    def run_tool(self, waveform, limits=LIMITS):
        with tempfile.TemporaryDirectory() as tmp:
            waveform_path = Path(tmp) / 'clock.csv'
            waveform_path.write_text(waveform, encoding='ascii')
            limits_path = Path(tmp) / 'limits.json'
            limits_path.write_text(json.dumps(limits), encoding='ascii')
            result = subprocess.run([sys.executable, str(TOOL), str(waveform_path), str(limits_path)],
                                    capture_output=True, text=True, check=False)
            if result.returncode == 2:
                return result, None
            self.assertTrue(result.stdout.startswith('{'), result.stderr)
            return result, json.loads(result.stdout)

    def test_normal_clock_binds_report_to_input_and_limits(self):
        raw = trace()
        result, report = self.run_tool(raw)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(report['result'], 'trace-within-supplied-limits')
        self.assertEqual(report['trace_sha256'], hashlib.sha256(raw.encode()).hexdigest())
        self.assertEqual(report['limits_sha256'], hashlib.sha256(json.dumps(LIMITS).encode()).hexdigest())
        self.assertAlmostEqual(report['rising_period_ns']['mean'], 10)
        self.assertAlmostEqual(report['falling_period_ns']['mean'], 10)
        self.assertAlmostEqual(report['high_width_ns']['min'], 5)
        self.assertAlmostEqual(report['low_width_ns']['min'], 5)
        self.assertGreaterEqual(report['falling_period_ns']['count'], 8)

    def test_average_100_mhz_is_not_enough_for_ddr(self):
        result, report = self.run_tool(trace(high_ns=7))
        self.assertEqual(result.returncode, 1)
        self.assertAlmostEqual(report['rising_period_ns']['mean'], 10)
        self.assertIn('high width outside supplied limits', report['failures'])
        self.assertIn('low width outside supplied limits', report['failures'])

    def test_jitter_and_overvoltage_detected(self):
        result, report = self.run_tool(trace(offsets={3: 0.3}, overshoot=True))
        self.assertEqual(result.returncode, 1)
        self.assertIn('rising period peak-to-peak exceeds supplied limit', report['failures'])
        self.assertIn('falling period peak-to-peak exceeds supplied limit', report['failures'])
        self.assertIn('voltage outside supplied limits', report['failures'])

    def test_crossing_without_qualified_high_plateau(self):
        # Clamp the whole record above switching threshold but below VIH.
        lines = trace().splitlines()
        raw = lines[0] + '\n' + ''.join(f'{t},{min(float(v), 1.9)}\n'
                                        for t, v in (line.split(',') for line in lines[1:]))
        result, report = self.run_tool(raw)
        self.assertEqual(result.returncode, 1)
        self.assertIn('high half-cycle without two consecutive qualified samples', report['failures'])

    def test_threshold_recrossing_does_not_disappear(self):
        lines = trace().splitlines()
        # A sampled dropout during a high pulse creates two extra crossings.
        for i, line in enumerate(lines[1:], 1):
            t, v = line.split(',')
            if 22.19e-9 < float(t) < 22.39e-9:
                lines[i] = f'{t},0.0'
        result, report = self.run_tool('\n'.join(lines) + '\n')
        self.assertEqual(result.returncode, 1)
        self.assertIn('low width outside supplied limits', report['failures'])
        self.assertIn('rising period outside supplied limits', report['failures'])

    def test_floating_and_sparse_acquisitions_do_not_pass(self):
        result, report = self.run_tool('time_s,voltage_v\n' + ''.join(f'{i*1e-10},1.5\n' for i in range(250)))
        self.assertEqual(result.returncode, 1)
        self.assertIn('too few complete rising periods', report['failures'])
        result, _ = self.run_tool(trace(gap=True))
        self.assertEqual(result.returncode, 2)
        self.assertIn('sample gap', result.stderr)
        result, report = self.run_tool(trace(cycles=3))
        self.assertEqual(result.returncode, 1)
        self.assertIn('too few complete falling periods', report['failures'])

    def test_malformed_or_wrong_unit_input_is_not_evidence(self):
        for defective, hint in (
            ('time_ns,voltage_v\n0,0\n1,0\n', 'time_s,voltage_v'),
            ('time_s,voltage_v\n0,NaN\n', 'finite'),
            ('time_s,voltage_v\n0,0\n0,1\n', 'strictly increasing'),
            ('time_s,voltage_v\n0,0,0\n', 'two columns'),
        ):
            with self.subTest(defective=defective):
                result, _ = self.run_tool(defective)
                self.assertEqual(result.returncode, 2)
                self.assertIn(hint, result.stderr)
        result, _ = self.run_tool(trace(), LIMITS | {'max_sample_gap_ns': 3})
        self.assertEqual(result.returncode, 2)
        self.assertIn('one quarter', result.stderr)
        result, _ = self.run_tool(trace(), LIMITS | {'max_voltage_v': True})
        self.assertEqual(result.returncode, 2)
        self.assertIn('number', result.stderr)


if __name__ == '__main__':
    unittest.main()
