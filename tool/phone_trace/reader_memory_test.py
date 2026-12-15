"""長捲取樣要區分配置量、常駐量和分攤量，跨程序的結果不能混在一起。"""
import unittest

from reader_memory import parse_memory


SAMPLE = """2789
  Native Heap   102623   101216    1400   2040   103568   131592   120192   5373
         Native Heap:   101216                         103568
           TOTAL PSS:   279818     TOTAL RSS:   372188     TOTAL SWAP PSS:     7021
"""


class MemoryTest(unittest.TestCase):
    def test_native_alloc_is_separate_from_pss_and_capacity(self):
        self.assertEqual(parse_memory(SAMPLE, '2789'), (279818, 372188, 7021, 120192))

    def test_zero_total_swap_means_zero_proportional_swap(self):
        raw = SAMPLE.replace('TOTAL SWAP PSS:     7021', 'TOTAL SWAP (KB):        0')
        self.assertEqual(parse_memory(raw, '2789'), (279818, 372188, 0, 120192))

    def test_total_swap_cannot_substitute_for_proportional_swap(self):
        for value in ('1', '01', '0 x', ''):
            raw = SAMPLE.replace('TOTAL SWAP PSS:     7021', f'TOTAL SWAP (KB):   {value}')
            with self.subTest(value=value), self.assertRaises(ValueError):
                parse_memory(raw, '2789')

    def test_restarted_app(self):
        with self.assertRaises(RuntimeError):
            parse_memory(SAMPLE, '3102')

    def test_incomplete_dump(self):
        with self.assertRaises(ValueError):
            parse_memory(SAMPLE.split('TOTAL PSS')[0], '2789')
