# Same animated Black/White sprite set used by Pocket Dots, pinned to a PokeAPI revision.
{ pkgs }:
let
  revision = "97d1af6e69e0ca7b988526c1722d4e7f63ab5790";
  base = "https://raw.githubusercontent.com/PokeAPI/sprites/${revision}/sprites/pokemon/versions/generation-v/black-white/animated";
  hashes = {
    "1" = "sha256-NU9OdObD3+Ws/AdYcHwH0Hku9ZJ5HQWkPf3ewT80y5M=";
    "4" = "sha256-1diYgH+2HF6t7s9xoCO1Q8x3QOcsgzvsVJHvvh7ssMI=";
    "7" = "sha256-z7LAeZwGLAm69JyozZRsSlO7QhR+1syBG4h5KBx5qjA=";
    "25" = "sha256-DdyUxvjNQy4/2JcrTsoqe3L7+vEwwZcHJgif62/brMA=";
    "39" = "sha256-GUenXfIZZojKsoTHEu9MuUBWXtZG9cEQGETN5hDeVhQ=";
    "52" = "sha256-3t5+4oBUYDGnem5ZxTmxP2tji4mtWrjQG1IU01xdLNQ=";
    "94" = "sha256-pqu3TZlPvBhYHFGb/gR3Q8lSPDowiYxI01NsPz8Gg60=";
    "133" = "sha256-zJ67J7iXNwmWcqr0f8RxZ8JnJdtyDe8Y0mqmYZDK8Xs=";
    "143" = "sha256-5oM0B0XbF7FaXF0YRNCTDoEDhE3fGUvMUXp1ttTyOZE=";
    "149" = "sha256-6oM1gmC/LyCBwwsVwR+Uy33r0/Ac1ySpBm07q1yAQ+M=";
    "150" = "sha256-LDBAtHmqSN/KxL7FeM4G691jEj8KQwfegmfnf6uFvTI=";
    "151" = "sha256-bkD4IB/iVCcYzUo6KwiqUSGKPksHjTsfJ6uyn/IkW0Q=";
    "197" = "sha256-1DBQiqnbEos6N8pAJhPB0CeViCkojiuhrP954yYjOqM=";
    "249" = "sha256-EqTeQJ1/UaSta9MQbwD1p0VR2BxKZiq0rQ+ki3tUuiA=";
    "254" = "sha256-Mpe03mCqpQuCJR9OL+O0X/7PdJ4JpAJea/kQcF4DCo8=";
    "282" = "sha256-W6I5Pa2rG2WlCWSvhLUPVH2Go9ZV04GvckaXXewGCII=";
    "384" = "sha256-7N2cGVi4aktUmsnjm1F9UKw8AlaKOl1RRNhyv7gEJyQ=";
    "448" = "sha256-ctwirjKjKnmdhLivS6M3GmpfKk8GwUNUaK86lrjOFno=";
    "491" = "sha256-8vEMiGADE2aLNW+0W6YI8go7QuQPfBmkG5zmtVa8WD4=";
    "658" = "sha256-UZLNTqoQPACH8YaGza9WST1ZRiExjmoRCwKtvKdW8ok=";
    "778" = "sha256-lvDaihud90D7htoDiWU4lxRjbc6ERqgCOD18E+BHlNM=";
    "906" = "sha256-O6QMu2LhTXZMI05WSyoHlQ3N2JLSiArAJP6RiUAaTVw=";
    "909" = "sha256-E8lp57OVPaF4xQjc0mcSrh3D+oYjNBiYtbkaDmQN1Bc=";
    "912" = "sha256-EA49sATyNPXqaY/GzxmnW0sLt5dssQqVol34cqnyO3o=";
  };
  ids = builtins.attrNames hashes;
  sources = builtins.mapAttrs (
    id: hash:
    pkgs.fetchurl {
      url = "${base}/${id}.gif";
      inherit hash;
    }
  ) hashes;
in
pkgs.runCommand "fastfetch-pokemon-sprites"
  {
    nativeBuildInputs = [
      pkgs.chafa
      pkgs.imagemagick
    ];
  }
  ''
    mkdir -p "$out"
    for sprite in ${pkgs.lib.escapeShellArgs (map (id: sources.${id}) ids)}; do
      name="''${sprite##*-}"
      id="''${name%.gif}"
      cp "$sprite" "$out/$name"
      magick "$sprite[0]" -trim +repage "$TMPDIR/frame.png"
      chafa --colors=full --format=symbols --symbols=block+sextant+octant+half+quad+space \
        --dither=none --size=26x13 "$TMPDIR/frame.png" > "$out/$id.txt"
    done
    printf '%s\n' ${pkgs.lib.escapeShellArgs ids} > "$out/ids"
  ''
