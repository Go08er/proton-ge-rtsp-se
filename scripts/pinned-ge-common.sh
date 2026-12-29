#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-3-Clause

PINNED_GE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PINNED_GE_DEFAULT_CONFIG="$PINNED_GE_ROOT/config/ge-master-snapshot-20260723-a312.env"

pinned_ge_fail() {
  printf 'ERROR: %s\n' "$*" >&2
  return 1
}

# Rootless hosts need not delegate the CPU/cpuset cgroup controllers. Apply
# affinity inside the SDK instead; keep its original entrypoint/init after
# taskset, and never broaden the caller's allowed CPU set.
pinned_ge_container_cpu_options() {
  local jobs="$1" entrypoint="${2:-null}" cpuset
  [[ "$jobs" =~ ^[1-9][0-9]*$ ]] \
    || { pinned_ge_fail "invalid container CPU budget: $jobs"; return 1; }
  cpuset="$(awk '$1 == "Cpus_allowed_list:" {print $2}' /proc/self/status)"
  [[ "$cpuset" =~ ^[0-9]+(-[0-9]+)?(,[0-9]+(-[0-9]+)?)*$ ]] \
    || { pinned_ge_fail "could not determine host CPU affinity"; return 1; }
  python3 - "$jobs" "$cpuset" "$entrypoint" <<'PY'
import json
import shlex
import sys

jobs, mask, original = sys.argv[1:]
cpus = []
for part in mask.split(','):
    limits = list(map(int, part.split('-')))
    cpus.extend(range(limits[0], limits[-1] + 1))
selected = ','.join(map(str, sorted(set(cpus))[:int(jobs)]))
entrypoint = json.loads(original) or []
if not selected or not isinstance(entrypoint, list) or not all(isinstance(arg, str) for arg in entrypoint):
    raise SystemExit('invalid container affinity/entrypoint')
command = ['/usr/bin/taskset', '-c', selected, *entrypoint]
print('--entrypoint=' + shlex.quote(json.dumps(command, separators=(',', ':'))))
PY
}

# Policy -> carried launcher patch (project-relative path, or none).
pinned_ge_launcher_patch_record() {
  case "$PIN_PROTON_LAUNCHER_POLICY" in
    upstream) printf 'none\n' ;;
    scoped-xrizer) printf 'patches/proton/0001-launcher-add-scoped-xrizer-mode.patch\n' ;;
    # SE4-P16 commit C repealed the dual-DXVK mode: SE4 ships GE-Proton11-16's single DXVK and GE's own launcher. The three
    # dual-DXVK policies (SE4-P7's dxvk-legacy, SE4-P8's dxvk-legacy-verified, SE4-P13's dxvk-legacy-verified-ge14) still load in
    # their historical pins, but the table resolves none of them, so no prepare, build or verify can select them. Their carried
    # patches (patches/proton/0002*, 0003) stay in the tree as the historical pins' records.
    dxvk-legacy|dxvk-legacy-verified|dxvk-legacy-verified-ge14)
      pinned_ge_fail "launcher policy $PIN_PROTON_LAUNCHER_POLICY was repealed with the dual-DXVK mode (SE4-P16 commit C); SE4 uses GE-Proton11-16's DXVK and launcher" || return 1 ;;
    *) pinned_ge_fail "unsupported Proton launcher policy" || return 1 ;;
  esac
}

# True for the dual-DXVK policies repealed by SE4-P16 commit C; only historical pins name them.
pinned_ge_policy_is_repealed_dxvk_legacy() {
  [[ "$PIN_PROTON_LAUNCHER_POLICY" == dxvk-legacy || "$PIN_PROTON_LAUNCHER_POLICY" == dxvk-legacy-verified \
      || "$PIN_PROTON_LAUNCHER_POLICY" == dxvk-legacy-verified-ge14 ]]
}

# Absolute paths of every carried launcher patch, in apply order, one per line; empty for upstream.
pinned_ge_launcher_patch_files() {
  local record entry
  record="$(pinned_ge_launcher_patch_record)" || return 1
  [[ "$record" == none ]] && return 0
  local -a entries
  IFS=, read -r -a entries <<<"$record"
  for entry in "${entries[@]}"; do
    printf '%s\n' "$PINNED_GE_ROOT/$entry"
  done
}

# Absolute path of the selected policy's launcher patch; empty for upstream.
pinned_ge_launcher_patch_file() {
  local record
  record="$(pinned_ge_launcher_patch_record)" || return 1
  if [[ "$record" == none ]]; then
    printf '\n'
  elif [[ "$record" == *,* ]]; then
    # A chained policy has no single patch file: callers must use _files.
    pinned_ge_fail "launcher policy $PIN_PROTON_LAUNCHER_POLICY carries several patches; use pinned_ge_launcher_patch_files" || return 1
  else
    printf '%s\n' "$PINNED_GE_ROOT/$record"
  fi
}

pinned_ge_launcher_patch_sha256() {
  local record
  record="$(pinned_ge_launcher_patch_record)" || return 1
  if [[ "$record" == none ]]; then
    # Digest of the empty patch set, not the digest of the launcher itself.
    printf '' | sha256sum | cut -d ' ' -f 1
  elif [[ "$record" == *,* ]]; then
    # Chain: digest of the per-patch sha256 lines, in apply order.
    local entry
    local -a entries
    IFS=, read -r -a entries <<<"$record"
    for entry in "${entries[@]}"; do
      pinned_ge_sha256 "$PINNED_GE_ROOT/$entry" || return 1
    done | sha256sum | cut -d ' ' -f 1
  else
    pinned_ge_sha256 "$PINNED_GE_ROOT/$record"
  fi
}

# Apply every carried launcher patch to SOURCE's proton, in order (check, then apply).
pinned_ge_apply_launcher_patches() {
  local source="$1" patch
  while IFS= read -r patch; do
    [[ -n "$patch" ]] || continue
    [[ -f "$patch" && ! -L "$patch" ]] || pinned_ge_fail "Proton launcher patch is absent or unsafe" || return 1
    pinned_ge_git -C "$source" apply --check -- "$patch" || return 1
    pinned_ge_git -C "$source" apply -- "$patch" || return 1
  done < <(pinned_ge_launcher_patch_files)
}

# Prove the prepared launcher is GE's launcher plus exactly the carried patches: single-patch
# policies keep the plain reverse check; a chain is peeled last-to-first on a scratch copy of
# proton, and the result must equal GE's blob.
pinned_ge_require_launcher_patches_reversible() {
  local source="$1" patch scratch rc=0
  local -a patches=()
  while IFS= read -r patch; do [[ -n "$patch" ]] && patches+=("$patch"); done < <(pinned_ge_launcher_patch_files)
  [[ "${#patches[@]}" -gt 0 ]] || return 0
  for patch in "${patches[@]}"; do
    [[ -f "$patch" && ! -L "$patch" ]] || pinned_ge_fail "Proton launcher patch is absent or unsafe" || return 1
  done
  if [[ "${#patches[@]}" == 1 ]]; then
    pinned_ge_git -C "$source" apply --check --reverse -- "${patches[0]}"
    return
  fi
  scratch="$(mktemp -d "${TMPDIR:-/tmp}/launcher-chain.XXXXXX")" || return 1
  # errexit is ignored inside a subshell on the left of ||, so every step guards itself.
  (
    git -C "$scratch" init -q || exit 1
    cp -- "$source/proton" "$scratch/proton" || exit 1
    for ((i = ${#patches[@]} - 1; i >= 0; i--)); do
      git -C "$scratch" apply --reverse -- "${patches[i]}" || exit 1
    done
    [[ "$(git -C "$scratch" hash-object --no-filters -- proton)" \
        == "$(pinned_ge_git -C "$source" rev-parse "$PIN_SOURCE_COMMIT:proton")" ]] || exit 1
  ) || rc=1
  rm -rf -- "$scratch"
  [[ "$rc" == 0 ]] || pinned_ge_fail "carried launcher patches do not reverse to GE's launcher" || return 1
}

pinned_ge_require_upstream_launcher() {
  local source="$1" launcher="$2" expected actual
  expected="$(pinned_ge_git -C "$source" rev-parse "$PIN_SOURCE_COMMIT:proton")" || return 1
  actual="$(pinned_ge_git -C "$source" hash-object -- "$launcher")" || return 1
  [[ "$actual" == "$expected" ]] \
    || pinned_ge_fail "launcher differs from the pinned upstream Proton launcher"
}

pinned_ge_load_config() {
  local config="${PINNED_GE_CONFIG:-$PINNED_GE_DEFAULT_CONFIG}"
  local name line key value retained_resume_count=0 patch_overlap_count=0
  local -a schema_common_keys=(
    PIN_SCHEMA_VERSION PIN_KIND PIN_ID PIN_SOURCE_URL PIN_SOURCE_REF
    PIN_SOURCE_COMMIT PIN_SOURCE_TREE PIN_SOURCE_VERSION
    PIN_GITMODULES_BLOB PIN_GITMODULES_SHA256
    PIN_PATCH_DRIVER_BLOB PIN_PATCH_DRIVER_SHA256
    PIN_MAKEFILE_IN_BLOB PIN_MAKEFILE_IN_SHA256
    PIN_CONFIGURE_BLOB PIN_CONFIGURE_SHA256
    PIN_RULES_MESON_BLOB PIN_RULES_MESON_SHA256
    PIN_RULES_MESON_NORMALIZED_SHA256
    PIN_REGISTERED_SUBMODULE_COUNT PIN_GITLINK_COUNT
    PIN_UNMAPPED_OPTIONAL_GITLINK_COUNT PIN_WINE_COMMIT
    PIN_WINE_STAGING_COMMIT PIN_FFMPEG_COMMIT
    PIN_GE_MEDIA_CLEANUP_MANIFEST PIN_GE_MEDIA_CLEANUP_MANIFEST_SHA256
    PIN_BUILD_CONTRIB_MANIFEST PIN_BUILD_CONTRIB_MANIFEST_SHA256
    PIN_STEAMRT_IMAGE PIN_STEAMRT_IMAGE_ID
    PIN_BUILD_NAME PIN_PACKAGE_RELEASE PIN_DEFAULT_JOBS
    PIN_DEFAULT_MAKE_JOBS PIN_DEFAULT_NINJA_JOBS
    PIN_WITHOUT_NVIDIA_LIBS PIN_WITHOUT_VKLAYERS
  )
  local -a schema5_keys=(
    PIN_FFMPEG_SECURITY_FIX_COMMITS
    PIN_FFMPEG_SECURITY_PATCH_SHA256S
    PIN_FFMPEG_SECURITY_SERIES_SHA256
    PIN_FFMPEG_SECURITY_MAGICYUV_BLOB
    PIN_FFMPEG_SECURITY_TLS_VERSION_BLOB
    PIN_FFMPEG_CRYPTO_BUILD_ORIGIN
    PIN_FFMPEG_CRYPTO_BUILD_PATCH_SHA256
    PIN_FFMPEG_CRYPTO_BUILD_SERIES_SHA256
    PIN_FFMPEG_CRYPTO_BUILD_MAKEFILE_BLOB
  )
  local -a retained_resume_keys=(
    PIN_RETAINED_RESUME_SOURCE PIN_RETAINED_RESUME_BUILD
    PIN_RETAINED_RESUME_STATE PIN_RETAINED_RESUME_CACHE
    PIN_RETAINED_RESUME_LOG PIN_RETAINED_RESUME_INVOCATION_SHA256
    PIN_RETAINED_RESUME_HOST_SHELL PIN_RETAINED_RESUME_ANCHOR_MANIFEST
    PIN_RETAINED_RESUME_ANCHOR_MANIFEST_SHA256
  )
  local -a patch_overlap_keys=(
    PIN_GE_PATCH_OVERLAP_MANIFEST
    PIN_GE_PATCH_OVERLAP_MANIFEST_SHA256
  )
  # The repealed dual-DXVK mode's keys (SE4-P16 commit C). They stay in the namespace only so that historical pins still
  # parse and inherited values are cleared; no step reads them, and a pin with a live launcher policy may not carry them.
  local -a dxvk_legacy_keys=(
    PIN_DXVK_LEGACY_COMMIT PIN_DXVK_LEGACY_TREE PIN_DXVK_LEGACY_VERSION_TAG
    PIN_DXVK_LEGACY_NESTED PIN_DXVK_LEGACY_TREE_SHA256
    PIN_DXVK_LEGACY_MAKEFILE_PATCH_SHA256 PIN_DXVK_LEGACY_MAKEFILE_BLOB
  )
  # SE4-P16 commit C: the stock GE-Proton11-16 reference of the single-DXVK artifact checks (scripts/verify-single-dxvk.py).
  local -a stock_dxvk_keys=(
    PIN_STOCK_PROTON_SHA256 PIN_STOCK_DXVK_COMMIT PIN_STOCK_DXVK_FILES
  )
  local -a optional_keys=(PIN_PROTON_LAUNCHER_POLICY
    "${dxvk_legacy_keys[@]}"
    "${stock_dxvk_keys[@]}"
    PIN_FFMPEG_CRYPTO_BUILD_SERIES
    PIN_FFMPEG_CRYPTO_MODULE PIN_FFMPEG_GE_EXTRA_PROTOCOLS
    PIN_FFMPEG_DAV1D_PATCH_SHA256 PIN_FFMPEG_DAV1D_MAKEFILE_BLOB
    PIN_FFMPEG_MPEGVIDEO_PATCH_SHA256 PIN_FFMPEG_MPEGVIDEO_MAKEFILE_BLOB
    PIN_FFMPEG_AAC_PARSER_PATCH_SHA256 PIN_FFMPEG_AAC_PARSER_MAKEFILE_BLOB
    PIN_FFMPEG_RTSPS_PATCH_SHA256 PIN_FFMPEG_RTSPS_RTSP_BLOB
    PIN_FFMPEG_HTTP_SEEK_PATCH_SHA256 PIN_FFMPEG_HTTP_SEEK_HTTP_BLOB
    PIN_FFMPEG_HTTP_FILESIZE_PATCH_SHA256 PIN_FFMPEG_HTTP_FILESIZE_HTTP_BLOB
    PIN_FFMPEG_HTTP_CHUNKEND_PATCH_SHA256 PIN_FFMPEG_HTTP_CHUNKEND_HTTP_BLOB
    PIN_FFMPEG_HLS_EARLY_SEEK_PATCH_SHA256 PIN_FFMPEG_HLS_EARLY_SEEK_HLS_BLOB
    PIN_FFMPEG_HLS_INIT_CONFIG_PATCH_SHA256 PIN_FFMPEG_HLS_INIT_CONFIG_HLS_BLOB
    PIN_FFMPEG_WAKE_FD_PATCH_SHA256 PIN_FFMPEG_WAKE_FD_BLOBS
    PIN_FFMPEG_EXPORTS_PATCH_SHA256 PIN_FFMPEG_EXPORTS_BLOBS
    PIN_FFMPEG_HLS_RTMP_PATCH_SHA256 PIN_FFMPEG_HLS_RTMP_BLOBS
    PIN_FFMPEG_RTMP_REPLY_PATCH_SHA256 PIN_FFMPEG_RTMP_REPLY_BLOBS
    PIN_FFMPEG_HOST_LOOKUP_PATCH_SHA256 PIN_FFMPEG_HOST_LOOKUP_BLOBS
    PIN_GE_SKIP_PATCHES
    PIN_GE_PROTONFIXES_PATCH_POINT PIN_PIPER_BUILD_LAYOUT
    PIN_GE_FINAL_WINE_DIFF_CHECK_SHA256)
  local -A seen=() allowed=()

  # The loader may be called repeatedly in one shell, and callers may export
  # names which happen to match config fields. Clear the complete supported
  # namespace before reading so only records physically present in this file
  # can satisfy the schema.
  unset PINNED_GE_CONFIG_PATH PINNED_GE_HAS_RETAINED_RESUME \
    PINNED_GE_HAS_PATCH_OVERLAP
  for name in "${schema_common_keys[@]}" "${schema5_keys[@]}" \
      "${retained_resume_keys[@]}" "${patch_overlap_keys[@]}" "${optional_keys[@]}"; do
    allowed["$name"]=1
    unset "$name" \
      || pinned_ge_fail "could not clear inherited pinned config value: $name" \
      || return 1
  done
  [[ -f "$config" && ! -L "$config" ]] \
    || pinned_ge_fail "pinned GE config is not a regular file: $config" \
    || return 1

  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"
    [[ "$line" =~ ^[[:space:]]*$ || "$line" =~ ^[[:space:]]*# ]] && continue
    [[ "$line" =~ ^(PIN_[A-Z0-9_]+)=([^[:space:]]+)$ ]] \
      || pinned_ge_fail "invalid non-data line in pinned config: $line" \
      || return 1
    key="${BASH_REMATCH[1]}"
    value="${BASH_REMATCH[2]}"
    [[ -n "${allowed[$key]+present}" ]] \
      || pinned_ge_fail "unknown pinned config key: $key" || return 1
    [[ -z "${seen[$key]+present}" ]] \
      || pinned_ge_fail "duplicate pinned config key: $key" || return 1
    seen["$key"]=1
    printf -v "$key" '%s' "$value"
  done <"$config"
  PINNED_GE_CONFIG_PATH="$(cd "$(dirname "$config")" && pwd -P)/$(basename "$config")"

  # Historical pins retain their launcher patch. New pins can explicitly
  # select the unmodified upstream launcher without changing old identities.
  # The three dual-DXVK values still load (historical pins); the policy table
  # refuses them since SE4-P16 commit C.
  PIN_PROTON_LAUNCHER_POLICY="${PIN_PROTON_LAUNCHER_POLICY:-scoped-xrizer}"
  case "$PIN_PROTON_LAUNCHER_POLICY" in
    scoped-xrizer|upstream|dxvk-legacy|dxvk-legacy-verified|dxvk-legacy-verified-ge14) ;;
    *) pinned_ge_fail "unsupported Proton launcher policy" || return 1 ;;
  esac

  for name in "${schema_common_keys[@]}"; do
    [[ -n "${seen[$name]+present}" ]] \
      || pinned_ge_fail "config key is absent from current file: $name" || return 1
    [[ -n "${!name}" ]] \
      || pinned_ge_fail "config value is empty: $name" || return 1
  done
  for name in "${retained_resume_keys[@]}"; do
    [[ -z "${seen[$name]+present}" ]] || retained_resume_count=$((retained_resume_count + 1))
  done
  case "$retained_resume_count" in
    0) PINNED_GE_HAS_RETAINED_RESUME=0 ;;
    9)
      PINNED_GE_HAS_RETAINED_RESUME=1
      for name in "${retained_resume_keys[@]}"; do
        [[ -n "${!name}" ]] \
          || pinned_ge_fail "retained-resume config value is empty: $name" \
          || return 1
      done
      ;;
    *)
      pinned_ge_fail \
        "retained-resume fields must be either all absent or all present" \
        || return 1
      ;;
  esac
  for name in "${patch_overlap_keys[@]}"; do
    [[ -z "${seen[$name]+present}" ]] \
      || patch_overlap_count=$((patch_overlap_count + 1))
  done
  case "$patch_overlap_count" in
    0) PINNED_GE_HAS_PATCH_OVERLAP=0 ;;
    2)
      PINNED_GE_HAS_PATCH_OVERLAP=1
      for name in "${patch_overlap_keys[@]}"; do
        [[ -n "${!name}" ]] \
          || pinned_ge_fail "patch-overlap config value is empty: $name" \
          || return 1
      done
      ;;
    *)
      pinned_ge_fail \
        "patch-overlap fields must be either both absent or both present" \
        || return 1
      ;;
  esac

  case "$PIN_SCHEMA_VERSION" in
    4)
      for name in "${schema5_keys[@]}"; do
        [[ -z "${seen[$name]+present}" ]] \
          || pinned_ge_fail "schema-5 key is forbidden in schema 4: $name" \
          || return 1
      done
      ;;
    5)
      for name in "${schema5_keys[@]}"; do
        # SE4-P20 on GE-Proton11-19: PIN_FFMPEG_CRYPTO_MODULE=absent replaces the four crypto-build keys.
        if [[ -n "${PIN_FFMPEG_CRYPTO_MODULE+present}" && "$name" == PIN_FFMPEG_CRYPTO_BUILD_* ]]; then
          [[ -z "${seen[$name]+present}" ]] \
            || pinned_ge_fail "PIN_FFMPEG_CRYPTO_MODULE=absent forbids $name" || return 1
          continue
        fi
        [[ -n "${seen[$name]+present}" ]] \
          || pinned_ge_fail "schema-5 key is absent from current file: $name" \
          || return 1
        [[ -n "${!name}" ]] \
          || pinned_ge_fail "schema-5 config value is empty: $name" || return 1
      done
      ;;
    *) pinned_ge_fail "unsupported pin schema: $PIN_SCHEMA_VERSION" || return 1 ;;
  esac
  [[ "$PIN_KIND" == development-snapshot || "$PIN_KIND" == release-tag ]] \
    || pinned_ge_fail "unsupported pin kind: $PIN_KIND" || return 1
  [[ "$PIN_ID" =~ ^[A-Za-z0-9][A-Za-z0-9._+-]*$ \
      && "$PIN_BUILD_NAME" =~ ^[A-Za-z0-9][A-Za-z0-9._+-]*$ ]] \
    || pinned_ge_fail "pin ID or build name is not path-safe" || return 1
  [[ "$PIN_SOURCE_URL" == https://* ]] \
    || pinned_ge_fail "source URL is malformed" || return 1
  [[ "$PIN_SOURCE_COMMIT" =~ ^[0-9a-f]{40}$ && "$PIN_SOURCE_TREE" =~ ^[0-9a-f]{40}$ ]] \
    || pinned_ge_fail "source commit/tree is malformed" || return 1
  case "$PIN_KIND" in
    development-snapshot)
      [[ "$PIN_SOURCE_REF" =~ ^[0-9a-f]{40}$ \
          && "$PIN_SOURCE_REF" == "$PIN_SOURCE_COMMIT" ]] \
        || pinned_ge_fail \
          "development snapshot ref must be its exact pinned commit" \
        || return 1
      ;;
    release-tag)
      [[ "$PIN_SOURCE_REF" == refs/tags/* ]] \
        || pinned_ge_fail "release source ref must be a full tag ref" || return 1
      ;;
  esac
  for name in PIN_GITMODULES_BLOB PIN_PATCH_DRIVER_BLOB PIN_MAKEFILE_IN_BLOB \
      PIN_CONFIGURE_BLOB PIN_RULES_MESON_BLOB PIN_WINE_COMMIT \
      PIN_WINE_STAGING_COMMIT PIN_FFMPEG_COMMIT; do
    [[ "${!name}" =~ ^[0-9a-f]{40}$ ]] \
      || pinned_ge_fail "$name is not a full object ID" || return 1
  done
  for name in PIN_GITMODULES_SHA256 PIN_PATCH_DRIVER_SHA256 \
      PIN_MAKEFILE_IN_SHA256 PIN_CONFIGURE_SHA256 PIN_RULES_MESON_SHA256 \
      PIN_RULES_MESON_NORMALIZED_SHA256 PIN_GE_MEDIA_CLEANUP_MANIFEST_SHA256 \
      PIN_BUILD_CONTRIB_MANIFEST_SHA256; do
    [[ "${!name}" =~ ^[0-9a-f]{64}$ ]] \
      || pinned_ge_fail "$name is not a SHA-256 digest" || return 1
  done
  if [[ "$PINNED_GE_HAS_PATCH_OVERLAP" == 1 ]]; then
    [[ "$PIN_GE_PATCH_OVERLAP_MANIFEST_SHA256" =~ ^[0-9a-f]{64}$ ]] \
      || pinned_ge_fail "patch-overlap manifest digest is malformed" \
      || return 1
  fi
  [[ "$PIN_STEAMRT_IMAGE_ID" =~ ^[0-9a-f]{64}$ ]] \
    || pinned_ge_fail "SteamRT image ID is malformed" || return 1
  if [[ "$PIN_SCHEMA_VERSION" == 5 ]]; then
    [[ "$PIN_FFMPEG_SECURITY_SERIES_SHA256" =~ ^[0-9a-f]{64}$ ]] \
      || pinned_ge_fail "PIN_FFMPEG_SECURITY_SERIES_SHA256 is malformed" \
      || return 1
    [[ "$PIN_FFMPEG_SECURITY_MAGICYUV_BLOB" =~ ^[0-9a-f]{40}$ ]] \
      || pinned_ge_fail "PIN_FFMPEG_SECURITY_MAGICYUV_BLOB is malformed" \
      || return 1
    [[ "$PIN_FFMPEG_SECURITY_TLS_VERSION_BLOB" =~ ^[0-9a-f]{40}$ ]] \
      || pinned_ge_fail "PIN_FFMPEG_SECURITY_TLS_VERSION_BLOB is malformed" \
      || return 1
    if [[ -z "${PIN_FFMPEG_CRYPTO_MODULE+present}" ]]; then
    [[ "$PIN_FFMPEG_CRYPTO_BUILD_ORIGIN" =~ ^[0-9a-f]{40}$ \
        && "$PIN_FFMPEG_CRYPTO_BUILD_MAKEFILE_BLOB" =~ ^[0-9a-f]{40}$ ]] \
      || pinned_ge_fail "FFmpeg crypto-build origin or Makefile blob is malformed" \
      || return 1
    [[ "$PIN_FFMPEG_CRYPTO_BUILD_PATCH_SHA256" =~ ^[0-9a-f]{64}$ \
        && "$PIN_FFMPEG_CRYPTO_BUILD_SERIES_SHA256" =~ ^[0-9a-f]{64}$ ]] \
      || pinned_ge_fail "FFmpeg crypto-build patch or series digest is malformed" \
      || return 1
    fi
    pinned_ge_ffmpeg_security_records >/dev/null || return 1
  fi
  [[ "$PIN_PACKAGE_RELEASE" =~ ^[0-9]+$ && "$PIN_DEFAULT_JOBS" =~ ^[1-9][0-9]*$ \
      && "$PIN_DEFAULT_MAKE_JOBS" =~ ^[1-9][0-9]*$ \
      && "$PIN_DEFAULT_NINJA_JOBS" =~ ^[1-9][0-9]*$ ]] \
    || pinned_ge_fail "package-release or job-count config is malformed" || return 1
  case "$PIN_GE_MEDIA_CLEANUP_MANIFEST" in
    /*|../*|*/../*|*/..|..)
      pinned_ge_fail "GE media-cleanup manifest path is unsafe" || return 1 ;;
  esac
  case "$PIN_BUILD_CONTRIB_MANIFEST" in
    /*|../*|*/../*|*/..|..)
      pinned_ge_fail "build-contrib manifest path is unsafe" || return 1 ;;
  esac
  if [[ "$PINNED_GE_HAS_PATCH_OVERLAP" == 1 ]]; then
    case "$PIN_GE_PATCH_OVERLAP_MANIFEST" in
      /*|../*|*/../*|*/..|..)
        pinned_ge_fail "patch-overlap manifest path is unsafe" || return 1 ;;
    esac
  fi
  if [[ "$PINNED_GE_HAS_RETAINED_RESUME" == 1 ]]; then
    [[ "$PIN_RETAINED_RESUME_INVOCATION_SHA256" =~ ^[0-9a-f]{64}$ \
        && "$PIN_RETAINED_RESUME_ANCHOR_MANIFEST_SHA256" =~ ^[0-9a-f]{64}$ ]] \
      || pinned_ge_fail "retained-resume digest is malformed" || return 1
    case "$PIN_RETAINED_RESUME_ANCHOR_MANIFEST" in
      /*|../*|*/../*|*/..|..)
        pinned_ge_fail "retained-resume manifest path is unsafe" || return 1 ;;
    esac
    for name in PIN_RETAINED_RESUME_SOURCE PIN_RETAINED_RESUME_STATE \
        PIN_RETAINED_RESUME_LOG; do
      case "${!name}" in
        /*|../*|*/../*|*/..|..|*[$'\n\t']*)
          pinned_ge_fail "$name is not a safe project-relative path" || return 1 ;;
      esac
    done
    [[ "$PIN_RETAINED_RESUME_CACHE" == \
        \~/Documents/proton-rtsp/.podman-home ]] \
      || pinned_ge_fail "retained-resume cache is not the recorded shared cache" \
      || return 1
    PIN_RETAINED_RESUME_CACHE="${HOME:?HOME must be set}/Documents/proton-rtsp/.podman-home"
    pinned_ge_require_safe_absolute_path \
      PIN_RETAINED_RESUME_CACHE "$PIN_RETAINED_RESUME_CACHE" || return 1
    pinned_ge_require_safe_absolute_path \
      PIN_RETAINED_RESUME_BUILD "$PIN_RETAINED_RESUME_BUILD" || return 1
    pinned_ge_require_safe_absolute_path \
      PIN_RETAINED_RESUME_HOST_SHELL "$PIN_RETAINED_RESUME_HOST_SHELL" || return 1
  fi
  pinned_ge_validate_job_schedule "$PIN_DEFAULT_JOBS" \
    "$PIN_DEFAULT_MAKE_JOBS" "$PIN_DEFAULT_NINJA_JOBS" >/dev/null \
    || return 1
  for name in PIN_REGISTERED_SUBMODULE_COUNT PIN_GITLINK_COUNT \
      PIN_UNMAPPED_OPTIONAL_GITLINK_COUNT; do
    [[ "${!name}" =~ ^[0-9]+$ ]] \
      || pinned_ge_fail "$name is not a nonnegative integer" || return 1
  done
  [[ "$PIN_WITHOUT_NVIDIA_LIBS" =~ ^[01]$ && "$PIN_WITHOUT_VKLAYERS" =~ ^[01]$ ]] \
    || pinned_ge_fail "optional-component flags must be 0 or 1" || return 1
  # SE4-P16 commit C repealed the dual-DXVK mode. The seven PIN_DXVK_LEGACY_*
  # keys survive only in historical pins, beside a repealed dual-DXVK policy
  # (which the policy table refuses); a pin with a live policy may not carry
  # any of them.
  legacy_key_count=0
  for name in "${dxvk_legacy_keys[@]}"; do
    [[ -z "${!name:-}" ]] || legacy_key_count=$((legacy_key_count + 1))
  done
  if [[ "$legacy_key_count" != 0 ]] && ! pinned_ge_policy_is_repealed_dxvk_legacy; then
    pinned_ge_fail "PIN_DXVK_LEGACY_* keys belong to the dual-DXVK mode repealed in SE4-P16 commit C; launcher policy $PIN_PROTON_LAUNCHER_POLICY cannot carry them" || return 1
  fi
  # The stock DXVK reference comes whole or not at all, well formed (the
  # artifact verifier requires it; scripts/verify-single-dxvk.py reads it).
  local stock_key_count=0
  for name in "${stock_dxvk_keys[@]}"; do
    [[ -z "${!name:-}" ]] || stock_key_count=$((stock_key_count + 1))
  done
  if [[ "$stock_key_count" != 0 ]]; then
    [[ "$stock_key_count" == "${#stock_dxvk_keys[@]}" \
        && "$PIN_STOCK_PROTON_SHA256" =~ ^[0-9a-f]{64}$ \
        && "$PIN_STOCK_DXVK_COMMIT" =~ ^[0-9a-f]{40}$ ]] \
      || pinned_ge_fail "the stock DXVK reference needs PIN_STOCK_PROTON_SHA256, PIN_STOCK_DXVK_COMMIT and PIN_STOCK_DXVK_FILES, well formed" || return 1
    local stock_row
    local -a stock_rows
    IFS=, read -r -a stock_rows <<<"$PIN_STOCK_DXVK_FILES"
    for stock_row in "${stock_rows[@]}"; do
      [[ "$stock_row" =~ ^((i386|x86_64)-windows/)?[A-Za-z0-9_.-]+:(exact:[0-9a-f]{64}|pe-stamps:0x[0-9a-f]+:0x[0-9a-f]+:0x[0-9a-f]+:[0-9a-f]{64})$ ]] \
        || pinned_ge_fail "malformed PIN_STOCK_DXVK_FILES row: $stock_row" || return 1
    done
  fi
  if [[ -n "${PIN_FFMPEG_DAV1D_PATCH_SHA256:-}${PIN_FFMPEG_DAV1D_MAKEFILE_BLOB:-}" ]]; then
    [[ "$PIN_SCHEMA_VERSION" == 5 \
        && "${PIN_FFMPEG_DAV1D_PATCH_SHA256:-}" =~ ^[0-9a-f]{64}$ \
        && "${PIN_FFMPEG_DAV1D_MAKEFILE_BLOB:-}" =~ ^[0-9a-f]{40}$ ]] \
      || pinned_ge_fail "dav1d build module requires both patch and final Makefile digests in schema 5" || return 1
  fi
  if [[ -n "${PIN_FFMPEG_RTSPS_PATCH_SHA256:-}${PIN_FFMPEG_RTSPS_RTSP_BLOB:-}" ]]; then
    [[ "$PIN_SCHEMA_VERSION" == 5 \
        && "${PIN_FFMPEG_RTSPS_PATCH_SHA256:-}" =~ ^[0-9a-f]{64}$ \
        && "${PIN_FFMPEG_RTSPS_RTSP_BLOB:-}" =~ ^[0-9a-f]{40}$ ]] \
      || pinned_ge_fail "secure RTSP module requires both patch and final rtsp.c digests in schema 5" || return 1
  fi
  if [[ -n "${PIN_FFMPEG_MPEGVIDEO_PATCH_SHA256:-}${PIN_FFMPEG_MPEGVIDEO_MAKEFILE_BLOB:-}" ]]; then
    [[ "$PIN_SCHEMA_VERSION" == 5 \
        && "${PIN_FFMPEG_MPEGVIDEO_PATCH_SHA256:-}" =~ ^[0-9a-f]{64}$ \
        && "${PIN_FFMPEG_MPEGVIDEO_MAKEFILE_BLOB:-}" =~ ^[0-9a-f]{40}$ ]] \
      || pinned_ge_fail "MPEGVIDEO build module requires both patch and final Makefile digests in schema 5" || return 1
  fi
  if [[ -n "${PIN_FFMPEG_AAC_PARSER_PATCH_SHA256:-}${PIN_FFMPEG_AAC_PARSER_MAKEFILE_BLOB:-}" ]]; then
    # The AAC hunk's context contains the MPEGVIDEO flag, so it can only follow it.
    [[ "$PIN_SCHEMA_VERSION" == 5 && -n "${PIN_FFMPEG_MPEGVIDEO_PATCH_SHA256:-}" \
        && "${PIN_FFMPEG_AAC_PARSER_PATCH_SHA256:-}" =~ ^[0-9a-f]{64}$ \
        && "${PIN_FFMPEG_AAC_PARSER_MAKEFILE_BLOB:-}" =~ ^[0-9a-f]{40}$ ]] \
      || pinned_ge_fail "AAC parser build module requires the MPEGVIDEO module and both patch and final Makefile digests in schema 5" || return 1
  fi
  if [[ -n "${PIN_FFMPEG_HTTP_SEEK_PATCH_SHA256:-}${PIN_FFMPEG_HTTP_SEEK_HTTP_BLOB:-}" ]]; then
    [[ "$PIN_SCHEMA_VERSION" == 5 \
        && "${PIN_FFMPEG_HTTP_SEEK_PATCH_SHA256:-}" =~ ^[0-9a-f]{64}$ \
        && "${PIN_FFMPEG_HTTP_SEEK_HTTP_BLOB:-}" =~ ^[0-9a-f]{40}$ ]] \
      || pinned_ge_fail "HTTP seek module requires both patch and final http.c digests in schema 5" || return 1
  fi
  if [[ -n "${PIN_FFMPEG_HTTP_FILESIZE_PATCH_SHA256:-}${PIN_FFMPEG_HTTP_FILESIZE_HTTP_BLOB:-}" ]]; then
    [[ "$PIN_SCHEMA_VERSION" == 5 && -n "${PIN_FFMPEG_HTTP_SEEK_PATCH_SHA256:-}" \
        && "${PIN_FFMPEG_HTTP_FILESIZE_PATCH_SHA256:-}" =~ ^[0-9a-f]{64}$ \
        && "${PIN_FFMPEG_HTTP_FILESIZE_HTTP_BLOB:-}" =~ ^[0-9a-f]{40}$ ]] \
      || pinned_ge_fail "HTTP filesize companion requires the HTTP-seek module and both patch/postimage digests in schema 5" || return 1
  fi
  if [[ -n "${PIN_FFMPEG_HTTP_CHUNKEND_PATCH_SHA256:-}${PIN_FFMPEG_HTTP_CHUNKEND_HTTP_BLOB:-}" ]]; then
    # The module's http.c preimage is the HTTP-filesize postimage.
    [[ "$PIN_SCHEMA_VERSION" == 5 && -n "${PIN_FFMPEG_HTTP_SEEK_PATCH_SHA256:-}" \
        && -n "${PIN_FFMPEG_HTTP_FILESIZE_PATCH_SHA256:-}" \
        && "${PIN_FFMPEG_HTTP_CHUNKEND_PATCH_SHA256:-}" =~ ^[0-9a-f]{64}$ \
        && "${PIN_FFMPEG_HTTP_CHUNKEND_HTTP_BLOB:-}" =~ ^[0-9a-f]{40}$ ]] \
      || pinned_ge_fail "HTTP chunked-end module requires the HTTP-seek and HTTP-filesize modules and both patch/postimage digests in schema 5" || return 1
  fi
  if [[ -n "${PIN_FFMPEG_HLS_EARLY_SEEK_PATCH_SHA256:-}${PIN_FFMPEG_HLS_EARLY_SEEK_HLS_BLOB:-}" ]]; then
    [[ "$PIN_SCHEMA_VERSION" == 5 \
        && "${PIN_FFMPEG_HLS_EARLY_SEEK_PATCH_SHA256:-}" =~ ^[0-9a-f]{64}$ \
        && "${PIN_FFMPEG_HLS_EARLY_SEEK_HLS_BLOB:-}" =~ ^[0-9a-f]{40}$ ]] \
      || pinned_ge_fail "HLS early-seek companion requires both patch/postimage digests in schema 5" || return 1
  fi
  if [[ -n "${PIN_FFMPEG_HLS_INIT_CONFIG_PATCH_SHA256:-}${PIN_FFMPEG_HLS_INIT_CONFIG_HLS_BLOB:-}" ]]; then
    # E6 applies on top of the HLS early-seek companion, so that pair is required too.
    [[ "$PIN_SCHEMA_VERSION" == 5 \
        && "${PIN_FFMPEG_HLS_INIT_CONFIG_PATCH_SHA256:-}" =~ ^[0-9a-f]{64}$ \
        && "${PIN_FFMPEG_HLS_INIT_CONFIG_HLS_BLOB:-}" =~ ^[0-9a-f]{40}$ \
        && "${PIN_FFMPEG_HLS_EARLY_SEEK_PATCH_SHA256:-}" =~ ^[0-9a-f]{64}$ \
        && "${PIN_FFMPEG_HLS_EARLY_SEEK_HLS_BLOB:-}" =~ ^[0-9a-f]{40}$ ]] \
      || pinned_ge_fail "HLS init-config companion requires both patch/postimage digests and the HLS early-seek companion in schema 5" || return 1
  fi
  if [[ -n "${PIN_FFMPEG_WAKE_FD_PATCH_SHA256:-}${PIN_FFMPEG_WAKE_FD_BLOBS:-}" ]]; then
    # The thread wake-fd companion applies last (the SE4-P13 read-only exports companion, when pinned, follows it): its rtsp.c
    # preimage is the secure-RTSP postimage and its hls.c
    # preimage is the HLS init-config postimage, so those companions are required too.
    [[ "$PIN_SCHEMA_VERSION" == 5 \
        && "${PIN_FFMPEG_WAKE_FD_PATCH_SHA256:-}" =~ ^[0-9a-f]{64}$ \
        && -n "${PIN_FFMPEG_RTSPS_PATCH_SHA256:-}" \
        && -n "${PIN_FFMPEG_HLS_INIT_CONFIG_PATCH_SHA256:-}" ]] \
      || pinned_ge_fail "FFmpeg wake-fd companion requires its patch digest, the secure-RTSP and the HLS init-config companions in schema 5" || return 1
    pinned_ge_wake_fd_blob_entries >/dev/null || return 1
  fi
  if [[ -n "${PIN_FFMPEG_EXPORTS_PATCH_SHA256:-}${PIN_FFMPEG_EXPORTS_BLOBS:-}" ]]; then
    # SE4-P13 freeze (Q2): the read-only exports companion applies after the wake-fd one (its hls.c preimage is the wake-fd
    # postimage), so that companion is required too.
    [[ "$PIN_SCHEMA_VERSION" == 5 \
        && "${PIN_FFMPEG_EXPORTS_PATCH_SHA256:-}" =~ ^[0-9a-f]{64}$ \
        && -n "${PIN_FFMPEG_EXPORTS_BLOBS:-}" \
        && -n "${PIN_FFMPEG_WAKE_FD_PATCH_SHA256:-}" ]] \
      || pinned_ge_fail "FFmpeg exports companion requires its patch digest, its postimage blobs and the wake-fd companion in schema 5" || return 1
    pinned_ge_ffmpeg_exports_blob_entries >/dev/null || return 1
  fi
  if [[ -n "${PIN_FFMPEG_HLS_RTMP_PATCH_SHA256:-}${PIN_FFMPEG_HLS_RTMP_BLOBS:-}" ]]; then
    # The HLS and RTMP companion applies after the exports one: its hls.c preimage is that companion's postimage.
    [[ "$PIN_SCHEMA_VERSION" == 5 \
        && "${PIN_FFMPEG_HLS_RTMP_PATCH_SHA256:-}" =~ ^[0-9a-f]{64}$ \
        && -n "${PIN_FFMPEG_HLS_RTMP_BLOBS:-}" \
        && -n "${PIN_FFMPEG_EXPORTS_PATCH_SHA256:-}" ]] \
      || pinned_ge_fail "FFmpeg HLS and RTMP companion requires its patch digest, its postimage blobs and the exports companion in schema 5" || return 1
    pinned_ge_ffmpeg_hls_rtmp_blob_entries >/dev/null || return 1
  fi
  # SE4-P21: each late companion requires its patch digest, its postimage blobs and the companion applied before it.
  local late_key late_name late_label late_file late_sha late_blobs late_before=PIN_FFMPEG_HLS_RTMP_PATCH_SHA256
  while IFS=$'\t' read -r late_key late_name late_label late_file; do
    late_sha="PIN_FFMPEG_${late_key}_PATCH_SHA256" late_blobs="PIN_FFMPEG_${late_key}_BLOBS"
    if [[ -n "${!late_sha:-}${!late_blobs:-}" ]]; then
      [[ "$PIN_SCHEMA_VERSION" == 5 && "${!late_sha:-}" =~ ^[0-9a-f]{64}$ && -n "${!late_blobs:-}" && -n "${!late_before:-}" ]] \
        || pinned_ge_fail "FFmpeg $late_label companion requires its patch digest, its postimage blobs and $late_before in schema 5" || return 1
      pinned_ge_ffmpeg_companion_blob_entries "$late_blobs" >/dev/null || return 1
    fi
    late_before="$late_sha"
  done < <(pinned_ge_ffmpeg_late_companions all)
  if [[ -n "${PIN_GE_SKIP_PATCHES:-}" ]]; then
    pinned_ge_ge_skip_patch_entries >/dev/null || return 1
  fi
  # SE4-P13 (D7): GE-Proton11-14's driver has no protonfixes application. Unset = exactly one (every earlier pin);
  # absent = none, which leaves the GE patch-overlap hook (keyed on that application) nowhere to run.
  if [[ -n "${PIN_GE_PROTONFIXES_PATCH_POINT+present}" ]]; then
    [[ "$PIN_GE_PROTONFIXES_PATCH_POINT" == absent && "$PINNED_GE_HAS_PATCH_OVERLAP" == 0 ]] \
      || pinned_ge_fail "PIN_GE_PROTONFIXES_PATCH_POINT must be absent, without a GE patch-overlap manifest" || return 1
  fi
  # SE4-P13 (D8): GE-Proton11-14 builds piper-phonemize as its own package (build-pinned-ge.sh stages its inputs offline).
  if [[ -n "${PIN_PIPER_BUILD_LAYOUT+present}" ]]; then
    [[ "$PIN_PIPER_BUILD_LAYOUT" == phonemize-package ]] \
      || pinned_ge_fail "PIN_PIPER_BUILD_LAYOUT must be phonemize-package when set" || return 1
  fi
  # SE4-P13 (GE-Proton11-14): the sha256 of the exact final Wine diff-check output that GE's own post-hook patches leave.
  # Unset (every earlier pin): the final output must equal the hook baseline.
  if [[ -n "${PIN_GE_FINAL_WINE_DIFF_CHECK_SHA256+present}" ]]; then
    [[ "$PIN_GE_FINAL_WINE_DIFF_CHECK_SHA256" =~ ^[0-9a-f]{64}$ ]] \
      || pinned_ge_fail "PIN_GE_FINAL_WINE_DIFF_CHECK_SHA256 must be a lowercase SHA-256" || return 1
  fi
  # SE4-P20 on GE-Proton11-19: GE's Makefile.in enables FFmpeg's crypto protocol itself, so the crypto build module
  # (patches/ffmpeg-build) is not applied. Unset (every earlier pin): the module is applied and its keys are required.
  if [[ -n "${PIN_FFMPEG_CRYPTO_MODULE+present}" ]]; then
    [[ "$PIN_SCHEMA_VERSION" == 5 && "$PIN_FFMPEG_CRYPTO_MODULE" == absent \
        && -z "${PIN_FFMPEG_CRYPTO_BUILD_SERIES+present}" ]] \
      || pinned_ge_fail "PIN_FFMPEG_CRYPTO_MODULE must be absent, in schema 5, without PIN_FFMPEG_CRYPTO_BUILD_SERIES" || return 1
  fi
  # SE4-P20 on GE-Proton11-19: the FFmpeg protocols GE's Makefile.in enables beyond https and crypto (GE-Proton11-19: rtmp and
  # rtmps, for GE's winedmo RTMP patch). The reviewed value is exactly rtmp,rtmps, and only with PIN_FFMPEG_CRYPTO_MODULE=absent,
  # whose checks read GE's protocol list. Unset (every earlier pin): FFmpeg enables no protocol beyond the project's set.
  if [[ -n "${PIN_FFMPEG_GE_EXTRA_PROTOCOLS+present}" ]]; then
    [[ "$PIN_FFMPEG_GE_EXTRA_PROTOCOLS" == rtmp,rtmps && -n "${PIN_FFMPEG_CRYPTO_MODULE+present}" ]] \
      || pinned_ge_fail "PIN_FFMPEG_GE_EXTRA_PROTOCOLS must be rtmp,rtmps, with PIN_FFMPEG_CRYPTO_MODULE=absent" || return 1
  fi
}

