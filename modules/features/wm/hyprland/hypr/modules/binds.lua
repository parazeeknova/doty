---------------------
---- Keybindings ----
---------------------
local mainMod = "SUPER"
local terminal = "uwsm app -- kitty"
local fileManager = "uwsm app -- flea --gui"
local dotfiles = os.getenv("WABI_DOTFILES_DIR") or (os.getenv("HOME") .. "/doty")
local osdctl = os.getenv("HOME") .. "/.config/quickshell/osd/bin/osdctl"

---------------------
---  Applications ---
---------------------

hl.bind(mainMod .. " + RETURN", hl.dsp.exec_cmd(terminal))
hl.bind(mainMod .. " + SHIFT + RETURN", hl.dsp.exec_cmd("uwsm app -- kitty --class=kitty.floating"))
hl.bind(mainMod .. " + T", hl.dsp.exec_cmd(terminal))
hl.bind(mainMod .. " + E", hl.dsp.exec_cmd(fileManager)) -- Launch Flea File Manager

-- Browsers
hl.bind(
	mainMod .. " + B",
	hl.dsp.exec_cmd(
		"hyprctl clients | grep -iq 'class: .*zen' && hyprctl dispatch 'hl.dsp.focus({ window = \"class:^zen.*\" })' || uwsm app -- zen-twilight"
	)
)

hl.bind(
	mainMod .. " + CTRL + B",
	hl.dsp.exec_cmd(
		"hyprctl clients | grep -iq 'class: .*brave' && hyprctl dispatch 'hl.dsp.focus({ window = \"class:^brave.*\" })' || uwsm app -- brave-origin-nightly"
	)
)

-- Editors
hl.bind(
	mainMod .. " + semicolon",
	hl.dsp.exec_cmd(
		"hyprctl clients | grep -iq 'class: .*code-insiders' && hyprctl dispatch 'hl.dsp.focus({ window = \"class:^code-insiders$\" })' || uwsm app -- code-insiders"
	)
)
hl.bind(
	mainMod .. " + ALT + semicolon",
	hl.dsp.exec_cmd(
		"hyprctl clients | grep -Eiq 'class: code$' && hyprctl dispatch 'hl.dsp.focus({ window = \"class:^[Cc]ode$\" })' || uwsm app -- code"
	)
)

hl.bind(
	mainMod .. " + Y",
	hl.dsp.exec_cmd(
		"hyprctl clients | grep -iq 'class: .*freetube' && hyprctl dispatch 'hl.dsp.focus({ workspace = 4 })' || (uwsm app -- freetube && hyprctl dispatch 'hl.dsp.focus({ workspace = 4 })')"
	)
)

---------------------
---    Windows    ---
---------------------

local closeWindowBind = hl.bind(mainMod .. " + SHIFT + Q", hl.dsp.window.close())
-- closeWindowBind:set_enabled(false)
hl.bind(
	mainMod .. " + C",
	hl.dsp.window.float({
		action = "toggle",
	})
)
hl.bind(mainMod .. " + P", hl.dsp.window.pseudo())

-- Move/resize with mouse
hl.bind(mainMod .. " + mouse:272", hl.dsp.window.drag(), {
	mouse = true,
})
hl.bind(mainMod .. " + mouse:273", hl.dsp.window.resize(), {
	mouse = true,
})

-- Resize with keyboard (Arrow keys)
hl.bind(
	mainMod .. " + SHIFT + left",
	hl.dsp.window.resize({
		x = -50,
		y = 0,
		relative = true,
	}),
	{
		repeating = true,
	}
)
hl.bind(
	mainMod .. " + SHIFT + right",
	hl.dsp.window.resize({
		x = 50,
		y = 0,
		relative = true,
	}),
	{
		repeating = true,
	}
)
hl.bind(
	mainMod .. " + SHIFT + up",
	hl.dsp.window.resize({
		x = 0,
		y = -50,
		relative = true,
	}),
	{
		repeating = true,
	}
)
hl.bind(
	mainMod .. " + SHIFT + down",
	hl.dsp.window.resize({
		x = 0,
		y = 50,
		relative = true,
	}),
	{
		repeating = true,
	}
)

