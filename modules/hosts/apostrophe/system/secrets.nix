{ ... }:
{
  flake.nixosModules.apostropheSecrets =
    { config, lib, ... }:
    {
      options.apostrophe.secrets.enable = lib.mkEnableOption "Doty services and configuration backed by SOPS";

      config.sops = lib.mkIf config.apostrophe.secrets.enable {
        defaultSopsFile = ../../../../secrets/secrets.yaml;
        age.keyFile = "${config.users.users.parazeeknova.home}/.config/sops/age/keys.txt";
        secrets.github-token = {
          path = "/run/secrets/github-token";
          owner = config.users.users.parazeeknova.name;
          group = "users";
          mode = "0400";
        };
        secrets.context7-api-key = {
          path = "/run/secrets/context7-api-key";
          owner = config.users.users.parazeeknova.name;
          group = "users";
          mode = "0400";
        };
        secrets.modal-api-key = {
          path = "/run/secrets/modal-api-key";
          owner = config.users.users.parazeeknova.name;
          group = "users";
          mode = "0400";
        };
        secrets.openrouter-api-key = {
          path = "/run/secrets/openrouter-api-key";
          owner = config.users.users.parazeeknova.name;
          group = "users";
          mode = "0400";
        };
        secrets.anthropic-api-key = {
          path = "/run/secrets/anthropic-api-key";
          owner = config.users.users.parazeeknova.name;
          group = "users";
          mode = "0400";
        };
        secrets.tinyfish-api-key = {
          path = "/run/secrets/tinyfish-api-key";
          owner = config.users.users.parazeeknova.name;
          group = "users";
          mode = "0400";
        };
      };
    };
}
