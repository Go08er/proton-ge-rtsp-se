# Source and licensing

This project is an additive patchset over GE-Proton, not an independent media
backend. SE3, the latest release, is built on GE-Proton11-11; SE4-P20, the
untagged development checkpoint on `main`, on GE-Proton11-19. Upstream authors
retain their copyrights and licenses. The root BSD-3-Clause license covers
this repository's independently authored tooling where applicable; it does not
relicense Wine, FFmpeg or third-party code. Patches modifying upstream files
follow the licenses of those files.

## SE4-P20: exact build inputs

SE4-P20 is source only: there is no binary, no tag and no release for it, so
there are no distribution materials either. Its inputs are:

- GE commit: `ba902ccae8f8a56cce149154490078c8f0b780be` (tag `GE-Proton11-19`).
- GE root tree: `419ad7805473d6dcf8ff5ebb731697cf794e939b`.
- Wine: `7f082c6bc0fefc57c20b6081f65046a22ee8441e`; wine-staging:
  `6cc805ea57132eeaf44764e9213823c9b8d0d300`.
- FFmpeg: `9047fa1b084f76b1b4d065af2d743df1b40dfb56`, plus the four declared
  security backports and eleven hash-pinned FFmpeg patches (secure RTSPS
  redirects, HTTP seek, HTTP file size, HTTP chunked end, HLS early seek, HLS
  init codec config, MPEG video parser, AAC parser, waking blocking network
  waits, HTTP size and HLS playlist end, and HLS empty playlists, cookies and
  a clean RTMP close). GE-Proton11-19's own build enables the crypto, RTMP and
  RTMPS protocols; the project's crypto build patch is not applied.
- DXVK: GE-Proton11-19's own, commit `167f9de161a4f1b71a5e53f6202ac3d241952ae1`,
  checked against the stock release's files. There is no second DXVK.
- Wine patch series: `patches/series-ge-proton11-19-se4-p20-release`, 75
  entries.
- Ordered Wine series/content SHA-256 (`pinned_ge_series_digest`):
  `513566384912337ca40304b137af3bc53b3c42979469e288b0d83d20194d50c1`. It is
  bound in `scripts/verify-preparation.sh`, not in the pin.
- List of the finished Wine files: `config/wine-files-ge-proton11-19-se4-p20.tsv`.
- Pin: `config/ge-proton11-19-se4-p20.env`; this selects the upstream launcher
  and skips eight named GE patches, each by its sha256.
- Complete GE root gitlinks: `release-manifests/GE-Proton11-19.manifest.tsv`
  (45 registered submodules).
- Contrib inputs: `config/ge-build-contrib-ba902cca-full-ge.tsv` (15 entries).
  No build-inputs archive exists for SE4-P20; every input is fetched from its
  original URL and checked against this manifest.
- GE media cleanup: `config/ge-media-cleanup-ba902cca.tsv`.

The exact SDK image (`registry.gitlab.steamos.cloud/proton/steamrt4/sdk/x86_64`,
version `4.0.20260714.251823-0`) and its verified image ID are in the pin. The
build uses Make 4 × Ninja 2 and an offline container; source and input
acquisition is a separate step. The NVIDIA-library and Vulkan-layer payload
groups are built (neither is disabled in the pin). The package records
`PIN_PACKAGE_RELEASE=0`, which marks a local test build; it has no effect on
what is compiled.

Wine changes concern Media Foundation (media engine, media session, source
reader, sources and sinks, the work queues), WineDMO, the MP3 decoder, the
sound and picture decoders `msauddecmft`, `msmpeg2vdec` and `wmvdecod`, the
Windows Media reader (`qasf`, `wmvcore`) and the sound device module
(`mmdevapi`). Like SE4-P13, and unlike SE3, SE4-P20 has no WineWayland patch.
FFmpeg remains the demux/decode backend. The SE4-P20 launcher matches upstream
GE-Proton11-19 byte-for-byte (the pin binds the stock `proton` script by its
sha256); `PROTON_XR_MODE` is not read.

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
