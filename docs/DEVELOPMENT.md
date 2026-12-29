# SE4-P21, the newest pre-release

**SE4-P21 is SE4-P20.1 with three repairs: for HLS streams with a broken
list, for server names that don't exist, and for RTMP streams that break off
(see "For people who have SE4-P20.1"). It brings no repair of skips in HLS,
and films with MP3 sound at 24 kHz or less stay almost silent, with a picture
that can stand still after a skip, as in SE4-P20.1 and GE-Proton11-19 (see
"What SE4-P21 does not bring").**

**SE4-P21** (build name `proton-ge-11-19-rtsp-se4-p21`, tag `se4-p21`), on
GE-Proton11-19, is a GitHub pre-release with its package, like SE4-P20.1.
**It is not the final SE4;** SE4 will be the project's first full release.
SE1, SE2 and SE3 are pre-releases too. Everything the README and SE3's release
notes ([RELEASE.md](../RELEASE.md)) say about SE3 stays true for SE3.
SE4-P21 replaces SE4-P20.1 on `main`; SE4-P20.1 was SE4-P20 with one repair,
and SE4-P20 got no published package.

SE4-P21 has had much less testing than a full release, and it has not been
played in any game (see "Testing status"). The tests described on this page
ran on SE4-P20, unless they name SE4-P20.1 or SE4-P21. How to install it is in
[INSTALL.md](INSTALL.md).

## For people who have SE4-P20.1

SE4-P21 changes three things, nothing else:

| What | SE4-P20.1 | SE4-P21 | How we know |
|---|---|---|---|
| An HLS stream whose best quality has an address that may not be opened (a `file:` address, or an unknown kind of address, in a broken list) | error, nothing plays | a lower quality plays, and skips work | measured in the player, 64 and 32 bit, and in Wine's own tests. If every address is of that kind, the stream still fails, with another error code |
| An HTTP or HTTPS address whose server name doesn't exist | error after 4.0 seconds | error at once | FFmpeg library only, 18 of 18 cases |
| An RTMP connection that breaks while our side answers the server | what had already arrived could be lost: 160 of 176 pictures | all 176 pictures, and the right ending | 36 of 36 variants, with and without TLS, on the virtual machine with the package's own FFmpeg library; in the player: not tried by itself |

- **One small step back.** If a server name can't be found at the first try,
  but starts to exist within the next 4 seconds, SE4-P20.1 found it, and
  SE4-P21 doesn't. A name server that doesn't answer for a moment is still
  asked again.

