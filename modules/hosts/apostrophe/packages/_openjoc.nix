{
  lib,
  fetchFromGitHub,
  rustPlatform,
  pkg-config,
  gst_all_1,
}:
rustPlatform.buildRustPackage (finalAttrs: {
  pname = "gst-plugin-openjoc";
  version = "0.21.0";

  src = fetchFromGitHub {
    owner = "chyinan";
    repo = "OpenJOC";
    rev = "a4ed13b8f48d7350bb100d1903f895944d4f862f";
    hash = "sha256-A85l2QYURlHmWrOstdRgm8Cw1WNkRdGIP/8VyH7SH0Q=";
  };
  cargoHash = "sha256-CeidUxh6dyV6gIwli+sOHrxlb4ohKACI6qWqXCiDFbo=";

  nativeBuildInputs = [ pkg-config ];
  buildInputs = with gst_all_1; [
    gstreamer
    gst-plugins-base
  ];
  cargoBuildFlags = [
    "--package"
    "gst-plugin-openjoc"
  ];
  cargoTestFlags = finalAttrs.cargoBuildFlags;
  buildFeatures = [ "gstreamer" ];

  # Only the Atmos player loads this build. Have it send the complete
  # 7.1.4 layout to PipeWire's per-output renderer.
  postPatch = ''
    substituteInPlace crates/gst-plugin-openjoc/src/plugin.rs \
      --replace-fail 'speaker_layout: "5.1".to_owned(),' 'speaker_layout: "7.1.4".to_owned(),' \
      --replace-fail 'default_value(Some("5.1"))' 'default_value(Some("7.1.4"))' \
      --replace-fail 'assert_eq!(config.speaker_layout, "5.1")' 'assert_eq!(config.speaker_layout, "7.1.4")'
    substituteInPlace crates/gst-plugin-openjoc/tests/gstreamer.rs \
      --replace-fail 'property::<String>("speaker-layout"), "5.1"' 'property::<String>("speaker-layout"), "7.1.4"'
    # The timestamp tests compare PCM with an explicit 5.1 reference.
    substituteInPlace crates/gst-plugin-openjoc/tests/timestamps.rs \
      --replace-fail 'make("openjocdec").build()' 'make("openjocdec").property("speaker-layout", "5.1").build()'
  '';

  installPhase = ''
    runHook preInstall
    install -Dm644 target/*/release/libgstopenjoc.so "$out/lib/gstreamer-1.0/libgstopenjoc.so"
    runHook postInstall
  '';

  meta = {
    description = "GStreamer decoder for E-AC-3 JOC with 7.1.4 PCM output";
    homepage = "https://github.com/chyinan/OpenJOC";
    license = lib.licenses.asl20;
    platforms = lib.platforms.linux;
  };
})