# SE4-P20 on GE-Proton11-19: true when the pin applies no FFmpeg crypto build module (PIN_FFMPEG_CRYPTO_MODULE=absent).
pinned_ge_ffmpeg_crypto_module_absent() {
  [[ "${PIN_FFMPEG_CRYPTO_MODULE:-}" == absent ]]
}

# SE4-P20 on GE-Proton11-19 (PIN_FFMPEG_CRYPTO_MODULE=absent): GE's Makefile.in, or the FFmpeg module chain's postimage of it,
# enables FFmpeg's crypto protocol exactly once, and its --enable-protocol= set is exactly https, crypto and the pin's
# PIN_FFMPEG_GE_EXTRA_PROTOCOLS, one protocol per line.
pinned_ge_require_ge_ffmpeg_protocols() {
  local makefile="$1" actual expected
  [[ -f "$makefile" && ! -L "$makefile" ]] \
    || pinned_ge_fail "Makefile.in is absent or unsafe: $makefile" || return 1
  [[ "$(rg -c '^[[:space:]]*--enable-protocol=crypto[[:space:]]*\\$' "$makefile" || true)" == 1 ]] \
    || pinned_ge_fail "FFmpeg crypto protocol is not enabled exactly once" || return 1
  actual="$(LC_ALL=C sed -n 's/^[[:space:]]*--enable-protocol=\([a-z0-9_]*\)[[:space:]]*\\$/\1/p' "$makefile" | LC_ALL=C sort)"
  expected="$({
    printf '%s\n' https crypto
    [[ -z "${PIN_FFMPEG_GE_EXTRA_PROTOCOLS:-}" ]] || tr , '\n' <<<"$PIN_FFMPEG_GE_EXTRA_PROTOCOLS"
  } | LC_ALL=C sort)"
  [[ "$actual" == "$expected" \
      && "$(grep -c -F -e 'enable-protocol' "$makefile" || true)" == "$(wc -l <<<"$expected")" ]] || {
    printf 'Makefile.in FFmpeg protocols:\n%s\nExpected:\n%s\n' "$actual" "$expected" >&2
    pinned_ge_fail "Makefile.in enables an unexpected FFmpeg protocol set"
    return 1
  }
}

# SE4-P13 (GE-Proton11-14): the state value final_diff_check_baseline_match. Without PIN_GE_FINAL_WINE_DIFF_CHECK_SHA256 (every
# earlier pin) it is `passed`: the final Wine diff-check equals the hook baseline. With it, `pinned-final`: the final output is
# the pinned one, checked and recorded by prepare-pinned-ge-source.sh.
pinned_ge_final_diff_check_match_value() {
  if [[ -n "${PIN_GE_FINAL_WINE_DIFF_CHECK_SHA256:-}" ]]; then
    printf 'pinned-final\n'
  else
    printf 'passed\n'
  fi
}

# Optional pin deviation PIN_GE_SKIP_PATCHES=<path>:<sha256>[,<path>:<sha256>...]:
# GE patch applications omitted from the generated copy of GE's driver.
# Prints "path<TAB>sha256" per entry; prints nothing when the pin has none.
pinned_ge_ge_skip_patch_entries() {
  [[ -n "${PIN_GE_SKIP_PATCHES:-}" ]] || return 0
  local value="$PIN_GE_SKIP_PATCHES" entry path sha
  local -a entries
  local -A seen_paths=()
  [[ "$value" != ,* && "$value" != *, && "$value" != *,,* ]] \
    || pinned_ge_fail "PIN_GE_SKIP_PATCHES has an empty entry" || return 1
  IFS=, read -r -a entries <<<"$value"
  for entry in "${entries[@]}"; do
    [[ "$entry" =~ ^(patches/[A-Za-z0-9._+/-]+\.patch):([0-9a-f]{64})$ ]] \
      || pinned_ge_fail "PIN_GE_SKIP_PATCHES entry is not <patches/...patch>:<sha256>: $entry" || return 1
    path="${BASH_REMATCH[1]}"
    sha="${BASH_REMATCH[2]}"
    case "/$path/" in
      *//*|*/../*|*/./*) pinned_ge_fail "PIN_GE_SKIP_PATCHES path is not normalized: $path" || return 1 ;;
    esac
    [[ -z "${seen_paths[$path]+present}" ]] \
      || pinned_ge_fail "PIN_GE_SKIP_PATCHES repeats a path: $path" || return 1
    seen_paths["$path"]=1
    printf '%s\t%s\n' "$path" "$sha"
  done
}

