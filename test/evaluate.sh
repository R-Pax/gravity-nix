#!/usr/bin/env bash
# Evaluate the exact flake configuration used by the image builder.
set -Eeuo pipefail
REPO_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
cd "$REPO_DIR"
NIX=(nix --extra-experimental-features 'nix-command flakes')

"${NIX[@]}" eval --raw .#nixosConfigurations.nixos-m4.config.system.build.toplevel.drvPath
printf '\n'
"${NIX[@]}" eval --raw .#packages.aarch64-linux.image-install-bootloader.drvPath
printf '\n'
"${NIX[@]}" eval --raw .#packages.aarch64-linux.image-m1n1.drvPath
printf '\n'

check_json() {
    local attr="$1" expected="$2" actual
    actual="$("${NIX[@]}" eval --json ".#nixosConfigurations.nixos-m4.config.$attr")"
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

kernel="$("${NIX[@]}" eval --raw .#nixosConfigurations.nixos-m4.config.boot.kernelPackages.kernel.pname)"
[[ "$kernel" == linux-gravity ]] || { echo "FAIL: kernel is $kernel" >&2; exit 1; }
echo 'evaluate.sh: all checks passed'
