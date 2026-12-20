{
  config,
  lib,
  pkgs,
  ...
}:
let
  # The Steam environment is built from the system's packages, even when
  # pkgsSystem cross-compiles gravity-nix's own.
  steam = import ../../pkgs/steam-gravity/package.nix {
    inherit (pkgs) steam buildFHSEnv;
    inherit (config.hardware.gravity.packages) steam-gravity-unwrapped mesa-fex-guest;
  };
in
{
  config = lib.mkIf (config.hardware.gravity.enable && config.programs.steam.enable) {
    programs.steam.package = lib.mkDefault steam;

    # nixpkgs' Steam module turns on 32-bit graphics, which only exist on x86.
    hardware.graphics.enable32Bit = lib.mkForce false;
  };
}
