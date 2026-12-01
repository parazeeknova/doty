{ self, inputs, ... }:

let
  repo = "/home/parazeeknova/doty";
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
        in
        {
          home.packages = [
            pkgs.git
            pkgs.git-lfs
          ];

          home.file.".ssh/config".source = mkOutOfStoreSymlink "${gitDir}/ssh-config";

          xdg.configFile = {
            "git/config".source = mkOutOfStoreSymlink "${gitDir}/config";
            "git/github-known-hosts".source = mkOutOfStoreSymlink "${gitDir}/github-known-hosts";
            "git/colors".source = mkOutOfStoreSymlink "${gitDir}/colors";
            "git/colors.template".source = mkOutOfStoreSymlink "${gitDir}/colors.template";
            "git/ignore".source = mkOutOfStoreSymlink "${gitDir}/ignore";
            "git/attributes".source = mkOutOfStoreSymlink "${gitDir}/attributes";
          };

          systemd.user.services.github-ssh-keys = {
            Unit = {
              Description = "Unlock GitHub SSH keys for the desktop session";
              Requires = [ "ssh-agent.service" ];
              After = [ "ssh-agent.service" ];
              PartOf = [ "graphical-session.target" ];
              ConditionPathExists = [
                "%h/.ssh/github_signing_key"
                "%h/.ssh/github_auth_key"
              ];
            };
            Service = {
              Type = "exec";
              Environment = [
                "SSH_AUTH_SOCK=%t/ssh-agent.socket"
                "SSH_ASKPASS=${pkgs.seahorse}/libexec/seahorse/ssh-askpass"
                "SSH_ASKPASS_REQUIRE=force"
              ];
              ExecStart = "${pkgs.writeShellScript "unlock-github-ssh-keys" ''
                result=0
                for key in "$HOME/.ssh/github_signing_key" "$HOME/.ssh/github_auth_key"; do
                  if ${pkgs.openssh}/bin/ssh-add -T "$key.pub" >/dev/null 2>&1; then
                    continue
                  fi
                  ${pkgs.openssh}/bin/ssh-add "$key" || result=1
                done
                exit "$result"
              ''}";
            };
            Install.WantedBy = [ "graphical-session.target" ];
          };
        };
    };
}
