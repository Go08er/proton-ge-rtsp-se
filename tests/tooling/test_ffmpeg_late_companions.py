#!/usr/bin/env python3
"""Offline checks of the two FFmpeg companions that SE4-P21 applies last: RTMP_REPLY, then HOST_LOOKUP (PIN_FFMPEG_*_PATCH_SHA256
and PIN_FFMPEG_*_BLOBS).

Each patch leaves the pinned blobs and starts from those the companions before it leave. The loader takes the keys only in pairs,
well formed and with the companion before. Their blobs are the final ones. Without the keys nothing changes.
"""
import hashlib
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
COMMON = ROOT / 'scripts/pinned-ge-common.sh'
APPLY = ROOT / 'scripts/apply-pinned-ffmpeg-security-series.sh'
PIN = ROOT / 'config/ge-proton11-19-se4-p21.env'
P20 = ROOT / 'config/ge-proton11-19-se4-p20.env'
ENV = dict(os.environ, GIT_NO_LAZY_FETCH='1', PACKAGE_RELEASE='0')
# In the order in which they are applied. The first ones are older.
BEFORE = ('WAKE_FD', 'EXPORTS', 'HLS_RTMP')
LATE = {'RTMP_REPLY': 'ffmpeg-rtmp-keep-reading-after-a-failed-reply.patch',
        'HOST_LOOKUP': 'ffmpeg-http-stop-retrying-a-host-that-does-not-exist.patch'}


def shell(script, *args):
    return subprocess.run(['bash', '-eu', '-o', 'pipefail', '-c', 'source "$1"; shift; ' + script, 'x', str(COMMON), *args],
                          env=ENV, text=True, capture_output=True, timeout=120)


def values(key):
    text = PIN.read_text()
    return [re.search('^PIN_FFMPEG_%s_%s=(.*)$' % (key, part), text, re.M)[1] for part in ('PATCH_SHA256', 'BLOBS')]


def blobs(key):
    return dict(entry.split(':') for entry in values(key)[1].split(','))


def lines(key, sha, files):
    return 'PIN_FFMPEG_%s_PATCH_SHA256=%s\nPIN_FFMPEG_%s_BLOBS=%s\n' % (key, sha, key, files)


