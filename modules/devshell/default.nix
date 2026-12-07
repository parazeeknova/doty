{ self, inputs, ... }: {
  perSystem =
    { pkgs, ... }:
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
      forge = pkgs.stdenv.mkDerivation (finalAttrs: {
        pname = "forge";
        version = "0.1.6";
        src = pkgs.fetchurl {
          url = "https://github.com/0xtlt/forge/releases/download/v${finalAttrs.version}/forge-v${finalAttrs.version}-x86_64-unknown-linux-gnu.tar.gz";
          hash = "sha256-QaPyddqAyaWod1Upn6etVwPicBfEOEo0TPyhA3UKz0s=";
        };
        # Forge's backend links to the exact rustc driver shipped by rust-lang.
        rustVersion = "1.100.1";
        rustDate = "2026-11-27";
        rustDist =
          lib.mapAttrsToList
            (
              name: hash:
              pkgs.fetchurl {
                url = "https://static.rust-lang.org/dist/${finalAttrs.rustDate}/${name}-${finalAttrs.rustVersion}-x86_64-unknown-linux-gnu.tar.xz";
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

      buildApos =
        args:
        rustPackages.rustPlatform.buildRustPackage (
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
              rustPackages.rustc
              pkgs.makeWrapper
            ];
          }
          ''
            mkdir -p "$out/bin"
            APOS_VERSION=${lib.escapeShellArg aposVersion} rustc --edition=2024 -C opt-level=2 ${src}/rebuild.rs -o "$out/bin/apos"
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
              --prefix PATH : "${pkgs.lib.makeBinPath [ pkgs.glib.bin ]}" \
              --prefix XDG_DATA_DIRS : "${pkgs.gsettings-desktop-schemas}/share/gsettings-schemas/${pkgs.gsettings-desktop-schemas.name}" \
              --prefix GIO_EXTRA_MODULES : "${pkgs.dconf.lib}/lib/gio/modules"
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
