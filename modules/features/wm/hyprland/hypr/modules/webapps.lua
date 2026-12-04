local webapps = {}

local youtube_music_workspace = "doty-youtube-music"
local background_apps = {
	{ class = "chrome-music.youtube.com__-", workspace = youtube_music_workspace },
}

for _, app in ipairs(background_apps) do
	hl.window_rule({
		name = app.workspace,
		match = { initial_class = "^" .. app.class:gsub("[%.%-]", "\\%0") .. ".+$" },
		workspace = "special:" .. app.workspace .. " silent",
	})
end

hl.window_rule({
	name = "doty-whatsapp-startup",
	match = { initial_class = "^chrome-web[.]whatsapp[.]com__-.+$" },
	no_initial_focus = true,
})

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
		name = "doty-webapp-floating-min-size-" .. host,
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

function webapps.toggle_youtube_music()
	local workspace = hl.get_active_special_workspace()
	if workspace and workspace.name == "special:" .. youtube_music_workspace then
		hl.dispatch(hl.dsp.workspace.toggle_special(youtube_music_workspace))
	else
		hl.dispatch(hl.dsp.exec_cmd('env PATH="$HOME/.local/bin:$PATH" wabi-desktop webapp preset youtube-music'))
	end
end

function webapps.dismiss(window)
	window = window or hl.get_active_window()
	if window and window.class then
		for _, app in ipairs(background_apps) do
			if window.class:sub(1, #app.class) == app.class then
				local workspace = "special:" .. app.workspace
				if window.workspace and window.workspace.name == workspace then
					hl.dispatch(hl.dsp.workspace.toggle_special(app.workspace))
				else
					hl.dispatch(hl.dsp.window.move({ workspace = workspace, follow = false }))
				end
				return
			end
		end
	end
	hl.dispatch(hl.dsp.window.close())
end

return webapps
