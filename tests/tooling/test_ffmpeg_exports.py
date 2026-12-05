#!/usr/bin/env python3
"""SE4-P13 freeze (Q2, option 1): offline checks of the read-only FFmpeg exports companion in the shared pin plumbing.

  PIN_FFMPEG_EXPORTS_PATCH_SHA256 / PIN_FFMPEG_EXPORTS_BLOBS (WineDMO 0112c reads the companion's two options): the loader accepts
  the keys only with the wake-fd companion and well-formed, strictly ordered libavformat blob entries; with the keys unset (every
  earlier pin) pinned_ge_ffmpeg_final_blob returns its default and the playback records are unchanged; with them set the exports
  blob supersedes the default for the files the companion touches, and the records carry the two exports lines.
"""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
COMMON = ROOT / 'scripts/pinned-ge-common.sh'
ENV = dict(os.environ, GIT_NO_LAZY_FETCH='1', PACKAGE_RELEASE='0')
HTTP = '9719705b59647424bca6d1a89d8aaee277272a55'   # r2's post-image blobs and patch digest (example data)
HLS = '53d5bb62473829c1a1400ba8426fe4a2f609339e'
SHA = '6d61fde285c677a4d5ea02002e2c69b38a4d4b3bdc88250f38ab1c75ef32ac6d'
KEYS = 'PIN_FFMPEG_EXPORTS_PATCH_SHA256=%s\nPIN_FFMPEG_EXPORTS_BLOBS=%s\n'
GOOD = KEYS % (SHA, 'libavformat/hls.c:%s,libavformat/http.c:%s' % (HLS, HTTP))


def shell(script, *args):
    return subprocess.run(['bash', '-eu', '-c', 'source "$1"; shift; ' + script, 'x', str(COMMON), *args],
                          env=ENV, text=True, capture_output=True, timeout=120)


def config(name, extra=''):
    p = ROOT / 'config' / name
    if not p.is_file():
        raise unittest.SkipTest('pin %s not in this tree' % name)
    text = p.read_text()
    for line in text.splitlines():   # a pin that already carries the keys (the finalized SE4-P13 one) is taken without them
        if line.startswith('PIN_FFMPEG_EXPORTS_'):
            text = text.replace(line + '\n', '')
    return text + extra


