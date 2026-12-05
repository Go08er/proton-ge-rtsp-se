#!/usr/bin/env python3
"""SE4-P8: launcher patch 0003 (whole legacy DXVK set or none), driven on the real patched launcher code.

0002 and 0003 are applied in order (git apply, zero fuzz) to the pinned GE launcher blob in a scratch repository;
the variant functions and the setup_prefix log statements are then run against fake lib dirs. No Wine, no prefix.
Skipped while patches/proton/0003 is absent (policy dxvk-legacy).
"""
import ast
import io
import os
from pathlib import Path
import tempfile
import textwrap
import types
import unittest

from dxvk_legacy_common import LAUNCHER_PATCH, ROOT, git, local_ge_source, pin_values

P3 = Path(os.environ.get('P8_0003_PATCH') or ROOT / 'patches/proton/0003-launcher-verify-dxvk-legacy-set.patch')  # override: test a candidate before it is installed
SOURCE = local_ge_source()
DLLS = ("d3d8", "d3d9", "d3d10core", "d3d11", "dxgi", "openvr_api_dxvk")
ARCHES = ("x86_64-windows", "i386-windows")


@unittest.skipIf(SOURCE is None or not P3.is_file(), 'no local GE launcher or no 0003 in the tree')
class LegacySet(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory(prefix='rtsp-dxvk-set-')
        cls.addClassCleanup(cls.tmp.cleanup)
        work = Path(cls.tmp.name) / 'launcher'
        work.mkdir()
        git(work, 'init', '-q')
        (work / 'proton').write_text(git(SOURCE, 'show', pin_values()['PIN_SOURCE_COMMIT'] + ':proton').stdout)
        for patch in (LAUNCHER_PATCH, P3):
            check = git(work, 'apply', '--check', '-v', str(patch), check=False)
            assert check.returncode == 0 and 'offset' not in check.stderr, check.stderr
            git(work, 'apply', str(patch))
        cls.text = (work / 'proton').read_text()
        tree = ast.parse(cls.text)
        names = {'nonzero', 'file_exists', 'dxvk_variant_dir', 'dxvk_legacy_missing_files'}
        body = [n for n in tree.body if (isinstance(n, ast.FunctionDef) and n.name in names)
                or (isinstance(n, ast.Assign) and any(isinstance(t, ast.Name) and t.id in (
                    'DXVK_VARIANT_DLLS', 'DXVK_VARIANT_ARCHES') for t in n.targets))]
        assert len(body) == 6, len(body)
        cls.ns = {'os': os}
        exec(compile(ast.fix_missing_locations(ast.Module(body=body, type_ignores=[])), 'patched-proton', 'exec'), cls.ns)

    def lib(self, legacy_missing=(), legacy=True):
        lib = tempfile.mkdtemp(prefix='lib-', dir=self.tmp.name) + '/'
        for variant in ('dxvk',) + (('dxvk-legacy',) if legacy else ()):
            for arch in ARCHES:
                os.makedirs(lib + 'wine/%s/%s' % (variant, arch))
                for dll in DLLS:
                    if variant == 'dxvk-legacy' and (arch, dll) in legacy_missing:
                        continue
                    open(lib + 'wine/%s/%s/%s.dll' % (variant, arch, dll), 'w').close()
        return lib

    def log(self, lib, compat=('dxvklegacy',), reason='env'):
        lines = self.text.splitlines()
        start = next(i for i, l in enumerate(lines) if 'dxvk_dir, dxvk_legacy_active = dxvk_variant_dir(' in l)
        end = next(i for i in range(start, len(lines)) if 'g_session.log_file.flush()' in lines[i])
        snippet = textwrap.dedent('\n'.join(lines[start:end + 1]))
        messages, logfile = [], io.StringIO()
        ns = dict(self.ns)
        ns.update(g_proton=types.SimpleNamespace(lib_dir=lib),
                  g_session=types.SimpleNamespace(compat_config=set(compat), dxvk_legacy_reason=reason, log_file=logfile),
                  log=messages.append)
        exec(compile(snippet, 'patched-setup_prefix', 'exec'), ns)
        return ns['dxvk_dir'], messages

    def test_complete_set_is_used(self):
        lib = self.lib()
        self.assertEqual(self.ns['dxvk_legacy_missing_files'](lib), 0)
        self.assertEqual(self.ns['dxvk_variant_dir'](lib, True), ('wine/dxvk-legacy', True))
        self.assertEqual(self.log(lib), ('wine/dxvk-legacy', ['DXVK variant: legacy (env)']))

    def test_one_missing_dll_in_either_arch_selects_the_whole_primary_set(self):
        for missing in (("x86_64-windows", "d3d11"), ("i386-windows", "openvr_api_dxvk")):
            with self.subTest(missing=missing):
                lib = self.lib([missing])
                self.assertEqual(self.ns['dxvk_legacy_missing_files'](lib), 1)
                self.assertEqual(self.ns['dxvk_variant_dir'](lib, True), ('wine/dxvk', False))
                self.assertEqual(self.log(lib), ('wine/dxvk', ['DXVK variant: default (legacy-incomplete: 1)']))

    def test_missing_count_and_whole_arch(self):
        lib = self.lib([("i386-windows", d) for d in DLLS] + [("x86_64-windows", "dxgi")])
        self.assertEqual(self.log(lib)[1], ['DXVK variant: default (legacy-incomplete: 7)'])

    def test_missing_directory_message_and_primary_choice_are_unchanged(self):
        lib = self.lib(legacy=False)
        dxvk_dir, messages = self.log(lib)
        self.assertEqual(dxvk_dir, 'wine/dxvk')
        self.assertTrue(messages[0].startswith('DXVK variant: default (env;') and 'wine/dxvk-legacy is missing' in messages[0])
        self.assertEqual(self.log(self.lib(), compat=(), reason='none'), ('wine/dxvk', ['DXVK variant: default (none)']))
        self.assertEqual(self.ns['dxvk_variant_dir'](self.lib([("i386-windows", "d3d9")]), False), ('wine/dxvk', False))


if __name__ == '__main__':
    unittest.main()
