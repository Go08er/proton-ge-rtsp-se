#!/usr/bin/env python3
"""SE1 launcher selection; historical pins keep their exact policy.

SE4-P16 commit C repealed the dual-DXVK mode: the three dual-DXVK policy values still load in their historical pins (SE4-P7's
dxvk-legacy, SE4-P8's dxvk-legacy-verified, SE4-P13's dxvk-legacy-verified-ge14), the policy table refuses each of them naming
the repeal, and a pin with a live policy may not carry PIN_DXVK_LEGACY_* keys. The current pin binds the stock GE-Proton11-16
reference of the single-DXVK checks (PIN_STOCK_*), whole or not at all: SE4-P16's since commit C; the SE4-P17 pin commit
re-pointed these tests to SE4-P17's pin, the SE4-P18 pin commit to SE4-P18's, the SE4-P19 pin commit to SE4-P19's. The SE4-P20
pin commit adds SE4-P20's pin (GE-Proton11-19, its stock GE-Proton11-19 reference) beside SE4-P19's, which stays selectable.
"""
import hashlib
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
COMMON = ROOT / "scripts/pinned-ge-common.sh"
SE1 = ROOT / "config/ge-proton11-6-se1.env"
PRIOR = ROOT / "config/ge-proton11-6-a323.env"
DUAL = ROOT / "config/ge-proton11-12-se4-p7.env"
SE4_P6 = ROOT / "config/ge-proton11-12-se4-p6.env"
P8 = ROOT / "config/ge-proton11-12-se4-p8.env"
P13 = ROOT / "config/ge-proton11-14-se4-p13.env"
P19 = ROOT / "config/ge-proton11-16-se4-p19.env"
P20 = ROOT / "config/ge-proton11-19-se4-p20.env"
P21 = ROOT / "config/ge-proton11-19-se4-p21.env"
REPEAL = "was repealed with the dual-DXVK mode (SE4-P16 commit C)"
STOCK_KEYS = ("PIN_STOCK_PROTON_SHA256", "PIN_STOCK_DXVK_COMMIT", "PIN_STOCK_DXVK_FILES")


def shell(config, command, *args, **env):
    return subprocess.run(
        ["bash", "-c", 'set -e; source "$1"; PINNED_GE_CONFIG="$2"; '
         'shift 2; pinned_ge_load_config; ' + command,
         "launcher-test", str(COMMON), str(config), *map(str, args)],
        cwd=ROOT, env={**os.environ, **env}, text=True, capture_output=True,
        timeout=20,
    )


