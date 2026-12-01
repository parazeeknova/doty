{ self, inputs, ... }:

let
  repo = "/home/parazeeknova/doty";
  fastfetchDir = "${repo}/modules/features/shell/fastfetch";
in
{
  perSystem = { pkgs, ... }: {
    packages.pokefetch =
      pkgs.runCommandCC "pokefetch"
        {
          nativeBuildInputs = [ pkgs.rustc ];
          POKEFETCH_FASTFETCH = pkgs.lib.getExe pkgs.fastfetch;
          POKEFETCH_SPRITES = import ./_sprites.nix { inherit pkgs; };
          outputs = [
            "out"
            "man"
          ];
          inherit (pkgs.fastfetch) meta;
        }
        ''
          mkdir -p "$out/bin"
          rustc --edition=2024 -C opt-level=3 ${../../../../wabi/src/bin/utils/pokefetch.rs} -o "$out/bin/fastfetch"
          ln -s fastfetch "$out/bin/pokefetch"
          ln -s ${pkgs.fastfetch}/share "$out/share"
          mkdir -p "$man/share"
          ln -s ${pkgs.fastfetch.man}/share/man "$man/share/man"
        '';
  };

  flake.nixosModules.parazeeknovaFastfetch =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    {

      home-manager.users.parazeeknova =
        { config, pkgs, ... }:
        let
          inherit (config.lib.file) mkOutOfStoreSymlink;
        in
        {
          programs.fastfetch = {
            enable = true;
            package = self.packages.${pkgs.stdenv.hostPlatform.system}.pokefetch;
          };

          xdg.configFile = {
            "fastfetch/config.jsonc".source = mkOutOfStoreSymlink "${fastfetchDir}/config.jsonc";
            "fastfetch/config.jsonc.template".source =
              mkOutOfStoreSymlink "${fastfetchDir}/config.jsonc.template";
            "fastfetch/cat.txt".source = mkOutOfStoreSymlink "${fastfetchDir}/cat.txt";
          };
        };
    };
}
