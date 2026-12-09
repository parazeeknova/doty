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
      cmediaUdevRules = pkgs.writeTextFile {
        name = "apos-cmedia-jack-udev";
        destination = "/etc/udev/rules.d/65-apos-cmedia-jack.rules";
        text = ''
          SUBSYSTEM=="hidraw", SUBSYSTEMS=="usb", ATTRS{idVendor}=="0b05", ATTRS{idProduct}=="6205", TAG+="uaccess", GROUP="users", MODE="0640", SYMLINK+="cmedia-jack-hidraw"
        '';
      };

      cmediaUsb = {
        "device.vendor.id" = "0x0b05";
        "device.product.id" = "0x6205";
      };
      acp = "${config.services.pipewire.package}/share/alsa-card-profile/mixer";

      # Software volume alone leaves the USB PCM control at its old gain.
      # Use a separate playback path to put PCM at unity and expose volume
      # and mute in software, while reusing the stock capture and HDMI paths.
      cmediaMixer = pkgs.runCommand "apos-fx707zm-acp" { } ''
        mkdir -p "$out/paths"
        ln -s ${acp}/paths/* "$out/paths/"

        sed -e '/^\[General\]$/a description = Analog Output' \
            -e 's/^\.include analog-output.conf.common$/.include apos-cmedia-output.conf.common/' \
            ${acp}/paths/analog-output.conf > "$out/paths/apos-cmedia-output.conf"

        sed '/^\[Element PCM\]$/,/^\[/ {
          s/^switch = mute$/switch = on/
          s/^volume = merge$/volume = zero/
        }' ${acp}/paths/analog-output.conf.common > "$out/paths/apos-cmedia-output.conf.common"

        sed '/^\[Mapping analog-stereo\]$/,/^\[/ {
          s/^paths-output = analog-output /paths-output = apos-cmedia-output /
        }' ${acp}/profile-sets/default.conf > "$out/profile.conf"
        grep -q '^paths-output = apos-cmedia-output ' "$out/profile.conf"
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
          pname = "apos-cmedia-jack";
          version = "0.1";
          dontUnpack = true;
          nativeBuildInputs = kernel.moduleBuildDependencies;
          makeFlags = kernelModuleMakeFlags ++ [
            "-C"
            "${kernel.dev}/lib/modules/${kernel.modDirVersion}/build"
            "M=$(PWD)"
          ];
          buildPhase = ''
            runHook preBuild
            cp ${./cmedia/cmedia_jack.c} cmedia_jack.c
            echo 'obj-m := cmedia_jack.o' > Makefile
            make $makeFlags modules
            runHook postBuild
          '';
          installPhase = ''
            runHook preInstall
            make $makeFlags INSTALL_MOD_PATH="$out" modules_install
            runHook postInstall
          '';
        }
      ) { };

      jackRouteBridge =
        pkgs.runCommand "apos-cmedia-jack-route"
          {
            nativeBuildInputs = [
              pkgs.rustc
              pkgs.stdenv.cc
            ];
          }
          ''
            mkdir -p "$out/bin"
            rustc --edition 2024 -D warnings -O ${./cmedia/cmedia_jack_route.rs} -o "$out/bin/apos-cmedia-jack-route"
          '';

      speakerTuningRepo = pkgs.fetchFromGitHub {
        owner = "antoinecellerier";
        repo = "speaker-tuning-to-easyeffects";
        rev = "bb4d5d416b8bcc5c6b0f8b3469c19de8a72e577a";
        hash = "sha256-pdKNkxLUTTWm46iVTr+7zPqmbRHquh9hlsL2oBe2hG8=";
      };

      dolbyPython = pkgs.python3.withPackages (ps: [
        ps.numpy
        ps.scipy
      ]);

      dolbyGraphsBuilder =
        pkgs.runCommand "apos-dolby-graphs"
          {
            nativeBuildInputs = [
              pkgs.rustc
              pkgs.stdenv.cc
            ];
          }
          ''
            mkdir -p "$out/bin"
            rustc --edition 2024 -D warnings -O ${./atmos/tuning/dolby_graphs.rs} -o "$out/bin/dolby-graphs"
          '';

      autoEqArg = if audio.autoEqFile != null then toString audio.autoEqFile else "none";

      dolbyGraphs =
        pkgs.runCommand "apos-fx707zm-dolby-graphs"
          {
            nativeBuildInputs = [
              dolbyGraphsBuilder
              dolbyPython
              config.services.pipewire.package
            ];
          }
          ''
            mkdir -p "$out"
            dolby-graphs \
              ${speakerTuningRepo} \
              ${./atmos/tuning/USB_VID_0B05_PID_6205.xml} \
              ${./atmos/tuning/Headphone_Default_Generic_Default_Atmos3.5.xml} \
              ${pkgs.libmysofa}/share/libmysofa/MIT_KEMAR_normal_pinna.sofa \
              ${lib.escapeShellArg autoEqArg} \
              "$out"
          '';

      atmosPlayer =
        let
          gst = pkgs.gst_all_1;
          openjoc = pkgs.callPackage ./atmos/playback/_openjoc.nix { };
          plugins = lib.makeSearchPath "lib/gstreamer-1.0" [
            gst.gstreamer.out
            gst.gst-plugins-base
            gst.gst-plugins-good
            gst.gst-plugins-bad
            gst.gst-libav
            openjoc
          ];
        in
        pkgs.writeShellScriptBin "apos-atmos-play" ''
          export GST_PLUGIN_PATH_1_0=${lib.escapeShellArg plugins}''${GST_PLUGIN_PATH_1_0:+:$GST_PLUGIN_PATH_1_0}
          # pulsesink preserves the height channel map through PipeWire-Pulse.
          exec ${gst.gst-plugins-base}/bin/gst-play-1.0 --audiosink=pulsesink "$@"
        '';

      profileChoices = [
        {
          id = "dynamic";
          label = "Dynamic";
        }
        {
          id = "movie";
          label = "Movies";
        }
        {
          id = "music";
          label = "Music";
        }
        {
          id = "game";
          label = "Gaming";
        }
        {
          id = "voice";
          label = "Voice";
        }
      ];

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
        {
          headphones,
          radius ? 1.4,
          spreadScale ? 1.0,
        }:
        let
          biquad = name: label: control: {
            inherit name label control;
            type = "builtin";
          };
          spreadAzimuth =
            az:
            if az == 0 then
              0
            else if az < 180 then
              lib.min 170 (builtins.floor (az * spreadScale + 0.5))
            else
              lib.max 190 (builtins.floor (360 - (360 - az) * spreadScale + 0.5));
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
                  Azimuth = spreadAzimuth channel.azimuth;
                  Elevation = channel.elevation or 0;
                  Radius = radius;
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
      hesuviSurroundGraph =
        wavPath:
        let
          hrirMap = [
            {
              ch = "FL";
              l = 0;
              r = 1;
              w = 0.75;
            }
            {
              ch = "FR";
              l = 8;
              r = 7;
              w = 0.75;
            }
            {
              ch = "FC";
              l = 6;
              r = 13;
              w = 0.53;
            }
            {
              ch = "LFE";
              l = 6;
              r = 13;
              w = 0.25;
            }
            {
              ch = "RL";
              l = 4;
              r = 5;
              w = 0.46;
            }
            {
              ch = "RR";
              l = 12;
              r = 11;
              w = 0.46;
            }
            {
              ch = "SL";
              l = 2;
              r = 3;
              w = 0.53;
            }
            {
              ch = "SR";
              l = 10;
              r = 9;
              w = 0.53;
            }
            {
              ch = "TFL";
              l = 0;
              r = 1;
              w = 0.36;
            }
            {
              ch = "TFR";
              l = 8;
              r = 7;
              w = 0.36;
            }
            {
              ch = "TRL";
              l = 4;
              r = 5;
              w = 0.36;
            }
            {
              ch = "TRR";
              l = 12;
              r = 11;
              w = 0.36;
            }
          ];
          copies = map (m: {
            name = "cp_${m.ch}";
            type = "builtin";
            label = "copy";
          }) hrirMap;
          convs = lib.concatMap (m: [
            {
              name = "cv_${m.ch}_L";
              type = "builtin";
              label = "convolver";
              config = {
                filename = toString wavPath;
                channel = m.l;
              };
            }
            {
              name = "cv_${m.ch}_R";
              type = "builtin";
              label = "convolver";
              config = {
                filename = toString wavPath;
                channel = m.r;
              };
            }
          ]) hrirMap;
          mkMixer = ear: {
            name = "mix_${ear}";
            type = "builtin";
            label = "mixer";
            control = lib.listToAttrs (lib.imap1 (i: m: lib.nameValuePair "Gain ${toString i}" m.w) hrirMap);
          };
          inLinks = lib.concatMap (m: [
            {
              output = "cp_${m.ch}:Out";
              input = "cv_${m.ch}_L:In";
            }
            {
              output = "cp_${m.ch}:Out";
              input = "cv_${m.ch}_R:In";
            }
          ]) hrirMap;
          outLinks = lib.concatLists (
            lib.imap1 (i: m: [
              {
                output = "cv_${m.ch}_L:Out";
                input = "mix_L:In ${toString i}";
              }
              {
                output = "cv_${m.ch}_R:Out";
                input = "mix_R:In ${toString i}";
              }
            ]) hrirMap
          );
        in
        {
          nodes =
            copies
            ++ convs
            ++ [
              (mkMixer "L")
              (mkMixer "R")
            ];
          links = inLinks ++ outLinks;
          inputs = map (m: "cp_${m.ch}:In") hrirMap;
          outputs = [
            "mix_L:Out"
            "mix_R:Out"
          ];
        };
      directRtkit."module.rt.args"."rtportal.enabled" = false;
    in
    {
      options.apostrophe.audio.speakerTuning = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Apply Dolby DAX3 tuning to the FX707ZM onboard audio and headphones.";
      };

      options.apostrophe.audio.surroundPlayback = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Render multichannel surround PCM cleanly onto stereo outputs.";
      };

      options.apostrophe.audio.analogFallback = lib.mkOption {
        type = lib.types.enum [
          "speaker"
          "aux"
        ];
        default = "speaker";
        description = "Onboard playback tuning when jack state is not yet reported.";
      };

      options.apostrophe.audio.cmediaJackDetection = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Switch the shared FX707ZM C-Media output on observed AUX jack events.";
      };

      options.apostrophe.audio.autoEqFile = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = "Optional EqualizerAPO / AutoEQ ParametricEQ.txt file for custom headphone compensation.";
      };

      options.apostrophe.audio.hrirWav = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = "Optional 14-channel HeSuVi HRIR WAV file for custom binaural virtual surround.";
      };

      config = {
        boot.extraModulePackages = lib.optional cmediaJackEnabled cmediaJack;
        boot.kernelModules = lib.optional cmediaJackEnabled "cmedia_jack";

        # Expose the onboard C-Media HID jack status interface to the user session
        # so jack switching works immediately even without the out-of-tree kmod.
        # Install before 73-seat-late.rules so systemd's uaccess builtin runs
        # alongside group read access on /dev/cmedia-jack-hidraw without reboot.
        services.udev.packages = lib.optional cmediaJackEnabled cmediaUdevRules;

        # Trigger hidraw after systemd-udevd reloads so rule edits apply live.
        systemd.services.apos-cmedia-jack-udev = lib.mkIf cmediaJackEnabled {
          description = "Refresh C-Media HID jack permissions";
          wantedBy = [ "multi-user.target" ];
          after = [ "systemd-udevd.service" ];
          restartTriggers = [ cmediaUdevRules ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            ExecStart = "${pkgs.systemd}/bin/udevadm trigger --action=change --subsystem-match=hidraw";
          };
        };

        systemd.user.services.apos-cmedia-jack-route = lib.mkIf cmediaJackEnabled {
          description = "Report the FX707ZM headphone jack state to WirePlumber";
          after = [ "wireplumber.service" ];
          partOf = [ "wireplumber.service" ];
          wantedBy = [ "wireplumber.service" ];
          path = [ config.services.pipewire.package ];
          serviceConfig.ExecStart = "${jackRouteBridge}/bin/apos-cmedia-jack-route";
        };

        environment.systemPackages = lib.optionals (audio.speakerTuning && audio.surroundPlayback) [
          atmosPlayer
          (import ./atmos/playback/_truehd_atmos.nix {
            inherit pkgs;
            pipewire = config.services.pipewire.package;
          })
        ];

        hardware.bluetooth.settings.General = {
          Enable = "Source,Sink,Media,Socket";
          ControllerMode = "dual";
          Experimental = true;
          FastConnectable = true;
        };

        services.pulseaudio.enable = false;
        security.rtkit.enable = true;
        systemd.user.services.wireplumber.environment.ACP_PATHS_DIR = "${cmediaMixer}/paths";

        services.pipewire = {
          enable = true;
          alsa.enable = true;
          alsa.support32Bit = true;
          pulse.enable = true;
          extraLv2Packages = lib.optionals audio.speakerTuning [
            pkgs.lsp-plugins
            pkgs.calf
            pkgs.bs2b-lv2
          ];
          extraLadspaPackages = lib.optionals audio.speakerTuning [
            pkgs.deepfilternet
            pkgs.rnnoise-plugin.ladspa
          ];

          extraConfig = {
            client."50-apos-rtkit" = directRtkit;
            jack."50-apos-rtkit" = directRtkit;
            pipewire."55-apos-audio-quality" = {
              "context.properties" = {
                "default.clock.rate" = 48000;
                "default.clock.allowed-rates" = [
                  44100
                  48000
                  96000
                ];
                "default.clock.quantum" = 1024;
                "default.clock.min-quantum" = 64;
                "default.clock.max-quantum" = 2048;
              };
              "stream.properties" = {
                "resample.quality" = 10;
                "channelmix.normalize" = true;
              };
            };
          };

          wireplumber = {
            extraLv2Packages = lib.optionals audio.speakerTuning [
              pkgs.lsp-plugins
              pkgs.calf
              pkgs.bs2b-lv2
            ];
            extraLadspaPackages = lib.optionals audio.speakerTuning [
              pkgs.deepfilternet
              pkgs.rnnoise-plugin.ladspa
            ];
            configPackages = lib.optionals audio.speakerTuning [
              dolbyGraphs
              # WirePlumber 0.5.19 keeps JSON quotes in component dependency names.
              (pkgs.writeTextDir "share/wireplumber/wireplumber.conf.d/60-apos-audio-component.conf" ''
                wireplumber.components = [
                  {
                    name = apos-audio-profiles.lua
                    type = script/lua
                    provides = custom.apos-audio-profiles
                    requires = [ api.mixer ]
                  }
                ]
              '')
            ];
            extraScripts."apos-audio-profiles.lua" = lib.mkIf audio.speakerTuning (
              builtins.readFile ./wireplumber/fx707zm_profiles.lua
            );
            extraConfig = {
              "50-apos-audio" = {
                "monitor.alsa.rules" = [
                  {
                    matches = [ cmediaUsb ];
                    actions.update-props = {
                      "device.profile-set" = "${cmediaMixer}/profile.conf";
                      "priority.session" = 800;
                      "session.suspend-timeout-seconds" = 3;
                    };
                  }
                ];
                "monitor.bluez.properties" = {
                  "bluez5.enable-sbc-xq" = true;
                  "bluez5.enable-msbc" = true;
                  "bluez5.enable-hw-volume" = true;
                  "bluez5.roles" = [
                    "a2dp_sink"
                    "a2dp_source"
                    "bap_sink"
                    "bap_source"
                    "hfp_hf"
                    "hfp_ag"
                    "hsp_hs"
                    "hsp_ag"
                  ];
                  "bluez5.codecs" = [
                    "ldac"
                    "aptx_hd"
                    "aptx"
                    "aac"
                    "sbc_xq"
                    "sbc"
                    "lc3"
                  ];
                  "bluez5.a2dp.ldac.quality" = "auto";
                };
                "monitor.bluez.rules" = [
                  {
                    matches = [ { "device.name" = "~bluez_card.*"; } ];
                    actions.update-props."bluez5.auto-connect" = [
                      "a2dp_sink"
                      "a2dp_source"
                    ];
                  }
                ];
                "wireplumber.settings" = {
                  "bluetooth.autoswitch-to-headset-profile" = false;
                };
              };
              "60-apos-fx707zm-speakers" = lib.mkIf audio.speakerTuning {
                "wireplumber.profiles".main."custom.apos-audio-profiles" = "required";
                "apos.audio.config" = {
                  inherit cmediaJackEnabled;
                  onboardUsb = cmediaUsb;
                  fallback = audio.analogFallback;
                  default = "dynamic";
                  choices = profileChoices;
                  surroundChannels = map (channel: channel.name) surroundChannels;
                  hasCustomAutoEq = audio.autoEqFile != null;
                  hasHesuvi = audio.hrirWav != null;
                };
                "apos.audio.surround" = lib.optionalAttrs audio.surroundPlayback (
                  {
                    speaker = surroundGraph { headphones = false; };
                    headphone = surroundGraph {
                      headphones = true;
                      radius = 1.4;
                      spreadScale = 1.0;
                    };
                    headphone_cinema = surroundGraph {
                      headphones = true;
                      radius = 2.4;
                      spreadScale = 1.15;
                    };
                  }
                  // lib.optionalAttrs (audio.hrirWav != null) {
                    hesuvi = hesuviSurroundGraph audio.hrirWav;
                  }
                );
              };
            };
          };
        };
      };
    };
}
