#!/usr/bin/env python3
"""SE4-P13 (GE-Proton11-14): offline checks of the three layout changes in the shared tooling.

  D7  PIN_GE_PROTONFIXES_PATCH_POINT: the driver generation (extracted verbatim from prepare-pinned-ge-source.sh) requires exactly one
      protonfixes application point when the key is unset (every earlier pin) and none when it is `absent`; the loader accepts only
      `absent`, and never with a GE patch-overlap manifest.
  D8  PIN_PIPER_BUILD_LAYOUT: the loader accepts only `phonemize-package`; the CMakeLists transformation of the piper-phonemize package
      (extracted verbatim from build-pinned-ge.sh) is exact, idempotent and refuses a changed or unexpected file.
  PIN_GE_FINAL_WINE_DIFF_CHECK_SHA256 (P1 run 3): the pinned final Wine diff-check: the real SE4-P13 output passes; a wrong sha256, an
      added entry in an RTSP-series file, a missing baseline entry and an added entry no GE post-hook patch explains are refused.
  TOOLFIX-3559 (G3 run1): the state value final_diff_check_baseline_match is the same for its writers (build-pinned-ge.sh's
      invocation, prepare-pinned-ge-source.sh's prepared state; extracted verbatim) and its readers (the media-cleanup provenance
      check and pinned_ge_require_resume_invocation, which build-pinned-ge.sh --resume, record-pinned-ge-resume-state.sh and
      verify-pinned-ge-artifact.sh call): `pinned-final` with the key, `passed` without (runtime cases: tests/tooling/resume-build.sh).
  D8b (P1 run 4): piper's CMakeLists.txt staged with its fmt/spdlog URLs local (piper re-configures on every make under GE-Proton11-14):
      exact, idempotent, refuses a changed version, a duplicated anchor or a differing existing copy.
  D5  launcher policy dxvk-legacy-verified-ge14: the chain 0002-...-ge14 then 0003, the dual-DXVK predicate, and 0002-ge14 carries
      exactly 0002's added and removed lines (only its context is refreshed).
"""
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
COMMON = ROOT / 'scripts/pinned-ge-common.sh'
PREPARE = ROOT / 'scripts/prepare-pinned-ge-source.sh'
BUILD = ROOT / 'scripts/build-pinned-ge.sh'
ENV = dict(os.environ, GIT_NO_LAZY_FETCH='1', PACKAGE_RELEASE='0')
L0002 = ROOT / 'patches/proton/0002-launcher-add-dxvk-legacy-selection.patch'
L0002_GE14 = ROOT / 'patches/proton/0002-launcher-add-dxvk-legacy-selection-ge14.patch'
ESPEAK = 'https://github.com/rhasspy/espeak-ng/archive/0f65aa301e0d6bae5e172cc74197d32a6182200f.zip'
ANCHOR = '        CMAKE_ARGS -DCMAKE_INSTALL_PREFIX:PATH=${ESPEAK_NG_DIR}'

DRIVER_HEAD = '''#!/bin/bash

apply_patch() {
    local patch_path="$1"
    patch -Np1 < "$patch_path"
}

apply_all_in_dir() {
    local dir="$1"
    for patch in "$dir"/*.patch; do
        patch -Np1 < "$patch"
    done
}

'''
PROTONFIXES = '    apply_all_in_dir "../patches/protonfixes/"\n'
DRIVER_TAIL = '''    apply_all_in_dir "../patches/ge-video-rework/"
    ./tools/make_requests
'''


def run(*args, **kwargs):
    return subprocess.run(args, env=ENV, text=True, capture_output=True, timeout=120, **kwargs)


def heredoc(path, start):
    text = path.read_text()
    i = text.index(start)
    i = text.index("<<'PY'\n", i) + len("<<'PY'\n")
    return text[i:text.index('\nPY\n', i) + 1]


def shell(script, *args):
    return run('bash', '-eu', '-c', 'source "$1"; shift; ' + script, 'x', str(COMMON), *args)


def base_config(name, extra='', replace=None):
    p = ROOT / 'config' / name
    if not p.is_file():
        raise unittest.SkipTest('pin %s not in this tree' % name)
    text = p.read_text()
    for a, b in (replace or {}).items():
        assert text.count(a) == 1, a
        text = text.replace(a, b)
    return text + extra


