{ self, inputs, ... }: {

  flake.nixosModules.parazeeknovaHome =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    {

      home-manager = {
        useGlobalPkgs = true;
        useUserPackages = true;
        backupFileExtension = "bak";
        users.parazeeknova = { osConfig, pkgs, ... }: {
          imports = [
            inputs.sops-nix.homeManagerModules.sops
          ];

          sops = lib.mkIf osConfig.apostrophe.secrets.enable {
            defaultSopsFile = ../../secrets/secrets.yaml;
            age.keyFile = "/home/parazeeknova/.config/sops/age/keys.txt";
          };

          home = {
            username = "parazeeknova";
            homeDirectory = "/home/parazeeknova";
            stateVersion = "26.11";
          };

          programs.home-manager.enable = true;

          # -- Systemd User Services --
          systemd.user.sessionVariables.SSH_AUTH_SOCK = "$XDG_RUNTIME_DIR/ssh-agent.socket";

          # The agent process starts before its socket is ready for clients.
          systemd.user.services.ssh-agent = {
            Unit.Description = "SSH key agent";
            Service = {
              Type = "exec";
              Environment = "SSH_AUTH_SOCK=%t/ssh-agent.socket";
              ExecStart = "${pkgs.openssh}/bin/ssh-agent -D -a %t/ssh-agent.socket -t 12h";
              ExecStartPost = "${pkgs.writeShellScript "wait-for-ssh-agent" ''
                for (( attempt = 0; attempt < 50; attempt++ )); do
                  status=0
                  ${pkgs.openssh}/bin/ssh-add -l >/dev/null 2>&1 || status=$?
                  if (( status == 0 || status == 1 )); then
                    exit 0
                  fi
                  ${pkgs.coreutils}/bin/sleep 0.1
                done
                echo 'SSH agent did not become ready' >&2
                exit 1
              ''}";
            };
            Install = {
              WantedBy = [ "default.target" ];
            };
          };

          systemd.user.services.battery-logger = {
            Unit = {
              Description = "Log battery discharge rate to history.json";
              After = [ "basic.target" ];
            };
            Service = {
              Type = "oneshot";
              ExecStart = "%h/.config/quickshell/battery_popup/log_battery";
            };
          };

          systemd.user.timers.battery-logger = {
            Unit = {
              Description = "Log battery discharge rate timer";
            };
            Timer = {
              OnBootSec = "1min";
              OnUnitActiveSec = "6min";
              AccuracySec = "1s";
            };
            Install = {
              WantedBy = [ "timers.target" ];
            };
          };
        };
      };
    };
}
