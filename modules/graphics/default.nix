{ config, lib, ... }:
let
  cfg = config.hardware.gravity.graphics;
in
{
  options.hardware.gravity.graphics = {
    enable = lib.mkEnableOption "Gravity Linux's Mesa, with the Asahi and Gravity GPU drivers" // {
      default = config.hardware.gravity.enable;
      defaultText = lib.literalExpression "config.hardware.gravity.enable";
    };
  };

  config = lib.mkIf cfg.enable {
    hardware.graphics =
      let
        inherit (config.hardware.gravity.packages) mesa-gravity;
      in
      {
        enable = lib.mkDefault true;
        package = mesa-gravity;
        extraPackages = [ mesa-gravity.opencl ];
      };

    # Flatpak runtimes take the GL.host extensions from its unmanaged
    # extension directory.
    systemd.tmpfiles.settings.gravity-flatpak-graphics =
      let
        inherit (config.hardware.gravity.packages) gravity-flatpak-graphics;
      in
      lib.mkIf config.services.flatpak.enable (
        lib.listToAttrs (
          map (
            extension:
            lib.nameValuePair "/var/lib/flatpak/extension/${extension}" {
              "L+".argument = "${gravity-flatpak-graphics}/share/flatpak/extension/${extension}";
            }
          ) gravity-flatpak-graphics.extensions
        )
      );
  };
}