---------------------
---    Layout     ---
---------------------

hl.bind(mainMod .. " + J", hl.dsp.layout("promote")) -- promote window to its own column in scrolling layout

-- Toggle Tiling/Floating Layout via the layoutmode plugin (exact, animated)
hl.bind(mainMod .. " + D", function()
	if hl.plugin.layoutmode then
		hl.plugin.layoutmode.toggle()
	end
end)

-- Focus with arrow keys
hl.bind(
	mainMod .. " + left",
	hl.dsp.focus({
		direction = "left",
	})
)
hl.bind(
	mainMod .. " + right",
	hl.dsp.focus({
		direction = "right",
	})
)
hl.bind(
	mainMod .. " + up",
	hl.dsp.focus({
		direction = "up",
	})
)
hl.bind(
	mainMod .. " + down",
	hl.dsp.focus({
		direction = "down",
	})
)

-- Swap columns
hl.bind(mainMod .. " + CTRL + left", hl.dsp.layout("swapcol l"))
hl.bind(mainMod .. " + CTRL + right", hl.dsp.layout("swapcol r"))

---------------------
---  Workspaces   ---
---------------------

-- Switch/move workspaces [1-0]
for i = 1, 10 do
	local key = i % 10 -- 10 maps to key 0
	hl.bind(
		mainMod .. " + " .. key,
		hl.dsp.focus({
			workspace = i,
		})
	)
	hl.bind(
		mainMod .. " + SHIFT + " .. key,
		hl.dsp.window.move({
			workspace = i,
		})
	)
end

-- Scroll through windows
hl.bind(mainMod .. " + mouse_down", hl.dsp.window.cycle_next())
hl.bind(
	mainMod .. " + mouse_up",
	hl.dsp.window.cycle_next({
		prev = true,
	})
)

hl.bind(mainMod .. " + backslash", function()
	local ws = hl.get_active_workspace()
	if not ws then
		return
	end
	local current = hl.get_config("scrolling.column_width")
	local target = 0.5
	if current == 0.5 then
		target = 0.6
	end
	hl.config({
		scrolling = {
			column_width = target,
		},
	})
	local windows = hl.get_workspace_windows(ws.id)
	local active = hl.get_active_window()
	for _, win in ipairs(windows) do
		hl.dispatch(hl.dsp.focus({
			window = "address:" .. win.address,
		}))
		hl.dispatch(hl.dsp.layout("colresize " .. tostring(target)))
	end
	if active then
		hl.dispatch(hl.dsp.focus({
			window = "address:" .. active.address,
		}))
	end
end)

-- Special workspaces (scratchpads)
-- The magic scratchpad moved to a bare SUPER press (see the bare-modifier
-- block at the bottom). SUPER+A is intentionally unbound.
hl.bind(
	mainMod .. " + SHIFT + A",
	hl.dsp.window.move({
		workspace = "special:magic",
	})
)

hl.bind(mainMod .. " + Z", hl.dsp.workspace.toggle_special("terminal"))
hl.bind(
	mainMod .. " + SHIFT + Z",
	hl.dsp.window.move({
		workspace = "special:terminal",
	})
)

