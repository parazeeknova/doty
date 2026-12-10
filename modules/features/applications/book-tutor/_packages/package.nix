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
  buildFeatures = [ "book-tutor" ];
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
  ];
  buildInputs = [ sqlite ];

  # pdfium-render binds libpdfium at runtime; point its build at the
  # nixpkgs pdfium when available, and the runtime at the same library.
  preBuild = lib.optionalString (pdfiumLib != null) ''
    export PDFIUM_LIB_DIR="${pdfiumLib}/lib"
    export LIBCLANG_PATH="${lib.getLib libclang}/lib"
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
          "APOS_BOOK_ORT"
          "${onnxruntime}/lib/libonnxruntime.so"
          "--set-default"
          "APOS_BOOK_LLAMA_SERVER"
          "${lib.getExe' llamaServerPkg "llama-server"}"
        ]
        ++ lib.optionals (pdfiumLib != null) [
          "--set-default"
          "APOS_BOOK_PDFIUM_LIB"
          "${pdfiumLib}/lib/libpdfium.so"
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