class LateCompanions(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix='rtsp-ffmpeg-late-')
        self.addCleanup(temp.cleanup)
        self.config = Path(temp.name) / 'pin.env'

    def load(self, text, script='true'):
        self.config.write_text(text)
        return shell('PINNED_GE_CONFIG="$1"; pinned_ge_load_config; ' + script, str(self.config))

    def without(self, *names):
        return ''.join(l + '\n' for l in PIN.read_text().splitlines() if not l.startswith(tuple('PIN_FFMPEG_%s_' % n for n in names)))

    def test_the_pinned_patches_leave_the_pinned_blobs(self):
        now = {}
        for key in BEFORE:
            now.update(blobs(key))
        for key, name in LATE.items():
            patch = ROOT / 'patches/proposed' / name
            text = patch.read_text()
            self.assertEqual(hashlib.sha256(patch.read_bytes()).hexdigest(), values(key)[0], key)
            rows = re.findall(r'^diff --git a/(\S+) b/\1\nindex ([0-9a-f]{40})\.\.([0-9a-f]{40}) 100644$', text, re.M)
            self.assertEqual(len(rows), text.count('\ndiff --git '), key)
            self.assertEqual({path: new for path, _, new in rows}, blobs(key), key)
            for path, old, new in rows:   # applied in this order
                self.assertEqual(old, now.get(path, old), path)
                now[path] = new

    def test_the_patches_have_the_header_of_the_proposed_ones(self):
        for name in LATE.values():
            head = (ROOT / 'patches/proposed' / name).read_text().split('\ndiff --git ')[0]
            self.assertRegex(head, r'\AFrom: Go08er <149829787\+Go08er@users\.noreply\.github\.com>\nSubject: \[PATCH\] avformat')
            self.assertIn('This is not an upstream FFmpeg commit.', head)
            self.assertNotRegex(head.split('\n', 1)[1], r'https?://|@[a-z]|\w/\w+#\d|/(?:run|home|mnt)/')

    def test_their_blobs_are_the_final_ones(self):
        paths = ('libavformat/rtmpproto.c', 'libavformat/http.c', 'libavformat/hls.c', 'libavformat/tcp.c', 'libavformat/dict.c')
        script = ''.join('pinned_ge_ffmpeg_final_blob %s none; ' % p for p in paths)
        reply, host, hls, exports = (blobs(k) for k in ('RTMP_REPLY', 'HOST_LOOKUP', 'HLS_RTMP', 'EXPORTS'))
        rtmp, http, playlist, tcp, other = paths
        for text, expected in ((PIN.read_text(), [reply[rtmp], host[http], hls[playlist], host[tcp], 'none']),
                               (self.without('HOST_LOOKUP'), [reply[rtmp], exports[http], hls[playlist], 'none', 'none']),
                               (self.without(*LATE), [hls[rtmp], exports[http], hls[playlist], 'none', 'none'])):
            proc = self.load(text, script)
            self.assertEqual((proc.returncode, proc.stdout.split()), (0, expected), proc.stderr)

    def test_records_only_with_the_keys(self):
        records = [self.load(text, 'pinned_ge_ffmpeg_playback_records').stdout
                   for text in (PIN.read_text(), self.without(*LATE), P20.read_text())]
        self.assertTrue(records[1])
        self.assertEqual(records[1], records[2])
        self.assertEqual(records[0], records[1] + ''.join('ffmpeg_%s_patch_sha256\t%s\nffmpeg_%s_blobs\t%s\n' % (
            k.lower(), values(k)[0], k.lower(), values(k)[1]) for k in LATE))

    def test_refusals(self):
        for key in LATE:
            base = ''.join(l + '\n' for l in self.without(key).splitlines())
            sha, files = values(key)
            good = lines(key, sha, files)
            self.assertEqual(self.load(base + good).returncode, 0, key)
            for bad in (good.splitlines()[0] + '\n', good.splitlines()[1] + '\n',      # one key of the pair
                        lines(key, sha[:63], files),                                   # short digest
                        lines(key, sha, ','.join(reversed(files.split(',')))),         # order
                        lines(key, sha, files + ','),                                  # empty entry
                        lines(key, sha, files.replace('libavformat/', 'libavcodec/'))):
                self.assertNotEqual(self.load(base + bad).returncode, 0, bad)
            proc = self.load(base + lines(key, '0' * 64, files), 'pinned_ge_ffmpeg_late_patch ' + key)
            self.assertNotEqual(proc.returncode, 0)
            self.assertIn('differs from the selected pin', proc.stderr)
        for gone in ('HLS_RTMP', 'RTMP_REPLY'):   # the companion before is missing
            proc = self.load(self.without(gone))
            self.assertNotEqual(proc.returncode, 0, gone)
            self.assertIn('companion requires', proc.stderr)

    def test_the_audit_schema_takes_their_rows(self):
        """The awk program that checks the patch audit of a prepared source, run on a made-up audit with every row it asks for."""
        text = COMMON.read_text()
        call = text[:text.index('"FFmpeg security patch audit has an unexpected schema"')]
        call = call[call.rindex('\n  awk '):]
        options, program = re.fullmatch(r"\n  awk (.*?) '\n(.*)\n  ' \"\$patch_audit\".*", call, re.S).groups()
        names = re.findall(r'-v (\w+)=', options)
        self.assertIn('late_names', names)
        self.assertIn('late_names+=" $late_name"', text)
        rows = re.findall(r'unique\["(\w+)"\] = 1', program)
        late = [row % k.lower() for k in LATE for row in ('%s_patch_sha256', '%s_blobs')]
        values = {n: 'x' for n in names}
        values.update(expected_patches='1', expected_touched='1', late_names=''.join(' ' + k.lower() for k in LATE))
        def check(keys, **other):
            audit = 'patch' + '\tx' * 5 + '\ntouched_path\tx\n' + ''.join(k + '\tx\n' for k in keys)
            args = [a for n, v in dict(values, **other).items() for a in ('-v', '%s=%s' % (n, v))]
            return subprocess.run(['awk', '-F', '\t', *args, program, '-'], input=audit, text=True, capture_output=True).returncode
        self.assertEqual(check(rows + late), 0)
        self.assertEqual(check(rows, late_names=''), 0)     # an earlier pin
        self.assertEqual(check(rows + late, late_names=''), 1)
        for gone in late:
            self.assertEqual(check(rows + [k for k in late if k != gone]), 1, gone)
        self.assertEqual(check(rows + late + late[:1]), 1)  # a row twice
        self.assertEqual(check(rows + late + ['other']), 1)

    def test_applied_after_the_others(self):
        text = APPLY.read_text()
        self.assertLess(text.index('pinned_ge_ffmpeg_hls_rtmp_patch'), text.index('pinned_ge_ffmpeg_late_companions'))
        proc = self.load(PIN.read_text(), "pinned_ge_ffmpeg_late_companions | cut -f1,4")
        self.assertEqual(proc.stdout.splitlines(), ['%s\t%s' % row for row in LATE.items()])


if __name__ == '__main__':
    unittest.main(verbosity=2)
