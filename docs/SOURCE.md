# Source and licensing

This project is an additive patchset over GE-Proton, not an independent media
backend. SE4-P21, the newest pre-release (tag `se4-p21`), is built on
GE-Proton11-19; SE3, the pre-release before it, on GE-Proton11-11. Upstream authors
retain their copyrights and licenses. The root BSD-3-Clause license covers
this repository's independently authored tooling where applicable; it does not
relicense Wine, FFmpeg or third-party code. Patches modifying upstream files
follow the licenses of those files.

## SE4-P21: exact build inputs

SE4-P21 is SE4-P20.1 with one more Wine patch, 0141, and two
more FFmpeg patches. SE4-P20.1 was SE4-P20 with one more Wine patch, 0140.
SE4-P21's inputs are:

- GE commit: `ba902ccae8f8a56cce149154490078c8f0b780be` (tag `GE-Proton11-19`).
- GE root tree: `419ad7805473d6dcf8ff5ebb731697cf794e939b`.
- Wine: `7f082c6bc0fefc57c20b6081f65046a22ee8441e`; wine-staging:
  `6cc805ea57132eeaf44764e9213823c9b8d0d300`.
- FFmpeg: `9047fa1b084f76b1b4d065af2d743df1b40dfb56`, plus the four declared
  security backports and thirteen hash-pinned FFmpeg patches (secure RTSPS
  redirects, HTTP seek, HTTP file size, HTTP chunked end, HLS early seek, HLS
  init codec config, MPEG video parser, AAC parser, waking blocking network
  waits, HTTP size and HLS playlist end, and HLS empty playlists, cookies and
  a clean RTMP close; new in SE4-P21: RTMP reading on after a failed reply,
  and HTTP no longer retrying a server name that doesn't exist). GE-Proton11-19's own build enables the crypto, RTMP and
  RTMPS protocols; the project's crypto build patch is not applied.
- DXVK: GE-Proton11-19's own, commit `167f9de161a4f1b71a5e53f6202ac3d241952ae1`,
  checked against the stock release's files. There is no second DXVK.
- Wine patch series: `patches/series-ge-proton11-19-se4-p21-release`, 77
  entries (SE4-P20.1: 76, SE4-P20: 75).
- Ordered Wine series/content SHA-256 (`pinned_ge_series_digest`):
  `b45156b4066be22609e7aa40f675fa0c4ee42c5891cb1156ab549565867d3026`. It is
  bound in `scripts/verify-preparation.sh`, not in the pin.
- List of the finished Wine files: `config/wine-files-ge-proton11-19-se4-p21.tsv`.
- Pin: `config/ge-proton11-19-se4-p21.env` (SHA-256
  `b9953fe48d641eab97fd23eec88cb01ee1ed3b56a0cd0f73734610b997024b4f`); this selects the upstream launcher
  and skips eight named GE patches, each by its sha256.
- Complete GE root gitlinks: `release-manifests/GE-Proton11-19.manifest.tsv`
  (45 registered submodules).
- Contrib inputs: `config/ge-build-contrib-ba902cca-full-ge.tsv` (15 entries).
  The build fetches every input from its original URL and checks it against
  this manifest; the release also carries them as one archive (file 3 below).
- GE media cleanup: `config/ge-media-cleanup-ba902cca.tsv`.

The exact SDK image (`registry.gitlab.steamos.cloud/proton/steamrt4/sdk/x86_64`,
version `4.0.20260714.251823-0`) and its verified image ID are in the pin. The
build uses Make 4 × Ninja 2 and an offline container; source and input
acquisition is a separate step. The NVIDIA-library and Vulkan-layer payload
groups are built (neither is disabled in the pin). The package records
`PIN_PACKAGE_RELEASE=0`, which marks a local test build; it has no effect on
what is compiled. Because of it, the package's `RTSP-GE-BUILD.txt` calls it
"0 (local game-test artifact)", as SE3's does.

Wine changes concern Media Foundation (media engine, media session, source
reader, sources and sinks, the work queues), WineDMO, the MP3 decoder, the
sound and picture decoders `msauddecmft`, `msmpeg2vdec` and `wmvdecod`, the
Windows Media reader (`qasf`, `wmvcore`) and the sound device module
(`mmdevapi`). Like SE4-P13, and unlike SE3, SE4-P21 has no WineWayland
patch. FFmpeg remains the demux/decode backend. The SE4-P21 launcher matches
upstream GE-Proton11-19 byte-for-byte (the pin binds the stock `proton` script
by its sha256); `PROTON_XR_MODE` is not read.

## SE4-P21: distribution materials

The pre-release `se4-p21` has ten files. The SHA-256 of files 1 to 9 is in
file 10.

| # | File | What it is | Bytes |
|---|---|---|---|
| 1 | `proton-ge-11-19-rtsp-se4-p21.tar.gz` | The package (SHA-256 `ff242f6018a073c2902e154182e8a27f3564fe775b957f8d01ceb4f0164420bb`) | 599,462,959 |
| 2 | `proton-ge-11-19-rtsp-se4-p21-source-x86_64.tar.zst` | The prepared source of GE-Proton and its submodules, with this project's patches applied and the build files | 1,439,794,043 |
| 3 | `proton-ge-11-19-rtsp-se4-p21-build-inputs.tar.zst` | The 15 contrib inputs the build downloads, among them the sources of Wine-Mono, espeak-ng, Sonic, xrandr and unzip | 466,106,305 |
| 4 | `wine-gecko-2.47.4-src.tar.xz` | Source of the bundled Wine-Gecko 2.47.4 | 197,407,844 |
| 5 | `onnxruntime-1.14.1-source.tar.gz` | Source of the bundled ONNX Runtime 1.14.1 | 199,524,576 |
| 6 | `xalia-0.5.1-source.tar.gz` | Source of the bundled Xalia 0.5.1, without its SDL binding | 192,472 |
| 7 | `zenity-rs-0.3.1-source.tar.gz` | Source of the bundled zenity-rs 0.3.1, without the Rust libraries it uses | 156,567 |
| 8 | `SUBMODULES.tsv` | Path and commit of every submodule; file 2 has no Git data | 6,566 |
| 9 | `UPSTREAM-SOURCES.tsv` | Origin, version, size and SHA-256 of files 4 to 7 | 1,418 |
| 10 | `SHA256SUMS` | SHA-256 of files 1 to 9 | 885 |

File 2 leaves out Wine's `autom4te.cache` folder, a cache that Autoconf writes
again by itself; SE4-P20.1's source archive still had it. One file in that
folder holds the path of the Autoconf that ran, so it differs from computer to
computer, and the line `Wine patched source-state SHA-256` in the package's
`RTSP-GE-BUILD.txt` comes out different on another computer, even with the
same source. For this release, of the 11,293 files of the Wine source, only
that one differs between the computer that built the package and the one that
packed file 2, and only in that path.

New versions since SE3: Xalia 0.5.1 (SE3: 0.5.0) and zenity-rs 0.3.1 (SE3:
0.3.0), so SE3's two archives of them don't fit. Wine-Gecko and ONNX Runtime
are the same as in SE3. There are 15 contrib inputs instead of 16: piper's
archive is gone, piper-phonemize is a submodule instead.

Prebuilt parts that GE doesn't build, and where their source is:

- Wine-Gecko 2.47.4 (MPL-2.0): file 4.
- Wine-Mono 11.3.0 (MIT and others); GE rebuilds a few of its files with its
  own patches: files 2 and 3.
- ONNX Runtime 1.14.1 (MIT): file 5.
- Xalia 0.5.1 and zenity-rs 0.3.1 (MIT): files 6 and 7.
- ICU 68.2, as Unicode's own Windows builds (ICU license): its source is not
  included; it is at
  [the ICU 68.2 release](https://github.com/unicode-org/icu/releases/tag/release-68-2),
  also named in file 9.
- The soundfont GeneralUser GS 2.0.3: data, with its own license, whose text
  is in the package.
- The Arabic text model `libtashkeel_model.ort`, from piper-phonemize.

The package holds the license files `LICENSE`, `LICENSE.OFL`, `PATENTS.AV1`
and the soundfont's. The full texts of the other licenses are in their
source trees in file 2.

## SE3: exact build inputs

- GE commit: `c0c2ee35e6d4d3bff4d39c6246ac46636434feb8` (tag `GE-Proton11-11`).
- GE root tree: `c172c6ce0963373c2b498916d74c42e5fa733797`.
- Wine: `c53678ab22a85f0fad3588dd34f0452a463bd015`.
- FFmpeg: `9047fa1b084f76b1b4d065af2d743df1b40dfb56`, plus the declared
  security/TLS and crypto-build patch series, and six hash-pinned build
  modules (secure RTSPS redirects, HTTP seek, HTTP file size, HLS early seek,
  MPEG video parser, AAC parser).
- Wine patch series: `patches/series-ge-proton11-11-se3`, 34 entries.
- Ordered Wine series/content SHA-256 (`pinned_ge_series_digest`):
  `ca987d562522c0da79f68b9720e9efee9cb6d0ae46de569a7820028e0603ec4b`.
- Pin: `config/ge-proton11-11-se3.env`; this selects the upstream launcher.
- Complete GE root gitlinks: `release-manifests/GE-Proton11-11.manifest.tsv`
  (43 registered submodules).
- All 98 initialized top-level/nested submodule revisions:
  release asset `SUBMODULES.tsv` (source revisions, not a count of compiled
  components).
- Contrib inputs: `config/ge-build-contrib-c0c2ee35-full-ge.tsv` (16 entries).

The exact SDK image and its verified image ID are in the pin. The build uses
Make 4 × Ninja 2 and an offline container; source/input acquisition is a
separate step. The NVIDIA-library and Vulkan-layer payload groups are built
(neither is disabled in the pin). The original GE source, all active patches
and the preparation/build scripts are part of the source account.

Wine changes concern the Media Foundation/MediaEngine, WineDMO and
WineWayland paths. FFmpeg remains the demux/decode backend. The SE3 launcher
matches upstream GE byte-for-byte; `PROTON_XR_MODE` is not parsed or applied.

## SE3: distribution materials

The prerelease includes verified binary/source materials and checksums;
their final filenames and hashes are recorded in [the release notes](../RELEASE.md).
The prepared-source archive is intended for source inspection and the exact
modified source record. Use the pinned clean-input workflow for rebuilding,
not a stale configure-state or an unrelated prepared checkout.
Git administration, Python caches and the three unused FEX precompiled test
collections (`fex-gcc-target-tests-bins`, `fex-gvisor-tests-bins`,
`fex-posixtest-bins`) are omitted. GE's Makefile enables FEX only for
aarch64; it is not part of this x86_64 artifact. Their initialized revisions
remain recorded in `SUBMODULES.tsv`. No compiled/modified SE3 source is
omitted by that exclusion.

The binary retains upstream `LICENSE` and `LICENSE.OFL`. Component license
texts remain in their corresponding source trees. Gecko, Mono, Xalia, ONNX
Runtime and zenity-rs are upstream prebuilt inputs, as they are in GE's
workflow: "from source" here means rebuilding the Proton/GE candidate, not
claiming that every third-party bootstrap input is rebuilt from source.
Their origins and expected hashes are recorded rather than hidden.

The release also supplies the official Wine Gecko 2.47.4 source
distribution and source snapshots for ONNX Runtime 1.14.1, Xalia 0.5.0 and
zenity-rs 0.3.0; the Wine Mono 11.3.0 source is part of the build-input
archive. The snapshots retain their dependency
manifests/submodule declarations; they are not claims that all optional
upstream dependencies have been vendored or independently rebuilt.
The build-input archive includes the actual Piper/espeak-ng/Sonic source
archives used by this build. See `UPSTREAM-SOURCES.tsv` in the release for
origins, sizes and independently observed SHA-256 values.

The inherited GE license file mentions GStreamer from its broader upstream
distribution. SE3's artifact check requires that no GStreamer payload is
present; retaining that notice is not evidence of another media backend.

No private Proton logs, game prefixes, account data or captured third-party
media are part of the public source export.
