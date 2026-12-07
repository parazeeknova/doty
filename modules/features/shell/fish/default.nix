{ self, inputs, ... }: {

  flake.nixosModules.parazeeknovaFish =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    {
      imports = [
        self.nixosModules.parazeeknovaFishEnv
        self.nixosModules.parazeeknovaFishAliases
        self.nixosModules.parazeeknovaFishFunctions
      ];

      programs.fish.enable = true;

      home-manager.users.parazeeknova.home.packages = [
        self.packages.${pkgs.stdenv.hostPlatform.system}.forge
      ];
      home-manager.users.parazeeknova.xdg.configFile."fish/completions/forge.fish".text = ''
        complete --command forge --wraps cargo
        complete --command forge --no-files --condition '__fish_use_subcommand' \
          --arguments 'doctor watch store timings du'
      '';

      # Shadow the legacy vendor script on systems still running an older generation.
      home-manager.users.parazeeknova.xdg.configFile."fish/conf.d/fzf.fish".text = ''
        set -g fzf_preview_dir_cmd eza --all --color=always
      '';

      home-manager.users.parazeeknova.xdg.configFile."fish/conf.d/apos-plugins.fish".text = ''
        set -g fifc_keybinding shift-tab
        # Keep the existing ga, gd, and other Git shortcuts.
        set -gx FORGIT_NO_ALIASES 1
      '';

      home-manager.users.parazeeknova.programs.fish = {
        enable = true;
        plugins = with pkgs.fishPlugins; [
          {
            name = "fzf-fish";
            src = fzf-fish.src;
          }
          {
            name = "fifc";
            src = fifc.src;
          }
          {
            name = "forgit";
            src = forgit.src;
          }
          {
            name = "bass";
            src = bass.src;
          }
          {
            name = "done";
            src = done.src;
          }
          {
            name = "puffer";
            src = puffer.src;
          }
          {
            name = "sponge";
            src = sponge.src;
          }
          {
            name = "autopair";
            src = autopair.src;
          }
        ];
        interactiveShellInit = ''
          starship init fish | source
          zoxide init --cmd cd fish | source
          direnv hook fish | source

          fzf_configure_bindings --directory=ctrl-t --history=ctrl-r

          bind up __apos_history_up
          bind --mode insert up __apos_history_up
          bind ctrl-backspace backward-kill-word
          bind --mode insert ctrl-backspace backward-kill-word
          bind ctrl-delete kill-token
          bind --mode insert ctrl-delete kill-token

          if not set -q TMUX
              alias tmu="tmux new-session -A -s monkie"
          end
        '';
        shellInit = ''
          if test -f ~/.fish_profile
              source ~/.fish_profile
          end
        '';
      };
    };
}