-- Scratchpads (Toggle or Launch)
hl.bind(
	mainMod .. " + SHIFT + G",
	hl.dsp.exec_cmd(
		"pgrep -x gitkraken && hyprctl dispatch 'hl.dsp.workspace.toggle_special(\"gitkraken\")' || gitkraken"
	)
)
hl.bind(
	mainMod .. " + ALT + H",
	hl.dsp.exec_cmd("pgrep -x helium && hyprctl dispatch 'hl.dsp.workspace.toggle_special(\"helium\")' || helium")
)
hl.bind(
	mainMod .. " + ALT + O",
	hl.dsp.exec_cmd(
		"(pgrep -x obs || pgrep -x .obs-wrapped) && hyprctl dispatch 'hl.dsp.workspace.toggle_special(\"obs\")' || obs"
	)
)
-- Open Opencode Desktop (Workspace 2)
hl.bind(
	mainMod .. " + ALT + D",
	hl.dsp.exec_cmd(
		"hyprctl clients | grep -iq 'class: .*opencode' && hyprctl dispatch 'hl.dsp.focus({ window = \"class:.*[Oo]pencode.*\" })' || uwsm app -- opencode-desktop"
	)
)
-- Toggle Hermes AI Assistant (Special Workspace)
hl.bind(
	mainMod .. " + ALT + E",
	hl.dsp.exec_cmd(
		"hyprctl clients | grep -iq 'class: .*hermes' && hyprctl dispatch 'hl.dsp.workspace.toggle_special(\"hermes\")' || uwsm app -- hermes-desktop"
	)
)

---------------------
---    Old Rofi   ---
---------------------
-- Application launcher
hl.bind(
	mainMod .. " + Q",
	hl.dsp.exec_cmd(
		"pgrep -f '[q]uickshell --config apps_popup' >/dev/null && quickshell -c apps_popup ipc call apps_popup toggle || (env QS_LAYOUT_MODE=$(cat ~/.cache/hypr_layout_mode 2>/dev/null) quickshell -d --config apps_popup)"
	)
)
-- Workspace picker. Took over the bare-SUPER slot, so it lives on SUPER+SPACE.
hl.bind(
	mainMod .. " + SPACE",
	hl.dsp.exec_cmd(
		"pgrep -f '[q]uickshell --config workspace_popup' >/dev/null && quickshell -c workspace_popup ipc call workspace_popup close || env QS_LAYOUT_MODE=$(cat ~/.cache/hypr_layout_mode 2>/dev/null) quickshell --config workspace_popup"
	)
)
-- Jump-to-a-recent-window list. This popup only exposes a `close` IPC call (no
-- `toggle`), so use the close-if-running / launch-if-not pattern rather than a
-- toggle, which would re-open an already-open popup.
hl.bind(
	mainMod .. " + A",
	hl.dsp.exec_cmd(
		"pgrep -f '[q]uickshell --config recents_popup' >/dev/null && quickshell -c recents_popup ipc call recents_popup close || env QS_KEYBOARD=1 env QS_LAYOUT_MODE=$(cat ~/.cache/hypr_layout_mode 2>/dev/null) quickshell --config recents_popup"
	)
)
hl.bind(mainMod .. " + TAB", function()
	-- mutually exclusive with scrolloverview: close it first so both
	-- overviews never stack, then toggle hymission.
	if hl.plugin.scrolloverview then
		hl.plugin.scrolloverview.overview("close")
	end
	if hl.plugin.hymission then
		hl.plugin.hymission.toggle()
	end
	-- bars follow the overview state (hide while open, restore after)
	hl.exec_cmd("sh -c 'sleep 0.35; hyprctl layoutmode syncoverview >/dev/null 2>&1'")
end)
hl.bind("ALT + TAB", function()
	-- mutually exclusive with hymission: close it first so both
	-- overviews never stack, then toggle scrolloverview.
	if hl.plugin.hymission then
		hl.plugin.hymission.close()
	end
	if hl.plugin.scrolloverview then
		hl.plugin.scrolloverview.overview("toggle")
	else
		hl.dispatch(hl.dsp.window.cycle_next())
	end
	-- bars follow the overview state (hide while open, restore after)
	hl.exec_cmd("sh -c 'sleep 0.35; hyprctl layoutmode syncoverview >/dev/null 2>&1'")
end)
hl.bind(
	mainMod .. " + X",
	hl.dsp.exec_cmd(
		"pgrep -f '[q]uickshell --config power_popup' >/dev/null && quickshell -c power_popup ipc call power_popup close || env QS_LAYOUT_MODE=$(cat ~/.cache/hypr_layout_mode 2>/dev/null) quickshell --config power_popup"
	)
)
hl.bind(
	mainMod .. " + I",
	hl.dsp.exec_cmd(
		"pgrep -f '[q]uickshell --config sunset_popup' >/dev/null && quickshell -c sunset_popup ipc call sunset_popup close || env QS_LAYOUT_MODE=$(cat ~/.cache/hypr_layout_mode 2>/dev/null) quickshell --config sunset_popup"
	)
)
hl.bind(
	mainMod .. " + slash",
	hl.dsp.exec_cmd(
		"pgrep -f '[q]uickshell --config ports_popup' >/dev/null && quickshell -c ports_popup ipc call ports_popup close || env QS_LAYOUT_MODE=$(cat ~/.cache/hypr_layout_mode 2>/dev/null) quickshell --config ports_popup"
	)
)
hl.bind(
	"XF86Launch3",
	hl.dsp.exec_cmd(
		"pgrep -f '[q]uickshell --config profile_popup' >/dev/null && quickshell -c profile_popup ipc call profile_popup close || env QS_LAYOUT_MODE=$(cat ~/.cache/hypr_layout_mode 2>/dev/null) quickshell --config profile_popup"
	)
)

