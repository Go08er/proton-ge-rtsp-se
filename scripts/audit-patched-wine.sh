#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WINE_TREE=""
PATCH_SERIES=""
REQUIRE_ALPHA_SERIES=0
REQUIRE_A311_SERIES=0
REQUIRE_A312_SERIES=0

usage() {
  cat <<'EOF'
Usage: audit-patched-wine.sh --wine-tree DIR [--series FILE] [--require-alpha-series] [--require-a311-series] [--require-a312-series]

Audit a source-only GE Wine patch result. This does not compile or run Wine.
The command fails on patch rejects, a surviving WineGStreamer backend, or a
missing WineDMO media implementation. With --require-alpha-series, it also
requires the pinned transport, cancellation/deadline ordering, live
seekability, audio seek-timeline continuity, and WOW64 teardown corrections.
With --require-a311-series, it requires the A3.6 to A3.11 contracts: the
state-preserving SAR flush and first-start presentation-clock correction,
latest-intent pause/scrub reconciliation, current-generation pending
start-position ownership across running source replacement, MediaSession's
subscribed fresh-start path for an already-stopped replacement presentation,
and outgoing sinks detaching with the physical presentation clock stopped
before replacement sinks attach.
With --require-a312-series, it additionally requires deferred progressive-HTTP
Range failures to reach the current MediaEngine as errors rather than EOF.
Series-specific audits require --series. Every PCM/AVPro diagnostic symbol
and every bounded `rtspdrain` symbol must be absent from the Wine source. A
series that declares the PCM/AVPro diagnostic patch, the `rtspdrain` patch or
GE11-6's integration patch 0020 is refused: their audits were cut in SE4-P15.
Manual control-flow review and runtime tests are still required.
EOF
}

fail() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --wine-tree)
      [[ $# -ge 2 && -n "$2" ]] || fail "--wine-tree requires a directory"
      WINE_TREE="$2"
      shift 2
      ;;
    --series)
      [[ $# -ge 2 && -n "$2" ]] || fail "--series requires a file"
      PATCH_SERIES="$2"
      shift 2
      ;;
    --require-alpha-series)
      REQUIRE_ALPHA_SERIES=1
      shift
      ;;
    --require-a311-series)
      REQUIRE_A311_SERIES=1
      shift
      ;;
    --require-a312-series)
      REQUIRE_A312_SERIES=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      fail "unknown option: $1"
      ;;
  esac
done

[[ -n "$WINE_TREE" ]] || fail "--wine-tree is required"
[[ -d "$WINE_TREE" ]] || fail "missing Wine tree: $WINE_TREE"
[[ -f "$WINE_TREE/dlls/winedmo/media_source.c" ]] \
  || fail "missing WineDMO media source"
[[ -f "$WINE_TREE/dlls/winedmo/unix_demuxer.c" ]] \
  || fail "missing WineDMO FFmpeg demuxer"

SERIES_SPECIFIC=0
if [[ -n "$PATCH_SERIES" || "$REQUIRE_A311_SERIES" == 1 \
    || "$REQUIRE_A312_SERIES" == 1 ]]; then
  SERIES_SPECIFIC=1
fi