class DriverGeneration(unittest.TestCase):   # D7
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='rtsp-ge14-drv-')
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        (self.root / 'patches').mkdir()
        (self.root / 'gen.py').write_text(heredoc(PREPARE, 'python3 - "$SOURCE_DIR/patches/protonprep-valve-staging.sh"'))

    def generate(self, driver, overlap='0', point=None):
        (self.root / 'patches/protonprep-valve-staging.sh').write_text(driver)
        out = self.root / 'generated.sh'
        if out.exists():
            out.unlink()
        args = [str(self.root / 'patches/protonprep-valve-staging.sh'), str(out), overlap, '']
        if point is not None:
            args.append(point)
        proc = run('python3', '-I', str(self.root / 'gen.py'), *args)
        return proc, (out.read_text() if out.exists() else None)

    def test_unset_requires_one_point_as_before(self):
        p4, t4 = self.generate(DRIVER_HEAD + PROTONFIXES + DRIVER_TAIL)            # the earlier four-argument call
        p5, t5 = self.generate(DRIVER_HEAD + PROTONFIXES + DRIVER_TAIL, point='')  # the new call, key unset
        self.assertEqual((p4.returncode, p5.returncode), (0, 0), p4.stderr + p5.stderr)
        self.assertEqual(t4, t5)
        self.assertEqual(t5.count(PROTONFIXES), 1)
        p, t = self.generate(DRIVER_HEAD + DRIVER_TAIL, point='')
        self.assertNotEqual(p.returncode, 0)
        self.assertIn('expected exactly one GE protonfixes patch application point', p.stderr)

    def test_absent_requires_no_point(self):
        p, t = self.generate(DRIVER_HEAD + DRIVER_TAIL, point='absent')
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(t.count('bash "$RTSP_PATCH_HOOK"'), 1)
        self.assertNotIn('protonfixes', t)
        p, t = self.generate(DRIVER_HEAD + PROTONFIXES + DRIVER_TAIL, point='absent')
        self.assertNotEqual(p.returncode, 0)
        self.assertIn('expected no GE protonfixes patch application point', p.stderr)

    def test_absent_refuses_the_overlap_hook_and_unknown_modes(self):
        p, _ = self.generate(DRIVER_HEAD + DRIVER_TAIL, overlap='1', point='absent')
        self.assertNotEqual(p.returncode, 0)
        self.assertIn('needs the protonfixes application point', p.stderr)
        p, _ = self.generate(DRIVER_HEAD + PROTONFIXES + DRIVER_TAIL, point='one')
        self.assertNotEqual(p.returncode, 0)
        self.assertIn('unsupported GE protonfixes patch point', p.stderr)


class PinLoader(unittest.TestCase):   # D7, D8, D5
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='rtsp-ge14-pin-')
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)

    def load(self, text, script='true'):
        cfg = self.root / 'pin.env'
        cfg.write_text(text)
        return shell('PINNED_GE_CONFIG="$1"; pinned_ge_load_config; ' + script, str(cfg))

    def test_layout_keys(self):
        for extra, ok in (('PIN_GE_PROTONFIXES_PATCH_POINT=absent\n', True), ('PIN_GE_PROTONFIXES_PATCH_POINT=one\n', False),
                          ('PIN_PIPER_BUILD_LAYOUT=phonemize-package\n', True), ('PIN_PIPER_BUILD_LAYOUT=nested\n', False)):
            proc = self.load(base_config('ge-proton11-12-se4-p12.env', extra))
            self.assertEqual(proc.returncode == 0, ok, extra + proc.stderr)

    def test_earlier_pins_have_neither_key(self):
        proc = self.load(base_config('ge-proton11-12-se4-p12.env'),
                         'echo "${PIN_GE_PROTONFIXES_PATCH_POINT-unset} ${PIN_PIPER_BUILD_LAYOUT-unset}"')
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(proc.stdout, 'unset unset\n')

    def test_ge14_launcher_policy(self):
        text = base_config('ge-proton11-12-se4-p12.env', replace={
            'PIN_PROTON_LAUNCHER_POLICY=dxvk-legacy-verified\n': 'PIN_PROTON_LAUNCHER_POLICY=dxvk-legacy-verified-ge14\n'})
        proc = self.load(text, 'pinned_ge_launcher_patch_files; pinned_ge_policy_has_dxvk_legacy && echo dual')
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(proc.stdout.splitlines(), [str(L0002_GE14), str(ROOT / 'patches/proton/0003-launcher-verify-dxvk-legacy-set.patch'), 'dual'])
        proc = self.load(text.replace('dxvk-legacy-verified-ge14', 'dxvk-legacy-verified-ge15'))
        self.assertNotEqual(proc.returncode, 0)

    def test_p13_pin_loads(self):
        proc = self.load(base_config('ge-proton11-14-se4-p13.env'),
                         'echo "$PIN_ID $PIN_PROTON_LAUNCHER_POLICY $PIN_GE_PROTONFIXES_PATCH_POINT $PIN_PIPER_BUILD_LAYOUT"')
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(proc.stdout, 'ge-proton11-14-se4-p13 dxvk-legacy-verified-ge14 absent phonemize-package\n')


