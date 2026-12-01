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
        fishPlugins.fzf
        fishPlugins.done
        fishPlugins.puffer
        fishPlugins.sponge
        fishPlugins.autopair
        stow
        tack
        self.packages.${pkgs.stdenv.hostPlatform.system}.doty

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
        self.packages.${pkgs.stdenv.hostPlatform.system}.pokefetch
        killall
        pciutils
        usbutils
        sbctl
        impala
        kexec-tools
        nvtopPackages.full

        # -- Network Utils --
        nmap
        netcat-openbsd
        socat
        dnsutils
        iperf3
        curl
        wget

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
