{ self, inputs, ... }:

let
  repo = "/home/parazeeknova/apostrophe";
  vesktopDir = "${repo}/modules/features/applications/vesktop";
in
{

  flake.nixosModules.parazeeknovaVesktop =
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
            "vesktop/settings/settings.json".source =
              mkOutOfStoreSymlink "${vesktopDir}/settings/settings.json";
            "vesktop/settings/quickCss.css".source =
              mkOutOfStoreSymlink "${themeCache}/vesktop/settings/quickCss.css";
            "vesktop/settings/quickCss.css.template".source =
              mkOutOfStoreSymlink "${vesktopDir}/settings/quickCss.css.template";
          };
        };
    };
}
