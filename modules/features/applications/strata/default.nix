{ self, inputs, ... }:
{
  perSystem =
    { pkgs, system, ... }:
    let
      fallback = (builtins.fromTOML (builtins.readFile ../../../../wabi/presets/gruvbox.toml)).colors;
      fallbackTheme = (pkgs.formats.toml { }).generate "doty-strata-fallback.toml" {
        name = "Doty";
        background = fallback.surface;
        surface = fallback.surface_container;
        text = fallback.on_surface;
        accent = fallback.primary;
        danger = fallback.error;
        muted = fallback.surface_container;
        highlight = fallback.surface_variant;
        border = fallback.surface_variant;
        dim_text = fallback.on_surface_variant;
      };
    in
    {
      packages.strata = inputs.strata.packages.${system}.strata;
      packages.strata-theme = pkgs.writeShellApplication {
        name = "doty-strata-theme";
        runtimeInputs = with pkgs; [
          coreutils
          diffutils
          jq
        ];
        text = ''
          config_dir="''${XDG_CONFIG_HOME:-$HOME/.config}/strata"
          palette="$HOME/.cache/quickshell/colors.json"
          theme="$config_dir/themes/doty.toml"

          mkdir -p "$config_dir/themes"
          if [[ ! -e "$theme" || -r "$palette" ]]; then
            temporary=$(mktemp "$config_dir/themes/.doty.XXXXXX")
            trap 'rm -f "$temporary"' EXIT
            if [[ -r "$palette" ]]; then
              jq -er -f ${./theme.jq} "$palette" > "$temporary"
            else
              cat ${fallbackTheme} > "$temporary"
            fi
            if ! cmp -s "$temporary" "$theme"; then
              mv -fT "$temporary" "$theme"
            fi
          fi

          settings="$config_dir/settings.toml"
          if [[ ! -e "$settings" && ! -L "$settings" ]]; then
            (set -o noclobber; printf '%s\n' 'theme = "doty"' 'mode = "theme"' > "$settings") || [[ -e "$settings" ]]
          fi
        '';
      };
    };

  flake.nixosModules.parazeeknovaStrata =
    { pkgs, lib, ... }:
    let
      packages = self.packages.${pkgs.stdenv.hostPlatform.system};
      inherit (packages) strata;
      updateTheme = lib.getExe packages.strata-theme;
      desktopId = "io.github.lgse.Strata.desktop";
      fileChoosers = [
        "strata"
        "gtk"
      ];
    in
    {
      environment.systemPackages = [ strata ];
      services.dbus.packages = [ strata.fileManagerService ];
      xdg.mime.defaultApplications."inode/directory" = [ desktopId ];

      xdg.portal = {
        extraPortals = [ strata.fileChooserPortal ];
        config = {
          common."org.freedesktop.impl.portal.FileChooser" = fileChoosers;
          hyprland = {
            default = [
              "hyprland"
              "gtk"
            ];
            "org.freedesktop.impl.portal.FileChooser" = fileChoosers;
          };
        };
      };

      home-manager.users.parazeeknova = {
        home.activation.strataMigration = inputs.home-manager.lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          run ${updateTheme}

          # User MIME associations take precedence over the NixOS defaults.
          mimeapps="''${XDG_CONFIG_HOME:-$HOME/.config}/mimeapps.list"
          if [[ -f "$mimeapps" && ! -L "$mimeapps" ]] &&
            ${pkgs.gnugrep}/bin/grep -Eq '^inode/directory=com[.]thisisgm[.]flea[.]desktop;?$' "$mimeapps"; then
            run ${pkgs.gnused}/bin/sed -i -E '/^\[Default Applications\]$/,/^\[/ s@^inode/directory=com[.]thisisgm[.]flea[.]desktop(;?)$@inode/directory=${desktopId}\1@' "$mimeapps"
          fi
        '';

        systemd.user = {
          services.strata-theme = {
            Unit.Description = "Apply the Doty palette to Strata";
            Service = {
              Type = "oneshot";
              ExecStart = updateTheme;
            };
            Install.WantedBy = [ "default.target" ];
          };
          paths.strata-theme = {
            Unit.Description = "Watch for Doty palette changes";
            Path.PathChanged = "%h/.cache/quickshell/colors.json";
            Install.WantedBy = [ "default.target" ];
          };
        };
      };
    };
}
