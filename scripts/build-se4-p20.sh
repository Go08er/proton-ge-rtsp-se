#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause
set -euo pipefail

usage() {
  printf '%s\n' \
    'Usage: build-se4-p20.sh --work-dir DIRECTORY [--fresh-setup-receipt FILE]' \
    '                    [--prepare-only] [--resume-build]' \
    '                    [--seed LOCAL_GE_REPO] [--contrib-cache DIRECTORY]' \
    '                    [--sdk-cache DIRECTORY] [--jobs 1..8] [--dry-run]' \
    '' \
    'One call does three steps in a new work directory:' \
    '  1. fetch and verify the pinned inputs and prepare the source' \
    '  2. make the receipt from that source, offline (make-wine-receipt.sh)' \
    '  3. build offline under Podman and check the package' \
    'The work directory and the SDK cache must be outside every home directory.' \
    'If a step fails, nothing after it runs. After step 1 is done, the same call' \
    'goes on from there. If step 1 failed, use a new work directory.' \
    '' \
    '  --prepare-only              stop after step 1' \
    '  --fresh-setup-receipt FILE  use this receipt instead of making one' \
    '  --resume-build              go on with a build that stopped in step 3' \
    'Nothing is installed into Steam and no directory is ever deleted.' \
    '' \
    'nix-shell shell.nix supplies the host tools. Without it, Autoconf must be 2.72 or' \
    'newer. The SE4-P20 pin budgets 8 jobs (Make 4 x Ninja 2); this script accepts no' \
    'more than that.'
}

work_dir='' seed='' contrib_cache='' sdk_cache='' receipt='' jobs=8 dry_run=0 prepare_only=0 resume_build=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --work-dir|--seed|--contrib-cache|--sdk-cache|--jobs|--fresh-setup-receipt)
      [[ $# -ge 2 && -n "$2" ]] || { usage >&2; exit 2; }
      case "$1" in
        --work-dir) work_dir="$2" ;;
        --seed) seed="$2" ;;
        --contrib-cache) contrib_cache="$2" ;;
        --sdk-cache) sdk_cache="$2" ;;
        --jobs) jobs="$2" ;;
        --fresh-setup-receipt) receipt="$2" ;;
      esac
      shift 2 ;;
    --dry-run) dry_run=1; shift ;;
    --prepare-only) prepare_only=1; shift ;;
    --resume-build) resume_build=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) printf 'Unknown option: %s\n' "$1" >&2; exit 2 ;;
  esac
done
[[ -n "$work_dir" ]] || { usage >&2; exit 2; }
[[ "$jobs" =~ ^[1-8]$ ]] || { printf 'Jobs must be 1..8.\n' >&2; exit 2; }
[[ "$prepare_only" == 0 || ( "$resume_build" == 0 && -z "$receipt" ) ]] \
  || { printf 'Give --prepare-only without --resume-build and --fresh-setup-receipt.\n' >&2; exit 2; }
prepared=0
if [[ -e "$work_dir" || -L "$work_dir" ]]; then
  # Only a work directory in which this script has finished step 1 is used again.
  if [[ -L "$work_dir" || ! -f "$work_dir/prepared.tsv" || -L "$work_dir/prepared.tsv" ]]; then
    printf 'Use a fresh, absent work directory; existing work is never overwritten.\n' >&2
    exit 1
  fi
  prepared=1
fi
[[ "$resume_build" == 0 || "$prepared" == 1 ]] \
  || { printf 'There is no build to go on with: %s is new.\n' "$work_dir" >&2; exit 2; }
work_dir="$(realpath -m -- "$work_dir")"
case "$work_dir" in *[[:space:]]*) printf 'Build paths cannot contain whitespace.\n' >&2; exit 2 ;; esac
kit="${SE4_P20_PROJECT_KIT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
kit="$(realpath -e -- "$kit")"
case "$work_dir/" in "$kit/"*)
  printf 'The work directory must be outside the source kit (avoid recursive copying).\n' >&2
  exit 2 ;;
