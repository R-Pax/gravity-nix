{ config, lib, pkgs, ... }:

let
  uuids = import ./uuids.nix;
in
{
  imports = [ ./gnome-initial-setup.nix ];

  # U-Boot loads the removable EFI binary from the ESP. GRUB then reads the
  # separate ext4 Boot partition and maintains normal NixOS generations.
  boot.loader.grub = {
    enable = true;
    device = "nodev";
    efiSupport = true;
    efiInstallAsRemovable = true;
    copyKernels = true;
    configurationLimit = 5;
  };
  boot.loader.efi = {
    canTouchEfiVariables = false;
    efiSysMountPoint = "/boot/efi";
  };

  # gravity-nix supplies the hardware kernel parameters. rootwait is kept for
  # the Apple NVMe/root handoff.
  boot.kernelParams = [ "rootwait" ];

  fileSystems."/" = {
    device = "/dev/disk/by-uuid/${uuids.rootUuid}";
    fsType = "btrfs";
    options = [
      "compress=zstd:1"
      "subvol=nixos"
      "x-systemd.growfs"
    ];
  };

  fileSystems."/home" = {
    neededForBoot = true;
    device = "/dev/disk/by-uuid/${uuids.rootUuid}";
    fsType = "btrfs";
    options = [
      "compress=zstd:1"
      "subvol=home"
    ];
  };

  fileSystems."/boot" = {
    neededForBoot = true;
    device = "/dev/disk/by-uuid/${uuids.bootUuid}";
    fsType = "ext4";
  };

  # newfs_msdos -I 0x1f5c5309 is displayed by Linux as this vfat UUID.
  fileSystems."/boot/efi" = {
    neededForBoot = true;
    device = "/dev/disk/by-uuid/${uuids.espUuid}";
    fsType = "vfat";
  };

  services.displayManager.gdm = {
    enable = true;
    autoSuspend = false;
  };
  services.desktopManager.gnome.enable = true;

  # Audio is deliberately disabled for this first image. PipeWire remains
  # available for headphones/HDMI and for a later qualified audio setup.
  services.pulseaudio.enable = false;
  services.pipewire = {
    enable = true;
    alsa.enable = true;
    pulse.enable = true;
  };

  users.mutableUsers = true;

  nix.settings.experimental-features = [
    "nix-command"
    "flakes"
  ];

  i18n.defaultLocale = "en_US.UTF-8";

  system.stateVersion = "26.05";
}