class LauncherPatch(unittest.TestCase):   # D5
    def test_ge14_0002_keeps_the_added_and_removed_lines(self):
        def changes(p):
            return [l for l in p.read_text().splitlines() if l[:1] in '+-' and not l.startswith(('+++', '---'))]
        self.assertEqual(changes(L0002_GE14), changes(L0002))


class PiperTransform(unittest.TestCase):   # D8
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='rtsp-ge14-piper-')
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        (self.root / 'stage.py').write_text(heredoc(BUILD, 'stage_piper_phonemize_package_inputs() {'))
        self.origin = self.root / 'CMakeLists.txt'
        self.origin.write_text('project(x)\nExternalProject_Add(\n    espeak_ng_external\n        URL "%s"\n%s\n)\n' % (ESPEAK, ANCHOR))
        self.local = 'file:///src/contrib/piper/downloads/piper-phonemize/espeak-ng/0f65aa301e0d6bae5e172cc74197d32a6182200f.zip'
        self.sonic = '        CMAKE_ARGS -DFETCHCONTENT_SOURCE_DIR_SONIC-GIT:PATH=/build/obj-piper-phonemize-x86_64/pinned-contrib/sonic-source'

    def stage(self, dest):
        return run('python3', '-I', str(self.root / 'stage.py'), str(self.origin), str(dest), self.local, self.sonic)

    def test_exact_and_idempotent(self):
        dest = self.root / 'copy/CMakeLists.txt'
        dest.parent.mkdir()
        p = self.stage(dest)
        self.assertEqual(p.returncode, 0, p.stderr)
        text = dest.read_text()
        self.assertNotIn(ESPEAK, text)
        self.assertEqual(text.count(self.local), 1)
        self.assertEqual(text.count(ANCHOR + '\n' + self.sonic + '\n'), 1)
        self.assertEqual(self.stage(dest).returncode, 0)          # an existing equal copy is accepted unchanged
        self.assertEqual(dest.read_text(), text)

    def test_refusals(self):
        dest = self.root / 'copy/CMakeLists.txt'
        dest.parent.mkdir()
        dest.write_text('something else\n')
        p = self.stage(dest)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn('differs from the pinned transformation', p.stderr)
        dest.unlink()
        self.origin.write_text(self.origin.read_text().replace(ANCHOR, '        CMAKE_ARGS -DOTHER=1'))
        p = self.stage(dest)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn('anchor is not exact', p.stderr)




class PiperPackageTransform(unittest.TestCase):   # P1 run 4, VC1's option A for piper
    CMAKE = ('project(piper)\n'
             'if(NOT DEFINED FMT_DIR)\n  set(FMT_VERSION "10.0.0")\n  ExternalProject_Add(\n    fmt_external\n'
             '    URL "https://github.com/fmtlib/fmt/archive/refs/tags/${FMT_VERSION}.zip"\n  )\nendif()\n'
             'if(NOT DEFINED SPDLOG_DIR)\n  set(SPDLOG_VERSION "1.12.0")\n  ExternalProject_Add(\n    spdlog_external\n'
             '    URL "https://github.com/gabime/spdlog/archive/refs/tags/v${SPDLOG_VERSION}.zip"\n  )\nendif()\n')

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='rtsp-ge14-piper2-')
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        (self.root / 'stage.py').write_text(heredoc(BUILD, 'stage_piper_package_cmakelists() {'))
        self.origin = self.root / 'CMakeLists.txt'
        self.origin.write_text(self.CMAKE)
        self.fmt = 'file:///src/contrib/piper/downloads/fmt/10.0.0.zip'
        self.spdlog = 'file:///src/contrib/piper/downloads/spdlog/v1.12.0.zip'
        (self.root / 'copy').mkdir()

    def stage(self, dest):
        return run('python3', '-I', str(self.root / 'stage.py'), str(self.origin), str(dest), self.fmt, self.spdlog)

    def test_local_urls_exact_and_idempotent(self):
        dest = self.root / 'copy/CMakeLists.txt'
        p = self.stage(dest)
        self.assertEqual(p.returncode, 0, p.stderr)
        text = dest.read_text()
        self.assertNotIn('https://github.com', text)
        self.assertEqual(text.count('    URL "%s"\n' % self.fmt), 1)
        self.assertEqual(text.count('    URL "%s"\n' % self.spdlog), 1)
        self.assertEqual(self.stage(dest).returncode, 0)
        self.assertEqual(dest.read_text(), text)

    def test_refusals(self):
        dest = self.root / 'copy/CMakeLists.txt'
        dest.write_text('other\n')
        p = self.stage(dest)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn('differs from the pinned transformation', p.stderr)
        dest.unlink()
        self.origin.write_text(self.CMAKE.replace('"10.0.0"', '"10.1.0"'))
        p = self.stage(dest)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn('anchor is not exact', p.stderr)
        self.origin.write_text(self.CMAKE + self.CMAKE[self.CMAKE.index('if(NOT DEFINED SPDLOG_DIR)'):])
        p = self.stage(dest)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn('anchor is not exact', p.stderr)



