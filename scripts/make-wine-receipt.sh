#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
set -euo pipefail
umask 022

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=pinned-ge-common.sh
source "$ROOT_DIR/scripts/pinned-ge-common.sh"
GATE="$ROOT_DIR/tests/wine-header-compile"

usage() {
  cat <<'USAGE'
Usage: make-wine-receipt.sh --source DIR --state-dir DIR --receipt-dir DIR
                            --cache-home DIR [--jobs 1..8] [--config FILE]
                            [--series FILE]

Make the receipt (results.json) that build-pinned-ge.sh needs, from a prepared
source. Offline, in the pinned SDK image, which --cache-home must hold.

  1. configure-N  GE's own build steps up to the two Wine configure steps
  2. check-N      a copy of the source and its libraries; Wine is configured
                  from scratch and five media modules are compiled in it

Run it again with the same --receipt-dir after a failure. It uses a finished
configure-N again and starts a new check-N. It never deletes a directory. Once
the receipt is accepted, another call only checks it. RECEIPT-DIR/accepted holds
its path, which is also the last line of the output.
USAGE
}

SOURCE_DIR='' STATE_DIR='' RECEIPT_DIR='' CACHE_HOME='' PATCH_SERIES="$ROOT_DIR/patches/series" JOBS=8
while [[ $# -gt 0 ]]; do
  case "$1" in
    --source|--state-dir|--receipt-dir|--cache-home|--jobs|--config|--series)
      [[ $# -ge 2 && -n "$2" ]] || { usage >&2; exit 2; }
      case "$1" in
        --source) SOURCE_DIR="$2" ;;
        --state-dir) STATE_DIR="$2" ;;
        --receipt-dir) RECEIPT_DIR="$2" ;;
        --cache-home) CACHE_HOME="$2" ;;
        --jobs) JOBS="$2" ;;
        --config) PINNED_GE_CONFIG="$2" ;;
        --series) PATCH_SERIES="$2" ;;
      esac
      shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) printf 'ERROR: unknown option: %s\n' "$1" >&2; exit 2 ;;
  esac
done
[[ -n "$SOURCE_DIR" && -n "$STATE_DIR" && -n "$RECEIPT_DIR" && -n "$CACHE_HOME" ]] || { usage >&2; exit 2; }
[[ "$JOBS" =~ ^[1-8]$ ]] || { printf 'ERROR: jobs must be 1..8\n' >&2; exit 2; }
pinned_ge_load_config

SOURCE_DIR="$(realpath -e -- "$SOURCE_DIR")"
STATE_DIR="$(realpath -e -- "$STATE_DIR")"
PATCH_SERIES="$(realpath -e -- "$PATCH_SERIES")"
RECEIPT_DIR="$(realpath -m -- "$RECEIPT_DIR")"
CACHE_HOME="$(realpath -m -- "$CACHE_HOME")"
for pair in "GE source path:$SOURCE_DIR" "GE state path:$STATE_DIR" "receipt path:$RECEIPT_DIR" "GE cache home:$CACHE_HOME"; do
  pinned_ge_require_safe_absolute_path "${pair%%:*}" "${pair#*:}"
done
case "$RECEIPT_DIR/" in
  "$SOURCE_DIR/"*|"$STATE_DIR/"*) pinned_ge_fail "the receipt directory must be outside the source and the state directory" ;;
esac

STATE_FILE="$STATE_DIR/prepared-source.tsv"
SERIES_DIGEST="$(pinned_ge_series_digest "$ROOT_DIR/patches" "$PATCH_SERIES")"
[[ "$(pinned_ge_state_value "$STATE_FILE" pin_id)" == "$PIN_ID" \
    && "$(pinned_ge_state_value "$STATE_FILE" patch_series_digest)" == "$SERIES_DIGEST" ]] \
  || pinned_ge_fail "the source was prepared from another pin or patch series"
WINE_STATE="$(pinned_ge_state_value "$STATE_FILE" wine_repo_state_sha256)"
# What build-pinned-ge.sh --wine-configure-only writes into a finished directory of this source, and what marks our directory.
SOURCE_RECORD="$(printf 'pin_id\t%s\npatch_series_digest\t%s\nwine_repo_state_sha256\t%s\nsource_path\t%s' \
  "$PIN_ID" "$SERIES_DIGEST" "$WINE_STATE" "$SOURCE_DIR")"

