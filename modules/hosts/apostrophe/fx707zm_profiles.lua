-- luacheck: globals Conf Json State ImplMetadata Log ObjectManager Interest Constraint SimpleEventHook EventInterest LocalModule Pod Script Features Core

local utils = require("common-utils")
local linking = require("linking-utils")

local config = Conf.get_section_as_json("doty.audio.config", Json.Object({})):parse()
local surround_graphs = Conf.get_section_as_json("doty.audio.surround", Json.Object({})):parse(1)

local function load_graphs(section)
	return Conf.get_section_as_json(section, Json.Object({})):parse()
end

local speaker_graphs = load_graphs("doty.audio.speaker")
local headphone_graphs = load_graphs("doty.audio.headphone")
local route_graphs = {
	speaker = speaker_graphs,
	aux = headphone_graphs,
	usb = headphone_graphs,
}

local state = State("doty-audio-profiles")
local saved = state:load()
local metadata = ImplMetadata("doty-audio")
local applied = {}
local surround = {}
local jack_route
local jack_override
local onboard_sink_name
local startup_ready = false
local log = Log.open_topic("doty-audio")
local first_slot = 64
local clear_slots = 6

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

local nodes = ObjectManager({
	Interest({
		type = "node",
		Constraint({ "media.class", "=", "Audio/Sink" }),
		Constraint({ "library.name", "=", "audioconvert/libspa-audioconvert", type = "pw" }),
		Constraint({ "node.name", "#", "alsa_output.*" }),
	}),
})

local devices = ObjectManager({ Interest({ type = "device" }) })

local function find_default_metadata()
	for md in default_metadata_om:iterate() do
		return md
	end
	return nil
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
	if name == onboard_sink_name or name:match("^doty%.surround%.") then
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

-- Bypass doty.surround.* for mono/stereo streams so 2ch audio plays straight
-- through the active endpoint DSP without HRTF insertion loss or latency.
SimpleEventHook({
	name = "linking/doty-stereo-bypass",
	after = "linking/get-filter-from-target",
	before = "linking/prepare-link",
	interests = { EventInterest({ Constraint({ "event.type", "=", "select-target" }) }) },
	execute = function(event)
		local _, om, stream, props, flags, target = linking:unwrap_select_target_event(event)
		if not target or props["media.class"] ~= "Stream/Output/Audio" then
			return
		end
		local filter = target:get_associated_proxy("node")
		local name = filter and filter.properties["doty.surround.target"]
		if not name or not applied[name] then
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
		elseif not props["node.name"]:match("^alsa_output%.usb%-") then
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
		return props["node.name"]:match("%.analog%-stereo$") and "usb" or nil
	end

	local name = props["node.name"]
	if name and onboard_sink_name ~= name then
		onboard_sink_name = name
		metadata:set(0, "onboard-sink", "Spa:String", name)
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
	local key = route == "usb" and "usb." .. name or route
	local graphs = route_graphs[route]
	local default = config.default or "dynamic"
	local profile = graphs[saved[key]] and saved[key] or default
	return route, key, profile, graphs, shared == true
end

local function unload_surround(name)
	local loaded = surround[name]
	if loaded then
		loaded.module:unload()
		surround[name] = nil
	end
end

local function configure_surround(name, kind, profile)
	local wants_surround = profile == "dynamic" or profile == "movie" or profile == "game"
	if not wants_surround or not surround_graphs[kind] then
		unload_surround(name)
		return false
	end
	local loaded = surround[name]
	if loaded and loaded.kind == kind then
		return true
	end
	unload_surround(name)

	local filter_name = "doty.surround." .. name
	local arguments = Json.Object({
		["node.description"] = "Surround playback",
		["filter.graph"] = Json.Raw(surround_graphs[kind]),
		["capture.props"] = Json.Object({
			["node.name"] = filter_name,
			["media.class"] = "Audio/Sink",
			["doty.surround.target"] = name,
			["audio.position"] = Json.Array(config.surroundChannels),
			["channelmix.upmix"] = false,
			["filter.smart"] = true,
			["filter.smart.name"] = filter_name,
			["filter.smart.target"] = Json.Object({ ["node.name"] = name }),
		}),
		["playback.props"] = Json.Object({
			["node.name"] = filter_name .. ".playback",
			["doty.surround.target"] = name,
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
	surround[name] = { kind = kind, module = module }
	return true
end

local function valid_overdrive(value)
	return value == "off" or value == "25" or value == "50"
end

local function apply(node)
	local route, state_key, profile, graphs, shared = selection(node)
	if not route then
		return
	end
	local name = node.properties["node.name"]
	local previous = applied[name]
	local kind = route == "speaker" and "speaker" or "headphone"
	local overdrive_key = "overdrive." .. state_key
	local overdrive = valid_overdrive(saved[overdrive_key]) and saved[overdrive_key] or "off"
	local graph_key = overdrive ~= "off" and graphs[profile .. ":" .. overdrive] and (profile .. ":" .. overdrive)
		or profile
	local graph_list = graphs[graph_key]
	if type(graph_list) ~= "table" then
		return
	end

	local changed = not previous
		or previous.route ~= route
		or previous.profile ~= profile
		or previous.overdrive ~= overdrive
	if changed then
		configure_surround(name, kind, profile)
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
		applied[name] = { route = route, profile = profile, overdrive = overdrive, graphs = graph_list }
	end
	if changed or previous.shared ~= shared then
		applied[name].shared = shared
		metadata:set(
			0,
			"active." .. name,
			"Spa:String:JSON",
			Json.Object({
				route = route,
				profile = profile,
				overdrive = overdrive,
				shared = shared,
				surround = surround[name] ~= nil,
			}):to_string()
		)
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
	if not name or (kind ~= "profile" and kind ~= "route" and kind ~= "overdrive") then
		return
	end
	local node = nodes:lookup({ Constraint({ "node.name", "=", name }) })
	if node then
		local route, state_key, _, graphs, shared = selection(node)
		if kind == "profile" and route then
			local requested_route, requested_profile = value:match("^(%w+):(%w+)$")
			if route == requested_route and requested_profile and graphs[requested_profile] then
				saved[state_key] = requested_profile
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
		end
	end
	-- Ensure repeated requests still emit change events.
	metadata:set(0, key, nil, nil)
end)

nodes:connect("object-added", function(_, node)
	apply(node)
end)
nodes:connect("object-removed", function(_, node)
	local name = node.properties["node.name"]
	if name then
		unload_surround(name)
		applied[name] = nil
		metadata:set(0, "active." .. name, nil, nil)
		if onboard_sink_name == name then
			onboard_sink_name = nil
		end
	end
end)

all_sinks:connect("object-added", function(_, node)
	if not startup_ready then
		return
	end
	if is_external_sink(node) then
		local name = node.properties["node.name"]
		log:info("Auto-switching default sink to external device: " .. name)
		set_default_sink(name)
	end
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
	default_metadata_om:activate()
	devices:activate()
	nodes:activate()
	all_sinks:activate()
	Core.timeout_add(1500, function()
		startup_ready = true
		return false
	end)
	Script:finish_activation()
end)
