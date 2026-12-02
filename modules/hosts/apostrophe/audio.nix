{ ... }:
{
  flake.nixosModules.apostropheAudio =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cmediaCard = "alsa_card.usb-ASUSTeK_COMPUTER_INC._C-Media_R__Audio-00";
      cmediaAnalog = "alsa_output.usb-ASUSTeK_COMPUTER_INC._C-Media_R__Audio-00.analog-stereo";
      acp = "${config.services.pipewire.package}/share/alsa-card-profile/mixer";

      # Software volume alone leaves the USB PCM control at its old gain.
      # Use a separate playback path to put PCM at unity and expose volume
      # and mute in software, while reusing the stock capture and HDMI paths.
      cmediaMixer = pkgs.runCommand "doty-fx707zm-acp" { } ''
        mkdir -p "$out/paths"
        ln -s ${acp}/paths/* "$out/paths/"

        sed -e '/^\[General\]$/a description = Analog Output' \
            -e 's/^\.include analog-output.conf.common$/.include doty-cmedia-output.conf.common/' \
            ${acp}/paths/analog-output.conf > "$out/paths/doty-cmedia-output.conf"

        sed '/^\[Element PCM\]$/,/^\[/ {
          s/^switch = mute$/switch = on/
          s/^volume = merge$/volume = zero/
        }' ${acp}/paths/analog-output.conf.common > "$out/paths/doty-cmedia-output.conf.common"

        sed '/^\[Mapping analog-stereo\]$/,/^\[/ {
          s/^paths-output = analog-output /paths-output = doty-cmedia-output /
        }' ${acp}/profile-sets/default.conf > "$out/profile.conf"
        grep -q '^paths-output = doty-cmedia-output ' "$out/profile.conf"
      '';

      audio = config.apostrophe.audio;
      speakerIr =
        pkgs.runCommand "fx707zm-speaker-correction.wav"
          {
            nativeBuildInputs = [ (pkgs.python3.withPackages (ps: [ ps.numpy ])) ];
          }
          ''python ${./fx707zm_speaker_ir.py} "$out"'';

      biquad = name: label: control: {
        type = "builtin";
        inherit name label control;
      };
      peakLimiter = {
        nodes = [
          {
            type = "lv2";
            name = "limiter";
            plugin = "http://lsp-plug.in/plugins/lv2/limiter_stereo";
            control = {
              alr = 0;
              boost = 0;
              th = 0.794328; # −2 dBFS
            };
          }
        ];
        inputs = [
          "limiter:in_l"
          "limiter:in_r"
        ];
        outputs = [
          "limiter:out_l"
          "limiter:out_r"
        ];
      };
      highpass = biquad "highpass" "bq_highpass" {
        Freq = 105.0;
        Q = 0.7071;
      };

      # Sink graphs run from highest index to lowest. PipeWire duplicates
      # mono graphs for both channels before the stereo limiter at index zero.
      oemGraphs = [
        peakLimiter
        {
          nodes = [
            highpass
            {
              type = "builtin";
              name = "correction";
              label = "convolver";
              config.filename = "${speakerIr}";
            }
          ];
          links = [
            {
              output = "highpass:Out";
              input = "correction:In";
            }
          ];
        }
      ];
      legacyGraphs = [
        peakLimiter
        {
          nodes = [
            highpass
            (biquad "warmth" "bq_peaking" {
              Freq = 230.0;
              Q = 0.9;
              Gain = 2.0;
            })
          ];
          links = [
            {
              output = "highpass:Out";
              input = "warmth:In";
            }
          ];
        }
        {
          nodes = [
            (biquad "midrange" "bq_peaking" {
              Freq = 950.0;
              Q = 1.1;
              Gain = -1.5;
            })
            (biquad "presence" "bq_peaking" {
              Freq = 3100.0;
              Q = 0.9;
              Gain = 1.0;
            })
          ];
          links = [
            {
              output = "midrange:Out";
              input = "presence:In";
            }
          ];
        }
      ];
      directRtkit."module.rt.args"."rtportal.enabled" = false;
    in
    {
      options.apostrophe.audio.speakerTuning = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Apply the FX707ZM speaker DSP to its onboard C-Media analog output.";
      };

      options.apostrophe.audio.speakerProfile = lib.mkOption {
        type = lib.types.enum [
          "oem"
          "legacy"
        ];
        default = "oem";
        description = "Select the OEM-derived speaker correction or the previous FX707ZM equalizer.";
      };

      config = {
        services.pulseaudio.enable = false;
        security.rtkit.enable = true;
        systemd.user.services.wireplumber.environment.ACP_PATHS_DIR = "${cmediaMixer}/paths";
        services.pipewire = {
          enable = true;
          alsa.enable = true;
          alsa.support32Bit = true;
          pulse.enable = true;
          # The ALSA sink's converter runs inside the PipeWire daemon.
          extraLv2Packages = lib.optional audio.speakerTuning pkgs.lsp-plugins;

          extraConfig = {
            client."50-doty-rtkit" = directRtkit;
            jack."50-doty-rtkit" = directRtkit;
          };

          wireplumber = {
            extraConfig = {
              "50-doty-audio" = {
                # Scope software playback volume to the onboard codec.
                "monitor.alsa.rules" = [
                  {
                    matches = [
                      {
                        "device.name" = cmediaCard;
                        "device.vendor.id" = "0x0b05";
                        "device.product.id" = "0x6205";
                      }
                    ];
                    actions.update-props."device.profile-set" = "${cmediaMixer}/profile.conf";
                  }
                ];
                "monitor.bluez.rules" = [
                  {
                    matches = [ { "device.name" = "~bluez_card.*"; } ];
                    actions.update-props."bluez5.auto-connect" = [
                      "a2dp_sink"
                      "a2dp_source"
                    ];
                  }
                ];
              };
              "60-doty-fx707zm-speakers" = lib.mkIf audio.speakerTuning {
                # WirePlumber 0.5.19 attaches this directly to the existing ALSA
                # sink, so routing and volume retain the original node name.
                "node.filter-graph.rules" = [
                  {
                    matches = [
                      {
                        "node.name" = cmediaAnalog;
                        "media.class" = "Audio/Sink";
                        "alsa.components" = "USB0b05:6205";
                      }
                    ];
                    actions.create-filter-graph = if audio.speakerProfile == "oem" then oemGraphs else legacyGraphs;
                  }
                ];
              };
            };
          };
        };
      };
    };
}
