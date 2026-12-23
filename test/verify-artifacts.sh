#!/usr/bin/env bash
# Independent checks for the generated installer artifacts.
# Set DEEP=1 to also restore /nix (about 7 GiB) and inspect the real fstab and
# package binaries without following host absolute symlinks.
set -Eeuo pipefail

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
require_tools() {
    local tool
    for tool in "$@"; do
        command -v "$tool" >/dev/null 2>&1 || fail "required tool '$tool' is not in PATH"
    done
}

REPO_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
BUILD="${1:-$REPO_DIR/build}"
DEEP="${DEEP:-0}"
ZIP="${ZIP:-}"
[[ "$DEEP" == 0 || "$DEEP" == 1 ]] || fail "DEEP must be 0 or 1 (got $DEEP)"
require_tools btrfs basename debugfs find grep head nix nix-instantiate python3 sort sha256sum cut mktemp rm
trap 'printf "ERROR: command failed at line %s (exit %s): %s\n" "$LINENO" "$?" "$BASH_COMMAND" >&2' ERR

if [[ -z "$ZIP" ]]; then
    ZIP="$(find "$BUILD" -maxdepth 1 -type f -name 'nixos-gravity-j773g-*.zip' -printf '%T@ %p\n' \
        | sort -nr | head -n1 | cut -d' ' -f2-)" || fail "could not select an installer ZIP in $BUILD"
fi
[[ -n "$ZIP" && -f "$ZIP" ]] || fail "no installer ZIP found in $BUILD"
TMP="$(mktemp -d)" || fail "could not create a temporary directory"
trap 'rm -rf -- "$TMP"' EXIT
mkdir -p "$TMP/root" || fail "could not create the temporary restore directory"

NIX=(nix --extra-experimental-features 'nix-command flakes')
UUIDS_JSON="$(nix-instantiate --eval --json --strict "$REPO_DIR/image/uuids.nix")" \
    || fail "could not evaluate image/uuids.nix"
ROOT_UUID="$(python3 -c 'import json,sys; print(json.load(sys.stdin)["rootUuid"])' <<<"$UUIDS_JSON")" \
    || fail "could not read rootUuid"
BOOT_UUID="$(python3 -c 'import json,sys; print(json.load(sys.stdin)["bootUuid"])' <<<"$UUIDS_JSON")" \
    || fail "could not read bootUuid"
ESP_UUID="$(python3 -c 'import json,sys; print(json.load(sys.stdin)["espUuid"])' <<<"$UUIDS_JSON")" \
    || fail "could not read espUuid"

python3 - "$ZIP" "$BUILD/os_list-nixos.json" "$ROOT_UUID" "$BOOT_UUID" <<'PYEOF'
import json, os, sys, zipfile
zip_path, catalog_path, root_uuid, boot_uuid = sys.argv[1:]
with open(catalog_path) as f:
    catalog = json.load(f)
assert len(catalog["os_list"]) == 1
entry = catalog["os_list"][0]
assert entry["package"] == os.path.basename(zip_path)
assert entry["supported_boards"] == ["j773g"]
assert entry["boot_object"] == "m1n1.bin"
assert entry["next_object"] == "m1n1/boot.bin"
parts = {p["name"]: p for p in entry["partitions"]}
assert list(parts) == ["EFI", "Boot", "Root"]
assert parts["EFI"]["source"] == "esp"
assert parts["EFI"]["copy_firmware"] is True
assert parts["EFI"]["copy_installer_data"] is True
assert parts["EFI"]["volume_id"] == "0x1f5c5309"
assert parts["Boot"]["image"] == "boot.img"
assert parts["Root"]["image"] == "root.img"
assert parts["Root"]["expand"] is True
with zipfile.ZipFile(zip_path) as z:
    assert z.testzip() is None, "ZIP CRC failure"
    names = set(z.namelist())
    required = {"boot.img", "root.img", "esp/m1n1/boot.bin", "esp/EFI/BOOT/BOOTAA64.EFI"}
    assert required <= names, required - names
    assert "esp.img" not in names
    assert "gravity.icns" not in names
    assert not any(n.startswith("esp/EFI/fedora/") for n in names)
    assert not any(n.startswith("assets/") for n in names)
    sizes = {i.filename: i.file_size for i in z.infolist()}
    assert sizes["boot.img"] == int(parts["Boot"]["size"][:-1])
    assert sizes["root.img"] == int(parts["Root"]["size"][:-1])
    assert "esp/" + entry["next_object"] in names
print("ZIP, catalog, member sizes, and required members: OK")
PYEOF

(cd "$(dirname "$ZIP")" && sha256sum -c "$(basename "$ZIP").sha256")

debugfs -R 'cat /grub/grub.cfg' "$BUILD/boot.img" > "$TMP/grub.cfg" 2>/dev/null \
    || fail "could not read GRUB config from boot.img"
