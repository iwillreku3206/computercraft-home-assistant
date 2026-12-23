--[[
  Shortcut model and pure helpers.

  A shortcut is a named list of absolute target values for switches, dimmers
  and groups. This module never touches Basalt, app state or the network; the
  client resolves targets against cfg and performs the commands.
]]

local ha = require("ha.lib.ha")

local shortcuts = {}

local function groupFor(cfg, key)
  if type(cfg) ~= "table" or type(cfg.groups) ~= "table" or type(key) ~= "string" then
    return nil, nil
  end
  local direct = cfg.groups[key]
  if type(direct) == "table" then
    return direct, key
  end
  local gid = key:sub(2)
  local group = cfg.groups[gid]
  if type(group) == "table" then
    return group, gid
  end
  return nil, gid
end

local function targetEntity(cfg, key, kind)
  if type(cfg) ~= "table" then
    return nil
  end
  if kind == "group" then
    local group = groupFor(cfg, key)
    return group
  elseif kind == "switch" or kind == "dimmer" then
    local devices = cfg.devices
    if type(devices) ~= "table" then
      return nil
    end
    local id = tonumber(key:sub(2))
    return id and devices[id] or nil
  end
  return nil
end

function shortcuts.isGrouped(cfg, id)
  id = tonumber(id)
  if not id or type(cfg) ~= "table" or type(cfg.groups) ~= "table" then
    return false
  end
  for _, group in pairs(cfg.groups) do
    if type(group) == "table" and type(group.members) == "table" then
      for _, member in ipairs(group.members) do
        if tonumber(member) == id then
          return true
        end
      end
    end
  end
  return false
end

function shortcuts.targetKind(cfg, key)
  if type(cfg) ~= "table" or type(key) ~= "string" then
    return nil
  end
  local prefix = key:sub(1, 1)
  local raw = key:sub(2)
  if raw == "" then
    return nil
  end
  if prefix == "g" then
    local group = groupFor(cfg, key)
    if group then
      return "group"
    end
    return nil
  elseif prefix == "d" then
    local id = tonumber(raw)
    if not id or type(cfg.devices) ~= "table" then
      return nil
    end
    local device = cfg.devices[id]
    if type(device) ~= "table" then
      return nil
    end
    if device.kind ~= "switch" and device.kind ~= "dimmer" then
      return nil
    end
    if shortcuts.isGrouped(cfg, id) then
      return nil
    end
    return device.kind
  end
  return nil
end

function shortcuts.normalizeValue(kind, value)
  if kind == "switch" then
    if type(value) ~= "boolean" then
      return nil
    end
    return value
  elseif kind == "dimmer" or kind == "group" then
    if type(value) ~= "number" then
      return nil
    end
    return ha.round(ha.clamp(value, 0, 15))
  end
  return nil
end

function shortcuts.normalizeAction(cfg, action)
  if type(action) ~= "table" then
    return nil
  end
  local key = action.target
  local kind = shortcuts.targetKind(cfg, key)
  if not kind then
    return nil
  end
  local value = shortcuts.normalizeValue(kind, action.value)
  if value == nil then
    return nil
  end
  return { target = key, value = value }
end

function shortcuts.normalize(cfg)
  local result = {}
  local source = type(cfg) == "table" and type(cfg.shortcuts) == "table"
    and cfg.shortcuts or {}
  for key, entry in pairs(source) do
    if type(entry) == "table" then
      local id = tostring(entry.id or key)
      local name = ha.safeText(entry.name, 24)
      if name == "" then
        name = "Shortcut"
      end
      local actions, positions = {}, {}
      for _, raw in ipairs(type(entry.actions) == "table" and entry.actions or {}) do
        local action = shortcuts.normalizeAction(cfg, raw)
        if action then
          local position = positions[action.target]
          if position then
            actions[position].value = action.value
          else
            actions[#actions + 1] = action
            positions[action.target] = #actions
          end
        end
      end
      local normalized = {
        id = id,
        name = name,
        actions = actions,
      }
      if type(entry.createdAt) == "number" then
        normalized.createdAt = entry.createdAt
      end
      result[id] = normalized
    end
  end
  if type(cfg) == "table" then
    cfg.shortcuts = result
  end
  return result
end

function shortcuts.defaultValue(cfg, key)
  local kind = shortcuts.targetKind(cfg, key)
  if not kind then
    return nil
  end
  local entity = targetEntity(cfg, key, kind)
  if kind == "switch" then
    if type(entity) == "table" and entity.value == true then
      return true
    end
    return false
  end
  local value = type(entity) == "table" and tonumber(entity.value) or nil
  if not value then
    return 0
  end
  return ha.round(ha.clamp(value, 0, 15))
end

function shortcuts.valueText(kind, value)
  if kind == "switch" then
    return value == true and "On" or "Off"
  end
  return tostring(ha.pct(value)) .. "%"
end

function shortcuts.actionText(cfg, action)
  if type(action) ~= "table" or type(action.target) ~= "string" then
    return ""
  end
  local key = action.target
  local name = nil
  if key:sub(1, 1) == "g" then
    local group = groupFor(cfg, key)
    if group and type(group.name) == "string" then
      name = group.name
    end
  elseif key:sub(1, 1) == "d" then
    local id = tonumber(key:sub(2))
    local device = id and type(cfg) == "table" and type(cfg.devices) == "table"
      and cfg.devices[id] or nil
    if type(device) == "table" then
      name = device.name
    end
  end
  if type(name) ~= "string" or name == "" then
    name = key
  end
  local kind = shortcuts.targetKind(cfg, key)
  return name .. ": " .. shortcuts.valueText(kind, action.value)
end

function shortcuts.summaryText(cfg, shortcut)
  local actions = type(shortcut) == "table" and type(shortcut.actions) == "table"
    and shortcut.actions or {}
  if #actions == 0 then
    return "No actions"
  end
  local parts = {}
  for _, action in ipairs(actions) do
    parts[#parts + 1] = shortcuts.actionText(cfg, action)
  end
  local label = #actions == 1 and " action: " or " actions: "
  return tostring(#actions) .. label .. table.concat(parts, ", ")
end

function shortcuts.run(cfg, actions, handlers)
  local ran, skipped = 0, 0
  handlers = handlers or {}
  for _, action in ipairs(type(actions) == "table" and actions or {}) do
    local key = type(action) == "table" and action.target or nil
    local kind = shortcuts.targetKind(cfg, key)
    local value
    if kind then
      value = shortcuts.normalizeValue(kind, action.value)
    end
    if not kind or value == nil then
      skipped = skipped + 1
    else
      local allowed = type(handlers.canApply) == "function"
        and handlers.canApply(key, kind)
      if allowed
        and type(handlers.apply) == "function"
        and handlers.apply(key, kind, value) then
        ran = ran + 1
      else
        skipped = skipped + 1
      end
    end
  end
  return ran, skipped
end

return shortcuts
