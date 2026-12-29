# Testing and issue reports

Test one changed variable at a time. Record the exact tool name, game/world,
media type, steps, visible failure stage and recovery behavior. Confirm moving
video and continuous audio; a loaded poster frame is not a playback pass.
For seeking, check forward/backward movement and sustained playback afterward.
For a live stream without a clock, say that rather than inventing timing data.

## Testing of SE4-P21

SE4-P21 is SE4-P20.1 with three repairs (see "For people who have SE4-P20.1"
in [DEVELOPMENT.md](DEVELOPMENT.md)). It has no MP3 repair: films with MP3
sound at 24 kHz or less stay almost silent, and after a skip their picture can stand
still, as in SE4-P20.1 and GE-Proton11-19 (measured on 29 December; see "Known issues"
there). The tests so far:

- **40 films in Wine, on SE4-P21's libraries,** on a laptop, without a
  window, sound or graphics card, each in 64 and in 32 bit, directly against
  SE4-P20.1. It is the first time that the 32-bit libraries were run through
  all of these films.
  - Alike: 34 of 40 in 64 bit, 33 of 40 in 32 bit. None is worse.
  - Two films now play that failed before. In both, the player may not open
    the best quality's address (once an unknown kind of address, once a
    `file:` address), so a lower quality plays.
  - One film in which every address is of that kind still fails, now with
    another error code.
  - The others differ by one block of sound or one picture, or vary just as
    much from run to run on SE4-P20.1.
  - None of the 40 is one of the MP3 films at 22 or 24 kHz.
- **Wine's own test, 64 and 32 bit:** `mfplat` `network`, 169 checks, no
  failure. SE4-P20.1 fails it.
- **Server names that don't exist:** 18 of 18 cases right in the FFmpeg
  library: the error comes at once instead of after 4.0 s.
- **RTMP, a connection that breaks while our side answers the server:** on
  the virtual machine, with the package's own FFmpeg library, 36 of 36
  variants, with and without TLS, got all 176 pictures and the right ending.
  SE4-P20.1 gets 160. In the player: not tried by itself. The RTMP set of
  the finished package (below) has a connection that simply breaks.
