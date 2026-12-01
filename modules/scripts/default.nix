{ self, inputs, ... }:

let
  repo = "/home/parazeeknova/doty";
  scriptsDir = "${repo}/modules/scripts";
in
{

  flake.nixosModules.parazeeknovaScripts =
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

          sd-gen-bin = pkgs.writeShellScriptBin "sd_gen" ''
            exec ${scriptsDir}/sd_gen "$@"
          '';

          sd-gen-dash-bin = pkgs.writeShellScriptBin "sd-gen" ''
            exec ${scriptsDir}/sd_gen "$@"
          '';

          doty-notify-bin = pkgs.writeShellScriptBin "doty-notify" ''
            exec ${scriptsDir}/doty-notify "$@"
          '';

          doty-notify-ctl-bin = pkgs.writeShellScriptBin "doty-notify-ctl" ''
            exec ${scriptsDir}/doty-notify-ctl "$@"
          '';
        in
        {
          home.packages = [
            sd-gen-bin
            sd-gen-dash-bin
            doty-notify-bin
            doty-notify-ctl-bin
          ];

          home.file = {
            "scripts/sd_gen".source = mkOutOfStoreSymlink "${scriptsDir}/sd_gen";
            "scripts/kbd_aura".source = mkOutOfStoreSymlink "${scriptsDir}/kbd_aura";
            "scripts/presets_lister".source = mkOutOfStoreSymlink "${scriptsDir}/presets_lister";
            "scripts/set_wallpaper".source = mkOutOfStoreSymlink "${scriptsDir}/set_wallpaper";
            "scripts/set_wallpaper_bin".source = mkOutOfStoreSymlink "${scriptsDir}/set_wallpaper_bin";
            "scripts/theme_switcher".source = mkOutOfStoreSymlink "${scriptsDir}/theme_switcher";
            "scripts/tmux-sessionizer".source = mkOutOfStoreSymlink "${scriptsDir}/tmux-sessionizer";
            "scripts/toggle_wallpaper_pause".source =
              mkOutOfStoreSymlink "${scriptsDir}/toggle_wallpaper_pause";
            "scripts/doty-notify".source = mkOutOfStoreSymlink "${scriptsDir}/doty-notify";
            "scripts/doty-notify-ctl".source = mkOutOfStoreSymlink "${scriptsDir}/doty-notify-ctl";
            "scripts/layout_mode_switch".source = mkOutOfStoreSymlink "${scriptsDir}/layout_mode_switch";
            "scripts/load_secrets".source = mkOutOfStoreSymlink "${scriptsDir}/load_secrets";
          };
        };
    };
}