---------------------
---   Pyprland    ---
---------------------
hl.bind(mainMod .. " + F", hl.dsp.exec_cmd("pypr layout_center toggle"))
hl.bind(mainMod .. " + U", hl.dsp.exec_cmd("pypr toggle term"))
-- Toggle Herdr Terminal (Top Dropdown)
hl.bind(mainMod .. " + H", hl.dsp.exec_cmd("pypr toggle herdr"))

-- Quickshell popups
hl.bind(
	mainMod .. " + V",
	hl.dsp.exec_cmd(
		"pgrep -f '[q]uickshell --config clipboard_popup' >/dev/null && quickshell -c clipboard_popup ipc call clipboard_popup close || env QS_LAYOUT_MODE=$(cat ~/.cache/hypr_layout_mode 2>/dev/null) quickshell --config clipboard_popup"
	)
)
hl.bind(
	mainMod .. " + comma",
	hl.dsp.exec_cmd(
		"pgrep -f '[q]uickshell --config emoji_popup' >/dev/null && quickshell -c emoji_popup ipc call emoji_popup close || env QS_LAYOUT_MODE=$(cat ~/.cache/hypr_layout_mode 2>/dev/null) quickshell --config emoji_popup"
	)
)
hl.bind(
	mainMod .. " + SHIFT + M",
	hl.dsp.exec_cmd(
		"pgrep -f '[q]uickshell --config volume_popup' >/dev/null && quickshell -c volume_popup ipc call volume_popup close || env QS_KEYBOARD=1 env QS_LAYOUT_MODE=$(cat ~/.cache/hypr_layout_mode 2>/dev/null) quickshell --config volume_popup"
	)
)
hl.bind(
	mainMod .. " + SHIFT + V",
	hl.dsp.exec_cmd(
		"pgrep -f '[q]uickshell --config vm_popup' >/dev/null && quickshell -c vm_popup ipc call vm_popup close || env QS_LAYOUT_MODE=$(cat ~/.cache/hypr_layout_mode 2>/dev/null) quickshell --config vm_popup"
	)
)
hl.bind(
	mainMod .. " + ALT + W",
	hl.dsp.exec_cmd(
		"pgrep -f '[q]uickshell --config network_popup' >/dev/null && quickshell -c network_popup ipc call network_popup close || env QS_KEYBOARD=1 env QS_LAYOUT_MODE=$(cat ~/.cache/hypr_layout_mode 2>/dev/null) quickshell --config network_popup"
	)
)
hl.bind(
	mainMod .. " + SHIFT + F",
	hl.dsp.exec_cmd(
		"pgrep -f '[q]uickshell --config bluetooth_popup' >/dev/null && quickshell -c bluetooth_popup ipc call bluetooth_popup close || env QS_KEYBOARD=1 env QS_LAYOUT_MODE=$(cat ~/.cache/hypr_layout_mode 2>/dev/null) quickshell --config bluetooth_popup"
	)
)
hl.bind(
	mainMod .. " + SHIFT + B",
	hl.dsp.exec_cmd(
		"pgrep -f '[q]uickshell --config brightness_popup' >/dev/null && quickshell -c brightness_popup ipc call brightness_popup close || env QS_KEYBOARD=1 env QS_LAYOUT_MODE=$(cat ~/.cache/hypr_layout_mode 2>/dev/null) quickshell --config brightness_popup"
	)
)
hl.bind(
	mainMod .. " + SHIFT + P",
	hl.dsp.exec_cmd(
		"pgrep -f '[q]uickshell --config battery_popup' >/dev/null && quickshell -c battery_popup ipc call battery_popup close || env QS_KEYBOARD=1 env QS_LAYOUT_MODE=$(cat ~/.cache/hypr_layout_mode 2>/dev/null) quickshell --config battery_popup"
	)
)
hl.bind(
	mainMod .. " + CTRL + ALT + B",
	hl.dsp.exec_cmd("~/.config/quickshell/battery_popup/get_battery_status notify")
)
hl.bind(
	mainMod .. " + SHIFT + N",
	hl.dsp.exec_cmd(
		"pgrep -f '[q]uickshell --config notif_popup' >/dev/null && quickshell -c notif_popup ipc call notif_popup open || (env QS_KEYBOARD=1 env QS_LAYOUT_MODE=$(cat ~/.cache/hypr_layout_mode 2>/dev/null) quickshell --config notif_popup &)"
	)
)
hl.bind(mainMod .. " + SHIFT + O", hl.dsp.exec_cmd("$HOME/doty/modules/scripts/theme_switcher --toggle-glass"))
hl.bind(
	mainMod .. " + O",
	hl.dsp.window.set_prop({
		prop = "opaque",
		value = "toggle",
		window = "active",
	})
)
hl.bind(
	mainMod .. " + ALT + slash",
	hl.dsp.exec_cmd(
		"pgrep -f '[q]uickshell --config podman_popup' >/dev/null && quickshell -c podman_popup ipc call podman_popup close || env QS_LAYOUT_MODE=$(cat ~/.cache/hypr_layout_mode 2>/dev/null) quickshell --config podman_popup"
	)
)
hl.bind(
	mainMod .. " + G",
	hl.dsp.exec_cmd(
		"pgrep -f '[q]uickshell --config media_popup' >/dev/null && quickshell -c media_popup ipc call media_popup close || env QS_LAYOUT_MODE=$(cat ~/.cache/hypr_layout_mode 2>/dev/null) quickshell --config media_popup"
	)
)
hl.bind(
	mainMod .. " + SHIFT + W",
	hl.dsp.exec_cmd(
		"pgrep -f '[q]uickshell --config wallpaper_switcher' >/dev/null && quickshell -c wallpaper_switcher ipc call wallpaper_switcher close || env QS_LAYOUT_MODE=$(cat ~/.cache/hypr_layout_mode 2>/dev/null) quickshell --config wallpaper_switcher"
	)
)
hl.bind(mainMod .. " + CTRL + W", hl.dsp.exec_cmd("$HOME/doty/modules/scripts/toggle_wallpaper_pause"))
hl.bind(
	mainMod .. " + ALT + C",
	hl.dsp.exec_cmd(
		"pgrep -f '[q]uickshell --config colorscheme_popup' >/dev/null && quickshell -c colorscheme_popup ipc call colorscheme_popup close || env QS_LAYOUT_MODE=$(cat ~/.cache/hypr_layout_mode 2>/dev/null) quickshell --config colorscheme_popup"
	)
)
hl.bind(
	mainMod .. " + K",
	hl.dsp.exec_cmd(
		"pgrep -f '[q]uickshell --config shortcut_popup' >/dev/null && quickshell -c shortcut_popup ipc call shortcut_popup close || env QS_LAYOUT_MODE=$(cat ~/.cache/hypr_layout_mode 2>/dev/null) quickshell --config shortcut_popup"
	)
)
hl.bind(
	mainMod .. " + ALT + X",
	hl.dsp.exec_cmd(
		"pgrep -f '[q]uickshell --config tray_popup' >/dev/null && quickshell -c tray_popup ipc call tray_popup close || env QS_LAYOUT_MODE=$(cat ~/.cache/hypr_layout_mode 2>/dev/null) quickshell --config tray_popup"
	)
)
-- Bare SUPER (press and release with no other key) toggles the magic
-- scratchpad, the action SUPER+A used to have. The workspace picker moved to
-- SUPER+SPACE and the app launcher to SUPER+Q. `release` fires on key-up and
-- `ignore_mods` lets the bare modifier match without consuming combos, so
-- SUPER+<key> still works normally.
hl.bind("SUPER_L", hl.dsp.workspace.toggle_special("magic"), {
	release = true,
	ignore_mods = true,
})