stop() {
  printf '\nERROR: %s\n%s\n' "$1" "$2" >&2
  exit 1
}

verify_receipt() {
  python3 -B "$ROOT_DIR/scripts/verify-wine-fresh-setup.py" --receipt "$1" --wine-tree "$SOURCE_DIR/wine" \
    --pin-id "$PIN_ID" --steamrt-image-id "$PIN_STEAMRT_IMAGE_ID" --series-digest "$SERIES_DIGEST"
}

next_directory() {
  local n=1
  while [[ -e "$RECEIPT_DIR/$1-$n" || -L "$RECEIPT_DIR/$1-$n" ]]; do n=$((n + 1)); done
  printf '%s\n' "$RECEIPT_DIR/$1-$n"
}

if [[ -e "$RECEIPT_DIR" || -L "$RECEIPT_DIR" ]]; then
  [[ -d "$RECEIPT_DIR" && ! -L "$RECEIPT_DIR" && -f "$RECEIPT_DIR/receipt-source.tsv" ]] \
    || stop "$RECEIPT_DIR exists, but this script did not make it." 'Give another --receipt-dir. Nothing in it was changed.'
  [[ "$(<"$RECEIPT_DIR/receipt-source.tsv")" == "$SOURCE_RECORD" ]] \
    || stop "$RECEIPT_DIR belongs to another prepared source." 'Give another --receipt-dir. Nothing in it was changed.'
else
  mkdir -p -- "$(dirname "$RECEIPT_DIR")"
  mkdir -- "$RECEIPT_DIR"
  printf '%s\n' "$SOURCE_RECORD" >"$RECEIPT_DIR/receipt-source.tsv"
fi

if [[ -f "$RECEIPT_DIR/accepted" ]]; then
  receipt="$(<"$RECEIPT_DIR/accepted")"
  if verify_receipt "$receipt"; then
    printf 'This source has a receipt already.\n%s\n' "$receipt"
    exit 0
  fi
  printf 'The earlier receipt is no longer accepted, so a new one is made: %s\n' "$receipt"
fi

# 1. The last finished configure-N of this source, or a new one.
configured='' last=0
for path in "$RECEIPT_DIR"/configure-*; do
  # An interrupted one may have been deleted, so there can be gaps.
  n="${path##*/configure-}"
  if [[ "$n" =~ ^[1-9][0-9]*$ && "$n" -gt "$last" && -f "$path/wine-configure.tsv" \
      && "$(sed 1d "$path/wine-configure.tsv")" == "$SOURCE_RECORD" ]]; then
    configured="$path" last="$n"
  fi
done
if [[ -n "$configured" ]]; then
  printf '1. Wine is configured already: %s\n' "$configured"
else
  configured="$(next_directory configure)"
  printf '1. GE build steps up to the Wine configure steps (30 to 60 minutes with 8 jobs): %s\n' "$configured"
  bash "$ROOT_DIR/scripts/build-pinned-ge.sh" --wine-configure-only --config "$PINNED_GE_CONFIG_PATH" --series "$PATCH_SERIES" \
    --source "$SOURCE_DIR" --state-dir "$STATE_DIR" --build-dir "$configured" --cache-home "$CACHE_HOME" --jobs "$JOBS" \
    || stop 'The Wine configure steps failed. The first error above says why.' \
      "Log: $ROOT_DIR/logs/$PIN_ID/build-wine-configure.log. The next call starts them again in a new directory."
fi

# 2. A new directory for each check, with its own identity.json: that file names the copy it is for.
check="$(next_directory check)"
printf '2. Fresh configure and compile check (a few minutes): %s\n' "$check"
mkdir -- "$check" "$check/scratch" "$check/out"
python3 -B "$GATE/compiled_copy.py" --prepared-source "$SOURCE_DIR/wine" --build-copy "$configured/src-wine" \
  --output "$check/scratch/src-wine" \
  || stop "The build's copy of Wine is not the prepared source with GE's generated files." \
    'The files named above differ. The receipt would be for another source than the build compiles, so none is made.'
