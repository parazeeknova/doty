{ self, inputs, ... }:

let
  repo = "/home/parazeeknova/apostrophe";
  gitDir = "${repo}/modules/home/programs/git";
in
{

  flake.nixosModules.parazeeknovaGit =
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

          credentialAskpass = pkgs.writeShellScript "github-credential-askpass" ''
            case "$1" in
              "Enter passphrase for "*) ;;
              *) exit 1 ;;
            esac
            exec ${pkgs.systemd}/bin/systemd-creds --user --no-ask-password \
              --name="$APOS_GITHUB_CREDENTIAL_NAME" decrypt "$APOS_GITHUB_CREDENTIAL" -
          '';

          githubKeys = pkgs.writeShellApplication {
            name = "apos-github-keys";
            runtimeInputs = [
              pkgs.coreutils
              pkgs.openssh
              pkgs.systemd
            ];
            runtimeEnv = {
              APOS_GITHUB_ASKPASS = credentialAskpass;
              APOS_GITHUB_GUI_PROMPT = "${pkgs.seahorse}/libexec/seahorse/ssh-askpass";
            };
            text = builtins.readFile ./git/github_keys.sh;
          };
        in
        {
          home.packages = [
            pkgs.git
            pkgs.git-lfs
            githubKeys
          ];

          home.file.".ssh/config".source = mkOutOfStoreSymlink "${gitDir}/ssh-config";

          xdg.configFile = {
            "git/config".source = mkOutOfStoreSymlink "${gitDir}/config";
            "git/github-known-hosts".source = mkOutOfStoreSymlink "${gitDir}/github-known-hosts";
            "git/colors".source =
              mkOutOfStoreSymlink "${config.home.homeDirectory}/.cache/apos/theme/git/colors";
            "git/colors.template".source = mkOutOfStoreSymlink "${gitDir}/colors.template";
            "git/ignore".source = mkOutOfStoreSymlink "${gitDir}/ignore";
            "git/attributes".source = mkOutOfStoreSymlink "${gitDir}/attributes";
          };

          systemd.user.services.github-ssh-keys = {
            Unit = {
              Description = "Load saved GitHub SSH keys";
              Requires = [ "ssh-agent.service" ];
              After = [ "ssh-agent.service" ];
              PartOf = [ "graphical-session.target" ];
            };
            Service = {
              Type = "oneshot";
              ExecStart = "${lib.getExe githubKeys} unlock";
            };
          };

          systemd.user.timers.github-ssh-keys = {
            Unit = {
              Description = "Keep saved GitHub SSH keys available in the desktop session";
              PartOf = [
                "graphical-session.target"
                "ssh-agent.service"
              ];
              After = [
                "wayland-session-waitenv.service"
                "ssh-agent.service"
              ];
            };
            Timer = {
              OnActiveSec = "1s";
              OnCalendar = "*-*-* 00,06,12,18:00:00";
              Persistent = true;
              AccuracySec = "1s";
            };
            Install.WantedBy = [ "graphical-session.target" ];
          };
        };
    };
}
