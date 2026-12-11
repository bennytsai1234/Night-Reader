"""用三輪的幀驗證模擬器卡頓報告。執行時用已裝 perfetto 的 Python。"""
from contextlib import redirect_stdout
from io import StringIO
import json
from pathlib import Path
import runpy
import sys
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from hitches import Hitch


class AttributionTest(unittest.TestCase):
    def test_render_only_round_does_not_supply_main_thread_peak(self):
        def hitch(at, gap, extra, ui):
            return Hitch(at=at, extra=extra, gap=gap, this_ui=ui, ui=ui,
                         ra=15, other=0, line='')

        rounds = [
            ([], [hitch(1484, 13.9, 1, 10)], 0, 0),
            ([], [hitch(1450, 21.6, 2, 4)], 0, 0),
            ([], [hitch(1490, 16.5, 1, 9)], 0, 0),
        ]
        with TemporaryDirectory() as tmp:
            folder = Path(tmp)
            for number in range(1, 4):
                (folder / f'scene-open-{number}.pftrace').touch()
            output = folder / 'report.json'
            console = StringIO()
            script = Path(__file__).with_name('emu_report.py')
            with (patch('trace_common.Trace'), patch('hitches.find', side_effect=rounds),
                  patch.object(sys, 'argv', [str(script), tmp, str(output)]),
                  redirect_stdout(console)):
                runpy.run_path(str(script))
            row, = json.loads(output.read_text())

        self.assertEqual(row['kind'], '主執行緒')
        self.assertEqual(row['rounds'], [1, 3])
        self.assertEqual(row['extra'], 1)
        self.assertEqual(row['offset'], 1490)
        self.assertIn('2/3 輪  多停 1 拍  最長間隔 16.5', console.getvalue())
        self.assertEqual(len(row['hits']), 3)


if __name__ == '__main__':
    unittest.main()
