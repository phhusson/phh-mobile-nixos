{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    mobile-nixos = {
      url = "github:NixOS/mobile-nixos";
      flake = false;
    };
    phh-mesa = {
      url = "github:phhusson/mesa"; # or "github:phhusson/mesa/<branch>"
      flake = false;
    };
    gkiw-builds = {
      url = "github:phhusson/gki_world/builds";
      flake = false;
    };
  };

  outputs = { self, nixpkgs, mobile-nixos, phh-mesa, gkiw-builds }:
    let
      phone = nixpkgs.lib.nixosSystem {
        system = "aarch64-linux";
        specialArgs = { inherit mobile-nixos phh-mesa gkiw-builds; };
        modules = [
          "${nixpkgs}/nixos/modules/installer/sd-card/sd-image.nix"
          ./phone.nix
        ];
      };
      forAllSystems = nixpkgs.lib.genAttrs nixpkgs.lib.systems.flakeExposed;
    in {
      nixosConfigurations.phone = phone;
      packages = forAllSystems (system:
        let
          hostPkgs = nixpkgs.legacyPackages.${system};
        in {
          sdImage = hostPkgs.runCommand "sd-image.img" {} ''
            ln -s ${phone.config.system.build.sdImage}/${phone.config.image.filePath} "$out"
          '';
        });
    };
}
