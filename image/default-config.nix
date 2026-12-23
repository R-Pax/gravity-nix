let
  uuids = import ./uuids.nix;
in
{
  imports = [
    ./desktop.nix
    ./gnome-initial-setup.nix
  ];

  boot = {
    # U-Boot loads the removable EFI binary from the ESP. GRUB then reads the
    # separate ext4 Boot partition and maintains normal NixOS generations.
    loader = {
      grub = {
        enable = true;
        device = "nodev";
        efiSupport = true;
        efiInstallAsRemovable = true;
        copyKernels = true;
        configurationLimit = 5;
      };
      efi = {
        canTouchEfiVariables = false;
        efiSysMountPoint = "/boot/efi";
      };
    };

    # gravity-nix supplies the hardware kernel parameters. rootwait is kept for
    # the Apple NVMe/root handoff.
    kernelParams = [ "rootwait" ];
  };

  fileSystems = {
    "/" = {
      device = "/dev/disk/by-uuid/${uuids.rootUuid}";
      fsType = "btrfs";
      options = [
        "compress=zstd:1"
        "subvol=nixos"
        "x-systemd.growfs"
      ];
    };

    "/home" = {
      neededForBoot = true;
      device = "/dev/disk/by-uuid/${uuids.rootUuid}";
      fsType = "btrfs";
      options = [
        "compress=zstd:1"
        "subvol=home"
      ];
    };

    "/boot" = {
      neededForBoot = true;
      device = "/dev/disk/by-uuid/${uuids.bootUuid}";
      fsType = "ext4";
    };

    # newfs_msdos -I 0x1f5c5309 is displayed by Linux as this vfat UUID.
    "/boot/efi" = {
      neededForBoot = true;
      device = "/dev/disk/by-uuid/${uuids.espUuid}";
      fsType = "vfat";
    };
  };

  nix.settings.experimental-features = [
    "nix-command"
    "flakes"
  ];

  i18n.defaultLocale = "en_US.UTF-8";

  # This is the NixOS state compatibility version, not the nixpkgs revision.
  system.stateVersion = "26.05";
}
