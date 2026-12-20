{
  description = "Gravity Linux platform support for nixOS on Apple Silicon Macs";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";

    # Use the Mesa version from Gravity Linux for proper M4 graphics support.
    firn = {
      url = "github:Youwes09/Firn/28da0767905094c9daa1bceeedbbf14a1161702a";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = inputs@{ self, nixpkgs, firn, ... }: {
    # Expose the generic image configuration as an editable NixOS system so
    # local changes do not require rebuilding the installer image each time.
    # Use an explicit path: URL for a local worktree so the gitignored assets
    # remain visible; a clean Git archive does not contain those files.
    nixosConfigurations.nixos-m4 = nixpkgs.lib.nixosSystem {
      system = "aarch64-linux";
      modules = [
        self.nixosModules.default
        ./image/default-config.nix
      ];
    };

    # The platform module plus the Gravity Mesa overlay, import this from any
    # nixOS configuration running on Gravity hardware.
    nixosModules.default = { ... }: {
      imports = [ ./gravity.nix ];
      nixpkgs.overlays = [
        (final: prev: {
          mesa = final.callPackage (firn.outPath + "/pkgs/mesa") {
            mesa = prev.mesa;
          };
        })
      ];
    };
  };
}
