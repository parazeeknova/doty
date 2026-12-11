{
  lib,
  stdenvNoCC,
  dpkg,
  steam,
  glib-networking,
  gst_all_1,
  # Epic's rolling .deb download, materialised by the tack fixed pin
  # `epic-games-launcher` (.tack/pins.toml). `tack update` (run by
  # `apos update`) refetches it and rewrites the lock hash; the store
  # path follows the content, so updates need no edit here.
  src,
}:

let
  pname = "epic-games-launcher";
  # Label only: the tack lock hash tracks the actual build, and Epic's
  # version string lives inside the .deb control file. A fake version
  # number here would go stale on the next tack update.
  version = "preview";

  # Native Linux launcher (Tauri 2 + WebKitGTK 4.1 + GTK 3) extracted from
  # Epic's .deb. Kept unpatched so it resolves libraries through the Steam
  # multiarch FHS below, the same wrapper Heroic uses for Proton. The
  # binary's RUNPATH already points at $ORIGIN/../lib/epic-games-launcher
  # for the bundled EOS SDK, so the usr/ layout is preserved as-is.
  unwrapped = stdenvNoCC.mkDerivation {
    pname = "${pname}-unwrapped";
    inherit version src;

    nativeBuildInputs = [ dpkg ];

    dontConfigure = true;
    dontBuild = true;
    dontStrip = true;
    dontPatchELF = true;

    unpackPhase = ''
      runHook preUnpack
      dpkg-deb -x $src .
      runHook postUnpack
    '';

    installPhase = ''
      runHook preInstall
      mkdir -p $out
      cp -a usr/. $out/
      runHook postInstall
    '';

    meta = {
      mainProgram = "EpicGamesLauncher";
      platforms = [ "x86_64-linux" ];
    };
  };
in
steam.buildRuntimeEnv {
  inherit pname version;

  # The launcher downloads its own GE-Proton runtime and execs Proton's
  # `proton` script (#!/usr/bin/env python3). That needs the same
  # multiarch FHS Steam uses: python3 on PATH, 32-bit glibc, the standard
  # dynamic linker paths, Vulkan and libGL. An AppImage wrapper would
  # only give a single-arch FHS, which breaks 32-bit Proton titles.
  extraPkgs =
    pkgs: with pkgs; [
      unwrapped
      python3
      webkitgtk_4_1
      libsoup_3
      gtk3
      gdk-pixbuf
      cairo
      pango
      at-spi2-atk
      dbus
      dconf
      libnotify
      libappindicator-gtk3
      libayatana-appindicator
      gst_all_1.gst-plugins-base
      gst_all_1.gst-plugins-good
    ];

  extraProfile = ''
    export GIO_EXTRA_MODULES=${glib-networking}/lib/gio/modules
    export GST_PLUGIN_SYSTEM_PATH_1_0="${gst_all_1.gst-plugins-base}/lib/gstreamer-1.0:${gst_all_1.gst-plugins-good}/lib/gstreamer-1.0"
  '';

  runScript = "EpicGamesLauncher";

  # The Proton runtime staging area and first-run prefixes live in /tmp
  # via the launcher's handoff files; a private /tmp breaks that.
  privateTmp = false;

  extraInstallCommands = ''
    install -Dm444 ${unwrapped}/share/applications/epic-games-launcher.desktop \
      $out/share/applications/epic-games-launcher.desktop
    substituteInPlace $out/share/applications/epic-games-launcher.desktop \
      --replace-fail 'Exec=EpicGamesLauncher %u' 'Exec=epic-games-launcher %u'

    for size in 32x32 128x128 256x256; do
      install -Dm444 ${unwrapped}/share/icons/hicolor/$size/apps/EpicGamesLauncher.png \
        $out/share/icons/hicolor/$size/apps/EpicGamesLauncher.png
    done
  '';

  meta = {
    description = "Official Epic Games Launcher for Linux (Preview)";
    homepage = "https://launcher.epicgames.com/";
    downloadPage = "https://launcher-public-service-prod06.ol.epicgames.com/launcher/api/installer/download/EpicGamesLauncher-x86_64.deb";
    license = lib.licenses.unfree;
    sourceProvenance = with lib.sourceTypes; [ binaryNativeCode ];
    platforms = [ "x86_64-linux" ];
    mainProgram = "epic-games-launcher";
  };
}
