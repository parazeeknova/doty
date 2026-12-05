{ self, ... }:
{
  perSystem =
    { pkgs, ... }:
    {
      packages.doty-caret = pkgs.callPackage ./_packages/default.nix.inc { };
      packages.doty-caret-model = pkgs.callPackage ./_packages/model.nix.inc { };
    };

  flake.nixosModules.parazeeknovaCaretSuggestions =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.doty.caretSuggestions;
      packages = self.packages.${pkgs.stdenv.hostPlatform.system};
      args =
        lib.optionals cfg.neural [
          "--model"
          packages.doty-caret-model
        ]
        ++ lib.optionals cfg.personalization [
          "--learn"
          "%S/doty-caret/words.db"
        ]
        ++ lib.optional cfg.tabCenter "--tab-center";
    in
    {
      options.doty.caretSuggestions = {
        enable = lib.mkEnableOption "the native Wayland caret suggestions input method";
        neural = lib.mkEnableOption "local SmolLM2 reranking";
        personalization = lib.mkEnableOption "the local user dictionary and word-pair learning";
        tabCenter = lib.mkEnableOption "Tab acceptance of the center suggestion outside selection mode";
      };

      config = lib.mkIf cfg.enable {
        nixpkgs.overlays = [
          (_: prev: {
            hyprland = prev.hyprland.overrideAttrs (old: {
              patches = (old.patches or [ ]) ++ [
                ../../../hosts/apostrophe/hyprland-ime-popup-prefer-above.patch
              ];
            });
          })
        ];
        home-manager.users.parazeeknova = {
          home.packages = [ packages.doty-caret ];
          home.file.".pi/agent/extensions/doty_caret.ts".source = ./pi/doty_caret.ts;
          programs.fish.shellAliases =
            lib.genAttrs [ "codex-compose" "claude-compose" "pi-compose" "opencode-compose" ]
              (
                name: "env EDITOR=doty-prompt-editor VISUAL=doty-prompt-editor ${lib.removeSuffix "-compose" name}"
              );
          programs.fish.functions = lib.genAttrs [ "codex" "opencode" ] (name: ''
            if set -q WAYLAND_DISPLAY; and set -q XDG_RUNTIME_DIR
                env EDITOR=doty-prompt-editor VISUAL=doty-prompt-editor ${name} $argv
            else
                command ${name} $argv
            end
          '');
          wayland.windowManager.hyprland.extraConfig = lib.mkAfter ''
            hl.config({ decoration = { blur = { input_methods = true } } })
            hl.window_rule({
              name = "doty-prompt-composer",
              match = { initial_title = "^Doty Prompt Composer$" },
              float = true,
              center = true
            })
            -- A system switch can reload this file before the new Hyprland starts.
            if hl.get_config("input.ime_popup_prefer_above") ~= nil then
              hl.config({ input = {
                ime_popup_prefer_above = true,
                ime_require_current_commit = true,
                ime_acknowledge_text_input = true
              } })
            end
          '';
          systemd.user.services.doty-caret = {
            Unit = {
              Description = "Local caret suggestions";
              PartOf = [ "graphical-session.target" ];
              # A target dependency can start before the target itself is ready.
              After = [ "wayland-session-waitenv.service" ];
              ConditionEnvironment = "WAYLAND_DISPLAY";
            };
            Service = {
              ExecStart = lib.escapeShellArgs ([ (lib.getExe packages.doty-caret) ] ++ args);
              Restart = "on-failure";
              RestartSec = 3;
              UMask = "0077";
            }
            // lib.optionalAttrs cfg.personalization {
              StateDirectory = "doty-caret";
              StateDirectoryMode = "0700";
            };
            Install.WantedBy = [ "graphical-session.target" ];
          };
        };
      };
    };
}