# Form of each skip in a generated driver: "dir-member" when the driver carries
# the skip-aware directory case for the entry, otherwise "line". Prints
# "path<TAB>form" per entry; prints nothing when the pin has none.
pinned_ge_ge_skip_forms() {
  local driver="$1" path sha dir name form
  [[ -n "${PIN_GE_SKIP_PATCHES:-}" ]] || return 0
  [[ -f "$driver" && ! -L "$driver" ]] \
    || pinned_ge_fail "generated GE driver is absent: $driver" || return 1
  while IFS=$'\t' read -r path sha; do
    dir="${path%/*}"
    name="${path##*/}"
    if [[ "$(grep -c -F -e "            \"../$dir//$name\")" "$driver" || true)" == 1 ]]; then
      # shellcheck disable=SC2100 # a plain assignment, not arithmetic
      form=dir-member
    else
      form=line
    fi
    printf '%s\t%s\n' "$path" "$form"
  done < <(pinned_ge_ge_skip_patch_entries)
}

# "path=form,path=form" for the state records, only when some skip uses the
# dir-member form (a pin using only the single-line form records nothing new).
pinned_ge_ge_skip_forms_value() {
  local driver="$1" path form value="" any=0
  [[ -n "${PIN_GE_SKIP_PATCHES:-}" ]] || return 0
  while IFS=$'\t' read -r path form; do
    [[ "$form" == dir-member ]] && any=1
    value+="${value:+,}$path=$form"
  done < <(pinned_ge_ge_skip_forms "$driver")
  [[ "$any" == 1 ]] && printf '%s\n' "$value"
  return 0
}

# Prepared-state/invocation record for the optional skip. Empty output keeps
# every pin without the field byte-identical. With the generated driver, a
# dir-member skip also records its form.
pinned_ge_ge_skip_records() {
  [[ -n "${PIN_GE_SKIP_PATCHES:-}" ]] || return 0
  printf 'ge_skipped_patches\t%s\n' "$PIN_GE_SKIP_PATCHES"
  [[ -n "${1:-}" ]] || return 0
  local forms
  forms="$(pinned_ge_ge_skip_forms_value "$1")" || return 1
  [[ -z "$forms" ]] || printf 'ge_skipped_patch_forms\t%s\n' "$forms"
}

# Require a state file to carry exactly the pin's skip record (or none), and
# optionally that the generated driver omits exactly those applications. With
# a driver, the dir-member form is checked as well (form record, exact skip-aware
# function, and with the driver log and the source tree, one skip line plus
# every other directory member logged as applied).
pinned_ge_require_ge_skip_state() {
  local file="$1" driver="${2:-}" log="${3:-}" source_dir="${4:-}" path sha form
  local forms_record forms_expected dir name member expected_members logged_members normalized func_block
  if [[ -z "${PIN_GE_SKIP_PATCHES:-}" ]]; then
    ! grep -q -P '^ge_skipped_patches\t|^ge_skipped_patch_forms\t' "$file" \
      || pinned_ge_fail "state records a skipped GE patch the pin does not declare: $file" || return 1
    return 0
  fi
  [[ "$(grep -c -P '^ge_skipped_patches\t' "$file")" == 1 \
      && "$(pinned_ge_state_value "$file" ge_skipped_patches)" == "$PIN_GE_SKIP_PATCHES" ]] \
    || pinned_ge_fail "skipped GE patch provenance differs from the pin: $file" || return 1
  [[ "$(grep -c -P '^ge_skipped_patch_forms\t' "$file" || true)" -le 1 ]] \
    || pinned_ge_fail "skipped GE patch form record is repeated: $file" || return 1
  forms_record=""
  if grep -q -P '^ge_skipped_patch_forms\t' "$file"; then
    forms_record="$(pinned_ge_state_value "$file" ge_skipped_patch_forms)"
  fi
  if [[ -z "$driver" ]]; then
    # No driver: the record, when present, must name exactly the pin's entries.
    if [[ -n "$forms_record" ]]; then
      forms_expected=""
      while IFS=$'\t' read -r path sha; do
        forms_expected+="${forms_expected:+,}$path=F"
      done < <(pinned_ge_ge_skip_patch_entries)
      normalized="${forms_record//=dir-member/=F}"
      normalized="${normalized//=line/=F}"
      [[ "$normalized" == "$forms_expected" && "$forms_record" == *=dir-member* ]] \
        || pinned_ge_fail "skipped GE patch form record is malformed: $file" || return 1
    fi
    return 0
  fi
  while IFS=$'\t' read -r path sha; do
    [[ "$(grep -c -F -e "apply_patch \"../$path\"" "$driver" || true)" == 0 \
        && "$(grep -c -F -e "echo \"WINE: -RTSP- skipping GE patch (pinned deviation): $path\"" "$driver" || true)" == 1 ]] \
      || pinned_ge_fail "generated GE driver does not omit exactly the pinned skipped patch: $path" || return 1
  done < <(pinned_ge_ge_skip_patch_entries)
  forms_expected="$(pinned_ge_ge_skip_forms_value "$driver")" || return 1
  [[ "$forms_record" == "$forms_expected" ]] \
    || pinned_ge_fail "skipped GE patch form record differs from the generated driver: $file" || return 1
  # Every dir-member skip of the driver: a directory's other skipped members are not logged as applied (SE4-P20 on
  # GE-Proton11-19 skips seven ge-video-rework members). Identical for a pin with one dir-member skip per directory.
  local -A dir_member_skips=()
  while IFS=$'\t' read -r path form; do
    [[ "$form" == dir-member ]] && dir_member_skips["$path"]=1
  done < <(pinned_ge_ge_skip_forms "$driver")
  while IFS=$'\t' read -r path form; do
    [[ "$form" == dir-member ]] || continue
    dir="${path%/*}"
    name="${path##*/}"
    # The skip-aware function (and its skip/applying case lines) occur exactly once.
    func_block="$(awk '/^apply_all_in_dir\(\) \{$/ {f=1} f {print} f && /^\}$/ {exit}' "$driver")"
    [[ "$(grep -c -F -e 'apply_all_in_dir() {' "$driver" || true)" == 1 \
        && "$(grep -c -F -e "            \"../$dir//$name\")" <<<"$func_block" || true)" == 1 \
        && "$(grep -c -F -e "            \"../$dir//\"*)" <<<"$func_block" || true)" == 1 \
        && "$(grep -c -x -F -e "        case \"\$patch\" in" <<<"$func_block" || true)" == 1 \
        && "$(grep -c -x -F -e "        apply_patch \"\$patch\"" <<<"$func_block" || true)" == 1 \
        && "$(grep -c -F -e "apply_all_in_dir \"../$dir/\"" "$driver" || true)" == 1 ]] \
      || pinned_ge_fail "generated GE driver lacks the exact skip-aware directory application: $path" || return 1
    [[ -z "$log" ]] && continue
    [[ -n "$source_dir" && -d "$source_dir/$dir" ]] \
      || pinned_ge_fail "source directory needed to check the skipped member's directory: $dir" || return 1
    [[ "$(grep -c -x -F -e "WINE: -RTSP- skipping GE patch (pinned deviation): $path" "$log" || true)" == 1 ]] \
      || pinned_ge_fail "patch-driver log lacks exactly one skip line for $path" || return 1
    expected_members="$(
      for member in "$source_dir/$dir"/*.patch; do
        member="${member##*/}"
        [[ -n "${dir_member_skips[$dir/$member]+present}" ]] \
          || printf 'WINE: -RTSP- applying GE patch (skip-aware directory): %s/%s\n' "$dir" "$member"
      done | LC_ALL=C sort)"
    logged_members="$(grep -E "^WINE: -RTSP- applying GE patch \(skip-aware directory\): $dir/[^/]+$" "$log" | LC_ALL=C sort)"
    [[ -n "$expected_members" && "$expected_members" == "$logged_members" ]] \
      || pinned_ge_fail "patch-driver log does not show the other members of $dir applied: $path" || return 1
  done < <(pinned_ge_ge_skip_forms "$driver")
}

pinned_ge_http_filesize_patch() {
  local patch="$PINNED_GE_ROOT/patches/proposed/ffmpeg-http-restore-filesize-on-failed-seek.patch"
  [[ -n "${PIN_FFMPEG_HTTP_FILESIZE_PATCH_SHA256:-}" \
      && "$(pinned_ge_sha256 "$patch")" == "$PIN_FFMPEG_HTTP_FILESIZE_PATCH_SHA256" ]] \
    || pinned_ge_fail "HTTP filesize companion differs from the selected pin" || return 1
  printf '%s\n' "$patch"
}

pinned_ge_http_chunkend_patch() {
  local patch="$PINNED_GE_ROOT/patches/proposed/ffmpeg-http-chunked-end-not-premature.patch"
  [[ -n "${PIN_FFMPEG_HTTP_CHUNKEND_PATCH_SHA256:-}" \
      && "$(pinned_ge_sha256 "$patch")" == "$PIN_FFMPEG_HTTP_CHUNKEND_PATCH_SHA256" ]] \
    || pinned_ge_fail "HTTP chunked-end module differs from the selected pin" || return 1
  printf '%s\n' "$patch"
}

pinned_ge_hls_early_seek_patch() {
  local patch="$PINNED_GE_ROOT/patches/proposed/ffmpeg-hls-allow-seeks-before-first-segment.patch"
  [[ -n "${PIN_FFMPEG_HLS_EARLY_SEEK_PATCH_SHA256:-}" \
      && "$(pinned_ge_sha256 "$patch")" == "$PIN_FFMPEG_HLS_EARLY_SEEK_PATCH_SHA256" ]] \
    || pinned_ge_fail "HLS early-seek companion differs from the selected pin" || return 1
  printf '%s\n' "$patch"
}

pinned_ge_hls_init_config_patch() {
  local patch="$PINNED_GE_ROOT/patches/proposed/ffmpeg-hls-announce-changed-init-codec-config.patch"
  [[ -n "${PIN_FFMPEG_HLS_INIT_CONFIG_PATCH_SHA256:-}" \
      && "$(pinned_ge_sha256 "$patch")" == "$PIN_FFMPEG_HLS_INIT_CONFIG_PATCH_SHA256" ]] \
    || pinned_ge_fail "HLS init-config companion differs from the selected pin" || return 1
  printf '%s\n' "$patch"
}

# The FFmpeg thread wake-fd companion (SE4-P9, E6/0064): applied after every other companion except the read-only exports one
# (SE4-P13 freeze, Q2), the HLS and RTMP one and the late ones, which, when pinned, follow it.
pinned_ge_wake_fd_patch() {
  local patch="$PINNED_GE_ROOT/patches/proposed/ffmpeg-wake-blocking-network-waits-with-a-thread-wake-fd.patch"
  [[ -n "${PIN_FFMPEG_WAKE_FD_PATCH_SHA256:-}" \
      && "$(pinned_ge_sha256 "$patch")" == "$PIN_FFMPEG_WAKE_FD_PATCH_SHA256" ]] \
    || pinned_ge_fail "FFmpeg wake-fd companion differs from the selected pin" || return 1
  printf '%s\n' "$patch"
}

# PIN_FFMPEG_WAKE_FD_BLOBS=<libavformat/path>:<git blob>[,...]: the post-image blob of every file the companion touches,
# in sorted path order. Prints "path<TAB>blob" per entry (and nothing when the pin has no companion). It must name
# libavformat/rtsp.c and libavformat/hls.c, whose final blobs supersede the secure-RTSP and HLS init-config ones.
pinned_ge_wake_fd_blob_entries() {
  [[ -n "${PIN_FFMPEG_WAKE_FD_BLOBS:-}" ]] || return 0
  local LC_ALL=C
  local value="$PIN_FFMPEG_WAKE_FD_BLOBS" entry path previous="" seen_rtsp=0 seen_hls=0
  local -a entries
  [[ "$value" != ,* && "$value" != *, && "$value" != *,,* ]] \
    || pinned_ge_fail "PIN_FFMPEG_WAKE_FD_BLOBS has an empty entry" || return 1
  IFS=, read -r -a entries <<<"$value"
  for entry in "${entries[@]}"; do
    [[ "$entry" =~ ^(libavformat/[A-Za-z0-9_.-]+):([0-9a-f]{40})$ ]] \
      || pinned_ge_fail "PIN_FFMPEG_WAKE_FD_BLOBS entry is not <libavformat/file>:<git blob>: $entry" || return 1
    path="${BASH_REMATCH[1]}"
    [[ -z "$previous" || "$previous" < "$path" ]] \
      || pinned_ge_fail "PIN_FFMPEG_WAKE_FD_BLOBS is not in strictly ascending path order at: $path" || return 1
    previous="$path"
    [[ "$path" != libavformat/rtsp.c ]] || seen_rtsp=1
    [[ "$path" != libavformat/hls.c ]] || seen_hls=1
    printf '%s\t%s\n' "$path" "${BASH_REMATCH[2]}"
  done
  [[ "$seen_rtsp" == 1 && "$seen_hls" == 1 ]] \
    || pinned_ge_fail "PIN_FFMPEG_WAKE_FD_BLOBS must include libavformat/rtsp.c and libavformat/hls.c" || return 1
}

# Final blob of one libavformat file after the wake-fd companion; prints nothing when the pin has no such entry.
pinned_ge_wake_fd_blob() {
  local want="$1" path blob
  while IFS=$'\t' read -r path blob; do
    [[ "$path" != "$want" ]] || { printf '%s\n' "$blob"; return 0; }
  done < <(pinned_ge_wake_fd_blob_entries)
  return 0
}

# The FFmpeg read-only exports companion (SE4-P13 freeze, Q2; WineDMO 0112c reads its two options): applied after the wake-fd one.
pinned_ge_ffmpeg_exports_patch() {
  local patch="$PINNED_GE_ROOT/patches/proposed/ffmpeg-export-http-resource-size-and-hls-playlist-end.patch"
  [[ -n "${PIN_FFMPEG_EXPORTS_PATCH_SHA256:-}" \
      && "$(pinned_ge_sha256 "$patch")" == "$PIN_FFMPEG_EXPORTS_PATCH_SHA256" ]] \
    || pinned_ge_fail "FFmpeg exports companion differs from the selected pin" || return 1
  printf '%s\n' "$patch"
}

# PIN_FFMPEG_EXPORTS_BLOBS=<libavformat/path>:<git blob>[,...]: as PIN_FFMPEG_WAKE_FD_BLOBS, the post-image blob of every file the
# exports companion touches, in sorted path order. These are the files' final blobs, except for a file that a later companion
# touches again.
pinned_ge_ffmpeg_exports_blob_entries() {
  pinned_ge_ffmpeg_companion_blob_entries PIN_FFMPEG_EXPORTS_BLOBS
}

# The FFmpeg HLS and RTMP companion: applied after the exports one. Only the late companions, when pinned, follow it.
pinned_ge_ffmpeg_hls_rtmp_patch() {
  local patch="$PINNED_GE_ROOT/patches/proposed/ffmpeg-hls-empty-playlists-and-cookies-rtmp-clean-close.patch"
  [[ -n "${PIN_FFMPEG_HLS_RTMP_PATCH_SHA256:-}" \
      && "$(pinned_ge_sha256 "$patch")" == "$PIN_FFMPEG_HLS_RTMP_PATCH_SHA256" ]] \
    || pinned_ge_fail "FFmpeg HLS and RTMP companion differs from the selected pin" || return 1
  printf '%s\n' "$patch"
}

# PIN_FFMPEG_HLS_RTMP_BLOBS: as PIN_FFMPEG_EXPORTS_BLOBS.
pinned_ge_ffmpeg_hls_rtmp_blob_entries() {
  pinned_ge_ffmpeg_companion_blob_entries PIN_FFMPEG_HLS_RTMP_BLOBS
}

# SE4-P21: the late FFmpeg companions, applied after the HLS and RTMP one, in this order. Each row: KEY of the pin keys
# PIN_FFMPEG_<KEY>_PATCH_SHA256 and PIN_FFMPEG_<KEY>_BLOBS, name in the records, label in messages, file in patches/proposed.
# Prints the rows that the loaded pin has (none for an earlier pin), or with "all" every row.
pinned_ge_ffmpeg_late_companions() {
  local row sha
  for row in \
      $'RTMP_REPLY\trtmp_reply\tRTMP-reply\tffmpeg-rtmp-keep-reading-after-a-failed-reply.patch' \
      $'HOST_LOOKUP\thost_lookup\thost-lookup\tffmpeg-http-stop-retrying-a-host-that-does-not-exist.patch'; do
    sha="PIN_FFMPEG_${row%%$'\t'*}_PATCH_SHA256"
    [[ "${1:-}" != all && -z "${!sha:-}" ]] || printf '%s\n' "$row"
  done
}

# Prints the path of the late companion KEY after comparing it with the pin.
pinned_ge_ffmpeg_late_patch() {
  local want="$1" key name label file sha="PIN_FFMPEG_${1}_PATCH_SHA256"
  while IFS=$'\t' read -r key name label file; do
    [[ "$key" == "$want" ]] || continue
    [[ "$(pinned_ge_sha256 "$PINNED_GE_ROOT/patches/proposed/$file")" == "${!sha}" ]] \
      || pinned_ge_fail "FFmpeg $label companion differs from the selected pin" || return 1
    printf '%s\n' "$PINNED_GE_ROOT/patches/proposed/$file"
    return 0
  done < <(pinned_ge_ffmpeg_late_companions)
  pinned_ge_fail "the selected pin has no FFmpeg companion $want"
}

# Prints "path<TAB>blob" for each entry of the pin key KEY, a list <path>:<git blob>[,...] in sorted path order. A path is a file
# in libavformat/, libavformat/tests/ or doc/.
pinned_ge_ffmpeg_companion_blob_entries() {
  local key="$1"
  [[ -n "${!key:-}" ]] || return 0
  local LC_ALL=C
  local value="${!key}" entry path previous=""
  local -a entries
  [[ "$value" != ,* && "$value" != *, && "$value" != *,,* ]] \
    || pinned_ge_fail "$key has an empty entry" || return 1
  IFS=, read -r -a entries <<<"$value"
  for entry in "${entries[@]}"; do
    [[ "$entry" =~ ^((libavformat/|libavformat/tests/|doc/)[A-Za-z0-9_.-]+):([0-9a-f]{40})$ ]] \
      || pinned_ge_fail "$key entry is not <libavformat/file>:<git blob> (or a file in libavformat/tests/ or doc/): $entry" || return 1
    path="${BASH_REMATCH[1]}"
    [[ -z "$previous" || "$previous" < "$path" ]] \
      || pinned_ge_fail "$key is not in strictly ascending path order at: $path" || return 1
    previous="$path"
    printf '%s\t%s\n' "$path" "${BASH_REMATCH[3]}"
  done
}

# Final blob of one libavformat file after the exports companion; prints nothing when it does not touch the file.
pinned_ge_ffmpeg_exports_blob() {
  local want="$1" path blob
  while IFS=$'\t' read -r path blob; do
    [[ "$path" != "$want" ]] || { printf '%s\n' "$blob"; return 0; }
  done < <(pinned_ge_ffmpeg_exports_blob_entries)
  return 0
}

# Final blob of one libavformat file after the HLS and RTMP companion; prints nothing when it does not touch the file.
pinned_ge_ffmpeg_hls_rtmp_blob() {
  local want="$1" path blob
  while IFS=$'\t' read -r path blob; do
    [[ "$path" != "$want" ]] || { printf '%s\n' "$blob"; return 0; }
  done < <(pinned_ge_ffmpeg_hls_rtmp_blob_entries)
  return 0
}

# SE4-P13 commit 2: the AVOption names the pinned exports companion adds, which WineDMO reads (0112c: all_playlists_finished,
# resource_size) or sets (0113: close_delimited_eof, only when the linked libavformat has it). Looked up in the pinned file,
# in one spelling. verify-preparation.sh uses it (a series with 0113 requires close_delimited_eof); since commit 3 the
# packaged-library check in verify-pinned-ge-artifact.sh does not, it reads the companion itself.
pinned_ge_ffmpeg_exports_option_names() {
  local patch name
  patch="$(pinned_ge_ffmpeg_exports_patch)" || return 1
  for name in all_playlists_finished resource_size close_delimited_eof; do
    grep -Eq '^\+ *\{ *"'"$name"'",' "$patch" && printf '%s\n' "$name"
  done
  return 0
}

# The final blob of one FFmpeg file: that of the last companion which touches it, first the late ones, then the HLS and RTMP
# one, then the exports one, else DEFAULT (unchanged without them).
pinned_ge_ffmpeg_final_blob() {
  local blob='' key rest path late_blob
  while IFS=$'\t' read -r key rest; do
    while IFS=$'\t' read -r path late_blob; do
      [[ "$path" != "$1" ]] || blob="$late_blob"
    done < <(pinned_ge_ffmpeg_companion_blob_entries "PIN_FFMPEG_${key}_BLOBS")
  done < <(pinned_ge_ffmpeg_late_companions)
  [[ -n "$blob" ]] || blob="$(pinned_ge_ffmpeg_hls_rtmp_blob "$1")" || return 1
  [[ -n "$blob" ]] || blob="$(pinned_ge_ffmpeg_exports_blob "$1")" || return 1
  printf '%s\n' "${blob:-$2}"
}

# Named P19b companions, separate from the unchanged four security backports.
# Empty output preserves historical prepared/build receipts byte-for-byte.
pinned_ge_ffmpeg_playback_records() {
  if [[ -n "${PIN_FFMPEG_HTTP_FILESIZE_PATCH_SHA256:-}" ]]; then
    printf 'ffmpeg_http_filesize_patch_sha256\t%s\nffmpeg_http_filesize_http_blob\t%s\n' \
      "$PIN_FFMPEG_HTTP_FILESIZE_PATCH_SHA256" "$PIN_FFMPEG_HTTP_FILESIZE_HTTP_BLOB"
  fi
  if [[ -n "${PIN_FFMPEG_HTTP_CHUNKEND_PATCH_SHA256:-}" ]]; then
    printf 'ffmpeg_http_chunkend_patch_sha256\t%s\nffmpeg_http_chunkend_http_blob\t%s\n' \
      "$PIN_FFMPEG_HTTP_CHUNKEND_PATCH_SHA256" "$PIN_FFMPEG_HTTP_CHUNKEND_HTTP_BLOB"
  fi
  if [[ -n "${PIN_FFMPEG_HLS_EARLY_SEEK_PATCH_SHA256:-}" ]]; then
    printf 'ffmpeg_hls_early_seek_patch_sha256\t%s\nffmpeg_hls_early_seek_hls_blob\t%s\n' \
      "$PIN_FFMPEG_HLS_EARLY_SEEK_PATCH_SHA256" "$PIN_FFMPEG_HLS_EARLY_SEEK_HLS_BLOB"
  fi
  if [[ -n "${PIN_FFMPEG_HLS_INIT_CONFIG_PATCH_SHA256:-}" ]]; then
    printf 'ffmpeg_hls_init_config_patch_sha256\t%s\nffmpeg_hls_init_config_hls_blob\t%s\n' \
      "$PIN_FFMPEG_HLS_INIT_CONFIG_PATCH_SHA256" "$PIN_FFMPEG_HLS_INIT_CONFIG_HLS_BLOB"
  fi
  if [[ -n "${PIN_FFMPEG_WAKE_FD_PATCH_SHA256:-}" ]]; then
    printf 'ffmpeg_wake_fd_patch_sha256\t%s\nffmpeg_wake_fd_blobs\t%s\n' \
      "$PIN_FFMPEG_WAKE_FD_PATCH_SHA256" "$PIN_FFMPEG_WAKE_FD_BLOBS"
  fi
  if [[ -n "${PIN_FFMPEG_EXPORTS_PATCH_SHA256:-}" ]]; then
    printf 'ffmpeg_exports_patch_sha256\t%s\nffmpeg_exports_blobs\t%s\n' \
      "$PIN_FFMPEG_EXPORTS_PATCH_SHA256" "$PIN_FFMPEG_EXPORTS_BLOBS"
  fi
  if [[ -n "${PIN_FFMPEG_HLS_RTMP_PATCH_SHA256:-}" ]]; then
    printf 'ffmpeg_hls_rtmp_patch_sha256\t%s\nffmpeg_hls_rtmp_blobs\t%s\n' \
      "$PIN_FFMPEG_HLS_RTMP_PATCH_SHA256" "$PIN_FFMPEG_HLS_RTMP_BLOBS"
  fi
  local key name rest sha blobs
  while IFS=$'\t' read -r key name rest; do
    sha="PIN_FFMPEG_${key}_PATCH_SHA256" blobs="PIN_FFMPEG_${key}_BLOBS"
    printf 'ffmpeg_%s_patch_sha256\t%s\nffmpeg_%s_blobs\t%s\n' "$name" "${!sha}" "$name" "${!blobs}"
  done < <(pinned_ge_ffmpeg_late_companions)
}

pinned_ge_require_ffmpeg_playback_state() {
  local file="$1" key expected
  while IFS=$'\t' read -r key expected; do
    [[ -n "$key" ]] || continue
    [[ "$(pinned_ge_state_value "$file" "$key")" == "$expected" ]] \
      || pinned_ge_fail "FFmpeg playback companion provenance differs for $key" || return 1
  done < <(pinned_ge_ffmpeg_playback_records)
}

pinned_ge_http_seek_patch() {
  local patch="$PINNED_GE_ROOT/patches/proposed/ffmpeg-http-seek-respect-connection-close.patch"
  [[ -n "${PIN_FFMPEG_HTTP_SEEK_PATCH_SHA256:-}" \
      && "$(pinned_ge_sha256 "$patch")" == "$PIN_FFMPEG_HTTP_SEEK_PATCH_SHA256" ]] \
    || pinned_ge_fail "HTTP seek companion differs from the selected pin" || return 1
  printf '%s\n' "$patch"
}

pinned_ge_rtsps_transport_patch() {
  local patch="$PINNED_GE_ROOT/patches/proposed/ffmpeg-keep-rtsps-redirects-secure.patch"
  [[ -n "${PIN_FFMPEG_RTSPS_PATCH_SHA256:-}" \
      && "$(pinned_ge_sha256 "$patch")" == "$PIN_FFMPEG_RTSPS_PATCH_SHA256" ]] \
    || pinned_ge_fail "secure RTSP companion differs from the selected pin" || return 1
  printf '%s\n' "$patch"
}

pinned_ge_ffmpeg_final_makefile_blob() {
  if pinned_ge_ffmpeg_crypto_module_absent; then
    # SE4-P20 on GE-Proton11-19: no crypto build module; the chain starts from GE's own Makefile.in.
    printf '%s\n' "${PIN_FFMPEG_AAC_PARSER_MAKEFILE_BLOB:-${PIN_FFMPEG_MPEGVIDEO_MAKEFILE_BLOB:-${PIN_FFMPEG_DAV1D_MAKEFILE_BLOB:-$PIN_MAKEFILE_IN_BLOB}}}"
    return 0
  fi
  printf '%s\n' "${PIN_FFMPEG_AAC_PARSER_MAKEFILE_BLOB:-${PIN_FFMPEG_MPEGVIDEO_MAKEFILE_BLOB:-${PIN_FFMPEG_DAV1D_MAKEFILE_BLOB:-$PIN_FFMPEG_CRYPTO_BUILD_MAKEFILE_BLOB}}}"
}

# The final root Makefile.in postimage of the whole module chain. Since
# SE4-P16 commit C (the dual-DXVK repeal) no module follows the FFmpeg ones,
# so the FFmpeg chain's blob is the final one.
pinned_ge_final_makefile_blob() {
  pinned_ge_ffmpeg_final_makefile_blob
}

pinned_ge_mpegvideo_build_patch() {
  local patch="$PINNED_GE_ROOT/patches/proposed/ffmpeg-enable-mpeg-video-parser.patch"
  [[ -n "${PIN_FFMPEG_MPEGVIDEO_PATCH_SHA256:-}" \
      && "$(pinned_ge_sha256 "$patch")" == "$PIN_FFMPEG_MPEGVIDEO_PATCH_SHA256" ]] \
    || pinned_ge_fail "MPEGVIDEO build patch differs from the selected pin" || return 1
  printf '%s\n' "$patch"
}

pinned_ge_aac_parser_build_patch() {
  local patch="$PINNED_GE_ROOT/patches/proposed/ffmpeg-enable-aac-parser.patch"
  [[ -n "${PIN_FFMPEG_AAC_PARSER_PATCH_SHA256:-}" \
      && "$(pinned_ge_sha256 "$patch")" == "$PIN_FFMPEG_AAC_PARSER_PATCH_SHA256" ]] \
    || pinned_ge_fail "AAC parser build patch differs from the selected pin" || return 1
  printf '%s\n' "$patch"
}

pinned_ge_dav1d_build_patch() {
  local patch="$PINNED_GE_ROOT/patches/proposed/ffmpeg-enable-libdav1d-av1-decoding.patch"
  [[ -n "${PIN_FFMPEG_DAV1D_PATCH_SHA256:-}" \
      && "$(pinned_ge_sha256 "$patch")" == "$PIN_FFMPEG_DAV1D_PATCH_SHA256" ]] \
    || pinned_ge_fail "dav1d build patch differs from the selected pin" || return 1
  printf '%s\n' "$patch"
}

pinned_ge_require_safe_absolute_path() {
  local label="$1"
  local path="$2"

  [[ "$path" =~ ^/[A-Za-z0-9._/+@=-]+$ ]] \
    || pinned_ge_fail \
      "$label contains characters which are unsafe in GNU Make, shell, or container paths: $path" \
    || return 1
}

pinned_ge_resolve_retained_resume_cache() {
  local path="$PIN_RETAINED_RESUME_CACHE"

  [[ "$path" == /* ]] || path="$PINNED_GE_ROOT/$path"
  realpath -e -- "$path"
}

pinned_ge_require_absent_path() {
  local label="$1"
  local path="$2"

  [[ ! -e "$path" && ! -L "$path" ]] \
    || pinned_ge_fail "$label already exists or is a symlink: $path" \
    || return 1
}

pinned_ge_require_regular_or_absent() {
  local label="$1"
  local path="$2"

  [[ ! -L "$path" && ( ! -e "$path" || -f "$path" ) ]] \
    || pinned_ge_fail "$label is not a regular file or absent: $path" \
    || return 1
}

pinned_ge_require_directory_or_absent() {
  local label="$1"
  local path="$2"

  [[ ! -L "$path" && ( ! -e "$path" || -d "$path" ) ]] \
    || pinned_ge_fail "$label is not a real directory or absent: $path" \
    || return 1
}

pinned_ge_require_local_steamrt_image() {
  local engine="$1"
  local image_id

  engine="$(realpath -e -- "$engine")" \
    || pinned_ge_fail "Podman executable could not be resolved: $engine" \
    || return 1
  pinned_ge_require_safe_absolute_path "Podman executable" "$engine" || return 1
  [[ -x "$engine" && ! -L "$engine" ]] \
    || pinned_ge_fail "Podman executable is absent, unsafe, or not executable: $engine" \
    || return 1
  image_id="$("$engine" image inspect --format '{{.Id}}' \
    "$PIN_STEAMRT_IMAGE" 2>/dev/null)" \
    || pinned_ge_fail \
      "the pinned SteamRT image is not available locally; no pull was attempted" \
    || return 1
  image_id="${image_id#sha256:}"
  [[ "$image_id" =~ ^[0-9a-f]{64}$ ]] \
    || pinned_ge_fail "local SteamRT image returned a malformed image ID" \
    || return 1
  [[ "$image_id" == "$PIN_STEAMRT_IMAGE_ID" ]] \
    || pinned_ge_fail \
      "local SteamRT image ID is $image_id, expected $PIN_STEAMRT_IMAGE_ID" \
    || return 1
  printf '%s\n' "$image_id"
}

pinned_ge_git() {
  GIT_NO_LAZY_FETCH=1 git \
    -c maintenance.auto=false \
    -c maintenance.autoDetach=false \
    -c gc.auto=0 \
    -c gc.autoDetach=false \
    "$@"
}

pinned_ge_repo_has_complete_commit() {
  local repo="$1"
  local expected="$2"
  local require_full_history="${3:-1}"

  [[ "$expected" =~ ^[0-9a-f]{40}$ ]] \
    || pinned_ge_fail "reference object ID is malformed: $expected" || return 1
  [[ "$require_full_history" == 0 || "$require_full_history" == 1 ]] \
    || pinned_ge_fail "reference history policy must be 0 or 1" || return 1
  [[ -d "$repo" && ! -L "$repo" && -e "$repo/.git" ]] || return 1
  if [[ "$require_full_history" == 1 \
      && "$(pinned_ge_git -C "$repo" rev-parse --is-shallow-repository \
        2>/dev/null)" != false ]]; then
    return 1
  fi
  GIT_NO_LAZY_FETCH=1 pinned_ge_git -C "$repo" \
    cat-file -e "$expected^{commit}" 2>/dev/null \
    || return 1
  GIT_NO_LAZY_FETCH=1 pinned_ge_git -C "$repo" \
    rev-list --objects --missing=error "$expected" >/dev/null 2>&1
}

pinned_ge_find_complete_reference_repo() {
  local expected="$1"
  local relative="$2"
  shift 2
  local reference_root candidate resolved

  case "$relative" in
    ""|/*|..|../*|*/../*|*/..)
      pinned_ge_fail "unsafe reference repository path: $relative"
      return 1
      ;;
  esac
  for reference_root in "$@"; do
    candidate="$reference_root/$relative"
    pinned_ge_repo_has_complete_commit "$candidate" "$expected" 1 \
      || continue
    resolved="$(realpath -e -- "$candidate")" || continue
    case "$resolved/" in
      "$reference_root"/*)
        printf '%s\n' "$resolved"
        return 0
        ;;
    esac
  done
  return 1
}

pinned_ge_require_existing_submodule() {
  local repo="$1"
  local expected="$2"
  local resolved_url="$3"
  local actual

  [[ -d "$repo" && ! -L "$repo" && -e "$repo/.git" ]] \
    || pinned_ge_fail "pre-existing submodule is not a real Git directory" \
    || return 1
  actual="$(pinned_ge_git -C "$repo" rev-parse HEAD)" \
    || pinned_ge_fail "could not resolve pre-existing submodule HEAD" \
    || return 1
  [[ "$actual" == "$expected" ]] \
    || pinned_ge_fail \
      "pre-existing submodule is at $actual, expected $expected" || return 1
  pinned_ge_repo_has_complete_commit "$repo" "$expected" 0 \
    || pinned_ge_fail "pre-existing submodule lacks its pinned object graph" \
    || return 1
  [[ "$(pinned_ge_git -C "$repo" remote get-url origin)" == "$resolved_url" ]] \
    || pinned_ge_fail "pre-existing submodule does not use its declared origin" \
    || return 1
}

pinned_ge_sha256() {
  sha256sum "$1" | awk '{print $1}'
}

pinned_ge_require_exact_ffmpeg_define() {
  local file="$1"
  local symbol="$2"
  local expected="$3"

  [[ -f "$file" && ! -L "$file" ]] \
    || pinned_ge_fail "generated FFmpeg config is absent or unsafe: $file" \
    || return 1
  [[ "$symbol" =~ ^CONFIG_[A-Z0-9_]+$ && "$expected" =~ ^[01]$ ]] \
    || pinned_ge_fail "invalid FFmpeg config assertion: $symbol=$expected" \
    || return 1
  awk -v symbol="$symbol" -v expected="$expected" '
    $1 == "#define" && $2 == symbol {
      definitions++
      if (NF == 3 && $3 == expected) matches++
    }
    END { exit !(definitions == 1 && matches == 1) }
  ' "$file" \
    || pinned_ge_fail \
      "$symbol must have exactly one '#define $symbol $expected' in $file" \
    || return 1
}

pinned_ge_require_ffmpeg_config_surface() {
  local schema="$1"
  local config="$2"
  local components="$3"
  local symbol enabled_protocols expected_protocols crypto_value
  local -a required_components=(
    CONFIG_RTSP_DEMUXER CONFIG_HLS_DEMUXER
    CONFIG_HTTP_PROTOCOL CONFIG_HTTPS_PROTOCOL CONFIG_RTP_PROTOCOL
    CONFIG_TCP_PROTOCOL CONFIG_TLS_PROTOCOL CONFIG_UDP_PROTOCOL
  )
  local -a disabled_tls_backends=(
    CONFIG_LIBTLS CONFIG_MBEDTLS CONFIG_OPENSSL CONFIG_SCHANNEL
    CONFIG_SECURETRANSPORT
  )
  local -a disabled_protocols=(
    CONFIG_FILE_PROTOCOL CONFIG_DATA_PROTOCOL CONFIG_HTTPPROXY_PROTOCOL
    CONFIG_CONCAT_PROTOCOL CONFIG_SUBFILE_PROTOCOL
  )

  [[ "$schema" == 4 || "$schema" == 5 ]] \
    || pinned_ge_fail "unsupported FFmpeg config-surface schema: $schema" \
    || return 1
  for symbol in "${required_components[@]}"; do
    pinned_ge_require_exact_ffmpeg_define "$components" "$symbol" 1 \
      || return 1
  done
  pinned_ge_require_exact_ffmpeg_define "$config" CONFIG_GNUTLS 1 \
    || return 1
  if [[ -n "${PIN_FFMPEG_DAV1D_PATCH_SHA256:-}" ]]; then
    pinned_ge_require_exact_ffmpeg_define "$config" CONFIG_LIBDAV1D 1 || return 1
    pinned_ge_require_exact_ffmpeg_define "$components" CONFIG_LIBDAV1D_DECODER 1 || return 1
  fi
  if [[ -n "${PIN_FFMPEG_MPEGVIDEO_PATCH_SHA256:-}" ]]; then
    pinned_ge_require_exact_ffmpeg_define "$components" CONFIG_MPEGVIDEO_PARSER 1 || return 1
  fi
  if [[ -n "${PIN_FFMPEG_AAC_PARSER_PATCH_SHA256:-}" ]]; then
    pinned_ge_require_exact_ffmpeg_define "$components" CONFIG_AAC_PARSER 1 || return 1
  fi
  pinned_ge_require_exact_ffmpeg_define "$config" CONFIG_LIBZMQ 0 \
    || return 1
  pinned_ge_require_exact_ffmpeg_define "$components" CONFIG_ZMQ_FILTER 0 \
    || return 1
  for symbol in CONFIG_FFMPEG CONFIG_FFPLAY CONFIG_FFPROBE; do
    pinned_ge_require_exact_ffmpeg_define "$config" "$symbol" 0 \
      || return 1
  done
  for symbol in "${disabled_tls_backends[@]}"; do
    pinned_ge_require_exact_ffmpeg_define "$config" "$symbol" 0 \
      || return 1
  done
  for symbol in "${disabled_protocols[@]}"; do
    pinned_ge_require_exact_ffmpeg_define "$components" "$symbol" 0 \
      || return 1
  done
  crypto_value=0
  [[ "$schema" == 4 ]] || crypto_value=1
  pinned_ge_require_exact_ffmpeg_define \
    "$components" CONFIG_CRYPTO_PROTOCOL "$crypto_value" || return 1
  # SE4-P20 on GE-Proton11-19: the protocols GE's Makefile.in enables beyond the project's set (rtmp, rtmps).
  if [[ -n "${PIN_FFMPEG_GE_EXTRA_PROTOCOLS:-}" ]]; then
    for symbol in $(tr , '\n' <<<"$PIN_FFMPEG_GE_EXTRA_PROTOCOLS" | tr '[:lower:]' '[:upper:]'); do
      pinned_ge_require_exact_ffmpeg_define "$components" "CONFIG_${symbol}_PROTOCOL" 1 || return 1
    done
  fi

  enabled_protocols="$(
    LC_ALL=C awk '
      $1 == "#define" && $2 ~ /^CONFIG_[A-Z0-9_]+_PROTOCOL$/ \
          && NF == 3 && $3 == 1 { print $2 }
    ' "$components" | LC_ALL=C sort
  )"
  expected_protocols="$({
    printf '%s\n' \
      CONFIG_HTTP_PROTOCOL CONFIG_HTTPS_PROTOCOL CONFIG_RTP_PROTOCOL \
      CONFIG_TCP_PROTOCOL CONFIG_TLS_PROTOCOL CONFIG_UDP_PROTOCOL
    if [[ "$schema" == 5 ]]; then
      printf '%s\n' CONFIG_CRYPTO_PROTOCOL
    fi
    if [[ -n "${PIN_FFMPEG_GE_EXTRA_PROTOCOLS:-}" ]]; then
      tr , '\n' <<<"$PIN_FFMPEG_GE_EXTRA_PROTOCOLS" | tr '[:lower:]' '[:upper:]' | sed 's/.*/CONFIG_&_PROTOCOL/'
    fi
  } | LC_ALL=C sort)"
  [[ "$enabled_protocols" == "$expected_protocols" ]] || {
    printf 'Enabled FFmpeg protocols:\n%s\n' "$enabled_protocols" >&2
    printf 'Expected exact protocol set:\n%s\n' "$expected_protocols" >&2
    pinned_ge_fail "generated FFmpeg config enables an unexpected protocol set"
    return 1
  }
}

