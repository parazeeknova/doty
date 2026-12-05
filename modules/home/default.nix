{ self, inputs, ... }: {

  flake.nixosModules.parazeeknovaHome =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    let
      mimeDefaults = import ./_data/mime_defaults.nix;
      mimeTypesByDesktop = lib.groupBy (mime: mimeDefaults.${mime}) (builtins.attrNames mimeDefaults);
    in
    {
      xdg.mime.defaultApplications = lib.mapAttrs (_: desktop: [ desktop ]) mimeDefaults;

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

          home.activation.dotyWebApps = inputs.home-manager.lib.hm.dag.entryAfter [ "installPackages" ] ''
            # Older Wabi installs linked the interactive launcher to a snapshot
            # that could shadow the NixOS package after a system switch.
            wabi_launcher="$HOME/.local/bin/wabi-desktop"
            if [ "$(readlink "$wabi_launcher")" = "$HOME/.local/state/wabi/desktop-package/bin/wabi-desktop" ]; then
              run ln -sfnT /run/current-system/sw/bin/wabi-desktop "$wabi_launcher"
            fi
            run ${
              self.packages.${pkgs.stdenv.hostPlatform.system}.wabi-desktop
            }/bin/wabi-desktop webapp defaults
          '';

          home.activation.dotyMimeDefaults =
            inputs.home-manager.lib.hm.dag.entryAfter [ "installPackages" ]
              ''
                apply_mime_defaults() {
                  local desktop="$1" mime
                  local profile="/etc/profiles/per-user/parazeeknova"
                  shift

                  # The system activation service has no desktop session environment.
                  for mime; do
                    if ! run env \
                      "XDG_DATA_DIRS=$profile/share:/run/current-system/sw/share:''${XDG_DATA_DIRS:-/usr/local/share:/usr/share}" \
                      "PATH=$profile/bin:/run/current-system/sw/bin:$PATH" \
                      ${pkgs.glib.bin}/bin/gio mime "$mime" "$desktop"; then
                      warnEcho "Skipping remaining Doty MIME defaults for $desktop"
                      break
                    fi
                  done
                }

                ${lib.concatStringsSep "\n" (
                  lib.mapAttrsToList (
                    desktop: types: "apply_mime_defaults ${lib.escapeShellArgs ([ desktop ] ++ types)}"
                  ) mimeTypesByDesktop
                )}
              '';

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

          systemd.user.services.doty-hypridle = {
            Unit = {
              Description = "Manage Hyprland idle and pre-sleep locking";
              PartOf = [ "graphical-session.target" ];
            };
            Service = {
              ExecStart = "${pkgs.hypridle}/bin/hypridle -c ${../features/wm/hyprland/hypr/hypridle.conf}";
              Restart = "on-failure";
              RestartSec = "3s";
            };
            Install.WantedBy = [ "graphical-session.target" ];
          };

          systemd.user.services.doty-caffeine = {
            Unit = {
              Description = "Keep the graphical session awake";
              ConditionPathExists = "%h/.cache/caffeine-active";
              PartOf = [ "graphical-session.target" ];
            };
            Service.ExecStart = "${pkgs.systemd}/bin/systemd-inhibit --what=idle:sleep --mode=block --who=Doty --why=Caffeine ${pkgs.coreutils}/bin/sleep infinity";
            Install.WantedBy = [ "graphical-session.target" ];
          };

          systemd.user.services.doty-screensaver-inhibit = {
            Unit = {
              Description = "Bridge org.freedesktop.ScreenSaver inhibits to systemd idle locks";
              PartOf = [ "graphical-session.target" ];
            };
            Service = {
              Type = "exec";
              ExecStart = "%h/.local/bin/screensaver_inhibit";
              Restart = "on-failure";
              RestartSec = "3s";
            };
            Install.WantedBy = [ "graphical-session.target" ];
          };

          systemd.user.services.doty-battery-automation = {
            Unit = {
              Description = "Manage ASUS charging and battery power presets";
              PartOf = [ "graphical-session.target" ];
            };
            Service = {
              Type = "exec";
              ExecStart = "%h/.config/quickshell/battery_popup/battery_daemon";
              Environment = [
                "DOTY_BATTERY_LOW_SOUND=${pkgs.sound-theme-freedesktop}/share/sounds/freedesktop/stereo/dialog-warning.oga"
              ];
              Restart = "on-failure";
              RestartSec = "3s";
            };
            Install.WantedBy = [ "graphical-session.target" ];
          };

          systemd.user.services.battery-logger = {
            Unit = {
              Description = "Record battery level and AC usage";
              After = [ "basic.target" ];
            };
            Service = {
              Type = "oneshot";
              ExecStart = "%h/.config/quickshell/battery_popup/log_battery";
            };
          };

          systemd.user.timers.battery-logger = {
            Unit = {
              Description = "Battery history sampling timer";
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
