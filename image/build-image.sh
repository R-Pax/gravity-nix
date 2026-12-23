#!/usr/bin/env bash
# Build the Gravity installer ZIP using gravity-nix source packages and
# NixOS's own GRUB generation installer.
set -Eeuo pipefail

log() { printf '\033[1;36m==> %s\033[0m\n' "$*" >&2; }
warn() { printf '\033[1;33mWARNING: %s\033[0m\n' "$*" >&2; }
die() { printf '\033[1;31mERROR: %s\033[0m\n' "$*" >&2; exit 1; }
require_tools() {
    local tool
    for tool in "$@"; do
        command -v "$tool" >/dev/null 2>&1 || die "required tool '$tool' is not in PATH"
    done
}

require_tools btrfs cat cp cpio date debugfs dirname dumpe2fs find grep gzip install ln mkdir \
    mkfs.btrfs mkfs.ext4 mkfs.fat nix nix-instantiate nix-store python3 rm sha256sum \
    stat tee timeout truncate

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)" \
    || die "could not resolve the script directory"
REPO_DIR="$(dirname -- "$SCRIPT_DIR")"
BUILD_DIR="$REPO_DIR/build"
ESP_DIR="$BUILD_DIR/esp"

trap 'printf "ERROR: command failed at line %s (exit %s): %s\n" "$LINENO" "$?" "$BASH_COMMAND" >&2' ERR

AVAILABLE_KIB="$(python3 -c 'import os,sys; s = os.statvfs(sys.argv[1]); print(s.f_bavail * s.f_frsize // 1024)' "$REPO_DIR")" \
    || die "could not measure free space on $REPO_DIR"
[[ "$AVAILABLE_KIB" =~ ^[0-9]+$ ]] || die "could not parse the free-space measurement: $AVAILABLE_KIB"
(( AVAILABLE_KIB / 1024 / 1024 >= 25 )) \
    || die "the build needs about 25 GiB free (found $(( AVAILABLE_KIB / 1024 / 1024 )) GiB)"

# Do not delete a build that is still running. A malformed PID file is unsafe
# to ignore; a stale numeric PID is harmless.
if [[ -f "$BUILD_DIR/build.pid" ]]; then
    old_pid="$(cat "$BUILD_DIR/build.pid")" || die "could not read $BUILD_DIR/build.pid"
    [[ "$old_pid" =~ ^[0-9]+$ ]] || die "invalid PID in $BUILD_DIR/build.pid: $old_pid"
    if kill -0 "$old_pid" 2>/dev/null; then
        die "another image build is still running (PID $old_pid)"
    fi
fi

# Validate the retained installer input before removing the previous build.
[[ -s "$REPO_DIR/boot/m1n1.bin" && -s "$REPO_DIR/boot/m1n1.bin.sha256" ]] \
    || die "the existing stage1 boot/m1n1.bin and sidecar are required"
mapfile -t stage1_sidecar_lines < "$REPO_DIR/boot/m1n1.bin.sha256" \
    || die "could not read the stage1 sidecar"