DIAGNOSTIC_SERIES=0
RTSP_DRAIN_SERIES=0
A320_SERIES=0
IMMEDIATE_SEEK_SERIES=0
HLS_PROBE_SERIES=0
LIVE_BUFFER_SERIES=0
EOS_DRAIN_SERIES=0
NATIVE_AUDIO_TIMELINE_SERIES=0
# SE4-P1 network contract: GE's protocol list for every HTTP(S)/HLS open and no
# URLMon/cache fallback or nested-request io_open hook. Selected only by a series
# that references the ge-proton11-12-se4-p1/ patch directory (the trailing slash
# keeps ge-proton11-12-se4-p1-r2 style names from matching by prefix).
SE4_NETWORK_CONTRACT=0
# SE4-P6 (2026-11-14): 0046 (mfmediaengine lock helpers) and 0048 (SAR driver calls outside the renderer lock)
# respell what some assertions below check. Both are derived from the series content; with a flag off every
# assertion runs exactly as before.
ENGINE_LOCK_HELPERS=0
SAR_UNLOCKED_DRIVER=0
# SE4-P19 (2026-12-08): 0122 makes SetAutoPlay(TRUE) start without calling Play() and raise its notifications after the engine
# lock is released; the pause/scrub audit then requires that deferred shape (--autoplay-deferred). Derived from the series
# content and checked against the tree, as 0046's switch is; with the flag off the audit runs exactly as before.
# Spec revision 3 (2026-12-08): the shape the option requires is revision 3's (audit.py, audit_autoplay_deferred: the session is
# started only after the last raise); the series declaration, the tree detection and their agreement check are unchanged.
# Spec revision 4 (2026-12-09): the shape adds revision 4's error stop (the error codes taken under the first lock and compared
# after the replaced-source branch); nothing here changes.
AUTOPLAY_DEFERRED=0
# SE4-P13 freeze (2026-11-28): 0107b lets a starved stream past the packet bound and charges MEDIA_SOURCE_QUEUED_PACKET_COST per
# queued packet against the byte bound (media_stream_starved(), media_source_charged_bytes()); 0112c then lets a starved
# stream past the byte bound too, but only on an input the demuxer reports finite (WINEDMO_DEMUXER_FLAG_FINITE). With them the
# queue-bound assertions take their forms: one row per flag, the last entry's first. A later rewrite adds its own flag here.
STARVED_READ_SERIES=0
FINITE_INPUT_SERIES=0
CLOSE_DELIMITED_SERIES=0
# The SE4-P20 release series for GE-Proton11-19 and SE4-P21's, which has the same patches and one more: the finished files are
# compared exactly with the series' own list of paths and SHA-256 values.
# For these series alone, that comparison takes the place of eight source checks which look for the wording of older code:
#   1-3. the source parts of test_frame_tick.py, test_recovery_seek.py and test_seek_failure.py (their models still run)
#   4.   the inline check of the asynchronous HTTP open and VOD seek repairs
#   5.   tests/progressive-http-vod/audit.py
#   6-7. tests/source-replacement-lifecycle/audit.py and audit_a310.py (the model still runs)
#   8.   tests/network-terminal-error/audit.py
# Their facts then say file_list. With the flag off every check runs exactly as before.
WINE_FILE_LIST=0
WINE_FILE_LIST_FILE="$ROOT_DIR/config/wine-files-ge-proton11-19-se4-p20.tsv"
# The same two series stop the session at a seek to the end. SetAutoPlay's two rechecks then also ask whether such a seek has ended
# the run since (ended_runs), and handle_ended()'s loop guard moves, unchanged, into media_engine_loops(). A3.8's audit and the loop
# guard check take these forms. Derived from the series and checked against the tree, as 0046's switch is.
SEEK_END_FORMS=0
seek_end_forms_arg=()
seek_end_forms_checked=0
if [[ "$SERIES_SPECIFIC" == 1 ]]; then
  [[ -n "$PATCH_SERIES" ]] \
    || fail "--series is required for a series-specific audit"
  PATCH_SERIES="$(realpath -e -- "$PATCH_SERIES")" \
    || fail "could not resolve patch series: $PATCH_SERIES"
  [[ -f "$PATCH_SERIES" && ! -L "$PATCH_SERIES" ]] \
    || fail "patch series is not a regular file: $PATCH_SERIES"
  python3 "$ROOT_DIR/scripts/audit-wine-added-files.py" \
    --wine-tree "$WINE_TREE" --series "$PATCH_SERIES" --patch-root "$ROOT_DIR/patches"
  if grep -q '^ge-proton11-19-se4-p20/' "$PATCH_SERIES"; then
    WINE_FILE_LIST=1
    if grep -q '^ge-proton11-19-se4-p21/' "$PATCH_SERIES"; then
      WINE_FILE_LIST_FILE="$ROOT_DIR/config/wine-files-ge-proton11-19-se4-p21.tsv"
    fi
    python3 "$ROOT_DIR/scripts/check-wine-file-list.py" --wine-tree "$WINE_TREE" --series "$PATCH_SERIES" \
      --patch-root "$ROOT_DIR/patches" --list "$WINE_FILE_LIST_FILE" \
      || fail "the prepared Wine files differ from the exact list of this series"
  fi
  # The tree must carry all three forms exactly when the series declares them, so that the series key and the tree can never
  # diverge. The first is in winedmo: a Start dropped at shutdown queues no error of its own.
  if grep -Eq '^ge-proton11-19-se4-p20/0133-winedmo-[^/]*\.patch$' "$PATCH_SERIES" \
      && grep -Eq '^ge-proton11-19-se4-p20/0138-mfmediaengine-[^/]*\.patch$' "$PATCH_SERIES"; then
    SEEK_END_FORMS=1
    seek_end_forms_arg=(--seek-end-forms)
  fi
  seek_end_forms_in_tree=0
  if grep -Fq 'if (!error_queued && source->state != SOURCE_SHUTDOWN)' "$WINE_TREE/dlls/winedmo/media_source.c" \
      && grep -Fq '&& !(engine->flags & FLAGS_ENGINE_PAUSED) && engine->ended_runs == ended_runs)' \
      "$WINE_TREE/dlls/mfmediaengine/main.c" \
      && grep -Fq 'static BOOL media_engine_loops(const struct media_engine *engine)' "$WINE_TREE/dlls/mfmediaengine/main.c"; then
    seek_end_forms_in_tree=1
  fi
  [[ "$seek_end_forms_in_tree" == "$SEEK_END_FORMS" ]] \
    || fail "the series (0133 and 0138 of the GE-Proton11-19 series declared: $SEEK_END_FORMS) and the prepared Wine source (the three forms present: $seek_end_forms_in_tree) disagree"
  DIAGNOSTIC_SERIES="$(
    awk '
      /^[[:space:]]*($|#)/ { next }
      NF != 1 { exit 2 }
      {
        count = split($1, component, "/")
        if (component[count] == "0012-mf-session-trace-selected-audio-payloads.patch")
          diagnostic++
      }
      END {
        if (diagnostic > 1) exit 3
        print diagnostic + 0
      }
    ' "$PATCH_SERIES"
  )" || fail "patch series is malformed or declares the diagnostic more than once"
  [[ "$DIAGNOSTIC_SERIES" == 0 || "$DIAGNOSTIC_SERIES" == 1 ]] \
    || fail "could not classify the diagnostic patch declaration"
  RTSP_DRAIN_SERIES="$(
    awk '
      /^[[:space:]]*($|#)/ { next }
      NF != 1 { exit 2 }
      {
        count = split($1, component, "/")
        if (component[count] == "0019-winedmo-trace-bounded-rtsp-drain-state.patch")
          diagnostic++
      }
      END {
        if (diagnostic > 1) exit 3
        print diagnostic + 0
      }
    ' "$PATCH_SERIES"
  )" || fail "patch series is malformed or declares rtspdrain more than once"
  [[ "$RTSP_DRAIN_SERIES" == 0 || "$RTSP_DRAIN_SERIES" == 1 ]] \
    || fail "could not classify the rtspdrain patch declaration"
  # SE4-P15: the audits of the PCM/AVPro diagnostic (0012), the rtspdrain diagnostic (0019) and GE11-6's integration (0020) were
  # cut. No current series declares them; a series that does is refused rather than audited with less.
  [[ "$DIAGNOSTIC_SERIES" == 0 ]] \
    || fail "the series declares the PCM/AVPro diagnostic patch, whose audit was cut in SE4-P15"
  [[ "$RTSP_DRAIN_SERIES" == 0 ]] \
    || fail "the series declares the rtspdrain diagnostic patch, whose audit was cut in SE4-P15"
  if grep -q '^ge-proton11-6/0020-quiet-ge-media-diagnostics\.patch$' "$PATCH_SERIES"; then
    fail "the series declares GE11-6's integration patch 0020, whose audit was cut in SE4-P15"
  fi
  if grep -Fxq -e 'proposed/0058-mfmediaengine-share-immediate-seek-policy.patch' \
      -e 'ge-proton11-9-se2-p22/0008-mfmediaengine-retain-control-intent-and-buffering-events.patch' \
      -e 'ge-proton11-9-se2-p23/0008-mfmediaengine-retain-control-intent-and-buffering-events.patch' \
      -e 'ge-proton11-9-se2-p24/0008-mfmediaengine-retain-control-intent-and-buffering-events.patch' \
      -e 'ge-proton11-11-se3-p1/0008-mfmediaengine-retain-control-intent-and-buffering-events.patch' \
      -e 'ge-proton11-11-se3-p2/0008-mfmediaengine-retain-control-intent-and-buffering-events.patch' \
      -e 'ge-proton11-11-se3-p3/0008-mfmediaengine-retain-control-intent-and-buffering-events.patch' \
      -e 'ge-proton11-11-se3-p4/0008-mfmediaengine-retain-control-intent-and-buffering-events.patch' \
      -e 'ge-proton11-11-se3-p5/0008-mfmediaengine-retain-control-intent-and-buffering-events.patch' \
      -e 'ge-proton11-11-se3-p6/0008-mfmediaengine-retain-control-intent-and-buffering-events.patch' \
      -e 'ge-proton11-11-se3-p7/0008-mfmediaengine-retain-control-intent-and-buffering-events.patch' \
      -e 'ge-proton11-11-se3-p8/0008-mfmediaengine-retain-control-intent-and-buffering-events.patch' \
      -e 'ge-proton11-11-se3-p9/0008-mfmediaengine-retain-control-intent-and-buffering-events.patch' \
      -e 'ge-proton11-12-se4-p1/0008-mfmediaengine-retain-control-intent-and-buffering-events.patch' \
      -e 'ge-proton11-12-se4-p2/0008-mfmediaengine-retain-control-intent-and-buffering-events.patch' \
      -e 'ge-proton11-12-se4-p3/0008-mfmediaengine-retain-control-intent-and-buffering-events.patch' \
      -e 'ge-proton11-12-se4-p4/0008-mfmediaengine-retain-control-intent-and-buffering-events.patch' \
      -e 'ge-proton11-12-se4-p6/0008-mfmediaengine-retain-control-intent-and-buffering-events.patch' \
      -e 'ge-proton11-12-se4-p7/0008-mfmediaengine-retain-control-intent-and-buffering-events.patch' \
      -e 'ge-proton11-12-se4-p8/0008-mfmediaengine-retain-control-intent-and-buffering-events.patch' \
      -e 'ge-proton11-12-se4-p9/0008-mfmediaengine-retain-control-intent-and-buffering-events.patch' \
      -e 'ge-proton11-12-se4-p10/0008-mfmediaengine-retain-control-intent-and-buffering-events.patch' \
      -e 'ge-proton11-12-se4-p12/0008-mfmediaengine-retain-control-intent-and-buffering-events.patch' \
      -e 'ge-proton11-14-se4-p13/0008-mfmediaengine-retain-control-intent-and-buffering-events.patch' \
      -e 'ge-proton11-16-se4-p14/0008-mfmediaengine-retain-control-intent-and-buffering-events.patch' \
      -e 'ge-proton11-16-se4-p15/0008-mfmediaengine-retain-control-intent-and-buffering-events.patch' \
      -e 'ge-proton11-16-se4-p16/0008-mfmediaengine-retain-control-intent-and-buffering-events.patch' \
      -e 'ge-proton11-16-se4-p17/0008-mfmediaengine-retain-control-intent-and-buffering-events.patch' \
      -e 'ge-proton11-16-se4-p18/0008-mfmediaengine-retain-control-intent-and-buffering-events.patch' \
      -e 'ge-proton11-16-se4-p19/0008-mfmediaengine-retain-control-intent-and-buffering-events.patch' \
      -e 'ge-proton11-18-se4-p20/0008-mfmediaengine-retain-control-intent-and-buffering-events.patch' \
      -e 'ge-proton11-9-se2-p21/0008-mfmediaengine-retain-control-intent-and-buffering-events.patch' \
      -e 'ge-proton11-9-se2-p20/0008-mfmediaengine-retain-control-intent-and-buffering-events.patch' "$PATCH_SERIES"; then
    IMMEDIATE_SEEK_SERIES=1
  fi
  if grep -Fxq 'proposed/0059-winedmo-probe-site-specific-hls-paths.patch' "$PATCH_SERIES"; then
    HLS_PROBE_SERIES=1
  fi
  if grep -Fxq -e 'work/p19-block9-revised-20260927/live/release.patch' \
      -e 'ge-proton11-7-se2-p19b/0078-winedmo-adapt-live-buffer-target.patch' \
      -e 'ge-proton11-9-se2-p22/0002-winedmo-retain-generation-queues-and-adaptive-buffer.patch' \
      -e 'ge-proton11-9-se2-p23/0002-winedmo-retain-generation-queues-and-adaptive-buffer.patch' \
      -e 'ge-proton11-9-se2-p24/0002-winedmo-retain-generation-queues-and-adaptive-buffer.patch' \
      -e 'ge-proton11-11-se3-p1/0002-winedmo-retain-generation-queues-and-adaptive-buffer.patch' \
      -e 'ge-proton11-11-se3-p2/0002-winedmo-retain-generation-queues-and-adaptive-buffer.patch' \
      -e 'ge-proton11-11-se3-p3/0002-winedmo-retain-generation-queues-and-adaptive-buffer.patch' \
      -e 'ge-proton11-11-se3-p4/0002-winedmo-retain-generation-queues-and-adaptive-buffer.patch' \
      -e 'ge-proton11-11-se3-p5/0002-winedmo-retain-generation-queues-and-adaptive-buffer.patch' \
      -e 'ge-proton11-11-se3-p6/0002-winedmo-retain-generation-queues-and-adaptive-buffer.patch' \
      -e 'ge-proton11-11-se3-p7/0002-winedmo-retain-generation-queues-and-adaptive-buffer.patch' \
      -e 'ge-proton11-11-se3-p8/0002-winedmo-retain-generation-queues-and-adaptive-buffer.patch' \
      -e 'ge-proton11-11-se3-p9/0002-winedmo-retain-generation-queues-and-adaptive-buffer.patch' \
      -e 'ge-proton11-12-se4-p1/0002-winedmo-retain-generation-queues-and-adaptive-buffer.patch' \
      -e 'ge-proton11-12-se4-p2/0002-winedmo-retain-generation-queues-and-adaptive-buffer.patch' \
      -e 'ge-proton11-12-se4-p3/0002-winedmo-retain-generation-queues-and-adaptive-buffer.patch' \
      -e 'ge-proton11-12-se4-p4/0002-winedmo-retain-generation-queues-and-adaptive-buffer.patch' \
      -e 'ge-proton11-12-se4-p6/0002-winedmo-retain-generation-queues-and-adaptive-buffer.patch' \
      -e 'ge-proton11-12-se4-p7/0002-winedmo-retain-generation-queues-and-adaptive-buffer.patch' \
      -e 'ge-proton11-12-se4-p8/0002-winedmo-retain-generation-queues-and-adaptive-buffer.patch' \
      -e 'ge-proton11-12-se4-p9/0002-winedmo-retain-generation-queues-and-adaptive-buffer.patch' \
      -e 'ge-proton11-12-se4-p10/0002-winedmo-retain-generation-queues-and-adaptive-buffer.patch' \
      -e 'ge-proton11-12-se4-p12/0002-winedmo-retain-generation-queues-and-adaptive-buffer.patch' \
      -e 'ge-proton11-14-se4-p13/0002-winedmo-retain-generation-queues-and-adaptive-buffer.patch' \
      -e 'ge-proton11-16-se4-p14/0002-winedmo-retain-generation-queues-and-adaptive-buffer.patch' \
      -e 'ge-proton11-16-se4-p15/0002-winedmo-retain-generation-queues-and-adaptive-buffer.patch' \
      -e 'ge-proton11-16-se4-p16/0002-winedmo-retain-generation-queues-and-adaptive-buffer.patch' \
      -e 'ge-proton11-16-se4-p17/0002-winedmo-retain-generation-queues-and-adaptive-buffer.patch' \
      -e 'ge-proton11-16-se4-p18/0002-winedmo-retain-generation-queues-and-adaptive-buffer.patch' \
      -e 'ge-proton11-16-se4-p19/0002-winedmo-retain-generation-queues-and-adaptive-buffer.patch' \
      -e 'ge-proton11-18-se4-p20/0002-winedmo-retain-generation-queues-and-adaptive-buffer.patch' \
      -e 'ge-proton11-9-se2-p21/0002-winedmo-retain-generation-queues-and-adaptive-buffer.patch' \
      -e 'ge-proton11-9-se2-p20/0002-winedmo-retain-generation-queues-and-adaptive-buffer.patch' "$PATCH_SERIES"; then
    LIVE_BUFFER_SERIES=1
  fi
  if grep -Fxq -e 'work/p19-autonomous-20260926/d-tail-fix/v1/D-tail-queued-eos.patch' \
      -e 'ge-proton11-7-se2-p19b/0075-mfsrcsnk-drain-queued-tail-before-eos.patch' \
      -e 'ge-proton11-9-se2-p22/0010-mfsrcsnk-retain-source-origin-and-queued-tail-drain.patch' \
      -e 'ge-proton11-9-se2-p23/0010-mfsrcsnk-retain-source-origin-and-queued-tail-drain.patch' \
      -e 'ge-proton11-9-se2-p24/0010-mfsrcsnk-retain-source-origin-and-queued-tail-drain.patch' \
      -e 'ge-proton11-11-se3-p1/0010-mfsrcsnk-retain-source-origin-and-queued-tail-drain.patch' \
      -e 'ge-proton11-11-se3-p2/0010-mfsrcsnk-retain-source-origin-and-queued-tail-drain.patch' \
      -e 'ge-proton11-11-se3-p3/0010-mfsrcsnk-retain-source-origin-and-queued-tail-drain.patch' \
      -e 'ge-proton11-11-se3-p4/0010-mfsrcsnk-retain-source-origin-and-queued-tail-drain.patch' \
      -e 'ge-proton11-11-se3-p5/0010-mfsrcsnk-retain-source-origin-and-queued-tail-drain.patch' \
      -e 'ge-proton11-11-se3-p6/0010-mfsrcsnk-retain-source-origin-and-queued-tail-drain.patch' \
      -e 'ge-proton11-11-se3-p7/0010-mfsrcsnk-retain-source-origin-and-queued-tail-drain.patch' \
      -e 'ge-proton11-11-se3-p8/0010-mfsrcsnk-retain-source-origin-and-queued-tail-drain.patch' \
      -e 'ge-proton11-11-se3-p9/0010-mfsrcsnk-retain-source-origin-and-queued-tail-drain.patch' \
      -e 'ge-proton11-12-se4-p1/0010-mfsrcsnk-retain-source-origin-and-queued-tail-drain.patch' \
      -e 'ge-proton11-12-se4-p2/0010-mfsrcsnk-retain-source-origin-and-queued-tail-drain.patch' \
      -e 'ge-proton11-12-se4-p3/0010-mfsrcsnk-retain-source-origin-and-queued-tail-drain.patch' \
      -e 'ge-proton11-12-se4-p4/0010-mfsrcsnk-retain-source-origin-and-queued-tail-drain.patch' \
      -e 'ge-proton11-12-se4-p6/0010-mfsrcsnk-retain-source-origin-and-queued-tail-drain.patch' \
      -e 'ge-proton11-12-se4-p7/0010-mfsrcsnk-retain-source-origin-and-queued-tail-drain.patch' \
      -e 'ge-proton11-12-se4-p8/0010-mfsrcsnk-retain-source-origin-and-queued-tail-drain.patch' \
      -e 'ge-proton11-12-se4-p9/0010-mfsrcsnk-retain-source-origin-and-queued-tail-drain.patch' \
      -e 'ge-proton11-12-se4-p10/0010-mfsrcsnk-retain-source-origin-and-queued-tail-drain.patch' \
      -e 'ge-proton11-12-se4-p12/0010-mfsrcsnk-retain-source-origin-and-queued-tail-drain.patch' \
      -e 'ge-proton11-14-se4-p13/0010-mfsrcsnk-retain-source-origin-and-queued-tail-drain.patch' \
      -e 'ge-proton11-16-se4-p14/0010-mfsrcsnk-retain-source-origin-and-queued-tail-drain.patch' \
      -e 'ge-proton11-16-se4-p15/0010-mfsrcsnk-retain-source-origin-and-queued-tail-drain.patch' \
      -e 'ge-proton11-16-se4-p16/0010-mfsrcsnk-retain-source-origin-and-queued-tail-drain.patch' \
      -e 'ge-proton11-16-se4-p17/0010-mfsrcsnk-retain-source-origin-and-queued-tail-drain.patch' \
      -e 'ge-proton11-16-se4-p18/0010-mfsrcsnk-retain-source-origin-and-queued-tail-drain.patch' \
      -e 'ge-proton11-16-se4-p19/0010-mfsrcsnk-retain-source-origin-and-queued-tail-drain.patch' \
      -e 'ge-proton11-18-se4-p20/0010-mfsrcsnk-retain-source-origin-and-queued-tail-drain.patch' \
      -e 'ge-proton11-9-se2-p21/0010-mfsrcsnk-retain-source-origin-and-queued-tail-drain.patch' \
      -e 'ge-proton11-9-se2-p20/0010-mfsrcsnk-retain-source-origin-and-queued-tail-drain.patch' "$PATCH_SERIES"; then
    EOS_DRAIN_SERIES=1
  fi
  if grep -Fxq -e 'work/p19-decoder-decision-20260926/decoder/decoder-source.patch' \
      -e 'ge-proton11-7-se2-p19b/0070-winedmo-preserve-decoder-demux-coordinate.patch' \
      -e 'ge-proton11-9-se2-p22/0003-winedmo-retain-native-decoder-coordinates-and-parser-drain.patch' \
      -e 'ge-proton11-9-se2-p23/0003-winedmo-retain-native-decoder-coordinates-and-parser-drain.patch' \
      -e 'ge-proton11-9-se2-p24/0003-winedmo-retain-native-decoder-coordinates-and-parser-drain.patch' \
      -e 'ge-proton11-11-se3-p1/0003-winedmo-retain-native-decoder-coordinates-and-parser-drain.patch' \
      -e 'ge-proton11-11-se3-p2/0003-winedmo-retain-native-decoder-coordinates-and-parser-drain.patch' \
      -e 'ge-proton11-11-se3-p3/0003-winedmo-retain-native-decoder-coordinates-and-parser-drain.patch' \
      -e 'ge-proton11-11-se3-p4/0003-winedmo-retain-native-decoder-coordinates-and-parser-drain.patch' \
      -e 'ge-proton11-11-se3-p5/0003-winedmo-retain-native-decoder-coordinates-and-parser-drain.patch' \
      -e 'ge-proton11-11-se3-p6/0003-winedmo-retain-native-decoder-coordinates-and-parser-drain.patch' \
      -e 'ge-proton11-11-se3-p7/0003-winedmo-retain-native-decoder-coordinates-and-parser-drain.patch' \
      -e 'ge-proton11-11-se3-p8/0003-winedmo-retain-native-decoder-coordinates-and-parser-drain.patch' \
      -e 'ge-proton11-11-se3-p9/0003-winedmo-retain-native-decoder-coordinates-and-parser-drain.patch' \
      -e 'ge-proton11-12-se4-p1/0003-winedmo-retain-native-decoder-coordinates-and-parser-drain.patch' \
      -e 'ge-proton11-12-se4-p2/0003-winedmo-retain-native-decoder-coordinates-and-parser-drain.patch' \
      -e 'ge-proton11-12-se4-p3/0003-winedmo-retain-native-decoder-coordinates-and-parser-drain.patch' \
      -e 'ge-proton11-12-se4-p4/0003-winedmo-retain-native-decoder-coordinates-and-parser-drain.patch' \
      -e 'ge-proton11-12-se4-p6/0003-winedmo-retain-native-decoder-coordinates-and-parser-drain.patch' \
      -e 'ge-proton11-12-se4-p7/0003-winedmo-retain-native-decoder-coordinates-and-parser-drain.patch' \
      -e 'ge-proton11-12-se4-p8/0003-winedmo-retain-native-decoder-coordinates-and-parser-drain.patch' \
      -e 'ge-proton11-12-se4-p9/0003-winedmo-retain-native-decoder-coordinates-and-parser-drain.patch' \
      -e 'ge-proton11-12-se4-p10/0003-winedmo-retain-native-decoder-coordinates-and-parser-drain.patch' \
      -e 'ge-proton11-12-se4-p12/0003-winedmo-retain-native-decoder-coordinates-and-parser-drain.patch' \
      -e 'ge-proton11-14-se4-p13/0003-winedmo-retain-native-decoder-coordinates-and-parser-drain.patch' \
      -e 'ge-proton11-16-se4-p14/0003-winedmo-retain-native-decoder-coordinates-and-parser-drain.patch' \
      -e 'ge-proton11-16-se4-p15/0003-winedmo-retain-native-decoder-coordinates-and-parser-drain.patch' \
      -e 'ge-proton11-16-se4-p16/0003-winedmo-retain-native-decoder-coordinates-and-parser-drain.patch' \
      -e 'ge-proton11-16-se4-p17/0003-winedmo-retain-native-decoder-coordinates-and-parser-drain.patch' \
      -e 'ge-proton11-16-se4-p18/0003-winedmo-retain-native-decoder-coordinates-and-parser-drain.patch' \
      -e 'ge-proton11-16-se4-p19/0003-winedmo-retain-native-decoder-coordinates-and-parser-drain.patch' \
      -e 'ge-proton11-18-se4-p20/0003-winedmo-retain-native-decoder-coordinates-and-parser-drain.patch' \
      -e 'ge-proton11-9-se2-p21/0003-winedmo-retain-native-decoder-coordinates-and-parser-drain.patch' \
      -e 'ge-proton11-9-se2-p20/0003-winedmo-retain-native-decoder-coordinates-and-parser-drain.patch' "$PATCH_SERIES"; then
    NATIVE_AUDIO_TIMELINE_SERIES=1
  fi
fi

