#!/usr/bin/env python3
"""Unit test for scripts/kit-hash.py (the KIT.sha256 writer and checker), on synthetic kits in a temporary directory.
(SE4-P15 commit A: was the kit's own self-check; now a tooling unit test.)"""
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
TOOL = ROOT / 'scripts/kit-hash.py'


def run(*args, cwd=None):
    return subprocess.run([sys.executable, '-I', '-B', str(TOOL), *args], cwd=cwd, text=True, capture_output=True, timeout=60)


class KitHash(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='rtsp-kit-hash-')
        self.addCleanup(self.temp.cleanup)
        self.kit = Path(self.temp.name) / 'kit'
        for rel, text in (('README.md', 'kit\n'), ('checks/a.py', 'print(1)\n'), ('tier1/rows.tsv', 'row\t1\n'),
                          ('runs/r1/out.log', 'runtime\n'), ('prefixes/p/x', 'prefix\n'), ('.hidden', 'dot\n'),
                          ('.git/config', 'dot dir\n'), ('state.current', 'pointer\n'), ('appid.lock', 'lock\n'),
                          ('checks/__pycache__/a.pyc', 'cache\n')):
            path = self.kit / rel
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text)
        os.symlink('README.md', self.kit / 'link.md')

    def listed(self):
        return [line[66:] for line in (self.kit / 'KIT.sha256').read_text().splitlines()]

    def test_write_lists_regular_files_only_and_sha256sum_accepts_it(self):
        result = run(str(self.kit))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.listed(), ['./README.md', './checks/a.py', './tier1/rows.tsv'])
        body = (self.kit / 'KIT.sha256').read_bytes()
        self.assertIn(hashlib.sha256(body).hexdigest(), result.stdout)
        self.assertIn(hashlib.sha256(b'row\t1\n').hexdigest() + '  ./tier1/rows.tsv\n', body.decode())
        if shutil.which('sha256sum'):
            check = subprocess.run(['sha256sum', '--quiet', '-c', 'KIT.sha256'], cwd=self.kit, capture_output=True, timeout=60)
            self.assertEqual(check.returncode, 0, check.stderr)
        self.assertEqual(run(str(self.kit), '--check').returncode, 0)

    def test_check_fails_on_tamper_missing_and_unlisted_files(self):
        self.assertEqual(run(str(self.kit)).returncode, 0)
        saved = (self.kit / 'checks/a.py').read_text()
        (self.kit / 'checks/a.py').write_text('print(2)\n')
        result = run(str(self.kit), '--check')
        self.assertEqual(result.returncode, 1)
        self.assertIn('./checks/a.py', result.stderr)
        (self.kit / 'checks/a.py').write_text(saved)
        self.assertEqual(run(str(self.kit), '--check').returncode, 0)
        (self.kit / 'extra.sh').write_text('echo\n')
        result = run(str(self.kit), '--check')
        self.assertEqual(result.returncode, 1)
        self.assertIn('present, not as recorded: ./extra.sh', result.stderr)
        (self.kit / 'extra.sh').unlink()
        (self.kit / 'tier1/rows.tsv').unlink()
        result = run(str(self.kit), '--check')
        self.assertEqual(result.returncode, 1)
        self.assertIn('./tier1/rows.tsv', result.stderr)

    def test_runtime_state_does_not_disturb_the_check(self):
        self.assertEqual(run(str(self.kit)).returncode, 0)
        (self.kit / 'runs/r2').mkdir()
        (self.kit / 'runs/r2/new.log').write_text('more runtime\n')
        (self.kit / 'other.current').write_text('pointer\n')
        self.assertEqual(run(str(self.kit), '--check').returncode, 0)

    def test_check_requires_a_list_and_bad_usage_is_refused(self):
        self.assertEqual(run(str(self.kit), '--check').returncode, 1)
        self.assertEqual(run(str(self.kit), '--bogus').returncode, 2)
        self.assertEqual(run(str(self.kit / 'absent')).returncode, 2)
        self.assertEqual(run().returncode, 2)

    def test_symlinked_list_is_refused(self):
        os.symlink('README.md', self.kit / 'KIT.sha256')
        self.assertEqual(run(str(self.kit)).returncode, 1)
        self.assertEqual((self.kit / 'README.md').read_text(), 'kit\n')
        self.assertEqual(run(str(self.kit), '--check').returncode, 1)


if __name__ == '__main__':
    unittest.main()
