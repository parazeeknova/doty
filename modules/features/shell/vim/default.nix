{ self, inputs, ... }:

let
  repo = "/home/parazeeknova/apostrophe";
  vimDir = "${repo}/modules/features/shell/vim";
in
{

  flake.nixosModules.parazeeknovaVim =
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
          themeCache = "${config.home.homeDirectory}/.cache/apos/theme";
        in
        {
          xdg.configFile = {
            "vim/vimrc".source = mkOutOfStoreSymlink "${vimDir}/vimrc";
            "vim/apos.vim".source = mkOutOfStoreSymlink "${vimDir}/apos.vim";
            "vim/colors/matugen.vim".source = mkOutOfStoreSymlink "${themeCache}/vim/colors/matugen.vim";
            "vim/colors/matugen.vim.template".source =
              mkOutOfStoreSymlink "${vimDir}/colors/matugen.vim.template";
          };
        };
    };
}
