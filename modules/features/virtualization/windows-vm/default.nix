{ self, ... }:
{
  perSystem =
    {
      pkgs,
      lib,
      buildApos,
      ...
    }:
    {
      packages.apos-windows-vm = buildApos {
        pname = "apos-windows-vm";
        version = lib.trim (builtins.readFile ../../../../VERSION);
        src = ../../../../apos;
        cargoLock.lockFile = ../../../../apos/Cargo.lock;
        cargoBuildFlags = [
          "--bin"
          "apos-windows-vm"
        ];
        cargoTestFlags = [
          "--bin"
          "apos-windows-vm"
        ];
        nativeBuildInputs = [ pkgs.makeWrapper ];
        postFixup = ''
          wrapProgram "$out/bin/apos-windows-vm" \
            --set APOS_WINDOWS_VM_START_HOOK ${./start.sh} \
            --prefix PATH : ${
              lib.makeBinPath [
                pkgs.podman
                pkgs.freerdp
                pkgs.systemd
                pkgs.xdg-utils
                pkgs.xdg-user-dirs
                pkgs.libnotify
              ]
            }
        '';
        meta.mainProgram = "apos-windows-vm";
      };
    };

  flake.nixosModules.aposWindowsVm =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.apos.windowsVm;
      package = self.packages.${pkgs.stdenv.hostPlatform.system}.apos-windows-vm;
      exe = lib.getExe package;
      format = pkgs.formats.toml { };
      policy = pkgs.writeText "apos-windows-profile.json" (
        builtins.toJSON {
          inherit (cfg) trimGuest disableWindowsUpdate;
        }
      );
      guestProfile = pkgs.runCommandLocal "apos-windows-guest-profile" { } ''
        mkdir -p "$out"
        sed 's/$/\r/' ${./guest/install.bat} > "$out/install.bat"
        cp ${./guest/apply.ps1} "$out/apply.ps1"
        cp ${policy} "$out/profile.json"
      '';
    in
    {
      options.apos.windowsVm = {
        enable = lib.mkEnableOption "the on-demand Apostrophe Windows desktop";
        ramGiB = lib.mkOption {
          type = lib.types.ints.between 4 128;
          default = 8;
          description = "Guest memory in GiB.";
        };
        vcpus = lib.mkOption {
          type = lib.types.ints.between 2 64;
          default = 4;
          description = "Guest virtual CPUs.";
        };
        diskGiB = lib.mkOption {
          type = lib.types.ints.between 64 2048;
          default = 80;
          description = "Virtual capacity of the sparse guest disk in GiB.";
        };
        storagePath = lib.mkOption {
          type = lib.types.str;
          default = ".windows";
          description = "Private VM storage directory, absolute or relative to the user's home.";
        };
        isoPath = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Local Windows 11 x64 ISO, absolute or relative to the user's home. By default, discover the ISO in Downloads.";
        };
        trimGuest = lib.mkEnableOption "removing consumer apps and disabling unused services inside Windows";
        disableWindowsUpdate = lib.mkEnableOption "blocking automatic Windows OS updates and the Windows Update interface";
        rdpPort = lib.mkOption {
          type = lib.types.ints.between 1024 65535;
          default = 13389;
          description = "Local TCP port for Remote Desktop.";
        };
        consolePort = lib.mkOption {
          type = lib.types.ints.between 1024 65535;
          default = 8006;
          description = "Local TCP port for the authenticated setup console.";
        };
      };

      config = lib.mkIf cfg.enable {
        assertions = [
          {
            assertion = pkgs.stdenv.hostPlatform.isx86_64;
            message = "apos.windowsVm requires an x86-64 KVM host.";
          }
          {
            assertion = cfg.rdpPort != cfg.consolePort;
            message = "apos.windowsVm needs distinct RDP and console ports.";
          }
        ];

        virtualisation.podman.enable = true;
        environment.etc."apos/windows-vm.toml".source = format.generate "apos-windows-vm.toml" (
          {
            ram_gib = cfg.ramGiB;
            vcpus = cfg.vcpus;
            disk_gib = cfg.diskGiB;
            storage_path = cfg.storagePath;
            rdp_port = cfg.rdpPort;
            console_port = cfg.consolePort;
            timezone = if config.time.timeZone == null then "UTC" else config.time.timeZone;
          }
          // lib.optionalAttrs (cfg.isoPath != null) { iso_path = cfg.isoPath; }
          // lib.optionalAttrs (cfg.trimGuest || cfg.disableWindowsUpdate) {
            guest_profile_path = "${guestProfile}";
          }
        );
        environment.systemPackages = [
          package
          (pkgs.makeDesktopItem {
            name = "apos-windows-vm";
            desktopName = "Windows 11 VM";
            comment = "Open the Windows desktop";
            exec = "${exe} launch";
            icon = "${./windows_11.svg}";
            categories = [
              "System"
              "Emulator"
            ];
          })
        ];

        systemd.user.services.apos-windows-vm = {
          description = "Apostrophe Windows 11 VM";
          # Launched by Apos. An upgrade takes effect at the next VM start.
          restartIfChanged = false;
          serviceConfig = {
            Type = "notify";
            NotifyAccess = "all";
            ExecStart = "${exe} serve";
            ExecStop = "${lib.getExe pkgs.podman} --remote=false stop --ignore --time 120 apos-windows-vm";
            # Podman propagates Dockur's 128 + SIGTERM after an ACPI shutdown.
            SuccessExitStatus = "143";
            TimeoutStartSec = "10min";
            TimeoutStopSec = "135s";
            KillMode = "mixed";
          };
        };
      };
    };
}