- **Stop, then Play:** not worse than SE4-P20.1 in four cases.
- **The finished package on the virtual machine:** on 29 December, seven sets
  of tests on the final archive, all passed, with no crash and no hang. The
  virtual machine has no graphics card.
  - First starts: 0 bad starts of 416. An old build, kept as a control, had
    107 of 416, so the test does see the fault.
  - 54 of 54 runs with local files, 98 of 98 with short films, 40 of 40 with
    HLS, 54 of 54 with HTTP servers and 11 of 11 timing readings.
  - RTMP: two single runs were 0.004 s and 0.012 s over their limits. With a
    5 s gap in the stream, the end came 0.449 s later than on stock
    GE-Proton11-19 (limit 0.445 s); with a gap from the start, the picture
    came back 0.272 s later (limit 0.260 s). The set is judged by the middle
    value (median) of the repeated runs, SE4-P21 against stock GE-Proton11-19,
    and all middle values were within their limits. In a
    connection that simply breaks, SE4-P21 left out the last 0.213 s of the
    film, stock GE-Proton11-19 3.679 s. SE4-P20.1 wasn't in that comparison.
    The loss grows with the number of processor cores (see "Streams that
    break off, in the player" below).
  - In the runs where skips are counted, 84 of 84 skips were done, and all 80
    bursts of four quick skips ended at the last target.
- **Twitch live:** on 29 December, one run of 6 min 43 s on one public
  channel at 720p and 60 pictures per second, with the finished package and a
  test program (not VRChat) on a virtual machine without a graphics card. The
  first picture came 0.02 s after Play. One break of about 3 minutes with six
  advertisements played. There was no error, no hang and no pause of 0.5 s or
  more, and the sound had no gap. The longest time between two pictures was
  0.22 s: once at the end of each of the six advertisements, where the
  stream's own clock goes back by about 0.17 s. When the advertisements began,
  the time the player shows jumped forward by 72,398 s (about 20 hours) and
  stayed there; picture and sound went on together. This is the known fault
  of the time shown (see the end of "Testing of SE4-P20.1"). SE4-P20.1 has it
  too; in its live run the jump came at the end of the advertisement.
- **Streams that break off, in the player:** on 29 December, in 64 bit, on a
  laptop, with 14 cores given to the player, a film of 25 pictures a second,
  and the connection reset after about 11 s of film (TS: 12.5 s). Lost
  picture / lost sound in seconds:

  | | SE4-P21 (finished package) | SE4-P20.1 | GE-Proton11-19 |
  |---|---|---|---|
  | RTMP, line as fast as the film, 2 runs | 0.60 to 0.64 / 0.54 to 0.63 | 0.64 / 0.62 to 0.63 | 0.08 / 0 |
  | RTMP, most of it had arrived early, 2 runs | 0.64 / 0.62 to 0.63 | 0.64 / 0.62 | 0.08 / 0 |
  | MP4 over HTTP, 1 run (SE4-P20.1 and GE 3) | 0.62 / 0.02 | 0.62 / 0.02 | 0.10 / 0.02 |
  | TS over HTTP, 1 run (SE4-P20.1 and GE 2) | 0.64 / 0 | 0.64 / 0 | 0.08 / 0 |
  | RTMP, line as fast as the film, 2 cores, 1 run | 0.16 / 0.15 | 0.12 / 0.06 | not run |
  | RTSP, line as fast as the film, 1 run | 2.64 / 2.70 | 2.64 / 2.70 | 0 / 0 |

  - SE4-P21 is not worse than SE4-P20.1. GE-Proton11-19 loses less, but
    reports a normal end where our builds report an error.
  - The H.264 decoder uses one thread per core (at most 16 in 64 bit, 4 in
    32 bit), and each thread holds one picture back; those pictures are
    thrown away when the stream breaks off. On 16 cores the loss is probably
    about 0.7 s, and about half as long at 50 or 60 pictures a second; both
    are calculated, not measured. 32 bit loses less: 0.22 s on an MP4 film,
    on a later test build with the same decoder.
  - SE4-P20.1's notes gave about 0.17 s more than GE-Proton11-19 for RTMP,
    probably from runs with fewer threads. That was too small.

Skips, advertisements, live starts and everything else in HLS use the same
FFmpeg HLS file as SE4-P20.1, byte for byte, so the results below still apply
to them.

## Testing of SE4-P20.1

SE4-P20.1 is SE4-P20 with one repair for HLS streams that are still being
recorded (see "For people who have SE4-P20" in
[DEVELOPMENT.md](DEVELOPMENT.md)). Everything under "Testing of SE4-P20" below
was measured on SE4-P20, not on SE4-P20.1.

The repair was tested in four sets, 448 runs in all: 177 on SE4-P20.1, 177 on
SE4-P20 and 94 on GE-Proton11-19. These runs used SE4-P20's package with the
repaired `winedmo.dll` put in. The finished SE4-P20.1 package was then
checked against them:

- It was built from scratch in one go. Of its 6,207 files, 6,183 are the same
  byte for byte as in SE4-P20's package.
- Its two `winedmo.dll` (32 and 64 bit) are exactly the files the 177 runs
  used. The name and version files differ, as they must.
- All other differences are only things made new in every build: dates,
  random IDs and one random file name, the build computer's name and processor in the empty Windows
  prefix, link times and checksums in four Wine Mono files, and dates in nine
  fonts.
- So the results of SE4-P20 and of the 177 runs apply to the finished package.
  The Nix package made from it is the same as the unpacked archive, file by
  file.

| Set | What it plays | Runs on SE4-P20.1 |
|---|---|---|
| Lists | HLS recordings that are still running, finished films and an ordinary live stream | 50 |
| Apart | Live HLS whose sound list has pieces of another length than the picture's | 12 |
| Files | Single files over HTTP and from disk | 39 |
| Calls | Pause, a skip, Load, Stop and Play, Close, Loop, a second session and the reader | 76 |

- No run on SE4-P20.1 hung or ended with an error. In the first three sets no
  track was missing either.
- In the calls set, 36 of 38 cases passed. The two others are Stop, then Play,
  in a recording that is still running; SE4-P20 fails them the same way (see
  "Known issues" in [DEVELOPMENT.md](DEVELOPMENT.md)).
- Two of the 36 passed cases compare nothing: in Stop, then Play, through the
  media session, in an 8-minute recording (MPEG-TS and fMP4), no build showed a
  picture after the second start, GE-Proton11-19 included.
- What the repair changes for viewers, and the one case that is worse than on
  SE4-P20, are in "For people who have SE4-P20" and "Known issues" there.

Twitch: SE4 builds since SE4-P1 no longer use the code that made SE3 stall
again and again on Twitch live streams. This was tested live on SE4-P1 to
SE4-P3 in November 2026. In one of those tests, SE4-P3's picture froze during
a real advertisement; SE4-P4 plays a recording of that advertisement. SE4-P20
had no live Twitch test. SE4-P20.1, live on Twitch: one run of 14 min 59 s on one public channel at
720p, with the finished package and a test program (not VRChat) on a virtual
machine without a graphics card. The first picture came 0.9 s after the address
was opened. There was no error, no hang and no pause in picture or sound of
0.5 s or more; the longest time between two pictures was 0.08 s. One
advertisement of about two minutes played, and the programme went on after it
without a gap. When the programme came back, the time the player shows jumped
once, from 833 s to 48,105 s (about 13 hours), for picture and sound together;
playing wasn't affected.

The jump was then compared with a recording of a real advertisement from
12 November 2026 (about two minutes, with the programme before and after it),
replayed from a local server to each build twice for 200 s, on a laptop with a
test program without a window. Both runs of each build gave the same result.
Only the picture was measured.

- SE4-P20.1 and SE4-P20 played the advertisement; the longest time between two
  pictures was 0.09 s. When the programme came back, the time shown jumped
  forward by 22,377 s (6 h 13 min), and the picture went on.
- SE3's picture stood still for the whole advertisement, and its time went
  back to 0. After it, the picture went on and the time was right.
- GE-Proton11-19's picture stood still from the start of the advertisement and
  hadn't come back when the run ended, 46 s after the programme had. Its time
  went back to 0 and was right again after the advertisement.

The cause: the advertisement's clock starts at 0. Our builds shift it so that
the time goes on, and don't take the shift back when the programme returns,
so the jump is about as long as the channel had been live. This is in our
builds since SE4-P3. A repair is planned.

## Testing of SE4-P20

SE4-P20 was a development checkpoint without a published package. Everything
below was measured on **one virtual machine that draws without a graphics
card**, with
test programs that drive Wine's media player the way VRChat's video players
do, except one short series on real graphics cards (see "The finished package
with a graphics card"). No game was run, and nothing was compared with
Windows.

### The test suite on the finished package

The suite ran from 25 December, 17:44 UTC, to 26 December, 06:27 UTC, on the
finished package (archive SHA-256
`eac3b31ce3d24764f34fe6f88fca344dc494b9acb159235436ed5f1ecebfc0e2`), side by
side with stock GE-Proton11-19 and earlier development builds. Its rules were
fixed before the run.

**Result: 18 of 19 sets passed. One set fails, on Wine tests that stock
GE-Proton11-19 fails as well.** Read strictly by the suite's own rules, 17
passed, one is open and one failed, and the suite as a whole counts as not
passed (the open one is explained under "One test needed a third try"). No
hang and no new crash of SE4-P20 was seen.

| What the set does | Result |
|---|---|
| Start a film from a file and skip at once, 416 times | passed: 0 starts with too few pictures (an earlier build without the repair: 106 of 416; stock GE-Proton11-19 had 135 of 416 in an earlier run of the same test) |
| Many open requests across a pause | passed: 46 of 46 runs complete |
| Films in a loop | passed: 150 of 150 pictures in each of 54 rounds |
| Skips and pauses in a film from disk | passed: 54 of 54; longest wait 0.073 s (stock 0.243 s) |
| Very short clips in a loop | passed: 12 of 12; the 0.13 s film restarts 41 to 49 times per run (stock 60 to 73) |
| Short films over the network | passed: 98 of 98 |
| HLS whose sound the program takes itself | passed: 40 of 40 |
| The sound output stops | passed: 20 of 20 |
| RTSP, HLS, long films and skips | passed: 11 of 11, but see "One test needed a third try" |
| Wine's own unit tests, closing and switching | **failed**, see below |
| Sound taken by the program, speed 0 | passed: 3 of 3, but see "Missing pictures without a graphics card" |
| Autoplay | passed: 310 of 310 |
| Short clips | passed: 9 of 9 |
| The project's own media tests | passed: six failing lines, all known before |
| Order of events | passed: 50 of 50 |
| The program calls the player again from inside one of the player's own events (asks for the time, starts playback, also while it holds its own lock); no call may hang or deliver events in the wrong place | passed: 25 of 25 |
| One thread pauses from inside the "seeking" event while another thread calls play; the events must come in the right order, and a program that holds its own lock meanwhile must not hang | passed: 100 of 100 |
| The program closes the player from inside one of the player's events while another thread fetches pictures at 60 per second; nothing may hang or hold up the pictures for long | passed: 9 of 9 closing cases. Switching the video the same way was only reported, not judged |
| RTMP | passed: 52 runs, see "RTMP" |

**Wine's own unit tests.** The set fails at six lines of Wine's spatial sound
test (`mmdevapi`, `spatialaudio.c` lines 262, 434, 440, 448, 456 and 459), in
64 and 32 bit. Stock GE-Proton11-19 fails the same lines; they come from GE's
base. Four of Wine's unit tests (`mf`, `topology`, `transform`,
`mfreadwrite`) crash early, in 64 and 32 bit, on SE4-P20 and on stock
GE-Proton11-19 alike, after the same lines. One more line, `mfplat.c:1490`,
failed once in 32 bit. A probe afterwards ran 1,500 rounds per build: the
object the test waits for came late in 1 round on SE4-P20 and in 3 on stock
GE-Proton11-19 (at most 1 and 9 µs), and never stayed missing. The other parts
of this set passed: an RTSP source sent TEARDOWN on closing in 3 of 3 runs over
TCP and over UDP, 9 of 9 closes were prompt (stock 0 of 9), and 39 of 39
source switches were right (stock 28 of 39). A stop of our own cut the first
run of this set after 20 of 42 sessions; all 42 ran again, and only those
count.

**One test needed a third try.** The first start of the suite lacked three
host tools, so one test of the RTSP and HLS set could not be judged in its
first two tries. The third try, in the normal form, passed (2,401 pictures
from second 20 on, the same as stock GE-Proton11-19). The suite's rule allows
two tries; by the letter of that rule the set would be open.

**Missing pictures without a graphics card.** One set passed by its rules
although it showed single pictures missing in films loaded over HTTP, the only
place where they were seen; the same code handles films from every place, and
films from disk lost none in 54 runs. 115 gaps of 60 ms or more
on SE4-P20, 4 on stock GE-Proton11-19, 0 on SE3. A repeat with a rule fixed
beforehand showed it again. It is listed under "Known issues" in
[DEVELOPMENT.md](DEVELOPMENT.md).

**RTMP.** In one of three runs with a streamer who drops out for 5 s and comes
back with a clock that starts again at 0, the picture came back 0.294 s after
stock GE-Proton11-19's median, over the 0.260 s limit for a single run. The
median, +0.235 s, is inside the limit, and the set is judged by the median.

**Other points that differ from what the suite expected:** in 7 of 18 runs of
the loop set, the film's first picture was reported twice, right after the
start and never later (stock 0 of 18). A session of two other sets was void
because the machine was too slow in the speed check after it; each was
repeated once, as the rules allow, and the repeat was right.

**Re-read by stricter rules.** Two earlier suites had passed a loop set
although one film began with less than half its pictures. Before this run the
scoring was made stricter: pictures shown are counted against the pictures
due, a loop needs at least 135 of 150 pictures in every round, and a missing
picture is never excused because another build misses it too. Three sets
(starts, pauses, a film from disk) were added. An independent count of the raw
logs of the first eleven sets agrees with every verdict.

### Side by side with SE4-P13 and SE3

698 sessions on the same start of the same virtual machine, SE4-P20 against
SE4-P13 and SE3 (and stock GE-Proton11-19 where it was in the kit): 536 on
26 December, two of them controls, and 162 more on 27 December, which gave 27
cases two more runs on each of the three builds (the second day's two controls
are not counted). Each case now has five runs on each build; seven for the two
cases with two quick skips; three for the two cases in which the sound server
goes away or comes back. The RTMP cases had three runs on SE4-P20 and one each
on SE4-P13 and SE3, which can't open them. The values are medians of all runs,
none left out. No session was void, and SE4-P20 didn't hang or crash in any of
them.

- **Better than both:** MP3 files keep their sound after a skip (both lose it);
  RTMP and RTMPS streams play (neither plays them); films of 0.13 s loop (the
  loop stops on both); programs that read films themselves lose no pictures
  or sound after a pause (SE4-P13 loses some, SE3 breaks off).
- **Better than SE3:** one ASF film plays that SE3 refuses; SE4-P13 plays it
  too.
- **Worse:** single pictures missing without a graphics card (seen with films
  over HTTP) and a short stutter at the start of films over HTTP; live RTSP
  sound starts later than in SE3 (the same as SE4-P13); in one HLS test film a
  skip lands 1 to 2 s late and the film begins 2 s in, where SE4-P13 and SE3
  are right because they play another entry of the list. Each of these is
  under "Known issues" in [DEVELOPMENT.md](DEVELOPMENT.md).
- **The same on all three:** the film stands still when the sound server goes
  away; MP3 at 24 kHz or less has nearly no sound; a skip near the end of an
  HLS list that is still growing (4-second parts) waits about 7.7 s for its
  first new picture; after about a second (24 pictures) the player waits for
  more data again, and the test ended about 2 s later, so we don't know when it
  would have gone on.
- **Not compared:** 24 cases in which SE4-P13 and SE3 both fail, for example
  every RTMP case.
- **WordPad:** Wine's own WordPad, from the finished package, opened, showed
  its file dialog, took typed text and closed cleanly. No other program was
  tried.

### The finished package with a graphics card

On 27 December the finished package ran on a laptop with an NVIDIA RTX 3070
Laptop and integrated AMD graphics: 38 short film starts over HTTP with the
test program, 19 each of SE4-P20 and SE3, in turns. SE4-P20's 19 were 16 on
the NVIDIA RTX 3070 Laptop and 3 on the integrated AMD graphics, 13 runs of 5 s
and 6 of 15 s; SE3's 19 the same. All 38 count.

- No missing pictures and no stutter at the start, on either card.
- In every start the server hands out the film from a place inside it. In the
  26 runs of 5 s, the data begins exactly at a complete picture (a key
  picture); there the longest gap in the first second was 34 to 45 ms on
  SE4-P20 and 121 to 122 ms on SE3 (medians). In the 12 runs of 15 s, the data
  begins 1.3 s or 3.0 s before the next complete picture; there the film stands
  still for that long at the start, 1.32 s and 3.0 s, the same on both builds.
- After the first second, neither build had a single gap of 60 ms or more, and
  the number of pictures differed by at most two (medians).
- Limits: film starts over HTTP only, 30 pictures per second, one player, a
  test program, about nine minutes in all. No game, no VRChat, no live stream,
  and no comparison with SE4-P13 or GE-Proton11-19.

### Earlier builds with a graphics card

On the same laptop, with the same NVIDIA RTX 3070 Laptop and integrated AMD
graphics, 175 runs of an earlier development build of SE4-P20 and of other
builds, side by side, at 30 and 60 pictures per second, did not show the
missing pictures.

### Not tested

- VRChat or any other game with this build.
- Live streams and longer playback on a real graphics card with the finished
  package.
- Programs other than the test programs and Wine's WordPad.
- RTMP against more than one server (MediaMTX only).
- Windows, for comparison.

## Testing of SE3

SE3 was developed as a series of candidates on GE-Proton11-11; the release
build carries the content of the last one. Earlier baselines passed their own
qualification: SE2 (candidate P24) and SE1 (A3.23) passed maintainer live
checks, among them service seek, YouTube seek and multiplayer
join-in-progress. Exact synchronization offsets were not measured. See the
[release notes](../RELEASE.md#qualification-and-limits) for the SE3 results
and known limits. No all-codec, all-world or long-soak claim follows.

The focused MediaEngine test consumes frames and checks clock advancement.
The prior R2 candidate reproduces a finite-HLS seek freeze while a matching
MP4 control passes; A3.23 passes the same HLS cases. A SourceReader decode
test alone does not prove renderer/clock continuity.

SE1 qualification re-ran the retained R2 web-style HLS failure, then passed
MP4, ordinary HLS and web-style HLS with that same probe and fixtures.
These are clock/software-frame results with private null audio, not audible
audio, endpoint synchronization, DXGI, remote-service or headset results.

## Local diagnostics

Use normal logging off unless investigating a problem. The existing bounded
channel may be enabled with `WINEDEBUG="-all,+rtspdrain"`; do not add
`trace+process`, `trace+mfplat` or `trace+dmo`. This channel belongs to SE3: none of
the patches in SE4-P21's series contains it. For SE4-P21, see "Diagnostics"
in [DEVELOPMENT.md](DEVELOPMENT.md). Diagnostics are not a playback
oracle and have per-source budgets. Never share a raw Proton log without
review: other output can expose private data even when a diagnostic is bounded.

`PROTON_LOG=1` replaces the same AppID log on each launch. Use a new local
log directory per trial or preserve it before relaunching. The optional live
watcher continuously copies generations into a private capture directory.

For a useful report, include a synthetic reproduction or confirmed, redacted
capture; exact revisions; expected/observed results; and whether Stop/manual
reopen recovers. Record successes as well as failures. Do not provide game
prefixes, account tokens, resolved signed URLs or private copyrighted fixtures.

Contained test runners require loopback and synthetic AppIDs. Never point
them at a real game's AppID or compatibility data.
