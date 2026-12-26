#!/usr/bin/env bash
# Builds the Gravity installer package zip for nixOS: an esp/ directory with
# the m1n1/u-boot/GRUB chain taken from the reference Gravity zip, a Boot
# partition image with the native GRUB menuentry, and a Root partition image
# with the NixOS closure on btrfs subvolumes. The Root image is populated
# inside a throwaway QEMU VM, so the whole build runs as an unprivileged
# user, and the zip layout matches what the installer's os_list entries
# consume.
#
# Usage: GRAVITY_IMAGE_INPUTS=/path/to/inputs bash gravity-image/build-image.sh
set -Eeuo pipefail

PORT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
BUILD_DIR="$PORT_DIR/build"
# The formatter sees a temporary direct-layout view of PORT_DIR. Assets are
# copied into that ignored view; the canonical worktree stays free of binaries.
REPO_DIR="$BUILD_DIR/source"
SCRIPT_DIR="$REPO_DIR"

log() { printf '\033[1;36m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33mWARNING: %s\033[0m\n' "$*"; }
die() { printf '\033[1;31mERROR: %s\033[0m\n' "$*" >&2; exit 1; }

INPUT_DIR="${GRAVITY_IMAGE_INPUTS:-}"
[[ -n "$INPUT_DIR" ]] || die "set GRAVITY_IMAGE_INPUTS to the external reference-input directory"
INPUT_DIR="$(cd -- "$INPUT_DIR" && pwd -P)" || die "could not resolve GRAVITY_IMAGE_INPUTS"
WORKTREE_DIR="$(dirname -- "$PORT_DIR")"
case "$INPUT_DIR" in
    "$WORKTREE_DIR"|"$WORKTREE_DIR"/*) die "GRAVITY_IMAGE_INPUTS must resolve outside the Git worktree" ;;
esac

# -------------- constants --------------

# The known-good reference ZIP supplies the esp/ tree and icon. They are
# read from GRAVITY_IMAGE_INPUTS and checked against reference-inputs.sha256;
# no binary is fetched or committed by this builder.
ESP_PART_BYTES=524288000
BOOT_PART_BYTES=1073741824
ROOT_PART_BYTES=13515096064
BOOT_LABEL="BOOT"
ROOT_LABEL="nixos"
ZIP_STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
ZIP_NAME="nixos-26.05-gnome-${ZIP_STAMP}.zip"
[[ ! -e "$PORT_DIR/os/$ZIP_NAME" ]] || die "refusing to overwrite $PORT_DIR/os/$ZIP_NAME"

# -------------- preflight --------------

for tool in nix python3 curl mkfs.ext4 mkfs.btrfs cpio gzip truncate; do
    command -v "$tool" >/dev/null 2>&1 || die "$tool is required but not in PATH"
done

for asset in assets/vmlinuz assets/kernel.config assets/modules; do
    [[ -e "$INPUT_DIR/$asset" ]] || die "missing $INPUT_DIR/$asset; see gravity-image/README.md"
done

# Verify every supplied reference file before using it. The manifest is text;
# the assets themselves remain outside Git.
python3 - "$PORT_DIR/reference-inputs.sha256" "$INPUT_DIR" <<'PYEOF'
import hashlib, os, stat, sys
manifest, input_dir = sys.argv[1:]
expected_files = set()
count = 0
with open(manifest) as entries:
    for line in entries:
        expected, relative = line.rstrip('\n').split(None, 1)
        if os.path.isabs(relative) or '..' in relative.split('/'):
            raise SystemExit(f"unsafe path in input manifest: {relative}")
        expected_files.add(relative)
        path = os.path.join(input_dir, relative)
        if os.path.islink(path) or not os.path.isfile(path):
            raise SystemExit(f"missing or non-regular reference input: {relative}")
        digest = hashlib.sha256()
        with open(path, 'rb') as handle:
            for chunk in iter(lambda: handle.read(1024 * 1024), b''):
                digest.update(chunk)
        if digest.hexdigest() != expected:
            raise SystemExit(f"sha256 mismatch: {relative}")
        count += 1
for tree in ('assets', 'esp'):
    root = os.path.join(input_dir, tree)
    if os.path.islink(root) or not os.path.isdir(root):
        raise SystemExit(f"missing or symlinked input tree: {tree}")
    actual_files = set()
    for current, dirs, files in os.walk(root, followlinks=False):
        for name in dirs:
            if os.path.islink(os.path.join(current, name)):
                raise SystemExit(f"symlinked directory in {tree}: {os.path.join(current, name)}")
        for name in files:
            path = os.path.join(current, name)
            if os.path.islink(path) or not stat.S_ISREG(os.lstat(path).st_mode):
                raise SystemExit(f"non-regular file in {tree}: {path}")
            actual_files.add(os.path.relpath(path, input_dir).replace(os.sep, '/'))
    expected_tree = {name for name in expected_files if name.startswith(tree + '/')}
    if actual_files != expected_tree:
        missing = sorted(expected_tree - actual_files)
        extra = sorted(actual_files - expected_tree)
        raise SystemExit(f"{tree} file set mismatch; missing={missing}, extra={extra}")
sidecar = os.path.join(input_dir, 'm1n1.bin.sha256')
with open(sidecar) as handle:
    fields = handle.read().split()
if not fields or fields[0] != '2d365ba416a76aa4ffbc78d27a5833c0a169c3ecab7ae8c37d835052ce073827':
    raise SystemExit('the stage1 sidecar does not match the reference m1n1.bin')
print(f'verified {count} reference input files and exact assets/esp file sets')
PYEOF

# Clear a previous build before measuring free space, so stale artifacts
# from an interrupted run do not trip the gate. Staged Nix inputs are
# read-only, so make an older build directory writable before removing it.
if [[ -d "$BUILD_DIR" ]]; then
    chmod -R u+w "$BUILD_DIR" 2>/dev/null || true
fi
rm -rf "$BUILD_DIR"

SPACE_PATH="${GRAVITY_IMAGE_SPACE_PATH:-$PORT_DIR}"
AVAILABLE_KIB="$(df -Pk "$SPACE_PATH" | awk 'NR == 2 { print $4 }')"
[[ "$AVAILABLE_KIB" =~ ^[0-9]+$ ]] || die "could not determine free space"
# The measured peak is around 15 GiB (the populated root image, the boot
# image, and the finished zip); 25 GiB keeps a safety margin on top.
if (( AVAILABLE_KIB / 1024 / 1024 < 25 )); then
    die "the build needs around 25 GiB of free space (found $(( AVAILABLE_KIB / 1024 / 1024 )) GiB)"
fi

mkdir -p "$BUILD_DIR/gcroots" "$BUILD_DIR/vm"

# Stage the direct layout used by both the checkout and the installed tree.
# No old-path rewrites are needed, so an installed builder can rebuild itself.
mkdir -p "$REPO_DIR"
for item in default.nix installer-configuration.nix build-toplevel.nix \
    build-image.sh installed-flake.nix installed-flake.lock gnome-initial-setup.nix \
    gdm-initial-setup-session-path.patch uuids.nix reference-inputs.sha256 \
    LICENSE README.md flake.lock; do
    cp -a --no-preserve=ownership "$PORT_DIR/$item" "$REPO_DIR/$item"
done
cp -a --no-preserve=ownership "$PORT_DIR/test" "$REPO_DIR/"
# default.nix imports the firmware and audio modules and their package scope.
# The checkout uses symlinks; stage real copies so the installed /etc/nixos
# tree evaluates.
mkdir -p "$REPO_DIR/modules"
cp -aL --no-preserve=ownership "$PORT_DIR/modules/firmware" "$REPO_DIR/modules/"
cp -aL --no-preserve=ownership "$PORT_DIR/modules/audio" "$REPO_DIR/modules/"
cp -aL --no-preserve=ownership "$PORT_DIR/pkgs" "$REPO_DIR/"
cp -a --no-preserve=ownership "$INPUT_DIR/assets" "$REPO_DIR/assets"

NIX_FLAGS=(--extra-experimental-features 'nix-command flakes')

# -------------- pinned inputs --------------

read_lock_rev() {
    python3 - "$REPO_DIR/flake.lock" "$1" <<'PYEOF'
import json, sys
lock, input_name = sys.argv[1], sys.argv[2]
root = json.load(open(lock))
node = root["nodes"][root["root"]]["inputs"][input_name]
print(root["nodes"][node]["locked"]["rev"])
PYEOF
}

read_lock_nar_hash() {
    python3 - "$REPO_DIR/flake.lock" "$1" <<'PYEOF'
import json, sys
lock, input_name = sys.argv[1], sys.argv[2]
root = json.load(open(lock))
node = root["nodes"][root["root"]]["inputs"][input_name]
print(root["nodes"][node]["locked"]["narHash"])
PYEOF
}

verify_locked_input() {
    local input_name="$1" input_path="$2" expected actual
    expected="$(read_lock_nar_hash "$input_name")" \
        || die "could not read the $input_name NAR hash from flake.lock"
    actual="$(nix "${NIX_FLAGS[@]}" hash path --sri --type sha256 "$input_path")" \
        || die "could not hash the $input_name input"
    [[ "$actual" == "$expected" ]] \
        || die "$input_name NAR hash mismatch: expected $expected, got $actual"
    log "Verified the pinned $input_name NAR hash"
}

NIXPKGS_REV="$(read_lock_rev nixpkgs)" || die "could not read nixpkgs from flake.lock"
FIRN_REV="$(read_lock_rev firn)" || die "could not read firn from flake.lock"

if [[ -n "${GRAVITY_IMAGE_NIXPKGS_PATH:-}" ]]; then
    NIXPKGS_PATH="$(cd -- "$GRAVITY_IMAGE_NIXPKGS_PATH" && pwd -P)" \
        || die "could not resolve GRAVITY_IMAGE_NIXPKGS_PATH"
    log "Using the supplied pinned nixpkgs tree ($NIXPKGS_REV)"
else
    log "Resolving the pinned nixpkgs ($NIXPKGS_REV)"
    NIXPKGS_PATH="$(nix "${NIX_FLAGS[@]}" flake metadata --json "github:NixOS/nixpkgs/$NIXPKGS_REV" \
        | python3 -c 'import json, sys; print(json.load(sys.stdin)["path"])')" \
        || die "could not resolve the pinned nixpkgs revision (network?)"
fi
[[ -d "$NIXPKGS_PATH" ]] || die "the nixpkgs input is not a directory"
case "$NIXPKGS_PATH" in
    "$WORKTREE_DIR"|"$WORKTREE_DIR"/*) die "the nixpkgs input must resolve outside the Git worktree" ;;
esac
verify_locked_input nixpkgs "$NIXPKGS_PATH"

if [[ -n "${GRAVITY_IMAGE_FIRN_PATH:-}" ]]; then
    FIRN_PATH="$(cd -- "$GRAVITY_IMAGE_FIRN_PATH" && pwd -P)" \
        || die "could not resolve GRAVITY_IMAGE_FIRN_PATH"
    log "Using the supplied pinned Firn tree ($FIRN_REV)"
else
    log "Resolving the pinned Firn ($FIRN_REV)"
    FIRN_PATH="$(nix "${NIX_FLAGS[@]}" flake metadata --json "github:Youwes09/Firn/$FIRN_REV" \
        | python3 -c 'import json, sys; print(json.load(sys.stdin)["path"])')" \
        || die "could not resolve the pinned Firn revision (network?)"
fi
[[ -d "$FIRN_PATH" ]] || die "the Firn input is not a directory"
case "$FIRN_PATH" in
    "$WORKTREE_DIR"|"$WORKTREE_DIR"/*) die "the Firn input must resolve outside the Git worktree" ;;
esac
verify_locked_input firn "$FIRN_PATH"

# The fixed filesystem identifiers come from the same file the image
# configuration reads, so the installer partitions and the baked GRUB
# menuentry can never disagree.
UUIDS_JSON="$(nix-instantiate --eval --json --strict "$SCRIPT_DIR/uuids.nix")" \
    || die "could not evaluate image/uuids.nix"
ROOT_UUID="$(python3 -c 'import json, sys; print(json.load(sys.stdin)["rootUuid"])' <<<"$UUIDS_JSON")"
BOOT_UUID="$(python3 -c 'import json, sys; print(json.load(sys.stdin)["bootUuid"])' <<<"$UUIDS_JSON")"
ESP_VOLUME_ID="$(python3 -c 'import json, sys; print(json.load(sys.stdin)["espVolumeId"])' <<<"$UUIDS_JSON")"

# Keep the resolved sources alive until the installed input copies are made.
# The image carries its own trees; these build-host GC roots do not travel with
# the root image.
nix-store --add-root "$BUILD_DIR/gcroots/nixpkgs" --indirect -r "$NIXPKGS_PATH" >/dev/null \
    || warn "could not root the pinned nixpkgs while staging the installed inputs"
nix-store --add-root "$BUILD_DIR/gcroots/firn" --indirect -r "$FIRN_PATH" >/dev/null \
    || warn "could not root the pinned Firn while staging the installed inputs"

# Stage the installed flake with relative path inputs. The reference lock is
# carried verbatim; the input trees are verified against the root lock's NAR
# hashes before any of them are used.
INSTALLED_FLAKE_DIR="$REPO_DIR/build/installed-flake"
mkdir -p "$INSTALLED_FLAKE_DIR/inputs"
stage_input() {
    local source="$1" target="$2"
    case "$source" in
        /nix/store/*)
            # The formatter resolves this link through its read-only store
            # share, avoiding a second copy of the complete input tree.
            ln -s "$source" "$target"
            ;;
        *)
            cp -a --no-preserve=ownership "$source" "$target"
            chmod -R u+w "$target"
            ;;
    esac
}
stage_input "$NIXPKGS_PATH" "$INSTALLED_FLAKE_DIR/inputs/nixpkgs"
stage_input "$FIRN_PATH" "$INSTALLED_FLAKE_DIR/inputs/firn"

cp "$PORT_DIR/installed-flake.nix" "$INSTALLED_FLAKE_DIR/flake.nix"
cp "$PORT_DIR/installed-flake.lock" "$INSTALLED_FLAKE_DIR/flake.lock"
[[ -f "$INSTALLED_FLAKE_DIR/flake.lock" ]] || die "the installed flake lock is missing"

# -------------- nix build --------------

log "Resolving the image system closure"
BUILD_ATTRS=(toplevel bootInstallHook closureInfo vmKernel vmBusybox vmKmod vmQemu vmBtrfsProgs)
# Read the evaluation through a regular file instead of process substitution;
# the minimal formatter guest does not provide /dev/fd.
BUILD_DRVS_FILE="$BUILD_DIR/build-drvs.txt"
nix-instantiate "$SCRIPT_DIR/build-toplevel.nix" \
    $(printf -- '-A %s ' "${BUILD_ATTRS[@]}") \
    --argstr nixpkgsPath "$NIXPKGS_PATH" --argstr firnPath "$FIRN_PATH" \
    > "$BUILD_DRVS_FILE" || die "could not evaluate image/build-toplevel.nix"
mapfile -t BUILD_DRVS < "$BUILD_DRVS_FILE"
[[ "${#BUILD_DRVS[@]}" -eq "${#BUILD_ATTRS[@]}" ]] || die "unexpected derivation count from the evaluation"

# Each attr realises only its out output; a plain nix-store -r on the drv
# would also pull every other output, qemu alone carries a 1.2 GiB debug one.
declare -A OUT_PATH
for index in "${!BUILD_ATTRS[@]}"; do
    OUT_PATH["${BUILD_ATTRS[$index]}"]="$(nix "${NIX_FLAGS[@]}" build \
        --no-link --print-out-paths "${BUILD_DRVS[$index]}^out" | tail -1)" \
        || die "could not build ${BUILD_ATTRS[$index]}"
done

TOPLEVEL="${OUT_PATH[toplevel]}"
BOOT_HOOK="${OUT_PATH[bootInstallHook]}"
CLOSURE_INFO="${OUT_PATH[closureInfo]}"
VM_KERNEL="${OUT_PATH[vmKernel]}"
VM_BUSYBOX="${OUT_PATH[vmBusybox]}"
VM_KMOD="${OUT_PATH[vmKmod]}"
VM_QEMU="${OUT_PATH[vmQemu]}"
VM_BTRFS_PROGS="${OUT_PATH[vmBtrfsProgs]}"

# The formatter VM loads its modules from the kernel's separate modules
# output; the plain out output only carries the kernel image.
VM_KERNEL_MODULES="$(nix "${NIX_FLAGS[@]}" build --no-link --print-out-paths \
    "${BUILD_DRVS[3]}^out,modules" | grep -- '-modules$')" \
    || die "the VM kernel carries no modules output"

nix-store --add-root "$BUILD_DIR/gcroots/toplevel" --indirect -r "$TOPLEVEL" >/dev/null \
    || warn "could not root the toplevel; garbage collection may remove it between steps"
nix-store --add-root "$BUILD_DIR/gcroots/closure-info" --indirect -r "$CLOSURE_INFO" >/dev/null || true

[[ -x "$TOPLEVEL/init" && -f "$TOPLEVEL/kernel-params" ]] || die "the toplevel does not look like a NixOS system closure"

# -------------- boot partition staging --------------

log "Staging the Boot partition contents"
GRUB_BOOT_DIR="$BUILD_DIR/boot-dir" "$BOOT_HOOK" "$TOPLEVEL" \
    || die "the boot staging hook failed"

for staged in boot-dir/gravity/Image boot-dir/gravity/initrd boot-dir/grub2/grub.cfg; do
    [[ -s "$BUILD_DIR/$staged" ]] || die "the boot staging hook did not produce $staged"
done
grep -q "root=UUID=" "$BUILD_DIR/boot-dir/grub2/grub.cfg" || die "the staged grub.cfg has no root= line"

# -------------- root image VM --------------

log "Assembling the formatter VM initrd"
# The initrd stays minimal: busybox plus the init script. kmod and
# btrfs-progs run off the read-only /nix/store share through PATH, and
# modprobe points at the kernel's full module tree on the same share, so
# nothing from the module tree is copied or depmod'ed here.
INITRD_DIR="$BUILD_DIR/vm/initrd"
rm -rf "$INITRD_DIR"
mkdir -p "$INITRD_DIR/bin" "$INITRD_DIR/tmp" "$INITRD_DIR/proc" "$INITRD_DIR/sys" \
    "$INITRD_DIR/dev" "$INITRD_DIR/mnt" "$INITRD_DIR/root"
install -m 0755 "$VM_BUSYBOX/bin/busybox" "$INITRD_DIR/bin/busybox"

CLOSURE_COUNT="$(wc -l < "$CLOSURE_INFO/store-paths")"
IMAGE_NIX="$(grep -E -- '-nix-[0-9.]+$' "$CLOSURE_INFO/store-paths" | head -1)"
[[ -n "$IMAGE_NIX" ]] || die "could not find nix inside the image closure"

cat > "$BUILD_DIR/vm/init" <<EOF_INIT
#!/bin/busybox sh
/bin/busybox --install -s /bin
export PATH=/bin HOME=/root TMPDIR=/tmp
# nix resolves the invoking user through getpwuid and dies without a passwd
# entry, so the initrd carries a minimal one.
mkdir -p /etc
echo root:x:0:0:root:/root:/bin/sh > /etc/passwd
set -e

mount -t proc proc /proc
mount -t sysfs sysfs /sys
mount -t devtmpfs devtmpfs /dev || true
mkdir -p /mnt/nixstore /mnt/repo /mnt/target /nix

mount -t 9p -o trans=virtio,version=9p2000.L,msize=512000 nixstore /mnt/nixstore
mount -t 9p -o trans=virtio,version=9p2000.L,msize=512000 repo /mnt/repo
echo "VMSTEP: shares mounted"

# Store binaries resolve their dependencies against /nix/store, so the share
# takes that place; kmod and btrfs-progs come off the share as well.
ln -s /mnt/nixstore /nix/store
export PATH="/mnt/nixstore/${VM_KMOD##*/}/bin:/mnt/nixstore/${VM_BTRFS_PROGS##*/}/bin:\$PATH"

# crc32c supplies the btrfs checksum hash; without it open_ctree fails -2,
# which busybox mount surfaces as a misleading "No such file or directory".
for module in crc32c virtio_pci virtio_blk 9p 9pnet 9pnet_virtio btrfs; do
    modprobe -d "/mnt/nixstore/${VM_KERNEL_MODULES##*/}" "\$module" || echo "WARNING: modprobe \$module failed"
done
echo "VMSTEP: modules loaded"

# The filesystem UUID is fixed so it matches the root= line the boot staging
# hook bakes into the menuentry; the installer writes this image verbatim.
mkfs.btrfs -f -L ${ROOT_LABEL} -U ${ROOT_UUID} /dev/vda
mount /dev/vda /mnt/target
btrfs subvolume create /mnt/target/nixos
btrfs subvolume create /mnt/target/home
# Keep the /home mount point in the root subvolume for the separate home
# subvolume that is mounted before the first desktop login.
mkdir -p /mnt/target/nixos/nix/store /mnt/target/nixos/nix/var /mnt/target/nixos/etc/nixos /mnt/target/nixos/boot /mnt/target/nixos/root /mnt/target/nixos/var /mnt/target/nixos/home
echo "VMSTEP: subvolumes created"

count=0
while read -r path; do
    cp -a "/mnt/nixstore\${path#/nix/store}" "/mnt/target/nixos/nix/store/"
    count=\$((count + 1))
done < "${CLOSURE_INFO}/store-paths"
echo "VMSTEP: copied \$count store paths"

for item in default.nix installer-configuration.nix build-toplevel.nix build-image.sh installed-flake.nix installed-flake.lock gnome-initial-setup.nix gdm-initial-setup-session-path.patch uuids.nix reference-inputs.sha256 LICENSE README.md test modules pkgs; do
    cp -a "/mnt/repo/\$item" /mnt/target/nixos/etc/nixos/
done
cp -a /mnt/repo/assets /mnt/target/nixos/etc/nixos/assets
# The installed flake carries its own pinned input trees and lock. Build-host
# GC roots are not part of the target closure.
cp -a /mnt/repo/build/installed-flake/flake.nix /mnt/target/nixos/etc/nixos/
cp -a /mnt/repo/build/installed-flake/flake.lock /mnt/target/nixos/etc/nixos/
mkdir -p /mnt/target/nixos/etc/nixos/inputs
for input in nixpkgs firn; do
    input_path=\$(readlink -f "/mnt/repo/build/installed-flake/inputs/\$input")
    # Copy the contents under the flake input names; copying the resolved
    # store directory itself would use its hash-suffixed basename.
    mkdir -p "/mnt/target/nixos/etc/nixos/inputs/\$input"
    cp -a "\$input_path/." "/mnt/target/nixos/etc/nixos/inputs/\$input/"
done
chown -R 0:0 /mnt/target/nixos/etc
echo "VMSTEP: configuration staged"

touch /mnt/target/nixos/etc/NIXOS
# The registration and the query root are read through the share while the
# symlink still points there.
cp "${CLOSURE_INFO}/registration" /tmp/registration
cp "${CLOSURE_INFO}/store-paths" /tmp/store-paths

# Bind the copied store over /nix/store so the registration paths resolve as
# themselves; the database lands in the target's var through the second bind
# and carries /nix/store paths exactly as the booted system reads them.
rm /nix/store
mkdir /nix/store /nix/var
mount --bind /mnt/target/nixos/nix/store /nix/store
mount --bind /mnt/target/nixos/nix/var /nix/var
"${IMAGE_NIX}/bin/nix-store" --load-db < /tmp/registration
echo "VMSTEP: registration ok"

# Query the toplevel through the target database; the closure must come back
# complete, which proves the copy and the registration agree.
"${IMAGE_NIX}/bin/nix-store" -qR "/nix/store/$(basename "${TOPLEVEL}")" > /tmp/query-count.txt
echo "VMSTEP: db closure \$(wc -l < /tmp/query-count.txt) paths"

# A copied closure is not a complete installed root. Run the same
# prepare-root activation as stage 1 so the generated /etc, /bin and
# special directory entries are present in the image itself.
mkdir -p /mnt/target/nixos/proc /mnt/target/nixos/sys \\
    /mnt/target/nixos/dev /mnt/target/nixos/run
mount -o bind /proc /mnt/target/nixos/proc
mount -o bind /sys /mnt/target/nixos/sys
mount -o bind /dev /mnt/target/nixos/dev
mount -t tmpfs tmpfs /mnt/target/nixos/run
IN_NIXOS_SYSTEMD_STAGE1=true /bin/busybox chroot /mnt/target/nixos \\
    "/nix/store/$(basename "${TOPLEVEL}")/prepare-root"
/bin/busybox chroot /mnt/target/nixos /bin/sh -c \\
    'test -f /etc/fstab && test -L /bin/sh'
echo "VMSTEP: activation ok"
# prepare-root can leave its store and specialfs mounts behind.
umount /mnt/target/nixos/run/keys 2>/dev/null || true
umount /mnt/target/nixos/dev/shm 2>/dev/null || true
umount /mnt/target/nixos/dev/pts 2>/dev/null || true
umount /mnt/target/nixos/nix/store 2>/dev/null || true
umount /mnt/target/nixos/run /mnt/target/nixos/dev \\
    /mnt/target/nixos/sys /mnt/target/nixos/proc

umount /nix/var /nix/store /mnt/target /mnt/nixstore /mnt/repo
sync
echo "VMSTEP: final success"
poweroff -f
EOF_INIT

install -m 0755 "$BUILD_DIR/vm/init" "$INITRD_DIR/init"
(cd "$INITRD_DIR" && find . -print0 | cpio --null -o -H newc --quiet) | gzip -1 > "$BUILD_DIR/vm/initrd.cpio.gz"

log "Populating the Root image inside a VM"
if [[ -w /dev/kvm ]]; then
    ACCEL="kvm"; CPU="host"; VM_TIMEOUT=1800
else
    ACCEL="tcg"; CPU="max"; VM_TIMEOUT=7200
    warn "/dev/kvm is not writable, falling back to emulation (this will take a while)"
fi

truncate -s "$ROOT_PART_BYTES" "$BUILD_DIR/root.img"
# stdin is detached because qemu's -nographic serial mux reads it; a
# backgrounded process group would be stopped with SIGTTIN on that read.
timeout "$VM_TIMEOUT" "$VM_QEMU/bin/qemu-system-aarch64" \
    -M virt -accel "$ACCEL" -cpu "$CPU" -m 4096 -smp 4 \
    -kernel "$VM_KERNEL/Image" \
    -initrd "$BUILD_DIR/vm/initrd.cpio.gz" \
    -append "console=ttyAMA0 panic=1" \
    -drive file="$BUILD_DIR/root.img",format=raw,if=virtio \
    -virtfs local,path=/nix/store,mount_tag=nixstore,security_model=none,readonly=on,id=nixshare \
    -virtfs local,path="$REPO_DIR",mount_tag=repo,security_model=none,readonly=on,id=reposhare \
    -no-reboot -nographic < /dev/null 2>&1 | tee "$BUILD_DIR/vm.log"
QEMU_EXIT="${PIPESTATUS[0]}"
[[ "$QEMU_EXIT" == "0" ]] || die "the formatter VM failed (exit $QEMU_EXIT, see build/vm.log)"
for marker in "shares mounted" "modules loaded" "subvolumes created" \
    "copied $CLOSURE_COUNT store paths" "configuration staged" \
    "registration ok" "db closure $CLOSURE_COUNT paths" "activation ok" "final success"; do
    grep -q "VMSTEP: $marker" "$BUILD_DIR/vm.log" || die "the VM never reported: $marker"
done

# -------------- boot image --------------

log "Creating the Boot partition image"
truncate -s "$BOOT_PART_BYTES" "$BUILD_DIR/boot.img"
mkfs.ext4 -F -q -L "$BOOT_LABEL" -U "$BOOT_UUID" \
    -d "$BUILD_DIR/boot-dir" "$BUILD_DIR/boot.img" \
    || die "mkfs.ext4 failed for boot.img"

# -------------- esp tree --------------

log "Copying the verified reference esp/ tree and icon"
cp -a --no-preserve=ownership "$INPUT_DIR/esp" "$BUILD_DIR/esp"
cp -a --no-preserve=ownership "$INPUT_DIR/gravity.icns" "$BUILD_DIR/gravity.icns"

log "Writing the image's ESP GRUB redirect"
cat > "$BUILD_DIR/esp/EFI/fedora/grub.cfg" <<EOF_ESPCFG
search --fs-uuid --set=root $BOOT_UUID
set prefix=(\$root)/grub2
configfile (\$root)/grub2/grub.cfg
EOF_ESPCFG

# -------------- os_list + zip --------------

log "Writing the os_list entry and the package zip"
python3 - "$BUILD_DIR" "$ZIP_NAME" "$ESP_PART_BYTES" "$BOOT_PART_BYTES" "$ROOT_PART_BYTES" "$ESP_VOLUME_ID" <<'PYEOF'
import json, sys, zipfile, os

build_dir, zip_name, esp_bytes, boot_bytes, root_bytes, esp_volume_id = sys.argv[1:7]

entry = {
    # The installer treats a GNOME name as its built-in GNOME entry. Keep
    # that word out of the name so the local package is not replaced by the
    # CDN entry during catalog loading.
    "name": "NixOS 26.05 (" + zip_name.split("-gnome-")[1].removesuffix(".zip") + ")",
    "default_os_name": "NixOS",
    "boot_object": "m1n1.bin",
    "next_object": "m1n1/boot.bin",
    "package": zip_name,
    "icon": "gravity.icns",
    "supported_fw": ["26.6.2"],
    "extras": [],
    "partitions": [
        {
            "name": "EFI",
            "type": "EFI",
            "size": f"{esp_bytes}B",
            "format": "fat",
            "volume_id": esp_volume_id,
            "copy_firmware": True,
            "copy_installer_data": True,
            "source": "esp",
        },
        {"name": "Boot", "type": "Linux", "size": f"{boot_bytes}B", "image": "boot.img"},
        {"name": "Root", "type": "Linux", "size": f"{root_bytes}B", "expand": True, "image": "root.img"},
    ],
    "supported_boards": ["j773g"],
}
with open(os.path.join(build_dir, "os_list-nixos.json"), "w") as handle:
    json.dump({"os_list": [entry]}, handle, indent=2)
    handle.write("\n")

members = []
for base, dirs, files in os.walk(os.path.join(build_dir, "esp")):
    dirs.sort()
    rel_base = os.path.relpath(base, build_dir)
    # Every directory gets an entry, including esp/ itself, matching the
    # reference zip's member list.
    members.append(rel_base + "/")
    for name in sorted(files):
        members.append(os.path.join(rel_base, name))
members += ["boot.img", "root.img", "gravity.icns"]

with zipfile.ZipFile(os.path.join(build_dir, zip_name), "w", zipfile.ZIP_DEFLATED, compresslevel=6) as archive:
    for member in members:
        info = zipfile.ZipInfo(member, date_time=(2026, 1, 1, 0, 0, 0))
        info.compress_type = zipfile.ZIP_DEFLATED
        path = os.path.join(build_dir, member)
        if member.endswith("/"):
            info.external_attr = (0o40755 << 16) | 0x10
            archive.writestr(info, b"")
        else:
            info.external_attr = 0o644 << 16
            # Stream in chunks; reading a whole partition image into memory
            # runs the 13.5 GiB root image into the OOM killer. Members above
            # the 4 GiB zip32 limit need zip64, like the reference zip's own
            # root.img member.
            force_zip64 = os.path.getsize(path) >= 0xFFFFFFFF
            with archive.open(info, "w", force_zip64=force_zip64) as member_file:
                with open(path, "rb") as handle:
                    while True:
                        chunk = handle.read(4 * 1024 * 1024)
                        if not chunk:
                            break
                        member_file.write(chunk)
print("zip written:", zip_name)
PYEOF

# -------------- verification --------------

log "Verifying the artifacts"
[[ "$(stat -c%s "$BUILD_DIR/boot.img")" -eq "$BOOT_PART_BYTES" ]] || die "boot.img has the wrong size"
[[ "$(stat -c%s "$BUILD_DIR/root.img")" -eq "$ROOT_PART_BYTES" ]] || die "root.img has the wrong size"

DUMPE2FS="$(dumpe2fs -h "$BUILD_DIR/boot.img" 2>/dev/null)" || die "could not read the boot.img superblock"
grep -q "$BOOT_UUID" <<<"$DUMPE2FS" || die "boot.img does not carry the expected filesystem UUID"
grep -q "Filesystem volume name:.*$BOOT_LABEL" <<<"$DUMPE2FS" || die "boot.img does not carry the expected label"
GRUB_CFG="$(debugfs -R 'cat /grub2/grub.cfg' "$BUILD_DIR/boot.img" 2>/dev/null)" \
    || die "could not read the boot.img GRUB configuration"
grep -q "init=$TOPLEVEL/init" <<<"$GRUB_CFG" \
    || die "the boot.img menuentry does not point at the built toplevel"

BTRFS_SUPER="$(btrfs inspect-internal dump-super "$BUILD_DIR/root.img")" || die "could not read the root.img superblock"
grep -q "label.*$ROOT_LABEL" <<<"$BTRFS_SUPER" || die "root.img does not carry the expected label"
grep -q "$ROOT_UUID" <<<"$BTRFS_SUPER" || die "root.img does not carry the expected filesystem UUID"
# Read each tree before matching it. With pipefail, grep -q can close a
# pipeline early and make the producer die with SIGPIPE even when it matched.
BTRFS_TREE="$(btrfs inspect-internal dump-tree -t 5 "$BUILD_DIR/root.img" 2>/dev/null)" \
    || die "could not read the root.img directory tree"
# The dir items prove the names and the root tree items prove they are
# subvolumes of their own, not plain directories.
for subvol in nixos home; do
    grep -q "name: $subvol\b" <<<"$BTRFS_TREE" \
        || die "root.img is missing the $subvol subvolume"
done
BTRFS_ROOT_TREE="$(btrfs inspect-internal dump-tree -t 1 "$BUILD_DIR/root.img" 2>/dev/null)" \
    || die "could not read the root.img root tree"
[[ "$(grep -Ec 'key \((256|257) ROOT_ITEM 0\)' <<<"$BTRFS_ROOT_TREE" || true)" -eq 2 ]] \
    || die "root.img is missing the subvolume root items"

python3 - "$BUILD_DIR" "$ZIP_NAME" <<'PYEOF'
import json, sys, zipfile, os
build_dir, zip_name = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(os.path.join(build_dir, zip_name)) as archive:
    bad = archive.testzip()
    if bad is not None:
        raise SystemExit(f"corrupt zip member: {bad}")
    names = set(archive.namelist())
    for required in ["boot.img", "root.img", "gravity.icns", "esp/EFI/fedora/grub.cfg", "esp/m1n1/boot.bin"]:
        if required not in names:
            raise SystemExit(f"zip is missing {required}")
    boot_member = archive.getinfo("boot.img")
    root_member = archive.getinfo("root.img")
    if boot_member.file_size != 1073741824 or root_member.file_size != 13515096064:
        raise SystemExit("the partition images inside the zip have the wrong size")
print("zip members verified")
PYEOF

python3 - "$BUILD_DIR/os_list-nixos.json" <<'PYEOF'
import json, sys
document = json.load(open(sys.argv[1]))
assert set(document) == {"os_list"}
assert len(document["os_list"]) == 1
entry = document["os_list"][0]
assert entry["supported_boards"] == ["j773g"]
assert entry["supported_fw"] == ["26.6.2"]
sizes = {p["name"]: p["size"] for p in entry["partitions"]}
assert sizes["Boot"] == "1073741824B"
assert sizes["Root"] == "13515096064B"
assert "expand" in [k for p in entry["partitions"] if p["name"] == "Root" for k in p]
print("os_list verified")
PYEOF

# Publish only after every artifact and catalog check has passed. The port
# directory is a working Gravity installer repository: the catalog travels to
# installer/, the zip lands in os/, and boot/ carries the separate stage1
# object. The assembled esp/m1n1/boot.bin remains inside the ZIP.
mkdir -p "$PORT_DIR/installer" "$PORT_DIR/os" "$PORT_DIR/boot"
cp "$BUILD_DIR/os_list-nixos.json" "$PORT_DIR/installer/os_list-nixos.json"
if [[ -e "$PORT_DIR/boot/m1n1.bin" ]] && ! cmp -s "$INPUT_DIR/m1n1.bin" "$PORT_DIR/boot/m1n1.bin"; then
    die "refusing to replace a different boot/m1n1.bin"
fi
if [[ ! -e "$PORT_DIR/boot/m1n1.bin" ]]; then
    cp "$INPUT_DIR/m1n1.bin" "$PORT_DIR/boot/m1n1.bin"
fi
if [[ -e "$PORT_DIR/boot/m1n1.bin.sha256" ]] && ! cmp -s "$INPUT_DIR/m1n1.bin.sha256" "$PORT_DIR/boot/m1n1.bin.sha256"; then
    die "refusing to replace a different boot/m1n1.bin.sha256"
fi
if [[ ! -e "$PORT_DIR/boot/m1n1.bin.sha256" ]]; then
    cp "$INPUT_DIR/m1n1.bin.sha256" "$PORT_DIR/boot/m1n1.bin.sha256"
fi
[[ ! -e "$PORT_DIR/os/$ZIP_NAME" ]] || die "refusing to overwrite $PORT_DIR/os/$ZIP_NAME"
ln "$BUILD_DIR/$ZIP_NAME" "$PORT_DIR/os/$ZIP_NAME"

# -------------- summary --------------

log "Build complete"
printf 'zip:      %s\n' "$BUILD_DIR/$ZIP_NAME"
printf 'os_list:  %s\n' "$BUILD_DIR/os_list-nixos.json"
printf 'boot.img: %s\n' "$BUILD_DIR/boot.img"
printf 'root.img: %s\n' "$BUILD_DIR/root.img"
printf '\nsha256:\n'
(cd "$BUILD_DIR" && sha256sum "$ZIP_NAME" boot.img root.img os_list-nixos.json)