mapfile -t REJECTS < <(
  find "$WINE_TREE" -path '*/.git' -prune -o -type f -name '*.rej' -print \
    | LC_ALL=C sort
)
if [[ ${#REJECTS[@]} -gt 0 ]]; then
  printf 'Patch rejects remain:\n' >&2
  printf '  %s\n' "${REJECTS[@]}" >&2
  fail "patched Wine tree is not reviewable"
fi

if [[ -d "$WINE_TREE/dlls/winegstreamer" ]] \
    && find "$WINE_TREE/dlls/winegstreamer" -type f \
      ! -name '*.orig' ! -name '*.rej' -print -quit | grep -q .; then
  fail "WineGStreamer source files survived the no-GStreamer media transition"
fi

has_pattern() {
  local pattern="$1"
  shift
  rg -q -- "$pattern" "$@" 2>/dev/null
}

fact() {
  local name="$1"
  local value="$2"
  printf '%s\t%s\n' "$name" "$value"
}

if [[ "$SERIES_SPECIFIC" == 1 ]]; then
  if [[ "$WINE_FILE_LIST" == 1 ]]; then
    fact wine_file_list_audit passed
  fi
  if [[ "$DIAGNOSTIC_SERIES" == 0 ]]; then
    diagnostic_files=(
      "$WINE_TREE/dlls/mf/session.c"
      "$WINE_TREE/dlls/mfmediaengine/main.c"
    )
    for diagnostic_file in "${diagnostic_files[@]}"; do
      [[ -f "$diagnostic_file" ]] \
        || fail "missing diagnostic-audit source file: $diagnostic_file"
    done
    set +e
    diagnostic_hits="$(
      rg -n -e 'avprostate|pcmprobe|pcm_probe_|PCM_PROBE_' \
        "${diagnostic_files[@]}" 2>&1
    )"
    diagnostic_status=$?
    set -e
    case "$diagnostic_status" in
      1) ;;
      0)
        printf '%s\n' "$diagnostic_hits" >&2
        fail "diagnostic-free series left PCM/AVPro diagnostic symbols in Wine"
        ;;
      *)
        printf '%s\n' "$diagnostic_hits" >&2
        fail "could not audit diagnostic-symbol absence"
        ;;
    esac
    fact diagnostic_patch_declared no
    fact diagnostic_source_absence passed
  fi
  if [[ "$RTSP_DRAIN_SERIES" == 0 ]]; then
    if rg -n -e 'rtspdrain|drain_diag_' \
        "$WINE_TREE/dlls/winedmo/media_source.c" >/dev/null; then
      fail "series without Patch 0019 left rtspdrain symbols in Wine"
    fi
    fact rtsp_drain_diagnostic_declared no
    fact rtsp_drain_diagnostic_source_absence passed
  fi
  if grep -Fxq -e 'ge-proton11-6-a320/0022-mfmediaengine-preserve-selected-frame-tick-result.patch' \
      -e 'ge-proton11-9-se2-p22/0009-mfmediaengine-retain-render-clock-frame-demand.patch' \
      -e 'ge-proton11-9-se2-p23/0009-mfmediaengine-retain-render-clock-frame-demand.patch' \
      -e 'ge-proton11-9-se2-p24/0009-mfmediaengine-retain-render-clock-frame-demand.patch' \
      -e 'ge-proton11-11-se3-p1/0009-mfmediaengine-retain-render-clock-frame-demand.patch' \
      -e 'ge-proton11-11-se3-p2/0009-mfmediaengine-retain-render-clock-frame-demand.patch' \
      -e 'ge-proton11-11-se3-p3/0009-mfmediaengine-retain-render-clock-frame-demand.patch' \
      -e 'ge-proton11-11-se3-p4/0009-mfmediaengine-retain-render-clock-frame-demand.patch' \
      -e 'ge-proton11-11-se3-p5/0009-mfmediaengine-retain-render-clock-frame-demand.patch' \
      -e 'ge-proton11-11-se3-p6/0009-mfmediaengine-retain-render-clock-frame-demand.patch' \
      -e 'ge-proton11-11-se3-p7/0009-mfmediaengine-retain-render-clock-frame-demand.patch' \
      -e 'ge-proton11-11-se3-p8/0009-mfmediaengine-retain-render-clock-frame-demand.patch' \
      -e 'ge-proton11-11-se3-p9/0009-mfmediaengine-retain-render-clock-frame-demand.patch' \
      -e 'ge-proton11-12-se4-p1/0009-mfmediaengine-retain-render-clock-frame-demand.patch' \
      -e 'ge-proton11-12-se4-p2/0009-mfmediaengine-retain-render-clock-frame-demand.patch' \
      -e 'ge-proton11-12-se4-p3/0009-mfmediaengine-retain-render-clock-frame-demand.patch' \
      -e 'ge-proton11-12-se4-p4/0009-mfmediaengine-retain-render-clock-frame-demand.patch' \
      -e 'ge-proton11-12-se4-p6/0009-mfmediaengine-retain-render-clock-frame-demand.patch' \
      -e 'ge-proton11-12-se4-p7/0009-mfmediaengine-retain-render-clock-frame-demand.patch' \
      -e 'ge-proton11-12-se4-p8/0009-mfmediaengine-retain-render-clock-frame-demand.patch' \
      -e 'ge-proton11-12-se4-p9/0009-mfmediaengine-retain-render-clock-frame-demand.patch' \
      -e 'ge-proton11-12-se4-p10/0009-mfmediaengine-retain-render-clock-frame-demand.patch' \
      -e 'ge-proton11-12-se4-p12/0009-mfmediaengine-retain-render-clock-frame-demand.patch' \
      -e 'ge-proton11-14-se4-p13/0009-mfmediaengine-retain-render-clock-frame-demand.patch' \
      -e 'ge-proton11-16-se4-p14/0009-mfmediaengine-retain-render-clock-frame-demand.patch' \
      -e 'ge-proton11-16-se4-p15/0009-mfmediaengine-retain-render-clock-frame-demand.patch' \
      -e 'ge-proton11-16-se4-p16/0009-mfmediaengine-retain-render-clock-frame-demand.patch' \
      -e 'ge-proton11-16-se4-p17/0009-mfmediaengine-retain-render-clock-frame-demand.patch' \
      -e 'ge-proton11-16-se4-p18/0009-mfmediaengine-retain-render-clock-frame-demand.patch' \
      -e 'ge-proton11-16-se4-p19/0009-mfmediaengine-retain-render-clock-frame-demand.patch' \
      -e 'ge-proton11-18-se4-p20/0009-mfmediaengine-retain-render-clock-frame-demand.patch' \
      -e 'ge-proton11-9-se2-p21/0009-mfmediaengine-retain-render-clock-frame-demand.patch' \
      -e 'ge-proton11-9-se2-p20/0009-mfmediaengine-retain-render-clock-frame-demand.patch' "$PATCH_SERIES"; then
    A320_SERIES=1
    python3 "$ROOT_DIR/tests/vod-control/test_seek_restart.py" --wine-tree "$WINE_TREE" >/dev/null
    source_tree_arg=(--wine-tree "$WINE_TREE")
    if [[ "$WINE_FILE_LIST" == 1 ]]; then source_tree_arg=(); fi
    for test in vod-control/test_frame_tick vod-control/test_recovery_seek network-terminal-error/test_seek_failure; do
      python3 "$ROOT_DIR/tests/$test.py" "${source_tree_arg[@]}" >/dev/null
    done
    if [[ "$WINE_FILE_LIST" == 1 ]]; then
      fact a320_seek_restart_source_contract passed
      fact a320_seek_frame_models passed
      fact a320_seek_frame_source_contracts file_list
    else
      fact a320_seek_frame_source_contracts passed
    fi
  fi
  if grep -q '^ge-proton11-12-se4-p1/' "$PATCH_SERIES"; then
    SE4_NETWORK_CONTRACT=1
  fi
  # SE4-P2 (2026-11-10): the same network contract for the SE4-P2 patch directory (SE4-P1 + 0043).
  if grep -q '^ge-proton11-12-se4-p2/' "$PATCH_SERIES"; then
    SE4_NETWORK_CONTRACT=1
  fi
  # SE4-P3 (2026-11-11): the same network contract for the SE4-P3 patch directory (SE4-P2 + 0044).
  if grep -q '^ge-proton11-12-se4-p3/' "$PATCH_SERIES"; then
    SE4_NETWORK_CONTRACT=1
  fi
  # SE4-P4 (2026-11-12): the same network contract for the SE4-P4 patch directory (Wine series = SE4-P3's).
  if grep -q '^ge-proton11-12-se4-p4/' "$PATCH_SERIES"; then
    SE4_NETWORK_CONTRACT=1
  fi
  # SE4-P6 (2026-11-14): the same network contract for the SE4-P6 patch directory (Wine series = SE4-P4's + 0046 + 0048).
  if grep -q '^ge-proton11-12-se4-p6/' "$PATCH_SERIES"; then
    SE4_NETWORK_CONTRACT=1
  fi
  # SE4-P7 (2026-11-19): the same network contract for the SE4-P7 patch directory (Wine series = SE4-P6's; dual DXVK carries no Wine patch).
  if grep -q '^ge-proton11-12-se4-p7/' "$PATCH_SERIES"; then
    SE4_NETWORK_CONTRACT=1
  fi
  # SE4-P8 (2026-11-20): the same network contract for the SE4-P8 patch directory (Wine series = SE4-P7's + any of 0049-0052).
  if grep -q '^ge-proton11-12-se4-p8/' "$PATCH_SERIES"; then
    SE4_NETWORK_CONTRACT=1
  fi
  # SE4-P9 (2026-11-21): the same network contract for the SE4-P9 patch directory (Wine series = SE4-P7's + the P9 series: 0049-0057, 0059-0068 as final).
  if grep -q '^ge-proton11-12-se4-p9/' "$PATCH_SERIES"; then
    SE4_NETWORK_CONTRACT=1
  fi
  # SE4-P10 (2026-11-23): the same network contract for the SE4-P10 patch directory (Wine series = SE4-P7's + the P10 series).
  if grep -q '^ge-proton11-12-se4-p10/' "$PATCH_SERIES"; then
    SE4_NETWORK_CONTRACT=1
  fi
  # SE4-P12 to SE4-P20: the same network contract for their patch directories (Wine series = SE4-P7's + the series; one test
  # since SE4-P15 commit A).
  if grep -Eq '^ge-proton11-(12-se4-p12|14-se4-p13|16-se4-p14|16-se4-p15|16-se4-p16|16-se4-p17|16-se4-p18|16-se4-p19|18-se4-p20)/' "$PATCH_SERIES"; then
    SE4_NETWORK_CONTRACT=1
  fi
  if grep -Eq '(^|/)0046-mfmediaengine-never-call-the-application-with-the-engine-lock-held\.patch$' "$PATCH_SERIES"; then
    ENGINE_LOCK_HELPERS=1
  fi
  if grep -Eq '(^|/)0048-mf-never-hold-the-audio-renderer-lock-across-audio-driver-calls\.patch$' "$PATCH_SERIES"; then
    SAR_UNLOCKED_DRIVER=1
  fi
  # The tests/*/audit.py scripts derive the same switch from the tree (0046's helper definitions in main.c);
  # the two must agree, so that the series flag and the tree detection can never diverge.
  engine_helpers_in_tree=0
  if grep -Fq 'static void media_engine_lock_common(' "$WINE_TREE/dlls/mfmediaengine/main.c" \
      && grep -Fq 'static void media_engine_deliver_event(' "$WINE_TREE/dlls/mfmediaengine/main.c"; then
    engine_helpers_in_tree=1
  fi
  [[ "$engine_helpers_in_tree" == "$ENGINE_LOCK_HELPERS" ]] \
    || fail "the series (0046 declared: $ENGINE_LOCK_HELPERS) and the prepared mfmediaengine source (lock helpers present: $engine_helpers_in_tree) disagree"
  if grep -Eq '(^|/)0122-mfmediaengine-raise-the-autoplay-notifications-after-the-lock-is-released\.patch$' "$PATCH_SERIES"; then
    AUTOPLAY_DEFERRED=1
  fi
  # The pause/scrub audit takes the shape from the tree too (a SetAutoPlay that raises a notification); the two must agree.
  autoplay_setter=$(sed -n '/^static HRESULT WINAPI media_engine_SetAutoPlay(/,/^static BOOL WINAPI media_engine_GetLoop(/p' \
    "$WINE_TREE/dlls/mfmediaengine/main.c" 2>/dev/null || true)
  autoplay_deferred_in_tree=0
  if [[ "$autoplay_setter" == *'IMFMediaEngineNotify_EventNotify('* ]]; then
    autoplay_deferred_in_tree=1
  fi
  [[ "$autoplay_deferred_in_tree" == "$AUTOPLAY_DEFERRED" ]] \
    || fail "the series (0122 declared: $AUTOPLAY_DEFERRED) and the prepared mfmediaengine source (SetAutoPlay raises notifications: $autoplay_deferred_in_tree) disagree"
  if grep -Eq '(^|/)0107b-winedmo-keep-reading-while-a-sample-request-waits-on-an-empty-stream\.patch$' "$PATCH_SERIES"; then
    STARVED_READ_SERIES=1
  fi
  # As for 0046: the series flag and the tree (both 0107b helpers defined) must agree.
  starved_helpers_in_tree=0
  if grep -Fq 'static BOOL media_stream_starved(struct media_stream *stream)' "$WINE_TREE/dlls/winedmo/media_source.c" \
      && grep -Fq 'static UINT64 media_source_charged_bytes(UINT64 bytes, UINT64 packets, BOOL starved)' "$WINE_TREE/dlls/winedmo/media_source.c"; then
    starved_helpers_in_tree=1
  fi
  [[ "$starved_helpers_in_tree" == "$STARVED_READ_SERIES" ]] \
    || fail "the series (0107b declared: $STARVED_READ_SERIES) and the prepared winedmo source (starved-read helpers present: $starved_helpers_in_tree) disagree"
  if grep -Eq '(^|/)0112c-winedmo-read-on-while-starved-only-from-an-input-known-to-end\.patch$' "$PATCH_SERIES"; then
    FINITE_INPUT_SERIES=1
  fi
  # The same for 0112c: its demuxer flag and the source field it sets.
  finite_input_in_tree=0
  if grep -Fq '#define WINEDMO_DEMUXER_FLAG_FINITE   0x00000002' "$WINE_TREE/include/wine/winedmo.h" \
      && grep -Fq 'object->finite_input = !!(demuxer_flags & WINEDMO_DEMUXER_FLAG_FINITE);' "$WINE_TREE/dlls/winedmo/media_source.c"; then
    finite_input_in_tree=1
  fi
  [[ "$finite_input_in_tree" == "$FINITE_INPUT_SERIES" ]] \
    || fail "the series (0112c declared: $FINITE_INPUT_SERIES) and the prepared winedmo source (finite-input flag present: $finite_input_in_tree) disagree"
  if grep -Eq '(^|/)0113-winedmo-end-a-close-delimited-http-response-at-its-orderly-close\.patch$' "$PATCH_SERIES"; then
    CLOSE_DELIMITED_SERIES=1
  fi
  # The same for 0113 (F2(a)): its option probe in the demuxer.
  close_delimited_in_tree=0
  if grep -Fq 'static BOOL http_has_close_delimited_eof(void)' "$WINE_TREE/dlls/winedmo/unix_demuxer.c"; then
    close_delimited_in_tree=1
  fi
  [[ "$close_delimited_in_tree" == "$CLOSE_DELIMITED_SERIES" ]] \
    || fail "the series (0113 declared: $CLOSE_DELIMITED_SERIES) and the prepared winedmo source (close-delimited EOF probe present: $close_delimited_in_tree) disagree"
  if rg -q '^ge-proton11-6-a32[12]/0005-winedmo-stream-progressive-http-vod\.patch$' "$PATCH_SERIES"; then
    python3 "$ROOT_DIR/tests/progressive-http-vod/test_http_user_agent.py" --wine-tree "$WINE_TREE" >/dev/null
    fact a321_http_user_agent_source_contract passed
  fi
  if rg -q '^ge-proton11-6-a322/0005-winedmo-stream-progressive-http-vod\.patch$' "$PATCH_SERIES"; then
    python3 "$ROOT_DIR/tests/progressive-http-vod/test_hls_segment_policy.py" --wine-tree "$WINE_TREE" >/dev/null
    fact a322_hls_segment_policy_source_contract passed
  fi
  if rg -q '^ge-proton11-6-a322-r2/0025-winedmo-normalize-hls-vod-timeline\.patch$' "$PATCH_SERIES"; then
    python3 "$ROOT_DIR/tests/progressive-http-vod/test_hls_timeline.py" --wine-tree "$WINE_TREE" >/dev/null
    fact a322_hls_timeline_source_contract passed
  fi
  if rg -q '^ge-proton11-6-a323/0026-mf-replenish-output-buffers-after-preroll\.patch$' "$PATCH_SERIES"; then
    python3 "$ROOT_DIR/tests/vod-control/test_preroll_buffers.py" --wine-tree "$WINE_TREE" >/dev/null
    fact a323_preroll_output_buffer_source_contract passed
  fi
