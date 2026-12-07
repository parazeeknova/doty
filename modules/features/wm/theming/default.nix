{ self, inputs, ... }:

let
  themeDir = ./.;
  repo = "/home/parazeeknova/apostrophe";
  theming = "${repo}/modules/features/wm/theming";
in
{
  perSystem = { pkgs, ... }: {
    packages = import ./cursors/package.nix-inc pkgs;
  };

  flake.nixosModules.parazeeknovaTheming =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    {
      imports = [
        ./console-colors.nix-inc
      ];

      home-manager.users.parazeeknova =
        { config, pkgs, ... }:
        let
          inherit (config.lib.file) mkOutOfStoreSymlink;
          inherit (self.packages.${pkgs.stdenv.hostPlatform.system})
            hornet-cursors
            jeanne-cursors
            kurumi-cursors
            ;
        in
        {

          home.packages = [
            pkgs.papirus-folders
            pkgs.capitaine-cursors
            hornet-cursors
            jeanne-cursors
            kurumi-cursors
          ];

          gtk = {
            enable = true;
            theme = {
              name = "apos";
              package = pkgs.runCommand "apos-gtk-theme" { } ''
                mkdir -p $out/share/themes/apos
                cp -r ${themeDir}/.themes/apos/* $out/share/themes/apos/
              '';
            };
            iconTheme = {
              name = "Papirus-Dark";
              package = pkgs.papirus-icon-theme;
            };
            font = {
              name = "FiraCode Nerd Font";
              size = 9;
            };
            gtk4.theme = config.gtk.theme;
          };

          home.file = {
            ".themes/apos".source = mkOutOfStoreSymlink "${theming}/.themes/apos";
            ".local/share/themes/apos".source = mkOutOfStoreSymlink "${theming}/.themes/apos";
          };

          xdg.configFile = {
            # -- GTK Overrides (writable for theme_switcher) --
            "gtk-3.0/gtk.css".source = mkOutOfStoreSymlink "${theming}/.config/gtk-3.0/gtk.css";
            "gtk-3.0/colors.css".source = mkOutOfStoreSymlink "${theming}/.config/gtk-3.0/colors.css";
            "gtk-3.0/colors.css.template".source =
              mkOutOfStoreSymlink "${theming}/.config/gtk-3.0/colors.css.template";
            "gtk-3.0/settings.ini".source = mkOutOfStoreSymlink "${theming}/.config/gtk-3.0/settings.ini";
            "gtk-4.0/colors.css".source = mkOutOfStoreSymlink "${theming}/.config/gtk-4.0/colors.css";
            "gtk-4.0/colors.css.template".source =
              mkOutOfStoreSymlink "${theming}/.config/gtk-4.0/colors.css.template";
            "gtk-4.0/gtk.css".source = mkOutOfStoreSymlink "${theming}/.config/gtk-4.0/gtk.css";
            "gtk-4.0/settings.ini".source = mkOutOfStoreSymlink "${theming}/.config/gtk-4.0/settings.ini";

            # -- Kvantum (writable for theme_switcher) --
            "Kvantum/kvantum.kvconfig".source =
              mkOutOfStoreSymlink "${theming}/.config/Kvantum/kvantum.kvconfig";
            "Kvantum/apos".source = mkOutOfStoreSymlink "${theming}/.config/Kvantum/apos";

            # -- Qt5ct (writable for theme_switcher) --
            "qt5ct/qt5ct.conf".source = mkOutOfStoreSymlink "${theming}/.config/qt5ct/qt5ct.conf";
            "qt5ct/style-colors.conf".source = mkOutOfStoreSymlink "${theming}/.config/qt5ct/style-colors.conf";
            "qt5ct/style-colors.conf.template".source =
              mkOutOfStoreSymlink "${theming}/.config/qt5ct/style-colors.conf.template";

            # -- Qt6ct (writable for theme_switcher) --
            "qt6ct/qt6ct.conf".source = mkOutOfStoreSymlink "${theming}/.config/qt6ct/qt6ct.conf";
            "qt6ct/style-colors.conf".source = mkOutOfStoreSymlink "${theming}/.config/qt6ct/style-colors.conf";
            "qt6ct/style-colors.conf.template".source =
              mkOutOfStoreSymlink "${theming}/.config/qt6ct/style-colors.conf.template";

            # -- Theme Switcher --
            "scripts/theme_switcher".source = mkOutOfStoreSymlink "${repo}/modules/scripts/theme_switcher";

            # -- Color Schemes (writable for theme_switcher) --
            "color-schemes/Kvantum.colors.template".source =
              mkOutOfStoreSymlink "${theming}/.config/color-schemes/Kvantum.colors.template";

            # -- Fontconfig --
            "fontconfig/fonts.conf".source = mkOutOfStoreSymlink "${theming}/.config/fontconfig/fonts.conf";
          };

          xdg.dataFile."color-schemes/Kvantum.colors".source =
            mkOutOfStoreSymlink "${theming}/.config/color-schemes/Kvantum.colors";

          home.sessionVariables = {
            QT_QPA_PLATFORMTHEME = "qt5ct";
            QT_STYLE_OVERRIDE = "kvantum";
            NIXPKGS_QT6_QML_IMPORT_PATH = "${pkgs.qt6.qtmultimedia}/lib/qt-6/qml";
          };

          home.activation.copyPapirusIcons = lib.mkAfter ''
            if [ ! -d "$HOME/.local/share/icons/Papirus-Light" ]; then
              mkdir -p "$HOME/.local/share/icons"
              cp -rL ${pkgs.papirus-icon-theme}/share/icons/Papirus "$HOME/.local/share/icons/Papirus"
              cp -rL ${pkgs.papirus-icon-theme}/share/icons/Papirus-Dark "$HOME/.local/share/icons/Papirus-Dark"
              cp -rL ${pkgs.papirus-icon-theme}/share/icons/Papirus-Light "$HOME/.local/share/icons/Papirus-Light"
              chmod -R u+w "$HOME/.local/share/icons/Papirus"
              chmod -R u+w "$HOME/.local/share/icons/Papirus-Dark"
              chmod -R u+w "$HOME/.local/share/icons/Papirus-Light"
            fi
          '';
        };
    };
}
