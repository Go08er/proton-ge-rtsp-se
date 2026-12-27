#!/usr/bin/env python3
"""Exercise the real embedded artifact scan, without a build or network.

Small synthetic DLL fixtures substitute ONLY the expected DLL hash in the
extracted scanner. The production scanner retains the observed upstream hash.
"""
import hashlib
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = (ROOT / "scripts/verify-pinned-ge-artifact.sh").read_text()
START = 'if ! python3 - "$TOOL_DIR" "${HOME:-}" <<\'PY\'\n'
SCAN = SCRIPT.split(START, 1)[1].split("\nPY\nthen\n", 1)[0]
DLL = "files/share/xalia/Superpower.dll"
REAL_SHA = "2637bcd7f165e1e88e139672e023d264638bb4555627e373429ca47b99ee467e"
# Construct intentional private-path fixtures without putting literal home
# paths in project-facing text (the repository's existing privacy rule).
UNIX_HOME = "/" + "home" + "/"
MAC_HOME = "/" + "Users" + "/"
RUNNER_HOME = UNIX_HOME + "runner"
PDB = (RUNNER_HOME + "/work/superpower/superpower/src/Superpower/obj/Release/netstandard2.0/Superpower.pdb").encode()
GOOD = b"synthetic-public-dependency\0" + PDB + b"\0"
# GE-Proton11-16's template prefix: the head of its files/share/default_pfx/userdef.reg verbatim (the
# .Default hive's Shell Folders; backslashes doubled as in every Wine .reg file). GE-Proton11-14 named
# steamuser in the same lines.
DEFAULT_REG = "files/share/default_pfx/userdef.reg"
STOCK16_USERDEF = (
    b"WINE REGISTRY Version 2\n"
    rb";; All keys relative to REGISTRY\\User\\.Default" b"\n\n#arch=win64\n\n"
    rb"[Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\Shell Folders] 1796087065" b"\n"
    b"#time=1dd812fe8c2b62c\n"
    rb'"Administrative Tools"="C:\\users\\Default\\AppData\\Roaming\\Microsoft\\Windows\\Start Menu\\Programs\\Administrative Tools"' b"\n"
    rb'"AppData"="C:\\users\\Default\\AppData\\Roaming"' b"\n"
    rb'"Desktop"="C:\\users\\Default\\Desktop"' b"\n"
    rb'"{374DE290-123F-4565-9164-39C4925E467B}"="C:\\users\\Default\\Downloads"' b"\n"
)
DEFAULT_LINE = rb'"AppData"="C:\\users\\Default\\AppData\\Roaming"' b"\n"
ENCODINGS = ["ascii", "utf-16-le", "utf-16-be"]
NO_DEFAULT_ALLOWANCE = ("rel == DEFAULT_PROFILE_FILE:", "False:")


def encoded(payload, encoding):
    return payload.decode("ascii").encode(encoding)


class ArtifactPrivacyTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="rtsp-artifact-privacy-")
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)

    def write(self, relative, payload):
        path = self.root / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(payload)
        return path

    def scan(self, okay, *, home=UNIX_HOME + "local-builder", known=GOOD, source=SCAN):
        # This substitution enables tiny portable fixtures, not a production
        # escape hatch. No environment variable can override the real hash.
        source = source.replace(REAL_SHA, hashlib.sha256(known).hexdigest())
        result = subprocess.run([sys.executable, "-I", "-c", source, str(self.root), home],
                                capture_output=True, text=True)
        self.assertEqual(result.returncode == 0, okay, result.stdout + result.stderr)
        return result

    def test_old_scan_reproduces_false_positive_fixed_scan_accepts_exact_identity(self):
        self.write(DLL, GOOD)
        old = SCAN.replace("allow_xalia = (rel == XALIA_SUPERPOWER_FILE",
                           "allow_xalia = (False and rel == XALIA_SUPERPOWER_FILE")
        result = self.scan(False, source=old)
        self.assertIn("absolute Unix home path", result.stderr)
        self.scan(True)
        self.scan(True, home=RUNNER_HOME)

    def test_correct_public_path_wrong_file_or_hash_still_fails(self):
        path = self.write("files/share/xalia/other.dll", GOOD)
        self.scan(False)
        path.unlink()
        self.write(DLL, GOOD + b"changed")
        self.scan(False)

    def test_whole_file_identity_does_not_allow_other_home_paths(self):
        for extra in [(UNIX_HOME + "private-person/key\0").encode(),
                      (MAC_HOME + "private-person/key\0").encode(),
                      b"C:\\Users\\private-person\\key\0", b"/root/.ssh/key\0",
                      (RUNNER_HOME + "/work/another-project/file\0").encode()]:
            with self.subTest(extra=extra):
                payload = GOOD + extra
                self.write(DLL, payload)
                self.scan(False, known=payload)

    def test_full_pdb_path_not_a_prefix_allowlist(self):
        for path in [PDB + b"/private", PDB + b".changed", PDB.replace(b"Release", b"Debug"),
                     RUNNER_HOME.encode(), (RUNNER_HOME + "/work/superpower/private").encode()]:
            with self.subTest(path=path):
                payload = path + b"\0"
                self.write(DLL, payload)
                self.scan(False, known=payload)

    def test_personal_paths_in_other_files_and_wide_encodings_remain_rejected(self):
        self.write(DLL, GOOD)
        for encoding in ["ascii", "utf-16-le", "utf-16-be"]:
            for path in [UNIX_HOME + "private-person/data", MAC_HOME + "private-person/data",
                         "C:\\Users\\private-person\\data"]:
                with self.subTest(encoding=encoding, path=path):
                    self.write("files/.hidden/data.bin", path.encode(encoding))
                    self.scan(False)

    def test_exact_nonstandard_builder_home_is_still_rejected(self):
        self.write(DLL, GOOD)
        self.write("files/other", b"/srv/private-build-home/source\0")
        result = self.scan(False, home="/srv/private-build-home")
        self.assertIn("exact builder HOME", result.stderr)

    def test_existing_ci_and_generic_profile_allowances_are_unchanged(self):
        self.write("files/other", (RUNNER_HOME + "/work/llvm-mingw/llvm/source.c\0").encode()
                   + b"C:\\users\\steamuser\\data\0C:\\users\\Public\\data\0")
        self.scan(True)
        self.scan(True, home=RUNNER_HOME)

    def test_ge16_default_profile_is_allowed_in_the_exact_userdef_reg(self):
        # Positive: GE-Proton11-16's form as bytes and in both UTF-16 forms the scan reads. Without the
        # path-bound allowance the same fixture fails, so every form is really scanned (the GE-Proton11-16
        # false positive of the dffa10a5 verifier).
        self.assertEqual(SCAN.count(NO_DEFAULT_ALLOWANCE[0]), 1)
        without = SCAN.replace(*NO_DEFAULT_ALLOWANCE)
        for encoding in ENCODINGS:
            with self.subTest(encoding=encoding):
                path = self.write(DEFAULT_REG, encoded(STOCK16_USERDEF, encoding))
                try:
                    result = self.scan(True)
                    self.assertNotIn(" 0 path-bound Default profile paths", result.stdout)
                    if encoding == "ascii":
                        self.assertIn(" 4 path-bound Default profile paths", result.stdout)
                    result = self.scan(False, source=without)
                    self.assertIn(DEFAULT_REG + ": absolute Windows user profile", result.stderr)
                finally:
                    path.unlink()

    def test_default_profile_in_any_other_file_is_rejected(self):
        self.write(DEFAULT_REG, STOCK16_USERDEF)
        for other in ["files/share/default_pfx/system.reg", "files/share/default_pfx/user.reg",
                      "files/share/default_pfx/userdef.reg.orig", "files/share/default_pfx/USERDEF.REG",
                      "files/share/userdef.reg", "files/share/default_pfx/drive_c/userdef.reg",
                      "userdef.reg", "files/lib/wine/x86_64-windows/shell32.dll"]:
            for encoding in ENCODINGS:
                with self.subTest(file=other, encoding=encoding):
                    path = self.write(other, encoded(DEFAULT_LINE, encoding))
                    try:
                        result = self.scan(False)
                        self.assertIn(other + ": absolute Windows user profile", result.stderr)
                        self.assertNotIn(DEFAULT_REG + ":", result.stderr)
                    finally:
                        path.unlink()

    def test_other_profile_names_in_userdef_reg_are_rejected(self):
        for name in ["Defaultx", "Default1", "xDefault", "Default.private", "jane.doe", "private-person"]:
            line = ('"Personal"="C:\\\\users\\\\%s\\\\Documents"\n' % name).encode()
            for encoding in ENCODINGS:
                with self.subTest(name=name, encoding=encoding):
                    self.write(DEFAULT_REG, encoded(STOCK16_USERDEF + line, encoding))
                    result = self.scan(False)
                    self.assertIn(DEFAULT_REG + ": absolute Windows user profile", result.stderr)
                    self.assertIn("users\\\\" + name, result.stderr)
                    self.assertFalse([l for l in result.stderr.splitlines() if l.endswith("users\\\\Default")])

    def test_unix_home_paths_in_userdef_reg_are_rejected(self):
        for extra, kind in [(UNIX_HOME + "private-person/.wine", "absolute Unix home path"),
                            (MAC_HOME + "private-person/Library", "absolute Unix home path"),
                            ("/root/.wine/drive_c", "absolute Unix home path"),
                            (UNIX_HOME + "local-builder/prefix", "exact builder HOME")]:
            line = ('"Unix"="%s"\n' % extra).encode()
            for encoding in ENCODINGS:
                with self.subTest(extra=extra, encoding=encoding):
                    self.write(DEFAULT_REG, encoded(STOCK16_USERDEF + line, encoding))
                    result = self.scan(False)
                    self.assertIn(DEFAULT_REG + ": " + kind, result.stderr)

    def test_ge14_steamuser_userdef_reg_is_unchanged(self):
        self.write(DEFAULT_REG, STOCK16_USERDEF.replace(b"Default\\", b"steamuser\\"))
        result = self.scan(True)
        self.assertIn(" 0 path-bound Default profile paths", result.stdout)
        self.scan(True, source=SCAN.replace(*NO_DEFAULT_ALLOWANCE))

    def test_fixture_source_respects_existing_project_text_rule(self):
        preparation = (ROOT / "scripts/verify-preparation.sh").read_text()
        pattern = next(line.split("'", 2)[1] for line in preparation.splitlines()
                       if line.startswith("PROJECT_HOME_PATTERN="))
        self.assertIsNone(re.search(pattern, Path(__file__).read_text(), re.IGNORECASE))

    def test_absolute_symlinks_still_fail(self):
        self.write(DLL, GOOD)
        (self.root / "outside").symlink_to("/tmp")
        self.scan(False)


if __name__ == "__main__":
    unittest.main(verbosity=2)
