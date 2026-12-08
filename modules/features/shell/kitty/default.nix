{ self, inputs, ... }:

let
  repo = "/home/parazeeknova/apostrophe";
  kittyDir = "${repo}/modules/features/shell/kitty";
in
{

  flake.nixosModules.parazeeknovaKitty =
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
        in
        {

          programs.kitty = {
            enable = true;
            settings = {
              font_family = "FiraCode Nerd Font";
              italic_font = "family=\"VictorMono Nerd Font Mono\" style=Italic";
              bold_italic_font = "family=\"VictorMono Nerd Font Mono\" style=\"Bold Italic\"";
              font_size = 8.5;
              cursor_shape = "beam";
              cursor_trail = 1;
              window_margin_width = 2;
              confirm_os_window_close = 0;
              # Kitty starts tmux before Fish sets its UTF-8 locale.
              shell = "${pkgs.coreutils}/bin/env -u TMUX ${config.programs.tmux.package}/bin/tmux -u new-session -A -s monkie";
            };
            keybindings = {
              "ctrl+backspace" = "send_text all \\x1b[127;5u";
              "ctrl+c" = "copy_or_interrupt";
              "ctrl+f" =
                "launch --location=hsplit --allow-remote-control kitty +kitten search.py @active-kitty-window-id";
              "ctrl+shift+f" =
                "launch --location=hsplit --allow-remote-control kitty +kitten search.py @active-kitty-window-id";
              "page_up" = "scroll_page_up";
              "page_down" = "scroll_page_down";
              "ctrl+plus" = "change_font_size all +1";
              "ctrl+equal" = "change_font_size all +1";
              "ctrl+kp_add" = "change_font_size all +1";
              "ctrl+minus" = "change_font_size all -1";
              "ctrl+underscore" = "change_font_size all -1";
              "ctrl+kp_subtract" = "change_font_size all -1";
              "ctrl+0" = "change_font_size all 0";
              "ctrl+kp_0" = "change_font_size all 0";
            };
            extraConfig = ''
              include current-theme.conf
            '';
          };

          xdg.configFile = {
            "kitty/current-theme.conf".source =
              mkOutOfStoreSymlink "${config.home.homeDirectory}/.cache/apos/theme/kitty/current-theme.conf";
            "kitty/current-theme.conf.template".source =
              mkOutOfStoreSymlink "${kittyDir}/current-theme.conf.template";
            "kitty/search.py".source = mkOutOfStoreSymlink "${kittyDir}/search.py";
            "kitty/scroll_mark.py".source = mkOutOfStoreSymlink "${kittyDir}/scroll_mark.py";
          };
        };
    };
}