cp -a --reflink=auto -- "$configured"/dst-* "$check/scratch/"
python3 -B "$GATE/write_identity.py" --prepared-source "$SOURCE_DIR/wine" --compiled-source "$check/scratch/src-wine" \
  --state "$STATE_FILE" --pin "$PINNED_GE_CONFIG_PATH" --output "$check/identity.json" \
  || stop 'identity.json could not be written.' 'The next call tries again in a new check directory.'

run_check() (
  set -euo pipefail
  local lock="${PINNED_GE_BUILD_LOCK:-${HOME:?HOME must be set}/Documents/.proton-build.lock}" podman entrypoint
  local -a cpu

  mkdir -p "$(dirname "$lock")"
  pinned_ge_require_regular_or_absent "workspace build lock" "$lock"
  exec 9>>"$lock"
  flock -n 9 || pinned_ge_fail "another cooperating Proton build holds $lock"
  export HOME="$CACHE_HOME" XDG_CACHE_HOME="$CACHE_HOME/.cache" XDG_CONFIG_HOME="$CACHE_HOME/.config" \
    XDG_DATA_HOME="$CACHE_HOME/.local/share"
  podman="$(command -v podman)" || pinned_ge_fail "Podman is required"
  pinned_ge_require_local_steamrt_image "$podman" >/dev/null
  entrypoint="$("$podman" image inspect "$PIN_STEAMRT_IMAGE_ID" --format '{{json .Config.Entrypoint}}')"
  entrypoint="$(pinned_ge_container_cpu_options "$JOBS" "$entrypoint")"
  # The option comes quoted for a shell; this takes the quotes off.
  mapfile -t cpu < <(python3 -c 'import shlex, sys; print(*shlex.split(sys.argv[1]), sep="\n")' "$entrypoint")
  [[ "${#cpu[@]}" -ge 1 ]] || pinned_ge_fail "no container CPU options"
  # The copy is mounted at the path of the build directory it comes from: the libraries' .pc files hold that path.
  nice -n "${PINNED_GE_NICE:-19}" "$podman" run --rm --pull=never --network=none "${cpu[@]}" \
    --mount "type=bind,src=$GATE,dst=/gate,ro" \
    --mount "type=bind,src=$SOURCE_DIR/wine,dst=/prepared-wine,ro" \
    --mount "type=bind,src=$check/scratch,dst=$configured" \
    --mount "type=bind,src=$check/identity.json,dst=/identity.json,ro" \
    --mount "type=bind,src=$configured/obj-wine-x86_64/config.log,dst=/argv/x86_64.log,ro" \
    --mount "type=bind,src=$configured/obj-wine-i386/config.log,dst=/argv/i386.log,ro" \
    --mount "type=bind,src=$check/out,dst=/out" \
    "$PIN_STEAMRT_IMAGE_ID" python3 -B /gate/fresh_setup.py \
      --scratch-root "$configured" --prepared-source /prepared-wine \
      --config-log-x86_64 /argv/x86_64.log --config-log-i386 /argv/i386.log \
      --identity /identity.json --output /out/run --jobs "$JOBS"
)

receipt="$check/out/run/results.json"
# Not "run_check || ...": in a condition Bash ignores set -e inside the function.
set +e
run_check 2>&1 | tee "$check/check.log"
status="${PIPESTATUS[0]}"
set -e
if [[ "$status" != 0 || "$(tail -n 1 "$check/check.log")" != PASS* || ! -f "$receipt" ]]; then
  [[ ! -f "$receipt" ]] || python3 -c 'import json, sys
data = json.load(open(sys.argv[1]))
for key in ("status", "error", "restoration_error"):
    if key in data: print(key + ": " + str(data[key]), file=sys.stderr)' "$receipt" || true
  stop 'The check did not pass, so there is no receipt.' \
    "Logs: $check/check.log and $check/out/run/*.log. The next call uses $configured again and starts a new check."
fi
verify_receipt "$receipt" \
  || stop 'The check passed, but its receipt is not accepted for this source.' 'The line above says what does not match.'
printf '%s\n' "$receipt" >"$RECEIPT_DIR/accepted"
printf 'Receipt accepted. Keep %s until the build is done: the build compares it with the receipt.\n%s\n' \
  "$check/scratch/src-wine" "$receipt"
