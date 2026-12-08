local webapps = {}

local minimum_width, minimum_height = 480, 320
local preset_hosts = {
	["chatgpt.com"] = true,
	["web.whatsapp.com"] = true,
	["gemini.google.com"] = true,
	["x.com"] = true,
	["music.youtube.com"] = true,
}

for host in pairs(preset_hosts) do
	hl.window_rule({
		name = "apos-webapp-floating-min-size-" .. host,
		match = { initial_class = "^chrome-" .. host:gsub("%.", "[.]") .. "__-.+$", float = true },
		min_size = { minimum_width, minimum_height },
	})
end

function webapps.resize(x, y)
	local window = hl.get_active_window()
	if window and window.floating and preset_hosts[window.initial_class:match("^chrome%-(.+)__%-.+$")] then
		x = math.max(x, minimum_width - window.size.x)
		y = math.max(y, minimum_height - window.size.y)
	end
	hl.dispatch(hl.dsp.window.resize({ x = x, y = y, relative = true }))
end

function webapps.dismiss(address)
	if hl.plugin.layoutmode and hl.plugin.layoutmode.close_or_hide_webapp then
		hl.plugin.layoutmode.close_or_hide_webapp(address)
	elseif address and address ~= "" then
		hl.dispatch(hl.dsp.window.close({ window = "address:" .. address }))
	else
		hl.dispatch(hl.dsp.window.close())
	end
end

return webapps
