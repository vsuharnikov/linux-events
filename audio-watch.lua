#!/usr/bin/wpexec
-- wpexec ./volume-watch.lua

DEVICES = {}

DEVICE_OM = ObjectManager({
  Interest({
    type = "device",
    Constraint { "media.class", "=", "Audio/Device" }
  })
})
NODE_OM = ObjectManager({
  Interest({
    type = "node",
    Constraint({ "media.class", "=", "Audio/Sink" }),
  })
})
METADATA_OM = ObjectManager({
  Interest({
    type = "metadata",
    Constraint { "metadata.name", "=", "default" },
  })
})

local function as_str(x)
  if x == nil then return "<nil>" end
  return tostring(x)
end

local function merge(dst, src)
  for k, v in pairs(src) do
    dst[k] = v
  end
end

local function json_escape(s)
  if s == nil then return "" end
  s = tostring(s)
  s = s:gsub('\\', '\\\\')
       :gsub('"', '\\"')
       :gsub('\b', '\\b')
       :gsub('\f', '\\f')
       :gsub('\n', '\\n')
       :gsub('\r', '\\r')
       :gsub('\t', '\\t')
  -- control chars
  s = s:gsub('[%z\001-\031]', function(c)
    return string.format('\\u%04x', c:byte())
  end)
  return s
end

local function json_bool(v)
  return v and "true" or "false"
end

local function print_device_changes(id)
  local d = DEVICES[id]
  if d.device_added and d.node_added and d.default then
    local s = string.format(
      '{"id":%s,"name":"%s","type":"%s","volume":%s,"mute":%s}',
      json_escape(d.id),
      json_escape(d.name),
      json_escape(d.type),
      d.volume.level,
      json_bool(d.volume.mute)
    )
    print(s)
  end
end

local function node_volume(node)
  for param in node:iterate_params("Props") do
    local props = param:parse().properties

    -- channelVolumes is an array of linear gain values, one per channel.
    -- Example:
    --   1.0   -> 0 dB (no attenuation)
    --   0.125 -> -18 dB
    local channel_volumes = props.channelVolumes
    if channel_volumes == nil or channel_volumes[1] == nil then
      return { level = 0, mute = false }
    end

    -- We take the first channel only (typically left channel).
    -- This assumes channels are balanced.
    local linear_gain = tonumber(channel_volumes[1]) or 0

    -- Apply cubic root to approximate human loudness perception.
    -- perceived_volume ~= gain^(1/3)
    local perceived_volume = linear_gain ^ (1 / 3)

    -- Convert to percentage and round to nearest integer.
    local percent = math.floor(perceived_volume * 100 + 0.5)

    return {
      level = percent,
      mute = not not props.mute,
    }
  end

  error("Something went wrong")
end

DEVICE_OM:connect("object-added", function(_, dev)
  local p = dev.properties

  if p["object.id"] then
    local id = p["object.id"]

    if not DEVICES[id] or not DEVICES[id]["device_added"] then
      DEVICES[id] = DEVICES[id] or {}
      merge(DEVICES[id], {
        id = id,
        type = as_str(p["device.icon-name"]),
        device_added = true
      })

      print_device_changes(id)
    end
  end
end)

NODE_OM:connect("object-added", function(_, node)
  local p = node.properties or {}
  if p["device.id"] then
    local id = p["device.id"]

    if not DEVICES[id] or not DEVICES[id]["node_added"] then
      DEVICES[id] = DEVICES[id] or {}
      merge(DEVICES[id], {
        id = id,
        name = as_str(p["node.nick"] or p["media.name"]),
        node_name = as_str(p["node.name"]),
        default = false,
        volume = node_volume(node),
        node_added = true
      })

      print_device_changes(id)
    end

    node:connect("params-changed", function(_, params)
      if params == "Props" then
        DEVICES[id].volume = node_volume(node)
        print_device_changes(id)
      end
    end)
  end
end)

local function set_default_device(node_name)
  for id, device in pairs(DEVICES) do
    local default = device.node_name == node_name
    device.default = default
    if default then
      print_device_changes(id)
    end
  end
end

local function parse_node_name(value)
  return value:match('"name"%s*:%s*"([^"]+)"') -- it's JSON
end

METADATA_OM:connect("object-added", function(_, metadata)
  local default_sink_subject = 0
  local default_sink_key = "default.audio.sink"
  local value, _ = metadata:find(default_sink_subject, default_sink_key)

  if value then
    local node_name = parse_node_name(value)
    set_default_device(node_name)
  end

  metadata:connect("changed", function(_, changed_subject, changed_key, type, changed_value)
    if changed_subject == default_sink_subject and changed_key == default_sink_key then
      local node_name = parse_node_name(changed_value)
      set_default_device(node_name)
    end
  end)
end)

DEVICE_OM:activate()
NODE_OM:activate()
METADATA_OM:activate()

