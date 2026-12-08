{ self, inputs, ... }:

let
  repo = "/home/parazeeknova/apostrophe";
  tmuxDir = "${repo}/modules/features/shell/tmux";
in
{

  flake.nixosModules.parazeeknovaTmux =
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
          programs.tmux = {
            enable = true;
            historyLimit = 10000;
            plugins = with pkgs.tmuxPlugins; [
              cpu
              yank
              battery
              resurrect
              {
                plugin = catppuccin;
                extraConfig = ''
                  set -g @catppuccin_flavor mocha
                  set -g @catppuccin_status_background none
                  set -g @catppuccin_window_status_style none
                  set -g @catppuccin_pane_status_enabled off
                  set -g @catppuccin_pane_border_status off
                '';
              }
              sessionist
              tmux-floax
              online-status
              {
                plugin = tmux-sessionx;
                extraConfig = "set -g @sessionx-bind O";
              }
              vim-tmux-navigator
              {
                plugin = extrakto;
                extraConfig = ''
                  set -g @extrakto_key e
                  set -g @extrakto_clip_tool wl-copy
                '';
              }
              {
                plugin = continuum;
                # Load the custom status bar before Continuum adds its save hook.
                extraConfig = ''
                  if-shell '[ -r "${themeCache}/tmux/tmux.conf" ]' \
                    'source-file "${themeCache}/tmux/tmux.conf"' \
                    'source-file "${tmuxDir}/tmux.conf"'
                '';
              }
            ];
          };

          xdg.configFile = {
            "tmux/tmux.conf.template".source = mkOutOfStoreSymlink "${tmuxDir}/tmux.conf.template";
          };
        };
    };
}
