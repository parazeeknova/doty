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
      unlockedStatus = "update --status=apos-unlocked";
      theme = pkgs.callPackage ../../features/wm/theming/plymouth/theme.nix-inc {
        inherit (config.console) colors;
      };
    in
    {
      # The internal panel is connected to NVIDIA in Ultimate (dGPU) mode.
      boot.initrd.kernelModules = [ "nvidia_drm" ];
      # Keep ImageDir at the same store path when Plymouth changes root.
      boot.initrd.systemd.storePaths = [ theme ];
      boot.initrd.systemd.services.apos-plymouth-unlocked = {
        description = "Start the Apostrophe Plymouth animation after unlocking disks";
        wantedBy = [ "initrd-root-fs.target" ];
        after = [
          "cryptsetup.target"
          "plymouth-start.service"
          "sysroot.mount"
        ];
        before = [ "initrd-root-fs.target" ];
        unitConfig = {
          DefaultDependencies = false;
          ConditionPathIsMountPoint = "/sysroot";
          ConditionPathExists = "/run/plymouth/pid";
        };
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "-${plymouth} ${unlockedStatus}";
          TimeoutStartSec = "1s";
        };
      };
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
        theme = "apos";
        logo = "${theme}/assets/wordmark.png";
        themePackages = [ theme ];
      };
      # Retry after switch-root in case Plymouth reloaded its theme.
      systemd.services.plymouth-read-write.serviceConfig.ExecStartPost =
        "-${timeout} 1s ${plymouth} ${unlockedStatus}";

      services.greetd = {
        greeterManagesPlymouth = true;
        package = pkgs.greetd.overrideAttrs (old: {
          patches = (old.patches or [ ]) ++ [
            ./greetd-preserve-plymouth.patch
            ./greetd-relogin.patch
          ];
        });
      };

      systemd.services.greetd = {
        environment.APOS_PLYMOUTH_HANDOFF = "1";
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

      systemd.services.apos-plymouth-handoff = {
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

      environment.etc = {
        "apos/startup-wallpaper.png".source = ../../backgrounds/japan_scene.png;
        # Called by Hyprland after preloading the wallpaper, immediately before DRM startup.
        "apos/plymouth-handoff".source = pkgs.writeShellScript "apos-plymouth-handoff" ''
          [ "''${XDG_VTNR:-}" = 1 ] && [ -e /run/plymouth/pid ] || exit 0
          exec ${timeout} 3s ${systemctl} --no-ask-password start apos-plymouth-handoff.service
        '';
      };
    };
}
