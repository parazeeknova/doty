local utils = require ("common-utils")
local config = Conf.get_section_as_json ("doty.audio.config", Json.Object {}):parse ()
local speaker = Conf.get_section_as_json ("doty.audio.speaker", Json.Object {}):parse (1)
local headphone = Conf.get_section_as_json ("doty.audio.headphone", Json.Object {}):parse (1)
local virtual_headphone = Conf.get_section_as_json ("doty.audio.headphone-virtual", Json.Object {}):parse (1)
local surround_graphs = Conf.get_section_as_json ("doty.audio.surround", Json.Object {}):parse (1)
local state = State ("doty-audio-profiles")
local saved = state:load ()
local metadata = ImplMetadata ("doty-audio")
local applied = {}
local surround = {}
local log = Log.open_topic ("doty-audio")
local first_slot = 64 -- Leave low graph orders available to WirePlumber's standard rules.
local slots = 6

local nodes = ObjectManager {
  Interest {
    type = "node",
    Constraint { "media.class", "=", "Audio/Sink" },
    Constraint { "library.name", "=", "audioconvert/libspa-audioconvert", type = "pw" },
    Constraint { "node.name", "#", "alsa_output.usb-*" },
  },
}
local devices = ObjectManager { Interest { type = "device" } }

local function endpoint (node)
  local props = node.properties
  if props["node.name"] ~= config.onboard then
    -- USB Audio Class playback has no reliable connector/headphone flag.
    -- Offer the generic headphone profiles on stereo USB sinks, initially Off.
    local channels = tonumber (props["audio.channels"])
    if channels == 2 or (not channels and props["node.name"]:match ("%.analog%-stereo$")) then
      return "usb"
    end
    return nil
  end
  local id = tonumber (props["device.id"])
  local device = id and devices:lookup { Constraint { "bound-id", "=", id, type = "gobject" } }
  if device then
    local pcm = tonumber (props["card.profile.device"])
    for pod in device:iterate_params ("Route") do
      local route = utils.parseParam (pod, "Route")
      if route and route.direction == "Output" and (not pcm or route.device == pcm) then
        local name = (route.name or ""):lower ()
        if name:find ("headphone", 1, true) or name:find ("headset", 1, true) or
            name:find ("lineout", 1, true) or name:find ("line-out", 1, true) then
          return "aux"
        elseif name:find ("speaker", 1, true) then
          return "speaker"
        end
      end
    end
  end
  return saved.shared_analog or config.fallback, true
end

local function selection (node)
  local route, shared = endpoint (node)
  if not route then return end
  local name = node.properties["node.name"]
  local key = route == "usb" and "usb." .. name or route
  local graphs = route == "speaker" and speaker or headphone
  local default = route == "speaker" and config.default or (route == "aux" and "dynamic" or "off")
  local profile = graphs[saved[key]] and saved[key] or default
  return route, key, profile, graphs, shared == true
end

local function unload_surround (name)
  local loaded = surround[name]
  if loaded then
    loaded.module:unload ()
    surround[name] = nil
  end
end

local function configure_surround (name, kind, profile)
  local enabled = false
  for _, id in ipairs (config.surroundProfiles[kind] or {}) do
    if id == profile then
      enabled = true
      break
    end
  end
  if not enabled or not surround_graphs[kind] then
    unload_surround (name)
    return false
  end
  local loaded = surround[name]
  if loaded and loaded.kind == kind then return true end
  unload_surround (name)

  local filter_name = "doty.surround." .. name
  local arguments = Json.Object {
    ["node.description"] = "Surround playback",
    ["filter.graph"] = Json.Raw (surround_graphs[kind]),
    ["capture.props"] = Json.Object {
      ["node.name"] = filter_name,
      -- Keep the smart filter in the graph and the physical output in Pulse's device list.
      ["media.class"] = "Audio/Sink/Internal",
      ["audio.position"] = Json.Array (config.surroundChannels),
      ["channelmix.upmix"] = false,
      ["filter.smart"] = true,
      ["filter.smart.name"] = filter_name,
      ["filter.smart.target"] = Json.Object { ["node.name"] = name },
    },
    ["playback.props"] = Json.Object {
      ["node.name"] = filter_name .. ".playback",
      ["audio.position"] = Json.Array { "FL", "FR" },
      ["node.passive"] = true,
      ["node.dont-fallback"] = true,
      ["node.linger"] = true,
      ["stream.dont-remix"] = true,
    },
  }
  local ok, module = pcall (LocalModule, "libpipewire-module-filter-chain", arguments:to_string (), {})
  if not ok or not module then
    log:warning ("Could not load surround playback for " .. name .. ": " .. tostring (module))
    return false
  end
  surround[name] = { kind = kind, module = module }
  return true
