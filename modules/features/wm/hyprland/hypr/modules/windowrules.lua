hl.layer_rule({
	name = "capture-picker",
	match = { namespace = "^selection$" },
	no_anim = true,
})

hl.window_rule({
	name = "recording-webcam",
	match = { class = "^apos-webcam$" },
	float = true,
	pin = true,
	no_initial_focus = true,
	no_anim = true,
})

--------------------------------
---- WINDOWS AND WORKSPACES ----
--------------------------------
hl.window_rule({
	-- Ignore maximize requests from all apps. You'll probably like this.
	name = "suppress-maximize-events",
	match = {
		class = ".*",
	},

	suppress_event = "maximize",
})

hl.window_rule({
	-- Fix some dragging issues with XWayland
	name = "fix-xwayland-drags",
	match = {
		class = "^$",
		title = "^$",
		xwayland = true,
		float = true,
		fullscreen = false,
		pin = false,
	},

	no_focus = true,
})

hl.window_rule({
	name = "satty-float",
	match = {
		class = "satty",
	},
	float = true,
	size = { 800, 400 },
	center = true,
})

hl.window_rule({
	name = "omarchy-utility-floating",
	match = { initial_class = "^(monologue|omacalc)$" },
	float = true,
})

hl.window_rule({
	name = "apos-windows-vm",
	match = {
		initial_class = "^com[.]freerdp[.]client[.]sdl3$",
		initial_title = "^Windows 11 VM$",
	},
	workspace = "9",
	fullscreen = true,
})

hl.window_rule({
	name = "file-manager-floating",
	match = {
		class = "^(com[.]thisisgm[.]flea|io[.]github[.]lgse[.]Strata)$",
	},
	float = true,
	size = { 1000, 650 },
	center = true,
})

hl.window_rule({
	name = "connectivity-settings-popup",
	match = {
		initial_class = "^(nm-connection-editor|blueman-manager)$",
	},
	float = true,
	size = { 560, 400 },
	move = { "(monitor_w*.5-window_w*.5)", "48" },
	animation = "slide top",
})

local bitwarden_class = "zen-twilight"
local bitwarden_title = "Extension: (Bitwarden Password Manager) - Bitwarden — Zen Twilight"
local bitwarden_width, bitwarden_height = 420, 650

hl.window_rule({
	name = "bitwarden-popup",
	match = {
		initial_class = bitwarden_class,
		initial_title = "Extension: [(]Bitwarden Password Manager[)] - Bitwarden — Zen Twilight",
	},
	float = true,
	pin = true,
	size = { bitwarden_width, bitwarden_height },
	center = true,
})

-- Zen initially maps the extension window with the browser's generic title.
local function place_bitwarden_popup(window)
	if not window or not window.mapped or window.class ~= bitwarden_class or window.title ~= bitwarden_title then
		return
	end
	if window.floating and window.pinned then
		return
	end

	hl.dispatch(hl.dsp.window.float({ window = window, action = "set" }))
	hl.dispatch(hl.dsp.window.resize({ window = window, x = bitwarden_width, y = bitwarden_height }))
	hl.dispatch(hl.dsp.window.pin({ window = window, action = "set" }))
	hl.dispatch(hl.dsp.window.center({ window = window }))
	hl.dispatch(hl.dsp.window.alter_zorder({ window = window, mode = "top" }))
end

hl.on("window.title", place_bitwarden_popup)
hl.on("config.reloaded", function()
	for _, window in ipairs(hl.get_windows({ class = bitwarden_class })) do
		place_bitwarden_popup(window)
	end
end)

hl.window_rule({
	name = "kitty-floating",
	match = {
		class = "kitty.floating",
		title = ".+",
	},
	float = true,
	size = { 1000, 600 },
	center = true,
})

hl.layer_rule({
	name = "quickshell-blur",
	match = {
		namespace = "quickshell",
	},
	animation = "slide left",
	blur = true,
	ignore_alpha = 0.01,
})

-- Floating-mode popups declare namespace "quickshell-top": compositor
-- slides them from the top edge to match the QML-side animation.
hl.layer_rule({
	name = "quickshell-top-blur",
	match = {
		namespace = "^quickshell-top$",
	},
	animation = "slide top",
	blur = true,
	ignore_alpha = 0.01,
})

