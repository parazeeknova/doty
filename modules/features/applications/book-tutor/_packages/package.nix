{
  lib,
  pkgs,
  buildApos,
  makeWrapper,
  pkg-config,
  sqlite,
  onnxruntime,
  llama-cpp,
  libclang,
  curl,
  libnotify,
  llamaCuda ? false,
  mistralrsSupport ? false,
  mistralrsCuda ? false,
  # CUDA compute capability for the mistral.rs CUDA build
  # (75 = GTX 1660, 86 = RTX 3060, 89 = RTX 4070, 90 = H100).
  # Only used when mistralrsCuda = true.
  cudaComputeCap ? "86",
}:
let
  llamaServerPkg = if llamaCuda then llama-cpp.override { cudaSupport = true; } else llama-cpp;
  pdfiumLib = pkgs.pdfium or null;
in
buildApos {
  pname = "apos-book";
  version = lib.trim (builtins.readFile ../../../../../VERSION);
  src = lib.cleanSource ../../../../../apos;
  cargoLock.lockFile = ../../../../../apos/Cargo.lock;
  buildFeatures = [
    "book-tutor"
  ]
  ++ lib.optional mistralrsSupport "book-tutor-mistralrs"
  ++ lib.optional mistralrsCuda "book-tutor-mistralrs-cuda";
  cargoBuildFlags = [
    "--bin"
    "apos-book"
  ];
  cargoTestFlags = [
    "--features"
    "book-tutor"
    "--lib"
    "--test"
    "book_flow"
  ];
  nativeBuildInputs = [
    makeWrapper
    pkg-config
    libclang
  ]
  # mistral.rs pulls aws-lc-sys (via hf-hub/rustls); build it bundled.
  ++ lib.optional mistralrsSupport pkgs.cmake
  ++ lib.optional mistralrsCuda pkgs.cudaPackages_12_8.cuda_nvcc
  ++ lib.optional mistralrsCuda pkgs.cudaPackages_12_8.cuda_cudart
  ++ lib.optional mistralrsCuda pkgs.cudaPackages_12_8.cuda_cccl;
  buildInputs = [ sqlite ];

  # pdfium-render binds libpdfium at runtime; point its build at the
  # nixpkgs pdfium when available, and the runtime at the same library.
  preBuild =
    lib.optionalString (pdfiumLib != null) ''
      export PDFIUM_LIB_DIR="${pdfiumLib}/lib"
      export LIBCLANG_PATH="${lib.getLib libclang}/lib"
    ''
    + lib.optionalString mistralrsSupport ''
      unset AWS_LC_SYS_USE_SYSTEM
    ''
    + lib.optionalString mistralrsCuda ''
      export CUDA_PATH="${pkgs.cudaPackages_12_8.cuda_nvcc}"
      export NVCC="${pkgs.cudaPackages_12_8.cuda_nvcc}/bin/nvcc"
      export CUDA_COMPUTE_CAP="${cudaComputeCap}"
      export CPATH="${lib.getDev pkgs.cudaPackages_12_8.cuda_cudart}/include:${lib.getDev pkgs.cudaPackages_12_8.cuda_cccl}/include"
    '';

  postFixup = ''
    wrapProgram "$out/bin/apos-book" ${
      lib.escapeShellArgs (
        [
          "--prefix"
          "PATH"
          ":"
          (lib.makeBinPath [
            curl
            libnotify
          ])
          "--set-default"
          "APOS_BOOK_OCR"
          "${lib.getExe pkgs.tesseract}"
          "--set-default"
          "APOS_BOOK_ORT"
          "${onnxruntime}/lib/libonnxruntime.so"
          "--set-default"
          "APOS_BOOK_LLAMA_SERVER"
          "${lib.getExe' llamaServerPkg "llama-server"}"
          "--set-default"
          "APOS_BOOK_LLAMA_CUDA"
          (if llamaCuda then "1" else "0")
        ]
        ++ lib.optionals (pdfiumLib != null) [
          "--set-default"
          "APOS_BOOK_PDFIUM_LIB"
          "${pdfiumLib}/lib/libpdfium.so"
        ]
        ++ lib.optionals mistralrsCuda [
          "--prefix"
          "LD_LIBRARY_PATH"
          ":"
          "${lib.getLib pkgs.cudaPackages_12_8.cuda_nvcc}/lib:${lib.getLib pkgs.cudaPackages_12_8.cuda_cudart}/lib"
        ]
      )
    }
  '';

  meta = {
    description = "Local book tutor daemon (page-aware Socratic chat over indexed books)";
    mainProgram = "apos-book";
    platforms = lib.platforms.linux;
  };
}
