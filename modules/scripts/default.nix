{ self, inputs, ... }:

let
  repo = "/home/parazeeknova/apostrophe";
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

          apos-notify-bin = pkgs.writeShellScriptBin "apos-notify" ''
            exec ${scriptsDir}/apos-notify "$@"
          '';

          apos-notify-ctl-bin = pkgs.writeShellScriptBin "apos-notify-ctl" ''
            exec ${scriptsDir}/apos-notify-ctl "$@"
          '';
        in
        {
          home.packages = [
            sd-gen-bin
            sd-gen-dash-bin
            apos-notify-bin
            apos-notify-ctl-bin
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
            "scripts/apos-notify".source = mkOutOfStoreSymlink "${scriptsDir}/apos-notify";
            "scripts/apos-notify-ctl".source = mkOutOfStoreSymlink "${scriptsDir}/apos-notify-ctl";
            "scripts/layout_mode_switch".source = mkOutOfStoreSymlink "${scriptsDir}/layout_mode_switch";
            "scripts/load_secrets".source = mkOutOfStoreSymlink "${scriptsDir}/load_secrets";
          };
        };
    };
}
