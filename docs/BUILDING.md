# Build from source

This page has two parts: how to build **SE4-P20.1**, the newest pre-release
(GE-Proton11-19 base, tag `se4-p20.1`), and how to build **SE3**, the
pre-release before it. SE4-P20.1 is SE4-P20 with one repair. It is built with
`scripts/build-se4-p20.sh`, also through `nix run .#build-from-source`; SE3 is
built from the `se3` tag. What SE4-P20.1 contains is in
[DEVELOPMENT.md](DEVELOPMENT.md).

## Build SE4-P20.1 (main)

| What | Name |
|---|---|
| Pin | `config/ge-proton11-19-se4-p20.env` |
| Wine patch series | `patches/series-ge-proton11-19-se4-p20-release` (76 patches) |
| List of the finished Wine files | `config/wine-files-ge-proton11-19-se4-p20.tsv` |
| Build name | `proton-ge-11-19-rtsp-se4-p20.1` |
| GE source | tag `GE-Proton11-19`, commit `ba902ccae8f8a56cce149154490078c8f0b780be` |
| SDK image | `registry.gitlab.steamos.cloud/proton/steamrt4/sdk/x86_64`, ID `01f74089b0ff…` in the pin |

One script, `scripts/build-se4-p20.sh`, does the whole build in a new work
directory. `nix run .#build-from-source -- --work-dir …` runs the same script
with Nix's host tools. It installs nothing into Steam and never deletes a directory.

### What you need

- **Linux on x86_64** with Podman that runs containers as your user
  (rootless). That needs `newuidmap` and `newgidmap` and entries for your user
  in `/etc/subuid` and `/etc/subgid`; your system sets these up, `nix-shell`
  does not. The build runs in the SDK image, so no compilers for Wine or
  Proton are needed on the host.
- **SELinux** is untested. With SELinux enforcing, the build may stop in
  step 2.
- **Host tools:** Bash, Git, GNU Make, Autoconf 2.72 or newer, Automake,
  Libtool, Python 3.11 or newer, Podman, FFmpeg, curl, ripgrep, patch, rsync,
  Perl, `find` and `diff` (findutils, diffutils), `flock` and `nice`
  (util-linux, coreutils), tar, gzip, xz, sed, awk. Autoconf 2.71, as in
  Debian 12 or Ubuntu 24.04, is too old. FFmpeg needs the encoders `libx264`
  and `aac` and the filters `testsrc2` and `sine`: the checks of step 1 make a
  small test film with them. Some distributions' own FFmpeg lacks `libx264`,
  for example Fedora's `ffmpeg-free`. The easy way to get all tools is Nix:
  `shell.nix` in this repository supplies them; the Nixpkgs in use must be
  recent enough for the versions of Autoconf and Python named above. Run every
  command below inside `nix-shell shell.nix`, or as
  `nix-shell shell.nix --run '…'`.
- **Checks at the start:** before it downloads anything, the one command
  checks that `HOME` is set, the characters in every path you give it
  (`--work-dir`, `--sdk-cache`, `--seed`, `--contrib-cache`,
  `--fresh-setup-receipt`), that none of these paths is in a home directory
  (except the receipt, which is only read), that `TMPDIR` (or `/tmp`) is not in
  a home directory, that all host tools are there, and the versions of Python
  and Autoconf and the parts of FFmpeg. The checks of FFmpeg and Autoconf run
  only in the first call, before step 1. Each message says what is missing.
- **A work directory** that does not exist yet. It must not be in a home
  directory (`/home`, `/var/home`, `/root`, `/Users`, your `$HOME`), not under
  `/tmp`, and not inside this checkout. The build writes its path into the
  package, and the last check refuses a package that holds a home-directory
  path, after hours of building. The one command refuses a home directory at
  the start, but not `/tmp`. `/tmp` is unsuitable for another reason: it is
  often kept in memory and too small for the build, and it is emptied at a
  restart. Its path may hold only letters, digits and `. _ / + @ = -`; no
  spaces. A place such as `/srv/proton-build` works. Make it once, owned by
  you:

  ```sh
  sudo mkdir -p /srv/proton-build
  sudo chown "$(id -un):$(id -gn)" /srv/proton-build
  ```

  By default the GE clone, the build inputs and the SDK image go into the work
  directory too. If you keep them elsewhere with `--seed`, `--contrib-cache`
  or `--sdk-cache`, the same rules hold for those paths, and the one command
  refuses a home directory for them too.