fi

bool_fact() {
  local name="$1"
  local pattern="$2"
  shift 2
  if has_pattern "$pattern" "$@"; then
    fact "$name" yes
  else
    fact "$name" no
  fi
}

bool_fact source_demux_thread 'source_demux_thread' \
  "$WINE_TREE/dlls/winedmo/media_source.c"
bool_fact directshow_demux_thread 'dmo_demux_thread' \
  "$WINE_TREE/dlls/winedmo/winedmo_quartz_parser.c"
bool_fact source_reader_io_queue 'MFASYNC_CALLBACK_QUEUE_IO' \
  "$WINE_TREE/dlls/mfreadwrite/reader.c"
bool_fact source_reader_serial_queue 'MFAllocateSerialWorkQueue' \
  "$WINE_TREE/dlls/mfreadwrite/reader.c"
bool_fact direct_hls_url 'is_http_hls_url' \
  "$WINE_TREE/dlls/winedmo/unix_demuxer.c"
bool_fact rtsp_registry_scheme 'rtsp:' \
  "$WINE_TREE/dlls/winedmo/winedmo.rgs"
if has_pattern 'rtspt:' "$WINE_TREE/dlls/winedmo/winedmo.rgs"; then
  RTSPT_REGISTRY=yes
else
  RTSPT_REGISTRY=no
fi
if has_pattern 'rtspt:' "$WINE_TREE/dlls/winedmo/unix_demuxer.c"; then
  RTSPT_DEMUXER=yes
else
  RTSPT_DEMUXER=no
fi
fact rtspt_registry_scheme "$RTSPT_REGISTRY"
fact rtspt_demuxer_handling "$RTSPT_DEMUXER"
if [[ "$RTSPT_REGISTRY" == yes && "$RTSPT_DEMUXER" == yes ]]; then
  fact rtspt_complete_hint yes
else
  fact rtspt_complete_hint no
fi
bool_fact ffmpeg_interrupt_callback_assignment \
  'interrupt_callback([.]callback)?[[:space:]]*=' \
  "$WINE_TREE/dlls/winedmo"
bool_fact rtsp_timeout_dictionary_option \
  'av_dict_set(_int)?[[:space:]]*\([^,]+,[[:space:]]*"timeout"' \
  "$WINE_TREE/dlls/winedmo"
bool_fact ffmpeg_unseekable_flag_propagation 'AVFMTCTX_UNSEEKABLE' \
  "$WINE_TREE/dlls/winedmo"
bool_fact conditional_mf_seek_capability_hint \
  '(seekable|can_seek).*MFMEDIASOURCE_CAN_SEEK|MFMEDIASOURCE_CAN_SEEK.*(seekable|can_seek)' \
  "$WINE_TREE/dlls/winedmo"
bool_fact direct_rtsp_url_path 'get_rtsp_url_kind' \
  "$WINE_TREE/dlls/winedmo/unix_demuxer.c"
bool_fact rtsp_tcp_alias_path 'DIRECT_NETWORK_RTSP_TCP' \
  "$WINE_TREE/dlls/winedmo/unix_demuxer.c"
bool_fact demuxer_cancellation_api 'winedmo_demuxer_set_cancelled' \
  "$WINE_TREE/dlls/winedmo/main.c" "$WINE_TREE/dlls/winedmo/media_source.c"
bool_fact atomic_interrupt_cancellation \
  '__atomic_load_n[[:space:]]*\([[:space:]]*&demuxer->cancelled' \
  "$WINE_TREE/dlls/winedmo/unix_demuxer.c"
bool_fact rtsp_open_deadline 'RTSP_OPEN_TIMEOUT_US' \
  "$WINE_TREE/dlls/winedmo/unix_demuxer.c"
bool_fact rtsp_io_deadline 'RTSP_IO_TIMEOUT_US' \
  "$WINE_TREE/dlls/winedmo/unix_demuxer.c"
bool_fact hls_io_deadline 'HLS_IO_TIMEOUT_US' \
  "$WINE_TREE/dlls/winedmo/unix_demuxer.c"
bool_fact demuxer_seekability_query 'winedmo_demuxer_get_flags' \
  "$WINE_TREE/dlls/winedmo/main.c" "$WINE_TREE/dlls/winedmo/media_source.c"
bool_fact stale_inflight_packet_discard \
  'read_epoch != media_source_get_demux_transition' \
  "$WINE_TREE/dlls/winedmo/media_source.c"
bool_fact demux_transition_epoch 'demux_transition_epoch' \
  "$WINE_TREE/dlls/winedmo/media_source.c"
bool_fact multithreaded_sample_request_queue \
  'MFAllocateWorkQueueEx\(MF_MULTITHREADED_WORKQUEUE' \
  "$WINE_TREE/dlls/winedmo/media_source.c"
bool_fact per_stream_fifo_sample_worker 'sample_worker_pending' \
  "$WINE_TREE/dlls/winedmo/media_source.c"
bool_fact sample_request_generation_guard 'request_generation' \
  "$WINE_TREE/dlls/winedmo/media_source.c"
bool_fact counted_source_work_items 'pending_work_items' \
  "$WINE_TREE/dlls/winedmo/media_source.c"
bool_fact one_shot_stream_eos 'eos_sent' \
  "$WINE_TREE/dlls/winedmo/media_source.c"
bool_fact aggregate_emergency_queue_bound \
  'queued_packets >= MEDIA_SOURCE_EMERGENCY_QUEUED_PACKETS' \
  "$WINE_TREE/dlls/winedmo/media_source.c"
bool_fact simple_buffer_overflow_guard 'SIZE_MAX - header_size' \
  "$WINE_TREE/dlls/winedmo/media_source.c"
bool_fact late_bytestream_buffer_ownership 'cb->buffer' \
  "$WINE_TREE/dlls/winedmo/media_source.c"
bool_fact bytestream_endread_in_callback \
  'cb->status = IMFByteStream_EndRead' \
  "$WINE_TREE/dlls/winedmo/media_source.c"
bool_fact source_load_generation 'source_generation' \
  "$WINE_TREE/dlls/mfmediaengine/main.c"
bool_fact playback_intent_tracking 'playback_requested' \
  "$WINE_TREE/dlls/mfmediaengine/main.c"
bool_fact seek_sink_demand_reprime 'session_flush_sinks' \
  "$WINE_TREE/dlls/mf/session.c"
bool_fact deferred_duplicate_seek_collapse \
  'fabs\(engine->deferred_seek - current_seek\) <= 0[.]001' \
  "$WINE_TREE/dlls/mfmediaengine/main.c"
bool_fact demux_stream_index_mapping 'media_source_find_stream' \
  "$WINE_TREE/dlls/winedmo/media_source.c"
if [[ "$SE4_NETWORK_CONTRACT" == 1 ]]; then
  # SE4-P1: every HTTP(S)/HLS URL goes straight to the direct FFmpeg open; the
  # URLMon fallback is gone, so HLS bypasses URLMon when none of its markers remain.
  if has_pattern 'FAILED\(hr = media_source_create\(context, \(IMFMediaSource \*\*\)&object\)\)' \
        "$WINE_TREE/dlls/winedmo/media_source.c" \
      && ! has_pattern 'URLOpenBlockingStreamW|cache_http_url|urlmon|media-route=urlmon-cache-fallback' \
        "$WINE_TREE/dlls/winedmo/media_source.c"; then
    fact hls_urlmon_bypass yes
  else
    fact hls_urlmon_bypass no
  fi
else
bool_fact hls_urlmon_bypass '!is_http_hls_url\(context->url\)' \
  "$WINE_TREE/dlls/winedmo/media_source.c"
fi
bool_fact case_insensitive_hls_classification 'strncasecmp.*[.]m3u8' \
  "$WINE_TREE/dlls/winedmo/unix_demuxer.c"
bool_fact hardened_custom_seek_origin 'whence &= ~AVSEEK_FORCE' \
  "$WINE_TREE/dlls/winedmo/unixlib.c"
bool_fact overflow_safe_seek_rescale \
  'av_rescale\([[:space:]]*params->timestamp,[[:space:]]*AV_TIME_BASE,[[:space:]]*10000000' \
  "$WINE_TREE/dlls/winedmo/unix_demuxer.c"
if has_pattern 'BOOL queued = FALSE' "$WINE_TREE/dlls/winedmo/media_source.c" \
    && has_pattern 'read_epoch == media_source_get_demux_transition' \
      "$WINE_TREE/dlls/winedmo/media_source.c" \
    && has_pattern 'if \(queued\)' "$WINE_TREE/dlls/winedmo/media_source.c"; then
  fact flush_safe_packet_queue_handoff yes
else
  fact flush_safe_packet_queue_handoff no
fi

if python3 "$ROOT_DIR/tests/network-terminal-error/seek_policy.py" \
    --wine-tree "$WINE_TREE" >/dev/null; then
  ALPHA_ORDERING=yes
else
  ALPHA_ORDERING=no
fi
fact cancellation_and_seek_ordering "$ALPHA_ORDERING"

if [[ "$WINE_FILE_LIST" == 1 ]]; then
  MEDIA_REGRESSION_FIXES=file_list
elif python3 - "$WINE_TREE/dlls/winedmo/media_source.c" \
    "$WINE_TREE/dlls/mfmediaengine/main.c" \
    "$WINE_TREE/dlls/winedmo/unix_demuxer.c" \
    "$WINE_TREE/dlls/winedmo/unixlib.c" \
    "$WINE_TREE/dlls/mf/session.c" \
    "$REQUIRE_A311_SERIES" \
    "$REQUIRE_A312_SERIES" \
    "$A320_SERIES" "$IMMEDIATE_SEEK_SERIES" "$HLS_PROBE_SERIES" \
    "$LIVE_BUFFER_SERIES" "$EOS_DRAIN_SERIES" "$SE4_NETWORK_CONTRACT" "$ENGINE_LOCK_HELPERS" "$STARVED_READ_SERIES" \
    "$FINITE_INPUT_SERIES" "$CLOSE_DELIMITED_SERIES" <<'PY'
from pathlib import Path
import sys

source = Path(sys.argv[1]).read_text()
engine = Path(sys.argv[2]).read_text()
demux = Path(sys.argv[3]).read_text()
unixlib = Path(sys.argv[4]).read_text()
session = Path(sys.argv[5]).read_text()
# SE4-P15: the A3.9 contracts follow from --require-a311-series or --require-a312-series (the a39/a310 flags and the rtspdrain
# branch were cut).
require_a39_series = any(value == "1" for value in sys.argv[6:8])
require_a312_series = sys.argv[7] == "1"
a320_series = sys.argv[8] == "1"
immediate_seek = sys.argv[9] == "1"
hls_probe = sys.argv[10] == "1"
live_buffer = sys.argv[11] == "1"
eos_drain = sys.argv[12] == "1"
se4_network = sys.argv[13] == "1"
engine_lock_helpers = sys.argv[14] == "1"
starved_read = sys.argv[15] == "1"
finite_input = sys.argv[16] == "1"
close_delimited = sys.argv[17] == "1"

def region(text, start, end):
    begin = text.index(start)
    finish = text.index(end, begin)
    return text[begin:finish]

def require_order(body, *needles):
    positions = [body.index(needle) for needle in needles]
    assert positions == sorted(positions)

def require_order_alt(body, *needles):
    # A needle may be a tuple of alternatives; its position is the earliest occurrence of any of them
    # (body.index's first-occurrence semantics). Used only with engine_lock_helpers.
    positions = []
    for needle in needles:
        alts = (needle,) if isinstance(needle, str) else needle
        found = [body.index(alt) for alt in alts if alt in body]
        assert found, alts
        positions.append(min(found))
    assert positions == sorted(positions)

# 0046 acquire/release spellings accepted with engine_lock_helpers (see the helper proofs below).
LOCK_ACQ = ("EnterCriticalSection(&engine->cs)", "media_engine_lock_wq(engine,", "media_engine_lock(engine,")
# SE4-P9 (0062b): the source-load callback acquires through media_engine_lock_load() (same lock, kept across its session calls);
# accepted by name only for the load handler, and only when the helper is proven below to go through media_engine_lock_common.
LOCK_ACQ_LOAD = LOCK_ACQ + (("media_engine_lock_load(engine,",) if "static void media_engine_lock_load(" in engine else ())
LOCK_REL = ("LeaveCriticalSection(&engine->cs)", "media_engine_unlock(engine)")
if engine_lock_helpers:
    # The helpers are what they claim: the acquire helpers enter the engine CS through media_engine_lock_common,
    # media_engine_unlock leaves it, and drop/retake are built on them.
    lock_common = region(engine, "static void media_engine_lock_common(", "static void media_engine_lock(")
    # (TryEnterCriticalSection alone is not an acquire: it contains the same text.)
    assert "EnterCriticalSection(&engine->cs)" in lock_common.replace("TryEnterCriticalSection", "")
    lock_app = region(engine, "static void media_engine_lock(", "static void media_engine_lock_wq(")
    assert "media_engine_lock_common(engine, site" in lock_app
    # 0062b adds media_engine_lock_load() after media_engine_lock_wq(): each helper is proven on its own region.
    lock_wq = region(engine, "static void media_engine_lock_wq(",
            "static void media_engine_lock_load(" if "static void media_engine_lock_load(" in engine
            else "static void media_engine_check_app_call(")
    assert "media_engine_lock_common(engine, site" in lock_wq
    # SE4-P9 (0075/0086): media_engine_lock_frame() follows media_engine_lock_load(); the load helper's region ends there.
    after_load = "static void media_engine_lock_frame(" if "static void media_engine_lock_frame(" in engine \
            else "static void media_engine_check_app_call("
    if "static void media_engine_lock_load(" in engine:
        lock_load = region(engine, "static void media_engine_lock_load(", after_load)
        assert "media_engine_lock_common(engine, site" in lock_load
    if "static void media_engine_lock_frame(" in engine:
        lock_frame = region(engine, "static void media_engine_lock_frame(", "static void media_engine_check_app_call(")
        assert "media_engine_lock_common(engine, site" in lock_frame
    unlock_body = region(engine, "static void media_engine_unlock(", "static BOOL media_engine_drop_lock(")
    assert "LeaveCriticalSection(&engine->cs)" in unlock_body
    drop_lock = region(engine, "static BOOL media_engine_drop_lock(", "static void media_engine_retake_lock(")
    assert "lock_depth != 1" in drop_lock and "media_engine_unlock(engine)" in drop_lock
    retake_lock = region(engine, "static void media_engine_retake_lock(", "/* Raises a notification")
    assert "media_engine_lock_common(engine, site" in retake_lock

