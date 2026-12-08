{ self, inputs, ... }:

let
  repo = "/home/parazeeknova/apostrophe";
  lazygitDir = "${repo}/modules/features/shell/lazygit";
in
{

  flake.nixosModules.parazeeknovaLazygit =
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
            "lazygit/config.yml".source = mkOutOfStoreSymlink "${themeCache}/lazygit/config.yml";
            "lazygit/config.yml.template".source = mkOutOfStoreSymlink "${lazygitDir}/config.yml.template";
          };
        };
    };
}
