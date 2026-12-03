{
  description = "Kept — a self-hosted, open-source inventory of everything you own and where it is";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  };

  outputs = { self, nixpkgs }:
    let
      inherit (nixpkgs) lib;
      systems = [ "x86_64-linux" "aarch64-linux" ];
      eachSystem = f: lib.genAttrs systems (system: f (import nixpkgs {
        inherit system;
        overlays = [ self.overlays.default ];
      }));
    in
    {
      overlays.default = final: prev: {
        kept = final.callPackage ./nix/package.nix { };
      };

      packages = eachSystem (pkgs: {
        default = pkgs.kept;
        kept = pkgs.kept;
      });

      nixosModules = {
        default = self.nixosModules.kept;
        kept = import ./nix/module.nix;
      };

      checks = eachSystem (pkgs: {
        kept = pkgs.kept;
        vm-test = import ./nix/test.nix { inherit pkgs; };
      });
    };
}