esac
if [[ -n "$receipt" ]]; then receipt="$(realpath -e -- "$receipt")"; fi
if [[ -n "$seed" ]]; then seed="$(realpath -e -- "$seed")"; fi
if [[ -n "$contrib_cache" ]]; then contrib_cache="$(realpath -m -- "$contrib_cache")"; fi
if [[ -n "$sdk_cache" ]]; then sdk_cache="$(realpath -m -- "$sdk_cache")"; fi
# What would otherwise stop only after the downloads, or after the whole build.
[[ -n "${HOME:-}" ]] || { printf 'HOME must be set.\n' >&2; exit 2; }
in_home() {
  [[ "$1/" == "$HOME"/* || "$1/" == "$(realpath -m -- "$HOME")"/* || "$1/" =~ ^(/root|/Users|(/.*)?/home)/ ]]
}
for path in "$work_dir" ${sdk_cache:+"$sdk_cache"} ${seed:+"$seed"} ${contrib_cache:+"$contrib_cache"} ${receipt:+"$receipt"}; do
  [[ "$path" =~ ^/[A-Za-z0-9._/+@=-]+$ ]] || {
    printf 'Only letters, digits and . _ / + @ = - may be in this path: %s\n' "$path" >&2
    exit 2
  }
  # The build writes its paths into the package, and verify-pinned-ge-artifact.sh refuses a package that names a home directory.
  # The receipt is only read.
  if [[ "$path" != "$receipt" ]] && in_home "$path"; then
    printf 'Choose a place outside every home directory: %s\n' "$path" >&2
    printf 'The package could hold this path, and the last check refuses that. For example: /srv/proton-build/se4-p20\n' >&2
    exit 2
  fi
done
# The checks of the prepare step build test directories there, and their paths meet the same rule.
if in_home "$(realpath -m -- "${TMPDIR:-/tmp}")"; then
  printf 'TMPDIR must be outside every home directory: %s\n' "$TMPDIR" >&2
  exit 2
fi
if [[ "$dry_run" == 1 ]]; then
  printf 'Work: %s\nJobs: %s\n' "$work_dir" "$jobs"
  [[ "$prepared" == 1 ]] || printf '%s\n' \
    'Copy source kit; verify pin; fetch the SDK image; fetch or seed GE and submodules;' \
    'prefetch 15 hashed inputs; prepare patches; run the static gates;'
  [[ "$prepare_only" == 0 ]] || { printf 'stop after the prepare step.\n'; exit 0; }
  [[ -n "$receipt" ]] || printf 'configure Wine and make the receipt with network=none; stop if it fails;\n'
  printf 'build redist with network=none and shared lock; verify artifact; do not install.\n'
  exit 0
fi

missing=()
for tool in autoreconf automake awk curl diff ffmpeg find flock git gzip libtoolize make nice patch perl podman python3 rg rsync sed tar xz; do
  command -v "$tool" >/dev/null 2>&1 || missing+=("$tool")
done
[[ "${#missing[@]}" == 0 ]] || {
  printf 'These host tools are missing: %s. nix-shell shell.nix supplies them.\n' "${missing[*]}" >&2
  exit 1
}
python3 -c 'import sys; sys.exit(sys.version_info < (3, 11))' \
  || { printf 'Python 3.11 or newer is needed.\n' >&2; exit 1; }

project="$work_dir/project"
if [[ "$prepared" == 0 ]]; then
  # The checks of the prepare step make a small test film with these (tests/media/generate-fixture.sh).
  ffmpeg_parts="$(ffmpeg -hide_banner -encoders 2>/dev/null)
$(ffmpeg -hide_banner -filters 2>/dev/null)" || true
  for part in libx264 aac testsrc2 sine; do
    [[ "$ffmpeg_parts" =~ [[:space:]]${part}[[:space:]] ]] || missing+=("$part")
  done
  [[ "${#missing[@]}" == 0 ]] || {
    printf 'This FFmpeg lacks: %s. nix-shell shell.nix supplies one that has them.\n' "${missing[*]}" >&2
    exit 1
  }
  # The prepare step writes include/config.h.in with the host's Autoconf and GE writes it again in the SDK image with 2.72. Older
  # versions quote names differently there, and the receipt would refuse the source for it.
  autoconf_version="$(autoreconf --version 2>/dev/null | sed -n '1s/.* //p')" || true
  if [[ -z "$autoconf_version" || "$(printf '%s\n' 2.72 "$autoconf_version" | sort -V | head -n 1)" != 2.72 ]]; then
    printf 'Autoconf 2.72 or newer is needed; found: %s. nix-shell shell.nix supplies it.\n' "${autoconf_version:-none}" >&2
    exit 1
  fi
  mkdir -p -- "$(dirname "$work_dir")"
  mkdir -- "$work_dir"
  mkdir -- "$project"
  # A Nix store input lacks Git administration. Make a fresh local index for
  # source/preflight checks; never alter the caller's repository or history.
  tar -C "$kit" --exclude='./.git' --exclude='./result*' -cf - . | tar -C "$project" -xf -
  chmod -R u+w "$project"
  git -C "$project" init -q
  git -C "$project" add .
fi
cd "$project"
source scripts/pinned-ge-common.sh
PINNED_GE_CONFIG="$project/config/ge-proton11-19-se4-p20.env"
pinned_ge_load_config
series="$project/patches/series-ge-proton11-19-se4-p20-release"
source_dir="$work_dir/source"
state_dir="$work_dir/state"
build_dir="$work_dir/build"
# No build-inputs bundle exists for this development candidate: every input in
# the pinned contrib manifest is fetched and hash-checked individually.
contrib_cache_given="$contrib_cache" receipt_given="$receipt"
contrib_cache="${contrib_cache:-$work_dir/contrib-cache}"
sdk_cache="${sdk_cache:-$work_dir/sdk-cache}"
export GIT_NO_LAZY_FETCH=1

# What the work directory is prepared for. A later call compares it with the kit it is started from.
pin_sha256="$(pinned_ge_sha256 "$kit/config/ge-proton11-19-se4-p20.env")"
series_digest="$(pinned_ge_series_digest "$kit/patches" "$kit/patches/series-ge-proton11-19-se4-p20-release")"
marker="$(printf 'pin_sha256\t%s\nseries_digest\t%s' "$pin_sha256" "$series_digest")"
if [[ "$prepared" == 1 && "$(<"$work_dir/prepared.tsv")" != "$marker" ]]; then
  printf 'The source in %s was prepared from another pin or patch series. Use a new work directory.\n' "$work_dir" >&2
  exit 1
fi

# The command for the next call, with the options that still matter.
show_call() {
  printf ' %q' "$@" --work-dir "$work_dir" --sdk-cache "$sdk_cache" --jobs "$jobs"
  [[ -z "$receipt_given" ]] || printf ' %q' --fresh-setup-receipt "$receipt_given"
  printf '\n'
}
# A build can go on if GE's configure was recorded and no package was made yet; build-pinned-ge.sh checks the rest.
can_resume() {
  [[ -f "$state_dir/configure-state.tsv" && ! -e "$build_dir/$PIN_BUILD_NAME" && ! -e "$build_dir/$PIN_BUILD_NAME.tar.gz" ]]
}
# How to start the build again from the beginning. Moves, deletes nothing.
show_new_build() {
  local path n=1
  while [[ -e "$work_dir/stopped-build-$n" ]]; do n=$((n + 1)); done
  printf 'To build again from the beginning, move what it left aside, then repeat the call without --resume-build:\n'
  printf ' mkdir %q\n mv' "$work_dir/stopped-build-$n"
  for path in "$build_dir" "$state_dir/build-invocation.tsv" "$state_dir/configure-state.tsv"; do
    [[ ! -e "$path" ]] || printf ' %q' "$path"
  done
  printf ' %q\n' "$work_dir/stopped-build-$n"
}

if [[ "$prepared" == 1 ]]; then
  # The work directory holds its own copy of the scripts, and only that copy runs here.
  changed=''
  for part in scripts tests/wine-header-compile; do
    changed+="$(diff -rq --exclude=__pycache__ "$kit/$part" "$project/$part" 2>&1 || true)"
  done
  if [[ -n "$changed" ]]; then
    {
      printf 'The scripts changed since the source in %s was prepared:\n%s\n' "$work_dir" "$changed"
      printf 'Use a new work directory for the changed scripts, or go on with the ones it was prepared with:\n'
      show_call "$project/scripts/build-se4-p20.sh"
    } >&2
    exit 1
  fi
  [[ -z "$seed$contrib_cache_given" ]] || printf 'The source is prepared already: --seed and --contrib-cache are not used.\n'
  if [[ "$prepare_only" == 1 ]]; then
    printf 'The source is prepared already: %s\n' "$source_dir"
    exit 0
  fi
  # Checked before the receipt step, which can take an hour.
  if [[ "$resume_build" == 1 ]] && ! can_resume; then
    printf 'There is no unfinished build in %s that can go on.\n' "$work_dir" >&2
    [[ ! -e "$build_dir" && ! -e "$state_dir/build-invocation.tsv" ]] || show_new_build >&2
    exit 1
  fi
  if [[ "$resume_build" == 0 && ( -e "$build_dir" || -e "$state_dir/build-invocation.tsv" ) ]]; then
    {
      printf 'A build was started in %s before.\n' "$build_dir"
      [[ ! -e "$build_dir/$PIN_BUILD_NAME" ]] \
        || printf 'It holds a package folder. Only a call that ended with "Verified local build" has checked it.\n'
      if can_resume; then
        printf 'To go on with it:\n'
        show_call "$0" --resume-build
      fi
      show_new_build
    } >&2
    exit 1
  fi
fi

# Match the build wrapper's isolated XDG storage, without changing host
# container settings. The image is fetched first: a Podman that does not work
# shows here, before the other downloads.
mkdir -p "$sdk_cache/.config" "$sdk_cache/.local/share" "$sdk_cache/.cache"
sdk_env=(env "HOME=$sdk_cache" "XDG_CONFIG_HOME=$sdk_cache/.config"
  "XDG_DATA_HOME=$sdk_cache/.local/share" "XDG_CACHE_HOME=$sdk_cache/.cache")
# Podman pulls nothing without a policy, and not every host has one. Podman 5 looks for it under HOME, Podman 6 under XDG_CONFIG_HOME.
# build-pinned-ge.sh uses the same; the image is checked below.
policy_file="$sdk_cache/.config/containers/policy.json"
if [[ ! -e "$policy_file" && ! -L "$policy_file" ]]; then
  mkdir -p "${policy_file%/*}"
  printf '{ "default": [ { "type": "insecureAcceptAnything" } ] }\n' >"$policy_file"
fi
if ! "${sdk_env[@]}" podman image exists "$PIN_STEAMRT_IMAGE"; then
  "${sdk_env[@]}" podman pull "$PIN_STEAMRT_IMAGE"
fi
actual_image="$("${sdk_env[@]}" podman image inspect --format '{{.Id}}' "$PIN_STEAMRT_IMAGE")"
[[ "${actual_image#sha256:}" == "$PIN_STEAMRT_IMAGE_ID" ]] || {
  printf 'SDK image identity differs from the pin; refusing the build.\n' >&2
  exit 1
}
if [[ "$prepared" == 0 ]]; then
  if [[ -z "$seed" ]]; then
    seed="$work_dir/upstream-seed"
    git -c maintenance.auto=false clone --depth 1 --single-branch \
      --branch "${PIN_SOURCE_REF#refs/tags/}" "$PIN_SOURCE_URL" "$seed"
  fi
  scripts/bootstrap-pinned-ge.sh --config "$PINNED_GE_CONFIG" \
    --source "$source_dir" --seed "$seed"
  scripts/materialize-pinned-ge-submodules.sh --config "$PINNED_GE_CONFIG" \
    --source "$source_dir" --reference-source "$seed" --fetch
  # Before the prepare step, which needs these files in the source: GE patches Wine-Mono from its archive there.
  scripts/prefetch-pinned-ge-contrib.sh --config "$PINNED_GE_CONFIG" \
    --source "$source_dir" --cache-dir "$contrib_cache"
  scripts/prepare-pinned-ge-source.sh --config "$PINNED_GE_CONFIG" \
    --source "$source_dir" --state-dir "$state_dir" --series "$series"
  # DXVK's version text holds its shortened commit. Git picks the length by the number of objects in the clone; nine digits are
  # what the stock package has.
  git -C "$source_dir/dxvk" config --local core.abbrev 9
fi

if [[ "$prepared" == 0 ]]; then
  PREPARED_SOURCE="$source_dir" PREPARED_STATE="$state_dir" scripts/verify-preparation.sh \
    --config "$PINNED_GE_CONFIG" --series "$series"
  printf '%s\n' "$marker" >"$work_dir/prepared.tsv"
fi
if [[ "$prepare_only" == 1 ]]; then
  printf '\nThe source is prepared: %s\nNothing is built yet. The next call makes the receipt and builds:\n' "$source_dir"
  show_call "$0"
  exit 0
fi
if [[ -z "$receipt" ]]; then
  if ! scripts/make-wine-receipt.sh --config "$PINNED_GE_CONFIG" --series "$series" \
    --source "$source_dir" --state-dir "$state_dir" --receipt-dir "$work_dir/receipt" \
    --cache-home "$sdk_cache" --jobs "$jobs"; then
    {
      printf '\nThere is no receipt, so nothing was built. This call goes on from the last finished step:\n'
      show_call "$0"
    } >&2
    exit 1
  fi
  receipt="$(<"$work_dir/receipt/accepted")"
fi
build_options=()
[[ "$resume_build" == 0 ]] || build_options+=(--resume)
if ! scripts/build-pinned-ge.sh --config "$PINNED_GE_CONFIG" --series "$series" \
  --source "$source_dir" --state-dir "$state_dir" --build-dir "$build_dir" \
  --cache-home "$sdk_cache" --jobs "$jobs" \
  --fresh-setup-receipt "$receipt" "${build_options[@]}"; then
  {
    printf '\nThe build failed. Log: %s\n' "$project/logs/$PIN_ID/build-redist.log"
    if can_resume; then
      printf 'To go on with it after the cause is gone:\n'
      show_call "$0" --resume-build
    fi
    [[ ! -e "$build_dir" && ! -e "$state_dir/build-invocation.tsv" ]] || show_new_build
  } >&2
  exit 1
fi
printf 'Verified local build: %s/%s.tar.gz\nNothing installed into Steam.\n' \
  "$build_dir" "$PIN_BUILD_NAME"

# SE4-P20: GE-Proton11-19, the 76 Wine patches of patches/series-ge-proton11-19-se4-p20-release and the pinned FFmpeg patches.
# Build name: proton-ge-11-19-rtsp-se4-p20.1 (from the pin).
