# The Gravity platform module: everything a nixOS configuration on Gravity
# hardware needs, the prebuilt Gravity kernel, its vendor firmware and the
# boot settings for the Apple hardware. Import this instead of copying the
# platform parts into every configuration.
{ lib, pkgs, ... }:

let
  kernelRelease = "7.3.0-544.gravity.fc44.aarch64+16k";

  # Read the configuration of the prebuilt Gravity kernel.
  kernelConfigLines = lib.splitString "\n" (builtins.readFile ./assets/kernel.config);
  kernelConfigEntries = lib.concatMap (
    line:
    let
      enabled = builtins.match "CONFIG_([A-Za-z0-9_]+)=(.*)" line;
      disabled = builtins.match "# CONFIG_([A-Za-z0-9_]+) is not set" line;
    in
    if enabled != null then
      [
        {
          name = builtins.elemAt enabled 0;
          value = builtins.elemAt enabled 1;
        }
      ]
    else if disabled != null then
      [
        {
          name = builtins.elemAt disabled 0;
          value = "n";
        }
      ]
    else
      [ ]
  ) kernelConfigLines;
  kernelConfigValues = builtins.listToAttrs kernelConfigEntries;
  kernelConfig = rec {
    getValue = option: kernelConfigValues.${option} or "n";
    isSet = option: getValue option != "n";
    isYes = option: getValue option == "y";
    isNo = option: getValue option == "n";
    isModule = option: getValue option == "m";
    isEnabled = option: isYes option || isModule option;
  };

  # Use the existing M4-compatible Gravity kernel instead of the generic NixOS kernel.
  kernelBase = pkgs.stdenvNoCC.mkDerivation {
    pname = "gravity-m4-kernel";
    version = "7.3.0";
    outputs = [
      "out"
      "modules"
      "dev"
    ];
    dontUnpack = true;
    dontBuild = true;
    dontStrip = true;
    dontFixup = true;

    installPhase = ''
      mkdir -p "$out/lib/firmware"
      install -m 0644 ${./assets/vmlinuz} "$out/Image"
      mkdir -p "$modules/lib/modules/${kernelRelease}"
      cp -a ${./assets/modules}/. "$modules/lib/modules/${kernelRelease}/"
      test -s "$modules/lib/modules/${kernelRelease}/modules.dep"
      # Provide the directory expected by NixOS; no kernel headers are needed.
      mkdir -p "$dev/lib/modules/${kernelRelease}/build"
    '';

    passthru = {
      modDirVersion = kernelRelease;
      target = "Image";
      # Expose the original kernel configuration for NixOS compatibility.
      features = { };
      config = kernelConfig;
      configfile = ./assets/kernel.config;
    };

    meta.platforms = [ "aarch64-linux" ];
  };

  # Adapt the prebuilt kernel to the interface expected by NixOS.
  kernel = kernelBase // {
    inherit (pkgs) stdenv;
    isLTS = false;
    isZen = false;
    modDirVersion = kernelRelease;
    target = "Image";
    features = { };
    config = kernelConfig;
    configfile = ./assets/kernel.config;
    commonMakeFlags = [ ];
    kernelOlder = version: lib.versionOlder kernelBase.version version;
    kernelAtLeast = version: lib.versionAtLeast kernelBase.version version;
    override = _: kernel;
  };

  # Create the NixOS package set for this kernel.
  kernelPackages = pkgs.linuxKernel.packagesFor kernel;

in
{
  imports = [
    ./modules/firmware
    ./modules/audio
    ({ lib, pkgs, ... }: {
      options.hardware.gravity = {
        enable = lib.mkEnableOption "Gravity Linux hardware support";
        packages = lib.mkOption {
          type = lib.types.raw;
          default = import ./pkgs/scope.nix pkgs;
        };
      };
    })
  ];

  nixpkgs.hostPlatform = "aarch64-linux";

  # Reuse the working Gravity kernel and its modules.
  system.boot.loader = {
    kernelFile = "Image";
    initrdFile = "initrd";
  };

  boot = {
    inherit kernelPackages;
    kernelParams = [
      "rootwait"
      "idle=nop"
      "arm64.nowfxt"
    ];

    # Use the kernel's built-in drivers. The firmware module loads vendor
    # firmware from the ESP during initrd.
    initrd = {
      enable = true;
      systemd.enable = true;
      includeDefaultModules = false;
      availableKernelModules = [ ];
      kernelModules = [ ];
      compressor = "zstd";
    };
  };
  hardware = {
    # Do not bake redistributable firmware into the image as well.
    enableRedistributableFirmware = false;

    gravity = {
      audio.enable = true;
      firmware = {
        loadFromEsp = true;
        update.enable = false;
      };
    };

    # Use the device tree supplied by Gravity.
    deviceTree.enable = false;

    # Enable graphics.
    graphics.enable = true;
  };
}
