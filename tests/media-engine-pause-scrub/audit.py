#!/usr/bin/env python3
"""Audit prepared Wine source for A3.8 pause/scrub ordering."""

from __future__ import annotations

import argparse
from pathlib import Path
import re


def fail(message: str) -> None:
    raise SystemExit(f"media-engine pause/scrub audit failed: {message}")


def region(text: str, start: str, end: str) -> str:
    try:
        begin = text.index(start)
        finish = text.index(end, begin)
    except ValueError as exc:
        fail(f"could not isolate source region: {exc}")
    return text[begin:finish]


def require(body: str, needle: str, message: str) -> None:
    if needle not in body:
        fail(message)


def require_order(body: str, *needles: str) -> None:
    try:
        positions = [body.index(needle) for needle in needles]
    except ValueError as exc:
        fail(f"required ordering term is absent: {exc}")
    if positions != sorted(positions):
        fail(f"required order changed: {' -> '.join(needles)}")


def engine_lock_helpers(engine: str) -> bool:
    # SE4-P6 (2026-11-14): 0046 puts the engine lock behind helpers and delivers notifications outside it. Detected
    # from the tree (the helper definitions), as audit-patched-wine.sh does from the series; the two must agree.
    return ("static void media_engine_lock_common(" in engine
            and "static void media_engine_deliver_event(" in engine)


def require_order_alt(body: str, *needles) -> None:
    # Like require_order; a needle may be a tuple of alternatives, positioned at the earliest one that occurs.
    positions = []
    for needle in needles:
        alts = (needle,) if isinstance(needle, str) else needle
        found = [body.index(alt) for alt in alts if alt in body]
        if not found:
            fail(f"required ordering term is absent: {alts[0]}")
        positions.append(min(found))
    if positions != sorted(positions):
        fail(f"required order changed: {' -> '.join(n if isinstance(n, str) else n[0] for n in needles)}")


def autoplay_raises(autoplay: str) -> bool:
    # SE4-P19 (2026-12-08): a SetAutoPlay that raises a notification itself (C comments not counted) has 0122's deferred shape.
    # audit-patched-wine.sh declares the shape from the series (0122) and checks it against the tree; the two must agree.
    code = re.sub(r"/\*.*?\*/", " ", autoplay, flags=re.S)
    return re.search(r"\bIMFMediaEngineNotify_EventNotify\s*\(", code) is not None


