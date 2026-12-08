{ self, inputs, ... }:

let
  repo = "/home/parazeeknova/apostrophe";
  pickerDir = "${repo}/modules/features/wm/hyprland-preview-share-picker";
in
{

  flake.nixosModules.parazeeknovaHyprlandPreviewSharePicker =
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
            "hyprland-preview-share-picker/config.yaml".source = mkOutOfStoreSymlink "${pickerDir}/config.yaml";
            "hyprland-preview-share-picker/style.css".source =
              mkOutOfStoreSymlink "${themeCache}/hyprland-preview-share-picker/style.css";
            "hyprland-preview-share-picker/style.css.template".source =
              mkOutOfStoreSymlink "${pickerDir}/style.css.template";
          };
        };
    };
}
