{ self, inputs, ... }: {
  flake.nixosModules.parazeeknovaNpm =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    let
      # Declarative list of npm global packages
      globalPackages = [
        "@anthropic-ai/claude-code"
        "@native-sdk/cli"
        "@openai/codex"
        "cline"
        "freebuff"
        "kanban"
        "opencode-ai"
        "pyright"
        "rea-agents"
      ];

      lockNpmPrefix = ''
        mkdir -p "$NPM_CONFIG_PREFIX"
        exec 9>"$NPM_CONFIG_PREFIX/.doty-install.lock"
        ${pkgs.util-linux}/bin/flock 9
      '';

      # Helper script to update all declared global packages to their latest versions
      npmUpdateGlobals = pkgs.writeShellScriptBin "npm-update-globals" ''
        set -euo pipefail
        export PATH="${pkgs.nodejs}/bin:$PATH"
        export NPM_CONFIG_PREFIX="$HOME/.npm-global"
        ${lockNpmPrefix}

        echo "Updating declarative npm global packages to latest..."
        packages=(
          ${lib.concatMapStringsSep "\n          " (p: ''"${p}@latest"'') globalPackages}
        )
        ${pkgs.nodejs}/bin/npm install -g --no-fund --no-audit "''${packages[@]}"
        echo "All declarative npm packages are up to date."
      '';
      npmSyncGlobals = pkgs.writeShellScript "sync-npm-globals" ''
        set -euo pipefail
        export PATH="${pkgs.nodejs}/bin:$PATH"
        export NPM_CONFIG_PREFIX="$HOME/.npm-global"
        ${lockNpmPrefix}
        mkdir -p "$HOME/.npm-global/bin" "$HOME/.npm-global/lib/node_modules"

        packages=(
          ${lib.concatMapStringsSep "\n              " (p: ''"${p}"'') globalPackages}
        )

        to_install=()
        for pkg in "''${packages[@]}"; do
          if [[ "$pkg" =~ ^(@[^/]+/[^@]+)(@.+)?$ ]]; then
            name="''${BASH_REMATCH[1]}"
          elif [[ "$pkg" =~ ^([^@]+)(@.+)?$ ]]; then
            name="''${BASH_REMATCH[1]}"
          else
            name="$pkg"
          fi

          if [ ! -d "$HOME/.npm-global/lib/node_modules/$name" ]; then
            to_install+=("$pkg")
          fi
        done

        if [ ''${#to_install[@]} -gt 0 ]; then
          echo "Installing missing declarative npm global packages: ''${to_install[*]}"
          ${pkgs.nodejs}/bin/npm install -g --no-fund --no-audit "''${to_install[@]}"
        fi
      '';
    in
    {
      environment.systemPackages = [
        npmUpdateGlobals
      ];

      home-manager.users.parazeeknova = {
        home.file.".npmrc".text = ''
          prefix=''${HOME}/.npm-global
        '';

        systemd.user.services.sync-npm-globals = {
          Unit.Description = "Install missing Doty npm packages";
          Service = {
            Type = "oneshot";
            ExecStart = "${npmSyncGlobals}";
          };
        };

        systemd.user.timers.sync-npm-globals = {
          Unit.Description = "Install Doty npm packages after login";
          Timer.OnActiveSec = "30s";
          Install.WantedBy = [ "timers.target" ];
        };
      };
    };
}
