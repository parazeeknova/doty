{ self, inputs, ... }:
{
  perSystem =
    { pkgs, ... }:
    {
      packages.podman-mcp-server = pkgs.stdenvNoCC.mkDerivation (finalAttrs: {
        pname = "podman-mcp-server";
        version = "0.0.15";
        src = pkgs.fetchurl {
          url = "https://github.com/manusa/podman-mcp-server/releases/download/v${finalAttrs.version}/podman-mcp-server-linux-amd64";
          hash = "sha256-pw4Q9FhP0xOIWStjNI0jDUqWo+Eu+tYLVQIFJ4O7jTg=";
        };
        dontUnpack = true;
        nativeBuildInputs = [ pkgs.makeWrapper ];
        installPhase = ''
          runHook preInstall
          install -Dm755 "$src" "$out/bin/podman-mcp-server"
          wrapProgram "$out/bin/podman-mcp-server" \
            --prefix PATH : "${pkgs.lib.makeBinPath [ pkgs.podman ]}" \
            --unset CONTAINER_HOST --unset CONTAINER_CONNECTION \
            --add-flags --podman-impl=cli
          runHook postInstall
        '';
        meta.mainProgram = "podman-mcp-server";
      });
    };

  flake.nixosModules.parazeeknovaLlms =
    {
      pkgs,
      lib,
      config,
      ...
    }:
    let
      hermes-desktop = inputs.hermes-agent.packages.${pkgs.stdenv.hostPlatform.system}.desktop;
      hermes-cli = inputs.hermes-agent.packages.${pkgs.stdenv.hostPlatform.system}.default;

      # Hermes Desktop is built with Electron's Window Controls Overlay on
      # plain Linux, which paints native min/max/close buttons in the
      # top-right. On Hyprland those are redundant (the WM provides its own
      # window controls), so strip the overlay: make getTitleBarOverlayOptions
      # return false on non-Windows (buttons disappear) and stop reserving the
      # 144px fallback width for them (no dead gap on the right of the
      # titlebar). The wrapper already edits the bundled main-process at
      # install time, so we patch the bundle there instead of rebuilding the
      # renderer. IS_WINDOWS<N> is esbuild's renamed constant — match it
      # tolerantly so a hermes update that renames it degrades to a no-op
      # (buttons come back) rather than a broken sed.
      hermes-desktop-patched = hermes-desktop.overrideAttrs (old: {
        installPhase = (old.installPhase or "") + ''
          bundle="$out/share/hermes-desktop/dist/electron-main.mjs"
          chmod u+w "$out/share/hermes-desktop/dist" "$bundle"
          sed -i 's/if (!\(IS_WINDOWS[0-9]*\) && IS_WSL) {/if (!\1) {/' "$bundle"
          sed -i 's/if (platform === "wslg")/if (platform === "wslg" || platform === "linux")/' "$bundle"
          sed -i '/function nativeOverlayWidth/,/return OVERLAY_FALLBACK_WIDTH;/{s/  if (isMac) {/  if (!isWindows) {/}' "$bundle"
        '';
      });

      codex-desktop = pkgs.symlinkJoin {
        name = "codex-desktop";
        paths = [ inputs.codex-desktop-linux.packages.${pkgs.stdenv.hostPlatform.system}.default ];
        postBuild = ''
          rm $out/share/applications/codex-desktop.desktop
          substitute ${
            inputs.codex-desktop-linux.packages.${pkgs.stdenv.hostPlatform.system}.default
          }/share/applications/codex-desktop.desktop $out/share/applications/codex-desktop.desktop \
            --replace-fail "Name=ChatGPT Community" "Name=Codex Desktop"
        '';
      };
      podmanMcp = self.packages.${pkgs.stdenv.hostPlatform.system}.podman-mcp-server;
    in
    {
      environment.systemPackages = with pkgs; [
        tailscale
        codex
        yt-dlp
        hermes-desktop-patched
        hermes-cli
        opus
        portaudio
        codex-desktop
      ];

      sops.templates."hermes-profile-env" = lib.mkIf config.apostrophe.secrets.enable {
        owner = config.users.users.parazeeknova.name;
        group = "users";
        mode = "0400";
        path = "/run/secrets/hermes-profile.env";
        content = ''
          TINYFISH_API_KEY=${config.sops.placeholder.tinyfish-api-key}
        '';
      };

      home-manager.users.parazeeknova =
        {
          config,
          osConfig,
          aposMcp,
          ...
        }:
        let
          piMcp = builtins.fromJSON (builtins.readFile ./mcp.json);
          hermesMcp = lib.concatStringsSep "\n" (
            lib.mapAttrsToList (name: server: "  ${name}: ${builtins.toJSON server}") aposMcp
          );
          # Keep the existing YAML comments and settings while extending its MCP map.
          hermesConfig =
            file:
            builtins.replaceStrings
              [ "\nmcp_servers:\n" ]
              [
                "\nmcp_servers:\n${hermesMcp}\n"
              ]
              (builtins.readFile file);
        in
        {
          _module.args.aposMcp = {
            openobserve = {
              url = "https://o11y.asocialmedia.cc/agent-mcp";
              headers.Authorization = config.sops.placeholder.openobserve-authorization;
            };
            dokploy-primary = {
              command = lib.getExe' pkgs.nodejs "npx";
              args = [
                "--yes"
                "@dokploy/mcp@0.30.7"
              ];
              env = {
                DOKPLOY_URL = "https://dash.przknv.cc";
                DOKPLOY_API_KEY = config.sops.placeholder.dokploy-api-key;
                DOKPLOY_REDACT_ENV = "true";
              };
            };
            podman.command = lib.getExe podmanMcp;
          };

          home.packages = [ podmanMcp ];

          sops.secrets = {
            openobserve-authorization = { };
            dokploy-api-key = { };
          };

          sops.templates = {
            "pi-mcp.json".content = builtins.toJSON (piMcp // { mcpServers = piMcp.mcpServers // aposMcp; });
            "hermes-config.yaml".content = hermesConfig ./hermes-config.yaml;
            "hermes-dev-config.yaml".content = hermesConfig ./profiles/dev/config.yaml;
            "hermes-job-config.yaml".content = hermesConfig ./profiles/job/config.yaml;
            "hermes-uni-config.yaml".content = hermesConfig ./profiles/uni/config.yaml;
          };

          # Restart SOPS after Home Manager has loaded the MCP sync hooks.
          home.activation.orderMcpSecrets =
            inputs.home-manager.lib.hm.dag.entryBetween [ "sops-nix" ] [ "reloadSystemd" ]
              "";

          # agent-browser downloads its own Chrome (which breaks on NixOS -
          # missing libglib etc). Point it at the system Chrome instead.
          home.sessionVariables = {
            AGENT_BROWSER_EXECUTABLE_PATH = "google-chrome-stable";
          };

          home.file.".pi/agent/models.json".source =
            config.lib.file.mkOutOfStoreSymlink "/home/parazeeknova/apostrophe/modules/features/llms/models.json";

          home.file.".pi/agent/settings.json".source =
            config.lib.file.mkOutOfStoreSymlink "/home/parazeeknova/apostrophe/modules/features/llms/settings.json";

          home.file.".pi/agent/mcp.json".source =
            config.lib.file.mkOutOfStoreSymlink
              config.sops.templates."pi-mcp.json".path;

          home.file.".pi/agent/themes/matugen.json".source =
            config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/.cache/apos/theme/llms/themes/matugen.json";

          home.file.".pi/agent/extensions/minimal-header.ts".source =
            config.lib.file.mkOutOfStoreSymlink "/home/parazeeknova/apostrophe/modules/features/llms/extensions/minimal_header.ts";

          home.file.".hermes/config.yaml".source =
            config.lib.file.mkOutOfStoreSymlink
              config.sops.templates."hermes-config.yaml".path;

          home.file.".hermes/SOUL.md".source =
            config.lib.file.mkOutOfStoreSymlink "/home/parazeeknova/apostrophe/modules/features/llms/hermes-SOUL.md";

          # -- Hermes Root Declarative Files --
          home.file.".hermes/profile.yaml" = {
            source = config.lib.file.mkOutOfStoreSymlink "/home/parazeeknova/apostrophe/modules/features/llms/hermes-profile.yaml";
            force = true;
          };

          # -- Hermes dev profile --
          home.file.".hermes/profiles/dev/config.yaml" = {
            source = config.lib.file.mkOutOfStoreSymlink config.sops.templates."hermes-dev-config.yaml".path;
            force = true;
          };
          home.file.".hermes/profiles/dev/SOUL.md" = {
            source = config.lib.file.mkOutOfStoreSymlink "/home/parazeeknova/apostrophe/modules/features/llms/profiles/dev/SOUL.md";
            force = true;
          };
          home.file.".hermes/profiles/dev/profile.yaml" = {
            source = config.lib.file.mkOutOfStoreSymlink "/home/parazeeknova/apostrophe/modules/features/llms/profiles/dev/profile.yaml";
            force = true;
          };
          home.file.".hermes/profiles/dev/.env" = lib.mkIf osConfig.apostrophe.secrets.enable {
            source = config.lib.file.mkOutOfStoreSymlink "/run/secrets/hermes-profile.env";
            force = true;
          };

          # -- Hermes job profile --
          home.file.".hermes/profiles/job/config.yaml" = {
            source = config.lib.file.mkOutOfStoreSymlink config.sops.templates."hermes-job-config.yaml".path;
            force = true;
          };
          home.file.".hermes/profiles/job/SOUL.md" = {
            source = config.lib.file.mkOutOfStoreSymlink "/home/parazeeknova/apostrophe/modules/features/llms/profiles/job/SOUL.md";
            force = true;
          };
          home.file.".hermes/profiles/job/profile.yaml" = {
            source = config.lib.file.mkOutOfStoreSymlink "/home/parazeeknova/apostrophe/modules/features/llms/profiles/job/profile.yaml";
            force = true;
          };
          home.file.".hermes/profiles/job/.env" = lib.mkIf osConfig.apostrophe.secrets.enable {
            source = config.lib.file.mkOutOfStoreSymlink "/run/secrets/hermes-profile.env";
            force = true;
          };

          # -- Hermes uni profile --
          home.file.".hermes/profiles/uni/config.yaml" = {
            source = config.lib.file.mkOutOfStoreSymlink config.sops.templates."hermes-uni-config.yaml".path;
            force = true;
          };
          home.file.".hermes/profiles/uni/SOUL.md" = {
            source = config.lib.file.mkOutOfStoreSymlink "/home/parazeeknova/apostrophe/modules/features/llms/profiles/uni/SOUL.md";
            force = true;
          };
          home.file.".hermes/profiles/uni/profile.yaml" = {
            source = config.lib.file.mkOutOfStoreSymlink "/home/parazeeknova/apostrophe/modules/features/llms/profiles/uni/profile.yaml";
            force = true;
          };
          home.file.".hermes/profiles/uni/.env" = lib.mkIf osConfig.apostrophe.secrets.enable {
            source = config.lib.file.mkOutOfStoreSymlink "/run/secrets/hermes-profile.env";
            force = true;
          };

          xdg.dataFile."applications/hermes.desktop" = {
            # The Hermes desktop app rewrites its own .desktop entry on every
            # launch, replacing this managed symlink with a regular file. Then
            # home-manager wants to back it up, finds a stale .bak, and fails
            # the whole switch. force=true overwrites without backing up.
            force = true;
            text = ''
              [Desktop Entry]
              Type=Application
              Name=Hermes Desktop
              GenericName=AI Assistant
              Comment=Hermes AI assistant desktop app
              Exec=hermes-desktop %U
              Icon=hermes
              Terminal=false
              Categories=Utility;Network;
              StartupNotify=true
              MimeType=x-scheme-handler/hermes;
            '';
          };

          xdg.dataFile."icons/hermes.png".source =
            "${hermes-desktop-patched}/share/icons/hicolor/1024x1024/apps/hermes.png";

          systemd.user.services.hermes-gateway = lib.mkIf osConfig.apostrophe.secrets.enable {
            Unit = {
              Description = "Hermes Agent Gateway - Messaging Platform Integration";
              After = [
                "network-online.target"
                "sops-nix.service"
              ];
              Wants = [
                "network-online.target"
                "sops-nix.service"
              ];
              StartLimitIntervalSec = 0;
            };

            Service = {
              Type = "simple";
              # Must run via the `hermes` wrapper, not the raw venv python —
              # the wrapper sets HERMES_BUNDLED_PLUGINS, without which the
              # telegram/discord adapters are never discovered ("No adapter
              # available"). Use the absolute /run/current-system/sw path:
              # user systemd units have no PATH, so a bare `hermes` fails
              # with status 203/EXEC.
              ExecStart = "/run/current-system/sw/bin/hermes gateway run";
              Environment = "HERMES_HOME=%h/.hermes";
              EnvironmentFile = "${pkgs.writeText "hermes-gateway-env" ''
                CUA_DRIVER_RS_ENABLE_WAYLAND=1
                HERMES_CUA_DRIVER_CMD=/run/current-system/sw/bin/cua-driver
              ''}";
              WorkingDirectory = "%h/.hermes";
              Restart = "always";
              RestartSec = 5;
              RestartForceExitStatus = 75;
              RestartPreventExitStatus = 78;
              KillMode = "mixed";
              KillSignal = "SIGTERM";
              TimeoutStopSec = 60;
              StandardOutput = "journal";
              StandardError = "journal";
            };

            Install = {
              WantedBy = [ "default.target" ];
            };
          };
        };
    };
}
