{ ... }:
{
  flake.nixosModules.apostropheWindows =
    { config, lib, pkgs, ... }:
    {
      options.apostrophe.windows.readOnly =
        lib.mkEnableOption "mounting the Windows volume read-only";

      config.boot.loader.limine.extraEntries = ''
        /Windows Boot Manager
        protocol: efi_boot_entry
        entry: Windows Boot Manager
      '';

      # Windows C: on the Samsung NVMe. Keep this independent of the
      # filesystem UUIDs generated for the NixOS installation.
      config.fileSystems."${config.users.users.parazeeknova.home}/windholes" = {
        device = "/dev/disk/by-partuuid/b2761e74-87d3-4940-bab0-bf7425ba3464";
        fsType = "ntfs-3g";
        noCheck = true;
        options = (if config.apostrophe.windows.readOnly then [ "ro" ] else [ "rw" "norecover" ]) ++ [
          "windows_names"
          "nosuid"
          "nodev"
          "noexec"
          "uid=${toString config.users.users.parazeeknova.uid}"
          "gid=${toString config.users.groups.users.gid}"
          "dmask=0027"
          "fmask=0137"
          "nofail"
          "x-systemd.automount"
          "x-systemd.device-timeout=5s"
        ];
      };

      config.environment.systemPackages = [
        (pkgs.runCommandCC "windholes" { nativeBuildInputs = [ pkgs.rustc ]; } ''
          mkdir -p "$out/bin"
          rustc --edition=2024 ${../../../../apos/src/bin/virtualization/windholes.rs} -o "$out/bin/windholes"
        '')
      ];
    };
}
