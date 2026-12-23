#!/usr/bin/env python3
"""Behavioral checks for Gravity installer artifacts and restored images."""

import argparse
from collections import deque
import hashlib
import json
import os
import re
import stat
import subprocess
import sys
import zipfile
import zlib


class CheckError(Exception):
    pass


EXPECTED_PARTITION_SIZES = {
    "EFI": 524288000,
    "Boot": 1073741824,
    "Root": 13515096064,
}


def require(condition, message):
    if not condition:
        raise CheckError(message)


def load_json(path):
    try:
        with open(path, encoding="utf-8") as handle:
            return json.load(handle)
    except (OSError, json.JSONDecodeError) as error:
        raise CheckError(f"could not read JSON {path}: {error}") from error


def safe_zip_name(name):
    require(bool(name), "ZIP contains an empty member name")
    require(not name.startswith("/"), f"ZIP contains an absolute member: {name}")
    require("\\" not in name, f"ZIP contains a backslash in member: {name}")
    pure = name[:-1] if name.endswith("/") else name
    require(bool(pure), f"ZIP contains an invalid member: {name}")
    require(
        all(part not in ("", ".", "..") for part in pure.split("/")),
        f"ZIP contains an unsafe path: {name}",
    )


def partition_size(partition):
    value = partition.get("size")
    require(isinstance(value, str) and value.endswith("B"), f"invalid partition size: {value!r}")
    try:
        size = int(value[:-1])
    except ValueError as error:
        raise CheckError(f"invalid partition size: {value!r}") from error
    require(size > 0 and size % (1024 * 1024) == 0,
            f"partition size is not positive and 1 MiB-aligned: {value}")
    return size


def check_stage1(repo, boot_object):
    stage1 = os.path.join(repo, "boot", boot_object)
    sidecar = stage1 + ".sha256"
    require(os.path.isfile(stage1), f"stage1 is missing: {stage1}")
    require(os.path.isfile(sidecar), f"stage1 checksum is missing: {sidecar}")
    digest = hashlib.sha256()
    with open(stage1, "rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    try:
        with open(sidecar, encoding="utf-8") as handle:
            lines = handle.read().splitlines()
    except OSError as error:
        raise CheckError(f"could not read {sidecar}: {error}") from error
    require(len(lines) == 1, f"stage1 sidecar must contain exactly one line: {sidecar}")
    fields = lines[0].split()
    require(bool(fields), f"empty stage1 sidecar: {sidecar}")
    require(len(fields) == 2, f"stage1 sidecar must contain a hash and filename: {lines[0]!r}")
    require(re.fullmatch(r"[0-9a-fA-F]{64}", fields[0]) is not None, "invalid stage1 SHA-256")
    filename = fields[1][1:] if fields[1].startswith("*") else fields[1]
    require(filename == os.path.basename(boot_object), "stage1 sidecar names another file")
    require(digest.hexdigest().lower() == fields[0].lower(), "stage1 does not match its sidecar")


def local_esp_files(root):
    result = {}
    for base, dirs, files in os.walk(root, followlinks=False):
        for directory in dirs:
            path = os.path.join(base, directory)
            require(not os.path.islink(path), f"ESP contains a directory symlink: {path}")
        for name in files:
            path = os.path.join(base, name)
            mode = os.lstat(path).st_mode
            require(stat.S_ISREG(mode), f"ESP member is not a regular file: {path}")
            relative = os.path.relpath(path, root)
            result[relative] = path
    return result


def file_crc32(path):
    crc = 0
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(4 * 1024 * 1024), b""):
            crc = zlib.crc32(chunk, crc)
    return crc & 0xFFFFFFFF


def check_esp_archive(archive, build):
    local = local_esp_files(os.path.join(build, "esp"))
    archived = {
        info.filename[len("esp/") :]: info
        for info in archive.infolist()
        if info.filename.startswith("esp/") and not info.is_dir()
    }
    require(set(local) == set(archived), "ZIP ESP file set differs from build/esp")
    for relative, path in sorted(local.items()):
        info = archived[relative]
        local_hash = hashlib.sha256()
        with open(path, "rb") as handle:
            for chunk in iter(lambda: handle.read(1024 * 1024), b""):
                local_hash.update(chunk)
        archived_hash = hashlib.sha256()
        with archive.open(info, "r") as handle:
            for chunk in iter(lambda: handle.read(1024 * 1024), b""):
                archived_hash.update(chunk)
        require(local_hash.digest() == archived_hash.digest(), f"ZIP ESP member differs: esp/{relative}")
    require("EFI/BOOT/BOOTAA64.EFI" in local, "removable GRUB EFI binary is missing")
    require("m1n1/boot.bin" in local, "m1n1 stage2 payload is missing")