pinned_ge_job_cap() {
  # An operator may explicitly authorize more CPUs after a pin was frozen.
  # Keep the pin unchanged and never infer permission from idle CPU capacity.
  local cap="${PINNED_GE_AUTHORIZED_JOB_CAP-$PIN_DEFAULT_JOBS}"
  [[ "$cap" =~ ^[1-9][0-9]*$ && "$cap" -ge "$PIN_DEFAULT_JOBS" ]] \
    || pinned_ge_fail "authorized job cap must be an integer at least $PIN_DEFAULT_JOBS" \
    || return 1
  printf '%s\n' "$cap"
}

pinned_ge_validate_job_schedule() {
  local global_jobs="$1"
  local make_jobs="$2"
  local ninja_jobs="$3"
  local product cap

  cap="$(pinned_ge_job_cap)" || return 1

  [[ "$global_jobs" =~ ^[1-9][0-9]*$ \
      && "$make_jobs" =~ ^[1-9][0-9]*$ \
      && "$ninja_jobs" =~ ^[1-9][0-9]*$ ]] \
    || pinned_ge_fail "global, Make, and Ninja job counts must be positive integers" \
    || return 1
  [[ "$global_jobs" -le "$cap" ]] \
    || pinned_ge_fail "global jobs exceed the accepted cap $cap" \
    || return 1
  [[ "$make_jobs" -le "$global_jobs" && "$ninja_jobs" -le "$global_jobs" ]] \
    || pinned_ge_fail "Make and Ninja jobs must not exceed the global budget $global_jobs" \
    || return 1
  (( make_jobs <= global_jobs / ninja_jobs )) \
    || pinned_ge_fail \
      "nested scheduler product ${make_jobs}x${ninja_jobs} exceeds global budget $global_jobs" \
    || return 1
  product=$((make_jobs * ninja_jobs))
  printf '%s\n' "$product"
}

pinned_ge_resolve_job_schedule() {
  local global_jobs="$1"
  local make_jobs="${2:-}"
  local ninja_jobs="${3:-}"
  local max_jobs product cap

  cap="$(pinned_ge_job_cap)" || return 1

  [[ "$global_jobs" =~ ^[1-9][0-9]*$ ]] \
    || pinned_ge_fail "global jobs must be a positive integer" || return 1
  [[ "$global_jobs" -le "$cap" ]] \
    || pinned_ge_fail "global jobs exceed the accepted cap $cap" \
    || return 1
  if [[ -n "$make_jobs" && ! "$make_jobs" =~ ^[1-9][0-9]*$ ]]; then
    pinned_ge_fail "Make jobs must be a positive integer"
    return 1
  fi
  if [[ -n "$ninja_jobs" && ! "$ninja_jobs" =~ ^[1-9][0-9]*$ ]]; then
    pinned_ge_fail "Ninja jobs must be a positive integer"
    return 1
  fi

  if [[ -z "$make_jobs" ]]; then
    if [[ -n "$ninja_jobs" ]]; then
      [[ "$ninja_jobs" -le "$global_jobs" ]] \
        || pinned_ge_fail "Ninja jobs exceed the global budget $global_jobs" \
        || return 1
      max_jobs=$((global_jobs / ninja_jobs))
      make_jobs="$PIN_DEFAULT_MAKE_JOBS"
      (( make_jobs <= max_jobs )) || make_jobs="$max_jobs"
    else
      make_jobs="$PIN_DEFAULT_MAKE_JOBS"
      (( make_jobs <= global_jobs )) || make_jobs="$global_jobs"
    fi
  fi
  [[ "$make_jobs" -le "$global_jobs" ]] \
    || pinned_ge_fail "Make jobs exceed the global budget $global_jobs" \
    || return 1

  if [[ -z "$ninja_jobs" ]]; then
    max_jobs=$((global_jobs / make_jobs))
    ninja_jobs="$PIN_DEFAULT_NINJA_JOBS"
    (( ninja_jobs <= max_jobs )) || ninja_jobs="$max_jobs"
  fi

  product="$(pinned_ge_validate_job_schedule \
    "$global_jobs" "$make_jobs" "$ninja_jobs")" || return 1
  printf '%s\t%s\t%s\t%s\n' \
    "$global_jobs" "$make_jobs" "$ninja_jobs" "$product"
}

pinned_ge_require_prepared_media_provenance() (
  set -euo pipefail

  local source="$1"
  local state_dir="$2"
  local series="${3:-$PINNED_GE_ROOT/patches/series}"
  local state_file patch_audit cleanup_audit baseline status_file manifest
  local manifest_sha cleanup_sha baseline_sha recorded_status current_status
  local normalization_digest upstream_patch_rel upstream_patch_sha upstream_patch
  local manifest_deletions audit_deletions survivors external_references reference_status
  local current_diff touched_path
  local -a touched_paths
  local -A touched_path_map=()

  [[ -f "$series" && ! -L "$series" ]] \
    || pinned_ge_fail "selected Wine patch series is absent or unsafe: $series" \
    || return 1
  source="$(realpath -e -- "$source")"
  state_dir="$(realpath -e -- "$state_dir")"
  state_file="$state_dir/prepared-source.tsv"
  patch_audit="$state_dir/rtsp-patch-audit.tsv"
  cleanup_audit="$state_dir/ge-media-cleanup-audit.tsv"
  baseline="$state_dir/ge-pre-rtsp-diff-check.txt"
  status_file="$state_dir/ge-pre-rtsp-diff-check.status"

  for path in "$state_file" "$patch_audit" "$cleanup_audit" "$baseline" "$status_file"; do
    [[ -f "$path" && ! -L "$path" ]] \
      || pinned_ge_fail "prepared media provenance file is absent or unsafe: $path" \
      || return 1
  done
  [[ -e "$source/wine/.git" ]] \
    || pinned_ge_fail "prepared Wine worktree is absent: $source/wine" || return 1

  manifest="$(realpath -e -- "$PINNED_GE_ROOT/$PIN_GE_MEDIA_CLEANUP_MANIFEST")"
  [[ "$manifest" == "$PINNED_GE_ROOT/config/"* \
      && -f "$manifest" && ! -L "$manifest" ]] \
    || pinned_ge_fail "GE media-cleanup manifest is not a regular project config file" \
    || return 1
  manifest_sha="$(pinned_ge_sha256 "$manifest")"
  [[ "$manifest_sha" == "$PIN_GE_MEDIA_CLEANUP_MANIFEST_SHA256" ]] \
    || pinned_ge_fail "GE media-cleanup manifest differs from its pinned digest" \
    || return 1

  case "$(pinned_ge_state_value "$manifest" media_cleanup_version)" in
    1|2) ;;
    *) pinned_ge_fail "unsupported GE media-cleanup manifest version" || return 1 ;;
  esac
  [[ "$(pinned_ge_state_value "$manifest" source_commit)" == "$PIN_SOURCE_COMMIT" ]] \
    || pinned_ge_fail "GE media-cleanup manifest is pinned to another source" \
    || return 1
  upstream_patch_rel="$(pinned_ge_state_value "$manifest" upstream_patch)"
  upstream_patch_sha="$(pinned_ge_state_value "$manifest" upstream_patch_sha256)"
  case "$upstream_patch_rel" in
    patches/ge-video-rework/*) ;;
    *) pinned_ge_fail "GE media-cleanup evidence is not a video-rework patch" \
      || return 1 ;;
  esac
  upstream_patch="$(realpath -e -- "$source/$upstream_patch_rel")"
  [[ "$upstream_patch" == "$source/patches/ge-video-rework/"* \
      && -f "$upstream_patch" && ! -L "$upstream_patch" \
      && "$(pinned_ge_sha256 "$upstream_patch")" == "$upstream_patch_sha" ]] \
    || pinned_ge_fail "GE media-cleanup upstream evidence changed" || return 1

  awk -F '\t' '
    BEGIN {
      unique["media_cleanup_audit_version"] = 1
      unique["source_commit"] = 1
      unique["normalization_digest"] = 1
      unique["manifest_sha256"] = 1
      unique["upstream_patch"] = 1
      unique["upstream_patch_sha256"] = 1
      unique["external_reference_check"] = 1
      unique["generated_configure_reference_check"] = 1
      unique["remaining_non_evidence_winegstreamer_files"] = 1
      unique["media_cleanup"] = 1
    }
    $1 == "deleted" {
      if (NF != 4) bad = 1
      deleted++
      next
    }
    {
      if (!($1 in unique) || NF != 2 || seen[$1]++) bad = 1
    }
    END {
      if (deleted != 3) bad = 1
      for (key in unique) if (seen[key] != 1) bad = 1
      exit bad
    }
  ' "$cleanup_audit" \
    || pinned_ge_fail "GE media-cleanup audit has an unexpected schema" || return 1

  [[ "$(pinned_ge_state_value "$cleanup_audit" media_cleanup_audit_version)" == 1 \
      && "$(pinned_ge_state_value "$cleanup_audit" source_commit)" == "$PIN_SOURCE_COMMIT" \
      && "$(pinned_ge_state_value "$cleanup_audit" normalization_digest)" == "$manifest_sha" \
      && "$(pinned_ge_state_value "$cleanup_audit" manifest_sha256)" == "$manifest_sha" \
      && "$(pinned_ge_state_value "$cleanup_audit" upstream_patch)" == "$upstream_patch_rel" \
      && "$(pinned_ge_state_value "$cleanup_audit" upstream_patch_sha256)" == "$upstream_patch_sha" \
      && "$(pinned_ge_state_value "$cleanup_audit" external_reference_check)" == passed \
      && "$(pinned_ge_state_value "$cleanup_audit" generated_configure_reference_check)" \
        == deferred-until-autoreconf \
      && "$(pinned_ge_state_value "$cleanup_audit" remaining_non_evidence_winegstreamer_files)" == 0 \
      && "$(pinned_ge_state_value "$cleanup_audit" media_cleanup)" == passed ]] \
    || pinned_ge_fail "GE media-cleanup audit facts do not match the pinned cleanup" \
    || return 1

  manifest_deletions="$(awk -F '\t' '$1 == "delete" {print $2 "\t" $3 "\t" $4}' "$manifest")"
  audit_deletions="$(awk -F '\t' '$1 == "deleted" {print $2 "\t" $3 "\t" $4}' "$cleanup_audit")"
  [[ "$manifest_deletions" == "$audit_deletions" ]] \
    || pinned_ge_fail "GE media-cleanup audit deletion tuples differ from the manifest" \
    || return 1

  cleanup_sha="$(pinned_ge_sha256 "$cleanup_audit")"
  normalization_digest="$(pinned_ge_state_value \
    "$state_file" ge_media_cleanup_normalization_digest)"
  [[ "$normalization_digest" == "$manifest_sha" \
      && "$(pinned_ge_state_value "$state_file" ge_media_cleanup_audit_sha256)" \
        == "$cleanup_sha" \
      && "$(pinned_ge_state_value "$state_file" final_winegstreamer_external_references)" == 0 \
      && "$(pinned_ge_state_value "$state_file" final_diff_check_baseline_match)" \
        == "$(pinned_ge_final_diff_check_match_value)" ]] \
    || pinned_ge_fail "prepared-state media-cleanup provenance is inconsistent" || return 1
  pinned_ge_require_ge_skip_state "$state_file" \
    "$state_dir/protonprep-valve-staging.generated.sh" \
    "$state_dir/patch-driver.log" "$source" || return 1

  baseline_sha="$(pinned_ge_sha256 "$baseline")"
  recorded_status="$(pinned_ge_state_value "$state_file" ge_pre_rtsp_diff_check_status)"
  [[ "$recorded_status" == 0 || "$recorded_status" == 2 ]] \
    || pinned_ge_fail "invalid recorded GE diff-check status: $recorded_status" || return 1
  [[ "$(cat "$status_file")" == "$recorded_status" \
      && "$(pinned_ge_state_value "$state_file" ge_pre_rtsp_diff_check_sha256)" \
        == "$baseline_sha" ]] \
    || pinned_ge_fail "GE diff-check baseline files differ from prepared state" || return 1
  [[ "$(pinned_ge_state_value "$patch_audit" ge_baseline_diff_check_status)" \
        == "$recorded_status" \
      && "$(pinned_ge_state_value "$patch_audit" ge_baseline_diff_check_sha256)" \
        == "$baseline_sha" \
      && "$(pinned_ge_state_value "$patch_audit" ge_media_cleanup_normalization_digest)" \
        == "$manifest_sha" \
      && "$(pinned_ge_state_value "$patch_audit" touched_path_diff_check)" == passed \
      && "$(pinned_ge_state_value "$patch_audit" complete_diff_check_baseline_match)" == passed ]] \
    || pinned_ge_fail "RTSP patch audit is not bound to the GE baseline and cleanup" \
    || return 1
  [[ "$(pinned_ge_state_value "$state_file" patch_audit_sha256)" \
        == "$(pinned_ge_sha256 "$patch_audit")" \
      && "$(pinned_ge_state_value "$patch_audit" patch_audit_version)" == 1 \
      && "$(pinned_ge_state_value "$patch_audit" series_sha256)" \
        == "$(pinned_ge_sha256 "$series")" ]] \
    || pinned_ge_fail "RTSP patch audit identity differs from prepared state or series" \
    || return 1

  touched_paths=()
  while IFS=$'\t' read -r kind touched_path extra; do
    [[ "$kind" == touched_path ]] || continue
    [[ -n "$touched_path" && -z "$extra" ]] \
      || pinned_ge_fail "malformed RTSP touched-path audit record" || return 1
    case "$touched_path" in
      /*|../*|*/../*|*/..|..)
        pinned_ge_fail "unsafe RTSP touched path in audit: $touched_path" || return 1 ;;
    esac
    [[ -z "${touched_path_map[$touched_path]+present}" ]] \
      || pinned_ge_fail "duplicate RTSP touched path in audit: $touched_path" \
      || return 1
    touched_path_map["$touched_path"]=1
    touched_paths+=("$touched_path")
  done <"$patch_audit"
  [[ "${#touched_paths[@]}" -gt 0 ]] \
    || pinned_ge_fail "RTSP patch audit has no touched paths" || return 1
  pinned_ge_git -C "$source/wine" diff --check -- "${touched_paths[@]}" \
    || pinned_ge_fail "an RTSP-touched Wine path fails diff --check" || return 1

  current_diff="$(mktemp "${TMPDIR:-/tmp}/rtsp-ge-build-diff-check.XXXXXX")"
  trap 'rm -f -- "$current_diff"' EXIT
  set +e
  pinned_ge_git -C "$source/wine" diff --check >"$current_diff" 2>&1
  current_status=$?
  set -e
  if [[ -z "${PIN_GE_FINAL_WINE_DIFF_CHECK_SHA256:-}" ]]; then
  [[ "$current_status" == "$recorded_status" ]] \
    || pinned_ge_fail "current Wine diff-check status differs from the recorded GE baseline" \
    || return 1
  cmp -s -- "$baseline" "$current_diff" \
    || pinned_ge_fail "current Wine diff-check output differs from the recorded GE baseline" \
    || return 1
  else
    # SE4-P13: compare with the final output prepare recorded (its sha256 is the pin's), never with a recomputation
    final_record="$state_dir/ge-final-wine-diff-check.txt"
    [[ -f "$final_record" && ! -L "$final_record" \
        && "$(pinned_ge_sha256 "$final_record")" == "$PIN_GE_FINAL_WINE_DIFF_CHECK_SHA256" \
        && "$(pinned_ge_state_value "$state_file" ge_final_wine_diff_check_sha256)" == "$PIN_GE_FINAL_WINE_DIFF_CHECK_SHA256" \
        && -n "$(pinned_ge_state_value "$state_file" ge_final_wine_diff_check_post_hook)" ]] \
      || pinned_ge_fail "the recorded final Wine diff-check is absent or differs from the pin" || return 1
    [[ "$current_status" == 2 ]] \
      || pinned_ge_fail "current Wine diff-check status differs from the recorded final" || return 1
    cmp -s -- "$final_record" "$current_diff" \
      || pinned_ge_fail "current Wine diff-check output differs from the recorded final" || return 1
  fi

  survivors="$({
    find "$source/wine/dlls/winegstreamer" -type f \
      ! -name '*.orig' ! -name '*.rej' -print 2>/dev/null || true
  } | LC_ALL=C sort)"
  [[ -z "$survivors" ]] || {
    printf '%s\n' "$survivors" >&2
    pinned_ge_fail "non-evidence WineGStreamer source survived prepared cleanup"
    return 1
  }

  set +e
  external_references="$(
    pinned_ge_git -C "$source/wine" grep -n -I -e winegstreamer -- . \
      ':!dlls/winegstreamer/**' 2>&1
  )"
  reference_status=$?
  set -e
  case "$reference_status" in
    1) ;;
    0)
      printf '%s\n' "$external_references" >&2
      pinned_ge_fail "final prepared Wine source has external WineGStreamer references"
      return 1
      ;;
    *)
      printf '%s\n' "$external_references" >&2
      pinned_ge_fail "could not verify final WineGStreamer references"
      return 1
      ;;
  esac
)

pinned_ge_default_source() {
  printf '%s/worktrees/%s-rtsp\n' "$PINNED_GE_ROOT" "$PIN_ID"
}

pinned_ge_default_build_dir() {
  # Keep new objects on the project drive, never the host's /tmp. Piper/eSpeak
  # can require a shorter explicit --build-dir or PINNED_GE_BUILD_ROOT; verified
  # artifacts retain the full compatibility-tool identity inside that path.
  printf '%s/rtsp-ge11-%s\n' "${PINNED_GE_BUILD_ROOT:-$PINNED_GE_ROOT/work/builds}" \
    "${PIN_SOURCE_COMMIT:0:8}"
}

pinned_ge_default_state_dir() {
  printf '%s/work/%s\n' "$PINNED_GE_ROOT" "$PIN_ID"
}

pinned_ge_registered_submodules() {
  local source="$1" path _key
  pinned_ge_git -C "$source" config -f .gitmodules \
    --get-regexp '^submodule\..*\.path$' \
    | while read -r _key path; do
        case "$path" in
          nvidia-libs/*) [[ "${PIN_WITHOUT_NVIDIA_LIBS:-1}" != 1 ]] || continue ;;
          vklayers/*) [[ "${PIN_WITHOUT_VKLAYERS:-1}" != 1 ]] || continue ;;
        esac
        # GE11-6 retains this obsolete .gitmodules entry, but the tree and
        # active build rules use the ordinary top-level dxvk-nvapi instead.
        if [[ "$path" == nvidia-libs/dxvk-nvapi \
            && -z "$(pinned_ge_git -C "$source" ls-tree HEAD -- "$path")" ]]; then
          continue
        fi
        printf '%s\n' "$path"
      done
}

pinned_ge_require_original_build_rules() {
  local source="$1"
  local actual_blob actual_sha

  actual_blob="$(pinned_ge_git -C "$source" rev-parse 'HEAD:make/rules-meson.mk')"
  [[ "$actual_blob" == "$PIN_RULES_MESON_BLOB" ]] \
    || pinned_ge_fail "rules-meson blob is $actual_blob, expected $PIN_RULES_MESON_BLOB" \
    || return 1
  actual_sha="$(pinned_ge_sha256 "$source/make/rules-meson.mk")"
  [[ "$actual_sha" == "$PIN_RULES_MESON_SHA256" ]] \
    || pinned_ge_fail "rules-meson content differs from the accepted snapshot" \
    || return 1
}

pinned_ge_nvidia_build_rules() (
  # Reduced historical pins never build this rule. Full-GE pins derive the
  # one-line normalization from their immutable superproject, not a moving
  # working copy; the ordinary prepared root-state digest records the result.
  [[ "${PIN_WITHOUT_NVIDIA_LIBS:-1}" == 0 ]] || return 0
  local source="$1" operation="$2" rules="$1/make/rules-nvidia-libs.mk"
  [[ "$operation" == normalize || "$operation" == check ]] \
    || pinned_ge_fail "invalid NVIDIA build-rule operation: $operation" || return 1
  [[ -f "$rules" && ! -L "$rules" ]] \
    || pinned_ge_fail "NVIDIA build rule is absent or unsafe" || return 1
  set -o pipefail
  pinned_ge_git -C "$source" show "$PIN_SOURCE_COMMIT:make/rules-nvidia-libs.mk" \
    | python3 -c '
from pathlib import Path
import sys

path, operation = Path(sys.argv[1]), sys.argv[2]
original = sys.stdin.buffer.read()
old = b"\tninja -C \"$$($(2)_$(3)_OBJ)\" install\n"
new = b"\tninja -j\"$$(NINJA_JOBS)\" -C \"$$($(2)_$(3)_OBJ)\" install\n"
if original.count(old) != 1:
    raise SystemExit("expected exactly one unbounded NVIDIA Ninja invocation in the pinned source")
expected = original.replace(old, new, 1)
if operation == "normalize":
    if path.read_bytes() != original:
        raise SystemExit("NVIDIA build rule differs from the pinned original; refusing normalization")
    path.write_bytes(expected)
elif path.read_bytes() != expected:
    raise SystemExit("bounded NVIDIA Ninja rule differs from the pinned whole-file result")
' "$rules" "$operation"
)

pinned_ge_require_source_identity() {
  local source="$1"
  local actual count record path
  local -a registered gitlinks unmapped
  declare -A registered_map=()

  [[ -e "$source/.git" ]] || pinned_ge_fail "missing GE source repository: $source" || return 1
  actual="$(pinned_ge_git -C "$source" rev-parse --verify "$PIN_SOURCE_REF^{commit}")" \
    || pinned_ge_fail "pinned source ref does not resolve locally: $PIN_SOURCE_REF" \
    || return 1
  [[ "$actual" == "$PIN_SOURCE_COMMIT" ]] \
    || pinned_ge_fail \
      "pinned source ref resolves to $actual, expected $PIN_SOURCE_COMMIT" \
    || return 1
  actual="$(pinned_ge_git -C "$source" rev-parse HEAD)"
  [[ "$actual" == "$PIN_SOURCE_COMMIT" ]] \
    || pinned_ge_fail "GE source HEAD is $actual, expected $PIN_SOURCE_COMMIT" || return 1
  actual="$(pinned_ge_git -C "$source" rev-parse 'HEAD^{tree}')"
  [[ "$actual" == "$PIN_SOURCE_TREE" ]] \
    || pinned_ge_fail "GE source tree is $actual, expected $PIN_SOURCE_TREE" || return 1

  [[ "$(pinned_ge_sha256 "$source/.gitmodules")" == "$PIN_GITMODULES_SHA256" ]] \
    || pinned_ge_fail ".gitmodules content differs from the accepted snapshot" || return 1
  [[ "$(pinned_ge_sha256 "$source/patches/protonprep-valve-staging.sh")" == "$PIN_PATCH_DRIVER_SHA256" ]] \
    || pinned_ge_fail "GE patch driver differs from the accepted snapshot" || return 1
  if [[ "$(pinned_ge_sha256 "$source/Makefile.in")" != "$PIN_MAKEFILE_IN_SHA256" ]]; then
    [[ "$PIN_SCHEMA_VERSION" == 5 \
        && "$(pinned_ge_git -C "$source" \
          hash-object --no-filters -- Makefile.in)" \
          == "$(pinned_ge_final_makefile_blob)" ]] \
      || pinned_ge_fail \
        "GE Makefile.in is neither the accepted snapshot nor the selected schema-5 build result" \
      || return 1
  fi
  [[ "$(pinned_ge_sha256 "$source/configure.sh")" == "$PIN_CONFIGURE_SHA256" ]] \
    || pinned_ge_fail "GE configure.sh differs from the accepted snapshot" || return 1

  mapfile -t registered < <(pinned_ge_registered_submodules "$source")
  [[ "${#registered[@]}" == "$PIN_REGISTERED_SUBMODULE_COUNT" ]] \
    || pinned_ge_fail "registered submodule count is ${#registered[@]}, expected $PIN_REGISTERED_SUBMODULE_COUNT" \
    || return 1
  for path in "${registered[@]}"; do
    registered_map["$path"]=1
    record="$(pinned_ge_git -C "$source" ls-tree HEAD -- "$path")"
    [[ "$record" == 160000\ commit\ *$'\t'"$path" ]] \
      || pinned_ge_fail "registered submodule is not a gitlink: $path" || return 1
  done

  mapfile -t gitlinks < <(
    pinned_ge_git -C "$source" ls-tree -r HEAD \
      | awk '$1 == "160000" && $2 == "commit" {print $4}'
  )
  [[ "${#gitlinks[@]}" == "$PIN_GITLINK_COUNT" ]] \
    || pinned_ge_fail "gitlink count is ${#gitlinks[@]}, expected $PIN_GITLINK_COUNT" || return 1
  unmapped=()
  for path in "${gitlinks[@]}"; do
    [[ -n "${registered_map[$path]+present}" ]] || unmapped+=("$path")
  done
  [[ "${#unmapped[@]}" == "$PIN_UNMAPPED_OPTIONAL_GITLINK_COUNT" ]] \
    || pinned_ge_fail "unmapped gitlink count is ${#unmapped[@]}, expected $PIN_UNMAPPED_OPTIONAL_GITLINK_COUNT" \
    || return 1
  for path in "${unmapped[@]}"; do
    case "$path" in
      nvidia-libs/*|vklayers/*) ;;
      *) pinned_ge_fail "unexpected unmapped gitlink: $path" || return 1 ;;
    esac
  done
}

pinned_ge_require_registered_submodules() {
  local source="$1"
  local path expected actual status_text line
  local -a registered status_lines

  mapfile -t registered < <(pinned_ge_registered_submodules "$source")
  for path in "${registered[@]}"; do
    expected="$(pinned_ge_git -C "$source" ls-tree HEAD -- "$path" \
      | awk '$1 == "160000" && $2 == "commit" {print $3}')"
    [[ -n "$expected" ]] || pinned_ge_fail "missing gitlink pin: $path" || return 1
    [[ -e "$source/$path/.git" ]] \
      || pinned_ge_fail "registered submodule is not initialized: $path" || return 1
    actual="$(pinned_ge_git -C "$source/$path" rev-parse HEAD)"
    [[ "$actual" == "$expected" ]] \
      || pinned_ge_fail "$path is at $actual, expected $expected" || return 1
  done

  [[ "$(pinned_ge_git -C "$source/wine" rev-parse HEAD)" == "$PIN_WINE_COMMIT" ]] \
    || pinned_ge_fail "Wine does not match the pinned snapshot" || return 1
  [[ "$(pinned_ge_git -C "$source/wine-staging" rev-parse HEAD)" == "$PIN_WINE_STAGING_COMMIT" ]] \
    || pinned_ge_fail "Wine-Staging does not match the pinned snapshot" || return 1
  [[ "$(pinned_ge_git -C "$source/ffmpeg" rev-parse HEAD)" == "$PIN_FFMPEG_COMMIT" ]] \
    || pinned_ge_fail "FFmpeg does not match the pinned snapshot" || return 1

  status_text="$(pinned_ge_git -C "$source" \
    submodule status --recursive -- "${registered[@]}")" || return 1
  status_lines=()
  if [[ -n "$status_text" ]]; then
    mapfile -t status_lines <<<"$status_text"
  fi
  for line in "${status_lines[@]}"; do
    case "$line" in
      [-+U]*) pinned_ge_fail "recursive submodule does not match its recorded pin: $line" \
        || return 1 ;;
    esac
  done
}

pinned_ge_series_entries() {
  local patch_root="$1"
  local series="$2"
  local line entry resolved root

  [[ -d "$patch_root" ]] || pinned_ge_fail "patch root is absent: $patch_root" || return 1
  [[ -f "$series" && ! -L "$series" ]] \
    || pinned_ge_fail "patch series is not a regular non-symlink file: $series" \
    || return 1
  root="$(cd "$patch_root" && pwd -P)"
  while IFS= read -r line || [[ -n "$line" ]]; do
    entry="${line%%#*}"
    entry="${entry#"${entry%%[![:space:]]*}"}"
    entry="${entry%"${entry##*[![:space:]]}"}"
    [[ -n "$entry" ]] || continue
    [[ "$entry" != *$'\t'* && "$entry" != *$'\n'* ]] \
      || pinned_ge_fail "patch-series path is not safely representable: $entry" \
      || return 1
    case "$entry" in
      /*|../*|*/../*|*/..|..) pinned_ge_fail "unsafe patch-series path: $entry" || return 1 ;;
    esac
    resolved="$(realpath -e -- "$root/$entry")"
    [[ "$resolved" == "$root/"* && -f "$resolved" && ! -L "$root/$entry" ]] \
      || pinned_ge_fail "patch-series entry escapes its root or is not a regular file: $entry" \
      || return 1
    printf '%s\n' "$entry"
  done < "$series"
}

