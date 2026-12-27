# Installation

SE3 is experimental and intended for people comfortable debugging Proton.
Keep another compatibility tool available. Nothing here promises a specific
VR runtime or headset setup will work.

SE4-P20, the development checkpoint on `main`, has no binary. To try it, build
it yourself and install your own archive (see "Your own SE4-P20 build" below).

## Manual Steam installation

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

## NixOS prebuilt package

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

## Your own source build

Run the [automated source-build workflow](BUILDING.md#build-se3-the-latest-release).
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

Use the `se3` tag for Nix (SE2 users: the `se2` tag). SE1 users on Nix should keep using `se1-nix1`,
not the original `se1` tag: it fixes a `callPackage` argument collision in
the default remote-download path.

## Your own SE4-P20 build

Build it as described in [BUILDING.md](BUILDING.md#build-se4-p20-main). A good
build ends with `Verified local build: …/proton-ge-11-19-rtsp-se4-p20.tar.gz`.
Check the package as described there before its first start: Proton adds
files to the folder when it starts, and the check fails after that.

Then install it manually, as above, with your own archive:

```sh
mkdir -p "$HOME/.local/share/Steam/compatibilitytools.d"
tar -xzf /path/to/your/proton-ge-11-19-rtsp-se4-p20.tar.gz \
  -C "$HOME/.local/share/Steam/compatibilitytools.d"
```

and select `proton-ge-11-19-rtsp-se4-p20` in the game's Compatibility menu.
`nix/prebuilt.nix` accepts only an SE3 archive. Install your SE4-P20 archive
by hand.

Differences from SE3 and SE4-P13 for the user:

- There is only one DXVK, GE-Proton11-19's, for every game. SE4-P13's switch
  `PROTON_DXVK_LEGACY` and the second DXVK are gone; SE4-P20 uses GE's
  launcher unchanged.
- `PROTON_HLS_UNCAP=1` lifts the 1080-line limit of the HLS quality choice.
- What SE4-P20 changes and its known issues are in
  [DEVELOPMENT.md](DEVELOPMENT.md).

The package layout follows the
[Nixpkgs GE package](https://github.com/NixOS/nixpkgs/blob/nixos-unstable/pkgs/by-name/pr/proton-ge-bin/package.nix)
and the `extraCompatPackages` interface in the
[NixOS Steam module](https://github.com/NixOS/nixpkgs/blob/nixos-unstable/nixos/modules/programs/steam.nix).
