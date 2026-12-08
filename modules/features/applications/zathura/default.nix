{ self, inputs, ... }:

let
  repo = "/home/parazeeknova/apostrophe";
  zathuraDir = "${repo}/modules/features/applications/zathura";
in
{

  flake.nixosModules.parazeeknovaZathura =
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
          programs.zathura = {
            enable = true;
          };

          xdg.configFile = {
            "zathura/zathurarc".source = mkOutOfStoreSymlink "${themeCache}/zathura/zathurarc";
            "zathura/zathurarc.template".source = mkOutOfStoreSymlink "${zathuraDir}/zathurarc.template";
          };
        };
    };
}
