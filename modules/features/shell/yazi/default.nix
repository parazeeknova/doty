{ self, inputs, ... }:

let
  repo = "/home/parazeeknova/apostrophe";
  yaziDir = "${repo}/modules/features/shell/yazi";
in
{

  flake.nixosModules.parazeeknovaYazi =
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
          programs.yazi = {
            enable = true;
            shellWrapperName = "yy";
          };

          xdg.configFile = {
            "yazi/theme.toml".source = mkOutOfStoreSymlink "${themeCache}/yazi/theme.toml";
            "yazi/theme.toml.template".source = mkOutOfStoreSymlink "${yaziDir}/theme.toml.template";
            "yazi/yazi.toml".source = mkOutOfStoreSymlink "${yaziDir}/yazi.toml";
          };
        };
    };
}
