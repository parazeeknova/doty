-----------------------
---- LOOK AND FEEL ----
-----------------------
-- Refer to https://wiki.hypr.land/Configuring/Basics/Variables/
local colors = {}
local colors_status, c = pcall(require, "modules.colors")
if colors_status then
	colors = c
else
	colors = {
		active_border = "rgba(ddc7a1ee)",
		inactive_border = "rgba(595959aa)",
	}
end

local glass_state_file = io.open(os.getenv("HOME") .. "/.cache/quickshell/glass_state", "r")
local glass_enabled = true
if glass_state_file then
	local content = glass_state_file:read("*all"):gsub("%s+", "")
	glass_enabled = (content == "true")
	glass_state_file:close()
end

local active_opacity = 1.0
local inactive_opacity = 1.0
if glass_enabled then
	active_opacity = 0.85
	inactive_opacity = 0.75
end

hl.config({
	general = {
		gaps_in = 2,
		gaps_out = 2,
		border_size = 1,

		col = {
			active_border = {
				colors = { colors.active_border },
			},
			inactive_border = colors.inactive_border,
		},

		-- Set to true to enable resizing windows by clicking and dragging on borders and gaps
		resize_on_border = true,

		-- Please see https://wiki.hypr.land/Configuring/Advanced-and-Cool/Tearing/ before you turn this on
		allow_tearing = false,
	},

	decoration = {
		rounding = 0,
		rounding_power = 2,

		active_opacity = active_opacity,
		inactive_opacity = inactive_opacity,
		dim_inactive = true,
		dim_strength = 0.08,
		dim_special = 0.4,

		shadow = {
			enabled = false,
			color = "rgba(00000000)",
			color_inactive = "rgba(00000000)",
		},

		blur = {
			enabled = glass_enabled,
			new_optimizations = true,
			size = 4,
			passes = 2,
			contrast = 1.5,
			brightness = 0.8,
			vibrancy = 0,
			vibrancy_darkness = 0,
			popups = true,
		},
	},

	animations = {
		enabled = true,
	},
})

-- Titlebars (omarchy-hyprland-titlebars). Enabled only in floating mode via
-- layoutmode (`enabled` flipped with global mode, hidden during overview), and
-- only drawn on non-fullscreen floating windows (`only_floating`, `hide_fullscreen`).
-- Bar color/blur follow theme + glass mode via `colors.lua` and `hyprctl layoutmode syncbars`.
local bar_bg = colors.bg_dark_hex or "282828"
local bar_inactive_bg = colors.bg_hex or "1d2021"
local bar_fg = colors.fg_hex or "ebdbb2"
local bar_accent = colors.accent_hex or bar_fg
local bar_alpha = glass_enabled and "a6" or "ff"
local bar_inactive_alpha = glass_enabled and "99" or "ff"
-- During a live plugin upgrade, the previously loaded hyprbars .so can predate these keys
-- until postConfigReload swaps it in.
local has_inactive_color = hl.get_config("plugin.hyprbars.bar_color_inactive") ~= nil
local has_app_icon = hl.get_config("plugin.hyprbars.bar_app_icon") ~= nil
local has_button_rounding = hl.get_config("plugin.hyprbars.button_rounding") ~= nil

hl.config({
	plugin = #hl.get_loaded_plugins() > 0
			and {
				hyprbars = {
					enabled = false,
					only_floating = true,
					hide_fullscreen = true,
					bar_height = 28,
					bar_color = "rgba(" .. bar_bg .. bar_alpha .. ")",
					bar_color_inactive = has_inactive_color
							and ("rgba(" .. bar_inactive_bg .. bar_inactive_alpha .. ")")
						or nil,
					col = {
						text = "rgb(" .. bar_fg .. ")",
					},
					bar_text_font = "FiraCode Nerd Font",
					bar_text_size = 9,
					bar_text_weight = 600,
					bar_text_align = "left",
					bar_title_enabled = true,
					bar_app_icon = has_app_icon or nil,
					bar_buttons_alignment = "right",
					bar_part_of_window = true,
					bar_precedence_over_border = true,
					bar_padding = 10,
					bar_button_padding = 6,
					button_rounding = has_button_rounding and 0 or nil,
					icon_on_hover = false,
					bar_blur = glass_enabled,
					on_double_click = [[hyprctl dispatch 'hl.dsp.window.fullscreen({ mode = "maximized", action = "toggle", window = "address:%WINDOW%" })']],
				},
			}
		or {},
})

