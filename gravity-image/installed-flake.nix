{
  description = "nixOS on Gravity hardware, the image's starting configuration";

  inputs = {
    nixpkgs.url = "path:./inputs/nixpkgs";

    # Use the Mesa version from Gravity Linux for proper M4 graphics support.
    firn = {
      url = "path:./inputs/firn";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    inputs@{
      self,
      nixpkgs,
      firn,
      ...
    }:
    {
      nixosModules.default = { ... }: {
        imports = [ ./default.nix ];
        nixpkgs.overlays = [
          (final: prev: {
            mesa = final.callPackage (firn.outPath + "/pkgs/mesa") {
              mesa = prev.mesa;
            };
          })
        ];
      };

      nixosConfigurations.nixos-m4 = nixpkgs.lib.nixosSystem {
        system = "aarch64-linux";
        modules = [
          self.nixosModules.default
          ./installer-configuration.nix
        ];
      };
    };
}
