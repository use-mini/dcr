{
  description = "A Dynamic Command Run (dcr)";

  inputs = {
    nixpkgs.url = "nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs =
    {
      self,
      nixpkgs,
      flake-utils,
    }:
    flake-utils.lib.eachDefaultSystem (
      system:
      let
        pkgs = import nixpkgs { inherit system; };
        dcr = pkgs.stdenv.mkDerivation {
          pname = "dcr";
          version = "0.1.0";
          src = ./.;
          nativeBuildInputs = [ pkgs.zig_0_16 ];
          dontConfigure = true;
          buildPhase = ''
            zig build install \
              --prefix $out \
              -Doptimize=ReleaseSafe \
              --global-cache-dir $(mktemp -d)
            mkdir -p $out/share/bash-completion/completions
            $out/bin/dcr completions bash > $out/share/bash-completion/completions/dcr
          '';
          dontInstall = true;
        };
        dr = pkgs.runCommand "dr" { } ''
          mkdir -p $out/bin
          ln -s ${dcr}/bin/dcr $out/bin/dr
          mkdir -p $out/share/bash-completion/completions
          $out/bin/dr completions bash > $out/share/bash-completion/completions/dr
        '';
      in
      {
        packages.default = dcr;
        packages.dcr = dcr;
        packages.dr = dr;

        devShells.default = pkgs.mkShell {
          buildInputs = [
            pkgs.nixfmt
            pkgs.zig_0_16
            pkgs.zls_0_16
          ];
        };
      }
    );
}
