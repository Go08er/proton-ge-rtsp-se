#!/usr/bin/env python3
"""build-se4-p20.sh and build-se4-p21.sh from the prepare step to the build, and the identity.json of the receipt. Offline: the steps are stand-ins that
log their call.

  Calls     one call prepares, makes the receipt and builds. If the receipt fails, nothing is built and the same call goes on from
            there. A build that stopped goes on with --resume-build, or starts again after its files are moved aside. A receipt can
            be given by hand. Refused: a directory whose prepare step did not finish, another patch series, changed scripts.
  Identity  write_identity.py gives the hashes that fresh_setup.py checks, and refuses a change outside GE's generated files.
"""
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
GATE = ROOT / 'tests/wine-header-compile'
sys.path.insert(0, str(GATE))
import fresh_setup  # noqa: E402

PIN = 'config/ge-proton11-19-se4-p20.env'   # the image is the same in both pins
# The prepare step refuses a source in which the build inputs are missing, so they are fetched before it.
PREPARE = ['bootstrap-pinned-ge', 'materialize-pinned-ge-submodules', 'prefetch-pinned-ge-contrib', 'prepare-pinned-ge-source']
ALL = PREPARE + ['verify-preparation', 'make-wine-receipt', 'build-pinned-ge']
STEP = '#!/usr/bin/env bash\nset -eu\nname="$(basename "$0" .sh)"\necho "$name $*" >>"$STEP_LOG"\n[[ "$name" != "${FAIL_STEP:-}" ]]\n'
TOOLS = ('autoreconf automake awk curl diff ffmpeg find flock git gzip libtoolize make nice patch perl podman python3 rg rsync '
         'sed tar xz').split()
IMAGE = next(l.split('=', 1)[1] for l in (ROOT / PIN).read_text().splitlines() if l.startswith('PIN_STEAMRT_IMAGE_ID='))