-- Bar-attached popups sit flush at the bar's inner edge and animate out
-- from a clipped container inside QML, so disable compositor slide-in
-- (which would otherwise drag them over the bar).
hl.layer_rule({
	name = "quickshell-attached-blur",
	match = {
		namespace = "^quickshell-attached$",
	},
	no_anim = true,
	blur = true,
	ignore_alpha = 0.01,
})

hl.layer_rule({
	name = "quickshell-attached-top-blur",
	match = {
		namespace = "^quickshell-attached-top$",
	},
	no_anim = true,
	blur = true,
	ignore_alpha = 0.01,
})

hl.layer_rule({
	name = "github-graph-blur",
	match = {
		namespace = "github-graph",
	},
	blur = true,
	ignore_alpha = 0.01,
})

hl.layer_rule({
	name = "workspace-overview-blur",
	match = {
		namespace = "workspace-overview",
	},
	blur = true,
	ignore_alpha = 0.01,
})

hl.layer_rule({
	name = "quickshell-bar-blur",
	match = {
		namespace = "^quickshell-bar$",
	},
	animation = "slide left",
	blur = true,
	ignore_alpha = 0.01,
})

-- Top variant (floating mode) slides down from the top edge instead.
hl.layer_rule({
	name = "quickshell-bar-top-slide",
	match = {
		namespace = "^quickshell-bar-top$",
	},
	animation = "slide top",
	blur = true,
	ignore_alpha = 0.01,
})

hl.layer_rule({
	name = "osd-blur",
	match = {
		namespace = "osd",
	},
	animation = "slide top",
	blur = true,
	ignore_alpha = 0.01,
})

hl.layer_rule({
	name = "notifications-blur",
	match = {
		namespace = "notifications",
	},
	blur = true,
	animation = "slide top",
	ignore_alpha = 0.01,
})

hl.layer_rule({
	name = "wallpaper-switcher-effects",
	match = {
		namespace = "^wallpaper_switcher$",
	},
	no_anim = true,
	blur = true,
	ignore_alpha = 0.01,
})

hl.layer_rule({
	name = "wallpaper-transition",
	match = {
		namespace = "^apos-wallpaper-transition$",
	},
	no_anim = true,
})

-- Workspace assignments for specific applications using exact class names (anchored regex)
local workspace_assignments = {
	["1"] = { "^zen.*$" },
	["2"] = { "^code-insiders$", "^[Ee]macs$", ".*[Oo]pencode.*" },
	["3"] = { "^Code$", "^code$" },
	["4"] = { "^[Ff]ree[Tt]ube$", "^[Gg]oogle-chrome.*$" },
	["6"] = { "^vesktop$" },
	["9"] = { "^virt-manager$", "^qemu.*$", "^Qemu.*$" },
	["10"] = { "^[Pp]odman-[Dd]esktop$" },
}

-- Tray web apps open silently on their assigned workspaces so background
-- startup does not pull focus off workspace 1 before hiding into the tray.
hl.window_rule({
	name = "whatsapp-webapp-workspace",
	match = {
		initial_class = "^chrome-web[.]whatsapp[.]com__-.*$",
	},
	workspace = "3 silent",
})

hl.window_rule({
	name = "youtube-music-webapp-workspace",
	match = {
		initial_class = "^chrome-music[.]youtube[.]com__-.*$",
	},
	workspace = "4 silent",
})

for ws, classes in pairs(workspace_assignments) do
	for _, class in ipairs(classes) do
		hl.window_rule({
			match = {
				class = class,
			},
			workspace = ws,
		})
	end
end

-- Scratchpad rules for GitKraken & Helium Browser
hl.window_rule({
	name = "gitkraken-scratchpad",
	match = {
		class = "^gitkraken$",
	},
	workspace = "special:gitkraken",
	float = true,
	size = { 1680, 1010 },
	center = true,
})

hl.window_rule({
	name = "helium-scratchpad",
	match = {
		class = "^helium$",
	},
	workspace = "special:helium",
	float = true,
	size = { 1680, 1010 },
	center = true,
})

hl.window_rule({
	name = "hermes-scratchpad",
	match = {
		class = ".*[Hh]ermes.*",
	},
	workspace = "special:hermes",
	float = true,
	size = { 1680, 1010 },
	center = true,
})

