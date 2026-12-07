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
            "opencode/themes".source = mkOutOfStoreSymlink "${opencodeDir}/themes";
            "opencode/AGENTS.md".source = mkOutOfStoreSymlink "${opencodeDir}/AGENTS.md";
          };
        };
    };
}
