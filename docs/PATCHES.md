# Reading the patch series

For a clickable list with a plain-English explanation of each change, start
with the [patch index](../patches/README.md). The patch index describes
SE3's patches only; it has no entries for SE4-P13, SE4-P20.1 or SE4-P21. For
SE4-P21, read the headers of the patches in its series (see below). This page
explains selection and replay rather than requiring you to browse the raw
`series` manifests.

This repository carries changes **on top of GE-Proton**, rather than a copy
of GE's complete Git history. The build obtains the upstream source named by
an immutable pin. Patches remain separate, reviewable diffs; the selected
series files, not directory order or filename numbers, define application
order. See [building](BUILDING.md) for the supported preparation workflow.

## Find the inputs

Two pairs of pin and series matter on `main`.

**SE4-P21, the newest pre-release** (GE-Proton11-19 base, tag `se4-p21`;
SE4-P20.1 with three repairs; see [DEVELOPMENT.md](DEVELOPMENT.md)):

- [Base/build pin](../config/ge-proton11-19-se4-p21.env).
- [Machine-readable Wine order](../patches/series-ge-proton11-19-se4-p21-release),
  containing 77 patch paths relative to `patches/`. The first 68 are in
  `patches/ge-proton11-18-se4-p20/` (the directory name is historical), the
  next eight, 0133 to 0140, in `patches/ge-proton11-19-se4-p20/`, and the
  last, 0141, in `patches/ge-proton11-19-se4-p21/`. SE4-P20.1's
  series, `patches/series-ge-proton11-19-se4-p20-release`, has the first 76
  (SE4-P20: 75, without 0140).
- The list of the finished Wine files,
  [`config/wine-files-ge-proton11-19-se4-p21.tsv`](../config/wine-files-ge-proton11-19-se4-p21.tsv).

The [source-build entrypoint](../scripts/build-se4-p21.sh) selects both files.
The pin doesn't bind the Wine series itself: `scripts/verify-preparation.sh`
does, by the digest of the series, and it also binds the pin and the list of
the finished Wine files. The comments at the top of the series file name the
eight GE-Proton11-19 patches that the series replaces, and why.

`patches/series-ge-proton11-19-se4-p20` (without `-release`) and
`patches/series-ge-proton11-18-se4-p20` are earlier inputs of the same
checkpoint, kept for comparison; they are not what SE4-P20, SE4-P20.1 or
SE4-P21 was built from.

**SE3, the pre-release before it** (GE-Proton11-11 base):