def audit_autoplay_deferred(autoplay: str, text: str, seek_end_forms: bool = False) -> None:
    # SE4-P19 (0122, spec revision 4, 2026-12-09; revision 3's shape plus the error stop): SetAutoPlay(TRUE) starts without
    # calling Play(), raises its notifications with engine->cs released, and starts the session only after the last of them.
    # In order:
    #   first lock    the property; 0034's start condition (as carried in 0008) plus the AUTO_PLAY_STARTING guard; the guard
    #                 set and the source generation, error_code and extended_code taken; nothing else changes until
    #                 PURGEQUEUEDEVENTS has returned (I2);
    #   PURGEQUEUEDEVENTS;
    #   second lock   the guard cleared (I4); a stop on a shutdown or a requested playback; a replaced source as in Play()
    #                 (media_engine_play_continues(), its PLAY after the Leave, then a stop); a stop when not NETWORK_IDLE;
    #                 beside it, after the replaced-source branch (set_source() resets both codes), a stop when error_code
    #                 or extended_code differs from the value taken (an MEError handled during PURGEQUEUEDEVENTS leaves the
    #                 network state IDLE); Play()'s state change, with its start recorded and not made;
    #   PLAY          right after the Leave;
    #   recheck       shutdown, generation, playback_requested, PAUSED (a failure stops everything after it); WAITING only while
    #                 WAITING is still set (I3);
    #   final lock    only when a start is due: the same recheck (no WAITING test), then Play()'s branch rules, which start (I1).
    # No raise and no return with engine->cs held (I6). Checked on the setter's code (C comments removed, whitespace runs
    # folded to one space), which must be straight-line code with if/else only, so that its text order is its order of
    # execution. Defined only for a tree without 0046's lock helpers (SE4-P18 dropped 0046; SE4-P14 to SE4-P17 carry it).
    # seek_end_forms (audit-patched-wine.sh, for the SE4-P20 release series on GE-Proton11-19 only): the series stops the session at
    # a seek to the end and adds to both rechecks that no such seek has ended the run since: `ended_runs`, declared 0 and taken
    # once, right after Play()'s `engine->playback_requested = TRUE;` under the second lock; the final recheck adds
    # `&& engine->ended_runs == ended_runs`, WAITING's `|| engine->ended_runs != ended_runs`. Off, every check runs exactly as before.
    if engine_lock_helpers(text):
        fail("deferred autoplay (0122) is not defined for a series with 0046's lock helpers")
    code = re.sub(r"\s+", " ", re.sub(r"/\*.*?\*/", " ", autoplay, flags=re.S))
    enter, leave = "EnterCriticalSection(&engine->cs);", "LeaveCriticalSection(&engine->cs);"
    stop = f"{leave} return S_OK; }}"
    flag = "media_engine_set_flag(engine, FLAGS_ENGINE_AUTO_PLAY, autoplay);"
    guard = "FLAGS_ENGINE_AUTO_PLAY_STARTING"
    start_0034 = ("if (autoplay && !(engine->flags & FLAGS_ENGINE_SHUT_DOWN) "
                  "&& engine->network_state == MF_MEDIA_ENGINE_NETWORK_IDLE && !engine->playback_requested")
    start_condition = f"{start_0034} && !(engine->flags & {guard}))"
    recheck = ("media_engine_source_is_current(engine, generation) && engine->playback_requested "
               "&& !(engine->flags & FLAGS_ENGINE_PAUSED)")
    waiting_recheck = ("if (!media_engine_source_is_current(engine, generation) || !engine->playback_requested "
                       "|| (engine->flags & FLAGS_ENGINE_PAUSED)) {")
    ended_capture = ()
    if seek_end_forms:
        recheck += " && engine->ended_runs == ended_runs"
        waiting_recheck = waiting_recheck[:-len(") {")] + " || engine->ended_runs != ended_runs) {"
        ended_capture = ("ended_runs = engine->ended_runs;",)
    start_call = "media_engine_start_playback(engine);"

    def raise_of(event: str) -> str:
        return f"IMFMediaEngineNotify_EventNotify(engine->callback, MF_MEDIA_ENGINE_EVENT_{event}, 0, 0);"

    def depth_at(position: int) -> int:
        # engine->cs depth at a position, through the if/else blocks: a block that ends in a return does not fall through, so
        # the depth after it is the depth before it.
        depth, blocks = 0, []
        for token in re.finditer(r"EnterCriticalSection\(&engine->cs\);|LeaveCriticalSection\(&engine->cs\);|[{}]"
                                 r"|\breturn\b[^;]*;", code[:position]):
            if token.group() == enter:
                depth += 1
            elif token.group() == leave:
                depth -= 1
                if depth < 0:
                    fail("deferred autoplay leaves engine->cs without holding it")
            elif token.group() == "{":
                blocks.append(depth)
            elif token.group() == "}":
                outer = blocks.pop()
                if re.search(r"[;{}] return\b[^;]*; $", code[:token.start()]):
                    depth = outer
            elif depth:
                fail("deferred autoplay returns with engine->cs held")
        return depth

    def expect(at: int, label: str, *steps: str) -> int:
        # The steps must come next, in order, separated by single spaces; returns the position after the last.
        sequence = " ".join(steps)
        if code[at:at + len(sequence)] != sequence:
            fail(f"deferred autoplay: {label}")
        return at + len(sequence) + 1

    # 1. No Play(), no other engine method, no raise through a helper; straight-line code.
    if re.search(r"\b(?:IMFMediaEngine(?:Ex)?_Play|media_engine_Play)\s*\(", code):
        fail("deferred autoplay calls Play() from the setter")
    if re.search(r"\bIMFMediaEngine(?:Ex)?_\w+\s*\(|\bmedia_engine_notify_live_event\s*\(", code):
        fail("deferred autoplay calls an engine method or raises through a helper")
    if re.search(r"\bIMFMediaSession_\w+\s*\(", code):
        fail("deferred autoplay calls the media session itself (its start is media_engine_start_playback())")
    if re.search(r"\b(?:goto|while|for|do|switch)\b", code):
        fail("deferred autoplay must be straight-line code (if/else only)")
    raises = [(m.start(), m.group(1)) for m in re.finditer(
        r"IMFMediaEngineNotify_EventNotify\(engine->callback, MF_MEDIA_ENGINE_EVENT_(\w+), 0, 0\);", code)]
    starts = [m.start() for m in re.finditer(re.escape(start_call), code)]
    # 2. I1: no Start before a raise.
    if raises and any(position < raises[-1][0] for position in starts):
        fail("deferred autoplay starts the session before a raise")
    # 3. The raises: PURGEQUEUEDEVENTS, then a replaced source's PLAY, then PLAY, then WAITING.
    if ([event for _, event in raises] != ["PURGEQUEUEDEVENTS", "PLAY", "PLAY", "WAITING"]
            or len(re.findall(r"\bIMFMediaEngineNotify_EventNotify\s*\(", code)) != 4):
        fail("deferred autoplay must raise exactly PURGEQUEUEDEVENTS, then PLAY (a replaced source's), then PLAY, then WAITING")
    (purge, _), (play_replaced, _), (play, _), (waiting, _) = raises
    # 4. The property, stored once, before any raise.
    if code.count(flag) != 1 or len(re.findall(r"\bFLAGS_ENGINE_AUTO_PLAY\b", code)) != 1:
        fail("deferred autoplay must store the property exactly once")
    if code.index(flag) > purge:
        fail("deferred autoplay stores the property after a raise")
    # 5. I6: no raise and no return with engine->cs held; the lock is balanced.
    for position, event in raises:
        if depth_at(position):
            fail(f"deferred autoplay raises {event} with engine->cs held")
    if depth_at(len(code)):
        fail("deferred autoplay leaves engine->cs unbalanced")
    # 6. I4: the start condition is 0034's with the guard as its only addition.
    if code.count(start_condition) != 1:
        if code.count(start_0034 + ")") == 1:
            fail(f"deferred autoplay's start condition does not test the {guard} guard")
        fail("deferred autoplay changed the start condition (0034's, as carried in 0008, plus the guard)")
    # 7. I2: until PURGEQUEUEDEVENTS has returned, the property and the guard are the only changes.
    before = code[code.index("{"):purge]
    for mask, value in re.findall(r"media_engine_set_flag\(engine, ([^;]*?), (\w+)\);", before):
        if (mask, value) not in (("FLAGS_ENGINE_AUTO_PLAY", "autoplay"), (guard, "TRUE")):
            fail(f"deferred autoplay changes {mask} before its PURGEQUEUEDEVENTS has returned")
    for field in re.findall(r"(engine->[\w.>\[\]-]+?) ?(?:[-+*/%&|^]|<<|>>)?=(?!=)|(?:\+\+|--) ?(engine->[\w.>-]+)"
                            r"|(engine->[\w.>-]+) ?(?:\+\+|--)", before):
        fail(f"deferred autoplay changes {next(f for f in field if f)} before its PURGEQUEUEDEVENTS has returned")
    for call in re.findall(r"\b(media_engine_(?!set_flag\b|source_is_current\b)\w+|IMF(?!MediaEngineNotify_EventNotify\b)\w+_\w+)"
                           r" ?\(", before):
        fail(f"deferred autoplay calls {call}() before its PURGEQUEUEDEVENTS has returned")
    # 8. The first lock: the property first, then the start condition, whose block sets the guard and takes the generation.
    first = code.find(enter)
    at = expect(first, "the first lock must store the property, then test the start condition", enter, flag, start_condition, "{")
    block = code[at:code.find("}", at)]
    if (f"media_engine_set_flag(engine, {guard}, TRUE);" not in block
            or "generation = engine->source_generation;" not in block or code.find(leave, at) > purge):
        fail("deferred autoplay must set the guard and take the source generation under the first lock")
    # Revision 4: the error codes are taken there, once, and nowhere else (the locals' declarations aside).
    codes = ("error_code = engine->error_code;", "extended_code = engine->extended_code;")
    if (any(capture not in block for capture in codes)
            or re.findall(r"(?<![\w>.])(error_code|extended_code) = ([^;]*);", code)
            != [("error_code", "MF_MEDIA_ENGINE_ERR_NOERROR"), ("extended_code", "S_OK"),
                ("error_code", "engine->error_code"), ("extended_code", "engine->extended_code")]):
        fail("deferred autoplay must take error_code and extended_code once, under the first lock, for its error stop")
    expect(code.find(leave, at), "the first lock must end, and a setter that does not start must return, before "
           "PURGEQUEUEDEVENTS", leave, "if (!autoplay_start) return S_OK;", raise_of("PURGEQUEUEDEVENTS"))
    # 9. I1: one Start, under the final lock, inside its recheck, after a due start; Play()'s branch rules.
    if len(starts) != 1:
        fail("deferred autoplay must start the session at exactly one place")
    final = code.rfind(enter, 0, starts[0])
    if final < waiting or depth_at(starts[0]) != 1:
        fail("deferred autoplay starts the session outside its final lock")
    if not code.startswith(f"{enter} if ({recheck}) {{", final):
        fail("deferred autoplay starts the session without its recheck under engine->cs")
    if not code[:final].endswith("if (!start) return S_OK; "):
        fail("deferred autoplay takes its final lock without a due start")
    expect(final, "the final lock must apply Play()'s branch rules to the state then", enter, f"if ({recheck}) {{",
           "if (engine->flags & (FLAGS_ENGINE_SEEKING | FLAGS_ENGINE_PAUSE_PENDING))",
           "media_engine_set_flag(engine, FLAGS_ENGINE_PLAY_PENDING, TRUE);",
           "else if (!(engine->flags & (FLAGS_ENGINE_SOURCE_PENDING | FLAGS_ENGINE_SCRUBBING))) {",
           "if (engine->presentation.generation == engine->source_generation)", start_call, "}",
           "else media_engine_set_flag(engine, FLAGS_ENGINE_PLAY_PENDING, TRUE);", "}", leave, "return S_OK; } ")
    # 10. I3: WAITING after its recheck under engine->cs; a failure stops; WAITING only while the engine still waits.
    recheck_waiting = code.rfind(enter, play, waiting)
    if recheck_waiting < 0:
        fail("deferred autoplay raises WAITING without its recheck under engine->cs")
    at = expect(recheck_waiting, "WAITING's recheck must stop on a shutdown, a replaced source, a playback no longer requested "
                "or a pause", enter, waiting_recheck, stop)
    if not code.startswith("notify_waiting = !is_live && (engine->flags & FLAGS_ENGINE_WAITING);", at):
        if code.startswith("notify_waiting = ", at) and "FLAGS_ENGINE_WAITING" not in code[at:code.find(";", at)]:
            fail("deferred autoplay's WAITING recheck does not test that the engine still waits (FLAGS_ENGINE_WAITING)")
        fail("deferred autoplay's WAITING recheck must take notify_waiting from is_live and FLAGS_ENGINE_WAITING")
    end = expect(at, "WAITING must be raised only when its recheck holds",
                 "notify_waiting = !is_live && (engine->flags & FLAGS_ENGINE_WAITING);", leave, "if (notify_waiting)",
                 raise_of("WAITING")) - 1
    if end != waiting + len(raise_of("WAITING")):
        fail("deferred autoplay raises WAITING whether or not its recheck holds")
    # 11. The second lock, after PURGEQUEUEDEVENTS: the guard cleared, the stops, a replaced source, Play()'s state change.
    #     Revision 4: the error stop exists, and comes after the replaced-source branch (set_source() resets both codes).
    error_stop = "if (engine->error_code != error_code || engine->extended_code != extended_code) {"
    replaced = "if (!media_engine_play_continues(engine, generation)) {"
    if code.count(error_stop) != 1:
        fail("deferred autoplay's second lock must stop when error_code or extended_code differs from the value taken under "
             "the first lock (an error reported during PURGEQUEUEDEVENTS leaves the network state IDLE)")
    if replaced in code and code.index(error_stop) < code.index(replaced):
        fail("deferred autoplay tests the error codes before its replaced-source branch (set_source() resets them)")
    at = expect(code.find(enter, purge), "the second lock must clear the guard, then stop on a shutdown or a requested playback",
                enter, f"media_engine_set_flag(engine, {guard}, FALSE);",
                "if ((engine->flags & FLAGS_ENGINE_SHUT_DOWN) || engine->playback_requested) {", stop)
    at = expect(at, "a replaced source must be handled as in Play(), its PLAY decided under the lock and raised after the Leave",
                "if (!media_engine_play_continues(engine, generation)) {",
                "notify_play = !(engine->flags & (FLAGS_ENGINE_SHUT_DOWN | FLAGS_ENGINE_WAITING));", leave,
                "if (notify_play)", raise_of("PLAY"), "return S_OK; }")
    if at - 1 - len("return S_OK; }") - 1 - len(raise_of("PLAY")) != play_replaced:
        fail("deferred autoplay raises a replaced source's PLAY outside that path")
    at = expect(at, "the second lock must stop when the network state is no longer NETWORK_IDLE",
                "if (engine->network_state != MF_MEDIA_ENGINE_NETWORK_IDLE) {", stop)
    at = expect(at, "the second lock must stop, right after the NETWORK_IDLE stop, when error_code or extended_code differs "
                "from the value taken under the first lock", error_stop, stop)
    at = expect(at, "the second lock must make Play()'s state change, with its start recorded and not made, and raise PLAY "
                "right after the Leave", "engine->playback_requested = TRUE;", *ended_capture,
                "if (!(engine->flags & FLAGS_ENGINE_WAITING)) {",
                "notify_play = TRUE;", "media_engine_set_flag(engine, FLAGS_ENGINE_PAUSED | FLAGS_ENGINE_IS_ENDED, FALSE);",
                "if (engine->flags & (FLAGS_ENGINE_SEEKING | FLAGS_ENGINE_PAUSE_PENDING))",
                "media_engine_set_flag(engine, FLAGS_ENGINE_PLAY_PENDING, TRUE);",
                "else if (!(engine->flags & (FLAGS_ENGINE_SOURCE_PENDING | FLAGS_ENGINE_SCRUBBING)))",
                "start = engine->presentation.generation == engine->source_generation;",
                "else media_engine_set_flag(engine, FLAGS_ENGINE_PLAY_PENDING, TRUE);",
                "media_engine_set_flag(engine, FLAGS_ENGINE_WAITING, TRUE); }",
                "else if (engine->flags & FLAGS_ENGINE_PAUSE_PENDING)",
                "media_engine_set_flag(engine, FLAGS_ENGINE_PLAY_PENDING, TRUE);",
                "if (engine->presentation.source && SUCCEEDED(IMFMediaSource_GetCharacteristics(engine->presentation.source, "
                "&characteristics))) { is_live = !!(characteristics & MFMEDIASOURCE_IS_LIVE); }", leave, "if (notify_play)",
                raise_of("PLAY"))
    if at - 1 - len(raise_of("PLAY")) != play or code.rfind(enter, 0, waiting) != recheck_waiting \
            or code.find(enter, play) != recheck_waiting:
        fail("deferred autoplay must raise PLAY right after the second lock, then recheck before WAITING")
    if seek_end_forms and (re.findall(r"(?<![\w>.])ended_runs = ([^;]*);", code) != ["0", "engine->ended_runs"]
                           or code.count("unsigned int ended_runs = 0;") != 1):
        fail("deferred autoplay (seek-end forms) must declare ended_runs as 0 and take it once, from engine->ended_runs, "
             "with Play()'s state change under the second lock")
    # 12. The rechecks rely on media_engine_source_is_current() checking SHUT_DOWN and the generation; the guard is the
    #     setter's own flag bit.
    current = ("static BOOL media_engine_source_is_current(struct media_engine *engine, UINT64 generation) { return "
               "!(engine->flags & FLAGS_ENGINE_SHUT_DOWN) && generation == engine->source_generation; }")
    if current not in re.sub(r"\s+", " ", text):
        fail("media_engine_source_is_current() no longer checks SHUT_DOWN and the source generation")
    flags = dict(re.findall(r"\b(FLAGS_ENGINE_\w+) = (0x[0-9a-fA-F]+),", region(text, "enum media_engine_flags", "};")))
    if guard not in flags or list(flags.values()).count(flags[guard]) != 1:
        fail(f"the {guard} guard must be a flag bit of its own in enum media_engine_flags")
    # With seek_end_forms there is exactly one more use of the guard, a read in media_engine_plays()'s flag mask. SetAutoPlay stays
    # the only place that sets or clears it. Off, the count is checked exactly as before.
    plays_reads = 0
    if seek_end_forms:
        plays = region(text, "static BOOL media_engine_plays(struct media_engine *engine)\n{", "\n}\n")
        masks = [[term.strip() for term in mask.split("|")]
                 for mask in re.findall(r"!\(engine->flags & \(([^()]*)\)\)", re.sub(r"\s+", " ", plays))]
        if plays.count(guard) != 1 or [guard in mask for mask in masks].count(True) != 1 \
                or "media_engine_set_flag(" in plays:
            fail(f"the {guard} guard (seek-end forms) must be read exactly once, in media_engine_plays()'s flag mask")
        plays_reads = 1
    if text.count(guard) != 1 + autoplay.count(guard) + plays_reads:
        fail(f"the {guard} guard must be used by SetAutoPlay alone")


