# Proton GE Real-Time Streaming Protocol — Slop Edition

An experimental patchset for RTSP, other streaming video and livestream
playback on GE-Proton's WineDMO and FFmpeg stack. The goal is **a good
streaming experience in VRChat without GStreamer**, including RTSP
capabilities comparable to the GStreamer-based path. This is a development
goal, not a claim of complete parity. Support for other games is not the
project's focus, and no second media backend is added.

The project's patchset was developed by GPT-6.3 Astra, Gemini Neon, and Claude
Opus 5.5 and 5.6 under human-maintainer direction, retaining credited upstream
contributions.

> **Experimental: for users experienced with Proton debugging only.**
> This is not an official Valve or GloriousEggroll release. Keep a known-good
> compatibility tool and backups. Regressions are possible; help, fixes and
> response times are not guaranteed.

## What it offers

- RTSP/RTP network-video support on GE's WineDMO → FFmpeg path, including
  the `rtspt://` TCP alias used by tested VRChat players.
- Additional HTTP(S), HLS and on-demand video playback fixes, covering
  streaming and livestream scenarios beyond RTSP.
- Playback-state, seeking, source-replacement and audio-timeline corrections.
- Good audio/video synchronization in the maintainer's tested scenarios,
  reported as an improvement over the reference setup. This is an observation,
  not a universal or quantitatively benchmarked guarantee.
- A pinned GE-Proton foundation, retaining features such as WineWayland and
  the bundled Discord RPC bridge, subject to each release's documented build
  options. A separate host Steam-wrapper script is not installed or managed
  by this project.
- RTMP and RTMPS live streams, and HLS streams with several qualities played
  as one quality, in the SE4-P21 pre-release (not in SE3).
- Bounded opt-in diagnostics for investigating failures without broad media
  tracing. Logs must still be treated as private.

## Trade-offs

Stability may be lower than
[SpookySkeletons' Proton-RTSP](https://github.com/SpookySkeletons/proton-rtsp),
and compatibility with particular video formats, servers or world players
may be worse. Tests cover selected paths,
not every game, codec or device. Included optional GE components and known
limitations are documented for each release; not every GE payload is
necessarily bundled. World-side URL handling, unavailable content, VPNs,
headset streaming and host audio can fail independently of this patchset.

## How the repository is organized

This is a downstream patchset and build-tooling repository, not a GitHub fork
containing GE's full source history. Builds acquire an exact upstream GE
revision and apply the selected, ordered patches at the documented points in
GE's preparation workflow. The upstream source is not duplicated in this
checkout.

[Browse SE3's patches and their explanations](patches/README.md) for a
patch-by-patch overview. The [review and replay guide](docs/PATCHES.md)
explains how to find the selected pin, follow application order, and
distinguish release inputs from historical candidates. Exact versions,
checksums, build options and test results belong in the release and source
documentation, not this overview.

## Newest pre-release: SE4-P21

SE4-P21 (GE-Proton11-19 base) is the newest pre-release, with its package,
on the [release page](https://github.com/Go08er/proton-ge-rtsp-se/releases/tag/se4-p21).
It is a step on the way to SE4, which will be the project's first full
release; SE1, SE2 and SE3 are pre-releases too. SE4-P21 is SE4-P20.1 with
three repairs:

- An HLS stream whose best quality has an address that may not be opened now
  plays a lower quality. Before, nothing played.
- A web address whose server name doesn't exist now gives its error at once,
  not after 4 seconds.
- When an RTMP connection breaks while our side is answering the server,
  the FFmpeg library no longer loses what had already arrived. Before, it
  could. In the player the last pictures are still lost, as with any break
  (see "Known issues" in [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md)).

Films with MP3 sound at 24 kHz or less stay almost silent, and after a skip their picture can stand
still, as in SE4-P20.1 and GE-Proton11-19. A repair was
finished, but our tests found rare cases in which it lost sound that SE4-P20.1
plays, so it was taken out. It is planned for a later pre-release.

SE4-P21 does not bring the better skips in HLS that SE4-P20.1's texts planned
for the next version. That repair was finished, but our own tests found cases
in which it was worse than SE4-P20.1, so it was taken out again. It is planned
for a later pre-release.

Install it from its package as described in [docs/INSTALL.md](docs/INSTALL.md).
What it contains, its known issues and its testing status are in
[docs/DEVELOPMENT.md](docs/DEVELOPMENT.md); [docs/BUILDING.md](docs/BUILDING.md)
shows how to build it yourself. It has not been played in VRChat or any other
game. In 40 test films, in 64 and 32 bit, it did nothing worse than SE4-P20.1.
The test of the finished package: seven sets on a virtual machine without a
graphics card, all passed, with no crash and no hang.

## Start here

- [SE4-P21](docs/DEVELOPMENT.md): what it contains, known issues and testing status.
- [SE3 release notes](RELEASE.md): exact build, changes and qualification.
- [Patch index (SE3)](patches/README.md): individual changes, explanations and code links.
- [Downloads and release history](https://github.com/Go08er/proton-ge-rtsp-se/releases).
- [Installation and NixOS](docs/INSTALL.md).
- [Build from source](docs/BUILDING.md).
- [Testing and safe issue reports](docs/TESTING.md).
- [Contributing](CONTRIBUTING.md) and [source/licensing](docs/SOURCE.md).

Confirmed issue captures and reproducible test data are especially useful.
Human developers and reviewed AI-assisted contributions are welcome; see
the contribution guide for the requested model baseline and evidence standard.

Credit for Wine, Proton, GE-Proton, FFmpeg and other upstream components
belongs to their respective contributors. This project's attribution does
not replace upstream authorship or licenses.
