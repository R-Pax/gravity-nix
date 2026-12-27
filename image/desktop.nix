# What every Gravity Linux desktop edition ships, whichever desktop it runs.
{ lib, ... }:
{
  imports = [ ./. ];

  nixpkgs.config.allowUnfreePredicate = lib.mkDefault (pkg: lib.getName pkg == "widevine-cdm");

  hardware = {
    gravity = {
      widevine.enable = true;
      x86.enable = true;
    };
    bluetooth.enable = true;
  };

  services = {
    pipewire.enable = true;
    printing.enable = true;
    flatpak.enable = true;
  };

  programs = {
    firefox.enable = true;
    steam.enable = true;
  };
}