class PiperLocalArchiveCheck(unittest.TestCase):   # P1 run 5: the check reads CMake's own urlinfo record
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='rtsp-ge14-piper3-')
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        text = BUILD.read_text()
        i = text.index('require_local_piper_top_level_downloads() {')
        fn = text[i:text.index('\n}\n', i) + 3]
        (self.root / 'fn.sh').write_text('pinned_ge_fail() { echo "FAIL: $*" >&2; return 1; }\n' + fn)
        self.src = '/src/worktree'
        for stamp, name, archive in (('f', 'fmt_external', 'fmt/10.0.0.zip'), ('s', 'spdlog_external', 'spdlog/v1.12.0.zip')):
            d = self.root / 'build/obj-piper-x86_64' / stamp / 'src' / (name + '-stamp')
            d.mkdir(parents=True)
            (d / (name + '-urlinfo.txt')).write_text('method=url\nurl(s)=%s/contrib/piper/downloads/%s\nhash=\n' % (self.src, archive))

    def check(self):
        return run('bash', '-c', 'source "$1"; BUILD_DIR="$2"; SOURCE_DIR="$3"; require_local_piper_top_level_downloads',
                   'x', str(self.root / 'fn.sh'), str(self.root / 'build'), self.src)

    def test_local_archives_pass(self):
        p = self.check()
        self.assertEqual(p.returncode, 0, p.stderr)

    def test_remote_url_refused(self):
        f = self.root / 'build/obj-piper-x86_64/f/src/fmt_external-stamp/fmt_external-urlinfo.txt'
        f.write_text('method=url\nurl(s)=https://github.com/fmtlib/fmt/archive/refs/tags/10.0.0.zip\nhash=\n')
        p = self.check()
        self.assertNotEqual(p.returncode, 0)
        self.assertIn('does not come from the local archive', p.stderr)

    def test_download_script_refused(self):
        (self.root / 'build/obj-piper-x86_64/s/src/spdlog_external-stamp/download-spdlog_external.cmake').write_text('x\n')
        p = self.check()
        self.assertNotEqual(p.returncode, 0)


