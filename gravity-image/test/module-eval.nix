# Evaluates the platform and image modules against the nixpkgs and Firn
# revisions pinned in flake.lock and asserts the facts that must hold for every
# consumer. Run it through test/evaluate.sh; the flake cannot do this itself
# because it only sees git-tracked files and the kernel assets are deliberately
# gitignored.
{
  nixpkgsPath,
  firnPath,
}:
let
  lib = import (nixpkgsPath + "/lib");

  # Mirror the overlay the flake wrapper applies, so the test covers the
  # exact path a consumer takes.
  gravityOverlay = final: prev: {
    mesa = final.callPackage (firnPath + "/pkgs/mesa") {
      inherit (prev) mesa;
    };
  };

  eval = import (nixpkgsPath + "/nixos/lib/eval-config.nix") {
    system = "aarch64-linux";
    modules = [
      ../default.nix
      {
        nixpkgs.overlays = [ gravityOverlay ];
        fileSystems."/" = {
          device = "/dev/disk/by-label/gravity-root";
          fsType = "btrfs";
        };
        boot = {
          loader = {
            grub.enable = false;
            systemd-boot.enable = false;
          };
          initrd.systemd.emergencyAccess = false;
        };
        system.stateVersion = "26.05";
      }
    ];
  };
  cfg = eval.config;

  # Evaluate the actual image configuration too. Its own filesystem and
  # bootloader declarations are intentional, so it needs a separate eval from
  # the platform-only stub above.
  imageEval = import (nixpkgsPath + "/nixos/lib/eval-config.nix") {
    system = "aarch64-linux";
    modules = [
      ../default.nix
      {
        nixpkgs.overlays = [ gravityOverlay ];
      }
      ../installer-configuration.nix
    ];
  };
  imageCfg = imageEval.config;
  imageToplevelDrvPath = imageCfg.system.build.toplevel.drvPath;
  imagePamArgs =
    phase:
    lib.attrByPath
      [
        "security"
        "pam"
        "services"
        "gdm-launch-environment"
        "rules"
        phase
        "gdm-user"
        "args"
      ]
      [ ]
      imageCfg;
  imagePamText = imageCfg.security.pam.services.gdm-launch-environment.text;
  imageVendorConf = imageCfg.environment.etc."gnome-initial-setup/vendor.conf".text;
  imagePkgs = import nixpkgsPath {
    system = "aarch64-linux";
    overlays = imageEval.config.nixpkgs.overlays;
  };
  imageAccountServiceFlags = imagePkgs.accountsservice.mesonFlags;

  # Force the whole system closure evaluation, the Gravity Mesa overlay
  # included, so a broken composition fails here and not on a real machine.
  toplevelDrvPath = cfg.system.build.toplevel.drvPath;
  mesaDrvPath =
    (import nixpkgsPath {
      system = "aarch64-linux";
      overlays = [ gravityOverlay ];
    }).mesa.drvPath;

  checks = {
    # Keep the reference kernel release pinned during the firmware-only change.
    kernel-release =
      cfg.boot.kernelPackages.kernel.modDirVersion == "7.3.0-544.gravity.fc44.aarch64+16k";
    kernel-params =
      lib.lists.sublist 0 3 cfg.boot.kernelParams == [
        "rootwait"
        "idle=nop"
        "arm64.nowfxt"
      ];
    kernel-16k-pages = cfg.boot.kernelPackages.kernel.config.isYes "ARM64_16K_PAGES";
    device-tree-disabled = !cfg.hardware.deviceTree.enable;
    firmware-loader-enabled = cfg.hardware.gravity.firmware.loadFromEsp;
    firmware-update-disabled = !cfg.hardware.gravity.firmware.update.enable;
    firmware-loader-in-initrd =
      cfg.boot.initrd.systemd.services ? gravity-firmware
      && cfg.boot.initrd.systemd.services ? gravity-firmware-install;
    no-baked-firmware =
      !cfg.hardware.enableRedistributableFirmware
      && cfg.boot.initrd.extraFirmwarePaths == [ ];
    graphics-enabled = cfg.hardware.graphics.enable;
    audio-enabled = cfg.hardware.gravity.audio.enable;
    beatdropd-enabled =
      lib.any (p: lib.getName p == "beatdropd") cfg.systemd.packages;
    beatdropd-services-enabled =
      lib.elem "multi-user.target" cfg.systemd.services.beatdropd.wantedBy
      && lib.elem "pipewire.service" cfg.systemd.user.services.beatdropd-pipewire.wantedBy;
    toplevel-evaluates = lib.isString toplevelDrvPath && toplevelDrvPath != "";
    gravity-mesa-evaluates = lib.isString mesaDrvPath && mesaDrvPath != "";
  };

  imageChecks = {
    no-fixed-user = !(imageCfg.users.users ? user);
    mutable-users = imageCfg.users.mutableUsers;
    accounts-service-desktop-groups =
      builtins.elem "-Dextra_admin_groups=networkmanager,video,audio,input" imageAccountServiceFlags
      && builtins.elem "-Dadmin_group=wheel" imageAccountServiceFlags;
    initial-setup-user =
      imageCfg.users.users.gnome-initial-setup.isSystemUser
      && imageCfg.users.users.gnome-initial-setup.home == "/run/gdm/home/gnome-initial-setup";
    initial-setup-pam =
      lib.all
        (
          phase:
          let
            args = imagePamArgs phase;
          in
          builtins.elem "gdm:gnome-initial-setup" args
          && !builtins.elem "gdm" args
          && builtins.elem "audit" args
          && builtins.elem "quiet_success" args
        )
        [
          "auth"
          "account"
          "session"
        ];
    initial-setup-pam-rendered =
      lib.all
        (
          phase:
          let
            rules = lib.filter (line: lib.hasPrefix "${phase} " line && lib.hasInfix "pam_succeed_if.so" line) (
              lib.splitString "\n" imagePamText
            );
          in
          rules != [ ]
          && lib.all (
            line:
            lib.hasInfix "gdm:gnome-initial-setup" line
            && lib.hasInfix "audit" line
            && lib.hasInfix "quiet_success" line
            && !builtins.elem "gdm" (lib.splitString " " line)
          ) rules
        )
        [
          "auth"
          "account"
          "session"
        ];
    gdm-stamp-absent =
      !builtins.any (rule: lib.hasInfix "gdm.ran-initial-setup" rule) imageCfg.systemd.tmpfiles.rules;
    vendor-config-present = lib.hasAttr "gnome-initial-setup/vendor.conf" imageCfg.environment.etc;
    # The shipped configuration leaves imperative locale and timezone unset,
    # so language is skipped while keyboard, timezone, account and password
    # remain available to the user.
    vendor-policy =
      lib.isString imageVendorConf
      && lib.hasInfix "skip=software;language" imageVendorConf
      && !lib.hasInfix "timezone" imageVendorConf
      && !lib.hasInfix "existing_user_only" imageVendorConf;
    no-first-boot-expiry = !(imageCfg.systemd.services ? gravity-first-boot);
    image-toplevel-evaluates = lib.isString imageToplevelDrvPath && imageToplevelDrvPath != "";
  };

  allChecks = checks // imageChecks;
  failures = lib.filterAttrs (_: ok: !ok) allChecks;
in
if failures == { } then
  "module-eval: all ${toString (lib.length (lib.attrNames allChecks))} checks passed"
else
  throw "module-eval failed: ${lib.concatStringsSep ", " (lib.attrNames failures)}"
