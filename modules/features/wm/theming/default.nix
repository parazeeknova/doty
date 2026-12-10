{ self, inputs, ... }:

let
  themeDir = ./.;
  repo = "/home/parazeeknova/apostrophe";
  theming = "${repo}/modules/features/wm/theming";
in
{
  perSystem =
    { pkgs, buildApos, ... }:
    {
      packages = import ./cursors/package.nix-inc { inherit pkgs buildApos; };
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
          themeCache = "${config.home.homeDirectory}/.cache/apos/theme";
          mkAposThemeFiles = prefix: {
            "${prefix}/assets".source = mkOutOfStoreSymlink "${theming}/.themes/apos/assets";
            "${prefix}/cinnamon".source = mkOutOfStoreSymlink "${theming}/.themes/apos/cinnamon";
            "${prefix}/gtk-2.0".source = mkOutOfStoreSymlink "${theming}/.themes/apos/gtk-2.0";
            "${prefix}/index.theme".source = mkOutOfStoreSymlink "${theming}/.themes/apos/index.theme";
            "${prefix}/metacity-1".source = mkOutOfStoreSymlink "${theming}/.themes/apos/metacity-1";
            "${prefix}/unity".source = mkOutOfStoreSymlink "${theming}/.themes/apos/unity";
            "${prefix}/xfwm4".source = mkOutOfStoreSymlink "${theming}/.themes/apos/xfwm4";

            "${prefix}/gtk-3.0/assets".source = mkOutOfStoreSymlink "${theming}/.themes/apos/gtk-3.0/assets";
            "${prefix}/gtk-3.0/colors.css".source =
              mkOutOfStoreSymlink "${themeCache}/themes/apos/gtk-3.0/colors.css";
            "${prefix}/gtk-3.0/dist".source = mkOutOfStoreSymlink "${theming}/.themes/apos/gtk-3.0/dist";
            "${prefix}/gtk-3.0/gtk.css".source = mkOutOfStoreSymlink "${theming}/.themes/apos/gtk-3.0/gtk.css";
            "${prefix}/gtk-3.0/gtk-dark.css".source =
              mkOutOfStoreSymlink "${theming}/.themes/apos/gtk-3.0/gtk-dark.css";
            "${prefix}/gtk-3.0/gtk.gresource.bak".source =
              mkOutOfStoreSymlink "${theming}/.themes/apos/gtk-3.0/gtk.gresource.bak";
            "${prefix}/gtk-3.0/gtk.gresource.xml".source =
              mkOutOfStoreSymlink "${theming}/.themes/apos/gtk-3.0/gtk.gresource.xml";
            "${prefix}/gtk-3.0/thumbnail.png".source =
              mkOutOfStoreSymlink "${theming}/.themes/apos/gtk-3.0/thumbnail.png";

            "${prefix}/gtk-3.20/assets".source = mkOutOfStoreSymlink "${theming}/.themes/apos/assets";
            "${prefix}/gtk-3.20/colors.css".source =
              mkOutOfStoreSymlink "${themeCache}/themes/apos/gtk-3.20/colors.css";
            "${prefix}/gtk-3.20/dist".source = mkOutOfStoreSymlink "${theming}/.themes/apos/gtk-3.20/dist";
            "${prefix}/gtk-3.20/gtk.css".source =
              mkOutOfStoreSymlink "${theming}/.themes/apos/gtk-3.20/gtk.css";
            "${prefix}/gtk-3.20/gtk-dark.css".source =
              mkOutOfStoreSymlink "${theming}/.themes/apos/gtk-3.20/gtk-dark.css";
            "${prefix}/gtk-3.20/gtk.gresource.bak".source =
              mkOutOfStoreSymlink "${theming}/.themes/apos/gtk-3.20/gtk.gresource.bak";
            "${prefix}/gtk-3.20/gtk.gresource.xml".source =
              mkOutOfStoreSymlink "${theming}/.themes/apos/gtk-3.20/gtk.gresource.xml";
            "${prefix}/gtk-3.20/thumbnail.png".source =
              mkOutOfStoreSymlink "${theming}/.themes/apos/gtk-3.0/thumbnail.png";

            "${prefix}/gtk-4.0/colors.css".source =
              mkOutOfStoreSymlink "${themeCache}/themes/apos/gtk-4.0/colors.css";
            "${prefix}/gtk-4.0/gtk.css".source = mkOutOfStoreSymlink "${theming}/.themes/apos/gtk-4.0/gtk.css";
            "${prefix}/gtk-4.0/gtk-dark.css".source =
              mkOutOfStoreSymlink "${theming}/.themes/apos/gtk-4.0/gtk-dark.css";
          };
          seedThemeFiles = [
            {
              dst = "hypr/hyprlock.conf";
              src = "${self}/modules/features/wm/hyprland/hypr/hyprlock.conf";
            }
            {
              dst = "kitty/current-theme.conf";
              src = "${self}/modules/features/shell/kitty/current-theme.conf";
            }
            {
              dst = "yazi/theme.toml";
              src = "${self}/modules/features/shell/yazi/theme.toml";
            }
            {
              dst = "git/colors";
              src = "${self}/modules/home/programs/git/colors";
            }
            {
              dst = "lazygit/config.yml";
              src = "${self}/modules/features/shell/lazygit/config.yml";
            }
            {
              dst = "btop/themes/matugen.theme";
              src = "${self}/modules/features/shell/btop/themes/matugen.theme";
            }
            {
              dst = "bat/themes/matugen.tmTheme";
              src = "${self}/modules/features/shell/bat/themes/matugen.tmTheme";
            }
            {
              dst = "eza/theme.yml";
              src = "${self}/modules/features/shell/eza/theme.yml";
            }
            {
              dst = "opencode/themes/matugen.json";
              src = "${self}/modules/features/shell/opencode/themes/matugen.json";
            }
            {
              dst = "themes/apos/gtk-3.0/colors.css";
              src = "${themeDir}/.themes/apos/gtk-3.0/colors.css";
            }
            {
              dst = "themes/apos/gtk-3.20/colors.css";
              src = "${themeDir}/.themes/apos/gtk-3.20/colors.css";
            }
            {
              dst = "themes/apos/gtk-4.0/colors.css";
              src = "${themeDir}/.themes/apos/gtk-4.0/colors.css";
            }
            {
              dst = "gtk-3.0/colors.css";
              src = "${themeDir}/.config/gtk-3.0/colors.css";
            }
            {
              dst = "gtk-4.0/colors.css";
              src = "${themeDir}/.config/gtk-4.0/colors.css";
            }
            {
              dst = "gtk-3.0/settings.ini";
              src = "${themeDir}/.config/gtk-3.0/settings.ini";
            }
            {
              dst = "gtk-4.0/settings.ini";
              src = "${themeDir}/.config/gtk-4.0/settings.ini";
            }
            {
              dst = "qt5ct/style-colors.conf";
              src = "${themeDir}/.config/qt5ct/style-colors.conf";
            }
            {
              dst = "qt6ct/style-colors.conf";
              src = "${themeDir}/.config/qt6ct/style-colors.conf";
            }
            {
              dst = "Kvantum/apos/apos.kvconfig";
              src = "${themeDir}/.config/Kvantum/apos/apos.kvconfig";
            }
            {
              dst = "Kvantum/apos/apos.svg";
              src = "${themeDir}/.config/Kvantum/apos/apos.svg";
            }
            {
              dst = "color-schemes/Kvantum.colors";
              src = "${themeDir}/.config/color-schemes/Kvantum.colors";
            }
            {
              dst = "starship/starship.toml";
              src = "${self}/modules/features/shell/starship/starship.toml";
            }
            {
              dst = "tmux/tmux.conf";
              src = "${self}/modules/features/shell/tmux/tmux.conf";
            }
            {
              dst = "fastfetch/config.jsonc";
              src = "${self}/modules/features/shell/fastfetch/config.jsonc";
            }
            {
              dst = "satty/config.toml";
              src = "${self}/modules/features/wm/satty/config.toml";
            }
            {
              dst = "vim/colors/matugen.vim";
              src = "${self}/modules/features/shell/vim/colors/matugen.vim";
            }
            {
              dst = "zathura/zathurarc";
              src = "${self}/modules/features/applications/zathura/zathurarc";
            }
            {
              dst = "mpv/mpv.conf";
              src = "${self}/modules/features/shell/mpv/mpv.conf";
            }
            {
              dst = "vesktop/settings/quickCss.css";
              src = "${self}/modules/features/applications/vesktop/settings/quickCss.css";
            }
            {
              dst = "hyprland-preview-share-picker/style.css";
              src = "${self}/modules/features/wm/hyprland-preview-share-picker/style.css";
            }
            {
              dst = "herdr/config.toml";
              src = "${self}/modules/features/shell/herdr/config.toml";
            }
            {
              dst = "claude/themes/matugen.json";
              src = "${self}/modules/features/shell/claude/themes/matugen.json";
            }
            {
              dst = "llms/themes/matugen.json";
              src = "${self}/modules/features/llms/themes/matugen.json";
            }
          ];
          defaultColorsQml = pkgs.writeText "Colors.qml" ''
            import QtQuick

            QtObject {
                id: colors
                readonly property bool glass: true
                readonly property color bg: "#1d2021"
                readonly property color bg_dark: "#282828"
                readonly property color bg_light: "#3c3836"
                readonly property color fg: "#ebdbb2"
                readonly property color fg_light: "#d5c4a1"
                readonly property color accent: "#a9b665"
                readonly property color secondary: "#7daea3"
                readonly property color tertiary: "#d8a657"
                readonly property color error: "#cc241d"
            }
          '';
          defaultColorsJson = pkgs.writeText "colors.json" (
            builtins.toJSON {
              bg = "#1d2021";
              bg_dark = "#282828";
              bg_light = "#3c3836";
              fg = "#ebdbb2";
              fg_light = "#d5c4a1";
              accent = "#a9b665";
              secondary = "#7daea3";
              tertiary = "#d8a657";
              error = "#cc241d";
              is_light = "false";
            }
          );
          defaultT3CodeThemeJson = pkgs.writeText "t3code-matugen.json" (
            builtins.toJSON {
              version = 1;
              name = "Matugen";
              appearance = "dark";
              canvas = "#1d2021";
              accent = "#a9b665";
              colors = {
                canvas = "#1d2021";
                chrome = "#1d2021";
                toolbar = "#1d2021";
                toolbarForeground = "#ebdbb2";
                toolbarBorder = "#3c3836";
                toolbarControl = "#282828";
                toolbarControlForeground = "#ebdbb2";
                toolbarControlHover = "#3c3836";
                surface = "#282828";
                surfaceRaised = "#3c3836";
                surfaceOverlay = "#282828";
                text = "#ebdbb2";
                textMuted = "#d5c4a1";
                border = "#3c3836";
                input = "#3c3836";
                focus = "#a9b665";
                accent = "#a9b665";
                accentForeground = "#18181b";
                secondary = "#282828";
                secondaryForeground = "#ebdbb2";
                muted = "#282828";
                mutedForeground = "#d5c4a1";
                placeholder = "#d5c4a1";
                secondaryLabel = "#d5c4a1";
                iconMuted = "#d5c4a1";
                error = "#cc241d";
                errorForeground = "#cc241d";
                errorSurface = "#282828";
                warning = "#d8a657";
                warningForeground = "#d8a657";
                warningSurface = "#282828";
                update = "#7daea3";
                updateForeground = "#7daea3";
                updateSurface = "#282828";
                accentSurface = "#282828";
                accentSurfaceForeground = "#ebdbb2";
                messageSurface = "#282828";
                messageForeground = "#ebdbb2";
                messageAction = "#a9b665";
                messageActionForeground = "#18181b";
                messageActionHover = "#b3bf77";
                codeBackground = "#282828";
                codeForeground = "#ebdbb2";
                sidebar = "#282828";
                sidebarForeground = "#ebdbb2";
                sidebarMutedForeground = "#d5c4a1";
                sidebarControlSurface = "#1d2021";
                sidebarRowHover = "#3c3836";
                sidebarRowActive = "#3c3836";
                sidebarRowSelected = "#3c3836";
                sidebarBorder = "#3c3836";
                terminalBackground = "#1d2021";
                terminalForeground = "#ebdbb2";
                terminalCursor = "#a9b665";
                terminalSelection = "#3c3836";
                terminalScrollbar = "#3c3836";
                terminalScrollbarHover = "#d5c4a1";
              };
            }
          );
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
              name = "Apos-Dark";
              package = pkgs.papirus-icon-theme;
            };
            font = {
              name = "FiraCode Nerd Font";
              size = 9;
            };
            gtk4.theme = config.gtk.theme;
          };

          home.file = (mkAposThemeFiles ".themes/apos") // (mkAposThemeFiles ".local/share/themes/apos");

          xdg.configFile = {
            # -- GTK Overrides (writable for theme_switcher) --
            "gtk-3.0/gtk.css".source = mkOutOfStoreSymlink "${theming}/.config/gtk-3.0/gtk.css";
            "gtk-3.0/colors.css".source = mkOutOfStoreSymlink "${themeCache}/gtk-3.0/colors.css";
            "gtk-3.0/colors.css.template".source =
              mkOutOfStoreSymlink "${theming}/.config/gtk-3.0/colors.css.template";
            "gtk-3.0/settings.ini".source = mkOutOfStoreSymlink "${themeCache}/gtk-3.0/settings.ini";
            "gtk-4.0/colors.css".source = mkOutOfStoreSymlink "${themeCache}/gtk-4.0/colors.css";
            "gtk-4.0/colors.css.template".source =
              mkOutOfStoreSymlink "${theming}/.config/gtk-4.0/colors.css.template";
            "gtk-4.0/gtk.css".source = mkOutOfStoreSymlink "${theming}/.config/gtk-4.0/gtk.css";
            "gtk-4.0/settings.ini".source = mkOutOfStoreSymlink "${themeCache}/gtk-4.0/settings.ini";

            # -- Kvantum (writable for theme_switcher) --
            "Kvantum/kvantum.kvconfig".source =
              mkOutOfStoreSymlink "${theming}/.config/Kvantum/kvantum.kvconfig";
            "Kvantum/apos/apos.kvconfig".source =
              mkOutOfStoreSymlink "${themeCache}/Kvantum/apos/apos.kvconfig";
            "Kvantum/apos/apos.kvconfig.template".source =
              mkOutOfStoreSymlink "${theming}/.config/Kvantum/apos/apos.kvconfig.template";
            "Kvantum/apos/apos.svg".source = mkOutOfStoreSymlink "${themeCache}/Kvantum/apos/apos.svg";
            "Kvantum/apos/apos.svg.template".source =
              mkOutOfStoreSymlink "${theming}/.config/Kvantum/apos/apos.svg.template";

            # -- Qt5ct (writable for theme_switcher) --
            "qt5ct/qt5ct.conf".source = mkOutOfStoreSymlink "${theming}/.config/qt5ct/qt5ct.conf";
            "qt5ct/style-colors.conf".source = mkOutOfStoreSymlink "${themeCache}/qt5ct/style-colors.conf";
            "qt5ct/style-colors.conf.template".source =
              mkOutOfStoreSymlink "${theming}/.config/qt5ct/style-colors.conf.template";

            # -- Qt6ct (writable for theme_switcher) --
            "qt6ct/qt6ct.conf".source = mkOutOfStoreSymlink "${theming}/.config/qt6ct/qt6ct.conf";
            "qt6ct/style-colors.conf".source = mkOutOfStoreSymlink "${themeCache}/qt6ct/style-colors.conf";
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
            mkOutOfStoreSymlink "${themeCache}/color-schemes/Kvantum.colors";

          home.sessionVariables = {
            QT_QPA_PLATFORMTHEME = "qt5ct";
            QT_STYLE_OVERRIDE = "kvantum";
            NIXPKGS_QT6_QML_IMPORT_PATH = "${pkgs.qt6.qtmultimedia}/lib/qt-6/qml";
          };

          home.activation.unlinkLegacyThemeDirSymlinks =
            inputs.home-manager.lib.hm.dag.entryBefore [ "checkLinkTargets" ]
              ''
                for legacy_dir in \
                  ${lib.escapeShellArg "${config.home.homeDirectory}/.themes/apos"} \
                  ${lib.escapeShellArg "${config.home.homeDirectory}/.local/share/themes/apos"} \
                  ${lib.escapeShellArg "${config.home.homeDirectory}/.config/Kvantum/apos"} \
                  ${lib.escapeShellArg "${config.home.homeDirectory}/.config/bat/themes"} \
                  ${lib.escapeShellArg "${config.home.homeDirectory}/.config/btop/themes"} \
                  ${lib.escapeShellArg "${config.home.homeDirectory}/.config/opencode/themes"} \
                  ${lib.escapeShellArg "${config.home.homeDirectory}/.config/vesktop/settings"} \
                  ${lib.escapeShellArg "${config.home.homeDirectory}/.config/vim/colors"}; do
                  if [ -L "$legacy_dir" ]; then
                    rm -f "$legacy_dir"
                  fi
                done
              '';

          home.activation.seedAposThemeCache =
            inputs.home-manager.lib.hm.dag.entryAfter [ "writeBoundary" ]
              ''
                ${lib.concatMapStringsSep "\n" (entry: ''
                  if [ ! -e ${lib.escapeShellArg "${themeCache}/${entry.dst}"} ]; then
                    ${pkgs.coreutils}/bin/install -D -m 0644 ${lib.escapeShellArg entry.src} ${lib.escapeShellArg "${themeCache}/${entry.dst}"}
                  fi
                '') seedThemeFiles}

                default_wall="${config.home.homeDirectory}/apostrophe/modules/backgrounds/japan_scene.png"
                if [ ! -e "$default_wall" ]; then
                  default_wall="${self}/modules/backgrounds/japan_scene.png"
                fi

                cache_dir="${config.home.homeDirectory}/.cache"
                quickshell_cache="$cache_dir/quickshell"
                ${pkgs.coreutils}/bin/mkdir -p "$quickshell_cache"

                if [ ! -e "$cache_dir/last_wallpaper" ]; then
                  printf '%s\n' "$default_wall" > "$cache_dir/last_wallpaper"
                fi

                if [ ! -e "$quickshell_cache/last_theme" ]; then
                  printf 'wallpaper %s\n' "$default_wall" > "$quickshell_cache/last_theme"
                fi

                if [ ! -e "$quickshell_cache/Colors.qml" ]; then
                  ${pkgs.coreutils}/bin/install -D -m 0644 ${defaultColorsQml} "$quickshell_cache/Colors.qml"
                fi

                if [ ! -e "$quickshell_cache/colors.json" ]; then
                  ${pkgs.coreutils}/bin/install -D -m 0644 ${defaultColorsJson} "$quickshell_cache/colors.json"
                fi

                t3code_themes="${config.home.homeDirectory}/.t3/userdata/themes"
                if [ ! -e "$t3code_themes/matugen.json" ]; then
                  ${pkgs.coreutils}/bin/install -D -m 0644 ${defaultT3CodeThemeJson} "$t3code_themes/matugen.json"
                fi
              '';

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
