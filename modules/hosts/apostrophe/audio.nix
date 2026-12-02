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
      speakerDsp = pkgs.runCommand "fx707zm-speaker-dsp" {
        nativeBuildInputs = [
          pkgs.rustc
          pkgs.stdenv.cc
        ];
      } ''
        rustc --edition 2024 -D warnings -O ${./fx707zm_speaker_ir.rs} -o speaker-ir
        mkdir -p "$out/share/fx707zm"
        speaker_ir="$out/share/fx707zm"
        ./speaker-ir oem "$speaker_ir/oem.wav"
        ./speaker-ir music "$speaker_ir/music.wav"

        bundle="$out/lib/lv2/fx707zm-rms.lv2"
        mkdir -p "$bundle"
        rustc --edition 2024 -D warnings -O --crate-type cdylib ${./fx707zm_rms.rs} -o "$bundle/fx707zm_rms.so"
        cp ${./fx707zm_rms.ttl} "$bundle/manifest.ttl"
      '';

      biquad = name: label: control: {
        type = "builtin";
        inherit name label control;
      };
      stereoLv2 = name: plugin: control: {
        nodes = [
          {
            type = "lv2";
            inherit name plugin control;
          }
        ];
        inputs = [
          "${name}:in_l"
          "${name}:in_r"
        ];
        outputs = [
          "${name}:out_l"
          "${name}:out_r"
        ];
      };
      peakLimiter = stereoLv2 "limiter" "http://lsp-plug.in/plugins/lv2/limiter_stereo" {
        alr = 0;
        boost = 0;
        th = 0.794328; # −2 dBFS
      };
      rmsLimiter = stereoLv2 "rms" "urn:doty:fx707zm:rms" { };

      multiband =
        name: bands:
        stereoLv2 name "http://lsp-plug.in/plugins/lv2/mb_compressor_stereo" (
          lib.listToAttrs (
            lib.concatLists (
              lib.genList (
                index:
                let
                  band = lib.elemAt bands index;
                  port = key: value: lib.nameValuePair "${key}_${toString index}" value;
                in
                lib.optionals (index > 0) (
                  [ (port "cbe" (if index < lib.length bands then 1 else 0)) ]
                  ++ lib.optional (index < lib.length bands) (port "sf" band.from)
                )
                ++ lib.optionals (index < lib.length bands) (
                  [ (port "ce" (if band ? threshold then 1 else 0)) ]
                  ++ lib.optionals (band ? threshold) [
                    (port "scs" 5) # Link stereo using the louder channel.
                    (port "scm" band.detector)
                    (port "scr" band.window)
                    (port "al" band.threshold)
                    (port "at" band.attack)
                    (port "rt" band.release)
                    (port "cr" band.ratio)
                    (port "kn" 1)
                    (port "mk" (band.makeup or 1))
                  ]
                )
              ) 8
            )
          )
        );

      # Dynamic and Music share the VLLDP regulator thresholds. Use geometric
      # midpoints between the 48 kHz centers for crossover frequencies, and
      # merge 328/469 Hz at the lower threshold to fit the eight-band plugin.
      regulatorBand = from: threshold: {
        inherit from threshold;
        detector = 0;
        window = 0;
        attack = 20;
        release = 100;
        ratio = 20;
      };
      speakerRegulator = multiband "regulator" [
        { }
        (regulatorBand 81 0.185674)
        (regulatorBand 182 0.050119)
        (regulatorBand 277 0.026039)
        (regulatorBand 555 0.025119)
        (regulatorBand 744 0.029427)
        (regulatorBand 933 0.082937)
        { from = 1163; }
      ];

      # Music VLLDP band groups. Crossover, threshold, ratio and makeup
      # come from the XML. Detector timing uses a 256-frame block estimate.
      musicBand = from: threshold: ratio: makeup: {
        inherit from threshold ratio makeup;
        detector = 1;
        window = 10;
        attack = 14.43;
        release = 28.85;
      };
      musicCompressor = multiband "music" [
        (musicBand 0 0.106690 1.2504 1.258925)
        (musicBand 234 0.082343 1.6670 1.122018)
        (musicBand 469 0.105925 1.2501 1.333521)
        { from = 1688; }
      ];
      highpass = biquad "highpass" "bq_highpass" {
        Freq = 105.0;
        Q = 0.7071;
      };

      speakerCorrection = {
        nodes = [
          highpass
          {
            type = "builtin";
            name = "correction";
            label = "convolver";
            config.filename = "${speakerDsp}/share/fx707zm/${audio.speakerProfile}.wav";
          }
        ];
        links = [
          {
            output = "highpass:Out";
            input = "correction:In";
          }
        ];
      };
      # Sink graphs run from highest index to lowest. PipeWire duplicates
      # the mono correction for both channels before the stereo dynamics.
      oemGraphs =
        [
          peakLimiter
          rmsLimiter
        ]
        # The regulator's proprietary detector calibration is unknown. A
        # direct threshold mapping can substantially attenuate the lower mids.
        ++ lib.optionals audio.dolbyDynamics (
          [ speakerRegulator ] ++ lib.optional (audio.speakerProfile == "music") musicCompressor
        )
        ++ [ speakerCorrection ];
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
          "music"
          "legacy"
        ];
        default = "oem";
        description = "Select Dynamic-derived tuning, Music-derived tuning, or the previous equalizer.";
      };

      options.apostrophe.audio.dolbyDynamics = lib.mkEnableOption "the experimental Dolby-derived speaker regulator and Music compressor";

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
          extraLv2Packages = lib.optional audio.speakerTuning pkgs.lsp-plugins
            ++ lib.optional (audio.speakerTuning && audio.speakerProfile != "legacy") speakerDsp;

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
                    actions.create-filter-graph = if audio.speakerProfile == "legacy" then legacyGraphs else oemGraphs;
                  }
                ];
              };
            };
          };
        };
      };
    };
}