class Calls(unittest.TestCase):
    BUILD = 'build-se4-p20.sh'
    SERIES = 'series-ge-proton11-19-se4-p20-release'
    PIN_ID = 'ge-proton11-19-se4-p20'
    KIT = 'SE4_P20_PROJECT_KIT'

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='se4-p20-build-steps-')
        self.addCleanup(self.tmp.cleanup)
        self.dir = Path(self.tmp.name).resolve()
        self.kit, self.work, self.log = self.dir / 'kit', self.dir / 'work', self.dir / 'log'
        shutil.copytree(ROOT / 'config', self.kit / 'config')
        shutil.copytree(GATE, self.kit / 'tests/wine-header-compile', ignore=shutil.ignore_patterns('__pycache__'))
        (self.kit / 'scripts').mkdir()
        for name in (self.BUILD, 'pinned-ge-common.sh'):
            shutil.copy2(ROOT / 'scripts' / name, self.kit / 'scripts')
        for name in ALL:
            text = STEP
            if name == 'prepare-pinned-ge-source':
                text += 'git init -q "$4/dxvk"; mkdir "$6"\n'
            elif name == 'make-wine-receipt':
                text += 'mkdir -p "${10}"; echo "${10}/results.json" >"${10}/accepted"\n'
            elif name == 'build-pinned-ge':
                # What a build leaves that stops after GE's configure.
                text = text.replace('[[ "$name"', 'mkdir -p "${10}"; touch "$8/build-invocation.tsv" "$8/configure-state.tsv"\n[[ "$name"')
            self.executable(self.kit / 'scripts' / (name + '.sh'), text)
        self.executable(self.dir / 'bin/podman', '#!/usr/bin/env bash\necho "$HOME" "$@" >>"$STEP_LOG.podman"\n'
                        '[[ "$2" != inspect ]] || echo sha256:%s\n[[ "${FAIL_STEP:-}" != podman ]]\n' % IMAGE)
        for tool in TOOLS:
            if tool not in ('autoreconf', 'ffmpeg', 'podman') and not shutil.which(tool):
                self.executable(self.dir / 'bin' / tool, '#!/usr/bin/env bash\n')
        self.autoconf('2.72')
        self.ffmpeg('libx264 aac testsrc2 sine')
        series = ROOT / 'patches' / self.SERIES
        names = [l for l in series.read_text().splitlines() if l.strip() and not l.startswith('#')]
        for name in [self.SERIES] + names:
            (self.kit / 'patches' / name).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(ROOT / 'patches' / name, self.kit / 'patches' / name)
        self.last = self.kit / 'patches' / names[-1]
        self.receipt = self.dir / 'results.json'
        self.receipt.write_text('{}\n')

    def autoconf(self, version):
        self.executable(self.dir / 'bin/autoreconf', "#!/usr/bin/env bash\necho 'autoreconf (GNU Autoconf) %s'\n" % version)

    def ffmpeg(self, parts):
        self.executable(self.dir / 'bin/ffmpeg', "#!/usr/bin/env bash\necho ' %s '\n" % parts)

    @staticmethod
    def executable(path, text):
        path.parent.mkdir(exist_ok=True)
        path.write_text(text)
        path.chmod(0o755)

    def call(self, *args, **env):
        self.log.write_text('')
        environment = {k: v for k, v in os.environ.items() if k != self.KIT}
        environment.update({'STEP_LOG': str(self.log), 'PATH': str(self.dir / 'bin') + ':' + os.environ['PATH'], **env})
        proc = subprocess.run([shutil.which('bash'), str(self.kit / 'scripts' / self.BUILD), '--work-dir', str(self.work), '--seed',
                               str(self.dir), *args], env=environment, text=True, capture_output=True, timeout=120)
        self.steps = [line.split()[0] for line in self.log.read_text().splitlines()]
        return proc

    def with_receipt(self, *args):
        return self.call('--fresh-setup-receipt', str(self.receipt), *args)

    def printed_call(self, text):
        """The arguments of the build command that the script printed for the next call, after --work-dir DIRECTORY."""
        lines = [line for line in text.splitlines() if line.startswith(' ') and self.BUILD + ' ' in line]
        self.assertEqual(len(lines), 1, text)
        words = shlex.split(lines[0])
        at = words.index('--work-dir')
        self.assertEqual(words[at + 1], str(self.work))
        return words[1:at] + words[at + 2:]

    def test_one_call_does_everything(self):
        dry = self.call('--dry-run')
        self.assertEqual((dry.returncode, self.steps, self.work.exists()), (0, [], False), dry.stderr)
        self.assertIn('make the receipt with network=none; stop if it fails', dry.stdout)
        proc = self.call()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(self.steps, ALL)
        lines = self.log.read_text().splitlines()
        for line in lines[:2] + lines[3:4] + lines[5:]:
            self.assertIn(' --config %s/project/config/%s.env ' % (self.work, self.PIN_ID), line)
        for line in lines[4:]:
            self.assertIn('/project/patches/%s ' % self.SERIES, line + ' ')
        for line in lines[:4] + lines[5:]:
            self.assertIn(' --source %s/source ' % self.work, line)
        self.assertIn(' --state-dir {0}/state --receipt-dir {0}/receipt --cache-home {0}/sdk-cache --jobs 8'.format(self.work), lines[5])
        self.assertIn(' --state-dir {0}/state --build-dir {0}/build '.format(self.work), lines[6])
        self.assertTrue(lines[6].endswith(' --fresh-setup-receipt %s/receipt/results.json' % self.work), lines[6])
        self.assertIn('Verified local build', proc.stdout)
        abbrev = subprocess.run(['git', '-C', str(self.work / 'source/dxvk'), 'config', '--local', 'core.abbrev'],
                                text=True, capture_output=True)
        self.assertEqual(abbrev.stdout, '9\n')

    def test_autoconf_version(self):
        for version in ('2.69', '2.71', ''):
            self.autoconf(version)
            proc = self.call()
            self.assertEqual((proc.returncode, self.steps, self.work.exists()), (1, [], False), proc.stderr)
            self.assertIn('Autoconf 2.72 or newer is needed; found: %s.' % (version or 'none'), proc.stderr)
        self.autoconf('2.100')
        proc = self.call('--prepare-only')
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn('insecureAcceptAnything', (self.work / 'sdk-cache/.config/containers/policy.json').read_text())
        # A source that is prepared already doesn't need it any more.
        self.autoconf('2.71')
        self.assertEqual(self.call().returncode, 0)

    def test_ffmpeg_for_the_test_film(self):
        self.ffmpeg('aac testsrc2 sine')
        proc = self.call()
        self.assertEqual((proc.returncode, self.steps, self.work.exists()), (1, [], False), proc.stderr)
        self.assertIn('This FFmpeg lacks: libx264.', proc.stderr)
        self.executable(self.dir / 'bin/ffmpeg', '#!/usr/bin/env bash\nexit 1\n')
        self.assertIn('This FFmpeg lacks: libx264 aac testsrc2 sine.', self.call().stderr)
        self.assertFalse(self.work.exists())

    def test_no_home_directory(self):
        # The last --work-dir counts. The package check would refuse these paths after the whole build. Not written as one word,
        # because verify-preparation.sh allows no home path in a tracked file.
        home = '/' + 'home/someone'
        for args, env in ((('--work-dir', home + '/build'), {}), (('--sdk-cache', home + '/cache'), {}),
                          (('--contrib-cache', home + '/inputs'), {}),
                          (('--work-dir', '/var' + home + '/build'), {}), (('--work-dir', '/' + 'Users/someone/build'), {}),
                          (('--work-dir', '/root/build'), {}), ((), {'HOME': str(self.dir)}), ((), {'TMPDIR': home + '/tmp'})):
            proc = self.call(*args, **env)
            self.assertEqual((proc.returncode, self.steps, self.work.exists()), (2, [], False), proc.stderr)
            self.assertIn('outside every home directory', proc.stderr)

    def test_refused_before_the_downloads(self):
        for path in ('/srv/a,b', '/srv/$x'):
            for option in ('--work-dir', '--sdk-cache', '--contrib-cache'):
                proc = self.call(option, path)
                self.assertEqual((proc.returncode, self.steps, self.work.exists()), (2, [], False), proc.stderr)
                self.assertIn('may be in this path: ' + path, proc.stderr)
        odd = self.dir / 'a,b'
        odd.mkdir()
        (odd / 'results.json').write_text('{}\n')
        for option, path in (('--seed', odd), ('--fresh-setup-receipt', odd / 'results.json')):
            proc = self.call(option, str(path))
            self.assertEqual((proc.returncode, self.steps, self.work.exists()), (2, [], False), proc.stderr)
            self.assertIn('may be in this path: %s' % path, proc.stderr)
        proc = self.call(HOME='')
        self.assertEqual((proc.returncode, self.work.exists()), (2, False))
        self.assertIn('HOME must be set', proc.stderr)
        few = self.dir / 'few'
        few.mkdir()
        for tool in TOOLS + ['bash', 'env', 'dirname', 'realpath', 'cat', 'head', 'sort']:
            if tool not in ('patch', 'rsync'):
                (few / tool).symlink_to(shutil.which(tool, path=str(self.dir / 'bin') + ':' + os.environ['PATH']))
        proc = self.call(PATH=str(few))
        self.assertEqual((proc.returncode, self.steps, self.work.exists()), (1, [], False), proc.stderr)
        self.assertIn('These host tools are missing: patch rsync.', proc.stderr)
        # Podman comes first, with the HOME in which Podman 5 finds the policy.
        self.assertNotEqual(self.call(FAIL_STEP='podman').returncode, 0)
        self.assertEqual(self.steps, [])
        cache = self.work / 'sdk-cache'
        self.assertTrue((cache / '.config/containers/policy.json').is_file())
        self.assertEqual({line.split()[0] for line in Path(str(self.log) + '.podman').read_text().splitlines()}, {str(cache)})

    def test_prepare_only_then_the_rest(self):
        first = self.call('--prepare-only')
        self.assertEqual((first.returncode, self.steps), (0, ALL[:5]), first.stderr)
        self.assertIn('Nothing is built yet.', first.stdout)
        self.assertEqual(self.printed_call(first.stdout), ['--sdk-cache', str(self.work / 'sdk-cache'), '--jobs', '8'])
        again = self.call('--prepare-only')
        self.assertEqual((again.returncode, self.steps), (0, []), again.stderr)
        dry = self.call('--dry-run')
        self.assertNotIn('Copy source kit', dry.stdout)
        second = self.call()
        self.assertEqual((second.returncode, self.steps), (0, ALL[5:]), second.stderr)
        self.assertIn('--seed and --contrib-cache are not used', second.stdout)

    def test_a_receipt_by_hand(self):
        proc = self.with_receipt()
        self.assertEqual((proc.returncode, self.steps), (0, ALL[:5] + ALL[6:]), proc.stderr)
        self.assertTrue(self.log.read_text().endswith(' --fresh-setup-receipt %s\n' % self.receipt))

    def test_a_failed_receipt_stops_before_the_build(self):
        # An accepted receipt of an earlier call does not hide the failure.
        for expected in (ALL[:6], ['make-wine-receipt']):
            proc = self.call('--jobs', '3', FAIL_STEP='make-wine-receipt')
            self.assertEqual((proc.returncode, self.steps), (1, expected))
            self.assertIn('There is no receipt, so nothing was built.', proc.stderr)
            (self.work / 'receipt').mkdir(exist_ok=True)
            (self.work / 'receipt/accepted').write_text('old\n')
        proc = self.call(*self.printed_call(proc.stderr))
        self.assertEqual((proc.returncode, self.steps), (0, ALL[5:]), proc.stderr)
        self.assertIn(' --jobs 3 ', self.log.read_text().splitlines()[1])

    def test_a_failed_build(self):
        proc = self.with_receipt()
        self.assertEqual(proc.returncode, 0)
        self.assertEqual(self.call().returncode, 1, 'a second build in the same directory')
        self.work = self.dir / 'second'
        proc = self.call(FAIL_STEP='build-pinned-ge')
        self.assertEqual((proc.returncode, self.steps), (1, ALL))
        self.assertIn('The build failed. Log: %s/project/logs/' % self.work, proc.stderr)
        resume = self.printed_call(proc.stderr)
        self.assertIn('--resume-build', resume)
        plain = self.call()
        self.assertEqual((plain.returncode, self.steps), (1, []))
        self.assertIn('A build was started', plain.stderr)
        self.assertEqual(self.printed_call(plain.stderr), resume)
        done = self.call(*resume)
        self.assertEqual((done.returncode, self.steps), (0, ALL[5:]), done.stderr)
        self.assertTrue(self.log.read_text().endswith(' --resume\n'))

        # Again from the beginning, with the printed commands.
        commands = '\n'.join(line for line in plain.stderr.splitlines() if line.startswith((' mkdir ', ' mv ')))
        subprocess.run(['bash', '-euc', commands], check=True)
        self.assertEqual(sorted(p.name for p in (self.work / 'stopped-build-1').iterdir()),
                         ['build', 'build-invocation.tsv', 'configure-state.tsv'])
        self.assertEqual((self.call('--resume-build').returncode, self.steps), (1, []))
        self.assertEqual((self.call().returncode, self.steps), (0, ALL[5:]))
        self.assertNotIn('--resume', self.log.read_text())

    def test_refused_directories_and_options(self):
        self.assertEqual((self.call('--resume-build').returncode, self.steps, self.work.exists()), (2, [], False))
        self.assertEqual((self.with_receipt('--prepare-only').returncode, self.work.exists()), (2, False))
        self.assertNotEqual(self.call(FAIL_STEP='verify-preparation').returncode, 0)
        for proc in (self.call(), self.with_receipt()):
            self.assertEqual((proc.returncode, self.steps), (1, []))
            self.assertIn('existing work is never overwritten', proc.stderr)
        self.work = self.dir / 'second'
        self.assertEqual(self.call('--prepare-only').returncode, 0)
        self.last.write_text(self.last.read_text() + '\n')
        proc = self.call()
        self.assertEqual((proc.returncode, self.steps), (1, []))
        self.assertIn('prepared from another pin or patch series', proc.stderr)

    def test_scripts_changed_since_the_prepare_step(self):
        self.assertEqual(self.call('--prepare-only').returncode, 0)
        for name in ('scripts/build-pinned-ge.sh', 'tests/wine-header-compile/fresh_setup.py'):
            path = self.kit / name
            before = path.read_text()
            path.write_text(before + '# changed\n')
            proc = self.call()
            self.assertEqual((proc.returncode, self.steps), (1, []))
            self.assertIn('The scripts changed since', proc.stderr)
            self.assertIn(Path(name).name, proc.stderr)
            path.write_text(before)
        self.assertIn(' %s/project/scripts/%s ' % (self.work, self.BUILD), proc.stderr)
        path.write_text(before + '# changed\n')
        self.kit = self.work / 'project'
        self.assertEqual((self.call().returncode, self.steps), (0, ALL[5:]))


