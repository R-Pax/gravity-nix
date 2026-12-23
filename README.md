# gravity-nixos installer image

This branch builds a NixOS installation ZIP for Gravity's existing macOS
installer, targeting the M4 Mac mini (`j773g`). It uses the pinned
`Youwes09/gravity-nix` flake input for the Gravity kernel, m1n1 stage2, U-Boot,
Mesa, beatdropd, and ESP firmware loader. It does not copy those packages or
use the COPR kernel, Firn overlay, reference-ZIP boot files, or custom boot
hook.

The first image keeps EFI + Boot + Root, fixed bootstrap filesystem IDs, NixOS
GRUB generations, and the existing GNOME first-boot compatibility module.
`hardware.gravity.audio.enable` is false; beatdropd is present as a package but
its services and audio policy are not enabled. Stage1 is not built: the
existing `boot/m1n1.bin` and its sidecar remain installer inputs.

`nixos-26.05` was tried first. Gravity-nix `fe26880` did not evaluate against
that revision, so this branch uses gravity-nix's locked nixpkgs revision
`23bf3288d87fd6d46b0f2ef6e7050b770839f5d6` (nixos-unstable). This is not a
stable-release claim.

## Build

Run on aarch64 Linux with about 25 GiB free and enough memory for the Nix and
QEMU builds:

```sh
nix flake lock
./image/build-image.sh
```

The script builds in `build/`, writes the ZIP and catalog there, and links the
ZIP and SHA-256 sidecar into `os/`. It uses QEMU only as an unprivileged image
formatter. A successful build is not a hardware boot test.

The VM formatter requires a final success marker after unmounts and `sync`,
and also requires QEMU to exit successfully. The EDK2 test in `test/boot-test.sh`
cannot validate the iBoot/m1n1/U-Boot chain; real j773g hardware testing is
still required.

## Tests

```sh
./test/evaluate.sh
# after a build:
./test/verify-artifacts.sh
# optional full /nix restore and target-fstab/package-binary checks:
DEEP=1 ./test/verify-artifacts.sh
```

No installer, reboot, flash, `/boot` write, or ESP write is performed by the
build. The EDK2 script is only an optional scratch-image smoke test; it does
not validate the Apple m1n1/U-Boot chain.
