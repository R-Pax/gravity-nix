{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.hardware.gravity.x86;

  # The system's FEX, from the binary cache even when pkgsSystem cross-compiles
  # gravity-nix's own packages.
  gravity-x86 = config.hardware.gravity.packages.gravity-x86.override { inherit (pkgs) fex; };

  # zzz-gravity-x86-x86.conf and zzz-gravity-x86-x86_64.conf
  registration = magicOrExtension: {
    inherit magicOrExtension;
    mask = ''\xff\xff\xff\xff\xff\xfe\xfe\x00\x00\x00\x00\xff\xff\xff\xff\xff\xfe\xff\xff\xff'';
    interpreter = "${gravity-x86}/libexec/gravity-x86/fex-4k";
    preserveArgvZero = true;
    matchCredentials = true;
    fixBinary = true;
    wrapInterpreterInShell = false;
  };
in
{
  options.hardware.gravity.x86 = {
    enable = lib.mkEnableOption "running x86 programs through FEX with 4K pages, on a Fedora x86 root filesystem with Gravity Linux's Mesa";
  };

  config = lib.mkIf cfg.enable {
    boot.binfmt.registrations = {
      gravity-x86-x86 = registration ''\x7fELF\x01\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x03\x00'';
      gravity-x86-x86_64 = registration ''\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x3e\x00'';
    };

    systemd = {
      packages = [ gravity-x86 ];
      services.gravity-x86-rootfs.wantedBy = [ "multi-user.target" ];
    };

    environment = {
      systemPackages = [ pkgs.fex ];
      sessionVariables = {
        # Gravity's global FEX Config.json, for FEX and FEXBash run by
        # hand. Unlike that file, it takes precedence over a user's own RootFS.
        FEX_ROOTFS = "/run/gravity-x86/rootfs";
        # x86 programs find their Vulkan drivers in the root filesystem's
        # /usr/share, which NixOS leaves out.
        XDG_DATA_DIRS = [ "/usr/share" ];
      };
    };
  };
}
