{ self, inputs, ... }:

let
  repo = "/home/parazeeknova/apostrophe";
  herdrDir = "${repo}/modules/features/shell/herdr";
in
{
  flake.nixosModules.parazeeknovaHerdr =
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
          xdg.configFile = {
            "herdr/config.toml" = {
              source = mkOutOfStoreSymlink "${themeCache}/herdr/config.toml";
              force = true;
            };
            "herdr/config.toml.template" = {
              source = mkOutOfStoreSymlink "${herdrDir}/config.toml.template";
              force = true;
            };
          };
        };
    };
}
