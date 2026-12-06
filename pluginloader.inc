{ generated from pluginloader.lua by tools/lua2inc.py or tools/lua2inc.go - do not edit }
const
  PluginLoaderCode =
    '-- otb plugin loader. Runs once per Lua state, after the API and the prelude'#10 +
    '-- and before init.lua; app.reload() makes a fresh state and runs it again.'#10 +
    '--'#10 +
    '-- This file is embedded in otb: after editing it, regenerate'#10 +
    '-- pluginloader.inc with  python3 tools/lua2inc.py  or  go run tools/lua2inc.go'#10 +
    '--'#10 +
    '-- Arguments: the plugin root directories, the plugins found in them'#10 +
    '-- ({name=, dir=} in priority order: earlier ones win a name clash), the'#10 +
    '-- file that lists disabled plugins, and the plugin API version.'#10 +
    ''#10 +
    '-- searched: every place looked in, existing or not (for messages)'#10 +
    'local dirs, found, disabled_file, API, searched = ...'#10 +
    ''#10 +
    'local plugins = {}      -- name -> record, in discovery order via `order`'#10 +
    'local order = {}'#10 +
    'local exports = {}      -- name -> what activate() returned'#10 +
    ''#10 +
    'plugin = { api = API }'#10 +
    ''#10 +
    '---------------------------------------------------------------- helpers'#10 +
    ''#10 +
    'local function exists(path)'#10 +
    '  local f = io.open(path, "r")'#10 +
    '  if f then f:close() return true end'#10 +
    '  return false'#10 +
    'end'#10 +
    ''#10 +
    'local function read_lines(path)'#10 +
    '  local t = {}'#10 +
    '  local f = io.open(path, "r")'#10 +
    '  if not f then return t end'#10 +
    '  for line in f:lines() do'#10 +
    '    line = line:match("^%s*(.-)%s*$")'#10 +
    '    if line ~= "" and not line:match("^#") then t[#t + 1] = line end'#10 +
    '  end'#10 +
    '  f:close()'#10 +
    '  return t'#10 +
    'end'#10 +
    ''#10 +
    'local function write_lines(path, lines)'#10 +
    '  local f, err = io.open(path, "w")'#10 +
    '  if not f then error("cannot write " .. path .. ": " .. tostring(err), 0) end'#10 +
    '  f:write("# plugins that are not loaded (one name per line)\n")'#10 +
    '  for _, l in ipairs(lines) do f:write(l, "\n") end'#10 +
    '  f:close()'#10 +
    'end'#10 +
    ''#10 +
    'local disabled = {}'#10 +
    'for _, n in ipairs(read_lines(disabled_file)) do disabled[n] = true end'#10 +
    ''#10 +
    'local function strip_amp(s) return (s:gsub("&", "")) end'#10 +
    ''#10 +
    '---------------------------------------------------------------- discovery'#10 +
    ''#10 +
    'for _, f in ipairs(found) do'#10 +
    '  local name, pdir = f.name, f.dir'#10 +
    '  if plugins[name] then'#10 +
    '    local p = plugins[name]'#10 +
    '    p.shadowed = p.shadowed or {}'#10 +
    '    table.insert(p.shadowed, pdir)'#10 +
    '  else'#10 +
    '    plugins[name] = { name = name, dir = pdir, state = "found",'#10 +
    '                      commands = {}, keys = {}, menus = {}, languages = {}, views = {} }'#10 +
    '    order[#order + 1] = name'#10 +
    '  end'#10 +
    'end'#10 +
    ''#10 +
    '---------------------------------------------------------------- loading'#10 +
    ''#10 +
    '-- a plugin''s own require: its directory first (Lua, then a native module'#10 +
    '-- exporting luaopen_<name>), then the normal search path'#10 +
    'local function make_require(p, env)'#10 +
    '  local cache = {}'#10 +
    '  return function(mod)'#10 +
    '    if cache[mod] ~= nil then return cache[mod] end'#10 +
    '    local rel = mod:gsub("%.", "/")'#10 +
    '    for _, path in ipairs({ p.dir .. "/" .. rel .. ".lua",'#10 +
    '                            p.dir .. "/lua/" .. rel .. ".lua" }) do'#10 +
    '      if exists(path) then'#10 +
    '        local chunk, err = loadfile(path, "t", env)'#10 +
    '        if not chunk then error(err, 2) end'#10 +
    '        local r = chunk(mod, path)'#10 +
    '        if r == nil then r = true end'#10 +
    '        cache[mod] = r'#10 +
    '        return r'#10 +
    '      end'#10 +
    '    end'#10 +
    '    local so = p.dir .. "/" .. rel .. ".so"'#10 +
    '    if exists(so) then'#10 +
    '      local open, err = package.loadlib(so, "luaopen_" .. mod:gsub("%.", "_"))'#10 +
    '      if not open then error(err, 2) end'#10 +
    '      local r = open(mod, so)'#10 +
    '      if r == nil then r = true end'#10 +
    '      cache[mod] = r'#10 +
    '      return r'#10 +
    '    end'#10 +
    '    return require(mod)'#10 +
    '  end'#10 +
    'end'#10 +
    ''#10 +
    '-- the plugin that registered a command, if any'#10 +
    'local function command_owner(cmd)'#10 +
    '  for _, name in ipairs(order) do'#10 +
    '    for _, c in ipairs(plugins[name].commands) do'#10 +
    '      if c.name == cmd then return name end'#10 +
    '    end'#10 +
    '  end'#10 +
    'end'#10 +
    ''#10 +
    '-- what activate(ctx) gets: registration that is recorded per plugin'#10 +
    'local function make_ctx(p)'#10 +
    '  local ctx = { name = p.name, dir = p.dir, version = p.version }'#10 +
    ''#10 +
    '  function ctx.command(name, fn, help)'#10 +
    '    if type(name) ~= "string" then error("bad argument #1 to command (string expected)", 2) end'#10 +
    '    if type(fn) ~= "function" then error("bad argument #2 to command (function expected)", 2) end'#10 +
    '    local owner = command_owner(name)'#10 +
    '    if owner and owner ~= p.name then'#10 +
    '      error((''command "%s" already belongs to plugin %s''):format(name, owner), 2)'#10 +
    '    end'#10 +
    '    app.define(name, fn)'#10 +
    '    p.commands[#p.commands + 1] = { name = name, help = help or "" }'#10 +
    '  end'#10 +
    ''#10 +
    '  function ctx.bind(key, command)'#10 +
    '    app.bind(key, command)'#10 +
    '    p.keys[#p.keys + 1] = { key = key, command = command }'#10 +
    '  end'#10 +
    ''#10 +
    '  -- ctx.menu("Tools", "&Word Count", "word_count")'#10 +
    '  -- ctx.menu("Tools/Pascal", "&Build", "pascal_build")   (submenus are made)'#10 +
    '  -- caption "-" adds a separator'#10 +
    '  function ctx.menu(path, caption, command)'#10 +
    '    local bar = app.get_menu()'#10 +
    '    local items = bar'#10 +
    '    for part in path:gmatch("[^/]+") do'#10 +
    '      local found'#10 +
    '      for _, e in ipairs(items) do'#10 +
    '        if type(e) == "table" and type(e[2]) ~= "string"'#10 +
    '            and strip_amp(e[1]) == strip_amp(part) then'#10 +
    '          found = e'#10 +
    '          break'#10 +
    '        end'#10 +
    '      end'#10 +
    '      if not found then'#10 +
    '        found = { part }'#10 +
    '        if items == bar and #bar > 0 and strip_amp(bar[#bar][1] or "") == "Help" then'#10 +
    '          table.insert(bar, #bar, found)    -- new menus go before Help'#10 +
    '        else'#10 +
    '          items[#items + 1] = found'#10 +
    '        end'#10 +
    '      end'#10 +
    '      items = found'#10 +
    '    end'#10 +
    '    if caption == "-" then'#10 +
    '      items[#items + 1] = "-"'#10 +
    '    else'#10 +
    '      items[#items + 1] = { caption, command }'#10 +
    '    end'#10 +
    '    app.set_menu(bar)'#10 +
    '    p.menus[#p.menus + 1] = { path = path, caption = caption, command = command }'#10 +
    '  end'#10 +
    ''#10 +
    '  -- ctx.view(spec): a view (a tab) of the message pane or the side pane,'#10 +
    '  -- see view.define; the plugin is its owner. Its id must be its own: an id'#10 +
    '  -- another plugin''s view has is refused.'#10 +
    '  function ctx.view(spec)'#10 +
    '    if type(spec) ~= "table" then error("bad argument #1 to view (table expected)", 2) end'#10 +
    '    for _, v in ipairs(view.list()) do'#10 +
    '      if v.id == spec.id and v.owner ~= "" and v.owner ~= p.name then'#10 +
    '        error((''view "%s" already belongs to plugin %s''):format(spec.id, v.owner), 2)'#10 +
    '      end'#10 +
    '    end'#10 +
    '    spec.owner = p.name'#10 +
    '    local id = view.define(spec)'#10 +
    '    p.views[#p.views + 1] = id'#10 +
    '    return id'#10 +
    '  end'#10 +
    ''#10 +
    '  -- ctx.language(id, spec): see lang.define'#10 +
    '  function ctx.language(id, spec)'#10 +
    '    lang.define(id, spec)'#10 +
    '    p.languages[#p.languages + 1] = id'#10 +
    '  end'#10 +
    ''#10 +
    '  function ctx.log(...)'#10 +
    '    local t = {}'#10 +
    '    for i = 1, select("#", ...) do t[#t + 1] = tostring((select(i, ...))) end'#10 +
    '    p.log = p.log or {}'#10 +
    '    p.log[#p.log + 1] = table.concat(t, " ")'#10 +
    '  end'#10 +
    ''#10 +
    '  -- another plugin''s exports (it loads first: list it in `requires`)'#10 +
    '  function ctx.use(name)'#10 +
    '    local q = plugins[name]'#10 +
    '    if not q or q.state ~= "active" then'#10 +
    '      error((''plugin "%s" is not active''):format(name), 2)'#10 +
    '    end'#10 +
    '    return exports[name]'#10 +
    '  end'#10 +
    ''#10 +
    '  return ctx'#10 +
    'end'#10 +
    ''#10 +
    'local function fail(p, state, msg)'#10 +
    '  p.state = state'#10 +
    '  p.error = msg'#10 +
    'end'#10 +
    ''#10 +
    '-- reads plugin.lua into p (manifest fields); the chunk runs in its own'#10 +
    '-- environment so plugin globals stay private'#10 +
    'local function read_manifest(p)'#10 +
    '  local env = setmetatable({}, { __index = _G })'#10 +
    '  env._G = env'#10 +
    '  env.require = make_require(p, env)'#10 +
    '  env.PLUGIN_DIR = p.dir'#10 +
    '  p.env = env'#10 +
    '  local chunk, err = loadfile(p.dir .. "/plugin.lua", "t", env)'#10 +
    '  if not chunk then return fail(p, "error", err) end'#10 +
    '  local ok, m = pcall(chunk)'#10 +
    '  if not ok then return fail(p, "error", tostring(m)) end'#10 +
    '  if type(m) ~= "table" then'#10 +
    '    return fail(p, "error", "plugin.lua must return a table")'#10 +
    '  end'#10 +
    '  p.manifest = m'#10 +
    '  p.version = tostring(m.version or "")'#10 +
    '  p.description = tostring(m.description or "")'#10 +
    '  p.api = tonumber(m.api) or 1'#10 +
    '  p.requires = type(m.requires) == "table" and m.requires or {}'#10 +
    '  if m.name ~= nil and m.name ~= p.name then'#10 +
    '    return fail(p, "error", (''plugin.lua names "%s" but its directory is "%s"''):format(tostring(m.name), p.name))'#10 +
    '  end'#10 +
    '  if p.api > API then'#10 +
    '    return fail(p, "incompatible", ("needs plugin API %d (otb has %d)"):format(p.api, API))'#10 +
    '  end'#10 +
    '  p.state = "ready"'#10 +
    'end'#10 +
    ''#10 +
    'local function activate(p, visiting)'#10 +
    '  if p.state ~= "ready" then return end'#10 +
    '  visiting[p.name] = true'#10 +
    '  for _, dep in ipairs(p.requires) do'#10 +
    '    local q = plugins[dep]'#10 +
    '    if not q then'#10 +
    '      return fail(p, "error", ''needs plugin "'' .. dep .. ''", which is not installed'')'#10 +
    '    end'#10 +
    '    if visiting[dep] then'#10 +
    '      return fail(p, "error", ''circular requires with "'' .. dep .. ''"'')'#10 +
    '    end'#10 +
    '    activate(q, visiting)'#10 +
    '    if q.state ~= "active" then'#10 +
    '      return fail(p, "error", ''needs plugin "'' .. dep .. ''" ('' .. q.state .. ")")'#10 +
    '    end'#10 +
    '  end'#10 +
    '  visiting[p.name] = nil'#10 +
    '  local fn = p.manifest.activate'#10 +
    '  if fn ~= nil and type(fn) ~= "function" then'#10 +
    '    return fail(p, "error", "activate must be a function")'#10 +
    '  end'#10 +
    '  if fn then'#10 +
    '    local ok, r = xpcall(fn, debug.traceback, make_ctx(p))'#10 +
    '    if not ok then'#10 +
    '      -- undo what it registered before failing'#10 +
    '      for _, c in ipairs(p.commands) do app.define(c.name, nil) end'#10 +
    '      for _, k in ipairs(p.keys) do pcall(app.unbind, k.key) end'#10 +
    '      for _, id in ipairs(p.languages) do pcall(lang.remove, id) end'#10 +
    '      for _, id in ipairs(p.views) do pcall(view.remove, id) end'#10 +
    '      p.commands, p.keys, p.languages, p.views = {}, {}, {}, {}'#10 +
    '      return fail(p, "error", tostring(r))'#10 +
    '    end'#10 +
    '    exports[p.name] = r'#10 +
    '  end'#10 +
    '  p.state = "active"'#10 +
    'end'#10 +
    ''#10 +
    'for _, name in ipairs(order) do'#10 +
    '  local p = plugins[name]'#10 +
    '  if disabled[name] then'#10 +
    '    p.state = "disabled"'#10 +
    '  else'#10 +
    '    read_manifest(p)'#10 +
    '  end'#10 +
    'end'#10 +
    'for _, name in ipairs(order) do activate(plugins[name], {}) end'#10 +
    ''#10 +
    '---------------------------------------------------------------- API'#10 +
    ''#10 +
    'local function copy_list(t, fields)'#10 +
    '  local r = {}'#10 +
    '  for i, e in ipairs(t) do'#10 +
    '    local c = {}'#10 +
    '    for _, f in ipairs(fields) do c[f] = e[f] end'#10 +
    '    r[i] = c'#10 +
    '  end'#10 +
    '  return r'#10 +
    'end'#10 +
    ''#10 +
    'local function info(p)'#10 +
    '  return {'#10 +
    '    name = p.name, version = p.version or "", description = p.description or "",'#10 +
    '    dir = p.dir, state = p.state, error = p.error, api = p.api,'#10 +
    '    requires = p.requires and { table.unpack(p.requires) } or {},'#10 +
    '    commands = copy_list(p.commands, { "name", "help" }),'#10 +
    '    keys = copy_list(p.keys, { "key", "command" }),'#10 +
    '    menus = copy_list(p.menus, { "path", "caption", "command" }),'#10 +
    '    languages = { table.unpack(p.languages or {}) },'#10 +
    '    views = { table.unpack(p.views or {}) },'#10 +
    '    shadowed = p.shadowed and { table.unpack(p.shadowed) } or nil,'#10 +
    '    log = p.log and { table.unpack(p.log) } or nil,'#10 +
    '  }'#10 +
    'end'#10 +
    ''#10 +
    '-- plugin.list() -> { info, ... } in load order'#10 +
    'function plugin.list()'#10 +
    '  local r = {}'#10 +
    '  for _, name in ipairs(order) do r[#r + 1] = info(plugins[name]) end'#10 +
    '  return r'#10 +
    'end'#10 +
    ''#10 +
    '-- plugin.info(name) -> info or nil'#10 +
    'function plugin.info(name)'#10 +
    '  local p = plugins[name]'#10 +
    '  return p and info(p) or nil'#10 +
    'end'#10 +
    ''#10 +
    '-- plugin.get(name) -> what the plugin''s activate returned (nil if inactive)'#10 +
    'function plugin.get(name)'#10 +
    '  local p = plugins[name]'#10 +
    '  if p and p.state == "active" then return exports[name] end'#10 +
    'end'#10 +
    ''#10 +
    'function plugin.dirs() return { table.unpack(dirs) } end'#10 +
    ''#10 +
    'local function set_disabled(name, off)'#10 +
    '  if not plugins[name] then error(''no plugin "'' .. tostring(name) .. ''"'', 3) end'#10 +
    '  disabled[name] = off or nil'#10 +
    '  local t = {}'#10 +
    '  for n in pairs(disabled) do t[#t + 1] = n end'#10 +
    '  table.sort(t)'#10 +
    '  write_lines(disabled_file, t)'#10 +
    'end'#10 +
    ''#10 +
    '-- plugin.enable(name) / plugin.disable(name): remembered, and take effect'#10 +
    '-- with a reload (pass false as the 2nd argument to skip the reload)'#10 +
    'function plugin.enable(name, reload)'#10 +
    '  set_disabled(name, false)'#10 +
    '  if reload ~= false then app.reload() end'#10 +
    'end'#10 +
    ''#10 +
    'function plugin.disable(name, reload)'#10 +
    '  set_disabled(name, true)'#10 +
    '  if reload ~= false then app.reload() end'#10 +
    'end'#10 +
    ''#10 +
    'function plugin.reload() app.reload() end'#10 +
    ''#10 +
    '-- deactivate(ctx-less) hooks, called before the state goes away'#10 +
    'function plugin._shutdown()'#10 +
    '  for i = #order, 1, -1 do'#10 +
    '    local p = plugins[order[i]]'#10 +
    '    local fn = p.state == "active" and p.manifest and p.manifest.deactivate'#10 +
    '    if type(fn) == "function" then pcall(fn) end'#10 +
    '  end'#10 +
    'end'#10 +
    ''#10 +
    '-- failures, for the message line'#10 +
    'local bad = {}'#10 +
    'for _, name in ipairs(order) do'#10 +
    '  local p = plugins[name]'#10 +
    '  if p.state == "error" or p.state == "incompatible" then'#10 +
    '    bad[#bad + 1] = name'#10 +
    '    -- the whole reason, for the message pane''s Errors tab'#10 +
    '    if messages then'#10 +
    '      messages.add("errors", (''plugin "%s" not loaded: %s''):format(name, tostring(p.error)))'#10 +
    '    end'#10 +
    '  end'#10 +
    'end'#10 +
    'if #bad > 0 then'#10 +
    '  ui.error("Plugin" .. (#bad > 1 and "s" or "") .. " not loaded: " ..'#10 +
    '    table.concat(bad, ", ") .. " (Tools > Manage Plugins)")'#10 +
    'end'#10 +
    ''#10 +
    '---------------------------------------------------------------- commands'#10 +
    ''#10 +
    'local function line_for(p)'#10 +
    '  local mark = ({ active = "+", disabled = "-", error = "!", incompatible = "!" })[p.state] or "?"'#10 +
    '  local s = ("%s %-20s %-8s %s"):format(mark, p.name, p.version or "", p.state)'#10 +
    '  if p.error then s = s .. ": " .. p.error:match("^[^\n]*") end'#10 +
    '  return s'#10 +
    'end'#10 +
    ''#10 +
    'app.define("manage_plugins", function()'#10 +
    '  if #order == 0 then'#10 +
    '    local where = #dirs > 0 and dirs or searched or {}'#10 +
    '    ui.message("No plugins installed (put them in " .. table.concat(where, " or ") .. ").")'#10 +
    '    return'#10 +
    '  end'#10 +
    '  local items = {}'#10 +
    '  for _, name in ipairs(order) do items[#items + 1] = line_for(plugins[name]) end'#10 +
    '  local i = ui.choose("Plugins - Enter enables / disables (+ active, - disabled, ! failed)", items)'#10 +
    '  if not i then return end'#10 +
    '  local p = plugins[order[i]]'#10 +
    '  if p.state == "disabled" then plugin.enable(p.name) else plugin.disable(p.name) end'#10 +
    'end)'#10 +
    ''#10 +
    'app.define("reload_plugins", function() app.reload() end)'#10;
