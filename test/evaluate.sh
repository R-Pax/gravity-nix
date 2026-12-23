#!/usr/bin/env bash
# Evaluate the exact flake configuration used by the image builder.
set -Eeuo pipefail

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
require_tools() {
    local tool
    for tool in "$@"; do
        command -v "$tool" >/dev/null 2>&1 || die "required tool '$tool' is not in PATH"
    done
}
require_tools dirname nix

REPO_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)" \
    || die "could not resolve the repository directory"
cd "$REPO_DIR" || die "could not enter $REPO_DIR"
trap 'printf "ERROR: command failed at line %s (exit %s): %s\n" "$LINENO" "$?" "$BASH_COMMAND" >&2' ERR

NIX=(nix --extra-experimental-features 'nix-command flakes')

"${NIX[@]}" eval --no-update-lock-file --raw .#nixosConfigurations.nixos-m4.config.system.build.toplevel.drvPath \
    || die "could not evaluate the image toplevel derivation"
printf '\n'
"${NIX[@]}" eval --no-update-lock-file --raw .#packages.aarch64-linux.image-install-bootloader.drvPath \
    || die "could not evaluate the bootloader derivation"
printf '\n'
"${NIX[@]}" eval --no-update-lock-file --raw .#packages.aarch64-linux.image-m1n1.drvPath \
    || die "could not evaluate the m1n1 derivation"
printf '\n'

check_json() {
    local attr="$1" expected="$2" actual
    if ! actual="$("${NIX[@]}" eval --no-update-lock-file --json ".#nixosConfigurations.nixos-m4.config.$attr")"; then
        die "could not evaluate $attr"
    fi
    [[ "$actual" == "$expected" ]] || {
        printf 'FAIL: %s: expected %s, got %s\n' "$attr" "$expected" "$actual" >&2
        exit 1
    }
}
check_json hardware.gravity.audio.enable false
check_json hardware.gravity.platform.enable false
check_json hardware.gravity.video.enable false
check_json hardware.gravity.firmware.loadFromEsp true
check_json hardware.gravity.firmware.update.enable false
check_json boot.loader.grub.enable true
check_json boot.loader.grub.copyKernels true
check_json boot.loader.grub.configurationLimit 5
check_json boot.loader.grub.efiInstallAsRemovable true
check_json boot.loader.efi.canTouchEfiVariables false

if ! kernel="$("${NIX[@]}" eval --no-update-lock-file --raw .#nixosConfigurations.nixos-m4.config.boot.kernelPackages.kernel.pname)"; then
    die "could not evaluate the kernel package name"
fi
[[ "$kernel" == linux-gravity ]] || { echo "FAIL: kernel is $kernel" >&2; exit 1; }
echo 'evaluate.sh: all checks passed'