def check_archive(zip_path, catalog_path, build, repo, esp_volume_id):
    catalog = load_json(catalog_path)
    require(isinstance(catalog, dict), "catalog top level must be an object")
    require(isinstance(catalog.get("os_list"), list) and len(catalog["os_list"]) == 1,
            "catalog must contain exactly one OS entry")
    entry = catalog["os_list"][0]
    require(isinstance(entry, dict), "catalog OS entry must be an object")
    package = entry.get("package")
    require(isinstance(package, str) and package == os.path.basename(zip_path),
            f"catalog package {package!r} does not match ZIP {os.path.basename(zip_path)!r}")
    require(package.startswith("nixos-gravity-j773g-") and package.endswith(".zip"),
            f"unexpected package name: {package}")
    stamp = package[len("nixos-gravity-j773g-") : -4]
    require(entry.get("name") == f"NixOS Gravity j773g ({stamp})", "catalog name and package timestamp differ")
    require(entry.get("default_os_name") == "NixOS", "unexpected default OS name")
    require(entry.get("boot_object") == "m1n1.bin", "unexpected stage1 object")
    require(entry.get("next_object") == "m1n1/boot.bin", "unexpected ESP next object")
    require(entry.get("supported_boards") == ["j773g"], "catalog must target only j773g")
    require(entry.get("supported_fw") == ["26.6.2"], "unexpected firmware qualification")
    partitions = entry.get("partitions")
    require(isinstance(partitions, list) and all(isinstance(p, dict) for p in partitions),
            "catalog partitions must be objects")
    require([p.get("name") for p in partitions] == ["EFI", "Boot", "Root"],
            "catalog must contain EFI, Boot, and Root in order")
    efi, boot, root = partitions
    require(efi.get("type") == "EFI" and efi.get("format") == "fat", "EFI must be FAT")
    require(efi.get("source") == "esp", "EFI source must be the esp directory")
    require(efi.get("copy_firmware") is True and efi.get("copy_installer_data") is True,
            "EFI firmware/installer copying must remain enabled")
    require(efi.get("volume_id") == esp_volume_id, "ESP volume ID differs from image/uuids.nix")
    require(boot.get("type") == "Linux" and boot.get("image") == "boot.img", "invalid Boot partition")
    require(root.get("type") == "Linux" and root.get("image") == "root.img", "invalid Root partition")
    require(root.get("expand") is True, "Root must remain expandable")
    require(sum(p.get("expand") is True for p in partitions) <= 1, "more than one partition is expandable")
    for name, partition in (("EFI", efi), ("Boot", boot), ("Root", root)):
        require(partition_size(partition) == EXPECTED_PARTITION_SIZES[name],
                f"unexpected {name} partition geometry: {partition.get('size')}")
    check_stage1(repo, entry["boot_object"])

    try:
        with zipfile.ZipFile(zip_path) as archive:
            bad = archive.testzip()
            require(bad is None, f"ZIP CRC failure in {bad}")
            infos = archive.infolist()
            names = [info.filename for info in infos]
            require(len(names) == len(set(names)), "ZIP contains duplicate member names")
            for info in infos:
                safe_zip_name(info.filename)
                require(not (info.flag_bits & 0x1), f"ZIP member is encrypted: {info.filename}")
                require(info.compress_type in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED),
                        f"ZIP member uses an unsupported compression method: {info.filename}")
                mode = (info.external_attr >> 16) & 0xFFFF
                file_type = stat.S_IFMT(mode)
                require(not stat.S_ISLNK(mode), f"ZIP member is a symlink: {info.filename}")
                if info.is_dir():
                    require(file_type in (0, stat.S_IFDIR),
                            f"ZIP directory has an invalid type: {info.filename}")
                else:
                    require(file_type in (0, stat.S_IFREG),
                            f"ZIP file member is not a regular file: {info.filename}")
            name_set = set(names)
            required = {"boot.img", "root.img", "esp/m1n1/boot.bin", "esp/EFI/BOOT/BOOTAA64.EFI"}
            require(required <= name_set, f"ZIP is missing members: {sorted(required - name_set)}")
            require("esp.img" not in name_set and "gravity.icns" not in name_set,
                    "ZIP contains obsolete top-level artifacts")
            require(not any(name.startswith("esp/EFI/fedora/") for name in names),
                    "ZIP contains pinned Fedora ESP files")
            require(not any(name.startswith("assets/") for name in names), "ZIP contains old assets")
            require("esp/" + entry["next_object"] in name_set, "next_object is absent from the ESP")
            sizes = {info.filename: info.file_size for info in infos}
            require(sizes["boot.img"] == partition_size(boot), "boot.img size differs from catalog")
            require(sizes["root.img"] == partition_size(root), "root.img size differs from catalog")
            for image in ("boot.img", "root.img"):
                local_image = os.path.join(build, image)
                require(os.path.isfile(local_image), f"local image is missing: {local_image}")
                require(os.path.getsize(local_image) == sizes[image],
                        f"local {image} size differs from the ZIP/catalog")
                require(archive.getinfo(image).CRC == file_crc32(local_image),
                        f"ZIP {image} differs from the local built image")
            check_esp_archive(archive, build)
    except (OSError, zipfile.BadZipFile, RuntimeError) as error:
        raise CheckError(f"could not inspect ZIP {zip_path}: {error}") from error
    print("ZIP, catalog, stage1, ESP, and member checks: OK")


