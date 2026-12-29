#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=pinned-ge-common.sh
source "$ROOT_DIR/scripts/pinned-ge-common.sh"

SOURCE_DIR=""
STATE_DIR=""
PATCH_ROOT="$ROOT_DIR/patches/ffmpeg-security"
PATCH_SERIES="$ROOT_DIR/patches/ffmpeg-security/series"

usage() {
  cat <<'EOF'
Usage: apply-pinned-ffmpeg-security-series.sh [OPTIONS]

Strictly apply the exact, byte-pinned FFmpeg security backport series to the
pinned FFmpeg submodule and emit a deterministic application audit.

Options:
  --source DIR      prepared GE checkout containing the FFmpeg submodule
  --state-dir DIR   preparation audit/output directory
  --patch-root DIR  root containing the FFmpeg security series
  --series FILE     FFmpeg security patch series
  --config FILE     pinned GE snapshot config
  -h, --help        show this help
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --source)
      [[ $# -ge 2 && -n "$2" ]] || { usage >&2; exit 2; }
      SOURCE_DIR="$2"
      shift 2
      ;;
    --state-dir)
      [[ $# -ge 2 && -n "$2" ]] || { usage >&2; exit 2; }
      STATE_DIR="$2"
      shift 2
      ;;
    --patch-root)
      [[ $# -ge 2 && -n "$2" ]] || { usage >&2; exit 2; }
      PATCH_ROOT="$2"
      shift 2
      ;;
    --series)
      [[ $# -ge 2 && -n "$2" ]] || { usage >&2; exit 2; }
      PATCH_SERIES="$2"
      shift 2
      ;;
    --config)
      [[ $# -ge 2 && -n "$2" ]] || { usage >&2; exit 2; }
      PINNED_GE_CONFIG="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      printf 'ERROR: unknown option: %s\n' "$1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

pinned_ge_load_config
[[ "$PIN_SCHEMA_VERSION" == 5 ]] \
  || pinned_ge_fail "FFmpeg security application requires a schema-5 pin"
[[ -n "$SOURCE_DIR" ]] || SOURCE_DIR="$(pinned_ge_default_source)"
[[ -n "$STATE_DIR" ]] || STATE_DIR="$(pinned_ge_default_state_dir)"
SOURCE_DIR="$(realpath -e -- "$SOURCE_DIR")"
STATE_DIR="$(realpath -m -- "$STATE_DIR")"
PATCH_ROOT="$(realpath -e -- "$PATCH_ROOT")"
PATCH_SERIES="$(realpath -e -- "$PATCH_SERIES")"
pinned_ge_require_safe_absolute_path "GE source path" "$SOURCE_DIR"
pinned_ge_require_safe_absolute_path "GE state path" "$STATE_DIR"
[[ "$PATCH_ROOT" == "$ROOT_DIR/patches/ffmpeg-security" \
    && "$PATCH_SERIES" == "$PATCH_ROOT/series" ]] \
  || pinned_ge_fail "FFmpeg security series must use the project-pinned location"
[[ -e "$SOURCE_DIR/ffmpeg/.git" ]] \
  || pinned_ge_fail "FFmpeg submodule is not initialized"
[[ "$(pinned_ge_git -C "$SOURCE_DIR/ffmpeg" rev-parse HEAD)" \
    == "$PIN_FFMPEG_COMMIT" ]] \
  || pinned_ge_fail "FFmpeg security series targets a different base commit"
[[ -z "$(pinned_ge_git -C "$SOURCE_DIR/ffmpeg" \
    status --porcelain --untracked-files=all)" ]] \
  || pinned_ge_fail "FFmpeg must be pristine before security backports are applied"

records="$(pinned_ge_ffmpeg_security_series_records \
  "$PATCH_ROOT" "$PATCH_SERIES")"
[[ -n "$records" ]] || pinned_ge_fail "FFmpeg security series is empty"
fix_count="$(wc -l <<<"$records")"
expected_touched_paths="$(pinned_ge_ffmpeg_security_touched_paths \
  "$PATCH_ROOT" "$PATCH_SERIES")"
[[ -n "$expected_touched_paths" ]] \
  || pinned_ge_fail "FFmpeg security series has no touched source paths"
series_digest="$(pinned_ge_series_digest "$PATCH_ROOT" "$PATCH_SERIES")"

mkdir -p "$STATE_DIR"
AUDIT="$STATE_DIR/ffmpeg-security-patch-audit.tsv"
[[ ! -L "$AUDIT" ]] \
  || pinned_ge_fail "refusing symlinked FFmpeg security audit: $AUDIT"
audit_tmp="$(mktemp "$STATE_DIR/.ffmpeg-security-patch-audit.tsv.XXXXXX")"
trap 'rm -f -- "$audit_tmp"' EXIT

{
  printf 'ffmpeg_security_patch_audit_version\t1\n'
  printf 'base_commit\t%s\n' "$PIN_FFMPEG_COMMIT"
  printf 'fix_commits\t%s\n' "$PIN_FFMPEG_SECURITY_FIX_COMMITS"
  printf 'fix_count\t%s\n' "$fix_count"
  printf 'series_path\tpatches/ffmpeg-security/series\n'
  printf 'series_sha256\t%s\n' "$PIN_FFMPEG_SECURITY_SERIES_SHA256"
  printf 'series_digest\t%s\n' "$series_digest"
} >"$audit_tmp"

while IFS=$'\t' read -r index entry fix patch_sha numstat_sha; do
  patch_file="$PATCH_ROOT/$entry"
  pinned_ge_git -C "$SOURCE_DIR/ffmpeg" apply --check \
    --whitespace=error-all -- "$patch_file"
  pinned_ge_git -C "$SOURCE_DIR/ffmpeg" apply \
    --whitespace=error-all -- "$patch_file"
  printf 'patch\t%s\t%s\t%s\t%s\t%s\n' \
    "$index" "$entry" "$fix" "$patch_sha" "$numstat_sha" \
    >>"$audit_tmp"
done <<<"$records"

# The four security backports remain unchanged. The optional transport
# companion is separately pinned and recorded, never counted as another CVE.
if [[ -n "${PIN_FFMPEG_RTSPS_PATCH_SHA256:-}" ]]; then
  transport_patch="$(pinned_ge_rtsps_transport_patch)"
  pinned_ge_git -C "$SOURCE_DIR/ffmpeg" apply --check --whitespace=error-all -- "$transport_patch"
  pinned_ge_git -C "$SOURCE_DIR/ffmpeg" apply --whitespace=error-all -- "$transport_patch"
  [[ "$(pinned_ge_git -C "$SOURCE_DIR/ffmpeg" hash-object --no-filters -- libavformat/rtsp.c)" \
      == "$PIN_FFMPEG_RTSPS_RTSP_BLOB" ]] \
    || pinned_ge_fail "secure RTSP companion postimage differs from the pin"
  expected_touched_paths="$(printf '%s\nlibavformat/rtsp.c\n' "$expected_touched_paths" | LC_ALL=C sort -u)"
  printf 'rtsps_patch_sha256\t%s\nrtsps_rtsp_blob\t%s\n' \
    "$PIN_FFMPEG_RTSPS_PATCH_SHA256" "$PIN_FFMPEG_RTSPS_RTSP_BLOB" >>"$audit_tmp"
fi

if [[ -n "${PIN_FFMPEG_HTTP_SEEK_PATCH_SHA256:-}" ]]; then
  http_seek_patch="$(pinned_ge_http_seek_patch)"
  pinned_ge_git -C "$SOURCE_DIR/ffmpeg" apply --check --whitespace=error-all -- "$http_seek_patch"
  pinned_ge_git -C "$SOURCE_DIR/ffmpeg" apply --whitespace=error-all -- "$http_seek_patch"
  [[ "$(pinned_ge_git -C "$SOURCE_DIR/ffmpeg" hash-object --no-filters -- libavformat/http.c)" \
      == "$PIN_FFMPEG_HTTP_SEEK_HTTP_BLOB" ]] \
    || pinned_ge_fail "HTTP seek companion postimage differs from the pin"
  expected_touched_paths="$(printf '%s\nlibavformat/http.c\n' "$expected_touched_paths" | LC_ALL=C sort -u)"
  printf 'http_seek_patch_sha256\t%s\nhttp_seek_http_blob\t%s\n' \
    "$PIN_FFMPEG_HTTP_SEEK_PATCH_SHA256" "$PIN_FFMPEG_HTTP_SEEK_HTTP_BLOB" >>"$audit_tmp"
fi

if [[ -n "${PIN_FFMPEG_HTTP_FILESIZE_PATCH_SHA256:-}" ]]; then
  http_filesize_patch="$(pinned_ge_http_filesize_patch)"
  pinned_ge_git -C "$SOURCE_DIR/ffmpeg" apply --check --whitespace=error-all -- "$http_filesize_patch"
  pinned_ge_git -C "$SOURCE_DIR/ffmpeg" apply --whitespace=error-all -- "$http_filesize_patch"
  [[ "$(pinned_ge_git -C "$SOURCE_DIR/ffmpeg" hash-object --no-filters -- libavformat/http.c)" \
      == "$PIN_FFMPEG_HTTP_FILESIZE_HTTP_BLOB" ]] \
    || pinned_ge_fail "HTTP filesize companion postimage differs from the pin"
  printf 'http_filesize_patch_sha256\t%s\nhttp_filesize_http_blob\t%s\n' \
    "$PIN_FFMPEG_HTTP_FILESIZE_PATCH_SHA256" "$PIN_FFMPEG_HTTP_FILESIZE_HTTP_BLOB" >>"$audit_tmp"
fi

if [[ -n "${PIN_FFMPEG_HTTP_CHUNKEND_PATCH_SHA256:-}" ]]; then
  http_chunkend_patch="$(pinned_ge_http_chunkend_patch)"
  pinned_ge_git -C "$SOURCE_DIR/ffmpeg" apply --check --whitespace=error-all -- "$http_chunkend_patch"
  pinned_ge_git -C "$SOURCE_DIR/ffmpeg" apply --whitespace=error-all -- "$http_chunkend_patch"
  [[ "$(pinned_ge_git -C "$SOURCE_DIR/ffmpeg" hash-object --no-filters -- libavformat/http.c)" \
      == "$PIN_FFMPEG_HTTP_CHUNKEND_HTTP_BLOB" ]] \
    || pinned_ge_fail "HTTP chunked-end module postimage differs from the pin"
  printf 'http_chunkend_patch_sha256\t%s\nhttp_chunkend_http_blob\t%s\n' \
    "$PIN_FFMPEG_HTTP_CHUNKEND_PATCH_SHA256" "$PIN_FFMPEG_HTTP_CHUNKEND_HTTP_BLOB" >>"$audit_tmp"
fi

if [[ -n "${PIN_FFMPEG_HLS_EARLY_SEEK_PATCH_SHA256:-}" ]]; then
  hls_early_seek_patch="$(pinned_ge_hls_early_seek_patch)"
  pinned_ge_git -C "$SOURCE_DIR/ffmpeg" apply --check --whitespace=error-all -- "$hls_early_seek_patch"
  pinned_ge_git -C "$SOURCE_DIR/ffmpeg" apply --whitespace=error-all -- "$hls_early_seek_patch"
  [[ "$(pinned_ge_git -C "$SOURCE_DIR/ffmpeg" hash-object --no-filters -- libavformat/hls.c)" \
      == "$PIN_FFMPEG_HLS_EARLY_SEEK_HLS_BLOB" ]] \
    || pinned_ge_fail "HLS early-seek companion postimage differs from the pin"
  expected_touched_paths="$(printf '%s\nlibavformat/hls.c\n' "$expected_touched_paths" | LC_ALL=C sort -u)"
  printf 'hls_early_seek_patch_sha256\t%s\nhls_early_seek_hls_blob\t%s\n' \
    "$PIN_FFMPEG_HLS_EARLY_SEEK_PATCH_SHA256" "$PIN_FFMPEG_HLS_EARLY_SEEK_HLS_BLOB" >>"$audit_tmp"
fi

if [[ -n "${PIN_FFMPEG_HLS_INIT_CONFIG_PATCH_SHA256:-}" ]]; then
  hls_init_config_patch="$(pinned_ge_hls_init_config_patch)"
  pinned_ge_git -C "$SOURCE_DIR/ffmpeg" apply --check --whitespace=error-all -- "$hls_init_config_patch"
  pinned_ge_git -C "$SOURCE_DIR/ffmpeg" apply --whitespace=error-all -- "$hls_init_config_patch"
  [[ "$(pinned_ge_git -C "$SOURCE_DIR/ffmpeg" hash-object --no-filters -- libavformat/hls.c)" \
      == "$PIN_FFMPEG_HLS_INIT_CONFIG_HLS_BLOB" ]] \
    || pinned_ge_fail "HLS init-config companion postimage differs from the pin"
  printf 'hls_init_config_patch_sha256\t%s\nhls_init_config_hls_blob\t%s\n' \
    "$PIN_FFMPEG_HLS_INIT_CONFIG_PATCH_SHA256" "$PIN_FFMPEG_HLS_INIT_CONFIG_HLS_BLOB" >>"$audit_tmp"
fi

# SE4-P9: the thread wake-fd companion applies after the secure-RTSP and HLS init-config ones (last but for the SE4-P13 exports
# companion below, when pinned; its rtsp.c and
# hls.c preimages are their postimages). Every file it touches is bound by a pinned postimage blob.
if [[ -n "${PIN_FFMPEG_WAKE_FD_PATCH_SHA256:-}" ]]; then
  wake_fd_patch="$(pinned_ge_wake_fd_patch)"
  pinned_ge_git -C "$SOURCE_DIR/ffmpeg" apply --check --whitespace=error-all -- "$wake_fd_patch"
  pinned_ge_git -C "$SOURCE_DIR/ffmpeg" apply --whitespace=error-all -- "$wake_fd_patch"
  while IFS=$'\t' read -r wake_fd_path wake_fd_blob; do
    [[ "$(pinned_ge_git -C "$SOURCE_DIR/ffmpeg" hash-object --no-filters -- "$wake_fd_path")" == "$wake_fd_blob" ]] \
      || pinned_ge_fail "FFmpeg wake-fd companion postimage of $wake_fd_path differs from the pin"
    expected_touched_paths="$(printf '%s\n%s\n' "$expected_touched_paths" "$wake_fd_path" | LC_ALL=C sort -u)"
  done < <(pinned_ge_wake_fd_blob_entries)
  printf 'wake_fd_patch_sha256\t%s\nwake_fd_blobs\t%s\n' \
    "$PIN_FFMPEG_WAKE_FD_PATCH_SHA256" "$PIN_FFMPEG_WAKE_FD_BLOBS" >>"$audit_tmp"
fi

# SE4-P13 freeze (Q2): the read-only exports companion applies after the wake-fd one (its hls.c preimage is the wake-fd
# postimage). Every file it touches is bound by a pinned postimage blob.
if [[ -n "${PIN_FFMPEG_EXPORTS_PATCH_SHA256:-}" ]]; then
  exports_patch="$(pinned_ge_ffmpeg_exports_patch)"
  pinned_ge_git -C "$SOURCE_DIR/ffmpeg" apply --check --whitespace=error-all -- "$exports_patch"
  pinned_ge_git -C "$SOURCE_DIR/ffmpeg" apply --whitespace=error-all -- "$exports_patch"
  while IFS=$'\t' read -r exports_path exports_blob; do
    [[ "$(pinned_ge_git -C "$SOURCE_DIR/ffmpeg" hash-object --no-filters -- "$exports_path")" == "$exports_blob" ]] \
      || pinned_ge_fail "FFmpeg exports companion postimage of $exports_path differs from the pin"
    expected_touched_paths="$(printf '%s\n%s\n' "$expected_touched_paths" "$exports_path" | LC_ALL=C sort -u)"
  done < <(pinned_ge_ffmpeg_exports_blob_entries)
  printf 'exports_patch_sha256\t%s\nexports_blobs\t%s\n' \
    "$PIN_FFMPEG_EXPORTS_PATCH_SHA256" "$PIN_FFMPEG_EXPORTS_BLOBS" >>"$audit_tmp"
fi

# The HLS and RTMP companion applies after the exports one (its hls.c preimage is the exports postimage).
if [[ -n "${PIN_FFMPEG_HLS_RTMP_PATCH_SHA256:-}" ]]; then
  hls_rtmp_patch="$(pinned_ge_ffmpeg_hls_rtmp_patch)"
  pinned_ge_git -C "$SOURCE_DIR/ffmpeg" apply --check --whitespace=error-all -- "$hls_rtmp_patch"
  pinned_ge_git -C "$SOURCE_DIR/ffmpeg" apply --whitespace=error-all -- "$hls_rtmp_patch"
  while IFS=$'\t' read -r hls_rtmp_path hls_rtmp_blob; do
    [[ "$(pinned_ge_git -C "$SOURCE_DIR/ffmpeg" hash-object --no-filters -- "$hls_rtmp_path")" == "$hls_rtmp_blob" ]] \
      || pinned_ge_fail "FFmpeg HLS and RTMP companion postimage of $hls_rtmp_path differs from the pin"
    expected_touched_paths="$(printf '%s\n%s\n' "$expected_touched_paths" "$hls_rtmp_path" | LC_ALL=C sort -u)"
  done < <(pinned_ge_ffmpeg_hls_rtmp_blob_entries)
  printf 'hls_rtmp_patch_sha256\t%s\nhls_rtmp_blobs\t%s\n' \
    "$PIN_FFMPEG_HLS_RTMP_PATCH_SHA256" "$PIN_FFMPEG_HLS_RTMP_BLOBS" >>"$audit_tmp"
fi

# SE4-P21: the late companions apply last, in the order of pinned_ge_ffmpeg_late_companions. An earlier pin has none.
while IFS=$'\t' read -r late_key late_name late_label late_file; do
  late_sha="PIN_FFMPEG_${late_key}_PATCH_SHA256" late_blobs="PIN_FFMPEG_${late_key}_BLOBS"
  late_patch="$(pinned_ge_ffmpeg_late_patch "$late_key")"
  pinned_ge_git -C "$SOURCE_DIR/ffmpeg" apply --check --whitespace=error-all -- "$late_patch"
  pinned_ge_git -C "$SOURCE_DIR/ffmpeg" apply --whitespace=error-all -- "$late_patch"
  while IFS=$'\t' read -r late_path late_blob; do
    [[ "$(pinned_ge_git -C "$SOURCE_DIR/ffmpeg" hash-object --no-filters -- "$late_path")" == "$late_blob" ]] \
      || pinned_ge_fail "FFmpeg $late_label companion postimage of $late_path differs from the pin"
    expected_touched_paths="$(printf '%s\n%s\n' "$expected_touched_paths" "$late_path" | LC_ALL=C sort -u)"
  done < <(pinned_ge_ffmpeg_companion_blob_entries "$late_blobs")
  printf '%s_patch_sha256\t%s\n%s_blobs\t%s\n' "$late_name" "${!late_sha}" "$late_name" "${!late_blobs}" >>"$audit_tmp"
done < <(pinned_ge_ffmpeg_late_companions)

pinned_ge_git -C "$SOURCE_DIR/ffmpeg" diff --check
[[ -z "$(pinned_ge_git -C "$SOURCE_DIR/ffmpeg" \
    diff --name-only --cached --)" ]] \
  || pinned_ge_fail "FFmpeg security application unexpectedly staged changes"
[[ -z "$(pinned_ge_git -C "$SOURCE_DIR/ffmpeg" \
    ls-files --others --exclude-standard)" ]] \
  || pinned_ge_fail "FFmpeg security application created untracked files"
touched_paths="$(pinned_ge_git -C "$SOURCE_DIR/ffmpeg" \
  diff --name-only HEAD -- | LC_ALL=C sort -u)"
[[ "$touched_paths" == "$expected_touched_paths" ]] \
  || pinned_ge_fail "FFmpeg security application changed unexpected paths"
magicyuv_blob="$(pinned_ge_git -C "$SOURCE_DIR/ffmpeg" \
  hash-object --no-filters -- libavcodec/magicyuv.c)"
[[ "$magicyuv_blob" == "$PIN_FFMPEG_SECURITY_MAGICYUV_BLOB" ]] \
  || pinned_ge_fail "patched MagicYUV source differs from the pinned final blob"
tls_version_blob="$(pinned_ge_git -C "$SOURCE_DIR/ffmpeg" \
  hash-object --no-filters -- libavformat/version_major.h)"
[[ "$tls_version_blob" == "$PIN_FFMPEG_SECURITY_TLS_VERSION_BLOB" ]] \
  || pinned_ge_fail "patched TLS-default header differs from the pinned final blob"
repo_state="$(pinned_ge_repo_state_digest "$SOURCE_DIR/ffmpeg")"
{
  while IFS= read -r path; do
    printf 'touched_path\t%s\n' "$path"
  done <<<"$expected_touched_paths"
  printf 'final_magicyuv_blob\t%s\n' "$magicyuv_blob"
  printf 'final_tls_version_blob\t%s\n' "$tls_version_blob"
  printf 'ffmpeg_repo_state_sha256\t%s\n' "$repo_state"
  printf 'source_diff_check\tpassed\n'
  printf 'security_series_application\tpassed\n'
} >>"$audit_tmp"
chmod 0644 "$audit_tmp"
mv -f -- "$audit_tmp" "$AUDIT"
trap - EXIT

printf 'Applied pinned FFmpeg security series: %s\n' "$PATCH_SERIES"
printf 'FFmpeg security audit: %s\n' "$AUDIT"
