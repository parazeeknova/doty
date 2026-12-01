{ self, ... }:
{
  perSystem =
    { pkgs, ... }:
    let
      release = builtins.fromJSON (builtins.readFile ./release.json);
      fleaRelease = pkgs.stdenvNoCC.mkDerivation {
        pname = "flea-release";
        inherit (release) version;
        src = pkgs.fetchurl {
          url = "https://github.com/thisisgm/flea/releases/download/v${release.version}/flea-v${release.version}-linux-x86_64.tar.gz";
          inherit (release) hash;
        };

        dontStrip = true;
        installPhase = ''
          runHook preInstall

          install -Dm755 flea flea-gui -t "$out/bin"
          install -Dm755 tools/flea-gio-auth tools/flea-mpris tools/flea-udisks -t "$out/lib/flea"
          install -Dm644 packaging/com.thisisgm.flea.desktop -t "$out/share/applications"
          install -Dm644 packaging/com.thisisgm.flea.svg -t "$out/share/icons/hicolor/scalable/apps"
          install -Dm644 LICENSE THIRD-PARTY-LICENSES.txt -t "$out/share/licenses/flea"
          mkdir -p "$out/share/flea"
          cp -r i18n ui "$out/share/flea/"

          runHook postInstall
        '';
      };
    in
    {
      packages.flea-theme = pkgs.writeShellApplication {
        name = "doty-flea-theme";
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

      # Flea and its preview workers use absolute /usr paths.
      packages.flea = pkgs.buildFHSEnv {
        pname = "flea";
        inherit (release) version;
        runScript = "/usr/bin/flea";

        targetPkgs =
          pkgs: with pkgs; [
            fleaRelease
            bat
            bubblewrap
            diffutils
            expect
            ffmpeg
            fontconfig
            gdk-pixbuf
            git
            glib
            gvfs
            jq
            libarchive
            libglvnd
            libheif
            libxcb
            libxkbcommon
            mpv
            p7zip
            poppler
            quickjs-ng
            ripgrep
            shared-mime-info
            stdenv.cc.cc.lib
            udisks
            util-linux
            vulkan-loader
            wayland
            wl-clipboard
            xdg-terminal-exec
            xdg-utils
          ];

        extraInstallCommands = ''
          mkdir -p "$out/share"
          ln -s ${fleaRelease}/share/applications "$out/share/applications"
          ln -s ${fleaRelease}/share/icons "$out/share/icons"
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
    in
    {
      environment.systemPackages = [ packages.flea ];

      home-manager.users.parazeeknova.systemd.user = {
        services.flea-theme = {
          Unit.Description = "Apply the Doty palette to Flea";
          Service = {
            Type = "oneshot";
            ExecStart = "${packages.flea-theme}/bin/doty-flea-theme";
          };
          Install.WantedBy = [ "default.target" ];
        };
        paths.flea-theme = {
          Unit.Description = "Watch for Doty palette changes";
          Path.PathChanged = "%h/.cache/quickshell/colors.json";
          Install.WantedBy = [ "default.target" ];
        };
      };
    };
}
