from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from reader_capture import capture_plan, check_process, record, version


class CaptureTest(unittest.TestCase):
    def test_six_interleaved_rounds_or_one_diagnostic(self):
        self.assertEqual([name for _, name, _ in capture_plan(False)],
                         ['r-forward-1', 'r-scroll-1', 'r-forward-2', 'r-scroll-2',
                          'r-forward-3', 'r-scroll-3'])
        self.assertEqual(list(capture_plan(True)), [('r-forward', 'r-forward', 10000)])

    @patch('reader_capture.shell')
    def test_rejects_missing_apk_changed_pid_or_lost_focus(self, shell):
        shell.return_value = ''
        with self.assertRaises(RuntimeError):
            version('package')
        shell.return_value = '2'
        with self.assertRaises(RuntimeError):
            check_process('package', '1')
        shell.side_effect = ['1', 'other/activity']
        with self.assertRaises(RuntimeError):
            check_process('package', '1')

    @patch('reader_capture.version', return_value='a'*64)
    @patch('reader_capture.check_process')
    @patch('reader_capture.return_to_start')
    @patch('reader_capture.shell', return_value='1')
    @patch('reader_capture.body', return_value='reference')
    @patch('reader_capture.subprocess.run')
    def test_cold_start_never_samples_and_diagnostic_never_enters_report(
            self, run, body, shell, reset, check, version):
        with TemporaryDirectory() as directory:
            dest = Path(directory)/'capture'
            def command(args, **kwargs):
                if 'cold' in args:
                    (dest/'scene-cold.png').write_bytes(b'png')
            run.side_effect = command
            self.assertEqual(record('reference', dest, 'package', 'python', True), 0)
            commands = [c for c in run.call_args_list if 'env' in c.kwargs]
            self.assertEqual([c.kwargs['env']['NR_CPU'] for c in commands], ['', '1'])
            self.assertIn('--phases', run.call_args_list[-1].args[0])
            reset.assert_called_once()
            with self.assertRaises(FileExistsError):
                record('reference', dest, 'package', 'python', True)


if __name__ == '__main__':
    unittest.main()
