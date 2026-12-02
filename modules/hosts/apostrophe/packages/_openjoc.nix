{
  lib,
  fetchFromGitHub,
  rustPlatform,
  pkg-config,
  gst_all_1,
  capi ? false,
}:
rustPlatform.buildRustPackage (finalAttrs: {
  pname = if capi then "openjoc-capi" else "gst-plugin-openjoc";
  version = "0.21.0";

  src = fetchFromGitHub {
    owner = "chyinan";
    repo = "OpenJOC";
    rev = "a4ed13b8f48d7350bb100d1903f895944d4f862f";
    hash = "sha256-A85l2QYURlHmWrOstdRgm8Cw1WNkRdGIP/8VyH7SH0Q=";
  };
  cargoHash = "sha256-CeidUxh6dyV6gIwli+sOHrxlb4ohKACI6qWqXCiDFbo=";

  nativeBuildInputs = [ pkg-config ];
  buildInputs =
    with gst_all_1;
    lib.optionals (!capi) [
      gstreamer
      gst-plugins-base
    ];
  cargoBuildFlags = [
    "--package"
    finalAttrs.pname
  ];
  cargoTestFlags = finalAttrs.cargoBuildFlags;
  buildFeatures = lib.optional (!capi) "gstreamer";

  # Only the Atmos player loads this build. Have it send the complete
  # 7.1.4 layout to PipeWire's per-output renderer.
  patches = lib.optional capi ./openjoc_mpv_pts.patch;

  postPatch = lib.optionalString (!capi) ''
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
    ${
      if capi then
        ''
          install -Dm644 target/*/release/libopenjoc_capi.so "$out/lib/libopenjoc_capi.so"
          install -Dm644 crates/openjoc-capi/include/openjoc.h "$out/include/openjoc.h"
          mkdir -p "$out/lib/pkgconfig"
          substitute crates/openjoc-capi/openjoc.pc.in "$out/lib/pkgconfig/openjoc.pc" \
            --replace-fail '@PREFIX@' "$out" --replace-fail '@VERSION@' '${finalAttrs.version}'
        ''
      else
        ''
          install -Dm644 target/*/release/libgstopenjoc.so "$out/lib/gstreamer-1.0/libgstopenjoc.so"
        ''
    }
    runHook postInstall
  '';

  meta = {
    description =
      if capi then "OpenJOC C ABI" else "GStreamer decoder for E-AC-3 JOC with 7.1.4 PCM output";
    homepage = "https://github.com/chyinan/OpenJOC";
    license = lib.licenses.asl20;
    platforms = lib.platforms.linux;
  };
})
