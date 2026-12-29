#!/usr/bin/env python3
"""SE4-P20 on GE-Proton11-19: offline checks of the pin, its series and the verify-preparation arm.

The pin is compared with the SE4-PIN pin (GE-Proton11-16), the newest earlier one in this repository.
  Pin       loads with launcher policy upstream, SE4-P19's layout keys, the pinned final diff-check, no crypto build module
            (GE-Proton11-19 enables crypto, rtmp and rtmps itself) and the FFmpeg patch for HLS and RTMP. It differs from the
            SE4-PIN pin in exactly CHANGED's keys, the five crypto-build keys removed and ADDED's. Its eight skips are the series
            header's, in its order. With RTSP_STOCK_GE19 set to the stock GE-Proton11-19 tool directory the PIN_STOCK_* values
            are derived again.
  Loader    the new keys are refused in every other combination; an earlier pin behaves as before.
  Tooling   exactly GE's protocol set https, crypto, rtmp and rtmps is accepted, and only under this pin. With
            RTSP_GE19_PREPARED_SOURCE and RTSP_GE19_PREPARED_STATE set to a prepared tree and its state, the crypto-module
            provenance check runs on it (skipped otherwise).
  Series    series-ge-proton11-19-se4-p20 has the 68 entries of the GE-Proton11-18 series. The release series has them too,
            then the eight patches of its own folder and nothing else.
  Anchors   verify-preparation.sh's P20-1119-FINALIZE lines equal the pin's sha256, the release series' digest and the sha256 of
            the list of finished Wine files.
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
VERIFY = ROOT / 'scripts/verify-preparation.sh'
ENV = dict(os.environ, GIT_NO_LAZY_FETCH='1', PACKAGE_RELEASE='0')
EARLIER = ROOT / 'config/ge-proton11-16-se4-p19.env'
PIN = ROOT / 'config/ge-proton11-19-se4-p20.env'
WINE_FILES = ROOT / 'config/wine-files-ge-proton11-19-se4-p20.tsv'
BUILD = ROOT / 'scripts/build-se4-p20.sh'
S18 = ROOT / 'patches/series-ge-proton11-18-se4-p20'
S19 = ROOT / 'patches/series-ge-proton11-19-se4-p20'
RELEASE = ROOT / 'patches/series-ge-proton11-19-se4-p20-release'
ID = 'ge-proton11-19-se4-p20'
CHANGED = {'PIN_ID', 'PIN_BUILD_NAME', 'PIN_SOURCE_REF', 'PIN_SOURCE_COMMIT', 'PIN_SOURCE_TREE', 'PIN_SOURCE_VERSION',
           'PIN_PATCH_DRIVER_BLOB', 'PIN_PATCH_DRIVER_SHA256', 'PIN_MAKEFILE_IN_BLOB', 'PIN_MAKEFILE_IN_SHA256',
           'PIN_GE_MEDIA_CLEANUP_MANIFEST', 'PIN_GE_MEDIA_CLEANUP_MANIFEST_SHA256', 'PIN_BUILD_CONTRIB_MANIFEST',
           'PIN_BUILD_CONTRIB_MANIFEST_SHA256', 'PIN_FFMPEG_MPEGVIDEO_MAKEFILE_BLOB', 'PIN_FFMPEG_AAC_PARSER_MAKEFILE_BLOB',
           'PIN_GE_SKIP_PATCHES', 'PIN_STOCK_PROTON_SHA256', 'PIN_STOCK_DXVK_COMMIT', 'PIN_STOCK_DXVK_FILES',
           'PIN_WINE_COMMIT'}
CRYPTO = ('PIN_FFMPEG_CRYPTO_BUILD_ORIGIN', 'PIN_FFMPEG_CRYPTO_BUILD_PATCH_SHA256', 'PIN_FFMPEG_CRYPTO_BUILD_SERIES_SHA256',
          'PIN_FFMPEG_CRYPTO_BUILD_MAKEFILE_BLOB')
CRYPTO_SERIES = 'PIN_FFMPEG_CRYPTO_BUILD_SERIES'
# Each added key with the key before it.
ADDED = {'PIN_FFMPEG_CRYPTO_MODULE': 'PIN_FFMPEG_SECURITY_TLS_VERSION_BLOB',
         'PIN_FFMPEG_GE_EXTRA_PROTOCOLS': 'PIN_FFMPEG_CRYPTO_MODULE',
         'PIN_FFMPEG_HLS_RTMP_PATCH_SHA256': 'PIN_FFMPEG_EXPORTS_BLOBS',
         'PIN_FFMPEG_HLS_RTMP_BLOBS': 'PIN_FFMPEG_HLS_RTMP_PATCH_SHA256'}
RELEASE_PATCHES = ('0133-winedmo-', '0134-mfsrcsnk-', '0135-mfreadwrite-', '0136-mfplat-', '0137-mf-', '0138-mfmediaengine-',
                   '0139-mp3dmod-', '0140-winedmo-')
BASE = {'PIN_SOURCE_REF': 'refs/tags/GE-Proton11-19', 'PIN_SOURCE_COMMIT': 'ba902ccae8f8a56cce149154490078c8f0b780be',
        'PIN_SOURCE_TREE': '419ad7805473d6dcf8ff5ebb731697cf794e939b', 'PIN_SOURCE_VERSION': 'GE-Proton11-19',
        'PIN_PATCH_DRIVER_BLOB': 'c349544fa8e56aaf5397fa6b3f993b3f59f1c53a',
        'PIN_PATCH_DRIVER_SHA256': '0fa20a670cfc76bcc842181b4d2304fb9a1085d688a8a2cc8f6c6454fba36ccc',
        'PIN_MAKEFILE_IN_BLOB': 'cf4810f22c2149e40bca9bcfd71a827d11facc95',
        'PIN_WINE_COMMIT': '7f082c6bc0fefc57c20b6081f65046a22ee8441e',
        'PIN_FFMPEG_MPEGVIDEO_MAKEFILE_BLOB': 'cf6bb2c01e5e8e1b6659969ac8fc96e79856a53c',
        'PIN_FFMPEG_AAC_PARSER_MAKEFILE_BLOB': '617dd6f0c7450af7c28bd6d74dc9f405bce8214c',
        'PIN_FFMPEG_CRYPTO_MODULE': 'absent', 'PIN_FFMPEG_GE_EXTRA_PROTOCOLS': 'rtmp,rtmps',
        'PIN_GE_FINAL_WINE_DIFF_CHECK_SHA256': 'ab3c54fed711273b227423a6ba9d712a7b56031838dbb5f4c8760b5ef1ec3e92',
        'PIN_GE_MEDIA_CLEANUP_MANIFEST': 'config/ge-media-cleanup-ba902cca.tsv',
        'PIN_BUILD_CONTRIB_MANIFEST': 'config/ge-build-contrib-ba902cca-full-ge.tsv',
        'PIN_BUILD_NAME': 'proton-ge-11-19-rtsp-se4-p20.1', 'PIN_PACKAGE_RELEASE': '0'}
V = 'patches/ge-video-rework/'
SKIPS = [('patches/wine-hotfixes/pending/rtworkq-dont-hold-queues-section-during-system-queue-shutdown.patch',
          'fa65977bda168c863cffea3faa0643f21c0f990524e7e90fe1105794e501bc7d'),
         (V + '0149-winedmo-drop-packets-and-requests-from-before-a-seek.patch',
          'd70e5bcebe5f8d5b6fa1b3f97812dcc3d7e104c5d79decdbea5ca174918d3e0d'),
         (V + '0153-winedmo-map-demuxer-stream-indices-to-exposed-streams.patch',
          'dd77e2a9700e5954fe3e6b10e8fb51fb5601617cc5a8c112e88dad2de8e17fb0'),
         (V + '0154-winedmo-report-endless-http-streams-as-live.patch',
          '1dedf1f377b3470c322bcce2cad07d21e45835e7a5f289ea44bd156cbb8b1785'),
         (V + '0155-winedmo-play-rtmp-streams.patch',
          '78187aab7fd38e899cb5d73012d7bbbe5832e365253100bf7e1d212909c378b4'),
         (V + '0156-winedmo-play-one-variant-of-a-multivariant-hls-playlist.patch',
          '575096e0eaf9b5916eee9091af7b91c0a61f414d685cf62bb15c23951c05979c'),
         (V + '0157-winedmo-open-only-the-chosen-variant-of-a-multivariant-hls-playlist.patch',
          '9b8c6cd56abd35cfdf514a3cc9fe8fa83c98c5bec9ee6aa7f542469da28b44aa'),
         (V + '0158-winedmo-answer-sample-requests-made-after-a-queued-start.patch',
          '47004bc4676c62f56b69c3516bd40339d418d3995fc68a4b1249893cbe2f4df0')]
STOCK_KEYS = ('PIN_STOCK_PROTON_SHA256', 'PIN_STOCK_DXVK_COMMIT', 'PIN_STOCK_DXVK_FILES')
STOCK_PROTON = '6bc4ef96a6e3ea6354af6f81ea86483a488e4dcfef0069010497216d33f10184'
STOCK_DXVK = '167f9de161a4f1b71a5e53f6202ac3d241952ae1'
SERIES_SHA256 = '208c08ef046272a5c113fa722b5c30dc8c0936ff212066491738b2c16fbbfa3d'
PROTOCOLS = ('CONFIG_HTTP_PROTOCOL', 'CONFIG_HTTPS_PROTOCOL', 'CONFIG_RTP_PROTOCOL', 'CONFIG_TCP_PROTOCOL',
             'CONFIG_TLS_PROTOCOL', 'CONFIG_UDP_PROTOCOL', 'CONFIG_CRYPTO_PROTOCOL')


def shell(script, *args):
    return subprocess.run(['bash', '-eu', '-c', 'source "$1"; shift; ' + script, 'x', str(COMMON), *args],
                          env=ENV, text=True, capture_output=True, timeout=300)


def keys(path):
    out = {}
    for line in path.read_text().splitlines():
        if line and not line.startswith('#') and '=' in line:
            k, v = line.split('=', 1)
            assert k not in out, k
            out[k] = v
    return out


def entries(path):
    return [l for l in path.read_text().split('\n') if l.strip() and not l.startswith('#')]


def header(path):
    out = []
    for l in path.read_text().split('\n'):
        if l.startswith('#') or not l.strip():
            out.append(l)
        else:
            break
    while out and not out[-1].strip():
        out.pop()
    return out


class Pin(unittest.TestCase):
    def test_loads_with_no_crypto_module_and_ges_protocols(self):
        proc = shell('PINNED_GE_CONFIG="$1"; pinned_ge_load_config; '
                     'echo "$PIN_ID $PIN_BUILD_NAME $PIN_PACKAGE_RELEASE $PIN_PROTON_LAUNCHER_POLICY $PIN_GE_PROTONFIXES_PATCH_POINT '
                     '$PIN_PIPER_BUILD_LAYOUT"; pinned_ge_final_diff_check_match_value; pinned_ge_launcher_patch_record; '
                     'pinned_ge_policy_is_repealed_dxvk_legacy || echo single; '
                     'pinned_ge_ffmpeg_crypto_module_absent && echo "crypto-module absent $PIN_FFMPEG_GE_EXTRA_PROTOCOLS"; '
                     'echo "[${PIN_FFMPEG_CRYPTO_BUILD_ORIGIN:-}${PIN_FFMPEG_CRYPTO_BUILD_MAKEFILE_BLOB:-}${PIN_FFMPEG_CRYPTO_BUILD_SERIES:-}]"; '
                     'pinned_ge_final_makefile_blob; pinned_ge_require_stock_dxvk_reference && echo "$PIN_STOCK_PROTON_SHA256"',
                     str(PIN))
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(proc.stdout.splitlines(), [
            ID + ' proton-ge-11-19-rtsp-se4-p20.1 0 upstream absent phonemize-package', 'pinned-final', 'none', 'single',
            'crypto-module absent rtmp,rtmps', '[]', BASE['PIN_FFMPEG_AAC_PARSER_MAKEFILE_BLOB'], STOCK_PROTON])

    def test_base_keys_and_manifests(self):
        b = keys(PIN)
        self.assertEqual({k: b[k] for k in BASE}, BASE)
        for k in ('PIN_GE_MEDIA_CLEANUP_MANIFEST', 'PIN_BUILD_CONTRIB_MANIFEST'):
            self.assertEqual(hashlib.sha256((ROOT / b[k]).read_bytes()).hexdigest(), b[k + '_SHA256'], k)
            self.assertIn('source_commit\t' + BASE['PIN_SOURCE_COMMIT'], (ROOT / b[k]).read_text().split('\n'), k)
        a = keys(EARLIER)
        # GE-Proton11-19 changes no download rule since GE-Proton11-16: the rows differ in source_commit only.
        k = 'PIN_BUILD_CONTRIB_MANIFEST'
        rows = [[r for r in (ROOT / pin[k]).read_text().split('\n') if not r.startswith(('#', 'source_commit\t'))] for pin in (a, b)]
        self.assertEqual(rows[0], rows[1])
        self.assertEqual(sum(r.startswith('entry\t') for r in rows[1]), 15)
        self.assertIn('prefetch 15 hashed inputs', BUILD.read_text())

    def test_eight_skips_in_the_series_headers_order(self):
        self.assertEqual(keys(PIN)['PIN_GE_SKIP_PATCHES'], ','.join('%s:%s' % s for s in SKIPS))
        proc = shell('PINNED_GE_CONFIG="$1"; pinned_ge_load_config; pinned_ge_ge_skip_patch_entries', str(PIN))
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(proc.stdout.splitlines(), ['%s\t%s' % s for s in SKIPS])
        for series in (S19, RELEASE):
            h = '\n'.join(header(series))
            self.assertEqual(re.findall(r'(?m)^#   (patches/\S+\.patch)\n#     ([0-9a-f]{64}) \(', h), SKIPS)

    def test_stock_reference(self):
        b = keys(PIN)
        self.assertEqual(b['PIN_STOCK_PROTON_SHA256'], STOCK_PROTON)
        self.assertEqual(b['PIN_STOCK_DXVK_COMMIT'], STOCK_DXVK)
        self.assertEqual(len(b['PIN_STOCK_DXVK_FILES'].split(',')), 13)
        self.assertEqual(list(b)[-3:], list(STOCK_KEYS))

    def test_stock_reference_from_the_stock_tree_when_available(self):
        stock = os.environ.get('RTSP_STOCK_GE19')
        if not stock:
            self.skipTest('RTSP_STOCK_GE19 (the stock GE-Proton11-19 tool directory) not set')
        proc = subprocess.run(['python3', '-I', str(ROOT / 'scripts/verify-single-dxvk.py'), '--describe', stock],
                              env=ENV, text=True, capture_output=True, timeout=120)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        b = keys(PIN)
        self.assertEqual(proc.stdout.splitlines(), ['%s=%s' % (k, b[k]) for k in STOCK_KEYS])

    def test_differs_from_the_earlier_pin_in_the_listed_keys_only(self):
        a, b = keys(EARLIER), keys(PIN)
        self.assertEqual([k for k in a if k in b], [k for k in b if k in a])
        self.assertEqual({k for k in a if k in b and a[k] != b[k]}, CHANGED)
        self.assertEqual(sorted(set(a) - set(b)), sorted(CRYPTO + (CRYPTO_SERIES,)))
        self.assertEqual(set(b) - set(a), set(ADDED))
        order = list(b)
        self.assertEqual({k: order[order.index(k) - 1] for k in ADDED}, ADDED)


class Loader(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='rtsp-ge19-loader-')
        self.addCleanup(self.tmp.cleanup)
        self.cfg = Path(self.tmp.name) / 'pin.env'

    def load(self, text, script='true'):
        self.cfg.write_text(text)
        return shell('PINNED_GE_CONFIG="$1"; pinned_ge_load_config; ' + script, str(self.cfg))

    def test_the_pin_loads_from_a_copy(self):
        proc = self.load(PIN.read_text().replace('PIN_GE_MEDIA_CLEANUP_MANIFEST=', 'PIN_GE_MEDIA_CLEANUP_MANIFEST=', 1))
        self.assertEqual(proc.returncode, 0, proc.stderr)

    def test_new_keys_refused_in_other_combinations(self):
        text = PIN.read_text()
        earlier = keys(EARLIER)
        crypto_back = text.replace('PIN_FFMPEG_CRYPTO_MODULE=absent\n',
                                   'PIN_FFMPEG_CRYPTO_MODULE=absent\nPIN_FFMPEG_CRYPTO_BUILD_ORIGIN=%s\n' % earlier[CRYPTO[0]])
        series_back = text.replace('PIN_FFMPEG_CRYPTO_MODULE=absent\n',
                                   'PIN_FFMPEG_CRYPTO_MODULE=absent\n%s=%s\n' % (CRYPTO_SERIES, earlier[CRYPTO_SERIES]))
        for bad in (crypto_back, series_back,
                    text.replace('PIN_FFMPEG_CRYPTO_MODULE=absent\n', 'PIN_FFMPEG_CRYPTO_MODULE=present\n'),
                    text.replace('PIN_FFMPEG_GE_EXTRA_PROTOCOLS=rtmp,rtmps\n', 'PIN_FFMPEG_GE_EXTRA_PROTOCOLS=rtmp\n'),
                    text.replace('PIN_FFMPEG_GE_EXTRA_PROTOCOLS=rtmp,rtmps\n', 'PIN_FFMPEG_GE_EXTRA_PROTOCOLS=rtmps,rtmp\n'),
                    text.replace('PIN_FFMPEG_GE_EXTRA_PROTOCOLS=rtmp,rtmps\n', 'PIN_FFMPEG_GE_EXTRA_PROTOCOLS=rtmp,rtmps,file\n'),
                    EARLIER.read_text() + 'PIN_FFMPEG_GE_EXTRA_PROTOCOLS=rtmp,rtmps\n',
                    EARLIER.read_text() + 'PIN_FFMPEG_CRYPTO_MODULE=absent\n'):
            proc = self.load(bad)
            self.assertNotEqual(proc.returncode, 0, bad[-200:])
        # Without the four crypto keys and without the new key, schema 5 still requires the crypto keys.
        proc = self.load(text.replace('PIN_FFMPEG_CRYPTO_MODULE=absent\n', '').replace('PIN_FFMPEG_GE_EXTRA_PROTOCOLS=rtmp,rtmps\n', ''))
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn('schema-5 key is absent', proc.stderr)

    def test_earlier_pin_is_unchanged(self):
        proc = self.load(EARLIER.read_text(), 'pinned_ge_ffmpeg_crypto_module_absent || echo module; '
                         'echo "[${PIN_FFMPEG_GE_EXTRA_PROTOCOLS:-}]"; pinned_ge_final_makefile_blob')
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(proc.stdout.splitlines(), ['module', '[]', keys(EARLIER)['PIN_FFMPEG_AAC_PARSER_MAKEFILE_BLOB']])


GE_MAKEFILE = '''FFMPEG_CONFIGURE_ARGS := \\
\t--enable-shared \\
\t--disable-everything \\
\t--enable-gnutls \\
\t--enable-demuxers \\
\t--enable-protocol=https \\
\t--enable-protocol=crypto \\
\t--enable-protocol=rtmp \\
\t--enable-protocol=rtmps \\
\t--enable-decoders \\
\t--enable-parser=mpegvideo \\
'''


class Tooling(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='rtsp-ge19-tooling-')
        self.addCleanup(self.tmp.cleanup)
        self.dir = Path(self.tmp.name)

    def protocols(self, text, pin=PIN):
        (self.dir / 'Makefile.in').write_text(text)
        return shell('PINNED_GE_CONFIG="$1"; pinned_ge_load_config; pinned_ge_require_ge_ffmpeg_protocols "$2"',
                     str(pin), str(self.dir / 'Makefile.in'))

    def test_ge_protocol_set(self):
        self.assertEqual(self.protocols(GE_MAKEFILE).returncode, 0)
        for bad in (GE_MAKEFILE.replace('\t--enable-protocol=rtmps \\\n', ''),
                    GE_MAKEFILE.replace('\t--enable-protocol=rtmps \\\n', '\t--enable-protocol=rtmps \\\n\t--enable-protocol=file \\\n'),
                    GE_MAKEFILE.replace('\t--enable-protocol=crypto \\\n', '\t--enable-protocol=crypto \\\n' * 2),
                    GE_MAKEFILE.replace('\t--enable-protocol=crypto \\\n', ''),
                    GE_MAKEFILE + '\t--enable-protocols \\\n',
                    GE_MAKEFILE.replace('\t--enable-protocol=rtmp \\\n\t--enable-protocol=rtmps \\\n',
                                        '\t--enable-protocol=rtmp,rtmps \\\n')):
            self.assertNotEqual(self.protocols(bad).returncode, 0, bad)

    def surface(self, pin, extra):
        config, components = self.dir / 'config.h', self.dir / 'config_components.h'
        config.write_text(''.join('#define %s %d\n' % (s, v) for s, v in (
            ('CONFIG_GNUTLS', 1), ('CONFIG_LIBZMQ', 0), ('CONFIG_FFMPEG', 0), ('CONFIG_FFPLAY', 0), ('CONFIG_FFPROBE', 0),
            ('CONFIG_LIBTLS', 0), ('CONFIG_MBEDTLS', 0), ('CONFIG_OPENSSL', 0), ('CONFIG_SCHANNEL', 0),
            ('CONFIG_SECURETRANSPORT', 0), ('CONFIG_LIBDAV1D', 1))))
        rows = [(s, 1) for s in ('CONFIG_RTSP_DEMUXER', 'CONFIG_HLS_DEMUXER', 'CONFIG_MPEGVIDEO_PARSER', 'CONFIG_AAC_PARSER',
                                 'CONFIG_LIBDAV1D_DECODER', 'CONFIG_MAGICYUV_DECODER') + PROTOCOLS]
        rows += [(s, 0) for s in ('CONFIG_ZMQ_FILTER', 'CONFIG_FILE_PROTOCOL', 'CONFIG_DATA_PROTOCOL', 'CONFIG_HTTPPROXY_PROTOCOL',
                                  'CONFIG_CONCAT_PROTOCOL', 'CONFIG_SUBFILE_PROTOCOL', 'CONFIG_FFRTMPCRYPT_PROTOCOL',
                                  'CONFIG_RTMPE_PROTOCOL', 'CONFIG_RTMPT_PROTOCOL')]
        rows += extra
        components.write_text(''.join('#define %s %d\n' % r for r in rows))
        return shell('PINNED_GE_CONFIG="$1"; pinned_ge_load_config; pinned_ge_require_ffmpeg_config_surface 5 "$2" "$3"',
                     str(pin), str(config), str(components))

    def test_config_surface(self):
        rtmp = [('CONFIG_RTMP_PROTOCOL', 1), ('CONFIG_RTMPS_PROTOCOL', 1)]
        ok = self.surface(PIN, rtmp)
        self.assertEqual(ok.returncode, 0, ok.stderr)
        self.assertNotEqual(self.surface(EARLIER, rtmp).returncode, 0)
        ok_earlier = self.surface(EARLIER, [('CONFIG_RTMP_PROTOCOL', 0), ('CONFIG_RTMPS_PROTOCOL', 0)])
        self.assertEqual(ok_earlier.returncode, 0, ok_earlier.stderr)
        for extra in ([('CONFIG_RTMP_PROTOCOL', 1), ('CONFIG_RTMPS_PROTOCOL', 0)], [('CONFIG_RTMP_PROTOCOL', 1)],
                      rtmp + [('CONFIG_RTMPTS_PROTOCOL', 1)]):
            self.assertNotEqual(self.surface(PIN, extra).returncode, 0, extra)

    def test_prepared_tree_when_available(self):
        source, state = os.environ.get('RTSP_GE19_PREPARED_SOURCE'), os.environ.get('RTSP_GE19_PREPARED_STATE')
        if not (source and state):
            self.skipTest('RTSP_GE19_PREPARED_SOURCE and RTSP_GE19_PREPARED_STATE (a prepared GE-Proton11-19 tree) not set')
        proc = shell('PINNED_GE_CONFIG="$1"; pinned_ge_load_config; '
                     'pinned_ge_require_prepared_ffmpeg_crypto_build_provenance "$2" "$3" && echo ok', str(PIN), source, state)
        self.assertEqual((proc.returncode, proc.stdout), (0, 'ok\n'), proc.stderr)


class Series(unittest.TestCase):
    def test_same_68_entries(self):
        self.assertEqual(entries(S19), entries(S18))
        self.assertEqual(len(entries(S19)), 68)
        self.assertEqual(hashlib.sha256(S19.read_bytes()).hexdigest(), SERIES_SHA256)

    def test_header_keeps_the_11_18_series(self):
        h19, h18 = header(S19), header(S18)
        self.assertTrue(h19[0].startswith('# SE4-P20 (candidate) on GE-Proton11-19 (GE ba902cca'), h19[0])
        i = h19.index('# The header of series-ge-proton11-18-se4-p20 follows unchanged.')
        self.assertEqual(h19[i + 1:], h18)


class ReleaseSeries(unittest.TestCase):
    def test_the_68_entries_then_its_own_folder(self):
        names = entries(RELEASE)
        self.assertEqual(names[:68], entries(S19))
        own = names[68:]
        self.assertEqual(len(own), 8)
        for name, start in zip(own, RELEASE_PATCHES):
            self.assertTrue(name.startswith(ID + '/' + start), name)
        self.assertEqual(sorted(p.name for p in (ROOT / 'patches' / ID).iterdir()), sorted(n.split('/', 1)[1] for n in own))

    def test_own_patches_are_plain_text_without_test_media(self):
        for name in entries(RELEASE)[68:]:
            text = (ROOT / 'patches' / name).read_text()
            self.assertTrue(text.startswith('From: Go08er <149829787+Go08er@users.noreply.github.com>\n')
                            or '\nFrom: Go08er <149829787+Go08er@users.noreply.github.com>\n' in text, name)
            for word in ('GIT binary patch', 'Binary files', 'test-late-video', 'test-60fps', 'test-raw'):
                self.assertNotIn(word, text, name)

    def test_own_patches_each_change_one_module(self):
        for name in entries(RELEASE)[68:]:
            module = name.split('/', 1)[1].split('-')[1]
            files = re.findall(r'^\+\+\+ b/(\S+)', (ROOT / 'patches' / name).read_text(), re.M)
            self.assertEqual({f.split('/')[1] for f in files if f.startswith('dlls/')}, {module}, name)
            self.assertTrue(all(f.startswith(('dlls/', 'include/')) for f in files), name)

    def test_the_build_script_names_this_pin_and_series(self):
        text = BUILD.read_text()
        self.assertIn('config/' + PIN.name + '"', text)
        self.assertIn('patches/' + RELEASE.name + '"', text)
        self.assertNotIn('11-18', text)

    def test_the_order_of_the_steps(self):
        guide = (ROOT / 'docs/BUILDING.md').read_text().split('### The same steps one by one\n')[1]
        # GE-Proton11-19 patches Wine-Mono from its archive in the prepare step, so the build inputs come first.
        for text in (BUILD.read_text(), guide):
            order = [text.index(s) for s in ('scripts/materialize-pinned-ge-submodules.sh ', 'scripts/prefetch-pinned-ge-contrib.sh ',
                                             'scripts/prepare-pinned-ge-source.sh ', 'config --local core.abbrev 9',
                                             'scripts/build-pinned-ge.sh ')]
            self.assertEqual(order, sorted(order))


class Anchors(unittest.TestCase):
    def test_finalize_lines_match_the_files(self):
        text = VERIFY.read_text()
        anchors = dict((name, value) for value, name in
                       re.findall(r'=([0-9a-f]{64}) # P20-1119-FINALIZE:(\S+)\n', text))
        digest = shell('pinned_ge_series_digest "$1" "$2"', str(ROOT / 'patches'), str(RELEASE))
        self.assertEqual(digest.returncode, 0, digest.stderr)
        self.assertEqual(anchors, {'pin-sha256': hashlib.sha256(PIN.read_bytes()).hexdigest(),
                                   'series-digest': digest.stdout.strip(),
                                   'wine-files': hashlib.sha256(WINE_FILES.read_bytes()).hexdigest()})
        self.assertEqual(text.count('# P20-1119-FINALIZE:'), 3)
        self.assertEqual(re.findall(r'^  (ge-proton[0-9a-z-]+)\)$', text, re.M),
                         ['ge-proton11-16-se4-p19', 'ge-proton11-18-se4-p20', ID, 'ge-proton11-19-se4-p21'])


if __name__ == '__main__':
    unittest.main(verbosity=2)
