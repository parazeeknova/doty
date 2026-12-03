{ ... }:
{
  flake.nixosModules.apostropheBootSplash =
    {
      config,
      pkgs,
      ...
    }:
    {
      # The internal panel is connected to NVIDIA in Ultimate (dGPU) mode.
      boot.initrd.kernelModules = [ "nvidia_drm" ];
      boot.kernelParams = [
        "quiet"
        "rd.systemd.show_status=auto"
        "systemd.show_status=auto"
        "rd.udev.log_level=err"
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
    };
}
