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
