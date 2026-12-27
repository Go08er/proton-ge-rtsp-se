#!/usr/bin/env python3
"""The receipt made by scripts/make-wine-receipt.sh, and build-pinned-ge.sh --wine-configure-only. Offline.

The real scripts run: compiled_copy.py, write_identity.py, fresh_setup.py and verify-wine-fresh-setup.py. Stand-ins replace GE's
build, Podman (it runs the command on the host, with the mounted paths put in), Wine's configure and make.

  Copy     the prepared tree with GE's 14 generated files. The leftovers of autoreconf are named and left out; any other
           difference ends the run.
  Receipt  made, accepted and used again. After a failed check only the check runs again, with a new identity.json; after a failed
           configure step both run. Directories of others and of another source are refused, and nothing is ever deleted.
  Build    the configure mode takes no receipt, leaves no build record and gives both Wine goals to one container. Without the mode
           the receipt is still required.
"""
import fcntl
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
GATE = ROOT / 'tests/wine-header-compile'
sys.dont_write_bytecode = True
sys.path.insert(0, str(GATE))
import fresh_setup  # noqa: E402

PIN = 'config/ge-proton11-19-se4-p20.env'
SERIES = 'patches/series-ge-proton11-19-se4-p20-release'
BUILD = (ROOT / 'scripts/build-pinned-ge.sh').read_text()
VALUES = dict(line.split('=', 1) for line in (ROOT / PIN).read_text().splitlines() if '=' in line and not line.startswith('#'))
IMAGE = VALUES['PIN_STEAMRT_IMAGE_ID']
NEW = fresh_setup.GENERATED_PATHS - {'configure', 'dlls/icuin/icuin.spec', 'dlls/icuuc/icuuc.spec', 'dlls/win32k.sys/win32k.sys.spec'}

# Stands in for Wine's generated configure: without the header's line in the inventory it fails as makedep does.
CONFIGURE = r'''#!/usr/bin/env python3
import pathlib, sys
source = pathlib.Path(sys.argv[0]).parent
for name in ('include', 'tools'):
    pathlib.Path(name).mkdir()
for name in ('include/config.h', 'config.status', 'config.log'):
    pathlib.Path(name).write_text('x\n')
if 'wine/mforigin.h' not in (source / 'include/Makefile.in').read_text():
    print('dlls/mfsrcsnk/media_source.c:28: error: wine/mforigin.h: No such file or directory')
    sys.exit('config.status: error: could not create Makefile')
pathlib.Path('tools/makedep').write_text('x\n')
pathlib.Path('Makefile').write_text(''.join(f'dlls/{m}/main.o: {source}/dlls/{m}/main.c\n' for m in
    ('mfreadwrite', 'winedmo', 'mfsrcsnk', 'mfmp4srcsnk', 'mfasfsrcsnk')))
'''
MAKE = r'''#!/usr/bin/env python3
import os, pathlib, sys
if os.environ.get('FAIL_COMPILE'):
    sys.exit('main.c:1: error: stand-in')
for name in sys.argv[1:]:
    if name.endswith('.o'):
        pathlib.Path(name).parent.mkdir(parents=True, exist_ok=True)
        pathlib.Path(name).write_text('object\n')
'''
PODMAN = r'''#!/usr/bin/env python3
import os, subprocess, sys
args = sys.argv[1:]
if args[:2] == ['image', 'inspect']:
    print('["/usr/bin/tini","--"]' if '{{json .Config.Entrypoint}}' in args else 'sha256:' + os.environ['IMAGE'])
    sys.exit(0)
with open(os.environ['STEP_LOG'], 'a') as log:
    log.write('podman ' + ' '.join(args) + '\n')
mounts = {}
for value in (args[i + 1] for i, word in enumerate(args) if word == '--mount'):
    fields = dict(part.split('=', 1) for part in value.split(',') if '=' in part)
    mounts[fields['dst']] = fields['src']
command = args[args.index(os.environ['IMAGE']) + 1:]
for i, word in enumerate(command):
    for inside, outside in mounts.items():
        if word == inside or word.startswith(inside + '/'):
            command[i] = outside + word[len(inside):]
            break
sys.exit(subprocess.run(command).returncode)
'''
# Stands in for build-pinned-ge.sh --wine-configure-only.
GE_BUILD = r'''#!/usr/bin/env python3
import os, pathlib, shutil, sys
sys.dont_write_bytecode = True
sys.path.insert(0, str(pathlib.Path(sys.argv[0]).resolve().parents[1] / 'tests/wine-header-compile'))
import fresh_setup
args = sys.argv[1:]
with open(os.environ['STEP_LOG'], 'a') as log:
    log.write('build ' + ' '.join(args) + '\n')
option = lambda name: pathlib.Path(args[args.index(name) + 1])
source, build = option('--source'), option('--build-dir')
build.mkdir()
if os.environ.get('FAIL_CONFIGURE'):
    sys.exit('ERROR: stand-in: configure failed')
shutil.copytree(source / 'wine', build / 'src-wine', ignore=shutil.ignore_patterns('*~', '.git'))
for name in fresh_setup.GENERATED_PATHS:
    (build / 'src-wine' / name).parent.mkdir(parents=True, exist_ok=True)
    (build / 'src-wine' / name).write_text('generated ' + name + '\n')
(build / 'src-wine/configure').write_text(os.environ['CONFIGURE'])
(build / 'src-wine/configure').chmod(0o755)
(build / 'src-wine/autom4te.cache/requests').write_text('other\n')
if os.environ.get('EXTRA_CHANGE'):
    (build / 'src-wine/dlls/winedmo/main.c').write_text('int other;\n')
(build / 'dst-ffmpeg-x86_64/lib').mkdir(parents=True)
flags = {'x86_64': '--host=x86_64-linux-gnu CC=x86_64-linux-gnu-gcc --enable-archs=x86_64 --enable-win64',
         'i386': '--host=i686-linux-gnu CC=i686-linux-gnu-gcc'}
for arch, text in flags.items():
    (build / ('obj-wine-' + arch)).mkdir()
    (build / ('obj-wine-' + arch) / 'config.log').write_text(f'  $ {build}/src-wine/configure -C {text}\n')
record = (option('--state-dir') / 'record').read_text()
(build / 'wine-configure.tsv').write_text('wine_configure_version\t1\n' + record)
'''


