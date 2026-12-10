{ self, inputs, ... }: {

  flake.nixosModules.parazeeknovaHyprland =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    let
      privateOverlay = inputs ? lennette-private;
      lennette = inputs.lennette.packages.${pkgs.stdenv.hostPlatform.system}.lennette;
      notificationQml = self.packages.${pkgs.stdenv.hostPlatform.system}.apos-notification-qml;
      # The lennette-private compositor replaces the nixpkgs Hyprland package,
      # so the Apostrophe patches that normally ride on the nixpkgs overlay
      # (startup wallpaper/plymouth handoff, IME popup placement) are stacked
      # onto it here instead. plugins.nix applies the same stack to the
      # headers plugins are built against.
      patchedHyprland =
        if privateOverlay then
          inputs.lennette-private.packages.${pkgs.stdenv.hostPlatform.system}.hyprland-private.overrideAttrs
            (old: {
              patches =
                (old.patches or [ ])
                ++ [
                  ../../../hosts/apostrophe/hyprland-startup-wallpaper.patch
                ]
                ++ lib.optional (config.apos.caretSuggestions.enable or false
                ) ../../../hosts/apostrophe/hyprland-ime-popup-prefer-above.patch;
            })
        else
          null;
    in
    {
      imports = lib.optional privateOverlay inputs.lennette-private.nixosModules.default;

      # -- Hyprland --
      programs.hyprland = {
        enable = true;
        xwayland.enable = true;
        portalPackage = pkgs.xdg-desktop-portal-hyprland;
        withUWSM = true;
      };

      security.pam.services.apos-lock = { };

      # -- Dconf GTK Settings --
      programs.dconf.profiles.user.databases = [
        {
          settings."org/gnome/desktop/interface" = {
            gtk-theme = "apos";
            icon-theme = "Apos-Dark";
            cursor-theme = "capitaine-cursors";
            cursor-size = lib.gvariant.mkInt32 24;
            font-name = "FiraCode Nerd Font 9";
            document-font-name = "FiraCode Nerd Font 9";
            monospace-font-name = "FiraCode Nerd Font 9";
          };
        }
      ];

      environment.systemPackages = [
        inputs.hyprland-preview-share-picker.packages.${pkgs.stdenv.hostPlatform.system}.default
        pkgs.imagemagick
        pkgs.libnotify
        pkgs.uv
      ]
      ++ lib.optional (!privateOverlay) lennette;

      # -- Electron Apps (Wayland) --
      environment.sessionVariables.NIXOS_OZONE_WL = "1";

      home-manager.users.parazeeknova =
        { config, osConfig, ... }:
        {
          imports = lib.optional privateOverlay inputs.lennette-private.homeManagerModules.default;

          wayland.windowManager.hyprland = {
            enable = true;
            package = null;
            portalPackage = null;
            systemd.enable = false;
            configType = "lua";

            extraConfig = ''
              ${lib.optionalString (osConfig.boot.plymouth.enable && osConfig.boot.plymouth.theme == "apos") ''
                hl.config({ misc = { background_color = "rgb(${builtins.head osConfig.console.colors})", disable_splash_rendering = true } })
              ''}
              -- Load main hyprland configuration modules
              local function safe_require(module)
                  local status, err = pcall(require, module)
                  if not status then
                      local msg = "Failed to load Hyprland module: " .. tostring(module) .. "\nError: " .. tostring(err)
                      print(msg)
                      os.execute("notify-send -u critical -a 'Hyprland' 'Config Error' '" .. msg:gsub("'", "'\\'''") .. "'")
                  end
              end

              safe_require('modules.core.monitors')
              safe_require('modules.core.input')
              safe_require('modules.binds')
              safe_require('modules.autostart')
              safe_require('modules.env')
              safe_require('modules.decorations')
              safe_require('modules.layout')
              safe_require('modules.misc')
              safe_require('modules.windowrules')
              safe_require('modules.workspace.rules')
            '';
          };

          home.sessionVariables = {
            XDG_CURRENT_DESKTOP = "Hyprland";
            XDG_SESSION_TYPE = "wayland";
            XDG_SESSION_DESKTOP = "Hyprland";
            WALLPAPER_MODEL_PYTHON = pkgs.python313.interpreter;
            WALLPAPER_MODEL_LIBRARY_PATH = lib.makeLibraryPath [ pkgs.stdenv.cc.cc.lib ];
          };

          xdg.configFile = {
            "hypr/hypridle.conf".source = ./hypr/hypridle.conf;
            "hypr/hyprlock.conf".source =
              config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/.cache/apos/theme/hypr/hyprlock.conf";
            "hypr/hyprlock.conf.template".source =
              config.lib.file.mkOutOfStoreSymlink "/home/parazeeknova/apostrophe/modules/features/wm/hyprland/hypr/hyprlock.conf.template";
            "hypr/hyprsunset.conf".source = ./hypr/hyprsunset.conf;
            "hypr/modules".source =
              config.lib.file.mkOutOfStoreSymlink "/home/parazeeknova/apostrophe/modules/features/wm/hyprland/hypr/modules";
            "hypr/sunset.state".source =
              config.lib.file.mkOutOfStoreSymlink "/home/parazeeknova/apostrophe/modules/features/wm/hyprland/hypr/sunset.state";
            "hypr/xdph.conf".source = ./hypr/xdph.conf;
            "uwsm/env-hyprland".text = ''
              export QML_IMPORT_PATH="${notificationQml}/${pkgs.qt6.qtbase.qtQmlPrefix}''${QML_IMPORT_PATH:+:$QML_IMPORT_PATH}"
              if [ -c /dev/dri/apos-nvidia ]; then
                export AQ_DRM_DEVICES=/dev/dri/apos-nvidia
                if [ -c /dev/dri/apos-intel ]; then
                  export AQ_DRM_DEVICES="$AQ_DRM_DEVICES:/dev/dri/apos-intel"
                fi
              fi
            '';
            "uwsm/env".text = ''
              . "${config.home.sessionVariablesPackage}/etc/profile.d/hm-session-vars.sh"
              export GBM_BACKEND=nvidia-drm
              export __GLX_VENDOR_LIBRARY_NAME=nvidia
              export LIBVA_DRIVER_NAME=nvidia
              ${lib.optionalString osConfig.apostrophe.secrets.enable ''
                eval "$(/home/parazeeknova/apostrophe/modules/scripts/load_secrets 2>/dev/null || true)"
              ''}
            '';
          };

          # -- Quickshell Config --
          xdg.configFile."quickshell".source =
            config.lib.file.mkOutOfStoreSymlink "/home/parazeeknova/apostrophe/modules/features/wm/quickshell";
        }
        // lib.optionalAttrs privateOverlay {
          programs.lennettePrivateOverlay = {
            enable = true;
            executable = lib.getExe lennette;
          };
        };
    }
    // lib.optionalAttrs privateOverlay {
      programs.lennettePrivateOverlay.enable = true;
      # Stronger than the lennette module's mkForce so the Apostrophe patches
      # above survive on the compositor that actually runs.
      programs.hyprland.package = lib.mkOverride 40 patchedHyprland;
    };
}