pinned_ge_series_digest() {
  local patch_root="$1"
  local series="$2"
  local entry entries_text
  local -a entries

  entries_text="$(pinned_ge_series_entries "$patch_root" "$series")" || return 1
  entries=()
  if [[ -n "$entries_text" ]]; then
    mapfile -t entries <<<"$entries_text"
  fi
  [[ "${#entries[@]}" -gt 0 ]] \
    || pinned_ge_fail "the RTSP patch series has no active entries" || return 1
  {
    printf 'series\t%s\n' "$(pinned_ge_sha256 "$series")"
    for entry in "${entries[@]}"; do
      printf 'patch\t%s\t%s\n' "$entry" "$(pinned_ge_sha256 "$patch_root/$entry")"
    done
  } | sha256sum | awk '{print $1}'
}

pinned_ge_ffmpeg_security_records() {
  local fixes_text="${PIN_FFMPEG_SECURITY_FIX_COMMITS:-}"
  local hashes_text="${PIN_FFMPEG_SECURITY_PATCH_SHA256S:-}"
  local index fix hash
  local -a fixes hashes
  declare -A seen=()

  IFS=',' read -r -a fixes <<<"$fixes_text"
  IFS=',' read -r -a hashes <<<"$hashes_text"
  [[ "${#fixes[@]}" == 4 && "${#hashes[@]}" == 4 ]] \
    || pinned_ge_fail \
      "schema 5 requires exactly four FFmpeg security records and matching hashes" \
    || return 1
  for index in "${!fixes[@]}"; do
    fix="${fixes[$index]}"
    hash="${hashes[$index]}"
    [[ "$fix" =~ ^[0-9a-f]{40}$ && "$hash" =~ ^[0-9a-f]{64}$ ]] \
      || pinned_ge_fail "malformed FFmpeg security identity at position $((index + 1))" \
      || return 1
    [[ -z "${seen[$fix]+present}" ]] \
      || pinned_ge_fail "duplicate FFmpeg security fix identity: $fix" || return 1
    seen["$fix"]=1
    printf '%s\t%s\t%s\n' "$((index + 1))" "$fix" "$hash"
  done
  [[ "${fixes[0]}" == 374b726ffa878ee1cadb987bd1e1e20cc7ed8845 \
      && "${fixes[1]}" == 5806e8b9f34f1b0663b3017ef9dd1aa5d08116d1 \
      && "${fixes[2]}" == c23d4da3128c279b714b282e6ec292e8755007e3 \
      && "${fixes[3]}" == 8db766d029d2ab52f3a4e98bb2bcfbe438586bf4 ]] \
    || pinned_ge_fail \
      "the three upstream MagicYUV fixes or project TLS-default policy patch are absent or reordered" \
    || return 1
}

pinned_ge_ffmpeg_security_series_records() {
  local patch_root="$1"
  local series="$2"
  local entries_text identities_text entry identity first_line numstat numstat_sha
  local index fix expected_sha additions deletions path extra line_count
  local -a entries identities

  entries_text="$(pinned_ge_series_entries "$patch_root" "$series")" || return 1
  identities_text="$(pinned_ge_ffmpeg_security_records)" || return 1
  mapfile -t entries <<<"$entries_text"
  mapfile -t identities <<<"$identities_text"
  [[ "${#entries[@]}" == "${#identities[@]}" ]] \
    || pinned_ge_fail "FFmpeg security series length differs from the pinned fix train" \
    || return 1
  [[ "$(pinned_ge_sha256 "$series")" == "$PIN_FFMPEG_SECURITY_SERIES_SHA256" ]] \
    || pinned_ge_fail "FFmpeg security series file differs from its pin" || return 1

  for index in "${!entries[@]}"; do
    entry="${entries[$index]}"
    identity="${identities[$index]}"
    IFS=$'\t' read -r _ fix expected_sha <<<"$identity"
    first_line="$(sed -n '1p' "$patch_root/$entry")"
    [[ "$first_line" == "From $fix Mon Sep 17 00:00:00 2001" ]] \
      || pinned_ge_fail "FFmpeg patch $entry does not preserve origin $fix" \
      || return 1
    [[ "$(pinned_ge_sha256 "$patch_root/$entry")" == "$expected_sha" ]] \
      || pinned_ge_fail "FFmpeg security patch differs from its pin: $entry" \
      || return 1
    numstat="$(git apply --numstat -- "$patch_root/$entry")" \
      || pinned_ge_fail "could not parse FFmpeg security patch: $entry" || return 1
    line_count=0
    while IFS=$'\t' read -r additions deletions path extra; do
      line_count=$((line_count + 1))
      [[ "$additions" =~ ^[0-9]+$ && "$deletions" =~ ^[0-9]+$ \
          && -n "$path" && -z "$extra" ]] \
        || pinned_ge_fail "FFmpeg security patch has invalid numstat: $entry" \
        || return 1
      case "$path" in
        libavcodec/*|libavformat/*) ;;
        *) pinned_ge_fail \
          "FFmpeg security patch escapes the codec/format security scope: $entry:$path" \
          || return 1 ;;
      esac
      case "$path" in
        /*|../*|*/../*|*/..|..|*'{'*|*'}'*|*' => '*)
          pinned_ge_fail "FFmpeg security patch uses an unsafe path: $entry:$path" \
          || return 1 ;;
      esac
    done <<<"$numstat"
    [[ "$line_count" -gt 0 ]] \
      || pinned_ge_fail "FFmpeg security patch has no source changes: $entry" \
      || return 1
    numstat_sha="$(printf '%s\n' "$numstat" | sha256sum | awk '{print $1}')"
    printf '%s\t%s\t%s\t%s\t%s\n' \
      "$((index + 1))" "$entry" "$fix" "$expected_sha" "$numstat_sha"
  done
}

pinned_ge_ffmpeg_security_touched_paths() {
  local patch_root="$1"
  local series="$2"
  local entry additions deletions path extra paths

  pinned_ge_ffmpeg_security_series_records "$patch_root" "$series" >/dev/null \
    || return 1
  paths="$({
    while IFS= read -r entry; do
      while IFS=$'\t' read -r additions deletions path extra; do
        printf '%s\n' "$path"
      done < <(git apply --numstat -- "$patch_root/$entry")
    done < <(pinned_ge_series_entries "$patch_root" "$series")
  } | LC_ALL=C sort -u)"
  [[ "$paths" == $'libavcodec/magicyuv.c\nlibavformat/version_major.h' ]] \
    || pinned_ge_fail \
      "schema-5 FFmpeg security series changed paths outside the reviewed pair" \
    || return 1
  printf '%s\n' "$paths"
}

pinned_ge_ffmpeg_crypto_build_series() {
  local relative="${PIN_FFMPEG_CRYPTO_BUILD_SERIES:-patches/ffmpeg-build/series}"
  [[ "$relative" =~ ^patches/ffmpeg-build/series(-[A-Za-z0-9-]+)?$ ]] \
    || { pinned_ge_fail "unsafe FFmpeg crypto-build series path: $relative"; return 1; }
  printf '%s/%s\n' "$PINNED_GE_ROOT" "$relative"
}

pinned_ge_ffmpeg_crypto_build_patch_record() {
  local patch_root="$1"
  local series="$2"
  local entries_text entry first_line numstat additions deletions path extra

  entries_text="$(pinned_ge_series_entries "$patch_root" "$series")" || return 1
  [[ "$(wc -l <<<"$entries_text")" == 1 ]] \
    || pinned_ge_fail "FFmpeg crypto-build series must contain exactly one patch" \
    || return 1
  entry="$entries_text"
  [[ "$(pinned_ge_sha256 "$series")" \
      == "$PIN_FFMPEG_CRYPTO_BUILD_SERIES_SHA256" ]] \
    || pinned_ge_fail "FFmpeg crypto-build series differs from its pin" || return 1
  first_line="$(sed -n '1p' "$patch_root/$entry")"
  [[ "$first_line" \
      == "From $PIN_FFMPEG_CRYPTO_BUILD_ORIGIN Mon Sep 17 00:00:00 2001" ]] \
    || pinned_ge_fail "FFmpeg crypto-build patch origin differs from its pin" \
    || return 1
  [[ "$(pinned_ge_sha256 "$patch_root/$entry")" \
      == "$PIN_FFMPEG_CRYPTO_BUILD_PATCH_SHA256" ]] \
    || pinned_ge_fail "FFmpeg crypto-build patch differs from its pin" || return 1
  numstat="$(git apply --numstat -- "$patch_root/$entry")" \
    || pinned_ge_fail "could not parse FFmpeg crypto-build patch" || return 1
  IFS=$'\t' read -r additions deletions path extra <<<"$numstat"
  [[ "$additions" == 1 && "$deletions" == 0 && "$path" == Makefile.in \
      && -z "$extra" && "$(wc -l <<<"$numstat")" == 1 ]] \
    || pinned_ge_fail \
      "FFmpeg crypto-build patch is not the reviewed one-line Makefile change" \
    || return 1
  printf '%s\t%s\t%s\n' "$entry" "$PIN_FFMPEG_CRYPTO_BUILD_ORIGIN" \
    "$PIN_FFMPEG_CRYPTO_BUILD_PATCH_SHA256"
}

pinned_ge_state_value() {
  local state_file="$1"
  local key="$2"
  local value count

  [[ -f "$state_file" && ! -L "$state_file" ]] \
    || pinned_ge_fail "prepared-state record is not a regular file: $state_file" \
    || return 1
  count="$(awk -F '\t' -v key="$key" '$1 == key {count++} END {print count + 0}' \
    "$state_file")"
  [[ "$count" == 1 ]] \
    || pinned_ge_fail "prepared-state key $key occurs $count times" || return 1
  value="$(awk -F '\t' -v key="$key" '$1 == key {sub(/^[^\t]*\t/, ""); print}' \
    "$state_file")"
  [[ -n "$value" ]] || pinned_ge_fail "prepared-state key is empty: $key" || return 1
  printf '%s\n' "$value"
}

