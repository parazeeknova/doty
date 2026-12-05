{
  fetchzip,
  rustPlatform,
}:

rustPlatform.buildRustPackage {
  pname = "ttfx";
  version = "0.5.1";

  src = fetchzip {
    url = "https://codeload.github.com/omacom/ttfx/tar.gz/14ed2742596f0056b13e25d14a83ea851adc2294";
    extension = "tar.gz";
    hash = "sha256-/cECljrthspJsg6fgWMm4QIv8V3FJLuP/pbZoRKFVAc=";
  };

  cargoHash = "sha256-xSv2a0Q1biE20cOHkSOADxFfRNYKH/1MNCA03hQX9pE=";
  doCheck = false;
}
