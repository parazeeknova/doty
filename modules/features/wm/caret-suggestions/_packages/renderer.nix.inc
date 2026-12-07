{
  lib,
  stdenv,
  cmake,
  qtbase,
  qtdeclarative,
}:
stdenv.mkDerivation {
  pname = "apos-caret-renderer";
  version = lib.trim (builtins.readFile ../../../../../VERSION);
  src = ../renderer;
  nativeBuildInputs = [ cmake ];
  buildInputs = [
    qtbase
    qtdeclarative
  ];
  dontWrapQtApps = true;
}
