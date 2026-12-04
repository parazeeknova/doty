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

      # Let tty1 autologin prepare the session while Plymouth still owns the VT.
      systemd.services."getty@tty1" = {
        overrideStrategy = "asDropin";
        serviceConfig = {
          TTYReset = false;
          TTYVHangup = false;
          TTYVTDisallocate = false;
        };
      };
      systemd.services.plymouth-quit.wantedBy = lib.mkForce [ ];
      systemd.services.plymouth-quit-wait.wantedBy = lib.mkForce [ ];

      # Restore the console if autologin or UWSM never reaches the handoff.
      systemd.timers.plymouth-quit = {
        wantedBy = [ "timers.target" ];
        timerConfig.OnActiveSec = "30s";
      };

      systemd.services.doty-plymouth-handoff = {
        description = "Release Plymouth for Hyprland";
        after = [ "plymouth-start.service" ];
        unitConfig.ConditionPathExists = "/run/plymouth/pid";
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${plymouth} quit --retain-splash";
          TimeoutStartSec = "5s";
        };
      };

      # UWSM prepares the user session before this hook. Plymouth releases DRM
      # here and leaves its last frame for the compositor to replace.
      systemd.user.services."wayland-wm@hyprland\\x2duwsm.desktop" = {
        overrideStrategy = "asDropin";
        serviceConfig.ExecStartPre = "-${systemctl} --no-ask-password start doty-plymouth-handoff.service";
      };
    };
}
