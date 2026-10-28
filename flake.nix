{
  description = "HomelabServices - workloads for the rpi5 k3s cluster";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";
  };

  outputs =
    { self, nixpkgs }:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      forEachSystem = nixpkgs.lib.genAttrs systems;
    in
    {
      packages = forEachSystem (
        system:
        let
          pkgs = import nixpkgs { inherit system; };
        in
        {
          foundryctl =
            let
              version = "0.4.0";
              srcs = {
                x86_64-linux = {
                  url = "https://github.com/SigNoz/foundry/releases/download/v${version}/foundry_linux_amd64.tar.gz";
                  hash = "sha256-aSMX0S5vbDI16NJP96zehgy75V/+MA1dU2TkJrLdIW8=";
                };
                aarch64-linux = {
                  url = "https://github.com/SigNoz/foundry/releases/download/v${version}/foundry_linux_arm64.tar.gz";
                  hash = "sha256-EAOxFwPRs2XbYmSE+YpO9peXqKQUpQ4Gn68b0FZqS6c=";
                };
              };
            in
            pkgs.stdenv.mkDerivation {
              pname = "foundryctl";
              inherit version;
              src = pkgs.fetchurl srcs.${system};
              dontBuild = true;
              installPhase = ''
                runHook preInstall
                mkdir -p $out/bin
                cp bin/foundryctl $out/bin/
                chmod +x $out/bin/foundryctl
                runHook postInstall
              '';
            };
          default = self.packages.${system}.foundryctl;
        }
      );

      devShells = forEachSystem (
        system:
        let
          pkgs = import nixpkgs { inherit system; };
        in
        {
          default = pkgs.mkShell {
            packages = [
              self.packages.${system}.foundryctl
              pkgs.docker-client
              pkgs.docker-compose
              pkgs.kubernetes-helm
              pkgs.kubectl
            ];
          };
        }
      );
    };
}
