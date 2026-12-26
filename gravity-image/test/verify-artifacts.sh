#!/usr/bin/env bash
# Independent checks on the built image, written against the artifacts
# themselves instead of against build-image.sh's own claims:
#   - the zip's member list and the esp member hashes match the pins in
#     build-image.sh,
#   - the boot partition's GRUB config points at the real kernel with the
#     right cmdline and no devicetree override,
#   - the root filesystem carries the /etc/nixos flake with the platform
#     module import and the first-boot account setup.
#
# Usage: bash test/verify-artifacts.sh [build-dir]
set -Eeuo pipefail

REPO_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
BUILD="${1:-$REPO_DIR/build}"

ZIP=$(ls "$BUILD"/nixos-26.05-gnome-*.zip 2>/dev/null | head -n1)
[[ -n "$ZIP" ]] || { echo "no zip in $BUILD, run build-image.sh first"; exit 1; }

log() { printf '\033[1;36m==> %s\033[0m\n' "$*"; }
fail() { printf '\033[1;31mFAIL: %s\033[0m\n' "$*"; exit 1; }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# -------------- zip members and esp pins --------------

log "Zip member list and the esp pins"
# The text manifest is the independent pin source. Select only the files
# that belong in the ZIP; kernel assets and stage1 are checked separately.
cp "$REPO_DIR/reference-inputs.sha256" "$TMP/pins.txt"
python3 - "$ZIP" "$TMP/pins.txt" <<'PYEOF'
import hashlib, sys, zipfile

zip_path, pins_path = sys.argv[1], sys.argv[2]
pins = {}
for line in open(pins_path):
    fields = line.strip().split(None, 1)
    if len(fields) != 2:
        continue
    sha256, name = fields
    if name.startswith("esp/") or name == "gravity.icns":
        pins[name] = sha256

# esp/EFI/fedora/grub.cfg is pinned as fetched, then build-image.sh rewrites
# it into the redirect towards the image's own Boot partition; the build
# checks the pin before the rewrite, so only the untouched members are
# compared here.
rewritten = {"esp/EFI/fedora/grub.cfg"}

with zipfile.ZipFile(zip_path) as archive:
    members = sorted(i.filename for i in archive.infolist() if not i.is_dir())
    expected = sorted(set(pins) | {"boot.img", "root.img"})
    if members != expected:
        missing = set(expected) - set(members)
        extra = set(members) - set(expected)
        raise SystemExit(f"member mismatch, missing: {sorted(missing)}, extra: {sorted(extra)}")
    for name, sha256 in sorted(pins.items()):
        if name in rewritten:
            continue
        digest = hashlib.sha256(archive.read(name)).hexdigest()
        if digest != sha256:
            raise SystemExit(f"{name}: sha256 mismatch against the reference manifest")
print(f"{len(pins) - len(rewritten)} pinned members match, {sorted(rewritten)[0]} checked separately")
PYEOF

# The ESP redirect must point at the image's own Boot partition.
ESP_UUIDS_JSON="$(nix-instantiate --eval --json --strict "$REPO_DIR/uuids.nix")" \
    || fail "could not evaluate uuids.nix"
BOOT_UUID="$(python3 -c 'import json, sys; print(json.load(sys.stdin)["bootUuid"])' <<<"$ESP_UUIDS_JSON")"
python3 - "$ZIP" "esp/EFI/fedora/grub.cfg" > "$TMP/esp-grub.cfg" <<'PYEOF'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1]) as archive:
    sys.stdout.buffer.write(archive.read(sys.argv[2]))
PYEOF
grep -q "$BOOT_UUID" "$TMP/esp-grub.cfg" || fail "the ESP grub.cfg redirect does not point at the image Boot partition"

# -------------- boot partition --------------

log "Boot partition: native menuentry and the kernel"
debugfs -R "cat /grub2/grub.cfg" "$BUILD/boot.img" > "$TMP/grub.cfg" 2>/dev/null
grep -q "menuentry 'NixOS 26.05 (Gravity kernel)'" "$TMP/grub.cfg" || fail "menuentry missing"
grep -q 'linux /gravity/Image ' "$TMP/grub.cfg" || fail "kernel path wrong"
grep -q 'root=UUID=' "$TMP/grub.cfg" || fail "no root= line"
grep -q 'rootflags=subvol=nixos,compress=zstd:1' "$TMP/grub.cfg" || fail "rootflags wrong"
grep -q 'rootwait idle=nop arm64.nowfxt' "$TMP/grub.cfg" || fail "the gravity kernel args are missing"
grep -q 'initrd /gravity/initrd' "$TMP/grub.cfg" || fail "initrd path wrong"
# The device tree is deliberately not loaded from here; u-boot passes its own
# j773g control tree, so a devicetree line would override the proven chain.
if grep -q 'devicetree' "$TMP/grub.cfg"; then fail "unexpected devicetree line"; fi
debugfs -R "stat /gravity/Image" "$BUILD/boot.img" >/dev/null 2>&1 || fail "kernel image missing"
debugfs -R "stat /gravity/initrd" "$BUILD/boot.img" >/dev/null 2>&1 || fail "initrd missing"

