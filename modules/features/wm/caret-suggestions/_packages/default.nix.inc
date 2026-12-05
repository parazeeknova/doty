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
  pname = "doty-caret";
  version = "0.1.0";
  src = lib.cleanSourceWith {
    src = lib.cleanSource ../.;
    filter = path: type: !(type == "directory" && baseNameOf path == "target");
  };
  cargoLock.lockFile = ../Cargo.lock;
  nativeBuildInputs = [ makeWrapper ];
  buildInputs = [ sqlite ];

  postInstall = ''
    install -Dm644 ${../../quickshell/caret_suggestions/shell.qml} "$out/share/doty-caret/shell.qml"
    install -Dm644 ${../../quickshell/caret_composer/shell.qml} "$out/share/doty-caret/composer.qml"
    for file in SOURCES Unicode.LICENSE SmartComplete.LICENSE SymSpell.LICENSE; do
      install -Dm644 "data/$file" "$out/share/doc/doty-caret/$file"
    done
    wrapProgram "$out/bin/doty-caret" \
      --prefix LD_LIBRARY_PATH : "${lib.makeLibraryPath [ libxkbcommon ]}" \
      --set-default DOTY_CARET_ORT "${onnxruntime}/lib/libonnxruntime.so" \
      --set-default DOTY_CARET_QUICKSHELL "${lib.getExe quickshell}" \
      --set-default DOTY_CARET_QML "$out/share/doty-caret/shell.qml" \
      --set-default DOTY_CARET_QML_IMPORTS "${renderer}/qml" \
      --set-default DOTY_CARET_COMPOSER "$out/share/doty-caret/composer.qml"
    makeWrapper "$out/bin/doty-caret" "$out/bin/doty-prompt-editor" --add-flags --compose
  '';

  meta = {
    description = "Local predictive typing with a native Wayland caret popup";
    mainProgram = "doty-caret";
    platforms = lib.platforms.linux;
  };
}