- **Disk:**

  | Part | Size |
  |---|---|
  | Step 1, prepare (sources, build inputs, preparation and its checks) | 12 GB, measured |
  | Step 1, SDK image | comes on top; not measured |
  | Step 2, receipt | 9 GB for GE's configure steps (2.3 GB on a compressed disk), measured; about 3.5 GB for the check, less on btrfs or XFS, estimate |
  | Step 3, build | not measured; plan for at least 40 GB more, estimate |

- **Time:** with 8 jobs, measured: step 1 took 24 minutes on a normal
  connection for the sources, the build inputs and the preparation with its
  checks. Fetching the SDK image comes on top; that time is not measured.
  Step 2 took about 1 hour, step 3 1.5 to 2 hours. Step 3 takes longer
  when the compiler cache in the SDK cache is still empty, and fewer jobs take
  longer too.
- **Network:** only step 1 needs it. It fetches GE and its submodules from
  GitHub, 15 build inputs, each checked against its hash, and the SDK image.
  Steps 2 and 3 run in containers with no network.
- **A lock file**, `$HOME/Documents/.proton-build.lock`. Steps 2 and 3 take
  it, so that two builds don't run at once. The scripts make it if it is
  missing.

### Get the source

```sh
git clone https://github.com/Go08er/proton-ge-rtsp-se.git
cd proton-ge-rtsp-se
```

Run all later commands from this directory.

### The one command

```sh
work=/srv/proton-build/se4-p20     # must not exist yet
scripts/build-se4-p20.sh --work-dir "$work"
```

It does three steps. If a step fails, nothing after it runs.

| Step | Network | What it makes in `$work` |
|---|---|---|
| 1. Prepare | yes | `project` (its own copy of this checkout), `sdk-cache` (the SDK image is fetched first, so a Podman that does not work shows at once), `upstream-seed`, `source`, `contrib-cache`, `state`, at the end `prepared.tsv` |
| 2. Receipt | no | `receipt/`: GE's configure steps, then a fresh configure and compile check of Wine |
| 3. Build | no | `build/proton-ge-11-19-rtsp-se4-p20.1` and its archive |

After it has copied the checkout, the script runs the copy in
`$work/project`, not the scripts in your checkout. A later call checks that
the two still match. The logs of steps 2 and 3 are in
`$work/project/logs/ge-proton11-19-se4-p20/`.

Options:

| Option | Meaning |
|---|---|
| `--jobs N` | 1 to 8; the default is 8 |
| `--prepare-only` | stop after step 1. It prints the command for the rest |
| `--fresh-setup-receipt FILE` | use this receipt and skip step 2. It must fit this source, pin, patch series and SDK image, and the `src-wine` copy it was made from must still exist |
| `--resume-build` | go on with a build that stopped in step 3. Give the same `--jobs` as the first try |
| `--seed DIR`, `--contrib-cache DIR` | reuse a local GE clone or downloaded build inputs. Used only in step 1 |
| `--sdk-cache DIR` | keep the SDK image there instead of `$work/sdk-cache`. Give it again in every later call; the commands the script prints include it |
| `--dry-run` | print the steps only |

### How you know it worked

The last two lines of a good run are, with your path:

```text
Verified local build: $work/build/proton-ge-11-19-rtsp-se4-p20.1.tar.gz
Nothing installed into Steam.
```

`$work/build` then holds the folder `proton-ge-11-19-rtsp-se4-p20.1`, the
archive `proton-ge-11-19-rtsp-se4-p20.1.tar.gz`,
`proton-ge-11-19-rtsp-se4-p20.1.sha512sum` and `SHA256SUMS`. The build has
already checked the folder against the pin and the state directory.

**These lines are expected output, not errors:**

- `Not as in the build's copy: …` in step 2. They name what GE's copy of the
  Wine source has and the check leaves out: `autom4te.cache/`, `configure~`,
  `include/config.h.in~`, `include/config.h.in` (only its mode) and generated
  files with another mode.
