#!/usr/bin/env python3
"""Small parser controls; the real configured compiler is the actual gate."""
import contextlib
import hashlib
import io
import json
from pathlib import Path
import shlex
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch
import run


class GateTests(unittest.TestCase):
    def test_only_module_c_object_recipes(self):
        text = ('dlls/winedmo/main.o: /source/main.c\n'
                'dlls/winedmo/main.o: /source/header.h\n'
                'dlls/winedmo/pe/main.o: /source/main.c\n'
                'dlls/other/main.o: /source/main.c\n'
                'dlls/winedmo/rsrc.res: /source/rsrc.rc\n')
        self.assertEqual(run.objects(text, 'dlls/winedmo'), [
            ('dlls/winedmo/main.o', '/source/main.c'),
            ('dlls/winedmo/pe/main.o', '/source/main.c')])

    def test_exact_configured_command_and_ambiguity(self):
        text = 'gcc -c -o dlls/winedmo/main.o /src/main.c \\\n -Iinclude -Werror\n'
        self.assertEqual(run.compile_command(text, 'dlls/winedmo/main.o')[-2:], ['-Iinclude', '-Werror'])
        with self.assertRaises(ValueError):
            run.compile_command(text+text, 'dlls/winedmo/main.o')

    def test_reports_coexisting_domains_instead_of_assuming_none(self):
        text = 'enum flag { WINEDMO_SAMPLE_FLAG_INCOMPLETE = 1, };\n#define WINEDMO_SAMPLE_FLAG_INCOMPLETE 0x04\n'
        self.assertEqual(run.domains(text), dict(public_macros={'INCOMPLETE': 4}, private_enum={'INCOMPLETE': 1}, sees_both=True))
        self.assertFalse(run.domains('#define WINEDMO_SAMPLE_FLAG_INCOMPLETE 0x04\n')['sees_both'])

    def test_source_hash_uses_each_compiler_working_directory(self):
        # Generated Wayland protocol C uses relative prerequisites; ordinary
        # Wine C uses absolute paths. Both must hash the file GCC actually saw.
        for absolute in (False, True):
            with self.subTest(absolute=absolute), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                expected = {}
                target = 'dlls/winewayland.drv/protocol.o'
                for arch in ('x86_64', 'i386'):
                    build = root / ('obj-wine-' + arch)
                    (build / 'include').mkdir(parents=True)
                    (build / 'include/config.h').write_text('/* configured */')
                    source = build / 'generated/protocol.c'
                    source.parent.mkdir()
                    source.write_text('/* ' + arch + ' */')
                    prerequisite = str(source) if absolute else 'generated/protocol.c'
                    (build / 'Makefile').write_text(target + ': ' + prerequisite + '\n')
                    expected[arch] = hashlib.sha256(source.read_bytes()).hexdigest()

                def fake_run(command, cwd, **kwargs):
                    if command[0] == 'make':
                        source = str(Path(cwd) / 'generated/protocol.c') if absolute else 'generated/protocol.c'
                        return SimpleNamespace(returncode=0, stdout=shlex.join(
                            ['cc', '-c', '-o', target, source]), stderr='')
                    if '-c' in command:
                        (Path(cwd) / target).write_bytes(b'fixture object')
                    return SimpleNamespace(returncode=0, stdout='', stderr='')

                with patch.object(sys, 'argv', ['run.py', '--build-copy', str(root),
                        '--output', str(root / 'output'), '--module', 'dlls/winewayland.drv']), \
                        patch.object(run.subprocess, 'run', side_effect=fake_run), \
                        contextlib.redirect_stdout(io.StringIO()):
                    self.assertEqual(run.main(), 0)
                rows = json.loads((root / 'output/results.json').read_text())
                self.assertEqual({row['architecture']: row['source_sha256'] for row in rows}, expected)


if __name__ == '__main__':
    unittest.main(verbosity=2)
