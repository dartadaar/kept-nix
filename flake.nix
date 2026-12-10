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
        runtime = pkgs.runCommand "kept-runtime-check"
          { nativeBuildInputs = [ pkgs.nodejs_24 ]; } ''
          export HOME="$TMPDIR"
          "${pkgs.kept}/bin/kept" --help >/dev/null
          cd "${pkgs.kept}/lib/kept/apps/server"
          node -e 'require("sharp"); console.log("sharp ok")' >/dev/null
          touch "$out"
        '';
        vm-test = import ./nix/test.nix { inherit pkgs; version = pkgs.kept.version; };
      });

      devShells = eachSystem (pkgs: {
        default = pkgs.mkShell { packages = [ pkgs.nix-update ]; };
      });
    };
}
