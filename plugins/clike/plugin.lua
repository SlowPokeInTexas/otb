-- C and the languages that borrow its comments and braces.
local braces = { [[\{]], [[\}]] }
local cpp_if = { [[^\s*#\s*if]], [[^\s*#\s*endif]] }

local dq = { '"', '"', escape = "\\" }
local sq = { "'", "'", escape = "\\" }

-- words: split a space-separated list
local function w(s)
  local t = {}
  for x in s:gmatch("%S+") do t[#t + 1] = x end
  return t
end

-- the outline without ctags: types, keyword functions (function, func, fn,
-- fun) and C-style definitions (a name and its arguments ending the line)
local not_kw = [=[(?!(?:if|else|while|for|foreach|switch|catch|return|case|do|new|delete|throw|sizeof|using)\b)]=]
local generic_symbols = {
  { [=[^\s*(?:(?:public|private|protected|internal|static|abstract|final|sealed|partial|export|default|pub(?:\([^)]*\))?|data|open|inline|value)\s+)*(?:class|struct|interface|enum|trait|union|object|record|protocol|namespace)\s+([\w:]+)(?!\s*;)]=], "class" },
  { [=[^\s*(?:(?:export|default|async|pub(?:\([^)]*\))?|public|private|protected|internal|static|override|open|inline|suspend|unsafe|const|extern)\s+)*(?:function\*?|func|fn|fun)\s+(?:\([^)]*\)\s*)?([\w.]+)]=], "function" },
  { "^\\s*" .. not_kw .. [=[(?:[\w:<>,*&~\[\]]+\s+)+[*&]*]=] .. not_kw .. [=[([\w:~]+)\s*\([^;=]*\)\s*(?:const\s*)?(?:noexcept\s*)?(?:override\s*)?(?:throws\s+[\w., ]+)?\{?\s*$]=], "function" },
}

local function lang(name, files, extra)
  local spec = {
    name = name, files = files,
    comment = "//", block_comment = { "/*", "*/" },
    folds = { braces },
    strings = { dq, sq },
    -- the outline: universal ctags when it is installed, else the patterns
    ctags = true,
    symbols = generic_symbols,
    scope_separator = ":",
  }
  for k, v in pairs(extra or {}) do spec[k] = v end
  return spec
end

local c_keywords = w [[
  auto break case const continue default do else enum extern for goto if
  inline register restrict return sizeof static struct switch typedef union
  volatile while _Alignas _Alignof _Atomic _Generic _Noreturn _Static_assert
  _Thread_local
]]
local c_types = w [[
  char double float int long short signed unsigned void _Bool _Complex bool
  size_t ssize_t ptrdiff_t intptr_t uintptr_t off_t time_t wchar_t FILE
  int8_t int16_t int32_t int64_t uint8_t uint16_t uint32_t uint64_t
]]
local c_constants = w "NULL true false EOF stdin stdout stderr errno"
local c_builtins = w [[
  printf fprintf sprintf snprintf scanf sscanf puts putchar getchar malloc
  calloc realloc free memcpy memmove memset memcmp strlen strcpy strncpy strcmp
  strncmp strcat strncat strchr strrchr strstr strdup fopen fclose fread fwrite
  fgets fputs fflush fseek ftell exit abort assert atoi atol strtol strtoul
  qsort bsearch
]]
local c_rules = {
  { [[^\s*#\s*include\s*<[^>]*>]], "preprocessor" },
  { [[^\s*#\s*\w+]], "preprocessor" },
}

local function concat(...)
  local r = {}
  for _, t in ipairs({ ... }) do for _, x in ipairs(t) do r[#r + 1] = x end end
  return r
end

return {
  version = "1.5",
  description = "C, C++, C#, Java, JavaScript, TypeScript, Go, Rust, Swift, Kotlin, PHP, CSS, JSON",
  api = 1,
  activate = function(ctx)
    -- tree-sitter for the outline: grammars/<name> (built by
    -- tools/build-treesitter.sh) and the outline query queries/<name>.scm
    local function ts(name)
      return {
        grammar = ctx.dir .. "/grammars/" .. name,
        query_file = ctx.dir .. "/queries/" .. name .. ".scm",
      }
    end
    -- tree-sitter for the tags of edited files: grammars/<name> with the
    -- tags query queries/<name>-tags.scm, for files matching files (all
    -- when nil); a language without tags rules gets its tags from ctags
    local function tags(name, files)
      return {
        grammar = ctx.dir .. "/grammars/" .. name,
        query_file = ctx.dir .. "/queries/" .. name .. "-tags.scm",
        files = files,
      }
    end
    local function with_tags(t, rules)
      t.tags = rules
      return t
    end

    -- language servers: the first one installed is used, once per project
    -- root (the nearest directory holding a root marker)
    local function servers(id, list)
      local r = {}
      for i, s in ipairs(list) do
        local c = {}
        for k, v in pairs(s) do c[k] = v end
        c.language_id = id
        r[i] = c
      end
      return r
    end
    local c_family = {
      -- clice (https://github.com/clice-io/clice): "clice serve" speaks LSP
      -- on stdin/stdout; it reads clice.toml / .clice/config.toml and the
      -- compile_commands.json files in the root and its subdirectories
      { command = "clice", args = { "serve" },
        root_markers = { "clice.toml", ".clice", "compile_commands.json", "CMakeLists.txt", ".git" } },
      -- include_dirs: the project's include directories (Project > C/C++
      -- Include Directories) as -I flags in clangd's fallbackFlags, used for
      -- files no compile_commands.json or compile_flags.txt covers
      { command = "clangd", args = { "--background-index" },
        root_markers = { "compile_commands.json", "compile_flags.txt", ".clangd", ".git" },
        include_dirs = "fallbackFlags" },
    }
    local ts_server = {
      { command = "typescript-language-server", args = { "--stdio" },
        root_markers = { "tsconfig.json", "jsconfig.json", "package.json", ".git" } },
    }

    ctx.language("c", lang("C", { "*.c", "*.h" }, {
      -- a header may be C++ (classes): headers are read as C++, like ctags
      treesitter = with_tags(ts("c"), { tags("cpp", { "*.h" }), tags("c") }),
      lsp = servers("c", c_family),
      folds = { braces, cpp_if }, build = "make",
      keywords = c_keywords, types = c_types, constants = c_constants,
      builtins = c_builtins, rules = c_rules,
    }))

    ctx.language("cpp", lang("C++", { "*.cpp", "*.cc", "*.cxx", "*.hpp", "*.hh", "*.hxx", "*.ino" }, {
      treesitter = with_tags(ts("cpp"), { tags("cpp") }),
      lsp = servers("cpp", c_family),
      folds = { braces, cpp_if }, build = "make",
      keywords = concat(c_keywords, w [[
        alignas alignof and and_eq asm bitand bitor catch class compl concept
        consteval constexpr constinit const_cast co_await co_return co_yield
        decltype delete dynamic_cast explicit export final friend mutable
        namespace new noexcept not not_eq operator or or_eq override private
        protected public reinterpret_cast requires static_assert static_cast
        template this thread_local throw try typeid typename using virtual xor
        xor_eq
      ]]),
      types = concat(c_types, w [[
        char8_t char16_t char32_t std string wstring string_view vector array
        map unordered_map set unordered_set list deque pair tuple optional
        variant unique_ptr shared_ptr weak_ptr function
      ]]),
      constants = concat(c_constants, w "nullptr"),
      builtins = concat(c_builtins, w "cout cin cerr endl move forward make_unique make_shared"),
      rules = concat({ { [[R"\(.*?\)"]], "string" } }, c_rules),
    }))

    ctx.language("csharp", lang("C#", { "*.cs" }, {
      treesitter = ts("c_sharp"),
      lsp = servers("csharp", { { command = "csharp-ls", root_markers = { ".git" } } }),
      build = "dotnet build",
      keywords = w [[
        abstract as async await base break case catch checked class const
        continue default delegate do else enum event explicit extern finally
        fixed for foreach get goto if implicit in init interface internal is
        lock namespace new operator out override params private protected
        public readonly record ref return sealed set sizeof stackalloc static
        struct switch this throw try typeof unchecked unsafe using value var
        virtual volatile when where while yield
      ]],
      types = w [[
        bool byte char decimal double dynamic float int long nint nuint object
        sbyte short string uint ulong ushort void String Object List Dictionary
        Task
      ]],
      constants = w "true false null",
      rules = {
        { [[@"(""|[^"])*"]], "string" },
        { [[^\s*#\s*\w+]], "preprocessor" },
      },
    }))

    ctx.language("java", lang("Java", { "*.java" }, {
      treesitter = ts("java"),
      lsp = servers("java", { { command = "jdtls", root_markers = { "pom.xml", "build.gradle", "build.gradle.kts", ".git" } } }),
      keywords = w [[
        abstract assert break case catch class const continue default do else
        enum extends final finally for goto if implements import instanceof
        interface native new non-sealed package permits private protected
        public record return sealed static strictfp super switch synchronized
        this throw throws transient try var volatile while yield
      ]],
      types = w [[
        boolean byte char double float int long short void String Object
        Integer Long Double Float Boolean Character List Map Set ArrayList
        HashMap
      ]],
      constants = w "true false null",
      strings = { { '"""', '"""', escape = "\\", multiline = true }, dq, sq },
      rules = { { [[@\w+]], "preprocessor" } },
    }))

    local js_keywords = w [[
      async await break case catch class const continue debugger default
      delete do else export extends finally for from function get if import
      in instanceof let new of return set static super switch this throw try
      typeof var void while with yield
    ]]
    local js_builtins = w [[
      console window document globalThis Math JSON Object Array String Number
      Boolean Promise Map Set WeakMap Symbol Date RegExp Error require module
      exports process
    ]]
    local js_strings = { { "`", "`", escape = "\\", multiline = true }, dq, sq }
    ctx.language("javascript", lang("JavaScript", { "*.js", "*.mjs", "*.cjs", "*.jsx" }, {
      treesitter = ts("javascript"),
      lsp = servers("javascript", ts_server),
      first_line = [[^#!.*\bnode\b]],
      keywords = js_keywords, builtins = js_builtins, strings = js_strings,
      constants = w "true false null undefined NaN Infinity",
    }))
    local typescript = lang("TypeScript", { "*.ts", "*.mts", "*.cts" }, {
      treesitter = ts("typescript"),
      lsp = servers("typescript", ts_server),
      keywords = concat(js_keywords, w [[
        abstract as declare enum implements infer interface is keyof
        namespace override private protected public readonly satisfies type
      ]]),
      types = w "any unknown never string number boolean void object bigint symbol",
      builtins = js_builtins, strings = js_strings,
      constants = w "true false null undefined NaN Infinity",
      rules = { { [[@\w+]], "preprocessor" } },
    })
    ctx.language("typescript", typescript)

    -- .tsx: TypeScript with JSX, which has a grammar of its own
    local tsx = {}
    for k, v in pairs(typescript) do tsx[k] = v end
    tsx.name, tsx.files, tsx.treesitter = "TSX", { "*.tsx" }, ts("tsx")
    tsx.lsp = servers("typescriptreact", ts_server)
    ctx.language("tsx", tsx)

    ctx.language("go", lang("Go", { "*.go" }, {
      treesitter = ts("go"),
      lsp = servers("go", { { command = "gopls", root_markers = { "go.work", "go.mod", ".git" } } }),
      build = "go build ./...",
      keywords = w [[
        break case chan const continue default defer else fallthrough for func
        go goto if import interface map package range return select struct
        switch type var
      ]],
      types = w [[
        any bool byte comparable complex64 complex128 error float32 float64 int
        int8 int16 int32 int64 rune string uint uint8 uint16 uint32 uint64
        uintptr
      ]],
      constants = w "true false nil iota",
      builtins = w [[
        append cap clear close complex copy delete imag len make max min new
        panic print println real recover
      ]],
      strings = { { "`", "`" , multiline = true }, dq, sq },
    }))

    ctx.language("rust", lang("Rust", { "*.rs" }, {
      treesitter = ts("rust"),
      lsp = servers("rust", { { command = "rust-analyzer", root_markers = { "Cargo.toml", ".git" } } }),
      build = "cargo build",
      errors = { [[^\s*--> (.+?):(\d+):(\d+)]] },   -- rustc puts the place on its own line
      keywords = w [[
        as async await break const continue crate dyn else enum extern fn for
        if impl in let loop match mod move mut pub ref return self Self static
        struct super trait type union unsafe use where while macro_rules
      ]],
      types = w [[
        bool char f32 f64 i8 i16 i32 i64 i128 isize u8 u16 u32 u64 u128 usize
        str String Vec Option Result Box Rc Arc RefCell HashMap HashSet
      ]],
      constants = w "true false None Some Ok Err",
      strings = { { '"', '"', escape = "\\", multiline = true } },
      rules = {
        { [[r#*"[^"]*"#*]], "string" },
        { [[b?'(\\.|[^\\'])']], "string" },     -- 'a' '\n' (before lifetimes)
        { [['[A-Za-z_]\w*]], "type" },          -- lifetimes: 'a 'static
        { [[\b[a-z_][a-z0-9_]*!]], "builtin" }, -- macros: println! vec!
        { [==[#!?\[[^\]]*\]]==], "preprocessor" }, -- attributes
      },
    }))

    ctx.language("swift", lang("Swift", { "*.swift" }, {
      lsp = servers("swift", { { command = "sourcekit-lsp", root_markers = { "Package.swift", ".git" } } }),
      keywords = w [[
        actor any as associatedtype async await break case catch class
        continue default defer deinit do else enum extension fallthrough
        fileprivate for func guard if import in init inout internal is let
        open operator private protocol public repeat rethrows return self Self
        some static struct subscript super switch throw throws try typealias
        var where while
      ]],
      types = w "Int Int8 Int16 Int32 Int64 UInt Double Float String Bool Character Array Dictionary Set Optional Void Any",
      constants = w "true false nil",
      strings = { { '"""', '"""', escape = "\\", multiline = true }, dq },
      rules = { { [[@\w+]], "preprocessor" }, { [[#\w+]], "preprocessor" } },
    }))

    ctx.language("kotlin", lang("Kotlin", { "*.kt", "*.kts" }, {
      lsp = servers("kotlin", { { command = "kotlin-language-server",
        root_markers = { "settings.gradle", "settings.gradle.kts", "build.gradle.kts", ".git" } } }),
      keywords = w [[
        abstract actual annotation as break by catch class companion const
        constructor continue crossinline data do else enum expect external
        final finally for fun get if import in infix init inline inner
        interface internal is lateinit noinline object open operator out
        override package private protected public reified return sealed set
        super suspend tailrec this throw try typealias val value var vararg
        when where while
      ]],
      types = w "Int Long Short Byte Double Float Boolean Char String Unit Any Nothing List MutableList Map Set Array",
      constants = w "true false null",
      strings = { { '"""', '"""', multiline = true }, dq, sq },
      rules = { { [[@\w+]], "preprocessor" } },
    }))

    ctx.language("php", lang("PHP", { "*.php", "*.phtml" }, {
      treesitter = ts("php"),
      lsp = servers("php", { { command = "intelephense", args = { "--stdio" }, root_markers = { "composer.json", ".git" } }, { command = "phpactor", args = { "language-server" }, root_markers = { "composer.json", ".git" } } }),
      case_sensitive = false,
      line_comments = { "#" },
      keywords = w [[
        abstract and array as break callable case catch class clone const
        continue declare default do echo else elseif empty enddeclare endfor
        endforeach endif endswitch endwhile enum extends final finally fn for
        foreach function global goto if implements include include_once
        instanceof insteadof interface isset list match namespace new or print
        private protected public readonly require require_once return static
        switch throw trait try unset use var while xor yield
      ]],
      types = w "int float string bool array object mixed void never iterable self parent",
      constants = w "true false null __CLASS__ __DIR__ __FILE__ __FUNCTION__ __LINE__ __METHOD__ __NAMESPACE__",
      rules = {
        { [[\$[A-Za-z_]\w*]], "variable" },
        { [[<\?php|<\?=|\?>]], "preprocessor" },
      },
    }))

    ctx.language("css", lang("CSS", { "*.css", "*.scss", "*.less" }, {
      lsp = servers("css", { { command = "vscode-css-language-server", args = { "--stdio" },
        root_markers = { "package.json", ".git" } } }),
      comment = "", case_sensitive = false, word_chars = "-",
      constants = w [[
        auto none inherit initial unset revert important block inline flex grid
        absolute relative fixed sticky solid dashed dotted bold normal italic
        transparent
      ]],
      rules = {
        { [[#[0-9a-fA-F]{3,8}\b]], "number" },
        { [[@[\w-]+]], "preprocessor" },
        { [[^\s+[a-zA-Z-]+(?=\s*:)]], "keyword" },   -- indented property: value
        { [[\$[\w-]+]], "variable" },                 -- SCSS variables
        { [[--[\w-]+]], "variable" },                 -- custom properties
      },
    }))

    ctx.language("json", lang("JSON", { "*.json", "*.jsonc", ".prettierrc", ".eslintrc" }, {
      lsp = servers("json", { { command = "vscode-json-language-server", args = { "--stdio" },
        root_markers = { "package.json", ".git" } } }),
      comment = "", strings = { dq },   -- /* */ stays for JSON with comments
      constants = w "true false null",
      rules = { { [["(\\.|[^"\\])*"(?=\s*:)]], "keyword" } },   -- keys
    }))
  end,
}