---------------------
---   Screenshots ---
---------------------

local media_helper = "$HOME/.config/quickshell/media_popup/get_media_status"
local ss_dir = "$HOME/Pictures/Screenshots"
local ss_path = ss_dir .. "/Screenshot_$(date '+%Y-%m-%d_%H.%M.%S').png"
local grimhyprctl = "grim -o \"$(hyprctl activeworkspace -j | jq -r '.monitor')\""
local slurp_cmd = "slurp -b \\#1d2021b0 -c \\#d5c4a1ff -s \\#00000000"

local save_register_ss = "mkdir -p "
	.. ss_dir
	.. " && FILE="
	.. ss_path
	.. " && "
	.. grimhyprctl
	.. ' "$FILE" && wl-copy < "$FILE" && '
	.. media_helper
	.. ' add-asset screenshot "$FILE" && notify-send -t 2000 -i "$FILE" -a "Screenshot" "Screenshot Saved" "Copied to clipboard"'
local save_register_ss_region = "mkdir -p "
	.. ss_dir
	.. " && FILE="
	.. ss_path
	.. ' && grim -g "$('
	.. slurp_cmd
	.. ')" "$FILE" && wl-copy < "$FILE" && '
	.. media_helper
	.. ' add-asset screenshot "$FILE" && notify-send -t 2000 -i "$FILE" -a "Screenshot" "Region Saved" "Copied to clipboard"'
