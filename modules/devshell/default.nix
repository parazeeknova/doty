{ self, inputs, ... }: {
  perSystem =
    { pkgs, system, ... }:
    let
      inherit (pkgs) lib;
      aposVersion = lib.trim (builtins.readFile ../../VERSION);
      # Nixpkgs can ship a newer stable toolchain alongside its default.
      rustPackages =
        lib.foldl'
          (
            latest: name:
            let
              candidate = pkgs.${name}.packages.stable;
            in
            if lib.versionOlder latest.rustc.version candidate.rustc.version then candidate else latest
          )
          pkgs.rustPackages
          (
            builtins.filter (name: builtins.match "rust_[0-9]+_[0-9]+" name != null) (builtins.attrNames pkgs)
          );
      forge = inputs.forge.packages.${system}.forge;

      forgeCargo = pkgs.writeShellScriptBin "cargo" ''
        exec ${lib.getExe forge} "$@"
      '';

      forgeBuildEnvironment = ''
        export FORGE_HOME="$TMPDIR/forge"
        export FORGE_OFFLINE=1
        # The sandbox root is owned by nobody. Forge's backend is pinned in the read-only store.
        export FORGE_ALLOW_UNTRUSTED_BACKEND=1
      '';

      # Git deps in apos/Cargo.lock carry no checksum, so importCargoLock
      # needs the hash of each fetched rev pinned here. One entry per rev
      # is enough: mistralrs, mistralrs-core, ... all share one rev and are
      # mapped by SHA. Update these when Cargo.lock moves a git rev
      # (get a new hash via a fetchgit build with lib.fakeHash).
      aposCargoOutputHashes = {
        "hf-hub-1.1.0" = "sha256-wwwPRGBG5BB2SMtDaTpWfI4j02SQK0egUs9RYJBnrxo=";
        "mistralrs-0.10.0" = "sha256-ez/ZlnPim8xAG32RdkIjenhy7oIGHUe0ynOTK56N4Fo=";
      };

      buildApos =
        args:
        let
          lockFile = (args.cargoLock or { }).lockFile or null;
          isAposLockFile = lockFile != null && lib.hasSuffix "/apos/Cargo.lock" (toString lockFile);
        in
        rustPackages.rustPlatform.buildRustPackage (
          args
          // lib.optionalAttrs isAposLockFile {
            cargoLock = args.cargoLock // {
              outputHashes = aposCargoOutputHashes // (args.cargoLock.outputHashes or { });
            };
          }
          // {
            preBuild =
              forgeBuildEnvironment
              + ''
                # Keep Nixpkgs' Cargo hooks for vendoring, target flags, and installation.
                export PATH="${lib.makeBinPath [ forgeCargo ]}:$PATH"
              ''
              + lib.optionalString (builtins.elem pkgs.sqlite (args.buildInputs or [ ])) ''
                # Keep system SQLite discoverable in Forge-linked binaries and test executables.
                export CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_RUSTFLAGS="-C link-arg=-Wl,-rpath,${lib.getLib pkgs.sqlite}/lib"
              ''
              + (args.preBuild or "");
          }
        );
    in
    {
      _module.args.buildApos = buildApos;
      _module.args.aposRustPlatform = rustPackages.rustPlatform;
      packages.forge = forge;
      packages.apos-log = buildApos {
        pname = "apos-log";
        version = aposVersion;
        src = ../../apos;
        cargoLock.lockFile = ../../apos/Cargo.lock;
        buildFeatures = [ "update-log" ];
        cargoBuildFlags = [
          "--bin"
          "apos-log"
        ];
        cargoTestFlags = [
          "--bin"
          "apos-log"
        ];
        nativeBuildInputs = [
          pkgs.makeWrapper
          pkgs.pkg-config
        ];
        buildInputs = [ pkgs.sqlite ];
        postFixup = ''
          wrapProgram "$out/bin/apos-log" \
            --add-flags ${../features/wm/theming/plymouth/apostrophe.txt}
        '';
        meta.mainProgram = "apos-log";
      };
      packages.apos-desktop = buildApos {
        pname = "apos-desktop";
        version = aposVersion;
        src = ../../apos;
        cargoLock.lockFile = ../../apos/Cargo.lock;
        cargoBuildFlags = [
          "--bin"
          "apos-desktop"
        ];
        cargoTestFlags = [
          "--bin"
          "apos-desktop"
        ];
        nativeBuildInputs = [
          pkgs.pkg-config
          pkgs.makeWrapper
          pkgs.copyDesktopItems
        ];
        buildInputs = [ pkgs.sqlite ];
        desktopItems = [
          (pkgs.makeDesktopItem {
            name = "apos-transcode";
            desktopName = "Convert media with Apostrophe";
            exec = "apos transcode %f";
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
          wrapProgram "$out/bin/apos-desktop" --prefix PATH : "$out/bin:${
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
                self.packages.${pkgs.stdenv.hostPlatform.system}.apos-webapp
                wl-clipboard
                xdg-terminal-exec
                xdg-utils
                zbar
                zenity
              ]
            )
          }"
        '';
        meta.mainProgram = "apos-desktop";
      };
      packages.apos =
        let
          src = pkgs.lib.fileset.toSource {
            root = ../../apos;
            fileset = pkgs.lib.fileset.unions [
              ../../apos/rebuild.rs
              ../../apos/launcher
            ];
          };
          system = pkgs.stdenv.hostPlatform.system;
        in
        pkgs.runCommandCC "apos"
          {
            nativeBuildInputs = [
              forge
              pkgs.makeWrapper
            ];
          }
          ''
            ${forgeBuildEnvironment}
            # Build the standalone launcher without the desktop workspace's dependencies.
            cat > Cargo.toml <<'EOF'
            [package]
            name = "apos"
            version = ${builtins.toJSON aposVersion}
            edition = "2024"

            [[bin]]
            name = "apos"
            path = "${src}/rebuild.rs"

            [profile.release]
            opt-level = 2
            EOF
            APOS_VERSION=${lib.escapeShellArg aposVersion} forge build --offline --release --target-dir target
            install -Dm755 target/release/apos "$out/bin/apos"
            ln -s ${self.packages.${system}.apos-log}/bin/apos-log "$out/bin/apos-log"
            ln -s ${self.packages.${system}.apos-desktop}/bin/apos-desktop "$out/bin/apos-desktop"
            ln -s ${self.packages.${system}.apos-desktop}/share "$out/share"
            wrapProgram "$out/bin/apos" --prefix PATH : "$out/bin:${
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
            }"
          '';

      packages.apos-freeze-sample = buildApos {
        pname = "apos-freeze-sample";
        version = aposVersion;
        src = ../../apos;
        cargoLock.lockFile = ../../apos/Cargo.lock;
        nativeBuildInputs = [ pkgs.makeWrapper ];
        cargoBuildFlags = [
          "--bin"
          "apos-freeze-sample"
        ];
        cargoTestFlags = [
          "--bin"
          "apos-freeze-sample"
        ];
        postFixup = ''
          wrapProgram "$out/bin/apos-freeze-sample" --prefix PATH : ${pkgs.lib.makeBinPath [ pkgs.systemd ]}
        '';
        meta.mainProgram = "apos-freeze-sample";
      };

      packages.apos-sleep = buildApos {
        pname = "apos-sleep";
        version = aposVersion;
        src = ../../apos;
        cargoLock.lockFile = ../../apos/Cargo.lock;
        nativeBuildInputs = [ pkgs.pkg-config ];
        buildInputs = [ pkgs.sqlite ];
        cargoBuildFlags = [
          "--bin"
          "apos-sleep"
        ];
        cargoTestFlags = [
          "--bin"
          "apos-sleep"
        ];
        meta.mainProgram = "apos-sleep";
      };

      packages.apos-notification-qml = buildApos {
        pname = "apos-notification-qml";
        version = aposVersion;
        src = ../../apos;
        cargoLock.lockFile = ../../apos/Cargo.lock;
        cargoBuildFlags = [
          "-p"
          "apos_notification_helpers"
          "--lib"
        ];
        cargoTestFlags = [
          "-p"
          "apos_notification_helpers"
          "--lib"
        ];
        nativeBuildInputs = [ pkgs.cmake ];
        buildInputs = [ pkgs.qt6.qtdeclarative ];
        dontUseCmakeConfigure = true;
        dontWrapQtApps = true;
        postBuild = ''
          archive=$(find target -name libapos_notification_helpers.a -print -quit)
          cmake -S notifications/qml -B qt-build \
            -DCMAKE_BUILD_TYPE=Release \
            -DAPOS_STATIC_LIB="$(realpath "$archive")" \
            -DQML_INSTALL_DIR=${pkgs.qt6.qtbase.qtQmlPrefix}
          cmake --build qt-build --parallel "$NIX_BUILD_CORES"
        '';
        installPhase = ''
          runHook preInstall
          cmake --install qt-build --prefix "$out"
          runHook postInstall
        '';
      };

      packages.apos-runtime =
        let
          bins = [
            "apos_power"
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
            "get_library_list"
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
            "presets_lister"
            "screensaver_inhibit"
            "screentime_daemon"
            "sd_gen"
            "set_wallpaper"
            "theme_switcher"
            "toggle_wallpaper_pause"
            "toggle_widgets"
            "update_t3code"
            "wallpaper_thumb_watcher"
            "waybar_toggle"
            "world_clock"
          ];
        in
        buildApos {
          pname = "apos-runtime";
          version = aposVersion;
          src = pkgs.lib.fileset.toSource {
            root = ../../apos;
            fileset = pkgs.lib.fileset.unions [
              ../../apos/Cargo.lock
              ../../apos/Cargo.toml
              ../../apos/notifications/helpers
              ../../apos/presets
              ../../apos/src
            ];
          };
          cargoLock.lockFile = ../../apos/Cargo.lock;
          nativeBuildInputs = [
            pkgs.pkg-config
            pkgs.makeWrapper
          ];
          buildInputs = [ pkgs.sqlite ];
          buildFeatures = [
            "library-list"
            "wallpaper-outline"
          ];
          cargoBuildFlags = pkgs.lib.concatMap (bin: [
            "--bin"
            bin
          ]) bins;
          cargoTestFlags = [ "--lib" ];
          postInstall = ''
            mkdir -p "$out/libexec"
            mv "$out/bin" "$out/libexec/apos"
          '';
          postFixup = ''
            wrapProgram "$out/libexec/apos/theme_switcher" \
              --prefix PATH : "${
                pkgs.lib.makeBinPath [
                  pkgs.glib.bin
                  pkgs.lutgen
                  pkgs.ffmpeg
                ]
              }" \
              --prefix XDG_DATA_DIRS : "${pkgs.gsettings-desktop-schemas}/share/gsettings-schemas/${pkgs.gsettings-desktop-schemas.name}" \
              --prefix GIO_EXTRA_MODULES : "${pkgs.dconf.lib}/lib/gio/modules"
            wrapProgram "$out/libexec/apos/set_wallpaper" \
              --prefix PATH : "${
                pkgs.lib.makeBinPath [
                  pkgs.lutgen
                  pkgs.ffmpeg
                ]
              }"
            wrapProgram "$out/libexec/apos/wallpaper_thumb_watcher" \
              --set-default WALLPAPER_OUTLINE_ORT "${pkgs.onnxruntime}/lib/libonnxruntime.so" \
              --set-default WALLPAPER_OUTLINE_WEIGHTS "${
                pkgs.fetchurl {
                  url = "https://github.com/danielgatis/rembg/releases/download/v0.0.0/BiRefNet-general-bb_swin_v1_tiny-epoch_232.onnx";
                  sha256 = "5600024376f572a557870a5eb0afb1e5961636bef4e1e22132025467d0f03333";
                  name = "birefnet-general-lite.onnx";
                }
              }" \
              --prefix PATH : "${
                pkgs.lib.makeBinPath [
                  pkgs.lutgen
                  pkgs.ffmpeg
                  pkgs.matugen
                  pkgs.imagemagick
                ]
              }"
          '';
        };

      packages.apos-webapp = buildApos {
        pname = "apos-webapp";
        version = aposVersion;
        src = ../../apos;
        cargoLock.lockFile = ../../apos/Cargo.lock;
        cargoBuildFlags = [
          "--bin"
          "apos-webapp"
        ];
        cargoTestFlags = [
          "--bin"
          "apos-webapp"
        ];
        buildFeatures = [ "webapp-tray" ];
        meta.mainProgram = "apos-webapp";
      };

      devShells.default = pkgs.mkShell {
        name = "apos-dev";

        nativeBuildInputs = [
          forge
        ]
        ++ (with rustPackages; [
          rustc
          cargo
          clippy
          rustfmt
        ])
        ++ (with pkgs; [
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
        ]);

        RUST_SRC_PATH = "${rustPackages.rustPlatform.rustLibSrc}";
        APOS_HOOKS_SHELL = "1";
        QML_IMPORT_PATH = "${pkgs.quickshell}/${pkgs.qt6.qtbase.qtQmlPrefix}";
      };
    };
}
