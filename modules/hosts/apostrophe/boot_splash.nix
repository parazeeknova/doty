{ ... }:
{
  flake.nixosModules.apostropheBootSplash =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      plymouth = lib.getExe' config.boot.plymouth.package "plymouth";
      systemctl = lib.getExe' config.systemd.package "systemctl";
      timeout = lib.getExe' pkgs.coreutils "timeout";
    in
    {
      # The internal panel is connected to NVIDIA in Ultimate (dGPU) mode.
      boot.initrd.kernelModules = [ "nvidia_drm" ];
      # TDX logs at priority 3. Keep it in the journal and off the console.
      boot.consoleLogLevel = 3;
      boot.kernelParams = [
        "quiet"
        "rd.systemd.show_status=no"
        "systemd.show_status=no"
        "rd.udev.log_level=err"
        "udev.log_level=err"
        "vt.global_cursor_default=0"
      ];

      boot.plymouth = {
        enable = true;
        theme = "doty";
        themePackages = [
          (pkgs.callPackage ../../features/wm/theming/plymouth/theme.nix-inc {
            inherit (config.console) colors;
          })
        ];
      };

      services.greetd = {
        greeterManagesPlymouth = true;
        package = pkgs.greetd.overrideAttrs (old: {
          patches = (old.patches or [ ]) ++ [ ./greetd-preserve-plymouth.patch ];
        });
      };

      systemd.services.greetd = {
        environment.DOTY_PLYMOUTH_HANDOFF = "1";
        # Type=idle can wait up to five seconds for unrelated startup jobs.
        serviceConfig.Type = lib.mkForce "exec";
        onFailure = [ "plymouth-quit.service" ];
      };
      systemd.services.plymouth-quit = {
        wantedBy = lib.mkForce [ ];
        unitConfig.ConditionPathExists = "/run/plymouth/pid";
      };
      systemd.services.plymouth-quit-wait.wantedBy = lib.mkForce [ ];

      # Release the console if graphical startup is skipped or stalls.
      systemd.timers.plymouth-quit = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnActiveSec = "20s";
          AccuracySec = "1s";
        };
      };

      systemd.services.doty-plymouth-handoff = {
        description = "Release the Plymouth display for Hyprland";
        after = [ "plymouth-start.service" ];
        unitConfig.ConditionPathExists = "/run/plymouth/pid";
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${plymouth} quit --retain-splash";
          TimeoutStartSec = "2s";
        };
        onFailure = [ "plymouth-quit.service" ];
      };

      # UWSM has prepared the session by this point. Plymouth must release DRM
      # before Hyprland can take it. Use the host's existing systemd authorization.
      systemd.user.services."wayland-wm@hyprland.desktop" = {
        overrideStrategy = "asDropin";
        # UWSM imports the login PATH. The default service PATH would hide
        # Hyprland from start-hyprland's execvp lookup.
        enableDefaultPath = false;
        serviceConfig.ExecStartPre = "-${timeout} 3s ${systemctl} --no-ask-password start doty-plymouth-handoff.service";
      };
    };
}
