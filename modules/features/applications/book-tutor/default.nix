{ self, ... }:
{
  perSystem =
    { pkgs, buildApos, ... }:
    {
      packages.apos-book = pkgs.callPackage ./_packages/package.nix { inherit buildApos; };
      # NOTE: cudaComputeCap is a package-level arg (below) because the
      # perSystem packages cannot see the host module options.
      packages.apos-book-cuda = pkgs.callPackage ./_packages/package.nix {
        inherit buildApos;
        llamaCuda = true;
        mistralrsSupport = true;
        # mistralrsCuda stays off: mistralrs-quant's cudaforge build
        # git-clones CUTLASS at build time, which the offline Nix
        # sandbox cannot do. llama-server (CUDA) is the GPU path.
      };
    };

  flake.nixosModules.parazeeknovaBookTutor =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.apos.bookTutor;
      packages = self.packages.${pkgs.stdenv.hostPlatform.system};
      aposBook = if cfg.llamaCuda then packages.apos-book-cuda else packages.apos-book;
    in
    {
      options.apos.bookTutor = {
        enable = lib.mkEnableOption "the local book tutor daemon";
        user = lib.mkOption {
          type = lib.types.str;
          default = "parazeeknova";
          description = "User whose home-manager profile gets the daemon service and CLI. Matches the flake's single-user convention; override when reusing the module elsewhere.";
        };
        runtime = lib.mkOption {
          type = lib.types.enum [
            "llama-server"
            "extractive"
            "mistralrs"
          ];
          default = "llama-server";
          description = "Tutor generation runtime. llama-server manages the Qwen3.5-4B GGUF on the GPU on demand; extractive answers with verbatim book excerpts only.";
        };
        llamaCuda = lib.mkEnableOption "CUDA build of llama-server for the tutor runtime";
        postTurnLlm = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Post-turn memory classifier (0.8B router model) after each daemon chat turn.";
        };
        idleUnloadSecs = lib.mkOption {
          type = lib.types.ints.unsigned;
          default = 300;
          description = "Seconds of inactivity after which the GPU tutor model is unloaded (VRAM back to 0).";
        };
      };

      config = lib.mkIf cfg.enable {
        # Declarative daemon config: the service reads this file for
        # defaults; environment variables still override for ad-hoc runs.
        environment.etc."apostrophe-tutor.json".text = builtins.toJSON {
          runtime = cfg.runtime;
          idleUnloadSecs = cfg.idleUnloadSecs;
          llamaCuda = cfg.llamaCuda;
        };

        home-manager.users.${cfg.user} = {
          home.packages = [ aposBook ];
          systemd.user.services.apos-book = {
            Unit = {
              Description = "Apostrophe local book tutor daemon";
              PartOf = [ "graphical-session.target" ];
            };
            Service = {
              ExecStart = "${lib.getExe aposBook} serve";
              Environment = [
                "APOS_BOOK_CONFIG=/etc/apostrophe-tutor.json"
                "APOS_BOOK_RUNTIME=${cfg.runtime}"
                "APOS_BOOK_IDLE_UNLOAD_SECS=${toString cfg.idleUnloadSecs}"
              ]
              ++ lib.optional cfg.postTurnLlm "APOS_BOOK_POST_TURN_LLM=1";
              Restart = "on-failure";
              RestartSec = 3;
              UMask = "0077";
              # CPU model sessions + caches live in this cgroup; the GPU
              # tutor runs as a managed llama-server child.
              MemoryHigh = "6G";
              StateDirectory = "apos-book";
              StateDirectoryMode = "0700";
            };
            Install.WantedBy = [ "graphical-session.target" ];
          };
        };
      };
    };
}
