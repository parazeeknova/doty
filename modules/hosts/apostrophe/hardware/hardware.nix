{ self, inputs, ... }: {

  flake.nixosModules.apostropheHardware =
    {
      lib,
      config,
      modulesPath,
      pkgs,
      ...
    }:
    let
      freezeSampler = self.packages.${pkgs.stdenv.hostPlatform.system}.doty-freeze-sample;
    in
    {
      imports = [
        (modulesPath + "/installer/scan/not-detected.nix")
        {
          options.apostrophe.wifiLegacyMode = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = "Apply the previous Intel AX201 workaround for unstable 802.11ax connections.";
          };
        }
      ];

      boot.initrd.availableKernelModules = [
        "xhci_pci"
        "thunderbolt"
        "vmd"
        "nvme"
        "usb_storage"
        "sd_mod"
      ];
      boot.initrd.kernelModules = [ ];
      boot.kernelModules = [ "kvm-intel" ];
      boot.extraModulePackages = [ ];

      nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";
      hardware.cpu.intel.updateMicrocode = lib.mkDefault true;
      hardware.enableRedistributableFirmware = lib.mkDefault true;

      # The two 16 GiB DDR5-4800 SO-DIMMs use firmware memory training.
      # Keep the SPD temperature sensor disabled for the previous resume issue.
      boot.blacklistedKernelModules = [ "spd5118" ];
      zramSwap = {
        enable = config.swapDevices == [ ];
        algorithm = "zstd";
        memoryPercent = 25; # Roughly 8 GiB of logical swap with 32 GiB installed.
      };
      # If installation storage declares encrypted disk swap, use it with the
      # NixOS zswap defaults instead of compressing the same pages twice.
      boot.zswap.enable = config.swapDevices != [ ];
      boot.kernelParams = lib.optional config.zramSwap.enable "zswap.enabled=0";
      boot.kernel.sysctl."vm.swappiness" = lib.mkIf config.zramSwap.enable 100;

      systemd.oomd.enable = true;

      # Keep a short record leading up to a machine freeze and allow SysRq
      # diagnostic dumps from the keyboard in addition to filesystem sync.
      boot.kernel.sysctl."kernel.sysrq" = 24;
      services.journald.settings.Journal = {
        Storage = "persistent";
        SystemMaxUse = "512M";
        SyncIntervalSec = "15s";
      };
      environment.systemPackages = [ freezeSampler ];
      systemd.services.doty-freeze-sample = {
        description = "Sample Linux resource pressure and freeze diagnostics";
        serviceConfig = {
          Type = "oneshot";
          DynamicUser = true;
          TimeoutStartSec = "5s";
          SyslogIdentifier = "doty-freeze-sample";
          ExecStart = "${lib.getExe freezeSampler} sample";
        };
      };
      systemd.timers.doty-freeze-sample = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = "15s";
          OnUnitActiveSec = "15s";
          AccuracySec = "1s";
        };
      };
      # Large scratch files from builds should use disk space.
      boot.tmp = {
        useTmpfs = false;
        cleanOnBoot = true;
      };

      # Keep the previous AX201 workaround for unstable HE aggregation.
      boot.extraModprobeConfig = lib.concatLines (
        [
          "options iwlwifi power_save=0"
          "options iwlmvm power_scheme=1"
        ]
        ++ lib.optional config.apostrophe.wifiLegacyMode "options iwlwifi disable_11ax=1 11n_disable=8"
      );

      # Apply the AX201 runtime PM workaround when the PCI device appears
      # and again after the driver binds, independent of its PCI address.
      services.udev.extraRules = ''
        ACTION=="add|bind|change", SUBSYSTEM=="pci", ATTR{vendor}=="0x8086", ATTR{device}=="0x51f0", TEST=="power/control", ATTR{power/control}="on"
      '';
    };
}
