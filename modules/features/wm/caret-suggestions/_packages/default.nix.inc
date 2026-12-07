{
  lib,
  rustPlatform,
  makeWrapper,
  sqlite,
  libxkbcommon,
  onnxruntime,
  quickshell,
  qt6Packages,
}:
let
  renderer = qt6Packages.callPackage ./renderer.nix.inc { };
in
rustPlatform.buildRustPackage {
  pname = "apos-caret";
  version = lib.trim (builtins.readFile ../../../../../VERSION);
  src = lib.cleanSourceWith {
    src = lib.cleanSource ../.;
    filter = path: type: !(type == "directory" && baseNameOf path == "target");
  };
  cargoLock.lockFile = ../Cargo.lock;
  nativeBuildInputs = [ makeWrapper ];
  buildInputs = [ sqlite ];

  postInstall = ''
    install -Dm644 ${../../quickshell/caret_suggestions/shell.qml} "$out/share/apos-caret/shell.qml"
    install -Dm644 ${../../quickshell/caret_composer/shell.qml} "$out/share/apos-caret/composer.qml"
    for file in SOURCES Unicode.LICENSE SmartComplete.LICENSE SymSpell.LICENSE; do
      install -Dm644 "data/$file" "$out/share/doc/apos-caret/$file"
    done
    wrapProgram "$out/bin/apos-caret" \
      --prefix LD_LIBRARY_PATH : "${lib.makeLibraryPath [ libxkbcommon ]}" \
      --set-default APOS_CARET_ORT "${onnxruntime}/lib/libonnxruntime.so" \
      --set-default APOS_CARET_QUICKSHELL "${lib.getExe quickshell}" \
      --set-default APOS_CARET_QML "$out/share/apos-caret/shell.qml" \
      --set-default APOS_CARET_QML_IMPORTS "${renderer}/qml" \
      --set-default APOS_CARET_COMPOSER "$out/share/apos-caret/composer.qml"
    makeWrapper "$out/bin/apos-caret" "$out/bin/apos-prompt-editor" --add-flags --compose
  '';

  meta = {
    description = "Local predictive typing with a native Wayland caret popup";
    mainProgram = "apos-caret";
    platforms = lib.platforms.linux;
  };
}
