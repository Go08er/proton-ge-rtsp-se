#!/usr/bin/env python3
"""The exact Wine file list: a small made-up tree, and the committed lists against their series."""
import hashlib
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
CHECK = ROOT / 'scripts/check-wine-file-list.py'
COMMITTED = (('series-ge-proton11-19-se4-p20-release', 'wine-files-ge-proton11-19-se4-p20.tsv', 45),
             ('series-ge-proton11-19-se4-p21-release', 'wine-files-ge-proton11-19-se4-p21.tsv', 46))
PATCH = '''--- a/dlls/a/main.c
+++ b/dlls/a/main.c
@@ -1 +1 @@
-old
+new
--- /dev/null
+++ b/include/new.h
@@ -0,0 +1 @@
+header
'''


class MadeUpTree(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.tree = self.root / 'wine'
        for name, text in {'dlls/a/main.c': 'new\n', 'dlls/a/other.c': 'other\n', 'dlls/a/tests/t.c': 'test\n',
                           'include/new.h': 'header\n', 'dlls/b/far.c': 'far\n'}.items():
            (self.tree / name).parent.mkdir(parents=True, exist_ok=True)
            (self.tree / name).write_text(text)
        (self.root / 'patches/s').mkdir(parents=True)
        (self.root / 'patches/s/1.patch').write_text(PATCH)
        self.series = self.root / 'series'
        self.series.write_text('# comment\ns/1.patch\n')
        self.list = self.root / 'list.tsv'
        self.run_check(0, '--write', '--generated', 'include/config.h.in~')

    def run_check(self, status, *extra):
        result = subprocess.run([sys.executable, '-B', str(CHECK), '--wine-tree', str(self.tree), '--series', str(self.series),
                                 '--patch-root', str(self.root / 'patches'), '--list', str(self.list), *extra],
                                text=True, capture_output=True, timeout=60)
        self.assertEqual(result.returncode, status, result.stdout + result.stderr)
        return result.stdout + result.stderr

    def test_the_tree_the_list_was_made_from_passes(self):
        self.assertIn('2 files of the series equal, 2 other names complete', self.run_check(0))

    def test_a_changed_byte_stops(self):
        (self.tree / 'dlls/a/main.c').write_text('neW\n')
        self.assertIn('changed file: dlls/a/main.c', self.run_check(1))

    def test_a_missing_file_stops(self):
        (self.tree / 'include/new.h').unlink()
        self.assertIn('missing file: include/new.h', self.run_check(1))

    def test_a_missing_neighbour_stops(self):
        (self.tree / 'dlls/a/other.c').unlink()
        self.assertIn('missing file: dlls/a/other.c', self.run_check(1))

    def test_an_extra_file_or_folder_stops(self):
        (self.tree / 'dlls/a/extra.c').write_text('extra\n')
        (self.tree / 'include/more').mkdir()
        output = self.run_check(1)
        self.assertIn('extra file: dlls/a/extra.c', output)
        self.assertIn('extra file: include/more/', output)

    def test_a_link_in_place_of_a_file_stops(self):
        path = self.tree / 'dlls/a/main.c'
        path.rename(self.root / 'main.c')
        path.symlink_to(self.root / 'main.c')
        self.assertIn('changed file: dlls/a/main.c', self.run_check(1))

    def test_the_generated_name_may_be_there_or_not(self):
        self.run_check(0)
        (self.tree / 'include/config.h.in~').write_text('generated\n')
        self.run_check(0)

    def test_a_patch_that_touches_one_more_file_stops(self):
        (self.root / 'patches/s/2.patch').write_text('--- a/dlls/b/far.c\n+++ b/dlls/b/far.c\n@@ -1 +1 @@\n-near\n+far\n')
        self.series.write_text('s/1.patch\ns/2.patch\n')
        self.assertIn('the series touches a file that is not listed: dlls/b/far.c', self.run_check(1))

    def test_a_listed_file_no_patch_touches_stops(self):
        digest = hashlib.sha256(b'far\n').hexdigest()
        self.list.write_text(self.list.read_text() + f'series\tdlls/b/far.c\t{digest}\n')
        self.assertIn('listed, but the series does not touch it: dlls/b/far.c', self.run_check(1))

    def test_a_damaged_list_stops(self):
        good = self.list.read_text()
        for row in ('series\tdlls/a/main.c\tshort\n', 'other\t../outside\n', 'unknown\tx\n', 'other\tdlls/a/other.c\n'):
            with self.subTest(row=row):
                self.list.write_text(good + row)
                self.run_check(1)


class CommittedList(unittest.TestCase):
    def test_it_names_exactly_the_files_of_its_series(self):
        for series, names, count in COMMITTED:
            with self.subTest(series=series):
                self.compare(ROOT / 'patches' / series, ROOT / 'config' / names, count)

    def compare(self, series, names, count):
        rows = [line.split('\t') for line in names.read_text().splitlines() if not line.startswith('#')]
        listed = sorted(row[1] for row in rows if row[0] == 'series')
        entries = [line for line in series.read_text().splitlines() if line and not line.startswith('#')]
        output = subprocess.run(['git', 'apply', '--numstat', *(str(ROOT / 'patches' / entry) for entry in entries)],
                                text=True, capture_output=True, check=True, timeout=60).stdout
        self.assertEqual(listed, sorted({line.split('\t')[2] for line in output.splitlines()}))
        self.assertEqual(len(listed), count)
        self.assertEqual([row[1:] for row in rows if row[0] == 'generated'], [['include/config.h.in~']])


if __name__ == '__main__':
    unittest.main()
