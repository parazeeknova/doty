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

      home-manager.users.parazeeknova.programs.fish = {
        enable = true;
        plugins = with pkgs.fishPlugins; [
          {
            name = "fzf";
            src = fzf.src;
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
