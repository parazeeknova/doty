{ self, ... }:
{
  perSystem =
    { pkgs, buildApos, ... }:
    {
      packages.wallpaper-stash = pkgs.callPackage ./_packages/package.nix { inherit buildApos; };
      packages.wallpaper-stash-cuda = pkgs.callPackage ./_packages/package.nix {
        inherit buildApos;
        cudaSupport = true;
      };
    };

  flake.nixosModules.parazeeknovaWallpaperStash =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    let
      cfg = config.apos.wallpaperStash;
      packages = self.packages.${pkgs.stdenv.hostPlatform.system};
      stash = (if cfg.cuda then packages.wallpaper-stash-cuda else packages.wallpaper-stash).override {
        inherit (cfg) camie marqo;
        wallhavenApiKeyFile = config.sops.secrets.wallhaven-api-key.path or null;
      };
    in
    {
      options.apos.wallpaperStash = {
        enable = lib.mkEnableOption "the wallpaper download organizer" // {
          default = true;
        };
        cuda = lib.mkEnableOption "CUDA for the PixAI tagger" // {
          default = true;
        };
        marqo = lib.mkEnableOption "Marqo content ratings, including a second rating check for anime" // {
          default = true;
        };
        camie = lib.mkEnableOption "Camie v2 ONNX fallback for unresolved anime identities" // {
          default = true;
        };
        rotationInterval = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Systemd interval for rotating safe desktop wallpapers during the graphical session.";
        };
        rotationCategory = lib.mkOption {
          type = lib.types.enum [
            ""
            "Anime"
            "Paintings"
            "Nature"
            "Photography"
            "Abstract"
            "Other"
          ];
          default = "";
          description = "Category for wallpaper rotation. An empty string includes all categories.";
        };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages = [ stash ];

        systemd.services.wallpaper-stash = {
          description = "Organize downloaded wallpapers";
          wantedBy = [ "multi-user.target" ];
          after = [ "local-fs.target" ];
          unitConfig.RequiresMountsFor = config.users.users.parazeeknova.home;
          serviceConfig = {
            Type = "exec";
            User = "parazeeknova";
            ExecStart = "${lib.getExe stash} watch";
            Restart = "on-failure";
            RestartSec = "15s";
            Nice = 10;
            IOSchedulingClass = "idle";
            NoNewPrivileges = true;
            ProtectSystem = "full";
            PrivateTmp = true;
            UMask = "0077";
          };
        };

        home-manager.users.parazeeknova = lib.mkIf (cfg.rotationInterval != null) {
          systemd.user.services.wallpaper-stash-rotation = {
            Unit = {
              Description = "Apply a wallpaper from the organized stash";
              PartOf = [ "graphical-session.target" ];
              ConditionEnvironment = "WAYLAND_DISPLAY";
            };
            Service = {
              Type = "oneshot";
              ExecStart = lib.concatStringsSep " " (
                [
                  (lib.getExe stash)
                  "rotate"
                ]
                ++ lib.optional (cfg.rotationCategory != "") cfg.rotationCategory
              );
            };
          };
          systemd.user.timers.wallpaper-stash-rotation = {
            Unit = {
              Description = "Rotate organized desktop wallpapers";
              PartOf = [ "graphical-session.target" ];
            };
            Timer = {
              OnActiveSec = cfg.rotationInterval;
              OnUnitInactiveSec = cfg.rotationInterval;
            };
            Install.WantedBy = [ "graphical-session.target" ];
          };
        };
      };
    };
}
