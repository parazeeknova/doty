{
  stdenv,
  lib,
  fetchurl,
  unzip,
  autoPatchelfHook,
  cudaPackages,
}:
let
  cudaLibraries = map lib.getLib (
    with cudaPackages;
    [
      cuda_cudart
      cuda_nvrtc
      libcublas
      libcufft
      libcurand
      cudnn
    ]
  );
in
stdenv.mkDerivation rec {
  pname = "wallpaper-stash-onnxruntime-cuda";
  version = "1.31.0";

  # Only the C runtime and CUDA provider from Microsoft's wheel are installed.
  src = fetchurl {
    url = "https://files.pythonhosted.org/packages/82/04/2c5694fd87bbcbb8a34008daa21d8b2cde2dc331985be98a9fc1bbbe9ec0/onnxruntime_gpu-${version}-cp314-cp314-manylinux_2_28_x86_64.whl";
    hash = "sha256-lrwlknJ6oRmmZLdcyp6ELWepirbmtRtBQErbxAv3zKY=";
  };

  nativeBuildInputs = [
    unzip
    autoPatchelfHook
  ];
  buildInputs = [ stdenv.cc.cc.lib ] ++ cudaLibraries;
  # ONNX Runtime and cuDNN open several CUDA libraries by name at runtime.
  passthru.cudaLibraryPath = lib.makeLibraryPath cudaLibraries;
  autoPatchelfIgnoreMissingDeps = [ "libcuda.so.1" ];

  dontUnpack = true;
  dontStrip = true;
  installPhase = ''
    runHook preInstall
    mkdir -p "$out/lib"
    unzip -j "$src" \
      'onnxruntime/capi/libonnxruntime.so.*' \
      'onnxruntime/capi/libonnxruntime_providers_shared.so' \
      'onnxruntime/capi/libonnxruntime_providers_cuda.so' \
      -d "$out/lib"
    ln -s "libonnxruntime.so.${version}" "$out/lib/libonnxruntime.so"
    runHook postInstall
  '';
}
