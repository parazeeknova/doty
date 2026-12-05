{ self, inputs, ... }: {
  perSystem =
    { pkgs, ... }:
    {
      packages.doty =
        let
          src = pkgs.lib.fileset.toSource {
            root = ../../wabi;
            fileset = pkgs.lib.fileset.unions [
              ../../wabi/rebuild.rs
              ../../wabi/launcher
            ];
          };
        in
        pkgs.runCommandCC "doty"
          {
            nativeBuildInputs = [
              pkgs.rustc
              pkgs.makeWrapper
            ];
          }
          ''
            mkdir -p "$out/bin"
            rustc --edition=2024 -C opt-level=2 ${src}/rebuild.rs -o "$out/bin/doty"
            wrapProgram "$out/bin/doty" --prefix PATH : ${
              pkgs.lib.makeBinPath [
                pkgs.git
                pkgs.tack
                pkgs.nix-output-monitor
                pkgs.coreutils
                pkgs.gnumake
                pkgs.libnotify
                pkgs.systemd
                pkgs.util-linux
                pkgs.quickshell
              ]
            }
          '';

      packages.doty-freeze-sample = pkgs.rustPlatform.buildRustPackage {
        pname = "doty-freeze-sample";
        version = "0.1.0";
        src = ../../wabi;
        cargoLock.lockFile = ../../wabi/Cargo.lock;
        nativeBuildInputs = [ pkgs.makeWrapper ];
        cargoBuildFlags = [
          "--bin"
          "doty-freeze-sample"
        ];
        cargoTestFlags = [
          "--bin"
          "doty-freeze-sample"
        ];
        postFixup = ''
          wrapProgram "$out/bin/doty-freeze-sample" --prefix PATH : ${pkgs.lib.makeBinPath [ pkgs.systemd ]}
        '';
        meta.mainProgram = "doty-freeze-sample";
      };

      packages.doty-sleep = pkgs.rustPlatform.buildRustPackage {
        pname = "doty-sleep";
        version = "0.1.0";
        src = ../../wabi;
        cargoLock.lockFile = ../../wabi/Cargo.lock;
        nativeBuildInputs = [ pkgs.pkg-config ];
        buildInputs = [ pkgs.sqlite ];
        cargoBuildFlags = [
          "--bin"
          "doty-sleep"
        ];
        cargoTestFlags = [
          "--bin"
          "doty-sleep"
        ];
        meta.mainProgram = "doty-sleep";
      };

      packages.wabi-notification-qml = pkgs.rustPlatform.buildRustPackage {
        pname = "wabi-notification-qml";
        version = "0.1.0";
        src = ../../wabi;
        cargoLock.lockFile = ../../wabi/Cargo.lock;
        cargoBuildFlags = [
          "-p"
          "wabi_notification_helpers"
          "--lib"
        ];
        cargoTestFlags = [
          "-p"
          "wabi_notification_helpers"
          "--lib"
        ];
        nativeBuildInputs = [ pkgs.cmake ];
        buildInputs = [ pkgs.qt6.qtdeclarative ];
        dontUseCmakeConfigure = true;
        dontWrapQtApps = true;
        postBuild = ''
          archive=$(find target -name libwabi_notification_helpers.a -print -quit)
          cmake -S notifications/qml -B qt-build \
            -DCMAKE_BUILD_TYPE=Release \
            -DWABI_STATIC_LIB="$(realpath "$archive")" \
            -DQML_INSTALL_DIR=${pkgs.qt6.qtbase.qtQmlPrefix}
          cmake --build qt-build --parallel "$NIX_BUILD_CORES"
        '';
        installPhase = ''
          runHook preInstall
          cmake --install qt-build --prefix "$out"
          runHook postInstall
        '';
      };

      packages.wabi-runtime =
        let
          bins = [
            "battery_daemon"
            "caffeine"
            "check_daemons"
            "get_apps_list"
            "get_audio_status"
            "get_battery_status"
            "get_bluetooth_status"
            "get_brightness_status"
            "get_github_graph"
            "get_github_repos"
            "get_network_status"
            "get_notif_status"
            "get_podman_status"
            "get_ports_status"
            "get_recents_list"
            "get_screentime_status"
            "get_sunset_status"
            "get_sysmon_status"
            "get_vm_status"
            "kbd_aura"
            "load_secrets"
            "log_battery"
            "mtp_notify"
            "notif_store"
            "osdctl"
            "parse_binds"
            "screensaver_inhibit"
            "screentime_daemon"
            "sd_gen"
            "set_wallpaper"
            "theme_switcher"
            "toggle_wallpaper_pause"
            "toggle_widgets"
            "update_t3code"
            "wabi_power"
            "wallpaper_thumb_watcher"
            "waybar_toggle"
            "world_clock"
          ];
        in
        pkgs.rustPlatform.buildRustPackage {
          pname = "wabi-runtime";
          version = "0.1.0";
          src = pkgs.lib.fileset.toSource {
            root = ../../wabi;
            fileset = pkgs.lib.fileset.unions [
              ../../wabi/Cargo.lock
              ../../wabi/Cargo.toml
              ../../wabi/notifications/helpers
              ../../wabi/presets
              ../../wabi/src
            ];
          };
          cargoLock.lockFile = ../../wabi/Cargo.lock;
          nativeBuildInputs = [
            pkgs.pkg-config
            pkgs.makeWrapper
          ];
          buildInputs = [ pkgs.sqlite ];
          cargoBuildFlags = pkgs.lib.concatMap (bin: [
            "--bin"
            bin
          ]) bins;
          cargoTestFlags = [ "--lib" ];
          postInstall = ''
            mkdir -p "$out/libexec"
            mv "$out/bin" "$out/libexec/wabi"
          '';
          postFixup = ''
            wrapProgram "$out/libexec/wabi/theme_switcher" \
              --prefix PATH : "${pkgs.lib.makeBinPath [ pkgs.glib.bin ]}" \
              --prefix XDG_DATA_DIRS : "${pkgs.gsettings-desktop-schemas}/share/gsettings-schemas/${pkgs.gsettings-desktop-schemas.name}" \
              --prefix GIO_EXTRA_MODULES : "${pkgs.dconf.lib}/lib/gio/modules"
          '';
        };

      packages.wabi-webapp = pkgs.rustPlatform.buildRustPackage {
        pname = "wabi-webapp";
        version = "0.1.0";
        src = ../../wabi;
        cargoLock.lockFile = ../../wabi/Cargo.lock;
        cargoBuildFlags = [
          "--bin"
          "wabi-webapp"
        ];
        cargoTestFlags = [
          "--bin"
          "wabi-webapp"
        ];
        buildFeatures = [ "webapp-tray" ];
        nativeBuildInputs = with pkgs; [
          pkg-config
          wrapGAppsHook3
        ];
        buildInputs = with pkgs; [
          gtk3
          glib-networking
          webkitgtk_4_1
          gst_all_1.gst-plugins-base
          gst_all_1.gst-plugins-good
          gst_all_1.gst-plugins-bad
          gst_all_1.gst-libav
        ];
        preFixup = ''
          gappsWrapperArgs+=(
            --set WABI_WHATSAPP_CSS ${../hosts/apostrophe/packages/whatsapp-slim.css}
          )
        '';
        meta.mainProgram = "wabi-webapp";
      };

      packages.wabi-desktop = pkgs.rustPlatform.buildRustPackage {
        pname = "wabi-desktop";
        version = "0.1.0";
        src = ../../wabi;
        cargoLock.lockFile = ../../wabi/Cargo.lock;
        cargoBuildFlags = [
          "--bin"
          "wabi-desktop"
        ];
        cargoTestFlags = [
          "--bin"
          "wabi-desktop"
        ];
        nativeBuildInputs = [
          pkgs.pkg-config
          pkgs.makeWrapper
          pkgs.copyDesktopItems
        ];
        buildInputs = [ pkgs.sqlite ];
        desktopItems = [
          (pkgs.makeDesktopItem {
            name = "wabi-transcode";
            desktopName = "Convert media with Wabi";
            exec = "wabi-desktop transcode %f";
            icon = "video-x-generic";
            mimeTypes = [
              "image/jpeg"
              "image/png"
              "image/webp"
              "image/gif"
              "image/heic"
              "image/avif"
              "video/mp4"
              "video/quicktime"
              "video/webm"
              "video/x-matroska"
            ];
          })
        ];
        postFixup = ''
          wrapProgram "$out/bin/wabi-desktop" --prefix PATH : "$out/bin:${
            pkgs.lib.makeBinPath (
              with pkgs;
              [
                chafa
                cliphist
                coreutils
                curl
                fd
                ffmpeg
                ffmpegthumbnailer
                file
                fuzzel
                fzf
                gpu-screen-recorder
                grim
                hyprpicker
                imagemagick
                libnotify
                mpv
                pulseaudio
                quickshell
                slurp
                swappy
                systemd
                tesseract
                tmux
                v4l-utils
                wf-recorder
                self.packages.${pkgs.stdenv.hostPlatform.system}.wabi-webapp
                wl-clipboard
                xdg-terminal-exec
                xdg-utils
                zbar
                zenity
              ]
            )
          }"
        '';
        meta.mainProgram = "wabi-desktop";
      };

      devShells.default = pkgs.mkShell {
        name = "doty-dev";

        nativeBuildInputs = with pkgs; [
          rustc
          cargo
          clippy
          rustfmt
          pkg-config
          openssl
          nixfmt
          qt6.qtdeclarative
          stylua
          luajitPackages.luacheck
          shellcheck
          shfmt
          fish
          biome
          ruff
          taplo
          jq
          yq-go
          libxml2
          actionlint
          cmake
          clang-tools
          statix
          gnumake
          git
          tack
          sops
          age
        ];

        RUST_SRC_PATH = "${pkgs.rustPlatform.rustLibSrc}";
        DOTY_HOOKS_SHELL = "1";
        QML_IMPORT_PATH = "${pkgs.quickshell}/${pkgs.qt6.qtbase.qtQmlPrefix}";
      };
    };
}
