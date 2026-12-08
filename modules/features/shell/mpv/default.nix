{ self, inputs, ... }:

let
  repo = "/home/parazeeknova/apostrophe";
  mpvDir = "${repo}/modules/features/shell/mpv";
in
{

  flake.nixosModules.parazeeknovaMpv =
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
            "mpv/mpv.conf".source = mkOutOfStoreSymlink "${themeCache}/mpv/mpv.conf";
            "mpv/mpv.conf.template".source = mkOutOfStoreSymlink "${mpvDir}/mpv.conf.template";
          };
        };
    };
}
