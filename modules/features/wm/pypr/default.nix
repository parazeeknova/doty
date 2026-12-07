{ self, inputs, ... }:

let
  repo = "/home/parazeeknova/apostrophe";
  pyprDir = "${repo}/modules/features/wm/pypr";
in
{

  flake.nixosModules.parazeeknovaPypr =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    {

      home-manager.users.parazeeknova =
        { config, pkgs, ... }:
        let
          inherit (config.lib.file) mkOutOfStoreSymlink;
        in
        {
          home.packages = [
            (pkgs.pyprland.overrideAttrs (old: {
              patches = (old.patches or [ ]) ++ [ ./patches/hyprland-ipc-disconnect.patch ];
            }))
          ];

          xdg.configFile = {
            "pypr/config.toml".source = mkOutOfStoreSymlink "${pyprDir}/config.toml";
          };
        };
    };
}
