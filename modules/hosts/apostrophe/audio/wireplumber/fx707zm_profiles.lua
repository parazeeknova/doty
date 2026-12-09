-- luacheck: globals Conf Json State ImplMetadata Log ObjectManager Interest Constraint
-- luacheck: globals SimpleEventHook EventInterest LocalModule Pod Script Features Core Plugin

local utils = require("common-utils")
local linking = require("linking-utils")

local config = Conf.get_section_as_json("apos.audio.config", Json.Object({})):parse()
local surround_graphs = Conf.get_section_as_json("apos.audio.surround", Json.Object({})):parse(1)

local function load_graphs(section)
	return Conf.get_section_as_json(section, Json.Object({})):parse()
end

local speaker_graphs = load_graphs("apos.audio.speaker")
local headphone_graphs = load_graphs("apos.audio.headphone")
local enhancer_graphs = load_graphs("apos.audio.enhancers")
local mic_graphs = load_graphs("apos.audio.mic")
local route_graphs = {
	speaker = speaker_graphs,
	aux = headphone_graphs,
	usb = headphone_graphs,
}

local state = State("apos-audio-profiles")
local saved = state:load()
local metadata = ImplMetadata("apos-audio")
local applied = {}
local surround = {}
local loudness_mods = {}
local loudness_nodes = {}
local loudness_ref_db = {}
local watched_props = {}
local manual_override = {}
local active_auto_rule
local auto_call_active = false
local mic_aec_mod
local mic_studio_mod
local sidetone_mod
local sidetone_target
local current_mic_aec = false
local current_mic_studio_key
local jack_route
local jack_override
local onboard_sink_name
local startup_ready = false
local mixer = Plugin.find("mixer-api")
local analog_volumes = {}
local log = Log.open_topic("apos-audio")
local first_slot = 64
local clear_slots = 10

local default_metadata_om = ObjectManager({
	Interest({
		type = "metadata",
		Constraint({ "metadata.name", "=", "default" }),
	}),
})

local all_sinks = ObjectManager({
	Interest({
		type = "node",
		Constraint({ "media.class", "=", "Audio/Sink" }),
	}),
})

local loudness_om = ObjectManager({
	Interest({
		type = "node",
		Constraint({ "media.class", "=", "Audio/Sink", type = "pw" }),
		Constraint({ "node.name", "#", "apos.loudness.*", type = "pw" }),
	}),
})

local nodes = ObjectManager({
	Interest({
		type = "node",
		Constraint({ "media.class", "=", "Audio/Sink" }),
		Constraint({ "library.name", "=", "audioconvert/libspa-audioconvert", type = "pw" }),
	}),
})

local playback_streams = ObjectManager({
	Interest({
		type = "node",
		Constraint({ "media.class", "=", "Stream/Output/Audio" }),
	}),
})

local capture_streams = ObjectManager({
	Interest({
		type = "node",
		Constraint({ "media.class", "=", "Stream/Input/Audio" }),
	}),
})

local devices = ObjectManager({ Interest({ type = "device" }) })

local function find_default_metadata()
	return default_metadata_om:lookup()
end

local function current_default_sink()
	local md = find_default_metadata()
	if not md then
		return nil
	end
	local val = md:find(0, "default.audio.sink")
	if not val or val == "" then
		val = md:find(0, "default.configured.audio.sink")
	end
	if not val or val == "" then
		return nil
	end
	local ok, parsed = pcall(function()
		return Json.Raw(val):parse()
	end)
	return ok and type(parsed) == "table" and parsed.name or nil
end

local function set_default_sink(sink_name)
	if not sink_name or sink_name == "" then
		return
	end
	local md = find_default_metadata()
	if not md then
		return
	end
	md:set(0, "default.configured.audio.sink", "Spa:String:JSON", Json.Object({ name = sink_name }):to_string())
end

local function is_onboard_device(card)
	return card
		and tonumber(card["device.vendor.id"]) == tonumber(config.onboardUsb["device.vendor.id"])
		and tonumber(card["device.product.id"]) == tonumber(config.onboardUsb["device.product.id"])
end

local function is_external_sink(node)
	local props = node and node.properties
	if not props then
		return false
	end
	local name = props["node.name"]
	if not name or name == "" then
		return false
	end
	if name == onboard_sink_name or name:match("^apos%.") then
		return false
	end
	if props["node.virtual"] == "true" then
		return false
	end
	local dev_id = tonumber(props["device.id"])
	local dev = dev_id and devices:lookup({ Constraint({ "bound-id", "=", dev_id, type = "gobject" }) })
	if dev and is_onboard_device(dev.properties) then
		return false
	end
	if name:match("^bluez_output%.") then
		return true
	end
	local bus = props["device.bus"]
	if bus == "usb" or name:match("^alsa_output%.usb%-") then
		return true
	end
	return false
end

local function contains_any(haystack, needles)
	if not haystack or haystack == "" then
		return false
	end
	for _, needle in ipairs(needles) do
		if haystack:find(needle, 1, true) then
			return true
		end
	end
	return false
end