def executable(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)
    path.chmod(0o755)


def prepared_wine(wine):
    """A small prepared Wine tree, with the leftovers that autoreconf leaves in a real one."""
    for module in fresh_setup.MODULES:
        (wine / module).mkdir(parents=True)
        (wine / module / 'main.c').write_text('int main;\n')
    for name in {'include/wine', 'autom4te.cache', '.git'} | {str(Path(name).parent) for name in fresh_setup.GENERATED_PATHS}:
        (wine / name).mkdir(parents=True, exist_ok=True)
    for name in fresh_setup.GENERATED_PATHS - NEW | {'configure~', 'include/config.h.in', 'include/config.h.in~',
                                                     'autom4te.cache/requests', 'include/wine/mforigin.h', '.git/HEAD'}:
        (wine / name).write_text('prepared\n')
    (wine / 'include/Makefile.in').write_bytes(b'SOURCES = \\\n' + fresh_setup.REGISTRATION + b'\twine/x.h\n')
    (wine / 'configure').chmod(0o700)


class Copy(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='wine-receipt-copy-')
        self.addCleanup(self.tmp.cleanup)
        self.dir = Path(self.tmp.name).resolve()
        self.wine, self.built, self.out = self.dir / 'wine', self.dir / 'src-wine', self.dir / 'copy'
        prepared_wine(self.wine)
        shutil.copytree(self.wine, self.built, ignore=shutil.ignore_patterns('*~', '.git'))
        for name in fresh_setup.GENERATED_PATHS:
            (self.built / name).parent.mkdir(parents=True, exist_ok=True)
            (self.built / name).write_text('generated\n')
        (self.built / 'configure').chmod(0o755)
        (self.built / 'autom4te.cache/requests').write_text('other\n')
        (self.built / 'include/config.h.in').chmod(0o600)

    def run_copy(self):
        return subprocess.run([sys.executable, '-B', str(GATE / 'compiled_copy.py'), '--prepared-source', str(self.wine),
                               '--build-copy', str(self.built), '--output', str(self.out)],
                              text=True, capture_output=True, timeout=60)

    def test_prepared_source_with_the_generated_files(self):
        proc = self.run_copy()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(set(fresh_setup.source_bridge(self.wine, self.out)), fresh_setup.GENERATED_PATHS)
        for name in fresh_setup.GENERATED_PATHS:
            self.assertEqual((self.out / name).read_text(), 'generated\n')
        self.assertEqual((self.out / 'configure').stat().st_mode & 0o777, 0o700)
        self.assertEqual((self.out / 'autom4te.cache/requests').read_text(), 'prepared\n')
        self.assertFalse((self.out / '.git').exists())
        for name in ('autom4te.cache/', 'configure~', 'include/config.h.in', 'include/config.h.in~', 'configure'):
            self.assertIn(f"Not as in the build's copy: {name} (", proc.stdout)
        self.assertEqual(proc.stdout.count('Not as in'), 5)
        self.assertEqual(self.run_copy().returncode, 1, 'an existing directory is not written to')

    def test_any_other_difference_is_refused(self):
        cases = {'dlls/winedmo/main.c': lambda p: p.write_text('int other;\n'), 'dlls/winedmo/new.c': lambda p: p.write_text('x\n'),
                 'include/config.h.in': lambda p: p.write_text('other\n'), 'dlls/mfsrcsnk/main.c': lambda p: p.chmod(0o755),
                 'dlls/mfreadwrite/main.c': lambda p: p.unlink()}
        for name, change in cases.items():
            with self.subTest(name=name):
                path = self.built / name
                kept = (path.read_text(), path.stat().st_mode) if path.exists() else None
                change(path)
                proc = self.run_copy()
                self.assertEqual((proc.returncode, self.out.exists()), (1, False))
                self.assertIn('differs from the prepared source in: ' + name, proc.stderr)
                path.unlink(missing_ok=True)
                if kept:
                    path.write_text(kept[0])
                    path.chmod(kept[1])
        (self.built / 'dlls/vulkan-1/vulkan-1.spec').unlink()
        self.assertIn('lacks a generated file: dlls/vulkan-1/vulkan-1.spec', self.run_copy().stderr)