(( ${#stage1_sidecar_lines[@]} == 1 )) \
    || die "the stage1 sidecar must contain exactly one entry"
read -r stage1_hash stage1_name <<< "${stage1_sidecar_lines[0]}"
[[ "$stage1_name" == "m1n1.bin" || "$stage1_name" == "*m1n1.bin" ]] \
    || die "the stage1 sidecar must name exactly m1n1.bin"
printf '%s  m1n1.bin\n' "$stage1_hash" \
    | (cd "$REPO_DIR/boot" && sha256sum -c -) \
    || die "the retained stage1 does not match its sidecar"

rm -rf -- "$BUILD_DIR" || die "could not clear the previous build directory: $BUILD_DIR"
mkdir -p "$BUILD_DIR/gcroots" "$BUILD_DIR/vm" "$ESP_DIR/m1n1" \
    || die "could not create the build directories"
printf '%s\n' "$$" > "$BUILD_DIR/build.pid" || die "could not write the build PID file"
trap 'rm -f -- "$BUILD_DIR/build.pid"' EXIT

NIX_FLAGS=(--extra-experimental-features 'nix-command flakes')
cd "$REPO_DIR" || die "could not enter $REPO_DIR"

build_out() {
    local attr="$1" output_name="${2:-out}" output
    local -a paths=()
    log "Building $attr^$output_name"
    if ! output="$(nix "${NIX_FLAGS[@]}" build --no-update-lock-file --no-link --print-out-paths "$attr^$output_name")"; then
        return 1
    fi
    mapfile -t paths <<<"$output"
    if (( ${#paths[@]} != 1 )) || [[ -z "${paths[0]}" || "${paths[0]}" != /* ]]; then
        printf 'ERROR: Nix returned an invalid output for %s^%s: %s\n' "$attr" "$output_name" "$output" >&2
        return 1
    fi
    printf '%s\n' "${paths[0]}"
}

TOPLEVEL="$(build_out .#packages.aarch64-linux.image-toplevel)" \
    || die "could not build image-toplevel"
M1N1="$(build_out .#packages.aarch64-linux.image-m1n1)" \
    || die "could not build image-m1n1"
INSTALL_BOOTLOADER="$(build_out .#packages.aarch64-linux.image-install-bootloader)" \
    || die "could not build image-install-bootloader"
CLOSURE_INFO="$(build_out .#packages.aarch64-linux.image-closure-info)" \
    || die "could not build image-closure-info"
VM_KERNEL="$(build_out .#packages.aarch64-linux.image-vm-kernel)" \
    || die "could not build image-vm-kernel"
VM_BUSYBOX="$(build_out .#packages.aarch64-linux.image-vm-busybox)" \
    || die "could not build image-vm-busybox"
VM_BTRFS_PROGS="$(build_out .#packages.aarch64-linux.image-vm-btrfs-progs)" \
    || die "could not build image-vm-btrfs-progs"
VM_KMOD="$(build_out .#packages.aarch64-linux.image-vm-kmod)" \
    || die "could not build image-vm-kmod"
VM_QEMU="$(build_out .#packages.aarch64-linux.image-vm-qemu)" \
    || die "could not build image-vm-qemu"
VM_KERNEL_MODULES="$(build_out .#packages.aarch64-linux.image-vm-kernel modules)" \
    || die "could not build image-vm-kernel modules"

for path in "$TOPLEVEL" "$M1N1" "$INSTALL_BOOTLOADER" "$CLOSURE_INFO" \
    "$VM_KERNEL" "$VM_KERNEL_MODULES" "$VM_BUSYBOX" "$VM_BTRFS_PROGS" "$VM_KMOD" "$VM_QEMU"; do
    [[ -e "$path" ]] || die "built output is missing: $path"
done

for path in "$TOPLEVEL" "$CLOSURE_INFO" "$M1N1" "$INSTALL_BOOTLOADER"; do
    nix-store --add-root "$BUILD_DIR/gcroots/${path##*/}" --indirect -r "$path" >/dev/null \
        || die "could not protect $path with a GC root"
done

UUIDS_JSON="$(nix-instantiate --eval --json --strict "$SCRIPT_DIR/uuids.nix")" \
    || die "could not evaluate image/uuids.nix"
ROOT_UUID="$(python3 -c 'import json,sys; print(json.load(sys.stdin)["rootUuid"])' <<<"$UUIDS_JSON")" \
    || die "could not read rootUuid"
BOOT_UUID="$(python3 -c 'import json,sys; print(json.load(sys.stdin)["bootUuid"])' <<<"$UUIDS_JSON")" \
    || die "could not read bootUuid"
ESP_VOLUME_ID="$(python3 -c 'import json,sys; print(json.load(sys.stdin)["espVolumeId"])' <<<"$UUIDS_JSON")" \
    || die "could not read espVolumeId"

# Keep the existing partition geometry and fixed bootstrap IDs. The temporary
# EFI image is only used to run GRUB's installer offline; the ZIP carries the
# resulting esp/ file tree, which the Gravity installer copies to its FAT ESP.
ESP_PART_BYTES=524288000
BOOT_PART_BYTES=1073741824
ROOT_PART_BYTES=13515096064
ZIP_STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
ZIP_NAME="nixos-gravity-j773g-${ZIP_STAMP}.zip"

truncate -s "$ROOT_PART_BYTES" "$BUILD_DIR/root.img"
truncate -s "$BOOT_PART_BYTES" "$BUILD_DIR/boot.img"
mkfs.ext4 -F -q -L BOOT -U "$BOOT_UUID" "$BUILD_DIR/boot.img"
truncate -s "$ESP_PART_BYTES" "$BUILD_DIR/esp.img"
mkfs.fat -F 32 -i "${ESP_VOLUME_ID#0x}" -n EFI "$BUILD_DIR/esp.img"

# Stage2 is also copied directly so the expected ESP path is explicit. The
# GRUB install hook will write the same file into the temporary EFI filesystem.
install -m 0644 "$M1N1" "$ESP_DIR/m1n1/boot.bin"

IMAGE_NIX="$(python3 - "$CLOSURE_INFO/store-paths" <<'PY'
import os, re, sys
with open(sys.argv[1], encoding="utf-8") as handle:
    paths = [line.strip() for line in handle if re.search(r"-nix-[0-9.]+$", line.strip())]
candidates = []
for path in paths:
    nix_bin = os.path.join(path, "bin", "nix")
    if os.path.isfile(nix_bin) and not os.path.islink(nix_bin) and os.access(nix_bin, os.X_OK):
        candidates.append(path)
if len(candidates) != 1:
    raise SystemExit(f"expected one Nix executable provider in the image closure, found {candidates}")
print(candidates[0])
PY
)" || die "could not identify the Nix package in the image closure"

PREPARE_ROOT_BASH="$(python3 -c 'import sys; first = open(sys.argv[1], encoding="utf-8").readline().strip(); assert first.startswith("#!"); print(first[2:].strip())' "$TOPLEVEL/prepare-root")" \
    || die "could not determine the prepare-root Bash interpreter"
[[ -x "$PREPARE_ROOT_BASH" ]] || die "prepare-root Bash interpreter is not executable: $PREPARE_ROOT_BASH"

# This init runs only in the throwaway formatter VM. It never boots the Mac or
# touches its ESP. The final marker is printed only after every mount is
# removed and sync completes; a poweroff that returns is a build failure.
cat > "$BUILD_DIR/vm/init" <<EOF_INIT
#!/bin/busybox sh
/bin/busybox --install -s /bin
export PATH=/bin HOME=/root TMPDIR=/tmp
set -eu
command -v poweroff >/dev/null 2>&1 || { echo 'VMSTEP: poweroff applet missing' >&2; exit 1; }
mkdir -p /etc
printf '%s\n' 'root:x:0:0:root:/root:/bin/sh' > /etc/passwd
mount -t proc proc /proc
mount -t sysfs sysfs /sys
mount -t devtmpfs devtmpfs /dev || true
mkdir -p /mnt/nixstore /mnt/repo /mnt/espout /mnt/target /nix /boot/efi
mount -t 9p -o trans=virtio,version=9p2000.L,msize=512000 nixstore /mnt/nixstore
mount -t 9p -o trans=virtio,version=9p2000.L,msize=512000 repo /mnt/repo
mount -t 9p -o trans=virtio,version=9p2000.L,msize=512000 espout /mnt/espout
ln -s /mnt/nixstore /nix/store
export PATH="/mnt/nixstore/${VM_KMOD##*/}/bin:/mnt/nixstore/${VM_BTRFS_PROGS##*/}/bin:\$PATH"
for module in crc32c virtio_pci virtio_blk 9p 9pnet 9pnet_virtio btrfs ext4 vfat nls_cp437 nls_iso8859-1; do
    modprobe -d "/mnt/nixstore/${VM_KERNEL_MODULES##*/}" "\$module" || echo "WARNING: module \$module unavailable"
done
echo "VMSTEP: modules loaded"

mkfs.btrfs -f -L nixos -U ${ROOT_UUID} /dev/vda
mount /dev/vda /mnt/target
btrfs subvolume create /mnt/target/nixos
btrfs subvolume create /mnt/target/home
mkdir -p /mnt/target/nixos/nix/store /mnt/target/nixos/nix/var \
    /mnt/target/nixos/etc/nixos/image /mnt/target/nixos/boot \
    /mnt/target/nixos/root /mnt/target/nixos/var /mnt/target/nixos/home

echo "VMSTEP: subvolumes created"
count=0
while read -r path; do
    cp -a "/mnt/nixstore\${path#/nix/store}" "/mnt/target/nixos/nix/store/"
    count=\$((count + 1))
done < "${CLOSURE_INFO}/store-paths"
echo "VMSTEP: copied \$count store paths"

# Keep an editable, pinned flake in the installed system. GitHub inputs are
# intentionally not replaced by copied source trees.
cp /mnt/repo/flake.nix /mnt/repo/flake.lock /mnt/target/nixos/etc/nixos/
cp /mnt/repo/LICENSE /mnt/repo/README.md /mnt/target/nixos/etc/nixos/
for file in default-config.nix desktop.nix platform.nix gnome-initial-setup.nix uuids.nix; do
    cp "/mnt/repo/image/\$file" /mnt/target/nixos/etc/nixos/image/
done
chown -R 0:0 /mnt/target/nixos/etc
touch /mnt/target/nixos/etc/NIXOS

cp "${CLOSURE_INFO}/registration" /tmp/registration
cp "${CLOSURE_INFO}/store-paths" /tmp/store-paths
rm /nix/store
mkdir -p /nix/store /nix/var
mount --bind /mnt/target/nixos/nix/store /nix/store
mount --bind /mnt/target/nixos/nix/var /nix/var
"${IMAGE_NIX}/bin/nix-store" --load-db < /tmp/registration
"${IMAGE_NIX}/bin/nix-store" -qR "/nix/store/${TOPLEVEL##*/}" > /tmp/query-count.txt
echo "VMSTEP: registration ok"

mkdir -p /mnt/target/nixos/proc /mnt/target/nixos/sys \
    /mnt/target/nixos/dev /mnt/target/nixos/run
mount -o bind /proc /mnt/target/nixos/proc
mount -o bind /sys /mnt/target/nixos/sys
mount -o bind /dev /mnt/target/nixos/dev
mount -t tmpfs tmpfs /mnt/target/nixos/run
# prepare-root expects /nix/store to be a mountpoint. The outer /nix/store
# bind is outside this chroot, so expose the target store at its in-chroot
# path as well; otherwise findmnt returns 1 before activation can start.
mount --bind /mnt/target/nixos/nix/store /mnt/target/nixos/nix/store
# The pinned prepare-root does not enable errexit itself. Invoke its own
# Bash with -e so an activation failure cannot be hidden by its final if.
IN_NIXOS_SYSTEMD_STAGE1=true /bin/busybox chroot /mnt/target/nixos \
    "${PREPARE_ROOT_BASH}" -e "/nix/store/${TOPLEVEL##*/}/prepare-root" \
    || { echo "VMSTEP: activation-failed" >&2; exit 1; }
/bin/busybox chroot /mnt/target/nixos /bin/sh -c \
    'test -f /etc/fstab && test -L /bin/sh'
echo "VMSTEP: activation ok"

# Give the installed system a current-system profile link. The default GRUB
# entry is always generated; later nixos-rebuild generations use the normal
# profile machinery.
mkdir -p /mnt/target/nixos/nix/var/nix/profiles
ln -sfn "/nix/store/${TOPLEVEL##*/}" /mnt/target/nixos/nix/var/nix/profiles/system
ln -sfn "/nix/store/${TOPLEVEL##*/}" /mnt/target/nixos/nix/var/nix/profiles/system-1-link

# Run the real NixOS GRUB installer against the temporary Boot and EFI
# filesystems. Its mountinfo/blkid logic therefore sees real ext4/vfat mounts.
mount -t ext4 /dev/vdb /boot
# Mounting Boot hides the initramfs /boot directory, so recreate the EFI
# mountpoint inside the newly mounted Boot filesystem.
mkdir -p /boot/efi
mount -t vfat /dev/vdc /boot/efi
"${INSTALL_BOOTLOADER}" "${TOPLEVEL}"
test -s /boot/efi/m1n1/boot.bin
cp -r /boot/efi/. /mnt/espout/
echo "VMSTEP: bootloader-installed"
echo "VMSTEP: esp-staged"

cd /
unmount_if_mounted() {
    local path="\$1"
    local attempts=0
    # A successful umount can expose another bind at the same path. Drain
    # only mounts still present, and fail rather than ignoring a persistent
    # mount or hiding a real unmount error.
    while grep -q " \$path " /proc/self/mountinfo; do
        attempts=\$((attempts + 1))
        if [ "\$attempts" -gt 8 ]; then
            echo "VMSTEP: unmount-failed \$path" >&2
            cat /proc/self/mountinfo >&2
            return 1
        fi
        if ! umount "\$path" 2>/dev/null; then
            echo "VMSTEP: unmount-failed \$path" >&2
            cat /proc/self/mountinfo >&2
            return 1
        fi
    done
    return 0
}
for path in /boot/efi /boot /mnt/espout \
    /mnt/target/nixos/run/keys /mnt/target/nixos/dev/shm \
    /mnt/target/nixos/dev/pts /mnt/target/nixos/nix/store \
    /mnt/target/nixos/run /mnt/target/nixos/dev \
    /mnt/target/nixos/sys /mnt/target/nixos/proc \
    /nix/var /nix/store /mnt/target /mnt/nixstore /mnt/repo; do
    unmount_if_mounted "\$path"
done
for path in /boot/efi /boot /mnt/espout /mnt/target /mnt/nixstore /mnt/repo /nix/store /nix/var \
    /mnt/target/nixos/run/keys /mnt/target/nixos/dev/shm \
    /mnt/target/nixos/dev/pts /mnt/target/nixos/nix/store \
    /mnt/target/nixos/run /mnt/target/nixos/dev \
    /mnt/target/nixos/sys /mnt/target/nixos/proc; do
    if grep -q " \$path " /proc/self/mountinfo; then
        echo "VMSTEP: mount-still-present \$path" >&2
        cat /proc/self/mountinfo >&2
        exit 1
    fi
done
sync
echo "VMSTEP: final-success"
if ! poweroff -f; then
    echo "VMSTEP: shutdown-failed" >&2
    exit 1
fi
echo "VMSTEP: shutdown-returned-without-power-off" >&2
exit 1
EOF_INIT

install -m 0755 "$BUILD_DIR/vm/init" "$BUILD_DIR/vm/initrd-init"
rm -rf "$BUILD_DIR/vm/initrd"
mkdir -p "$BUILD_DIR/vm/initrd/bin" "$BUILD_DIR/vm/initrd/tmp" \
    "$BUILD_DIR/vm/initrd/proc" "$BUILD_DIR/vm/initrd/sys" \
    "$BUILD_DIR/vm/initrd/dev" "$BUILD_DIR/vm/initrd/mnt" "$BUILD_DIR/vm/initrd/root" \
    "$BUILD_DIR/vm/initrd/boot/efi"
install -m 0755 "$VM_BUSYBOX/bin/busybox" "$BUILD_DIR/vm/initrd/bin/busybox"
install -m 0755 "$BUILD_DIR/vm/initrd-init" "$BUILD_DIR/vm/initrd/init"
(cd "$BUILD_DIR/vm/initrd" && find . -print0 | cpio --null -o -H newc --quiet) \
    | gzip -1 > "$BUILD_DIR/vm/initrd.cpio.gz"

log "Running the formatter VM"
if [[ -w /dev/kvm ]]; then
    ACCEL="kvm"
    CPU="host"
    VM_TIMEOUT=1800
else
    ACCEL="tcg"
    CPU="max"
    VM_TIMEOUT=7200
    warn "/dev/kvm is not writable; using TCG"
fi

set +e
timeout "$VM_TIMEOUT" "$VM_QEMU/bin/qemu-system-aarch64" \
    -M virt -accel "$ACCEL" -cpu "$CPU" -m 4096 -smp 4 \
    -kernel "$VM_KERNEL/Image" \
    -initrd "$BUILD_DIR/vm/initrd.cpio.gz" \
    -append "console=ttyAMA0 panic=1" \
    -drive file="$BUILD_DIR/root.img",format=raw,if=virtio \
    -drive file="$BUILD_DIR/boot.img",format=raw,if=virtio \
    -drive file="$BUILD_DIR/esp.img",format=raw,if=virtio \
    -virtfs local,path=/nix/store,mount_tag=nixstore,security_model=none,readonly=on,id=nixshare \
    -virtfs local,path="$REPO_DIR",mount_tag=repo,security_model=none,readonly=on,id=reposhare \
    -virtfs local,path="$ESP_DIR",mount_tag=espout,security_model=none,id=espout \
    -no-reboot -nographic < /dev/null 2>&1 | tee "$BUILD_DIR/vm.log"
PIPE_STATUS=("${PIPESTATUS[@]}")
set -e
[[ "${PIPE_STATUS[0]}" == "0" ]] \
    || die "the formatter VM failed (exit ${PIPE_STATUS[0]}; see build/vm.log)"
[[ "${PIPE_STATUS[1]}" == "0" ]] \
    || die "could not write the formatter VM log (tee exit ${PIPE_STATUS[1]})"
for marker in "modules loaded" "subvolumes created" "registration ok" \
    "activation ok" "bootloader-installed" "esp-staged" "final-success"; do
    grep -q "VMSTEP: $marker" "$BUILD_DIR/vm.log" \
        || die "the VM did not report: $marker"
done
if grep -q 'VMSTEP: shutdown-returned-without-power-off\|VMSTEP: shutdown-failed\|VMSTEP: mount-still-present\|VMSTEP: unmount-failed\|VMSTEP: activation-failed' \
    "$BUILD_DIR/vm.log"; then
    die "the formatter VM reported a shutdown or unmount failure"
fi

log "Verifying image filesystems and GRUB generations"
[[ "$(stat -c%s "$BUILD_DIR/boot.img")" -eq "$BOOT_PART_BYTES" ]] \
    || die "boot.img has the wrong size"
[[ "$(stat -c%s "$BUILD_DIR/root.img")" -eq "$ROOT_PART_BYTES" ]] \
    || die "root.img has the wrong size"
DUMPE2FS="$(dumpe2fs -h "$BUILD_DIR/boot.img" 2>/dev/null)" \
    || die "could not read boot.img"
grep -q "$BOOT_UUID" <<<"$DUMPE2FS" || die "boot.img has the wrong UUID"
BTRFS_SUPER="$(btrfs inspect-internal dump-super "$BUILD_DIR/root.img")" \
    || die "could not read root.img"
grep -q "$ROOT_UUID" <<<"$BTRFS_SUPER" || die "root.img has the wrong UUID"
BTRFS_TREE="$(btrfs inspect-internal dump-tree -t 5 "$BUILD_DIR/root.img" 2>/dev/null)" \
    || die "could not read the root.img directory tree"
for subvol in nixos home; do
    grep -q "name: $subvol\b" <<<"$BTRFS_TREE" || die "root.img is missing subvolume $subvol"
done

debugfs -R 'cat /grub/grub.cfg' "$BUILD_DIR/boot.img" > "$BUILD_DIR/grub.cfg" 2>/dev/null \
    || die "GRUB did not write /grub/grub.cfg"
grep -q 'menuentry ' "$BUILD_DIR/grub.cfg" || die "GRUB has no menu entries"
grep -Eq 'linux .*/kernels/' "$BUILD_DIR/grub.cfg" || die "GRUB has no copied kernel entry"
grep -Eq 'initrd .*/kernels/' "$BUILD_DIR/grub.cfg" || die "GRUB has no copied initrd entry"
grep -Eq 'root=(UUID=[^ ]+|fstab)' "$BUILD_DIR/grub.cfg" || die "GRUB has no usable root selector"
grep -q 'Configuration 1' "$BUILD_DIR/grub.cfg" || die "GRUB has no initial generation entry"
grep -q 'rootwait' "$BUILD_DIR/grub.cfg" || die "GRUB is missing rootwait"
grep -q 'idle=nop' "$BUILD_DIR/grub.cfg" || die "GRUB is missing gravity kernel parameters"
if grep -q '/gravity/Image\|/gravity/initrd' "$BUILD_DIR/grub.cfg"; then
    die "the old custom boot hook is still present"
fi

[[ -s "$ESP_DIR/m1n1/boot.bin" ]] || die "ESP stage2 is missing"
python3 - "$ESP_DIR" <<'PYEOF'
import os, sys
root = sys.argv[1]
files = {os.path.relpath(os.path.join(base, name), root)
         for base, dirs, names in os.walk(root) for name in names}
required = {"EFI/BOOT/BOOTAA64.EFI", "m1n1/boot.bin"}
if not required <= files:
    raise SystemExit(f"ESP is missing required files {sorted(required - files)}: {sorted(files)}")
print("ESP files:", *sorted(files), sep="\n  ")
PYEOF

log "Writing catalog and ZIP"
python3 - "$BUILD_DIR" "$ZIP_NAME" "$ESP_PART_BYTES" "$BOOT_PART_BYTES" "$ROOT_PART_BYTES" "$ESP_VOLUME_ID" <<'PYEOF'
import json, os, sys, zipfile
build_dir, zip_name, esp_bytes, boot_bytes, root_bytes, esp_volume_id = sys.argv[1:7]
entry = {
    "name": "NixOS Gravity j773g (" + zip_name[len("nixos-gravity-j773g-") : -4] + ")",
    "default_os_name": "NixOS",
    "boot_object": "m1n1.bin",
    "next_object": "m1n1/boot.bin",
    "package": zip_name,
    "supported_fw": ["26.6.2"],
    "extras": [],
    "partitions": [
        {
            "name": "EFI", "type": "EFI", "size": f"{esp_bytes}B",
            "format": "fat", "volume_id": esp_volume_id,
            "copy_firmware": True, "copy_installer_data": True,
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
    members.append(rel_base + "/")
    for name in sorted(files):
        members.append(os.path.join(rel_base, name))
members += ["boot.img", "root.img"]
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
            force_zip64 = os.path.getsize(path) >= 0xFFFFFFFF
            with archive.open(info, "w", force_zip64=force_zip64) as output:
                with open(path, "rb") as source:
                    while True:
                        chunk = source.read(4 * 1024 * 1024)
                        if not chunk:
                            break
                        output.write(chunk)
print("ZIP written:", zip_name)
PYEOF

python3 - "$BUILD_DIR/$ZIP_NAME" <<'PYEOF'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1]) as archive:
    bad = archive.testzip()
    if bad is not None:
        raise SystemExit(f"corrupt ZIP member: {bad}")
    names = set(archive.namelist())
    for required in ["boot.img", "root.img", "esp/m1n1/boot.bin"]:
        if required not in names:
            raise SystemExit(f"ZIP is missing {required}")
    if any(name.startswith("esp/EFI/fedora/") for name in names):
        raise SystemExit("the old pinned Fedora ESP files are still present")
print("ZIP integrity and required members verified")
PYEOF

# Publish only after the candidate has passed its own integrity checks.
mkdir -p "$REPO_DIR/os"
ln -f "$BUILD_DIR/$ZIP_NAME" "$REPO_DIR/os/$ZIP_NAME"
(cd "$BUILD_DIR" && sha256sum "$ZIP_NAME") > "$BUILD_DIR/$ZIP_NAME.sha256"
cp "$BUILD_DIR/$ZIP_NAME.sha256" "$REPO_DIR/os/$ZIP_NAME.sha256"

log "Build complete"
printf 'zip:      %s\n' "$BUILD_DIR/$ZIP_NAME"
printf 'catalog:  %s\n' "$BUILD_DIR/os_list-nixos.json"
printf 'sha256:   %s\n' "$BUILD_DIR/$ZIP_NAME.sha256"
