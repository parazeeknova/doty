{ self, inputs, ... }: {

  flake.nixosModules.parazeeknovaPortless =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    let
      portless = pkgs.stdenv.mkDerivation rec {
        pname = "portless";
        version = "0.19.0";

        src = pkgs.fetchurl {
          url = "https://registry.npmjs.org/portless/-/portless-${version}.tgz";
          sha256 = "1a6k98z5g87ibzgbblj1j3pb6f84rny3hpizn62xc3v6rr9cfh1p";
        };

        nativeBuildInputs = [ pkgs.makeWrapper ];

        installPhase = ''
          mkdir -p $out/libexec/portless $out/bin
          cp -r * $out/libexec/portless/
          makeWrapper ${pkgs.nodejs}/bin/node $out/bin/portless \
            --add-flags "$out/libexec/portless/dist/cli.js"
        '';
      };
    in
    {
      environment.systemPackages = [ portless ];

      # Portless HTTPS reverse proxy for *.localhost dev domains.
      systemd.services.portless = {
        description = "Portless HTTPS proxy";
        wantedBy = [ "multi-user.target" ];
        after = [
          "network-online.target"
          "NetworkManager-wait-online.service"
        ];
        wants = [ "network-online.target" ];
        path = with pkgs; [
          openssl
          nodejs
          coreutils
        ];
        environment = {
          # Share the route store with Portless commands run by this user.
          PORTLESS_STATE_DIR = "${config.users.users.parazeeknova.home}/.portless";
        };
        serviceConfig = {
          Type = "simple";
          User = config.users.users.parazeeknova.name;
          AmbientCapabilities = [ "CAP_NET_BIND_SERVICE" ];
          CapabilityBoundingSet = [ "CAP_NET_BIND_SERVICE" ];
          NoNewPrivileges = true;
          # Apostrophe installs the Portless CA through security.pki.certificateFiles.
          ExecStart = "${portless}/bin/portless proxy start --foreground --port 443 --https --skip-trust";
          Restart = "on-failure";
          RestartSec = 2;
          KillSignal = "SIGTERM";
          TimeoutStopSec = 5;
        };
      };
    };
}
