# Testing the NixOS entry with the Gravity installer on macOS

The Gravity macOS installer reads an OS catalog and a package repository from
an HTTPS or `file://` source. This repository can be used as that repository,
but the current build catalog and the committed catalog snapshot are distinct:

```
gravity-nix/
├── build/os_list-nixos.json       # current generated catalog (gitignored)
├── installer/os_list-nixos.json   # committed catalog snapshot
├── os/<the package zip>           # generated/ignored; build hard-links here
└── boot/m1n1.bin (+ .sha256)      # tracked local stage1 inputs
```

For a current build, select `build/os_list-nixos.json`. The tracked catalog is
refreshed explicitly for a release; the build does not modify it. Relative
package names resolve under `os/`. For j773g, `boot_object = m1n1.bin` resolves
under `boot/`; the board profile has no additional boot-asset directory.

## Produce and check the package

The image build runs on aarch64 Linux. The root image is populated inside a
QEMU VM with 9p shares, which macOS cannot host. With the repository checked
out:

```sh
./image/build-image.sh
./test/evaluate.sh
./test/verify-artifacts.sh
DEEP=1 ./test/verify-artifacts.sh
```

The build needs about 25 GiB of free space. It writes the current ZIP and
catalog under `build/`, and places the ZIP and sidecar in `os/`. It does not
build stage1 or write to the Mac's `/boot` or ESP.

## Run the installer

Copy the current ZIP and its sidecar, the selected catalog, and the stage1
files to the Mac, or serve this repository from a suitable HTTPS/file source.
Back up the Mac first. Then, from macOS with the installer built from the
public installer repository:

```sh
gravity-installer --tui \
  --catalog build/os_list-nixos.json \
  --repository .
```

Use `--catalog installer/os_list-nixos.json` only when that committed snapshot
names the ZIP you intentionally want to test. The installer warns that the
selected partitions will be removed; this is destructive.

The following behavior was checked against the installer source:

- `package` resolves under the repository's `os/` directory.
- Stage1 is downloaded from `boot/m1n1.bin` and its `.sha256` sidecar, and is
  verified before partition changes. The local tracked pair matches; this does
  not prove that it matches the CDN or that it is compatible with this image.
- `next_object = m1n1/boot.bin` is an ESP path. The installer writes a
  `chainload=<EFI UUID>;<next_object>` startup variable; it is not another
  repository download and does not resolve under `boot/`.
- `boot.img` and `root.img` are raw partition images. The EFI `source: esp`
  tree is copied to a FAT ESP, formatted with the catalog's fixed volume ID.
  Root is the only partition with `expand: true`.
- The catalog format has no package SHA-256 or signature field. The ZIP
  sidecar is useful for local integrity checking, but it is not an
  installer-enforced package signature. Candidate review identity covers the
  catalog metadata and repository URL, not the ZIP bytes.

## Expected first boot and hardware checklist

The intended chain is iBoot → stage1 → m1n1 stage2 → U-Boot → GRUB → Gravity
kernel/NixOS initrd. GNOME Initial Setup is intended to create the first user
and home through AccountsService. None of those hardware paths has been
verified by this repository's QEMU formatter.

Before calling the image working on j773g, test:

1. The full Apple boot chain and removable EFI path.
2. Installer execution from macOS, ESP firmware extraction, NVMe/Root mounting,
   and Root growth after `expand: true`.
3. GRUB generation updates and rollback.
4. GNOME first-user creation, login, and the intended group membership.
5. Headphone/HDMI audio with beatdropd disabled; built-in speaker/microphone
   tuning is not enabled in this image.
6. Gravity Repair, stage1 upgrade, and Uninstall. Repair is not a NixOS/GRUB
   filesystem repair, and Uninstall is destructive.
7. Sleep behavior. The j773g installer profile is Alpha and says sleep does
   not work yet.

The optional `test/boot-test.sh` boots only a scratch EDK2/GRUB/kernel image.
It cannot exercise iBoot, m1n1 stage1/stage2, or U-Boot.

## Known limitations

- Filesystem IDs are fixed intentionally; no per-install randomization was
  added. Multiple installations from this ZIP therefore share ext4, Btrfs, and
  FAT filesystem IDs. Unique per-install IDs need an installer/artifact design
  change, not a documentation workaround.
- `hardware.gravity.platform.enable = false` omits Gravity's power/sleep/
  restart, battery-limit, udev/tmpfiles, and sysctl quirks, plus the module's
  Plasma touchpad default.
- `hardware.gravity.video.enable = false` omits the additional VA-API decoder
  firmware/driver and `LIBVA_DRIVER_NAME=asahi`; Gravity Mesa graphics remains
  enabled.
- `hardware.gravity.audio.enable = false` omits Gravity's ALSA/UCM tuning,
  beatdropd/gravity-audio WirePlumber policy, beatdropd services/udev rules,
  and its dedicated audio user. Generic PipeWire remains enabled.
