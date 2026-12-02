local utils = require ("common-utils")
local linking = require ("linking-utils")
local config = Conf.get_section_as_json ("doty.audio.config", Json.Object {}):parse ()
local function load_graphs (route)
  return Conf.get_section_as_json ("doty.audio." .. route, Json.Object {}):parse (1)
end
local route_graphs = {
  speaker = load_graphs ("speaker"),
  aux = load_graphs ("aux"),
  usb = load_graphs ("usb"),
}
local virtual_graphs = {
  aux = load_graphs ("aux-virtual"),
  usb = load_graphs ("usb-virtual"),
}
local surround_graphs = Conf.get_section_as_json ("doty.audio.surround", Json.Object {}):parse (1)
local state = State ("doty-audio-profiles")
local saved = state:load ()
local metadata = ImplMetadata ("doty-audio")
local applied = {}
local surround = {}
local jack_route
local jack_override
local log = Log.open_topic ("doty-audio")
local first_slot = 64 -- Leave low graph orders available to WirePlumber's standard rules.
local slots = 6

-- The calibrated AUX stereo transfer already includes the response of the
-- Windows headphone processing. Keep multichannel inputs on the binaural sink.
SimpleEventHook {
  name = "linking/doty-aux-stereo",
  after = "linking/get-filter-from-target",
  before = "linking/prepare-link",
  interests = { EventInterest { Constraint { "event.type", "=", "select-target" } } },
  execute = function (event)
    local _, om, stream, props, flags, target = linking:unwrap_select_target_event (event)
    if not target or props["media.class"] ~= "Stream/Output/Audio" then return end
    local filter = target:get_associated_proxy ("node")
    local name = filter and filter.properties["doty.surround.target"]
    local active = name and applied[name]
    if not active or active.route ~= "aux" or active.profile ~= "dynamic" or
        not config.calibratedAuxDynamic then return end
    local node = stream:get_associated_proxy ("node")
    if not node then return end
    local stereo = false
    for pod in node:iterate_params ("EnumFormat") do
      local format = pod:parse ().properties
      local channels = tonumber (format.channels)
      if format.mediaSubtype ~= "raw" or (channels ~= 1 and channels ~= 2) then return end
      stereo = true
    end
    if not stereo then return end
    local physical = om:lookup {
      type = "SiLinkable",
      Constraint { "node.name", "=", name },
    }
    if physical and linking.canLink (props, physical) then
      flags.can_passthrough = false
      event:set_data ("target", physical)
    end
  end,
}:register ()

local nodes = ObjectManager {
  Interest {
    type = "node",
    Constraint { "media.class", "=", "Audio/Sink" },
    Constraint { "library.name", "=", "audioconvert/libspa-audioconvert", type = "pw" },
    Constraint { "node.name", "#", "alsa_output.*" },
  },
}
local devices = ObjectManager { Interest { type = "device" } }

local function endpoint (node)
  local props = node.properties
  local id = tonumber (props["device.id"])
  local device = id and devices:lookup { Constraint { "bound-id", "=", id, type = "gobject" } }
  -- Wait for the parent device when the sink arrives first. Otherwise the
  -- onboard codec can briefly pick up the generic USB profile.
  if id and not device then return end
  local card = device and device.properties
  local onboard = card and
      tonumber (card["device.vendor.id"]) == tonumber (config.onboardUsb["device.vendor.id"]) and
      tonumber (card["device.product.id"]) == tonumber (config.onboardUsb["device.product.id"])
  if not onboard then
    local bus = (card and card["device.bus"]) or props["device.bus"]
    if bus then
      if bus ~= "usb" then return end
    elseif not props["node.name"]:match ("^alsa_output%.usb%-") then
      return
    end
    -- USB Audio Class playback has no reliable connector/headphone flag.
    -- Offer the generic headphone profiles on stereo USB sinks, initially Off.
    local channels = tonumber (props["audio.channels"])
    if channels then return channels == 2 and "usb" or nil end
    local position = props["audio.position"]
    if position then
      local first, second = position:match ("^%s*%[?%s*(%w+)[,%s]+(%w+)%s*%]?%s*$")
      if first and second then
        return ((first == "FL" and second == "FR") or (first == "FR" and second == "FL")) and "usb" or nil
      end
      return
    end
    return props["node.name"]:match ("%.analog%-stereo$") and "usb" or nil
  end
  -- An explicit ALSA route takes precedence over the shared-terminal policy.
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
  return jack_override or jack_route or saved.shared_analog or config.fallback, true
end

