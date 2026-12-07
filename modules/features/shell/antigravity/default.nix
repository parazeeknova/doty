{ self, inputs, ... }:

let
  repo = "/home/parazeeknova/doty";
  antigravityDir = "${repo}/modules/features/shell/antigravity";
in
{
  flake.nixosModules.parazeeknovaAntigravity =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    {
      home-manager.users.parazeeknova =
        { config, dotyMcp, ... }:
        let
          inherit (config.lib.file) mkOutOfStoreSymlink;
          existingMcp = builtins.fromJSON (builtins.readFile ./mcp_config.json);
        in
        {
          sops.templates."antigravity-mcp.json".content = builtins.toJSON (
            existingMcp
            // {
              mcpServers = existingMcp.mcpServers // {
                openobserve = {
                  serverUrl = dotyMcp.openobserve.url;
                  inherit (dotyMcp.openobserve) headers;
                };
                inherit (dotyMcp) dokploy-primary podman;
              };
            }
          );

          home.file = {
            ".gemini/config/mcp_config.json" = {
              source = mkOutOfStoreSymlink config.sops.templates."antigravity-mcp.json".path;
              force = true;
            };
            ".gemini/antigravity-cli/settings.json" = {
              source = mkOutOfStoreSymlink "${antigravityDir}/settings.json";
              force = true;
            };
          };
        };
    };
}
