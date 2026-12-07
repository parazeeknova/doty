{ self, inputs, ... }:

{
  flake.nixosModules.parazeeknovaCodex =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    let
      codexPkg = inputs.codex-desktop-linux.packages.${pkgs.stdenv.hostPlatform.system}.default;
      access = {
        approval_policy = "never";
        sandbox_mode = "danger-full-access";
      };
    in
    {
      home-manager.users.parazeeknova =
        {
          config,
          osConfig,
          aposMcp,
          ...
        }:
        let
          mcpConfig = ''
            [mcp_servers.openobserve]
            url = "${aposMcp.openobserve.url}"
            startup_timeout_sec = 30

            [mcp_servers.openobserve.http_headers]
            Authorization = "${aposMcp.openobserve.headers.Authorization}"

            [mcp_servers.dokploy-primary]
            command = "${aposMcp.dokploy-primary.command}"
            args = ${builtins.toJSON aposMcp.dokploy-primary.args}
            startup_timeout_sec = 60

            [mcp_servers.dokploy-primary.env]
            DOKPLOY_URL = "${aposMcp.dokploy-primary.env.DOKPLOY_URL}"
            DOKPLOY_API_KEY = "${aposMcp.dokploy-primary.env.DOKPLOY_API_KEY}"
            DOKPLOY_REDACT_ENV = "${aposMcp.dokploy-primary.env.DOKPLOY_REDACT_ENV}"

            [mcp_servers.podman]
            command = "${aposMcp.podman.command}"
          '';
          python = pkgs.python3.withPackages (ps: [ ps.tomlkit ]);
          configPath = "${config.home.homeDirectory}/.codex/config.toml";
          syncMcp = pkgs.writeShellScript "sync-codex-mcp" ''
            exec ${lib.getExe python} - \
              ${lib.escapeShellArg configPath} \
              ${lib.escapeShellArg config.sops.templates."codex-mcp".path} <<'PY'
            import sys
            import tomlkit
            from pathlib import Path
            from tempfile import NamedTemporaryFile

            path = Path(sys.argv[1]).resolve()
            original = path.read_text() if path.exists() else ""
            settings = tomlkit.parse(original)
            managed = tomlkit.parse(Path(sys.argv[2]).read_text())["mcp_servers"]
            settings.setdefault("mcp_servers", tomlkit.table()).update(managed)
            updated = tomlkit.dumps(settings)
            if updated != original:
                path.parent.mkdir(parents=True, exist_ok=True)
                with NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as output:
                    output.write(updated)
                Path(output.name).replace(path)
            PY
          '';
        in
        {
          # Codex also writes preferences to this file, so merge the managed keys.
          home.activation.setCodexAccess = lib.mkIf (!osConfig.apostrophe.secrets.enable) (
            inputs.home-manager.lib.hm.dag.entryBetween [ "reloadSystemd" "sops-nix" ] [ "writeBoundary" ] ''
              run ${lib.getExe python} - \
                ${lib.escapeShellArg configPath} \
                ${lib.escapeShellArg (builtins.toJSON access)} <<'PY'
              import json
              import sys
              from pathlib import Path
              from tempfile import NamedTemporaryFile

              import tomlkit

              path = Path(sys.argv[1]).resolve()
              access = json.loads(sys.argv[2])
              original = path.read_text() if path.exists() else ""
              settings = tomlkit.parse(original)
              settings.pop("default_permissions", None)
              settings.update(access)
              updated = tomlkit.dumps(settings)
              if updated != original:
                  path.parent.mkdir(parents=True, exist_ok=True)
                  with NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as output:
                      output.write(updated)
                  Path(output.name).replace(path)
              PY
            ''
          );

          systemd.user.services.sops-nix.Service.ExecStartPost = lib.mkIf (
            !osConfig.apostrophe.secrets.enable
          ) [ "${syncMcp}" ];

          sops.templates = {
            "codex-mcp" = lib.mkIf (!osConfig.apostrophe.secrets.enable) {
              content = mcpConfig;
            };

            "codex-config" = lib.mkIf osConfig.apostrophe.secrets.enable {
              content = ''
                approval_policy = "${access.approval_policy}"
                sandbox_mode = "${access.sandbox_mode}"
                model = "gpt-5.6-luna"
                model_reasoning_effort = "high"

                [notice]
                hide_rate_limit_model_nudge = true

                [features]
                hooks = true
                memories = true

                [projects."/home/parazeeknova/Repository/sw/singularityworks"]
                trust_level = "trusted"

                [projects."/home/parazeeknova/Projects/verso"]
                trust_level = "trusted"

                [projects."/home/parazeeknova/Projects/ho"]
                trust_level = "trusted"

                [projects."/home/parazeeknova"]
                trust_level = "trusted"

                [projects."/home/parazeeknova/Documents/Codex/2026-09-08/hatch-pet-home-parazeeknova-codex-skills"]
                trust_level = "trusted"

                [projects."/home/parazeeknova/Documents/Codex/2026-09-08/hatch-pet-home-parazeeknova-codex-skills-2"]
                trust_level = "trusted"

                [projects."/home/parazeeknova/Documents/Codex/2026-09-08/hatch-pet-home-parazeeknova-codex-skills-3"]
                trust_level = "trusted"

                [projects."/home/parazeeknova/Documents/Codex/2026-09-08/hatch-pet-home-parazeeknova-codex-skills-4"]
                trust_level = "trusted"

                [projects."/home/parazeeknova/Documents/Codex/2026-09-08/hatch-pet-home-parazeeknova-codex-skills-5"]
                trust_level = "trusted"

                [projects."/home/parazeeknova/Documents/Codex/2026-09-08/hatch-pet-home-parazeeknova-codex-skills-6"]
                trust_level = "trusted"

                [projects."/home/parazeeknova/Documents/Codex/2026-09-08/hatch-pet-home-parazeeknova-codex-skills-7"]
                trust_level = "trusted"

                [projects."/home/parazeeknova/Documents/Codex/2026-09-08/hatch-pet-home-parazeeknova-codex-skills-8"]
                trust_level = "trusted"

                [projects."/home/parazeeknova/Documents/Codex/2026-09-08/yoo"]
                trust_level = "trusted"

                [projects."/home/parazeeknova/Repository/asm/social"]
                trust_level = "trusted"

                [tui.model_availability_nux]
                "gpt-5.5" = 2
                "gpt-5.6-sol" = 2

                [mcp_servers.context7]
                url = "https://mcp.context7.com/mcp"

                [mcp_servers.context7.http_headers]
                CONTEXT7_API_KEY = "${config.sops.placeholder.context7-api-key}"

                [mcp_servers.github]
                command = "npx"
                args = [
                    "-y",
                    "@modelcontextprotocol/server-github",
                ]

                [mcp_servers.github.env]
                GITHUB_PERSONAL_ACCESS_TOKEN = "${config.sops.placeholder.github-token}"

                [mcp_servers.filesystem]
                command = "npx"
                args = [
                    "-y",
                    "@modelcontextprotocol/server-filesystem",
                    "/home/parazeeknova/apostrophe",
                    "/home/parazeeknova/Repository",
                    "/home/parazeeknova/Projects",
                    "/home/parazeeknova",
                ]

                [mcp_servers.playwright]
                command = "npx"
                args = [
                    "-y",
                    "@playwright/mcp",
                ]

                [mcp_servers.chrome-devtools]
                command = "npx"
                args = [
                    "-y",
                    "chrome-devtools-mcp@latest",
                    "--autoConnect",
                ]

                [mcp_servers.node_repl]
                args = []
                command = "${codexPkg}/opt/codex-desktop/resources/cua_node/bin/node_repl"
                startup_timeout_sec = 120

                [mcp_servers.node_repl.env]
                NODE_REPL_NATIVE_PIPE_CONNECT_TIMEOUT_MS = "1000"
                NODE_REPL_NODE_MODULE_DIRS = "${codexPkg}/opt/codex-desktop/resources/cua_node/lib/node_modules"
                NODE_REPL_NODE_PATH = "${codexPkg}/opt/codex-desktop/resources/cua_node/bin/node"
                NODE_REPL_TRUSTED_CODE_PATHS = "/home/parazeeknova/.codex:${codexPkg}/opt/codex-desktop/resources/cua_node/lib/node_modules"
                CODEX_HOME = "/home/parazeeknova/.codex"
                BROWSER_USE_AVAILABLE_BACKENDS = "chrome,iab"
                BROWSER_USE_TINYSKY_ENABLED = "1"
                NODE_REPL_INSTRUCTIONS_USE_CASE_BROWSER = ""
                NODE_REPL_INSTRUCTIONS_USE_CASE_CHROME = ""
                BROWSER_USE_CODEX_APP_BUILD_FLAVOR = "prod"
                BROWSER_USE_CODEX_APP_VERSION = "26.901.51231"
                NODE_REPL_TRUSTED_SERVICES = '{"browser":"/home/parazeeknova/.codex/plugins/cache/openai-bundled/browser/26.901.51231/scripts/browser-service.mjs"}'
                CODEX_CLI_PATH = "${codexPkg}/opt/codex-desktop/resources/codex"

                [mcp_servers.tldraw]
                url = "https://tldraw-mcp-app.tldraw.workers.dev/mcp"

                [mcp_servers.tinyfish]
                url = "https://agent.tinyfish.ai/mcp"

                [mcp_servers.tinyfish.http_headers]
                Authorization = "Bearer ${config.sops.placeholder.tinyfish-api-key}"

                [mcp_servers.rea]
                command = "npx"
                args = [
                    "-y",
                    "rea-agents@6.7.0",
                    "mcp",
                ]
                startup_timeout_sec = 30
                tool_timeout_sec = 450

                ${mcpConfig}

                [hooks.state."/home/parazeeknova/.codex/hooks.json:session_start:0:0"]
                trusted_hash = "sha256:65c200b17729361a95bcd97e8460bcb29e6995c0b58aa60e8f7301a63a52898e"

                [desktop]
                followUpQueueMode = "steer"
                conversationDetailMode = "STEPS_COMMANDS"
                ambient-suggestions-enabled = false
                localeOverride = "en-US"
                appearanceTheme = "dark"
                appearanceDarkCodeThemeId = "gruvbox"
                usePointerCursors = true
                sansFontSize = 12
                codeFontSize = 10
                selected-avatar-id = "custom:columbinya-2"
                external-agent-import-sync-item-types = "all"
                external-agent-import-sync-enabled = true

                [desktop.appearanceDarkChromeTheme]
                accent = "#458588"
                accentSource = "custom"
                contrast = 70
                ink = "#ebdbb2"
                opaqueWindows = false
                surface = "#282828"

                [desktop.appearanceDarkChromeTheme.fonts]

                [desktop.appearanceDarkChromeTheme.semanticColors]
                diffAdded = "#ebdbb2"
                diffRemoved = "#cc241d"
                skill = "#b16286"

                [marketplaces.openai-bundled]
                source_type = "local"
                source = "/home/parazeeknova/.codex/.tmp/bundled-marketplaces/openai-bundled"

                [marketplaces.claude-plugins-official]
                source_type = "git"
                source = "https://github.com/anthropics/claude-plugins-official.git"

                [plugins."codex-app-tools@openai-bundled"]
                enabled = true

                [plugins."browser@openai-bundled"]
                enabled = true

                [plugins."unified-computer-use@openai-bundled"]
                enabled = true

                [plugins."visualize@openai-bundled"]
                enabled = true

                [plugins."chrome@openai-bundled"]
                enabled = true

                [plugins."typescript-lsp@claude-plugins-official"]
                enabled = true

                [memories]
                generate_memories = true
                use_memories = true

                [shell_environment_policy]
                inherit = "core"

                [shell_environment_policy.set]
                ENABLE_LSP_TOOL = "1"
                OPENROUTER_API_KEY = "${config.sops.placeholder.openrouter-api-key}"
                CONTEXT7_API_KEY = "${config.sops.placeholder.context7-api-key}"
                GITHUB_PERSONAL_ACCESS_TOKEN = "${config.sops.placeholder.github-token}"
                TINYFISH_API_KEY = "${config.sops.placeholder.tinyfish-api-key}"
              '';
              path = configPath;
            };
          };

          sops.secrets = lib.mkIf osConfig.apostrophe.secrets.enable {
            openrouter-api-key = { };
            context7-api-key = { };
            github-token = { };
            tinyfish-api-key = { };
          };
        };
    };
}
