{ self, inputs, ... }: {

  flake.nixosModules.parazeeknovaBat =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    {

      home-manager.users.parazeeknova = { config, ... }: {
        programs.bat = {
          enable = true;
        };

        xdg.configFile = {
          "bat/config".source =
            config.lib.file.mkOutOfStoreSymlink "/home/parazeeknova/apostrophe/modules/features/shell/bat/config";
          "bat/themes/matugen.tmTheme".source =
            config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/.cache/apos/theme/bat/themes/matugen.tmTheme";
          "bat/themes/matugen.tmTheme.template".source =
            config.lib.file.mkOutOfStoreSymlink "/home/parazeeknova/apostrophe/modules/features/shell/bat/themes/matugen.tmTheme.template";
        };
      };
    };
}
