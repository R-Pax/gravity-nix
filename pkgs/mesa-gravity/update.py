#!/usr/bin/env nix-shell
#!nix-shell -i python3 -p python3 rpmextract
"""Update mesa-gravity, mesa-fex-guest and gravity-flatpak-graphics together
to the Mesa commit that Gravity Linux's packages repository pins.

COPR deletes old builds some time after newer ones, so the RPMs have to
follow Gravity's Mesa updates. Prints the commit title when something changed.
"""

import base64
import datetime
import json
import pathlib
import re
import subprocess
import sys
import tempfile
import urllib.request

PACKAGES = "https://raw.githubusercontent.com/GravityLinux/packages/main"
COPR_API = "https://copr.fedorainfracloud.org/api_3"
COPR_RESULTS = "https://download.copr.fedorainfracloud.org/results"
OWNER, PROJECT, CHROOT = "adevwithanidea", "gravity", "fedora-44-aarch64"

here = pathlib.Path(__file__).parent
mesa_nix = here / "package.nix"
fex_guest_nix = here.parent / "mesa-fex-guest" / "package.nix"
flatpak_nix = here.parent / "gravity-flatpak-graphics" / "package.nix"


def get_json(url):
    with urllib.request.urlopen(url) as response:
        return json.load(response)


def attr(text, name):
    return re.search(rf'\b{name} = "([^"]*)";', text).group(1)


def to_sri(hex_hash):
    return "sha256-" + base64.b64encode(bytes.fromhex(hex_hash)).decode()


def prefetch_url(url):
    out = subprocess.run(
        ["nix-prefetch-url", "--print-path", "--name", "source.rpm", url],
        check=True,
        capture_output=True,
        text=True,
    ).stdout.split()
    sri = subprocess.run(
        ["nix", "hash", "convert", "--hash-algo", "sha256", "--to", "sri", out[0]],
        check=True,
        capture_output=True,
        text=True,
    ).stdout.strip()
    return sri, out[1]


def flatpak_rpm(mesa_rev):
    """The newest COPR gravity-flatpak-graphics RPM built from mesa_rev."""
    builds = get_json(
        f"{COPR_API}/build/list?ownername={OWNER}&projectname={PROJECT}&packagename=mesa&status=succeeded&limit=10"
    )["items"]
    for build in sorted(builds, key=lambda b: b["id"], reverse=True):
        if CHROOT not in build["chroots"]:
            continue
        built = get_json(
            f"{COPR_API}/build-chroot/built-packages?build_id={build['id']}&chrootname={CHROOT}"
        )["packages"]
        for package in built:
            if package["name"] != "gravity-flatpak-graphics":
                continue
            name = f"{package['name']}-{package['version']}-{package['release']}.{package['arch']}.rpm"
            url = f"{COPR_RESULTS}/{OWNER}/{PROJECT}/{CHROOT}/{build['id']:08d}-mesa/{name}"
            sri, path = prefetch_url(url)
            with tempfile.TemporaryDirectory() as tmp:
                subprocess.run(["rpmextract", path], cwd=tmp, check=True, capture_output=True)
                info = next(pathlib.Path(tmp).glob("var/lib/flatpak/extension/*/*/*/gravity-build.json"))
                if json.loads(info.read_text())["mesa_commit"] == mesa_rev:
                    return url, sri
    return None


def replace(path, pairs):
    text = path.read_text()
    for old, new in pairs:
        assert old in text, f"{old} not in {path}"
        text = text.replace(old, new)
    path.write_text(text)


def main():
    sources = get_json(f"{PACKAGES}/sources.json")
    mesa = mesa_nix.read_text()
    old_rev = attr(mesa, "rev")
    new_rev = sources["mesa"]["ref"]
    if old_rev == new_rev:
        return

    # Gravity pins the x86 RPM once COPR has built it from the new Mesa.
    fex_guest_pin = sources["gravity-x86-mesa"]
    if fex_guest_pin["ref"] != new_rev:
        print(f"waiting for Gravity to pin mesa-fex-guest for Mesa {new_rev}", file=sys.stderr)
        return
    fex_guest_url = fex_guest_pin["rpm"]
    fex_guest_sri = to_sri(get_json(f"{PACKAGES}/downloads.lock.json")[fex_guest_url])
    flatpak = flatpak_rpm(new_rev)
    if flatpak is None:
        print(f"waiting for COPR to build gravity-flatpak-graphics for Mesa {new_rev}", file=sys.stderr)
        return
    flatpak_url, flatpak_sri = flatpak

    prefetch = json.loads(
        subprocess.run(
            ["nix", "flake", "prefetch", "--json", f"github:GravityLinux/mesa/{new_rev}"],
            check=True,
            capture_output=True,
            text=True,
        ).stdout
    )
    source = pathlib.Path(prefetch["storePath"])
    date = get_json(f"https://api.github.com/repos/GravityLinux/mesa/commits/{new_rev}")
    old_version = attr(mesa, "version")
    new_version = "{}-unstable-{}".format(
        (source / "VERSION").read_text().strip(),
        datetime.datetime.fromisoformat(date["commit"]["committer"]["date"]).date(),
    )

    old_hash = re.search(rf'rev = "{old_rev}";\s*hash = "([^"]*)"', mesa).group(1)
    replace(
        mesa_nix,
        [
            (f'version = "{old_version}"', f'version = "{new_version}"'),
            (old_rev, new_rev),
            (old_hash, prefetch["hash"]),
        ],
    )
    subprocess.run(["python3", here / "update-wraps.py", source], check=True)

    fex_guest = fex_guest_nix.read_text()
    replace(
        fex_guest_nix,
        [
            (old_rev, new_rev),
            (attr(fex_guest, "url"), fex_guest_url),
            (attr(fex_guest, "hash"), fex_guest_sri),
        ],
    )

    flatpak_text = flatpak_nix.read_text()
    replace(
        flatpak_nix,
        [
            (old_rev, new_rev),
            (attr(flatpak_text, "url"), flatpak_url),
            (attr(flatpak_text, "hash"), flatpak_sri),
        ],
    )

    print(f"mesa-gravity: {old_version} -> {new_version}")


if __name__ == "__main__":
    main()
