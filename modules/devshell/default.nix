{ self, inputs, ... }: {
  perSystem =
    { pkgs, ... }:
    {
      packages.doty = pkgs.runCommandCC "doty" {
        nativeBuildInputs = [ pkgs.rustc pkgs.makeWrapper ];
      } ''
        mkdir -p "$out/bin"
        rustc --edition=2024 -C opt-level=2 ${../../wabi/rebuild.rs} -o "$out/bin/doty"
        wrapProgram "$out/bin/doty" --prefix PATH : ${pkgs.lib.makeBinPath [
          pkgs.git
          pkgs.tack
          pkgs.nix-output-monitor
        ]}
      '';

      packages.doty-sleep = pkgs.rustPlatform.buildRustPackage {
        pname = "doty-sleep";
        version = "0.1.0";
        src = ../../wabi;
        cargoLock.lockFile = ../../wabi/Cargo.lock;
        nativeBuildInputs = [ pkgs.pkg-config ];
        buildInputs = [ pkgs.sqlite ];
        cargoBuildFlags = [ "--bin" "doty-sleep" ];
        cargoTestFlags = [ "--bin" "doty-sleep" ];
        meta.mainProgram = "doty-sleep";
      };

      devShells.default = pkgs.mkShell {
        name = "doty-dev";

        nativeBuildInputs = with pkgs; [
          rustc
          cargo
          clippy
          rustfmt
          pkg-config
          openssl
          nixfmt
          qt6.qtdeclarative
          stylua
          gnumake
          git
          tack
          sops
          age
        ];

        RUST_SRC_PATH = "${pkgs.rustPlatform.rustLibSrc}";
      };
    };
}
