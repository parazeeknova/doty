{ self, inputs, ... }:
{
  flake.nixosModules.parazeeknovaHyprlandPlugins =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    let
      privateOverlay = inputs ? lennette-private;
      # With the private compositor, plugins must build against the same
      # patched headers the running compositor was built with, including the
      # Apostrophe patches stacked in default.nix. The nixpkgs overlay stack
      # does not reach the lennette legacy package set, so apply it here.
      pluginPkgs =
        if privateOverlay then
          let
            legacy = inputs.lennette-private.legacyPackages.${pkgs.stdenv.hostPlatform.system};
          in
          legacy
          // {
            hyprland = legacy.hyprland.overrideAttrs (old: {
              patches =
                (old.patches or [ ])
                ++ [
                  ../../../hosts/apostrophe/hyprland-startup-wallpaper.patch
                ]
                ++ lib.optional (config.apos.caretSuggestions.enable or false
                ) ../../../hosts/apostrophe/hyprland-ime-popup-prefer-above.patch;
            });
          }
        else
          pkgs;
      hyprcapture =
        (pluginPkgs.callPackage "${inputs.hyprcapture}/nix/package.nix" {
          src = inputs.hyprcapture;
          hyprland = config.programs.hyprland.package;
          hyprlandPlugins = pluginPkgs.hyprlandPlugins.override {
            hyprland = config.programs.hyprland.package;
          };
          withAec = true;
        }).overrideAttrs
          (old: {
            patches = (old.patches or [ ]) ++ [
              ./patches/hyprcapture-matugen-menus.patch
              ./patches/hyprcapture-screenshot-notification.patch
              ./patches/hyprcapture-apos-history.patch
              ./patches/hyprcapture-thumbnail-viewer.patch
            ];
            buildInputs = old.buildInputs ++ [
              pluginPkgs.qt6Packages.qt6ct
              pluginPkgs.kdePackages.qtstyleplugin-kvantum
            ];
            qtWrapperArgs = (old.qtWrapperArgs or [ ]) ++ [
              "--set QT_QPA_PLATFORMTHEME qt6ct"
              "--set QT_STYLE_OVERRIDE kvantum"
            ];
            postPatch = (old.postPatch or "") + ''
              substituteInPlace src/ui/capture_overlay.cpp \
                --replace-fail 'constexpr int kModeIconSize = 24;' 'constexpr int kModeIconSize = 16;' \
                --replace-fail 'constexpr int kCancelIconSize = 16;' 'constexpr int kCancelIconSize = 13;' \
                --replace-fail 'constexpr int kConfirmIconSize = 20;' 'constexpr int kConfirmIconSize = 16;' \
                --replace-fail 'constexpr int kSelectArrowIconSize = 12;' 'constexpr int kSelectArrowIconSize = 10;' \
                --replace-fail '#toolbar { background: %1; border: 1px solid %2; border-radius: 8px; }' '#toolbar { background: %1; border: 1px solid %2; border-radius: 0; }' \
                --replace-fail 'rootLayout->setContentsMargins(10, 7, 10, 7);' 'rootLayout->setContentsMargins(4, 2, 4, 2);' \
                --replace-fail 'rootLayout->setSpacing(5);' 'rootLayout->setSpacing(3);' \
                --replace-fail 'layout->setSpacing(4);' 'layout->setSpacing(2);' \
                --replace-fail 'setFixedSize(36, 32)' 'setFixedSize(26, 24)' \
                --replace-fail 'QSize(36, 32)' 'QSize(26, 24)' \
                --replace-fail 'setFixedSize(48, 26)' 'setFixedSize(39, 22)' \
                --replace-fail 'dynamicRangeLayout->setContentsMargins(3, 3, 3, 3);' 'dynamicRangeLayout->setContentsMargins(1, 1, 1, 1);' \
                --replace-fail 'padding: 6px 10px;' 'padding: 2px 5px;'
              substituteInPlace src/ui/annotation_editor.cpp \
                --replace-fail 'QFrame#%1 { background: %2; border: 1px solid %3; border-radius: 6px; }' 'QFrame#%1 { background: %2; border: 1px solid %3; border-radius: 0; }' \
                --replace-fail 'int rowHeight=36;' 'int rowHeight=26;' \
                --replace-fail 'horizontalMargin = 6, verticalMargin = 5, spacing = 2' 'horizontalMargin = 4, verticalMargin = 2, spacing = 1' \
                --replace-fail 'setFixedSize(this->hint.isEmpty() ? 36 : 64, 36);' 'setFixedSize(this->hint.isEmpty() ? 26 : 42, 26);' \
                --replace-fail 'const int labelWidth = hint.isEmpty() ? 0 : 25;' 'constexpr int iconSize = 16; const int labelWidth = hint.isEmpty() ? 0 : 17;' \
                --replace-fail '(labelWidth ? 2 : 0) + 22;' '(labelWidth ? 2 : 0) + iconSize;' \
                --replace-fail 'font.setPixelSize(14);' 'font.setPixelSize(11);' \
                --replace-fail '(widget->height() - 22) / 2, 22, 22' '(widget->height() - iconSize) / 2, iconSize, iconSize' \
                --replace-fail 'widget->height() - 5, 18, 3' 'widget->height() - 4, 12, 2'
            '';
          });
      scrolloverview = pluginPkgs.gcc16Stdenv.mkDerivation {
        pname = "hyprland-scroll-overview";
        version = "0.1";
        src = inputs.hyprland-scroll-overview;
        patches = [
          ./patches/scrolloverview-hidden-windows.patch
          ./patches/scrolloverview-safe-rect-hook.patch
        ];

        dontUseCmakeConfigure = true;

        inherit (pluginPkgs.hyprland) buildInputs;
        nativeBuildInputs = pluginPkgs.hyprland.nativeBuildInputs ++ [
          pluginPkgs.hyprland
          pluginPkgs.gcc16
          pluginPkgs.pkg-config
          pluginPkgs.pixman
          pluginPkgs.libdrm
          pluginPkgs.lua5_5
        ];

        enableParallelBuilding = true;

        buildPhase = ''
          runHook preBuild
          make all
          runHook postBuild
        '';

        installPhase = ''
          runHook preInstall
          mkdir -p "$out/lib"
          cp scrolloverview.so "$out/lib/libscrolloverview.so"
          cp scrolloverview.so "$out/lib/scrolloverview.so"
          cp scrolloverview.so "$out/lib/libhyprland-scroll-overview.so"
          runHook postInstall
        '';
      };

      hyprglass = pluginPkgs.gcc16Stdenv.mkDerivation {
        pname = "hyprglass";
        version = "0.1";
        src = inputs.hyprglass;

        # Upstream hyprglass replaced damageSurface hooks with a per-surface commit listener,
        # so damageSurface hook conflict with scrolloverview is resolved without patching.

        postPatch = ''
          # Ensure non-executable stack so dlopen succeeds under modern NX / security enforcement
          sed -i 's/LDFLAGS = -shared/LDFLAGS = -shared -Wl,-z,noexecstack/' Makefile
          sed -i 's/\$(CC) -shared -fPIC/\$(CC) -shared -fPIC -Wl,-z,noexecstack/' Makefile
          echo '.section .note.GNU-stack,"",@progbits' >> src/ItemHelperBlob.S
        '';

        dontUseCmakeConfigure = true;

        inherit (pluginPkgs.hyprland) buildInputs;
        nativeBuildInputs = pluginPkgs.hyprland.nativeBuildInputs ++ [
          pluginPkgs.hyprland
          pluginPkgs.gcc16
          pluginPkgs.pkg-config
          pluginPkgs.pixman
          pluginPkgs.libdrm
        ];

        enableParallelBuilding = true;

        buildPhase = ''
          runHook preBuild
          make all
          runHook postBuild
        '';

        installPhase = ''
          runHook preInstall
          mkdir -p "$out/lib"
          cp hyprglass.so "$out/lib/libhyprglass.so"
          cp hyprglass.so "$out/lib/hyprglass.so"
          runHook postInstall
        '';
      };

      dynamic_cursors = pluginPkgs.gcc16Stdenv.mkDerivation {
        pname = "hypr-dynamic-cursors";
        version = "0.1";
        src = inputs.hypr-dynamic-cursors;

        dontUseCmakeConfigure = true;

        inherit (pluginPkgs.hyprland) buildInputs;
        nativeBuildInputs = pluginPkgs.hyprland.nativeBuildInputs ++ [
          pluginPkgs.hyprland
          pluginPkgs.gcc16
          pluginPkgs.pkg-config
          pluginPkgs.pixman
          pluginPkgs.libdrm
          pluginPkgs.hyprcursor
          pluginPkgs.hyprgraphics
        ];

        enableParallelBuilding = true;

        buildPhase = ''
          runHook preBuild
          make all
          runHook postBuild
        '';

        installPhase = ''
          runHook preInstall
          mkdir -p "$out/lib"
          cp out/dynamic-cursors.so "$out/lib/libdynamic-cursors.so"
          cp out/dynamic-cursors.so "$out/lib/dynamic-cursors.so"
          cp out/dynamic-cursors.so "$out/lib/libhypr-dynamic-cursors.so"
          runHook postInstall
        '';
      };

      hypr_edgehover = pluginPkgs.gcc16Stdenv.mkDerivation {
        pname = "hypr-edgehover";
        version = "0.1";
        src = inputs.hypr-edgehover;

        nativeBuildInputs = [
          pluginPkgs.cmake
          pluginPkgs.pkg-config
          pluginPkgs.hyprland
          pluginPkgs.gcc16
        ];
        buildInputs = pluginPkgs.hyprland.buildInputs;

        enableParallelBuilding = true;
      };

      hymission = pluginPkgs.gcc16Stdenv.mkDerivation {
        pname = "hymission";
        version = "0.11.0-master";
        src = inputs.hymission;

        patches = lib.optional privateOverlay ./patches/hymission-effective-alpha.patch;
        cmakeFlags = [ "-DBUILD_TESTING=OFF" ];

        nativeBuildInputs = [
          pluginPkgs.cmake
          pluginPkgs.pkg-config
          pluginPkgs.hyprland
          pluginPkgs.gcc16
        ];
        buildInputs = pluginPkgs.hyprland.buildInputs ++ [
          pluginPkgs.lua5_5
          pluginPkgs.glib
          pluginPkgs.gtk4
          pluginPkgs.libadwaita
          pluginPkgs.gtk4-layer-shell
        ];

        postInstall = ''
          ln -s "$out/libexec/hymission-search-input" "$out/lib/hymission-search-input"
          mkdir -p "$out/bin"
          ln -s "$out/libexec/hymission-search-input" "$out/bin/hymission-search-input"
        '';

        enableParallelBuilding = true;
      };

      layoutmode = pluginPkgs.gcc16Stdenv.mkDerivation {
        pname = "hyprland-layoutmode";
        version = "0.2.1";
        src = ./layoutmode;

        nativeBuildInputs = [
          pluginPkgs.cmake
          pluginPkgs.pkg-config
          pluginPkgs.hyprland
        ];
        buildInputs = pluginPkgs.hyprland.buildInputs;

        postInstall = ''
          ln -s "$out/lib/libhyprland-layoutmode.so" "$out/lib/liblayoutmode.so"
        '';

        enableParallelBuilding = true;
      };

      hyprbars = pluginPkgs.gcc16Stdenv.mkDerivation {
        pname = "hyprbars";
        version = "git-7e901cb";
        src = inputs.omarchy-hyprland-titlebars;

        patches = [
          ./patches/omarchy-titlebars-only-floating.patch
        ];

        inherit (pluginPkgs.hyprland) buildInputs;
        nativeBuildInputs = pluginPkgs.hyprland.nativeBuildInputs ++ [
          pluginPkgs.cmake
          pluginPkgs.hyprland
          pluginPkgs.gcc16
          pluginPkgs.pkg-config
          pluginPkgs.pixman
          pluginPkgs.libdrm
          pluginPkgs.libinput
          pluginPkgs.udev
          pluginPkgs.hyprgraphics
          pluginPkgs.cairo
          pluginPkgs.pango
          pluginPkgs.lua5_5
        ];

        enableParallelBuilding = true;

        postInstall = ''
          mkdir -p "$out/lib"
          ln -s "$out/lib/omarchy-hyprland-titlebars/titlebars.so" "$out/lib/libhyprbars.so"
          ln -s "$out/lib/omarchy-hyprland-titlebars/titlebars.so" "$out/lib/hyprbars.so"
        '';
      };

      hyprPlugins = [
        scrolloverview
        hyprglass
        dynamic_cursors
        hypr_edgehover
        hymission
        hyprbars
        layoutmode
        hyprcapture
      ];
    in
    {
      home-manager.users.parazeeknova = {
        home.packages = [ hyprcapture ];
        wayland.windowManager.hyprland.plugins = hyprPlugins;
      }
      // lib.optionalAttrs privateOverlay {
        programs.lennettePrivateOverlay.allowedPluginPaths = map (
          plugin: "${plugin}/lib/lib${plugin.pname}.so"
        ) hyprPlugins;
      };
    };
}