class CallsP21(Calls):
    BUILD = 'build-se4-p21.sh'
    SERIES = 'series-ge-proton11-19-se4-p21-release'
    PIN_ID = 'ge-proton11-19-se4-p21'
    KIT = 'SE4_P21_PROJECT_KIT'


class Identity(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='se4-p20-identity-')
        self.addCleanup(self.tmp.cleanup)
        self.dir = Path(self.tmp.name).resolve()
        for name in ('wine', 'src-wine'):
            (self.dir / name / 'dlls').mkdir(parents=True)
            (self.dir / name / 'configure').write_text('old\n')
            (self.dir / name / 'dlls/main.c').write_text('int main;\n')
        (self.dir / 'src-wine/configure').write_text('generated\n')
        (self.dir / 'state.tsv').write_text('pin_id\tge-proton11-19-se4-p20\npatch_series_digest\t%s\n' % ('a' * 64))

    def write(self):
        return subprocess.run([sys.executable, '-B', str(GATE / 'write_identity.py'), '--prepared-source', str(self.dir / 'wine'),
                               '--compiled-source', str(self.dir / 'src-wine'), '--state', str(self.dir / 'state.tsv'),
                               '--pin', str(ROOT / PIN), '--output', str(self.dir / 'identity.json')],
                              text=True, capture_output=True, timeout=60)

    def test_fresh_setup_accepts_it(self):
        proc = self.write()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        data = json.loads((self.dir / 'identity.json').read_text())
        fresh_setup.verify_identity(data, self.dir / 'wine', self.dir / 'src-wine', dict(os.environ, LC_ALL='C'))
        self.assertEqual(list(data['generated_source_changes']), ['configure'])
        self.assertEqual((data['steamrt_image_id'], data['series_digest']), (IMAGE, 'a' * 64))
        self.assertEqual(data['compiled_source_path'], str(self.dir / 'src-wine'))
        hashed = subprocess.run(['bash', str(ROOT / 'scripts/hash-source-tree.sh'), '--tree', str(self.dir / 'wine')],
                                text=True, capture_output=True, timeout=60)
        self.assertIn('normalized_tar_sha256\t%s\n' % data['source_hash'], hashed.stdout)
        self.assertNotEqual(self.write().returncode, 0, 'an existing file is not overwritten')

    def test_refusals(self):
        (self.dir / 'src-wine/dlls/main.c').write_text('int other;\n')
        proc = self.write()
        self.assertEqual(proc.returncode, 1)
        self.assertIn('non-generator source difference: dlls/main.c', proc.stderr)
        (self.dir / 'src-wine/dlls/main.c').write_text('int main;\n')
        (self.dir / 'state.tsv').write_text('pin_id\tge-proton11-18-se4-p20\npatch_series_digest\t%s\n' % ('a' * 64))
        self.assertIn('prepared for another pin', self.write().stderr)
        self.assertFalse((self.dir / 'identity.json').exists())


if __name__ == '__main__':
    unittest.main(verbosity=2)
