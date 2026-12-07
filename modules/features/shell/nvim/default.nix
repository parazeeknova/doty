{ self, inputs, ... }:

let
  repo = "/home/parazeeknova/apostrophe";
  nvimDir = "${repo}/modules/features/shell/nvim/config";
in
{

  flake.nixosModules.parazeeknovaNvim =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    {
      home-manager.users.parazeeknova =
        {
          config,
          pkgs,
          lib,
          ...
        }:
        let
          inherit (config.lib.file) mkOutOfStoreSymlink;
        in
        {
          xdg.configFile = {
            "nvim".source = mkOutOfStoreSymlink nvimDir;
          };

          home.packages = with pkgs; [
            lua-language-server
            stylua
            prettierd
          ];
        };
    };
}