- `red-x86_64: exit=1` and `red-i386: exit=1` in step 2. The check takes a
  header out on purpose, and configure must fail without it. The `green-…`
  and `compile-…` lines must show `exit=0`.

### Checking the package

Check the folder again after you copy or move it, before its first start.
Proton adds files to it when it starts, and then the check fails.

```sh
scripts/check-package-identity.py "$work/build/proton-ge-11-19-rtsp-se4-p20.1" \
  --pin config/ge-proton11-19-se4-p20.env --state "$work/state" \
  --forbid "$work/forbid.txt"
```

How to make `forbid.txt` is shown below.

A good check ends with
`Package is proton-ge-11-19-rtsp-se4-p20.1: N files and links as the build recorded them`.
It compares the names, the source commit, the patch series, the prepared
sources and the hash of every file with the pin, with the package's own
`RTSP-GE-FILES.tsv` and with the state directory. It only reads.

`--forbid` refuses files that must not be in the package, such as files of
another build. The list has one path, relative to the package folder, and its
sha256 on each line, in the form `sha256sum` writes. A path must not start
with `./`: the check refuses such a line as an `unsafe path`. An empty list is
refused.

Make the list from the stock GE-Proton11-19 package. This build replaces,
among others, the modules `mf`, `mfplat`, `mfreadwrite`, `mfmediaengine`,
`mfsrcsnk`, `mp3dmod` and `winedmo`, so none of the stock files of these may
be in it. Download `GE-Proton11-19.tar.gz` from the GE-Proton11-19 release of
GE's repository on GitHub, check it with the `.sha512sum` file published
beside it, and unpack it. Then, inside the unpacked folder:

```bash
cd /path/to/GE-Proton11-19     # the unpacked stock package
sha256sum files/lib/wine/*-windows/{mf,mfplat,mfreadwrite,mfmediaengine,mfsrcsnk,mp3dmod,winedmo}.dll \
  files/lib/wine/*-unix/winedmo.so >"$work/forbid.txt"
cd -
```

The `{…}` in this command is Bash; run it in Bash. Write the paths as above,
without `./` in front. If `sha256sum` reports a
file as missing (`No such file or directory`), that file is not in the stock
package under this name. Its line is then simply not in the list, and the
others are. Look at the list (`cat "$work/forbid.txt"`) before you use it: it
must not be empty.

Accept a package only after a check with both `--state` and `--forbid`.
Without `--state`, the package is compared only with its own list. If a file
was swapped and the list was written again afterwards, that check still
passes.

### After a failure

The script prints the exact command to go on with. Nothing is deleted. The
reason is in the lines above the last message.

| Message | Meaning | What to do |
|---|---|---|
| `Use a fresh, absent work directory` | step 1 did not finish in that directory, or this script did not make it | use a new work directory. `--seed OLD/upstream-seed --contrib-cache OLD/contrib-cache --sdk-cache OLD/sdk-cache` reuses what the old one has fetched |
| `was prepared from another pin or patch series` | the checkout changed since step 1 | use a new work directory |
| `SDK image identity differs from the pin` | Podman got another image under the pinned name | don't go on; no build can be made with this image |
| a Podman error in step 1 that names `newuidmap`, `/etc/subuid` or `/etc/subgid` | rootless Podman is not set up | set it up for your user, then use a new work directory |
| `The scripts changed since the source … was prepared` | `scripts/` or `tests/wine-header-compile/` differ from the copy in `$work/project` | use a new work directory, or the printed command, which runs the old copy |
| `There is no receipt, so nothing was built` | step 2 failed; see the table below | fix the cause, then run the same command again |
| `The build failed. Log: …` | step 3 failed | after the cause is gone, run the printed command with `--resume-build`, or run the printed `mkdir` and `mv` and then the plain command to start step 3 again |
| `A build was started in … before` | a plain call on a build that has started | the same two choices |
| `There is no unfinished build … that can go on` | `--resume-build`, but no build can go on | call without it, first running the printed `mkdir` and `mv` if there are any |

Messages of step 2:

