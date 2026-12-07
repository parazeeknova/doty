{ self, inputs, ... }:

let
  repo = "/home/parazeeknova/apostrophe";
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
        { config, aposMcp, ... }:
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
                  serverUrl = aposMcp.openobserve.url;
                  inherit (aposMcp.openobserve) headers;
                };
                inherit (aposMcp) dokploy-primary podman;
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