def file_sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(4 * 1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def debugfs_cat(image, member):
    result = subprocess.run(
        ["debugfs", "-R", f"cat {member}", image],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        check=False,
    )
    require(result.returncode == 0,
            f"debugfs could not read {member}: {result.stderr.decode(errors='replace').strip()}")
    require(bool(result.stdout), f"debugfs returned an empty payload for {member}")
    return result.stdout


def grub_menuentries(text):
    """Extract balanced menuentry blocks, including entries inside submenus."""
    lines = text.splitlines()
    entries = []
    index = 0
    while index < len(lines):
        line = lines[index]
        if line.lstrip().startswith("#") or re.match(r"^\s*menuentry\s+", line) is None:
            index += 1
            continue
        require("{" in line, f"GRUB menuentry has no opening brace: {line}")
        depth = 0
        block = []
        for end in range(index, len(lines)):
            current = lines[end]
            block.append(current)
            depth += current.count("{") - current.count("}")
            require(depth >= 0, f"GRUB menuentry has unbalanced braces: {line}")
            if end > index and depth == 0:
                entries.append("\n".join(block))
                index = end + 1
                break
        else:
            raise CheckError(f"GRUB menuentry has no closing brace: {line}")
    return entries


def check_grub(path, boot_image, paths_path, root_uuid, boot_uuid):
    try:
        with open(path, encoding="utf-8") as handle:
            text = handle.read()
    except OSError as error:
        raise CheckError(f"could not read GRUB config {path}: {error}") from error
    paths = load_json(paths_path)
    require(isinstance(paths, dict), "GRUB paths must be a JSON object")
    for key in ("toplevel", "kernel", "initrd"):
        require(isinstance(paths.get(key), str) and paths[key].startswith("/nix/store/"),
                f"invalid evaluated {key} path: {paths.get(key)!r}")
    entries = grub_menuentries(text)
    require(bool(entries), "GRUB has no menu entry")
    require(any("Configuration 1" in entry for entry in entries),
            "GRUB has no initial generation entry")
    expected_kernel = os.path.basename(paths["kernel"]) + "-Image"
    expected_initrd = os.path.basename(paths["initrd"]) + "-initrd"

    for entry in entries:
        active = "\n".join(line for line in entry.splitlines() if not line.lstrip().startswith("#"))
        search_uuids = re.findall(r"(?m)^\s*search\s+.*?--fs-uuid\s+(\S+)", active)
        require(bool(search_uuids) and set(search_uuids) == {boot_uuid},
                f"GRUB entry does not select Boot UUID {boot_uuid}: {search_uuids}")
        root_tokens = re.findall(r"(?:^|\s)root=([^\s]+)(?=\s|$)", active)
        require(bool(root_tokens), "GRUB entry has no root selector")
        for token in root_tokens:
            require(token == "fstab" or token == "UUID=" + root_uuid,
                    f"GRUB entry selects the wrong root: {token}")
            # root=fstab is checked against the actual restored fstab in both modes.
        require(re.search(r"(?:^|\s)rootwait(?=\s|$)", active) is not None,
                "GRUB entry is missing rootwait")
        require(re.search(r"(?:^|\s)idle=nop(?=\s|$)", active) is not None,
                "GRUB entry is missing Gravity kernel parameters")
        require("/gravity/Image" not in active and "/gravity/initrd" not in active,
                "old custom boot paths remain in a GRUB entry")

        linux_lines = re.findall(r"(?m)^\s*linux\s+([^\n]+)", active)
        initrd_lines = re.findall(r"(?m)^\s*initrd\s+([^\n]+)", active)
        require(bool(linux_lines) and bool(initrd_lines),
                "GRUB entry has no copied kernel/initrd")
        for line in linux_lines:
            match = re.search(r"\(\$drive1\)/+kernels/([^\s]+)", line)
            require(match is not None and match.group(1) == expected_kernel,
                    f"GRUB kernel does not match the evaluated kernel: {line}")
            require(re.search(r"(?:^|\s)init=" + re.escape(paths["toplevel"]) + r"/init(?=\s|$)", line) is not None,
                    f"GRUB init does not match the evaluated toplevel: {line}")
        for line in initrd_lines:
            match = re.search(r"\(\$drive1\)/+kernels/([^\s]+)", line)
            require(match is not None and match.group(1) == expected_initrd,
                    f"GRUB initrd does not match the evaluated initrd: {line}")

    kernel_payload = debugfs_cat(boot_image, "/kernels/" + expected_kernel)
    require(hashlib.sha256(kernel_payload).hexdigest() == file_sha256(paths["kernel"] + "/Image"),
            "Boot image kernel differs from the evaluated kernel payload")
    initrd_payload = debugfs_cat(boot_image, "/kernels/" + expected_initrd)
    require(hashlib.sha256(initrd_payload).hexdigest() == file_sha256(paths["initrd"] + "/initrd"),
            "Boot image initrd differs from the evaluated initrd payload")
    print("GRUB UUID, generation, and payload checks: OK")


def check_root_tree(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as handle:
            text = handle.read()
    except OSError as error:
        raise CheckError(f"could not read root tree dump {path}: {error}") from error
    for name in ("linux-gravity", "mesa-gravity", "beatdropd", "m1n1", "gravity-firmware"):
        require(name in text, f"root image lacks {name}")
    print("Root image package identities: OK")


def regular_files(root):
    result = []
    for base, dirs, files in os.walk(root, followlinks=False):
        for name in files:
            path = os.path.join(base, name)
            try:
                mode = os.lstat(path).st_mode
            except OSError as error:
                raise CheckError(f"could not inspect restored file {path}: {error}") from error
            if stat.S_ISREG(mode):
                result.append(path)
    return result


def check_package_file(files, store, fragment, predicate, description, executable=False):
    matches = []
    for path in files:
        relative = os.path.relpath(path, store)
        first = relative.split(os.sep)[0]
        if fragment in first and predicate(relative, first):
            matches.append(path)
    require(bool(matches), f"restored /nix lacks {description}")
    path = sorted(matches)[0]
    try:
        size = os.path.getsize(path)
        with open(path, "rb") as handle:
            prefix = handle.read(4)
    except OSError as error:
        raise CheckError(f"could not inspect restored {description} {path}: {error}") from error
    require(size > 0, f"restored {description} is empty: {path}")
    if executable:
        require(prefix == b"\x7fELF" or prefix.startswith(b"#!"),
                f"restored {description} is neither an ELF binary nor a script: {path}")


def parse_fstab(text):
    entries = []
    for line in text.splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        fields = line.split()
        if len(fields) >= 4:
            entries.append(fields)
    return entries


def device_matches(actual, uuid):
    return actual in (f"/dev/disk/by-uuid/{uuid}", f"UUID={uuid}")


def fstab_matches(text, root_uuid, boot_uuid, esp_uuid):
    if "/run/media" in text:
        return False
    entries = parse_fstab(text)
    expected = [
        ("/", root_uuid, "btrfs", "subvol=nixos"),
        ("/boot", boot_uuid, "ext4", None),
        ("/boot/efi", esp_uuid, "vfat", None),
        ("/home", root_uuid, "btrfs", "subvol=home"),
    ]
    for mount, uuid, fs_type, option in expected:
        matches = [fields for fields in entries if fields[1] == mount]
        if len(matches) != 1:
            return False
        fields = matches[0]
        if not device_matches(fields[0], uuid) or fields[2] != fs_type:
            return False
        options = fields[3].split(",")
        if option is not None and option not in options:
            return False
    return True


def resolve_restored_path(root, path):
    """Resolve a path without ever following a link into the host root."""
    root = os.path.abspath(root)
    path = os.path.abspath(path)
    require(os.path.commonpath([root, path]) == root, f"path is outside restored root: {path}")
    pending = deque(os.path.relpath(path, root).split(os.sep))
    current = root
    links = 0
    while pending:
        part = pending.popleft()
        if part in ("", "."):
            continue
        if part == "..":
            current = os.path.dirname(current)
        else:
            current = os.path.join(current, part)
        current = os.path.normpath(current)
        require(os.path.commonpath([root, current]) == root,
                f"restored path escapes its root: {current}")
        if os.path.islink(current):
            links += 1
            require(links <= 40, f"too many symlinks while resolving {path}")
            target = os.readlink(current)
            if os.path.isabs(target):
                current = root
                pending = deque(target.strip("/").split("/")) + pending
            else:
                current = os.path.dirname(current)
                pending = deque(target.split("/")) + pending
    return current


def check_source_tree(root, path):
    """Return a source directory only after rejecting unsafe path components."""
    root = os.path.abspath(root)
    path = os.path.abspath(path)
    require(os.path.commonpath([root, path]) == root,
            f"source path is outside restored root: {path}")
    require(not os.path.islink(root) and os.path.isdir(root),
            f"restored root is missing or is a symlink: {root}")
    current = root
    for part in os.path.relpath(path, root).split(os.sep):
        if part in ("", "."):
            continue
        current = os.path.join(current, part)
        require(os.path.commonpath([root, current]) == root,
                f"source path escapes its root: {current}")
        require(not os.path.islink(current),
                f"restored source path contains a symlink: {current}")
    require(os.path.isdir(path) and not os.path.islink(path),
            f"restored source directory is missing or is a symlink: {path}")
    for base, dirs, files in os.walk(path, followlinks=False):
        for name in dirs + files:
            member = os.path.join(base, name)
            mode = os.lstat(member).st_mode
            require(not stat.S_ISLNK(mode),
                    f"restored source tree contains a symlink: {member}")
            if name in dirs:
                require(stat.S_ISDIR(mode),
                        f"restored source directory has an invalid type: {member}")
            else:
                require(stat.S_ISREG(mode),
                        f"restored source file is not regular: {member}")
    return path


def check_fstab(root, fstab_path, root_uuid, boot_uuid, esp_uuid):
    require(os.path.isdir(root) and not os.path.islink(root),
            f"restored root is missing or is a symlink: {root}")
    require(os.path.lexists(fstab_path), f"actual restored /etc/fstab is missing: {fstab_path}")
    resolved_fstab = resolve_restored_path(root, fstab_path)
    try:
        with open(resolved_fstab, encoding="utf-8") as handle:
            fstab_text = handle.read()
    except (OSError, UnicodeError) as error:
        raise CheckError(f"could not read actual restored fstab {resolved_fstab}: {error}") from error
    require(fstab_matches(fstab_text, root_uuid, boot_uuid, esp_uuid),
            f"actual restored /etc/fstab is invalid: {resolved_fstab}")


def check_deep(store, root, fstab_path, root_uuid, boot_uuid, esp_uuid):
    require(os.path.isdir(root) and not os.path.islink(root),
            f"restored root is missing or is a symlink: {root}")
    require(os.path.isdir(store) and not os.path.islink(store),
            f"restored /nix/store is missing or is a symlink: {store}")
    files = regular_files(store)
    check_package_file(files, store, "linux-gravity-", lambda rel, first: rel.endswith("/Image"),
                       "Gravity kernel Image")
    check_package_file(
        files, store, "linux-gravity-",
        lambda rel, first: "modules" in first and "/lib/modules/" in rel and rel.endswith("/modules.dep"),
        "Gravity kernel module dependencies",
    )
    check_package_file(files, store, "m1n1-boot.bin", lambda rel, first: rel.endswith("-m1n1-boot.bin"),
                       "m1n1 boot payload")
    check_package_file(files, store, "gravity-firmware-", lambda rel, first: rel.endswith("/bin/gravity-fwextract"),
                       "Gravity firmware loader", executable=True)
    check_package_file(files, store, "beatdropd-", lambda rel, first: rel.endswith("/bin/beatdropd"),
                       "beatdropd binary", executable=True)
    check_package_file(
        files, store, "mesa-gravity-",
        lambda rel, first: os.path.basename(rel).startswith("libGLX_mesa.so") and "/lib/" in rel,
        "Gravity Mesa GLX library",
    )
    check_fstab(root, fstab_path, root_uuid, boot_uuid, esp_uuid)
    print("DEEP actual-fstab and package binary checks: OK")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    subparsers = parser.add_subparsers(dest="command", required=True)

    archive_parser = subparsers.add_parser("archive")
    archive_parser.add_argument("--zip", required=True)
    archive_parser.add_argument("--catalog", required=True)
    archive_parser.add_argument("--build", required=True)
    archive_parser.add_argument("--repo", required=True)
    archive_parser.add_argument("--esp-volume-id", required=True)

    grub_parser = subparsers.add_parser("grub")
    grub_parser.add_argument("--config", required=True)
    grub_parser.add_argument("--boot-image", required=True)
    grub_parser.add_argument("--paths", required=True)
    grub_parser.add_argument("--root-uuid", required=True)
    grub_parser.add_argument("--boot-uuid", required=True)

    tree_parser = subparsers.add_parser("root-tree")
    tree_parser.add_argument("--dump", required=True)

    source_parser = subparsers.add_parser("source-tree")
    source_parser.add_argument("--root", required=True)
    source_parser.add_argument("--path", required=True)

    resolve_parser = subparsers.add_parser("resolve")
    resolve_parser.add_argument("--root", required=True)
    resolve_parser.add_argument("--path", required=True)

    fstab_parser = subparsers.add_parser("fstab")
    fstab_parser.add_argument("--root", required=True)
    fstab_parser.add_argument("--fstab", required=True)
    fstab_parser.add_argument("--root-uuid", required=True)
    fstab_parser.add_argument("--boot-uuid", required=True)
    fstab_parser.add_argument("--esp-uuid", required=True)

    deep_parser = subparsers.add_parser("deep")
    deep_parser.add_argument("--store", required=True)
    deep_parser.add_argument("--root", required=True)
    deep_parser.add_argument("--fstab", required=True)
    deep_parser.add_argument("--root-uuid", required=True)
    deep_parser.add_argument("--boot-uuid", required=True)
    deep_parser.add_argument("--esp-uuid", required=True)

    args = parser.parse_args()
    try:
        if args.command == "archive":
            check_archive(args.zip, args.catalog, args.build, args.repo, args.esp_volume_id)
        elif args.command == "grub":
            check_grub(args.config, args.boot_image, args.paths, args.root_uuid, args.boot_uuid)
        elif args.command == "root-tree":
            check_root_tree(args.dump)
        elif args.command == "source-tree":
            print(check_source_tree(args.root, args.path))
        elif args.command == "resolve":
            print(resolve_restored_path(args.root, args.path))
        elif args.command == "fstab":
            check_fstab(args.root, args.fstab, args.root_uuid, args.boot_uuid, args.esp_uuid)
        elif args.command == "deep":
            check_deep(args.store, args.root, args.fstab, args.root_uuid, args.boot_uuid, args.esp_uuid)
    except CheckError as error:
        print(f"FAIL: {error}", file=sys.stderr)
        return 1
    except (OSError, ValueError, IndexError, AttributeError, TypeError) as error:
        print(f"FAIL: invalid artifact input: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