| Message | Meaning | What to do |
|---|---|---|
| `The Wine configure steps failed` | a library or Wine's configure failed. Log: `build-wine-configure.log` in the log directory | fix it and call again. These steps start again in a new directory |
| `another cooperating Proton build holds …` | another build has the lock | wait until it ends |
| `differs from the prepared source in: FILE` | GE's copy of Wine has a change that nobody expected | don't go on. The source changed after step 1, or GE's build changes a file the check doesn't know |
| `lacks a generated file: FILE` | GE's generators did not run completely | see the configure log |
| `The check did not pass` | the Wine source does not configure or compile. `status` and `error` are printed above it | see `$work/receipt/check-N/out/run/*.log`. Compiler errors are in `compile-x86_64.log` and `compile-i386.log` |
| `its receipt is not accepted for this source` | hash, pin, patch series or image differ, usually because the source changed meanwhile | prepare again in a new work directory |
| `this script did not make it`, `belongs to another prepared source` | the receipt directory is not this source's | only when you call `make-wine-receipt.sh` yourself: give another `--receipt-dir` |

After a failed step 2, the next call uses a finished `configure-N` again and
makes a new `check-N`. A `configure-N` that was interrupted is never used
again; you may delete it by hand. A later finished `configure-N` is still
found.

### The same steps one by one

These are the commands that `build-se4-p20.sh` runs, in the same order. Only
the first check of the checkout is extra. Run them from the checkout, with a
new `$work`, one at a time, and stop at the first error. A pasted block goes
on after a failure, and later scripts don't check every earlier result.

```sh
work=/srv/proton-build/se4-p20     # must not exist yet
pin=config/ge-proton11-19-se4-p20.env
series=patches/series-ge-proton11-19-se4-p20-release
export GIT_NO_LAZY_FETCH=1

# Extra: check the checkout itself (about 4 minutes).
scripts/verify-preparation.sh --config "$pin" --series "$series"

# 1. Prepare.
mkdir -p "$work"
# The SDK image first: a Podman that does not work shows here.
image="$(sed -n 's/^PIN_STEAMRT_IMAGE=//p' "$pin")"
image_id="$(sed -n 's/^PIN_STEAMRT_IMAGE_ID=//p' "$pin")"
mkdir -p "$work/sdk-cache/.config" "$work/sdk-cache/.local/share" "$work/sdk-cache/.cache"
sdk() {
  env HOME="$work/sdk-cache" \
      XDG_CONFIG_HOME="$work/sdk-cache/.config" \
      XDG_DATA_HOME="$work/sdk-cache/.local/share" \
      XDG_CACHE_HOME="$work/sdk-cache/.cache" podman "$@"
}
# Podman pulls nothing without a policy. Podman 5 looks for it under HOME,
# Podman 6 under XDG_CONFIG_HOME; both are set above. The image is checked below.
policy="$work/sdk-cache/.config/containers/policy.json"
if [ ! -e "$policy" ]; then
  mkdir -p "${policy%/*}"
  echo '{ "default": [ { "type": "insecureAcceptAnything" } ] }' >"$policy"
fi
sdk image exists "$image" || sdk pull "$image"
id="$(sdk image inspect --format '{{.Id}}' "$image")"
if [ "${id#sha256:}" = "$image_id" ]; then
  echo "SDK image OK."
else
  echo "ERROR: the SDK image is not the one the pin names. Do not go on." >&2
  false
fi

git -c maintenance.auto=false clone --depth 1 --single-branch \
  --branch GE-Proton11-19 \
  https://github.com/GloriousEggroll/proton-ge-custom.git "$work/upstream-seed"
scripts/bootstrap-pinned-ge.sh --config "$pin" --source "$work/source" \
  --seed "$work/upstream-seed"
scripts/materialize-pinned-ge-submodules.sh --config "$pin" \
  --source "$work/source" --reference-source "$work/upstream-seed" --fetch
scripts/prefetch-pinned-ge-contrib.sh --config "$pin" --source "$work/source" \
  --cache-dir "$work/contrib-cache"
scripts/prepare-pinned-ge-source.sh --config "$pin" --source "$work/source" \
  --state-dir "$work/state" --series "$series"
git -C "$work/source/dxvk" config --local core.abbrev 9

PREPARED_SOURCE="$work/source" PREPARED_STATE="$work/state" \
  scripts/verify-preparation.sh --config "$pin" --series "$series"

# 2. Make the receipt, offline.
scripts/make-wine-receipt.sh --config "$pin" --series "$series" \
  --source "$work/source" --state-dir "$work/state" \
  --receipt-dir "$work/receipt" --cache-home "$work/sdk-cache" --jobs 8

# 3. Build offline and check the package.
scripts/build-pinned-ge.sh --config "$pin" --series "$series" \
  --source "$work/source" --state-dir "$work/state" \
  --build-dir "$work/build" --cache-home "$work/sdk-cache" --jobs 8 \
  --fresh-setup-receipt "$(cat "$work/receipt/accepted")"
```