local comms_bins = {
	"discord",
	"vesktop",
	"webcord",
	"zoom",
	"teams",
	"slack",
	"telegram",
	"signal",
	"mumble",
	"teamspeak",
	"element",
}
local game_bins = {
	"steam_app",
	"gamescope",
	"wine",
	"proton",
	"lutris",
	"heroic",
	"retroarch",
	"minecraft",
	"cs2",
	"dota2",
}
local movie_bins = {
	"mpv",
	"vlc",
	"celluloid",
	"haruna",
	"kodi",
	"totem",
	"stremio",
	"jellyfin",
}
local music_bins = {
	"mpd",
	"spotify",
	"ncmpcpp",
	"clementine",
	"elisa",
	"amberol",
	"audacious",
	"rhythmbox",
	"feishin",
	"tidal",
}

local function classify_stream(props, is_input)
	if not props then
		return nil, false
	end
	local nname = (props["node.name"] or ""):lower()
	local mname = (props["media.name"] or ""):lower()
	if nname:match("^apos%.") or nname:match("^effect_") or mname == "pulsesink probe" then
		return nil, false
	end
	local role = (props["media.role"] or ""):lower()
	local app = (props["application.name"] or ""):lower()
	local bin = (props["application.process.binary"] or ""):lower()
	local combined = app .. " " .. bin .. " " .. nname .. " " .. mname

	if role == "communication" or contains_any(combined, comms_bins) then
		return "voice", is_input
	end
	if is_input then
		return nil, false
	end
	if role == "game" or contains_any(combined, game_bins) then
		return "game", false
	end
	if role == "movie" or role == "video" or contains_any(combined, movie_bins) then
		return "movie", false
	end
	if role == "music" or contains_any(combined, music_bins) then
		return "music", false
	end
	return nil, false
end

-- Bypass apos.surround.* for mono/stereo streams unless Always/Upmix surround is enabled.
SimpleEventHook({
	name = "linking/apos-stereo-bypass",
	after = "linking/get-filter-from-target",
	before = "linking/prepare-link",
	interests = { EventInterest({ Constraint({ "event.type", "=", "select-target" }) }) },
	execute = function(event)
		local _, om, stream, props, flags, target = linking:unwrap_select_target_event(event)
		if not target or props["media.class"] ~= "Stream/Output/Audio" then
			return
		end
		local filter = target:get_associated_proxy("node")
		local name = filter and filter.properties["apos.surround.target"]
		if not name or not applied[name] then
			return
		end
		if surround[name] and surround[name].upmix then
			return
		end
		local node = stream:get_associated_proxy("node")
		if not node then
			return
		end
		local stereo = false
		for pod in node:iterate_params("EnumFormat") do
			local format = pod:parse().properties
			local channels = tonumber(format.channels)
			if format.mediaSubtype ~= "raw" or (channels ~= 1 and channels ~= 2) then
				return
			end
			stereo = true
		end
		if not stereo then
			return
		end
		local physical = om:lookup({
			type = "SiLinkable",
			Constraint({ "node.name", "=", name }),
		})
		if physical and linking.canLink(props, physical) then
			flags.can_passthrough = false
			event:set_data("target", physical)
		end
	end,
}):register()

local function endpoint(node)
	local props = node.properties
	local nname = props["node.name"] or ""
	if nname:match("^apos%.") then
		return
	end
	if nname:match("^bluez_output%.") then
		return "bluetooth"
	end
	if not nname:match("^alsa_output%.") then
		return
	end

	local id = tonumber(props["device.id"])
	local device = id and devices:lookup({ Constraint({ "bound-id", "=", id, type = "gobject" }) })
	-- Wait for the parent device when the sink arrives first.
	if id and not device then
		return
	end
	local card = device and device.properties
	local onboard = is_onboard_device(card)
	if not onboard then
		local bus = (card and card["device.bus"]) or props["device.bus"]
		if bus then
			if bus ~= "usb" then
				return
			end
		elseif not nname:match("^alsa_output%.usb%-") then
			return
		end
		local channels = tonumber(props["audio.channels"])
		if channels then
			return channels == 2 and "usb" or nil
		end
		local position = props["audio.position"]
		if position then
			local first, second = position:match("^%s*%[?%s*(%w+)[,%s]+(%w+)%s*%]?%s*$")
			if first and second then
				return ((first == "FL" and second == "FR") or (first == "FR" and second == "FL")) and "usb" or nil
			end
			return
		end
		return nname:match("%.analog%-stereo$") and "usb" or nil
	end

	if nname ~= "" and onboard_sink_name ~= nname then
		onboard_sink_name = nname
		metadata:set(0, "onboard-sink", "Spa:String", nname)
	end

	local pcm = tonumber(props["card.profile.device"])
	for pod in device:iterate_params("Route") do
		local route = utils.parseParam(pod, "Route")
		if route and route.direction == "Output" and (not pcm or route.device == pcm) then
			local rname = (route.name or ""):lower()
			if
				rname:find("headphone", 1, true)
				or rname:find("headset", 1, true)
				or rname:find("lineout", 1, true)
				or rname:find("line-out", 1, true)
			then
				return "aux"
			elseif rname:find("speaker", 1, true) then
				return "speaker"
			end
		end
	end
	return jack_override or jack_route or saved.shared_analog or config.fallback, true
end

