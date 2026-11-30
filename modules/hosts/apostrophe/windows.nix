{ ... }:
{
  flake.nixosModules.apostropheWindows =
    { config, ... }:
    {
      # Windows C: on the Samsung NVMe. Keep this independent of the
      # filesystem UUIDs generated for the NixOS installation.
      fileSystems."${config.users.users.parazeeknova.home}/windholes" = {
        device = "/dev/disk/by-partuuid/b2761e74-87d3-4940-bab0-bf7425ba3464";
        fsType = "ntfs-3g";
        noCheck = true;
        options = [
          "ro"
          "norecover"
          "nosuid"
          "nodev"
          "noexec"
          "gid=${toString config.users.groups.users.gid}"
          "dmask=0027"
          "fmask=0137"
          "nofail"
          "x-systemd.automount"
          "x-systemd.device-timeout=5s"
        ];
      };
    };
}