Notes on these steps:

- `--build-dir` must not be under `/home`, `/root`, `/Users` or `/tmp`
  either, for the reasons given under "What you need".
- The build inputs are fetched before the prepare step, because GE patches
  Wine-Mono from its archive there.
- The `core.abbrev` line gives DXVK's version text the length that the stock
  package has.
- The build runs offline with the SDK image that the pin names, so
  `$work/sdk-cache` must already hold it.
- Done by hand, the logs are in `logs/ge-proton11-19-se4-p20/` of your
  checkout. The build's last lines are `Verified game-test directory: …`,
  `Redistributable archive: …` and
  `No Steam installation or publication occurred.`
- To go on with a build that stopped in step 3, add `--resume` to the last
  command, with the same `--jobs`.
- Nothing in these steps checks the host tools, the paths or the versions of
  Python and Autoconf at the start. Check them yourself first:
  `python3 --version` must show 3.11 or newer, `autoconf --version` 2.72 or
  newer, `ffmpeg -hide_banner -encoders` must list `libx264` and `aac`, and
  `ffmpeg -hide_banner -filters` must list `testsrc2` and `sine`. `TMPDIR`, if
  set, must not be in a home directory. With Autoconf 2.71,
  the steps go on until step 2, and the check there refuses the source.

`make-wine-receipt.sh` runs without a network. It needs the prepared source
with its state directory, the 15 build inputs in `$work/source/contrib` and
the SDK image in `--cache-home`. It makes these in `--receipt-dir`:

| Path | Content |
|---|---|
| `receipt-source.tsv` | which prepared source the directory belongs to |
| `configure-N/` | a GE build directory, stopped after both Wine configure steps. It has `wine-configure.tsv` only if it finished |
| `check-N/scratch/` | `src-wine`, copies of the `dst-*` libraries, four fresh configure directories |
| `check-N/identity.json`, `check-N/check.log`, `check-N/out/run/*.log` | hashes and logs |
| `check-N/out/run/results.json` | **the receipt** |
| `accepted` | the receipt's path, written only after it was verified. The path is also the last line of the output |

`configure-N` is not the build directory: step 3 has its own and builds these
libraries again. Keep `check-N/scratch/src-wine` until the build is done,
because the build compares it with the receipt. After that, `receipt/` can go.
A second call with an accepted receipt only verifies it.

### The check before the build, and what it does not show

The receipt is the file `results.json`. It shows that this prepared Wine source
configures from scratch and that five of its media modules compile, for x86_64
and i386, in the SDK image that the pin names. A build takes hours, and this
finds a missing header or a compile error first. The receipt holds the hash of
the source, so one made from another source, pin, patch series or image is
refused. The build doesn't start without it, and no option turns that off.

How it is made:

1. GE's own build steps run up to the two Wine configure steps
   (`configure-N`). They give the libraries Wine is configured against and the
   files that GE generates, such as `configure`.
2. A copy of the prepared source gets the contents of GE's 14 generated files.
   Any other difference from GE's copy, apart from the known leftovers of
   autoreconf, stops the check.
3. In the SDK image, without a network, Wine is configured from scratch for
   x86_64 and i386, once with a header taken out (this must fail) and once
   as it is (this must pass). Then all C files of `mfreadwrite`, `winedmo`,
   `mfsrcsnk`, `mfmp4srcsnk` and `mfasfsrcsnk` are compiled.

It does not show that the other modules compile (`mf`, `mfplat`,
`mfmediaengine`, `mmdevapi`, `mp3dmod`, `msauddecmft`, `msmpeg2vdec`, `qasf`,
`rtworkq`, `wmvcore` and `wmvdecod` have patches too), that anything links,
or that the package plays any media. The full build and the tests show that.
[The README of the check](../tests/wine-header-compile/README.md) describes it
in more detail.