class LauncherPolicyTests(unittest.TestCase):
    def test_historical_pin_ignores_inherited_policy(self):
        result = shell(PRIOR, 'printf "%s" "$PIN_PROTON_LAUNCHER_POLICY"',
                       PIN_PROTON_LAUNCHER_POLICY="upstream")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, "scoped-xrizer")

    def test_se1_has_no_patch(self):
        result = shell(SE1, 'pinned_ge_launcher_patch_record; pinned_ge_launcher_patch_sha256')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines(),
                         ["none", hashlib.sha256(b"").hexdigest()])

    def test_old_patch_digest_is_unchanged(self):
        result = shell(PRIOR, 'pinned_ge_launcher_patch_sha256')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(),
                         "fb4fd665b84846e4c54d6e7d73ba7da327307d4b87005bcb9cf94eecad3048da")

    def test_repeated_load_does_not_leak_policy(self):
        result = shell(SE1, 'PINNED_GE_CONFIG="$1"; pinned_ge_load_config; '
                       'printf "%s" "$PIN_PROTON_LAUNCHER_POLICY"', PRIOR)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, "scoped-xrizer")

    def test_unknown_policy_rejected(self):
        with tempfile.TemporaryDirectory(prefix="rtsp-launcher-test-") as tmp:
            config = Path(tmp) / "bad.env"
            config.write_text(SE1.read_text().replace(
                "PIN_PROTON_LAUNCHER_POLICY=upstream",
                "PIN_PROTON_LAUNCHER_POLICY=unknown"))
            result = shell(config, 'true')
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("unsupported Proton launcher policy", result.stderr)

    def test_verification_is_wired_to_selected_policy(self):
        # The scripts select the carried patch through the policy table
        # (pinned_ge_launcher_patch_file); upstream still uses the blob check.
        for path in ("scripts/prepare-pinned-ge-source.sh",
                     "scripts/build-pinned-ge.sh",
                     "scripts/verify-pinned-ge-artifact.sh"):
            code = (ROOT / path).read_text()
            self.assertIn("pinned_ge_launcher_patch_file", code)
            self.assertIn("pinned_ge_require_upstream_launcher", code)
            self.assertIn("pinned_ge_launcher_patch_sha256", code)
            self.assertNotIn("0001-launcher-add-scoped-xrizer-mode", code)
        code = (ROOT / "scripts/verify-pinned-ge-artifact.sh").read_text()
        self.assertIn("PIN_PROTON_LAUNCHER_POLICY", code)
        # SE4-P16 commit C: the single-DXVK checks run unconditionally, after the stock reference is required.
        self.assertIn("pinned_ge_require_stock_dxvk_reference\nif ! single_dxvk_report=", code)
        self.assertIn('"$ROOT_DIR/scripts/verify-single-dxvk.py" --tool-dir "$TOOL_DIR"', code)

    # SE4-P16 commit C: the dual-DXVK policy values load in their historical pins and the table refuses them.
    def test_dxvk_legacy_policies_are_repealed(self):
        for config, policy in ((DUAL, "dxvk-legacy"), (P8, "dxvk-legacy-verified"), (P13, "dxvk-legacy-verified-ge14")):
            for accessor in ("pinned_ge_launcher_patch_record", "pinned_ge_launcher_patch_files",
                             "pinned_ge_launcher_patch_sha256"):
                result = shell(config, 'printf "%s\\n" "$PIN_PROTON_LAUNCHER_POLICY"; '
                               'pinned_ge_policy_is_repealed_dxvk_legacy && echo repealed; ' + accessor)
                self.assertNotEqual(result.returncode, 0, (config, accessor))
                self.assertEqual(result.stdout.splitlines(), [policy, "repealed"], (config, accessor))
                self.assertIn("launcher policy %s %s" % (policy, REPEAL), result.stderr)
        # The carried patches stay in the tree as the historical pins' records.
        for name in ("0002-launcher-add-dxvk-legacy-selection.patch", "0002-launcher-add-dxvk-legacy-selection-ge14.patch",
                     "0003-launcher-verify-dxvk-legacy-set.patch"):
            self.assertTrue((ROOT / "patches/proton" / name).is_file(), name)

    def test_policy_table_keeps_the_historical_values(self):
        for config, record in ((SE4_P6, "none"), (SE1, "none"),
                               (PRIOR, "patches/proton/0001-launcher-add-scoped-xrizer-mode.patch")):
            result = shell(config, 'pinned_ge_launcher_patch_record; printf "[%s]" "$(pinned_ge_launcher_patch_file)"')
            self.assertEqual(result.returncode, 0, result.stderr)
            expected_file = "" if record == "none" else str(ROOT / record)
            self.assertEqual(result.stdout.splitlines(), [record, "[%s]" % expected_file], config)

    def test_legacy_keys_only_beside_a_repealed_policy(self):
        with tempfile.TemporaryDirectory(prefix="rtsp-launcher-test-") as tmp:
            lines = DUAL.read_text().splitlines()
            # A repealed policy without its keys still loads; the policy table refuses it.
            no_keys = Path(tmp) / "no-keys.env"
            no_keys.write_text("\n".join(l for l in lines if not l.startswith("PIN_DXVK_LEGACY_")) + "\n")
            result = shell(no_keys, 'true')
            self.assertEqual(result.returncode, 0, result.stderr)
            result = shell(no_keys, 'pinned_ge_launcher_patch_files')
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(REPEAL, result.stderr)
            # The keys beside a live policy (upstream, scoped-xrizer) are refused at load.
            for base in (SE4_P6, PRIOR, P19, P20):
                keys_only = Path(tmp) / "keys-only.env"
                keys_only.write_text(base.read_text() + "\n".join(
                    l for l in lines if l.startswith("PIN_DXVK_LEGACY_")) + "\n")
                result = shell(keys_only, 'true')
                self.assertNotEqual(result.returncode, 0, base)
                self.assertIn("PIN_DXVK_LEGACY_* keys belong to the dual-DXVK mode repealed in SE4-P16 commit C", result.stderr)

    def test_p19_pin_is_upstream_with_the_stock_reference(self):
        result = shell(P19, 'printf "%s\\n" "$PIN_PROTON_LAUNCHER_POLICY"; pinned_ge_launcher_patch_record; '
                       'printf "[%s]\\n" "$(pinned_ge_launcher_patch_files)"; pinned_ge_launcher_patch_sha256; '
                       'pinned_ge_policy_is_repealed_dxvk_legacy || echo live; pinned_ge_require_stock_dxvk_reference && echo stock; '
                       'printf "[%s]\\n" "${PIN_DXVK_LEGACY_COMMIT:-}${PIN_DXVK_LEGACY_MAKEFILE_BLOB:-}"')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines(), ["upstream", "none", "[]", hashlib.sha256(b"").hexdigest(), "live",
                                                      "stock", "[]"])

    def test_p20_and_p21_pins_are_upstream_with_the_stock_reference(self):
        for pin in (P20, P21):
            with self.subTest(pin=pin.name):
                self.upstream_with_the_stock_reference(pin)

    def upstream_with_the_stock_reference(self, pin):
        result = shell(pin, 'printf "%s\\n" "$PIN_PROTON_LAUNCHER_POLICY"; pinned_ge_launcher_patch_record; '
                       'printf "[%s]\\n" "$(pinned_ge_launcher_patch_files)"; pinned_ge_launcher_patch_sha256; '
                       'pinned_ge_policy_is_repealed_dxvk_legacy || echo live; pinned_ge_require_stock_dxvk_reference && echo stock; '
                       'printf "[%s]\\n" "${PIN_DXVK_LEGACY_COMMIT:-}${PIN_DXVK_LEGACY_MAKEFILE_BLOB:-}"')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines(), ["upstream", "none", "[]", hashlib.sha256(b"").hexdigest(), "live",
                                                      "stock", "[]"])

    def test_stock_reference_is_whole_and_well_formed(self):
        lines = P19.read_text().splitlines()
        rows = next(l for l in lines if l.startswith("PIN_STOCK_DXVK_FILES=")).split("=", 1)[1]
        with tempfile.TemporaryDirectory(prefix="rtsp-launcher-test-") as tmp:
            for key in STOCK_KEYS:
                partial = Path(tmp) / "partial.env"
                partial.write_text("\n".join(l for l in lines if not l.startswith(key + "=")) + "\n")
                result = shell(partial, 'true')
                self.assertNotEqual(result.returncode, 0, key)
                self.assertIn("the stock DXVK reference needs PIN_STOCK_PROTON_SHA256", result.stderr)
            for bad in (rows.replace(":pe-stamps:0x88:", ":pe-stamps:88:", 1), rows + ",version", rows.replace(":exact:", ":same:", 1)):
                malformed = Path(tmp) / "malformed.env"
                malformed.write_text(P19.read_text().replace(rows, bad))
                result = shell(malformed, 'true')
                self.assertNotEqual(result.returncode, 0, bad[:60])
                self.assertIn("malformed PIN_STOCK_DXVK_FILES row", result.stderr)
        # Without the reference nothing passes: the require function fails closed.
        result = shell(SE4_P6, 'pinned_ge_require_stock_dxvk_reference')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("binds no stock GE-Proton11-16 DXVK reference", result.stderr)

    def test_historical_pin_ignores_inherited_dxvk_legacy_policy_and_keys(self):
        result = shell(PRIOR, 'printf "%s" "$PIN_PROTON_LAUNCHER_POLICY${PIN_DXVK_LEGACY_COMMIT:-}"',
                       PIN_PROTON_LAUNCHER_POLICY="dxvk-legacy",
                       PIN_DXVK_LEGACY_COMMIT="2cae043bdf767c8a7a2e0ee8d41537acfe773e8e")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, "scoped-xrizer")
        result = shell(SE4_P6, 'printf "%s" "$PIN_PROTON_LAUNCHER_POLICY${PIN_DXVK_LEGACY_COMMIT:-}"',
                       PIN_PROTON_LAUNCHER_POLICY="dxvk-legacy",
                       PIN_DXVK_LEGACY_COMMIT="2cae043bdf767c8a7a2e0ee8d41537acfe773e8e")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, "upstream")

    def test_repeated_load_does_not_leak_stock_keys(self):
        result = shell(P19, 'PINNED_GE_CONFIG="$1"; pinned_ge_load_config; '
                       'printf "[%s][%s%s%s]" "$PIN_PROTON_LAUNCHER_POLICY" "${PIN_STOCK_PROTON_SHA256:-}" '
                       '"${PIN_STOCK_DXVK_COMMIT:-}" "${PIN_STOCK_DXVK_FILES:-}"', SE4_P6)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, "[upstream][]")

    def test_repeated_load_does_not_leak_dxvk_legacy_keys(self):
        result = shell(DUAL, 'PINNED_GE_CONFIG="$1"; pinned_ge_load_config; '
                       'printf "[%s][%s]" "$PIN_PROTON_LAUNCHER_POLICY" "${PIN_DXVK_LEGACY_COMMIT:-}"', SE4_P6)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, "[upstream][]")

    def test_real_launchers_when_local_sources_are_available(self):
        source = ROOT / "worktrees/ge-proton11-6-se1-rtsp"
        prior = ROOT / "worktrees/ge-proton11-6-a323-rtsp/proton"
        if not (source / "proton").is_file() or not prior.is_file():
            self.skipTest("local comparison sources not materialized")
        accepted = shell(SE1, 'pinned_ge_require_upstream_launcher "$1" "$2"',
                         source, source / "proton")
        rejected = shell(SE1, 'pinned_ge_require_upstream_launcher "$1" "$2"',
                         source, prior)
        self.assertEqual(accepted.returncode, 0, accepted.stderr)
        self.assertNotEqual(rejected.returncode, 0)
        self.assertIn("launcher differs", rejected.stderr)
        self.assertIn("PROTON_XR_MODE", prior.read_text())
        self.assertNotIn("PROTON_XR_MODE", (source / "proton").read_text())


if __name__ == "__main__":
    unittest.main(verbosity=2)