begin = region(source, "static HRESULT WINAPI scheme_handler_BeginCreateObject",\
        "static HRESULT WINAPI scheme_handler_EndCreateObject")
callback = region(source, "static HRESULT WINAPI scheme_handler_callback_Invoke",\
        "static const IMFAsyncCallbackVtbl scheme_handler_callback_vtbl")
# SE4-P1 removes the URLMon cache fallback (cache_http_url) and media_source.c's
# own HLS classifier; their SE3-era assertions below are replaced, not weakened.
cache_http = None if se4_network else region(source, "static HRESULT cache_http_url",\
        "static HRESULT WINAPI scheme_handler_callback_Invoke")
queues = region(source, "static BOOL media_source_stream_queues_full",\
        "/* ========================================================================\n * source_async_command")
tokens = region(source, "static BOOL enqueue_token",\
        "/* ========================================================================\n * winedmo stream callbacks")
read_callback = region(source, "static HRESULT WINAPI winedmo_bytestream_read_cb_Invoke",\
        "static const IMFAsyncCallbackVtbl winedmo_bytestream_read_cb_vtbl")
read_helper = region(source, "static HRESULT winedmo_bytestream_read",\
        "static NTSTATUS CDECL source_stream_seek_cb")
submit = region(source, "static HRESULT source_submit_work_item",\
        "/* ========================================================================\n * async_commands_callback")
schedule = region(source, "static HRESULT schedule_sample_worker",\
        "static void flush_token_queue")
start = region(source, "static HRESULT media_source_start",\
        "/* ========================================================================\n * media_source_pause")
pause = region(source, "static HRESULT media_source_pause",\
        "static HRESULT media_source_stop")
stop = region(source, "static HRESULT media_source_stop",\
        "/* ========================================================================\n * media_stream_send_eos")
eos = region(source, "static HRESULT media_stream_send_eos",\
        "static HRESULT media_stream_send_sample")
wait = region(source, "static HRESULT wait_on_sample",\
        "/* ========================================================================\n * Demux thread")
invoke = region(source, "static HRESULT WINAPI source_async_commands_Invoke",\
        "static const IMFAsyncCallbackVtbl source_async_commands_callback_vtbl")
request_case = region(invoke, "case SOURCE_ASYNC_REQUEST_SAMPLE:", "            break;")
completion = invoke[invoke.index("LeaveCriticalSection(&source->cs)", invoke.index("switch (command->op)")):]
request = region(source, "static HRESULT WINAPI media_stream_RequestSample",\
        "static const IMFMediaStreamVtbl media_stream_vtbl")
create = region(source, "static HRESULT media_source_create",\
        "static HRESULT result_entry_create")
shutdown = region(source, "static HRESULT WINAPI media_source_Shutdown",\
        "static const IMFMediaSourceVtbl")
shutdown_active = shutdown[shutdown.index("source->state = SOURCE_SHUTDOWN"):]
load_end = region(engine, "static HRESULT media_engine_end_source_load",\
        "static void media_engine_discard_source_object")
load_invoke = region(engine, "static HRESULT WINAPI media_engine_load_handler_Invoke",\
        "static const IMFAsyncCallbackVtbl media_engine_load_handler_vtbl")
set_source = region(engine, "static HRESULT media_engine_set_source",\
        "static HRESULT WINAPI media_engine_SetSource")
clear_presentation = region(engine, "static void media_engine_clear_presentation",\
        "static void media_engine_clear_effects")
free_engine = region(engine, "static void free_media_engine",\
        "static ULONG WINAPI media_engine_Release")
# SE4-P9 (0062b): media_engine_start_playback() returns BOOL (the caller learns whether the engine lock was released);
# the region ends at its definition in either spelling.
topology = region(engine, "static HRESULT media_engine_create_topology",\
        "static BOOL media_engine_start_playback" if "static BOOL media_engine_start_playback" in engine \
        else "static void media_engine_start_playback")
topology_after_clear = topology[topology.index("media_engine_clear_presentation(engine)"):]
seekable = region(engine, "static HRESULT WINAPI media_engine_GetSeekable",\
        "static BOOL WINAPI media_engine_IsEnded")
set_time_ex = region(engine, "static HRESULT WINAPI media_engine_SetCurrentTimeEx",\
        "static HRESULT WINAPI media_engine_EnableTimeUpdateTimer")
if immediate_seek:
    set_current_helper = region(engine, "static HRESULT media_engine_set_current_time(struct media_engine *engine, double seektime)\n{",
            "static HRESULT WINAPI media_engine_SetCurrentTime")
    for obsolete in ("deferred_seek", "FLAGS_ENGINE_DEFERRED_SEEK", "FLAGS_ENGINE_SUPPRESS_INITIAL_SEEK", "FLAGS_ENGINE_SUPPRESS_SOURCE_SEEK"):
        assert obsolete not in engine
    assert "FLAGS_ENGINE_SOURCE_PENDING" in set_current_helper and "!engine->presentation.pd" in set_current_helper
else:
    defer_seek = region(engine, "static HRESULT media_engine_defer_current_time(struct media_engine *engine, double seektime)\n{",\
            "static HRESULT WINAPI media_engine_SetCurrentTime")
    schedule_seek = region(engine, "static HRESULT media_engine_schedule_deferred_seek(struct media_engine *engine, DWORD delay)\n{",\
            "static ULONG WINAPI media_engine_deferred_seek_callback_AddRef")
    deferred_callback = region(engine, "static HRESULT WINAPI media_engine_deferred_seek_callback_Invoke",\
            "static const IMFAsyncCallbackVtbl media_engine_deferred_seek_callback_vtbl")
    flush_deferred = region(engine, "static HRESULT media_engine_flush_deferred_seek(struct media_engine *engine)\n{",\
            "static HRESULT media_engine_schedule_deferred_seek")
    set_current_helper = region(engine, "static HRESULT media_engine_set_current_time(struct media_engine *engine, double seektime)\n{",\
            "static HRESULT media_engine_flush_deferred_seek")
inflight_seek = region(set_current_helper, "if (engine->flags & FLAGS_ENGINE_SEEKING)",\
        "position.vt = VT_I8")
session_restart = region(session, "static void session_flush_sinks",\
        "static void session_flush_nodes")
session_source_state = region(session, "static void session_set_source_object_state",\
        "static void session_set_sink_stream_state")
session_request = region(session, "static void session_request_sample(struct media_session *session, IMFStreamSink *sink_stream)\n{",\
        "static void session_deliver_sample")
hls_wide = None if se4_network else region(source, "static BOOL is_http_hls_url",\
        "static HRESULT WINAPI scheme_handler_callback_Invoke")
hls_unix = region(demux, "static BOOL is_http_hls_url",\
        "enum direct_network_url")

assert "URLOpenBlockingStreamW" not in begin
assert "CreateStreamOnHGlobal" in begin
assert "IMFByteStream_Release(bytestream)" in begin
if se4_network:
    for gone in ("cache_http_url", "URLOpenBlockingStreamW", "urlmon", "media-route=urlmon-cache-fallback",
                 "is_http_hls_url", "get_http_bytestream_url_hint"):
        assert gone not in source, gone
    assert callback.count("media_source_create(context") == 1
else:
    assert cache_http.count("URLOpenBlockingStreamW") == 1
    assert "cache_http_url(context)" in callback
assert "MFASYNC_CALLBACK_QUEUE_IO" in source
if not se4_network:
    assert "IMFByteStream_GetLength" in cache_http
    assert "IMFByteStream_GetCurrentPosition" in cache_http
    assert "context->file_size = file_size" in cache_http
    assert "context->stream_offset = stream_offset" in cache_http
    assert "!is_http_hls_url(context->url)" in callback
assert "url && !tmp_url" in source
assert "SIZE_MAX - header_size" in source
require_order(read_callback, "IMFByteStream_EndRead", "SetEvent(cb->event)")
assert "IMFAsyncResult_AddRef" not in read_callback
assert "IMFByteStream_BeginRead(stream, cb->buffer" in read_helper
assert "memcpy(buffer, cb->buffer, cb->read_size)" in read_helper
assert "HRESULT_FROM_WIN32(ERROR_TIMEOUT)" in read_helper
assert "strncasecmp" in hls_unix
if se4_network:
    # The Windows-side classifier is gone with the URLMon fallback; the Unix one stays.
    assert hls_unix.count(".m3u8") == 1
    assert hls_unix.count("/hls_playlist/") == (0 if hls_probe else 1)
else:
    assert "wcsnicmp" in hls_wide
    assert hls_wide.count(".m3u8") == hls_unix.count(".m3u8") == 1
    assert hls_wide.count("/hls_playlist/") == hls_unix.count("/hls_playlist/") == (0 if hls_probe else 1)
assert "queued_packets += stream->queued_packets" in queues
assert "queued_bytes += stream->queued_bytes" in queues
# The emergency bounds of media_source_stream_queues_full(), one row per series flag, the last entry's first (presence of each form).
if starved_read:
    assert "if (media_stream_starved(stream)) starved = TRUE;" in queues
    assert "#define MEDIA_SOURCE_QUEUED_PACKET_COST       256" in source
    assert "return !stream->eos && !stream->queued_packets && stream->dequeue_waiters;" in region(
        source, "static BOOL media_stream_starved(struct media_stream *stream)", "\n}\n")
    assert "return starved ? bytes + packets * MEDIA_SOURCE_QUEUED_PACKET_COST : bytes;" in region(
        source, "static UINT64 media_source_charged_bytes(UINT64 bytes, UINT64 packets, BOOL starved)", "\n}\n")
if finite_input:
    assert starved_read, "0112c builds on 0107b"
    assert "object->finite_input = !!(demuxer_flags & WINEDMO_DEMUXER_FLAG_FINITE);" in source
    assert "if (demuxer->finite_input) params->flags |= WINEDMO_DEMUXER_FLAG_FINITE;" in demux
    assert "demuxer->finite_input = demuxer_input_is_finite( demuxer );" in demux
    assert "source->has_duration" not in queues   # beside the presence checks: 0111's form is replaced, not kept
    queue_bounds = ("(!starved && queued_packets >= MEDIA_SOURCE_EMERGENCY_QUEUED_PACKETS)",
                    "((!starved || !source->finite_input) && media_source_charged_bytes(queued_bytes, queued_packets, starved) >= MEDIA_SOURCE_EMERGENCY_QUEUED_BYTES)")
elif starved_read:
    queue_bounds = ("(!starved && queued_packets >= MEDIA_SOURCE_EMERGENCY_QUEUED_PACKETS)",
                    "media_source_charged_bytes(queued_bytes, queued_packets, starved) >= MEDIA_SOURCE_EMERGENCY_QUEUED_BYTES")
else:
    queue_bounds = ("queued_packets >= MEDIA_SOURCE_EMERGENCY_QUEUED_PACKETS",
                    "queued_bytes >= MEDIA_SOURCE_EMERGENCY_QUEUED_BYTES")
# A bound may wrap across source lines: the finite-input row is matched on the whitespace-normalised function text
bound_text = " ".join(queues.split()) if finite_input else queues
for bound in queue_bounds:
    assert bound in bound_text
for gone in ("media_source_live_catch_up", "media_stream_live_timeline", "media_stream_live_slip", "catchup_engaged",
             "MEDIA_PACKET_DISCONTINUITY"):
    assert gone not in source, gone
# 0113 (F2(a)): the option is set only for a streamed (direct HTTP) reconnect and only when the linked libavformat has it.
if close_delimited:
    assert finite_input, "0113 builds on 0112c"
    assert demux.count("static BOOL http_has_close_delimited_eof(void)") == 1
    probe = region(demux, "static BOOL http_has_close_delimited_eof(void)", "\n}\n")
    assert 'const AVClass *class = avio_protocol_get_class( "http" );' in probe
    assert 'return class && av_opt_find( &class, "close_delimited_eof", NULL, 0, AV_OPT_SEARCH_FAKE_OBJ );' in probe
    reconnect = region(demux, "static int set_http_reconnect_options( AVDictionary **options, BOOL streamed )", "\n}\n")
    require_order(reconnect, '(streamed && av_dict_set( options, "reconnect_streamed", "1", 0 ) < 0)',
                  '(streamed && http_has_close_delimited_eof()', 'av_dict_set( options, "close_delimited_eof", "1", 0 ) < 0)',
                  'av_dict_set( options, "reconnect_on_network_error", "1", 0 ) < 0')
    assert demux.count('"close_delimited_eof"') == 2   # the probe and the one dictionary entry
else:
    assert "close_delimited_eof" not in demux
if live_buffer:
    # Live 1x retains packets; ordinary backpressure still applies elsewhere,
    # and the aggregate emergency bounds remain unconditional.
    expected = ("return !any_active || " + " || ".join(queue_bounds) + " "
                "|| ((!source->live_enabled || source->rate != 1.0f) && primed && any_full "
                "&& (!source->read_ahead || !duration_known) "
                "&& !InterlockedCompareExchange(&source->buffering, 0, 0)) "
                "|| (source->read_ahead && duration_full);")
    assert expected in " ".join(queues.split())
else:
    assert "(primed && any_full)" in queues
if eos_drain:
    assert "if (!stream->eos) any_active = TRUE;" in queues
    assert "empty = !stream->eos && !stream->queued_packets;" in queues
    assert "full = !stream->eos && (stream->queued_packets" in queues
    assert "return !any_active ||" in queues
else:
    assert "empty = !stream->queued_packets" in queues
