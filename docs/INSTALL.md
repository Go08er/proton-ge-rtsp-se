# Installation

SE4-P21, SE4-P20.1 and SE3 are experimental pre-releases, intended for people
comfortable debugging Proton. Keep another compatibility tool available.
Nothing here promises a specific VR runtime or headset setup will work.

SE4-P21 is the newest pre-release; SE4 will be the first full release.
SE4-P21 is SE4-P20.1 with three repairs. How to install SE4-P20.1 and SE3 is
under "SE4-P20.1" and "SE3" below.

## SE4-P21

### Manual Steam installation

Exit Steam first. Download `proton-ge-11-19-rtsp-se4-p21.tar.gz`
(599,462,959 bytes) and `SHA256SUMS` from the
[SE4-P21 pre-release](https://github.com/Go08er/proton-ge-rtsp-se/releases/tag/se4-p21);
run `sha256sum --check --ignore-missing SHA256SUMS` in the download directory.
It must report the package as `OK`. Its SHA-256 is
`ff242f6018a073c2902e154182e8a27f3564fe775b957f8d01ceb4f0164420bb`.
Extract it into `compatibilitytools.d` without overwriting an existing tool:

```sh
mkdir -p "$HOME/.local/share/Steam/compatibilitytools.d"
tar -xzf proton-ge-11-19-rtsp-se4-p21.tar.gz \
  -C "$HOME/.local/share/Steam/compatibilitytools.d"
```

Start Steam yourself. In the game's Properties → Compatibility menu, select
`proton-ge-11-19-rtsp-se4-p21`. If you used SE4-P20.1 before, you have to
select SE4-P21 there once; SE4-P20.1 can stay installed beside it. If you use
Flatpak Steam, use its own compatibility tool directory instead.

The file `RTSP-GE-BUILD.txt` in the package calls it "0 (local game-test
artifact)", as SE3's does. It comes from the build setting
`PIN_PACKAGE_RELEASE=0`, which the project keeps for its builds; it has no
effect on what is compiled.

### NixOS prebuilt package

Use the tag `se4-p21`:

```nix
inputs.rtsp-se.url = "github:Go08er/proton-ge-rtsp-se/se4-p21";

# In the NixOS configuration, with rtsp-se passed through specialArgs:
imports = [ rtsp-se.nixosModules.default ];
programs.proton-ge-rtsp.enable = true;
```

The package can also be used directly, and the notes on `extraCompatPackages`
are the same as for SE3 (see below). If you follow `main` without a tag, you
move to SE4-P21 at your next update. To stay on an older version, name its
tag, `se4-p20.1` or `se3`. The flakes define the same module option, so don't
import two of their modules: to keep two versions side by side, add both
`prebuilt` packages to `programs.steam.extraCompatPackages` instead.

### Your own SE4-P21 build

