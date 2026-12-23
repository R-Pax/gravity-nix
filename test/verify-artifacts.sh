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

require_tools btrfs basename cmp debugfs dirname mkdir mktemp nix nix-instantiate python3 rm sha256sum

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)" \
    || fail "could not resolve the script directory"
REPO_DIR="$(dirname -- "$SCRIPT_DIR")"
BUILD="${1:-$REPO_DIR/build}"
DEEP="${DEEP:-0}"
ZIP="${ZIP:-}"
CATALOG="${CATALOG:-}"
PYTHON_CHECK="$SCRIPT_DIR/verify_artifacts.py"
[[ "$DEEP" == 0 || "$DEEP" == 1 ]] || fail "DEEP must be 0 or 1 (got $DEEP)"
[[ -d "$BUILD" ]] || fail "build directory does not exist: $BUILD"
BUILD="$(cd -- "$BUILD" && pwd -P)" || fail "could not resolve build directory: $BUILD"
CATALOG="${CATALOG:-$BUILD/os_list-nixos.json}"
[[ -f "$CATALOG" ]] || fail "catalog does not exist: $CATALOG"
[[ -f "$PYTHON_CHECK" ]] || fail "artifact checker is missing: $PYTHON_CHECK"
trap 'printf "ERROR: command failed at line %s (exit %s): %s\n" "$LINENO" "$?" "$BASH_COMMAND" >&2' ERR

if [[ -z "$ZIP" ]]; then
    ZIP="$(python3 - "$CATALOG" "$BUILD" <<'PY'
import json, os, sys
with open(sys.argv[1], encoding="utf-8") as handle:
    catalog = json.load(handle)
package = catalog["os_list"][0]["package"]
if not package or os.path.basename(package) != package or package in (".", ".."):
    raise SystemExit(f"invalid package path in catalog: {package!r}")
print(os.path.join(sys.argv[2], package))
PY
)" || fail "could not select the ZIP named by $CATALOG"
fi
[[ -n "$ZIP" && -f "$ZIP" ]] || fail "installer ZIP does not exist: $ZIP"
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
ESP_VOLUME_ID="$(python3 -c 'import json,sys; print(json.load(sys.stdin)["espVolumeId"])' <<<"$UUIDS_JSON")" \
    || fail "could not read espVolumeId"

python3 "$PYTHON_CHECK" archive --zip "$ZIP" --catalog "$CATALOG" --build "$BUILD" --repo "$REPO_DIR" \
    --esp-volume-id "$ESP_VOLUME_ID" \
    || fail "archive/catalog verification failed"
ZIP_DIR="$(dirname -- "$ZIP")"
ZIP_BASE="$(basename -- "$ZIP")"
[[ -f "$ZIP_DIR/$ZIP_BASE.sha256" ]] || fail "ZIP checksum sidecar is missing: $ZIP_DIR/$ZIP_BASE.sha256"
(cd "$ZIP_DIR" && sha256sum -c "$ZIP_BASE.sha256") || fail "ZIP SHA-256 verification failed"

debugfs -R 'cat /grub/grub.cfg' "$BUILD/boot.img" > "$TMP/grub.cfg" 2>/dev/null \
    || fail "could not read GRUB config from boot.img"
btrfs inspect-internal dump-tree -t 256 "$BUILD/root.img" > "$TMP/root-tree.txt" 2>/dev/null \
    || fail "could not inspect root.img"
python3 "$PYTHON_CHECK" root-tree --dump "$TMP/root-tree.txt" || fail "root image verification failed"

# Restore /etc broadly. Filtered restores of individual absolute symlinks are
# unreliable, and reading those links on the host would read host files.
btrfs restore -i -S -r 256 "$BUILD/root.img" "$TMP/root" \
    --path-regex '^/etc(/.*)?$' >/dev/null 2>&1 \
    || fail "could not restore /etc from root.img"
INSTALLED="$(python3 "$PYTHON_CHECK" source-tree --root "$TMP/root" \
    --path "$TMP/root/etc/nixos")" \
    || fail "installed /etc/nixos is missing, symlinked, or has unsafe contents"