class ExportsKeys(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='rtsp-exports-pin-')
        self.addCleanup(self.tmp.cleanup)

    def load(self, text, script='true'):
        cfg = Path(self.tmp.name) / 'pin.env'
        cfg.write_text(text)
        return shell('PINNED_GE_CONFIG="$1"; pinned_ge_load_config; ' + script, str(cfg))

    def test_accepted_with_the_wake_fd_companion(self):
        proc = self.load(config('ge-proton11-12-se4-p12.env', GOOD), 'pinned_ge_ffmpeg_exports_blob_entries')
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(proc.stdout, 'libavformat/hls.c\t%s\nlibavformat/http.c\t%s\n' % (HLS, HTTP))

    def test_refusals(self):
        bad = (KEYS % (SHA, 'libavformat/http.c:%s,libavformat/hls.c:%s' % (HTTP, HLS)),     # not in ascending path order
               KEYS % (SHA, 'libavformat/hls.c:%s,,libavformat/http.c:%s' % (HLS, HTTP)),    # empty entry
               KEYS % (SHA, 'libavcodec/hls.c:%s' % HLS),                                    # not libavformat
               KEYS % (SHA, 'libavformat/hls.c:%s' % HLS[:39]),                              # short blob
               KEYS % (SHA[:63], 'libavformat/hls.c:%s' % HLS),                              # short patch digest
               'PIN_FFMPEG_EXPORTS_PATCH_SHA256=%s\n' % SHA)                                 # blobs missing
        for extra in bad:
            proc = self.load(config('ge-proton11-12-se4-p12.env', extra))
            self.assertNotEqual(proc.returncode, 0, extra)

    def test_refused_without_the_wake_fd_companion(self):
        text = '\n'.join(l for l in config('ge-proton11-12-se4-p12.env').splitlines() if not l.startswith('PIN_FFMPEG_WAKE_FD_'))
        self.assertEqual(self.load(text + '\n').returncode, 0)
        self.assertNotEqual(self.load(text + '\n' + GOOD).returncode, 0)

    def test_unset_keeps_every_default_and_record(self):
        script = ('pinned_ge_ffmpeg_final_blob libavformat/hls.c DEFAULT; pinned_ge_ffmpeg_final_blob libavformat/rtsp.c R; '
                  'pinned_ge_ffmpeg_playback_records')
        base = self.load(config('ge-proton11-12-se4-p12.env'), script)
        self.assertEqual(base.returncode, 0, base.stderr)
        lines = base.stdout.splitlines()
        self.assertEqual(lines[:2], ['DEFAULT', 'R'])
        self.assertFalse([l for l in lines if l.startswith('ffmpeg_exports_')])
        with_keys = self.load(config('ge-proton11-12-se4-p12.env', GOOD), script)
        self.assertEqual(with_keys.returncode, 0, with_keys.stderr)
        got = with_keys.stdout.splitlines()
        self.assertEqual(got[:2], [HLS, 'R'])     # the companion supersedes hls.c; rtsp.c keeps its default
        self.assertEqual(got[2:], lines[2:] + ['ffmpeg_exports_patch_sha256\t' + SHA,
                                               'ffmpeg_exports_blobs\tlibavformat/hls.c:%s,libavformat/http.c:%s' % (HLS, HTTP)])

    def test_option_names_follow_the_pinned_companion(self):
        """Commit 2: pinned_ge_ffmpeg_exports_option_names takes the option names from the pinned companion file itself."""
        import hashlib
        root = Path(self.tmp.name) / 'root'
        (root / 'patches/proposed').mkdir(parents=True)
        f = root / 'patches/proposed/ffmpeg-export-http-resource-size-and-hls-playlist-end.patch'
        base = ('+    {"all_playlists_finished", "export whether every playlist has its end tag", OFFSET(x), AV_OPT_TYPE_BOOL },\n'
                '+    { "resource_size", "export the size of the whole resource", OFFSET(y), AV_OPT_TYPE_INT64 },\n')
        f2a = '+    { "close_delimited_eof", "end a close-delimited response at an orderly close", OFFSET(z), AV_OPT_TYPE_BOOL },\n'
        for body, want in ((base, ['all_playlists_finished', 'resource_size']),
                           (base + f2a, ['all_playlists_finished', 'resource_size', 'close_delimited_eof']),
                           (' context line naming "close_delimited_eof", not an added option\n', [])):
            f.write_text(body)
            keys = KEYS % (hashlib.sha256(f.read_bytes()).hexdigest(), 'libavformat/hls.c:%s,libavformat/http.c:%s' % (HLS, HTTP))
            proc = self.load(config('ge-proton11-12-se4-p12.env', keys),
                             'PINNED_GE_ROOT="%s"; pinned_ge_ffmpeg_exports_option_names' % root)
            self.assertEqual(proc.returncode, 0, proc.stderr)
            self.assertEqual(proc.stdout.split(), want, body[:40])
        f.write_text(base)   # a file whose sha256 is not the pinned one is refused
        proc = self.load(config('ge-proton11-12-se4-p12.env', GOOD), 'PINNED_GE_ROOT="%s"; pinned_ge_ffmpeg_exports_option_names' % root)
        self.assertNotEqual(proc.returncode, 0)

    def test_p13_pin_loads(self):
        p13 = ROOT / 'config/ge-proton11-14-se4-p13.env'
        if not p13.is_file():
            raise unittest.SkipTest('no SE4-P13 pin in this tree')
        proc = self.load(p13.read_text(), 'echo "${PIN_FFMPEG_EXPORTS_PATCH_SHA256:-unset}"')
        self.assertEqual(proc.returncode, 0, proc.stderr)


if __name__ == '__main__':
    unittest.main(verbosity=2)
