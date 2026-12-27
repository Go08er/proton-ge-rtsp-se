#!/usr/bin/env python3
"""Unit test for scripts/home-scan.sh: every spelling of a home path and host name is found on a synthetic tree, and a
clean tree scores 0. Only synthetic HOME and HOST values are used; the real ones never reach the test or its files.
(SE4-P15 commit A: was the kit's home-scan-control self-test; now a tooling unit test.)"""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SCAN = ROOT / 'scripts/home-scan.sh'
# Built without a literal home path in the source, as test_artifact_privacy.py does, so the project privacy grep stays clean.
UNIX_HOME = '/' + 'home' + '/'
HOME = UNIX_HOME + 'kitscanuser'
HOST = 'kit-scan-host'
FORMS = ('home-forward', 'home-backslash', 'home-escaped', 'home-utf16le', 'host-8bit', 'host-utf16le', 'other-home')


def scan(tree):
    result = subprocess.run(['bash', str(SCAN), str(tree), HOME, HOST], text=True, capture_output=True, timeout=60)
    assert result.returncode == 0, result.stderr
    return dict(line.split(' ', 1) for line in result.stdout.splitlines())


@unittest.skipUnless(shutil.which('grep') and subprocess.run(['grep', '-P', 'x'], input=b'x', capture_output=True).returncode == 0,
                     'grep -P is unavailable')
class HomeScan(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='rtsp-home-scan-')
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)

    def write(self, name, data):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)

    def test_every_form_is_found_on_a_synthetic_tree(self):
        backslash = HOME.replace('/', '\\')
        self.write('a/forward', f'x{HOME}/y'.encode())
        self.write('a/backslash', f'x{backslash}'.encode())
        self.write('a/escaped', ('x' + HOME.replace('/', '\\\\')).encode())
        self.write('a/home16', HOME.encode('utf-16-le'))
        self.write('a/host8', f'on {HOST}.'.encode())
        self.write('a/host16', HOST.encode('utf-16-le'))
        self.write('a/other', (' ' + UNIX_HOME + 'someoneelse/x').encode())
        counts = scan(self.root / 'a')
        self.assertEqual(tuple(counts), FORMS)
        for form in FORMS:
            with self.subTest(form=form):
                self.assertGreaterEqual(int(counts[form]), 1)

    def test_each_form_is_counted_separately(self):
        self.write('b/host8', f'on {HOST}.'.encode())
        counts = scan(self.root / 'b')
        self.assertEqual(counts['host-8bit'], '1')
        for form in FORMS:
            if form != 'host-8bit':
                with self.subTest(form=form):
                    self.assertEqual(counts[form], '0')

    def test_clean_tree_scores_zero(self):
        self.write('clean/f', b'clean\n')
        self.write('clean/ci', (UNIX_HOME + 'runner/work/project\n').encode())
        self.assertEqual(scan(self.root / 'clean'), {form: '0' for form in FORMS})

    def test_usage_is_refused(self):
        result = subprocess.run(['bash', str(SCAN), str(self.root / 'absent'), HOME, HOST], capture_output=True, timeout=60)
        self.assertEqual(result.returncode, 2)
        self.assertEqual(subprocess.run(['bash', str(SCAN)], capture_output=True, timeout=60).returncode, 2)


if __name__ == '__main__':
    unittest.main()
