{ ... }:
{
  flake.nixosModules.apostropheGpuUnlock =
    {
      config,
      lib,
      ...
    }:
    let
      cfg = config.apos.gpuUnlock;

      # nixpkgs' gpu-unlock (config.boot.kernelPackages.gpu-unlock, pinned to
      # upstream 7eb51bc) builds from the same rev as ref/gpu-unlock. That rev
      # is missing this laptop's GA106M PCI ID 0x2520 in recipes.c (upstream
      # issue #312), so stock it would load and skip the card. Add the ID with
      # a local patch instead of vendoring a fork; when a future nixpkgs pin
      # carries 0x2520 upstream this patch stops applying and should be dropped.
      # The firmware package needs no patch: it only extracts NVIDIA blobs.
      gpuUnlockModule = config.boot.kernelPackages.gpu-unlock.overrideAttrs (old: {
        patches = (old.patches or [ ]) ++ [ ./gpu-unlock-2520.patch ];
      });
      gpuUnlockFirmware = config.boot.kernelPackages.gpu-unlock.firmware;
    in
    {
      options.apos.gpuUnlock = {
        enable = lib.mkEnableOption ''
          gpu-unlock: full-rate FP16/BF16/TF32 tensor cores on GeForce. Loads
          gpu_unlock in the initrd systemd stage, before udev can bind nvidia.
          After reboot verify with: journalctl -k -b --grep=gpu_unlock
        '';

        targets = lib.mkOption {
          type = lib.types.str;
          default = "0000:01:00.0";
          description = ''
            gpu_unlock.targets value: "all" or comma-separated full PCI
            addresses from lspci -D. Defaults to this laptop's RTX 3060
            Mobile at 0000:01:00.0 so no other card is ever unlocked by accident.
          '';
        };

        disableDynamicPowerManagement = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = ''
            Set NVreg_DynamicPowerManagement=0x00. A laptop dGPU that powers
            off loses the unlock, and upstream's successful 0x2520 laptop
            reports all needed this. Costs idle power; turn off if the
            unlock survives idle/resume without it (check the kernel log).
          '';
        };
      };

      config = lib.mkIf cfg.enable {
        # The extracted firmware is unfree; the host already allows unfree.
        nixpkgs.config.allowUnfree = lib.mkDefault true;

        boot.extraModulePackages = [ gpuUnlockModule ];
        hardware.firmware = [ gpuUnlockFirmware ];

        # Available in the initrd for the service below; deliberately not in
        # boot.kernelModules, which would load it in stage 2, after nvidia
        # has bound the card and unlocking is too late.
        boot.initrd.availableKernelModules = [ "gpu_unlock" ];
        boot.kernelParams = [ "gpu_unlock.targets=${cfg.targets}" ];

        boot.extraModprobeConfig = lib.optionalString cfg.disableDynamicPowerManagement ''
          options nvidia NVreg_DynamicPowerManagement=0x00
        '';

        # Load gpu_unlock before systemd-modules-load/udev can load nvidia or
        # another driver. Merely listing the module for the initrd does not
        # guarantee that ordering; the module's firmware declarations pull
        # the assets into the initrd. Wiring verbatim from the nixpkgs CUDA
        # docs (gpu-unlock section).
        boot.initrd.systemd.services.gpu-unlock = {
          description = "Unlock NVIDIA GPU tensor core throughput";
          wantedBy = [ "sysinit.target" ];
          before = [
            "sysinit.target"
            "systemd-modules-load.service"
            "systemd-udevd.service"
            "systemd-udev-trigger.service"
          ];
          unitConfig.DefaultDependencies = false;
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            ExecStart = "/bin/modprobe gpu_unlock";
          };
        };
      };
    };
}
