#!/usr/bin/env python3
"""SE4-P16 commit C: the three single-DXVK checks (scripts/verify-single-dxvk.py) and their wiring in the artifact verifier.

Synthetic tool directories stand in for stock GE-Proton11-16 and for an artifact: a launcher, files/lib/wine/dxvk/ with the five
DXVK DLLs per arch as minimal PE32 (i386) and PE32+ (x86_64) images that carry an export directory, Valve's openvr_api_dxvk.dll
and the version file. The stock reference is the --describe output of the stock directory, as the pin's PIN_STOCK_* keys are.

  (1) dxvk       passes for a byte copy and for a rebuild that differs only in the three PE build-stamp fields (COFF
                 TimeDateStamp, optional-header CheckSum, export-directory TimeDateStamp); fails for a byte changed anywhere else,
                 a changed openvr_api_dxvk.dll, a DLL removed or added, a version file naming another commit, headers that place
                 the fields elsewhere, a DLL without an export directory, a symlink, and a missing or malformed reference.
  (2) no-legacy  fails for files/lib/wine/dxvk-legacy/ and for any other dxvk-legacy path; (1) still judges dxvk/ alone.
  (3) launcher   fails for a proton that is not stock's, and for a legacy token even in a proton whose sha256 is the reference's.
  wiring         the artifact verifier's block (extracted verbatim) passes a stock-equal artifact, fails a mutated one with the
                 report on stderr, and fails closed without the PIN_STOCK_* reference.
"""
import os
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / 'scripts/verify-single-dxvk.py'
COMMON = ROOT / 'scripts/pinned-ge-common.sh'
VERIFIER = ROOT / 'scripts/verify-pinned-ge-artifact.sh'
ENV = dict(os.environ, GIT_NO_LAZY_FETCH='1', PACKAGE_RELEASE='0')
COMMIT = 'a541938e36e05871764eba77c324accfb864d2e1'
OTHER = '2cae043bdf767c8a7a2e0ee8d41537acfe773e8e'
DLLS = ('d3d8', 'd3d9', 'd3d10core', 'd3d11', 'dxgi')
ARCHES = (('i386-windows', False), ('x86_64-windows', True))
COFF_TS, CHECKSUM, EXPORT_TS = 0x88, 0xd8, 0x404     # e_lfanew 0x80: +8, +24+64; export directory at file offset 0x400, +4


def make_pe(plus, stamps=(0x11111111, 0x22222222, 0x33333333), payload=b'dxvk', export_raw=0x400, exports=True):
    data = bytearray(0x600)
    data[0:2] = b'MZ'
    struct.pack_into('<I', data, 0x3c, 0x80)
    data[0x80:0x84] = b'PE\0\0'
    optional_size = 240 if plus else 224
    struct.pack_into('<HHIIIHH', data, 0x84, 0x8664 if plus else 0x14c, 1, stamps[0], 0, 0, optional_size, 0x2022)
    optional = 0x98
    struct.pack_into('<H', data, optional, 0x20b if plus else 0x10b)
    struct.pack_into('<I', data, optional + 64, stamps[1])
    count_at, directories = (optional + 108, optional + 112) if plus else (optional + 92, optional + 96)
    struct.pack_into('<I', data, count_at, 16)
    struct.pack_into('<II', data, directories, 0x1000 if exports else 0, 40 if exports else 0)
    table = optional + optional_size
    data[table:table + 8] = b'.edata\0\0'
    struct.pack_into('<IIII', data, table + 8, 0x100, 0x1000, 0x100, export_raw)
    struct.pack_into('<I', data, export_raw + 4, stamps[2])
    data[0x520:0x520 + len(payload)] = payload
    return bytes(data)


def make_tool(root, proton=b'#!/usr/bin/env python3\n# GE-Proton11-16 launcher stand-in\n', commit=COMMIT,
              stamps=(0x11111111, 0x22222222, 0x33333333)):
    dxvk = root / 'files/lib/wine/dxvk'
    for arch, plus in ARCHES:
        (dxvk / arch).mkdir(parents=True)
        for name in DLLS:
            (dxvk / arch / (name + '.dll')).write_bytes(make_pe(plus, stamps, payload=(arch + name).encode()))
        (dxvk / arch / 'openvr_api_dxvk.dll').write_bytes(b'MZ Valve prebuilt openvr ' + arch.encode())
    (dxvk / 'version').write_text(' %s dxvk (v3.2-11-g%s)\n' % (commit, commit[:9]))
    (root / 'files/lib/wine/x86_64-windows').mkdir(parents=True)
    (root / 'files/lib/wine/x86_64-windows/mfmediaengine.dll').write_bytes(b'MZ not DXVK')
    (root / 'proton').write_bytes(proton)
    return root


