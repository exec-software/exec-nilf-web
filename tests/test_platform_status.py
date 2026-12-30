"""Keep native Windows status bits when a job bootstrap relays code to Python."""
import io
import os
from pathlib import Path
import runpy
import subprocess
import sys
import unittest
from unittest.mock import patch


BOOTSTRAP = runpy.run_path(str(Path(__file__).resolve().parents[1] / 'scripts/test-platform.py'))['WINDOWS_BOOTSTRAP']


class WindowsStatus(unittest.TestCase):
    def test_signed_exit_preserves_native_bits(self):
        for raw in (0, 1, 125, 0x7fffffff, 0x80000000, 0xc00000fd, 0xffffffff):
            with self.subTest(raw=raw), patch('sys.stdin', io.TextIOWrapper(io.BytesIO(b'G'))), \
                    patch('subprocess.call', return_value=raw) as call, self.assertRaises(SystemExit) as raised:
                exec(BOOTSTRAP, {})
            call.assert_called_once()
            self.assertTrue(-(1 << 31) <= raised.exception.code < (1 << 31))
            self.assertEqual(raised.exception.code & 0xffffffff, raw)

    def test_job_barrier_still_required(self):
        with patch('sys.stdin', io.TextIOWrapper(io.BytesIO())), patch('subprocess.call') as call, \
                self.assertRaises(SystemExit) as raised:
            exec(BOOTSTRAP, {})
        call.assert_not_called()
        self.assertEqual(raised.exception.code, 125)

    @unittest.skipUnless(os.name == 'nt', 'Windows process exit codes are DWORDs')
    def test_actual_windows_child(self):
        # A normal exit with a known high-bit value tests relay without a crash.
        result = subprocess.run([sys.executable, '-I', '-S', '-c', BOOTSTRAP,
                                 sys.executable, '-I', '-S', '-c', 'raise SystemExit(-1073741571)'],
                                input=b'G', timeout=15)
        self.assertEqual(result.returncode, 0xc00000fd)


if __name__ == '__main__':
    unittest.main()