assert "flush_token_queue(source->streams[i], source->streams[i]->active)" in start
assert "prepend_token" in tokens and "dequeue_token" in tokens
assert "MFAllocateWorkQueueEx(MF_MULTITHREADED_WORKQUEUE" in create
assert "source_submit_work_item(source, source->sample_requests_queue, op)" in schedule
assert "stream->sample_worker_pending || !stream->token_queue_count" in schedule
assert "command->u.request_sample.generation = stream->request_generation" in schedule
assert "stream->sample_worker_pending = TRUE" in schedule
assert "++source->pending_work_items" in submit
assert "MFPutWorkItem(queue, &source->async_commands_callback, op)" in submit
assert "--source->pending_work_items" in submit
assert "enqueue_token(stream, token)" in request
assert "object->active = FALSE" in source
assert "media_source_begin_demux_transition(source)" in start
assert "media_source_end_demux_transition(source)" in start
assert "status = winedmo_demuxer_seek" in start
assert "cancel_transition_failed" not in start
seek_transition = start[start.index("status = winedmo_demuxer_seek"):]
if require_a312_series:
    assert "return media_source_get_demux_error(source)" in start
    assert "media_source_queue_demux_error(source, error)" in start
    if a320_series:
        # A3.20 routes every post-flush terminal seek failure through the same
        # first-error helper. The source-bound regression also checks that
        # helper stops the producer and preserves identity/generation guards.
        assert "if (error != MF_E_OPERATION_CANCELLED && error != MF_E_NET_TIMEOUT" in start
        require_order(seek_transition, "if (FAILED(seek_error) || status)",
                "error = MF_E_INVALID_POSITION", "media_source_queue_demux_error(source, error)")
        assert "media_source_set_demux_error(source, error)" not in start
    else:
        assert "if (error == MF_E_OPERATION_CANCELLED || error == MF_E_NET_TIMEOUT" in start
        assert "source->demux_thread_shutdown = true" in start
        assert "media_source_set_demux_error(source, error)" in start
    assert "stream->eos = TRUE" not in start
    require_order(seek_transition, "status = winedmo_demuxer_seek",
            "if (FAILED(seek_error) || status)",
            "media_source_queue_demux_error(source, error)",
            "media_source_end_demux_transition(source)")
else:
    assert "return HRESULT_FROM_NT(status)" in start
    assert "source->demux_terminal_error = HRESULT_FROM_NT(status)" in start
    require_order(seek_transition, "status = winedmo_demuxer_seek", "if (status)",
            "source->demux_thread_shutdown = true",
            "source->demux_terminal_error = HRESULT_FROM_NT(status)", "else",
            "media_source_end_demux_transition(source)")
require_order(pause, "stream->paused = TRUE", "WakeAllConditionVariable(&stream->queue_cv)")
require_order(stop, "++stream->request_generation", "stream->active = FALSE",
        "WakeAllConditionVariable(&stream->queue_cv)")
require_order(wait, "stream_requeue_packet(stream, pkt)", "prepend_token(stream, *token)")
require_order(request_case, "command->u.request_sample.generation == stream->request_generation",
        "dequeue_token(stream, &command->u.request_sample.token)",
        "wait_on_sample(stream, &command->u.request_sample.token",
        "stream->sample_worker_pending = FALSE", "flush_token_queue(stream, TRUE)")
require_order(completion, "LeaveCriticalSection(&source->cs)", "IUnknown_Release(state)",
        "EnterCriticalSection(&source->cs)", "--source->pending_work_items")
require_order(eos, "if (stream->eos_sent)", "stream->eos_sent = TRUE",
        "MEEndOfStream", "if (s->active && !s->eos_sent)",
        "media_source_queue_end_of_presentation(source)")
require_order(shutdown_active, "source->state = SOURCE_SHUTDOWN",
        "WakeAllConditionVariable(&stream->queue_cv)",
        "while (source->pending_work_items)",
        "LeaveCriticalSection(&source->cs)",
        "MFUnlockWorkQueue(sample_requests_queue)",
        "WaitForSingleObject(source->demux_thread, INFINITE)",
        "winedmo_demuxer_destroy(&source->demuxer)")
assert "++stream->request_generation" in start
assert "generation != stream->request_generation" in wait
assert "pkt->epoch != epoch" in wait
assert "eos_epoch == epoch" in wait
assert "MEDIA_ENGINE_LOAD_EXTENSION" in load_end
assert "IMFMediaEngineExtension_EndCreateObject" in load_end
assert "IMFSourceResolver_EndCreateObjectFromURL" in load_end
assert "IMFSourceResolver_EndCreateObjectFromByteStream" in load_end
if engine_lock_helpers:
    require_order_alt(load_invoke, "media_engine_end_source_load(engine, context, result, &object)",
            "generation = context->generation", "IUnknown_Release(state)",
            LOCK_ACQ_LOAD,
            "!media_engine_source_is_current(engine, generation)",
            "media_engine_discard_source_object(object)")
else:
    require_order(load_invoke, "media_engine_end_source_load(engine, context, result, &object)",
            "generation = context->generation", "IUnknown_Release(state)",
            "EnterCriticalSection(&engine->cs)",
            "!media_engine_source_is_current(engine, generation)",
            "media_engine_discard_source_object(object)")
# SE4-P9 (0081 + 0063b r3 + 0062b r4): a load is two halves, the handler on the dispatcher (end_source_load, LOADSTART, the
# characteristics read once with no engine lock held, then the engine lock and the generation check) and
# media_engine_load_topology_Invoke() on the standard queue (the state is released, then media_engine_lock_load(), then the
# generation check). The ordering above is then satisfied by the first half alone, so each half is checked on its own.
if "static HRESULT WINAPI media_engine_load_topology_Invoke(" in engine:
    load_first = region(engine, "static HRESULT WINAPI media_engine_load_handler_Invoke",
            "static ULONG WINAPI media_engine_load_topology_AddRef")
    load_topology = region(engine, "static HRESULT WINAPI media_engine_load_topology_Invoke(",
            "/* The callback's Invoke(): media_engine_load_handler_Invoke()")
    if engine_lock_helpers:
        require_order_alt(load_first, "media_engine_end_source_load(engine, context, result, &object)",
                "generation = context->generation", "IUnknown_Release(state)",
                "IMFMediaSource_GetCharacteristics(source, &characteristics)",
                LOCK_ACQ_LOAD,
                "!media_engine_source_is_current(engine, generation)",
                "media_engine_discard_source_object(object)")
        require_order_alt(load_topology, "generation = context->generation", "IUnknown_Release(state)",
                LOCK_ACQ_LOAD,
                "!media_engine_source_is_current(engine, generation)",
                "media_engine_create_topology(engine, source, generation)",
                "media_engine_discard_source_object(object)")
assert load_invoke.count("media_engine_source_is_current(engine, generation)") >= 4
require_order(load_invoke, "media_engine_create_topology(engine, source, generation)",
        "start_playback = engine->playback_requested",
        "FLAGS_ENGINE_SOURCE_PENDING | FLAGS_ENGINE_PLAY_PENDING, FALSE")
require_order(set_source, "++engine->source_generation",
        "media_engine_load_context_create(origin, generation",
        "BeginCreateObject")
assert "if (!url && !bytestream)" in set_source
assert "FLAGS_ENGINE_SOURCE_PENDING | FLAGS_ENGINE_PLAY_PENDING, FALSE" in set_source
assert "engine->playback_requested = start_pending" in set_source
assert engine.count("engine->playback_requested = TRUE") >= 1
assert engine.count("engine->playback_requested = FALSE") >= 2
assert "media_source_find_stream(source, id, &source_index)" in source
assert "media_source_find_stream(source, stream_idx, NULL)" in source
if require_a39_series:
    if engine_lock_helpers:
        require_order_alt(clear_presentation,
                "IMFMediaSource *source = engine->presentation.source",
                "engine->presentation.source = NULL",
                "engine->presentation.pd = NULL",
                "engine->presentation.frame_sink = NULL",
                ("LeaveCriticalSection(&engine->cs)", "media_engine_drop_lock(engine"),
                "IMFMediaSource_Shutdown(source)", "IMFMediaSource_Release(source)")
    else:
        require_order(clear_presentation,
                "IMFMediaSource *source = engine->presentation.source",
                "engine->presentation.source = NULL",
                "engine->presentation.pd = NULL",
                "engine->presentation.frame_sink = NULL",
                "LeaveCriticalSection(&engine->cs)",
                "IMFMediaSource_Shutdown(source)", "IMFMediaSource_Release(source)")
    assert "memset(&engine->presentation" not in clear_presentation
    assert "engine->presentation.start_position =" not in clear_presentation
    assert "engine->presentation.start_position.vt =" not in clear_presentation
else:
    require_order(clear_presentation,
            "IMFMediaSource *source = engine->presentation.source",
            "memset(&engine->presentation", "LeaveCriticalSection(&engine->cs)",
            "IMFMediaSource_Shutdown(source)", "IMFMediaSource_Release(source)")
if engine_lock_helpers:
    require_order_alt(free_engine, LOCK_ACQ,
            "shutdown_session = !(engine->flags & FLAGS_ENGINE_SHUT_DOWN)",
            "media_engine_clear_presentation(engine)", LOCK_REL,
            "if (shutdown_session && engine->session)",
            "IMFMediaSession_Shutdown(engine->session)",
            "IMFMediaSession_Release(engine->session)")
else:
    require_order(free_engine, "EnterCriticalSection(&engine->cs)",
            "shutdown_session = !(engine->flags & FLAGS_ENGINE_SHUT_DOWN)",
            "media_engine_clear_presentation(engine)", "LeaveCriticalSection(&engine->cs)",
            "if (shutdown_session && engine->session)",
            "IMFMediaSession_Shutdown(engine->session)",
            "IMFMediaSession_Release(engine->session)")
if (topology.index("media_engine_clear_presentation(engine)")
        > topology.index("IMFMediaSource_CreatePresentationDescriptor(source, &pd)")):
    # SE4-P10 (0087): the clear follows stream selection; its re-check is the pre-install one (two checks, not three)
    assert topology.count("media_engine_source_is_current(engine, generation)") >= 2
    require_order(topology, "media_engine_source_is_current(engine, generation)",
            "IMFMediaSource_CreatePresentationDescriptor(source, &pd)", "media_engine_clear_presentation(engine)")
    recheck = topology_after_clear.index("if (!media_engine_source_is_current(engine, generation))")
    between = topology_after_clear[recheck:topology_after_clear.index("engine->presentation.source = source")]
    assert not any(x in between for x in ("media_engine_clear_presentation", "media_engine_drop_lock", "LeaveCriticalSection",
            "media_engine_unlock", "IMFMediaSource_Shutdown", "flush"))
else:
    assert topology.count("media_engine_source_is_current(engine, generation)") >= 3
require_order(topology_after_clear, "media_engine_clear_presentation(engine)",
        "if (!media_engine_source_is_current(engine, generation))",
        "engine->presentation.source = source")
assert "MFMEDIASOURCE_CAN_SEEK" in seekable
assert "MFBYTESTREAM_IS_SEEKABLE" not in seekable
if immediate_seek:
    assert "media_engine_set_current_time(engine, seektime)" in set_time_ex
    session_events = region(engine, "static HRESULT WINAPI media_engine_session_events_Invoke",
            "static const IMFAsyncCallbackVtbl media_engine_session_events_vtbl")
    if engine_lock_helpers:
        # 0046 declares the variables first and reads the pending seek only after the notifications were
        # flushed (a newer seek must not be replaced by an older request); the read, the clear and the
        # consumption keep their order.
        require_order_alt(session_events, ("double next_seek = engine->next_seek", "next_seek = engine->next_seek"),
                "engine->current_seek = NAN",
                "engine->next_seek = NAN", "if (isfinite(next_seek) &&",
                "media_engine_set_current_time(engine, next_seek)")
    else:
        require_order(session_events, "double next_seek = engine->next_seek", "engine->current_seek = NAN",
                "engine->next_seek = NAN", "if (isfinite(next_seek) &&",
                "media_engine_set_current_time(engine, next_seek)")
else:
    assert "media_engine_defer_current_time(engine, seektime)" in set_time_ex
    assert "media_engine_set_current_time(engine, seektime)" not in set_time_ex
    assert "fabs(current - seektime) <= 3.0" in defer_seek
    assert "engine->flags & FLAGS_ENGINE_PAUSED" in defer_seek
    assert "media_engine_schedule_deferred_seek(engine, 250)" in defer_seek
    assert "MFScheduleWorkItem(&engine->deferred_seek_callback" in schedule_seek
    assert "engine->deferred_seek_work_scheduled" in schedule_seek
    assert "&engine->deferred_seek_work_key" in schedule_seek
    assert "media_engine_flush_deferred_seek(engine)" in schedule_seek
    require_order(deferred_callback, "engine->deferred_seek_work_scheduled = FALSE",
            "GetTickCount() - engine->deferred_seek_time", "elapsed < 250",
            "media_engine_schedule_deferred_seek(engine, 250 - elapsed)")
    session_events = region(engine, "static HRESULT WINAPI media_engine_session_events_Invoke",\
            "static const IMFAsyncCallbackVtbl media_engine_session_events_vtbl")
    assert "BOOL deferred_seek_pending = engine->flags & FLAGS_ENGINE_DEFERRED_SEEK" in session_events
    assert "fabs(engine->deferred_seek - current_seek) <= 0.001" in session_events
    assert "fabs(engine->deferred_seek - current_seek) <= 3.0" not in session_events
    assert "next_seek_from_deferred" not in engine
    require_order(session_events, "if (deferred_seek_pending && isfinite(current_seek)",
            "engine->deferred_seek = NAN", "deferred_seek_pending = FALSE",
            "engine->current_seek = NAN",
            "engine->next_seek = NAN", "if (isfinite(next_seek) &&",
            "else if (!deferred_seek_pending")
    require_order(flush_deferred, "seektime = engine->deferred_seek",
            "engine->deferred_seek = NAN",
            "media_engine_set_flag(engine, FLAGS_ENGINE_DEFERRED_SEEK, FALSE)",
            "return media_engine_set_current_time(engine, seektime)")
assert "duplicate_current" not in engine
require_order(inflight_seek,
        "if (isfinite(engine->current_seek) && fabs(engine->current_seek - seektime) <= 0.001)",
        "engine->next_seek = NAN", "return S_OK",
        "if (isfinite(engine->next_seek) && fabs(engine->next_seek - seektime) <= 0.001)",
        "engine->next_seek = seektime")
require_order(session_restart, "if (node->u.sink.requests)",
        "node->u.sink.requests--", "session_request_sample(session",
        "IMFStreamSink_Flush")
assert "session_sources_are_restarting" not in session
if a320_series:
    # Check this guard's return, not an earlier stopped/EOS guard's return.
    seek_guard = "if (session->command_state == COMMAND_STATE_RESTARTING_SOURCES"
    require_order(session_request,
            "sink_node->u.sink.requests++",
            seek_guard)
    require_order(session_request[session_request.index(seek_guard):],
            "session->command_state == COMMAND_STATE_RESTARTING_SOURCES",
            "session->command_state == COMMAND_STATE_STARTING_SOURCES",
            "session->presentation.flags & SESSION_FLAG_RESTARTING",
            "return;", "session_request_sample_from_node(session, up_node, output)")
else:
    assert "SESSION_FLAG_RESTARTING" not in session_request
