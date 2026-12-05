{
  stdenv,
  cmake,
  qtbase,
  qtdeclarative,
}:
stdenv.mkDerivation {
  pname = "doty-caret-renderer";
  version = "0.1.0";
  src = ../renderer;
  nativeBuildInputs = [ cmake ];
  buildInputs = [
    qtbase
    qtdeclarative
  ];
  dontWrapQtApps = true;
}
