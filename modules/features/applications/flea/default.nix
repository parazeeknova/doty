{ self, inputs, ... }:
{
  perSystem =
    { pkgs, ... }:
    let
      release = builtins.fromJSON (builtins.readFile ./release.json);
      thumbnailers = with pkgs; [
        evince
        ffmpegthumbnailer
        gdk-pixbuf
        libheif.bin
        webp-pixbuf-loader
      ];
      thumbnailData = pkgs.buildEnv {
        name = "flea-thumbnailer-data";
        paths = thumbnailers;
        pathsToLink = [ "/share/thumbnailers" ];
      };
      helperPython = pkgs.python3.withPackages (ps: [ ps.pygobject3 ]);
      binaryLibraries = with pkgs; [
        fontconfig
        gdk-pixbuf
        glib
        libxcb
        libxkbcommon
        stdenv.cc.cc.lib
      ];
      runtimeLibraries = with pkgs; [
        libglvnd
        libheif
        mpv
        poppler_gi
        vulkan-loader
        wayland
      ];
      previewTools =
        thumbnailers
        ++ (with pkgs; [
          bat
          coreutils
          diffutils
          ffmpeg
          git
          imagemagick
          libarchive
          p7zip
          ripgrep
          shared-mime-info
        ]);
      previewUsr = pkgs.symlinkJoin {
        name = "flea-preview-usr";
        paths = previewTools;
      };
      previewClosure = pkgs.closureInfo { rootPaths = previewTools; };
      mediaClosure = pkgs.closureInfo {
        rootPaths = previewTools ++ binaryLibraries ++ runtimeLibraries ++ [ pkgs.glibc ];
      };
      fleaBubblewrap = pkgs.writeShellScriptBin "bwrap" ''
        args=("$@")
        mounts=()
        storePaths=${previewClosure}/store-paths
        for ((index = 0; index + 2 < $#; index++)); do
          if [[ "''${args[index]}" == -- && "''${args[index + 2]}" == --media-helper ]]; then
            # The GUI runs its own decoder helper, which loads libmpv inside the sandbox.
            storePaths=${mediaClosure}/store-paths
            break
          fi
        done
        for ((index = 0; index + 2 < $#; index++)); do
          if [[ "''${args[index]}" == --ro-bind && "''${args[index + 1]}" == /usr && "''${args[index + 2]}" == /usr ]]; then
            # Flea expects decoder tools under /usr inside its sandbox.
            args[index + 1]=${previewUsr}
            while IFS= read -r path; do
              mounts+=(--ro-bind "$path" "$path")
            done < "$storePaths"
            break
          fi
        done
        exec ${pkgs.bubblewrap}/bin/bwrap "''${mounts[@]}" "''${args[@]}"
      '';
    in
    {
      packages.flea-theme = pkgs.writeShellApplication {
        name = "apos-flea-theme";
        runtimeInputs = with pkgs; [
          coreutils
          jq
        ];
        text = ''
          palette="$HOME/.cache/quickshell/colors.json"
          destination="$HOME/.local/state/omarchy/current/theme"
          if [[ ! -r "$palette" ]]; then
            exit 0
          fi

          mkdir -p "$destination"
          temporary=$(mktemp "$destination/.colors.XXXXXX")
          trap 'rm -f "$temporary"' EXIT
          jq -er -f ${./theme.jq} "$palette" > "$temporary"
          mv -fT "$temporary" "$destination/colors.toml"
        '';
      };

      packages.flea = pkgs.stdenvNoCC.mkDerivation {
        pname = "flea";
        inherit (release) version;
        src = pkgs.fetchurl {
          url = "https://github.com/thisisgm/flea/releases/download/v${release.version}/flea-v${release.version}-linux-x86_64.tar.gz";
          inherit (release) hash;
        };

        nativeBuildInputs = with pkgs; [
          autoPatchelfHook
          expect
          helperPython
          makeWrapper
        ];
        buildInputs = binaryLibraries;
        runtimeDependencies = runtimeLibraries;

        dontStrip = true;
        installPhase = ''
          runHook preInstall

          install -Dm755 flea flea-gui -t "$out/bin"
          install -Dm755 tools/flea-gio-auth tools/flea-mpris tools/flea-udisks \
            tools/flea-filemanager1 tools/flea-portal -t "$out/lib/flea"
          patchShebangs --build "$out/lib/flea"
          install -Dm644 packaging/com.thisisgm.flea.FileManager1.service \
            "$out/share/dbus-1/services/org.freedesktop.FileManager1.service"
          install -Dm644 packaging/org.freedesktop.impl.portal.desktop.flea.service -t "$out/share/dbus-1/services"
          install -Dm644 packaging/flea.portal -t "$out/share/xdg-desktop-portal/portals"
          substituteInPlace "$out"/share/dbus-1/services/*.service \
            --replace-fail 'Exec=/usr/lib/flea/' "Exec=$out/lib/flea/"
          install -Dm644 packaging/com.thisisgm.flea.desktop -t "$out/share/applications"
          install -Dm644 packaging/com.thisisgm.flea.svg -t "$out/share/icons/hicolor/scalable/apps"
          install -Dm644 LICENSE THIRD-PARTY-LICENSES.txt -t "$out/share/licenses/flea"
          mkdir -p "$out/share/flea"
          cp -r i18n ui "$out/share/flea/"

          runHook postInstall
        '';

        preFixup = ''
          wrapProgram "$out/bin/flea" \
            --prefix PATH : ${
              pkgs.lib.makeBinPath (
                [
                  fleaBubblewrap
                ]
                ++ (with pkgs; [
                  bat
                  ffmpeg
                  fontconfig
                  glib
                  jq
                  libarchive
                  mpv
                  p7zip
                  quickjs-ng
                  ripgrep
                  udisks
                  util-linux
                  wl-clipboard
                  xdg-terminal-exec
                  xdg-utils
                ])
              )
            } \
            --prefix XDG_DATA_DIRS : ${thumbnailData}/share \
            --prefix LD_PRELOAD : ${pkgs.libredirect}/lib/libredirect.so \
            --prefix NIX_REDIRECTS : "/usr/share/mime=${pkgs.shared-mime-info}/share/mime:/usr/lib/flea=$out/lib/flea" \
            --prefix GI_TYPELIB_PATH : ${pkgs.lib.getLib pkgs.glib}/lib/girepository-1.0 \
            --suffix LD_LIBRARY_PATH : /run/opengl-driver/lib \
            --set FLEA_I18N "$out/share/flea/i18n" \
            --set FLEA_UI "$out/share/flea/ui"

          for helper in flea-filemanager1 flea-portal; do
            wrapProgram "$out/lib/flea/$helper" \
              --set FLEA_BIN "$out/bin/flea" \
              --prefix GI_TYPELIB_PATH : ${pkgs.lib.getLib pkgs.glib}/lib/girepository-1.0
          done
        '';

        meta = {
          description = "Keyboard-first graphical file manager";
          homepage = "https://github.com/thisisgm/flea";
          license = pkgs.lib.licenses.mit;
          mainProgram = "flea";
          platforms = [ "x86_64-linux" ];
        };
      };
    };

  flake.nixosModules.parazeeknovaFlea =
    { pkgs, ... }:
    let
      packages = self.packages.${pkgs.stdenv.hostPlatform.system};
      desktopId = "com.thisisgm.flea.desktop";
    in
    {
      environment.systemPackages = [ packages.flea ];

      xdg.mime.defaultApplications."inode/directory" = [
        desktopId
        "io.github.lgse.Strata.desktop"
      ];

      home-manager.users.parazeeknova.home.activation.restoreFleaDefault =
        inputs.home-manager.lib.hm.dag.entryAfter [ "writeBoundary" ]
          ''
            mimeapps="''${XDG_CONFIG_HOME:-$HOME/.config}/mimeapps.list"
            if [[ -f "$mimeapps" && ! -L "$mimeapps" ]] &&
              ${pkgs.gnugrep}/bin/grep -Eq '^inode/directory=io[.]github[.]lgse[.]Strata[.]desktop;?$' "$mimeapps"; then
              run ${pkgs.gnused}/bin/sed -i -E '/^\[Default Applications\]$/,/^\[/ s@^inode/directory=io[.]github[.]lgse[.]Strata[.]desktop(;?)$@inode/directory=${desktopId}\1@' "$mimeapps"
            fi
          '';

      xdg.portal = {
        extraPortals = [ packages.flea ];
        config = {
          common."org.freedesktop.impl.portal.FileChooser" = [
            "flea"
            "gtk"
          ];
          hyprland = {
            default = [
              "hyprland"
              "gtk"
            ];
            "org.freedesktop.impl.portal.FileChooser" = [
              "flea"
              "gtk"
            ];
          };
        };
      };

      home-manager.users.parazeeknova.systemd.user = {
        services.flea-theme = {
          Unit.Description = "Apply the Apostrophe palette to Flea";
          Service = {
            Type = "oneshot";
            ExecStart = "${packages.flea-theme}/bin/apos-flea-theme";
          };
          Install.WantedBy = [ "default.target" ];
        };
        paths.flea-theme = {
          Unit.Description = "Watch for Apostrophe palette changes";
          Path.PathChanged = "%h/.cache/quickshell/colors.json";
          Install.WantedBy = [ "default.target" ];
        };
      };
    };
}
