# j773g installer-image review

## Final artifact

- Installer ZIP: `/home/pax/Documents/gravity-nix/os/nixos-gravity-j773g-20261223T130034Z.zip`
- Build copy/hard link: `/home/pax/Documents/gravity-nix/build/nixos-gravity-j773g-20261223T130034Z.zip`
- SHA-256: `24a9dcecc7ccd4351e65e75bc6b6c545c1ccc68c7005abd33abcbd3197a20254`
- Sidecar: `/home/pax/Documents/gravity-nix/os/nixos-gravity-j773g-20261223T130034Z.zip.sha256`
- Release catalog: `/home/pax/Documents/gravity-nix/installer/os_list-nixos.json`
- Generated catalog: `/home/pax/Documents/gravity-nix/build/os_list-nixos.json`

The ZIP contains `esp/EFI/BOOT/BOOTAA64.EFI`, `esp/m1n1/boot.bin`, `boot.img`, and `root.img`, plus the ESP directories. Its catalog names `nixos-gravity-j773g-20261223T130034Z.zip`, targets `j773g`, supports firmware `26.6.2`, and retains EFI `524288000B`, Boot `1073741824B`, and Root `13515096064B` with Root expansion enabled. The ESP volume ID is `0x1f5c5309`.

This is a successful build and scratch verification result, **not** a claim that the image works on a Mac. No installer, reboot, flash, real `/boot` or ESP write, or garbage collection was performed.

## Review commits

The original result was protected locally as `3ed2c82`; nothing was pushed. The review commits are:

```text
2fce981 shell: harden build and verification scripts
e9a0e53 nix: separate platform, desktop, and image modules
4edc2e0 tests: verify artifacts by behavior
efaf86d build: keep generated catalogs out of tracked state
540f880 docs: align installer instructions with current image
cb1df03 review: preserve module compatibility and harden checks
02adb67 shell: check evaluation tools before path setup
68a98ba build: select the actual Nix executable provider
3268089 build: propagate formatter activation failures
a1a61ca tests: close artifact and boot-test verification gaps
20c476f docs: clarify scratch writes and review fixtures
8dc1c02 build: harden formatter and artifact validation
413460d tests: pin boot inputs and validate restored fstab
522960f release: select final j773g installer artifact
630e37c build: serialize image builds
21e4f63 tests: close final artifact verification gaps
fb088f9 release: select final j773g installer artifact
```

The protected original remains at `/home/pax/Documents/gravity-nix-review-snapshot-20261223T103820Z/`; its ZIP checksum was rechecked successfully. The original ZIP SHA-256 is `4354641c2df3dff400a2dd72259d2b6caf00e4534222b88c3130974f0c882db7`.

### Main changes

- Split platform, desktop, and boot/image policy into separate Nix modules while preserving the public `nixosModules.default` behavior. Evaluated filesystem settings and the toplevel, GRUB-installer, and m1n1 derivation IDs remained unchanged.
- Hardened shell error handling, required-tool checks, Nix lock handling, Nix executable selection, stage1 validation, QEMU/tee status checks, and formatter activation/unmount markers.
- Made the formatter provide the in-chroot `/nix/store` mount expected by `prepare-root`, retain strict activation error propagation, and drain stacked formatter bind mounts with a bounded, ash-compatible cleanup loop.
- Added an atomic `flock` build lock held before any previous build state is inspected or deleted; a second active builder is rejected.
- Delayed publication into `os/` until the candidate ZIP passes its integrity and required-member checks.
- Replaced source-text checks with behavioral checks of ZIPs, filesystems, restored flakes, GRUB payloads, package binaries, and actual restored `/etc/fstab`.
- Added restored-source tree validation to reject symlinked or special-file ancestors/descendants, per-menuentry GRUB checks, regular-file ZIP member checks, and consistent stage1 sidecar rules.
- Made the optional boot test use `--inputs-from .` for its nixpkgs tools, run the full quick artifact check before boot, verify the evaluated NixOS version, and bound QEMU shutdown.
- Kept generated catalogs out of tracked build drift; the tracked installer catalog is an explicit release snapshot and now names the final ZIP.

## Verified checks

