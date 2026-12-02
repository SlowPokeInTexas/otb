local function w(s)
  local t = {}
  for x in s:gmatch("%S+") do t[#t + 1] = x end
  return t
end

return {
  version = "1.4",
  description = "Pascal (Free Pascal, Delphi, Lazarus)",
  api = 1,
  activate = function(ctx)
    ctx.language("pascal", {
      name = "Pascal",
      files = { "*.pas", "*.pp", "*.p", "*.inc", "*.lpr", "*.dpr", "*.dpk" },
      comment = "//",
      block_comment = { { "{", "}" }, { "(*", "*)" } },
      folds = { { [[(?i)\b(begin|case|try|asm|record)\b]], [[(?i)\bend\b]] } },
      build = "fpc $f",
      -- file.pas(12,5) Error: ...
      errors = { [[^(.+?)\((\d+),(\d+)\) (Error|Fatal|Warning|Note|Hint):]] },

      -- pasls (Pascal language server, built on the Lazarus CodeTools)
      lsp = { command = "pasls", root_markers = { ".git" } },
      -- the outline: sections, types and routines (TFoo.Bar goes under TFoo);
      -- ctags' Pascal parser finds routines only, so the patterns are used
      treesitter = {
        grammar = ctx.dir .. "/grammars/pascal",
        query_file = ctx.dir .. "/queries/pascal.scm",
        nested_comments = true,   -- FPC's nested brace comments
        -- the grammar trips on directives in some places (before a
        -- routine's var block); reading them as blanks parses every branch
        blank_directives = true,
      },
      symbols = {
        { [[(?i)^\s*(interface|implementation|initialization|finalization)\s*$]], "section" },
        { [[(?i)^\s*(\w+)\s*=\s*(?:packed\s+)?(?:class|object|record|interface)\b(?!\s*(?:;|of\b))]], "class" },
        { [[(?i)^\s*(\w+)\s*=\s*\(]], "enum" },
        { [[(?i)^\s*(?:class\s+)?(?:procedure|function|constructor|destructor|operator)\s+([\w.]+)]], "function" },
      },
      scope_separator = ".",
      outline_nesting = "symbols",

      case_sensitive = false,
      keywords = w [[
        absolute abstract and array as asm begin case cdecl class const
        constructor default deprecated destructor dispinterface div do downto
        dynamic else end except experimental export exports external file
        finalization finally for forward function generic goto helper if
        implementation in inherited initialization inline interface is label
        library message mod not object of on operator or out overload override
        packed platform private procedure program property protected public
        published raise record register reintroduce repeat resourcestring
        sealed set shl shr specialize static stdcall strict then threadvar to
        try type unit until uses var virtual while with xor
      ]],
      types = w [[
        ansichar ansistring boolean byte bytebool cardinal char comp currency
        double extended int64 integer longbool longint longword nativeint
        nativeuint pansichar pchar pointer ptrint ptruint pwidechar qword real
        shortint shortstring single sizeint smallint string text tclass
        tobject tstringlist tlist unicodestring variant widechar widestring
        word wordbool
      ]],
      constants = w "true false nil maxint",
      builtins = w [[
        abs addr append assign assigned blockread blockwrite break chr close
        concat continue copy dec delete dispose eof exclude exit fillchar
        format freeandnil freemem getmem halt hi high inc include insert
        inttostr length lo low move new odd ord pos pred raiseexception read
        readln reset result rewrite round self setlength sizeof str strtoint
        succ trunc val write writeln
      ]],
      strings = { "'" },     -- 'it''s' lexes as two strings next to each other
      rules = {
        { [[\{\$[^}]*\}]], "preprocessor" },        -- {$mode objfpc}
        { [[\(\*\$.*?\*\)]], "preprocessor" },
        { [[\$[0-9A-Fa-f]+]], "number" },           -- $FF
        { [[%[01]+]], "number" },                   -- %1010
        { [[&[0-7]+]], "number" },                  -- &17
        { [[#\$?[0-9A-Fa-f]+]], "string" },         -- #13 #$0A
      },
    })
  end,
}