**What you need to do.** Install the SE4-P21 package as described in
[INSTALL.md](INSTALL.md#se4-p21), or your own build of it, then choose
`proton-ge-11-19-rtsp-se4-p21` in Steam once, in the game's Compatibility
menu. SE4-P20.1 can stay installed beside it.

### What SE4-P21 does not bring

**MP3.** Films with MP3 sound at 24 kHz or less stay almost silent, and after a skip their picture can stand
still, as in SE4-P20.1 and GE-Proton11-19. A repair was
finished, but our tests found rare cases in which it lost sound that SE4-P20.1
plays, so it was taken out. It is planned for a later pre-release. See "MP3 sound at 24 kHz or less" under "Known issues".

**HLS.** SE4-P20.1's texts said "a fix is planned for the next version" for several
HLS faults. SE4-P21 is not that version for any HLS fault. The larger repair
of skips in HLS was finished, but our own tests found cases in which it was
worse than SE4-P20.1, so it was taken out again. It is planned for a later
pre-release.

So everything about skips, advertisements, live starts and the rest of HLS is
as in SE4-P20.1: SE4-P21 uses the same FFmpeg HLS file, byte for byte. The
entries under "Known issues" still apply.

## For people who have SE4-P20

This is the repair that SE4-P20.1 brought. SE4-P21 has it too.

**What was wrong.** HLS streams that are still being recorded, and whose list
keeps every part from the start of the recording (playlist type EVENT),
started badly once they had been running for a while. Measured in the player
beside GE-Proton11-19, with one quality, 2-second parts and a local server, two
runs each:

| Recording has been running for | SE4-P20 | GE-Proton11-19 |
|---|---|---|
| 8 minutes, MPEG-TS parts | plays, but from the beginning of the recording instead of near the live end, and the time shown is about 26 hours too high | near the live end at once, right time |
| 8 minutes, fMP4 parts | near the live end, but the first picture comes after about 5 seconds (SE4-P20 fetches about 250 parts first) | at once (3 parts) |
| 60 minutes, fMP4 parts | no picture; an error after 30 seconds | plays at once |

- With fMP4 parts, every part from the beginning has to arrive within those
  30 seconds. Over the internet, a younger recording can fail in the same way
  (calculated, not measured).
- With MPEG-TS parts, the time is too high once the recording is older than
  about a minute (measured in the FFmpeg library, not in the player).
- The cause: at every start, our builds first went back to position 0, the
  start of the list.

**For whom.** Measured: SE4-P20, SE4-P13 and SE3 have it. SE2 has the same
code; it was not tested. GE-Proton11-19 doesn't have it. Not affected,
measured on SE4-P20: finished films, and an ordinary live stream whose list
keeps only the newest parts. Not affected, known from the source: RTSP and
RTMP.

**The repair.** A stream whose length isn't known now starts where it was
opened, as in GE-Proton11-19. It is one Wine patch, 0140, in `winedmo`. In
the tests, SE4-P20.1 started all three streams above near the live end at once,
with the right time, as GE-Proton11-19 does. The same held with two qualities,
with MPEG-TS parts after 60 minutes, and in recordings 40 and 70 seconds old.

- Finished films start as before: a finished film with MPEG-TS parts and one
  with fMP4 parts started at the same place as on SE4-P20.
- Files that don't state their length, such as a WebM recording that was never
  completed or a bare AAC file, go through the changed code too. Over HTTP,
  both started at the same place as on SE4-P20.
- A bare H.264 stream (a raw `.h264` file, without MP4 around it) from a web
  server plays again. SE4-P20 stops with an error (`c00d426a`);
  GE-Proton11-19 plays it.
- Loading a live HLS recording that is still running again plays at once,
  with the right time. On SE4-P20 the time was wrong.
- Skipping in such a recording, and Stop then Play, still go wrong; see
  "Live HLS recordings: skipping, or Stop then Play" under "Known issues".

**What you needed to do.** Install SE4-P20.1, or now SE4-P21 (see above).

## What it is

- **Base:** GE-Proton11-19 (SE4-P13 was on GE-Proton11-14). GE's own launcher
  is used unchanged.
- **Wine:** the project's 77-patch series, applied after GE's own
  `ge-video-rework`: SE4-P20's 75, then the repair 0140 (SE4-P20.1), then one
  new patch, 0141 in `winedmo`, for the HLS address (SE4-P21). 53 of SE4-P13's 56
  patches are carried over; three of them (0003, 0005 and 0072) were adapted
  to the new base. 0046 and 0051 are replaced by new versions (0046b and
  0051b). 0109c (mciavi32) is no longer in the series: GE-Proton11-19 contains
  that fix itself. 21 patches are new (see "Changes since SE4-P13"); with
  0046b and 0051b, 23 of the 76 are not SE4-P13's.
- **Eight of GE-Proton11-19's own patches are skipped,** each only if its
  content matches the hash in the pin: GE's pending rtworkq hotfix (the
  project's 0025 replaces it, as in SE4-P13) and seven of GE's `winedmo`
  patches (0149 and 0153 to 0158), whose work the project's own patches do.
  GE-Proton11-19 brings its own RTMP playback and its own choice of one HLS
  quality; this build uses its own code for both instead. The reason for
  each skip is in the comments at the top of the series file.
- **FFmpeg:** the four pinned security backports and thirteen pinned FFmpeg
  patches: SE4-P20.1's eleven, one of them new since SE4-P13, and two new in
  SE4-P21, one for RTMP and one for server names. GE-Proton11-19's build already enables FFmpeg's
  crypto protocol (encrypted HLS) and the RTMP and RTMPS protocols, so the
  project's crypto build patch is no longer applied.
- **DXVK:** one, the same as in GE-Proton11-19 (see "DXVK").

Files that define it:

- Pin: `config/ge-proton11-19-se4-p21.env`
- Series: `patches/series-ge-proton11-19-se4-p21-release` (77 entries). The
  first 68 patches are in `patches/ge-proton11-18-se4-p20/` (the directory
  name is historical), the next eight, 0133 to 0140, in
  `patches/ge-proton11-19-se4-p20/`. 0140 is the repair of SE4-P20.1. The last,
  0141, is SE4-P21's, in `patches/ge-proton11-19-se4-p21/`.
- List of the finished Wine files: `config/wine-files-ge-proton11-19-se4-p21.tsv`
- Manifests: `config/ge-build-contrib-ba902cca-full-ge.tsv` (15 build inputs),
  `config/ge-media-cleanup-ba902cca.tsv` and
  `release-manifests/GE-Proton11-19.manifest.tsv`
- Build script: `scripts/build-se4-p21.sh`

FFmpeg patch files named by the pin:

- `patches/ffmpeg-security/` (four backports)
- `patches/proposed/ffmpeg-keep-rtsps-redirects-secure.patch`
- `patches/proposed/ffmpeg-http-seek-respect-connection-close.patch`
- `patches/proposed/ffmpeg-http-restore-filesize-on-failed-seek.patch`
- `patches/proposed/ffmpeg-http-chunked-end-not-premature.patch`
- `patches/proposed/ffmpeg-hls-allow-seeks-before-first-segment.patch`
- `patches/proposed/ffmpeg-hls-announce-changed-init-codec-config.patch`
- `patches/proposed/ffmpeg-enable-mpeg-video-parser.patch`
- `patches/proposed/ffmpeg-enable-aac-parser.patch`
- `patches/proposed/ffmpeg-wake-blocking-network-waits-with-a-thread-wake-fd.patch`
- `patches/proposed/ffmpeg-export-http-resource-size-and-hls-playlist-end.patch`
- `patches/proposed/ffmpeg-hls-empty-playlists-and-cookies-rtmp-clean-close.patch`
  (new since SE4-P13)
- New in SE4-P21: `patches/proposed/ffmpeg-rtmp-keep-reading-after-a-failed-reply.patch`
- New in SE4-P21: `patches/proposed/ffmpeg-http-stop-retrying-a-host-that-does-not-exist.patch`
  (applied last)

These FFmpeg patches that are new since SE4-P13 are written by this project;
they are not upstream FFmpeg commits. No longer applied:
`patches/ffmpeg-build/ge-proton11-9/0001-ffmpeg-enable-crypto-protocol-for-AES-128-HLS.patch`.

The SE4-P13 files (its pin, series, launcher patches and the second-DXVK build
module) stay in the repository; SE4-P21 doesn't use them. SE4-P20.1's pin,
series and build script (`scripts/build-se4-p20.sh`) stay too, and the shared
scripts in `scripts/` accept SE4-P21's pin and SE4-P20.1's. The older shared scripts are kept
in `compat/before-se4-p20/`, and `scripts/build-se3.sh`,
`scripts/build-se4-p6.sh`, `scripts/build-se4-p7.sh` and
`scripts/build-se4-p13.sh` use them. With them, the preparation checks of
SE3, SE4-P6, SE4-P7 and SE4-P13 pass. No full build of an older version was
run with them.

## DXVK

SE4-P13 shipped a second, older DXVK and used it for VRChat by default, because stops of up to 34 seconds were seen in VRChat with DXVK 3.1.1. This build uses the same DXVK as GE-Proton11-19, version 3.2.1-8, for every game; the second DXVK and the switch `PROTON_DXVK_LEGACY` are gone. That DXVK contains a fix for a shader compiler that locks up, so the stops should be gone; this is a conclusion, not a measurement. The maintainer played VRChat on 6 December with DXVK 3.2-11, a slightly older DXVK in an earlier build, and it ran well. Anyone who sees such stops again can go back to SE4-P13.

This build itself has not been played in VRChat yet.

## How to build it

```sh
scripts/build-se4-p21.sh --work-dir /srv/proton-build/se4-p21
```

One call fetches and checks the pinned inputs, makes the Wine receipt itself
(offline) and builds offline under Podman. Unlike SE4-P13, no receipt has to
be made beforehand; `--fresh-setup-receipt FILE` still uses a given one. The
work directory must not exist yet and must be outside every home directory.
The host tools, the disk space, the options and what to do after a failure
are in [BUILDING.md](BUILDING.md#build-se4-p21-main). `nix run
.#build-from-source` runs the same script; SE3 is built from the `se3` tag.

## Changes since SE4-P13

SE4-P20 was run side by side with SE4-P13 and SE3, the two public builds, on one virtual machine without a graphics card. It did better than both in four points: MP3 files keep their sound after a skip, RTMP and RTMPS streams play, very short films (0.13 seconds) loop, and programs that read films themselves lose no pictures or sound after a pause. It did worse in some points too; each of them is under "Known issues" and names SE4-P13 or SE3.

This list names what the patches of this build change compared with SE4-P13. Where a number is given, it was measured on SE4-P20 alone or side by side with GE-Proton11-19.

**One DXVK for every game, also for VRChat**

- SE4-P13 used an older DXVK for VRChat, because stops of up to 34 seconds were seen there with DXVK 3.1.1.
- This build uses the same DXVK as GE-Proton11-19, version 3.2.1-8, for every game, and the switch `PROTON_DXVK_LEGACY` is gone.
- That DXVK contains a fix for a shader compiler that locks up, so the stops should be gone; this is a conclusion, not a measurement.
- The maintainer played VRChat on 6 December with DXVK 3.2-11, a slightly older DXVK in an earlier build, and it ran well.
- If you see such stops again, go back to SE4-P13.
- This build itself has not been played in VRChat yet.

**RTMP and RTMPS streams play**

- RTMP and RTMPS live streams now open and play.
- For RTMPS, the server's certificate must be trusted and must match the server's name.
- If the connection is lost, the player first plays what had already arrived, except for the last pictures (see "Known issues"), and then reports an error. This doesn't hold if the server only goes silent; see "Known issues".
- New in SE4-P21: this now also holds when the connection breaks while our side answers the server. Before, what had already arrived could be lost there: 160 of 176 pictures. Now all 176 come, with the right ending, in 36 of 36 variants with and without TLS (on the virtual machine, with the package's own FFmpeg library). In the player this case was not tried by itself. When the connection simply breaks, the finished package left out the last 0.2 seconds of the film on the virtual machine, GE-Proton11-19 3.7 seconds. On a laptop with 14 cores it lost about 0.6 seconds; see "Known issues".
- Only one RTMP server was tried, MediaMTX.

**HLS streams with several qualities: one quality is chosen**

- When an HLS stream offers several qualities, the player now plays one of them, so picture and sound come from the same quality.
- It prefers AAC or MP3 sound, then the highest picture up to 1080 lines (`PROTON_HLS_UNCAP=1` lifts that limit), then H.264, then the higher bit rate.
- This holds for every HLS stream over HTTP or HTTPS.
- Only the chosen quality is loaded if the path of the stream's address contains `.m3u8` or `/hls_playlist/` and the list names the codecs and the picture size of every quality. Otherwise the whole list is opened, and the other qualities are turned off afterwards.
- In some of these streams a skip lands a few seconds late, or the video starts a few seconds in; see "Known issues".

**Sound and picture stay together after a skip in videos with MP3 sound**

- After a skip in an AVI, MKV or TS video with MP3 sound, sound and picture now stay together.
- Before, the sound could be far away from the picture after such a skip.

**The last pictures of a video are shown**

- The last pictures of a video are now shown, and the last one stays on screen after the end.
- Before, an earlier picture could stand still while the sound played out.
- In a looping 5-second test film, all 150 pictures were shown in each of 54 rounds.

**Replay, end and skip to the end**

- Playing a video again after its end now begins at the start, also after a skip. The time shown starts at 0 too.
- A skip to the end now stops playback, as a normal end does.
- The end of a video is now reported when its sound has been played, not when the sound was handed to the sound system.

**Playback speed**

- A playback speed that a program sets before a video without sound has loaded is now used.
- The time shown is now right when playback goes on at a speed other than normal.

**Films that start with too few pictures (a repair compared with GE-Proton)**

- When a program starts a film from a file and skips at once, as players that keep a film in step do, the film could play with less than half its pictures until the next skip or loop.
- In our test, with the skip at the moment that is hardest for the player, this happened in 135 of 416 starts in GE-Proton11-19 and in none of 416 in this build. The two numbers come from separate runs of the same test.

**HLS recordings that are still running start where they were opened (new in SE4-P20.1)**

- A stream whose length isn't known now starts where it was opened, as in GE-Proton11-19. SE4-P13 had the fault that this repairs; see "For people who have SE4-P20".

**HLS: a best quality that may not be opened (new in SE4-P21)**

- If a broken HLS list gives the best quality an address that may not be opened, such as a `file:` address or an unknown kind of address, a lower quality now plays, and skips work.
- Before, the stream gave an error and nothing played.
- If every quality has such an address, the stream still fails, now with another error code.

**A server name that doesn't exist gives its error at once (new in SE4-P21)**

- An HTTP or HTTPS address whose server name doesn't exist now gives its error at once, not after 4.0 seconds (18 of 18 cases, FFmpeg library).
- If a name can't be found at the first try and starts to exist within the next 4 seconds, SE4-P21 doesn't find it; SE4-P20.1 did.

**HLS: empty playlists and cookies**

- An HLS stream whose sound or picture list has no parts yet no longer crashes the program. Such a list is skipped.
- If that list was the only sound, opening fails, so that the program can try again later instead of playing without sound.
- Cookies that an HLS server sends are now kept for the requests that follow.

### For programs that read videos themselves

These points concern programs that use the source reader of Media Foundation.

**Times and tracks**

- Sound and picture keep their times when a track is turned on or off after a skip. Before, the times could go back to 0, or the tracks drifted apart.
- Windows Media files whose picture starts later than the sound stay in step after a skip.
- A track that is turned on while the video plays now gives data, with the exceptions listed under "Known issues".

**More reads get an answer**

- Looping by "skip to the start and read" from the reader's callback no longer hangs, and a read right after a skip is answered.
- More waiting reads now get their answer at the end, after an error and when the source is closed. The exceptions are listed under "Known issues".
- When a paused file goes on, every open request gets its data. In our test all 46 runs, each with 1,000 open requests for pictures and 1,000 for sound, got everything; GE-Proton11-19 left some without data.

**Memory, closing and errors**

- Reading a video no longer leaves a little memory behind at every read, skip and flush.
- Closing a Windows Media reader from inside its own callback now frees everything.
- A program that gives the media session its own output no longer gets a call to remove a clock that was never set, which could crash an output that doesn't expect it.
- After a read error, the reader reports the stream the error belongs to.

### From the newer GE-Proton base

This build is based on GE-Proton11-19; SE4-P13 was based on GE-Proton11-14. GE-Proton11-19 brings a newer Valve Wine and a newer DXVK, and its FFmpeg is built with encrypted HLS, RTMP and RTMPS. GE-Proton11-19 has its own RTMP playback and its own choice of one HLS quality; this build uses its own code for these instead. Unlike GE-Proton11-19, this build reports a live HLS stream as live. For all other changes of the base, see GE-Proton's own release notes for 11-15 to 11-19.

## Known issues

Where this section gives a measurement of this build, it was made on SE4-P20 unless it names SE4-P20.1 or SE4-P21; SE4-P20.1 adds only patch 0140, and SE4-P21 adds the three repairs in "For people who have SE4-P20.1". The HLS entries are unchanged in SE4-P21 (see "What SE4-P21 does not bring"). First what a viewer can meet in ordinary use. Then rare cases that can stop playback, hang, crash, lose sound or pictures, or show a wrong picture. Then a short group for programs that read or process videos themselves. Other rare points are listed below, under "Known limits".

### What a viewer can meet

**After a skip in some videos, the playback time starts a little late**

- After a skip in some HLS and TS videos, such as 1080p at 60 frames per second, the playback time starts moving about 0.1 to 0.2 seconds later than in GE-Proton11-19.
- The picture itself comes about as fast: at most 0.06 seconds later in one test video, and earlier in another.
- This was measured with and without a graphics card.

**Joining a film that is already running: the skip can get lost**

- If a program calls Play and sets the time right after it, as soon as the film reports that it is ready, the skip can get lost. The film then plays from its beginning, although the program is told that the skip was done.
- Measured on 29 December with a test player, over a fast local connection, half with an MP4 film and half with HLS in 2-second pieces: the skip was lost in 36 of 200 runs on SE4-P21 and in 36 of 200 on SE4-P20.1. GE-Proton11-19 lost none of 200, so it is better here.
- If the program sets the time before Play, or already when the film's details are known, nothing was lost (0 of 40 runs for each build, film and order of calls).
- This can happen when you join a VRChat world in which a film is already running. It was not tested in VRChat, and we don't know which video players call in this order.
- The cause: the first start of the film overwrites the skip. So skipping again should help; this follows from the cause and was not tested by itself.
- A repair is planned.

**HLS videos with several qualities: a skip can land a few seconds after the chosen place**

- In some HLS videos that offer several qualities, a skip can land at the next key picture (a point the video can start playing from) instead of the place you chose, often 2 to 5 seconds later.
- If you skip into the last stretch after the video's final key picture, no new picture may appear. If the video carries its sound separately, the sound goes on; otherwise the sound stops too.
- It depends on how the video was made, so in a given video it happens at every such skip or never. It also happens in a stream that is still being recorded.
- GE-Proton11-19 does the same.
- In the video tested side by side, SE4-P13 and SE3 landed at the right place and this build 1 to 2 seconds late. SE4-P13 and SE3 play the first entry in the list, and this build plays the best one up to 1080p. In this video the list named the same video twice, once shifted by a hair, and only the entry this build chose had the fault.
- A fix is planned. It is not in SE4-P21; see "What SE4-P21 does not bring".

**Some HLS videos start a few seconds in**

- Some HLS videos, for example many that carry their sound separately, begin at their second key picture, often 2 to 5 seconds into the video.
- Or the video shows that picture as a still image until the sound gets there.
- GE-Proton11-19 does the same or begins even later.
- In the video tested side by side, SE4-P13 and SE3 began at the start, for the same reason as above: they play the first entry in the list.
- A fix is planned.

**Live HLS recordings: skipping, or Stop then Play**

These are HLS streams that are still being recorded and whose list keeps every part from the start, as in "For people who have SE4-P20".

- A skip in such a recording with MPEG-TS parts, once it is older than about a minute, goes near the beginning of the recording instead of the chosen place, and the time shown is about 26 hours too high. Playback goes on at once. Measured with a skip back on SE4-P20, SE4-P13 and SE3, and with a skip 4 seconds ahead on SE4-P20.1 and SE4-P20 (8-minute recording). With fMP4 parts, the same skip lands at the right place with the right time, but only after about 5.1 seconds. GE-Proton11-19 ignores such skips and plays on. A fix is planned.
- Stop, then Play, in such a recording 8 minutes old (measured with the media source alone): with MPEG-TS parts, playback starts again from the beginning of the recording, with the time about 26 hours too high. With fMP4 parts, nothing arrives within 5 seconds. SE4-P20 does exactly the same; GE-Proton11-19 plays on after 1.1 seconds. This fault is old; SE4-P20.1 and SE4-P21 don't repair it. In SE4-P21, Stop then Play was not worse than in SE4-P20.1 in four cases. A fix for the wrong time and the wrong place is planned.
- Pause, then Play, isn't affected: in the test, playback went on at the place where it was paused.

**Live HLS with sound in a list of its own: the start can stand still or rush**

- In a live HLS stream whose sound comes in a list of its own, cut into pieces of clearly different length than the picture's, the first seconds look wrong. If the sound pieces are longer, the first picture stands still while the sound already plays. If the picture pieces are longer, the picture rushes at the start. After that it plays normally.
- Measured on SE4-P20.1, it lasts about three times the difference between the two lengths: 4.8 seconds with pieces of 1.6 and 3.2 seconds. With the usual, nearly equal lengths (for example 6.0 and 5.99 seconds) there is nothing to see.
- GE-Proton11-19 does the same.
- One case is worse than on SE4-P20: such a stream that is still being recorded, opened in its first minutes. SE4-P20 starts it without the still picture. Once the same recording is some minutes older, SE4-P20 starts it wrongly (see "For people who have SE4-P20").

**Live HLS streams: a skip to the newest part can wait, or stop playback**

- In an HLS stream that is still being recorded, a skip to the newest part can show no new picture for a while: about 5 seconds with 2-second parts in an older test, about 8 seconds with 4-second parts in the side-by-side test. In the older test the stream then played on normally. In the side-by-side test, the player waited for more data again after about a second (24 pictures); the test ended about 2 seconds later, so we don't know when it would have gone on. This was the same on all three builds, in every run.
- Where SE4-P13 and SE3 were tested, they waited just as long. GE-Proton11-19 ignores such a skip and plays on at the old place.
- A skip to the very last pictures of such a recording, tested 0.06 seconds before its end, with one quality and parts of 4 or 6 seconds, stops playback with an error (`c00d36e5`): in 8 of 8 runs on SE4-P20 and 8 of 8 on SE4-P13. GE-Proton11-19 ignored the skip in 8 of 8. With two qualities it didn't happen, nor with parts of 2 seconds. How far from the end this reaches isn't known yet. SE3 wasn't tested. A fix is planned.
- With several qualities and 2-second parts, the same skip didn't stop playback: this build showed a picture after 0.7 seconds, but from the next part, so 0.06 seconds after the chosen place. Playback then paused once for about 0.4 seconds, some 7 seconds later. GE-Proton11-19 ignored this skip too and played on until it reached the place, about 4.9 seconds later. With one quality and 2-second parts, this build also needed about 4.9 seconds.
- In a test of the FFmpeg library, not of the player, a skip into about the last 0.1 seconds of the newest part waited until the next part arrived: about 2 seconds with 2-second parts and about 6 seconds with 6-second parts. If the stream stops for good at that moment, no picture comes until the next skip (known from reading the source). GE-Proton11-19 waits too or ignores the skip.

**Twitch: the time shown jumps during or after an advertisement**

- When the programme comes back after an advertisement, the time shown jumps forward by about as long as the channel had been live: about 13 hours in a live test, about 6 hours with a recorded advertisement. In a live test of SE4-P21 it jumped by about 20 hours already when the advertisements began, and stayed there. The picture goes on.
- SE3 and GE-Proton11-19 show the right time after it, but their picture stands still during the advertisement; GE-Proton11-19's hadn't come back 46 seconds after the programme had. SE4-P20 does the same as this build.
- The cause: the advertisement's clock starts at 0, and our builds don't take back the shift they add for it. It is in our builds since SE4-P3.
- A repair is planned.

**Live RTMP streams: the end can be cut short or lost**

- When a live RTMP stream breaks off, the player loses the last pictures that had already arrived, and about as much sound. Measured on 29 December in 64 bit, on a laptop with 14 cores given to the player, with a film of 25 pictures a second and the connection reset after about 11 seconds: SE4-P21 lost 0.60 to 0.64 seconds of picture and 0.54 to 0.63 seconds of sound (four runs), SE4-P20.1 0.64 and 0.62 to 0.63 seconds, GE-Proton11-19 0.08 seconds of picture and no sound. It made no difference whether the line was as fast as the film or most of the film had arrived early.
- How much is lost depends on the computer. Our H.264 decoder uses one thread per processor core, at most 16 in 64 bit and 4 in 32 bit, and each thread holds one picture back. When the stream breaks off, those pictures are thrown away. With 2 cores, SE4-P21 lost 0.16 seconds of picture and 0.15 seconds of sound (one run; SE4-P20.1 0.12 and 0.06). On 16 cores it is probably about 0.7 seconds, and at 50 or 60 pictures a second about half as long; both are calculated, not measured. 32 bit loses less: 0.22 seconds on an MP4 film, measured on a later test build with the same decoder.
- SE4-P20.1's notes said that it loses about 0.17 seconds more picture than GE-Proton11-19 and no sound. That number was too small, probably because it came from runs with fewer threads. SE4-P20.1 itself loses as much as SE4-P21.
- In those older runs, this build lost 0.21 to 0.25 seconds of picture where GE-Proton11-19 lost 3.5 to 3.8 seconds when a lot of video had already reached the player, and 2.75 seconds when playback was paused as the connection broke. In the runs of 29 December, GE-Proton11-19 lost 0.08 seconds even when most of the film had arrived early; its loss varied between runs.
- If the server goes silent for 15 seconds instead of closing the connection, the last seconds that had already arrived are not played (known from reading the source, not seen in a test).
- The end can be reported up to about half a second later than in GE-Proton11-19, and after a lost connection the player gets a network error where GE-Proton11-19 reports a normal end.
- SE4-P21 repairs one cause of a lost end: a connection that breaks while our side answers the server (see "For people who have SE4-P20.1"). The points above stay.

**Films over HTTP and live RTSP streams that break off: the end is cut short**

- A film over HTTP that breaks off loses its last pictures for the same reason, under the same conditions: SE4-P21 lost 0.62 seconds of picture and 0.02 seconds of sound with an MP4 film, and 0.64 seconds of picture and no sound with a TS film (one run each). SE4-P20.1 lost as much; GE-Proton11-19 lost 0.10 and 0.08 seconds of picture, and the same sound.
- A live RTSP stream that breaks off loses 2.64 seconds of picture and 2.70 seconds of sound on SE4-P21 and SE4-P20.1 alike; GE-Proton11-19 loses nothing (one run each, line as fast as the film).

**Live RTMP streams: after a dropout, the picture can come back late or stand still**

- If the streamer drops out for about 5 seconds and comes back, picture and sound come back later than in GE-Proton11-19. How much depends on the stream's clock.
- If the streamer's clock starts again at zero, the picture returns about 0.22 seconds later and the sound about 0.44 seconds later (ten pairs of runs). In a separate test of three runs, one run brought the picture back 0.29 seconds later. After the return, the picture stops once more for about 0.2 seconds, at worst 0.34, where GE-Proton11-19 stops for about 0.06.
- If the streamer's clock runs on, the picture moves again about 0.43 seconds later and the sound comes back about 0.39 seconds later (three pairs of runs).
- If the streamer comes back on the same connection with a clock that starts at zero, and you joined more than about 60 seconds into the stream, the picture can stand still for good, without an error. This is worked out from how FFmpeg handles the clock and hasn't been seen in the player. GE-Proton11-19 does the same.
- A dropout of about 1 second adds no delay.

**Live RTSP streams: late sound when joining, and one small jump near the start**

- When you join a live RTSP stream, the sound starts after about 1.6 seconds, the same as in SE4-P13. SE3 starts the sound after about 1.1 seconds, but then has a hole of about 0.45 seconds in it.
- In a live RTSP stream, playback can jump once by a fraction of a second when the server's first timing report arrives, because sound and picture are lined up again at that moment.
- With MediaMTX, the first person to watch a stream had sound and picture about 0.1 seconds apart for roughly the first 10 seconds, and the jump then left out two to four pictures.
- It didn't happen every time, and in that test it didn't happen when others were already watching the stream.
- In the side-by-side test, which joined a running stream, about 0.1 seconds of sound was left out some 11 seconds after joining, in 3 of 5 runs. SE4-P13 did the same.
- SE3 and SE4-P13 have the same jump. We plan to look into it.

**Without a graphics card: single pictures of a film can be missing**

- On a computer or virtual machine that draws without a graphics card, single pictures of a film can be missing. The code that causes it handles films from every place alike; we saw it with films loaded over HTTP as one file.
- Usually about 1 picture in 19 was missing, in the worst single start 1 in 7. There were never more than 0.13 seconds without a new picture. The sound was not affected in this test.
- A stream over HTTP whose length isn't known didn't show it.
- Films from disk lost no pictures in our tests without a graphics card (54 runs), but the same code handles them, so it can't be ruled out there.
- It was seen only without a graphics card. It was not seen with SE4-P20's finished build in 19 short film starts over HTTP on real graphics cards (NVIDIA RTX 3070 Laptop and integrated AMD graphics), nor in 175 runs with an earlier development build of SE4-P20 and with other builds on the same laptop and cards.
- Those runs on real cards were short, and a computer whose graphics driver doesn't work also draws without a graphics card, so this entry stays.
- SE4-P13, SE3 and GE-Proton11-19 don't have it.
- In the same tests over HTTP, the films also stutter once right at the start, for about 0.3 seconds at the first start and 0.2 seconds at the next, as in SE4-P13 but not in SE3. This too was seen only without a graphics card: not with SE4-P20's finished build in the same 19 starts on real cards, nor on real cards with earlier builds.

### Rare

**Streams whose end isn't known: playback can stop when one track ends or pauses**

- In streams whose end can't be known in advance, such as live HLS, live RTSP, RTMP and some HTTP answers, playback stops for good, without an error or an end, once about 64 MiB of one track waits while the other track has ended or paused.
- In a live HLS stream whose sound ended while the pictures went on, at about 25 Mbit/s, playback stopped 0.7 seconds after the sound ended. GE-Proton11-19 paused for about 10 seconds and then played on.
- At 5 Mbit/s the stop would come after about 107 seconds, by calculation.
- A file over HTTP can fall into this group when the server writes `Content-Range: Bytes` with a capital B or sends an empty `Content-Encoding:` header. Details are under "Known limits" below.

**A web server that never answers: the error comes after about 30 seconds**

- If a web server accepts the connection for an HLS playlist and then never answers, the player reports an error after about 30 seconds.
- If the program closes the player during that time, closing can take up to about 27 seconds.
- GE-Proton11-19 reported no error within 120 seconds in this case, and had not finished closing after 160 seconds.
- A missing playlist still gives an error at once. A refused connection or a "503" answer gives one after about 4 seconds, where GE-Proton11-19 reports it at once.
- An unknown server name gives its error at once since SE4-P21 (FFmpeg library, 18 of 18 cases). In SE4-P20.1 it came after 4.0 seconds. A name that starts to exist within those 4 seconds is no longer found.

**An error answer labelled as compressed can keep the player busy**

- If a server answers a skip with an error page that it labels as compressed, the read can go on until its time limit instead of ending.
- In SE4-P13 this was seen only in a test of the FFmpeg library, never with a real server.
- Whether it still happens in this build couldn't be settled by reading the source.

**HLS: when the best quality's sound list is missing, a lower quality is played**

- In an HLS list whose best quality comes first, but whose sound list for that quality isn't on the server, this build plays a lower quality with sound (720p in the test).
- SE4-P13 and SE3 played the best quality with sound, and GE-Proton11-19 the best quality without sound.

**HLS: a broken list can keep a stream from playing**

- If the chosen quality's own list loads but its parts fail, no other quality is tried, and the stream doesn't play. By reading of the source, GE-Proton11-19 and SE4-P13 don't play the stream in that case either.
- This is known from reading the source and hasn't been seen in a test.
- The other case of this entry, a best quality whose address may not be opened, is repaired in SE4-P21: a lower quality plays.

**Live streams that start with only sound or only picture**

- If a live stream starts with only sound or only picture, a track that appears later is not played.
- This is known from reading the source and hasn't been seen in a test.

**Switching videos while a paused video still loads**

- Switching to a new video while a paused video is still loading can leave the new video stuck at speed 0 (the speed of a paused video).
- A paused video may then stay frozen, and a video without sound may freeze or play at the wrong speed.
- A video with sound plays on, but may report the wrong speed.
- It needs specific timing and is unlikely when one video plays at a time.

**MP3 sound at 24 kHz or less: the video plays almost silent, and after a skip the picture can stand still**

- A video whose MP3 sound has a sample rate of 24 kHz or less plays one block of sound, about 0.05 seconds, and then nothing. The picture plays.
- After a skip, the picture can stand still at the new place, and the time shown with it. No error is reported. At 24 kHz this happened in all four skips, in one of them only after about 1 more second. At 22.05, 11.025 and 8 kHz the picture mostly played on without sound, but stood still in one of three skips at each rate.
- A plain MP3 file at 24 kHz, without a picture, plays about 0.05 seconds of sound, then runs through its 20 seconds in under 3 seconds and reports the end.
- Measured on 29 December in the player, 64 bit, with MKV films (H.264 picture, 320 x 180) of 12 to 20 seconds over a local line. SE4-P21 has SE4-P20.1's MP3 decoder unchanged. Films with 48 kHz MP3 and files with 44.1 kHz MP3 play right, skips too.
- GE-Proton11-19 does the same: 22.05 and 24 kHz films play one block of sound, after a skip no new picture came at all, and the 24 kHz file runs through too. SE4-P13 and SE3 were measured almost silent as well; skips weren't measured there.
- A repair is planned for a later pre-release.

**When the sound stops: sound device, sound server and silence**

- If the sound server goes away during a film, the film stands still, with no end and no error. SE4-P13, SE3 and GE-Proton11-19 do the same.
- If the sound output stops, the player restarts about 1.5 seconds later, as SE4-P13 did, but only if a picture is waiting and the playback clock can still be read.
- There is no restart in streams that can't be skipped, such as live streams, or in programs that fetch every picture at once, and playback stands still there (known from reading the source, not seen in a test).
- While the sound server is stalled, a program's pause, stop or volume call on a player can wait until the stall ends, as in SE4-P13.
- When the sound comes back after 30 seconds of silence, 9 to 12 pictures were left out in our tests.
- If the sound device disappears for good just as a film ends, the player can stay "playing", with no sound and no end. GE-Proton11-19 reports the end there. This is known from reading the source.

**Closing a player as its sound starts or stops**

- Closing a player at the very moment its sound starts or stops can wake another part of the program by mistake, which can make that part hang or misbehave.
- This is known from reading the source and has never been seen in a test. SE4-P13 has the same code.

**Two threads that first use the same work queue at the same moment**

- If two threads use the same system work queue of Media Foundation for the first time at the very same moment, closing doesn't wait for some of the work. That can crash the program or leave a little memory behind.
- This is known from reading the source and has never been seen in a test. GE-Proton11-19 doesn't have it; SE4-P13 has the same patch.

### Only programs that read or process videos themselves

- **Closing can hang.** If a program passes its own media source and asks for it to be disconnected on shutdown, closing can hang when a track that had played was turned off before closing, or after a failed skip. This is known from reading the source and hasn't been seen in a test.
- **The player can stand still or never report the end.** Seen: after a track is turned off and on again (with an MKV file from disk), and when a program asks for undecoded sound twice right after a skip while the data comes slowly. By reading only, not seen in a test: an own source that sends an unusual error at the start or never reports that buffering finished, a speed change with several sources, a failed memory allocation as buffering finishes or at the end, two track changes around a skip, an error in the picture or sound output, a marker sent while the output is stopped, and tracks swapped at the moment an RTMP connection breaks.
- **Sound or pictures can be lost.** By reading only, not seen in a test: the first sound packet when sound is turned off just after it was turned on during a skip; upcoming sound in MP4 files that store sound well ahead of the picture, when a track is briefly turned off; a last picture or answer when a decoder reports two format changes in a row at the end; one packet when a program throws away the answer to a read made just before a skip; a request made at the very moment a paused film goes on. With the plain source reader, the pictures still queued when a live RTSP or HTTP stream ends are dropped, as in SE4-P13.
  - Measured: a program that decodes MP3 itself at a quarter of the rate, handing over ten frames at a time, loses half a block of sound at each input. SE4-P13 and SE3 do the same.
- **A wrong picture after a skip.** If a newly turned-on sound track is turned off while a skip is still running, the picture can go on from the old place (MP4 and similar files, programs that read through a callback). A program that rewrites an open raw MPEG video file can get the old picture once when it repeats a skip. Both are known from reading the source and haven't been seen in a test.
- **A reader that stops working.** If a program turns a sound track off and on again while the player is still announcing it after a skip, that read fails, and every later read and skip of that reader fails too. This is known from reading the source and hasn't been seen in a test. Also, reading a track that is turned off gives an error at once, and so does a read that was requested but hadn't begun when the track was turned off; a program that stops at any error could stop playing.
- **A picture turned off and on comes back late or damaged.** In H.264 MP4 videos whose width and height are multiples of 16, such as 1280x720, a picture turned off for more than 2 seconds comes back only at the next key picture, up to about 10 seconds later with common encoder settings. In 1920x1080 videos it comes back at once but damaged, with blocks and smears, until the next key picture (up to 10.1 seconds in our tests). After less than about 2 seconds off before the first skip, it comes back late by that time and stays late; by reading of the source, slide shows, screen recordings and clips with one key picture can stay hidden until the next key picture, the end or the next skip. In the tests GE-Proton11-19 brought no picture back at all.
- **Programs that use the sample grabber or the sink writer themselves, without a media session, can lose samples, hang or crash.** Measured: samples can be lost when the program closes, stops or restarts at 0 while its clock is paused or at speed 0, and a marker can stay unanswered if the program stops or closes during a callback. By reading of the source: a callback that waits for its own marker hangs; with the option to ignore the clock, closing from another thread can return while a callback still runs, which can crash a program that frees its data right away; after some changes of the clock no more samples come. This is new since SE4-P13, and GE-Proton11-19 doesn't have it, with one exception: a callback that waits for its own marker also hangs there if the program uses the sink writer with the option to ignore the clock.

## Testing status

The tests of SE4-P21 are in [TESTING.md](TESTING.md#testing-of-se4-p21): 40 films in 64 and in 32 bit against SE4-P20.1, nothing worse and two films that now play; Wine's own test `mfplat` `network` without a failure, in 64 and 32 bit; the finished package, seven sets on the virtual machine, all passed, with no crash and no hang; Twitch live, one run of 6 min 43 s without an error or a hang, but with the known jump of the time shown. Everything in HLS uses the same FFmpeg HLS file as SE4-P20.1, so its results still apply there.

The full account of the older tests is in [TESTING.md](TESTING.md#testing-of-se4-p20). Everything in this list ran on SE4-P20, not on SE4-P20.1 or SE4-P21. The tests of the repair in SE4-P20.1, 177 runs in four sets, had no hang and no error; they are described in [TESTING.md](TESTING.md#testing-of-se4-p201), with the check of the finished package and one live Twitch run of 14 min 59 s. In short:

- **All tests but one short series ran on one virtual machine that draws
  without a graphics card.** The short series: film starts over HTTP on a
  laptop with an NVIDIA RTX 3070 Laptop and integrated AMD graphics, 19 starts
  of SE4-P20's finished package and 19 of SE3, in turns, about nine minutes in
  all; no missing pictures and no stutter at the start. The test programs drive the
  player the way VRChat's video players do; no game was run. They are not a
  release qualification.
- **The test suite:** 19 sets on SE4-P20's finished package, side by side with
  stock GE-Proton11-19. 18 passed. The set with Wine's own unit tests fails,
  only at lines about spatial sound that stock GE-Proton11-19 fails as well.
  One test needed a third try where the suite's rule allows two. Counted
  strictly by the suite's own rules, 17 passed, one is open (the set with the
  third try) and one failed, and the suite as a whole counts as not passed.
- **Side by side with SE4-P13 and SE3:** 698 sessions. Better than both in
  four points, worse in some; see "Changes since SE4-P13" and "Known issues".
- **Not tested:** VRChat or any other game with this build, live streams and
  longer playback on a real graphics card with the finished package, programs
  other than the test programs and Wine's WordPad, more than one RTMP server
  (MediaMTX), and Windows for comparison.

## Known limits

The limits below apply to this build. Those that SE4-P13 already listed are still in the code, as far as reading the source shows; where a number is from SE4-P13's tests, it says so. Limits that can stop playback, lose data or show a wrong picture are also under "Known issues" above.

**Carried over from SE4-P13**

- **Live RTSP jumps once at the first sender report.** When the server's first RTCP sender report arrives, FFmpeg lines up sound and picture again, so playback can jump once by a fraction of a second. With MediaMTX, the first viewer had sound and picture about 0.1 s apart for about 10 s, then a jump that left out two to four pictures; joining a running stream didn't show it. A later side-by-side test that joined a running stream left out about 0.1 s of sound some 11 s after joining, in 3 of 5 runs, as SE4-P13 did.
- **60 fps can be seen as 40 fps.** A player that polls at exactly the frame rate can see 60 fps at 40 fps, because Wine's sound clock moves in 10 ms steps. The renderer still uses the driver's position as it is.
- **Calls can wait while the sound server is stalled.** A program's pause, stop, volume or shutdown call on a player can wait until the stall ends.
- **Players share one work queue.** In the media session, a slow event handler in one player can delay another player's events. The source reader has a queue of its own, except for Windows Media.
- **Live RTSP, one track paused.** If one track pauses while the other keeps arriving, playback stops once about 64 MiB of the other track is queued, with no error and no end. SE4-P13's tests put that at about 21 s at 25 Mbit/s; it was not measured again.
- **Plain source reader, end of a live RTSP session.** The end is reported as a network error so that players retry, and the pictures still queued are dropped. SE4-P13's numbers were not measured again.
- **HTTP `Content-Range: Bytes …`.** A range unit with a capital B is valid but not recognised, so the file isn't known to end and can stall at the 64 MiB bound.
- **HTTP with an empty `Content-Encoding:` header.** Such an answer is treated as one of unknown size, so it falls under the 64 MiB bound. That is the likely cause of the stall SE4-P13 measured (at about 10.6 s); it is a conclusion from the source, not a new run.
- **Live HTTP streams that end in an error** lose their last pictures in the plain source reader. The size was not measured again.
- **An error answer labelled as gzip** (a 4xx or 5xx status with a Content-Length and no chunking) made the read spin until its deadline in SE4-P13, measured in FFmpeg only. Whether this build still does it couldn't be settled by reading.
- **Inputs that cannot be shown to end keep the 64 MiB bound.** For example: MXF, RealMedia, NUT, WTV and DV files; chunked, compressed or close-delimited HTTP answers (except a kept-alive chunked 206 with one valid range and a total); malformed answers; HLS with an unfinished playlist; RTSP; RTMP, which is new in this group; and ffconcat lists. On such an input, a track that ends or pauses with about 64 MiB of the other track still ahead stalls: picture and sound stop with no error and no end. Several of these cases are inferred and have not been run: there is no run of a live HTTP gap of that size and no stock run of the ffconcat case. A live HLS stream whose sound track ends was measured: at about 25 Mbit/s, playback stopped 0.7 s after the sound ended and did not go on, while stock GE-Proton11-19 paused for about 10 s and then played on.
- **A live HTTP feed without a length that the server closes cleanly ends** instead of rejoining. A connection reset still rejoins.
- **Memory.** SE4-P13 used more memory than stock GE-Proton11-14 in its tests. This build was measured in single runs beside GE-Proton11-19, as the growth during a run. It grew more in some: 32 against 9 MiB with bursts of skips over HTTP, 44 against 12 MiB with four players. It grew less or the same in others: 224 against 255 MiB in a 90-second HLS film, 232 against 233 MiB over HTTP. With one run each, this is only a hint. It was not compared with SE4-P13.
- **Speed 0 on a running session.** A program that sets rate 0 on a running session without pausing it hears the queued sound play out and then silence, with the clock stopped, until the rate returns. This was described for SE4-P13 and not checked again.

**New in this list**

- **MP3 decoded by a program itself.** In our tests the times of the sound are right at full and half rate, apart from a possible small shift of the first block (see the next point). At a quarter of the rate, with ten frames handed over at a time and a time given only with the first, the sound can come up to about 0.6 s early. SE4-P13 and SE3 put the sound about 2 to 2.6 s early in every case tested, because they start at 0 instead of the time the program gives. By reading of the source, a program that gives a time with only some of its data can get times after a skip that ignore the skip; GE-Proton11-19 never uses the times such a program gives.
- **MP3 at 24 kHz or less, and at half or a quarter of the rate.** The first block of sound is dated slightly late: 26 ms at 22.05 kHz, at most 72 ms by calculation. At half or a quarter of the rate, also at 44.1 and 48 kHz, it can be up to about 80 ms, by calculation; this is new in this build.
- **HLS lists that are incomplete or broken.** An empty sound list is skipped; if there is no other sound, opening fails on purpose. If the list doesn't name the codecs and picture size of every quality, it is opened whole: a first part that can't be loaded then ends the opening, and the length comes from the first quality only. If the chosen quality's own list loads but its parts fail, the stream doesn't play (see "Known issues"). If the best quality's address may not be opened at all, a lower quality plays (new in SE4-P21). Only the sound group of the chosen quality is kept; all languages in that group stay. All by reading of the source.
- **A failed read without the error flag.** When a synchronous read fails because the request for a sample failed, the call returns the failure but doesn't set `MF_SOURCE_READERF_ERROR`.
- **Sound about 2 s off after a skip.** A gap of just over 2 s in one track can be taken out of that track after a skip, so the sound can end up about 2 s away from the picture. The size in this build was not measured.
- **Reading a track that is turned off** gives an error at once, also if the track is turned off before its read has begun. A program that stops at any error could stop playing (see "Known issues").
- **Windows Media over HTTP:** if the picture is turned off for a while and on again, sound and picture can stay 3 to 12 s apart until the next skip.
- **Seeking in Windows Media, VC-1 and damaged files with track changes** can leave sound and picture apart. By reading and a model only.
- **Programs that drive the session or its clock directly.** Starting a session again at speed 0 without a position can move the clock past the kept position; stopping the clock directly after a skip while the session runs can set it back to 0 on restart; an own clock that accepts a start but refuses a restart gives an error when playback goes on after buffering or after the program paused the clock. A failed memory allocation can let a seek retried from the error handler clear its seeking state too early. All by reading of the source.
- **The end of a run.** A replay asked for during the final sound flush restarts without an end for the run before; the program gets one end when the replay finishes. A skip into the last picture or two can report the end one run late, mostly in films without sound.
- **The time shown.** Just before the end it can read 0 for a moment (at most 4.2 ms); at the end it can read up to 0.02 s more than the length; after 100 very quick skips it jumps once by about 1.8 s. If the time is first read more than 5 s after the last skip target, it is computed from the wall clock and can stay wrong until the next skip when playback stalls or the speed isn't 1.
- **A live stream without sound** also gets the default speed that a program has set.
- **Closing a player as its sound starts or stops** can signal an event handle that is already closed (see "Known issues"). SE4-P13's patch 0048, which has this code, is byte for byte the same.
- **Closing a media session right after setting a playback configuration** can keep that configuration in memory.

## Diagnostics

The audio renderer prints a line on the `mfplat` channel when a call to the
audio driver is slow: a WARN from 100 ms, an ERR from one second. SE4-P13's
lines for slow application callbacks and engine-lock holds are not in SE4-P21.
When reporting a problem, run with `WINEDEBUG=warn+mfplat` and read
[TESTING.md](TESTING.md) first for what to redact.