def flip(path, offset):
    data = bytearray(path.read_bytes())
    data[offset] ^= 0xff
    path.write_bytes(bytes(data))


def describe(stock):
    proc = subprocess.run(['python3', '-I', str(SCRIPT), '--describe', str(stock)], env=ENV, text=True,
                          capture_output=True, timeout=60)
    assert proc.returncode == 0, proc.stderr
    return dict(line.split('=', 1) for line in proc.stdout.splitlines())


class SingleDxvk(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix='rtsp-single-dxvk-', dir=os.environ.get('TMPDIR')))
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.stock = make_tool(self.tmp / 'stock')
        self.ref = describe(self.stock)
        self.tool = self.tmp / 'tool'
        shutil.copytree(self.stock, self.tool, symlinks=True)
        self.dxvk = self.tool / 'files/lib/wine/dxvk'

    def check(self, tool=None, **override):
        ref = dict(self.ref, **override)
        proc = subprocess.run(['python3', '-I', str(SCRIPT), '--tool-dir', str(tool or self.tool),
                               '--stock-proton-sha256', ref['PIN_STOCK_PROTON_SHA256'],
                               '--stock-dxvk-commit', ref['PIN_STOCK_DXVK_COMMIT'],
                               '--stock-dxvk-files', ref['PIN_STOCK_DXVK_FILES']],
                              env=ENV, text=True, capture_output=True, timeout=60)
        verdicts = tuple(next(l.rsplit(': ', 1)[1] for l in proc.stdout.splitlines() if l.startswith('check (%d) ' % n))
                         for n in (1, 2, 3))
        return proc, verdicts

    def assertVerdicts(self, expected, needle=None, **override):
        proc, verdicts = self.check(**override)
        self.assertEqual(verdicts, expected, proc.stdout)
        self.assertEqual(proc.returncode, 0 if expected == ('PASS',) * 3 else 1, proc.stdout)
        if needle:
            self.assertIn(needle, proc.stdout)
        return proc

    def test_describe_rows(self):
        rows = self.ref['PIN_STOCK_DXVK_FILES'].split(',')
        self.assertEqual(len(rows), 13)
        self.assertEqual(self.ref['PIN_STOCK_DXVK_COMMIT'], COMMIT)
        self.assertIn('i386-windows/d3d11.dll:pe-stamps:0x%x:0x%x:0x%x:' % (COFF_TS, CHECKSUM, EXPORT_TS),
                      self.ref['PIN_STOCK_DXVK_FILES'])
        self.assertIn('x86_64-windows/dxgi.dll:pe-stamps:0x%x:0x%x:0x%x:' % (COFF_TS, CHECKSUM, EXPORT_TS),
                      self.ref['PIN_STOCK_DXVK_FILES'])
        self.assertTrue(any(r.startswith('x86_64-windows/openvr_api_dxvk.dll:exact:') for r in rows))
        self.assertTrue(any(r.startswith('version:exact:') for r in rows))

    def test_byte_copy_passes(self):
        proc = self.assertVerdicts(('PASS', 'PASS', 'PASS'))
        self.assertIn('COFF header TimeDateStamp at e_lfanew + 8', proc.stdout)
        self.assertIn('single-DXVK: PASS', proc.stdout)

    def test_only_the_three_stamp_fields_changed_passes(self):
        rebuilt = make_tool(self.tmp / 'rebuilt', stamps=(0x5a5a5a5a, 0x00c0ffee, 0x7e7e7e7e))
        self.assertNotEqual((rebuilt / 'files/lib/wine/dxvk/i386-windows/d3d11.dll').read_bytes(),
                            (self.stock / 'files/lib/wine/dxvk/i386-windows/d3d11.dll').read_bytes())
        proc, verdicts = self.check(tool=rebuilt)
        self.assertEqual(verdicts, ('PASS', 'PASS', 'PASS'), proc.stdout)
        self.assertIn('equals stock except the three PE build-stamp fields', proc.stdout)

    def test_each_single_stamp_field_alone_passes(self):
        for offset in (COFF_TS, CHECKSUM, EXPORT_TS):
            with self.subTest(offset=offset):
                path = self.dxvk / 'x86_64-windows/d3d9.dll'
                original = path.read_bytes()
                flip(path, offset + 1)
                self.assertVerdicts(('PASS', 'PASS', 'PASS'))
                path.write_bytes(original)

    def test_a_byte_outside_the_fields_fails(self):
        for offset in (COFF_TS - 1, COFF_TS + 4, CHECKSUM + 4, EXPORT_TS - 1, EXPORT_TS + 4, 0x530):
            with self.subTest(offset=offset):
                path = self.dxvk / 'i386-windows/d3d11.dll'
                original = path.read_bytes()
                flip(path, offset)
                self.assertVerdicts(('FAIL', 'PASS', 'PASS'))
                path.write_bytes(original)

    def test_openvr_is_compared_unmasked(self):
        flip(self.dxvk / 'x86_64-windows/openvr_api_dxvk.dll', 3)
        self.assertVerdicts(('FAIL', 'PASS', 'PASS'), 'x86_64-windows/openvr_api_dxvk.dll differs from stock')

    def test_dll_removed_or_added_fails(self):
        (self.dxvk / 'i386-windows/d3d8.dll').unlink()
        self.assertVerdicts(('FAIL', 'PASS', 'PASS'), 'missing file files/lib/wine/dxvk/i386-windows/d3d8.dll')
        shutil.copy(self.stock / 'files/lib/wine/dxvk/i386-windows/d3d8.dll', self.dxvk / 'i386-windows/d3d8.dll')
        self.assertVerdicts(('PASS', 'PASS', 'PASS'))
        shutil.copy(self.dxvk / 'x86_64-windows/dxgi.dll', self.dxvk / 'x86_64-windows/d3d12.dll')
        self.assertVerdicts(('FAIL', 'PASS', 'PASS'), 'extra file files/lib/wine/dxvk/x86_64-windows/d3d12.dll')

    def test_extra_directory_fails(self):
        (self.dxvk / 'arm64-windows').mkdir()
        self.assertVerdicts(('FAIL', 'PASS', 'PASS'), 'directory set differs from stock')

    def test_version_naming_another_commit_fails(self):
        (self.dxvk / 'version').write_text(' %s dxvk (v3.2-11-g%s)\n' % (OTHER, OTHER[:9]))
        self.assertVerdicts(('FAIL', 'PASS', 'PASS'), 'version does not name the stock DXVK commit')
        # Also when the reference row is regenerated for that file: the commit is checked on its own.
        stock2 = make_tool(self.tmp / 'stock2', commit=OTHER)
        rows = describe(stock2)['PIN_STOCK_DXVK_FILES']
        self.assertVerdicts(('FAIL', 'PASS', 'PASS'), 'version does not name the stock DXVK commit', PIN_STOCK_DXVK_FILES=rows)

    def test_headers_that_place_the_fields_elsewhere_fail(self):
        path = self.dxvk / 'x86_64-windows/d3d11.dll'
        path.write_bytes(make_pe(True, payload=b'x86_64-windowsd3d11', export_raw=0x480))
        self.assertVerdicts(('FAIL', 'PASS', 'PASS'), 'the headers differ')

    def test_dll_without_export_directory_fails(self):
        path = self.dxvk / 'i386-windows/dxgi.dll'
        path.write_bytes(make_pe(False, payload=b'i386-windowsdxgi', exports=False))
        self.assertVerdicts(('FAIL', 'PASS', 'PASS'), 'cannot locate the PE build-stamp fields')

    def test_symlink_fails(self):
        path = self.dxvk / 'i386-windows/d3d9.dll'
        path.unlink()
        path.symlink_to(self.stock / 'files/lib/wine/dxvk/i386-windows/d3d9.dll')
        self.assertVerdicts(('FAIL', 'PASS', 'PASS'), 'is not a regular file or directory')

    def test_missing_or_malformed_reference_fails_closed(self):
        self.assertVerdicts(('FAIL', 'PASS', 'PASS'), 'missing or malformed', PIN_STOCK_DXVK_FILES='')
        self.assertVerdicts(('FAIL', 'PASS', 'PASS'), 'missing or malformed', PIN_STOCK_DXVK_COMMIT='')
        self.assertVerdicts(('PASS', 'PASS', 'FAIL'), 'missing or malformed', PIN_STOCK_PROTON_SHA256='')
        no_version = ','.join(r for r in self.ref['PIN_STOCK_DXVK_FILES'].split(',') if not r.startswith('version:'))
        self.assertVerdicts(('FAIL', 'PASS', 'PASS'), 'no exact version row', PIN_STOCK_DXVK_FILES=no_version)
        proc = subprocess.run(['python3', '-I', str(SCRIPT), '--tool-dir', str(self.tool)], env=ENV, text=True,
                              capture_output=True, timeout=60)
        self.assertEqual(proc.returncode, 1, proc.stdout)
        self.assertIn('single-DXVK: FAIL', proc.stdout)

    def test_dxvk_legacy_directory_fails_check_2_only(self):
        shutil.copytree(self.dxvk, self.tool / 'files/lib/wine/dxvk-legacy')
        self.assertVerdicts(('PASS', 'FAIL', 'PASS'), 'dxvk-legacy path in the artifact: files/lib/wine/dxvk-legacy')

    def test_any_other_dxvk_legacy_path_fails(self):
        for rel in ('share/default_pfx/dxvk_legacy.conf', 'files/lib/DXVK-Legacy', 'files/lib/wine/x86_64-windows/dxvklegacy.txt'):
            with self.subTest(rel=rel):
                path = self.tool / rel
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text('x')
                self.assertVerdicts(('PASS', 'FAIL', 'PASS'))
                path.unlink()

    def test_launcher_not_stock_fails(self):
        (self.tool / 'proton').write_bytes((self.stock / 'proton').read_bytes() + b'# changed\n')
        self.assertVerdicts(('PASS', 'PASS', 'FAIL'), "is not stock GE-Proton11-16's proton")

    def test_legacy_token_fails_even_with_the_reference_sha256(self):
        for token in (b'DXVK_LEGACY_DEFAULT_APPIDS = ("438100",)', b'"PROTON_DXVK_LEGACY" in self.env', b'"nodxvklegacy"'):
            with self.subTest(token=token):
                tokened = self.tmp / ('tokened-%d' % len(token))
                make_tool(tokened, proton=(self.stock / 'proton').read_bytes() + token + b'\n')
                ref = describe(tokened)
                proc, verdicts = self.check(tool=tokened, PIN_STOCK_PROTON_SHA256=ref['PIN_STOCK_PROTON_SHA256'])
                self.assertEqual(verdicts, ('PASS', 'PASS', 'FAIL'), proc.stdout)
                self.assertIn('ok: proton is byte-identical to stock', proc.stdout)
                self.assertIn('proton contains the dual-DXVK token', proc.stdout)


