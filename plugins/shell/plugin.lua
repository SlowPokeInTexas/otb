local function w(s)
  local t = {}
  for x in s:gmatch("%S+") do t[#t + 1] = x end
  return t
end

return {
  version = "1.4",
  description = "Shell scripts and makefiles",
  api = 1,
  activate = function(ctx)
    ctx.language("shell", {
      name = "Shell",
      files = { "*.sh", "*.bash", "*.zsh", ".bashrc", ".bash_profile", ".profile", ".zshrc" },
      first_line = [[^#!.*\b(ba|z|k|da)?sh\b]],
      comment = "#",
      lsp = { command = "bash-language-server", args = { "start" }, language_id = "shellscript" },
      treesitter = {
        grammar = ctx.dir .. "/grammars/bash",
        query_file = ctx.dir .. "/queries/bash.scm",
      },
      symbols = {
        { [[^\s*function\s+([\w.:-]+)]], "function" },
        { [[^\s*([\w.:-]+)\s*\(\s*\)]], "function" },
      },
      folds = {
        { [[\{\s*(#.*)?$]], [[^\s*\}]] },
        { [[\bdo\s*(#.*)?$]], [[^\s*done\b]] },
        { [[\bcase\b.*\bin\s*(#.*)?$]], [[^\s*esac\b]] },
      },
      build = "bash -n $f",
      -- x.sh: line 3: syntax error ...
      errors = { [[^(.+?): line (\d+):]] },

      keywords = w [[
        case coproc do done elif else esac fi for function if in select then
        time until while
      ]],
      builtins = w [[
        alias bg break builtin cd command continue declare dirs echo eval exec
        exit export false fg getopts hash jobs kill let local mapfile popd
        printf pushd pwd read readarray readonly return set shift shopt source
        test trap true type typeset ulimit umask unalias unset wait
      ]],
      strings = {
        { '"', '"', escape = "\\", multiline = true },
        { "'", "'", multiline = true },
      },
      rules = {
        { [[\$\{[^}]*\}]], "variable" },               -- ${name}
        { [[\$[A-Za-z_][A-Za-z0-9_]*]], "variable" },  -- $name
        { [==[\$[0-9#?@*$!-]]==], "variable" },             -- $1 $# $?
      },
    })

    ctx.language("make", {
      name = "Makefile",
      files = { "Makefile", "makefile", "GNUmakefile", "*.mk", "*.mak" },
      comment = "#",
      treesitter = {
        grammar = ctx.dir .. "/grammars/make",
        query_file = ctx.dir .. "/queries/make.scm",
      },
      symbols = { { [[^([\w./%$() -]*[\w./%$()])\s*::?(?!=)]], "target" } },
      build = "make",
      word_chars = "-",
      keywords = w [[
        define endef else endif export ifdef ifeq ifndef ifneq include
        -include sinclude override private undefine unexport vpath
      ]],
      rules = {
        { [[\$\([^)]*\)]], "variable" },                  -- $(VAR) $(wildcard ..)
        { [[\$\{[^}]*\}]], "variable" },
        { [==[\$[@<^?*%+|]]==], "variable" },                -- automatic variables
        { [[^[^\s#:=]+(?=\s*::?(\s|$|[^=]))]], "type" },  -- targets
      },
    })
  end,
}
