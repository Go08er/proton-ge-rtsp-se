# Development on main: SE4-P13

`main` carries an untagged development checkpoint, **SE4-P13** (build name
`proton-ge-11-14-rtsp-se4-p13`), on GE-Proton11-14. **It is not the final
SE4.** A later candidate on a newer GE base is in progress. SE4-P13 is source
only: it is not tagged, not released, and there is no binary for it on GitHub.
The latest release is still **SE3** (see [RELEASE.md](../RELEASE.md));
everything the README and the release notes say about SE3 stays true for SE3.

SE4-P13 is published so that others can read, build and test it. It has had
much less testing than a release (see "Testing status").

## What it is

- **Base:** GE-Proton11-14.
- **Wine:** the project's 56-patch series, applied after GE's own
  `ge-video-rework`: SE4-P7's 36 patches carried to GE-Proton11-14, plus 20
  new ones (see "Changes since SE4-P7").
- **FFmpeg:** the pinned security backports and build modules listed below,
  two of them new.
- **DXVK:** two versions ship side by side, as in SE4-P7 (see "Choosing the
  DXVK version").

Files that define it:

- Pin: `config/ge-proton11-14-se4-p13.env`
- Series: `patches/series-ge-proton11-14-se4-p13`
- Wine patches: `patches/ge-proton11-14-se4-p13/`
- Launcher patches, applied in this order:
  `patches/proton/0002-launcher-add-dxvk-legacy-selection-ge14.patch`
  (SE4-P7's launcher patch with its context refreshed for GE-Proton11-14) and
  `patches/proton/0003-launcher-verify-dxvk-legacy-set.patch`
- Second DXVK build module: `patches/proposed/dxvk-legacy-build-module.patch`
- Manifests: `config/ge-build-contrib-777d72b4-full-ge.tsv`,
  `config/ge-media-cleanup-777d72b4.tsv` and
  `release-manifests/GE-Proton11-14.manifest.tsv`

FFmpeg patch and module files named by the pin:

- `patches/ffmpeg-security/` (four backports) and
  `patches/ffmpeg-build/ge-proton11-9/0001-ffmpeg-enable-crypto-protocol-for-AES-128-HLS.patch`
- `patches/proposed/ffmpeg-keep-rtsps-redirects-secure.patch`
- `patches/proposed/ffmpeg-http-seek-respect-connection-close.patch`
- `patches/proposed/ffmpeg-http-restore-filesize-on-failed-seek.patch`
- `patches/proposed/ffmpeg-http-chunked-end-not-premature.patch`
- `patches/proposed/ffmpeg-hls-allow-seeks-before-first-segment.patch`
- `patches/proposed/ffmpeg-hls-announce-changed-init-codec-config.patch`
- `patches/proposed/ffmpeg-enable-mpeg-video-parser.patch`
- `patches/proposed/ffmpeg-enable-aac-parser.patch`
- New: `patches/proposed/ffmpeg-wake-blocking-network-waits-with-a-thread-wake-fd.patch`
- New: `patches/proposed/ffmpeg-export-http-resource-size-and-hls-playlist-end.patch`

The two new FFmpeg patches are written by this project; they are not upstream
FFmpeg commits.

## Choosing the DXVK version

SE4-P13 ships two DXVK builds:

- **Primary:** GE-Proton11-14's DXVK, with GE's DXVK patches, in
  `files/lib/wine/dxvk/`. Every game uses it unless told otherwise.
- **Legacy:** upstream DXVK `2cae043b` (v2.7.1-668), unpatched, in
  `files/lib/wine/dxvk-legacy/`. This is the same legacy DXVK as in SE4-P7.

Why: on SE4-P7's base, in VRChat, a Unity game, the game could stop for about
30 seconds at a time while GE-Proton11-12's DXVK 3.1.1 compiled shaders,
typically when a world or new avatars loaded. Profiles taken during these stops
showed the time inside DXVK itself, not in the graphics driver. Upstream DXVK
has a similar open report,
[doitsujin/dxvk#6052](https://github.com/doitsujin/dxvk/issues/6052). The
legacy build is the same DXVK commit that a build of
[SpookySkeletons' Proton-RTSP](https://github.com/SpookySkeletons/proton-rtsp)
ships; with that build, these stops were not seen. Whether GE-Proton11-14's
DXVK shows the same stops has not been tested; VRChat keeps the legacy default.

How the launcher picks one, highest priority first (unchanged from SE4-P7):

1. `PROTON_DXVK_LEGACY=1` in the launch options (or `user_settings.py`)
   selects legacy, `PROTON_DXVK_LEGACY=0` selects primary.
2. The compatibility tokens `dxvklegacy` and `nodxvklegacy` in
   `STEAM_COMPAT_CONFIG` (if both are set, primary wins).
3. VRChat (AppID 438100) defaults to legacy.
4. Every other game uses primary.

So any game can try the legacy DXVK with `PROTON_DXVK_LEGACY=1 %command%`, and
VRChat can return to the primary DXVK with `PROTON_DXVK_LEGACY=0 %command%`.
The launcher copies the chosen DLLs into the prefix at every launch, so
switching needs nothing else. The first launch after a switch compiles shaders
again. The launcher log names the variant: `DXVK variant: legacy|default
(reason)`.

New since SE4-P7: the launcher uses the legacy DXVK only when its whole DLL set
is present, six DLLs for each of the two architectures, and checks this before
it changes any prefix file. If one is missing, the whole set comes from the
primary DXVK and the log says `DXVK variant: default (legacy-incomplete:
<missing count>)`. In SE4-P7, a legacy set with one DLL missing made the launch
fail and left the prefix without that DLL.

The legacy DXVK has none of GE's DXVK patches (for example HDR detection and
fullscreen fixes for specific games). D3D12 games run on VKD3D-Proton, which
uses DXVK only for DXGI; that pairing has not been tested with the legacy
DXVK.

## How to build it

```sh
bash scripts/build-se4-p13.sh \
  --work-dir /path/to/new/directory \
  --fresh-setup-receipt /path/to/fresh-setup-receipt.json
```

The host requirements, the receipt and the rules about work directories and
caches are the same as in [BUILDING.md](BUILDING.md). What differs:

- Run the script directly, with the host tools from `shell.nix` available.
  `nix run .#build-from-source` still builds SE3.
- No build-inputs archive exists for this checkpoint. All 15 contrib inputs
  are fetched from their original URLs and checked against the pinned
  manifest. GE-Proton11-14 builds Piper's phonemizer from its own source
  module, so the Piper `pic.zip` download of earlier candidates is gone.
- The legacy DXVK needs no separate download: its source is exported at
  prepare time from the DXVK repositories that the GE source checkout fetches,
  and checked against pinned commit and tree ids. The export first checks that
  those repositories hold every pinned legacy commit.
- The pin skips one GE patch (see the comments in the pin): GE's pending
  rtworkq hotfix, which conflicts with the project's own rtworkq patch.
  GE-Proton11-14 has no protonfixes patches, so SE4-P7's second skip is gone.
- One of GE-Proton11-14's own later patches adds a whitespace-only line to
  Wine, so the prepared tree's final `git diff --check` output is checked
  against a digest in the pin.

The pin budgets 8 jobs (Make 4 x Ninja 2); the script accepts at most 8.
`scripts/build-se1.sh`, `build-se2.sh`, `build-se3.sh`, `build-se4-p6.sh` and
`build-se4-p7.sh` are unchanged.

## Changes since SE4-P7

- **Rebased on GE-Proton11-14.** SE4-P7's Wine series was carried to the new
  GE base. The launcher patch's context was refreshed for GE-Proton11-14's
  launcher; the lines it adds and removes are unchanged.
- **The legacy DXVK is used only when its set is complete** (see above).
- **Replacing a media engine's source** (`SetSource()`) while the old source
  is still loading, starting or seeking:
  - notifications raised for the replaced source (for example `CANPLAY` or
    `FIRSTFRAMEREADY`) are no longer delivered after the replacement;
  - a Start that the session cancelled no longer raises `PLAYING`;
  - the new source no longer sometimes fails to start when the old one is
    replaced during a Start or a seek (about 3 % of the rounds of a stress
    test before);
  - the media session now names, in its events, the presentation they belong
    to (a Wine-private attribute), and the engine ignores the events of a
    replaced source;
  - after `SetSource(NULL)`, or after a source that could not be opened,
    `Play()` and seeks no longer act on the old presentation (before, its
    frames were delivered again, or `SEEKED` never came).
- **HEVC in fragmented-MP4 HLS:** when a track's init section changes its HEVC
  parameter sets, the new ones now reach the decoder.
- **Closing a network source no longer waits for FFmpeg.** Shutting down an
  HTTP, HLS or RTSP source could block the calling thread (for a game, often
  its main thread) for up to about 100 ms while FFmpeg finished a network
  wait. A new FFmpeg companion lets the source end that wait at once.
- **Closing an RTSP source now sends TEARDOWN,** so the server can drop the
  session at once. An RTSP session over UDP otherwise lived until the server's
  own timeout, and a server with few session slots could run out of them.
- **Stream format data is allocated with `CoTaskMemAlloc`,** which removes
  "mismatching heap" messages and a leak when another module freed it.
- **Process exit no longer hangs in the sound driver.** At process exit, Wine's
  audio device module no longer tears down the PulseAudio connection, which
  could wait for ever on a lock held by a thread that had already been
  terminated. Unloading the module normally still runs the full teardown.
- **A lost start after `Play()` and an immediate seek is fixed.** `Play()`
  followed at once by a seek (for example `SetCurrentTimeEx(0)`) could leave
  the clock at 0 for good: one frame shown, no audio, no error.
- **A looping source of 1 ms or less no longer freezes the application.** With
  looping on, such a source (or an ADTS AAC file or a JPEG opened over
  `file:`, whose duration is unknown) made the engine call itself until its
  thread's stack overflowed, with the engine lock held. It now ends once. With
  looping on, a `file:` source whose duration cannot be determined therefore
  ends once instead of looping.
- **Audio taken from an audio effect no longer runs ahead at the start.** An
  application that takes its audio from an audio effect in front of the audio
  renderer (as VRChat's video players do) was handed up to about 128 ms of
  audio before the picture started when a stream began before its first
  decodable video frame; in the measured cases that audio played about 60 to
  80 ms ahead of the picture, with silence at the start. The renderer now asks
  for no samples while the playback rate is 0, and a media type change
  prerolls only while the clock runs. The cost: less audio is buffered at the
  start, and an application that sets rate 0 on a running session without
  pausing it now hears the queued audio play out and then silence, with the
  clock stopped, until the rate returns.
- **A file whose tracks end far apart is read to its end.** The demuxer stops
  reading once 64 MiB or 1,024 packets are queued. When one track ended early,
  its end of stream never came: the synchronous source reader could wait for
  ever, and the media engine stopped the video at the end of the audio without
  reporting the end. Now a sample request waiting on an empty stream lifts the
  packet limit, and a source known to end reads on to its end, as stock GE
  does. Only inputs known to end qualify: containers that read every packet
  from their own input (MP4/MOV, Matroska/WebM, MPEG-TS, MPEG-PS, AVI, ASF, FLV
  and Ogg), by that input's size; HTTP responses whose own framing states the
  size; and HLS when every playlist has its end tag. A plausible but false size
  is trusted as stated. Every other input keeps the 64 MiB bound (see "Known
  limits"). An allocation failure while reading now ends the read with
  `E_OUTOFMEMORY` instead of leaving requests waiting.
- **A close-delimited HTTP response ends at the server's orderly close.** A
  direct HTTP response with no length and no chunked framing was fetched again
  from byte 0 after every close, thousands of times. It now ends at an orderly
  close; a reset or a timeout still reconnects. A live feed served this way
  that closes cleanly now ends instead of rejoining, as in stock GE.
- **mciavi32:** a video window is no longer resized when the width or height
  is zero. This is GE-Proton's own fix, carried until a GE tag includes it.
- **FFmpeg:** two new companions. One lets a thread's blocking network waits be
  ended at once (used by the close fix above). The other exports two read-only
  values, the size that an HTTP response's own framing states and whether every
  HLS playlist has ended, and adds the option that ends a close-delimited
  response at an orderly close.

## Testing status

The results below are from automated tests on a virtual machine, one run per
build. Each set ran SE4-P13, stock GE-Proton11-14 and SE4-P7 side by side. The
tests drive the media engine the way VRChat's video players do; the game itself
was not run. They are not a release qualification.

- **Finite files with an early-ending audio track** (a 90-second 1080p H.264
  file whose audio stops after 10 s), played to the end in four forms:
  - In the two finite HLS forms, SE4-P13 reads **worse** by the test's rule.
    It delivered all 2,696 frames and reported the end at 90.6 s and 90.8 s.
    Stock GE-Proton11-14 reported the end about 2 s sooner (88.5 s and 88.8 s)
    because it dropped about 300 frames (2,399 delivered). The rule allows
    1 s.
  - In the other two forms, SE4-P13 played to the end like stock (2,696
    frames against 2,699, the end within 0.1 s of stock's).
  - SE4-P7 did not reach the end in any of the four.
  - Memory: SE4-P13's peak was 39 to 56 MiB above stock's in these four; its
    growth during playback was below stock's.
- **Audio from an audio effect at the start:** audio handed to the effect
  before the picture started was 0 ms on SE4-P13, against 128 ms on stock and
  128 to 149 ms on SE4-P7 (two readings each).
- **Four players at once,** 60 s of one 200-second 1080p file: frames summed
  over the four players were 2,702 on SE4-P13, 2,822 on stock (SE4-P13 4.3 %
  fewer) and 2,354 on SE4-P7. Peak memory was 1,168 MiB, against 1,050 MiB on
  stock and 1,149 MiB on SE4-P7; growth 44 MiB, against 21 and 12. These counts
  compare the builds on the same machine; they are not real-time frame rates.
- **Four players on a file whose audio ends after 10 s** (reported, not
  judged): memory grew 589 MiB on SE4-P13, against 517 on stock and 88 on
  SE4-P7, with peaks of 1,663, 1,544 and 1,223 MiB. Frames: 2,819, 2,772 and
  833.
- **Closing and switching sources:** closing an RTSP source sent TEARDOWN in 3
  of 3 runs over TCP and 3 of 3 over UDP (stock the same; SE4-P7 0 of 3). All
  9 closes were prompt (SE4-P7 9 of 9, stock 0 of 9). A set of source-switching
  and reader jobs matched SE4-P7 or stock, or was healthy on its own. A seek
  timing test passed on HLS, RTSP and three ASF forms (compared with stock and
  an earlier development build).
- **Not tested:** in-game play of this exact build (including whether the
  legacy DXVK avoids the VRChat stops), VR/OpenXR at runtime, D3D12 games with
  the legacy DXVK, and Wine's unit tests on the built tool.

## Known limits

The first four limits are carried over from SE4-P7. The others are new in this
list; they were measured on development builds of the same series (or are
inferred where they say so), not on this exact build.

- Live RTSP: when the server's first RTCP sender report arrives, FFmpeg
  re-aligns audio and video, so playback can jump ahead once by a fraction of
  a second (carried over from SE3).
- A player that polls at exactly the video frame rate can see 60 fps content at
  40 fps, because Wine's audio clock advances in 10 ms steps. This is
  pre-existing and also in SE3.
- While the audio server is stalled, an application's pause, stop, volume or
  shutdown call on a player can still wait until the stall ends. This is work
  in progress.
- Several video players share one work queue, so a slow event handler in one
  player can delay another player's events. This is work in progress.
- **Live RTSP, one track paused.** If one track of a live RTSP stream (audio
  or video) pauses while the other keeps arriving, the media engine delivers
  no further frame once about 64 MiB of the other track is queued: after about
  21 s at 25 Mbit/s, or about 2 minutes at 4 Mbit/s (computed from the bound).
  It reports no error and no end; whether a reload recovers was not tried.
  Stock GE-Proton11-14 freezes for the length of the pause and then resumes.
  SE4-P7's media engine also freezes there, but SE4-P7's plain source reader
  plays through, so for that reader this is a regression. Measured with a 40 s
  audio pause at 25 Mbit/s. Live catch-up for this case is not included.
- **Plain source reader, end of a live RTSP session.** For an application that
  reads samples from any stream one at a time (the synchronous source reader),
  the end of a live RTSP session is reported as a network error so that
  players retry, as in SE3 and SE4-P7, and the frames still queued are
  dropped: about 60 at the live edge, and in tests where more was queued, the
  last 5 s (149 frames) or 40 s (1,200 frames). SE4-P7 and SE3 lose at most
  one frame; stock GE-Proton11-14 loses none. The media engine lost 10 to 22
  of 2,640 frames in the same tests.
- **HTTP `Content-Range: Bytes …`.** A response whose range unit is
  capitalised is valid (range units are case-insensitive) but is not
  recognised as finite, so a file whose audio ends early can stall at the
  64 MiB bound. By code review, stock GE-Proton11-14 plays it to the end. The
  FFmpeg-level behaviour was verified; the stall itself is inferred, not
  measured in Wine, and SE4-P7 was not tried.
- **HTTP with an empty `Content-Encoding:` header.** On such responses a
  development build stalled at about 10.6 s (301 frames), with no end and no
  error, in both forms tried (one run each); stock GE-Proton11-14 played to
  the end. SE4-P7 was not tried. The cause is not known.
- **Live HTTP streams that end in an error** lose their last 6 frames (about
  0.2 s) in the plain source reader. SE4-P7 loses 1 or 2, stock
  GE-Proton11-14 none.
- **A seek answered by an error response labelled as gzip** (a 4xx or 5xx
  status with a Content-Length and no chunking) makes the read spin until its
  deadline, as in SE4-P7; stock GE-Proton11-14 ends it with a false end of
  file. Measured at the FFmpeg level, not in Wine; no real server has been
  seen doing this.
- **Inputs that cannot be shown to end keep the 64 MiB bound.** For example:
  MXF, RealMedia, NUT, WTV and DV files; chunked, compressed or close-delimited
  HTTP responses (except a kept-alive chunked 206 with one valid range and a
  total); malformed responses; HLS with an unfinished playlist; RTSP; and
  ffconcat lists. On such an input, a track that ends or pauses with about
  64 MiB of the other track still ahead stalls: picture and sound stop with no
  error and no end. Stock GE-Proton11-14 has no such bound and reads on, with
  its memory growing. Several of these cases are inferred and have not been
  run: there is no run of a live HLS or live HTTP gap of that size, no stock
  run of the ffconcat case, SE4-P7 was run on only two of the cases and SE3 on
  none.
- **A live HTTP feed without a length that the server closes cleanly now
  ends** instead of rejoining, as in stock GE-Proton11-14 (SE4-P7 rejoined).
  A connection reset still rejoins. Timeouts and chunked feeds are meant to
  rejoin too, but only resets were tested.
- **Memory:** SE4-P13's peak memory was higher than stock GE-Proton11-14's in
  every test above that measured it, by 39 to 119 MiB (see "Testing status").

## Diagnostics

The media engine and the audio renderer print WARN and ERR lines on the
`mfplat` channel for slow application callbacks, long engine-lock holds or
waits, and slow audio-driver calls (100 ms or more is a WARN, one second or
more an ERR). When reporting a problem, run with `WINEDEBUG=warn+mfplat` and
read [TESTING.md](TESTING.md) first for what to redact.