[[ -d "$INSTALLED" && ! -L "$INSTALLED" ]] || fail "installed /etc/nixos is missing or is a symlink"

if [[ "$DEEP" == 0 ]]; then
    # GRUB uses root=fstab. Resolve its absolute symlink chain without ever
    # following a link into the host root. If it enters /nix/store, restore
    # only the missing store objects needed by that chain; DEEP=1 restores all
    # of /nix later and performs the same fstab check there.
    resolved_fstab=""
    for attempt in 1 2 3 4 5 6 7 8; do
        resolved_fstab="$(python3 "$PYTHON_CHECK" resolve --root "$TMP/root" \
            --path "$TMP/root/etc/fstab")" || fail "could not resolve restored /etc/fstab"
        if [[ -e "$resolved_fstab" ]]; then
            break
        fi
        relative_fstab="${resolved_fstab#"$TMP/root/"}"
        [[ "$relative_fstab" != "$resolved_fstab" ]] \
            || fail "resolved fstab is outside the restored root: $resolved_fstab"
        if [[ "$relative_fstab" =~ ^nix/store/([^/]+)(/.*)?$ ]]; then
            store_package="${BASH_REMATCH[1]}"
        else
            fail "restored fstab target is missing outside /nix/store: $resolved_fstab"
        fi
        escaped_package="$(python3 -c 'import re,sys; print(re.escape(sys.argv[1]))' "$store_package")" \
            || fail "could not escape the fstab store dependency"
        # Include ancestors so btrfs restore does not prune the traversal.
        btrfs restore -i -S -r 256 "$BUILD/root.img" "$TMP/root" \
            --path-regex "^/nix(/store(/$escaped_package(/.*)?)?)?\$" >/dev/null 2>&1 \
            || fail "could not restore fstab dependency $store_package"
    done
    [[ -n "$resolved_fstab" && -e "$resolved_fstab" ]] \
        || fail "could not resolve restored /etc/fstab after $attempt dependency attempts"
    python3 "$PYTHON_CHECK" fstab --root "$TMP/root" --fstab "$TMP/root/etc/fstab" \
        --root-uuid "$ROOT_UUID" --boot-uuid "$BOOT_UUID" --esp-uuid "$ESP_UUID" \
        || fail "actual restored fstab verification failed"
    echo "Actual restored /etc/fstab checks: OK"
fi

# Compare the installed source bytes, then evaluate the restored flake. This
# checks behavior and freshness without grepping source text for settings.
for relative in flake.nix flake.lock README.md LICENSE; do
    [[ -f "$INSTALLED/$relative" && ! -L "$INSTALLED/$relative" ]] \
        || fail "installed $relative is missing or is a symlink"
    cmp -s "$REPO_DIR/$relative" "$INSTALLED/$relative" \
        || fail "installed $relative differs from the repository source"
done
for source in "$REPO_DIR"/image/*.nix; do
    relative="image/${source##*/}"
    [[ -f "$INSTALLED/$relative" && ! -L "$INSTALLED/$relative" ]] \
        || fail "installed $relative is missing or is a symlink"
    cmp -s "$source" "$INSTALLED/$relative" \
        || fail "installed $relative differs from the repository source"
done
[[ ! -e "$INSTALLED/image/gdm-initial-setup-session-path.patch" \
    && ! -L "$INSTALLED/image/gdm-initial-setup-session-path.patch" ]] \
    || fail "obsolete GDM patch remains"

"${NIX[@]}" eval --no-update-lock-file --raw \
    "$INSTALLED#nixosConfigurations.nixos-m4.config.system.build.toplevel.drvPath" \
    > "$TMP/installed.drv" || fail "installed flake does not evaluate"
python3 - "$TMP/installed.drv" <<'PY' || fail "installed flake did not produce a NixOS system"
import sys
text = open(sys.argv[1], encoding="utf-8").read().strip()
if "nixos-system-" not in text:
    raise SystemExit(f"unexpected derivation: {text!r}")
