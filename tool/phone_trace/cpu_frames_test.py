import json
from types import SimpleNamespace
import unittest

from cpu_frames import phase_samples, samples_in_trace
from trace_common import BEAT_NS


class PhaseTest(unittest.TestCase):
    def test_clocks_and_unsorted_samples(self):
        trace = SimpleNamespace(q=lambda _: [
            SimpleNamespace(clock_name='MONOTONIC', clock_value=20),
            SimpleNamespace(clock_name='BOOTTIME', clock_value=120),
        ])
        data = {'samples': [{'t': 2, 's': ['second']}, {'t': 1, 's': ['first']}]}
        self.assertEqual(samples_in_trace(trace, data), [(1100, ['first']), (2100, ['second'])])
        with self.assertRaises(ValueError):
            samples_in_trace(trace, {'samples': []})

    def test_counts_stack_once_per_sample_and_keeps_empty_slow_phase(self):
        spans = [SimpleNamespace(ts=0, dur=BEAT_NS),
                 SimpleNamespace(ts=BEAT_NS, dur=BEAT_NS + 1),
                 SimpleNamespace(ts=3*BEAT_NS, dur=BEAT_NS + 1)]
        trace = SimpleNamespace(ui_phases=lambda: [('PAINT', spans)], ms=lambda t: t/1e6)
        samples = [(BEAT_NS, ['paint', 'root [app]', 'root [app]']),
                   (2*BEAT_NS+1, ['past'])]
        first, empty = list(phase_samples(trace, samples))
        self.assertEqual(first[3], 1)
        self.assertEqual(json.loads(first[4]), [['root [app]', 1]])
        self.assertEqual(json.loads(first[5]), [['paint', 1]])
        self.assertEqual(empty[3:], [0, '[]', '[]'])


if __name__ == '__main__':
    unittest.main()
