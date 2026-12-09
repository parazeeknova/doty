{ self, inputs, ... }: {
  flake.nixosModules.apostropheVirtualization =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    let
      waydroid = if config.networking.nftables.enable then pkgs.waydroid-nftables else pkgs.waydroid;
    in
    {
      imports = [ self.nixosModules.aposWindowsVm ];

      apos.windowsVm = {
        enable = true;
        ramGiB = 16;
        vcpus = 10;
        diskGiB = 120;
        trimGuest = true;
        disableWindowsUpdate = true;
      };

      # Enable common container config files in /etc/containers
      virtualisation.containers.enable = true;
      virtualisation = {
        waydroid = {
          enable = true;
          package = waydroid.overrideAttrs (old: {
            postPatch = (old.postPatch or "") + ''
              # Prefer the Alder Lake GPU on this hybrid Intel/NVIDIA host.
              substituteInPlace tools/helpers/gpu.py \
                --replace-fail 'node = cfg["waydroid"].get("drm_device")' \
                $'node = cfg["waydroid"].get("drm_device")\n    intel_render_node = "/dev/dri/by-path/pci-0000:00:02.0-render"\n    if not node and os.path.exists(intel_render_node):\n        node = os.path.realpath(intel_render_node)'

              # Default both command-line and graphical setup to Google Apps.
              substituteInPlace tools/config/__init__.py \
                --replace-fail '"system_type": "VANILLA"' '"system_type": "GAPPS"'
              substituteInPlace tools/helpers/arguments.py \
                --replace-fail 'default is VANILLA' 'default is GAPPS'
              substituteInPlace tools/actions/initializer.py \
                --replace-fail 'sysTypeCombo.set_active(0)' \
                'sysTypeCombo.set_active(1 if channels_cfg["channels"]["system_type"] == "GAPPS" else 0)'

              # Cap the container at 14 GiB of host memory.
              echo 'lxc.cgroup2.memory.max = 15032385536' >> data/configs/config_base
            '';
          });
        };
        podman = {
          enable = true;
          dockerCompat = true;
          defaultNetwork.settings.dns_enabled = true;
        };

        # Enable libvirtd daemon for QEMU virtual machines
        libvirtd = {
          enable = true;
          qemu = {
            package = pkgs.qemu_kvm;
            runAsRoot = true;
            swtpm.enable = true;
          };
        };
      };

      programs.virt-manager.enable = true;

      # Let LXC manage the Waydroid container's cgroup.
      systemd.services.waydroid-container.serviceConfig.Delegate = true;

      # Automatically define and autostart the default NAT network
      systemd.services.libvirtd-default-network = {
        description = "Autostart libvirt default network";
        after = [ "libvirtd.service" ];
        requires = [ "libvirtd.service" ];
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${pkgs.bash}/bin/bash -c '${pkgs.libvirt}/bin/virsh net-start default || true; ${pkgs.libvirt}/bin/virsh net-autostart default || true'";
        };
      };

      environment.systemPackages = with pkgs; [
        dive
        podman-tui
        podman-compose
        distrobox
        libvirt
      ];
    };
}
