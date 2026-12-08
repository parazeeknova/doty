{ self, inputs, ... }: {

  flake.nixosModules.apostrophePackagesCli =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    {

      environment.systemPackages = with pkgs; [
        # -- Editors --
        vim
        neovim

        # -- Shell Tools --
        starship
        zoxide
        fish
        bash
        stow
        tack
        self.packages.${pkgs.stdenv.hostPlatform.system}.apos

        # -- File Utils --
        ripgrep
        fd
        eza
        fzf
        file
        which
        tree-sitter
        yazi

        # -- Text Processing --
        jq
        yq
        gnused
        gawk
        gnugrep

        # -- System Utils --
        iotop
        powertop
        inxi
        lshw
        fastfetch
        killall
        pciutils
        usbutils
        sbctl
        impala
        kexec-tools
        nvtop

        # -- Network Utils --
        nmap
        netcat-openbsd
        socat
        dnsutils
        iperf3
        curl
        wget
        aria2

        # -- Archive Utils --
        unzip
        p7zip
        unrar
        gnutar
        gzip

        # -- Media --
        ffmpeg

        # -- Misc --
        less
        man-db
        tldr
        direnv
        nix-direnv
      ];
    };
}
