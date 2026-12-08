{ self, inputs, ... }:

let
  repo = "/home/parazeeknova/apostrophe";
  claudeDir = "${repo}/modules/features/shell/claude";
  defaultPermissionMode = "bypassPermissions";
in
{
  flake.nixosModules.parazeeknovaClaude =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    {
      home-manager.users.parazeeknova =
        {
          config,
          osConfig,
          aposMcp,
          pkgs,
          ...
        }:
        let
          inherit (config.lib.file) mkOutOfStoreSymlink;
          ageKeyFile = "${config.home.homeDirectory}/.config/sops/age/keys.txt";
          apiKeyHelper = "SOPS_AGE_KEY_FILE=${lib.escapeShellArg ageKeyFile} ${lib.getExe pkgs.sops} decrypt --extract '[\"anthropic-api-key\"]' ${repo}/secrets/secrets.yaml";
          syncMcp = pkgs.writeShellScript "sync-claude-mcp" ''
            exec ${lib.getExe pkgs.python3} - \
              ${lib.escapeShellArg "${config.home.homeDirectory}/.claude.json"} \
              ${lib.escapeShellArg config.sops.templates."claude-mcp".path} \
              ${if osConfig.apostrophe.secrets.enable then "replace" else "merge"} <<'PY'
            import json
            import sys
            from pathlib import Path
            from tempfile import NamedTemporaryFile

            path = Path(sys.argv[1]).resolve()
            original = path.read_text() if path.exists() else "{}"
            settings = json.loads(original)
            managed = json.loads(Path(sys.argv[2]).read_text())["mcpServers"]
            if sys.argv[3] == "replace":
                settings["mcpServers"] = managed
            else:
                settings.setdefault("mcpServers", {}).update(managed)
            updated = json.dumps(settings, indent=2) + "\n"
            if updated != original:
                with NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as output:
                    output.write(updated)
                Path(output.name).replace(path)
            PY
          '';
        in
        {
          systemd.user.services.sops-nix.Service.ExecStartPost = [ "${syncMcp}" ];

          sops.secrets = lib.mkIf osConfig.apostrophe.secrets.enable {
            anthropic-api-key = { };
            context7-api-key = { };
            github-token = { };
            tinyfish-api-key = { };
          };

          sops.templates."claude-settings" = lib.mkIf osConfig.apostrophe.secrets.enable {
            content = ''
              {
                "theme": "matugen",
                "permissions": {
                  "defaultMode": "${defaultPermissionMode}"
                },
                "enabledPlugins": {
                  "typescript-lsp@claude-plugins-official": true
                },
                "env": {
                  "ENABLE_LSP_TOOL": "1",
                  "CLAUDE_CODE_EFFORT_LEVEL": "high",
                  "ANTHROPIC_API_KEY": "${config.sops.placeholder.anthropic-api-key}",
                  "CONTEXT7_API_KEY": "${config.sops.placeholder.context7-api-key}",
                  "GITHUB_PERSONAL_ACCESS_TOKEN": "${config.sops.placeholder.github-token}"
                }
              }
            '';
            path = "${config.home.homeDirectory}/.claude/settings.json";
          };

          sops.templates."claude-mcp".content =
            let
              existing = lib.optionalAttrs osConfig.apostrophe.secrets.enable (
                builtins.fromJSON ''
                  {
                    "mcpServers": {
                      "context7": {
                        "type": "http",
                        "url": "https://mcp.context7.com/mcp",
                        "headers": {
                          "CONTEXT7_API_KEY": "${config.sops.placeholder.context7-api-key}"
                        }
                      },
                      "github": {
                        "type": "stdio",
                        "command": "npx",
                        "args": [
                          "-y",
                          "@modelcontextprotocol/server-github"
                        ],
                        "env": {
                      "GITHUB_PERSONAL_ACCESS_TOKEN": "${config.sops.placeholder.github-token}",
                      "TINYFISH_API_KEY": "${config.sops.placeholder.tinyfish-api-key}"
                        }
                      },
                      "filesystem": {
                        "type": "stdio",
                        "command": "npx",
                        "args": [
                          "-y",
                          "@modelcontextprotocol/server-filesystem",
                          "/home/parazeeknova/apostrophe",
                          "/home/parazeeknova/Repository",
                          "/home/parazeeknova/Projects",
                          "/home/parazeeknova"
                        ]
                      },
                      "playwright": {
                        "type": "stdio",
                        "command": "npx",
                        "args": [
                          "-y",
                          "@playwright/mcp"
                        ]
                      },
                      "chrome-devtools": {
                        "type": "stdio",
                        "command": "npx",
                        "args": [
                          "-y",
                          "chrome-devtools-mcp@latest",
                          "--autoConnect"
                        ]
                      },
                      "tinyfish": {
                        "type": "http",
                        "url": "https://agent.tinyfish.ai/mcp",
                        "headers": {
                          "Authorization": "Bearer ${config.sops.placeholder.tinyfish-api-key}"
                        }
                      },
                      "rea": {
                        "type": "stdio",
                        "command": "npx",
                        "args": [
                          "-y",
                          "rea-agents@6.7.0",
                          "mcp"
                        ],
                        "env": {
                          "REA_MCP_INPUT_SCHEMA_PROFILE": "compact"
                        }
                      }
                    }
                  }
                ''
              );
            in
            builtins.toJSON {
              mcpServers = (existing.mcpServers or { }) // {
                openobserve = aposMcp.openobserve // {
                  type = "http";
                };
                dokploy-primary = aposMcp.dokploy-primary // {
                  type = "stdio";
                };
                podman = aposMcp.podman // {
                  type = "stdio";
                };
              };
            };

          home = {
            file = {
              ".claude/themes/matugen.json" = {
                source = mkOutOfStoreSymlink "${config.home.homeDirectory}/.cache/apos/theme/claude/themes/matugen.json";
                force = true;
              };
              ".claude/themes/matugen.json.template" = {
                source = mkOutOfStoreSymlink "${claudeDir}/themes/matugen.json.template";
                force = true;
              };
            };

            activation.setClaudeAccess = lib.mkIf (!osConfig.apostrophe.secrets.enable) (
              inputs.home-manager.lib.hm.dag.entryAfter [ "writeBoundary" ] ''
                run ${pkgs.python3}/bin/python3 - \
                  ${lib.escapeShellArg "${config.home.homeDirectory}/.claude/settings.json"} \
                  ${lib.escapeShellArg defaultPermissionMode} \
                  ${lib.escapeShellArg ageKeyFile} \
                  ${lib.escapeShellArg apiKeyHelper} <<'PY'
                import json
                import sys
                from pathlib import Path
                from tempfile import NamedTemporaryFile

                path = Path(sys.argv[1]).resolve()
                settings = json.loads(path.read_text()) if path.exists() else {}
                original = json.dumps(settings, sort_keys=True)
                settings.setdefault("permissions", {})["defaultMode"] = sys.argv[2]
                if Path(sys.argv[3]).is_file():
                    settings["apiKeyHelper"] = sys.argv[4]
                if json.dumps(settings, sort_keys=True) != original:
                    path.parent.mkdir(parents=True, exist_ok=True)
                    with NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as output:
                        json.dump(settings, output, indent=2)
                        output.write("\n")
                    Path(output.name).replace(path)
                PY
              ''
            );

          };
        };
    };
}
