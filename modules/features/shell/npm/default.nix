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
        "@earendil-works/pi-coding-agent"
        "@native-sdk/cli"
        "@openai/codex"
        "@opencode/cli"
        "cline"
        "kanban"
        "pyright"
        "rea-agents"
      ];

      lockNpmPrefix = ''
        mkdir -p "$NPM_CONFIG_PREFIX"
        exec 9>"$NPM_CONFIG_PREFIX/.apos-install.lock"
        ${pkgs.util-linux}/bin/flock 9
      '';

      # Both OpenCode packages install a binary named opencode.
      removeLegacyOpencode = ''
        if [ -f "$NPM_CONFIG_PREFIX/lib/node_modules/opencode-ai/package.json" ]; then
          "$npm" uninstall -g --no-fund --no-audit opencode-ai
        fi
      '';

      # Helper script to update all declared global packages to their latest versions
      npmUpdateGlobals = pkgs.writeShellScriptBin "npm-update-globals" ''
        set -euo pipefail
        export PATH="${pkgs.nodejs}/bin:$PATH"
        export NPM_CONFIG_PREFIX="$HOME/.npm-global"
        ${lockNpmPrefix}

        packages=(
          ${lib.concatMapStringsSep "\n          " (p: ''"${p}"'') globalPackages}
        )
        npm=${pkgs.nodejs}/bin/npm
        jq=${pkgs.jq}/bin/jq
        outdated_status=0
        outdated=$("$npm" outdated -g --depth=0 --json -- "''${packages[@]}") || outdated_status=$?
        if (( outdated_status > 1 )) || ! "$jq" -e 'type == "object" and (has("error") | not)' >/dev/null <<< "$outdated"; then
          echo "Could not check managed npm packages for updates." >&2
          exit 1
        fi

        ${removeLegacyOpencode}

        pending=()
        for package in "''${packages[@]}"; do
          manifest="$NPM_CONFIG_PREFIX/lib/node_modules/$package/package.json"
          if [ ! -r "$manifest" ]; then
            pending+=("$package@latest")
            continue
          fi
          latest=$("$jq" -r --arg name "$package" '.[$name].latest // empty' <<< "$outdated")
          current=$("$jq" -r '.version // empty' "$manifest")
          if [[ -n "$latest" && "$latest" != "$current" ]]; then
            pending+=("$package@$latest")
          fi
        done
        if (( ''${#pending[@]} > 0 )); then
          printf 'Updating managed global npm packages: %s\n' "''${pending[*]}"
          "$npm" install -g --no-fund --no-audit --no-progress "''${pending[@]}"
        else
          echo "Managed global npm packages are current."
        fi
      '';
      npmSyncGlobals = pkgs.writeShellScript "sync-npm-globals" ''
        set -euo pipefail
        export PATH="${pkgs.nodejs}/bin:$PATH"
        export NPM_CONFIG_PREFIX="$HOME/.npm-global"
        ${lockNpmPrefix}
        npm=${pkgs.nodejs}/bin/npm
        mkdir -p "$HOME/.npm-global/bin" "$HOME/.npm-global/lib/node_modules"
        ${removeLegacyOpencode}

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
          "$npm" install -g --no-fund --no-audit "''${to_install[@]}"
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
          Unit.Description = "Install missing Apostrophe npm packages";
          Service = {
            Type = "oneshot";
            ExecStart = "${npmSyncGlobals}";
          };
        };

        systemd.user.timers.sync-npm-globals = {
          Unit.Description = "Install Apostrophe npm packages after login";
          Timer.OnActiveSec = "30s";
          Install.WantedBy = [ "timers.target" ];
        };
      };
    };
}
