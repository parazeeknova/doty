-------------------
---- AUTOSTART ----
-------------------
-- See https://wiki.hypr.land/Configuring/Basics/Autostart/
-- Autostart necessary processes (like notifications daemons, status bars, etc.)
-- Or execute your favorite apps at launch like this:
--
local dotfiles = os.getenv("APOS_DOTFILES_DIR") or (os.getenv("HOME") .. "/apostrophe")

hl.on("hyprland.start", function()
	hl.exec_cmd([["${APOS_DOTFILES_DIR:-$HOME/apostrophe}/modules/scripts/restore_wallpaper"]])
	-- System Startups
	hl.exec_cmd(dotfiles .. "/modules/scripts/load_secrets --import-systemd")
	hl.exec_cmd(dotfiles .. "/modules/scripts/theme_switcher restore")
	hl.exec_cmd([["${APOS_DOTFILES_DIR:-$HOME/apostrophe}/modules/scripts/cursor_theme" restore]])
	hl.exec_cmd("uwsm app -- udiskie --tray --notify")
	-- Restore glass state from persistent cache to tmpfs
	hl.exec_cmd(
		"sh -c 'cat ~/.cache/quickshell/glass_state 2>/dev/null > /tmp/quickshell_glass_state || printf true > /tmp/quickshell_glass_state'"
	)
	hl.exec_cmd(
		"sh -lc 'if command -v quickshell >/dev/null 2>&1; then uwsm app -- quickshell --config osd; elif command -v qs >/dev/null 2>&1; then uwsm app -- qs --config osd; fi'"
	)
	hl.exec_cmd(
		'sh -c \'uwsm_env="${XDG_CONFIG_HOME:-$HOME/.config}/uwsm/env-hyprland"; if [ -r "$uwsm_env" ]; then . "$uwsm_env"; fi; '
			.. "if command -v quickshell >/dev/null 2>&1; then qs_bin=quickshell; elif command -v qs >/dev/null 2>&1; then qs_bin=qs; else exit 0; fi; "
			.. 'exec uwsm app -- env "QML_IMPORT_PATH=${QML_IMPORT_PATH:-}" "$qs_bin" --no-duplicate --config notifications\''
	)
	hl.exec_cmd(
		"sh -lc 'if command -v quickshell >/dev/null 2>&1; then uwsm app -- quickshell --config github_graph; elif command -v qs >/dev/null 2>&1; then uwsm app -- qs --config github_graph; fi'"
	)
	hl.exec_cmd(
		"sh -lc 'if command -v quickshell >/dev/null 2>&1; then uwsm app -- quickshell --config workspace_overview; elif command -v qs >/dev/null 2>&1; then uwsm app -- qs --config workspace_overview; fi'"
	)
	hl.exec_cmd("uwsm app -- quickshell --no-duplicate --config stage_manager")
	hl.exec_cmd(
		"sh -lc 'if command -v quickshell >/dev/null 2>&1; then uwsm app -- env QS_START_HIDDEN=1 quickshell --config apps_popup; fi'"
	)
	-- Single entry point for quickshell bar + desktop widgets (avoids double-launch race)
	hl.exec_cmd("~/.config/quickshell/bar/toggle_widgets restore")
	hl.exec_cmd("uwsm app -- hyprsunset")
	hl.exec_cmd(
		"systemctl --user cat apos-hypridle.service >/dev/null 2>&1 || pidof hypridle >/dev/null || uwsm app -- hypridle"
	)
	hl.exec_cmd("uwsm app -- pypr")
	hl.exec_cmd("uwsm app -- wl-paste --type text --watch apos clipboard watch")
	hl.exec_cmd("uwsm app -- wl-paste --type image --watch apos clipboard watch")
	hl.exec_cmd("uwsm app -- ~/.config/quickshell/wallpaper_switcher/wallpaper_thumb_watcher")
	hl.exec_cmd(
		"systemctl --user cat apos-battery-automation.service >/dev/null 2>&1 || uwsm app -- ~/.config/quickshell/battery_popup/battery_daemon"
	)
	hl.exec_cmd("uwsm app -- ~/.local/bin/screentime_daemon")
	hl.exec_cmd(
		"systemctl --user cat apos-screensaver-inhibit.service >/dev/null 2>&1 || pidof screensaver_inhibit >/dev/null || uwsm app -- ~/.local/bin/screensaver_inhibit"
	)
	hl.exec_cmd("uwsm app -- ~/.local/bin/mtp_notify")
	hl.exec_cmd("systemctl --user start hyprpolkitagent")
	hl.exec_cmd(
		"sh -c 'if [ -r ~/.ssh/id_ed25519 ] && systemctl --user is-active --quiet ssh-agent.service; then env SSH_ASKPASS=ssh-askpass ssh-add ~/.ssh/id_ed25519 < /dev/null; fi'"
	)
end)