Build it as described in [BUILDING.md](BUILDING.md#build-se4-p21-main). A good
build ends with `Verified local build: …/proton-ge-11-19-rtsp-se4-p21.tar.gz`.
Check the package as described there before its first start: Proton adds
files to the folder when it starts, and the check fails after that. Then
install your own archive as above, or wrap it in the Nix package:

```nix
programs.proton-ge-rtsp.package = pkgs.callPackage
  "${rtsp-se}/nix/prebuilt.nix" {
    localArchive = /path/to/your/verified/proton-ge-11-19-rtsp-se4-p21.tar.gz;
  };
```

### Differences from SE3 and SE4-P13 for the user

- There is only one DXVK, GE-Proton11-19's, for every game. SE4-P13's switch
  `PROTON_DXVK_LEGACY` and the second DXVK are gone; SE4-P21 uses GE's
  launcher unchanged.
- `PROTON_HLS_UNCAP=1` lifts the 1080-line limit of the HLS quality choice.
- What SE4-P21 changes and its known issues are in
  [DEVELOPMENT.md](DEVELOPMENT.md).

## SE4-P20.1

SE4-P20.1 stays available on its
[pre-release page](https://github.com/Go08er/proton-ge-rtsp-se/releases/tag/se4-p20.1).
Install it as SE4-P21 above, with these names: the package
`proton-ge-11-19-rtsp-se4-p20.1.tar.gz` (599,478,865 bytes, SHA-256
`1a11ec452ae5e18e51cd0e6f33f7a4033787cd307f5b849627712959a2cea46d`), the tool
`proton-ge-11-19-rtsp-se4-p20.1` and the Nix tag `se4-p20.1`. It lacks the three
repairs of SE4-P21 (see [DEVELOPMENT.md](DEVELOPMENT.md)).

## SE3

### Manual Steam installation

Exit Steam first. Download the SE3 archive and `SHA256SUMS` from the SE3
prerelease; run `sha256sum --check --ignore-missing SHA256SUMS` in the download
directory. It must report the SE3 binary archive as `OK`; the checksum file
also lists optional source assets. Extract into `compatibilitytools.d` without
overwriting an existing tool. On a typical Linux installation:

```sh
mkdir -p "$HOME/.local/share/Steam/compatibilitytools.d"
tar -xzf proton-ge-11-11-rtsp-se3.tar.gz \
  -C "$HOME/.local/share/Steam/compatibilitytools.d"
```

Start Steam yourself. In the game's Properties → Compatibility menu, select
`proton-ge-11-11-rtsp-se3`. If you use Flatpak Steam, use its own compatibility
tool directory instead. Do not copy an entire game prefix between tools just
to install this one.

SE3 does not require or interpret `PROTON_XR_MODE`. For a WineWayland setup,
`PROTON_USE_WAYLAND=1` remains the ordinary backend selection. Do not add
unrelated environment switches to make this candidate work. Host Discord/VR
wrappers, if needed by your setup, remain your own configuration.

### NixOS prebuilt package

Add this repository as a flake input and import its module:

```nix
inputs.rtsp-se3.url = "github:Go08er/proton-ge-rtsp-se/se3";

# In the NixOS configuration, with rtsp-se3 passed through specialArgs:
imports = [ rtsp-se3.nixosModules.default ];
programs.proton-ge-rtsp.enable = true;
```

Or use the package directly:

```nix
programs.steam.extraCompatPackages = [
  rtsp-se3.packages.x86_64-linux.prebuilt
];
```

Use `extraCompatPackages`, not `environment.systemPackages`. The package
has the `steamcompattool` output expected by the NixOS Steam module, preserves
the original binaries and launcher, and verifies the release archive hash.
Only x86_64 Linux is currently supported. Configure Steam licensing and your
graphics/VR environment as you normally would; this module does not manage
your headset, network, Discord installation or game launch options.

### Your own SE3 build

Run the [automated source-build workflow](BUILDING.md#build-se3) from the `se3` tag.
The resulting archive can be installed manually as above, or wrapped in the
same Nix package:

```nix
programs.proton-ge-rtsp.package = pkgs.callPackage
  "${rtsp-se3}/nix/prebuilt.nix" {
    localArchive = /path/to/your/verified/proton-ge-11-11-rtsp-se3.tar.gz;
  };
```

The source-build app runs the pinned GE build in an offline Podman container;
it is deliberately not advertised as a pure `nix build` compilation derivation.
Do not disable the Nix sandbox to pretend otherwise.

Use the `se3` tag for SE3 in Nix (SE2 users: the `se2` tag). SE1 users on Nix should keep using `se1-nix1`,
not the original `se1` tag: it fixes a `callPackage` argument collision in
the default remote-download path.

The package layout follows the
[Nixpkgs GE package](https://github.com/NixOS/nixpkgs/blob/nixos-unstable/pkgs/by-name/pr/proton-ge-bin/package.nix)
and the `extraCompatPackages` interface in the
[NixOS Steam module](https://github.com/NixOS/nixpkgs/blob/nixos-unstable/nixos/modules/programs/steam.nix).