hl.window_rule({
	name = "opencode-desktop-pin",
	match = {
		class = ".*[Oo]pencode.*",
	},
	workspace = "2",
})

hl.window_rule({
	name = "obs-scratchpad",
	match = {
		class = "^(com\\.obsproject\\.Studio|obs)$",
	},
	workspace = "special:obs",
	float = true,
	size = { 1680, 1010 },
	center = true,
})

local colors = {}
local colors_status, c = pcall(require, "modules.colors")
if colors_status then
	colors = c
end

-- Pyprland Scratchpads
hl.window_rule({
	name = "pypr-term-scratchpad",
	match = {
		class = "^kitty\\.pypr$",
	},
	float = true,
	animation = "slide",
	border_color = colors.border_color or "rgb(a9b665)",
})

hl.window_rule({
	name = "pypr-herdr-scratchpad",
	match = {
		class = "^kitty\\.herdr$",
	},
	float = true,
	animation = "slide",
	border_color = colors.border_color or "rgb(a9b665)",
})

hl.window_rule({
	name = "pypr-apos-update-scratchpad",
	match = {
		class = "^kitty\\.apos-update$",
	},
	float = true,
	animation = "slide left",
	border_size = 1,
	border_color = colors.border_color or "rgb(a9b665)",
})

hl.window_rule({
	name = "kdenlive-borderless",
	match = {
		initial_class = "^(org[.]kde[.])?kdenlive$",
		float = false,
	},
	border_size = 0,
})

-- Force full opacity for QEMU/KVM/Virt-manager VMs
hl.window_rule({
	name = "qemu-kvm-opacity",
	match = {
		class = "^(virt-manager|[Qq]emu.*)$",
	},
	opacity = "1.0 override 1.0 override",
})

-- Android emulator: always float, and strip border, blur and transparency so
-- it renders as a clean opaque surface with no compositor background behind it.
hl.window_rule({
	name = "android-emulator-clean",
	match = {
		initial_class = "^(Emulator|emulator)$",
	},
	float = true,
	center = true,
	border_size = 0,
	rounding = 0,
	no_blur = true,
	no_shadow = true,
	opacity = "1.0 override 1.0 override",
})

hl.window_rule({
	name = "waydroid-floating",
	match = {
		initial_class = "^[Ww]aydroid$",
	},
	float = true,
	size = { 1100, 720 },
	-- Resizing is rate-limited guest-side by a rebuilt hwcomposer HAL
	-- (persist.waydroid.resize_interval_ms=500) in the vendor overlay.
	-- Stock HALs hotplug on every xdg configure and crash SurfaceFlinger
	-- on drag resizes (waydroid#2464, android_hardware_waydroid#84).
	opaque = true,
	center = true,
	suppress_event = "fullscreen maximize",
})

-- Set starting width for browsers in scrolling layout
hl.window_rule({
	name = "zen-starting-width",
	match = {
		class = "^zen.*$",
	},
	scrolling_width = 0.7,
})

hl.window_rule({
	name = "brave-starting-width",
	match = {
		class = "^brave-origin-nightly$",
	},
	scrolling_width = 0.7,
})

hl.window_rule({
	name = "megasync-float",
	match = {
		class = ".*[Mm][Ee][Gg][Aa].*",
	},
	float = true,
	size = { 400, 500 },
	move = { "40", "monitor_h - window_h - 30" },
})

hl.window_rule({
	name = "chrome-starting-width",
	match = {
		class = "^[Gg]oogle-chrome.*$",
	},
	scrolling_width = 0.7,
})

hl.window_rule({
	name = "telegram-floating-pip",
	match = {
		class = "^([Tt]elegram.*|org\\.telegram\\.desktop)$",
	},
	float = true,
	size = { 300, 200 },
})

-- Lennette ambient copilot overlay: always float, no borders, stay pinned over other apps
hl.window_rule({
	name = "lennette-floating-overlay",
	match = {
		class = ".*[Ll]ennette.*",
	},
	float = true,
	pin = true,
	border_size = 0,
})

hl.window_rule({
	name = "lennette-floating-overlay-title",
	match = {
		title = ".*[Ll]ennette.*",
	},
	float = true,
	pin = true,
	border_size = 0,
})

hl.layer_rule({
	name = "stage-manager",
	match = { namespace = "^apos-stage-manager$" },
	no_anim = true,
})