class FinalDiffCheck(unittest.TestCase):   # P1 run 3, VC1's option A: PIN_GE_FINAL_WINE_DIFF_CHECK_SHA256
    FX = ROOT / 'tests/tooling/fixtures/ge14-final-wine-diff-check'
    REAL = 'ab3c54fed711273b227423a6ba9d712a7b56031838dbb5f4c8760b5ef1ec3e92'
    GE_PATCH = 'patches/wine-hotfixes/pending/d3dx-cur-ico-bounds-and-cursor-alpha-for-le-mans-ultimate.patch'

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='rtsp-ge14-diffcheck-')
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        (self.root / 'check.py').write_text(heredoc(PREPARE, 'ge_final_diff_check_post_hook="$(python3 -'))
        src = self.root / 'source'
        (src / 'patches/wine-hotfixes/pending').mkdir(parents=True)
        (src / self.GE_PATCH).write_text('--- a/dlls/d3dx9_36/d3dx_helpers.c\n+++ b/dlls/d3dx9_36/d3dx_helpers.c\n@@ -1 +1,2 @@\n x\n+    \n')
        (self.root / 'driver.sh').write_text('#!/usr/bin/env bash\n    bash "$RTSP_PATCH_HOOK"\n'
                                             '    apply_patch "../' + self.GE_PATCH + '"\n\n    popd\n')
        self.audit = self.root / 'audit.tsv'
        self.audit.write_text((self.FX / 'rtsp-touched-paths.tsv').read_text())

    def check(self, final_text, want, baseline=None):
        final = self.root / 'final.txt'
        final.write_bytes(final_text.encode())
        base = baseline or (self.FX / 'baseline.txt')
        return run('python3', '-I', str(self.root / 'check.py'), str(base), str(final), want, str(self.audit),
                   str(self.root / 'driver.sh'), str(self.root / 'source'))

    def test_real_p13_output(self):
        final = (self.FX / 'final.txt').read_text()
        p = self.check(final, self.REAL)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(p.stdout, 'dlls/d3dx9_36/d3dx_helpers.c=' + self.GE_PATCH + '\n')

    def test_wrong_sha256(self):
        p = self.check((self.FX / 'final.txt').read_text(), '0' * 64)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn('the pin wants', p.stderr)

    def test_added_entry_in_an_rtsp_file(self):
        self.audit.write_text(self.audit.read_text() + 'touched_path\tdlls/d3dx9_36/d3dx_helpers.c\n')
        final = (self.FX / 'final.txt').read_text()
        p = self.check(final, self.REAL)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn('names a file the RTSP series touches', p.stderr)

    def test_missing_baseline_entry(self):
        lines = (self.FX / 'final.txt').read_text().split('\n')
        i = next(k for k, l in enumerate(lines) if l.startswith('dlls/winealsa.drv/alsa.c:935:'))
        final = '\n'.join(lines[:i] + lines[i + 2:])
        import hashlib
        p = self.check(final, hashlib.sha256(final.encode()).hexdigest())
        self.assertNotEqual(p.returncode, 0)
        self.assertIn('hook-baseline entry missing or changed', p.stderr)

    def test_no_ge_patch_for_the_added_file(self):
        (self.root / 'driver.sh').write_text('#!/usr/bin/env bash\n    bash "$RTSP_PATCH_HOOK"\n\n    popd\n')
        p = self.check((self.FX / 'final.txt').read_text(), self.REAL)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn('no GE post-hook patch touches', p.stderr)

    def test_loader_key(self):
        cfg = self.root / 'pin.env'
        for value, ok in ((self.REAL, True), ('ABC', False)):
            cfg.write_text(base_config('ge-proton11-12-se4-p12.env', 'PIN_GE_FINAL_WINE_DIFF_CHECK_SHA256=' + value + '\n'))
            proc = shell('PINNED_GE_CONFIG="$1"; pinned_ge_load_config; pinned_ge_final_diff_check_match_value', str(cfg))
            self.assertEqual(proc.returncode == 0, ok, proc.stderr)
            if ok:
                self.assertEqual(proc.stdout, 'pinned-final\n')
        cfg.write_text(base_config('ge-proton11-12-se4-p12.env'))
        proc = shell('PINNED_GE_CONFIG="$1"; pinned_ge_load_config; pinned_ge_final_diff_check_match_value', str(cfg))
        self.assertEqual((proc.returncode, proc.stdout), (0, 'passed\n'), proc.stderr)


