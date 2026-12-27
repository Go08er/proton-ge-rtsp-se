#!/usr/bin/env python3
"""Explicit operator CPU authorization must not edit an immutable pin."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class AuthorizedJobCap(unittest.TestCase):
    def schedule(self, cap=None, jobs=16, make=8, ninja=2):
        env = dict(os.environ)
        env.pop("PINNED_GE_AUTHORIZED_JOB_CAP", None)
        if cap is not None:
            env["PINNED_GE_AUTHORIZED_JOB_CAP"] = cap
        return subprocess.run(["bash", "-c", '''
set -euo pipefail
source scripts/pinned-ge-common.sh
PINNED_GE_CONFIG=config/ge-proton11-19-se4-p20.env
pinned_ge_load_config
pinned_ge_resolve_job_schedule "$1" "$2" "$3"
test "$PIN_DEFAULT_JOBS" = 8
''', "schedule", str(jobs), str(make), str(ninja)], cwd=ROOT,
            env=env, capture_output=True, text=True, timeout=10)

    def test_pin_limit_remains_default(self):
        self.assertNotEqual(self.schedule().returncode, 0)
        self.assertEqual(self.schedule(jobs=8, make=4).returncode, 0)

    def test_explicit_authorization_preserves_pin(self):
        result = self.schedule("16")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, "16\t8\t2\t16\n")

    def test_limit_and_nested_product_remain_enforced(self):
        for jobs, make, ninja in ((17,8,2), (16,9,2), (16,8,3)):
            with self.subTest(schedule=(jobs, make, ninja)):
                self.assertNotEqual(self.schedule("16", jobs, make, ninja).returncode, 0)

    def test_invalid_or_lower_cap_refused(self):
        for cap in ("", "0", "-1", "abc", "16+1", "4"):
            with self.subTest(cap=cap):
                self.assertNotEqual(self.schedule(cap).returncode, 0)

    def test_artifact_receipt_old_and_authorized_caps(self):
        verifier = (ROOT / "scripts/verify-pinned-ge-artifact.sh").read_text()
        block = verifier.split('jobs="$(pinned_ge_state_value "$INVOCATION" jobs)"', 1)[1]
        block = 'jobs="$(pinned_ge_state_value "$INVOCATION" jobs)"' + block.split(
            "pinned_ge_require_resume_invocation", 1)[0]
        for cap, field, jobs, make, expected in (
                (None, "", 8, 4, True),
                ("16", "authorized_job_cap\t16\n", 16, 8, True),
                ("16", "", 16, 8, False),
                (None, "authorized_job_cap\t16\n", 16, 8, False),
                ("16", "authorized_job_cap\t16\nauthorized_job_cap\t16\n", 16, 8, False)):
            with self.subTest(cap=cap, field=field), tempfile.TemporaryDirectory() as tmp:
                invocation = Path(tmp) / "invocation.tsv"
                invocation.write_text(f"jobs\t{jobs}\nglobal_jobs\t{jobs}\nmake_jobs\t{make}\nninja_jobs\t2\n" + field)
                env = dict(os.environ)
                env.pop("PINNED_GE_AUTHORIZED_JOB_CAP", None)
                if cap is not None:
                    env["PINNED_GE_AUTHORIZED_JOB_CAP"] = cap
                result = subprocess.run(["bash", "-c", 'set -euo pipefail\nsource scripts/pinned-ge-common.sh\n'
                    'PIN_DEFAULT_JOBS=8\nINVOCATION="$1"\n' + block, "receipt", str(invocation)],
                    cwd=ROOT, env=env, capture_output=True, text=True, timeout=10)
                self.assertEqual(result.returncode == 0, expected, result.stderr)


if __name__ == "__main__":
    unittest.main(verbosity=2)
