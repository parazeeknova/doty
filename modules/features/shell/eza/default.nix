{ self, inputs, ... }:

let
  repo = "/home/parazeeknova/apostrophe";
  ezaDir = "${repo}/modules/features/shell/eza";
in
{

  flake.nixosModules.parazeeknovaEza =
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
          themeCache = "${config.home.homeDirectory}/.cache/apos/theme";
        in
        {
          programs.eza = {
            enable = true;
            enableFishIntegration = false;
            enableBashIntegration = false;
          };

          xdg.configFile = {
            "eza/theme.yml".source = mkOutOfStoreSymlink "${themeCache}/eza/theme.yml";
            "eza/theme.yml.template".source = mkOutOfStoreSymlink "${ezaDir}/theme.yml.template";
          };
        };
    };
}
