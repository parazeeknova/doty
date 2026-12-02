{ pkgs, pipewire }:
let
  renderer = pkgs.rustPlatform.buildRustPackage (finalAttrs: {
    pname = "doty-truehd-render";
    version = "0.1.0";
    src = pkgs.fetchFromGitHub {
      owner = "kristofferR";
      repo = "SpatialAudioBridge";
      rev = "fb8f48ce4dcabfa288057f47a79f740cc6cac899";
      hash = "sha256-GEURHPny57f4BKscU4MQbcv6fK84P/JvPoPBpsxttwE=";
    };
    sourceRoot = "source/Rust/SpatialAudioCore";
    cargoDeps =
      (pkgs.rustPlatform.fetchCargoVendor {
        inherit (finalAttrs)
          pname
          version
          src
          sourceRoot
          ;
        hash = "sha256-6JJWw6t9P40ueNmbZrpbHnfk/XfaEdQmMUOIsLd3XWk=";
      }).overrideAttrs
        {
          # Discover only the standalone dca crate. Its upstream workspace
          # has an unrelated plugin with an out-of-tree path dependency.
          buildCommand = ''
            cp -r "$vendorStaging" staged
            workspace=staged/git/a717bae441b116485f0254603dc20a6ede65d8c6/Cargo.toml
            chmod u+w "$workspace"
            printf '[workspace]\nmembers = ["dca"]\nresolver = "3"\n' > "$workspace"
            fetch-cargo-vendor-util create-vendor "$PWD/staged" "$out"
          '';
        };
    postPatch = ''
      install -Dm644 ${./doty_truehd_render.rs} src/bin/doty-truehd-render.rs
    '';
  });
in
pkgs.writeShellApplication {
  name = "doty-truehd-play";
  runtimeInputs = [
    pkgs.ffmpeg
    pkgs.jq
    pipewire
    renderer
  ];
  text = ''
    if (( $# < 1 || $# > 2 )); then
      echo 'Usage: doty-truehd-play FILE [AUDIO_TRACK]' >&2
      exit 2
    fi
    if [[ ! -f "$1" ]]; then
      echo "File not found: $1" >&2
      exit 2
    fi
    input=$(realpath -- "$1")
    track="''${2:-0}"
    if [[ ! "$track" =~ ^[0-9]+$ ]]; then
      echo 'AUDIO_TRACK must be a zero-based audio track number.' >&2
      exit 2
    fi
    stream=$(ffprobe -v error -select_streams "a:$track" \
      -show_entries stream=codec_name,sample_rate -of json "$input")
    if ! rate=$(jq -er '.streams[0] | select(.codec_name == "truehd") | .sample_rate' <<< "$stream"); then
      echo "Audio track $track must contain TrueHD Atmos." >&2
      exit 2
    fi
    # SpatialAudioCore places the side pair before the rear pair.
    ffmpeg -nostdin -v error -i "$input" -map "0:a:$track" -c copy -f truehd - \
      | doty-truehd-render "$rate" \
      | pw-cat --playback --raw --format f32 --rate "$rate" --channels 12 \
          --channel-map FL,FR,FC,LFE,SL,SR,RL,RR,TFL,TFR,TRL,TRR \
          --media-role Movie -
  '';
}