class FinalDiffCheckValue(unittest.TestCase):
    """TOOLFIX-3559: final_diff_check_baseline_match, writers and readers agree with pinned_ge_final_diff_check_match_value."""
    WRITER = re.compile(r'\n( *)if \[\[ -z "\$\{PIN_GE_FINAL_WINE_DIFF_CHECK_SHA256:-\}" \]\]; then\n *printf \'final_diff_check_baseline_match\\tpassed\\n\'\n'
                        r' *else\n *printf \'final_diff_check_baseline_match\\tpinned-final\\n\'[^\n]*\n *fi\n')
    KEY = 'f' * 64

    def run_writer(self, block, key):
        env = dict(ENV); env.pop('PIN_GE_FINAL_WINE_DIFF_CHECK_SHA256', None)
        if key:
            env['PIN_GE_FINAL_WINE_DIFF_CHECK_SHA256'] = key
        return subprocess.run(['bash', '-euc', block], env=env, text=True, capture_output=True, timeout=60)

    def helper(self, key):
        return shell(('PIN_GE_FINAL_WINE_DIFF_CHECK_SHA256=%s; ' % key if key else 'unset PIN_GE_FINAL_WINE_DIFF_CHECK_SHA256; ')
                     + 'pinned_ge_final_diff_check_match_value')

    def test_writers_follow_the_helper(self):
        for path in (BUILD, PREPARE):
            blocks = [m.group(0) for m in self.WRITER.finditer(path.read_text())]
            self.assertEqual(len(blocks), 1, path.name)
            for key in (self.KEY, ''):
                out = self.run_writer(blocks[0], key)
                self.assertEqual(out.returncode, 0, out.stderr)
                self.assertEqual(out.stdout, 'final_diff_check_baseline_match\t' + self.helper(key).stdout, (path.name, key))

    def test_readers_use_the_helper(self):
        text = COMMON.read_text()
        self.assertNotIn('final_diff_check_baseline_match\tpassed', text)
        body = text.split('\npinned_ge_require_resume_invocation() {\n', 1)[1].split('\n}\n', 1)[0]
        self.assertEqual(body.count('final_diff_check_baseline_match\t$(pinned_ge_final_diff_check_match_value)'), 1)
        self.assertEqual(text.count('final_diff_check_baseline_match)" \\\n        == "$(pinned_ge_final_diff_check_match_value)"'), 1)
        for path in (BUILD, ROOT / 'scripts/record-pinned-ge-resume-state.sh', ROOT / 'scripts/verify-pinned-ge-artifact.sh'):
            self.assertIn('pinned_ge_require_resume_invocation \\\n', path.read_text(), path.name)

    def test_resume_invocation_runtime_cases(self):
        """TOOLFIX-3559 at runtime: resume-build.sh's opt-in P13 cases (with the key, pinned-final passes and passed fails; without it,
        pinned-final fails), on the same fixture the script builds for its other resume checks."""
        env = dict(ENV, RESUME_BUILD_P13_FINAL_DIFF='1')
        proc = subprocess.run(['bash', str(ROOT / 'tests/tooling/resume-build.sh')], env=env, capture_output=True, text=True, timeout=900)
        self.assertEqual(proc.returncode, 0, proc.stderr[-3000:])

    def test_preparation_requires_both_writer_lines(self):
        """G1: verify-preparation's static build-record list names the build script's writer line for both values."""
        vp = (ROOT / 'scripts/verify-preparation.sh').read_text()
        for value in ('passed', 'pinned-final'):
            self.assertIn("    'final_diff_check_baseline_match\\t%s' \\\n" % value, vp, value)
            self.assertIn("printf 'final_diff_check_baseline_match\\t%s\\n'" % value, BUILD.read_text(), value)

    def test_p13_pin_expects_pinned_final(self):
        p13 = ROOT / 'config/ge-proton11-14-se4-p13.env'
        if not p13.is_file():
            raise unittest.SkipTest('no SE4-P13 pin in this tree')
        proc = shell('PINNED_GE_CONFIG="$1"; pinned_ge_load_config; pinned_ge_final_diff_check_match_value', str(p13))
        self.assertEqual((proc.returncode, proc.stdout), (0, 'pinned-final\n'), proc.stderr)



def _media_provenance_module():
    """tests/tooling/test_media_provenance.py, loaded by path: its fixture is reused here without collecting its own cases (those run in
    verify-preparation, also in the gates' P12 mirror, whose pinned-ge-common.sh has no SE4-P13 branch, so the P13 cases live here)."""
    import importlib.util
    spec = importlib.util.spec_from_file_location('rtsp_media_provenance_fixture', ROOT / 'tests/tooling/test_media_provenance.py')
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


_MP = _media_provenance_module()


class P13MediaProvenance(_MP.SelectedSeriesTests):
    """N2 (TOOLFIX-3559 audit): the SE4-P13 branch of pinned_ge_require_prepared_media_provenance. With PIN_GE_FINAL_WINE_DIFF_CHECK_SHA256
    the prepared state records final_diff_check_baseline_match=pinned-final and the final Wine diff-check output (its sha256 is the pin's),
    and the current output must equal that record, not the hook baseline."""

    def setUp(self):
        super().setUp()
        (self.wine / "other.c").write_text("fixture post-hook file\n")
        self.git("add", "other.c")
        (self.wine / "other.c").write_text("fixture post-hook file \n")   # a non-RTSP path: the final diff-check reports it
        self.final = self.state / "ge-final-wine-diff-check.txt"
        self.final.write_text(self.current_diff_check())
        self.key = _MP.sha(self.final)
        self.state_values.update(final_diff_check_baseline_match="pinned-final", ge_final_wine_diff_check_sha256=self.key,
                                 ge_final_wine_diff_check_post_hook="other.c=patches/fixture/post-hook.patch")
        self.write_evidence()

    def current_diff_check(self):
        return subprocess.run(["git", "-C", str(self.wine), "diff", "--check"], capture_output=True, text=True,
                              env={**os.environ, "GIT_NO_LAZY_FETCH": "1"}).stdout

    def check_p13(self, key):
        env = {**os.environ, "GIT_NO_LAZY_FETCH": "1"}
        env.pop("PIN_GE_FINAL_WINE_DIFF_CHECK_SHA256", None)
        if key:
            env["PIN_GE_FINAL_WINE_DIFF_CHECK_SHA256"] = key
        command = ('source "$1"; PINNED_GE_ROOT="$2"; PIN_SOURCE_COMMIT="$3"; PIN_GE_MEDIA_CLEANUP_MANIFEST=config/cleanup.tsv; '
                   'PIN_GE_MEDIA_CLEANUP_MANIFEST_SHA256="$4"; pinned_ge_require_prepared_media_provenance "$5" "$6" "$7"')
        return subprocess.run(["bash", "-c", command, "fixture", str(COMMON), str(self.root),
                               self.commit, _MP.sha(self.manifest), str(self.source), str(self.state), str(self.archived)],
                              capture_output=True, text=True, env=env)

    def test_p13_final_record_passes(self):
        self.assertTrue(self.final.read_text(), "fixture: the final diff-check must report the post-hook file")
        result = self.check_p13(self.key)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_p13_passed_value_is_refused_with_the_key(self):
        self.state_values["final_diff_check_baseline_match"] = "passed"
        self.write_evidence()
        result = self.check_p13(self.key)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("prepared-state media-cleanup provenance is inconsistent", result.stderr)

    def test_pinned_final_value_is_refused_without_the_key(self):
        result = self.check_p13("")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("prepared-state media-cleanup provenance is inconsistent", result.stderr)

    def test_p13_final_record_must_be_the_pinned_one(self):
        self.final.write_text(self.final.read_text() + "tampered\n")
        result = self.check_p13(self.key)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("the recorded final Wine diff-check is absent or differs from the pin", result.stderr)

    def test_p13_current_output_must_equal_the_record(self):
        (self.wine / "other.c").write_text("fixture post-hook file changed  \n")
        result = self.check_p13(self.key)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("current Wine diff-check output differs from the recorded final", result.stderr)


