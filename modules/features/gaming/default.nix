{ self, inputs, ... }:
{
  perSystem =
    { pkgs, ... }:
    {
      packages.epic-games-launcher = pkgs.callPackage ./_packages/epic_games_launcher.nix {
        src = inputs.epic-games-launcher;
      };
    };

  flake.nixosModules.parazeeknovaGaming =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.apos.gaming;
      packages = self.packages.${pkgs.stdenv.hostPlatform.system};

      boolOption =
        description:
        lib.mkOption {
          type = lib.types.bool;
          default = true;
          inherit description;
        };
    in
    {
      options.apos.gaming = {
        enable = lib.mkEnableOption "Steam and the official Epic Games Launcher for Linux";

        steam = boolOption "Install Steam with programs.steam (also enables 32-bit graphics and Steam hardware udev rules).";
        epicGamesLauncher = boolOption "Install Epic's native Linux launcher (Preview), packaged from the official .deb via the tack pin `epic-games-launcher` (refreshed by `apos update`).";
        protonGe = boolOption "Add GE-Proton to Steam as a declarative compatibility tool (programs.steam.extraCompatPackages). Epic's launcher manages its own Proton runtime and ignores this.";
        protontricks = boolOption "Install protontricks for Steam so Proton games can run winetricks commands.";
        mangohud = boolOption "Install MangoHud; use it with a Steam launch option like `mangohud %command%`.";
        gamemode = boolOption "Install GameMode; use it with a Steam launch option like `gamemoderun %command%`.";
        wine = boolOption "Install Wine for standalone use outside Steam and Bottles: wineWow64Packages.staging (new WoW64 mode, 32-bit and 64-bit prefixes on x86_64) plus winetricks. Staging carries the experimental patches games usually need; swap to wineWow64Packages.stable in this file for the conservative build.";
        bottles = boolOption "Install Bottles with the NixOS warning popup removed, and with the same Wine and winetricks inside its FHS (extraPkgs) so prefix dependencies and custom runners work without downloading a second Wine.";
        gamescopeSession = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = ''
            Add the GameScope Steam session to the display manager session list.
            Left off on this host: greetd autologin is hardwired to the Hyprland
            session, so the extra session would never be reachable. The gamescope
            binary itself is always installed for nested use and launch options.
          '';
        };
        remotePlayFirewall = boolOption "Open the Steam Remote Play firewall ports (LAN peer discovery and streaming).";
        dedicatedServerFirewall = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Open the Source Dedicated Server firewall port (27015) on this machine.";
        };
        localNetworkGameTransfersFirewall = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Open the Steam local network game transfers firewall port (27040).";
        };
      };

      config = lib.mkIf cfg.enable {
        # Steam and the Epic launcher are unfree. The host configuration
        # already allows unfree globally; this default keeps the module
        # usable on a host that does not.
        nixpkgs.config.allowUnfree = lib.mkDefault true;

        programs.steam = lib.mkIf cfg.steam {
          enable = true;
          remotePlay.openFirewall = cfg.remotePlayFirewall;
          dedicatedServer.openFirewall = cfg.dedicatedServerFirewall;
          localNetworkGameTransfers.openFirewall = cfg.localNetworkGameTransfersFirewall;
          gamescopeSession.enable = cfg.gamescopeSession;
          protontricks.enable = cfg.protontricks;
          extraCompatPackages = lib.optional cfg.protonGe pkgs.proton-ge-bin;
        };

        programs.gamemode.enable = cfg.gamemode;

        # gamescope on PATH for nested sessions and per-game launch
        # options (`gamescope -- %command%`), and for the steam-gamescope
        # session script when gamescopeSession is enabled.
        programs.gamescope.enable = true;

        environment.systemPackages =
          lib.optionals cfg.mangohud [ pkgs.mangohud ]
          ++ lib.optionals cfg.epicGamesLauncher [ packages.epic-games-launcher ]
          ++ lib.optionals cfg.wine [
            pkgs.wineWow64Packages.staging
            pkgs.winetricks
          ]
          ++ lib.optionals cfg.bottles [
            (pkgs.bottles.override {
              removeWarningPopup = true;
              # Bottles is FHS-wrapped in nixpkgs but ships without Wine
              # or winetricks inside it. Putting both on the FHS PATH
              # lets Bottles use the system Wine as a custom runner and
              # resolve prefix dependencies via winetricks. Its own
              # downloadable runners (Caffe, GE-Proton) still work and
              # are managed from Bottles preferences.
              extraPkgs = p: [
                p.wineWow64Packages.staging
                p.winetricks
              ];
            })
          ];
      };
    };
}