local save_register_ss_region_swappy = "mkdir -p "
	.. ss_dir
	.. " && FILE="
	.. ss_path
	.. ' && grim -g "$('
	.. slurp_cmd
	.. ')" "$FILE" && swappy -f "$FILE" -o "$FILE" && '
	.. media_helper
	.. ' add-asset screenshot "$FILE" && notify-send -t 2000 -i "$FILE" -a "Screenshot" "Screenshot Saved" "Copied to clipboard"'

hl.bind("Print", hl.dsp.exec_cmd("sh -c '" .. save_register_ss .. "'"), {
	locked = true,
})
hl.bind(mainMod .. " + SHIFT + S", hl.dsp.exec_cmd("sh -c '" .. save_register_ss_region_swappy .. "'"))
hl.bind(mainMod .. " + Print", hl.dsp.exec_cmd("sh -c '" .. save_register_ss_region .. "'"))
hl.bind(
	mainMod .. " + SHIFT + X",
	hl.dsp.exec_cmd(
		'sh -c \'if ! command -v tesseract &> /dev/null; then notify-send -t 4000 -a "OCR" "Tesseract not installed" "Please make sure tesseract is installed in your packages configuration."; exit 1; fi; grim -g "$('
			.. slurp_cmd
			.. ')" /tmp/ocr_image.png && TEXT=$(tesseract /tmp/ocr_image.png stdout 2>/dev/null) && rm /tmp/ocr_image.png && if [ ! -z "$TEXT" ]; then echo -n "$TEXT" | wl-copy && '
			.. media_helper
			.. ' add ocr "$TEXT" && notify-send -t 1500 -h string:x-canonical-private-synchronous:ocr-notify -a "OCR" "Extracted text copied to clipboard"; else notify-send -t 1500 -a "OCR" "No text found"; fi\''
	)
)

