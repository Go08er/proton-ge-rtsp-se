#!/usr/bin/env python3
"""Model recovery-reset ordering, not execution of Wine or a playback test.

Both inherited OnVideoStreamTick heuristics call the same seek helper. It
checks capability before resetting the sink. The proposal removes the two
premature caller resets; it does not change when either heuristic triggers.
"""

import argparse
from dataclasses import dataclass, field
from pathlib import Path
import re
import sys
import unittest


S_OK, E_FAIL = 0, -1
ROOT = Path(__file__).resolve().parents[2]
PATCH = ROOT / "patches/proposed/0023-mfmediaengine-check-seekability-before-recovery-reset.patch"
WINE_TREE = None


@dataclass
class Recovery:
    seek_cap: bool = True
    caps_error: bool = False
    paused: bool = False
    seeking: bool = False
    deferred_seek: bool = False
    at_end: bool = False
    start_fails: bool = False
    queue: list[int] = field(default_factory=lambda: [10, 20])
    presentation: int | None = 5
    sample_request_pending: bool = True
    resets: int = 0
    helper_calls: int = 0
    starts: int = 0
    saved_position: int | None = None
    ended: bool = False
    helper_result: int | None = None

    def reset(self):
        self.queue.clear()
        self.presentation = None
        self.sample_request_pending = False
        self.resets += 1

    def set_current_time(self, target):
        self.helper_calls += 1
        if self.caps_error:
            return E_FAIL
        if not self.seek_cap:
            return S_OK  # Existing helper behavior; no seek was performed.
        if self.at_end and not self.paused:
            self.ended = True
            return S_OK
        self.reset()
        if self.paused:
            self.saved_position = target
            return S_OK
        self.starts += 1
        if self.start_fails:
            return E_FAIL
        self.seeking = True
        self.saved_position = target
        return S_OK

    def recover(self, *, legacy=False):
        # Both actual heuristic branches exclude SEEKING and DEFERRED_SEEK.
        if self.seeking or self.deferred_seek:
            return
        if legacy:
            self.reset()
        # The real caller ignores this HRESULT. Recording it here checks that
        # the overlay does not introduce retries or change helper error policy.
        self.helper_result = self.set_current_time(100)


class RecoverySeekTests(unittest.TestCase):
    def test_legacy_unseekable_recovery_discards_frames_and_demand(self):
        model = Recovery(seek_cap=False)
        model.recover(legacy=True)
        self.assertEqual((model.queue, model.presentation), ([], None))
        self.assertFalse(model.sample_request_pending)
        self.assertEqual((model.starts, model.helper_result), (0, S_OK))

    def test_unseekable_recovery_preserves_frames_and_pending_request(self):
        model = Recovery(seek_cap=False)
        model.recover()
        self.assertEqual((model.queue, model.presentation), ([10, 20], 5))
        self.assertTrue(model.sample_request_pending)
        self.assertEqual((model.resets, model.starts), (0, 0))

    def test_failed_capability_query_preserves_sink_and_failure(self):
        model = Recovery(caps_error=True)
        model.recover()
        self.assertEqual((model.resets, model.starts, model.helper_result), (0, 0, E_FAIL))
        self.assertEqual(model.queue, [10, 20])
        self.assertTrue(model.sample_request_pending)

    def test_supported_seek_still_resets_before_one_start(self):
        old, new = Recovery(), Recovery()
        old.recover(legacy=True)
        new.recover()
        self.assertEqual((old.resets, new.resets), (2, 1))
        self.assertEqual((new.starts, new.saved_position, new.seeking), (1, 100, True))
        self.assertEqual((old.queue, old.presentation, old.sample_request_pending),
                         (new.queue, new.presentation, new.sample_request_pending))

    def test_supported_paused_seek_retains_deferred_position_semantics(self):
        model = Recovery(paused=True)
        model.recover()
        self.assertEqual((model.resets, model.starts, model.saved_position), (1, 0, 100))

    def test_failed_start_is_not_retried_or_hidden(self):
        model = Recovery(start_fails=True)
        model.recover()
        self.assertEqual((model.resets, model.starts, model.helper_calls), (1, 1, 1))
        self.assertEqual(model.helper_result, E_FAIL)

    def test_logical_end_uses_helpers_existing_early_return(self):
        model = Recovery(at_end=True)
        model.recover()
        self.assertTrue(model.ended)
        self.assertEqual((model.resets, model.starts), (0, 0))
        self.assertEqual(model.queue, [10, 20])

    def test_inflight_and_deferred_seeks_do_not_enter_recovery(self):
        for flag in ("seeking", "deferred_seek"):
            for legacy in (True, False):
                with self.subTest(flag=flag, legacy=legacy):
                    model = Recovery(**{flag: True})
                    model.recover(legacy=legacy)
                    self.assertEqual((model.resets, model.helper_calls), (0, 0))

    def test_proposal_only_removes_the_two_caller_resets(self):
        text = PATCH.read_text(encoding="utf-8")
        self.assertEqual(text.count("diff --git "), 1)
        added = [line for line in text.splitlines() if line.startswith("+")
                 and not line.startswith("+++")]
        removed = [line[1:].strip() for line in text.splitlines() if line.startswith("-")
                   and not line.startswith("---")]
        self.assertEqual(added, [])
        self.assertEqual(removed, ["video_frame_sink_reset(engine->presentation.frame_sink);"] * 2)
        self.assertNotIn("proposed/" + PATCH.name, (ROOT / "patches/series").read_text())


class IntegratedSourceTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        if WINE_TREE is None:
            raise unittest.SkipTest("pass --wine-tree for integrated source contracts")
        cls.source = (WINE_TREE / "dlls/mfmediaengine/main.c").read_text()

    def body(self, source, name):
        match = re.search(r"^static HRESULT [^\n]*\b" + re.escape(name)
                          + r"\([^;]*?\n\{.*?^}", source, re.M | re.S)
        self.assertIsNotNone(match, "missing function " + name)
        return " ".join(match.group().split())

    def assert_source_contract(self, source):
        tick = self.body(source, "media_engine_OnVideoStreamTick")
        self.assertTrue("video_frame_sink_reset" not in tick,
                        "OnVideoStreamTick must not reset the sink before the seekability check")
        self.assertEqual(tick.count("media_engine_set_current_time(engine, mftime_to_seconds(clocktime));"), 2)
        # Both recovery branches must avoid an application seek in flight.
        # 0058 removes deferred seeks altogether, but not this protection.
        self.assertEqual(tick.count("FLAGS_ENGINE_SEEKING"), 2)
        if "FLAGS_ENGINE_DEFERRED_SEEK" in source:
            self.assertEqual(tick.count("FLAGS_ENGINE_SEEKING | FLAGS_ENGINE_DEFERRED_SEEK"), 2)
        else:
            self.assertIn("&& !(engine->flags & FLAGS_ENGINE_SEEKING)", tick)
            self.assertIn("FLAGS_ENGINE_PAUSE_PENDING | FLAGS_ENGINE_SEEKING | FLAGS_ENGINE_WAITING", tick)
        seek = self.body(source, "media_engine_set_current_time")
        caps = "hr = IMFMediaSession_GetSessionCapabilities(engine->session, &caps); "
        guard = "if (FAILED(hr) || !(caps & MFSESSIONCAP_SEEK)) return hr;"
        reset = "video_frame_sink_reset(engine->presentation.frame_sink);"
        start = "IMFMediaSession_Start("
        # Two spellings, the source must match one completely. P7 .. P9d: the lookup is directly followed by the guard.
        # SE4-P9 (0062b): the lookup is bracketed by media_engine_session_call_begin()/_end(), and when the engine lock
        # was released for the call and the source changed meanwhile (or is pending), the helper returns S_OK before the
        # guard, so before any reset. The guard itself, and its position before the one reset and the start, are unchanged.
        bracketed = re.compile(
            re.escape("media_engine_session_call_begin(engine, &call); " + caps
                      + "if (media_engine_session_call_end(engine, &call, __func__) "
                        "&& (!media_engine_source_is_current(engine, generation)")
            + r"[^;]*\)\) return S_OK; " + re.escape(guard))
        self.assertTrue(caps + guard in seek or bracketed.search(seek),
                        "seek helper must return before reset when capability lookup fails or seek is unsupported")
        self.assertEqual(seek.count(reset), 1)
        self.assertTrue(start in seek, "seek helper must retain its source-start operation")
        self.assertLess(seek.index(guard), seek.index(reset))
        self.assertLess(seek.index(reset), seek.index(start))

    def test_integrated_source_lets_seek_helper_own_reset(self):
        self.assert_source_contract(self.source)

    def test_premature_reset_or_missing_capability_guard_is_rejected(self):
        call = "media_engine_set_current_time(engine, mftime_to_seconds(clocktime));"
        for old, new in (
            (call, "video_frame_sink_reset(engine->presentation.frame_sink);\n" + call),
            ("FAILED(hr) || !(caps & MFSESSIONCAP_SEEK)", "FAILED(hr)"),
        ):
            with self.subTest(regression=old):
                mutated = self.source.replace(old, new, 1)
                self.assertTrue(mutated != self.source, "mutation anchor missing: " + old)
                with self.assertRaises(AssertionError):
                    self.assert_source_contract(mutated)

    def seek_helper_bounds(self):
        head = "static HRESULT media_engine_set_current_time(struct media_engine *engine, double seektime)\n{"
        begin = self.source.index(head)
        return begin, self.source.index("\n}\n", begin)

    def test_guard_removed_or_reset_moved_before_it_is_rejected(self):
        # The two forms differ in what precedes the guard, not in the guard: these mutations hold for both.
        begin, end = self.seek_helper_bounds()
        seek = self.source[begin:end]
        guard = "if (FAILED(hr) || !(caps & MFSESSIONCAP_SEEK))"
        reset = "    video_frame_sink_reset(engine->presentation.frame_sink);\n"
        self.assertEqual(seek.count(guard), 1)
        self.assertEqual(seek.count(reset), 1)
        for label, altered in (
            ("guard removed", seek.replace(guard + "\n        return hr;\n", "", 1)),
            ("reset moved before the guard", seek.replace(reset, "", 1).replace(guard, reset + "    " + guard, 1)),
        ):
            with self.subTest(regression=label):
                self.assertTrue(altered != seek, "mutation anchor missing: " + label)
                with self.assertRaises(AssertionError):
                    self.assert_source_contract(self.source[:begin] + altered + self.source[end:])

    def test_bracketed_lookup_must_return_before_the_guard_and_the_reset(self):
        # Only the SE4-P9 spelling: the stale-source return stays ahead of the guard and the reset, and the
        # capabilities lookup stays inside its call_begin()/_end() pair.
        begin, end = self.seek_helper_bounds()
        seek = self.source[begin:end]
        if "media_engine_session_call_begin(engine, &call);\n    hr = IMFMediaSession_GetSessionCapabilities" not in seek:
            self.skipTest("tree has the P7 spelling of the capability lookup")
        reset = "    video_frame_sink_reset(engine->presentation.frame_sink);\n"
        bracket = "media_engine_session_call_begin(engine, &call);\n    hr = IMFMediaSession_GetSessionCapabilities"
        for label, altered in (
            ("lookup outside its call_begin", seek.replace(bracket, "hr = IMFMediaSession_GetSessionCapabilities", 1)),
            ("stale-source return dropped",
             seek.replace("media_engine_session_call_end(engine, &call, __func__) && (!media_engine_source_is_current(engine, generation)",
                          "(media_engine_source_is_current(engine, generation) && FALSE", 1)),
            ("reset before the stale-source return",
             seek.replace(reset, "", 1).replace("    if (media_engine_session_call_end", reset + "    if (media_engine_session_call_end", 1)),
        ):
            with self.subTest(regression=label):
                self.assertTrue(altered != seek, "mutation anchor missing: " + label)
                with self.assertRaises(AssertionError):
                    self.assert_source_contract(self.source[:begin] + altered + self.source[end:])

    def test_either_missing_inflight_guard_is_rejected(self):
        start = self.source.index("static HRESULT WINAPI media_engine_OnVideoStreamTick")
        end = self.source.index("\n}", start) + 2
        tick = self.source[start:end]
        for occurrence in (0, 1):
            matches = list(re.finditer("FLAGS_ENGINE_SEEKING", tick))
            self.assertEqual(len(matches), 2)
            match = matches[occurrence]
            altered = tick[:match.start()] + "0" + tick[match.end():]
            mutated = self.source[:start] + altered + self.source[end:]
            with self.assertRaises(AssertionError):
                self.assert_source_contract(mutated)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument("--wine-tree", type=Path)
    args, remaining = parser.parse_known_args()
    WINE_TREE = args.wine_tree
    unittest.main(argv=[sys.argv[0], *remaining], verbosity=2)