local function selection(node)
	local route, shared = endpoint(node)
	if not route then
		return
	end
	local name = node.properties["node.name"]
	local key = route == "bluetooth" and ("bt." .. name) or (route == "usb" and ("usb." .. name) or route)
	if route == "bluetooth" then
		return route, key, "flat", nil, false
	end
	local graphs = route_graphs[route]
	local default = config.default or "dynamic"
	local profile = graphs[saved[key]] and saved[key] or default
	return route, key, profile, graphs, shared == true
end

local function sync_analog_volume(id, route)
	if not route then
		analog_volumes[id] = nil
		return
	end
	if not startup_ready then
		return
	end

	local previous = analog_volumes[id]
	local entry = previous
	if not entry or entry.route ~= route then
		entry = { route = route }
		analog_volumes[id] = entry
	end

	local info = mixer:call("get-volume", id)
	local volume = info and info.volume
	if not volume then
		return
	end

	local key = "volume." .. route
	if not entry.initialized then
		-- The mixer uses linear gain. The desktop displays its cube root.
		local target = tonumber(saved[key])
		if not target then
			if route == "aux" then
				target = 0.15 ^ 3
			else
				target = previous and 0.40 ^ 3 or volume
			end
		end

		entry.initialized = true
		local needs_restore = math.abs(volume - target) > 1e-6
		if needs_restore or (previous and previous.target) then
			if mixer:call("set-volume", id, target + 0.0) and needs_restore then
				entry.target = target
				return
			end
		end
	end

	-- A route change requests an asynchronous mixer update. Only remember the
	-- new route's volume once that update arrives.
	if entry.target then
		if math.abs(volume - entry.target) > 1e-6 then
			return
		end
		entry.target = nil
	end
	local remembered = tonumber(saved[key])
	if not remembered or math.abs(volume - remembered) > 1e-6 then
		saved[key] = tostring(volume)
		state:save_after_timeout(saved)
	end
end

local function valid_overdrive(value)
	return value == "off" or value == "25" or value == "50"
end

local function valid_autoeq(value)
	if value == "off" then
		return true
	end
	if value == "harman" or value == "iem" or value == "clarity" then
		return true
	end
	return value == "custom" and enhancer_graphs["autoeq_custom"] ~= nil
end

local function valid_loudness(value)
	return value == "off" or value == "contour" or value == "night"
end

local function valid_surround_mode(value)
	return value == "auto" or value == "on" or value == "off"
end

local function valid_surround_stage(value)
	if value == "studio" or value == "cinema" then
		return true
	end
	return value == "hesuvi" and surround_graphs.hesuvi ~= nil
end

local function valid_mic_denoise(value)
	return value == "off" or value == "deepfilter" or value == "rnnoise"
end

