{ self, inputs, ... }:
let
  pins = builtins.fromJSON (builtins.readFile ../../../../.tack/pins.lock.json);
  apps = [
    "monologue"
    "omacalc"
    "omacut"
    "omawrite"
    "plain"
  ];
in
{
  perSystem =
    { pkgs, lib, ... }:
    let
      mkApp =
        pname:
        let
          pin = "omarchy-${pname}";
          media = builtins.elem pname [
            "monologue"
            "omacut"
          ];
          themeSource =
            if
              builtins.elem pname [
                "omacalc"
                "omawrite"
              ]
            then
              "backend"
            else
              "theme";
        in
        pkgs.stdenv.mkDerivation {
          inherit pname;
          src = inputs.${pin};
          version = "unstable-${lib.substring 0 8 pins.${pin}.rev}";
          nativeBuildInputs = with pkgs; [
            cmake
            ninja
            pkg-config
            qt6.wrapQtAppsHook
          ];
          buildInputs =
            with pkgs;
            [
              qt6.qtbase
              qt6.qtdeclarative
              qt6.qtwayland
              qt6.qtsvg
            ]
            ++ lib.optional media qt6.qtmultimedia
            ++ lib.optionals (pname == "monologue") [
              libpulseaudio
              libjpeg_turbo
            ];
          postPatch = ''
            substituteInPlace src/${themeSource}.cpp \
              --replace-fail '/.local/state/omarchy/current' '/.cache/quickshell/omarchy'
          '';
          ninjaFlags = [ pname ];
          installPhase = ''
            runHook preInstall
            install -Dm755 ${pname} "$out/bin/${pname}"
            install -Dm644 ../pkgbuild/${pname}.desktop "$out/share/applications/${pname}.desktop"
            install -Dm644 ../pkgbuild/${pname}.svg "$out/share/icons/hicolor/scalable/apps/${pname}.svg"
            install -Dm644 ../LICENSE "$out/share/licenses/${pname}/LICENSE"
            runHook postInstall
          '';
          qtWrapperArgs = lib.optionals media [
            "--prefix PATH : ${lib.makeBinPath [ pkgs.ffmpeg ]}"
          ];
          meta = {
            homepage = "https://github.com/omacom/${pname}";
            license = lib.licenses.mit;
            mainProgram = pname;
            platforms = lib.platforms.linux;
          };
        };
    in
    {
      packages = lib.genAttrs apps mkApp;
    };

  flake.nixosModules.parazeeknovaOmarchy =
    { pkgs, ... }:
    let
      packages = self.packages.${pkgs.stdenv.hostPlatform.system};
    in
    {
      environment.systemPackages = builtins.map (name: packages.${name}) apps;
      home-manager.users.parazeeknova.home.activation.refreshOmarchyTheme =
        inputs.home-manager.lib.hm.dag.entryAfter [ "writeBoundary" ]
          ''
            run ${packages.apos-runtime}/libexec/apos/theme_switcher --refresh-omarchy
          '';
    };
}
