{ ... }:
{
  # Encrypted Btrfs and swap on the Crucial NVMe.
  flake.nixosModules.apostropheStorage = {
    fileSystems."/" = {
      device = "/dev/mapper/luks-b3fb5d04-5efa-4aa9-a2b1-817c2a8a2608";
      fsType = "btrfs";
    };

    boot.initrd.luks.devices."luks-b3fb5d04-5efa-4aa9-a2b1-817c2a8a2608".device =
      "/dev/disk/by-uuid/b3fb5d04-5efa-4aa9-a2b1-817c2a8a2608";

    fileSystems."/home" = {
      device = "/dev/mapper/luks-b3fb5d04-5efa-4aa9-a2b1-817c2a8a2608";
      fsType = "btrfs";
      options = [ "subvol=home" ];
    };

    fileSystems."/nix" = {
      device = "/dev/mapper/luks-b3fb5d04-5efa-4aa9-a2b1-817c2a8a2608";
      fsType = "btrfs";
      options = [ "subvol=nix" ];
    };

    fileSystems."/boot" = {
      device = "/dev/disk/by-uuid/C2FC-FDB5";
      fsType = "vfat";
      options = [ "fmask=0077" "dmask=0077" ];
    };

    boot.initrd.luks.devices."luks-c5eaf553-4266-47e1-b4a5-c74edc4bf5e6".device =
      "/dev/disk/by-uuid/c5eaf553-4266-47e1-b4a5-c74edc4bf5e6";

    # Resume from the same persistent LUKS mapping used by swapon.
    boot.resumeDevice = "/dev/mapper/luks-c5eaf553-4266-47e1-b4a5-c74edc4bf5e6";

    swapDevices = [
      { device = "/dev/mapper/luks-c5eaf553-4266-47e1-b4a5-c74edc4bf5e6"; }
    ];
  };
}