class Receipt(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='wine-receipt-')
        self.addCleanup(self.tmp.cleanup)
        self.dir = Path(self.tmp.name).resolve()
        self.kit, self.source, self.state = self.dir / 'kit', self.dir / 'source', self.dir / 'state'
        self.receipts, self.log = self.dir / 'receipt', self.dir / 'log'
        shutil.copytree(ROOT / 'config', self.kit / 'config')
        shutil.copytree(GATE, self.kit / 'tests/wine-header-compile', ignore=shutil.ignore_patterns('__pycache__'))
        (self.kit / 'scripts').mkdir()
        for name in ('make-wine-receipt.sh', 'pinned-ge-common.sh', 'verify-wine-fresh-setup.py', 'hash-source-tree.sh'):
            shutil.copy2(ROOT / 'scripts' / name, self.kit / 'scripts')
        # The receipt script calls it with bash.
        executable(self.kit / 'scripts/ge-build.py', GE_BUILD)
        executable(self.kit / 'scripts/build-pinned-ge.sh', 'exec python3 "$(dirname "$0")/ge-build.py" "$@"\n')
        executable(self.dir / 'bin/podman', PODMAN)
        executable(self.dir / 'bin/make', MAKE)
        text = (ROOT / SERIES).read_text()
        for name in [SERIES] + ['patches/' + l for l in text.splitlines() if l.strip() and not l.startswith('#')]:
            (self.kit / name).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(ROOT / name, self.kit / name)
        prepared_wine(self.source / 'wine')
        self.state.mkdir()
        self.digest = subprocess.run(['bash', '-c', 'source "$1/scripts/pinned-ge-common.sh"; pinned_ge_series_digest "$1/patches" '
                                      '"$1/$2"', '_', str(self.kit), SERIES], text=True, capture_output=True, check=True).stdout.strip()
        self.write_state('b' * 64)

    def write_state(self, wine_state):
        record = 'pin_id\t%s\npatch_series_digest\t%s\nwine_repo_state_sha256\t%s\n' % (VALUES['PIN_ID'], self.digest, wine_state)
        (self.state / 'prepared-source.tsv').write_text(record)
        (self.state / 'record').write_text(record + 'source_path\t%s\n' % self.source)

    def call(self, **env):
        self.log.write_text('')
        environment = dict(os.environ, IMAGE=IMAGE, CONFIGURE=CONFIGURE, STEP_LOG=str(self.log), HOME=str(self.dir / 'home'),
                           PINNED_GE_BUILD_LOCK=str(self.dir / 'lock'), PATH=str(self.dir / 'bin') + ':' + os.environ['PATH'])
        environment.update(env)
        proc = subprocess.run(['bash', str(self.kit / 'scripts/make-wine-receipt.sh'), '--config', str(self.kit / PIN), '--series',
                               str(self.kit / SERIES), '--source', str(self.source), '--state-dir', str(self.state), '--receipt-dir',
                               str(self.receipts), '--cache-home', str(self.dir / 'cache'), '--jobs', '1'],
                              env=environment, text=True, capture_output=True, timeout=120)
        self.steps = [line.split()[0] for line in self.log.read_text().splitlines()]
        return proc

    def names(self):
        return sorted(p.name for p in self.receipts.iterdir())

    def test_made_accepted_and_used_again(self):
        proc = self.call()
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertEqual(self.steps, ['build', 'podman'])
        receipt = self.receipts / 'check-1/out/run/results.json'
        self.assertEqual(proc.stdout.splitlines()[-1], str(receipt))
        self.assertEqual((self.receipts / 'accepted').read_text(), f'{receipt}\n')
        self.assertIn("Not as in the build's copy: autom4te.cache/", proc.stdout)
        data = json.loads(receipt.read_text())
        self.assertEqual((data['status'], data['pin_id'], data['compiled_source_path']),
                         ('PASS', VALUES['PIN_ID'], str(self.receipts / 'check-1/scratch/src-wine')))
        build, run = self.log.read_text().splitlines()
        self.assertIn('--wine-configure-only ', build)
        self.assertNotIn('--fresh-setup-receipt', build)
        self.assertIn('--pull=never --network=none --entrypoint=["/usr/bin/taskset","-c",', run)
        # The copy is mounted where GE's build directory was, so that the paths inside the libraries' .pc files are right.
        self.assertIn('src=%s,dst=%s ' % (self.receipts / 'check-1/scratch', self.receipts / 'configure-1'), run)

        again = self.call()
        self.assertEqual((again.returncode, self.steps), (0, []), again.stderr)
        self.assertEqual(again.stdout.splitlines()[-1], str(receipt))

    def test_after_a_failed_check_only_the_check_runs_again(self):
        proc = self.call(FAIL_COMPILE='1')
        self.assertEqual((proc.returncode, self.steps), (1, ['build', 'podman']))
        self.assertIn('The check did not pass, so there is no receipt.', proc.stderr)
        self.assertIn('compile-x86_64: consumer compilation failed', proc.stderr)
        self.assertEqual(self.names(), ['check-1', 'configure-1', 'receipt-source.tsv'])
        proc = self.call()
        self.assertEqual((proc.returncode, self.steps), (0, ['podman']), proc.stderr)
        self.assertEqual(self.names(), ['accepted', 'check-1', 'check-2', 'configure-1', 'receipt-source.tsv'])
        for n in (1, 2):
            identity = json.loads((self.receipts / f'check-{n}/identity.json').read_text())
            self.assertEqual(identity['compiled_source_path'], str(self.receipts / f'check-{n}/scratch/src-wine'))

    def test_a_failed_configure_step(self):
        proc = self.call(FAIL_CONFIGURE='1')
        self.assertEqual((proc.returncode, self.steps), (1, ['build']))
        self.assertIn('The Wine configure steps failed.', proc.stderr)
        self.assertIn('build-wine-configure.log', proc.stderr)
        proc = self.call()
        self.assertEqual((proc.returncode, self.steps), (0, ['build', 'podman']), proc.stderr)
        self.assertEqual(self.names(), ['accepted', 'check-1', 'configure-1', 'configure-2', 'receipt-source.tsv'])

    def test_a_deleted_configure_step_hides_no_later_one(self):
        self.assertEqual(self.call(FAIL_CONFIGURE='1').returncode, 1)
        self.assertEqual(self.call(FAIL_COMPILE='1').returncode, 1)
        shutil.rmtree(self.receipts / 'configure-1')
        proc = self.call()
        self.assertEqual((proc.returncode, self.steps), (0, ['podman']), proc.stderr)
        self.assertEqual(self.names(), ['accepted', 'check-1', 'check-2', 'configure-2', 'receipt-source.tsv'])

    def test_a_held_build_lock_stops_the_check(self):
        with (self.dir / 'lock').open('w') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            proc = self.call()
        self.assertEqual((proc.returncode, self.steps), (1, ['build']))
        self.assertIn('another cooperating Proton build holds', proc.stdout)

    def test_a_build_of_another_wine_source_gives_no_receipt(self):
        proc = self.call(EXTRA_CHANGE='1')
        self.assertEqual((proc.returncode, self.steps), (1, ['build']))
        self.assertIn('differs from the prepared source in: dlls/winedmo/main.c', proc.stderr)
        self.assertFalse((self.receipts / 'accepted').exists())

    def test_directories_that_are_not_ours(self):
        self.receipts.mkdir()
        (self.receipts / 'mine').write_text('x')
        proc = self.call()
        self.assertEqual((proc.returncode, self.steps, self.names()), (1, [], ['mine']))
        self.assertIn('this script did not make it', proc.stderr)
        (self.receipts / 'mine').unlink()
        self.receipts.rmdir()
        self.assertEqual(self.call().returncode, 0)
        self.write_state('c' * 64)
        proc = self.call()
        self.assertEqual((proc.returncode, self.steps), (1, []))
        self.assertIn('belongs to another prepared source', proc.stderr)

    def test_a_receipt_of_another_source_is_not_used(self):
        self.assertEqual(self.call().returncode, 0)
        (self.source / 'wine/dlls/winedmo/main.c').write_text('int changed;\n')
        proc = self.call()
        self.assertEqual((proc.returncode, self.steps), (1, []))
        self.assertIn('stale or mismatched source_hash', proc.stderr)
        self.assertIn('differs from the prepared source in: dlls/winedmo/main.c', proc.stderr)


