local function w(s)
  local t = {}
  for x in s:gmatch("%S+") do t[#t + 1] = x end
  return t
end

return {
  version = "1.4",
  description = "Lua",
  api = 1,
  activate = function(ctx)
    ctx.language("lua", {
      name = "Lua",
      files = { "*.lua", "*.rockspec", ".luacheckrc" },
      first_line = [[^#!.*\blua]],
      comment = "--",
      lsp = { command = "lua-language-server", root_markers = { ".luarc.json", ".luarc.jsonc", ".git" } },
      -- the outline: tree-sitter, else the patterns; M.f and M:f go under M
      treesitter = {
        grammar = ctx.dir .. "/grammars/lua",
        query_file = ctx.dir .. "/queries/lua.scm",
      },
      symbols = {
        { [[^\s*(?:local\s+)?function\s+([\w.:]+)]], "function" },
        { [[^\s*(?:local\s+)?([\w.]+)\s*=\s*function\b]], "function" },
      },
      scope_separator = ".:",
      block_comment = { "--[[", "]]" },
      folds = {
        -- a line ending in function(...) / do / then / repeat opens a fold
        -- (not elseif / else lines: they stay inside the if)
        { [[^(?!\s*(elseif|else)\b).*(\bfunction\b[^)]*\)|\bdo|\bthen|\brepeat)\s*(--.*)?$]],
          [[^\s*(end|until)\b]] },
        { [==[--\[\[]==], [==[\]\]]==] },
      },
      build = "luac -p $f",
      errors = { [[^luac: (.+?):(\d+):]] },

      keywords = w [[
        and break do else elseif end for function goto if in local not or
        repeat return then until while
      ]],
      constants = w "true false nil",
      builtins = w [[
        assert collectgarbage dofile error getmetatable ipairs load loadfile
        next pairs pcall print rawequal rawget rawlen rawset require select
        setmetatable tonumber tostring type xpcall _G _ENV _VERSION self
        string table math io os coroutine utf8 debug package
        ed buf win ui app lang plugin cmd
      ]],
      strings = {
        { "[[", "]]", multiline = true },
        { '"', '"', escape = "\\" },
        { "'", "'", escape = "\\" },
      },
      rules = {
        { [==[--\[=+\[]==], "comment" },     -- --[==[ (the rest is not tracked)
        { [[::\w+::]], "preprocessor" },      -- goto labels
      },
    })
  end,
}
