#!/usr/bin/env bash
# Evaluates the platform and image modules outside the flake: the flake only
# sees git-tracked files and the kernel assets are deliberately gitignored, so
# the evaluation runs against the nixpkgs and Firn revisions pinned in
# flake.lock and a temporary view carrying the external reference assets.
#
# Usage: GRAVITY_IMAGE_INPUTS=/path/to/reference-inputs bash test/evaluate.sh
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_DIR="$(dirname -- "$SCRIPT_DIR")"

log() { printf '\033[1;36m==> %s\033[0m\n' "$*"; }
die() { printf '\033[1;31mERROR: %s\033[0m\n' "$*" >&2; exit 1; }

INPUT_DIR="${GRAVITY_IMAGE_INPUTS:-}"
[[ -n "$INPUT_DIR" ]] || die "set GRAVITY_IMAGE_INPUTS to the external reference-input directory"
INPUT_DIR="$(cd -- "$INPUT_DIR" && pwd -P)" || die "could not resolve GRAVITY_IMAGE_INPUTS"
[[ -d "$INPUT_DIR/assets" ]] || die "missing $INPUT_DIR/assets; see gravity-image/README.md"

# default.nix reads its assets relative to itself. Give the evaluator a
# temporary text-only layout instead of copying binaries into the worktree.
EVAL_DIR="$(mktemp -d)"
trap 'rm -rf "$EVAL_DIR"' EXIT
for item in default.nix installer-configuration.nix build-toplevel.nix \
    gnome-initial-setup.nix gdm-initial-setup-session-path.patch uuids.nix; do
    cp "$REPO_DIR/$item" "$EVAL_DIR/$item"
done
cp -R "$REPO_DIR/test" "$EVAL_DIR/test"
mkdir -p "$EVAL_DIR/modules"
cp -aL "$REPO_DIR/modules/firmware" "$EVAL_DIR/modules/"
cp -aL "$REPO_DIR/modules/audio" "$EVAL_DIR/modules/"
cp -aL "$REPO_DIR/pkgs" "$EVAL_DIR/"
ln -s "$INPUT_DIR/assets" "$EVAL_DIR/assets"

# Read a flake input's locked revision out of flake.lock.
read_lock_rev() {
    python3 - "$REPO_DIR/flake.lock" "$1" <<'PYEOF'
import json, sys
lock, input_name = sys.argv[1], sys.argv[2]
root = json.load(open(lock))
node = root["nodes"][root["root"]]["inputs"][input_name]
print(root["nodes"][node]["locked"]["rev"])
PYEOF
}

NIXPKGS_REV="$(read_lock_rev nixpkgs)" || die "could not read nixpkgs from flake.lock"
FIRN_REV="$(read_lock_rev firn)" || die "could not read firn from flake.lock"

log "Resolving the pinned nixpkgs ($NIXPKGS_REV)"
NIXPKGS_PATH="$(nix --extra-experimental-features 'nix-command flakes' flake metadata --json "github:NixOS/nixpkgs/$NIXPKGS_REV" \
    | python3 -c 'import json, sys; print(json.load(sys.stdin)["path"])')" \
    || die "could not resolve the pinned nixpkgs revision (network?)"

log "Resolving the pinned Firn ($FIRN_REV)"
FIRN_PATH="$(nix --extra-experimental-features 'nix-command flakes' flake metadata --json "github:Youwes09/Firn/$FIRN_REV" \
    | python3 -c 'import json, sys; print(json.load(sys.stdin)["path"])')" \
    || die "could not resolve the pinned Firn revision (network?)"

log "Evaluating the platform and image modules"
nix-instantiate --eval --strict --show-trace \
    --argstr nixpkgsPath "$NIXPKGS_PATH" --argstr firnPath "$FIRN_PATH" \
    "$EVAL_DIR/test/module-eval.nix"