class ConfigureMode(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='wine-configure-mode-')
        self.addCleanup(self.tmp.cleanup)
        self.dir = Path(self.tmp.name).resolve()

    def shell(self, text, **env):
        return subprocess.run(['bash', '-c', 'set -euo pipefail\nsource "$1/scripts/pinned-ge-common.sh"\nROOT_DIR="$1"\n' + text, '_',
                               str(ROOT)], env=dict(os.environ, **env), cwd=self.dir, text=True, capture_output=True, timeout=60)

    def test_the_receipt_gate(self):
        gate = BUILD[BUILD.index('# Standing fresh-generation gate'):BUILD.index('if [[ "${PINNED_GE_LOW_IMPACT_REEXEC:-0}" != 1 ]]')]
        gate = 'SOURCE_DIR=/x PIN_ID=x PIN_STEAMRT_IMAGE_ID=x PATCH_SERIES="$ROOT_DIR/%s"\n%s\necho passed\n' % (SERIES, gate)
        (self.dir / 'there').mkdir()
        for mode, resume, receipt, build, message in (
                (0, 0, '', 'new', '--fresh-setup-receipt FILE is required'), (0, 1, '', 'new', '--fresh-setup-receipt FILE is required'),
                (0, 0, 'no-such-file', 'new', 'missing regular receipt'), (1, 0, '', 'new', None),
                (1, 0, 'any', 'new', 'takes neither'), (1, 1, '', 'new', 'takes neither'), (1, 0, '', 'there', 'already exists')):
            with self.subTest(mode=mode, resume=resume, receipt=receipt, build=build):
                proc = self.shell('WINE_CONFIGURE_ONLY=%d RESUME=%d FRESH_SETUP_RECEIPT="%s" BUILD_DIR="$PWD/%s"\n'
                                  % (mode, resume, receipt, build) + gate)
                self.assertEqual((proc.returncode == 0, proc.stdout == 'passed\n'), (message is None,) * 2, proc.stderr)
                if message:
                    self.assertIn(message, proc.stderr)

    def run_build(self, mode, complete=True):
        """run_build and what follows it, with every step that needs GE's source replaced."""
        body = BUILD[BUILD.index('run_build() {'):BUILD.index('\nnormalize_proton_version_metadata() {')]
        end = BUILD[BUILD.index('if [[ "$STREAM_LOG" == 1 ]]; then\n'):BUILD.index('\nnormalize_proton_version_metadata\n')]
        executable(self.dir / 'source/configure.sh', 'echo "configure.sh $*" >>"$STEP_LOG"\n')
        executable(self.dir / 'bin/podman', '#!/usr/bin/env bash\necho null\n')
        executable(self.dir / 'bin/make', '#!/usr/bin/env bash\necho "make $*" >>"$STEP_LOG"\n[[ "${*: -1}" == pinned-wine-configure ]] '
                   '|| exit 0\nfor a in x86_64 %s; do mkdir obj-wine-$a; touch .wine-$a-configure obj-wine-$a/config.log; done\n'
                   % ('i386' if complete else ''))
        (self.dir / 'state.tsv').write_text('patch_series_digest\tseries\nwine_repo_state_sha256\twine\n')
        (self.dir / 'build').mkdir()
        proc = self.shell('''
PINNED_GE_CONFIG="$ROOT_DIR/%s"; pinned_ge_load_config
SOURCE_DIR="$PWD/source" BUILD_DIR="$PWD/build" STATE_DIR="$PWD" STATE_FILE="$PWD/state.tsv" CACHE_HOME="$PWD" INVOCATION_FILE=x
JOBS=1 MAKE_JOBS=1 NINJA_JOBS=1 RESUME=0 WINE_CONFIGURE_ONLY=%d STREAM_LOG=1 LOG_FILE="$PWD/log.txt" PIPER_PHONEMIZE_SOURCE_EXCLUDES_NAME=a
PIPER_SOURCE_EXCLUDES_NAME=b HOST_BASH="$(command -v bash)" PODMAN_BIN="$(command -v podman)"
TOOL_DIR="$BUILD_DIR/$PIN_BUILD_NAME" ARCHIVE="$BUILD_DIR/$PIN_BUILD_NAME.tar.gz" REDIST_WORK_DIR="$BUILD_DIR/redist"
for f in seed_protonfixes_build_contrib seed_nvml_build_contrib stage_piper_phonemize_package_inputs stage_piper_package_cmakelists \\
    require_local_piper_top_level_downloads pinned_ge_write_configure_state pinned_ge_validate_configured_build_makefile \\
    piper_phonemize_package_layout piper_build_contrib_is_declared; do
  eval "$f() { echo $f >>\\"\\$STEP_LOG\\"; }"
done
%s
%s
echo 'packaging starts'
''' % (PIN, mode, body, end), STEP_LOG=str(self.dir / 'steps'), PATH=str(self.dir / 'bin') + ':' + os.environ['PATH'])
        return proc, (self.dir / 'steps').read_text().splitlines()

    def test_it_stops_before_the_package(self):
        proc, steps = self.run_build(1)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertNotIn('packaging starts', proc.stdout)
        self.assertNotIn('pinned_ge_write_configure_state', steps)
        self.assertIn('pinned_ge_validate_configured_build_makefile', steps)
        makes = [line.split()[-1] for line in steps if line.startswith('make ')]
        self.assertEqual(makes, ['pinned-piper-x86_64-configure', 'pinned-wine-configure'])
        self.assertTrue(all('DOCKER_OPTS=--pull=never --network=none ' in line for line in steps if line.startswith('make ')))
        self.assertEqual((self.dir / 'build/wine-configure.tsv').read_text(),
                         'wine_configure_version\t1\npin_id\t%s\npatch_series_digest\tseries\nwine_repo_state_sha256\twine\n'
                         'source_path\t%s\n' % (VALUES['PIN_ID'], self.dir / 'source'))
        rules = (self.dir / 'build/.host-shell.mk').read_text().split('pinned-wine-configure:\n')
        self.assertEqual(rules[1].count('$(DOCKER_BASE)'), 1)
        self.assertTrue(rules[1].endswith(' CONTAINER=1 wine-x86_64-configure wine-i386-configure\n'))

    def test_the_real_build_is_as_before(self):
        proc, steps = self.run_build(0)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn('packaging starts', proc.stdout)
        self.assertIn('pinned_ge_write_configure_state', steps)
        self.assertEqual([line.split()[-1] for line in steps if line.startswith('make ')], ['pinned-piper-x86_64-configure', 'redist'])
        self.assertNotIn('pinned-wine-configure', (self.dir / 'build/.host-shell.mk').read_text())
        self.assertFalse((self.dir / 'build/wine-configure.tsv').exists())

    def test_an_incomplete_run_leaves_no_record(self):
        proc, _ = self.run_build(1, complete=False)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn('ended without .wine-i386-configure', proc.stderr)
        self.assertFalse((self.dir / 'build/wine-configure.tsv').exists())


if __name__ == '__main__':
    unittest.main(verbosity=2)
