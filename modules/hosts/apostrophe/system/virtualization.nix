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

      # Stop the Waydroid session after WAYDROID_IDLE_STOP_MIN minutes without
      # a focused Waydroid window, so Android does not keep running (and
      # draining CPU/battery) in the background under other workspaces.
      waydroidIdleStop = pkgs.writeShellScript "waydroid-idle-stop" ''
        export PATH=/run/current-system/sw/bin:$PATH
        idle_min=$(printenv WAYDROID_IDLE_STOP_MIN || echo 5)
        [ -n "$idle_min" ] || idle_min=5
        case $idle_min in
          *[!0-9]*) idle_min=5 ;;
        esac
        runtime_dir=$(printenv XDG_RUNTIME_DIR || echo /run/user/$(id -u))
        state_dir=$runtime_dir/waydroid-idle-stop
        state_file=$state_dir/last-active
        mkdir -p $state_dir

        session=$(waydroid status 2>/dev/null | sed -n 's/^Session:[[:space:]]*//p' | head -1)
        if [ "$session" != "RUNNING" ]; then
          rm -f $state_file
          exit 0
        fi

        if [ -z "$(printenv HYPRLAND_INSTANCE_SIGNATURE)" ]; then
          for d in $(ls -td $runtime_dir/hypr/*/ 2>/dev/null); do
            if [ -S $d.socket.sock ]; then
              HYPRLAND_INSTANCE_SIGNATURE=$(basename $d)
              export HYPRLAND_INSTANCE_SIGNATURE
              break
            fi
          done
        fi

        now=$(date +%s)
        focused=$(hyprctl activewindow -j 2>/dev/null | sed -n 's/.*"class":[[:space:]]*"\([^"]*\)".*/\1/p' | head -1)
        focused_lc=$(printf %s "$focused" | tr '[:upper:]' '[:lower:]')
        case $focused_lc in
          *waydroid*)
            printf %s "$now" > $state_file
            exit 0
            ;;
        esac

        if [ ! -f $state_file ]; then
          printf %s "$now" > $state_file
          exit 0
        fi

        last=$(cat $state_file 2>/dev/null || echo $now)
        [ -n "$last" ] || last=$now
        case $last in
          *[!0-9]*) last=$now ;;
        esac
        idle_elapsed=$(( (now - last) / 60 ))
        if [ $idle_elapsed -ge $idle_min ]; then
          echo "Waydroid idle for $idle_elapsed min (limit $idle_min), stopping session"
          waydroid session stop || true
          rm -f $state_file
        fi
      '';

      # Enforces the runtime Waydroid cfg properties (software rendering
      # for NVIDIA-primary Hyprland, single-window mode, resize hotplug
      # rate-limit for the rebuilt HAL in the vendor overlay). Run from
      # an activation script on every switch; also runnable standalone.
      waydroidCfgProps = pkgs.writeShellScript "waydroid-cfg-properties" ''
        ${pkgs.python3}/bin/python3 -c "
        import configparser, os
        path = '/var/lib/waydroid/waydroid.cfg'
        os.makedirs(os.path.dirname(path), exist_ok=True)
        cfg = configparser.ConfigParser()
        cfg.read(path)
        if 'waydroid' not in cfg:
            cfg['waydroid'] = {
                'arch': 'x86_64',
                'vendor_type': 'MAINLINE',
                'system_datetime': '0',
                'vendor_datetime': '0',
                'suspend_action': 'freeze',
                'mount_overlays': 'True',
                'auto_adb': 'False',
                'images_path': '/etc/waydroid-extra/images',
                'binder': 'binder',
                'vndbinder': 'vndbinder',
                'hwbinder': 'hwbinder',
                'system_ota': 'None',
                'vendor_ota': 'None',
            }
        if 'properties' not in cfg:
            cfg['properties'] = {}
        cfg['properties']['ro.hardware.gralloc'] = 'default'
        cfg['properties']['ro.hardware.egl'] = 'swiftshader'
        cfg['properties']['persist.waydroid.multi_windows'] = 'false'
        cfg['properties']['persist.waydroid.resize_interval_ms'] = '500'
        with open(path, 'w') as f:
            cfg.write(f)
        "
      '';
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

      # Idle stop: when no Waydroid window has been focused for
      # WAYDROID_IDLE_STOP_MIN minutes, stop the session instead of leaving
      # Android running in the background. Tune the Environment value or
      # set it to a large number to effectively disable.
      home-manager.users.parazeeknova.systemd.user.services.waydroid-idle-stop = {
        Unit.Description = "Stop Waydroid session after idle period";
        Service = {
          Type = "oneshot";
          ExecStart = "${waydroidIdleStop}";
          Environment = "WAYDROID_IDLE_STOP_MIN=5";
        };
      };

      home-manager.users.parazeeknova.systemd.user.timers.waydroid-idle-stop = {
        Unit.Description = "Check Waydroid idle stop every 30 seconds";
        Timer = {
          OnActiveSec = "30s";
          OnUnitActiveSec = "30s";
          AccuracySec = "1s";
        };
        Install.WantedBy = [ "timers.target" ];
      };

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

      # Preinstalled Waydroid images: declaring these in /etc makes
      # `waydroid init` skip the very slow SourceForge OTA download.
      # Sources live outside the flake on purpose (3 GiB of binaries do
      # not belong in git); a rebuild needs them present at this path.
      environment.etc."waydroid-extra/images/system.img".source =
        "/home/parazeeknova/waydroid-manual/images/system.img";
      environment.etc."waydroid-extra/images/vendor.img".source =
        "/home/parazeeknova/waydroid-manual/images/vendor.img";

      # Re-apply cfg properties on every switch (see waydroidCfgProps).
      # The patched hwcomposer/SurfaceFlinger overlay binaries stay
      # manual: version-tied build artifacts, documented in
      # ~/waydroid-manual/hal-build/INSTALL-NOTES.txt.
      system.activationScripts.waydroid-cfg-properties = {
        text = "${waydroidCfgProps}";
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
