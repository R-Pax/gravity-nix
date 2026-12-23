#!/usr/bin/env bash
# Optional EDK2 -> GRUB -> Gravity kernel/initrd smoke test on scratch copies.
# It cannot run iBoot, m1n1 stage1/stage2, or U-Boot and is not a j773g
# hardware boot test. The build artifacts and the Mac's disks stay untouched.
#
# Usage: bash test/boot-test.sh
set -Eeuo pipefail

log() { printf '\033[1;36m==> %s\033[0m\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
require_tools() {
    local tool
    for tool in "$@"; do
        command -v "$tool" >/dev/null 2>&1 || die "required tool '$tool' is not in PATH"
    done
}

TEST=""
QEMU_PID=""
cleanup() {
    local rc=$?
    trap - EXIT
    set +e
    if [[ -n "$QEMU_PID" ]] && kill -0 "$QEMU_PID" 2>/dev/null; then
        kill "$QEMU_PID" 2>/dev/null
        wait "$QEMU_PID" 2>/dev/null
    fi
    if (( rc == 0 )); then
        [[ -z "$TEST" ]] || rm -rf -- "$TEST"
    elif [[ -n "$TEST" ]]; then
        printf 'Scratch files retained at %s for diagnosis\n' "$TEST" >&2
    fi
    exit "$rc"
}
trap cleanup EXIT
trap 'printf "ERROR: command failed at line %s (exit %s): %s\n" "$LINENO" "$?" "$BASH_COMMAND" >&2' ERR

require_tools nix nix-instantiate python3 cp dirname find sort truncate mktemp timeout grep sleep

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)" \
    || die "could not resolve the script directory"
REPO_DIR="$(dirname -- "$SCRIPT_DIR")"
BUILD="$REPO_DIR/build"

[[ -f "$BUILD/root.img" && -f "$BUILD/boot.img" && -d "$BUILD/esp" ]] \
    || die "build/root.img, build/boot.img, and build/esp are required; run ./image/build-image.sh first"

NIX=(nix --extra-experimental-features 'nix-command flakes')
TOOL_OUTPUTS="$("${NIX[@]}" build --no-update-lock-file nixpkgs#qemu nixpkgs#mtools nixpkgs#dosfstools \
    --no-link --print-out-paths)" || die "could not provide QEMU, mtools, and dosfstools from the pinned nixpkgs"
mapfile -t TOOL_OUTPUTS <<<"$TOOL_OUTPUTS"
for out in "${TOOL_OUTPUTS[@]}"; do
    [[ -d "$out" ]] || die "Nix returned an invalid tool output path: $out"
    export PATH="$out/bin:$PATH"
done
require_tools qemu-system-aarch64 mkfs.vfat mmd mcopy

QEMU_BIN="$(command -v qemu-system-aarch64)" || die "qemu-system-aarch64 is unavailable"
QEMU_PREFIX="$(cd -- "$(dirname -- "$QEMU_BIN")/.." && pwd -P)" || die "could not locate the QEMU prefix"
EDK2="$QEMU_PREFIX/share/qemu/edk2-aarch64-code.fd"
[[ -f "$EDK2" ]] || die "EDK2 firmware not found at $EDK2"

ESP_VOL_ID="$(nix-instantiate --eval --json --strict "$REPO_DIR/image/uuids.nix" \
    | python3 -c 'import json,sys; print(json.load(sys.stdin)["espVolumeId"].removeprefix("0x"))')" \
    || die "could not read the ESP volume ID"
[[ "$ESP_VOL_ID" =~ ^[0-9A-Fa-f]{1,8}$ ]] || die "invalid ESP volume ID: $ESP_VOL_ID"

TEST="$(mktemp -d /tmp/gravity-nix-boot-test.XXXXXX)" || die "could not create a scratch directory"

log "Preparing the scratch disks"
cp --sparse=always "$BUILD/root.img" "$TEST/root.img" || die "could not copy root.img"
cp "$BUILD/boot.img" "$TEST/boot.img" || die "could not copy boot.img"

log "Building the scratch ESP"
truncate -s 524288000 "$TEST/esp.vfat" || die "could not allocate the scratch ESP"
mkfs.vfat -F 32 -i "$ESP_VOL_ID" "$TEST/esp.vfat" >/dev/null || die "could not format the scratch ESP"
(
    cd "$BUILD/esp"
    find . -mindepth 1 -type d -print | sort | while IFS= read -r dir; do
        mmd -i "$TEST/esp.vfat" "::${dir#./}" || exit 1
    done
    find . -type f -print | sort | while IFS= read -r file; do
        mcopy -o -i "$TEST/esp.vfat" -- "$file" "::${file#./}" || exit 1
    done
) || die "could not populate the scratch ESP"

log "Booting under EDK2 (TCG; this can take several minutes)"
# QEMU remains at the login prompt after a successful boot. Stop it only after
# the marker appears or the explicit timeout expires; quiet output is not a
# reason to kill it early.
timeout 900 qemu-system-aarch64 \
    -M virt,gic-version=max -accel tcg -cpu max -m 3072 -smp 4 \
    -bios "$EDK2" \
    -drive file="$TEST/esp.vfat",format=raw,if=virtio \
    -drive file="$TEST/boot.img",format=raw,if=virtio \
    -drive file="$TEST/root.img",format=raw,if=virtio \
    -no-reboot -nographic < /dev/null > "$TEST/console.log" 2>&1 &
QEMU_PID=$!
for ((attempt = 0; attempt < 180; attempt++)); do
    grep -aq 'nixos login:' "$TEST/console.log" 2>/dev/null && break
    kill -0 "$QEMU_PID" 2>/dev/null || break
    sleep 5
done
if ! grep -aq 'nixos login:' "$TEST/console.log" 2>/dev/null; then
    die "the scratch boot did not reach 'nixos login:' within 900 seconds; see $TEST/console.log"
fi
if kill -0 "$QEMU_PID" 2>/dev/null; then
    kill "$QEMU_PID" 2>/dev/null || true
fi
wait "$QEMU_PID" 2>/dev/null || true
QEMU_PID=""

echo "EDK2/GRUB/kernel smoke test passed; the Apple m1n1/U-Boot chain was not tested"
