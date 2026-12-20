{ lib, pkgs, ... }:
{
  nixpkgs = {
    hostPlatform = "aarch64-linux";
    config.allowUnfreePredicate = pkg: lib.getName pkg == "widevine-cdm";
  };

  hardware.gravity = {
    enable = true;
    widevine.enable = true;
    x86.enable = true;
  };

  programs.firefox.enable = true;
  programs.steam.enable = true;
  services.flatpak.enable = true;
  xdg.portal = {
    enable = true;
    extraPortals = [ pkgs.xdg-desktop-portal-gtk ];
    config.common.default = "*";
  };

  boot.loader.systemd-boot.enable = true;
  fileSystems = {
    "/" = {
      device = "/dev/disk/by-label/nixos";
      fsType = "ext4";
    };
    "/boot" = {
      device = "/dev/disk/by-label/EFI";
      fsType = "vfat";
    };
  };

  system.stateVersion = "26.05";
}