end

local function apply (node)
  local route, _, profile, graphs, shared = selection (node)
  if not route then return end
  local name = node.properties["node.name"]
  local previous = applied[name]
  local changed = not previous or previous.route ~= route or previous.profile ~= profile
  if changed then
    local kind = route == "speaker" and "speaker" or "headphone"
    if configure_surround (name, kind, profile) and kind == "headphone" then
      graphs = virtual_headphone
    end
    local graph_list = Json.Raw (graphs[profile]):parse (1)
    local params = {}
    for index = 1, math.max (#graph_list, previous and previous.count or slots) do
      params[#params + 1] = "audioconvert.filter-graph." .. (first_slot + index - 1)
      params[#params + 1] = graph_list[index] or Pod.None ()
    end
    node:set_params ("Props", Pod.Object {
      "Spa:Pod:Object:Param:Props", "Props",
      params = Pod.Struct (params),
    })
    applied[name] = { route = route, profile = profile, count = #graph_list }
  end
  if changed or previous.shared ~= shared then
    applied[name].shared = shared
    metadata:set (0, "active." .. name, "Spa:String:JSON",
      Json.Object { route = route, profile = profile, shared = shared, surround = surround[name] ~= nil }:to_string ())
  end
end

metadata:connect ("changed", function (_, subject, key, _, value)
  if subject ~= 0 or not key or not value then return end
  local kind, name = key:match ("^request%-(%w+)%.(.+)$")
  if not name or (kind ~= "profile" and kind ~= "route") then return end
  local node = nodes:lookup { Constraint { "node.name", "=", name } }
  local requested_route, requested_profile = value:match ("^(%w+):(%w+)$")
  if node then
    local route, state_key, _, graphs, shared = selection (node)
    if kind == "profile" and route and route == requested_route and requested_profile and graphs[requested_profile] then
      saved[state_key] = requested_profile
      state:save_after_timeout (saved)
      apply (node)
    elseif kind == "route" and shared and (value == "speaker" or value == "aux") then
      saved.shared_analog = value
      state:save_after_timeout (saved)
      apply (node)
    end
  end
  -- A repeated request (including one after a route change) must generate a signal.
  metadata:set (0, key, nil, nil)
end)

nodes:connect ("object-added", function (_, node) apply (node) end)
nodes:connect ("object-removed", function (_, node)
  local name = node.properties["node.name"]
  if name then
    unload_surround (name)
    applied[name] = nil
    metadata:set (0, "active." .. name, nil, nil)
  end
end)

local function update_device (device)
  for node in nodes:iterate () do
    if tonumber (node.properties["device.id"]) == device["bound-id"] then apply (node) end
  end
end
devices:connect ("object-added", function (_, device)
  device:connect ("params-changed", function (_, id)
    if id == "Route" then update_device (device) end
  end)
  update_device (device)
end)

Script.async_activation = true
metadata:activate (Features.ALL, function (_, error)
  if error then
    Script:finish_activation_with_error (tostring (error))
    return
  end
  local choices = {}
  for _, choice in ipairs (config.choices) do
    choices[#choices + 1] = Json.Object (choice)
  end
  metadata:set (0, "choices", "Spa:String:JSON", Json.Array (choices):to_string ())
  devices:activate ()
  nodes:activate ()
  Script:finish_activation ()
end)
