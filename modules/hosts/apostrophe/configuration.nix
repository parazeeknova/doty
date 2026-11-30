{ self, inputs, ... }: {

  flake.nixosModules.apostropheConfiguration =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    {
      imports = [
        self.nixosModules.apostropheHardware
        self.nixosModules.apostropheStorage
        self.nixosModules.apostropheWindows
        self.nixosModules.apostropheVirtualization
        inputs.home-manager.nixosModules.home-manager
        inputs.sops-nix.nixosModules.sops
        self.nixosModules.apostrophePackages
        self.nixosModules.apostropheFans
      ]
      ++ (builtins.attrValues (
        lib.filterAttrs (
          name: _:
          lib.hasPrefix "parazeeknova" name
          && !(lib.hasSuffix "Env" name || lib.hasSuffix "Aliases" name || lib.hasSuffix "Functions" name)
        ) self.nixosModules
      ));

      nix.settings.experimental-features = [
        "nix-command"
        "flakes"
      ];
      nix.settings.substituters = [
        "https://cache.nixos-cuda.org"
        "https://cache.lantian.pub/lantian"
        "https://cache.nixos.org"
      ];
      nix.settings.trusted-public-keys = [
        "cache.nixos-cuda.org:74DUi4Ye579gUqzH4ziL9IyiJBlDpMRn9MBN8oNan9M="
        "lantian:WVGO7vsRMSEN+h7Lp7kv6SAmrkEXgUGbbXm7jMDjBuQ="
        "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="
      ];
      nix.settings.trusted-users = [
        "root"
        "parazeeknova"
      ];

      # -- Boot --
      boot.loader.systemd-boot.enable = false;
      boot.loader.limine.enable = true;
      boot.loader.limine.efiInstallAsRemovable = false;
      boot.loader.limine.secureBoot = {
        enable = true;
        autoGenerateKeys = true;
        autoEnrollKeys.enable = false;
      };
      boot.loader.limine.extraConfig = builtins.readFile ../../../modules/features/wm/theming/limine-theme.conf;
      boot.loader.efi.canTouchEfiVariables = true;
      # Use CachyOS's pinned package set for the tuned kernel and its modules.
      boot.kernelPackages =
        inputs.nix-cachyos-kernel.legacyPackages.${pkgs.stdenv.hostPlatform.system}.linuxPackages-cachyos-latest-lto-x86_64-v3;

      # Make sched-ext schedulers available on demand. The kernel's scheduler
      # remains active until a scheduler is selected through the loader.
      services.scx-loader.enable = true;
      services.scx-loader.config.default_mode = "Auto";
      # Update the lock file explicitly so the kernel and NVIDIA driver can
      # be checked together before booting into the next generation.
      system.autoUpgrade.enable = false;

      # -- Automatic cleanup --
      nix.gc.automatic = true;
      nix.gc.dates = "daily";
      nix.gc.options = "--delete-older-than 14d";
      nix.settings.auto-optimise-store = true;

      # -- Storage Optimization --
      services.fstrim.enable = true;

      # -- Networking --
      networking.hostName = "apostrophe";
      networking.networkmanager = {
        enable = true;
        # Keep the AX201 awake while connected, including on battery.
        wifi.powersave = false;
        wifi.scanRandMacAddress = false;
      };

      # -- Locale --
      time.timeZone = "Asia/Kolkata";
      i18n.defaultLocale = "en_IN";
      i18n.extraLocaleSettings = {
        LC_ADDRESS = "en_IN";
        LC_IDENTIFICATION = "en_IN";
        LC_MEASUREMENT = "en_IN";
        LC_MONETARY = "en_IN";
        LC_NAME = "en_IN";
        LC_NUMERIC = "en_IN";
        LC_PAPER = "en_IN";
        LC_TELEPHONE = "en_IN";
        LC_TIME = "en_IN";
      };

      # -- Auto Login (TTY) --
      services.getty.autologinUser = "parazeeknova";

      # -- Security --
      security.sudo.extraConfig = ''
        Defaults pwfeedback
        Defaults insults
      '';
      security.pki.certificateFiles = [
        ../../../certs/portless-ca.pem
      ];

      # -- Audio --
      services.pulseaudio.enable = false;
      security.rtkit.enable = true;
      services.pipewire = {
        enable = true;
        alsa.enable = true;
        alsa.support32Bit = true;
        pulse.enable = true;
      };

      # -- Services --
      services.cloudflare-warp.enable = true;
      services.gnome.gnome-keyring.enable = true;
      services.gnome.at-spi2-core.enable = true;
      services.blueman.enable = true;
      services.upower.enable = true;
      services.tumbler.enable = true;
      services.gvfs.enable = true;
      services.udisks2.enable = true;
      services.asusd = {
        enable = true;
        # Stop asusd from force-switching the platform profile on AC/DC change.
        # The quickshell battery popup owns profile automation; when its
        # "auto power control" toggle is off, the manually selected profile
        # (e.g. Performance) must stick across plug/unplug. Upstream defaults
        # are change_* = true, which overrides a manual profile with Quiet
        # on battery and Performance on AC behind the widget's back.
        # NOTE: this takes ownership of /etc/asusd/asusd.ron, so runtime
        # changes asusd would persist itself there (e.g. charge-control
        # threshold via asusctl) must be mirrored here instead.
        asusdConfig.text = ''
          (
              charge_control_end_threshold: 100,
              base_charge_control_end_threshold: 0,
              disable_nvidia_powerd_on_battery: true,
              ac_command: "",
              bat_command: "",
              platform_profile_linked_epp: true,
              platform_profile_on_battery: Quiet,
              change_platform_profile_on_battery: false,
              platform_profile_on_ac: Performance,
              change_platform_profile_on_ac: false,
              profile_quiet_epp: Power,
              profile_balanced_epp: BalancePower,
              profile_custom_epp: Performance,
              profile_performance_epp: Performance,
              ac_profile_tunings: {
                  Balanced: (
                      enabled: false,
                      group: {},
                  ),
                  Performance: (
                      enabled: false,
                      group: {},
                  ),
                  Quiet: (
                      enabled: false,
                      group: {},
                  ),
              },
              dc_profile_tunings: {
                  Balanced: (
                      enabled: false,
                      group: {},
                  ),
                  Quiet: (
                      enabled: false,
                      group: {},
                  ),
                  Performance: (
                      enabled: false,
                      group: {},
                  ),
              },
              armoury_settings: {},
          )
        '';
      };
      services.logind.settings = {
        Login = {
          HandlePowerKey = "ignore";
        };
      };

      # -- Bluetooth --
      hardware.bluetooth.enable = true;

      # -- File Manager & Thumbnails --
      programs.thunar = {
        enable = true;
        plugins = with pkgs; [
          thunar-volman
          thunar-archive-plugin
          thunar-vcs-plugin
          thunar-shares-plugin
          thunar-media-tags-plugin
        ];
      };

      environment.pathsToLink = [ "/share/thumbnailers" ];

      # -- Graphics (ASUS firmware MUX set to Ultimate) --
      services.xserver.videoDrivers = [ "nvidia" ];
      hardware.graphics.enable = true;
      hardware.nvidia = {
        modesetting.enable = true;
        open = true;
        nvidiaSettings = true;
        powerManagement = {
          # NixOS configures VRAM preservation and the driver suspend hooks.
          enable = true;
          # Finegrained runtime PM requires PRIME offload; must stay off in dGPU-only mode.
          finegrained = false;
        };
        # Match the driver selection tested by the CachyOS Nix packaging.
        package = config.boot.kernelPackages.nvidiaPackages.latest;
        # The Windows AC Manual preset requests 25 W of Dynamic Boost.
        # Linux nvidia-powerd negotiates its own limit with the firmware.
        dynamicBoost.enable = true;
        # Keep the dGPU initialized when the graphical session has no clients.
        nvidiaPersistenced = true;
      };

      # Limit simultaneous build jobs and each job's advertised thread count.
      nix.settings.max-jobs = 4;
      nix.settings.cores = 4;

      # -- Input --
      services.libinput.enable = true;

      # -- User --
      users.users."parazeeknova" = {
        isNormalUser = true;
        uid = 1000;
        description = "przknv.cc";
        linger = true;
        extraGroups = [
          "networkmanager"
          "wheel"
          "podman"
          "libvirtd"
          "kvm"
          "adbusers"
        ];
        shell = pkgs.fish;
      };

      users.groups.adbusers = { };

      # -- Polkit & Sudo rules for systemctl --
      security.sudo.extraRules = [
        {
          users = [ "parazeeknova" ];
          commands = [
            {
              command = "/run/current-system/sw/bin/systemctl";
              options = [ "NOPASSWD" ];
            }
          ];
        }
      ];
      security.polkit.extraConfig = ''
        polkit.addRule(function(action, subject) {
            if ((action.id == "org.freedesktop.systemd1.manage-units" ||
                 action.id == "org.freedesktop.systemd1.manage-unit-files") &&
                subject.user == "parazeeknova") {
                return polkit.Result.YES;
            }
        });
      '';

      # -- Misc --
      nixpkgs.config.allowUnfree = true;
      # gtk2 is scheduled for removal before NixOS 27.05 (nixpkgs#410814) and
      # evaluating it is now a hard error. onlyoffice still needs it, so warn
      # instead of failing. TODO: drop this once onlyoffice migrates off gtk2.
      nixpkgs.config.problems.handlers."gtk+".broken = "warn";
      nixpkgs.config.android_sdk.accept_license = true;
      nixpkgs.config.permittedInsecurePackages = [
        "electron-40.10.5"
        "electron-39.8.10"
        "electron-39.8.1"
      ];
      nixpkgs.overlays = [
        inputs.vscode-insiders.overlays.default
        (final: prev: {
          hyprland = prev.hyprland.overrideAttrs (oldAttrs: {
            buildInputs = (oldAttrs.buildInputs or [ ]) ++ [ prev.glaze ];
            postPatch = (oldAttrs.postPatch or "") + ''
              sed -i 's/find_package(glaze 7\.\.\.<8 QUIET)/find_package(glaze QUIET)/g' CMakeLists.txt
            '';
          });
          thunar-unwrapped = prev.thunar-unwrapped.overrideAttrs (oldAttrs: {
            postPatch = (oldAttrs.postPatch or "") + ''
              sed -i 's/#define BORDER_RADIUS 8/#define BORDER_RADIUS 0/g' thunar/thunar-util.c
            '';
          });
        })
      ];
      programs.nix-ld = {
        enable = true;
        libraries = with pkgs; [
          stdenv.cc.cc.lib
          zlib
          glib
          libx11
          libxi
          libxtst
          libxext
          libxrandr
          libxcursor
          libxfixes
          libxrender
          libxcomposite
          libxdamage
          libxcb
          libxkbcommon
          libxkbfile
          libxshmfence
          alsa-lib
          libdrm
          libgbm
          mesa
          nss
          nspr
          cairo
          pango
          atk
          at-spi2-atk
          at-spi2-core
          gtk3
          gdk-pixbuf
          udev
          vulkan-loader
          libGL
          openssl
          curl
        ];
      };

      # -- Fix hardcoded /usr/share/applications for non-Nix binaries --
      systemd.tmpfiles.rules = [
        "d /usr/share 0755 root root -"
        "L /usr/share/applications - - - - /run/current-system/sw/share/applications"
      ];

      # Some installers (hermes cua-driver, etc.) hardcode /bin/bash, but
      # NixOS has no FHS /bin. Mirror the built-in `binsh` activation snippet
      # to provide /bin/bash for those scripts.
      system.activationScripts.binbash = lib.mkAfter ''
        ln -sfn ${pkgs.bashInteractive}/bin/bash /bin/.bash.tmp
        mv /bin/.bash.tmp /bin/bash # atomically replace /bin/bash
      '';

      # -- SOPS Decryption Config --
      sops.defaultSopsFile = ../../../secrets/secrets.yaml;
      sops.age.keyFile = "${config.users.users.parazeeknova.home}/.config/sops/age/keys.txt";
      sops.secrets.mail-accounts = {
        path = "/run/secrets/mail-accounts.json";
        owner = config.users.users.parazeeknova.name;
        group = "users";
        mode = "0400";
      };
      sops.secrets.github-token = {
        path = "/run/secrets/github-token";
        owner = config.users.users.parazeeknova.name;
        group = "users";
        mode = "0400";
      };
      sops.secrets.context7-api-key = {
        path = "/run/secrets/context7-api-key";
        owner = config.users.users.parazeeknova.name;
        group = "users";
        mode = "0400";
      };
      sops.secrets.modal-api-key = {
        path = "/run/secrets/modal-api-key";
        owner = config.users.users.parazeeknova.name;
        group = "users";
        mode = "0400";
      };
      sops.secrets.openrouter-api-key = {
        path = "/run/secrets/openrouter-api-key";
        owner = config.users.users.parazeeknova.name;
        group = "users";
        mode = "0400";
      };
      sops.secrets.anthropic-api-key = {
        path = "/run/secrets/anthropic-api-key";
        owner = config.users.users.parazeeknova.name;
        group = "users";
        mode = "0400";
      };
      sops.secrets.tinyfish-api-key = {
        path = "/run/secrets/tinyfish-api-key";
        owner = config.users.users.parazeeknova.name;
        group = "users";
        mode = "0400";
      };
      sops.secrets.merge-gateway-api-key = {
        path = "/run/secrets/merge-gateway-api-key";
        owner = config.users.users.parazeeknova.name;
        group = "users";
        mode = "0400";
      };
      sops.secrets.generalcompute-api-key = {
        path = "/run/secrets/generalcompute-api-key";
        owner = config.users.users.parazeeknova.name;
        group = "users";
        mode = "0400";
      };
      sops.secrets.gemini-api-key = {
        path = "/run/secrets/gemini-api-key";
        owner = config.users.users.parazeeknova.name;
        group = "users";
        mode = "0400";
      };
      sops.secrets.supermemory-api-key = {
        path = "/run/secrets/supermemory-api-key";
        owner = config.users.users.parazeeknova.name;
        group = "users";
        mode = "0400";
      };
      sops.secrets.supermemory-codex-api-key = {
        path = "/run/secrets/supermemory-codex-api-key";
        owner = config.users.users.parazeeknova.name;
        group = "users";
        mode = "0400";
      };
      # -- Merge Gateway per-account keys (mg_popup, N=1..6) --
      sops.secrets.mg-mgmt-key-1 = {
        path = "/run/secrets/mg-mgmt-key-1";
        owner = config.users.users.parazeeknova.name;
        group = "users";
        mode = "0400";
      };
      sops.secrets.mg-gateway-key-1 = {
        path = "/run/secrets/mg-gateway-key-1";
        owner = config.users.users.parazeeknova.name;
        group = "users";
        mode = "0400";
      };
      sops.secrets.mg-mgmt-key-2 = {
        path = "/run/secrets/mg-mgmt-key-2";
        owner = config.users.users.parazeeknova.name;
        group = "users";
        mode = "0400";
      };
      sops.secrets.mg-gateway-key-2 = {
        path = "/run/secrets/mg-gateway-key-2";
        owner = config.users.users.parazeeknova.name;
        group = "users";
        mode = "0400";
      };
      sops.secrets.mg-mgmt-key-3 = {
        path = "/run/secrets/mg-mgmt-key-3";
        owner = config.users.users.parazeeknova.name;
        group = "users";
        mode = "0400";
      };
      sops.secrets.mg-gateway-key-3 = {
        path = "/run/secrets/mg-gateway-key-3";
        owner = config.users.users.parazeeknova.name;
        group = "users";
        mode = "0400";
      };
      sops.secrets.mg-mgmt-key-4 = {
        path = "/run/secrets/mg-mgmt-key-4";
        owner = config.users.users.parazeeknova.name;
        group = "users";
        mode = "0400";
      };
      sops.secrets.mg-gateway-key-4 = {
        path = "/run/secrets/mg-gateway-key-4";
        owner = config.users.users.parazeeknova.name;
        group = "users";
        mode = "0400";
      };
      sops.secrets.mg-mgmt-key-5 = {
        path = "/run/secrets/mg-mgmt-key-5";
        owner = config.users.users.parazeeknova.name;
        group = "users";
        mode = "0400";
      };
      sops.secrets.mg-gateway-key-5 = {
        path = "/run/secrets/mg-gateway-key-5";
        owner = config.users.users.parazeeknova.name;
        group = "users";
        mode = "0400";
      };
      sops.secrets.mg-mgmt-key-6 = {
        path = "/run/secrets/mg-mgmt-key-6";
        owner = config.users.users.parazeeknova.name;
        group = "users";
        mode = "0400";
      };
      sops.secrets.mg-gateway-key-6 = {
        path = "/run/secrets/mg-gateway-key-6";
        owner = config.users.users.parazeeknova.name;
        group = "users";
        mode = "0400";
      };

      system.stateVersion = "26.05";
    };
}
