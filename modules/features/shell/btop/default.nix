{ self, inputs, ... }: {

  flake.nixosModules.parazeeknovaBtop =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    {

      home-manager.users.parazeeknova = { config, ... }: {
        programs.btop = {
          enable = true;
        };

        xdg.configFile = {
          "btop/btop.conf".source =
            config.lib.file.mkOutOfStoreSymlink "/home/parazeeknova/apostrophe/modules/features/shell/btop/btop.conf";
          "btop/themes/matugen.theme".source =
            config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/.cache/apos/theme/btop/themes/matugen.theme";
          "btop/themes/matugen.theme.template".source =
            config.lib.file.mkOutOfStoreSymlink "/home/parazeeknova/apostrophe/modules/features/shell/btop/themes/matugen.theme.template";
        };
      };
    };
}