# Check a GE-patched component against HEAD plus the pinned upstream patches,
# without changing its working tree or real index. The caller verifies the
# superproject state (and therefore the patch files) before using this check.
pinned_ge_require_upstream_component_patch_state() (
  local repo="$1" patch_dir="$2" temporary_index patch
  local -a patches
  temporary_index="$(mktemp -d "${TMPDIR:-/tmp}/rtsp-ge-component-index.XXXXXX")" || return 1
  trap 'rm -rf -- "$temporary_index"' EXIT
  export GIT_INDEX_FILE="$temporary_index/index"
  shopt -s nullglob
  patches=("$patch_dir"/*.patch)
  [[ ${#patches[@]} -gt 0 ]] \
    || pinned_ge_fail "no pinned upstream patches for component: $repo" || return 1
  pinned_ge_git -C "$repo" read-tree HEAD || return 1
  for patch in "${patches[@]}"; do
    pinned_ge_git -C "$repo" apply --cached --whitespace=nowarn -- "$patch" || return 1
  done
  pinned_ge_git -C "$repo" diff --quiet --no-ext-diff --no-textconv --ignore-submodules=all \
    || pinned_ge_fail "component differs from HEAD plus pinned GE patches: $repo" || return 1
  [[ -z "$(pinned_ge_git -C "$repo" ls-files --others --exclude-standard)" ]] \
    || pinned_ge_fail "unexpected untracked files in GE-patched component: $repo" || return 1
)

pinned_ge_repo_state_digest() {
  local repo="$1"
  local contrib_manifest="${2:-}"
  local path target expected_mode expected_size expected_sha
  local actual_mode actual_size actual_sha
  local entries_text
  local -a entries
  declare -A allowed_size=()
  declare -A allowed_sha=()

  [[ -e "$repo/.git" ]] || pinned_ge_fail "missing Git worktree for state digest: $repo" || return 1

  if [[ -n "$contrib_manifest" ]]; then
    entries_text="$(pinned_ge_build_contrib_entries "$contrib_manifest")" \
      || return 1
    entries=()
    mapfile -t entries <<<"$entries_text"
    for entry in "${entries[@]}"; do
      IFS=$'\t' read -r path expected_mode expected_size expected_sha <<<"$entry"
      allowed_size["$path"]="$expected_size"
      allowed_sha["$path"]="$expected_sha"

      if pinned_ge_git -C "$repo" ls-files --error-unmatch -- "$path" \
          >/dev/null 2>&1; then
        pinned_ge_fail "build-contrib allowlist path is tracked by the pinned source: $path"
        return 1
      fi
      [[ ! -e "$repo/$path" && ! -L "$repo/$path" ]] && continue
      [[ -f "$repo/$path" && ! -L "$repo/$path" ]] \
        || pinned_ge_fail "build-contrib cache entry is not a regular file: $path" \
        || return 1
      actual_mode="$(stat -c '%a' -- "$repo/$path")"
      [[ "0$actual_mode" == "$expected_mode" ]] \
        || pinned_ge_fail \
          "build-contrib cache mode differs for $path: 0$actual_mode, expected $expected_mode" \
        || return 1
      actual_size="$(stat -c '%s' -- "$repo/$path")"
      [[ "$actual_size" == "$expected_size" ]] \
        || pinned_ge_fail \
          "build-contrib cache size differs for $path: $actual_size, expected $expected_size" \
        || return 1
      actual_sha="$(pinned_ge_sha256 "$repo/$path")"
      [[ "$actual_sha" == "$expected_sha" ]] \
        || pinned_ge_fail "build-contrib cache digest differs for $path" || return 1
    done
  fi

  {
    printf 'repo-state-version\0001\000'
    pinned_ge_git -C "$repo" rev-parse HEAD
    pinned_ge_git -C "$repo" diff --binary --full-index --no-ext-diff HEAD --
    pinned_ge_git -C "$repo" diff --binary --full-index --no-ext-diff --cached --
    while IFS= read -r -d '' path; do
      if [[ -n "${allowed_sha[$path]+present}" ]]; then
        continue
      fi
      printf 'untracked\000%s\000' "$path"
      if [[ -L "$repo/$path" ]]; then
        target="$(readlink -- "$repo/$path")"
        printf 'symlink\000%s\000' "$target"
      elif [[ -f "$repo/$path" ]]; then
        printf 'file\000%s\000%s\000' \
          "$(stat -c '%a' -- "$repo/$path")" \
          "$(pinned_ge_sha256 "$repo/$path")"
      else
        pinned_ge_fail "unsupported untracked entry in prepared source: $repo/$path"
        return 1
      fi
    done < <(pinned_ge_git -C "$repo" ls-files --others --exclude-standard -z)
  } | sha256sum | awk '{print $1}'
}

# ---------------------------------------------------------------------------
# Single DXVK (SE4-P16 commit C): GE-Proton11-16's DXVK and launcher, nothing
# beside them. The dual-DXVK mode (the legacy DXVK export, its build module,
# its object stores and its records) was repealed; these functions check that
# nothing of it is left and that the stock reference of the artifact's
# single-DXVK checks (scripts/verify-single-dxvk.py) is bound in the pin.
# ---------------------------------------------------------------------------

# Fail unless the pin binds the whole stock GE-Proton11-16 reference
# (PIN_STOCK_*): no single-DXVK check may pass without its reference.
pinned_ge_require_stock_dxvk_reference() {
  [[ -n "${PIN_STOCK_PROTON_SHA256:-}" && -n "${PIN_STOCK_DXVK_COMMIT:-}" && -n "${PIN_STOCK_DXVK_FILES:-}" ]] \
    || pinned_ge_fail "the pin binds no stock GE-Proton11-16 DXVK reference (PIN_STOCK_*); the single-DXVK checks cannot run" \
    || return 1
}

# The prepared-tree counterparts of the artifact's single-DXVK checks: the
# prepared launcher is stock's (PIN_STOCK_PROTON_SHA256); the tree has no
# dxvk-legacy export (no dxvk-legacy path at its root, no exclude entry for
# one, no dxvk-legacy rule in the root Makefile.in); and the prepared state
# has no dxvk_legacy_* record.
pinned_ge_require_single_dxvk_prepared() {
  local source="$1" state_file="$2" exclude
  pinned_ge_require_stock_dxvk_reference || return 1
  [[ -f "$source/proton" && ! -L "$source/proton" \
      && "$(pinned_ge_sha256 "$source/proton")" == "$PIN_STOCK_PROTON_SHA256" ]] \
    || pinned_ge_fail "prepared launcher is not stock GE-Proton11-16's launcher (PIN_STOCK_PROTON_SHA256)" || return 1
  [[ ! -e "$source/dxvk-legacy" && ! -L "$source/dxvk-legacy" ]] \
    || pinned_ge_fail "prepared tree carries a dxvk-legacy export" || return 1
  exclude="$(pinned_ge_git -C "$source" rev-parse --git-path info/exclude)" || return 1
  [[ "$exclude" == /* ]] || exclude="$source/$exclude"
  ! grep -qF 'dxvk-legacy' "$exclude" 2>/dev/null \
    || pinned_ge_fail "prepared checkout still excludes a dxvk-legacy export" || return 1
  ! grep -qF 'dxvk-legacy' "$source/Makefile.in" \
    || pinned_ge_fail "prepared root Makefile.in carries the repealed dxvk-legacy build module" || return 1
  ! grep -q '^dxvk_legacy_' "$state_file" \
    || pinned_ge_fail "prepared state carries dxvk_legacy_* records" || return 1
}

pinned_ge_require_prepared_ffmpeg_security_provenance() (
  set -euo pipefail

  local source="$1"
  local state_dir="$2"
  local state_file patch_root series patch_audit source_audit
  local records expected_patch_rows actual_patch_rows series_digest repo_state
  local expected_touched_paths expected_touched_rows actual_touched_rows
  local touched_paths magicyuv_blob tls_version_blob regenerated_audit
  local fix_count touched_count final_rtsp_blob final_hls_blob

  source="$(realpath -e -- "$source")"
  state_dir="$(realpath -e -- "$state_dir")"
  state_file="$state_dir/prepared-source.tsv"
  patch_root="$PINNED_GE_ROOT/patches/ffmpeg-security"
  series="$patch_root/series"
  patch_audit="$state_dir/ffmpeg-security-patch-audit.tsv"
  source_audit="$state_dir/ffmpeg-source-audit.tsv"

  for path in "$state_file" "$series" "$patch_audit" "$source_audit"; do
    [[ -f "$path" && ! -L "$path" ]] \
      || pinned_ge_fail "FFmpeg security provenance file is absent or unsafe: $path" \
      || return 1
  done
  [[ -e "$source/ffmpeg/.git" ]] \
    || pinned_ge_fail "prepared FFmpeg worktree is absent" || return 1
  [[ "$(pinned_ge_git -C "$source/ffmpeg" rev-parse HEAD)" \
      == "$PIN_FFMPEG_COMMIT" ]] \
    || pinned_ge_fail "prepared FFmpeg HEAD differs from the pin" || return 1

  records="$(pinned_ge_ffmpeg_security_series_records "$patch_root" "$series")" \
    || return 1
  fix_count="$(wc -l <<<"$records")"
  expected_touched_paths="$(pinned_ge_ffmpeg_security_touched_paths \
    "$patch_root" "$series")" || return 1
  if [[ -n "${PIN_FFMPEG_RTSPS_PATCH_SHA256:-}" ]]; then
    pinned_ge_rtsps_transport_patch >/dev/null || return 1
    # The wake-fd companion (SE4-P9) is applied after the secure-RTSP one and rewrites rtsp.c again.
    final_rtsp_blob="$(pinned_ge_wake_fd_blob libavformat/rtsp.c)" || return 1
    final_rtsp_blob="${final_rtsp_blob:-$PIN_FFMPEG_RTSPS_RTSP_BLOB}"
    final_rtsp_blob="$(pinned_ge_ffmpeg_final_blob libavformat/rtsp.c "$final_rtsp_blob")" || return 1
    expected_touched_paths="$(printf '%s\nlibavformat/rtsp.c\n' "$expected_touched_paths" | LC_ALL=C sort -u)"
    [[ "$(pinned_ge_git -C "$source/ffmpeg" hash-object --no-filters -- libavformat/rtsp.c)" \
        == "$final_rtsp_blob" \
        && "$(pinned_ge_state_value "$patch_audit" rtsps_patch_sha256)" == "$PIN_FFMPEG_RTSPS_PATCH_SHA256" \
        && "$(pinned_ge_state_value "$patch_audit" rtsps_rtsp_blob)" == "$PIN_FFMPEG_RTSPS_RTSP_BLOB" ]] \
      || pinned_ge_fail "secure RTSP companion postimage or audit differs from the pin" || return 1
  fi
  if [[ -n "${PIN_FFMPEG_HTTP_SEEK_PATCH_SHA256:-}" ]]; then
    pinned_ge_http_seek_patch >/dev/null || return 1
    expected_touched_paths="$(printf '%s\nlibavformat/http.c\n' "$expected_touched_paths" | LC_ALL=C sort -u)"
    [[ "$(pinned_ge_git -C "$source/ffmpeg" hash-object --no-filters -- libavformat/http.c)" \
        == "$(pinned_ge_ffmpeg_final_blob libavformat/http.c "${PIN_FFMPEG_HTTP_CHUNKEND_HTTP_BLOB:-${PIN_FFMPEG_HTTP_FILESIZE_HTTP_BLOB:-$PIN_FFMPEG_HTTP_SEEK_HTTP_BLOB}}")" \
        && "$(pinned_ge_state_value "$patch_audit" http_seek_patch_sha256)" == "$PIN_FFMPEG_HTTP_SEEK_PATCH_SHA256" \
        && "$(pinned_ge_state_value "$patch_audit" http_seek_http_blob)" == "$PIN_FFMPEG_HTTP_SEEK_HTTP_BLOB" ]] \
      || pinned_ge_fail "HTTP seek companion postimage or audit differs from the pin" || return 1
  fi
  if [[ -n "${PIN_FFMPEG_HTTP_FILESIZE_PATCH_SHA256:-}" ]]; then
    pinned_ge_http_filesize_patch >/dev/null || return 1
    [[ "$(pinned_ge_state_value "$patch_audit" http_filesize_patch_sha256)" == "$PIN_FFMPEG_HTTP_FILESIZE_PATCH_SHA256" \
        && "$(pinned_ge_state_value "$patch_audit" http_filesize_http_blob)" == "$PIN_FFMPEG_HTTP_FILESIZE_HTTP_BLOB" ]] \
      || pinned_ge_fail "HTTP filesize companion audit differs from the pin" || return 1
  fi
  if [[ -n "${PIN_FFMPEG_HTTP_CHUNKEND_PATCH_SHA256:-}" ]]; then
    pinned_ge_http_chunkend_patch >/dev/null || return 1
    [[ "$(pinned_ge_state_value "$patch_audit" http_chunkend_patch_sha256)" == "$PIN_FFMPEG_HTTP_CHUNKEND_PATCH_SHA256" \
        && "$(pinned_ge_state_value "$patch_audit" http_chunkend_http_blob)" == "$PIN_FFMPEG_HTTP_CHUNKEND_HTTP_BLOB" ]] \
      || pinned_ge_fail "HTTP chunked-end module audit differs from the pin" || return 1
  fi
  if [[ -n "${PIN_FFMPEG_HLS_EARLY_SEEK_PATCH_SHA256:-}" ]]; then
    pinned_ge_hls_early_seek_patch >/dev/null || return 1
    final_hls_blob="$(pinned_ge_wake_fd_blob libavformat/hls.c)" || return 1
    final_hls_blob="${final_hls_blob:-${PIN_FFMPEG_HLS_INIT_CONFIG_HLS_BLOB:-$PIN_FFMPEG_HLS_EARLY_SEEK_HLS_BLOB}}"
    final_hls_blob="$(pinned_ge_ffmpeg_final_blob libavformat/hls.c "$final_hls_blob")" || return 1
    expected_touched_paths="$(printf '%s\nlibavformat/hls.c\n' "$expected_touched_paths" | LC_ALL=C sort -u)"
    [[ "$(pinned_ge_git -C "$source/ffmpeg" hash-object --no-filters -- libavformat/hls.c)" \
        == "$final_hls_blob" \
        && "$(pinned_ge_state_value "$patch_audit" hls_early_seek_patch_sha256)" == "$PIN_FFMPEG_HLS_EARLY_SEEK_PATCH_SHA256" \
        && "$(pinned_ge_state_value "$patch_audit" hls_early_seek_hls_blob)" == "$PIN_FFMPEG_HLS_EARLY_SEEK_HLS_BLOB" ]] \
      || pinned_ge_fail "HLS early-seek companion postimage or audit differs from the pin" || return 1
  fi
  if [[ -n "${PIN_FFMPEG_HLS_INIT_CONFIG_PATCH_SHA256:-}" ]]; then
    pinned_ge_hls_init_config_patch >/dev/null || return 1
    [[ "$(pinned_ge_state_value "$patch_audit" hls_init_config_patch_sha256)" == "$PIN_FFMPEG_HLS_INIT_CONFIG_PATCH_SHA256" \
        && "$(pinned_ge_state_value "$patch_audit" hls_init_config_hls_blob)" == "$PIN_FFMPEG_HLS_INIT_CONFIG_HLS_BLOB" ]] \
      || pinned_ge_fail "HLS init-config companion audit differs from the pin" || return 1
  fi
  if [[ -n "${PIN_FFMPEG_WAKE_FD_PATCH_SHA256:-}" ]]; then
    local wake_fd_path wake_fd_blob
    pinned_ge_wake_fd_patch >/dev/null || return 1
    [[ "$(pinned_ge_state_value "$patch_audit" wake_fd_patch_sha256)" == "$PIN_FFMPEG_WAKE_FD_PATCH_SHA256" \
        && "$(pinned_ge_state_value "$patch_audit" wake_fd_blobs)" == "$PIN_FFMPEG_WAKE_FD_BLOBS" ]] \
      || pinned_ge_fail "FFmpeg wake-fd companion audit differs from the pin" || return 1
    while IFS=$'\t' read -r wake_fd_path wake_fd_blob; do
      expected_touched_paths="$(printf '%s\n%s\n' "$expected_touched_paths" "$wake_fd_path" | LC_ALL=C sort -u)"
      [[ "$(pinned_ge_git -C "$source/ffmpeg" hash-object --no-filters -- "$wake_fd_path")" \
          == "$(pinned_ge_ffmpeg_final_blob "$wake_fd_path" "$wake_fd_blob")" ]] \
        || pinned_ge_fail "prepared FFmpeg $wake_fd_path differs from the wake-fd companion postimage" || return 1
    done < <(pinned_ge_wake_fd_blob_entries)
  fi
  if [[ -n "${PIN_FFMPEG_EXPORTS_PATCH_SHA256:-}" ]]; then
    local exports_path exports_blob
    pinned_ge_ffmpeg_exports_patch >/dev/null || return 1
    [[ "$(pinned_ge_state_value "$patch_audit" exports_patch_sha256)" == "$PIN_FFMPEG_EXPORTS_PATCH_SHA256" \
        && "$(pinned_ge_state_value "$patch_audit" exports_blobs)" == "$PIN_FFMPEG_EXPORTS_BLOBS" ]] \
      || pinned_ge_fail "FFmpeg exports companion audit differs from the pin" || return 1
    while IFS=$'\t' read -r exports_path exports_blob; do
      expected_touched_paths="$(printf '%s\n%s\n' "$expected_touched_paths" "$exports_path" | LC_ALL=C sort -u)"
      [[ "$(pinned_ge_git -C "$source/ffmpeg" hash-object --no-filters -- "$exports_path")" \
          == "$(pinned_ge_ffmpeg_final_blob "$exports_path" "$exports_blob")" ]] \
        || pinned_ge_fail "prepared FFmpeg $exports_path differs from the exports companion postimage" || return 1
    done < <(pinned_ge_ffmpeg_exports_blob_entries)
  fi
  if [[ -n "${PIN_FFMPEG_HLS_RTMP_PATCH_SHA256:-}" ]]; then
    local hls_rtmp_path hls_rtmp_blob
    pinned_ge_ffmpeg_hls_rtmp_patch >/dev/null || return 1
    [[ "$(pinned_ge_state_value "$patch_audit" hls_rtmp_patch_sha256)" == "$PIN_FFMPEG_HLS_RTMP_PATCH_SHA256" \
        && "$(pinned_ge_state_value "$patch_audit" hls_rtmp_blobs)" == "$PIN_FFMPEG_HLS_RTMP_BLOBS" ]] \
      || pinned_ge_fail "FFmpeg HLS and RTMP companion audit differs from the pin" || return 1
    while IFS=$'\t' read -r hls_rtmp_path hls_rtmp_blob; do
      expected_touched_paths="$(printf '%s\n%s\n' "$expected_touched_paths" "$hls_rtmp_path" | LC_ALL=C sort -u)"
      [[ "$(pinned_ge_git -C "$source/ffmpeg" hash-object --no-filters -- "$hls_rtmp_path")" \
          == "$(pinned_ge_ffmpeg_final_blob "$hls_rtmp_path" "$hls_rtmp_blob")" ]] \
        || pinned_ge_fail "prepared FFmpeg $hls_rtmp_path differs from the HLS and RTMP companion postimage" || return 1
    done < <(pinned_ge_ffmpeg_hls_rtmp_blob_entries)
  fi
  local late_key late_name late_label late_file late_sha late_blobs late_path late_blob late_names=''
  while IFS=$'\t' read -r late_key late_name late_label late_file; do
    late_sha="PIN_FFMPEG_${late_key}_PATCH_SHA256" late_blobs="PIN_FFMPEG_${late_key}_BLOBS" late_names+=" $late_name"
    pinned_ge_ffmpeg_late_patch "$late_key" >/dev/null || return 1
    [[ "$(pinned_ge_state_value "$patch_audit" "${late_name}_patch_sha256")" == "${!late_sha}" \
        && "$(pinned_ge_state_value "$patch_audit" "${late_name}_blobs")" == "${!late_blobs}" ]] \
      || pinned_ge_fail "FFmpeg $late_label companion audit differs from the pin" || return 1
    while IFS=$'\t' read -r late_path late_blob; do
      expected_touched_paths="$(printf '%s\n%s\n' "$expected_touched_paths" "$late_path" | LC_ALL=C sort -u)"
      [[ "$(pinned_ge_git -C "$source/ffmpeg" hash-object --no-filters -- "$late_path")" \
          == "$(pinned_ge_ffmpeg_final_blob "$late_path" "$late_blob")" ]] \
        || pinned_ge_fail "prepared FFmpeg $late_path differs from the $late_label companion postimage" || return 1
    done < <(pinned_ge_ffmpeg_companion_blob_entries "$late_blobs")
  done < <(pinned_ge_ffmpeg_late_companions)
  touched_count="$(wc -l <<<"$expected_touched_paths")"
  series_digest="$(pinned_ge_series_digest "$patch_root" "$series")" || return 1
  expected_patch_rows="$(while IFS=$'\t' read -r index entry fix patch_sha \
      numstat_sha; do
    printf 'patch\t%s\t%s\t%s\t%s\t%s\n' \
      "$index" "$entry" "$fix" "$patch_sha" "$numstat_sha"
  done <<<"$records")"
  actual_patch_rows="$(awk -F '\t' '$1 == "patch" {print}' "$patch_audit")"
  [[ "$actual_patch_rows" == "$expected_patch_rows" ]] \
    || pinned_ge_fail "FFmpeg security patch audit differs from the pinned series" \
    || return 1

  expected_touched_rows="$(while IFS= read -r path; do
    printf 'touched_path\t%s\n' "$path"
  done <<<"$expected_touched_paths")"
  actual_touched_rows="$(awk -F '\t' '$1 == "touched_path" {print}' \
    "$patch_audit")"
  [[ "$actual_touched_rows" == "$expected_touched_rows" ]] \
    || pinned_ge_fail "FFmpeg security touched-path audit differs from the series" \
    || return 1

  awk -F '\t' -v expected_patches="$fix_count" \
      -v expected_touched="$touched_count" -v rtsps="${PIN_FFMPEG_RTSPS_PATCH_SHA256:-}" \
      -v http_seek="${PIN_FFMPEG_HTTP_SEEK_PATCH_SHA256:-}" \
      -v http_filesize="${PIN_FFMPEG_HTTP_FILESIZE_PATCH_SHA256:-}" \
      -v http_chunkend="${PIN_FFMPEG_HTTP_CHUNKEND_PATCH_SHA256:-}" \
      -v hls_init_config="${PIN_FFMPEG_HLS_INIT_CONFIG_PATCH_SHA256:-}" \
      -v wake_fd="${PIN_FFMPEG_WAKE_FD_PATCH_SHA256:-}" \
      -v exports="${PIN_FFMPEG_EXPORTS_PATCH_SHA256:-}" \
      -v hls_rtmp="${PIN_FFMPEG_HLS_RTMP_PATCH_SHA256:-}" -v late_names="$late_names" \
      -v hls_early_seek="${PIN_FFMPEG_HLS_EARLY_SEEK_PATCH_SHA256:-}" '
    BEGIN {
      unique["ffmpeg_security_patch_audit_version"] = 1
      unique["base_commit"] = 1
      unique["fix_commits"] = 1
      unique["fix_count"] = 1
      unique["series_path"] = 1
      unique["series_sha256"] = 1
      unique["series_digest"] = 1
      unique["final_magicyuv_blob"] = 1
      unique["final_tls_version_blob"] = 1
      unique["ffmpeg_repo_state_sha256"] = 1
      unique["source_diff_check"] = 1
      unique["security_series_application"] = 1
      if (rtsps != "") {
        unique["rtsps_patch_sha256"] = 1
        unique["rtsps_rtsp_blob"] = 1
      }
      if (http_seek != "") {
        unique["http_seek_patch_sha256"] = 1
        unique["http_seek_http_blob"] = 1
      }
      if (http_filesize != "") {
        unique["http_filesize_patch_sha256"] = 1
        unique["http_filesize_http_blob"] = 1
      }
      if (http_chunkend != "") {
        unique["http_chunkend_patch_sha256"] = 1
        unique["http_chunkend_http_blob"] = 1
      }
      if (hls_early_seek != "") {
        unique["hls_early_seek_patch_sha256"] = 1
        unique["hls_early_seek_hls_blob"] = 1
      }
      if (hls_init_config != "") {
        unique["hls_init_config_patch_sha256"] = 1
        unique["hls_init_config_hls_blob"] = 1
      }
      if (wake_fd != "") {
        unique["wake_fd_patch_sha256"] = 1
        unique["wake_fd_blobs"] = 1
      }
      if (exports != "") {
        unique["exports_patch_sha256"] = 1
        unique["exports_blobs"] = 1
      }
      if (hls_rtmp != "") {
        unique["hls_rtmp_patch_sha256"] = 1
        unique["hls_rtmp_blobs"] = 1
      }
      late_count = split(late_names, late, " ")
      for (i = 1; i <= late_count; i++) {
        unique[late[i] "_patch_sha256"] = 1
        unique[late[i] "_blobs"] = 1
      }
    }
    $1 == "patch" {
      if (NF != 6) bad = 1
      patches++
      next
    }
    $1 == "touched_path" {
      if (NF != 2) bad = 1
      touched++
      next
    }
    {
      if (!($1 in unique) || NF != 2 || seen[$1]++) bad = 1
    }
    END {
      if (patches != expected_patches || touched != expected_touched) bad = 1
      for (key in unique) if (seen[key] != 1) bad = 1
      exit bad
    }
  ' "$patch_audit" \
    || pinned_ge_fail "FFmpeg security patch audit has an unexpected schema" \
    || return 1
  pinned_ge_require_ffmpeg_playback_state "$state_file" || return 1

  magicyuv_blob="$(pinned_ge_git -C "$source/ffmpeg" \
    hash-object --no-filters -- libavcodec/magicyuv.c)"
  [[ "$magicyuv_blob" == "$PIN_FFMPEG_SECURITY_MAGICYUV_BLOB" ]] \
    || pinned_ge_fail "prepared MagicYUV source differs from its pinned final blob" \
    || return 1
  tls_version_blob="$(pinned_ge_git -C "$source/ffmpeg" \
    hash-object --no-filters -- libavformat/version_major.h)"
  [[ "$tls_version_blob" == "$PIN_FFMPEG_SECURITY_TLS_VERSION_BLOB" ]] \
    || pinned_ge_fail "prepared TLS-default header differs from its pinned final blob" \
    || return 1
  touched_paths="$(pinned_ge_git -C "$source/ffmpeg" diff --name-only HEAD -- \
    | LC_ALL=C sort -u)"
  [[ "$touched_paths" == "$expected_touched_paths" \
      && -z "$(pinned_ge_git -C "$source/ffmpeg" diff --name-only --cached --)" \
      && -z "$(pinned_ge_git -C "$source/ffmpeg" \
        ls-files --others --exclude-standard)" ]] \
    || pinned_ge_fail "prepared FFmpeg has changes outside the security backport and selected transport module" \
    || return 1
  pinned_ge_git -C "$source/ffmpeg" diff --check || return 1
  repo_state="$(pinned_ge_repo_state_digest "$source/ffmpeg")" || return 1

  [[ "$(pinned_ge_state_value "$patch_audit" \
        ffmpeg_security_patch_audit_version)" == 1 \
      && "$(pinned_ge_state_value "$patch_audit" base_commit)" \
        == "$PIN_FFMPEG_COMMIT" \
      && "$(pinned_ge_state_value "$patch_audit" fix_commits)" \
        == "$PIN_FFMPEG_SECURITY_FIX_COMMITS" \
      && "$(pinned_ge_state_value "$patch_audit" fix_count)" == "$fix_count" \
      && "$(pinned_ge_state_value "$patch_audit" series_path)" \
        == patches/ffmpeg-security/series \
      && "$(pinned_ge_state_value "$patch_audit" series_sha256)" \
        == "$PIN_FFMPEG_SECURITY_SERIES_SHA256" \
      && "$(pinned_ge_state_value "$patch_audit" series_digest)" == "$series_digest" \
      && "$(pinned_ge_state_value "$patch_audit" final_magicyuv_blob)" \
        == "$magicyuv_blob" \
      && "$(pinned_ge_state_value "$patch_audit" final_tls_version_blob)" \
        == "$tls_version_blob" \
      && "$(pinned_ge_state_value "$patch_audit" ffmpeg_repo_state_sha256)" \
        == "$repo_state" \
      && "$(pinned_ge_state_value "$patch_audit" source_diff_check)" == passed \
      && "$(pinned_ge_state_value "$patch_audit" security_series_application)" \
        == passed ]] \
    || pinned_ge_fail "FFmpeg security patch audit facts are inconsistent" || return 1

  regenerated_audit="$(mktemp "${TMPDIR:-/tmp}/ffmpeg-source-audit.XXXXXX")"
  trap 'rm -f -- "$regenerated_audit"' EXIT
  "$PINNED_GE_ROOT/scripts/audit-ffmpeg-source.sh" \
    --source "$source" --require-security-series >"$regenerated_audit"
  cmp -s -- "$regenerated_audit" "$source_audit" \
    || pinned_ge_fail "recorded FFmpeg source audit differs from the prepared source" \
    || return 1

  [[ "$(pinned_ge_state_value "$state_file" ffmpeg_security_fix_commits)" \
        == "$PIN_FFMPEG_SECURITY_FIX_COMMITS" \
      && "$(pinned_ge_state_value "$state_file" ffmpeg_security_series_sha256)" \
        == "$PIN_FFMPEG_SECURITY_SERIES_SHA256" \
      && "$(pinned_ge_state_value "$state_file" ffmpeg_security_series_digest)" \
        == "$series_digest" \
      && "$(pinned_ge_state_value "$state_file" \
        ffmpeg_security_patch_audit_sha256)" \
        == "$(pinned_ge_sha256 "$patch_audit")" \
      && "$(pinned_ge_state_value "$state_file" ffmpeg_source_audit_sha256)" \
        == "$(pinned_ge_sha256 "$source_audit")" \
      && "$(pinned_ge_state_value "$state_file" ffmpeg_repo_state_sha256)" \
        == "$repo_state" \
      && "$(pinned_ge_state_value "$state_file" ffmpeg_security_magicyuv_blob)" \
        == "$magicyuv_blob" \
      && "$(pinned_ge_state_value "$state_file" \
        ffmpeg_security_tls_version_blob)" == "$tls_version_blob" ]] \
    || pinned_ge_fail "prepared-state FFmpeg security provenance is inconsistent" \
    || return 1
)

pinned_ge_require_prepared_ffmpeg_crypto_build_provenance() (
  set -euo pipefail

  # SE4-P20 on GE-Proton11-19: no crypto build module (PIN_FFMPEG_CRYPTO_MODULE=absent); GE's own Makefile.in is checked.
  if pinned_ge_ffmpeg_crypto_module_absent; then
    pinned_ge_require_prepared_ge_ffmpeg_crypto_provenance "$@"
    return
  fi
  local source="$1"
  local state_dir="$2"
  local state_file patch_root series audit record entry origin patch_sha
  local series_digest makefile_blob enable_count chain_makefile_dir base_makefile_dir
  local -a scratch_dirs=()
  trap 'rm -rf -- ${scratch_dirs[@]+"${scratch_dirs[@]}"}' EXIT

  source="$(realpath -e -- "$source")"
  state_dir="$(realpath -e -- "$state_dir")"
  state_file="$state_dir/prepared-source.tsv"
  patch_root="$PINNED_GE_ROOT/patches/ffmpeg-build"
  series="$(pinned_ge_ffmpeg_crypto_build_series)" || return 1
  audit="$state_dir/ffmpeg-crypto-build-audit.tsv"
  for path in "$state_file" "$series" "$audit"; do
    [[ -f "$path" && ! -L "$path" ]] \
      || pinned_ge_fail "FFmpeg crypto-build provenance is absent or unsafe: $path" \
      || return 1
  done

  record="$(pinned_ge_ffmpeg_crypto_build_patch_record \
    "$patch_root" "$series")" || return 1
  IFS=$'\t' read -r entry origin patch_sha <<<"$record"
  series_digest="$(pinned_ge_series_digest "$patch_root" "$series")" || return 1
  pinned_ge_git -C "$source" apply --check --reverse \
    --whitespace=error-all -- "$patch_root/$entry" \
    || pinned_ge_fail "FFmpeg crypto-build patch is absent from prepared source" \
    || return 1
  makefile_blob="$(pinned_ge_git -C "$source" \
    hash-object --no-filters -- Makefile.in)"
  [[ "$makefile_blob" == "$(pinned_ge_final_makefile_blob)" ]] \
    || pinned_ge_fail "FFmpeg final Makefile differs from its pin" \
    || return 1
  # The FFmpeg modules are the whole chain since SE4-P16 commit C repealed the
  # dual-DXVK module that followed them.
  base_makefile_dir="$source"
  # The AAC hunk sits in the trailing context of the MPEGVIDEO hunk, so the
  # earlier modules are checked in reverse application order on a scratch copy
  # (its own throwaway repository) after the AAC module has been peeled for real.
  chain_makefile_dir="$base_makefile_dir"
  if [[ -n "${PIN_FFMPEG_AAC_PARSER_PATCH_SHA256:-}" ]]; then
    pinned_ge_git -C "$base_makefile_dir" apply --check --reverse --whitespace=error-all -- \
      "$(pinned_ge_aac_parser_build_patch)" || return 1
    chain_makefile_dir="$(mktemp -d "${TMPDIR:-/tmp}/ffmpeg-makefile-chain.XXXXXX")"
    scratch_dirs+=("$chain_makefile_dir")
    # Its own repository, so a parent worktree can never capture the apply.
    pinned_ge_git -C "$chain_makefile_dir" init --quiet || return 1
    cp -- "$base_makefile_dir/Makefile.in" "$chain_makefile_dir/Makefile.in"
    pinned_ge_git -C "$chain_makefile_dir" apply --reverse --whitespace=error-all -- \
      "$(pinned_ge_aac_parser_build_patch)" \
      || pinned_ge_fail "AAC parser patch cannot be peeled from the final Makefile" || return 1
    [[ "$(pinned_ge_git -C "$chain_makefile_dir" hash-object --no-filters -- Makefile.in)" \
        == "$PIN_FFMPEG_MPEGVIDEO_MAKEFILE_BLOB" ]] \
      || pinned_ge_fail "Makefile without the AAC parser module differs from the MPEGVIDEO pin" || return 1
  fi
  if [[ -n "${PIN_FFMPEG_DAV1D_PATCH_SHA256:-}" ]]; then
    pinned_ge_git -C "$chain_makefile_dir" apply --check --reverse --whitespace=error-all -- \
      "$(pinned_ge_dav1d_build_patch)" || return 1
  fi
  if [[ -n "${PIN_FFMPEG_MPEGVIDEO_PATCH_SHA256:-}" ]]; then
    pinned_ge_git -C "$chain_makefile_dir" apply --check --reverse --whitespace=error-all -- \
      "$(pinned_ge_mpegvideo_build_patch)" || return 1
  fi
  enable_count="$(rg -c \
    '^[[:space:]]*--enable-protocol=crypto[[:space:]]*\\$' \
    "$source/Makefile.in" || true)"
  [[ "$enable_count" == 1 ]] \
    || pinned_ge_fail "FFmpeg crypto protocol is not enabled exactly once" || return 1

  awk -F '\t' '
    BEGIN {
      unique["ffmpeg_crypto_build_audit_version"] = 1
      unique["source_commit"] = 1
      unique["patch_origin"] = 1
      unique["patch_path"] = 1
      unique["patch_sha256"] = 1
      unique["series_sha256"] = 1
      unique["series_digest"] = 1
      unique["touched_path"] = 1
      unique["final_makefile_blob"] = 1
      unique["crypto_enable_count"] = 1
      unique["application"] = 1
    }
    {
      if (!($1 in unique) || NF != 2 || seen[$1]++) bad = 1
    }
    END {
      for (key in unique) if (seen[key] != 1) bad = 1
      exit bad
    }
  ' "$audit" \
    || pinned_ge_fail "FFmpeg crypto-build audit has an unexpected schema" \
    || return 1
  [[ "$(pinned_ge_state_value "$audit" ffmpeg_crypto_build_audit_version)" == 1 \
      && "$(pinned_ge_state_value "$audit" source_commit)" == "$PIN_SOURCE_COMMIT" \
      && "$(pinned_ge_state_value "$audit" patch_origin)" == "$origin" \
      && "$(pinned_ge_state_value "$audit" patch_path)" \
        == "patches/ffmpeg-build/$entry" \
      && "$(pinned_ge_state_value "$audit" patch_sha256)" == "$patch_sha" \
      && "$(pinned_ge_state_value "$audit" series_sha256)" \
        == "$PIN_FFMPEG_CRYPTO_BUILD_SERIES_SHA256" \
      && "$(pinned_ge_state_value "$audit" series_digest)" == "$series_digest" \
      && "$(pinned_ge_state_value "$audit" touched_path)" == Makefile.in \
      && "$(pinned_ge_state_value "$audit" final_makefile_blob)" \
        == "$PIN_FFMPEG_CRYPTO_BUILD_MAKEFILE_BLOB" \
      && "$(pinned_ge_state_value "$audit" crypto_enable_count)" == 1 \
      && "$(pinned_ge_state_value "$audit" application)" == passed ]] \
    || pinned_ge_fail "FFmpeg crypto-build audit facts are inconsistent" || return 1

  [[ "$(pinned_ge_state_value "$state_file" ffmpeg_crypto_build_origin)" \
        == "$origin" \
      && "$(pinned_ge_state_value "$state_file" \
        ffmpeg_crypto_build_patch_sha256)" == "$patch_sha" \
      && "$(pinned_ge_state_value "$state_file" \
        ffmpeg_crypto_build_series_sha256)" \
        == "$PIN_FFMPEG_CRYPTO_BUILD_SERIES_SHA256" \
      && "$(pinned_ge_state_value "$state_file" \
        ffmpeg_crypto_build_series_digest)" == "$series_digest" \
      && "$(pinned_ge_state_value "$state_file" \
        ffmpeg_crypto_build_audit_sha256)" == "$(pinned_ge_sha256 "$audit")" \
      && "$(pinned_ge_state_value "$state_file" \
        ffmpeg_crypto_build_makefile_blob)" == "$PIN_FFMPEG_CRYPTO_BUILD_MAKEFILE_BLOB" ]] \
    || pinned_ge_fail "prepared-state FFmpeg crypto-build provenance is inconsistent" \
    || return 1
)

# SE4-P20 on GE-Proton11-19 (PIN_FFMPEG_CRYPTO_MODULE=absent): the prepared Makefile.in is the pinned final blob; peeling the
# FFmpeg modules in reverse order on a scratch copy (its own throwaway repository) gives each pinned intermediate blob and, at
# the end, GE's own Makefile.in (PIN_MAKEFILE_IN_BLOB); GE's protocol set is the pinned one; no crypto-build audit exists; the
# prepared state records ffmpeg_crypto_module=absent (and the GE extra protocols, when pinned) and no crypto-build key.
pinned_ge_require_prepared_ge_ffmpeg_crypto_provenance() (
  set -euo pipefail

  local source="$1"
  local state_dir="$2"
  local state_file chain_dir patch expected
  local -a scratch_dirs=() peel=()
  trap 'rm -rf -- ${scratch_dirs[@]+"${scratch_dirs[@]}"}' EXIT

  source="$(realpath -e -- "$source")"
  state_dir="$(realpath -e -- "$state_dir")"
  state_file="$state_dir/prepared-source.tsv"
  [[ -f "$state_file" && ! -L "$state_file" ]] \
    || pinned_ge_fail "prepared-state record is absent or unsafe: $state_file" || return 1
  [[ ! -e "$state_dir/ffmpeg-crypto-build-audit.tsv" && ! -L "$state_dir/ffmpeg-crypto-build-audit.tsv" ]] \
    || pinned_ge_fail "an FFmpeg crypto-build audit exists, but the pin applies no crypto build module" || return 1
  [[ "$(pinned_ge_git -C "$source" hash-object --no-filters -- Makefile.in)" == "$(pinned_ge_final_makefile_blob)" ]] \
    || pinned_ge_fail "FFmpeg final Makefile differs from its pin" || return 1
  pinned_ge_require_ge_ffmpeg_protocols "$source/Makefile.in" || return 1
  chain_dir="$(mktemp -d "${TMPDIR:-/tmp}/ffmpeg-makefile-chain.XXXXXX")"
  scratch_dirs+=("$chain_dir")
  pinned_ge_git -C "$chain_dir" init --quiet || return 1
  cp -- "$source/Makefile.in" "$chain_dir/Makefile.in"
  # Reverse application order: each module's preimage is the previous module's pinned postimage, the first one's GE's blob.
  if [[ -n "${PIN_FFMPEG_AAC_PARSER_PATCH_SHA256:-}" ]]; then
    peel+=("$(pinned_ge_aac_parser_build_patch)" "${PIN_FFMPEG_MPEGVIDEO_MAKEFILE_BLOB:-}")
  fi
  if [[ -n "${PIN_FFMPEG_MPEGVIDEO_PATCH_SHA256:-}" ]]; then
    peel+=("$(pinned_ge_mpegvideo_build_patch)" "${PIN_FFMPEG_DAV1D_MAKEFILE_BLOB:-$PIN_MAKEFILE_IN_BLOB}")
  fi
  if [[ -n "${PIN_FFMPEG_DAV1D_PATCH_SHA256:-}" ]]; then
    peel+=("$(pinned_ge_dav1d_build_patch)" "$PIN_MAKEFILE_IN_BLOB")
  fi
  set -- ${peel[@]+"${peel[@]}"}
  while (($#)); do
    patch="$1" expected="$2"
    shift 2
    pinned_ge_git -C "$chain_dir" apply --reverse --whitespace=error-all -- "$patch" \
      || pinned_ge_fail "FFmpeg build module cannot be peeled from the prepared Makefile: $patch" || return 1
    [[ "$(pinned_ge_git -C "$chain_dir" hash-object --no-filters -- Makefile.in)" == "$expected" ]] \
      || pinned_ge_fail "Makefile without $(basename -- "$patch") differs from its pinned preimage" || return 1
  done
  [[ "$(pinned_ge_git -C "$chain_dir" hash-object --no-filters -- Makefile.in)" == "$PIN_MAKEFILE_IN_BLOB" ]] \
    || pinned_ge_fail "the FFmpeg module chain does not peel back to GE's Makefile.in" || return 1
  [[ "$(pinned_ge_state_value "$state_file" ffmpeg_crypto_module)" == absent \
      && "$(grep -c -P '^ffmpeg_crypto_build_' "$state_file" || true)" == 0 ]] \
    || pinned_ge_fail "prepared-state FFmpeg crypto-module provenance is inconsistent" || return 1
  if [[ -n "${PIN_FFMPEG_GE_EXTRA_PROTOCOLS:-}" ]]; then
    [[ "$(pinned_ge_state_value "$state_file" ffmpeg_ge_extra_protocols)" == "$PIN_FFMPEG_GE_EXTRA_PROTOCOLS" ]] \
      || pinned_ge_fail "prepared-state FFmpeg GE extra protocols differ from the pin" || return 1
  else
    [[ "$(grep -c -P '^ffmpeg_ge_extra_protocols\t' "$state_file" || true)" == 0 ]] \
      || pinned_ge_fail "prepared state records GE extra FFmpeg protocols the pin does not declare" || return 1
  fi
)

pinned_ge_patch_overlap_manifest_path() {
  local manifest

  [[ "${PINNED_GE_HAS_PATCH_OVERLAP:-0}" == 1 ]] \
    || pinned_ge_fail "selected pin has no reviewed GE patch-overlap manifest" \
    || return 1
  manifest="$(realpath -e -- \
    "$PINNED_GE_ROOT/$PIN_GE_PATCH_OVERLAP_MANIFEST")" \
    || pinned_ge_fail "GE patch-overlap manifest is absent" || return 1
  [[ "$manifest" == "$PINNED_GE_ROOT/config/"* \
      && -f "$manifest" && ! -L "$manifest" ]] \
    || pinned_ge_fail \
      "GE patch-overlap manifest is not a regular project config file" \
    || return 1
  [[ "$(pinned_ge_sha256 "$manifest")" \
      == "$PIN_GE_PATCH_OVERLAP_MANIFEST_SHA256" ]] \
    || pinned_ge_fail "GE patch-overlap manifest differs from its pinned digest" \
    || return 1
  printf '%s\n' "$manifest"
}

pinned_ge_patch_overlap_records() {
  local manifest="$1"
  local kind field1 field2 field3 field4 extra line_number=0
  local version_count=0 policy_count=0 source_count=0 component_path_count=0
  local component_commit_count=0 parent_commit_count=0 target_path_count=0
  local parent_blob_count=0 effective_blob_count=0 effective_sha_count=0
  local declared_base_count=0 declared_intermediate_count=0
  local declared_target_count=0 declared_sha_count=0
  local residual_additions_count=0 residual_deletions_count=0
  local residual_diff_count=0 residual_class_count=0 residual_disposition_count=0
  local skip_count=0 skip_records=""

  [[ -f "$manifest" && ! -L "$manifest" ]] \
    || pinned_ge_fail "GE patch-overlap manifest is absent or unsafe: $manifest" \
    || return 1
  while IFS=$'\t' read -r kind field1 field2 field3 field4 extra \
      || [[ -n "$kind$field1$field2$field3$field4$extra" ]]; do
    line_number=$((line_number + 1))
    [[ -z "$extra" ]] \
      || pinned_ge_fail \
        "GE patch-overlap manifest line $line_number has extra fields" \
      || return 1
    case "$kind" in
      ge_patch_overlap_manifest_version)
        [[ "$field1" == 1 && -z "$field2$field3$field4" ]] \
          || pinned_ge_fail "invalid GE patch-overlap manifest version" \
          || return 1
        version_count=$((version_count + 1))
        ;;
      policy)
        [[ "$field1" == stock-effective-exact-skip \
            && -z "$field2$field3$field4" ]] \
          || pinned_ge_fail "GE patch-overlap policy is unreviewed" \
          || return 1
        policy_count=$((policy_count + 1))
        ;;
      source_commit)
        [[ "$field1" == "$PIN_SOURCE_COMMIT" && -z "$field2$field3$field4" ]] \
          || pinned_ge_fail "GE patch-overlap manifest is pinned to another source" \
          || return 1
        source_count=$((source_count + 1))
        ;;
      component_path)
        [[ "$field1" == protonfixes && -z "$field2$field3$field4" ]] \
          || pinned_ge_fail "GE patch-overlap component is not protonfixes" \
          || return 1
        component_path_count=$((component_path_count + 1))
        ;;
      component_commit)
        [[ "$field1" == 8a3be121ece070ff8b043e46a502ee25e48a5f5b \
            && -z "$field2$field3$field4" ]] \
          || pinned_ge_fail "GE patch-overlap component commit is unreviewed" \
          || return 1
        component_commit_count=$((component_commit_count + 1))
        ;;
      component_parent_commit)
        [[ "$field1" == c43c368d83120cc1bcc1f1df52c094f75af5744c \
            && -z "$field2$field3$field4" ]] \
          || pinned_ge_fail "GE patch-overlap parent commit is unreviewed" \
          || return 1
        parent_commit_count=$((parent_commit_count + 1))
        ;;
      target_path)
        [[ "$field1" == upscalers.py && -z "$field2$field3$field4" ]] \
          || pinned_ge_fail "GE patch-overlap target path is unreviewed" \
          || return 1
        target_path_count=$((target_path_count + 1))
        ;;
      component_parent_target_blob)
        [[ "$field1" == 0e381338f9d882ebf54c80d1294a6f66508e81ad \
            && -z "$field2$field3$field4" ]] \
          || pinned_ge_fail "GE patch-overlap parent blob is unreviewed" \
          || return 1
        parent_blob_count=$((parent_blob_count + 1))
        ;;
      effective_target_blob)
        [[ "$field1" == f45515c6ca43b072800e9320ab64facffbf5d8cb \
            && -z "$field2$field3$field4" ]] \
          || pinned_ge_fail "GE patch-overlap effective blob is unreviewed" \
          || return 1
        effective_blob_count=$((effective_blob_count + 1))
        ;;
      effective_target_sha256)
        [[ "$field1" \
              == 3380cea841b3a52de9fdfe151631e1c24b7ec9707d7d77fb0eea68d42aa6140c \
            && -z "$field2$field3$field4" ]] \
          || pinned_ge_fail "GE patch-overlap effective SHA-256 is unreviewed" \
          || return 1
        effective_sha_count=$((effective_sha_count + 1))
        ;;
      declared_series_base_blob)
        [[ "$field1" == ab17ebd80e1ca486e5f68f5a2893a55f58e51628 \
            && -z "$field2$field3$field4" ]] \
          || pinned_ge_fail "GE patch-overlap declared base blob is unreviewed" \
          || return 1
        declared_base_count=$((declared_base_count + 1))
        ;;
      declared_series_intermediate_blob)
        [[ "$field1" == 06f551ae5c8786f864840997f3c45ad1d4dd3664 \
            && -z "$field2$field3$field4" ]] \
          || pinned_ge_fail \
            "GE patch-overlap declared intermediate blob is unreviewed" \
          || return 1
        declared_intermediate_count=$((declared_intermediate_count + 1))
        ;;
      declared_series_target_blob)
        [[ "$field1" == 9109c992ffa2471f894c5ec96c0d9c000332f089 \
            && -z "$field2$field3$field4" ]] \
          || pinned_ge_fail "GE patch-overlap declared target blob is unreviewed" \
          || return 1
        declared_target_count=$((declared_target_count + 1))
        ;;
      declared_series_target_sha256)
        [[ "$field1" \
              == 76a775782ce00a12559606fbfea1a9fb38811a702f8ab36b8890de3d63c1a5bf \
            && -z "$field2$field3$field4" ]] \
          || pinned_ge_fail "GE patch-overlap declared target SHA-256 is unreviewed" \
          || return 1
        declared_sha_count=$((declared_sha_count + 1))
        ;;
      residual_additions)
        [[ "$field1" == 11 && -z "$field2$field3$field4" ]] \
          || pinned_ge_fail "GE patch-overlap residual additions are unreviewed" \
          || return 1
        residual_additions_count=$((residual_additions_count + 1))
        ;;
      residual_deletions)
        [[ "$field1" == 11 && -z "$field2$field3$field4" ]] \
          || pinned_ge_fail "GE patch-overlap residual deletions are unreviewed" \
          || return 1
        residual_deletions_count=$((residual_deletions_count + 1))
        ;;
      residual_diff_sha256)
        [[ "$field1" \
              == 7470f008c5aab82db3c31dabfeb702faf4e8f60e31c47fcbf622a58e7ed14f5d \
            && -z "$field2$field3$field4" ]] \
          || pinned_ge_fail "GE patch-overlap residual diff is unreviewed" \
          || return 1
        residual_diff_count=$((residual_diff_count + 1))
        ;;
      residual_class)
        [[ "$field1" == exception-logging-only \
            && -z "$field2$field3$field4" ]] \
          || pinned_ge_fail "GE patch-overlap residual class is unreviewed" \
          || return 1
        residual_class_count=$((residual_class_count + 1))
        ;;
      residual_disposition)
        [[ "$field1" == logging-static-typing-only-not-applied \
            && -z "$field2$field3$field4" ]] \
          || pinned_ge_fail "GE patch-overlap residual disposition is unreviewed" \
          || return 1
        residual_disposition_count=$((residual_disposition_count + 1))
        ;;
      skip)
        [[ "$field1" == patches/protonfixes/*.patch \
            && "$field2" =~ ^[0-9a-f]{64}$ \
            && "$field3" =~ ^[0-9]+$ && "$field4" =~ ^[0-9]+$ ]] \
          || pinned_ge_fail \
            "invalid GE patch-overlap skip record on line $line_number" \
          || return 1
        skip_records+="${field1}"$'\t'"${field2}"$'\t'"${field3}"$'\t'"${field4}"$'\n'
        skip_count=$((skip_count + 1))
        ;;
      *)
        pinned_ge_fail \
          "unknown GE patch-overlap manifest key on line $line_number: $kind"
        return 1
        ;;
    esac
  done <"$manifest"

  [[ "$PIN_SOURCE_COMMIT" == bb1caad333b08cf87d49d0f794a538502d992eae \
      && "$version_count" == 1 && "$policy_count" == 1 \
      && "$source_count" == 1 \
      && "$component_path_count" == 1 && "$component_commit_count" == 1 \
      && "$parent_commit_count" == 1 && "$target_path_count" == 1 \
      && "$parent_blob_count" == 1 && "$effective_blob_count" == 1 \
      && "$effective_sha_count" == 1 && "$declared_base_count" == 1 \
      && "$declared_intermediate_count" == 1 \
      && "$declared_target_count" == 1 && "$declared_sha_count" == 1 \
      && "$residual_additions_count" == 1 \
      && "$residual_deletions_count" == 1 \
      && "$residual_diff_count" == 1 && "$residual_class_count" == 1 \
      && "$residual_disposition_count" == 1 \
      && "$skip_count" == 2 ]] \
    || pinned_ge_fail \
      "GE patch-overlap manifest is incomplete, duplicated, or outside bb1caad3" \
    || return 1
  [[ "${skip_records%$'\n'}" == \
      $'patches/protonfixes/0001-upscalers-add-optiscaler-downloader.patch\t1a72d6f3d97e890719bf47f9d3b979392b2773d1df25bb025c3ce3d4d454effd\t206\t3\npatches/protonfixes/0002-upscalers-control-ffx4-version-through-fsr4-version-.patch\t7905d65d2d825fe4caaf9f525f7826ba29b83a3d15e0322ec07bcd5d80edc827\t8\t4' ]] \
    || pinned_ge_fail \
      "GE patch-overlap manifest is not the exact reviewed two-patch exception" \
    || return 1
  printf '%s' "$skip_records"
}

pinned_ge_require_prepared_patch_overlap_provenance() (
  set -euo pipefail

  local source="$1" state_dir="$2"
  local state_file audit manifest component target parent patch_records
  local patch_path patch_sha additions deletions numstat actual_add actual_del
  local actual_path extra manifest_skip audit_skip expected_patch_paths
  local actual_patch_paths

  [[ "${PINNED_GE_HAS_PATCH_OVERLAP:-0}" == 1 ]] \
    || pinned_ge_fail "patch-overlap provenance requested for a pin without it" \
    || return 1
  source="$(realpath -e -- "$source")"
  state_dir="$(realpath -e -- "$state_dir")"
  state_file="$state_dir/prepared-source.tsv"
  audit="$state_dir/ge-patch-overlap-audit.tsv"
  manifest="$(pinned_ge_patch_overlap_manifest_path)"
  patch_records="$(pinned_ge_patch_overlap_records "$manifest")"
  component="$source/$(pinned_ge_state_value "$manifest" component_path)"
  target="$(pinned_ge_state_value "$manifest" target_path)"
  parent="$(pinned_ge_state_value "$manifest" component_parent_commit)"
  expected_patch_paths="$(printf '%s\n' "$patch_records" | cut -f1)"
  actual_patch_paths="$(
    find "$source/patches/protonfixes" -maxdepth 1 -type f \
      -name '*.patch' -print \
      | sed "s|^$source/||" \
      | LC_ALL=C sort
  )"

  [[ -f "$state_file" && ! -L "$state_file" \
      && -f "$audit" && ! -L "$audit" ]] \
    || pinned_ge_fail "prepared GE patch-overlap evidence is absent or unsafe" \
    || return 1
  [[ "$actual_patch_paths" == "$expected_patch_paths" ]] \
    || pinned_ge_fail \
      "prepared GE protonfixes patch directory differs from the reviewed pair" \
    || return 1
  [[ "$(pinned_ge_git -C "$source" rev-parse HEAD)" == "$PIN_SOURCE_COMMIT" \
      && "$(pinned_ge_git -C "$source" rev-parse HEAD:protonfixes)" \
        == "$(pinned_ge_state_value "$manifest" component_commit)" ]] \
    || pinned_ge_fail "prepared root no longer has the reviewed protonfixes gitlink" \
    || return 1
  [[ "$(pinned_ge_git -C "$component" rev-parse HEAD)" \
        == "$(pinned_ge_state_value "$manifest" component_commit)" \
      && "$(pinned_ge_git -C "$component" rev-parse HEAD^)" == "$parent" \
      && "$(pinned_ge_git -C "$component" rev-parse "HEAD:$target")" \
        == "$(pinned_ge_state_value "$manifest" effective_target_blob)" \
      && "$(pinned_ge_git -C "$component" rev-parse "$parent:$target")" \
        == "$(pinned_ge_state_value "$manifest" component_parent_target_blob)" \
      && "$(pinned_ge_git -C "$component" hash-object --no-filters -- "$target")" \
        == "$(pinned_ge_state_value "$manifest" effective_target_blob)" \
      && "$(pinned_ge_sha256 "$component/$target")" \
        == "$(pinned_ge_state_value "$manifest" effective_target_sha256)" \
      && -z "$(pinned_ge_git -C "$component" \
        status --porcelain --untracked-files=all)" ]] \
    || pinned_ge_fail "prepared protonfixes differs from the reviewed overlap result" \
    || return 1
  [[ "$(pinned_ge_git -C "$component" diff --name-only "$parent..HEAD")" \
      == "$target" ]] \
    || pinned_ge_fail "reviewed protonfixes integration commit changed extra paths" \
    || return 1

  while IFS=$'\t' read -r patch_path patch_sha additions deletions; do
    [[ -f "$source/$patch_path" && ! -L "$source/$patch_path" \
        && "$(pinned_ge_sha256 "$source/$patch_path")" == "$patch_sha" ]] \
      || pinned_ge_fail "reviewed GE overlap patch changed: $patch_path" \
      || return 1
    numstat="$(pinned_ge_git -C "$source" apply --numstat -- \
      "$source/$patch_path")" \
      || pinned_ge_fail "could not parse reviewed GE overlap patch: $patch_path" \
      || return 1
    IFS=$'\t' read -r actual_add actual_del actual_path extra <<<"$numstat"
    [[ "$actual_add" == "$additions" && "$actual_del" == "$deletions" \
        && "$actual_path" == "$target" && -z "$extra" \
        && "$(wc -l <<<"$numstat")" == 1 ]] \
      || pinned_ge_fail "reviewed GE overlap patch scope changed: $patch_path" \
      || return 1
  done <<<"$patch_records"

  awk -F '\t' '
    BEGIN {
      unique["ge_patch_overlap_audit_version"] = 1
      unique["policy"] = 1
      unique["source_commit"] = 1
      unique["manifest_sha256"] = 1
      unique["component_path"] = 1
      unique["component_commit"] = 1
      unique["component_parent_commit"] = 1
      unique["target_path"] = 1
      unique["component_parent_target_blob"] = 1
      unique["effective_target_blob"] = 1
      unique["effective_target_sha256"] = 1
      unique["declared_series_base_blob"] = 1
      unique["declared_series_intermediate_blob"] = 1
      unique["declared_series_target_blob"] = 1
      unique["declared_series_target_sha256"] = 1
      unique["component_delta_paths"] = 1
      unique["residual_class"] = 1
      unique["residual_additions"] = 1
      unique["residual_deletions"] = 1
      unique["residual_diff_sha256"] = 1
      unique["declared_series_reconstruction"] = 1
      unique["python_parse"] = 1
      unique["source_change"] = 1
      unique["overlap_validation"] = 1
    }
    $1 == "skipped_patch" {
      if (NF != 6) bad = 1
      skipped++
      next
    }
    {
      if (!($1 in unique) || NF != 2 || seen[$1]++) bad = 1
    }
    END {
      if (skipped != 2) bad = 1
      for (key in unique) if (seen[key] != 1) bad = 1
      exit bad
    }
  ' "$audit" \
    || pinned_ge_fail "GE patch-overlap audit has an unexpected schema" \
    || return 1
  [[ "$(pinned_ge_state_value "$audit" ge_patch_overlap_audit_version)" == 1 \
      && "$(pinned_ge_state_value "$audit" policy)" \
        == stock-effective-exact-skip \
      && "$(pinned_ge_state_value "$audit" source_commit)" == "$PIN_SOURCE_COMMIT" \
      && "$(pinned_ge_state_value "$audit" manifest_sha256)" \
        == "$PIN_GE_PATCH_OVERLAP_MANIFEST_SHA256" \
      && "$(pinned_ge_state_value "$audit" component_path)" == protonfixes \
      && "$(pinned_ge_state_value "$audit" component_commit)" \
        == "$(pinned_ge_state_value "$manifest" component_commit)" \
      && "$(pinned_ge_state_value "$audit" component_parent_commit)" == "$parent" \
      && "$(pinned_ge_state_value "$audit" target_path)" == "$target" \
      && "$(pinned_ge_state_value "$audit" component_parent_target_blob)" \
        == "$(pinned_ge_state_value "$manifest" component_parent_target_blob)" \
      && "$(pinned_ge_state_value "$audit" effective_target_blob)" \
        == "$(pinned_ge_state_value "$manifest" effective_target_blob)" \
      && "$(pinned_ge_state_value "$audit" effective_target_sha256)" \
        == "$(pinned_ge_state_value "$manifest" effective_target_sha256)" \
      && "$(pinned_ge_state_value "$audit" declared_series_base_blob)" \
        == "$(pinned_ge_state_value "$manifest" declared_series_base_blob)" \
      && "$(pinned_ge_state_value "$audit" declared_series_intermediate_blob)" \
        == "$(pinned_ge_state_value "$manifest" \
          declared_series_intermediate_blob)" \
      && "$(pinned_ge_state_value "$audit" declared_series_target_blob)" \
        == "$(pinned_ge_state_value "$manifest" declared_series_target_blob)" \
      && "$(pinned_ge_state_value "$audit" declared_series_target_sha256)" \
        == "$(pinned_ge_state_value "$manifest" \
          declared_series_target_sha256)" \
      && "$(pinned_ge_state_value "$audit" component_delta_paths)" == "$target" \
      && "$(pinned_ge_state_value "$audit" residual_class)" \
        == exception-logging-only \
      && "$(pinned_ge_state_value "$audit" residual_additions)" \
        == "$(pinned_ge_state_value "$manifest" residual_additions)" \
      && "$(pinned_ge_state_value "$audit" residual_deletions)" \
        == "$(pinned_ge_state_value "$manifest" residual_deletions)" \
      && "$(pinned_ge_state_value "$audit" residual_diff_sha256)" \
        == "$(pinned_ge_state_value "$manifest" residual_diff_sha256)" \
      && "$(pinned_ge_state_value "$audit" declared_series_reconstruction)" \
        == passed \
      && "$(pinned_ge_state_value "$audit" python_parse)" == passed \
      && "$(pinned_ge_state_value "$audit" source_change)" == none \
      && "$(pinned_ge_state_value "$audit" overlap_validation)" == passed ]] \
    || pinned_ge_fail "GE patch-overlap audit facts are inconsistent" \
    || return 1
  manifest_skip="$(printf '%s\n' "$patch_records" \
    | awk -F '\t' '{print $1 "\t" $2 "\t" $3 "\t" $4 "\tstock-effective-skip"}')"
  audit_skip="$(awk -F '\t' '$1 == "skipped_patch" {
    print $2 "\t" $3 "\t" $4 "\t" $5 "\t" $6
  }' "$audit")"
  [[ "$audit_skip" == "$manifest_skip" \
      && "$(pinned_ge_state_value "$state_file" ge_patch_overlap_mode)" \
        == stock-effective-exact-skip \
      && "$(pinned_ge_state_value "$state_file" \
        ge_patch_overlap_manifest_sha256)" \
        == "$PIN_GE_PATCH_OVERLAP_MANIFEST_SHA256" \
      && "$(pinned_ge_state_value "$state_file" \
        ge_patch_overlap_audit_sha256)" == "$(pinned_ge_sha256 "$audit")" \
      && "$(pinned_ge_state_value "$state_file" \
        ge_patch_overlap_component_commit)" \
        == "$(pinned_ge_state_value "$manifest" component_commit)" \
      && "$(pinned_ge_state_value "$state_file" \
        ge_patch_overlap_target_blob)" \
        == "$(pinned_ge_state_value "$manifest" effective_target_blob)" \
      && "$(pinned_ge_state_value "$state_file" \
        ge_patch_overlap_declared_target_blob)" \
        == "$(pinned_ge_state_value "$manifest" declared_series_target_blob)" \
      && "$(pinned_ge_state_value "$state_file" \
        ge_patch_overlap_residual_diff_sha256)" \
        == "$(pinned_ge_state_value "$manifest" residual_diff_sha256)" ]] \
    || pinned_ge_fail "prepared-state GE patch-overlap provenance is inconsistent" \
    || return 1
)

pinned_ge_build_contrib_manifest_path() {
  local manifest

  manifest="$(realpath -e -- \
    "$PINNED_GE_ROOT/$PIN_BUILD_CONTRIB_MANIFEST")" \
    || pinned_ge_fail "build-contrib manifest is absent" || return 1
  [[ "$manifest" == "$PINNED_GE_ROOT/config/"* \
      && -f "$manifest" && ! -L "$manifest" ]] \
    || pinned_ge_fail \
      "build-contrib manifest is not a regular project config file" \
    || return 1
  [[ "$(pinned_ge_sha256 "$manifest")" == "$PIN_BUILD_CONTRIB_MANIFEST_SHA256" ]] \
    || pinned_ge_fail "build-contrib manifest differs from its pinned digest" \
    || return 1
  printf '%s\n' "$manifest"
}

pinned_ge_build_contrib_records() {
  local manifest="$1"
  local include_urls="${2:-0}"
  local key value mode size sha extra line_number=0
  local version="" version_count=0 source_count=0 entry_count=0 fetch_count=0
  local path
  local -a paths=()
  declare -A seen=() entry_mode=() entry_size=() entry_sha=() fetch_url=()

  [[ -f "$manifest" && ! -L "$manifest" ]] \
    || pinned_ge_fail "build-contrib manifest is absent or unsafe: $manifest" \
    || return 1
  [[ "$include_urls" == 0 || "$include_urls" == 1 ]] \
    || pinned_ge_fail "invalid build-contrib record mode" || return 1
  while IFS=$'\t' read -r key value mode size sha extra \
      || [[ -n "$key$value$mode$size$sha$extra" ]]; do
    line_number=$((line_number + 1))
    [[ -n "$key$value$mode$size$sha$extra" ]] || continue
    if [[ "$key" == \#* ]]; then
      [[ -z "$value$mode$size$sha$extra" ]] \
        || pinned_ge_fail \
          "build-contrib manifest comment on line $line_number contains tabs" \
        || return 1
      continue
    fi
    [[ -z "$extra" ]] \
      || pinned_ge_fail "build-contrib manifest line $line_number has extra fields" \
      || return 1
    case "$key" in
      build_contrib_manifest_version)
        [[ -z "$mode$size$sha" && ( "$value" == 2 || "$value" == 3 ) ]] \
          || pinned_ge_fail "invalid build-contrib manifest version" || return 1
        version="$value"
        version_count=$((version_count + 1))
        ;;
      source_commit)
        [[ -z "$mode$size$sha" && "$value" == "$PIN_SOURCE_COMMIT" ]] \
          || pinned_ge_fail "build-contrib manifest is pinned to another source" \
          || return 1
        source_count=$((source_count + 1))
        ;;
      entry)
        [[ -n "$value" && "$mode" == 0644 && "$size" =~ ^[1-9][0-9]*$ \
            && "$sha" =~ ^[0-9a-f]{64}$ ]] \
          || pinned_ge_fail "invalid build-contrib entry on line $line_number" \
          || return 1
        case "$value" in
          /*|../*|*/../*|*/..|..|*[$'\n\t']*)
            pinned_ge_fail "unsafe build-contrib path: $value" || return 1 ;;
          contrib/*) ;;
          *) pinned_ge_fail "build-contrib path is outside contrib/: $value" \
            || return 1 ;;
        esac
        [[ -z "${seen[$value]+present}" ]] \
          || pinned_ge_fail "duplicate build-contrib path: $value" || return 1
        seen["$value"]=1
        paths+=("$value")
        entry_mode["$value"]="$mode"
        entry_size["$value"]="$size"
        entry_sha["$value"]="$sha"
        entry_count=$((entry_count + 1))
        ;;
      fetch)
        [[ -n "$value" && "$mode" =~ ^https://[^[:space:]]+$ \
            && -z "$size$sha" ]] \
          || pinned_ge_fail \
            "invalid build-contrib fetch record on line $line_number" \
          || return 1
        case "$value" in
          /*|../*|*/../*|*/..|..|*[$'\n\t']*)
            pinned_ge_fail "unsafe build-contrib fetch path: $value" \
              || return 1 ;;
          contrib/*) ;;
          *) pinned_ge_fail \
              "build-contrib fetch path is outside contrib/: $value" \
              || return 1 ;;
        esac
        [[ -z "${fetch_url[$value]+present}" ]] \
          || pinned_ge_fail "duplicate build-contrib fetch path: $value" \
          || return 1
        fetch_url["$value"]="$mode"
        fetch_count=$((fetch_count + 1))
        ;;
      *)
        pinned_ge_fail "unknown build-contrib manifest key on line $line_number: $key"
        return 1
        ;;
    esac
  done <"$manifest"
  [[ "$version_count" == 1 && "$source_count" == 1 && "$entry_count" -gt 0 ]] \
    || pinned_ge_fail "build-contrib manifest has incomplete or duplicate metadata" \
    || return 1
  case "$version" in
    2)
      [[ "$fetch_count" == 0 ]] \
        || pinned_ge_fail \
          "build-contrib manifest version 2 cannot contain fetch records" \
        || return 1
      [[ "$include_urls" == 0 ]] \
        || pinned_ge_fail \
          "build-contrib manifest version 2 has no prefetch URLs" \
        || return 1
      ;;
    3)
      [[ "$fetch_count" == "$entry_count" ]] \
        || pinned_ge_fail \
          "build-contrib manifest version 3 requires one fetch record per entry" \
        || return 1
      for path in "${!fetch_url[@]}"; do
        [[ -n "${seen[$path]+present}" ]] \
          || pinned_ge_fail \
            "build-contrib fetch record has no matching entry: $path" \
          || return 1
      done
      ;;
    *)
      pinned_ge_fail "invalid build-contrib manifest version" || return 1
      ;;
  esac

  for path in "${paths[@]}"; do
    if [[ "$include_urls" == 1 ]]; then
      printf '%s\t%s\t%s\t%s\t%s\n' \
        "$path" "${entry_mode[$path]}" "${entry_size[$path]}" \
        "${entry_sha[$path]}" "${fetch_url[$path]}"
    else
      printf '%s\t%s\t%s\t%s\n' \
        "$path" "${entry_mode[$path]}" "${entry_size[$path]}" \
        "${entry_sha[$path]}"
    fi
  done
}

pinned_ge_build_contrib_entries() {
  pinned_ge_build_contrib_records "$1" 0
}

pinned_ge_build_contrib_fetch_entries() {
  pinned_ge_build_contrib_records "$1" 1
}

pinned_ge_require_complete_build_contrib() {
  local repo="$1"
  local manifest="$2"
  local entries_text entry path expected_mode expected_size expected_sha
  local actual_mode actual_size actual_sha
  local -a entries

  repo="$(realpath -e -- "$repo")" || return 1
  entries_text="$(pinned_ge_build_contrib_entries "$manifest")" || return 1
  entries=()
  mapfile -t entries <<<"$entries_text"
  for entry in "${entries[@]}"; do
    IFS=$'\t' read -r path expected_mode expected_size expected_sha <<<"$entry"
    [[ -f "$repo/$path" && ! -L "$repo/$path" ]] \
      || pinned_ge_fail \
        "complete regular build-contrib cache is required: $path" \
      || return 1
    actual_mode="$(stat -c '%a' -- "$repo/$path")"
    actual_size="$(stat -c '%s' -- "$repo/$path")"
    actual_sha="$(pinned_ge_sha256 "$repo/$path")"
    [[ "0$actual_mode" == "$expected_mode" \
        && "$actual_size" == "$expected_size" \
        && "$actual_sha" == "$expected_sha" ]] \
      || pinned_ge_fail "retained build-contrib cache entry changed: $path" \
      || return 1
  done
}

pinned_ge_emit_expected_build_makefile() {
  local source="$1"

  pinned_ge_require_safe_absolute_path "GE source path" "$source" || return 1
  printf '# Generated by: %s/configure.sh --build-name=%s --target-arch=x86_64 --container-engine=podman --proton-sdk-image=%s\n\n' \
    "$source" "$PIN_BUILD_NAME" "$PIN_STEAMRT_IMAGE"
  printf 'SRCDIR     := %s\n' "$source"
  printf 'BUILD_NAME := %s\n' "$PIN_BUILD_NAME"
  printf 'TARGET_ARCH := x86_64\n'
  printf 'INTERNAL_TOOL_NAME := %s\n' "$PIN_BUILD_NAME"
  printf 'STEAMRT_IMAGE := %s\n' "$PIN_STEAMRT_IMAGE"
  printf 'ROOTLESS_CONTAINER := 1\n'
  printf 'CONTAINER_ENGINE := podman\n'
  printf 'ENABLE_CCACHE := 1\n\n'
  printf 'include $(SRCDIR)/Makefile.in\n'
}

pinned_ge_validate_configured_build_makefile() (
  set -euo pipefail

  local source="$1"
  local build="$2"
  local makefile expected

  source="$(realpath -e -- "$source")"
  build="$(realpath -m -- "$build")"
  makefile="$build/Makefile"
  [[ -f "$makefile" && ! -L "$makefile" ]] \
    || pinned_ge_fail "configured build Makefile is absent or unsafe: $makefile" \
    || return 1
  expected="$(mktemp "${TMPDIR:-/tmp}/rtsp-ge-makefile.XXXXXX")"
  trap 'rm -f -- "$expected"' EXIT
  pinned_ge_emit_expected_build_makefile "$source" >"$expected"
  cmp -s -- "$expected" "$makefile" \
    || pinned_ge_fail \
      "configured build Makefile does not exactly match the pinned configure arguments" \
    || return 1
  printf '%s\t%s\n' "$(stat -c '%s' -- "$makefile")" \
    "$(pinned_ge_sha256 "$makefile")"
)

pinned_ge_write_configure_state() (
  set -euo pipefail

  local source="$1" build="$2" state_dir="$3" invocation="$4" origin="$5"
  local cache_home="$6" adoption_anchor_sha="${7:-none}"
  local configure_state prepared_state contrib_manifest root_digest makefile_record
  local makefile_size makefile_sha temp

  source="$(realpath -e -- "$source")"
  build="$(realpath -e -- "$build")"
  state_dir="$(realpath -e -- "$state_dir")"
  invocation="$(realpath -e -- "$invocation")"
  cache_home="$(realpath -e -- "$cache_home")"
  pinned_ge_require_safe_absolute_path "GE source path" "$source"
  pinned_ge_require_safe_absolute_path "GE build path" "$build"
  pinned_ge_require_safe_absolute_path "GE state path" "$state_dir"
  pinned_ge_require_safe_absolute_path "GE cache home" "$cache_home"
  configure_state="$state_dir/configure-state.tsv"
  prepared_state="$state_dir/prepared-source.tsv"
  case "$origin" in
    fresh-configure)
      [[ "$adoption_anchor_sha" == none ]] \
        || pinned_ge_fail "fresh configure state cannot carry an adoption anchor" \
        || return 1
      ;;
    adopted-retained-vodfix2)
      [[ "$adoption_anchor_sha" == "$PIN_RETAINED_RESUME_ANCHOR_MANIFEST_SHA256" ]] \
        || pinned_ge_fail "retained configure state lacks its exact adoption anchor" \
        || return 1
      pinned_ge_require_retained_resume_anchors \
        "$source" "$build" "$state_dir" "$cache_home" || return 1
      ;;
    *) pinned_ge_fail "invalid configure-state origin: $origin" || return 1 ;;
  esac
  [[ -f "$prepared_state" && ! -L "$prepared_state" \
      && -f "$invocation" && ! -L "$invocation" ]] \
    || pinned_ge_fail "configure-state inputs are absent or unsafe" || return 1
  [[ ! -e "$configure_state" && ! -L "$configure_state" ]] \
    || pinned_ge_fail "refusing to replace existing configure state: $configure_state" \
    || return 1

  contrib_manifest="$(pinned_ge_build_contrib_manifest_path)"
  root_digest="$(pinned_ge_repo_state_digest "$source" "$contrib_manifest")"
  [[ "$root_digest" == \
      "$(pinned_ge_state_value "$prepared_state" root_repo_state_sha256)" ]] \
    || pinned_ge_fail "source differs beyond the validated build-contrib cache" \
    || return 1
  makefile_record="$(pinned_ge_validate_configured_build_makefile "$source" "$build")"
  IFS=$'\t' read -r makefile_size makefile_sha <<<"$makefile_record"

  temp="$(mktemp "$state_dir/.configure-state.tsv.XXXXXX")"
  trap 'rm -f -- "$temp"' EXIT
  {
    printf 'configure_state_version\t3\n'
    printf 'origin\t%s\n' "$origin"
    printf 'pin_id\t%s\n' "$PIN_ID"
    printf 'source_commit\t%s\n' "$PIN_SOURCE_COMMIT"
    printf 'source_path\t%s\n' "$source"
    printf 'build_path\t%s\n' "$build"
    printf 'cache_home\t%s\n' "$cache_home"
    printf 'build_name\t%s\n' "$PIN_BUILD_NAME"
    printf 'target_arch\tx86_64\n'
    printf 'container_engine\tpodman\n'
    printf 'steamrt_image\t%s\n' "$PIN_STEAMRT_IMAGE"
    printf 'steamrt_image_id\t%s\n' "$PIN_STEAMRT_IMAGE_ID"
    printf 'configure_sha256\t%s\n' "$PIN_CONFIGURE_SHA256"
    printf 'makefile_in_sha256\t%s\n' "$PIN_MAKEFILE_IN_SHA256"
    printf 'generated_makefile_size\t%s\n' "$makefile_size"
    printf 'generated_makefile_sha256\t%s\n' "$makefile_sha"
    printf 'prepared_state_sha256\t%s\n' "$(pinned_ge_sha256 "$prepared_state")"
    printf 'build_invocation_sha256\t%s\n' "$(pinned_ge_sha256 "$invocation")"
    printf 'prepared_root_repo_state_sha256\t%s\n' "$root_digest"
    printf 'build_contrib_manifest_sha256\t%s\n' \
      "$PIN_BUILD_CONTRIB_MANIFEST_SHA256"
    printf 'adoption_anchor_manifest_sha256\t%s\n' "$adoption_anchor_sha"
  } >"$temp"
  chmod 0444 "$temp"
  mv -- "$temp" "$configure_state"
  trap - EXIT
  printf '%s\n' "$configure_state"
)

pinned_ge_require_configure_state() {
  local source="$1" build="$2" state_dir="$3" invocation="$4" cache_home="$5"
  local configure_state prepared_state origin makefile_record makefile_size makefile_sha
  local adoption_anchor_sha contrib_manifest

  source="$(realpath -e -- "$source")" || return 1
  build="$(realpath -e -- "$build")" || return 1
  state_dir="$(realpath -e -- "$state_dir")" || return 1
  invocation="$(realpath -e -- "$invocation")" || return 1
  cache_home="$(realpath -e -- "$cache_home")" || return 1
  pinned_ge_require_safe_absolute_path "GE source path" "$source" || return 1
  pinned_ge_require_safe_absolute_path "GE build path" "$build" || return 1
  pinned_ge_require_safe_absolute_path "GE state path" "$state_dir" || return 1
  pinned_ge_require_safe_absolute_path "GE cache home" "$cache_home" || return 1
  configure_state="$state_dir/configure-state.tsv"
  prepared_state="$state_dir/prepared-source.tsv"
  [[ -f "$configure_state" && ! -L "$configure_state" ]] \
    || pinned_ge_fail "verified configure state is absent: $configure_state" \
    || return 1
  origin="$(pinned_ge_state_value "$configure_state" origin)" || return 1
  adoption_anchor_sha="$(pinned_ge_state_value \
    "$configure_state" adoption_anchor_manifest_sha256)" || return 1
  case "$origin" in
    fresh-configure)
      [[ "$adoption_anchor_sha" == none ]] \
        || pinned_ge_fail "fresh configure state carries an adoption anchor" \
        || return 1
      ;;
    adopted-retained-vodfix2)
      [[ "$adoption_anchor_sha" == "$PIN_RETAINED_RESUME_ANCHOR_MANIFEST_SHA256" ]] \
        || pinned_ge_fail "retained configure state has the wrong adoption anchor" \
        || return 1
      contrib_manifest="$(pinned_ge_build_contrib_manifest_path)" || return 1
      pinned_ge_require_complete_build_contrib "$source" "$contrib_manifest" \
        || return 1
      ;;
    *) pinned_ge_fail "configure-state origin is invalid: $origin" || return 1 ;;
  esac

  while IFS=$'\t' read -r key expected; do
    [[ "$(pinned_ge_state_value "$configure_state" "$key")" == "$expected" ]] \
      || pinned_ge_fail "configure-state $key differs from the selected build" \
      || return 1
  done <<EOF
configure_state_version	3
pin_id	$PIN_ID
source_commit	$PIN_SOURCE_COMMIT
source_path	$source
build_path	$build
cache_home	$cache_home
build_name	$PIN_BUILD_NAME
target_arch	x86_64
container_engine	podman
steamrt_image	$PIN_STEAMRT_IMAGE
steamrt_image_id	$PIN_STEAMRT_IMAGE_ID
configure_sha256	$PIN_CONFIGURE_SHA256
makefile_in_sha256	$PIN_MAKEFILE_IN_SHA256
prepared_state_sha256	$(pinned_ge_sha256 "$prepared_state")
build_invocation_sha256	$(pinned_ge_sha256 "$invocation")
prepared_root_repo_state_sha256	$(pinned_ge_state_value "$prepared_state" root_repo_state_sha256)
build_contrib_manifest_sha256	$PIN_BUILD_CONTRIB_MANIFEST_SHA256
adoption_anchor_manifest_sha256	$adoption_anchor_sha
EOF

  makefile_record="$(pinned_ge_validate_configured_build_makefile "$source" "$build")" \
    || return 1
  IFS=$'\t' read -r makefile_size makefile_sha <<<"$makefile_record"
  [[ "$(pinned_ge_state_value "$configure_state" generated_makefile_size)" \
      == "$makefile_size" \
      && "$(pinned_ge_state_value "$configure_state" generated_makefile_sha256)" \
      == "$makefile_sha" ]] \
      || pinned_ge_fail "configured Makefile differs from its verified fingerprint" \
    || return 1
}

# Version 6 invocations repeat the prepared FFmpeg records. Never accept
# two missing values as a match. GE 11-19 enables the protocol itself.
pinned_ge_require_matching_ffmpeg_state() {
  local invocation="$1" prepared="$2" file key expected actual
  local IFS=' '
  local -a keys=(ffmpeg_security_fix_commits ffmpeg_security_series_sha256
    ffmpeg_security_series_digest ffmpeg_security_patch_audit_sha256
    ffmpeg_source_audit_sha256 ffmpeg_repo_state_sha256
    ffmpeg_security_magicyuv_blob ffmpeg_security_tls_version_blob)

  if pinned_ge_ffmpeg_crypto_module_absent; then
    keys+=(ffmpeg_crypto_module)
    [[ -z "${PIN_FFMPEG_GE_EXTRA_PROTOCOLS:-}" ]] || keys+=(ffmpeg_ge_extra_protocols)
  else
    keys+=(ffmpeg_crypto_build_origin ffmpeg_crypto_build_patch_sha256
      ffmpeg_crypto_build_series_sha256 ffmpeg_crypto_build_series_digest
      ffmpeg_crypto_build_audit_sha256 ffmpeg_crypto_build_makefile_blob)
  fi

  for file in "$prepared" "$invocation"; do
    [[ -f "$file" && ! -L "$file" ]] || pinned_ge_fail "invalid FFmpeg state file" || return 1
    awk -F '\t' -v keys="${keys[*]}" '
      BEGIN { n = split(keys, list, " "); for (i = 1; i <= n; i++) allowed[list[i]] = 1 }
      $1 in allowed { if (NF != 2 || $2 == "") exit 1; next }
      /^ffmpeg_crypto_build_/ || $1 == "ffmpeg_crypto_module" || $1 == "ffmpeg_ge_extra_protocols" { exit 1 }
    ' "$file" || pinned_ge_fail "unexpected or malformed FFmpeg provenance in $file" || return 1
  done
  for key in "${keys[@]}"; do
    expected="$(pinned_ge_state_value "$prepared" "$key")" || return 1
    actual="$(pinned_ge_state_value "$invocation" "$key")" || return 1
    [[ "$actual" == "$expected" ]] || pinned_ge_fail "FFmpeg invocation differs for $key" || return 1
    case "$key" in
      ffmpeg_crypto_module)
        [[ "$expected" == absent ]] || pinned_ge_fail "unexpected FFmpeg module marker" || return 1 ;;
      ffmpeg_ge_extra_protocols)
        [[ "$expected" == "$PIN_FFMPEG_GE_EXTRA_PROTOCOLS" ]] \
          || pinned_ge_fail "FFmpeg protocols differ from the pin" || return 1 ;;
    esac
  done
}

pinned_ge_require_resume_invocation() {
  local source="$1" build="$2" state_dir="$3" cache_home="$4"
  local invocation="$5" prepared_state="$6" jobs="$7" make_jobs="$8"
  local ninja_jobs="$9" product="${10}"
  local host_shell key expected version invocation_sha
  local pin_schema="${PIN_SCHEMA_VERSION:-4}"
  local retained_source retained_build retained_state retained_cache

  source="$(realpath -e -- "$source")" || return 1
  build="$(realpath -e -- "$build")" || return 1
  state_dir="$(realpath -e -- "$state_dir")" || return 1
  cache_home="$(realpath -e -- "$cache_home")" || return 1
  pinned_ge_require_safe_absolute_path "GE source path" "$source" || return 1
  pinned_ge_require_safe_absolute_path "GE build path" "$build" || return 1
  pinned_ge_require_safe_absolute_path "GE state path" "$state_dir" || return 1
  pinned_ge_require_safe_absolute_path "GE cache home" "$cache_home" || return 1
  [[ -f "$invocation" && ! -L "$invocation" \
      && -f "$prepared_state" && ! -L "$prepared_state" ]] \
    || pinned_ge_fail "resume invocation or prepared state is absent or unsafe" \
    || return 1
  version="$(pinned_ge_state_value "$invocation" build_invocation_version)" \
    || return 1
  if [[ "$pin_schema" == 5 && "$version" != 6 ]]; then
    pinned_ge_fail \
      "schema-5 security builds cannot adopt or resume a legacy invocation"
    return 1
  fi
  if [[ "$pin_schema" == 4 && "$version" == 6 ]]; then
    pinned_ge_fail "legacy schema-4 builds cannot consume a schema-6 invocation"
    return 1
  fi
  case "$version" in
    5|6)
      while IFS=$'\t' read -r key expected; do
        [[ "$(pinned_ge_state_value "$invocation" "$key")" == "$expected" ]] \
          || pinned_ge_fail "resume invocation $key differs from this request" \
          || return 1
      done <<EOF
source_path	$source
build_path	$build
state_path	$state_dir
cache_home	$cache_home
EOF
      ;;
    3)
      invocation_sha="$(pinned_ge_sha256 "$invocation")"
      retained_source="$(realpath -e -- \
        "$PINNED_GE_ROOT/$PIN_RETAINED_RESUME_SOURCE")" || return 1
      retained_build="$(realpath -e -- "$PIN_RETAINED_RESUME_BUILD")" || return 1
      retained_state="$(realpath -e -- \
        "$PINNED_GE_ROOT/$PIN_RETAINED_RESUME_STATE")" || return 1
      retained_cache="$(pinned_ge_resolve_retained_resume_cache)" || return 1
      [[ "$invocation_sha" == "$PIN_RETAINED_RESUME_INVOCATION_SHA256" \
          && "$source" == "$retained_source" \
          && "$build" == "$retained_build" \
          && "$state_dir" == "$retained_state" \
          && "$cache_home" == "$retained_cache" ]] \
        || pinned_ge_fail \
          "legacy invocation schema is accepted only for the exact retained vodfix2 interruption" \
        || return 1
      ;;
    *)
      pinned_ge_fail "unsupported resume invocation schema: $version"
      return 1
      ;;
  esac
  while IFS=$'\t' read -r key expected; do
    [[ "$(pinned_ge_state_value "$invocation" "$key")" == "$expected" ]] \
      || pinned_ge_fail "resume invocation $key differs from this request" \
      || return 1
  done <<EOF
pin_id	$PIN_ID
source_commit	$PIN_SOURCE_COMMIT
build_name	$PIN_BUILD_NAME
package_release	0
jobs	$jobs
global_jobs	$jobs
make_jobs	$make_jobs
ninja_jobs	$ninja_jobs
scheduler_product	$product
scheduler_policy	make-times-ninja-at-most-global
recursive_make_parallelism	jobserver
cargo_jobs_env	$ninja_jobs
cmake_jobs_env	$ninja_jobs
nix_build_cores_env	$ninja_jobs
ge_pre_rtsp_diff_check_status	$(pinned_ge_state_value "$prepared_state" ge_pre_rtsp_diff_check_status)
ge_pre_rtsp_diff_check_sha256	$(pinned_ge_state_value "$prepared_state" ge_pre_rtsp_diff_check_sha256)
ge_media_cleanup_manifest_sha256	$PIN_GE_MEDIA_CLEANUP_MANIFEST_SHA256
ge_media_cleanup_normalization_digest	$(pinned_ge_state_value "$prepared_state" ge_media_cleanup_normalization_digest)
ge_media_cleanup_audit_sha256	$(pinned_ge_state_value "$prepared_state" ge_media_cleanup_audit_sha256)
proton_launcher_patch_sha256	$(pinned_ge_state_value "$prepared_state" proton_launcher_patch_sha256)
rtsp_hook_order	$(pinned_ge_state_value "$prepared_state" rtsp_hook_order)
final_diff_check_baseline_match	$(pinned_ge_final_diff_check_match_value)
final_winegstreamer_external_references	0
without_nvidia_libs	$PIN_WITHOUT_NVIDIA_LIBS
without_vklayers	$PIN_WITHOUT_VKLAYERS
target	redist
steamrt_image	$PIN_STEAMRT_IMAGE
steam_install	disabled
publication	disabled
EOF
  if [[ "${PINNED_GE_HAS_PATCH_OVERLAP:-0}" == 1 ]]; then
    while IFS=$'\t' read -r key expected; do
      [[ "$(pinned_ge_state_value "$invocation" "$key")" == "$expected" ]] \
        || pinned_ge_fail "resume patch-overlap provenance differs for $key" \
        || return 1
    done <<EOF
ge_patch_overlap_mode	stock-effective-exact-skip
ge_patch_overlap_manifest_sha256	$PIN_GE_PATCH_OVERLAP_MANIFEST_SHA256
ge_patch_overlap_audit_sha256	$(pinned_ge_state_value "$prepared_state" ge_patch_overlap_audit_sha256)
ge_patch_overlap_component_commit	$(pinned_ge_state_value "$prepared_state" ge_patch_overlap_component_commit)
ge_patch_overlap_target_blob	$(pinned_ge_state_value "$prepared_state" ge_patch_overlap_target_blob)
ge_patch_overlap_declared_target_blob	$(pinned_ge_state_value "$prepared_state" ge_patch_overlap_declared_target_blob)
ge_patch_overlap_residual_diff_sha256	$(pinned_ge_state_value "$prepared_state" ge_patch_overlap_residual_diff_sha256)
EOF
  fi
  if [[ "$version" == 6 ]]; then
    pinned_ge_require_ffmpeg_playback_state "$invocation" || return 1
    pinned_ge_require_matching_ffmpeg_state "$invocation" "$prepared_state" || return 1
  fi
  if [[ "$version" == 5 || "$version" == 6 ]]; then
    [[ "$(pinned_ge_state_value "$invocation" steamrt_image_id)" \
        == "$PIN_STEAMRT_IMAGE_ID" ]] \
      || pinned_ge_fail "resume invocation used a different SteamRT image ID" \
      || return 1
  fi
  host_shell="$(pinned_ge_state_value "$invocation" host_make_shell)"
  pinned_ge_require_safe_absolute_path "recorded host Bash" "$host_shell" \
    || return 1
  [[ -x "$host_shell" ]] \
    || pinned_ge_fail "recorded resume host Bash is no longer executable" \
    || return 1
  if [[ "$version" == 3 && "$host_shell" != "$PIN_RETAINED_RESUME_HOST_SHELL" ]]; then
    pinned_ge_fail "legacy retained invocation used an unexpected host Bash"
    return 1
  fi
}

pinned_ge_require_resume_source_barrier() (
  set -euo pipefail

  local source="$1" build="$2" package origin synced dry_run

  source="$(realpath -e -- "$source")"
  build="$(realpath -e -- "$build")"
  pinned_ge_require_safe_absolute_path "GE source path" "$source"
  pinned_ge_require_safe_absolute_path "GE build path" "$build"
  dry_run="$(mktemp "${TMPDIR:-/tmp}/rtsp-ge-source-barrier.XXXXXX")"
  trap 'rm -f -- "$dry_run"' EXIT

  for package in libpcap xz; do
    origin="$source/$package"
    synced="$build/src-$package"
    [[ -d "$origin" && ! -L "$origin" && -d "$synced" && ! -L "$synced" ]] \
      || pinned_ge_fail "resume source barrier lacks $package source directories" \
      || return 1
    [[ ! -e "$origin/configure" && ! -L "$origin/configure" \
        && ! -e "$origin/build-aux/missing" && ! -L "$origin/build-aux/missing" ]] \
      || pinned_ge_fail "$package upstream pin unexpectedly contains generated Autoconf files" \
      || return 1
    [[ ! -e "$synced/configure" && ! -L "$synced/configure" \
        && ! -e "$synced/build-aux/missing" && ! -L "$synced/build-aux/missing" ]] \
      || pinned_ge_fail \
        "$package generated Autoconf files survived the resume all-source barrier" \
      || return 1
    : >"$dry_run"
    rsync --dry-run --filter=:C --exclude '*~' --exclude .git \
      --exclude compile_commands.json --info=name -Oarx --delete \
      "$origin/" "$synced" >"$dry_run" \
      || pinned_ge_fail "$package resume-barrier rsync verification failed" \
      || return 1
    if awk 'NF {found = 1} END {exit !found}' "$dry_run"; then
      sed -n '1,40p' "$dry_run" >&2
      pinned_ge_fail "$package source is still dirty after the resume all-source barrier"
      return 1
    fi
  done
)

pinned_ge_require_retained_resume_anchors() (
  set -euo pipefail

  local source="$1" build="$2" state_dir="$3" cache_home="$4"
  local invocation="$state_dir/build-invocation.tsv"
  local prepared_state="$state_dir/prepared-source.tsv"
  local manifest contrib_manifest log_file kind path size sha extra target
  local actual_size actual_sha
  local line_number=0 version_count=0 source_count=0 makefile_count=0
  local host_makefile_count=0 file_count=0 present_count=0 absent_count=0
  local retained_source retained_build retained_state retained_cache
  declare -A seen=()

  source="$(realpath -e -- "$source")"
  build="$(realpath -e -- "$build")"
  state_dir="$(realpath -e -- "$state_dir")"
  cache_home="$(realpath -e -- "$cache_home")"
  retained_source="$(realpath -e -- \
    "$PINNED_GE_ROOT/$PIN_RETAINED_RESUME_SOURCE")"
  retained_build="$(realpath -e -- "$PIN_RETAINED_RESUME_BUILD")"
  retained_state="$(realpath -e -- \
    "$PINNED_GE_ROOT/$PIN_RETAINED_RESUME_STATE")"
  retained_cache="$(pinned_ge_resolve_retained_resume_cache)"
  [[ "$source" == "$retained_source" && "$build" == "$retained_build" \
      && "$state_dir" == "$retained_state" && "$cache_home" == "$retained_cache" ]] \
    || pinned_ge_fail "adoption is restricted to the exact retained vodfix2 paths" \
    || return 1
  for pair in \
      "GE source path:$source" "GE build path:$build" \
      "GE state path:$state_dir" "GE cache home:$cache_home"; do
    pinned_ge_require_safe_absolute_path "${pair%%:*}" "${pair#*:}"
  done

  [[ -f "$invocation" && ! -L "$invocation" \
      && "$(pinned_ge_sha256 "$invocation")" \
        == "$PIN_RETAINED_RESUME_INVOCATION_SHA256" ]] \
    || pinned_ge_fail "retained vodfix2 invocation differs from its one-shot pin" \
    || return 1
  [[ -f "$prepared_state" && ! -L "$prepared_state" \
      && "$(pinned_ge_state_value "$prepared_state" source_path)" == "$source" ]] \
    || pinned_ge_fail "retained vodfix2 prepared state belongs to another source" \
    || return 1
  contrib_manifest="$(pinned_ge_build_contrib_manifest_path)" || return 1
  pinned_ge_require_complete_build_contrib "$source" "$contrib_manifest" \
    || return 1

  manifest="$(realpath -e -- \
    "$PINNED_GE_ROOT/$PIN_RETAINED_RESUME_ANCHOR_MANIFEST")"
  [[ "$manifest" == "$PINNED_GE_ROOT/config/"* \
      && -f "$manifest" && ! -L "$manifest" \
      && "$(pinned_ge_sha256 "$manifest")" \
        == "$PIN_RETAINED_RESUME_ANCHOR_MANIFEST_SHA256" ]] \
    || pinned_ge_fail "retained-resume anchor manifest is absent, unsafe, or changed" \
    || return 1

  while IFS=$'\t' read -r kind path size sha extra \
      || [[ -n "$kind$path$size$sha$extra" ]]; do
    line_number=$((line_number + 1))
    [[ -z "$extra" ]] \
      || pinned_ge_fail "retained-resume manifest line $line_number has extra fields" \
      || return 1
    case "$kind" in
      retained_resume_manifest_version)
        [[ "$path" == 1 && -z "$size$sha" ]] \
          || pinned_ge_fail "invalid retained-resume manifest version" || return 1
        version_count=$((version_count + 1))
        continue
        ;;
      source_commit)
        [[ "$path" == "$PIN_SOURCE_COMMIT" && -z "$size$sha" ]] \
          || pinned_ge_fail "retained-resume manifest is pinned to another source" \
          || return 1
        source_count=$((source_count + 1))
        continue
        ;;
      generated_makefile|host_shell_makefile|file)
        [[ "$size" =~ ^[1-9][0-9]*$ && "$sha" =~ ^[0-9a-f]{64}$ ]] \
          || pinned_ge_fail "invalid retained file anchor on line $line_number" \
          || return 1
        ;;
      present|absent)
        [[ -z "$size$sha" ]] \
          || pinned_ge_fail "invalid retained path anchor on line $line_number" \
          || return 1
        ;;
      *)
        pinned_ge_fail "unknown retained-resume manifest key on line $line_number: $kind"
        return 1
        ;;
    esac
    case "$path" in
      ''|/*|../*|*/../*|*/..|..|*[$'\n\t']*)
        pinned_ge_fail "unsafe retained-resume anchor path: $path" || return 1 ;;
    esac
    [[ -z "${seen[$path]+present}" ]] \
      || pinned_ge_fail "duplicate retained-resume anchor path: $path" || return 1
    seen["$path"]=1
    target="$build/$path"
    case "$kind" in
      generated_makefile|host_shell_makefile|file)
        [[ -f "$target" && ! -L "$target" ]] \
          || pinned_ge_fail "retained file anchor is absent or unsafe: $path" \
          || return 1
        actual_size="$(stat -c '%s' -- "$target")"
        actual_sha="$(pinned_ge_sha256 "$target")"
        [[ "$actual_size" == "$size" && "$actual_sha" == "$sha" ]] \
          || pinned_ge_fail "retained file anchor changed: $path" || return 1
        case "$kind" in
          generated_makefile) makefile_count=$((makefile_count + 1)) ;;
          host_shell_makefile) host_makefile_count=$((host_makefile_count + 1)) ;;
          file) file_count=$((file_count + 1)) ;;
        esac
        ;;
      present)
        [[ -f "$target" && ! -L "$target" ]] \
          || pinned_ge_fail "retained progress anchor is absent or unsafe: $path" \
          || return 1
        present_count=$((present_count + 1))
        ;;
      absent)
        [[ ! -e "$target" && ! -L "$target" ]] \
          || pinned_ge_fail "retained negative progress anchor now exists: $path" \
          || return 1
        absent_count=$((absent_count + 1))
        ;;
    esac
  done <"$manifest"
  [[ "$version_count" == 1 && "$source_count" == 1 \
      && "$makefile_count" == 1 && "$host_makefile_count" == 1 \
      && "$file_count" == 7 && "$present_count" == 14 \
      && "$absent_count" == 6 ]] \
    || pinned_ge_fail "retained-resume anchor manifest has an incomplete schema" \
    || return 1

  pinned_ge_validate_configured_build_makefile "$source" "$build" >/dev/null
  for path in obj-wine-i386/config.status obj-wine-x86_64/config.status; do
    rg -Fq "ac_pwd='$build/${path%/config.status}'" "$build/$path" \
      && rg -Fq "srcdir='$build/src-wine'" "$build/$path" \
      || pinned_ge_fail "retained Wine configure anchor names another object/source path" \
      || return 1
  done
  for path in obj-ffmpeg-x86_64/ffbuild/config.mak \
      obj-dxvk-x86_64/build.ninja obj-kaldi-x86_64/CMakeCache.txt; do
    rg -Fq "$build" "$build/$path" \
      || pinned_ge_fail "retained configure anchor names another build root: $path" \
      || return 1
  done

  log_file="$(realpath -e -- "$PINNED_GE_ROOT/$PIN_RETAINED_RESUME_LOG")"
  [[ -f "$log_file" && ! -L "$log_file" ]] \
    || pinned_ge_fail "retained build log is absent or unsafe" || return 1
  awk '
    /Proton build available at/ { last_success = NR }
    /media_engine_defer_current_time.*defined but not used/ { media_failure = NR }
    /[.]wine-i386-build] Error 2/ { final_failure = NR }
    END {
      exit !(media_failure && final_failure && final_failure >= media_failure && final_failure > last_success)
    }
  ' "$log_file" \
    || pinned_ge_fail "retained log no longer ends after the pinned vodfix2 compile failure" \
    || return 1
)