| Check | Result |
|---|---|
| `bash -n`, ShellCheck, `nixfmt --check`, `statix`, `deadnix`, Python AST, `git diff --check` | Passed |
| `./test/evaluate.sh` | Passed; toplevel `77c8r5ab…drv`, GRUB installer `zcnb272i…drv`, m1n1 `57x4q6bm…drv` |
| `./test/verify-artifacts.sh` | Passed (`DEEP=0`), including actual restored fstab validation |
| `DEEP=1 ./test/verify-artifacts.sh` | Passed; restored `/nix`, actual fstab, and package binary checks |
| ZIP CRC/test and sidecar checks | Passed for both `build/` and `os/` copies |
| `bash test/boot-test.sh` | Passed the optional EDK2/GRUB/NixOS scratch smoke test; console identifies `27.05.20261216.23bf328` |
| Negative fixtures | Held build lock, wrong stage1 filename/hash-only sidecar, wrong resolved fstab, symlinked source paths, missing per-entry GRUB `rootwait`, FIFO ZIP member, bad catalogs/ESP/GRUB/geometry, unsafe paths, missing binaries, and CRC mismatches were rejected during review |

The artifact checker verifies safe ZIP paths and regular-file member types, no symlink/duplicate members, ZIP and local-image CRCs, ESP file sets and hashes, exact partition geometry, per-entry GRUB Boot UUID/root selector/rootwait/Gravity parameters/kernel/initrd/toplevel payloads, restored source-tree safety and freshness, restored flake evaluation, package/service settings, and host-safe absolute-symlink resolution. Deep checks inspect the real restored fstab and Gravity kernel, m1n1, firmware loader, beatdropd, and Mesa payloads.

The optional EDK2 test is only a scratch EDK2 → GRUB → NixOS test. It does not exercise iBoot, stage1, m1n1 stage2, U-Boot, or the Mac's firmware.

## Comparison with the protected original

Comparison report: `/tmp/gravity-nix-zip-comparison-final-4.txt`.

- ZIP member order and member sizes are identical. The ESP payloads are byte-identical:
  - `esp/EFI/BOOT/BOOTAA64.EFI`: `ec842524dfc9f41d06439fd3cd3dc3014882eb6d23c149e8dc0010b4b296abb9`
  - `esp/m1n1/boot.bin`: `e48d2564484c05f91b0fe7e21636b4ba9ad8ee42ed9822f09feba488cf0a4141`
- Catalog differences are only the timestamped `name` and `package` fields (`103820` → `130034`).
- `boot.img` CRC changed `f9683dcd` → `90f346b3`; `root.img` CRC changed `b0122734` → `011f0598`. These images are not byte-reproducible.
- GRUB `grub.cfg` is identical. Direct Boot-file comparison found the same 305 file paths and metadata-only timestamp differences on all 305 files. The only payload difference is `grub/state`: its JSON object has the same keys and values but a different key order. `grubenv` is identical.
- Root content inventories (old → candidate → final-3 → final-4) found the expected source/module edits: `desktop.nix` and `platform.nix` were added under `/etc/nixos/image`; `README.md`, `flake.nix`, `default-config.nix`, `gnome-initial-setup.nix`, and `uuids.nix` changed. `/etc/fstab`, passwd, and group were byte-identical in the compared inventories. `/etc/shadow` contains the same lines in a different order.
- The restored top-level store path sets are identical (1338 entries), including a direct final-4 comparison. `/nix/var` has the same six files; only `db.sqlite` content changed. SQLite `Refs` rows match, and `ValidPaths` rows match after ignoring `validSince`; observed registration timestamps were `1798022541`, `1798028503`, `1798029617`, and `1798031150` across the comparison builds. Filesystem metadata/timestamps also changed.

These comparisons explain the changed ZIP members and observed payload differences; they are not a claim that every raw Btrfs metadata byte was compared or that repeated builds are byte-identical.

## Failures found and resolved

- `nixos-26.05` evaluation failed because gravity-nix needs `rustPlatform` and a Limine option absent there. The build uses gravity-nix's locked nixpkgs `23bf3288d87fd6d46b0f2ef6e7050b770839f5d6`; no input update was made.
- Strict `prepare-root` initially stopped at `findmnt` because the target store was not a mountpoint inside the chroot. The formatter now creates that mount explicitly.
- The next strict run exposed stacked bind mounts during cleanup. Cleanup now removes only mounts still present at each exact path, with a bounded failure instead of ignoring them.
- A diagnostic run used Bash `(( … ))` in the generated BusyBox ash init and printed `attempts: not found`; that artifact was discarded. The final init uses POSIX `[ … ]` and its VM log has no error markers.
- Quick fstab validation initially could not resolve `/etc/fstab` because its absolute symlink chain enters `/nix/store`. Quick mode now restores only the required store objects with ancestor-aware Btrfs restore patterns; deep mode still restores all of `/nix`.
- The first scratch-boot identity assertion looked for a kernel-version log line that this console does not emit. It now checks the actual `Welcome to NixOS 27.05.20261216.23bf328` line and passes. The failed assertion log is retained at `/tmp/gravity-nix-final-3-boot-failed-console.log`.
- The final independent review found a build-lock race, symlinked restored-source ancestors, and global rather than per-entry GRUB checks. These were fixed and exercised with held-lock, symlink, and bad-second-entry fixtures; ZIP file-type and stage1-format consistency checks were tightened at the same time.
- Two test-harness invocations were invalid (zsh ran `mapfile`, and a negative fixture had less than the required free space). They were rerun correctly; they were not product failures.
- Earlier implementation attempts also rejected the old GDM session-path patch as already applied and encountered a pinned-source HTTP 429. The patch is absent, and the pinned source retry succeeded without bypassing hashes.