require_order(session_source_state,
        "session->presentation.flags &= ~SESSION_FLAG_RESTARTING",
        "session_flush_sinks(session)", "session_start_clock(session)")
shutdown_engine = region(engine, "static HRESULT WINAPI media_engine_Shutdown",\
        "static void set_rect")
if immediate_seek:
    if engine_lock_helpers:
        require_order_alt(shutdown_engine, "FLAGS_ENGINE_SHUT_DOWN, TRUE", LOCK_REL,
                "IMFMediaSession_Shutdown(engine->session)")
    else:
        require_order(shutdown_engine, "FLAGS_ENGINE_SHUT_DOWN, TRUE", "LeaveCriticalSection(&engine->cs)",
                "IMFMediaSession_Shutdown(engine->session)")
    set_time = region(engine, "static HRESULT WINAPI media_engine_SetCurrentTime(",
            "static double WINAPI media_engine_GetStartTime")
    assert "media_engine_set_current_time(engine, time)" in set_time
else:
    require_order(shutdown_engine, "deferred_seek_work_key = engine->deferred_seek_work_key",
            "LeaveCriticalSection(&engine->cs)", "MFCancelWorkItem(deferred_seek_work_key)",
            "IMFMediaSession_Shutdown(engine->session)")
    assert "engine->deferred_seek = NAN" in defer_seek
    set_time = region(engine, "static HRESULT WINAPI media_engine_SetCurrentTime",\
            "static double WINAPI media_engine_GetStartTime")
    require_order(set_time, "engine->deferred_seek = NAN",
            "media_engine_set_flag(engine, FLAGS_ENGINE_DEFERRED_SEEK, FALSE)",
            "media_engine_set_current_time(engine, time)")
    assert "engine->deferred_seek_callback.lpVtbl = &media_engine_deferred_seek_callback_vtbl" in engine
assert "av_rescale( params->timestamp, AV_TIME_BASE, 10000000 )" in demux
assert "whence &= ~AVSEEK_FORCE" in unixlib
assert "offset > INT64_MAX - (int64_t)base" in unixlib
assert "if (level > av_log_get_level()) return;" in unixlib
PY
then
  MEDIA_REGRESSION_FIXES=yes
else
  MEDIA_REGRESSION_FIXES=no
fi
fact async_http_and_vod_seek_repairs "$MEDIA_REGRESSION_FIXES"
fact failed_seek_terminal_state "$MEDIA_REGRESSION_FIXES"
fact sample_lifecycle_repairs "$MEDIA_REGRESSION_FIXES"
fact source_load_generation_repairs "$MEDIA_REGRESSION_FIXES"
fact media_engine_destructor_shutdown_order "$MEDIA_REGRESSION_FIXES"
fact seek_restart_demand_recovery "$MEDIA_REGRESSION_FIXES"
fact deferred_duplicate_seek_recovery "$MEDIA_REGRESSION_FIXES"

if sed -n '/static NTSTATUS wow64_demuxer_destroy/,/^}/p' \
    "$WINE_TREE/dlls/winedmo/unixlib.c" \
    | rg -q 'struct demuxer_destroy_params'; then
  fact wow64_destroy_uses_destroy_params yes
else
  fact wow64_destroy_uses_destroy_params no
fi

if python3 - "$WINE_TREE/dlls/winedmo/unix_transform.c" "$NATIVE_AUDIO_TIMELINE_SERIES" <<'PY'
from pathlib import Path
import sys

text = Path(sys.argv[1]).read_text()

def region(start, end):
    begin = text.index(start)
    finish = text.index(end, begin)
    return text[begin:finish]

output = region("NTSTATUS transform_get_output", "NTSTATUS transform_drain")
push = region("NTSTATUS transform_push_input", "NTSTATUS transform_get_output")
flush = region("NTSTATUS transform_flush", "NTSTATUS transform_get_output_format")

if sys.argv[2] == "1":
    # Approved decoder-coordinate removal: no independent first-output origin.
    assert "audio_output_pts_adjust" not in text
    assert "params->pts = t->frame->pts;" in output
    assert "else if (t->is_audio && t->last_input_pts != INT64_MIN)" in output
    assert "params->pts = t->last_input_pts + t->cumulative_samples * 10000000LL / t->frame->sample_rate;" in output
    assert "base_pts -= t->audio_pts_offset;" in output
    assert "t->audio_base_pts = (base_pts != INT64_MIN) ? base_pts : 0;" in output
    assert "t->audio_pts_offset = params->pts;" in push
else:
    assert "if (!t->audio_started && t->audio_output_pts_adjust == INT64_MIN" in output
    assert "t->audio_output_pts_adjust = INT64_MIN" in push
    assert "t->audio_output_pts_adjust = INT64_MIN" not in flush
assert "t->audio_pts_offset   = 0" not in flush
assert "t->audio_started      = false" in flush
PY
then
  AUDIO_SEEK_TIMELINE=yes
else
  AUDIO_SEEK_TIMELINE=no
fi
fact audio_seek_timeline_preserved "$AUDIO_SEEK_TIMELINE"

if python3 - "$WINE_TREE/dlls/mf/sar.c" "$SAR_UNLOCKED_DRIVER" <<'PY'
from pathlib import Path
import sys

sar = Path(sys.argv[1]).read_text()
sar_unlocked_driver = sys.argv[2] == "1"

def region(text, start, end):
    begin = text.index(start)
    finish = text.index(end, begin)
    return text[begin:finish]

def require_order(body, *needles):
    positions = [body.index(needle) for needle in needles]
    assert positions == sorted(positions)

start_client = region(sar, "static HRESULT audio_renderer_start_audio_client",\
        "static HRESULT WINAPI audio_renderer_clock_sink_QueryInterface")
clock_start = region(sar, "audio_renderer_clock_sink_OnClockStart",\
        "audio_renderer_clock_sink_OnClockStop")
clock_restart = region(sar, "audio_renderer_clock_sink_OnClockRestart",\
        "audio_renderer_clock_sink_OnClockSetRate")
flush = region(sar, "audio_renderer_stream_Flush",\
        "static const IMFStreamSinkVtbl audio_renderer_stream_vtbl")

assert "SAR_AUDIO_START_PENDING" in sar
assert "IAudioClient_Start" in start_client
assert "renderer->flags |= SAR_AUDIO_START_PENDING" in start_client
assert "renderer->flags &= ~SAR_AUDIO_START_PENDING" in start_client
assert "renderer->flags & SAR_AUDIO_START_PENDING" in clock_start
assert "renderer->flags & SAR_AUDIO_START_PENDING" in clock_restart
if sar_unlocked_driver:
    # 0048 moves the driver calls into audio_renderer_stop_reset(); prove that the helper does the raw calls,
    # Stop before Reset, and that Flush runs it before restarting the client.
    stop_reset = region(sar, "static BOOL audio_renderer_stop_reset(",
            "static HRESULT WINAPI audio_renderer_clock_sink_QueryInterface")
    require_order(stop_reset, "IAudioClient_Stop", "IAudioClient_Reset")
    require_order(flush, "audio_renderer_stop_reset(", "audio_renderer_start_audio_client")
else:
    require_order(flush, "IAudioClient_Stop", "IAudioClient_Reset",\
            "audio_renderer_start_audio_client")
assert "renderer->flags |= SAR_AUDIO_START_PENDING" in flush
PY
then
  SAR_FLUSH_CONTROL=yes
else
  SAR_FLUSH_CONTROL=no
fi
fact sar_state_preserving_flush "$SAR_FLUSH_CONTROL"

INFINITE_WAITS="$(
  { rg -n 'WaitForSingleObject\([^;]*INFINITE' \
      "$WINE_TREE/dlls/winedmo" 2>/dev/null || true; } | wc -l
)"
fact winedmo_infinite_wait_sites "$INFINITE_WAITS"

if ! has_pattern 'source_demux_thread' "$WINE_TREE/dlls/winedmo/media_source.c"; then
  fail "WineDMO media-source demux thread is absent"
fi
if ! has_pattern 'is_http_hls_url' "$WINE_TREE/dlls/winedmo/unix_demuxer.c"; then
  fail "GE direct-HLS baseline is absent"
fi

if [[ "$REQUIRE_ALPHA_SERIES" == 1 ]]; then
  require_alpha_pattern() {
    local pattern="$1"
    local description="$2"
    shift 2
    has_pattern "$pattern" "$@" || fail "$description"
  }

  require_alpha_pattern 'get_rtsp_url_kind' \
    "direct RTSP URL path is absent" "$WINE_TREE/dlls/winedmo/unix_demuxer.c"
  require_alpha_pattern 'DIRECT_NETWORK_RTSP_TCP' \
    "RTSP-over-TCP alias path is absent" "$WINE_TREE/dlls/winedmo/unix_demuxer.c"
  require_alpha_pattern 'rtspt:' \
    "RTSP-over-TCP scheme registration is absent" "$WINE_TREE/dlls/winedmo/winedmo.rgs"
  require_alpha_pattern \
    'av_dict_set(_int)?[[:space:]]*\([^,]+,[[:space:]]*"timeout"' \
    "RTSP socket timeout option is absent" "$WINE_TREE/dlls/winedmo/unix_demuxer.c"
  callback_count="$(rg -c \
    'interrupt_callback[.]callback[[:space:]]*=[[:space:]]*demuxer_interrupt_callback' \
    "$WINE_TREE/dlls/winedmo/unix_demuxer.c" || true)"
  [[ "$callback_count" -ge 2 ]] \
    || fail "interrupt callbacks are not assigned to both direct HLS and RTSP"
  require_alpha_pattern \
    '__atomic_load_n[[:space:]]*\([[:space:]]*&demuxer->cancelled' \
    "atomic demux cancellation check is absent" "$WINE_TREE/dlls/winedmo/unix_demuxer.c"
  require_alpha_pattern 'winedmo_demuxer_set_cancelled' \
    "Media Foundation cancellation call is absent" \
    "$WINE_TREE/dlls/winedmo/main.c" "$WINE_TREE/dlls/winedmo/media_source.c"
  require_alpha_pattern 'demuxer_set_cancelled' \
    "Unix cancellation entry point is absent" \
    "$WINE_TREE/dlls/winedmo/unix_demuxer.c" \
    "$WINE_TREE/dlls/winedmo/unixlib.c" "$WINE_TREE/dlls/winedmo/unixlib.h"
  require_alpha_pattern 'RTSP_OPEN_TIMEOUT_US' \
    "bounded RTSP open/probe deadline is absent" "$WINE_TREE/dlls/winedmo/unix_demuxer.c"
  require_alpha_pattern 'RTSP_IO_TIMEOUT_US' \
    "bounded RTSP read/seek/close deadline is absent" "$WINE_TREE/dlls/winedmo/unix_demuxer.c"
  require_alpha_pattern 'HLS_IO_TIMEOUT_US' \
    "bounded HLS network deadline is absent" "$WINE_TREE/dlls/winedmo/unix_demuxer.c"
  require_alpha_pattern 'AVFMTCTX_UNSEEKABLE' \
    "FFmpeg live unseekability is not propagated" "$WINE_TREE/dlls/winedmo/unix_demuxer.c"
  require_alpha_pattern \
    'seekable.*MFMEDIASOURCE_CAN_SEEK|MFMEDIASOURCE_CAN_SEEK.*seekable' \
    "Media Foundation seek capability is not conditional" \
    "$WINE_TREE/dlls/winedmo/media_source.c"
  require_alpha_pattern 'read_epoch != media_source_get_demux_transition' \
    "epoch-based in-flight packet discard is absent" \
    "$WINE_TREE/dlls/winedmo/media_source.c"
  require_alpha_pattern 'BOOL queued = FALSE' \
    "flush-safe packet queue handoff state is absent" \
    "$WINE_TREE/dlls/winedmo/media_source.c"
  require_alpha_pattern 'read_epoch == media_source_get_demux_transition' \
    "packet queue handoff does not recheck the transition epoch under its lock" \
    "$WINE_TREE/dlls/winedmo/media_source.c"
  require_alpha_pattern 'MFAllocateWorkQueueEx\(MF_MULTITHREADED_WORKQUEUE' \
    "multithreaded sample-request queue is absent" \
    "$WINE_TREE/dlls/winedmo/media_source.c"
  require_alpha_pattern 'sample_worker_pending' \
    "per-stream FIFO worker ownership is absent" \
    "$WINE_TREE/dlls/winedmo/media_source.c"
  require_alpha_pattern 'prepend_token' \
    "paused sample-token handoff is absent" \
    "$WINE_TREE/dlls/winedmo/media_source.c"
  require_alpha_pattern 'request_generation' \
    "sample-request generation guard is absent" \
    "$WINE_TREE/dlls/winedmo/media_source.c"
  require_alpha_pattern 'pending_work_items' \
    "source work-item drain accounting is absent" \
    "$WINE_TREE/dlls/winedmo/media_source.c"
  require_alpha_pattern 'eos_sent' \
    "one-shot stream EOS accounting is absent" \
    "$WINE_TREE/dlls/winedmo/media_source.c"
  require_alpha_pattern 'queued_packets >= MEDIA_SOURCE_EMERGENCY_QUEUED_PACKETS' \
    "packet queues lack an aggregate emergency high-water mark" \
    "$WINE_TREE/dlls/winedmo/media_source.c"
  if [[ "$IMMEDIATE_SEEK_SERIES" == 1 ]]; then
    require_alpha_pattern 'media_engine_set_current_time\(engine, seektime\)' \
      "MediaEngine Ex seeks lack the shared immediate helper" \
      "$WINE_TREE/dlls/mfmediaengine/main.c"
  else
  require_alpha_pattern 'media_engine_schedule_deferred_seek' \
    "MediaEngine deferred seeks lack a guaranteed scheduler" \
    "$WINE_TREE/dlls/mfmediaengine/main.c"
  fi
  require_alpha_pattern 'session_flush_sinks' \
    "post-seek sink demand is not re-primed" \
    "$WINE_TREE/dlls/mf/session.c"
  if [[ "$IMMEDIATE_SEEK_SERIES" == 1 ]]; then
    require_alpha_pattern 'engine->next_seek = seektime' \
      "immediate seeks lack latest-target coalescing" \
      "$WINE_TREE/dlls/mfmediaengine/main.c"
  else
  require_alpha_pattern 'fabs\(engine->deferred_seek - current_seek\) <= 0[.]001' \
    "in-flight deferred duplicate seeks are not collapsed safely" \
    "$WINE_TREE/dlls/mfmediaengine/main.c"
  fi
  require_alpha_pattern 'SIZE_MAX - header_size' \
    "simple demux-buffer allocation lacks an overflow guard" \
    "$WINE_TREE/dlls/winedmo/media_source.c"
  require_alpha_pattern 'media_source_find_stream' \
    "demux stream indices are not mapped to compact Media Foundation streams" \
    "$WINE_TREE/dlls/winedmo/media_source.c"
  require_alpha_pattern 'cb->status = IMFByteStream_EndRead' \
    "late asynchronous byte-stream completion is not owned safely" \
    "$WINE_TREE/dlls/winedmo/media_source.c"
  if [[ "$SE4_NETWORK_CONTRACT" == 1 ]]; then
    # SE4-P1: HTTP(S) and HLS go straight to the direct FFmpeg open; no URLMon fallback exists.
    require_alpha_pattern 'FAILED\(hr = media_source_create\(context, \(IMFMediaSource \*\*\)&object\)\)' \
      "scheme callback does not create the media source directly" \
      "$WINE_TREE/dlls/winedmo/media_source.c"
    for forbidden in URLOpenBlockingStreamW cache_http_url urlmon media-route=urlmon-cache-fallback; do
      if grep -Fq -e "$forbidden" "$WINE_TREE/dlls/winedmo/media_source.c"; then
        fail "SE4-P1 network contract: media_source.c still contains the URLMon fallback marker $forbidden"
      fi
    done
  else
  require_alpha_pattern '!is_http_hls_url\(context->url\)' \
    "direct HLS still takes the redundant URLMon path" \
    "$WINE_TREE/dlls/winedmo/media_source.c"
  fi
  require_alpha_pattern 'source_generation' \
    "MediaEngine source-load generation tracking is absent" \
    "$WINE_TREE/dlls/mfmediaengine/main.c"
  require_alpha_pattern 'playback_requested' \
    "MediaEngine load completion does not preserve current Play/Pause intent" \
    "$WINE_TREE/dlls/mfmediaengine/main.c"
  require_alpha_pattern \
    'av_rescale\([[:space:]]*params->timestamp,[[:space:]]*AV_TIME_BASE,[[:space:]]*10000000' \
    "overflow-safe Media Foundation timestamp scaling is absent" \
    "$WINE_TREE/dlls/winedmo/unix_demuxer.c"
  require_alpha_pattern 'whence &= ~AVSEEK_FORCE' \
    "custom AVIO seek-origin hardening is absent" \
    "$WINE_TREE/dlls/winedmo/unixlib.c"
  # New Wine fixes the wrong parameter type upstream. Its context member is
  # an output written by demuxer_destroy, so zero initialization is optional.
  require_alpha_pattern 'struct demuxer_destroy_params params([[:space:]]*=[[:space:]]*\{0\})?;' \
    "WOW64 demux destroy parameters are not corrected" \
    "$WINE_TREE/dlls/winedmo/unixlib.c"
  [[ "$ALPHA_ORDERING" == yes ]] \
    || fail "teardown cancellation or selected seek-ownership ordering is incomplete"
  [[ "$MEDIA_REGRESSION_FIXES" == yes || "$MEDIA_REGRESSION_FIXES" == file_list ]] \
    || fail "asynchronous HTTP open and VOD seek regression repairs are incomplete"
  [[ "$AUDIO_SEEK_TIMELINE" == yes ]] \
    || fail "decoder flush resets the established audio presentation timeline"
  if [[ "$WINE_FILE_LIST" == 1 ]]; then
    fact progressive_http_vod_audit file_list
  else
    # shellcheck disable=SC2046 # the optional flag must vanish when unset
    python3 "$ROOT_DIR/tests/progressive-http-vod/audit.py" \
      --wine-tree "$WINE_TREE" \
      $([[ "$SE4_NETWORK_CONTRACT" == 1 ]] && printf '%s' --se4-network-contract) >/dev/null \
      || fail "progressive direct-HTTP source contract is incomplete"
    fact progressive_http_vod_audit passed
  fi
  fact alpha_series_audit passed
