{ self, inputs, ... }: {

  flake.nixosModules.parazeeknovaCua =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    let
      cua = pkgs.stdenv.mkDerivation rec {
        pname = "cua";
        version = "0.31.12";

        src = pkgs.fetchurl {
          url = "https://github.com/trycua/cua/releases/download/cua-sdk-v${version}/cua-cli-${version}-linux-x64.tar.gz";
          sha256 = "1drdk1zxgb22zr5y9njkrmf25lb5vzdmzc8ky6nhihny0nrcp0mx";
        };

        sourceRoot = ".";
        nativeBuildInputs = [ pkgs.autoPatchelfHook ];
        buildInputs = [ pkgs.stdenv.cc.cc.lib ];

        installPhase = ''
          install -m755 -D cua $out/bin/cua
        '';

        meta = {
          description = "Cua CLI - infrastructure framework for Computer-Use AI agents";
          homepage = "https://github.com/trycua/cua";
          platforms = [ "x86_64-linux" ];
          mainProgram = "cua";
        };
      };

      cua-driver = pkgs.stdenv.mkDerivation rec {
        pname = "cua-driver";
        version = "0.72.0";

        src = pkgs.fetchurl {
          url = "https://github.com/trycua/cua/releases/download/cua-driver-rs-v${version}/cua-driver-rs-${version}-linux-x86_64-binary.tar.gz";
          sha256 = "0542hw6zdlfixv0wsh7j4jnxkipnsx0f91i6frkc2vkkx679cvp0";
        };

        sourceRoot = ".";
        nativeBuildInputs = [ pkgs.autoPatchelfHook ];
        buildInputs = with pkgs; [
          libx11
          libxi
          libxkbcommon
          stdenv.cc.cc.lib
        ];

        installPhase = ''
          install -m755 -D cua-driver $out/bin/cua-driver
          if [ -f cua-cursor-theme ]; then
            install -m755 -D cua-cursor-theme $out/bin/cua-cursor-theme
          fi
          if [ -f libcua_driver_sdk.so ]; then
            install -m755 -D libcua_driver_sdk.so $out/lib/libcua_driver_sdk.so
          fi
        '';

        meta = {
          description = "Cua Driver - computer-use automation driver for AI agents";
          homepage = "https://github.com/trycua/cua";
          platforms = [ "x86_64-linux" ];
          mainProgram = "cua-driver";
        };
      };
    in
    {
      environment.systemPackages = [
        cua
        cua-driver
      ];

      environment.sessionVariables = {
        CUA_DRIVER_RS_ENABLE_WAYLAND = "1";
        HERMES_CUA_DRIVER_CMD = "${cua-driver}/bin/cua-driver";
      };
    };
}