local function compute_contour_db(sink_node)
	if not sink_node then
		return -12.0
	end
	for pod in sink_node:iterate_params("Props") do
		local ok, props = pcall(function()
			return utils.parseParam(pod, "Props")
		end)
		local vols = ok and props and props.channelVolumes
		if type(vols) == "table" and #vols > 0 then
			local sum = 0
			for _, v in ipairs(vols) do
				sum = sum + (tonumber(v) or 0)
			end
			local avg = math.max(sum / #vols, 1e-4)
			local db = 20.0 * math.log(avg) / math.log(10)
			return math.max(-28.0, math.min(0.0, db * 1.15))
		end
	end
	return -12.0
end

local function sync_loudness_level(sink_node)
	local name = sink_node and sink_node.properties["node.name"]
	if not name then
		return
	end
	local filter_name = "apos.loudness." .. name
	local loud_node = loudness_nodes[name]
		or loudness_om:lookup({ Constraint({ "node.name", "=", filter_name, type = "pw" }) })
		or nodes:lookup({ Constraint({ "node.name", "=", filter_name, type = "pw" }) })
	if not loud_node then
		return
	end
	loudness_nodes[name] = loud_node
	local ref_db = compute_contour_db(sink_node)
	local rounded = math.floor(ref_db + 0.5)
	if loudness_ref_db[name] == rounded then
		return
	end
	local ok, err = pcall(function()
		loud_node:set_params(
			"Props",
			Pod.Object({
				"Spa:Pod:Object:Param:Props",
				"Props",
				params = Pod.Struct({
					"loud:volume",
					Pod.Float(ref_db),
				}),
			})
		)
	end)
	if not ok then
		log:warning("Failed to update dynamic loudness volume for " .. name .. ": " .. tostring(err))
		return
	end
	loudness_ref_db[name] = rounded
	local info = applied[name]
	if info then
		metadata:set(
			0,
			"active." .. name,
			"Spa:String:JSON",
			Json.Object({
				route = info.route,
				profile = info.profile,
				base_profile = info.base_profile,
				auto_profile = info.auto_profile,
				auto_reason = info.auto_reason or "",
				overdrive = info.overdrive,
				crossfeed = info.crossfeed,
				autoeq = info.autoeq,
				loudness = info.loudness,
				loudness_db = rounded,
				surround_mode = info.surround_mode,
				surround_stage = info.surround_stage,
				shared = info.shared,
				surround = surround[name] ~= nil,
			}):to_string()
		)
	end
end

local function unload_loudness(name)
	local loaded = loudness_mods[name]
	if loaded then
		loaded:unload()
		loudness_mods[name] = nil
	end
	loudness_nodes[name] = nil
	loudness_ref_db[name] = nil
end

local function configure_loudness(sink_node, name, mode)
	if mode ~= "contour" or not enhancer_graphs["loudness_contour"] then
		unload_loudness(name)
		return
	end
	if loudness_mods[name] then
		sync_loudness_level(sink_node)
		return
	end
	local filter_name = "apos.loudness." .. name
	local arguments = Json.Object({
		["node.description"] = "Dynamic Loudness EQ",
		["filter.graph"] = Json.Raw(enhancer_graphs["loudness_contour"]),
		["capture.props"] = Json.Object({
			["node.name"] = filter_name,
			["media.class"] = "Audio/Sink",
			["audio.position"] = Json.Array({ "FL", "FR" }),
			["filter.smart"] = true,
			["filter.smart.name"] = filter_name,
			["filter.smart.after"] = Json.Array({ "apos.surround." .. name }),
			["filter.smart.target"] = Json.Object({ ["node.name"] = name }),
		}),
		["playback.props"] = Json.Object({
			["node.name"] = filter_name .. ".playback",
			["audio.position"] = Json.Array({ "FL", "FR" }),
			["node.passive"] = true,
			["stream.dont-remix"] = true,
		}),
	})
	local ok, mod = pcall(LocalModule, "libpipewire-module-filter-chain", arguments:to_string(), {})
	if not ok or not mod then
		log:warning("Could not load dynamic loudness for " .. name .. ": " .. tostring(mod))
		return
	end
	loudness_mods[name] = mod
end

local function unload_surround(name)
	local loaded = surround[name]
	if loaded then
		loaded.module:unload()
		surround[name] = nil
	end
end

local function configure_surround(name, route, profile, mode, stage)
	local wants_by_profile = profile == "dynamic" or profile == "movie" or profile == "game"
	local active = mode == "on" or (mode == "auto" and wants_by_profile)
	if not active then
		unload_surround(name)
		return false
	end

	local graph_key = route == "speaker" and "speaker"
		or (stage == "hesuvi" and surround_graphs.hesuvi and "hesuvi")
		or (stage == "cinema" and surround_graphs.headphone_cinema and "headphone_cinema")
		or "headphone"
	if not surround_graphs[graph_key] then
		unload_surround(name)
		return false
	end

	local upmix = mode == "on"
	local loaded = surround[name]
	if loaded and loaded.graph_key == graph_key and loaded.upmix == upmix then
		return true
	end
	unload_surround(name)

	local filter_name = "apos.surround." .. name
	local arguments = Json.Object({
		["node.description"] = "Surround playback",
		["filter.graph"] = Json.Raw(surround_graphs[graph_key]),
		["capture.props"] = Json.Object({
			["node.name"] = filter_name,
			["media.class"] = "Audio/Sink",
			["apos.surround.target"] = name,
			["audio.position"] = Json.Array(config.surroundChannels),
			["channelmix.upmix"] = upmix,
			["filter.smart"] = true,
			["filter.smart.name"] = filter_name,
			["filter.smart.target"] = Json.Object({ ["node.name"] = name }),
		}),
		["playback.props"] = Json.Object({
			["node.name"] = filter_name .. ".playback",
			["apos.surround.target"] = name,
			["audio.position"] = Json.Array({ "FL", "FR" }),
			["node.passive"] = true,
			["node.dont-fallback"] = true,
			["node.linger"] = true,
			["stream.dont-remix"] = true,
		}),
	})
	local ok, module = pcall(LocalModule, "libpipewire-module-filter-chain", arguments:to_string(), {})
	if not ok or not module then
		log:warning("Could not load surround playback for " .. name .. ": " .. tostring(module))
		return false
	end
	surround[name] = { graph_key = graph_key, upmix = upmix, module = module }
	return true
end

local function graphs_equal(a, b)
	if not a or not b or #a ~= #b then
		return false
	end
	for i = 1, #a do
		if a[i] ~= b[i] then
			return false
		end
	end
	return true
end

local function is_auto_profile_enabled()
	return saved.auto_profile ~= "off"
end

local function apply_mic_sidetone()
	local want = saved.mic_sidetone == "on"
	local def = current_default_sink() or onboard_sink_name
	local route = def and applied[def] and applied[def].route or nil
	-- Block speaker sidetone automatically so microphones never trigger speaker feedback howl.
	local safe_sink = (want and def and route and route ~= "speaker") and def or nil

	if not safe_sink or not enhancer_graphs["sidetone"] then
		if sidetone_mod then
			sidetone_mod:unload()
			sidetone_mod = nil
			sidetone_target = nil
		end
		return
	end
	if sidetone_mod and sidetone_target == safe_sink then
		return
	end
	if sidetone_mod then
		sidetone_mod:unload()
		sidetone_mod = nil
		sidetone_target = nil
	end
	local arguments = Json.Object({
		["node.description"] = "Mic Sidetone",
		["filter.graph"] = Json.Raw(enhancer_graphs["sidetone"]),
		["audio.rate"] = 48000,
		["audio.channels"] = 1,
		["audio.position"] = Json.Array({ "MONO" }),
		["capture.props"] = Json.Object({
			["node.name"] = "apos.mic.sidetone.in",
			["node.passive"] = true,
		}),
		["playback.props"] = Json.Object({
			["node.name"] = "apos.mic.sidetone.out",
			["node.description"] = "Mic Sidetone",
			["target.object"] = safe_sink,
			["node.passive"] = true,
			["stream.dont-remix"] = false,
		}),
	})
	local ok, mod = pcall(LocalModule, "libpipewire-module-filter-chain", arguments:to_string(), {})
	if ok and mod then
		sidetone_mod = mod
		sidetone_target = safe_sink
	else
		log:warning("Could not load mic sidetone: " .. tostring(mod))
	end
end

local function apply(node)
	local route, state_key, base_profile, graphs, shared = selection(node)
	sync_analog_volume(node["bound-id"], shared and route or nil)
	if not route then
		return
	end
	local name = node.properties["node.name"]
	local previous = applied[name]
	local auto_on = is_auto_profile_enabled()

	local profile = base_profile
	local auto_reason
	if
		route ~= "bluetooth"
		and auto_on
		and active_auto_rule
		and graphs[active_auto_rule]
		and manual_override[state_key] ~= active_auto_rule
	then
		profile = active_auto_rule
		auto_reason = active_auto_rule
	end

	local overdrive_key = "overdrive." .. state_key
	local overdrive = valid_overdrive(saved[overdrive_key]) and saved[overdrive_key] or "off"

	local headphone_like = route ~= "speaker"
	local crossfeed = headphone_like and saved["crossfeed." .. state_key] == "on"
	local raw_autoeq = saved["autoeq." .. state_key]
	local autoeq = headphone_like and valid_autoeq(raw_autoeq) and raw_autoeq or "off"
	local raw_loud = saved["loudness." .. state_key]
	local loudness = valid_loudness(raw_loud) and raw_loud or "off"
	local raw_surr = saved["surround." .. state_key]
	local surround_mode = valid_surround_mode(raw_surr) and raw_surr or "auto"
	local raw_stage = saved.surround_stage
	local surround_stage = valid_surround_stage(raw_stage) and raw_stage or "studio"

	local graph_list = {}
	if route == "bluetooth" then
		local bt_base = enhancer_graphs["bt_" .. overdrive] or enhancer_graphs["bt_off"]
		if not bt_base then
			return
		end
		graph_list[1] = bt_base
	else
		local graph_key = overdrive ~= "off" and graphs[profile .. ":" .. overdrive] and (profile .. ":" .. overdrive)
			or profile
		local base = graphs[graph_key]
		if type(base) ~= "table" then
			return
		end
		for i = 1, #base do
			graph_list[#graph_list + 1] = base[i]
		end
	end

	-- Higher slot numbers run first (before slot 64's Dolby EQ + safety limiter).
	if autoeq ~= "off" and enhancer_graphs["autoeq_" .. autoeq] then
		graph_list[#graph_list + 1] = enhancer_graphs["autoeq_" .. autoeq]
	end
	if crossfeed and enhancer_graphs["crossfeed"] then
		graph_list[#graph_list + 1] = enhancer_graphs["crossfeed"]
	end
	if loudness == "night" and enhancer_graphs["loudness_night"] then
		graph_list[#graph_list + 1] = enhancer_graphs["loudness_night"]
	end

	local surr_changed = not previous
		or previous.route ~= route
		or previous.profile ~= profile
		or previous.surround_mode ~= surround_mode
		or previous.surround_stage ~= surround_stage
	local loud_changed = not previous or previous.loudness ~= loudness
	local graphs_changed = not previous or not graphs_equal(previous.graphs, graph_list)

	if surr_changed then
		configure_surround(name, route, profile, surround_mode, surround_stage)
	end
	if loud_changed then
		configure_loudness(node, name, loudness)
	end

	if graphs_changed then
		for index = 1, math.max(#graph_list, previous and #previous.graphs or clear_slots) do
			if not previous or previous.graphs[index] ~= graph_list[index] then
				node:set_params(
					"Props",
					Pod.Object({
						"Spa:Pod:Object:Param:Props",
						"Props",
						params = Pod.Struct({
							"audioconvert.filter-graph." .. (first_slot + index - 1),
							graph_list[index] or Pod.None(),
						}),
					})
				)
			end
		end
	end

	local changed = graphs_changed
		or surr_changed
		or loud_changed
		or previous.overdrive ~= overdrive
		or previous.crossfeed ~= crossfeed
		or previous.autoeq ~= autoeq
		or previous.base_profile ~= base_profile
		or previous.auto_profile ~= auto_on
		or previous.auto_reason ~= auto_reason
	if changed or previous.shared ~= shared then
		applied[name] = {
			route = route,
			profile = profile,
			base_profile = base_profile,
			auto_profile = auto_on,
			auto_reason = auto_reason,
			overdrive = overdrive,
			crossfeed = crossfeed,
			autoeq = autoeq,
			loudness = loudness,
			surround_mode = surround_mode,
			surround_stage = surround_stage,
			graphs = graph_list,
			shared = shared,
		}
		metadata:set(
			0,
			"active." .. name,
			"Spa:String:JSON",
			Json.Object({
				route = route,
				profile = profile,
				base_profile = base_profile,
				auto_profile = auto_on,
				auto_reason = auto_reason or "",
				overdrive = overdrive,
				crossfeed = crossfeed,
				autoeq = autoeq,
				loudness = loudness,
				loudness_db = loudness_ref_db[name] or math.floor(compute_contour_db(node) + 0.5),
				surround_mode = surround_mode,
				surround_stage = surround_stage,
				shared = shared,
				surround = surround[name] ~= nil,
			}):to_string()
		)
	end
	apply_mic_sidetone()
end

local function unload_mic_modules()
	if mic_studio_mod then
		mic_studio_mod:unload()
		mic_studio_mod = nil
	end
	if mic_aec_mod then
		mic_aec_mod:unload()
		mic_aec_mod = nil
	end
	current_mic_aec = false
	current_mic_studio_key = nil
end

local function publish_mic_metadata(denoise, voice, aec, sidetone, auto_engaged)
	metadata:set(
		0,
		"mic",
		"Spa:String:JSON",
		Json.Object({
			denoise = denoise,
			voice = voice,
			aec = aec,
			sidetone = sidetone,
			auto_active = auto_engaged,
		}):to_string()
	)
end

local function apply_mic_dsp()
	local saved_denoise = valid_mic_denoise(saved.mic_denoise) and saved.mic_denoise or "off"
	local saved_voice = saved.mic_voice == "on"
	local aec = saved.mic_aec == "on"
	local sidetone = saved.mic_sidetone == "on"
	local call_boost = is_auto_profile_enabled() and auto_call_active and saved_denoise == "off" and not saved_voice

	local denoise = call_boost and "deepfilter" or saved_denoise
	local voice = call_boost or saved_voice

	local studio_key
	if denoise ~= "off" and voice then
		studio_key = denoise .. "_voice"
	elseif denoise ~= "off" then
		studio_key = denoise
	elseif voice then
		studio_key = "voice"
	end

	if current_mic_aec == aec and current_mic_studio_key == studio_key then
		publish_mic_metadata(denoise, voice, aec, sidetone, call_boost)
		apply_mic_sidetone()
		return
	end

	unload_mic_modules()

	local active_aec = false
	if aec then
		local aec_args = Json.Object({
			["library.name"] = "aec/libspa-aec-webrtc",
			["aec.args"] = Json.Object({
				["webrtc.gain_control"] = false,
				["webrtc.noise_suppression"] = (denoise == "off"),
				["webrtc.high_pass_filter"] = (studio_key == nil),
				["webrtc.mobile_mode"] = false,
			}),
			["source.props"] = Json.Object({
				["node.name"] = "apos.mic.aec",
				["node.description"] = "Echo Cancelled Microphone",
				["node.passive"] = true,
				["filter.smart"] = true,
				["filter.smart.name"] = "apos-aec-mic",
			}),
			["sink.props"] = Json.Object({
				["node.name"] = "apos.aec.sink",
				["node.description"] = "Echo Reference",
				["node.passive"] = true,
				["filter.smart"] = true,
				["filter.smart.name"] = "apos-aec-ref",
			}),
			["capture.props"] = Json.Object({
				["node.passive"] = true,
			}),
			["playback.props"] = Json.Object({
				["node.passive"] = true,
			}),
		})
		local ok, mod = pcall(LocalModule, "libpipewire-module-echo-cancel", aec_args:to_string(), {})
		if ok and mod then
			mic_aec_mod = mod
			active_aec = true
		else
			log:warning("Could not load WebRTC AEC module: " .. tostring(mod))
		end
	end

	local active_studio_key
	if studio_key and mic_graphs[studio_key] then
		local playback_props = {
			["node.name"] = "apos.mic.studio",
			["node.description"] = "Studio Microphone",
			["media.class"] = "Audio/Source",
			["filter.smart"] = true,
			["filter.smart.name"] = "apos-studio-mic",
		}
		if active_aec then
			playback_props["filter.smart.after"] = Json.Array({ "apos-aec-mic" })
		end
		local studio_args = Json.Object({
			["node.description"] = "Studio Microphone",
			["filter.graph"] = Json.Raw(mic_graphs[studio_key]),
			["audio.rate"] = 48000,
			["audio.channels"] = 1,
			["audio.position"] = Json.Array({ "MONO" }),
			["capture.props"] = Json.Object({
				["node.name"] = "apos.mic.studio.capture",
				["node.passive"] = true,
			}),
			["playback.props"] = Json.Object(playback_props),
		})
		local ok, mod = pcall(LocalModule, "libpipewire-module-filter-chain", studio_args:to_string(), {})
		if ok and mod then
			mic_studio_mod = mod
			active_studio_key = studio_key
		else
			log:warning("Could not load Studio Mic filter-chain (" .. studio_key .. "): " .. tostring(mod))
		end
	end

	current_mic_aec = active_aec
	current_mic_studio_key = active_studio_key
	publish_mic_metadata(
		active_studio_key and denoise or "off",
		active_studio_key and voice or false,
		active_aec,
		sidetone,
		call_boost
	)
	apply_mic_sidetone()
end

local auto_priority = {
	voice = 4,
	game = 3,
	movie = 2,
	music = 1,
}

local function evaluate_auto_streams()
	local best_rule
	local best_prio = 0
	local call_active = false

	for stream in capture_streams:iterate() do
		local rule, is_call = classify_stream(stream.properties, true)
		if is_call then
			call_active = true
		end
		if rule and auto_priority[rule] > best_prio then
			best_rule = rule
			best_prio = auto_priority[rule]
		end
	end

	for stream in playback_streams:iterate() do
		local rule = classify_stream(stream.properties, false)
		if rule and auto_priority[rule] > best_prio then
			best_rule = rule
			best_prio = auto_priority[rule]
		end
	end

	local rule_changed = best_rule ~= active_auto_rule
	local call_changed = call_active ~= auto_call_active
	if not rule_changed and not call_changed then
		return
	end
	if rule_changed then
		if not best_rule then
			manual_override = {}
		else
			for k, overridden_rule in pairs(manual_override) do
				if overridden_rule ~= best_rule then
					manual_override[k] = nil
				end
			end
		end
		active_auto_rule = best_rule
		for node in nodes:iterate() do
			apply(node)
		end
	end
	if call_changed then
		auto_call_active = call_active
		apply_mic_dsp()
	end
end

metadata:connect("changed", function(_, subject, key, _, value)
	if subject ~= 0 or not key or not value then
		return
	end
	if key == "jack-route" and config.cmediaJackEnabled then
		local sensed = (value == "speaker" or value == "aux") and value or nil
		if jack_route ~= sensed then
			local previous = jack_route
			jack_route = sensed
			jack_override = nil
			for node in nodes:iterate() do
				apply(node)
			end
			if sensed == "aux" and previous ~= "aux" and onboard_sink_name then
				set_default_sink(onboard_sink_name)
			end
		end
		return
	end

	local kind, name = key:match("^request%-(%w+)%.(.+)$")
	if not name then
		return
	end
	if kind == "mic" then
		local mkind, mval = value:match("^([^:]+):(.+)$")
		if mkind == "denoise" and valid_mic_denoise(mval) then
			saved.mic_denoise = mval ~= "off" and mval or nil
			state:save_after_timeout(saved)
			apply_mic_dsp()
		elseif mkind == "voice" and (mval == "on" or mval == "off") then
			saved.mic_voice = mval == "on" and "on" or nil
			state:save_after_timeout(saved)
			apply_mic_dsp()
		elseif mkind == "aec" and (mval == "on" or mval == "off") then
			saved.mic_aec = mval == "on" and "on" or nil
			state:save_after_timeout(saved)
			apply_mic_dsp()
		elseif mkind == "sidetone" and (mval == "on" or mval == "off") then
			saved.mic_sidetone = mval == "on" and "on" or nil
			state:save_after_timeout(saved)
			apply_mic_dsp()
		end
		metadata:set(0, key, nil, nil)
		return
	end

	if kind ~= "profile" and kind ~= "route" and kind ~= "overdrive" and kind ~= "enhancer" then
		return
	end
	local node = nodes:lookup({ Constraint({ "node.name", "=", name }) })
	if node then
		local route, state_key, _, graphs, shared = selection(node)
		if kind == "profile" and route and graphs then
			local requested_route, requested_profile = value:match("^(%w+):(%w+)$")
			if route == requested_route and requested_profile and graphs[requested_profile] then
				saved[state_key] = requested_profile
				if is_auto_profile_enabled() and active_auto_rule and requested_profile ~= active_auto_rule then
					manual_override[state_key] = active_auto_rule
				else
					manual_override[state_key] = nil
				end
				state:save_after_timeout(saved)
				apply(node)
			end
		elseif kind == "route" and shared and (value == "speaker" or value == "aux") then
			if jack_route then
				jack_override = value
			end
			saved.shared_analog = value
			state:save_after_timeout(saved)
			apply(node)
			set_default_sink(name)
		elseif kind == "overdrive" and route and valid_overdrive(value) then
			saved["overdrive." .. state_key] = value ~= "off" and value or nil
			state:save_after_timeout(saved)
			apply(node)
		elseif kind == "enhancer" and route then
			local ekind, eval = value:match("^([^:]+):(.+)$")
			if ekind == "crossfeed" and (eval == "on" or eval == "off") then
				saved["crossfeed." .. state_key] = eval == "on" and "on" or nil
			elseif ekind == "autoeq" and valid_autoeq(eval) then
				saved["autoeq." .. state_key] = eval ~= "off" and eval or nil
			elseif ekind == "loudness" and valid_loudness(eval) then
				saved["loudness." .. state_key] = eval ~= "off" and eval or nil
			elseif ekind == "surround" and valid_surround_mode(eval) then
				saved["surround." .. state_key] = eval ~= "auto" and eval or nil
			elseif ekind == "stage" and valid_surround_stage(eval) then
				saved.surround_stage = eval ~= "studio" and eval or nil
			elseif ekind == "auto" and (eval == "on" or eval == "off") then
				saved.auto_profile = eval == "off" and "off" or nil
				manual_override = {}
			end
			state:save_after_timeout(saved)
			apply(node)
			apply_mic_dsp()
		end
	end
	-- Ensure repeated requests still emit change events.
	metadata:set(0, key, nil, nil)
end)

nodes:connect("object-added", function(_, node)
	local name = node.properties["node.name"]
	if name and not watched_props[name] then
		watched_props[name] = true
		node:connect("params-changed", function(_, id)
			if id == "Props" then
				sync_loudness_level(node)
			end
		end)
	end
	apply(node)
end)

nodes:connect("object-removed", function(_, node)
	local name = node.properties["node.name"]
	if name then
		analog_volumes[node["bound-id"]] = nil
		unload_loudness(name)
		unload_surround(name)
		applied[name] = nil
		watched_props[name] = nil
		metadata:set(0, "active." .. name, nil, nil)
		if onboard_sink_name == name then
			onboard_sink_name = nil
		end
	end
end)

mixer:connect("changed", function(_, id)
	local entry = analog_volumes[id]
	if entry then
		sync_analog_volume(id, entry.route)
	end
end)

loudness_om:connect("object-added", function(_, lnode)
	local lname = lnode.properties["node.name"] or ""
	local target_name = lname:match("^apos%.loudness%.(.+)$")
	if not target_name or target_name:match("%.playback$") then
		return
	end
	loudness_nodes[target_name] = lnode
	local sink_node = nodes:lookup({ Constraint({ "node.name", "=", target_name, type = "pw" }) })
	if sink_node then
		sync_loudness_level(sink_node)
	end
end)

loudness_om:connect("object-removed", function(_, lnode)
	local lname = lnode.properties["node.name"] or ""
	local target_name = lname:match("^apos%.loudness%.(.+)$")
	if target_name and loudness_nodes[target_name] == lnode then
		loudness_nodes[target_name] = nil
		loudness_ref_db[target_name] = nil
	end
end)

SimpleEventHook({
	name = "apos/sync-loudness-volume",
	interests = {
		EventInterest({
			Constraint({ "event.type", "=", "node-params-changed" }),
			Constraint({ "event.subject.param-id", "=", "Props" }),
			Constraint({ "media.class", "=", "Audio/Sink" }),
		}),
	},
	execute = function(event)
		local subj = event:get_subject()
		if subj and applied[subj.properties["node.name"]] then
			sync_loudness_level(subj)
		end
	end,
}):register()

playback_streams:connect("object-added", evaluate_auto_streams)
playback_streams:connect("object-removed", evaluate_auto_streams)
capture_streams:connect("object-added", evaluate_auto_streams)
capture_streams:connect("object-removed", evaluate_auto_streams)

all_sinks:connect("object-added", function(_, node)
	if not startup_ready then
		return
	end
	if is_external_sink(node) then
		local name = node.properties["node.name"]
		log:info("Auto-switching default sink to external device: " .. name)
		set_default_sink(name)
	end
	apply_mic_sidetone()
end)

all_sinks:connect("object-removed", function(_, node)
	if not startup_ready then
		return
	end
	if is_external_sink(node) then
		local name = node.properties["node.name"]
		local def = current_default_sink()
		if (not def or def == name) and onboard_sink_name then
			log:info("External sink removed (" .. name .. "); restoring onboard sink: " .. onboard_sink_name)
			set_default_sink(onboard_sink_name)
		end
	end
	apply_mic_sidetone()
end)

local function update_device(device)
	for node in nodes:iterate() do
		if tonumber(node.properties["device.id"]) == device["bound-id"] then
			apply(node)
		end
	end
end

devices:connect("object-added", function(_, device)
	device:connect("params-changed", function(_, id)
		if id == "Route" then
			update_device(device)
		end
	end)
	update_device(device)
end)

Script.async_activation = true
metadata:activate(Features.ALL, function(_, error)
	if error then
		Script:finish_activation_with_error(tostring(error))
		return
	end
	local choices = {}
	for _, choice in ipairs(config.choices) do
		choices[#choices + 1] = Json.Object(choice)
	end
	metadata:set(0, "choices", "Spa:String:JSON", Json.Array(choices):to_string())

	local autoeq_list = {
		{ id = "off", label = "Off" },
		{ id = "harman", label = "Harman" },
		{ id = "iem", label = "IEM" },
		{ id = "clarity", label = "Clarity" },
	}
	if config.hasCustomAutoEq then
		autoeq_list[#autoeq_list + 1] = { id = "custom", label = "Custom" }
	end
	local stage_list = {
		{ id = "studio", label = "Studio" },
		{ id = "cinema", label = "Cinema" },
	}
	if config.hasHesuvi then
		stage_list[#stage_list + 1] = { id = "hesuvi", label = "HeSuVi" }
	end
	local eq_objs = {}
	for _, item in ipairs(autoeq_list) do
		eq_objs[#eq_objs + 1] = Json.Object(item)
	end
	local st_objs = {}
	for _, item in ipairs(stage_list) do
		st_objs[#st_objs + 1] = Json.Object(item)
	end
	metadata:set(
		0,
		"enhancer-choices",
		"Spa:String:JSON",
		Json.Object({
			autoeq = Json.Array(eq_objs),
			stage = Json.Array(st_objs),
		}):to_string()
	)

	default_metadata_om:activate()
	devices:activate()
	nodes:activate()
	loudness_om:activate()
	all_sinks:activate()
	playback_streams:activate()
	capture_streams:activate()
	apply_mic_dsp()
	evaluate_auto_streams()
	Core.timeout_add(1500, function()
		startup_ready = true
		for node in nodes:iterate() do
			local route, shared = endpoint(node)
			sync_analog_volume(node["bound-id"], shared and route or nil)
		end
		return false
	end)
	Script:finish_activation()
end)
