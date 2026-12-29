#!/usr/bin/env python3
"""Offline checks of the FFmpeg HLS and RTMP companion (PIN_FFMPEG_HLS_RTMP_PATCH_SHA256, PIN_FFMPEG_HLS_RTMP_BLOBS).

The loader takes the two keys only together, well formed and with the exports companion. In SE4-P20.1 the companion is applied last,
so its blobs are the final ones, also for hls.c, which the exports companion touches too. test_ffmpeg_late_companions.py has
the two companions that SE4-P21 applies after it. Without the keys nothing changes. The
packaged libavformat of both architectures must carry the options that the companion adds.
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
VERIFY = ROOT / 'scripts/verify-pinned-ge-artifact.sh'
PIN = ROOT / 'config/ge-proton11-19-se4-p20.env'
PATCH = ROOT / 'patches/proposed/ffmpeg-hls-empty-playlists-and-cookies-rtmp-clean-close.patch'
OPTIONS = ('close_notify_eof', 'cookies_from_requests', 'rtmp_eof_on_close')
ENV = dict(os.environ, GIT_NO_LAZY_FETCH='1', PACKAGE_RELEASE='0')
KEYS = ('PIN_FFMPEG_HLS_RTMP_PATCH_SHA256', 'PIN_FFMPEG_HLS_RTMP_BLOBS')


def shell(script, *args):
    return subprocess.run(['bash', '-eu', '-o', 'pipefail', '-c', 'source "$1"; shift; ' + script, 'x', str(COMMON), *args],
                          env=ENV, text=True, capture_output=True, timeout=120)


def pin_value(key):
    return re.search('^%s=(.*)$' % key, PIN.read_text(), re.M)[1]


def pin_blobs(key):
    return dict(entry.split(':') for entry in pin_value(key).split(','))


class HlsRtmpKeys(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix='rtsp-hls-rtmp-')
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)

    def load(self, text, script='true'):
        config = self.root / 'pin.env'
        config.write_text(text)
        return shell('PINNED_GE_CONFIG="$1"; pinned_ge_load_config; ' + script, str(config))

    def without(self, *prefixes):
        return ''.join(l + '\n' for l in PIN.read_text().splitlines() if not l.startswith(prefixes))

    def test_the_pinned_patch_leaves_the_pinned_blobs(self):
        text = PATCH.read_text()
        self.assertEqual(hashlib.sha256(PATCH.read_bytes()).hexdigest(), pin_value(KEYS[0]))
        rows = re.findall(r'^diff --git a/(\S+) b/\1\nindex ([0-9a-f]{40})\.\.([0-9a-f]{40}) 100644$', text, re.M)
        self.assertEqual(len(rows), text.count('\ndiff --git '))
        self.assertEqual({path: new for path, _, new in rows}, pin_blobs(KEYS[1]))
        exports = pin_blobs('PIN_FFMPEG_EXPORTS_BLOBS')
        for path, old, _ in rows:   # applied after the exports companion
            self.assertEqual(old, exports.get(path, old), path)

    def test_the_last_companion_gives_the_final_blob(self):
        script = ''.join('pinned_ge_ffmpeg_final_blob libavformat/%s none; ' % n
                         for n in ('hls.c', 'http.c', 'rtmpproto.c', 'tls_gnutls.c', 'rtsp.c'))
        last, exports = pin_blobs(KEYS[1]), pin_blobs('PIN_FFMPEG_EXPORTS_BLOBS')
        proc = self.load(PIN.read_text(), script)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(proc.stdout.split(), [last['libavformat/hls.c'], exports['libavformat/http.c'],
                                               last['libavformat/rtmpproto.c'], last['libavformat/tls_gnutls.c'], 'none'])
        proc = self.load(self.without('PIN_FFMPEG_HLS_RTMP_'), script)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(proc.stdout.split(), [exports['libavformat/hls.c'], exports['libavformat/http.c'], 'none', 'none', 'none'])

    def test_records_only_with_the_keys(self):
        with_keys = self.load(PIN.read_text(), 'pinned_ge_ffmpeg_playback_records').stdout
        without = self.load(self.without('PIN_FFMPEG_HLS_RTMP_'), 'pinned_ge_ffmpeg_playback_records').stdout
        self.assertEqual(with_keys, without + 'ffmpeg_hls_rtmp_patch_sha256\t%s\nffmpeg_hls_rtmp_blobs\t%s\n'
                         % (pin_value(KEYS[0]), pin_value(KEYS[1])))

    def test_refusals(self):
        base = self.without('PIN_FFMPEG_HLS_RTMP_')
        sha, blobs = pin_value(KEYS[0]), pin_value(KEYS[1])
        bad = ('%s=%s\n' % (KEYS[0], sha), '%s=%s\n' % (KEYS[1], blobs),                             # one key of the pair
               '%s=%s\n%s=%s\n' % (KEYS[0], sha[:63], KEYS[1], blobs),                               # short digest
               '%s=%s\n%s=%s\n' % (KEYS[0], sha, KEYS[1], ','.join(reversed(blobs.split(',')))),     # order
               '%s=%s\n%s=%s,\n' % (KEYS[0], sha, KEYS[1], blobs),                                   # empty entry
               '%s=%s\n%s=%s\n' % (KEYS[0], sha, KEYS[1], blobs.replace('libavformat/', 'libavcodec/')))
        for extra in bad:
            self.assertNotEqual(self.load(base + extra).returncode, 0, extra)
        proc = self.load(self.without('PIN_FFMPEG_EXPORTS_'))
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn('HLS and RTMP companion requires', proc.stderr)
        proc = self.load(base + '%s=%s\n%s=%s\n' % (KEYS[0], '0' * 64, KEYS[1], blobs), 'pinned_ge_ffmpeg_hls_rtmp_patch')
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn('differs from the selected pin', proc.stderr)

    def packaged(self, i386, x86_64):
        text = VERIFY.read_text()
        start = text.index('exports_companion_option_names() {\n')
        reader = text[start:text.index('\n}\n', start) + 3]
        start = text.index('  if [[ -n "${PIN_FFMPEG_HLS_RTMP_PATCH_SHA256:-}" ]]; then\n')
        block = text[start:text.index('\n  fi\ndone\n', start)] + '\n  fi\n'
        for arch, names in (('i386', i386), ('x86_64', x86_64)):
            folder = self.root / 'files/lib' / (arch + '-linux-gnu')
            folder.mkdir(parents=True, exist_ok=True)
            (folder / 'libavformat.so.62').write_bytes(b'\x7fELF\0' + b'\0'.join(n.encode() for n in names))
        return self.load(PIN.read_text(), 'TOOL_DIR=%s\n%sfor arch in i386-linux-gnu x86_64-linux-gnu; do\n%sdone\n'
                         % (self.root, reader, block))

    def test_packaged_libraries_carry_every_option(self):
        proc = self.packaged(OPTIONS, OPTIONS)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        for gone in OPTIONS:
            fewer = [n for n in OPTIONS if n != gone]
            for libs, arch in (((fewer, OPTIONS), 'i386'), ((OPTIONS, fewer), 'x86_64')):
                proc = self.packaged(*libs)
                self.assertNotEqual(proc.returncode, 0)
                self.assertIn('option %s (%s-linux-gnu)' % (gone, arch), proc.stderr)


if __name__ == '__main__':
    unittest.main(verbosity=2)