---------------------
---    System     ---
---------------------

-- Widget toggle
hl.bind(mainMod .. " + R", hl.dsp.exec_cmd("~/.config/quickshell/bar/toggle_widgets"))

-- Lock screen
hl.bind(mainMod .. " + SHIFT + L", hl.dsp.exec_cmd("hyprlock -c ~/.config/hypr/hyprlock.conf"))

-- Color picker (also registers the color in the media popup history)
hl.bind(mainMod .. " + SHIFT + C", hl.dsp.exec_cmd("$HOME/.config/quickshell/media_popup/get_media_status pick-color"))

-- Power menu / Logout
hl.bind(
	"XF86PowerOff",
	hl.dsp.exec_cmd(
		[[sh -c 'LOCK="/tmp/power_menu.lock"; now=$(date +%s%3N); last=$(cat "$LOCK" 2>/dev/null || echo 0); elapsed=$((now - last)); if [ "$elapsed" -lt 500 ]; then exit 0; fi; echo "$now" > "$LOCK"; quickshell -c power_popup ipc call power_popup close || env QS_LAYOUT_MODE=$(cat ~/.cache/hypr_layout_mode 2>/dev/null) quickshell --config power_popup']]
	),
	{
		locked = true,
	}
)

-- Caps lock OSD
hl.bind("Caps_Lock", hl.dsp.exec_cmd(osdctl .. " caps toggle"), {
	locked = true,
})

-- Laptop multimedia keys (volume & brightness)
hl.bind("XF86AudioRaiseVolume", hl.dsp.exec_cmd(osdctl .. " volume up"), {
	locked = true,
	repeating = true,
})
hl.bind("XF86AudioLowerVolume", hl.dsp.exec_cmd(osdctl .. " volume down"), {
	locked = true,
	repeating = true,
})
hl.bind("XF86AudioMute", hl.dsp.exec_cmd(osdctl .. " volume mute"), {
	locked = true,
})
hl.bind("XF86AudioMicMute", hl.dsp.exec_cmd(osdctl .. " volume mic-mute"), {
	locked = true,
})
hl.bind(mainMod .. " + CTRL + O", hl.dsp.exec_cmd(osdctl .. " volume cycle-output"))
hl.bind("XF86MonBrightnessUp", hl.dsp.exec_cmd(osdctl .. " brightness up"), {
	locked = true,
	repeating = true,
})
hl.bind("XF86MonBrightnessDown", hl.dsp.exec_cmd(osdctl .. " brightness down"), {
	locked = true,
	repeating = true,
})
hl.bind("XF86KbdBrightnessUp", hl.dsp.exec_cmd(osdctl .. " kbdbrightness up"), {
	locked = true,
	repeating = true,
})
hl.bind("XF86KbdBrightnessDown", hl.dsp.exec_cmd(osdctl .. " kbdbrightness down"), {
	locked = true,
	repeating = true,
})

-- Media player
hl.bind("XF86AudioNext", hl.dsp.exec_cmd("playerctl next"), {
	locked = true,
})
hl.bind("XF86AudioPause", hl.dsp.exec_cmd("playerctl play-pause"), {
	locked = true,
})
hl.bind("XF86AudioPlay", hl.dsp.exec_cmd("playerctl play-pause"), {
	locked = true,
})
hl.bind("XF86AudioPrev", hl.dsp.exec_cmd("playerctl previous"), {
	locked = true,
})

-- Reconcile the lid immediately. The power daemon also checks it after hotplug.
for _, state in ipairs({ "on", "off" }) do
	hl.bind(
		"switch:" .. state .. ":Lid Switch",
		hl.dsp.exec_cmd("~/.config/quickshell/power_popup/wabi_power lid-changed"),
		{ locked = true }
	)
end