class VerifierWiring(unittest.TestCase):
    """The artifact verifier's single-DXVK block, extracted verbatim, run against synthetic tool directories."""

    def setUp(self):
        text = VERIFIER.read_text()
        start = text.index('pinned_ge_require_stock_dxvk_reference\nif ! single_dxvk_report=')
        self.block = text[start:text.index('\nfi\n', start) + 4]
        self.tmp = Path(tempfile.mkdtemp(prefix='rtsp-single-dxvk-wiring-', dir=os.environ.get('TMPDIR')))
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.stock = make_tool(self.tmp / 'stock')
        self.ref = describe(self.stock)

    def run_block(self, tool, ref):
        env = {k: v for k, v in ENV.items() if not k.startswith('PIN_STOCK_')}
        env.update(ref, PIN_SOURCE_VERSION='GE-Proton11-19')
        return subprocess.run(['bash', '-c', 'set -euo pipefail; source "$1"; ROOT_DIR="$2"; TOOL_DIR="$3"; '
                               'PIN_STOCK_PROTON_SHA256="${PIN_STOCK_PROTON_SHA256:-}"; '
                               'PIN_STOCK_DXVK_COMMIT="${PIN_STOCK_DXVK_COMMIT:-}"; '
                               'PIN_STOCK_DXVK_FILES="${PIN_STOCK_DXVK_FILES:-}"\n' + self.block + 'echo wired-ok\n',
                               'wiring', str(COMMON), str(ROOT), str(tool)],
                              env=env, text=True, capture_output=True, timeout=60)

    def test_stock_equal_artifact_passes(self):
        rebuilt = make_tool(self.tmp / 'rebuilt', stamps=(1, 2, 3))
        proc = self.run_block(rebuilt, self.ref)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(proc.stdout, 'wired-ok\n')

    def test_mutated_artifact_fails_with_the_report(self):
        tool = make_tool(self.tmp / 'mutated')
        (tool / 'files/lib/wine/dxvk-legacy').mkdir()
        proc = self.run_block(tool, self.ref)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn('check (2) no-legacy: FAIL', proc.stderr)
        self.assertIn("artifact is not GE-Proton11-19's single DXVK and launcher", proc.stderr)

    def test_without_the_reference_fails_closed(self):
        for missing in ('PIN_STOCK_PROTON_SHA256', 'PIN_STOCK_DXVK_COMMIT', 'PIN_STOCK_DXVK_FILES'):
            with self.subTest(missing=missing):
                ref = {k: v for k, v in self.ref.items() if k != missing}
                proc = self.run_block(self.stock, ref)
                self.assertNotEqual(proc.returncode, 0)
                self.assertNotIn('wired-ok', proc.stdout)
                self.assertIn('binds no stock GE-Proton11-16 DXVK reference', proc.stderr)


if __name__ == '__main__':
    unittest.main(verbosity=2)