fi

# SE4-P15: the A3.6 to A3.10 blocks run under --require-a311-series or --require-a312-series, which prepare passes; the
# --require-a36..a310-series flags, which nothing passed, were cut. The PCM-probe and AVPro arms (diagnostic series only) were cut:
# such a series is refused above.
if [[ "$REQUIRE_A311_SERIES" == 1 || "$REQUIRE_A312_SERIES" == 1 ]]; then
  [[ "$SAR_FLUSH_CONTROL" == yes ]] \
    || fail "A3.6 state-preserving audio-flush control flow is incomplete"
  python3 "$ROOT_DIR/tests/clock-start-control/audit.py" "$WINE_TREE" >/dev/null \
    || fail "A3.6 clock-start source contract is incomplete"
  fact clock_start_source_audit passed
  fact a36_series_audit passed
fi

if [[ "$REQUIRE_A311_SERIES" == 1 || "$REQUIRE_A312_SERIES" == 1 ]]; then
  fact a37_series_audit passed
fi

if [[ "$REQUIRE_A311_SERIES" == 1 || "$REQUIRE_A312_SERIES" == 1 ]]; then
  python3 "$ROOT_DIR/tests/media-engine-pause-scrub/test_model.py" >/dev/null \
    || fail "A3.8 pause/scrub policy model failed"
  autoplay_shape=()
  if [[ "$AUTOPLAY_DEFERRED" == 1 ]]; then
    autoplay_shape=(--autoplay-deferred)
  fi
  python3 "$ROOT_DIR/tests/media-engine-pause-scrub/audit.py" \
    "$WINE_TREE" --diagnostic-contract absent "${autoplay_shape[@]}" "${seek_end_forms_arg[@]}" >/dev/null \
    || fail "A3.8 pause/scrub source contract is incomplete"
  if [[ "$SEEK_END_FORMS" == 1 ]]; then seek_end_forms_checked=$((seek_end_forms_checked + 1)); fi
  fact media_engine_pause_scrub_model passed
  fact media_engine_pause_scrub_source_audit passed
  if [[ "$AUTOPLAY_DEFERRED" == 1 ]]; then
    fact media_engine_autoplay_deferred_audit passed
  fi
  fact a38_series_audit passed
fi

if [[ "$REQUIRE_A311_SERIES" == 1 || "$REQUIRE_A312_SERIES" == 1 ]]; then
  python3 "$ROOT_DIR/tests/source-replacement-lifecycle/test_model.py" \
    --series "$PATCH_SERIES" >/dev/null \
    || fail "A3.9 source-replacement ownership model failed"
  fact source_replacement_lifecycle_model passed
  if [[ "$WINE_FILE_LIST" == 1 ]]; then
    fact source_replacement_lifecycle_source_audit file_list
  else
    python3 "$ROOT_DIR/tests/source-replacement-lifecycle/audit.py" "$WINE_TREE" >/dev/null \
      || fail "A3.9 source-replacement source contract is incomplete"
    fact source_replacement_lifecycle_source_audit passed
  fi
  fact a39_series_audit passed
fi

if [[ "$REQUIRE_A311_SERIES" == 1 || "$REQUIRE_A312_SERIES" == 1 ]]; then
  if [[ "$WINE_FILE_LIST" == 1 ]]; then
    fact a310_series_audit file_list
  else
    python3 "$ROOT_DIR/tests/source-replacement-lifecycle/audit_a310.py" "$WINE_TREE" >/dev/null \
      || fail "A3.10 replacement-start source contract is incomplete"
    fact a310_series_audit passed
  fi
fi

if [[ "$REQUIRE_A311_SERIES" == 1 || "$REQUIRE_A312_SERIES" == 1 ]]; then
  python3 "$ROOT_DIR/tests/source-replacement-lifecycle/audit_a311.py" "$WINE_TREE" >/dev/null \
    || fail "A3.11 replacement-clock source contract is incomplete"
  fact a311_series_audit passed
fi

if [[ "$REQUIRE_A312_SERIES" == 1 ]]; then
  if [[ "$WINE_FILE_LIST" == 1 ]]; then
    fact network_terminal_error_source_audit file_list
  else
    python3 "$ROOT_DIR/tests/network-terminal-error/audit.py" "$WINE_TREE" >/dev/null \
      || fail "A3.12 network terminal-error source contract is incomplete"
    fact network_terminal_error_source_audit passed
  fi
  fact a312_series_audit passed
fi

if grep -Fxq 'proposed/0060-media-trace-bounded-attribution-counters.patch' "$PATCH_SERIES"; then
  attribution_checker=audit_attribution.py
  if ! grep -Fxq 'proposed/0059-winedmo-probe-site-specific-hls-paths.patch' "$PATCH_SERIES"; then
    attribution_checker=audit_attribution_p16.py
  fi
  python3 "$ROOT_DIR/tests/media-cadence/$attribution_checker" --wine-tree "$WINE_TREE" >/dev/null \
    || fail "bounded media attribution source contract is incomplete"
  fact media_attribution_source_audit passed
fi

if grep -Eq '^(proposed|ge-proton11-7-se2-p19b)/0061-winedmo-preserve-demuxed-video-timestamps(-v2)?\.patch$' "$PATCH_SERIES"; then
  python3 "$ROOT_DIR/tests/mpeg-video-timestamps/test_source_metadata.py" --wine-tree "$WINE_TREE" --audit-only >/dev/null \
    || fail "separate compressed video PTS/DTS source contract is incomplete"
  fact compressed_video_metadata_audit passed
fi

# The current pin's series: SE4-P12's parked code and 0102's loop guard, carried by every series since SE4-P12. SE4-P15 collapsed the
# SE4-P12, SE4-P13 and SE4-P14 copies into this one block for the current series; a pin commit sets its directory and label here.
# 1. SE4-P12 parks 0057, 0059, 0075, 0087 and the engine part of 0101. Their code must be absent: the identifiers they add, 0075's
#    engine call of video_frame_sink_notify(), 0101's guarded session Start, and 0087's SE4-P10 order of create_topology() (the
#    clear after stream selection).
# 2. 0102. A looping presentation whose start already counts as its end (a duration of 1 ms or less) must end as it does without
#    looping: handle_ended() loops only when the seek to 0 does not end playback (media_engine_seek_ends_playback()).
SE4_CURRENT_SERIES_DIR=ge-proton11-18-se4-p20
SE4_CURRENT_SERIES_ID=p20
# SE4-P20 (2026-12-12): SE4-P20 is the current series; SE4-P19's pin stays selectable (GE-Proton11-16), so its series keeps this
# block exactly as before (directory, label and fact names p19).
if ! grep -q "^$SE4_CURRENT_SERIES_DIR/" "$PATCH_SERIES" && grep -q '^ge-proton11-16-se4-p19/' "$PATCH_SERIES"; then
  SE4_CURRENT_SERIES_DIR=ge-proton11-16-se4-p19
  SE4_CURRENT_SERIES_ID=p19
fi
if grep -q "^$SE4_CURRENT_SERIES_DIR/" "$PATCH_SERIES"; then
  current_label="SE4-${SE4_CURRENT_SERIES_ID^^}"
  python3 - "$WINE_TREE" "$current_label" <<'PY' || fail "$current_label parked code is present"
import re, sys
from pathlib import Path
w, found = Path(sys.argv[1]), []
absent = {
    'dlls/mfmediaengine/main.c': ['FLAGS_ENGINE_SOURCE_STARTING', 'media_engine_notify_playing', 'media_engine_skip_start_position_seek',
                                  'media_engine_stop_replaced_presentation', 'media_engine_set_frame_size', 'media_engine_get_transfer_frame',
                                  'size_topology_id'],
    'dlls/mfmediaengine/video_frame_sink.c': ['video_frame_sink_get_visible_size', 'video_frame_layout'],
    'dlls/mfmediaengine/mediaengine_private.h': ['video_frame_sink_get_visible_size', 'video_frame_sink_notify'],
    'dlls/mf/session.c': ['xvp_fallback', 'pending_xvp_format', 'xvp_update_sink_format', 'source_sized', 'xvp_keep_previous_output'],
    'dlls/mf/mf_private.h': ['topology_node_inherits_xvp_size'],
    'dlls/mf/topology.c': ['topology_node_inherits_xvp_size', 'topology_node_mark_xvp_size_inherited'],
    'dlls/mf/topology_loader.c': ['topology_node_mark_xvp_size_inherited', 'topology_branch_can_follow_video_size'],
}
for f, names in absent.items():
    text = (w / f).read_text(errors='replace')
    found += ['%s: %s' % (f, n) for n in names if re.search(r'\b%s\b' % n, text)]
engine = (w / 'dlls/mfmediaengine/main.c').read_text(errors='replace')
if 'video_frame_sink_notify(engine->' in engine:
    found.append('main.c: video_frame_sink_notify(engine->...')
if 'if (FAILED(IMFMediaSession_Start(' in engine:
    found.append('main.c: the guarded session Start')
i = engine.index('static HRESULT media_engine_create_topology')
topology = engine[i:engine.index('\nstatic ', i + 10)]
if topology.index('media_engine_clear_presentation(engine)') > topology.index('IMFMediaSource_CreatePresentationDescriptor(source, &pd)'):
    found.append('create_topology(): the clear after stream selection')
if found:
    print(sys.argv[2] + ' parked code present: ' + '; '.join(found), file=sys.stderr)
    raise SystemExit(1)
PY
  fact "se4_${SE4_CURRENT_SERIES_ID}_parked_code_absent" passed
  python3 - "$WINE_TREE" "$current_label" "$SEEK_END_FORMS" <<'PY' || fail "$current_label end-of-stream loop guard is missing"
import sys
from pathlib import Path
engine = (Path(sys.argv[1]) / 'dlls/mfmediaengine/main.c').read_text(errors='replace')
i = engine.index('static BOOL media_engine_handle_ended(struct media_engine *engine)\n{')
ended = engine[i:engine.index('\n}\n', i)]
guard = '(engine->flags & FLAGS_ENGINE_LOOP) && !media_engine_seek_ends_playback(engine, 0.0)'
if sys.argv[3] == '1':
    # 0138 of the GE-Proton11-19 series moves the guarded test, unchanged, into media_engine_loops(); handle_ended() calls it.
    guarded = (('the guarded loop test in handle_ended(), through media_engine_loops()',
                'if (media_engine_loops(engine))' in ended),
               ('media_engine_loops(), defined once, returns the guarded loop test unchanged',
                engine.count('static BOOL media_engine_loops(const struct media_engine *engine)\n{\n    return ' + guard + ';\n}\n') == 1))
else:
    guarded = (('the guarded loop test in handle_ended()',
                'if ((engine->flags & FLAGS_ENGINE_LOOP) && !media_engine_seek_ends_playback(engine, 0.0))' in ended),)
missing = [what for what, ok in guarded + (
    ('no unguarded loop test in handle_ended()', '    if (engine->flags & FLAGS_ENGINE_LOOP)\n' not in ended),
    ('the helper, defined once',
     engine.count('static BOOL media_engine_seek_ends_playback(const struct media_engine *engine, double seektime)\n{') == 1),
    ('the seek path uses the helper', 'if (media_engine_seek_ends_playback(engine, seektime))' in engine)) if not ok]
if missing:
    print(sys.argv[2] + ' loop guard: ' + '; '.join(missing), file=sys.stderr)
    raise SystemExit(1)
PY
  fact "se4_${SE4_CURRENT_SERIES_ID}_loop_guard_present" passed
  if [[ "$SEEK_END_FORMS" == 1 ]]; then seek_end_forms_checked=$((seek_end_forms_checked + 1)); fi
fi
# Recorded only when the series declares the forms of a seek to the end and both checks that take them ran with them.
if [[ "$SEEK_END_FORMS" == 1 && "$seek_end_forms_checked" == 2 ]]; then
  fact se4_p20_seek_end_forms_audit passed
fi

fact structural_audit passed
