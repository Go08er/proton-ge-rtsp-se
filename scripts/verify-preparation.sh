#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SOURCE_DIR="${SOURCE_DIR:-$ROOT_DIR/sources/ge-proton11}"
PATCH_SERIES="$ROOT_DIR/patches/series"
WOW64_PROBE="$ROOT_DIR/patches/candidates/0001-winedmo-use-destroy-params-for-wow64-demuxer.patch"
PROTON_LAUNCHER_PATCHES=""
# shellcheck source=pinned-ge-common.sh
source "$ROOT_DIR/scripts/pinned-ge-common.sh"

fail() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

usage() {
  cat <<'EOF'
Usage: verify-preparation.sh --config FILE --series FILE

Run the static preparation, safety, and model gates for the current candidate
pin. The config is required: only the current pin is recognized (historical
pins stay immutable in config/ but are no longer re-verified here).
Set PREPARED_SOURCE and PREPARED_STATE explicitly to also check the prepared
tree against what its preparation recorded (the Wine tree's state digest and
the Wine source audit made once, at prepare); this does not substitute for
complete preparation provenance.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --config)
      [[ $# -ge 2 && -n "$2" ]] || { usage >&2; exit 2; }
      PINNED_GE_CONFIG="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    --series)
      [[ $# -ge 2 && -n "$2" ]] || { usage >&2; exit 2; }
      PATCH_SERIES="$2"
      shift 2
      ;;
    *)
      printf 'ERROR: unknown option: %s\n' "$1" >&2
      usage >&2
      exit 2
      ;;
  esac
done
[[ -n "${PINNED_GE_CONFIG:-}" ]] || { printf 'ERROR: --config is required\n' >&2; usage >&2; exit 2; }

PROJECT_HOME_PATTERN='(?<![A-Za-z0-9._~-])(?:/home/(?!runner/work/llvm-mingw(?:/|[^A-Za-z0-9._-]|$))[^ /]+|/Users/[^ /]+)'

mapfile -t SHELL_FILES < <(
  find "$ROOT_DIR/scripts" "$ROOT_DIR/tests/media" "$ROOT_DIR/tests/tooling" \
    "$ROOT_DIR/tests/media-engine-pause-scrub" \
    -maxdepth 1 \
    -type f -name '*.sh' -print | LC_ALL=C sort
)
[[ ${#SHELL_FILES[@]} -gt 0 ]] || fail "no shell files found"
bash -n "${SHELL_FILES[@]}"
bash -n "$ROOT_DIR"/config/*.env

if command -v shellcheck >/dev/null 2>&1; then
  # Config variables are consumed through strict indirect lookup in the shared
  # helper, which ShellCheck cannot model (SC2034). Follow that helper and keep
  # every other warning/error fatal.
  shellcheck -x -P "$ROOT_DIR/scripts" --severity=warning -e SC2034 \
    "$ROOT_DIR"/scripts/*.sh
  (
    cd "$ROOT_DIR/tests/media"
    shellcheck -x ./*.sh
  )
  (
    cd "$ROOT_DIR/tests/tooling"
    shellcheck -x ./*.sh
  )
  (
    cd "$ROOT_DIR/tests/media-engine-pause-scrub"
    shellcheck -x ./run_runtime_probe.sh ./test_runner_guards.sh
  )
else
  printf 'NOTE: shellcheck is unavailable outside the project Nix shell.\n'
fi

if command -v nix-instantiate >/dev/null 2>&1; then
  nix-instantiate --parse "$ROOT_DIR/shell.nix" >/dev/null
fi

if [[ -d "$SOURCE_DIR/wine/.git" || -f "$SOURCE_DIR/wine/.git" ]]; then
  if git -C "$SOURCE_DIR/wine" apply --check "$WOW64_PROBE"; then
    printf 'WOW64 teardown defect remains present in the local Wine research source; Alpha patch 3 carries the correction.\n'
  elif sed -n '/static NTSTATUS wow64_demuxer_destroy/,/^}/p' \
      "$SOURCE_DIR/wine/dlls/winedmo/unixlib.c" \
      | rg -q 'struct demuxer_destroy_params'; then
    printf 'WOW64 teardown correction is already implemented by the local Wine source.\n'
  else
    fail "WOW64 teardown probe neither applies nor finds an upstream correction"
  fi
else
  printf 'NOTE: Wine source is unavailable; WOW64 teardown probe skipped.\n'
fi

if [[ -e "$SOURCE_DIR/ffmpeg/.git" ]]; then
  "$ROOT_DIR/scripts/audit-ffmpeg-source.sh" --source "$SOURCE_DIR" >/dev/null
else
  printf 'NOTE: FFmpeg source is unavailable; source dependency audit skipped.\n'
fi

pinned_ge_load_config
[[ "$PIN_SCHEMA_VERSION" == 5 ]] \
  || fail "selected security-refresh build does not use pin schema 5"
[[ "$PINNED_GE_HAS_RETAINED_RESUME" == 0 ]] \
  || fail "fresh selected pin carries misleading old-base resume provenance"
case "$PIN_ID" in
  ge-proton11-16-se4-p19)
    # SE4-P19 (P19-A, 2026-12-08): GE-Proton11-16, SE4-P18's pin with only PIN_ID, PIN_BUILD_NAME and the header changed, and
    # SE4-P18's series with 0119, 0120 and 0122 added at its end. SE4-P18's arm left this case with the SE4-P19 pin commit
    # (SE4-P17's with the SE4-P18 pin commit, SE4-P16's with the SE4-P17 pin commit, SE4-P15's with the SE4-P16 pin commit,
    # SE4-P14's with SE4-P15 commit B); their pins, series and patch dirs are bound by the locked-sha256 gates of record.
    # SE4-P16 commit C (2026-12-06) repealed the dual-DXVK mode: the pin selects launcher policy upstream, drops the
    # PIN_DXVK_LEGACY_* keys and binds the stock GE-Proton11-16 reference of the artifact's single-DXVK checks (PIN_STOCK_*); the
    # SE4-P17, SE4-P18 and SE4-P19 pins keep all of it. The pin file's sha256
    # binds every pin field (GE ref/commit/tree, Wine, the FFmpeg
    # modules and companions, the launcher policy, the layout keys, the final Wine diff-check, the stock DXVK reference), so this arm
    # checks that sha256 and the series digest, the pinned companion files against the pin's hashes, and the series/pin rules below.
    # (SE4-P15 commit A cut the per-field literals that repeated what the sha256 binds.) The two digest-derived lines are rewritten by
    # the scaffold's finalize step.
    selected_pin_sha256=14b9dc84594386eb457129edaf1413f6ec4dacfde9299c9138d13e21e6c34c5a # P19-FINALIZE:pin-sha256
    # Series digest of patches/series-ge-proton11-16-se4-p19 (pinned_ge_series_digest).
    selected_residual_digest=dbdbc36691d770b18eabd2617ea484bea3c621576a7bd9e03e1a2a62281fbf4b # P19-FINALIZE:series-digest
    [[ "$(pinned_ge_sha256 "$PINNED_GE_CONFIG_PATH")" == "$selected_pin_sha256" ]] \
      || fail "$PIN_ID pin file differs from its reviewed sha256"
    pinned_ge_rtsps_transport_patch >/dev/null
    pinned_ge_http_seek_patch >/dev/null
    pinned_ge_mpegvideo_build_patch >/dev/null
    pinned_ge_http_filesize_patch >/dev/null
    pinned_ge_http_chunkend_patch >/dev/null
    pinned_ge_hls_early_seek_patch >/dev/null
    pinned_ge_hls_init_config_patch >/dev/null
    # The FFmpeg thread wake-fd companion, applied after the HLS init-config companion. WineDMO patch 0064 links
    # avformat_set_thread_wake_fd, so 0064 and this companion must enter the same full build.
    pinned_ge_wake_fd_patch >/dev/null
    [[ "$(pinned_ge_wake_fd_blob_entries | wc -l)" -ge 2 \
        && -n "$(pinned_ge_wake_fd_blob libavformat/rtsp.c)" && -n "$(pinned_ge_wake_fd_blob libavformat/hls.c)" ]] \
      || fail "SE4-P19 requires the FFmpeg wake-fd companion's postimage blobs"
    # The read-only FFmpeg exports companion, applied after the wake-fd one. WineDMO 0112c reads its two options, so a series with
    # 0112c requires it and both enter the same full build.
    if grep -Eq '(^|/)0112c-winedmo-read-on-while-starved-only-from-an-input-known-to-end\.patch$' "$PATCH_SERIES"; then
      [[ -n "${PIN_FFMPEG_EXPORTS_PATCH_SHA256:-}" ]] || fail "SE4-P19 with 0112c requires the FFmpeg exports companion"
    fi
    if [[ -n "${PIN_FFMPEG_EXPORTS_PATCH_SHA256:-}" ]]; then
      pinned_ge_ffmpeg_exports_patch >/dev/null
      [[ -n "$(pinned_ge_ffmpeg_exports_blob libavformat/http.c)" && -n "$(pinned_ge_ffmpeg_exports_blob libavformat/hls.c)" ]] \
        || fail "SE4-P19's FFmpeg exports companion must bind libavformat/http.c and libavformat/hls.c"
    fi
    # WineDMO 0113 sets the companion's close_delimited_eof (F2(a)), so a series with 0113 requires a pinned companion that adds it
    # (0113 alone would silently keep the replay loop).
    if grep -Eq '(^|/)0113-winedmo-end-a-close-delimited-http-response-at-its-orderly-close\.patch$' "$PATCH_SERIES"; then
      [[ -n "${PIN_FFMPEG_EXPORTS_PATCH_SHA256:-}" ]] && pinned_ge_ffmpeg_exports_option_names | grep -qx close_delimited_eof \
        || fail "SE4-P19 with 0113 requires an FFmpeg exports companion that adds close_delimited_eof"
    fi
    pinned_ge_aac_parser_build_patch >/dev/null
    # Single DXVK (SE4-P16 commit C): GE-Proton11-16's unmodified launcher, no repealed PIN_DXVK_LEGACY_* key in the pin file,
    # and the whole stock reference of the artifact's single-DXVK checks.
    [[ "$PIN_PROTON_LAUNCHER_POLICY" == upstream ]] \
      || fail "SE4-P19 ships GE-Proton11-16's single DXVK and its launcher (policy upstream)"
    ! grep -q '^[[:space:]]*PIN_DXVK_LEGACY_' "$PINNED_GE_CONFIG_PATH" \
      || fail "SE4-P19's pin carries a PIN_DXVK_LEGACY_* key of the repealed dual-DXVK mode"
    pinned_ge_require_stock_dxvk_reference || fail "SE4-P19's pin lacks the stock GE-Proton11-16 DXVK reference"
    single_dxvk_stock=GE-Proton11-16
    ;;
  ge-proton11-18-se4-p20)
    # SE4-P20 (P20-PIN, 2026-12-12): GE-Proton11-18 (cb203ca4, Wine 7f082c6b), SE4-P19's pin moved to the new base (GE source
    # keys, driver, Wine, the two manifests, the 0149 skip beside rtworkq, the stock GE-Proton11-18 reference), and SE4-P19's
    # series ported to it (59 patches; 0003, 0005, 0042, 0116 and 0120 reworked), then 0123 to 0128 and 0130 to 0132
    # (68 patches; p20-src-4).
    # SE4-P19's arm above stays: SE4-P19's pin is still selectable on GE-Proton11-16 and behaves exactly as before. The single
    # DXVK of SE4-P16 commit C is kept (launcher policy upstream, no PIN_DXVK_LEGACY_* key, the PIN_STOCK_* reference, here
    # stock GE-Proton11-18's). The pin file's sha256 binds every pin field, so this arm checks it, the series digest, the
    # pinned companion files and the series/pin rules below.
    # The two digest-derived lines are rewritten when the pin or the series changes (P20-FINALIZE anchors).
    selected_pin_sha256=e96d427ec4a7762cbc3d0bf145b62d7836db0d16e67c3b0a5e16848d7da5f1e1 # P20-FINALIZE:pin-sha256
    # Series digest of patches/series-ge-proton11-18-se4-p20 (pinned_ge_series_digest).
    selected_residual_digest=26ea7378e44d7d6b60cf6dd599cebd986534b5af66d3f5954ccae6dfeeef93d6 # P20-FINALIZE:series-digest
    [[ "$(pinned_ge_sha256 "$PINNED_GE_CONFIG_PATH")" == "$selected_pin_sha256" ]] \
      || fail "$PIN_ID pin file differs from its reviewed sha256"
    pinned_ge_rtsps_transport_patch >/dev/null
    pinned_ge_http_seek_patch >/dev/null
    pinned_ge_mpegvideo_build_patch >/dev/null
    pinned_ge_http_filesize_patch >/dev/null
    pinned_ge_http_chunkend_patch >/dev/null
    pinned_ge_hls_early_seek_patch >/dev/null
    pinned_ge_hls_init_config_patch >/dev/null
    # The FFmpeg thread wake-fd companion, applied after the HLS init-config companion. WineDMO patch 0064 links
    # avformat_set_thread_wake_fd, so 0064 and this companion must enter the same full build.
    pinned_ge_wake_fd_patch >/dev/null
    [[ "$(pinned_ge_wake_fd_blob_entries | wc -l)" -ge 2 \
        && -n "$(pinned_ge_wake_fd_blob libavformat/rtsp.c)" && -n "$(pinned_ge_wake_fd_blob libavformat/hls.c)" ]] \
      || fail "SE4-P20 requires the FFmpeg wake-fd companion's postimage blobs"
    # The read-only FFmpeg exports companion, applied after the wake-fd one. WineDMO 0112c reads its two options, so a series with
    # 0112c requires it and both enter the same full build.
    if grep -Eq '(^|/)0112c-winedmo-read-on-while-starved-only-from-an-input-known-to-end\.patch$' "$PATCH_SERIES"; then
      [[ -n "${PIN_FFMPEG_EXPORTS_PATCH_SHA256:-}" ]] || fail "SE4-P20 with 0112c requires the FFmpeg exports companion"
    fi
    if [[ -n "${PIN_FFMPEG_EXPORTS_PATCH_SHA256:-}" ]]; then
      pinned_ge_ffmpeg_exports_patch >/dev/null
      [[ -n "$(pinned_ge_ffmpeg_exports_blob libavformat/http.c)" && -n "$(pinned_ge_ffmpeg_exports_blob libavformat/hls.c)" ]] \
        || fail "SE4-P20's FFmpeg exports companion must bind libavformat/http.c and libavformat/hls.c"
    fi
    # WineDMO 0113 sets the companion's close_delimited_eof (F2(a)), so a series with 0113 requires a pinned companion that adds it
    # (0113 alone would silently keep the replay loop).
    if grep -Eq '(^|/)0113-winedmo-end-a-close-delimited-http-response-at-its-orderly-close\.patch$' "$PATCH_SERIES"; then
      [[ -n "${PIN_FFMPEG_EXPORTS_PATCH_SHA256:-}" ]] && pinned_ge_ffmpeg_exports_option_names | grep -qx close_delimited_eof \
        || fail "SE4-P20 with 0113 requires an FFmpeg exports companion that adds close_delimited_eof"
    fi
    pinned_ge_aac_parser_build_patch >/dev/null
    # Single DXVK (SE4-P16 commit C): GE-Proton11-18's unmodified launcher, no repealed PIN_DXVK_LEGACY_* key in the pin file,
    # and the whole stock reference of the artifact's single-DXVK checks.
    [[ "$PIN_PROTON_LAUNCHER_POLICY" == upstream ]] \
      || fail "SE4-P20 ships GE-Proton11-18's single DXVK and its launcher (policy upstream)"
    ! grep -q '^[[:space:]]*PIN_DXVK_LEGACY_' "$PINNED_GE_CONFIG_PATH" \
      || fail "SE4-P20's pin carries a PIN_DXVK_LEGACY_* key of the repealed dual-DXVK mode"
    pinned_ge_require_stock_dxvk_reference || fail "SE4-P20's pin lacks the stock GE-Proton11-18 DXVK reference"
    single_dxvk_stock=GE-Proton11-18
    ;;
  ge-proton11-19-se4-p20)
    # SE4-P20 on GE-Proton11-19: the 68 patches of the GE-Proton11-18 series, then the eight of patches/ge-proton11-19-se4-p20/.
    # The pin file's sha256 binds every pin field, so this arm checks it, the series digest, the exact list of the finished Wine
    # files, the pinned FFmpeg patches and the rules below. The three lines with an anchor change with the pin, the series or
    # the list.
    selected_pin_sha256=2540780c3cc3af12deba73e836610f8f2580708eec0fea2012d25714f8848486 # P20-1119-FINALIZE:pin-sha256
    # Series digest of patches/series-ge-proton11-19-se4-p20-release (pinned_ge_series_digest).
    selected_residual_digest=dc46c4b903cad483500881cd84ae6e167e99e296fc9e1613a45cf4c7d93f20ba # P20-1119-FINALIZE:series-digest
    selected_wine_files_sha256=a658ad53ee4c9433cc53b395fc4d43ae925fe01b4837ef9ec8001bb6d9c5691e # P20-1119-FINALIZE:wine-files
    [[ "$(pinned_ge_sha256 "$ROOT_DIR/config/wine-files-ge-proton11-19-se4-p20.tsv")" == "$selected_wine_files_sha256" ]] \
      || fail "$PIN_ID list of finished Wine files differs from its reviewed sha256"
    [[ "$(pinned_ge_sha256 "$PINNED_GE_CONFIG_PATH")" == "$selected_pin_sha256" ]] \
      || fail "$PIN_ID pin file differs from its reviewed sha256"
    pinned_ge_rtsps_transport_patch >/dev/null
    pinned_ge_http_seek_patch >/dev/null
    pinned_ge_mpegvideo_build_patch >/dev/null
    pinned_ge_http_filesize_patch >/dev/null
    pinned_ge_http_chunkend_patch >/dev/null
    pinned_ge_hls_early_seek_patch >/dev/null
    pinned_ge_hls_init_config_patch >/dev/null
    # The FFmpeg thread wake-fd companion, applied after the HLS init-config companion. WineDMO patch 0064 links
    # avformat_set_thread_wake_fd, so 0064 and this companion must enter the same full build.
    pinned_ge_wake_fd_patch >/dev/null
    [[ "$(pinned_ge_wake_fd_blob_entries | wc -l)" -ge 2 \
        && -n "$(pinned_ge_wake_fd_blob libavformat/rtsp.c)" && -n "$(pinned_ge_wake_fd_blob libavformat/hls.c)" ]] \
      || fail "SE4-P20 on GE-Proton11-19 requires the FFmpeg wake-fd companion's postimage blobs"
    # The read-only FFmpeg exports companion, applied after the wake-fd one. WineDMO 0112c reads its two options, so a series with
    # 0112c requires it and both enter the same full build.
    if grep -Eq '(^|/)0112c-winedmo-read-on-while-starved-only-from-an-input-known-to-end\.patch$' "$PATCH_SERIES"; then
      [[ -n "${PIN_FFMPEG_EXPORTS_PATCH_SHA256:-}" ]] || fail "SE4-P20 on GE-Proton11-19 with 0112c requires the FFmpeg exports companion"
    fi
    if [[ -n "${PIN_FFMPEG_EXPORTS_PATCH_SHA256:-}" ]]; then
      pinned_ge_ffmpeg_exports_patch >/dev/null
      [[ -n "$(pinned_ge_ffmpeg_exports_blob libavformat/http.c)" && -n "$(pinned_ge_ffmpeg_exports_blob libavformat/hls.c)" ]] \
        || fail "SE4-P20 on GE-Proton11-19's FFmpeg exports companion must bind libavformat/http.c and libavformat/hls.c"
    fi
    # WineDMO 0113 sets the companion's close_delimited_eof (F2(a)), so a series with 0113 requires a pinned companion that adds it
    # (0113 alone would silently keep the replay loop).
    if grep -Eq '(^|/)0113-winedmo-end-a-close-delimited-http-response-at-its-orderly-close\.patch$' "$PATCH_SERIES"; then
      [[ -n "${PIN_FFMPEG_EXPORTS_PATCH_SHA256:-}" ]] && pinned_ge_ffmpeg_exports_option_names | grep -qx close_delimited_eof \
        || fail "SE4-P20 on GE-Proton11-19 with 0113 requires an FFmpeg exports companion that adds close_delimited_eof"
    fi
    # The FFmpeg patch for HLS and RTMP, applied last, so its files are the final ones. Patch 0133 sets the two options it adds.
    pinned_ge_ffmpeg_hls_rtmp_patch >/dev/null
    [[ "$(pinned_ge_ffmpeg_hls_rtmp_blob_entries | wc -l)" == 3 && -n "$(pinned_ge_ffmpeg_hls_rtmp_blob libavformat/hls.c)" \
        && -n "$(pinned_ge_ffmpeg_hls_rtmp_blob libavformat/rtmpproto.c)" \
        && -n "$(pinned_ge_ffmpeg_hls_rtmp_blob libavformat/tls_gnutls.c)" ]] \
      || fail "SE4-P20 on GE-Proton11-19 requires the FFmpeg HLS and RTMP patch and its three files"
    pinned_ge_aac_parser_build_patch >/dev/null
    # GE-Proton11-19's Makefile.in enables FFmpeg's crypto, rtmp and rtmps protocols itself: no crypto build module, and the
    # rtmp and rtmps protocols are pinned (the loader, prepare, build and artifact checks read both keys).
    pinned_ge_ffmpeg_crypto_module_absent && [[ "${PIN_FFMPEG_GE_EXTRA_PROTOCOLS:-}" == rtmp,rtmps ]] \
      || fail "SE4-P20 on GE-Proton11-19 applies no FFmpeg crypto build module and pins GE's rtmp and rtmps protocols"
    # Single DXVK (SE4-P16 commit C): GE-Proton11-19's unmodified launcher, no repealed PIN_DXVK_LEGACY_* key in the pin file,
    # and the whole stock reference of the artifact's single-DXVK checks.
    [[ "$PIN_PROTON_LAUNCHER_POLICY" == upstream ]] \
      || fail "SE4-P20 on GE-Proton11-19 ships GE-Proton11-19's single DXVK and its launcher (policy upstream)"
    ! grep -q '^[[:space:]]*PIN_DXVK_LEGACY_' "$PINNED_GE_CONFIG_PATH" \
      || fail "SE4-P20's GE-Proton11-19 pin carries a PIN_DXVK_LEGACY_* key of the repealed dual-DXVK mode"
    pinned_ge_require_stock_dxvk_reference || fail "SE4-P20's GE-Proton11-19 pin lacks the stock GE-Proton11-19 DXVK reference"
    single_dxvk_stock=GE-Proton11-19
    ;;
  ge-proton11-19-se4-p21)
    # SE4-P21: SE4-P20.1 (the arm above, which stays) with the one Wine patch of patches/ge-proton11-19-se4-p21/ and two more
    # FFmpeg patches.
    # The pin file's sha256 binds every pin field, so this arm checks it, the series digest, the exact list of the finished Wine
    # files, the pinned FFmpeg patches and the rules below. The three lines with an anchor change with the pin, the series or
    # the list.
    selected_pin_sha256=b9953fe48d641eab97fd23eec88cb01ee1ed3b56a0cd0f73734610b997024b4f # P21-1119-FINALIZE:pin-sha256
    # Series digest of patches/series-ge-proton11-19-se4-p21-release (pinned_ge_series_digest).
    selected_residual_digest=b45156b4066be22609e7aa40f675fa0c4ee42c5891cb1156ab549565867d3026 # P21-1119-FINALIZE:series-digest
    selected_wine_files_sha256=9877dd40d322081ce46d24ef9570ff879be27d80d6248d319a89051dd401b832 # P21-1119-FINALIZE:wine-files
    [[ "$(pinned_ge_sha256 "$ROOT_DIR/config/wine-files-ge-proton11-19-se4-p21.tsv")" == "$selected_wine_files_sha256" ]] \
      || fail "$PIN_ID list of finished Wine files differs from its reviewed sha256"
    [[ "$(pinned_ge_sha256 "$PINNED_GE_CONFIG_PATH")" == "$selected_pin_sha256" ]] \
      || fail "$PIN_ID pin file differs from its reviewed sha256"
    pinned_ge_rtsps_transport_patch >/dev/null
    pinned_ge_http_seek_patch >/dev/null
    pinned_ge_mpegvideo_build_patch >/dev/null
    pinned_ge_http_filesize_patch >/dev/null
    pinned_ge_http_chunkend_patch >/dev/null
    pinned_ge_hls_early_seek_patch >/dev/null
    pinned_ge_hls_init_config_patch >/dev/null
    # The FFmpeg thread wake-fd companion, applied after the HLS init-config companion. WineDMO patch 0064 links
    # avformat_set_thread_wake_fd, so 0064 and this companion must enter the same full build.
    pinned_ge_wake_fd_patch >/dev/null
    [[ "$(pinned_ge_wake_fd_blob_entries | wc -l)" -ge 2 \
        && -n "$(pinned_ge_wake_fd_blob libavformat/rtsp.c)" && -n "$(pinned_ge_wake_fd_blob libavformat/hls.c)" ]] \
      || fail "SE4-P21 requires the FFmpeg wake-fd companion's postimage blobs"
    # The read-only FFmpeg exports companion, applied after the wake-fd one. WineDMO 0112c reads its two options, so a series with
    # 0112c requires it and both enter the same full build.
    if grep -Eq '(^|/)0112c-winedmo-read-on-while-starved-only-from-an-input-known-to-end\.patch$' "$PATCH_SERIES"; then
      [[ -n "${PIN_FFMPEG_EXPORTS_PATCH_SHA256:-}" ]] || fail "SE4-P21 with 0112c requires the FFmpeg exports companion"
    fi
    if [[ -n "${PIN_FFMPEG_EXPORTS_PATCH_SHA256:-}" ]]; then
      pinned_ge_ffmpeg_exports_patch >/dev/null
      [[ -n "$(pinned_ge_ffmpeg_exports_blob libavformat/http.c)" && -n "$(pinned_ge_ffmpeg_exports_blob libavformat/hls.c)" ]] \
        || fail "SE4-P21's FFmpeg exports companion must bind libavformat/http.c and libavformat/hls.c"
    fi
    # WineDMO 0113 sets the companion's close_delimited_eof (F2(a)), so a series with 0113 requires a pinned companion that adds it
    # (0113 alone would silently keep the replay loop).
    if grep -Eq '(^|/)0113-winedmo-end-a-close-delimited-http-response-at-its-orderly-close\.patch$' "$PATCH_SERIES"; then
      [[ -n "${PIN_FFMPEG_EXPORTS_PATCH_SHA256:-}" ]] && pinned_ge_ffmpeg_exports_option_names | grep -qx close_delimited_eof \
        || fail "SE4-P21 with 0113 requires an FFmpeg exports companion that adds close_delimited_eof"
    fi
    # The FFmpeg patch for HLS and RTMP, applied after the exports one. Patch 0133 sets the two options it adds.
    pinned_ge_ffmpeg_hls_rtmp_patch >/dev/null
    [[ "$(pinned_ge_ffmpeg_hls_rtmp_blob_entries | wc -l)" == 3 && -n "$(pinned_ge_ffmpeg_hls_rtmp_blob libavformat/hls.c)" \
        && -n "$(pinned_ge_ffmpeg_hls_rtmp_blob libavformat/rtmpproto.c)" \
        && -n "$(pinned_ge_ffmpeg_hls_rtmp_blob libavformat/tls_gnutls.c)" ]] \
      || fail "SE4-P21 requires the FFmpeg HLS and RTMP patch and its three files"
    # The two late FFmpeg patches, applied last, so their files are the final ones.
    pinned_ge_ffmpeg_late_patch RTMP_REPLY >/dev/null
    pinned_ge_ffmpeg_late_patch HOST_LOOKUP >/dev/null
    [[ "$(pinned_ge_ffmpeg_companion_blob_entries PIN_FFMPEG_RTMP_REPLY_BLOBS | cut -f1 | paste -sd ' ')" \
          == 'doc/protocols.texi libavformat/rtmpproto.c' \
        && "$(pinned_ge_ffmpeg_companion_blob_entries PIN_FFMPEG_HOST_LOOKUP_BLOBS | cut -f1 | paste -sd ' ')" \
          == 'libavformat/avio.c libavformat/http.c libavformat/tcp.c libavformat/tests/noproxy.c libavformat/tls_mbedtls.c libavformat/url.h' ]] \
      || fail "SE4-P21 requires the FFmpeg patches for a failed RTMP reply and an unknown host with exactly their files"
    pinned_ge_aac_parser_build_patch >/dev/null
    # GE-Proton11-19's Makefile.in enables FFmpeg's crypto, rtmp and rtmps protocols itself: no crypto build module, and the
    # rtmp and rtmps protocols are pinned (the loader, prepare, build and artifact checks read both keys).
    pinned_ge_ffmpeg_crypto_module_absent && [[ "${PIN_FFMPEG_GE_EXTRA_PROTOCOLS:-}" == rtmp,rtmps ]] \
      || fail "SE4-P21 applies no FFmpeg crypto build module and pins GE's rtmp and rtmps protocols"
    # Single DXVK (SE4-P16 commit C): GE-Proton11-19's unmodified launcher, no repealed PIN_DXVK_LEGACY_* key in the pin file,
    # and the whole stock reference of the artifact's single-DXVK checks.
    [[ "$PIN_PROTON_LAUNCHER_POLICY" == upstream ]] \
      || fail "SE4-P21 ships GE-Proton11-19's single DXVK and its launcher (policy upstream)"
    ! grep -q '^[[:space:]]*PIN_DXVK_LEGACY_' "$PINNED_GE_CONFIG_PATH" \
      || fail "SE4-P21's pin carries a PIN_DXVK_LEGACY_* key of the repealed dual-DXVK mode"
    pinned_ge_require_stock_dxvk_reference || fail "SE4-P21's pin lacks the stock GE-Proton11-19 DXVK reference"
    single_dxvk_stock=GE-Proton11-19
    ;;
  *)
    fail "verify-preparation does not recognize selected pin $PIN_ID"
    ;;
esac
# Selected by the pin's launcher policy; empty for the unmodified upstream launcher. (After the pin case, so an unrecognized pin
# is named as such before its launcher policy is resolved.)
PROTON_LAUNCHER_PATCHES="$(pinned_ge_launcher_patch_files)"
[[ "$PIN_PACKAGE_RELEASE" == 0 ]] \
  || fail "selected game-test series must remain PACKAGE_RELEASE=0"
# The reviewed CPU budget of every SE3/SE4 candidate: global 8, Make 4, Ninja 2.
expected_default_jobs=8
expected_default_make_jobs=4
[[ "$PIN_DEFAULT_JOBS" == "$expected_default_jobs" && "$PIN_DEFAULT_MAKE_JOBS" == "$expected_default_make_jobs" \
    && "$PIN_DEFAULT_NINJA_JOBS" == 2 ]] \
  || fail "scheduler defaults differ from this candidate's reviewed CPU budget"
default_schedule="$(pinned_ge_resolve_job_schedule \
  "$PIN_DEFAULT_JOBS" "" "")"
expected_schedule="$(printf '%s\t%s\t2\t%s' "$expected_default_jobs" "$expected_default_make_jobs" "$expected_default_jobs")"
[[ "$default_schedule" == "$expected_schedule" ]] \
  || fail "default scheduler decomposition differs from the selected CPU budget"
lower_schedule="$(pinned_ge_resolve_job_schedule 4 "" "")"
[[ "$lower_schedule" == $'4\t4\t1\t4' ]] \
  || fail "lower global budget did not derive a conservative schedule"
if pinned_ge_validate_job_schedule 16 9 2 >/dev/null 2>&1; then
  fail "oversubscribed 9x2 schedule was accepted under global budget 16"
fi
if pinned_ge_resolve_job_schedule 17 "" "" >/dev/null 2>&1; then
  fail "global schedule above the accepted cap 16 was accepted"
fi
prepared_source="${PREPARED_SOURCE:-$(pinned_ge_default_source)}"
prepared_state="${PREPARED_STATE:-$(pinned_ge_default_state_dir)}"
if [[ -e "$prepared_source/wine/.git" \
    && -f "$prepared_state/prepared-source.tsv" ]]; then
  pinned_ge_require_prepared_media_provenance \
    "$prepared_source" "$prepared_state" "$PATCH_SERIES"
  if [[ "$PINNED_GE_HAS_PATCH_OVERLAP" == 1 ]]; then
    pinned_ge_require_prepared_patch_overlap_provenance \
      "$prepared_source" "$prepared_state"
  fi
  printf 'Prepared media cleanup, diff baseline, and zero-reference provenance passed.\n'
  # The prepared-tree counterparts of the artifact's single-DXVK checks (SE4-P16 commit C).
  pinned_ge_require_single_dxvk_prepared "$prepared_source" "$prepared_state/prepared-source.tsv"
  printf 'Prepared tree is single-DXVK: stock %s launcher, no dxvk-legacy export, module or record.\n' "$single_dxvk_stock"
else
  printf 'NOTE: complete pinned prepared tree is unavailable; live media provenance check skipped.\n'
fi
printf 'Pinned scheduler uses global=%s, Make=%s, Ninja=%s and rejects product overflow.\n' \
  "$PIN_DEFAULT_JOBS" "$PIN_DEFAULT_MAKE_JOBS" "$PIN_DEFAULT_NINJA_JOBS"
series_entries="$(pinned_ge_series_entries \
  "$ROOT_DIR/patches" "$PATCH_SERIES")"
[[ -n "$series_entries" ]] || fail "pinned Alpha patch series is empty"
mapfile -t series_paths <<<"$series_entries"
# Digest covers every ordered residual path AND every patch byte; no count
# or historical patch basename can stand in for this composition identity.
[[ "$(pinned_ge_series_digest "$ROOT_DIR/patches" "$PATCH_SERIES")" \
    == "$selected_residual_digest" ]] \
  || fail "$PIN_ID requires its exact reviewed Wine series composition"
ffmpeg_security_records="$(pinned_ge_ffmpeg_security_series_records \
  "$ROOT_DIR/patches/ffmpeg-security" \
  "$ROOT_DIR/patches/ffmpeg-security/series")"
[[ "$(wc -l <<<"$ffmpeg_security_records")" == 4 ]] \
  || fail "FFmpeg security series must contain the exact four reviewed patches"
ffmpeg_security_paths="$(pinned_ge_ffmpeg_security_touched_paths \
  "$ROOT_DIR/patches/ffmpeg-security" \
  "$ROOT_DIR/patches/ffmpeg-security/series")"
[[ "$ffmpeg_security_paths" == \
    $'libavcodec/magicyuv.c\nlibavformat/version_major.h' ]] \
  || fail "FFmpeg security series changed paths outside the reviewed pair"
# SE4-P20 on GE-Proton11-19: no crypto build module (PIN_FFMPEG_CRYPTO_MODULE=absent), so no crypto-build series to check.
if ! pinned_ge_ffmpeg_crypto_module_absent; then
crypto_build_record="$(pinned_ge_ffmpeg_crypto_build_patch_record \
  "$ROOT_DIR/patches/ffmpeg-build" "$(pinned_ge_ffmpeg_crypto_build_series)")"
[[ "$(wc -l <<<"$crypto_build_record")" == 1 ]] \
  || fail "FFmpeg crypto-build series must remain exactly one pinned patch"
fi
build_contrib_manifest="$(pinned_ge_build_contrib_manifest_path)"
build_contrib_entries="$(pinned_ge_build_contrib_entries "$build_contrib_manifest")"
mapfile -t parsed_build_contrib_entries <<<"$build_contrib_entries"
manifest_build_contrib_entry_count="$(
  awk -F '\t' '$1 == "entry" { count++ } END { print count + 0 }' \
    "$build_contrib_manifest"
)"
[[ "${#parsed_build_contrib_entries[@]}" \
    == "$manifest_build_contrib_entry_count" ]] \
  || fail \
    "parsed build-contrib entry count differs from the selected pin manifest"
if [[ -n "$PROTON_LAUNCHER_PATCHES" ]]; then
while IFS= read -r launcher_patch_file; do
  [[ -f "$launcher_patch_file" && ! -L "$launcher_patch_file" ]] \
    || fail "separate Proton launcher patch is absent or unsafe"
done <<<"$PROTON_LAUNCHER_PATCHES"
if [[ -e "$prepared_source/.git" \
    && -f "$prepared_state/prepared-source.tsv" ]]; then
  pinned_ge_require_launcher_patches_reversible "$prepared_source"
  [[ "$(pinned_ge_state_value \
      "$prepared_state/prepared-source.tsv" proton_launcher_patch_sha256)" \
      == "$(pinned_ge_launcher_patch_sha256)" ]] \
    || fail "prepared launcher-patch digest differs from project patch"
fi
elif [[ -e "$prepared_source/.git" && -f "$prepared_state/prepared-source.tsv" ]]; then
  pinned_ge_require_upstream_launcher "$prepared_source" "$prepared_source/proton"
  [[ "$(pinned_ge_state_value "$prepared_state/prepared-source.tsv" proton_launcher_patch)" == none \
      && "$(pinned_ge_state_value "$prepared_state/prepared-source.tsv" proton_launcher_patch_sha256)" \
        == "$(pinned_ge_launcher_patch_sha256)" ]] \
    || fail "prepared upstream launcher has inconsistent no-patch provenance"
fi
if [[ "$PIN_PROTON_LAUNCHER_POLICY" == upstream ]]; then
  printf '%s Wine media patches; upstream Proton launcher (no XRizer compatibility flag). PACKAGE_RELEASE=0.\n' "${#series_paths[@]}"
else
  printf '%s Wine media patches on %s; launcher policy %s. PACKAGE_RELEASE=0.\n' \
    "${#series_paths[@]}" "${PIN_SOURCE_REF#refs/tags/}" "$PIN_PROTON_LAUNCHER_POLICY"
fi

for privacy_fixture in \
    '/home/example/project' \
    '/Users/example/project' \
    'HOME=/home/example/project' \
    '](/home/example/project)' \
    'file:///home/example/project'; do
  printf '%s\n' "$privacy_fixture" \
    | rg --pcre2 -q -i "$PROJECT_HOME_PATTERN" \
    || fail "project privacy gate missed fixture: $privacy_fixture"
done
if printf 'https://vrchat.com/home/launch?worldId=fixture\n' \
    | rg --pcre2 -q -i "$PROJECT_HOME_PATTERN"; then
  fail "project privacy gate mistakes an HTTPS path for a local home path"
fi
if privacy_candidates="$(git -C "$ROOT_DIR" grep -I -n -i -E \
    '/home/|/Users/' -- . \
    ':!scripts/verify-preparation.sh' \
    ':!scripts/verify-pinned-ge-artifact.sh')"; then
  # Some Nix Git builds omit PCRE. Keep the same tracked-text/privacy scope,
  # using the already-required ripgrep PCRE engine for the precise predicate.
  if privacy_matches="$(printf '%s\n' "$privacy_candidates" \
      | rg --pcre2 -i "$PROJECT_HOME_PATTERN")"; then
    printf '%s\n' "$privacy_matches" >&2
    fail "personal absolute path found in project-facing text"
  else
    privacy_status=$?
    [[ "$privacy_status" == 1 ]] \
      || fail "could not filter tracked public text for personal paths"
  fi
else
  privacy_status=$?
  [[ "$privacy_status" == 1 ]] \
    || fail "could not scan every tracked public text file for personal paths"
fi

"$ROOT_DIR/tests/media/generate-fixture.sh" >/dev/null
python3 "$ROOT_DIR/tests/pcm-probe-control/test_model.py" >/dev/null
python3 "$ROOT_DIR/tests/tooling/test_launcher_policy.py" >/dev/null
python3 "$ROOT_DIR/tests/tooling/test_single_dxvk.py" >/dev/null
python3 "$ROOT_DIR/tests/tooling/test_crypto_series_selection.py" >/dev/null
python3 "$ROOT_DIR/tests/tooling/test_container_cpu_budget.py" >/dev/null
python3 "$ROOT_DIR/tests/tooling/test_ge119_hls_classification.py" >/dev/null
python3 "$ROOT_DIR/tests/network-terminal-error/test_seek_policy.py" >/dev/null
python3 "$ROOT_DIR/tests/tooling/test_wine_added_files.py" >/dev/null
python3 "$ROOT_DIR/tests/tooling/test_wine_file_list.py" >/dev/null
python3 "$ROOT_DIR/tests/tooling/test_package_identity.py" >/dev/null
python3 "$ROOT_DIR/tests/tooling/test_se4_p20_build_steps.py" >/dev/null   # of SE4-P21's script too
python3 "$ROOT_DIR/tests/tooling/test_wine_receipt.py" >/dev/null
python3 "$ROOT_DIR/tests/tooling/test_wine_fresh_setup.py" >/dev/null
python3 "$ROOT_DIR/tests/wine-header-compile/test_fresh_setup.py" >/dev/null
python3 "$ROOT_DIR/tests/avpro-audio-state/test_model.py" >/dev/null
python3 "$ROOT_DIR/tests/media-engine-pause-scrub/test_model.py" >/dev/null
python3 "$ROOT_DIR/tests/source-replacement-lifecycle/test_model.py" --series "$PATCH_SERIES" >/dev/null
if [[ -n "${PREPARED_SOURCE:-}" ]]; then
  # The Wine tree is audited once, at prepare (wine-source-audit.tsv). Later steps check the prepared Wine tree against the state
  # digest recorded with that audit, and the audit against its recorded sha256, instead of auditing again.
  prepared_audit="$prepared_state/wine-source-audit.tsv"
  [[ -f "$prepared_state/prepared-source.tsv" && -f "$prepared_audit" && ! -L "$prepared_audit" ]] \
    || fail "explicit PREPARED_SOURCE needs its prepared state (PREPARED_STATE) with the recorded Wine source audit"
  [[ "$(pinned_ge_repo_state_digest "$prepared_source/wine")" \
      == "$(pinned_ge_state_value "$prepared_state/prepared-source.tsv" wine_repo_state_sha256)" ]] \
    || fail "prepared Wine tree differs from the state digest recorded when it was audited"
  [[ "$(pinned_ge_sha256 "$prepared_audit")" \
      == "$(pinned_ge_state_value "$prepared_state/prepared-source.tsv" source_audit_sha256)" ]] \
    || fail "recorded Wine source audit differs from its prepared-state sha256"
  grep -Fxq $'structural_audit\tpassed' "$prepared_audit" \
    || fail "recorded Wine source audit did not pass"
  printf 'Prepared Wine tree matches its recorded state digest; the Wine source audit recorded at prepare passed.\n'
fi
PYTHONDONTWRITEBYTECODE=1 \
  python3 "$ROOT_DIR/tests/media-engine-pause-scrub/test_runtime_parser.py" >/dev/null
"$ROOT_DIR/tests/media-engine-pause-scrub/test_runner_guards.sh" >/dev/null
"$ROOT_DIR/tests/tooling/config-security.sh"
"$ROOT_DIR/tests/tooling/bootstrap-ownership.sh"
"$ROOT_DIR/tests/tooling/archive_security.py"
"$ROOT_DIR/tests/tooling/resume-build.sh"
bash "$ROOT_DIR/tests/tooling/submodule-reference.sh"
bash "$ROOT_DIR/tests/tooling/prefetch-build-contrib.sh"
python3 "$ROOT_DIR/tests/tooling/test_upstream_component.py"
python3 "$ROOT_DIR/tests/tooling/test_media_provenance.py"
python3 "$ROOT_DIR/tests/tooling/test_master_media_cleanup.py"
python3 "$ROOT_DIR/tests/tooling/test_master_mono_preparation.py"
python3 "$ROOT_DIR/tests/tooling/test_nvml_build_input.py"
python3 "$ROOT_DIR/tests/tooling/test_low_latency_manifest.py"
python3 "$ROOT_DIR/tests/tooling/test_artifact_privacy.py"
python3 "$ROOT_DIR/tests/tooling/test_ge_skip_patches.py"
python3 "$ROOT_DIR/tests/tooling/test_kit_hash.py" >/dev/null
python3 "$ROOT_DIR/tests/tooling/test_home_scan.py" >/dev/null

printf 'Preparation checks passed without building Proton.\n'
