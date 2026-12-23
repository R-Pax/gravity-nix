{
  description = "Gravity Linux NixOS installer image for Apple Silicon Macs";

  inputs = {
    # nixos-26.05 was tried first, but gravity-nix fe26880 does not evaluate
    # against it (m1n1 needs rustPlatform and the boot module references a
    # Limine option absent there). Use gravity-nix's locked nixpkgs revision.
    nixpkgs.url = "github:NixOS/nixpkgs/23bf3288d87fd6d46b0f2ef6e7050b770839f5d6";

    # Use the upstream modules and source packages rather than copying them
    # into this repository. The exact revision is pinned here as well as in
    # flake.lock.
    gravity-nix = {
      url = "github:Youwes09/gravity-nix/fe26880e3e3e4d69740cb8f2093fa5b45ba62a40";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      gravity-nix,
      ...
    }:
    let
      system = "aarch64-linux";
      nixosConfig = nixpkgs.lib.nixosSystem {
        inherit system;
        modules = [
          self.nixosModules.default
          ./image/default-config.nix
        ];
      };
      cfg = nixosConfig.config;
      pkgs = nixpkgs.legacyPackages.${system};
    in
    {
      nixosConfigurations.nixos-m4 = nixosConfig;

      # Keep image-specific platform policy in its own module, imported here
      # so existing nixosModules.default consumers retain their settings.
      # Desktop and boot/image choices remain in image/default-config.nix.
      # The ESP firmware loader uses gravity-nix's systemd initrd units;
      # newer nixpkgs removes boot.initrd.systemd.enable.
      nixosModules.default = {
        imports = [
          gravity-nix.nixosModules.default
          ./image/platform.nix
        ];
      };

      # These outputs let image/build-image.sh consume this exact evaluated
      # configuration without a second, divergent module evaluation.
      packages.${system} = {
        image-toplevel = cfg.system.build.toplevel;
        image-install-bootloader = cfg.system.build.installBootLoader;
        image-m1n1 = cfg.system.build.m1n1;
        image-closure-info = pkgs.closureInfo {
          rootPaths = [
            cfg.system.build.toplevel
            cfg.system.build.installBootLoader
            cfg.system.build.m1n1
          ];
        };

        # Host-side tools for the unprivileged root/boot image formatter VM.
        image-vm-kernel = pkgs.linuxPackages.kernel;
        image-vm-busybox = pkgs.pkgsStatic.busybox;
        image-vm-btrfs-progs = pkgs.btrfs-progs;
        image-vm-kmod = pkgs.kmod;
        image-vm-qemu = pkgs.qemu;
      };
    };
}
