{ pkgs }:
let
  capi = pkgs.callPackage ./_openjoc.nix { capi = true; };
  source = capi.src;
  ffmpeg = pkgs.ffmpeg.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [
      "${source}/integrations/ffmpeg/native/patches/0001-avcodec-add-experimental-libopenjoc-decoder-wrapper.patch"
    ];
    buildInputs = old.buildInputs ++ [ capi ];
    configureFlags = old.configureFlags ++ [ "--enable-libopenjoc" ];
    postPatch = (old.postPatch or "") + ''
      # Preserve the Atmos bed and height channels at the PipeWire boundary.
      substituteInPlace libavcodec/libopenjocdec.c \
        --replace-fail '.str = "5.1"' '.str = "7.1.4"'
    '';
  });
  mpv = (pkgs.mpv-unwrapped.override { inherit ffmpeg; }).overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [
      "${source}/integrations/mpv/patches/mpv-master-openjoc.patch"
    ];
    patchFlags = [
      "-p1"
      "--fuzz=2"
    ];
    buildInputs = old.buildInputs ++ [ capi ];
  });
in
pkgs.mpv.override { mpv-unwrapped = mpv; }