# -------------- root filesystem --------------

log "Root filesystem: /etc/nixos flake and the first-boot account setup"
# btrfs restore works on the raw image, no root needed; -i skips broken dir
# entries. The path regex keeps the restore to the config sources and the
# generated activation files instead of the whole store, and it needs the
# trailing $ and a pre-created destination. Restore symlinks too: /bin/sh
# and /etc/fstab are links in the activated system. The alternation must
# cover both top-level directories; a nested optional /bin group makes
# btrfs restore skip that symlink.
mkdir -p "$TMP/root"
btrfs restore -i -S -r 256 "$BUILD/root.img" "$TMP/root" \
    --path-regex '^/(bin|etc)(/.*)?$' > /dev/null 2>&1 \
    || fail "btrfs restore could not read root.img"
# A root populated only with store paths is a skeleton. Activation must have
# run during the build, rather than being deferred to the installed system's
# first boot, so these generated entries must already exist in root.img.
[[ -e "$TMP/root/bin/sh" || -L "$TMP/root/bin/sh" ]] \
    || fail "the root image has not been activated (bin/sh is missing)"
[[ -e "$TMP/root/etc/fstab" || -L "$TMP/root/etc/fstab" ]] \
    || fail "the root image has not been activated (etc/fstab is missing)"
[[ -f "$TMP/root/etc/NIXOS" ]] || fail "the /etc/NIXOS marker is missing"
[[ -f "$TMP/root/etc/nixos/flake.nix" ]] || fail "the /etc/nixos flake is missing"
grep -q 'nixosConfigurations.nixos-m4' "$TMP/root/etc/nixos/flake.nix" \
    || fail "the flake has no nixosConfigurations.nixos-m4"
grep -q 'path:./inputs/nixpkgs' "$TMP/root/etc/nixos/flake.nix" \
    || fail "the installed nixpkgs input is not a relative path"
grep -q 'path:./inputs/firn' "$TMP/root/etc/nixos/flake.nix" \
    || fail "the installed Firn input is not a relative path"
[[ -f "$TMP/root/etc/nixos/flake.lock" ]] \
    || fail "the installed flake lock is missing"
grep -q '"path": "./inputs/nixpkgs"' "$TMP/root/etc/nixos/flake.lock" \
    || fail "the installed lock does not pin the nixpkgs path"
grep -q '"path": "./inputs/firn"' "$TMP/root/etc/nixos/flake.lock" \
    || fail "the installed lock does not pin the Firn path"
[[ -f "$TMP/root/etc/nixos/inputs/nixpkgs/nixos/lib/eval-config.nix" ]] \
    || fail "the installed nixpkgs input tree is missing"
[[ -d "$TMP/root/etc/nixos/inputs/firn/pkgs/mesa" ]] \
    || fail "the installed Firn input tree is missing"
grep -q './installer-configuration.nix' "$TMP/root/etc/nixos/flake.nix" \
    || fail "the flake does not build the image default config"
grep -q './default.nix' "$TMP/root/etc/nixos/flake.nix" \
    || fail "the flake does not import the platform module"
[[ -f "$TMP/root/etc/nixos/default.nix" ]] || fail "default.nix missing"
[[ -f "$TMP/root/etc/nixos/installer-configuration.nix" ]] || fail "installer-configuration.nix missing"
[[ -f "$TMP/root/etc/nixos/gnome-initial-setup.nix" ]] \
    || fail "the GNOME Initial Setup compatibility module is missing"
[[ -f "$TMP/root/etc/nixos/gdm-initial-setup-session-path.patch" ]] \
    || fail "the GDM session-path patch is missing"
grep -q './gnome-initial-setup.nix' "$TMP/root/etc/nixos/installer-configuration.nix" \
    || fail "the default config does not import GNOME Initial Setup"
