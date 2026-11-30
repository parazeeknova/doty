{ ... }:
{
  # UUIDs from the previous installation. Replace the module body with the
  # storage settings generated on the new target disk before installing.
  flake.nixosModules.apostropheStorage = {
    fileSystems."/" = {
      device = "/dev/mapper/luks-58861c1a-7886-462b-81f9-e9f9b5ee79ae";
      fsType = "btrfs";
    };

    boot.initrd.luks.devices."luks-58861c1a-7886-462b-81f9-e9f9b5ee79ae".device =
      "/dev/disk/by-uuid/58861c1a-7886-462b-81f9-e9f9b5ee79ae";

    fileSystems."/home" = {
      device = "/dev/mapper/luks-58861c1a-7886-462b-81f9-e9f9b5ee79ae";
      fsType = "btrfs";
      options = [ "subvol=home" ];
    };

    fileSystems."/nix" = {
      device = "/dev/mapper/luks-58861c1a-7886-462b-81f9-e9f9b5ee79ae";
      fsType = "btrfs";
      options = [ "subvol=nix" ];
    };

    fileSystems."/boot" = {
      device = "/dev/disk/by-uuid/9A8C-633C";
      fsType = "vfat";
      options = [ "fmask=0077" "dmask=0077" ];
    };

    # Add encrypted disk swap here if needed. With no disk swap entry, the
    # host uses zram and supports ordinary suspend.
  };
}
