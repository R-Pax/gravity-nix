# gravity-nix j773g installer image

This branch builds a NixOS installation ZIP for Gravity's existing macOS
installer, targeting the M4 Mac mini (`j773g`). It uses the pinned
`Youwes09/gravity-nix` flake input for the Gravity kernel, m1n1 stage2, U-Boot,
Mesa, beatdropd, and ESP firmware loader. It uses the upstream modules and
packages rather than copying them into this repository.

The first image keeps EFI + Boot + Root, fixed bootstrap filesystem IDs, NixOS
GRUB generations, and the GNOME first-boot compatibility module.
`hardware.gravity.audio.enable`, `platform.enable`, and `video.enable` are
false; `graphics.enable` remains true. Beatdropd is present as a package but
its services, udev rules, and audio policy are not enabled. See `REVIEW.md` for
the reasons and the functionality lost by the platform/video choices.

Stage1 is not built. The existing `boot/m1n1.bin` and its sidecar remain
installer inputs and are retained byte-for-byte. The installer verifies that
local stage1/sidecar pair before partition changes; compatibility of this
stage1 with the new stage2/U-Boot/GRUB chain still requires hardware testing.

`nixos-26.05` was tried first. Gravity-nix `fe26880` did not evaluate against
that revision, so this branch uses gravity-nix's locked nixpkgs revision
`23bf3288d87fd6d46b0f2ef6e7050b770839f5d6`. The exact revision, not a branch
name, is the release guarantee. `system.stateVersion = "26.05"` is a NixOS
state-compatibility setting, not a claim about the nixpkgs revision.

## Build

Run on aarch64 Linux with about 25 GiB free and enough memory for the Nix and
QEMU builds. Use the committed lock; do not run `nix flake lock` as part of a
build.

```sh
./image/build-image.sh
```

The script checks its required tools and writes the ZIP, SHA-256 sidecar, and
current catalog under `build/`. It also hard-links the ZIP into `os/` and copies
the sidecar there. Generated `build/` and `os/` content is ignored by Git; the
build does not rewrite the tracked catalog snapshot in `installer/`.

The VM formatter requires a final success marker after unmounts and `sync`, and
also requires QEMU to exit successfully. QEMU is only an unprivileged image
formatter. A successful build is not a hardware boot test.

## Tests

```sh
./test/evaluate.sh
# after a build:
./test/verify-artifacts.sh
# optional full /nix restore and target-fstab/package-binary checks:
DEEP=1 ./test/verify-artifacts.sh
# optional EDK2 scratch-image smoke test (not an Apple boot-chain test):
bash test/boot-test.sh
```

The artifact verifier compares the installed flake with the repository,
evaluates the restored flake, checks the ZIP/ESP/GRUB/filesystem contents, and
can inspect package binaries in a deep restore. During this review, negative
fixtures were used to confirm that these checks fail when content is corrupted;
they are not a committed self-test suite.

No installer, reboot, flash, garbage collection, or write to the Mac's actual
`/boot` or ESP is performed by the build or these checks. The formatter does
write scratch files under `build/` and `/tmp`, including a scratch `/boot`
mount inside QEMU. The EDK2 script uses scratch copies and cannot validate the
iBoot/m1n1/U-Boot chain; real j773g hardware testing is still required. See
`installer/TESTING.md` for the installer workflow and hardware checklist.
