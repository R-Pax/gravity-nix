# gravity-image

This directory is a temporary port of the image builder from `gravity-nixos`.
It is intended to reproduce the known-good j773g installer image without
changing the fork's `modules/` or `pkgs/` directories.

The reference is `nixos-26.05-gnome-20261220T204210Z.zip`, SHA-256
`abf83aff599b8b2c4dabac0ea34de36c7b3ea888897dc3dc51cd4ea47318384e`.
It boots on the M4 Mac mini (j773g) according to the hardware test report.
The reference ZIP is an input only; this directory never modifies it.

## Source layout

- `default.nix` is the temporary old Gravity hardware module. It imports the
  fork's `modules/firmware` and `modules/audio`, enables ESP loading with
  updates disabled, and enables beatdropd.
- `pkgs` is a checkout symlink to the fork's package expressions; the builder
  stages real copies for evaluation and the installed `/etc/nixos` tree.
- `modules/firmware` and `modules/audio` are checkout symlinks to the fork's
  modules; the builder stages real copies in both the build view and the
  installed `/etc/nixos` tree.
- `installer-configuration.nix` is the generic GNOME installer configuration.
- `build-toplevel.nix`, `gnome-initial-setup.nix`, the GDM patch and
  `uuids.nix` are supporting temporary image code.
- `build-image.sh` builds the ZIP and its installer catalog.
- `installed-flake.nix` is the installed flake template, and
  `installed-flake.lock` is its reference-generated relative-path lock. The
  build stages the same direct layout in the temporary build view and in
  `/etc/nixos`, so an installed builder can rebuild without old-path rewrites.
- `test/` contains the evaluation and artifact checks. The build uses the
  reference kernel assets and does not update them.

The fork's complete `hardware.gravity` module is not imported or enabled; only
`modules/firmware` and `modules/audio` are imported. Firmware uses
`loadFromEsp = true` and `update.enable = false`; audio enables beatdropd with
the image's pinned nixpkgs package set. The temporary module above configures
the reference kernel directly. The ported files carry the gravity-nixos GPL-2.0
license in `LICENSE`; the fork's root MIT license is unchanged.

## External reference inputs

Set `GRAVITY_IMAGE_INPUTS` to an absolute directory outside the Git worktree.
It must contain:

```text
assets/
esp/
gravity.icns
m1n1.bin
m1n1.bin.sha256
```

The non-firmware `assets/` tree is required, including `vmlinuz`,
`kernel.config`, `modules/`, `dtb/`, and `aquamarine-0.11.0-hdmi.patch`.
`assets/firmware/` is deliberately excluded: vendor firmware is loaded from
the ESP by `modules/firmware`, not baked into the image.

Take `assets/` from `/etc/nixos/assets` in the reference `root.img`, excluding
`firmware/`, and take `esp/` and `gravity.icns` from the reference ZIP.
`m1n1.bin` is the separate stage1 object from the reference gravity-nixos
`boot/` directory. It is not the assembled `esp/m1n1/boot.bin` payload inside
the ZIP.

`reference-inputs.sha256` contains the expected hashes for all 5122 supplied
files, including the kernel, modules, DTBs, ESP files and stage1; vendor
firmware is not an input.
The builder verifies every file before evaluation and rejects missing, extra,
or symlinked files in `assets/` and `esp/`. No firmware, kernel assets, ESP
files or binaries are tracked in Git.

The reference assets contain case-distinct module names, such as
`xt_DSCP.ko.xz` and `xt_dscp.ko.xz`, with different contents. Supply and stage
them on a case-sensitive filesystem. A case-insensitive macOS directory cannot
represent both files and copying through one silently loses one variant. Run
the builder in a case-sensitive Linux workspace, or extract a case-preserving
archive there, and copy only the finished ZIP and catalog back to macOS.

The pinned input trees can also be supplied explicitly to avoid network
access:

```sh
export GRAVITY_IMAGE_NIXPKGS_PATH=/absolute/path/to/pinned/nixpkgs
export GRAVITY_IMAGE_FIRN_PATH=/absolute/path/to/pinned/firn
```

Without those overrides, the builder resolves the revisions in
`gravity-image/flake.lock`: nixpkgs `5d67bbb77f884d1241d78cc7037efa20762c5294`
and Firn `28da0767905094c9daa1bceeedbbf14a1161702a`. Resolved and supplied
trees are both checked against the lock's NAR hashes before use. The fork's
root flake and lock are not changed by this port.

## Build

Run the builder in a Linux Nix/QEMU environment with about 25 GiB free space,
under tmux or another persistent session with a log:

```sh
GRAVITY_IMAGE_INPUTS=/absolute/path/to/reference-inputs \
GRAVITY_IMAGE_NIXPKGS_PATH=/absolute/path/to/pinned/nixpkgs \
GRAVITY_IMAGE_FIRN_PATH=/absolute/path/to/pinned/firn \
bash gravity-image/build-image.sh
```

`GRAVITY_IMAGE_SPACE_PATH` optionally selects the filesystem whose free space
is checked. It defaults to the port directory; a disposable guest can set it to
`/` when the artifacts are on a 9p share but the resized guest root is the
build workspace.

Outputs are written below `gravity-image/`:

- `os/nixos-26.05-gnome-<timestamp>.zip` is the new package; existing ZIPs are
  not overwritten.
- `installer/os_list-nixos.json` selects that package.
- `boot/m1n1.bin` and its sidecar are the separate stage1 repository object.
- `build/vm.log` contains the formatter VM log. `VMSTEP: final success` is
  emitted only after the VM unmounts its filesystems and syncs.

Host-side staging copies use `--no-preserve=ownership` so a 9p share cannot
leak host ownership into the build; the formatter retains BusyBox-compatible
copy commands and assigns the installed root's ownership. The
builder still has the reference implementation's Linux host-tool assumptions
and removes its temporary `build/` directory at startup. Completed
ZIPs are preserved by the hard links in `os/`. A QEMU/EDK2 boot does not test
the real iBoot, m1n1, U-Boot or J773g hardware handoff; that remains a hardware
test, not a claimed verification.
