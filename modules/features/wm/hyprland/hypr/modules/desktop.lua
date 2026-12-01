local desktop = {}

desktop.universal = os.getenv("WABI_UNIVERSAL_CLIPBOARD") == "1"

local terminal_classes = {
	kitty = true,
	ghostty = true,
	["com.mitchellh.ghostty"] = true,
	wezterm = true,
	["org.wezfurlong.wezterm"] = true,
	alacritty = true,
	foot = true,
	["footclient"] = true,
	["org.gnome.console"] = true,
}

local function send_key(mods, key)
	hl.dispatch(hl.dsp.send_key_state({ mods = mods, key = key, state = "down" }))
	hl.timer(function()
		hl.dispatch(hl.dsp.send_key_state({ mods = mods, key = key, state = "up" }))
	end, { timeout = 50, type = "oneshot" })
end

local function terminal_focused()
	local active = hl.get_active_window()
	if not active then
		return false
	end
	for _, tag in ipairs(active.tags or {}) do
		if tag:gsub("%*$", "") == "terminal" then
			return true
		end
	end
	local class = (active.class or ""):lower()
	return terminal_classes[class] or class:match("^kitty[.]")
end

function wabi_clipboard_paste()
	send_key(terminal_focused() and "CTRL SHIFT" or "CTRL", "V")
end

if desktop.universal then
	hl.bind("SUPER + C", function()
		send_key(terminal_focused() and "CTRL SHIFT" or "CTRL", "C")
	end)
	hl.bind("SUPER + V", wabi_clipboard_paste)
	hl.bind("SUPER + X", function()
		send_key("CTRL", "X")
	end)
	hl.bind("SUPER + A", function()
		send_key("CTRL", "A")
	end)
end

local capture_keys = {
	RETURN = "window",
	["CTRL + RETURN"] = "screen",
	TAB = "next",
	["CTRL + TAB"] = "prev",
	LEFT = "left",
	RIGHT = "right",
	UP = "up",
	DOWN = "down",
}
local capture_binds = {}
local selection_layers = 0

local function live(bind)
	return bind and tostring(bind) ~= "HL.Keybind(expired)"
end

local function capture_active()
	local runtime = os.getenv("XDG_RUNTIME_DIR")
	local directory = runtime and runtime .. "/wabi" or os.getenv("HOME") .. "/.local/state/wabi/runtime"
	local marker = io.open(directory .. "/capture-active", "r")
	if not marker then
		return false
	end
	local pid = marker:read("*n")
	marker:close()
	if not pid then
		return false
	end
	local process = io.open("/proc/" .. pid .. "/comm", "r")
	if not process then
		return false
	end
	process:close()
	return true
end

hl.on("layer.opened", function(layer)
	if layer.namespace ~= "selection" or not capture_active() then
		return
	end
	selection_layers = selection_layers + 1
	if selection_layers == 1 then
		for key, action in pairs(capture_keys) do
			if not live(capture_binds[key]) then
				capture_binds[key] = hl.bind(key, hl.dsp.exec_cmd("wabi-desktop capture picker " .. action))
			end
			capture_binds[key]:set_enabled(true)
		end
	end
end)

hl.on("layer.closed", function(layer)
	if layer.namespace ~= "selection" or selection_layers == 0 then
		return
	end
	selection_layers = selection_layers - 1
	if selection_layers == 0 then
		for _, bind in pairs(capture_binds) do
			if live(bind) then
				bind:set_enabled(false)
			end
		end
	end
end)

return desktop
