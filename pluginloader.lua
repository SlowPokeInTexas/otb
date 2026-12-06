-- otb plugin loader. Runs once per Lua state, after the API and the prelude
-- and before init.lua; app.reload() makes a fresh state and runs it again.
--
-- This file is embedded in otb: after editing it, regenerate
-- pluginloader.inc with  python3 tools/lua2inc.py  or  go run tools/lua2inc.go
--
-- Arguments: the plugin root directories, the plugins found in them
-- ({name=, dir=} in priority order: earlier ones win a name clash), the
-- file that lists disabled plugins, and the plugin API version.

-- searched: every place looked in, existing or not (for messages)
local dirs, found, disabled_file, API, searched = ...

local plugins = {}      -- name -> record, in discovery order via `order`
local order = {}
local exports = {}      -- name -> what activate() returned

plugin = { api = API }

---------------------------------------------------------------- helpers

local function exists(path)
  local f = io.open(path, "r")
  if f then f:close() return true end
  return false
end

local function read_lines(path)
  local t = {}
  local f = io.open(path, "r")
  if not f then return t end
  for line in f:lines() do
    line = line:match("^%s*(.-)%s*$")
    if line ~= "" and not line:match("^#") then t[#t + 1] = line end
  end
  f:close()
  return t
end

local function write_lines(path, lines)
  local f, err = io.open(path, "w")
  if not f then error("cannot write " .. path .. ": " .. tostring(err), 0) end
  f:write("# plugins that are not loaded (one name per line)\n")
  for _, l in ipairs(lines) do f:write(l, "\n") end
  f:close()
end

local disabled = {}
for _, n in ipairs(read_lines(disabled_file)) do disabled[n] = true end

local function strip_amp(s) return (s:gsub("&", "")) end

---------------------------------------------------------------- discovery

for _, f in ipairs(found) do
  local name, pdir = f.name, f.dir
  if plugins[name] then
    local p = plugins[name]
    p.shadowed = p.shadowed or {}
    table.insert(p.shadowed, pdir)
  else
    plugins[name] = { name = name, dir = pdir, state = "found",
                      commands = {}, keys = {}, menus = {}, languages = {}, views = {} }
    order[#order + 1] = name
  end
end

---------------------------------------------------------------- loading

-- a plugin's own require: its directory first (Lua, then a native module
-- exporting luaopen_<name>), then the normal search path
local function make_require(p, env)
  local cache = {}
  return function(mod)
    if cache[mod] ~= nil then return cache[mod] end
    local rel = mod:gsub("%.", "/")
    for _, path in ipairs({ p.dir .. "/" .. rel .. ".lua",
                            p.dir .. "/lua/" .. rel .. ".lua" }) do
      if exists(path) then
        local chunk, err = loadfile(path, "t", env)
        if not chunk then error(err, 2) end
        local r = chunk(mod, path)
        if r == nil then r = true end
        cache[mod] = r
        return r
      end
    end
    local so = p.dir .. "/" .. rel .. ".so"
    if exists(so) then
      local open, err = package.loadlib(so, "luaopen_" .. mod:gsub("%.", "_"))
      if not open then error(err, 2) end
      local r = open(mod, so)
      if r == nil then r = true end
      cache[mod] = r
      return r
    end
    return require(mod)
  end
end

-- the plugin that registered a command, if any
local function command_owner(cmd)
  for _, name in ipairs(order) do
    for _, c in ipairs(plugins[name].commands) do
      if c.name == cmd then return name end
    end
  end
end

-- what activate(ctx) gets: registration that is recorded per plugin
local function make_ctx(p)
  local ctx = { name = p.name, dir = p.dir, version = p.version }

  function ctx.command(name, fn, help)
    if type(name) ~= "string" then error("bad argument #1 to command (string expected)", 2) end
    if type(fn) ~= "function" then error("bad argument #2 to command (function expected)", 2) end
    local owner = command_owner(name)
    if owner and owner ~= p.name then
      error(('command "%s" already belongs to plugin %s'):format(name, owner), 2)
    end
    app.define(name, fn)
    p.commands[#p.commands + 1] = { name = name, help = help or "" }
  end

  function ctx.bind(key, command)
    app.bind(key, command)
    p.keys[#p.keys + 1] = { key = key, command = command }
  end

  -- ctx.menu("Tools", "&Word Count", "word_count")
  -- ctx.menu("Tools/Pascal", "&Build", "pascal_build")   (submenus are made)
  -- caption "-" adds a separator
  function ctx.menu(path, caption, command)
    local bar = app.get_menu()
    local items = bar
    for part in path:gmatch("[^/]+") do
      local found
      for _, e in ipairs(items) do
        if type(e) == "table" and type(e[2]) ~= "string"
            and strip_amp(e[1]) == strip_amp(part) then
          found = e
          break
        end
      end
      if not found then
        found = { part }
        if items == bar and #bar > 0 and strip_amp(bar[#bar][1] or "") == "Help" then
          table.insert(bar, #bar, found)    -- new menus go before Help
        else
          items[#items + 1] = found
        end
      end
      items = found
    end
    if caption == "-" then
      items[#items + 1] = "-"
    else
      items[#items + 1] = { caption, command }
    end
    app.set_menu(bar)
    p.menus[#p.menus + 1] = { path = path, caption = caption, command = command }
  end

  -- ctx.view(spec): a view (a tab) of the message pane or the side pane,
  -- see view.define; the plugin is its owner. Its id must be its own: an id
  -- another plugin's view has is refused.
  function ctx.view(spec)
    if type(spec) ~= "table" then error("bad argument #1 to view (table expected)", 2) end
    for _, v in ipairs(view.list()) do
      if v.id == spec.id and v.owner ~= "" and v.owner ~= p.name then
        error(('view "%s" already belongs to plugin %s'):format(spec.id, v.owner), 2)
      end
    end
    spec.owner = p.name
    local id = view.define(spec)
    p.views[#p.views + 1] = id
    return id
  end

  -- ctx.language(id, spec): see lang.define
  function ctx.language(id, spec)
    lang.define(id, spec)
    p.languages[#p.languages + 1] = id
  end

  function ctx.log(...)
    local t = {}
    for i = 1, select("#", ...) do t[#t + 1] = tostring((select(i, ...))) end
    p.log = p.log or {}
    p.log[#p.log + 1] = table.concat(t, " ")
  end

  -- another plugin's exports (it loads first: list it in `requires`)
  function ctx.use(name)
    local q = plugins[name]
    if not q or q.state ~= "active" then
      error(('plugin "%s" is not active'):format(name), 2)
    end
    return exports[name]
  end

  return ctx
end

local function fail(p, state, msg)
  p.state = state
  p.error = msg
end

-- reads plugin.lua into p (manifest fields); the chunk runs in its own
-- environment so plugin globals stay private
local function read_manifest(p)
  local env = setmetatable({}, { __index = _G })
  env._G = env
  env.require = make_require(p, env)
  env.PLUGIN_DIR = p.dir
  p.env = env
  local chunk, err = loadfile(p.dir .. "/plugin.lua", "t", env)
  if not chunk then return fail(p, "error", err) end
  local ok, m = pcall(chunk)
  if not ok then return fail(p, "error", tostring(m)) end
  if type(m) ~= "table" then
    return fail(p, "error", "plugin.lua must return a table")
  end
  p.manifest = m
  p.version = tostring(m.version or "")
  p.description = tostring(m.description or "")
  p.api = tonumber(m.api) or 1
  p.requires = type(m.requires) == "table" and m.requires or {}
  if m.name ~= nil and m.name ~= p.name then
    return fail(p, "error", ('plugin.lua names "%s" but its directory is "%s"'):format(tostring(m.name), p.name))
  end
  if p.api > API then
    return fail(p, "incompatible", ("needs plugin API %d (otb has %d)"):format(p.api, API))
  end
  p.state = "ready"
end

local function activate(p, visiting)
  if p.state ~= "ready" then return end
  visiting[p.name] = true
  for _, dep in ipairs(p.requires) do
    local q = plugins[dep]
    if not q then
      return fail(p, "error", 'needs plugin "' .. dep .. '", which is not installed')
    end
    if visiting[dep] then
      return fail(p, "error", 'circular requires with "' .. dep .. '"')
    end
    activate(q, visiting)
    if q.state ~= "active" then
      return fail(p, "error", 'needs plugin "' .. dep .. '" (' .. q.state .. ")")
    end
  end
  visiting[p.name] = nil
  local fn = p.manifest.activate
  if fn ~= nil and type(fn) ~= "function" then
    return fail(p, "error", "activate must be a function")
  end
  if fn then
    local ok, r = xpcall(fn, debug.traceback, make_ctx(p))
    if not ok then
      -- undo what it registered before failing
      for _, c in ipairs(p.commands) do app.define(c.name, nil) end
      for _, k in ipairs(p.keys) do pcall(app.unbind, k.key) end
      for _, id in ipairs(p.languages) do pcall(lang.remove, id) end
      for _, id in ipairs(p.views) do pcall(view.remove, id) end
      p.commands, p.keys, p.languages, p.views = {}, {}, {}, {}
      return fail(p, "error", tostring(r))
    end
    exports[p.name] = r
  end
  p.state = "active"
end

for _, name in ipairs(order) do
  local p = plugins[name]
  if disabled[name] then
    p.state = "disabled"
  else
    read_manifest(p)
  end
end
for _, name in ipairs(order) do activate(plugins[name], {}) end

---------------------------------------------------------------- API

local function copy_list(t, fields)
  local r = {}
  for i, e in ipairs(t) do
    local c = {}
    for _, f in ipairs(fields) do c[f] = e[f] end
    r[i] = c
  end
  return r
end

local function info(p)
  return {
    name = p.name, version = p.version or "", description = p.description or "",
    dir = p.dir, state = p.state, error = p.error, api = p.api,
    requires = p.requires and { table.unpack(p.requires) } or {},
    commands = copy_list(p.commands, { "name", "help" }),
    keys = copy_list(p.keys, { "key", "command" }),
    menus = copy_list(p.menus, { "path", "caption", "command" }),
    languages = { table.unpack(p.languages or {}) },
    views = { table.unpack(p.views or {}) },
    shadowed = p.shadowed and { table.unpack(p.shadowed) } or nil,
    log = p.log and { table.unpack(p.log) } or nil,
  }
end

-- plugin.list() -> { info, ... } in load order
function plugin.list()
  local r = {}
  for _, name in ipairs(order) do r[#r + 1] = info(plugins[name]) end
  return r
end

-- plugin.info(name) -> info or nil
function plugin.info(name)
  local p = plugins[name]
  return p and info(p) or nil
end

-- plugin.get(name) -> what the plugin's activate returned (nil if inactive)
function plugin.get(name)
  local p = plugins[name]
  if p and p.state == "active" then return exports[name] end
end

function plugin.dirs() return { table.unpack(dirs) } end

local function set_disabled(name, off)
  if not plugins[name] then error('no plugin "' .. tostring(name) .. '"', 3) end
  disabled[name] = off or nil
  local t = {}
  for n in pairs(disabled) do t[#t + 1] = n end
  table.sort(t)
  write_lines(disabled_file, t)
end

-- plugin.enable(name) / plugin.disable(name): remembered, and take effect
-- with a reload (pass false as the 2nd argument to skip the reload)
function plugin.enable(name, reload)
  set_disabled(name, false)
  if reload ~= false then app.reload() end
end

function plugin.disable(name, reload)
  set_disabled(name, true)
  if reload ~= false then app.reload() end
end

function plugin.reload() app.reload() end

-- deactivate(ctx-less) hooks, called before the state goes away
function plugin._shutdown()
  for i = #order, 1, -1 do
    local p = plugins[order[i]]
    local fn = p.state == "active" and p.manifest and p.manifest.deactivate
    if type(fn) == "function" then pcall(fn) end
  end
end

-- failures, for the message line
local bad = {}
for _, name in ipairs(order) do
  local p = plugins[name]
  if p.state == "error" or p.state == "incompatible" then
    bad[#bad + 1] = name
    -- the whole reason, for the message pane's Errors tab
    if messages then
      messages.add("errors", ('plugin "%s" not loaded: %s'):format(name, tostring(p.error)))
    end
  end
end
if #bad > 0 then
  ui.error("Plugin" .. (#bad > 1 and "s" or "") .. " not loaded: " ..
    table.concat(bad, ", ") .. " (Tools > Manage Plugins)")
end

---------------------------------------------------------------- commands

local function line_for(p)
  local mark = ({ active = "+", disabled = "-", error = "!", incompatible = "!" })[p.state] or "?"
  local s = ("%s %-20s %-8s %s"):format(mark, p.name, p.version or "", p.state)
  if p.error then s = s .. ": " .. p.error:match("^[^\n]*") end
  return s
end

app.define("manage_plugins", function()
  if #order == 0 then
    local where = #dirs > 0 and dirs or searched or {}
    ui.message("No plugins installed (put them in " .. table.concat(where, " or ") .. ").")
    return
  end
  local items = {}
  for _, name in ipairs(order) do items[#items + 1] = line_for(plugins[name]) end
  local i = ui.choose("Plugins - Enter enables / disables (+ active, - disabled, ! failed)", items)
  if not i then return end
  local p = plugins[order[i]]
  if p.state == "disabled" then plugin.enable(p.name) else plugin.disable(p.name) end
end)

app.define("reload_plugins", function() app.reload() end)