local function selection (node)
  local route, shared = endpoint (node)
  if not route then return end
  local name = node.properties["node.name"]
  local key = route == "usb" and "usb." .. name or route
  local graphs = route_graphs[route]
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

local function configure_surround (name, kind, profile, custom)
  local enabled = custom and custom.surround
  if not custom then
    for _, id in ipairs (config.surroundProfiles[kind] or {}) do
      if id == profile then
        enabled = true
        break
      end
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
      -- Give Pulse clients a sink index for streams routed through the filter.
      ["media.class"] = "Audio/Sink",
      ["doty.surround.target"] = name,
      ["audio.position"] = Json.Array (config.surroundChannels),
      ["channelmix.upmix"] = false,
      ["filter.smart"] = true,
      ["filter.smart.name"] = filter_name,
      ["filter.smart.target"] = Json.Object { ["node.name"] = name },
    },
    ["playback.props"] = Json.Object {
      ["node.name"] = filter_name .. ".playback",
      ["doty.surround.target"] = name,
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

local function decode_json (value)
  if not value or #value > 1024 then return nil end
  local ok, parsed = pcall (function () return Json.Raw (value):parse () end)
  return ok and type (parsed) == "table" and parsed or nil
end

local function valid_custom (settings)
  if type (settings) ~= "table" or type (settings.gains) ~= "table" or
      #settings.gains ~= #config.equalizerFrequencies or
      type (settings.surround) ~= "boolean" or type (settings.leveler) ~= "boolean" then
    return false
  end
  for index = 1, #config.equalizerFrequencies do
    local gain = settings.gains[index]
    if type (gain) ~= "number" or gain ~= math.floor (gain) or gain < -12 or gain > 12 then
      return false
    end
  end
  return true
end

local function custom_default (factory)
  local gains = {}
  for index = 1, #config.equalizerFrequencies do gains[index] = 0 end
  return { gains = gains, leveler = factory.leveler, surround = factory.surround }
end

local function custom_json (settings)
  return Json.Object {
    gains = Json.Array (settings.gains),
    leveler = settings.leveler,
    surround = settings.surround,
  }
end

local function append_custom (graphs, factory, custom, headphone_binaural, kind)
  graphs[#graphs + 1] = Json.Object {
    nodes = Json.Array { Json.Object {
      type = "lv2", name = "content", plugin = "urn:doty:fx707zm:content",
      control = Json.Object {
        dialogue = factory.dialogue,
        leveling = custom.leveler and factory.leveling or 0,
        spatial = kind == "headphone" and custom.surround and not headphone_binaural and factory.crossfeed or 0,
      },
    } },
    inputs = Json.Array { "content:in_l", "content:in_r" },
    outputs = Json.Array { "content:out_l", "content:out_r" },
  }:to_string ()

  local filters, boost = {}, 0
  for index, frequency in ipairs (config.equalizerFrequencies) do
    local gain = custom.gains[index]
    if gain ~= 0 then
      boost = math.max (boost, gain)
      filters[#filters + 1] = Json.Object { type = "bq_peaking", freq = frequency, q = 1.4142, gain = gain }
    end
  end
  if #filters == 0 then return end

  -- Restore headroom before the user's boosts. The output limiter still
  -- catches overlapping bands and peaks after the factory correction.
  local preamp = 10 ^ (-boost / 20)
  graphs[#graphs + 1] = Json.Object {
    nodes = Json.Array {
      Json.Object { type = "builtin", name = "left", label = "linear", control = Json.Object { Mult = preamp } },
      Json.Object { type = "builtin", name = "right", label = "linear", control = Json.Object { Mult = preamp } },
      Json.Object { type = "builtin", name = "eq", label = "param_eq",
        config = Json.Object { filters = Json.Array (filters) } },
    },
    links = Json.Array {
      Json.Object { output = "left:Out", input = "eq:In 1" },
      Json.Object { output = "right:Out", input = "eq:In 2" },
    },
    inputs = Json.Array { "left:In", "right:In" },
    outputs = Json.Array { "eq:Out 1", "eq:Out 2" },
  }:to_string ()
end

local function apply (node)
  local route, state_key, profile, graphs, shared = selection (node)
  if not route then return end
  local name = node.properties["node.name"]
  local previous = applied[name]
  local kind = route == "speaker" and "speaker" or "headphone"
  local equalizer = config.equalizerDefaults[profile]
  local graph_id = profile
  if equalizer then
    local preset = saved["ieq." .. state_key .. "." .. profile]
    if preset and graphs[profile .. ":" .. preset] then
      equalizer = preset
      graph_id = profile .. ":" .. preset
    end
  end
  local factory = config.custom[kind][profile]
  local stored = factory and saved["custom." .. state_key .. "." .. profile]
  local custom = decode_json (stored)
  local is_customized = valid_custom (custom)
  if factory and not is_customized then custom = custom_default (factory) end
  local changed = not previous or previous.route ~= route or previous.profile ~= profile or
      previous.stored ~= stored or previous.equalizer ~= equalizer
  if changed then
    local binaural = configure_surround (name, kind, profile, custom) and kind == "headphone"
    if binaural then
      graphs = virtual_graphs[route]
    end
    local graph_list = Json.Raw (graphs[graph_id]):parse (1)
    if factory then append_custom (graph_list, factory, custom, binaural, kind) end
    -- PipeWire keeps the replaced graph until the current Props update ends.
    -- Send one slot per update so a WirePlumber-only restart can reapply all
    -- stages even when the existing graphs still occupy the adapter's pool.
    for index = 1, math.max (#graph_list, previous and #previous.graphs or slots) do
      if not previous or previous.graphs[index] ~= graph_list[index] then
        node:set_params ("Props", Pod.Object {
          "Spa:Pod:Object:Param:Props", "Props",
          params = Pod.Struct {
            "audioconvert.filter-graph." .. (first_slot + index - 1),
            graph_list[index] or Pod.None (),
          },
        })
      end
    end
    applied[name] = { route = route, profile = profile, graphs = graph_list, stored = stored, equalizer = equalizer }
  end
  if changed or previous.shared ~= shared then
    applied[name].shared = shared
    local status = { route = route, profile = profile, shared = shared, surround = surround[name] ~= nil }
    status.equalizer = equalizer
    if factory then
      status.custom = custom_json (custom)
      status.customized = is_customized
    end
    metadata:set (0, "active." .. name, "Spa:String:JSON", Json.Object (status):to_string ())
  end
end

metadata:connect ("changed", function (_, subject, key, _, value)
  if subject ~= 0 or not key or not value then return end
  if key == "jack-route" and config.cmediaJackEnabled then
    local sensed = (value == "speaker" or value == "aux") and value or nil
    if jack_route ~= sensed then
      jack_route = sensed
      jack_override = nil
      for node in nodes:iterate () do apply (node) end
    end
    return
  end
  local kind, name = key:match ("^request%-(%w+)%.(.+)$")
  if not name or (kind ~= "profile" and kind ~= "route" and kind ~= "custom" and kind ~= "ieq") then return end
  local node = nodes:lookup { Constraint { "node.name", "=", name } }
  local requested_route, requested_profile = value:match ("^(%w+):(%w+)$")
  if node then
    local route, state_key, profile, graphs, shared = selection (node)
    if kind == "profile" and route and route == requested_route and requested_profile and graphs[requested_profile] then
      saved[state_key] = requested_profile
      state:save_after_timeout (saved)
      apply (node)
    elseif kind == "route" and shared and (value == "speaker" or value == "aux") then
      if jack_route then jack_override = value end
      saved.shared_analog = value
      state:save_after_timeout (saved)
      apply (node)
    elseif kind == "ieq" and route then
      local request = decode_json (value)
      local default = config.equalizerDefaults[profile]
      if default and request and request.route == route and request.profile == profile and
          type (request.preset) == "string" and graphs[profile .. ":" .. request.preset] then
        local setting = "ieq." .. state_key .. "." .. profile
        saved[setting] = request.preset ~= default and request.preset or nil
        state:save_after_timeout (saved)
        apply (node)
      end
    elseif kind == "custom" and route then
      local request = decode_json (value)
      local output = route == "speaker" and "speaker" or "headphone"
      if request and request.route == route and request.profile == profile and config.custom[output][profile] and
          (request.reset == true or valid_custom (request.settings)) then
        local setting = "custom." .. state_key .. "." .. profile
        if request.reset == true then
          saved[setting] = nil
        else
          saved[setting] = custom_json (request.settings):to_string ()
        end
        state:save_after_timeout (saved)
        apply (node)
      end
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
  local equalizers = {}
  for _, choice in ipairs (config.equalizerChoices) do
    equalizers[#equalizers + 1] = Json.Object (choice)
  end
  metadata:set (0, "equalizer-choices", "Spa:String:JSON", Json.Array (equalizers):to_string ())
  metadata:set (0, "equalizer-frequencies", "Spa:String:JSON", Json.Array (config.equalizerFrequencies):to_string ())
  devices:activate ()
  nodes:activate ()
  Script:finish_activation ()
end)