- [Base/build pin](../config/ge-proton11-11-se3.env).
- [Machine-readable Wine order](../patches/series-ge-proton11-11-se3), containing
  34 patch paths relative to `patches/`, with an
  [explained list](../patches/README.md#wine-media-and-vr-patches) for browsing.

The [SE3 source-build entrypoint](../scripts/build-se3.sh) explicitly selects
both files. The pin records the GE commit, component revisions, input hashes,
SDK and build options; it does not itself select the Wine series. SE3's 34
patches live in `patches/ge-proton11-11-se3-p9/` (the directory keeps its
candidate name because the series paths are hash-locked).

`patches/series` is a retained A3.21 selection, **not a release list**.
Other `series-*` files and candidate directories preserve earlier inputs for
comparison, among them SE4-P13's (`patches/series-ge-proton11-14-se4-p13`).
Do not apply every patch in the repository or mix revisions of the same
numbered patch. Gaps in numbering and cross-directory references are
intentional.

## Follow the changes

Open each path in the selected series and read its header for intent, then
its `diff --git` sections for the actual code changes. To print SE4-P21's
application order and inspect one patch without applying anything, run from
the repository root:

```sh
awk 'NF && $1 !~ /^#/ {printf "%2d  %s\n", ++n, $0}' patches/series-ge-proton11-19-se4-p21-release
git apply --stat -- patches/ge-proton11-19-se4-p20/0133-winedmo-keep-streams-on-one-timeline-open-one-hls-variant-and-play-rtmp.patch
```

For SE3, use `patches/series-ge-proton11-11-se3` and a patch from
`patches/ge-proton11-11-se3-p9/` in the same way.

The Wine series covers transport and source lifecycle, seeking and Media
Session demand, audio clocks, MediaEngine state, the source reader and
diagnostics; SE3's also covers WineWayland VR extensions, which SE4-P21's
series doesn't patch. It is reviewable, but not
uniformly one fix per patch: 0001 to 0011 and 0013 are consolidated "retain"
patches that re-derive earlier behavior against GE-Proton11, and 0002 bundles
several queue and buffering behaviors; they need particular care. In
SE4-P21, the seven patches 0133 to 0139 are each one module of Media
Foundation and also bundle several changes; 0133 alone keeps streams on one
timeline, opens one HLS quality and plays RTMP. 0140 is a later repair in
`winedmo`, not one for a module. 0141 is SE4-P21's one new Wine patch, in
`winedmo`, for an HLS address that may not be opened. Later patches can refine earlier behavior, so
review the complete selected series as well as individual diffs. A clean
replay alone is not proof of correctness or playback compatibility.

## Application boundaries

- [Source preparation](../scripts/prepare-pinned-ge-source.sh) inserts our
  Wine hook immediately after GE's `ge-video-rework` set. The rest of GE's
  preparation still follows its driver; this is not a series for bare Wine.
  For SE4-P21, eight of GE's own patches are skipped there, each only if its
  content matches the sha256 in the pin (`PIN_GE_SKIP_PATCHES`).
- The [Wine hook](../scripts/apply-pinned-rtsp-series.sh) first applies the
  pin's separate GE media-cleanup normalization, then checks and applies the
  selected Wine patches in order, with Git validation and zero GNU patch fuzz.
  It is the same script for SE3 and SE4-P21.
- [FFmpeg source patches and explanations](../patches/ffmpeg-security/README.md#patch-by-patch-guide)
  have their own [machine-readable order](../patches/ffmpeg-security/series), separate from Wine.
- SE4-P21 pins SE4-P20.1's eleven further FFmpeg patches in
  `patches/proposed/`, each bound in the pin by its sha256 and the Git blobs
  of the files it leaves; the last of them is
  `ffmpeg-hls-empty-playlists-and-cookies-rtmp-clean-close.patch`.
  SE4-P21 adds two more there, bound in the same way:
  `ffmpeg-rtmp-keep-reading-after-a-failed-reply.patch` and, applied last,
  `ffmpeg-http-stop-retrying-a-host-that-does-not-exist.patch`. The list is in
  [DEVELOPMENT.md](DEVELOPMENT.md).
  SE3 pins six FFmpeg build/companion modules there.
- [FFmpeg build integration](../patches/ffmpeg-build/README.md) has a separate
  [machine-readable order](../patches/ffmpeg-build/series) affecting GE's
  `Makefile.in`. SE4-P21 doesn't apply the crypto build patch: GE-Proton11-19's
  `Makefile.in` already enables FFmpeg's crypto protocol, and also RTMP and
  RTMPS, which the build requires exactly (`PIN_FFMPEG_CRYPTO_MODULE=absent`,
  `PIN_FFMPEG_GE_EXTRA_PROTOCOLS=rtmp,rtmps`).
- Launcher behavior is a separate pin policy. SE4-P21 and SE3 use GE's
  unchanged launcher. SE4-P21 also ships GE-Proton11-19's DXVK unchanged;
  the build checks its files against the stock GE-Proton11-19 release
  (`scripts/verify-single-dxvk.py`). The launcher patches in `patches/proton/`
  are not applied.

Use the pinned preparation tooling rather than invoking the Wine hook alone:
it requires the GE preparation state and writes the per-patch audit. For a
new base or changed patch, create new candidate inputs instead of rewriting
the pins and series that identify a previously built artifact.
