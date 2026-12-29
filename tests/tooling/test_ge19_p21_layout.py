#!/usr/bin/env python3
"""SE4-P21: offline checks of the pin, its series and the verify-preparation arm, against SE4-P20.1, which stays as it is.

  Pin       loads, and differs from SE4-P20.1's in the ID, the build name and the four keys of the two late FFmpeg patches only.
  Series    the 76 entries of SE4-P20.1 with the same skips, then the one patch of its own folder and nothing else.
  Files     the list of finished Wine files differs from SE4-P20.1's only in the files that this patch changes.
  Anchors   verify-preparation.sh's P21-1119-FINALIZE lines equal the pin's sha256, the series' digest and the sha256 of the list.
"""
import hashlib
from pathlib import Path
import re
import unittest

from test_ge19_p20_layout import (ADDED, PIN as P20, RELEASE as S20, ROOT, VERIFY, WINE_FILES as W20, entries, header, keys,
                                  shell)

ID = 'ge-proton11-19-se4-p21'
NAME = 'proton-ge-11-19-rtsp-se4-p21'
PIN = ROOT / 'config' / (ID + '.env')
SERIES = ROOT / 'patches' / ('series-' + ID + '-release')
WINE_FILES = ROOT / 'config' / ('wine-files-' + ID + '.tsv')
BUILD = ROOT / 'scripts/build-se4-p21.sh'
LATE = ['PIN_FFMPEG_RTMP_REPLY_PATCH_SHA256', 'PIN_FFMPEG_RTMP_REPLY_BLOBS', 'PIN_FFMPEG_HOST_LOOKUP_PATCH_SHA256',
        'PIN_FFMPEG_HOST_LOOKUP_BLOBS']
PATCHES = ('0141-winedmo-',)
FILES = {'dlls/mfplat/tests/network.c', 'dlls/winedmo/unix_demuxer.c'}


def touched(name):
    return set(re.findall(r'^\+\+\+ b/(\S+)', (ROOT / 'patches' / name).read_text(), re.M))


class Pin(unittest.TestCase):
    def test_loads(self):
        proc = shell('PINNED_GE_CONFIG="$1"; pinned_ge_load_config; echo "$PIN_ID $PIN_BUILD_NAME $PIN_PACKAGE_RELEASE"', str(PIN))
        self.assertEqual((proc.returncode, proc.stdout), (0, '%s %s 0\n' % (ID, NAME)), proc.stderr)

    def test_differs_from_p20_1_in_the_name_and_the_late_ffmpeg_patches_only(self):
        a, b = keys(P20), keys(PIN)
        self.assertEqual({k: b.get(k) for k in a if a[k] != b.get(k)}, {'PIN_ID': ID, 'PIN_BUILD_NAME': NAME})
        order = list(b)
        at = order.index(list(ADDED)[-1]) + 1
        self.assertEqual(order[at:at + 4], LATE)
        self.assertEqual(order[:at] + order[at + 4:], list(a))


class Series(unittest.TestCase):
    def test_the_76_entries_then_its_own_folder(self):
        names = entries(SERIES)
        self.assertEqual(names[:76], entries(S20))
        own = names[76:]
        self.assertEqual(len(own), 1)
        for name, start in zip(own, PATCHES):
            self.assertTrue(name.startswith(ID + '/' + start), name)
        self.assertEqual(sorted(p.name for p in (ROOT / 'patches' / ID).iterdir()), [n.split('/', 1)[1] for n in own])

    def test_the_same_skips_as_p20_1(self):
        rows = [re.findall(r'(?m)^#   (patches/\S+\.patch)\n#     ([0-9a-f]{64}) \(', '\n'.join(header(s))) for s in (S20, SERIES)]
        self.assertEqual(len(rows[1]), 8)
        self.assertEqual(rows[0], rows[1])

    def test_own_patches_have_the_header_of_the_series(self):
        for name in entries(SERIES)[76:]:
            text = (ROOT / 'patches' / name).read_text()
            head = text.split('\ndiff --git ')[0]
            module = name.split('/', 1)[1].split('-')[1]
            self.assertRegex(head, r'\AFrom: Go08er <149829787\+Go08er@users\.noreply\.github\.com>\n'
                             r'Subject: \[SE4-P21\] %s: [^\n]*[^\n.]\n\n\S' % module, name)
            self.assertNotRegex(head.split('\n', 1)[1], r'https?://|@[a-z]|\w/\w+#\d|/(?:run|home|mnt)/', name)
            for word in ('GIT binary patch', 'Binary files'):
                self.assertNotIn(word, text, name)

    def test_the_build_script_names_this_pin_and_series(self):
        text = BUILD.read_text()
        self.assertIn('config/' + PIN.name + '"', text)
        self.assertIn('patches/' + SERIES.name + '"', text)
        self.assertNotIn('p20', text.lower())


class WineFiles(unittest.TestCase):
    def test_only_the_files_of_the_own_patches_differ(self):
        self.assertEqual(set().union(*(touched(n) for n in entries(SERIES)[76:])), FILES)
        a, b = ({r[1]: r for r in (l.split('\t') for l in p.read_text().splitlines() if not l.startswith('#'))}
                for p in (W20, WINE_FILES))
        self.assertEqual(set(a), set(b))
        self.assertEqual({n for n in a if a[n] != b[n]}, FILES)
        self.assertEqual({b[n][0] for n in FILES}, {'series'})


class Anchors(unittest.TestCase):
    def test_finalize_lines_match_the_files(self):
        text = VERIFY.read_text()
        anchors = dict((name, value) for value, name in re.findall(r'=([0-9a-f]{64}) # P21-1119-FINALIZE:(\S+)\n', text))
        digest = shell('pinned_ge_series_digest "$1" "$2"', str(ROOT / 'patches'), str(SERIES))
        self.assertEqual(digest.returncode, 0, digest.stderr)
        self.assertEqual(anchors, {'pin-sha256': hashlib.sha256(PIN.read_bytes()).hexdigest(),
                                   'series-digest': digest.stdout.strip(),
                                   'wine-files': hashlib.sha256(WINE_FILES.read_bytes()).hexdigest()})
        self.assertEqual(text.count('# P21-1119-FINALIZE:'), 3)


if __name__ == '__main__':
    unittest.main(verbosity=2)