for _name in [n for n in vars(_MP.SelectedSeriesTests) if n.startswith("test_")]:
    setattr(P13MediaProvenance, _name, None)   # the parent's cases run in test_media_provenance.py itself


def exports_block():
    """The packaged-libavformat exports check of verify-pinned-ge-artifact.sh, verbatim: its name reader and its loop body."""
    text = (ROOT / 'scripts/verify-pinned-ge-artifact.sh').read_text()
    i = text.find('exports_companion_option_names() {\n')
    reader = text[i:text.index('\n}\n', i) + 3] if i >= 0 else ''
    j = text.index('  if [[ -n "${PIN_FFMPEG_EXPORTS_PATCH_SHA256:-}" ]]; then\n')
    return reader + 'for arch in i386-linux-gnu x86_64-linux-gnu; do\n' + text[j:text.index('\n  fi\ndone\n', j)] + '\n  fi\ndone\necho EXPORTS-OK\n'


class ExportsOptionSet(unittest.TestCase):   # commit 3, :794: the full set the companion defines, not a minimum count
    COMPANION = 'patches/proposed/ffmpeg-export-http-resource-size-and-hls-playlist-end.patch'
    THREE = ('all_playlists_finished', 'close_delimited_eof', 'resource_size')
    ENTRY = '+    { "close_delimited_eof", "help, with a comma", OFFSET(close_delimited_eof), AV_OPT_TYPE_BOOL, { .i64 = 0 }, 0, 1, D },\n'
    REWRITTEN = ('+\t{ "close_delimited_eof", "help", OFFSET(close_delimited_eof), AV_OPT_TYPE_BOOL },\n',
                 '+    { "close_delimited_eof" , "help", OFFSET(close_delimited_eof), AV_OPT_TYPE_BOOL },\n',
                 '+    {\n+        "close_delimited_eof", "help",\n+        OFFSET(close_delimited_eof), AV_OPT_TYPE_BOOL },\n',
                 '+    { "close_delimited_eof", "help", OFFSET(close_delimited_eof), OPT_BOOL },\n',
                 '+    OTHER, { "close_delimited_eof", "help", OFFSET(close_delimited_eof), AV_OPT_TYPE_BOOL },\n')

    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix='rtsp-exports-set-')
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)

    def companion(self, *entries):
        return ('diff --git a/libavformat/http.c b/libavformat/http.c\n--- a/libavformat/http.c\n+++ b/libavformat/http.c\n'
                '@@ -1,3 +1,5 @@ static const AVOption options[] = {\n'
                '     { "seekable", "control seekability", OFFSET(seekable), AV_OPT_TYPE_BOOL, { .i64 = -1 }, -1, 1, D },\n'
                '+    {"all_playlists_finished", "help", OFFSET(all_playlists_finished), AV_OPT_TYPE_BOOL },\n'
                '+    { "resource_size", "help", OFFSET(resource_size), AV_OPT_TYPE_INT64 },\n' + ''.join(entries) +
                '     { NULL }\n')

    def verify(self, text, names, other=None, pinned=None):
        import hashlib
        f = self.root / self.COMPANION
        f.parent.mkdir(parents=True, exist_ok=True)
        f.write_text(text)
        for arch, have in (('i386-linux-gnu', names), ('x86_64-linux-gnu', names if other is None else other)):
            d = self.root / 'tool/files/lib' / arch
            d.mkdir(parents=True, exist_ok=True)
            (d / 'libavformat.so.62.12.100').write_bytes(b'\x7fELF\0' + b''.join(n.encode() + b'\0' for n in have) + b'seekable\0')
        sha = pinned or hashlib.sha256(f.read_bytes()).hexdigest()
        return run('bash', '-euo', 'pipefail', '-c', 'source "$1"; PINNED_GE_ROOT="$2"; TOOL_DIR="$2/tool"; '
                   'PIN_FFMPEG_EXPORTS_PATCH_SHA256="$3"\n' + exports_block(), 'x', str(COMMON), str(self.root), sha)

    def passes(self, *args, **kwargs):
        proc = self.verify(*args, **kwargs)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn('EXPORTS-OK', proc.stdout)

    def refused(self, fragment, *args, **kwargs):
        proc = self.verify(*args, **kwargs)
        self.assertNotEqual(proc.returncode, 0, 'accepted; expected: ' + fragment)
        self.assertNotIn('EXPORTS-OK', proc.stdout)
        self.assertIn(fragment, proc.stderr)

    def test_three_names_pass(self):
        self.passes(self.companion(self.ENTRY), self.THREE)

    def test_two_names_fail_with_the_missing_one_on_either_arch(self):
        for gone in self.THREE:
            two = [n for n in self.THREE if n != gone]
            self.refused("option %s (i386-linux-gnu)" % gone, self.companion(self.ENTRY), two, self.THREE)
            self.refused("option %s (x86_64-linux-gnu)" % gone, self.companion(self.ENTRY), self.THREE, two)

    def test_a_rewritten_entry_stays_in_the_set(self):
        two = ('all_playlists_finished', 'resource_size')
        for entry in self.REWRITTEN:
            with self.subTest(entry=entry):
                self.passes(self.companion(entry), self.THREE)
                self.refused('option close_delimited_eof (i386-linux-gnu)', self.companion(entry), two)

    def test_an_entry_without_a_readable_name_is_refused_by_its_field(self):
        for entry in ('+    { CDE_NAME, "help", OFFSET(close_delimited_eof), AV_OPT_TYPE_BOOL },\n',
                      '+    { "close_" "delimited_eof", "help", OFFSET(close_delimited_eof), AV_OPT_TYPE_BOOL },\n'):
            self.refused('name cannot be read: field close_delimited_eof', self.companion(entry), self.THREE)

    def test_a_fourth_name_is_required_too(self):
        fourth = '+    { "brand_new_option", "help", OFFSET(brand_new_option), AV_OPT_TYPE_INT },\n'
        self.refused('option brand_new_option (i386-linux-gnu)', self.companion(self.ENTRY, fourth), self.THREE)
        self.passes(self.companion(self.ENTRY, fourth), self.THREE + ('brand_new_option',))

    def test_an_unpinned_companion_or_one_without_options_is_refused(self):
        self.refused('differs from the selected pin', self.companion(self.ENTRY), self.THREE, pinned='0' * 64)
        self.refused('adds no option', 'diff --git a/x b/x\n@@ -1 +1,2 @@\n a\n+b\n', self.THREE)

    def test_the_pinned_companion_has_every_option_the_series_reads(self):
        """A companion that DROPS an option defines a smaller set, which no companion-derived check can see: compare it with the
        names the Wine series queries (av_opt_get*/av_opt_find), whatever they are."""
        series = ROOT / 'patches/series-ge-proton11-14-se4-p13'
        if not series.is_file():
            raise unittest.SkipTest('no SE4-P13 series in this tree')
        reads = set()
        for line in series.read_text().splitlines():
            if line.startswith('ge-proton11-14-se4-p13/'):
                added = '\n'.join(l[1:] for l in (ROOT / 'patches' / line).read_text().splitlines() if l.startswith('+'))
                reads |= set(re.findall(r'\bav_opt_(?:get\w*|find2?)\s*\([^,"]+,\s*"(\w+)"', added))
        text = (ROOT / self.COMPANION).read_text()
        added = ''.join(l[1:] + '\n' for l in text.splitlines() if l.startswith('+'))
        defined = set(re.findall(r'\{\s*"(\w+)"\s*,', added))
        self.assertTrue(reads, 'no av_opt_get/av_opt_find in the series: the pattern no longer matches')
        self.assertEqual(reads - defined, set(), 'options the Wine series reads that the companion does not define')
        self.passes(text, sorted(defined))


if __name__ == '__main__':
    unittest.main()