PY

"${NIX[@]}" eval --no-update-lock-file --json \
    "$INSTALLED#nixosConfigurations.nixos-m4.config" \
    --apply 'cfg: {
      audio = cfg.hardware.gravity.audio.enable;
      platform = cfg.hardware.gravity.platform.enable;
      video = cfg.hardware.gravity.video.enable;
      graphics = cfg.hardware.gravity.graphics.enable;
      firmwareLoad = cfg.hardware.gravity.firmware.loadFromEsp;
      firmwareUpdate = cfg.hardware.gravity.firmware.update.enable;
      grub = {
        enable = cfg.boot.loader.grub.enable;
        copyKernels = cfg.boot.loader.grub.copyKernels;
        configurationLimit = cfg.boot.loader.grub.configurationLimit;
        efiInstallAsRemovable = cfg.boot.loader.grub.efiInstallAsRemovable;
      };
      kernel = cfg.boot.kernelPackages.kernel.pname;
      beatdropdPackage = builtins.any (p: (p.pname or "") == "beatdropd") cfg.environment.systemPackages;
      beatdropdService = cfg.systemd.services.beatdropd.enable or false;
      beatdropdUdev = builtins.any (p: (p.pname or "") == "beatdropd") cfg.services.udev.packages;
      beatdropdWireplumber = builtins.any (p: (p.pname or "") == "beatdropd") cfg.services.pipewire.wireplumber.configPackages;
    }' > "$TMP/installed-config.json" || fail "could not evaluate restored image settings"
python3 - "$TMP/installed-config.json" <<'PY' || fail "restored image settings differ from the requested configuration"
import json, sys
actual = json.load(open(sys.argv[1], encoding="utf-8"))
expected = {
    "audio": False,
    "platform": False,
    "video": False,
    "graphics": True,
    "firmwareLoad": True,
    "firmwareUpdate": False,
    "grub": {
        "enable": True,
        "copyKernels": True,
        "configurationLimit": 5,
        "efiInstallAsRemovable": True,
    },
    "kernel": "linux-gravity",
    "beatdropdPackage": True,
    "beatdropdService": False,
    "beatdropdUdev": False,
    "beatdropdWireplumber": False,
}
if actual != expected:
    raise SystemExit(f"expected {expected!r}, got {actual!r}")
print("Restored flake evaluation and package/service behavior: OK")
PY

"${NIX[@]}" eval --no-update-lock-file --json \
    "$INSTALLED#nixosConfigurations.nixos-m4.config" \
    --apply 'cfg: {
      toplevel = cfg.system.build.toplevel.outPath;
      kernel = cfg.boot.kernelPackages.kernel.outPath;
      initrd = cfg.system.build.initialRamdisk.outPath;
    }' > "$TMP/boot-paths.json" || fail "could not evaluate GRUB payload paths"
python3 "$PYTHON_CHECK" grub --config "$TMP/grub.cfg" --boot-image "$BUILD/boot.img" \
    --paths "$TMP/boot-paths.json" --root-uuid "$ROOT_UUID" --boot-uuid "$BOOT_UUID" \
    || fail "GRUB verification failed"

if [[ "$DEEP" == 1 ]]; then
    echo "DEEP=1: restoring /nix for final file checks (about 7 GiB)"
    btrfs restore -i -S -r 256 "$BUILD/root.img" "$TMP/root" \
        --path-regex '^/nix(/.*)?$' >/dev/null 2>&1 \
        || fail "could not restore /nix"
    python3 "$PYTHON_CHECK" deep --store "$TMP/root/nix/store" \
        --root "$TMP/root" --fstab "$TMP/root/etc/fstab" \
        --root-uuid "$ROOT_UUID" --boot-uuid "$BOOT_UUID" --esp-uuid "$ESP_UUID" \
        || fail "deep root filesystem verification failed"
fi

echo "verify-artifacts.sh: all requested checks passed (DEEP=$DEEP)"