grep -q 'users.mutableUsers = true;' "$TMP/root/etc/nixos/installer-configuration.nix" \
    || fail "AccountsService cannot create the first user"
grep -q 'export PATH=' "$TMP/root/etc/nixos/installer-configuration.nix" \
    || fail "the boot install hook does not provide coreutils"
# Check the AccountsService overlay here; module-eval.nix checks the rendered
# package flags as well. The initial account is an administrator, so wheel is
# added by AccountsService and the other groups come from extra_admin_groups.
# Check the group list as data rather than depending on nixfmt's line layout.
python3 - "$TMP/root/etc/nixos/gnome-initial-setup.nix" <<'PYEOF'
import re, sys
text = open(sys.argv[1]).read()
match = re.search(r'defaultUserGroups\s*=\s*\[(.*?)\]\s*;', text, re.S)
if match is None:
    raise SystemExit('the initial user would miss their desktop groups')
groups = re.findall(r'"([^"]+)"', match.group(1))
expected = ['wheel', 'networkmanager', 'video', 'audio', 'input']
if groups != expected:
    raise SystemExit(f'the initial user would miss their desktop groups: {groups}')
PYEOF
grep -q -- '-Dextra_admin_groups=${lib.concatStringsSep "," extraAdminGroups}' \
    "$TMP/root/etc/nixos/gnome-initial-setup.nix" \
    || fail "AccountsService does not receive the desktop groups"
grep -q 'users.gnome-initial-setup' "$TMP/root/etc/nixos/gnome-initial-setup.nix" \
    || fail "the dedicated initial-setup user is missing"
grep -q 'gdm:gnome-initial-setup' "$TMP/root/etc/nixos/gnome-initial-setup.nix" \
    || fail "the initial-setup PAM group is missing"
grep -q 'gnome-initial-setup-first-login.service' "$TMP/root/etc/nixos/gnome-initial-setup.nix" \
    || fail "the first-login unit is missing"
grep -q 'gnome-initial-setup-copy-worker.service' "$TMP/root/etc/nixos/gnome-initial-setup.nix" \
    || fail "the copy-worker unit is missing"
if grep -q 'gnome-session@gnome-initial-setup' "$TMP/root/etc/nixos/gnome-initial-setup.nix"; then
    fail "the invalid non-template initial-setup target returned"
fi

# PAM and vendor.conf are generated by NixOS activation, so they are not
# files in the raw root image. test/module-eval.nix checks their rendered
# text; the first-boot test must check them on the running system.

if grep -q 'initialHashedPassword = "";' "$TMP/root/etc/nixos/installer-configuration.nix"; then
    fail "the fixed passwordless user returned"
fi
if grep -q 'gravity-first-boot' "$TMP/root/etc/nixos/installer-configuration.nix"; then
    fail "the fixed-account password expiry returned"
fi
for asset in vmlinuz kernel.config modules; do
    [[ -e "$TMP/root/etc/nixos/assets/$asset" ]] \
        || fail "the kernel asset $asset is missing for in-place rebuilds"
done
[[ ! -e "$TMP/root/etc/nixos/assets/firmware" ]] \
    || fail "vendor firmware assets were staged into the installed configuration"
[[ -f "$TMP/root/etc/nixos/modules/firmware/default.nix" ]] \
    || fail "the ESP firmware loader module is missing for in-place rebuilds"
[[ ! -e "$TMP/root/etc/nixos/fetch" ]] \
    || fail "the removed fetch directory was staged into the installed configuration"
grep -q 'loadFromEsp = true;' "$TMP/root/etc/nixos/default.nix" \
    || fail "the installed configuration does not enable the ESP firmware loader"
grep -q 'update.enable = false;' "$TMP/root/etc/nixos/default.nix" \
    || fail "the installed configuration does not disable firmware updates"

# Restore the complete installed configuration, including its relative input
# trees, and evaluate it rather than trusting the generated source text. This
# catches missing inputs, a stale lock, and the old nixosConfigurations.nixos
# attribute name without requiring a network fetch.
log "Installed flake evaluation"
if ! nix --extra-experimental-features 'nix-command flakes' eval --offline --raw \
    "$TMP/root/etc/nixos#nixosConfigurations.nixos-m4.config.system.build.toplevel.drvPath" \
    > "$TMP/installed-flake.drv"; then
    fail "the installed nixos-m4 flake does not evaluate"
fi
grep -q 'nixos-system-' "$TMP/installed-flake.drv" \
    || fail "the installed flake did not produce a system derivation"

echo "all artifact checks passed"
