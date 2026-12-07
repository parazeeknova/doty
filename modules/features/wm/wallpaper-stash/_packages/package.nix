{
  lib,
  buildApos,
  makeWrapper,
  pkg-config,
  sqlite,
  systemd,
  xdg-utils,
  glib,
  curl,
  imagemagick,
  libnotify,
  onnxruntime,
  callPackage,
  cudaSupport ? false,
  marqo ? true,
  camie ? true,
  wallhavenApiKeyFile ? null,
}:
let
  ortCuda = callPackage ./ort_cuda.nix { };
in
buildApos {
  pname = "wallpaper-stash";
  version = lib.trim (builtins.readFile ../../../../../VERSION);
  src = lib.cleanSource ../../../../../apos;
  cargoLock.lockFile = ../../../../../apos/Cargo.lock;
  buildFeatures = [ "wallpaper-stash" ];
  cargoBuildFlags = [
    "--bin"
    "wallpaper-stash"
  ];
  cargoTestFlags = [
    "--bin"
    "wallpaper-stash"
  ];
  nativeBuildInputs = [
    makeWrapper
    pkg-config
  ];
  buildInputs = [ sqlite ];
  postFixup = ''
    wrapProgram "$out/bin/wallpaper-stash" ${
      lib.escapeShellArgs (
        [
          "--prefix"
          "PATH"
          ":"
          (lib.makeBinPath [
            curl
            glib
            imagemagick
            libnotify
            systemd
            xdg-utils
          ])
          "--set-default"
          "STASH_ORT_CPU"
          "${onnxruntime}/lib/libonnxruntime.so"
          "--set-default"
          "STASH_MARQO"
          (if marqo then "1" else "0")
          "--set-default"
          "STASH_CAMIE"
          (if camie then "1" else "0")
        ]
        ++ lib.optionals (wallhavenApiKeyFile != null) [
          "--set-default"
          "STASH_WALLHAVEN_API_KEY_FILE"
          wallhavenApiKeyFile
        ]
        ++ lib.optionals cudaSupport [
          "--set-default"
          "STASH_ORT_CUDA"
          "${ortCuda}/lib/libonnxruntime.so"
          "--prefix"
          "LD_LIBRARY_PATH"
          ":"
          "/run/opengl-driver/lib:${ortCuda.cudaLibraryPath}"
        ]
      )
    } --set STASH_ACTION_COMMAND "$out/bin/wallpaper-stash"
  '';
  meta.mainProgram = "wallpaper-stash";
}
