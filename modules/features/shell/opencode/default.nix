{ ... }:

let
  repo = "/home/parazeeknova/apostrophe";
  opencodeDir = "${repo}/modules/features/shell/opencode";
in
{

  flake.nixosModules.parazeeknovaOpencode =
    { ... }:
    {

      home-manager.users.parazeeknova =
        { config, pkgs, ... }:
        let
          inherit (config.lib.file) mkOutOfStoreSymlink;
          themeCache = "${config.home.homeDirectory}/.cache/apos/theme";
        in
        {
          sops.secrets = {
            hive-api-key = { };
            meta-api-key = { };
            openrouter-api-key = { };
            tinyfish-api-key = { };
          };

          xdg.configFile = {
            "opencode/opencode.json".source = mkOutOfStoreSymlink "${opencodeDir}/opencode.json";
            "opencode/rea-java".source = pkgs.jdk25.home;
            "opencode/tui.json".source = mkOutOfStoreSymlink "${opencodeDir}/tui.json";
            "opencode/themes/matugen.json".source =
              mkOutOfStoreSymlink "${themeCache}/opencode/themes/matugen.json";
            "opencode/themes/matugen.json.template".source =
              mkOutOfStoreSymlink "${opencodeDir}/themes/matugen.json.template";
            "opencode/AGENTS.md".source = mkOutOfStoreSymlink "${opencodeDir}/AGENTS.md";
          };
        };
    };
}
