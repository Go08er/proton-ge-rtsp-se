#!/usr/bin/env python3
"""The package check: small made-up packages, and the lines the build and the artifact check share with it."""
import contextlib
import hashlib
import importlib.util
import io
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
CHECK = ROOT / 'scripts/check-package-identity.py'
SERIES = ROOT / 'patches/series-ge-proton11-19-se4-p21-release'
PIN = ROOT / 'config/ge-proton11-19-se4-p21.env'
NAME = 'proton-ge-11-19-rtsp-se4-p21'
SPEC = importlib.util.spec_from_file_location('check_package_identity', CHECK)
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


def digest(text):
    return hashlib.sha256(text.encode()).hexdigest()


class MadeUpPackage(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.pin = self.write('config/x.env', PIN.read_text())
        self.write('patches/p/1.patch', 'patch\n')
        self.series = self.write('patches/series-ge-proton11-19-se4-p21-release', '# comment\np/1.patch\n')
        self.package = self.root / 'package'
        self.state = self.root / 'state'
        self.fields = {'patch_series_digest': MODULE.series_digest(self.series), 'root_repo_state_sha256': digest('root'),
                       'wine_repo_state_sha256': digest('wine'), 'ffmpeg_repo_state_sha256': digest('ffmpeg')}
        self.write('state/prepared-source.tsv', ''.join(f'{key}\t{value}\n' for key, value in self.fields.items()))
        self.write('package/version', f'1790000000 {NAME}\n')
        self.write('package/compatibilitytool.vdf', f'"{NAME}" // Internal name of this tool\n"display_name" "{NAME}"\n')
        self.write('package/files/lib/mf.dll', 'new mf')
        self.write('package/files/lib/two words.dll', 'spaces')
        (self.package / 'files/lib/link.so').symlink_to('mf.dll')
        (self.package / 'lib').symlink_to('files/lib')
        self.describe()
        self.record()

    def write(self, name, text):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
        return path

    def describe(self, **changes):
        """The description as the build writes it; a change names a label with _ for each other character."""
        pin = MODULE.read_pin(self.pin)
        lines = [(label, pin[key]) for label, key in MODULE.PIN_LINES]
        lines.append(('Pin file SHA-256', digest(self.pin.read_text())))
        lines += [(label, self.fields[key]) for label, key in MODULE.STATE_LINES]
        self.write('package/RTSP-GE-BUILD.txt', ''.join(
            f'{label}: {changes.get(re.sub("[^A-Za-z0-9]", "_", label), value)}\n' for label, value in lines))

    def record(self):
        result = self.run_check('--write-list', '--state', self.state)
        self.assertEqual(result.returncode, 0, result.stderr)

    def run_check(self, *arguments):
        """The script's main() in this process, which is much faster than a new interpreter for each case."""
        command = [str(CHECK), str(self.package), *map(str, arguments)]
        output, errors = io.StringIO(), io.StringIO()
        with mock.patch.object(sys, 'argv', command), contextlib.redirect_stdout(output), contextlib.redirect_stderr(errors):
            try:
                code = MODULE.main()
            except SystemExit as stop:
                code = stop.code
        return subprocess.CompletedProcess(command, code, output.getvalue(), errors.getvalue())

    def accepted(self, *arguments):
        result = self.run_check('--pin', self.pin, *arguments)
        self.assertEqual((result.returncode, result.stderr), (0, ''))

    def refused(self, reason, *arguments):
        """Refused with this one reason and no other."""
        result = self.run_check('--pin', self.pin, *arguments)
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn(reason, result.stderr)
        self.assertEqual(result.stderr.count('ERROR:'), 1, result.stderr)

    def test_good_package(self):
        self.accepted()
        self.accepted('--state', self.state)
        self.accepted('--series', self.series)
        self.assertEqual((self.package / 'RTSP-GE-FILES.tsv').read_text().splitlines()[-3:], [
            f'file\t{digest("spaces")}\tfiles/lib/two words.dll', 'link\tfiles/lib\tlib',
            f'file\t{digest((self.package / "version").read_text())}\tversion'])

    def test_wrong_version(self):
        for name in ('proton-ge-11-18-rtsp-se4-p21', 'proton-ge-11-19-rtsp-se4-p20.1', NAME + '-test'):
            with self.subTest(name=name):
                self.write('package/version', f'1790000000 {name}\n')
                self.record()
                self.refused('version says')

    def test_other_tool_name(self):
        self.write('package/compatibilitytool.vdf', '"display_name" "proton-ge-11-19-rtsp-se4-p20.1"\n')
        self.record()
        self.refused('compatibilitytool.vdf')

    def test_pin_whose_build_name_is_for_another_version(self):
        for old, new in ((f'PIN_BUILD_NAME={NAME}', 'PIN_BUILD_NAME=proton-ge-11-1-rtsp-se4-p21'),
                         (f'PIN_BUILD_NAME={NAME}', 'PIN_BUILD_NAME=proton-ge-11-19-rtsp-se4-p2')):
            with self.subTest(new=new):
                name = new.split('=')[1]
                self.pin.write_text(PIN.read_text().replace(old + '\n', new + '\n'))
                self.write('package/version', f'1790000000 {name}\n')
                self.write('package/compatibilitytool.vdf', f'"display_name" "{name}"\n')
                self.describe()
                self.record()
                self.refused('does not say')

    def test_description_of_another_build(self):
        other = digest('other')
        for label, reason in (('Pin', 'the pin says'), ('Build_name', 'the pin says'), ('GE_commit', 'the pin says'),
                              ('Pin_file_SHA_256', 'the pin says'), ('Wine_patch_series_SHA_256', 'the patch series says')):
            with self.subTest(label=label):
                self.describe(**{label: other})
                self.record()
                self.refused(reason)

    def test_description_of_another_source_tree(self):
        for label in ('Prepared_source_state_SHA_256', 'Wine_patched_source_state_SHA_256', 'FFmpeg_patched_source_state_SHA_256'):
            with self.subTest(label=label):
                self.describe(**{label: digest('other')})
                self.record()
                self.accepted()
                self.refused('the state directory says', '--state', self.state)
                self.describe(**{label: 'unknown'})
                self.record()
                self.refused('is not a sha256')

    def test_description_without_a_line_or_with_two(self):
        path = self.package / 'RTSP-GE-BUILD.txt'
        text = path.read_text()
        path.write_text(text.replace('GE commit: ', 'GE comm: '))
        self.record()
        self.refused('0 lines "GE commit"')
        path.write_text(text + 'GE commit: 0\n')
        self.record()
        self.refused('2 lines "GE commit"')

    def test_changed_pin_or_patch(self):
        self.pin.write_text(self.pin.read_text() + '# later\n')
        self.refused('Pin file SHA-256')
        self.pin.write_text(PIN.read_text())
        self.write('patches/p/1.patch', 'other patch\n')
        self.refused('the patch series says')

    def test_changed_file(self):
        self.write('package/files/lib/mf.dll', 'old mf')
        self.refused('changed file: files/lib/mf.dll')

    def test_extra_file(self):
        self.write('package/files/lib/old.dll', 'old')
        self.refused('extra file: files/lib/old.dll')

    def test_missing_file(self):
        (self.package / 'files/lib/two words.dll').unlink()
        self.refused('missing file: files/lib/two words.dll')

    def test_changed_links(self):
        link = self.package / 'files/lib/link.so'
        link.unlink()
        link.symlink_to('two words.dll')
        self.refused('changed file: files/lib/link.so')
        link.unlink()
        shutil.copy(self.package / 'files/lib/mf.dll', link)
        self.refused('changed file: files/lib/link.so')

    def test_special_file(self):
        os.mkfifo(self.package / 'pipe')
        self.refused('neither a file nor a link: pipe')

    def test_list_of_another_build(self):
        # The package agrees with its own list, but it isn't the one this state directory recorded.
        self.write('package/files/lib/mf.dll', 'old mf')
        (self.package / 'RTSP-GE-FILES.tsv').write_text(MODULE.list_text(MODULE.package_files(self.package)))
        self.accepted()
        self.refused('not the list this state directory holds', '--state', self.state)

    def test_list_that_is_missing_or_broken(self):
        path = self.package / 'RTSP-GE-FILES.tsv'
        text = path.read_text()
        for broken, reason in (('', 'is empty'), (text + text.splitlines()[0] + '\n', 'twice'), (text + 'file\tx\ty\n', 'not valid'),
                               (text + f'file\t{digest("")}\t../y\n', 'unsafe path')):
            path.write_text(broken)
            self.refused(reason)
        path.unlink()
        self.refused('missing or not a regular file: RTSP-GE-FILES.tsv')

    def test_forbidden_file(self):
        for line in (f'files/lib/mf.dll\t{digest("new mf")}', f'{digest("new mf")}  files/lib/mf.dll',
                     f'files/lib/two words.dll {digest("spaces")}', f'files/lib/link.so\t{digest("new mf")}'):
            with self.subTest(line=line):
                self.refused('forbidden file: files/lib/', '--forbid', self.write('forbid', f'# comment\n{line}\n'))
        # `lib` is a link to files/lib.
        self.refused('forbidden file: lib/mf.dll', '--forbid', self.write('forbid', f'lib/mf.dll\t{digest("new mf")}\n'))

    def test_files_that_are_not_forbidden(self):
        # The same path with another hash is this build's own file.
        self.accepted('--forbid', self.write('forbid', f'files/lib/mf.dll\t{digest("old mf")}\ngone.dll\t{digest("new mf")}\n'))

    def test_broken_forbid_list(self):
        for text, reason in (('', 'forbids nothing'), ('files/lib/mf.dll\n', 'not a path and a sha256'),
                             (f'/files/lib/mf.dll\t{digest("x")}\n', 'unsafe path')):
            with self.subTest(text=text):
                self.refused(reason, '--forbid', self.write('forbid', text))

    def test_as_a_command(self):
        command = [sys.executable, '-I', str(CHECK), str(self.package), '--pin', str(self.pin), '--state', str(self.state)]
        self.assertEqual(subprocess.run(command, capture_output=True, timeout=60).returncode, 0)
        self.write('package/files/lib/mf.dll', 'old mf')
        self.assertEqual(subprocess.run(command, capture_output=True, timeout=60).returncode, 1)

    def test_arguments(self):
        self.assertEqual(self.run_check().returncode, 2)
        self.assertEqual(self.run_check('--pin', self.pin, '--write-list').returncode, 2)


class BuildScripts(unittest.TestCase):
    build = (ROOT / 'scripts/build-pinned-ge.sh').read_text()
    verify = (ROOT / 'scripts/verify-pinned-ge-artifact.sh').read_text()

    def function(self, name):
        start = self.build.index(f'\n{name}() {{') + 1
        return self.build[start:self.build.index('\n}\n', start) + 3]

    def test_every_line_is_verified(self):
        for label in [line[0] for line in MODULE.PIN_LINES + MODULE.STATE_LINES] + ['Pin file SHA-256']:
            with self.subTest(label=label):
                self.assertEqual(self.verify.count(f'"{label}: $'), 1)

    def test_the_check_accepts_what_the_build_writes(self):
        with tempfile.TemporaryDirectory() as folder:
            package, state = Path(folder, NAME), Path(folder, 'state')
            package.mkdir()
            state.mkdir()
            fields = {name: digest(name) for name in re.findall(r'\bpinned_ge_state_value "\$STATE_FILE"[\s\\]*(\w+)',
                                                                self.function('write_artifact_provenance'))}
            fields['patch_series_digest'] = MODULE.series_digest(SERIES)
            (state / 'prepared-source.tsv').write_text(''.join(f'{key}\t{value}\n' for key, value in fields.items()))
            (package / 'version').write_text('1790000000\n')
            (package / 'compatibilitytool.vdf').write_text(f'"display_name" "{NAME}"\n')
            script = 'set -euo pipefail; source scripts/pinned-ge-common.sh; PINNED_GE_CONFIG="$1"; pinned_ge_load_config\n' \
                     'TOOL_DIR="$2"; STATE_FILE="$3/prepared-source.tsv"; GENERATED_DRIVER=""\n' \
                     + self.function('normalize_proton_version_metadata') + self.function('write_artifact_provenance') \
                     + 'normalize_proton_version_metadata; write_artifact_provenance\n' \
                     'python3 -I scripts/check-package-identity.py "$2" --write-list --state "$3"\n' \
                     'python3 -I scripts/check-package-identity.py "$2" --pin "$1" --state "$3"\n'
            result = subprocess.run(['bash', '-c', script, '_', PIN, package, state], cwd=ROOT, text=True, capture_output=True,
                                    timeout=60)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn(f'Package is {NAME}: 3 files', result.stdout)

    def test_the_list_is_the_last_change_before_packing(self):
        body = self.function('normalize_redist_permissions')
        self.assertLess(body.index('chmod go-w'), body.index('--write-list --state "$STATE_DIR"'))
        self.assertLess(body.index('--write-list'), body.index('tar --sort=name'))
        order = ['\nnormalize_proton_version_metadata\n', '\nwrite_artifact_provenance\n', '\nnormalize_redist_permissions\n']
        self.assertEqual([self.build.count(call) for call in order], [1, 1, 1])
        self.assertEqual(sorted(order, key=self.build.index), order)

    def test_the_artifact_check_runs_it_with_the_state(self):
        self.assertRegex(self.verify, r'check-package-identity\.py" "\$TOOL_DIR" --pin "\$PINNED_GE_CONFIG_PATH" \\\n'
                                      r'  --series "\$PATCH_SERIES" --state "\$STATE_DIR"')

    def test_series_digest_is_the_one_of_the_shell_scripts(self):
        result = subprocess.run(['bash', '-c', 'source scripts/pinned-ge-common.sh; pinned_ge_series_digest patches "$1"', '_', SERIES],
                                cwd=ROOT, text=True, capture_output=True, check=True, timeout=60)
        self.assertEqual(MODULE.series_digest(SERIES), result.stdout.strip())


if __name__ == '__main__':
    unittest.main()
