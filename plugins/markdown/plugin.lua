-- Markdown: colours for headings, emphasis, code, links, lists, quotes and
-- tables; an outline of the headings, nested by level; folds for fenced
-- code, HTML comments and <details> blocks.
--
-- The lexer's token kinds stand for Markdown's parts:
--   keyword       headings (# ... and === / --- underlines)
--   string        `code` and ``` / ~~~ fenced blocks
--   type          **bold**
--   variable      *italic* and _italic_
--   preprocessor  links, images, link definitions and URLs
--   operator      list markers, rules (---), table pipes
--   comment       > quotes, ~~strikethrough~~, <!-- comments -->
--   builtin       HTML tags
--   constant      \escapes and &entities;
--   number        tables: the | between cells and the |---|---| row
-- Plain text, numbers and punctuation in prose stay the normal colour.
--
-- Tables are shown with their columns lined up (align_tables; the
-- table_view option turns it off) without changing the text.
-- md_align_table lines up the columns of the table at the cursor, and
-- md_align_tables every table in the file (Text menu): each cell padded
-- to its column's widest, honouring the :--- / :---: / ---: alignment.

return {
  version = "1.0",
  description = "Markdown",
  api = 1,
  activate = function(ctx)
    ctx.language("markdown", {
      name = "Markdown",
      files = { "*.md", "*.markdown", "*.mdown", "*.mkd", "*.mkdn", "*.mdx" },
      block_comment = { "<!--", "-->" },
      align_tables = true,                   -- tables shown lined up
      -- the outline: headings, # inside ## inside ### (not in code blocks)
      symbols = {
        { [=[^\s{0,3}(#{1,6})\s+(.*?)\s*#*\s*$]=], "heading" },
      },
      folds = {
        { [=[^\s*```\S]=], [=[^\s*```\s*$]=] },     -- ```lang ... ```
        { [=[^\s*~~~\S]=], [=[^\s*~~~\s*$]=] },
        { [=[^\s*<!--\s*$]=], [=[-->]=] },
        { [=[<details\b]=], [=[</details>]=] },
      },
      strings = {
        { "```", "```", multiline = true },
        { "~~~", "~~~", multiline = true },
      },
      rules = {
        -- whole-line structures
        { [=[^\s{0,3}#{1,6}(\s.*)?$]=], "keyword" },             -- # Heading
        { [=[^\s{0,3}(=+|-+)\s*$]=], "keyword" },                 -- setext underline
        { [=[^\s{0,3}([*_])(\s*\1){2,}\s*$]=], "operator" },     -- *** rule
        { [=[^\s*>.*$]=], "comment" },                            -- > quote
        { [=[^\s{0,3}\[[^\]]+\]:\s+\S.*$]=], "preprocessor" },  -- [ref]: url
        { [=[^\s*\|?\s*:?-{3,}:?\s*(\|\s*:?-{3,}:?\s*)+\|?\s*$]=], "number" }, -- |---|---|
        { [=[^\s*(?:[-*+]|\d{1,9}[.)])\s+\[[ xX]\]\s]=], "operator" }, -- - [x] task
        { [=[^\s*(?:[-*+]|\d{1,9}[.)])\s]=], "operator" },       -- - item / 1. item
        -- inline
        { [=[``(?:[^`]|`[^`])+``]=], "string" },                  -- ``code with ` in it``
        { [=[`[^`]+`]=], "string" },                              -- `code`
        { [=[!?\[[^\]]*\]\([^)\s]*(?:\s+"[^"]*")?\)]=], "preprocessor" }, -- [text](url)
        { [=[!?\[[^\]]+\]\[[^\]]*\]]=], "preprocessor" },        -- [text][ref]
        { [=[<(?:https?|ftp|mailto):[^>\s]+>]=], "preprocessor" }, -- <https://...>
        { [=[\bhttps?://[^\s)>\]]+]=], "preprocessor" },          -- bare URL
        { [=[\*\*\*[^*\s](?:[^*]*[^*\s])?\*\*\*]=], "type" },     -- ***bold italic***
        { [=[\*\*[^*\s](?:[^*]*[^*\s])?\*\*]=], "type" },         -- **bold**
        { [=[\b__[^_\s](?:[^_]*[^_\s])?__\b]=], "type" },          -- __bold__
        { [=[\*[^*\s](?:[^*]*[^*\s])?\*]=], "variable" },         -- *italic*
        { [=[\b_[^_\s](?:[^_]*[^_\s])?_\b]=], "variable" },        -- _italic_
        { [=[~~[^~]+~~]=], "comment" },                           -- ~~struck~~
        { [=[</?[A-Za-z][\w-]*(?:\s[^>]*)?/?>]=], "builtin" },   -- <tag>
        { [=[&(?:#\d+|#x[0-9A-Fa-f]+|\w+);]=], "constant" },     -- &amp;
        { [=[\\[^\w\s]]=], "constant" },        -- \* escape
        { [=[\|]=], "number" },                                   -- table cell
        -- prose: numbers and punctuation are just text (not ` < ~, which
        -- start code fences and comments)
        { [=[\d+(?:[.,:]\d+)*]=], "text" },
        { [=[[^\w\s`<~]+]=], "text" },
      },
    })

    ---------------------------------------------------------- tables

    -- the cells of a table row: split at |, but not at \| or inside `code`
    local function cells(line)
      local s = line:match("^%s*(.-)%s*$")
      local out, cur = {}, {}
      local i, n = 1, #s
      local code = 0          -- the length of the backtick run that opened code
      local lead = s:sub(1, 1) == "|"
      if lead then i = 2 end
      local ended_on_pipe = false
      while i <= n do
        local c = s:sub(i, i)
        ended_on_pipe = false
        if c == "\\" and code == 0 and i < n then
          cur[#cur + 1] = s:sub(i, i + 1)
          i = i + 2
        elseif c == "`" then
          local j = i
          while j <= n and s:sub(j, j) == "`" do j = j + 1 end
          local run = j - i
          if code == 0 then code = run elseif code == run then code = 0 end
          cur[#cur + 1] = s:sub(i, j - 1)
          i = j
        elseif c == "|" and code == 0 then
          out[#out + 1] = table.concat(cur):match("^%s*(.-)%s*$")
          cur = {}
          ended_on_pipe = true
          i = i + 1
        else
          cur[#cur + 1] = c
          i = i + 1
        end
      end
      if not ended_on_pipe then
        out[#out + 1] = table.concat(cur):match("^%s*(.-)%s*$")
      end
      return out
    end

    local function is_separator(line)
      if not line:find("|", 1, true) then return false end
      local c = cells(line)
      if #c == 0 then return false end
      for _, x in ipairs(c) do
        if not x:match("^:?%-+:?$") then return false end
      end
      return true
    end

    local function width(s)
      return utf8.len(s) or #s
    end

    -- the lines of table rows: lines first..last, aligned
    local function align(rows)
      local t, cols = {}, 0
      for i, line in ipairs(rows) do
        t[i] = cells(line)
        if #t[i] > cols then cols = #t[i] end
      end
      local how = {}
      for k = 1, cols do
        local x = t[2][k] or "---"
        local l, r = x:sub(1, 1) == ":", x:sub(-1) == ":"
        how[k] = (l and r) and "c" or r and "r" or l and "l" or ""
      end
      local w = {}
      for k = 1, cols do
        w[k] = 3
        for i = 1, #t do
          if i ~= 2 then w[k] = math.max(w[k], width(t[i][k] or "")) end
        end
      end
      local indent = rows[1]:match("^(%s*)")
      local out = {}
      for i = 1, #t do
        local parts = {}
        for k = 1, cols do
          local x = t[i][k] or ""
          if i == 2 then
            local d = w[k]
            if how[k] == "c" then x = ":" .. string.rep("-", d - 2) .. ":"
            elseif how[k] == "r" then x = string.rep("-", d - 1) .. ":"
            elseif how[k] == "l" then x = ":" .. string.rep("-", d - 1)
            else x = string.rep("-", d) end
          else
            local pad = w[k] - width(x)
            if how[k] == "r" then x = string.rep(" ", pad) .. x
            elseif how[k] == "c" then
              local a = pad // 2
              x = string.rep(" ", a) .. x .. string.rep(" ", pad - a)
            else x = x .. string.rep(" ", pad) end
          end
          parts[k] = x
        end
        out[i] = indent .. "| " .. table.concat(parts, " | ") .. " |"
      end
      return out
    end

    -- aligns the table on lines first..last; true if it changed
    local function align_lines(first, last)
      local rows = {}
      for n = first, last do rows[#rows + 1] = ed.line(n) end
      local new = align(rows)
      local changed = false
      for i, line in ipairs(new) do
        if line ~= rows[i] then
          ed.set_line(first + i - 1, line)
          changed = true
        end
      end
      return changed
    end

    -- the table around line n: first, last (nil when n is not in one)
    local function table_at(n)
      local function row(k)
        local l = ed.line(k)
        return l and l:find("|", 1, true) and not l:match("^%s*$")
      end
      if not row(n) then return nil end
      local first, last = n, n
      while first > 1 and row(first - 1) do first = first - 1 end
      while last < ed.line_count() and row(last + 1) do last = last + 1 end
      if last - first < 1 or not is_separator(ed.line(first + 1)) then return nil end
      return first, last
    end

    ctx.command("md_align_table", function()
      local n = ed.pos()
      local first, last = table_at(n)
      if not first then
        ui.message("The cursor is not in a Markdown table (a row of | cells, then a |---| row).")
        return
      end
      if align_lines(first, last) then
        ui.message(("Table aligned: %d rows."):format(last - first))
      else
        ui.message("The table is aligned already.")
      end
    end, "Line up the columns of the Markdown table at the cursor.")

    ctx.command("md_align_tables", function()
      local n, count, fence = 1, 0, nil
      while n <= ed.line_count() do
        local l = ed.line(n)
        local f = l:match("^%s*(```)") or l:match("^%s*(~~~)")
        if f then
          if fence == nil then fence = f elseif fence == f then fence = nil end
          n = n + 1
        elseif fence == nil and l:find("|", 1, true) and n < ed.line_count()
            and is_separator(ed.line(n + 1)) then
          local first, last = table_at(n)
          if first then
            if align_lines(first, last) then count = count + 1 end
            n = last + 1
          else
            n = n + 1
          end
        else
          n = n + 1
        end
      end
      ui.message(count == 0 and "Every table is aligned already."
        or ("Aligned %d table%s."):format(count, count == 1 and "" or "s"))
    end, "Line up the columns of every Markdown table in the file (not in code blocks).")

    ctx.menu("Text", "-")
    ctx.menu("Text", "Align Markdown &Table", "md_align_table")
    ctx.menu("Text", "Align All Markdown Tables", "md_align_tables")
  end,
}