grep -q 'menuentry ' "$TMP/grub.cfg" || fail "no GRUB menu entry"
grep -q 'Configuration 1' "$TMP/grub.cfg" || fail "no initial generation entry"
grep -Eq 'linux .*/kernels/' "$TMP/grub.cfg" || fail "no copied kernel"
grep -Eq 'initrd .*/kernels/' "$TMP/grub.cfg" || fail "no copied initrd"
grep -Eq 'root=(UUID=[^ ]+|fstab)' "$TMP/grub.cfg" || fail "no root selector"
grep -q 'rootwait' "$TMP/grub.cfg" || fail "rootwait missing"
grep -q 'idle=nop' "$TMP/grub.cfg" || fail "Gravity kernel parameters missing"
! grep -q '/gravity/Image\|/gravity/initrd' "$TMP/grub.cfg" \
    || fail "old custom boot paths remain"

python3 - "$BUILD/esp" <<'PYEOF'
import os, sys
root = sys.argv[1]
files = [os.path.relpath(os.path.join(base, name), root)
         for base, dirs, names in os.walk(root) for name in names]
lower = {name.lower() for name in files}
assert "m1n1/boot.bin" in lower
assert any(name.endswith('.efi') and 'boot' in name for name in lower), files
print("ESP stage2 and removable GRUB EFI binary: OK")
PYEOF

# Restore /etc broadly: filtered restores of individual absolute symlinks are
# unreliable, and reading those links on the host would read host files.
btrfs restore -i -S -r 256 "$BUILD/root.img" "$TMP/root" \
    --path-regex '^/etc(/.*)?$' >/dev/null 2>&1 \
    || fail "could not restore /etc from root.img"
[[ -f "$TMP/root/etc/nixos/flake.nix" ]] || fail "installed flake.nix missing"
[[ -f "$TMP/root/etc/nixos/flake.lock" ]] || fail "installed flake.lock missing"
grep -q 'gravity-nix/fe26880e3e3e4d69740cb8f2093fa5b45ba62a40' \
    "$TMP/root/etc/nixos/flake.nix" || fail "gravity-nix input is not pinned"
grep -q 'audio.enable = false' "$TMP/root/etc/nixos/flake.nix" \
    || fail "audio is not disabled in the installed flake"
! grep -q 'firn\|gravity\.nix\|assets/' "$TMP/root/etc/nixos/flake.nix" \
    || fail "obsolete input or asset reference remains"
[[ -f "$TMP/root/etc/nixos/image/gnome-initial-setup.nix" ]] \
    || fail "GNOME first-boot module missing"
[[ ! -e "$TMP/root/etc/nixos/image/gdm-initial-setup-session-path.patch" ]] \
    || fail "obsolete GDM patch remains"
"${NIX[@]}" eval --no-update-lock-file --raw \
    "$TMP/root/etc/nixos#nixosConfigurations.nixos-m4.config.system.build.toplevel.drvPath" \
    > "$TMP/installed.drv" || fail "installed flake does not evaluate"
grep -q 'nixos-system-' "$TMP/installed.drv" || fail "installed flake did not produce a system"

# Check package identities in the Btrfs root tree without restoring gigabytes.
btrfs inspect-internal dump-tree -t 256 "$BUILD/root.img" > "$TMP/root-tree.txt" 2>/dev/null \
    || fail "could not inspect root.img"
for name in linux-gravity mesa-gravity beatdropd m1n1 gravity-firmware; do
    grep -q "$name" "$TMP/root-tree.txt" || fail "root image lacks $name"
done

if [[ "$DEEP" == 1 ]]; then
    echo "DEEP=1: restoring /nix for final file checks (about 7 GiB)"
    btrfs restore -i -S -r 256 "$BUILD/root.img" "$TMP/root" \
        --path-regex '^/nix(/.*)?$' >/dev/null 2>&1 \
        || fail "could not restore /nix"
    fstab=""
    while IFS= read -r -d '' candidate; do
        if grep -q "$ROOT_UUID" "$candidate" 2>/dev/null; then
            fstab="$candidate"
            break
        fi
    done < <(find "$TMP/root/nix/store" -type f -name '*-etc-fstab' -print0)
    [[ -n "$fstab" ]] || fail "could not find the real generated fstab"
    grep -q '/boot/efi' "$fstab" || fail "EFI mount missing from target fstab"
    grep -q "$BOOT_UUID" "$fstab" || fail "Boot UUID missing from target fstab"
    grep -q "$ESP_UUID" "$fstab" || fail "ESP UUID missing from target fstab"
    ! grep -q '/run/media' "$fstab" || fail "host-specific mount in target fstab"
    find "$TMP/root/nix/store" -type f -path '*beatdropd*/bin/beatdropd' -print -quit \
        | grep -q . || fail "beatdropd binary missing"
    find "$TMP/root/nix/store" -type f -path '*mesa-gravity*/lib/libGLX_mesa.so*' -print -quit \
        | grep -q . || fail "Mesa library missing"
    echo "DEEP root fstab and package binary checks: OK"
fi

echo "verify-artifacts.sh: all requested checks passed (DEEP=$DEEP)"