-- Right-side buttons: Close & Tile only (vector shapes, transparent faces).
-- Guarded: hyprbars must be loaded already.
if hl.plugin.hyprbars then
	hl.plugin.hyprbars.add_button({
		bg_color = "rgba(00000000)",
		fg_color = "rgb(" .. bar_accent .. ")",
		size = 22,
		icon = "×",
		shape = "close",
		action = [[hyprctl eval 'require("modules.webapps").dismiss("%WINDOW%")']],
	})
	hl.plugin.hyprbars.add_button({
		bg_color = "rgba(00000000)",
		fg_color = "rgb(" .. bar_accent .. ")",
		size = 22,
		icon = "◫",
		shape = "tile",
		action = [[hyprctl dispatch 'hl.dsp.window.float({ action = "off", window = "address:%WINDOW%" })']],
	})

	-- Avoid double headers on Chromium browsers using CSD, and keep overlays clean.
	hl.window_rule({
		name = "titlebars-chromium-csd",
		match = { class = "^((google-)?[cC]hrom(e|ium)|[bB]rave-(browser|origin).*|helium)$" },
		["hyprbars:no_bar"] = "csd",
	})
	hl.window_rule({
		name = "titlebars-overlays-nobar",
		match = { class = "^(apos-webcam|.*[Ll]ennette.*)$" },
		["hyprbars:no_bar"] = true,
	})
end

-- Curves
hl.curve("expressiveFastSpatial", {
	type = "bezier",
	points = { { 0.42, 1.67 }, { 0.21, 0.90 } },
})
hl.curve("expressiveSlowSpatial", {
	type = "bezier",
	points = { { 0.39, 1.29 }, { 0.35, 0.98 } },
})
hl.curve("expressiveDefaultSpatial", {
	type = "bezier",
	points = { { 0.38, 1.21 }, { 0.22, 1.00 } },
})
hl.curve("emphasizedDecel", {
	type = "bezier",
	points = { { 0.05, 0.7 }, { 0.1, 1 } },
})
hl.curve("emphasizedAccel", {
	type = "bezier",
	points = { { 0.3, 0 }, { 0.8, 0.15 } },
})
hl.curve("standardDecel", {
	type = "bezier",
	points = { { 0, 0 }, { 0, 1 } },
})
hl.curve("menu_decel", {
	type = "bezier",
	points = { { 0.1, 1 }, { 0, 1 } },
})
hl.curve("menu_accel", {
	type = "bezier",
	points = { { 0.52, 0.03 }, { 0.72, 0.08 } },
})
hl.curve("stall", {
	type = "bezier",
	points = { { 1, -0.1 }, { 0.7, 0.85 } },
})
hl.curve("wobbly", {
	type = "bezier",
	points = { { 0.2, 1.1 }, { 0.2, 1.0 } },
})
-- Configs
-- windows
hl.animation({
	leaf = "windowsIn",
	enabled = true,
	speed = 5,
	bezier = "wobbly",
	style = "popin 85%",
})
hl.animation({
	leaf = "fadeIn",
	enabled = true,
	speed = 4,
	bezier = "emphasizedDecel",
})
hl.animation({
	leaf = "windowsOut",
	enabled = true,
	speed = 4,
	bezier = "wobbly",
	style = "popin 90%",
})
hl.animation({
	leaf = "fadeOut",
	enabled = true,
	speed = 3,
	bezier = "emphasizedDecel",
})
hl.animation({
	leaf = "fade",
	enabled = true,
	speed = 4,
	bezier = "emphasizedDecel",
})
hl.animation({
	leaf = "windowsMove",
	enabled = true,
	speed = 5,
	bezier = "wobbly",
})
hl.animation({
	leaf = "border",
	enabled = true,
	speed = 10,
	bezier = "emphasizedDecel",
})

-- layers
hl.animation({
	leaf = "layersIn",
	enabled = true,
	speed = 2.7,
	bezier = "emphasizedDecel",
	style = "popin 93%",
})
hl.animation({
	leaf = "layersOut",
	enabled = true,
	speed = 2.4,
	bezier = "menu_accel",
	style = "popin 94%",
})
-- fade
hl.animation({
	leaf = "fadeLayersIn",
	enabled = true,
	speed = 0.5,
	bezier = "menu_decel",
})
hl.animation({
	leaf = "fadeLayersOut",
	enabled = true,
	speed = 2.7,
	bezier = "stall",
})
-- workspaces
hl.animation({
	leaf = "workspaces",
	enabled = true,
	speed = 5.5,
	bezier = "expressiveDefaultSpatial",
	style = "slidefade 20%",
})
-- specialWorkspace
hl.animation({
	leaf = "specialWorkspaceIn",
	enabled = true,
	speed = 2.8,
	bezier = "emphasizedDecel",
	style = "slidevert",
})
hl.animation({
	leaf = "specialWorkspaceOut",
	enabled = true,
	speed = 1.2,
	bezier = "emphasizedAccel",
	style = "slidevert",
})
-- zoom
hl.animation({
	leaf = "zoomFactor",
	enabled = true,
	speed = 3,
	bezier = "standardDecel",
})