## Build SE3


The build uses a pinned GE-Proton11-11 commit, pinned submodules, 16
hash-checked contrib inputs and a specific SteamRT SDK image. The NVIDIA
library and Vulkan-layer groups are built. Fetching happens
before compilation; the build container remains `--network=none`.

On NixOS, enable rootless Podman in your normal system configuration first
(`virtualisation.podman.enable = true`) and ensure your account can use it.
Have substantial free space for source, SDK cache and intermediate objects
(allow at least 80 GB beyond your normal free-space reserve).

On `main`, `nix run .#build-from-source` builds SE4-P20.1. For SE3, use a
checkout of the `se3` tag, and a NEW directory outside the checkout:

```sh
nix run .#build-from-source -- \
  --work-dir "$HOME/builds/proton-ge-rtsp-se3-1" \
  --fresh-setup-receipt /path/to/fresh-setup-receipt.json
```

The pinned build refuses to start without a passing fresh Wine
configure/makedep receipt for the prepared source, which the wrapper forwards
but does not create. The gate (`tests/wine-header-compile/fresh_setup.py`) is
described in [its README](../tests/wine-header-compile/README.md); it runs in
the pinned SDK against retained configure logs, so an unattended end-to-end
build is not yet supported.

This acquires pinned sources and the SDK when absent, prepares and audits the
series, fetches/validates declared inputs, builds, and verifies the artifact.
By default the 16 contrib inputs come from the release's hash-pinned cache
archive; every file is then checked against the original input manifest.
It installs nothing into Steam and does not start Steam. The pin sets the
budget to 8 (Make 4 × Ninja 2), which is also the wrapper's maximum; use
`--jobs 4`, for example, on a smaller machine. A larger budget needs an
explicit `PINNED_GE_AUTHORIZED_JOB_CAP` and the lower-level scripts from the
`se3` tag.
Builds honor the shared `~/Documents/.proton-build.lock` by default. Do not
run a second cooperating Proton build outside that lock.

To reuse local inputs, add:

```sh
--seed /path/to/local/ge-source \
--contrib-cache /path/to/contrib-cache \
--sdk-cache /path/to/isolated-sdk-cache
```

Inputs already correct are retained. Never resume from an unrelated candidate's
state or prepared tree. The automated command refuses an existing work
directory; the lower-level scripts from the `se3` tag require explicit
config/source/state/build paths for any deliberate recovery. On `main`, the
shared scripts in `scripts/` accept only SE4-P20.1's pin. The older ones are
kept in `compat/before-se4-p20/`, and `scripts/build-se3.sh` uses them; with
them, SE3's preparation checks pass. No full build of SE3 was run from this
checkout. The build name and pin are immutable.

You can inspect the workflow without building:

```sh
nix run .#build-from-source -- --work-dir "$HOME/builds/se3-example" --dry-run
```

The wrapper supplies Nix host tools and orchestrates the existing GE/Podman
workflow. It is not a pure sandboxed Nix derivation compiling all of Proton.
The prebuilt package and a wrapper around your own resulting archive both
integrate with `programs.steam.extraCompatPackages`.

If a future GE revision adds a download, record its origin, size and hash in
that NEW pin's contrib manifest and prefetch it before retrying. Do not allow
network access during compilation or change an existing pin to hide drift.
The `pic.zip` Piper input is branch-derived: its hash intentionally fails if
the upstream branch archive changes. The release cache preserves the exact
observed bytes. A supplied `--contrib-cache` uses the ordinary prefetcher's
original upstream URLs only for missing entries; use a complete verified
cache to avoid that branch-drift dependency.

The retained historical pin and patch files support regression controls;
they are not alternative defaults for SE3. The selected files are
`config/ge-proton11-11-se3.env` and `patches/series-ge-proton11-11-se3`.
`scripts/build-se1.sh` and `scripts/build-se2.sh`, with their pins, are kept so
the `se1` and `se2` tags stay reproducible; `build-se1.sh` predates the receipt
requirement and neither runs end-to-end against these scripts, so build SE1
and SE2 from their own tags.
