local function w(s)
  local t = {}
  for x in s:gmatch("%S+") do t[#t + 1] = x end
  return t
end

local PY_ROOTS = { "pyproject.toml", "setup.py", "setup.cfg", "requirements.txt", ".git" }

return {
  version = "1.4",
  description = "Python",
  api = 1,
  activate = function(ctx)
    ctx.language("python", {
      name = "Python",
      files = { "*.py", "*.pyw", "*.pyi", "SConstruct", "SConscript" },
      first_line = [[^#!.*\bpython]],
      comment = "#",
      -- language servers: the first installed is used (per project root)
      lsp = {
        { command = "pyright-langserver", args = { "--stdio" }, root_markers = PY_ROOTS },
        { command = "basedpyright-langserver", args = { "--stdio" }, root_markers = PY_ROOTS },
        { command = "pylsp", root_markers = PY_ROOTS },
      },
      -- the outline: tree-sitter, else ctags when installed, else classes
      -- and defs by indentation
      treesitter = {
        grammar = ctx.dir .. "/grammars/python",
        query_file = ctx.dir .. "/queries/python.scm",
      },
      ctags = true,
      symbols = {
        { [[^\s*class\s+(\w+)]], "class" },
        { [[^\s*(?:async\s+)?def\s+(\w+)]], "function" },
      },
      build = "python3 -m py_compile $f",
      -- File "x.py", line 12
      errors = { [[File "(.+?)", line (\d+)]] },

      keywords = w [[
        and as assert async await break case class continue def del elif else
        except finally for from global if import in is lambda match nonlocal
        not or pass raise return try type while with yield
      ]],
      types = w "bool bytearray bytes complex dict float frozenset int list object set str tuple",
      constants = w "True False None NotImplemented Ellipsis __name__ __file__ __doc__",
      builtins = w [[
        abs aiter all anext any ascii bin breakpoint callable chr classmethod
        compile delattr dir divmod enumerate eval exec filter format getattr
        globals hasattr hash help hex id input isinstance issubclass iter len
        locals map max memoryview min next oct open ord pow print property
        range repr reversed round setattr slice sorted staticmethod sum super
        vars zip self cls Exception ValueError TypeError KeyError IndexError
        RuntimeError OSError
      ]],
      strings = {
        { '"""', '"""', escape = "\\", multiline = true },
        { "'''", "'''", escape = "\\", multiline = true },
        { '"', '"', escape = "\\" },
        { "'", "'", escape = "\\" },
      },
      rules = { { [[^\s*@[\w.]+]], "preprocessor" } },   -- decorators
    })
  end,
}
