{
  description = "WhatsApp local HTTP daemon for Noctalia";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs = { self, nixpkgs }:
    let
      systems = [ "x86_64-linux" "aarch64-linux" ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in
    {
      packages = forAllSystems (pkgs:
        let
          wa-daemon = pkgs.rustPlatform.buildRustPackage {
            pname = "wa-daemon";
            version = "0.1.0";
            src = ./wa-daemon;
            cargoLock.lockFile = ./wa-daemon/Cargo.lock;

            nativeBuildInputs = [ pkgs.pkg-config ];
            buildInputs = [ pkgs.sqlite ];
          };
        in
        {
          default = wa-daemon;
          wa-daemon = wa-daemon;
        });

      apps = forAllSystems (pkgs: {
        default = {
          type = "app";
          program = "${self.packages.${pkgs.system}.default}/bin/wa-daemon";
        };
      });

      devShells = forAllSystems (pkgs: {
        default = pkgs.mkShell {
          packages = with pkgs; [
            cargo
            rustc
            rustfmt
            clippy
            pkg-config
            sqlite
          ];
        };
      });
    };
}
