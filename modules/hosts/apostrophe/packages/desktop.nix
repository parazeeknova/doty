{ self, inputs, ... }: {

  flake.nixosModules.apostrophePackagesDesktop =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    let
      heliumPackage = inputs.helium.packages.${pkgs.stdenv.hostPlatform.system}.default;
      helium = pkgs.symlinkJoin {
        name = "doty-helium";
        paths = [ heliumPackage ];
        inherit (heliumPackage) meta;
        postBuild = ''
          rm "$out/bin/helium"
          install -m755 "${heliumPackage}/bin/helium" "$out/bin/helium"
          substituteInPlace "$out/bin/helium" \
            --replace-fail '--enable-features=WaylandWindowDecorations' \
              '--enable-features=WaylandWindowDecorations,HeliumWebPush'
        '';
      };
    in
    {

      fonts.packages = with pkgs; [
        noto-fonts
        noto-fonts-color-emoji
        nerd-fonts.fira-code
        nerd-fonts.noto
        nerd-fonts.hack
        nerd-fonts.iosevka
        nerd-fonts.victor-mono
      ];

      programs.gpu-screen-recorder.enable = true;

      environment.pathsToLink = [ "/libexec/wabi" ];
      environment.systemPackages = with pkgs; [
        # -- Web --
        google-chrome
        vivaldi
        helium
        vesktop
        telegram-desktop
        phototonic

        (bottles.override { removeWarningPopup = true; })

        # -- Multi Media --
        freetube
        vlc
        obs-studio

        # -- Wayland / Hyprland --
        self.packages.${pkgs.stdenv.hostPlatform.system}.wabi-desktop
        self.packages.${pkgs.stdenv.hostPlatform.system}.wabi-runtime
        uwsm
        pyprland
        awww
        mpvpaper
        hyprlock
        hypridle
        hyprshot
        hyprpicker
        hyprsunset
        hyprpaper
        quickshell
        grim
        slurp
        swappy
        wl-clipboard
        cliphist
        tesseract
        brightnessctl
        wlr-randr
        wl-gammactl
        matugen
        libnotify
        imagemagick
        file-roller

        # -- Audio / Media --
        wf-recorder
        playerctl
        imv
        (
          if config.apostrophe.audio.speakerTuning && config.apostrophe.audio.surroundPlayback then
            import ../audio/atmos/playback/_mpv_atmos.nix { inherit pkgs; }
          else
            mpv
        )
        pavucontrol
        pamixer
        pulseaudio

        # -- System Tray / Apps --
        networkmanagerapplet
        blueman

        # -- Qt / GTK Themes --
        qt6Packages.qt6ct
        libsForQt5.qt5ct
        libsForQt5.qtstyleplugin-kvantum
        kdePackages.qtstyleplugin-kvantum
        kdePackages.qtmultimedia
        kdePackages.qtdeclarative
        qt5.qtmultimedia
        qt6.qtmultimedia
        qt6Packages.qtmultimedia
        qt5.qtdeclarative
        qt6.qtdeclarative
        libsForQt5.qtmultimedia
        papirus-icon-theme
        capitaine-cursors
        nwg-look

        # -- System Tools --
        udiskie
        lm_sensors
        upower
        kdePackages.ark

        # -- Security --
        seahorse
        gnome-keyring

        # -- Documents --
        zathura
        zathuraPkgs.zathura_pdf_mupdf
        onlyoffice-desktopeditors
      ];
    };
}
