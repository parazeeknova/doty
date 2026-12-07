{ self, inputs, ... }: {
  perSystem =
    { pkgs, ... }:
    let
      inherit (pkgs) lib;
      forge = pkgs.stdenv.mkDerivation (finalAttrs: {
        pname = "forge";
        version = "0.1.5";
        src = pkgs.fetchurl {
          url = "https://github.com/0xtlt/forge/releases/download/v${finalAttrs.version}/forge-v${finalAttrs.version}-x86_64-unknown-linux-gnu.tar.gz";
          hash = "sha256-2LnPa6yKYV5ztkF6LuAoKOrZVijtWbjUju+Ty1rXgl0=";
        };
        # Forge's backend links to the exact rustc driver shipped by rust-lang.
        rustDist =
          lib.mapAttrsToList
            (
              name: hash:
              pkgs.fetchurl {
                url = "https://static.rust-lang.org/dist/2026-11-27/${name}-1.100.1-x86_64-unknown-linux-gnu.tar.xz";
                inherit hash;
              }
            )
            {
              cargo = "sha256-8KgffqLjI46F+ts7n1vAMRHtNoaXoE3TUFZ/btg21jg=";
              clippy = "sha256-tStemc794SpG+GHDnzNaT8RB5cVr3fH0iEU26/Kab9c=";
              rustc = "sha256-6Ojwp52iOnUmrqNPLaWeluqPUeTvXlo4MfcfQeY6SV4=";
              rust-std = "sha256-J8b/jOfWqWjcmMdODCFKkqHnth18KwJxiQQLxkmkvcE=";
              rustfmt = "sha256-Jsltv5JTyb6cNAIz2Ryp44UJUzX9ipeiaYNz4YhiBGE=";
            };
        sourceRoot = ".";
        nativeBuildInputs = [
          pkgs.autoPatchelfHook
          pkgs.makeWrapper
        ];
        buildInputs = [
          pkgs.stdenv.cc.cc.lib
          pkgs.zlib
        ];
        dontBuild = true;
        installPhase = ''
          runHook preInstall
          install -Dm755 bin/forge "$out/bin/forge"
          install -Dm644 backend/librustc_codegen_forge.so "$out/lib/forge/librustc_codegen_forge.so"

          rust="$out/libexec/forge-rust"
          for archive in $rustDist; do
            unpack=$(mktemp -d)
            tar -xf "$archive" -C "$unpack" --strip-components=1
            bash "$unpack/install.sh" --prefix="$rust" --disable-ldconfig
          done

          wrapProgram "$out/bin/forge" \
            --prefix PATH : "$rust/bin" \
            --set FORGE_CARGO "$rust/bin/cargo" \
            --set FORGE_RUSTC "$rust/bin/rustc" \
            --set FORGE_BACKEND "$out/lib/forge/librustc_codegen_forge.so"
          runHook postInstall
        '';
        preFixup = ''
          addAutoPatchelfSearchPath "$out/libexec/forge-rust/lib"
        '';
        meta = {
          mainProgram = "forge";
          homepage = "https://github.com/0xtlt/forge";
          license = with lib.licenses; [
            asl20
            mit
          ];
          platforms = [ "x86_64-linux" ];
        };
      });

      forgeCargo = pkgs.writeShellScriptBin "cargo" ''
        exec ${lib.getExe forge} "$@"
      '';

      buildWabi =
        args:
        pkgs.rustPlatform.buildRustPackage (
          args
          // {
            preBuild = ''
              # Keep Nixpkgs' Cargo hooks for vendoring, target flags, and installation.
              export FORGE_HOME="$TMPDIR/forge"
              export FORGE_OFFLINE=1
              # The sandbox root is owned by nobody. Forge's backend is pinned in the read-only store.
              export FORGE_ALLOW_UNTRUSTED_BACKEND=1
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
      _module.args.buildWabi = buildWabi;
      packages.forge = forge;
      packages.doty-log = buildWabi {
        pname = "doty-log";
        version = "0.1.0";
        src = ../../wabi;
        cargoLock.lockFile = ../../wabi/Cargo.lock;
        buildFeatures = [ "update-log" ];
        cargoBuildFlags = [
          "--bin"
          "doty-log"
        ];
        cargoTestFlags = [
          "--bin"
          "doty-log"
        ];
        nativeBuildInputs = [
          pkgs.makeWrapper
          pkgs.pkg-config
        ];
        buildInputs = [ pkgs.sqlite ];
        postFixup = ''
          wrapProgram "$out/bin/doty-log" \
            --add-flags ${../features/wm/theming/plymouth/apostrophe.txt}
        '';
        meta.mainProgram = "doty-log";
      };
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
            ln -s ${self.packages.${pkgs.stdenv.hostPlatform.system}.doty-log}/bin/doty-log "$out/bin/doty-log"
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

      packages.doty-freeze-sample = buildWabi {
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

      packages.doty-sleep = buildWabi {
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

      packages.wabi-notification-qml = buildWabi {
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
            "presets_lister"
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
        buildWabi {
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

      packages.wabi-webapp = buildWabi {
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
        meta.mainProgram = "wabi-webapp";
      };

      packages.wabi-desktop = buildWabi {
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

        nativeBuildInputs = [
          forge
        ]
        ++ (with pkgs; [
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
        ]);

        RUST_SRC_PATH = "${pkgs.rustPlatform.rustLibSrc}";
        DOTY_HOOKS_SHELL = "1";
        QML_IMPORT_PATH = "${pkgs.quickshell}/${pkgs.qt6.qtbase.qtQmlPrefix}";
      };
    };
}