def audit_autoplay(autoplay: str, text: str, deferred: bool = False, seek_end_forms: bool = False) -> None:
    flag = "media_engine_set_flag(engine, FLAGS_ENGINE_AUTO_PLAY, autoplay);"
    require(autoplay, flag, "SetAutoPlay no longer stores the requested property")
    if "autoplay_armed" in text:
        fail("unreviewed pending-load autoplay intent was added")
    if deferred or autoplay_raises(autoplay):
        # SE4-P19: required when the series declares 0122 (--autoplay-deferred), and checked whenever the tree has the shape.
        audit_autoplay_deferred(autoplay, text, seek_end_forms)
        return
    if seek_end_forms:
        fail("the seek-end forms are defined for the deferred SetAutoPlay (0122) only")
    if "IMFMediaEngineEx_Play(iface)" not in autoplay:
        return  # Historical GE/A3.8/SE1 property-only setter remains accepted.

    # Optional module 0034 starts only an idle, live, not-already-requested
    # presentation. It must store the property before synchronous Play callbacks
    # so a nested setter is the latest intent, and propagate Play's HRESULT.
    guard = ("if (autoplay && !(engine->flags & FLAGS_ENGINE_SHUT_DOWN)\n"
             "            && engine->network_state == MF_MEDIA_ENGINE_NETWORK_IDLE\n"
             "            && !engine->playback_requested)\n"
             "        hr = IMFMediaEngineEx_Play(iface);")
    require(autoplay, "HRESULT hr = S_OK;", "ready-source autoplay has no success default")
    require(autoplay, guard, "ready-source autoplay lost its source/intent guards")
    if engine_lock_helpers(text):
        require_order_alt(autoplay, ("EnterCriticalSection(&engine->cs);", "media_engine_lock(engine, __func__);"),
                          flag, guard,
                          ("LeaveCriticalSection(&engine->cs);", "media_engine_unlock(engine);"), "return hr;")
    else:
        require_order(autoplay, "EnterCriticalSection(&engine->cs);", flag, guard,
                      "LeaveCriticalSection(&engine->cs);", "return hr;")
    if autoplay.count("media_engine_set_flag") != 1 or autoplay.count("IMFMediaEngineEx_Play") != 1:
        fail("ready-source autoplay repeats playback or overwrites a newer setter")


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("source_root", type=Path)
    parser.add_argument(
        "--diagnostic-contract",
        choices=("present", "absent"),
        required=True,
    )
    parser.add_argument(
        "--autoplay-deferred",
        action="store_true",
        help="the series declares 0122: require SetAutoPlay's deferred shape (spec revision 4: no Play(), raises with the "
        "lock released, the session started after the last raise, an error reported during PURGEQUEUEDEVENTS stops the start)",
    )
    parser.add_argument(
        "--seek-end-forms",
        action="store_true",
        help="the series stops the session at a seek to the end: SetAutoPlay's rechecks carry its ended_runs test",
    )
    args = parser.parse_args()

    source_root = args.source_root.resolve()
    source_path = source_root / "dlls" / "mfmediaengine" / "main.c"
    if not source_path.is_file():
        fail(f"missing source file: {source_path}")
    text = source_path.read_text(encoding="utf-8")

    events = region(text, "static HRESULT WINAPI media_engine_session_events_Invoke(",
                    "static const IMFAsyncCallbackVtbl media_engine_session_events_vtbl")
    rate = region(events, "case MESessionRateChanged:",
                  "case MESessionScrubSampleComplete:")
    paused = region(events, "case MESessionPaused:", "    }\n\nfailed:")
    play = region(text, "static HRESULT WINAPI media_engine_Play(",
                  "static HRESULT WINAPI media_engine_Pause(")
    pause = region(text, "static HRESULT WINAPI media_engine_Pause(",
                   "static BOOL WINAPI media_engine_GetMuted(")
    autoplay = region(text, "static HRESULT WINAPI media_engine_SetAutoPlay(",
                      "static BOOL WINAPI media_engine_GetLoop(")

    pending_clear = (
        "media_engine_set_flag(engine, "
        "FLAGS_ENGINE_PLAY_PENDING | FLAGS_ENGINE_WAITING, FALSE);"
    )

    require(pause, pending_clear,
            "Pause can leave stale waiting/play scheduling state")
    require_order(
        pause,
        "engine->playback_requested = FALSE;",
        pending_clear,
        "if (engine->flags & FLAGS_ENGINE_PAUSE_PENDING)",
    )
    require(paused, pending_clear,
            "pause completion can leave stale waiting/play scheduling state")
    require(rate, pending_clear,
            "rate completion can leave stale waiting/play scheduling state")
    # The snapshot and the rate restore each have two spellings, detected independently (a series may carry 0072
    # without 0062b), and the source must match one spelling of each completely.
    # Snapshot, P7 .. P9b: plain. SE4-P9 (0072): the event is classified first and a stale event (the pause of a
    # replaced source) owns no scrub: `stale = ...; if (stale && PAUSE_PENDING && playback_requested) {clear; break;}`
    # and `scrubbing = !stale && ...`.
    # Rate restore, P7 .. P9c: `if (scrubbing) media_engine_set_rate(...)`. SE4-P9 (0062b): the lock may be released for
    # the call, so `if (scrubbing && media_engine_set_rate(...) && (source or event no longer current)) break;`.
    plain_snapshot = "scrubbing = !!(engine->flags & FLAGS_ENGINE_SCRUBBING);"
    stale_snapshot = "scrubbing = !stale && !!(engine->flags & FLAGS_ENGINE_SCRUBBING);"
    if plain_snapshot in paused:
        snapshot = plain_snapshot
    elif stale_snapshot in paused:
        snapshot = stale_snapshot
        # The stale event's own early exit (it still completes a pending Pause of the new source, and nothing else)
        # comes first and is why the ordering below is taken from the snapshot on.
        require_order(
            paused,
            "stale = media_engine_session_event_is_stale(engine, event);",
            "if (stale && (engine->flags & FLAGS_ENGINE_PAUSE_PENDING) && engine->playback_requested)",
            "media_engine_set_flag(engine, FLAGS_ENGINE_PAUSE_PENDING, FALSE);",
            snapshot,
        )
    else:
        fail("pause completion does not snapshot scrub ownership")
    rate_restore_call = "if (scrubbing && media_engine_set_rate(engine, FALSE, engine->default_playback_rate)"
    if rate_restore_call in paused:
        rate_restore = rate_restore_call
        require(paused, "&& (!media_engine_source_is_current(engine, generation)",
                "rate restore does not re-check the source after the lock may have been released")
    else:
        rate_restore = "if (scrubbing)"
    require_order(
        paused[paused.index(snapshot):],
        snapshot,
        rate_restore,
        "if (engine->flags & FLAGS_ENGINE_PAUSE_PENDING)",
        "media_engine_set_flag(engine, FLAGS_ENGINE_PAUSE_PENDING, FALSE);",
        "if (!engine->playback_requested)",
    )
    if "else if (engine->flags & FLAGS_ENGINE_PAUSE_PENDING)" in paused:
        fail("pending pause is still skipped while scrubbing")
    require(paused, "else if (scrubbing)",
            "latest Play is not deferred to the scrub rate completion")
    require_order(
        paused,
        "else if (scrubbing)",
        "media_engine_set_flag(engine, FLAGS_ENGINE_PLAY_PENDING, TRUE);",
        "media_engine_set_flag(engine, FLAGS_ENGINE_PAUSED, FALSE);",
    )
    require(paused, "start_pending = TRUE;",
            "non-scrub Play-after-Pause cannot restart")

    require_order(
        rate,
        "media_engine_set_flag(engine, FLAGS_ENGINE_SCRUBBING, FALSE);",
        "if (!engine->playback_requested)",
        "else if (engine->flags & FLAGS_ENGINE_PAUSE_PENDING)",
        "else if (engine->flags & FLAGS_ENGINE_PLAY_PENDING)",
    )
    require(rate, "media_engine_start_playback(engine);",
            "rate completion has no guarded restart")
    q_clear = "media_engine_set_flag(engine, FLAGS_ENGINE_PAUSE_PENDING, FALSE);"
    if q_clear in rate:
        fail("rate completion clears a possibly newer pending pause")

    require(play, "engine->playback_requested = TRUE;",
            "Play does not record latest caller intent")
    audit_autoplay(autoplay, text, args.autoplay_deferred, args.seek_end_forms)

    trace_markers = (
        "call Play",
        "call Pause",
        "call SetAutoPlay",
        "event MESessionPaused",
        "event MESessionRateChanged",
    )
    if args.diagnostic_contract == "present":
        for marker in trace_markers:
            require(text, marker, f"bounded A3.8 transition trace lacks {marker}")
    else:
        # SE4-P6: 0046's comments mention "call Play()"; with its helpers present the markers are looked for in the
        # code and string literals only, not in C comments (they are TRACE strings, never comment text).
        scanned = re.sub(r"/\*.*?\*/", "", text, flags=re.S) if engine_lock_helpers(text) else text
        for marker in (
            "WINE_DECLARE_DEBUG_CHANNEL(avprostate);",
            "TRACE_(avprostate)",
            *trace_markers,
        ):
            if marker in scanned:
                fail(f"diagnostic-free source retains {marker}")

    print("media-engine pause/scrub source audit passed")


if __name__ == "__main__":
    main()