## Decisions for the user

1. **GNOME initial setup:** the compatibility module sets `services.gnome.gnome-initial-setup.enable = false`. Upstream GDM adds the `/run/gdm/gdm.ran-initial-setup` tmpfiles entry and the `gnome-session@gnome-initial-setup` user-target wiring only when that option is enabled; evaluated checks found neither. This may break the intended first-boot stamp/session behavior. Choose either to enable the upstream option or to recreate all required wiring manually and test it on hardware. It was not silently changed in this no-module-toggle pass.
2. **Catalog presentation:** installer `SoftwareDescription.resolve` selects `.desktopGNOME` only when the lowercased catalog name contains `gnome`. The current name, `NixOS Gravity j773g (20261223T130034Z)`, therefore resolves as `.custom` with “Command line only, no desktop” despite GNOME being enabled. Decide whether to rename the entry to include GNOME (changing installer presentation) or request explicit installer metadata/support.
3. **Fixed IDs and stage1:** filesystem IDs remain intentionally non-unique across installations. Stage1 was not built or changed; only the local `boot/m1n1.bin` and sidecar hash match were verified. CDN equality and stage1/stage2/U-Boot/GRUB compatibility remain unproven.
4. **Remaining optional risks:** ZIP and sidecar publication is not a single atomic transaction, an old build directory is deleted before a replacement succeeds, and only four GC roots are retained. The build-lock race itself was fixed with `flock`; these remaining limitations were not changed in this pass.

## What the disabled modules lose

- `hardware.gravity.platform.enable = false`: Gravity power/sleep/restart handling, battery-limit support, udev/tmpfiles/sysctl quirks, and the module's Plasma touchpad default are omitted.
- `hardware.gravity.video.enable = false`: the additional VA-API decoder firmware/driver and `LIBVA_DRIVER_NAME=asahi` are omitted. Gravity Mesa graphics remains enabled.
- `hardware.gravity.audio.enable = false`: Gravity ALSA/UCM tuning, beatdropd/gravity-audio WirePlumber policy, beatdropd services/udev rules, and its dedicated audio user are omitted. Generic PipeWire remains enabled.

Beatdropd is present only as a package. **Do not enable beatdropd on j773g yet**; device identity, tuning, ALSA, watchdog, thermal, fault, and recovery behavior need hardware qualification.

## Hardware-only tests required

1. Full iBoot → stage1 → m1n1 stage2 → U-Boot → GRUB → Gravity kernel/NixOS chain, including retained-stage1 compatibility and the removable EFI path.
2. Installer execution from macOS, ESP firmware extraction, NVMe/Root mounting, and Root growth after `expand: true`.
3. GRUB generation update and rollback.
4. GNOME first-user creation, home creation, login, group membership, and the unresolved initial-setup wiring decision.
5. Headphone/HDMI audio with beatdropd disabled; built-in speaker/microphone tuning is not enabled.
6. Gravity Repair, stage1 upgrade, and Uninstall. Repair is not a NixOS/GRUB filesystem repair; Uninstall is destructive.
7. Sleep behavior. The j773g profile is Alpha and says sleep does not work yet.
8. Behavior of the fixed filesystem IDs across multiple installations.

## Verified versus assumed

Verified locally: source evaluation, static checks, ZIP/catalog/filesystem/GRUB contents, restored flake and package behavior, deep fstab/binary checks, formatter success markers, and the optional EDK2 scratch boot. Assumed or unverified: installer execution on macOS, Apple firmware/stage1 compatibility, hardware GNOME behavior, audio, sleep, repair/uninstall, and all other j773g hardware behavior. The installer-source conclusions about catalog resolution and package/path handling were checked against the installer source, but the catalog presentation decision above remains open.
