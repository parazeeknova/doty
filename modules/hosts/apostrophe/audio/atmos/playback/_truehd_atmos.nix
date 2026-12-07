{ pkgs, pipewire }:
let
  renderer = pkgs.rustPlatform.buildRustPackage (finalAttrs: {
    pname = "apos-truehd-render";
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
      install -Dm644 ${./apos_truehd_render.rs} src/bin/apos-truehd-render.rs
    '';
  });
in
pkgs.writeShellApplication {
  name = "apos-truehd-play";
  runtimeInputs = [
    pkgs.ffmpeg
    pkgs.jq
    pipewire
    renderer
  ];
  text = ''
    video=false
    if [[ "''${1:-}" == --video ]]; then
      video=true
      shift
    fi
    if [[ "''${1:-}" == -- ]]; then
      shift
    fi
    if (( $# < 1 || $# > 2 )); then
      echo 'Usage: apos-truehd-play [--video] [--] FILE [AUDIO_TRACK]' >&2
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
      -show_entries format=start_time:stream=codec_name,sample_rate,start_time -of json "$input")
    if ! rate=$(jq -er '.streams[0] | select(.codec_name == "truehd") | .sample_rate' <<< "$stream"); then
      echo "Audio track $track must contain TrueHD Atmos." >&2
      exit 2
    fi
    render() {
      # The elementary stream carries no container timestamps. Use packet
      # numbers so millisecond Matroska timestamps cannot produce duplicate DTS.
      ffmpeg -nostdin -v error -i "$input" -map "0:a:$track" -c copy \
        -bsf:a 'setts=ts=N' -f truehd - \
        | apos-truehd-render "$rate"
    }

    if ! "$video"; then
      render | pw-cat --playback --raw --format f32 --rate "$rate" --channels 12 \
        --channel-map FL,FR,FC,LFE,SL,SR,RL,RR,TFL,TFR,TRL,TRR \
        --media-role Movie -
      exit
    fi

    if ! command -v mpv >/dev/null; then
      echo 'Video playback requires mpv on PATH.' >&2
      exit 2
    fi
    if ! offset=$(jq -er --argjson rate "$rate" '
      (((.streams[0].start_time | tonumber) - (.format.start_time | tonumber)) * $rate)
      | round
    ' <<< "$stream"); then
      echo 'The file must provide valid audio and container start times for video playback.' >&2
      exit 2
    fi

    # SpatialAudioCore places sides before rears. WavPack uses the FFmpeg order.
    filters='channelmap=0|1|2|3|6|7|4|5|8|9|10|11:7.1.4'
    if (( offset > 0 )); then
      filters+=",adelay=''${offset}S:all=1"
    elif (( offset < 0 )); then
      filters+=",atrim=start_sample=$((-offset)),asetpts=PTS-STARTPTS"
    fi
    temporary=$(mktemp -d)
    sidecar="$temporary/TrueHD Atmos.mka"
    trap 'rm -f -- "$sidecar"; rmdir -- "$temporary"' EXIT
    echo 'Rendering the TrueHD Atmos track for mpv…' >&2
    render | ffmpeg -nostdin -v error -f f32le -ar "$rate" -ch_layout 7.1.4 -i pipe:0 \
      -af "$filters" -c:a wavpack -metadata title='TrueHD Atmos' "$sidecar"
    mpv --aid=auto --audio-files-clr --audio-file="$sidecar" --audio-channels=auto -- "$input"
  '';
}
