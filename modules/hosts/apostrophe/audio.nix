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
      cmediaUsb = {
        "device.vendor.id" = "0x0b05";
        "device.product.id" = "0x6205";
      };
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
      cmediaJackEnabled = audio.speakerTuning && audio.cmediaJackDetection;
      cmediaJack = config.boot.kernelPackages.callPackage (
        {
          stdenv,
          kernel,
          kernelModuleMakeFlags,
        }:
        stdenv.mkDerivation {
          pname = "doty-cmedia-jack";
          version = "1";
          dontUnpack = true;
          # Kbuild strips the module before generating its certificate.
          dontStrip = true;
          nativeBuildInputs = kernel.moduleBuildDependencies;
          buildPhase = ''
            cp ${./packages/cmedia_jack.c} cmedia_jack.c
            echo 'obj-m := cmedia_jack.o' > Makefile
            make -C "${kernel.dev}/lib/modules/${kernel.modDirVersion}/build" \
              ${lib.escapeShellArgs kernelModuleMakeFlags} M="$PWD" modules
          '';
          installPhase = ''
            # NixOS collects the certificate generated during modules_install.
            make -C "${kernel.dev}/lib/modules/${kernel.modDirVersion}/build" \
              ${lib.escapeShellArgs kernelModuleMakeFlags} M="$PWD" \
              INSTALL_MOD_PATH="$out" INSTALL_MOD_DIR=extra modules_install
          '';
        }
      ) { };
      jackRouteBridge =
        pkgs.runCommand "doty-cmedia-jack-route"
          {
            nativeBuildInputs = [
              pkgs.rustc
              pkgs.stdenv.cc
            ];
          }
          ''
            mkdir -p "$out/bin"
            rustc --edition 2024 -D warnings -O ${./packages/cmedia_jack_route.rs} -o "$out/bin/doty-cmedia-jack-route"
          '';
      atmosPlayer =
        let
          gst = pkgs.gst_all_1;
          openjoc = pkgs.callPackage ./packages/_openjoc.nix { };
          plugins = lib.makeSearchPath "lib/gstreamer-1.0" [
            gst.gstreamer.out
            gst.gst-plugins-base
            gst.gst-plugins-good
            gst.gst-plugins-bad
            gst.gst-libav
            openjoc
          ];
        in
        pkgs.writeShellScriptBin "doty-atmos-play" ''
          export GST_PLUGIN_PATH_1_0=${lib.escapeShellArg plugins}''${GST_PLUGIN_PATH_1_0:+:$GST_PLUGIN_PATH_1_0}
          # pulsesink preserves the height channel map through PipeWire-Pulse.
          exec ${gst.gst-plugins-base}/bin/gst-play-1.0 --audiosink=pulsesink "$@"
        '';
      equalizerChoices = [
        {
          id = "detailed";
          label = "Detailed";
        }
        {
          id = "balanced";
          label = "Balanced";
        }
        {
          id = "warm";
          label = "Warm";
        }
        {
          id = "off";
          label = "Off";
        }
      ];
      equalizerDefaults = {
        game = "off";
        movie = "off";
        music = "balanced";
      };
      tunedEqualizers = map (choice: choice.id) (
        lib.filter (choice: choice.id != "off") equalizerChoices
      );
      headphoneCurves = lib.mapAttrs (
        _: size:
        {
          default = "headphones";
          large = "headphones";
          medium = "headphones-medium";
          small = "headphones-small";
        }
        .${size}
      ) audio.headphoneSize;
      activeHeadphoneCurves = lib.unique (lib.attrValues headphoneCurves);
      calibratedAuxDynamic = headphoneCurves.aux == "headphones";
      speakerDsp =
        pkgs.runCommand "fx707zm-speaker-dsp"
          {
            nativeBuildInputs = [
              pkgs.rustc
              pkgs.stdenv.cc
            ];
          }
          ''
            rustc --edition 2024 -D warnings -O ${./fx707zm_speaker_ir.rs} -o speaker-ir
            mkdir -p "$out/share/fx707zm"
            speaker_ir="$out/share/fx707zm"
            for curve in speaker gaming movies music voice ${lib.escapeShellArgs activeHeadphoneCurves}; do
              ./speaker-ir "$curve" balanced 0 "$speaker_ir/$curve-0.wav"
            done
            for target in ${lib.escapeShellArgs tunedEqualizers}; do
              for curve in gaming movies music; do
                ./speaker-ir "$curve" "$target" 10 "$speaker_ir/$curve-$target-10.wav"
              done
              for curve in ${lib.escapeShellArgs activeHeadphoneCurves}; do
                ./speaker-ir "$curve" "$target" 8 "$speaker_ir/$curve-$target-8.wav"
                ./speaker-ir "$curve" "$target" 10 "$speaker_ir/$curve-$target-10.wav"
              done
            done
            ./speaker-ir aux-dynamic balanced 0 "$speaker_ir/aux-dynamic-0.wav"

            bundle="$out/lib/lv2/fx707zm-rms.lv2"
            mkdir -p "$bundle"
            cp ${./fx707zm_rms.rs} fx707zm_rms.rs
            cp ${./fx707zm_content.rs} fx707zm_content.rs
            rustc --edition 2024 -D warnings -O --crate-type cdylib fx707zm_rms.rs -o "$bundle/fx707zm_rms.so"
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
      speakerRegulator =
        movie:
        multiband "regulator" [
          { }
          (regulatorBand 81 0.185674)
          (regulatorBand 182 (if movie then 0.060430 else 0.050119))
          (regulatorBand 277 (if movie then 0.032081 else 0.026039))
          (regulatorBand 555 (if movie then 0.030505 else 0.025119))
          (regulatorBand 744 (if movie then 0.040679 else 0.029427))
          (regulatorBand 933 0.082937)
          { from = 1163; }
        ];

      # Music VLLDP band groups. Crossover, threshold, ratio and makeup
      # come from the XML. Detector timing uses a 256-frame block estimate.
      musicBand = from: threshold: ratio: makeup: {
        inherit
          from
          threshold
          ratio
          makeup
          ;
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

      correction = speakers: impulse: gain: {
        nodes = lib.optional speakers highpass ++ [
          {
            type = "builtin";
            name = "correction";
            label = "convolver";
            config = {
              inherit gain;
              filename = "${speakerDsp}/share/fx707zm/${impulse}.wav";
            };
          }
        ];
        links = lib.optionals speakers [
          {
            output = "highpass:Out";
            input = "correction:In";
          }
        ];
      };
      # Scene switches and correction curves come from the 6205 and generic
      # headphone XMLs. Content amounts below are bounded stereo approximations.
      profiles = {
        dynamic = {
          label = "Dynamic";
          speakerCalibration = 1;
          speakerSurround = true;
          # Restore the optimizer's measured +7.375 dB peak after IR normalization.
          gain = 2.337491;
          headphoneDialogue = 5;
          headphoneIeq = 10;
          headphoneLevel = 4;
          headphoneSpatial = 0.12;
        };
        movie = {
          label = "Movies";
          speakerCalibration = 2;
          speakerSurround = true;
          curve = "movies";
          ieq = 10;
          headphoneIeq = 10;
          dialogue = 5;
          headphoneLevel = 4;
          headphoneSpatial = 0.20;
          # Restore the measured baseline's +8.875 dB peak after IR normalization.
          gain = 2.778114;
        };
        music = {
          label = "Music";
          curve = "music";
          ieq = 10;
          headphoneIeq = 8;
          # Restore the measured Balanced curve's +9 dB peak.
          gain = 2.818383;
        };
        game = {
          label = "Gaming";
          speakerCalibration = 3;
          speakerSurround = true;
          curve = "gaming";
          ieq = 10;
          headphoneIeq = 10;
          headphoneSpatial = 0.10;
          # Restore the measured baseline's +17.75 dB peak.
          gain = 7.717915;
        };
        voice = {
          label = "Voice";
          curve = "voice";
          dialogue = 8;
          headphoneDialogue = 10;
        };
        course = {
          label = "Online course";
          dialogue = 5;
          gain = 1.188502;
        };
        custom1 = {
          label = "Custom 1";
          dialogue = 10;
          headphoneLevel = 2;
          headphoneSpatial = 0.08;
          gain = 1.323960;
        };
        custom2 = {
          label = "Custom 2";
          speakerSurround = true;
          dialogue = 10;
          level = 6;
          headphoneLevel = 2;
          headphoneSpatial = 0.08;
          gain = 1.323960;
        };
        custom3 = {
          label = "Custom 3";
          speakerSurround = true;
          dialogue = 10;
          level = 6;
          headphoneLevel = 2;
          headphoneSpatial = 0.14;
          gain = 1.323960;
        };
        off.label = "Off";
      };
      profileOrder = [
        "dynamic"
        "movie"
        "music"
        "game"
        "voice"
        "course"
        "custom1"
        "custom2"
        "custom3"
        "off"
      ];
      customProfiles = lib.filterAttrs (id: _: lib.hasPrefix "custom" id) profiles;
      customControls =
        speakers: profile:
        let
          level = if speakers then profile.level or 0 else profile.headphoneLevel or 0;
          spatial = if speakers then 0 else profile.headphoneSpatial or 0;
        in
        {
          surround = if speakers then profile.speakerSurround or false else spatial > 0;
          leveler = level > 0;
          dialogue = profile.dialogue * 0.05;
          leveling =
            if level > 0 then
              level * 0.1
            else if speakers then
              0.6
            else
              0.2;
          crossfeed = if spatial > 0 then spatial else 0.1;
        };
      profileGraphs =
        endpoint: virtual: id: profile: target:
        let
          speakers = endpoint == "speaker";
          dialogue =
            if speakers then profile.dialogue or 0 else profile.headphoneDialogue or (profile.dialogue or 0);
          leveling = if speakers then profile.level or 0 else profile.headphoneLevel or 0;
          spatial = if speakers || virtual then 0 else profile.headphoneSpatial or 0;
          measuredAux = endpoint == "aux" && id == "dynamic" && calibratedAuxDynamic;
          calibration =
            if measuredAux then
              4
            else if speakers then
              profile.speakerCalibration or 0
            else
              0;
          content = stereoLv2 "content" "urn:doty:fx707zm:content" {
            dialogue = dialogue * 0.05;
            leveling = if measuredAux then 0 else leveling * 0.1;
            spatial = if measuredAux then 0 else spatial;
            dynamic_level = calibration;
          };
          curve = if speakers then profile.curve or "speaker" else headphoneCurves.${endpoint};
          ieq = if speakers then profile.ieq or 0 else profile.headphoneIeq or 0;
          impulse =
            if measuredAux then
              "aux-dynamic-0"
            else if target == "off" || ieq == 0 then
              "${curve}-0"
            else
              "${curve}-${target}-${toString ieq}";
          # Preserve the relative Volmax settings with bounded makeup gain.
          gain =
            if measuredAux then
              3.139605
            else if speakers then
              profile.gain or 1.412538
            else
              1.188502;
        in
        # Sink graphs run from highest to lowest index. Speaker protection
        # stays active on Off, like the C-Media endpoint in Windows.
        if id == "off" then
          lib.optionals speakers [
            peakLimiter
            rmsLimiter
            { nodes = [ highpass ]; }
          ]
        else
          [ peakLimiter ]
          ++ lib.optional speakers rmsLimiter
          ++ lib.optionals (speakers && audio.dolbyDynamics) (
            [ (speakerRegulator (id == "movie")) ] ++ lib.optional (id == "music") musicCompressor
          )
          ++ [ (correction speakers impulse gain) ]
          ++ lib.optional (
            !(customProfiles ? ${id}) && (dialogue > 0 || leveling > 0 || spatial > 0 || calibration > 0)
          ) content;
      endpointGraphs =
        endpoint: virtual:
        lib.mapAttrs (
          id: profile: profileGraphs endpoint virtual id profile (equalizerDefaults.${id} or "balanced")
        ) profiles
        // lib.mergeAttrsList (
          lib.mapAttrsToList (
            id: _:
            lib.listToAttrs (
              map (choice: {
                name = "${id}:${choice.id}";
                value = profileGraphs endpoint virtual id profiles.${id} choice.id;
              }) equalizerChoices
            )
          ) equalizerDefaults
        );

      bedChannels = [
        {
          name = "FL";
          azimuth = 30;
          weight = 0.75;
          left = 1.0;
          right = 0.0;
        }
        {
          name = "FR";
          azimuth = 330;
          weight = 0.75;
          left = 0.0;
          right = 1.0;
        }
        {
          name = "FC";
          azimuth = 0;
          weight = 0.53;
          left = 0.7071;
          right = 0.7071;
        }
        {
          name = "LFE";
          weight = 0.25;
          left = 0.35;
          right = 0.35;
        }
        {
          name = "RL";
          azimuth = 135;
          weight = 0.46;
          left = 0.50;
          right = 0.0;
        }
        {
          name = "RR";
          azimuth = 225;
          weight = 0.46;
          left = 0.0;
          right = 0.50;
        }
        {
          name = "SL";
          azimuth = 90;
          weight = 0.53;
          left = 0.7071;
          right = 0.0;
        }
        {
          name = "SR";
          azimuth = 270;
          weight = 0.53;
          left = 0.0;
          right = 0.7071;
        }
      ];
      heightChannels = [
        {
          name = "TFL";
          azimuth = 30;
          elevation = 45;
          weight = 0.38;
          left = 0.40;
          right = 0.0;
        }
        {
          name = "TFR";
          azimuth = 330;
          elevation = 45;
          weight = 0.38;
          left = 0.0;
          right = 0.40;
        }
        {
          name = "TRL";
          azimuth = 135;
          elevation = 45;
          weight = 0.38;
          left = 0.40;
          right = 0.0;
        }
        {
          name = "TRR";
          azimuth = 225;
          elevation = 45;
          weight = 0.38;
          left = 0.0;
          right = 0.40;
        }
      ];
      surroundChannels = bedChannels ++ heightChannels;
      surroundGraph =
        headphones:
        let
          channelNodes = map (
            channel:
            if channel.name == "LFE" then
              biquad channel.name "bq_lowpass" {
                Freq = 120.0;
                Q = 0.7071;
              }
            else if headphones then
              {
                inherit (channel) name;
                type = "sofa";
                label = "spatializer";
                # MIT KEMAR measurements by Bill Gardner and Keith Martin.
                config.filename = "${pkgs.libmysofa}/share/libmysofa/MIT_KEMAR_normal_pinna.sofa";
                control = {
                  Azimuth = channel.azimuth;
                  Elevation = channel.elevation or 0;
                  Radius = 1.4;
                };
              }
            else
              {
                inherit (channel) name;
                type = "builtin";
                label = "copy";
              }
          ) surroundChannels;
          mixer =
            ear: group: channels:
            biquad "${ear}_${group}" "mixer" (
              lib.listToAttrs (
                lib.imap1 (
                  index: channel:
                  lib.nameValuePair "Gain ${toString index}" (if headphones then channel.weight else channel.${ear})
                ) channels
              )
            );
          links =
            ear: symbol: group: channels:
            lib.imap1 (index: channel: {
              output = "${channel.name}:${
                if headphones && channel.name != "LFE" then "Out ${symbol}" else "Out"
              }";
              input = "${ear}_${group}:In ${toString index}";
            }) channels;
          outputMix = ear: [
            {
              output = "${ear}_bed:Out";
              input = "${ear}:In 1";
            }
            {
              output = "${ear}_height:Out";
              input = "${ear}:In 2";
            }
          ];
        in
        {
          nodes = channelNodes ++ [
            (mixer "left" "bed" bedChannels)
            (mixer "right" "bed" bedChannels)
            (mixer "left" "height" heightChannels)
            (mixer "right" "height" heightChannels)
            (biquad "left" "mixer" {
              "Gain 1" = 1.0;
              "Gain 2" = 1.0;
            })
            (biquad "right" "mixer" {
              "Gain 1" = 1.0;
              "Gain 2" = 1.0;
            })
          ];
          links =
            links "left" "L" "bed" bedChannels
            ++ links "right" "R" "bed" bedChannels
            ++ links "left" "L" "height" heightChannels
            ++ links "right" "R" "height" heightChannels
            ++ outputMix "left"
            ++ outputMix "right";
          inputs = map (channel: "${channel.name}:In") surroundChannels;
          outputs = [
            "left:Out"
            "right:Out"
          ];
        };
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

      options.apostrophe.audio.surroundPlayback = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Render incoming surround PCM on stereo outputs for profiles with surround enabled.";
      };

      options.apostrophe.audio.analogFallback = lib.mkOption {
        type = lib.types.enum [
          "speaker"
          "aux"
        ];
        default = "speaker";
        description = "Onboard playback tuning when the codec exposes a shared analog route without jack detection.";
      };

      options.apostrophe.audio.cmediaJackDetection = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Switch the shared FX707ZM C-Media output on observed AUX jack events.";
      };

      options.apostrophe.audio.headphoneSize = lib.genAttrs [ "aux" "usb" ] (
        route:
        lib.mkOption {
          type = lib.types.enum [
            "default"
            "small"
            "medium"
            "large"
          ];
          default = "default";
          description = "Dolby generic headphone correction curve for the ${route} output.";
        }
      );

      config = {
        boot.extraModulePackages = lib.optional cmediaJackEnabled cmediaJack;
        boot.kernelModules = lib.optional cmediaJackEnabled "cmedia_jack";
        systemd.user.services.doty-cmedia-jack-route = lib.mkIf cmediaJackEnabled {
          description = "Report the FX707ZM headphone jack state to WirePlumber";
          after = [ "wireplumber.service" ];
          partOf = [ "wireplumber.service" ];
          wantedBy = [ "wireplumber.service" ];
          path = [ config.services.pipewire.package ];
          serviceConfig.ExecStart = "${jackRouteBridge}/bin/doty-cmedia-jack-route";
        };
        environment.systemPackages = lib.optionals (audio.speakerTuning && audio.surroundPlayback) [
          atmosPlayer
          (import ./packages/_truehd_atmos.nix {
            inherit pkgs;
            pipewire = config.services.pipewire.package;
          })
        ];
        services.pulseaudio.enable = false;
        security.rtkit.enable = true;
        systemd.user.services.wireplumber.environment.ACP_PATHS_DIR = "${cmediaMixer}/paths";
        services.pipewire = {
          enable = true;
          alsa.enable = true;
          alsa.support32Bit = true;
          pulse.enable = true;
          # The ALSA sink's converter runs inside the PipeWire daemon.
          extraLv2Packages =
            lib.optional audio.speakerTuning pkgs.lsp-plugins ++ lib.optional audio.speakerTuning speakerDsp;

          extraConfig = {
            client."50-doty-rtkit" = directRtkit;
            jack."50-doty-rtkit" = directRtkit;
          };

          wireplumber = {
            extraScripts."doty-audio-profiles.lua" = lib.mkIf audio.speakerTuning (
              builtins.readFile ./fx707zm_profiles.lua
            );
            extraConfig = {
              "50-doty-audio" = {
                # Scope software playback volume to the onboard codec.
                "monitor.alsa.rules" = [
                  {
                    matches = [ cmediaUsb ];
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
                "wireplumber.components" = [
                  {
                    name = "doty-audio-profiles.lua";
                    type = "script/lua";
                    provides = "custom.doty-audio-profiles";
                  }
                ];
                "wireplumber.profiles".main."custom.doty-audio-profiles" = "required";
                "doty.audio.config" = {
                  inherit calibratedAuxDynamic cmediaJackEnabled;
                  onboardUsb = cmediaUsb;
                  fallback = audio.analogFallback;
                  default = if audio.speakerProfile == "oem" then "dynamic" else audio.speakerProfile;
                  choices = map (id: {
                    inherit id;
                    inherit (profiles.${id}) label;
                  }) profileOrder;
                  surroundProfiles = lib.optionalAttrs audio.surroundPlayback {
                    speaker = lib.filter (id: profiles.${id}.speakerSurround or false) profileOrder;
                    headphone = lib.filter (id: (profiles.${id}.headphoneSpatial or 0) > 0) profileOrder;
                  };
                  surroundChannels = map (channel: channel.name) surroundChannels;
                  inherit equalizerChoices equalizerDefaults;
                  equalizerFrequencies = [
                    32
                    64
                    125
                    250
                    500
                    1000
                    2000
                    4000
                    8000
                    16000
                  ];
                  custom = {
                    speaker = lib.mapAttrs (_: customControls true) customProfiles;
                    headphone = lib.mapAttrs (_: customControls false) customProfiles;
                  };
                };
                "doty.audio.speaker" = endpointGraphs "speaker" false // {
                  legacy = legacyGraphs;
                };
                "doty.audio.aux" = endpointGraphs "aux" false;
                "doty.audio.usb" = endpointGraphs "usb" false;
                "doty.audio.aux-virtual" = lib.optionalAttrs audio.surroundPlayback (endpointGraphs "aux" true);
                "doty.audio.usb-virtual" = lib.optionalAttrs audio.surroundPlayback (endpointGraphs "usb" true);
                "doty.audio.surround" = lib.optionalAttrs audio.surroundPlayback {
                  speaker = surroundGraph false;
                  headphone = surroundGraph true;
                };
              };
            };
          };
        };
      };
    };
}
