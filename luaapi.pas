unit luaapi;

{ The Lua API.

  Every function here is a thin wrapper over the Pascal routines the
  editor's own commands use (edcore, cmdbrief, cmdextra, main), so a script
  behaves exactly like the built-in commands. Built-in commands themselves
  are reachable as cmd.<name>().

  ed.*   the current window / buffer: caret, text, marks, search, scrap
  buf.*  buffer list
  win.*  tiled windows
  ui.*   message line, prompts, key reading, pickers, file dialogs
  app.*  keymap, menu, running commands, macros, options, exit

  Positions are (line, col), 1-based. Columns are screen columns: tabs are
  expanded and the caret may sit past the end of a line (virtual space),
  as in Brief. Text uses "\n" line breaks. }

{$mode objfpc}{$H+}
{ event handlers and callbacks keep their signatures, used or not }
{$WARN 5024 OFF}

interface

uses
  luahost, LazVersion;

procedure RegisterLuaApi(H: TLuaHost);

implementation

uses
  Classes, SysUtils, Math, Graphics, Dialogs, Clipbrd, StrUtils, LazFileUtils,
  SynEdit, SynEditTypes, SynEditKeyCmds, SynEditHighlighter, Menus, lua54, main, editorframe, buffers,
  winlayout, mdiwin, keynames, largefile, menubar, edcore, commands, cmdbrief, cmdextra, cmdtools,
  keymaps, folding, cmdfold, context, languages, syntax, projpane, gutter, msgpane, outline, treesitter, appearance, lsp, bookmarks, filewatch, openfiles, tagindex, taggen, calcdlg, about, diagnostics, options, settings, tagfirst, searchrace, tagfresh, viewtabs, viewcmds, includes, Forms, ComCtrls
  {$IF laz_fullversion >= 4990000}, LazEditTextAttributes{$ENDIF};

{ again: compiling the units above can reset it (a uses cycle) }
{$WARN 5024 OFF}

type
  { Lazarus 5 (trunk 4.99 on) changed the type of a token's highlighter attribute }
  {$IF laz_fullversion >= 4990000}
  TTokenAttr = TLazEditTextAttribute;
  {$ELSE}
  TTokenAttr = TSynHighlighterAttributes;
  {$ENDIF}

function BufById(L: Plua_State; I: Integer): TBuffer;
begin
  if ArgIsNil(L, I) then
    Result := CurBuffer
  else
    Result := BufferById(ArgInt(L, I));
end;

function DirArg(L: Plua_State; I: Integer): TDirection;
begin
  Result := StrToDirection(ArgStr(L, I));
end;

function SearchOpts(L: Plua_State; I: Integer): TSearchOptions;
begin
  Result.Backward := TableBool(L, I, 'backward', False);
  Result.Regex := TableBool(L, I, 'regex', False);
  Result.MatchCase := TableBool(L, I, 'case', True);
  Result.WholeWord := TableBool(L, I, 'word', False);
  Result.Skip := TableBool(L, I, 'skip', False);
end;

{ ---------------- ed ---------------- }

function ed_pos(L: Plua_State): Integer;
begin
  PushInt(L, CurLine);
  PushInt(L, CurCol);
  Result := 2;
end;

function ed_move_to(L: Plua_State): Integer;
begin
  MoveTo(ArgInt(L, 1), OptInt(L, 2, 0));
  Result := 0;
end;

function ed_line_count(L: Plua_State): Integer;
begin
  PushInt(L, LineCount);
  Result := 1;
end;

function ed_line(L: Plua_State): Integer;
var
  N: Int64;
begin
  N := OptInt(L, 1, CurLine);
  if HasLine(N) then PushStr(L, LineText(N)) else lua_pushnil(L);
  Result := 1;
end;

function ed_line_length(L: Plua_State): Integer;
begin
  PushInt(L, LineLength(OptInt(L, 1, CurLine)));
  Result := 1;
end;

function ed_set_line(L: Plua_State): Integer;
begin
  SetLineText(ArgInt(L, 1), ArgStr(L, 2));
  Result := 0;
end;

function ed_insert(L: Plua_State): Integer;
begin
  InsertText(ArgStr(L, 1));
  Result := 0;
end;

function ed_insert_at(L: Plua_State): Integer;
begin
  InsertTextAt(ArgInt(L, 1), ArgInt(L, 2), ArgStr(L, 3));
  Result := 0;
end;

function ed_text(L: Plua_State): Integer;
begin
  PushStr(L, GetText(ArgInt(L, 1), ArgInt(L, 2), ArgInt(L, 3), ArgInt(L, 4)));
  Result := 1;
end;

function ed_delete(L: Plua_State): Integer;
begin
  DeleteText(ArgInt(L, 1), ArgInt(L, 2), ArgInt(L, 3), ArgInt(L, 4));
  Result := 0;
end;

function ed_delete_lines(L: Plua_State): Integer;
begin
  DeleteLines(ArgInt(L, 1), OptInt(L, 2, ArgInt(L, 1)));
  Result := 0;
end;

function ed_cmd(L: Plua_State): Integer;
begin
  EdCommandByName(ArgStr(L, 1));
  Result := 0;
end;

function ed_top_line(L: Plua_State): Integer;
begin
  PushInt(L, TopLine);
  Result := 1;
end;

function ed_set_top_line(L: Plua_State): Integer;
begin
  SetTopLine(ArgInt(L, 1));
  Result := 0;
end;

function ed_window_lines(L: Plua_State): Integer;
begin
  PushInt(L, WindowLines);
  Result := 1;
end;

function ed_insert_mode(L: Plua_State): Integer;
begin
  PushBool(L, Ed.InsertMode);
  Result := 1;
end;

function ed_set_insert_mode(L: Plua_State): Integer;
begin
  Ed.InsertMode := ArgBool(L, 1);
  Result := 0;
end;

function ed_mark(L: Plua_State): Integer;
begin
  SetMark(StrToMarkMode(OptStr(L, 1, '')));
  Result := 0;
end;

function ed_mark_mode(L: Plua_State): Integer;
begin
  if MarkMode = mmNone then
    lua_pushnil(L)
  else
    PushStr(L, MarkModeToStr(MarkMode));
  Result := 1;
end;

function ed_has_selection(L: Plua_State): Integer;
begin
  PushBool(L, HasSelection);
  Result := 1;
end;

function ed_selection(L: Plua_State): Integer;
var
  S: string;
  K: TScrapKind;
begin
  GetSelection(S, K);
  PushStr(L, S);
  PushStr(L, ScrapKindName(K));
  Result := 2;
end;

function ed_selection_range(L: Plua_State): Integer;
var
  L1, L2: Int64;
  C1, C2: Integer;
begin
  if not SelectionRange(L1, C1, L2, C2) then
  begin
    lua_pushnil(L);
    Exit(1);
  end;
  PushInt(L, L1); PushInt(L, C1);
  PushInt(L, L2); PushInt(L, C2);
  Result := 4;
end;

function ed_block_lines(L: Plua_State): Integer;
var
  L1, L2: Int64;
begin
  BlockLines(L1, L2);
  PushInt(L, L1);
  PushInt(L, L2);
  Result := 2;
end;

function ed_delete_selection(L: Plua_State): Integer;
begin
  DeleteSelection;
  Result := 0;
end;

function ed_search(L: Plua_State): Integer;
var
  Len: Integer;
  Found: string;
begin
  if Search(ArgStr(L, 1), SearchOpts(L, 2), Len, Found) then
  begin
    PushBool(L, True);
    PushInt(L, Len);
    PushStr(L, Found);
    Result := 3;
  end
  else
  begin
    PushBool(L, False);
    Result := 1;
  end;
end;

{ ed.find(text [, backward]) - as the Find dialog: a name goes to its
  definition in this file first (tags), else the text is searched for (with
  the search options). Returns found, and "definition" or "text". }
function ed_find(L: Plua_State): Integer;
var
  Pat: string;
  Back: Boolean;
begin
  Pat := ArgStr(L, 1);
  Back := not ArgIsNil(L, 2) and ArgBool(L, 2);
  case FindRacing(Pat, Back) of
    fhDefinition:
      begin
        PushBool(L, True);
        PushStr(L, 'definition');
      end;
    fhText:
      begin
        PushBool(L, True);
        PushStr(L, 'text');
      end;
  else
    begin
      PushBool(L, False);
      lua_pushnil(L);
    end;
  end;
  Result := 2;
end;

{ ed.replace(pattern, replacement [, opts]) - replaces the match that starts
  at the caret (as found by ed.search). Regex replacements may use $1..$9. }
function ed_replace(L: Plua_State): Integer;
begin
  PushBool(L, ReplaceAtCaret(ArgStr(L, 1), ArgStr(L, 2), SearchOpts(L, 3)));
  Result := 1;
end;

function ed_modified(L: Plua_State): Integer;
begin
  PushBool(L, CurBuffer.Modified);
  Result := 1;
end;

function ed_filename(L: Plua_State): Integer;
begin
  PushStr(L, CurBuffer.FileName);
  Result := 1;
end;

function ed_undo(L: Plua_State): Integer;
begin
  Undo;
  Result := 0;
end;

function ed_redo(L: Plua_State): Integer;
begin
  Redo;
  Result := 0;
end;

function ed_tab_width(L: Plua_State): Integer;
begin
  PushInt(L, TabWidth);
  Result := 1;
end;

{ ed.token_at([line[, col]]) -> kind ("keyword", "comment", ...), token
  text: what the highlighter made of that place (the cursor by default) }
function ed_token_at(L: Plua_State): Integer;
var
  E: TSynEdit;
  P: TPoint;
  Tok: string;
  A: TTokenAttr;
begin
  E := Ed;
  P := Point(OptInt(L, 2, E.CaretX), Frm.Buffer.AbsToWin(OptInt(L, 1, CurLine)));
  P := E.PhysicalToLogicalPos(P);
  if (E.Highlighter <> nil) and E.GetHighlighterAttriAtRowCol(P, Tok, A) and (A <> nil) then
  begin
    PushStr(L, LowerCase(A.StoredName));
    PushStr(L, Tok);
  end
  else
  begin
    PushStr(L, 'text');
    PushStr(L, '');
  end;
  Result := 2;
end;

function ed_word_at(L: Plua_State): Integer;
begin
  PushStr(L, WordAtCaret);
  Result := 1;
end;

{ ed.scrap() -> text, kind  (nil when empty) }
function ed_scrap(L: Plua_State): Integer;
begin
  if not ScrapValid then
  begin
    lua_pushnil(L);
    Exit(1);
  end;
  PushStr(L, ScrapText);
  PushStr(L, ScrapKindName(ScrapKind));
  Result := 2;
end;

function ed_set_scrap(L: Plua_State): Integer;
begin
  SetScrap(ArgStr(L, 1), StrToScrapKind(OptStr(L, 2, 'stream')));
  Result := 0;
end;

{ ed.paste_text(text[, kind]) inserts like the scrap would be }
function ed_paste_text(L: Plua_State): Integer;
begin
  PasteScrapText(ArgStr(L, 1), StrToScrapKind(OptStr(L, 2, 'stream')));
  Result := 0;
end;

function BookmarkArg(L: Plua_State; I: Integer): Char;
begin
  Result := BookmarkName(ArgStr(L, I));
  if Result = #0 then raise EOtbError.Create('a bookmark is named 0-9 or a-z');
end;

{ ed.bookmark(name) -> buffer id, line, col  (nil if not set). Name: 0-9 or
  "a".."z"; in the local scope, the current buffer's }
function ed_bookmark(L: Plua_State): Integer;
var
  Info: TBookmarkInfo;
begin
  if not FindBookmark(BookmarkArg(L, 1), Info) then
  begin
    lua_pushnil(L);
    Exit(1);
  end;
  PushInt(L, Info.Buffer.Id);
  PushInt(L, Info.Line);
  PushInt(L, Info.Col);
  Result := 3;
end;

{ ed.set_bookmark(name[, line[, col[, buf]]]) - at the cursor by default;
  ed.set_bookmark(name, false) clears it }
function ed_set_bookmark(L: Plua_State): Integer;
var
  N: Char;
  B: TBuffer;
  Line: Int64;
begin
  N := BookmarkArg(L, 1);
  if lua_type(L, 2) = LUA_TBOOLEAN then
  begin
    if not ArgBool(L, 2) then ClearBookmark(N)
    else SetBookmark(N);
    Exit(0);
  end;
  if (ArgCount(L) >= 4) and not ArgIsNil(L, 4) then B := BufById(L, 4)
  else B := CurBuffer;
  if B = CurBuffer then
    Line := OptInt(L, 2, CurLine)
  else
    Line := OptInt(L, 2, 1);
  if (Line < 1) or (Line > B.TotalLines) then
    raise EOtbError.CreateFmt('line %d is outside the buffer', [Line]);
  PlaceBookmark(N, B, Line, OptInt(L, 3, IfThen(B = CurBuffer, CurCol, 1)));
  Result := 0;
end;

(* ed.bookmarks() -> { {name=, buf=, line=, col=}, ... } of the scope in use
  (local: the current buffer's), in name order *)
function ed_bookmarks(L: Plua_State): Integer;
var
  List: TBookmarkInfos;
  I: Integer;
begin
  List := ListBookmarks;
  lua_createtable(L, Length(List), 0);
  for I := 0 to High(List) do
  begin
    lua_createtable(L, 0, 4);
    PushStr(L, List[I].Name); lua_setfield(L, -2, 'name');
    PushInt(L, List[I].Buffer.Id); lua_setfield(L, -2, 'buf');
    PushInt(L, List[I].Line); lua_setfield(L, -2, 'line');
    PushInt(L, List[I].Col); lua_setfield(L, -2, 'col');
    lua_rawseti(L, -2, I + 1);
  end;
  Result := 1;
end;

{ ed.clear_bookmarks() - every bookmark of the scope in use }
function ed_clear_bookmarks(L: Plua_State): Integer;
begin
  ClearAllBookmarks;
  Result := 0;
end;

function ed_push_position(L: Plua_State): Integer;
begin
  PushPosition;
  Result := 0;
end;

function ed_pop_position(L: Plua_State): Integer;
begin
  PushBool(L, PopPosition);
  Result := 1;
end;

{ ---------------- buf ---------------- }

procedure PushBufInfo(L: Plua_State; B: TBuffer);
begin
  lua_createtable(L, 0, 4);
  PushInt(L, B.Id); lua_setfield(L, -2, 'id');
  PushStr(L, B.DisplayName); lua_setfield(L, -2, 'name');
  PushStr(L, B.FileName); lua_setfield(L, -2, 'file');
  PushBool(L, B.Modified); lua_setfield(L, -2, 'modified');
  PushInt(L, B.TotalLines); lua_setfield(L, -2, 'lines');
  PushBool(L, B.IsLarge); lua_setfield(L, -2, 'large');
  PushStr(L, EncodingName(B.Encoding)); lua_setfield(L, -2, 'encoding');
end;

{ buf.find(name): a buffer by file name (full path, or just the name part,
  any case) or by its displayed name; nil if none }
function buf_find(L: Plua_State): Integer;
var
  I: Integer;
  N, Full: string;
  B: TBuffer;
begin
  N := ArgStr(L, 1);
  Full := ExpandFileName(N);
  for I := 0 to MainForm.Buffers.Count - 1 do
  begin
    B := MainForm.Buffers[I];
    if ((B.FileName <> '') and (B.FileName = Full)) or (B.DisplayName = N) then
    begin
      PushInt(L, B.Id);
      Exit(1);
    end;
  end;
  for I := 0 to MainForm.Buffers.Count - 1 do
  begin
    B := MainForm.Buffers[I];
    if (B.FileName <> '') and SameText(ExtractFileName(B.FileName), N) then
    begin
      PushInt(L, B.Id);
      Exit(1);
    end;
  end;
  lua_pushnil(L);
  Result := 1;
end;

{ reading any buffer without showing it }
function buf_text(L: Plua_State): Integer;
var
  B: TBuffer;
  S: string;
  I: Integer;
begin
  B := BufById(L, 1);
  if B.IsLarge then
    raise Exception.Create('buffer is a large file; read it with buf.line');
  S := '';
  for I := 0 to B.Master.Lines.Count - 1 do
  begin
    if I > 0 then S := S + #10;
    S := S + B.Master.Lines[I];
  end;
  PushStr(L, S);
  Result := 1;
end;

function buf_line(L: Plua_State): Integer;
var
  B: TBuffer;
  N: Int64;
begin
  B := BufById(L, 1);
  N := ArgInt(L, 2);
  if (N < 1) or (N > B.TotalLines) then
    raise Exception.CreateFmt('line %d out of range (1..%d)', [N, B.TotalLines]);
  PushStr(L, B.LineText(N));
  Result := 1;
end;

function buf_line_count(L: Plua_State): Integer;
begin
  PushInt(L, BufById(L, 1).TotalLines);
  Result := 1;
end;

{ buf.set_encoding(id, enc): how the file is written on the next save }
function buf_set_encoding(L: Plua_State): Integer;
var
  B: TBuffer;
  E: string;
  T: TTextEncoding;
  Found: Boolean;
begin
  B := BufById(L, 1);
  E := LowerCase(ArgStr(L, 2));
  Found := False;
  for T := Low(TTextEncoding) to High(TTextEncoding) do
    if EncodingName(T) = E then
    begin
      Found := True;
      Break;
    end;
  if not Found then
    raise Exception.CreateFmt('unknown encoding "%s" (utf-8, utf-8-bom, utf-16le, utf-16be)', [E]);
  if B.IsLarge then
    raise Exception.Create('a large file keeps its encoding');
  if B.Encoding <> T then
  begin
    B.Encoding := T;
    B.Modified := True;
  end;
  Result := 0;
end;

{ ---- folding ---- }

function LineArg(L: Plua_State; I: Integer): Int64;
begin
  Result := OptInt(L, I, CurLine);
end;

function ed_fold(L: Plua_State): Integer;
begin
  PushBool(L, FoldAt(LineArg(L, 1)));
  Result := 1;
end;

function ed_unfold(L: Plua_State): Integer;
begin
  PushBool(L, UnfoldAt(LineArg(L, 1)));
  Result := 1;
end;

function ed_toggle_fold(L: Plua_State): Integer;
begin
  PushBool(L, ToggleFoldAt(LineArg(L, 1)));
  Result := 1;
end;

function ed_is_folded(L: Plua_State): Integer;
begin
  PushBool(L, IsFoldedAt(LineArg(L, 1)));
  Result := 1;
end;

function ed_fold_all(L: Plua_State): Integer;
begin
  FoldEverything;
  Result := 0;
end;

function ed_unfold_all(L: Plua_State): Integer;
begin
  UnfoldEverything;
  Result := 0;
end;

function ed_fold_lines(L: Plua_State): Integer;
begin
  FoldLines(ArgInt(L, 1), ArgInt(L, 2));
  Result := 0;
end;

function BufFolds(L: Plua_State; I: Integer): TFoldHighlighter;
begin
  Result := BufById(L, I).FoldRules;
end;

(* buf.folds(id) -> { {first=, last=}, ... } the marked fold regions *)
function buf_folds(L: Plua_State): Integer;
var
  H: TFoldHighlighter;
  I: Integer;
begin
  H := BufFolds(L, 1);
  lua_createtable(L, H.ManualCount, 0);
  for I := 0 to H.ManualCount - 1 do
  begin
    lua_createtable(L, 0, 2);
    PushInt(L, H.Manual[I].First + 1); lua_setfield(L, -2, 'first');
    PushInt(L, H.Manual[I].Last + 1); lua_setfield(L, -2, 'last');
    lua_rawseti(L, -2, I + 1);
  end;
  Result := 1;
end;

function buf_add_fold(L: Plua_State): Integer;
begin
  BufFolds(L, 1).AddManual(ArgInt(L, 2) - 1, ArgInt(L, 3) - 1);
  Result := 0;
end;

function buf_remove_fold(L: Plua_State): Integer;
begin
  PushBool(L, BufFolds(L, 1).RemoveManualAt(ArgInt(L, 2) - 1));
  Result := 1;
end;

function buf_clear_folds(L: Plua_State): Integer;
begin
  BufFolds(L, 1).ClearManual;
  Result := 0;
end;

(* buf.fold_patterns(id) -> { {begin=, ["end"]=}, ... } *)
function buf_fold_patterns(L: Plua_State): Integer;
var
  H: TFoldHighlighter;
  I: Integer;
begin
  H := BufFolds(L, 1);
  lua_createtable(L, Length(H.Pairs), 0);
  for I := 0 to High(H.Pairs) do
  begin
    lua_createtable(L, 0, 2);
    PushStr(L, H.Pairs[I].BeginRe); lua_setfield(L, -2, 'begin');
    PushStr(L, H.Pairs[I].EndRe); lua_setfield(L, -2, 'end');
    lua_rawseti(L, -2, I + 1);
  end;
  Result := 1;
end;

(* buf.set_fold_patterns(id, { {begin, end} or {begin=, ["end"]=}, ... })
  for this buffer only; nil goes back to the pattern file *)
function buf_set_fold_patterns(L: Plua_State): Integer;
var
  B: TBuffer;
  P: TFoldPairs;
  N: Integer;

  function Field(const Name: string; Index: Integer): string;
  begin
    Result := TableStr(L, -1, Name, '');
    if Result = '' then
    begin
      lua_rawgeti(L, -1, Index);
      if lua_type(L, -1) = LUA_TSTRING then Result := lua_tostring(L, -1);
      lua_pop(L, 1);
    end;
  end;

begin
  B := BufById(L, 1);
  if ArgIsNil(L, 2) then
  begin
    B.FoldRules.Custom := False;
    B.FoldRules.UseFilePatterns(B.FileName);
    Exit(0);
  end;
  if lua_type(L, 2) <> LUA_TTABLE then
    raise Exception.Create('bad argument #2 (table of {begin, end} pairs expected)');
  P := nil;
  N := 0;
  while True do
  begin
    lua_rawgeti(L, 2, N + 1);
    if lua_type(L, -1) <> LUA_TTABLE then
    begin
      lua_pop(L, 1);
      Break;
    end;
    SetLength(P, N + 1);
    P[N].BeginRe := Field('begin', 1);
    P[N].EndRe := Field('end', 2);
    lua_pop(L, 1);
    if (P[N].BeginRe = '') or (P[N].EndRe = '') then
      raise Exception.CreateFmt('pair %d needs a begin and an end expression', [N + 1]);
    Inc(N);
  end;
  B.FoldRules.SetPairs(P);
  B.FoldRules.Custom := True;
  Result := 0;
end;

{ ---- fold rules ---- }

{ a rule from the table at I: kind ("regex" or "lines"; "lines" when first
  is given), name, begin, end, first, last (1-based), state ("expanded",
  "collapsed", "hidden", or a boolean: collapsed) }
function ReadFoldRule(L: Plua_State; I: Integer): TFoldRule;
var
  K, St: string;
  S: TFoldState;
begin
  if lua_type(L, I) <> LUA_TTABLE then
    raise Exception.Create('a fold rule table expected');
  K := TableStr(L, I, 'kind', '');
  if K = '' then
    if TableStr(L, I, 'first', '') <> '' then K := 'lines' else K := 'regex';
  if K = 'lines' then Result := NewFoldRule(frLines)
  else if K = 'regex' then Result := NewFoldRule(frRegex)
  else raise Exception.CreateFmt('fold rule kind "%s": "regex" or "lines"', [K]);
  Result.Name := TableStr(L, I, 'name', '');
  Result.BeginRe := TableStr(L, I, 'begin', '');
  Result.EndRe := TableStr(L, I, 'end', '');
  Result.First := StrToIntDef(TableStr(L, I, 'first', '0'), 0) - 1;
  Result.Last := StrToIntDef(TableStr(L, I, 'last', '0'), 0) - 1;
  lua_getfield(L, I, 'state');
  if lua_type(L, -1) = LUA_TBOOLEAN then
  begin
    if lua_toboolean(L, -1) <> 0 then Result.State := fsCollapsed
    else Result.State := fsExpanded;
  end
  else if lua_type(L, -1) = LUA_TSTRING then
  begin
    St := lua_tostring(L, -1);
    if not ParseFoldState(St, S) then
    begin
      lua_pop(L, 1);
      raise Exception.CreateFmt('fold rule state "%s": expanded, collapsed or hidden', [St]);
    end;
    Result.State := S;
  end;
  lua_pop(L, 1);
end;

procedure PushFoldRule(L: Plua_State; const R: TFoldRule);
begin
  lua_createtable(L, 0, 6);
  if R.Kind = frRegex then PushStr(L, 'regex') else PushStr(L, 'lines');
  lua_setfield(L, -2, 'kind');
  if R.Name <> '' then
  begin
    PushStr(L, R.Name);
    lua_setfield(L, -2, 'name');
  end;
  if R.Kind = frRegex then
  begin
    PushStr(L, R.BeginRe); lua_setfield(L, -2, 'begin');
    PushStr(L, R.EndRe); lua_setfield(L, -2, 'end');
  end
  else
  begin
    PushInt(L, R.First + 1); lua_setfield(L, -2, 'first');
    PushInt(L, R.Last + 1); lua_setfield(L, -2, 'last');
  end;
  PushStr(L, FoldStateName(R.State)); lua_setfield(L, -2, 'state');
  PushBool(L, R.State <> fsExpanded); lua_setfield(L, -2, 'collapsed');
end;

(* fold.rules([id]) -> { rule, ... } *)
function fold_rules(L: Plua_State): Integer;
var
  H: TFoldHighlighter;
  I: Integer;
begin
  H := BufFolds(L, 1);
  lua_createtable(L, H.RuleCount, 0);
  for I := 0 to H.RuleCount - 1 do
  begin
    PushFoldRule(L, H.Rules[I]);
    lua_rawseti(L, -2, I + 1);
  end;
  Result := 1;
end;

{ sets B's rules: the current buffer's are applied to its window and saved
  with the file; another buffer's apply when a window next shows it }
procedure SetRulesOf(B: TBuffer; const R: TFoldRules);
var
  E: string;
begin
  if B = CurBuffer then
  begin
    E := SetBufferFoldRules(R);
    if E <> '' then raise Exception.Create(E);
  end
  else
  begin
    B.FoldRules.SetRules(R);
    B.FoldRules.StatesPending := True;
  end;
end;

(* fold.set_rules(id, { rule, ... }): raises on a bad rule (nothing changes) *)
function fold_set_rules(L: Plua_State): Integer;
var
  B: TBuffer;
  R: TFoldRules;
  N: Integer;
begin
  B := BufById(L, 1);
  R := nil;
  if not ArgIsNil(L, 2) then
  begin
    if lua_type(L, 2) <> LUA_TTABLE then
      raise Exception.Create('bad argument #2 (table of fold rules expected)');
    N := 0;
    while True do
    begin
      lua_rawgeti(L, 2, N + 1);
      if lua_type(L, -1) <> LUA_TTABLE then
      begin
        lua_pop(L, 1);
        Break;
      end;
      SetLength(R, N + 1);
      try
        R[N] := ReadFoldRule(L, lua_gettop(L));
      finally
        lua_pop(L, 1);
      end;
      Inc(N);
    end;
  end;
  SetRulesOf(B, R);
  Result := 0;
end;

{ fold.add_rule(id, rule) -> its index }
function fold_add_rule(L: Plua_State): Integer;
var
  B: TBuffer;
  R: TFoldRules;
begin
  B := BufById(L, 1);
  R := B.FoldRules.GetRules;
  SetLength(R, Length(R) + 1);
  R[High(R)] := ReadFoldRule(L, 2);
  SetRulesOf(B, R);
  PushInt(L, Length(R));
  Result := 1;
end;

{ fold.remove_rule(id, index) }
function fold_remove_rule(L: Plua_State): Integer;
var
  B: TBuffer;
  R: TFoldRules;
  I: Integer;
begin
  B := BufById(L, 1);
  R := B.FoldRules.GetRules;
  I := ArgInt(L, 2) - 1;
  if (I < 0) or (I > High(R)) then raise Exception.CreateFmt('no fold rule %d', [I + 1]);
  Delete(R, I, 1);
  SetRulesOf(B, R);
  Result := 0;
end;

{ fold.set_state(id, index, state) }
function fold_set_state(L: Plua_State): Integer;
var
  B: TBuffer;
  R: TFoldRules;
  I: Integer;
  S: TFoldState;
begin
  B := BufById(L, 1);
  R := B.FoldRules.GetRules;
  I := ArgInt(L, 2) - 1;
  if (I < 0) or (I > High(R)) then raise Exception.CreateFmt('no fold rule %d', [I + 1]);
  if lua_type(L, 3) = LUA_TBOOLEAN then
  begin
    if lua_toboolean(L, 3) <> 0 then S := fsCollapsed else S := fsExpanded;
  end
  else if not ParseFoldState(ArgStr(L, 3), S) then
    raise Exception.Create('state: expanded, collapsed or hidden');
  R[I].State := S;
  SetRulesOf(B, R);
  Result := 0;
end;

{ fold.apply([index]) -> blocks set: the current window as the rules say }
function fold_apply(L: Plua_State): Integer;
begin
  PushInt(L, ApplyFoldRules(OptInt(L, 1, 0) - 1));
  Result := 1;
end;

(* fold.suggest(first, last [, {indent=true, whole_line=false}]) -> begin, end
  from the current buffer's lines *)
function fold_suggest(L: Plua_State): Integer;
var
  B, E: string;
begin
  SuggestForLines(ArgInt(L, 1), ArgInt(L, 2),
    TableBool(L, 3, 'indent', True), TableBool(L, 3, 'whole_line', False), B, E);
  PushStr(L, B);
  PushStr(L, E);
  Result := 2;
end;

{ fold.from_block(first, last [, opts]) -> index: a regex rule made from those
  lines (opts: indent, whole_line, state), applied }
function fold_from_block(L: Plua_State): Integer;
var
  S: TFoldState;
begin
  if not ParseFoldState(TableStr(L, 3, 'state', 'collapsed'), S) then
    raise Exception.Create('state: expanded, collapsed or hidden');
  PushInt(L, AddRegexRuleFromLines(ArgInt(L, 1), ArgInt(L, 2),
    TableBool(L, 3, 'indent', True), TableBool(L, 3, 'whole_line', False), S) + 1);
  Result := 1;
end;

(* fold.blocks(begin, end [, text]) -> { {first=, last=}, ... }: what the pair
  folds in text (default: the current buffer) *)
function fold_blocks(L: Plua_State): Integer;
var
  T: TStringList;
  Bl: TFoldBlocks;
  E: string;
  I: Integer;
begin
  E := CheckRegex(ArgStr(L, 1));
  if E = '' then E := CheckRegex(ArgStr(L, 2));
  if E <> '' then raise Exception.Create(E);
  if ArgCount(L) >= 3 then
  begin
    T := TStringList.Create;
    try
      T.Text := ArgStr(L, 3);
      Bl := FindFoldBlocks(T, ArgStr(L, 1), ArgStr(L, 2));
    finally
      T.Free;
    end;
  end
  else
    Bl := FindFoldBlocks(Ed.Lines, ArgStr(L, 1), ArgStr(L, 2));
  lua_createtable(L, Length(Bl), 0);
  for I := 0 to High(Bl) do
  begin
    lua_createtable(L, 0, 2);
    PushInt(L, Bl[I].First + 1); lua_setfield(L, -2, 'first');
    PushInt(L, Bl[I].Last + 1); lua_setfield(L, -2, 'last');
    lua_rawseti(L, -2, I + 1);
  end;
  Result := 1;
end;

{ fold.check(re) -> true, or false and why }
function fold_check(L: Plua_State): Integer;
var
  E: string;
begin
  E := CheckRegex(ArgStr(L, 1));
  PushBool(L, E = '');
  if E = '' then Exit(1);
  PushStr(L, E);
  Result := 2;
end;

{ ---- the outline ---- }

function OutlineOrFail: TOutlineView;
begin
  Result := OutlineView;
  if Result = nil then raise Exception.Create('no outline');
end;

{ outline.mode() -> "tree" or "list" }
function outline_mode(L: Plua_State): Integer;
begin
  PushStr(L, OutlineModeName(OutlineOrFail.Mode));
  Result := 1;
end;

{ outline.sort(["name" | "line"]) -> the order of each file's symbols in the
  tree: by name, or as they come in the file (the default) }
function outline_sort(L: Plua_State): Integer;
var
  S: string;
begin
  if (ArgCount(L) >= 1) and not ArgIsNil(L, 1) then
  begin
    S := LowerCase(ArgStr(L, 1));
    if S = 'name' then OutlineOrFail.SortByName := True
    else if S = 'line' then OutlineOrFail.SortByName := False
    else raise Exception.CreateFmt('outline.sort: "name" or "line", not "%s"', [S]);
  end;
  if OutlineOrFail.SortByName then PushStr(L, 'name') else PushStr(L, 'line');
  Result := 1;
end;

{ outline.set_mode("tree" | "list") }
function outline_set_mode(L: Plua_State): Integer;
var
  M: string;
begin
  M := ArgStr(L, 1);
  if M = 'tree' then OutlineOrFail.Mode := omTree
  else if M = 'list' then OutlineOrFail.Mode := omList
  else raise Exception.Create('outline mode: "tree" or "list"');
  Result := 0;
end;

{ outline.filter() -> the search box's text }
function outline_filter(L: Plua_State): Integer;
begin
  PushStr(L, OutlineOrFail.FilterText);
  Result := 1;
end;

{ outline.set_filter(text) }
function outline_set_filter(L: Plua_State): Integer;
begin
  OutlineOrFail.FilterText := OptStr(L, 1, '');
  Result := 0;
end;

(* outline.rows() -> the rows shown, in order: { {name, file, line, kind,
  depth, is_file, active}, ... } (a tree's closed nodes hide their rows) *)
function outline_rows(L: Plua_State): Integer;
var
  O: TOutlineView;
  I, Ln, Dp: Integer;
  N, F, K: string;
  IsF, Act: Boolean;
begin
  O := OutlineOrFail;
  lua_createtable(L, O.RowCount, 0);
  for I := 0 to O.RowCount - 1 do
  begin
    O.RowInfo(I, N, F, K, Ln, Dp, IsF, Act);
    lua_createtable(L, 0, 7);
    PushStr(L, N); lua_setfield(L, -2, 'name');
    PushStr(L, F); lua_setfield(L, -2, 'file');
    PushInt(L, Ln); lua_setfield(L, -2, 'line');
    PushStr(L, K); lua_setfield(L, -2, 'kind');
    PushInt(L, Dp); lua_setfield(L, -2, 'depth');
    PushBool(L, IsF); lua_setfield(L, -2, 'is_file');
    PushBool(L, Act); lua_setfield(L, -2, 'active');
    lua_rawseti(L, -2, I + 1);
  end;
  Result := 1;
end;

{ outline.selected() -> the selected row's number, or nil }
function outline_selected(L: Plua_State): Integer;
var
  I: Integer;
begin
  I := OutlineOrFail.SelectedRow;
  if I < 0 then lua_pushnil(L) else PushInt(L, I + 1);
  Result := 1;
end;

{ outline.activate(row [, focus]): as a click on the row (focus: as Enter) }
function outline_activate(L: Plua_State): Integer;
begin
  OutlineOrFail.ActivateRow(ArgInt(L, 1) - 1, (ArgCount(L) >= 2) and ArgBool(L, 2));
  Result := 0;
end;

{ outline.wait([ms]) -> false if a parse is still running after ms (5000) }
function outline_wait(L: Plua_State): Integer;
begin
  PushBool(L, OutlineOrFail.WaitIdle(OptInt(L, 1, 5000)));
  Result := 1;
end;

function outline_refresh(L: Plua_State): Integer;
begin
  OutlineOrFail.Refresh;
  Result := 0;
end;

{ ---- languages ---- }

{ a string or a list of strings in field Field of the table at T }
(* treesitter.tags (the table on top): a list of {grammar=, entry=,
  query= or query_file=, files=} rules for tree-sitter tags; the grammar
  defaults to the language's *)
procedure ReadStrings(L: Plua_State; T: Integer; const Field: string; List: TStrings); forward;

procedure ReadTSTags(L: Plua_State; Lg: TLanguage);
var
  I, N: Integer;
  Src: string;
  Fs: TStringList;
begin
  Lg.TSTags := nil;
  case lua_getfield(L, -1, 'tags') of
    LUA_TNIL:
      begin
        lua_pop(L, 1);
        Exit;
      end;
    LUA_TTABLE: ;
  else
    lua_pop(L, 1);
    raise Exception.Create('treesitter.tags: a list of tables expected');
  end;
  N := lua_rawlen(L, -1);
  SetLength(Lg.TSTags, N);
  Fs := TStringList.Create;
  try
    for I := 1 to N do
    begin
      if lua_rawgeti(L, -1, I) <> LUA_TTABLE then
      begin
        lua_settop(L, -3);
        raise Exception.Create('treesitter.tags: a list of tables expected');
      end;
      with Lg.TSTags[I - 1] do
      begin
        Grammar := TableStr(L, -1, 'grammar', TableStr(L, -3, 'grammar', ''));
        Entry := TableStr(L, -1, 'entry', '');
        if Entry = '' then
          Entry := 'tree_sitter_' + StringReplace(
            ChangeFileExt(ExtractFileName(Grammar), ''), '-', '_', [rfReplaceAll]);
        Query := TableStr(L, -1, 'query', '');
        Src := TableStr(L, -1, 'query_file', '');
        if Src <> '' then
        begin
          if not FileExists(Src) then
          begin
            lua_settop(L, -3);
            raise Exception.CreateFmt('treesitter.tags: no query file %s', [Src]);
          end;
          Query := ReadFileText(Src);
        end;
        Fs.Clear;
        ReadStrings(L, lua_gettop(L), 'files', Fs);
        Files := Fs.ToStringArray;
      end;
      lua_pop(L, 1);
    end;
  finally
    Fs.Free;
  end;
  lua_pop(L, 1);
end;

procedure ReadStrings(L: Plua_State; T: Integer; const Field: string; List: TStrings);
var
  I, N: Integer;
begin
  case lua_getfield(L, T, PChar(Field)) of
    LUA_TNIL: ;
    LUA_TSTRING: List.Add(lua_tostring(L, -1));
    LUA_TTABLE:
      begin
        N := lua_rawlen(L, -1);
        for I := 1 to N do
        begin
          lua_rawgeti(L, -1, I);
          if lua_type(L, -1) <> LUA_TSTRING then
          begin
            lua_settop(L, -3);
            raise Exception.CreateFmt('%s: a list of strings expected', [Field]);
          end;
          List.Add(lua_tostring(L, -1));
          lua_pop(L, 1);
        end;
      end;
  else
    lua_pop(L, 1);
    raise Exception.CreateFmt('%s: a string or a list of strings expected', [Field]);
  end;
  lua_pop(L, 1);
end;

(* a {a, b} pair (or {Name1=, Name2=}) on top of the stack *)
procedure ReadPair(L: Plua_State; const Field, N1, N2: string; out A, B: string);

  function Get(const Name: string; Index: Integer): string;
  begin
    Result := TableStr(L, -1, Name, '');
    if Result = '' then
    begin
      lua_rawgeti(L, -1, Index);
      if lua_type(L, -1) = LUA_TSTRING then Result := lua_tostring(L, -1);
      lua_pop(L, 1);
    end;
  end;

begin
  if lua_type(L, -1) <> LUA_TTABLE then
    raise Exception.CreateFmt('%s: {%s, %s} pairs expected', [Field, N1, N2]);
  A := Get(N1, 1);
  B := Get(N2, 2);
  if (A = '') or (B = '') then
    raise Exception.CreateFmt('%s: each pair needs a %s and an %s', [Field, N1, N2]);
end;

{ a list of pairs, or one pair, in field Field }
procedure ReadPairs(L: Plua_State; T: Integer; const Field, N1, N2: string;
  out Firsts, Seconds: TStringArray);
var
  I, N: Integer;
  A, B: string;
  Single: Boolean;
begin
  Firsts := nil;
  Seconds := nil;
  case lua_getfield(L, T, PChar(Field)) of
    LUA_TNIL: ;
    LUA_TTABLE:
      begin
        // one pair given directly: {"/*", "*/"}
        lua_rawgeti(L, -1, 1);
        Single := lua_type(L, -1) = LUA_TSTRING;
        lua_pop(L, 1);
        if Single then
        begin
          ReadPair(L, Field, N1, N2, A, B);
          Firsts := [A];
          Seconds := [B];
        end
        else
        begin
          N := lua_rawlen(L, -1);
          SetLength(Firsts, N);
          SetLength(Seconds, N);
          for I := 1 to N do
          begin
            lua_rawgeti(L, -1, I);
            try
              ReadPair(L, Field, N1, N2, Firsts[I - 1], Seconds[I - 1]);
            finally
              lua_pop(L, 1);
            end;
          end;
        end;
      end;
  else
    lua_pop(L, 1);
    raise Exception.CreateFmt('%s: a table expected', [Field]);
  end;
  lua_pop(L, 1);
end;

(* the strings list of a spec: "x" (open = close, no escape) or
  {open, close, escape = "\\", multiline = true} *)
procedure ReadStringDelims(L: Plua_State; T: Integer; S: TSyntax);
var
  I, N, K: Integer;
  D: TDelimited;
  E: string;
begin
  case lua_getfield(L, T, 'strings') of
    LUA_TNIL:
      begin
        lua_pop(L, 1);
        Exit;
      end;
    LUA_TTABLE: ;
  else
    lua_pop(L, 1);
    raise Exception.Create('strings: a list expected');
  end;
  N := lua_rawlen(L, -1);
  for I := 1 to N do
  begin
    lua_rawgeti(L, -1, I);
    D.Escape := #0;
    D.Multiline := False;
    if lua_type(L, -1) = LUA_TSTRING then
    begin
      D.Open := lua_tostring(L, -1);
      D.Close := D.Open;
    end
    else if lua_type(L, -1) = LUA_TTABLE then
    begin
      lua_rawgeti(L, -1, 1);
      D.Open := lua_tostring(L, -1);
      lua_pop(L, 1);
      lua_rawgeti(L, -1, 2);
      if lua_type(L, -1) = LUA_TSTRING then D.Close := lua_tostring(L, -1) else D.Close := D.Open;
      lua_pop(L, 1);
      E := TableStr(L, -1, 'escape', '');
      if E <> '' then D.Escape := E[1];
      D.Multiline := TableBool(L, -1, 'multiline', False);
    end
    else
    begin
      lua_settop(L, -3);
      raise Exception.Create('strings: each item is "delimiter" or {open, close, ...}');
    end;
    lua_pop(L, 1);
    if (D.Open = '') or (D.Close = '') then
    begin
      lua_pop(L, 1);
      raise Exception.Create('strings: empty delimiter');
    end;
    K := Length(S.Strings);
    SetLength(S.Strings, K + 1);
    S.Strings[K] := D;
  end;
  lua_pop(L, 1);
end;

(* rules = { {pattern, kind}, ... } *)
procedure ReadRules(L: Plua_State; T: Integer; S: TSyntax);
var
  I, N: Integer;
  Pat, KN: string;
  K: TTokenKind;
begin
  case lua_getfield(L, T, 'rules') of
    LUA_TNIL:
      begin
        lua_pop(L, 1);
        Exit;
      end;
    LUA_TTABLE: ;
  else
    lua_pop(L, 1);
    raise Exception.Create('rules: a list expected');
  end;
  N := lua_rawlen(L, -1);
  try
    for I := 1 to N do
    begin
      lua_rawgeti(L, -1, I);
      try
        ReadPair(L, 'rules', 'pattern', 'kind', Pat, KN);
      finally
        lua_pop(L, 1);
      end;
      if not TokenKindFromName(KN, K) then
        raise Exception.CreateFmt('rules: unknown kind "%s"', [KN]);
      S.AddRule(Pat, K);
    end;
  finally
    lua_pop(L, 1);
  end;
end;

function BuildSyntax(L: Plua_State; T: Integer; Lg: TLanguage): TSyntax;
const
  Lists: array[0..4] of record Field: string; Kind: TTokenKind; end = (
    (Field: 'keywords'; Kind: tkKeyword), (Field: 'types'; Kind: tkType),
    (Field: 'builtins'; Kind: tkBuiltin), (Field: 'constants'; Kind: tkConstant),
    (Field: 'variables'; Kind: tkVariable));
var
  I, J, K: Integer;
  W: TStringList;
  WC: string;
begin
  Result := TSyntax.Create;
  try
    Result.CaseSensitive := TableBool(L, T, 'case_sensitive', True);
    W := TStringList.Create;
    try
      for I := 0 to High(Lists) do
      begin
        W.Clear;
        ReadStrings(L, T, Lists[I].Field, W);
        for J := 0 to W.Count - 1 do Result.AddWord(W[J], Lists[I].Kind);
      end;
      if Lg.LineComment <> '' then Result.LineComments.Add(Lg.LineComment);
      W.Clear;
      ReadStrings(L, T, 'line_comments', W);
      for J := 0 to W.Count - 1 do
        if Result.LineComments.IndexOf(W[J]) < 0 then Result.LineComments.Add(W[J]);
    finally
      W.Free;
    end;
    SetLength(Result.BlockComments, Length(Lg.BlockComments));
    for K := 0 to High(Lg.BlockComments) do
    begin
      Result.BlockComments[K].Open := Lg.BlockComments[K].Open;
      Result.BlockComments[K].Close := Lg.BlockComments[K].Close;
      Result.BlockComments[K].Escape := #0;
      Result.BlockComments[K].Multiline := True;
    end;
    ReadStringDelims(L, T, Result);
    ReadRules(L, T, Result);
    WC := TableStr(L, T, 'word_chars', '');
    for I := 1 to Length(WC) do Include(Result.WordChars, WC[I]);
  except
    Result.Free;
    raise;
  end;
end;

(* lang.tokens(id, line[, state]) -> { {kind, text}, ... }, end state *)
function lang_tokens(L: Plua_State): Integer;
var
  Lg: TLanguage;
  S: string;
  Toks: TTokenArray;
  N, I, StateOut: Integer;
begin
  Lg := FindLanguage(ArgStr(L, 1));
  if (Lg = nil) or (Lg.Syntax = nil) then
    raise Exception.CreateFmt('no language "%s"', [ArgStr(L, 1)]);
  S := ArgStr(L, 2);
  Toks := nil;
  Lg.Syntax.Obj.Tokenize(S, OptInt(L, 3, 0), Toks, N, StateOut);
  lua_createtable(L, N, 0);
  for I := 0 to N - 1 do
  begin
    lua_createtable(L, 2, 0);
    PushStr(L, TokenKindNames[Toks[I].Kind]);
    lua_rawseti(L, -2, 1);
    PushStr(L, Copy(S, Toks[I].Start, Toks[I].Len));
    lua_rawseti(L, -2, 2);
    lua_rawseti(L, -2, I + 1);
  end;
  PushInt(L, StateOut);
  Result := 2;
end;

(* the Lua value at I as JSON text: tables with keys 1..n are arrays, other
  tables objects (an empty table: {}) *)
function LuaToJson(L: Plua_State; I: Integer): string;

  function Quote(const S: string): string;
  var
    C: Char;
  begin
    Result := '"';
    for C in S do
      case C of
        '"': Result := Result + '\"';
        '\': Result := Result + '\\';
        #8: Result := Result + '\b';
        #9: Result := Result + '\t';
        #10: Result := Result + '\n';
        #12: Result := Result + '\f';
        #13: Result := Result + '\r';
        #0..#7, #11, #14..#31: Result := Result + '\u' + IntToHex(Ord(C), 4);
      else
        Result := Result + C;
      end;
    Result := Result + '"';
  end;

var
  N, K: Int64;
  IsArray: Boolean;
  Parts: string;
  FS: TFormatSettings;
begin
  if I < 0 then I := lua_gettop(L) + I + 1;
  case lua_type(L, I) of
    LUA_TNIL: Result := 'null';
    LUA_TBOOLEAN: if lua_toboolean(L, I) <> 0 then Result := 'true' else Result := 'false';
    LUA_TNUMBER:
      if lua_isinteger(L, I) <> 0 then Result := IntToStr(lua_tointegerx(L, I, nil))
      else
      begin
        FS := DefaultFormatSettings;
        FS.DecimalSeparator := '.';
        Result := FloatToStr(lua_tonumberx(L, I, nil), FS);
      end;
    LUA_TSTRING: Result := Quote(lua_tostring(L, I));
    LUA_TTABLE:
      begin
        N := lua_rawlen(L, I);
        // an array if it has 1..n and nothing else
        K := 0;
        IsArray := N > 0;
        lua_pushnil(L);
        while lua_next(L, I) <> 0 do
        begin
          Inc(K);
          lua_pop(L, 1);
        end;
        IsArray := IsArray and (K = N);
        Parts := '';
        if IsArray then
        begin
          for K := 1 to N do
          begin
            lua_rawgeti(L, I, K);
            if Parts <> '' then Parts := Parts + ',';
            Parts := Parts + LuaToJson(L, -1);
            lua_pop(L, 1);
          end;
          Result := '[' + Parts + ']';
        end
        else
        begin
          lua_pushnil(L);
          while lua_next(L, I) <> 0 do
          begin
            // the key, as a string (a copy: tostring on the key itself would confuse lua_next)
            lua_pushvalue(L, -2);
            if Parts <> '' then Parts := Parts + ',';
            Parts := Parts + Quote(lua_tostring(L, -1)) + ':' + LuaToJson(L, -2);
            lua_settop(L, -3);
          end;
          Result := '{' + Parts + '}';
        end;
      end;
  else
    raise Exception.Create('only nil, booleans, numbers, strings and tables can go to a language server');
  end;
end;

{ a list of strings from field F of the table at I (a string is a list of one) }
function TableStrList(L: Plua_State; I: Integer; const F: string): TStringArray;
var
  N, K: Int64;
begin
  Result := nil;
  case lua_getfield(L, I, PChar(F)) of
    LUA_TSTRING:
      begin
        SetLength(Result, 1);
        Result[0] := lua_tostring(L, -1);
      end;
    LUA_TTABLE:
      begin
        N := lua_rawlen(L, -1);
        SetLength(Result, N);
        for K := 1 to N do
        begin
          lua_rawgeti(L, -1, K);
          Result[K - 1] := lua_tostring(L, -1);
          lua_pop(L, 1);
        end;
      end;
  end;
  lua_pop(L, 1);
end;

(* one server spec: {command=, args=, root_markers=, language_id=, init_options=, settings=,
  include_dirs=} (include_dirs: the init_options key that gets the project's
  include directories as -I flags, e.g. "fallbackFlags" for clangd) *)
function ReadLspConfig(L: Plua_State; I: Integer): TLspConfig;
var
  S: TStringArray;
  K: Integer;
begin
  if I < 0 then I := lua_gettop(L) + I + 1;
  Result := Default(TLspConfig);
  Result.Command := TableStr(L, I, 'command', '');
  if Result.Command = '' then raise Exception.Create('lsp: a command is needed');
  S := TableStrList(L, I, 'args');
  SetLength(Result.Args, Length(S));
  for K := 0 to High(S) do Result.Args[K] := S[K];
  S := TableStrList(L, I, 'root_markers');
  if S = nil then S := TStringArray.Create('.git');
  SetLength(Result.RootMarkers, Length(S));
  for K := 0 to High(S) do Result.RootMarkers[K] := S[K];
  Result.LanguageId := TableStr(L, I, 'language_id', '');
  Result.IncludeOption := TableStr(L, I, 'include_dirs', '');
  if lua_getfield(L, I, 'init_options') <> LUA_TNIL then Result.InitOptions := LuaToJson(L, -1);
  lua_pop(L, 1);
  if lua_getfield(L, I, 'settings') <> LUA_TNIL then Result.Settings := LuaToJson(L, -1);
  lua_pop(L, 1);
end;

(* lsp.include_dirs([root]) -> root, { dir, ... }: the project's include
  directories in use, absolute (Project > C/C++ Include Directories); root
  defaults to the current file's project. With nothing stored yet the
  project is scanned for header directories, and that is saved. *)
function lsp_include_dirs(L: Plua_State): Integer;
var
  Root: string;
  D: TStringArray;
  I: Integer;
begin
  Root := OptStr(L, 1, '');
  if Root = '' then Root := LspIncludeRoot;
  Root := ExcludeTrailingPathDelimiter(ExpandFileName(Root));
  D := ProjectIncludeDirs(Root);
  PushStr(L, Root);
  lua_createtable(L, Length(D), 0);
  for I := 0 to High(D) do
  begin
    PushStr(L, D[I]);
    lua_rawseti(L, -2, I + 1);
  end;
  Result := 2;
end;

(* lsp.status() -> { "gopls: ready, /path, 2 file(s)", ... } *)
function lsp_status(L: Plua_State): Integer;
var
  SL: TStringList;
  I: Integer;
begin
  SL := TStringList.Create;
  try
    LspStatus(SL);
    lua_createtable(L, SL.Count, 0);
    for I := 0 to SL.Count - 1 do
    begin
      PushStr(L, SL[I]);
      lua_rawseti(L, -2, I + 1);
    end;
  finally
    SL.Free;
  end;
  Result := 1;
end;

(* lsp.problems([file]) -> { {file=, line=, col=, end_line=, end_col=,
  severity="error"|"warning"|"info"|"hint", message=, source=, code=}, ... }:
  what the language servers reported, for file or every file; lines and
  columns 1-based (columns in bytes for an open file) *)
function lsp_problems(L: Plua_State): Integer;
var
  SL: TStringList;
  P: TStringArray;
  I: Integer;
begin
  SL := TStringList.Create;
  try
    if lua_type(L, 1) = LUA_TSTRING then ListDiagnostics(ExpandFileName(ArgStr(L, 1)), SL)
    else ListDiagnostics('', SL);
    lua_createtable(L, SL.Count, 0);
    for I := 0 to SL.Count - 1 do
    begin
      P := SL[I].Split(['|'], 9);
      if Length(P) < 9 then Continue;
      lua_createtable(L, 0, 9);
      PushStr(L, P[0]); lua_setfield(L, -2, 'file');
      PushInt(L, StrToIntDef(P[1], 0)); lua_setfield(L, -2, 'line');
      PushInt(L, StrToIntDef(P[2], 0)); lua_setfield(L, -2, 'col');
      PushInt(L, StrToIntDef(P[3], 0)); lua_setfield(L, -2, 'end_line');
      PushInt(L, StrToIntDef(P[4], 0)); lua_setfield(L, -2, 'end_col');
      PushStr(L, P[5]); lua_setfield(L, -2, 'severity');
      PushStr(L, P[6]); lua_setfield(L, -2, 'source');
      PushStr(L, P[7]); lua_setfield(L, -2, 'code');
      PushStr(L, P[8]); lua_setfield(L, -2, 'message');
      lua_rawseti(L, -2, I + 1);
    end;
  finally
    SL.Free;
  end;
  Result := 1;
end;

{ lsp.wait([ms]) -> true once no server is starting and no answer is
  awaited (false after ms, default 10000) }
function lsp_wait(L: Plua_State): Integer;
var
  Ms: Integer;
begin
  Ms := 10000;
  if (ArgCount(L) >= 1) and not ArgIsNil(L, 1) then Ms := ArgInt(L, 1);
  PushBool(L, LspWait(Ms));
  Result := 1;
end;

function lsp_restart(L: Plua_State): Integer;
begin
  LspRestart;
  Result := 0;
end;

(* lang.define(id, spec): adds (or replaces) a language.
  spec: name, files (glob or list), first_line (regex), comment (line
  comment), block_comment ({open, close} or a list of them), folds (list
  of {begin, end}), build (command; $f = the file), errors (regex or list:
  group 1 file, 2 line, 3 column), align_tables (show Markdown tables
  with their columns lined up, the text unchanged). Other fields are kept
  for lang.get. *)
function lang_define(L: Plua_State): Integer;
var
  Lg: TLanguage;
  Id, Src: string;
  A, B: TStringArray;
  I: Integer;
begin
  Id := ArgStr(L, 1);
  if lua_type(L, 2) <> LUA_TTABLE then
    raise Exception.Create('bad argument #2 to define (table expected)');
  Lg := TLanguage.Create(Id);
  try
    try
      Lg.Name := TableStr(L, 2, 'name', Id);
      ReadStrings(L, 2, 'files', Lg.Files);
      Lg.FirstLine := TableStr(L, 2, 'first_line', '');
      Lg.LineComment := TableStr(L, 2, 'comment', '');
      ReadPairs(L, 2, 'block_comment', 'open', 'close', A, B);
      SetLength(Lg.BlockComments, Length(A));
      for I := 0 to High(A) do
      begin
        Lg.BlockComments[I].Open := A[I];
        Lg.BlockComments[I].Close := B[I];
      end;
      ReadPairs(L, 2, 'folds', 'begin', 'end', A, B);
      SetLength(Lg.Folds, Length(A));
      for I := 0 to High(A) do
      begin
        Lg.Folds[I].BeginRe := A[I];
        Lg.Folds[I].EndRe := B[I];
      end;
      Lg.Build := TableStr(L, 2, 'build', '');
      Lg.AlignTables := TableBool(L, 2, 'align_tables', False);
      ReadStrings(L, 2, 'errors', Lg.ErrorPatterns);
      Lg.Syntax := BuildSyntax(L, 2, Lg);
      ReadPairs(L, 2, 'symbols', 're', 'kind', A, B);
      SetLength(Lg.Symbols, Length(A));
      for I := 0 to High(A) do
      begin
        Lg.Symbols[I].Re := A[I];
        Lg.Symbols[I].Kind := B[I];
      end;
      case lua_getfield(L, 2, 'ctags') of
        LUA_TBOOLEAN: if lua_toboolean(L, -1) <> 0 then Lg.Ctags := '*';
        LUA_TSTRING: Lg.Ctags := lua_tostring(L, -1);
        LUA_TNIL: ;
      else
        lua_pop(L, 1);
        raise Exception.Create('ctags: true or a ctags language name expected');
      end;
      lua_pop(L, 1);
      Lg.ScopeSep := TableStr(L, 2, 'scope_separator', '');
      case lua_getfield(L, 2, 'treesitter') of
        LUA_TNIL: lua_settop(L, -2);
        LUA_TTABLE:
          begin
            Lg.TSGrammar := TableStr(L, -1, 'grammar', '');
            Lg.TSEntry := TableStr(L, -1, 'entry', '');
            Lg.TSQuery := TableStr(L, -1, 'query', '');
            Lg.TSNestedComments := TableBool(L, -1, 'nested_comments', False);
            Lg.TSBlankDirectives := TableBool(L, -1, 'blank_directives', False);
            Src := TableStr(L, -1, 'query_file', '');
            ReadTSTags(L, Lg);
            lua_pop(L, 1);
            if Lg.TSGrammar = '' then raise Exception.Create('treesitter: a grammar path is needed');
            if Lg.TSEntry = '' then
              Lg.TSEntry := 'tree_sitter_' + StringReplace(
                ChangeFileExt(ExtractFileName(Lg.TSGrammar), ''), '-', '_', [rfReplaceAll]);
            if Src <> '' then
            begin
              if not FileExists(Src) then raise Exception.CreateFmt('treesitter: no query file %s', [Src]);
              Lg.TSQuery := ReadFileText(Src);
            end;
            if Lg.TSQuery = '' then raise Exception.Create('treesitter: a query (or query_file) is needed');
          end;
      else
        lua_pop(L, 1);
        raise Exception.Create('treesitter: a table expected');
      end;
      // lsp = {command=...} or a list of them (the first installed is used)
      case lua_getfield(L, 2, 'lsp') of
        LUA_TNIL: ;
        LUA_TTABLE:
          if lua_rawlen(L, -1) > 0 then
          begin
            SetLength(Lg.Lsp, lua_rawlen(L, -1));
            for I := 1 to Length(Lg.Lsp) do
            begin
              lua_rawgeti(L, -1, I);
              if lua_type(L, -1) <> LUA_TTABLE then raise Exception.Create('lsp: a list of server tables expected');
              Lg.Lsp[I - 1] := ReadLspConfig(L, -1);
              lua_pop(L, 1);
            end;
          end
          else
          begin
            SetLength(Lg.Lsp, 1);
            Lg.Lsp[0] := ReadLspConfig(L, -1);
          end;
      else
        lua_pop(L, 1);
        raise Exception.Create('lsp: a table expected');
      end;
      lua_pop(L, 1);
      Src := TableStr(L, 2, 'outline_nesting', 'indent');
      if Src = 'symbols' then Lg.NestBySymbols := True
      else if Src <> 'indent' then
        raise Exception.Create('outline_nesting: "indent" or "symbols" expected');
    except
      on E: Exception do
        raise Exception.CreateFmt('language "%s": %s', [Id, E.Message]);
    end;
    DefineLanguage(Lg);
  except
    Lg.Free;
    raise;
  end;
  // keep the spec itself for lang.get (fields otb does not know yet too)
  if lua_getfield(L, LUA_REGISTRYINDEX, 'otb_lang_specs') <> LUA_TTABLE then
  begin
    lua_pop(L, 1);
    lua_createtable(L, 0, 8);
    lua_pushvalue(L, -1);
    lua_setfield(L, LUA_REGISTRYINDEX, 'otb_lang_specs');
  end;
  lua_pushvalue(L, 2);
  lua_setfield(L, -2, PChar(Id));
  lua_pop(L, 1);
  Result := 0;
end;

function lang_remove(L: Plua_State): Integer;
var
  Id: string;
begin
  Id := ArgStr(L, 1);
  PushBool(L, RemoveLanguage(Id));
  if lua_getfield(L, LUA_REGISTRYINDEX, 'otb_lang_specs') = LUA_TTABLE then
  begin
    lua_pushnil(L);
    lua_setfield(L, -2, PChar(Id));
  end;
  lua_pop(L, 1);
  Result := 1;
end;

{ lang.syntax_tree([buf]) -> the buffer's tree-sitter syntax tree as an
  S-expression, or nil, error }
function lang_syntax_tree(L: Plua_State): Integer;
var
  B: TBuffer;
  T, Err: string;
begin
  if (ArgCount(L) >= 1) and not ArgIsNil(L, 1) then B := BufById(L, 1)
  else B := MainForm.ActiveFrame.Buffer;
  T := SyntaxTree(B, Err);
  if T = '' then
  begin
    lua_pushnil(L);
    PushStr(L, Err);
    Exit(2);
  end;
  PushStr(L, T);
  Result := 1;
end;

{ lang.treesitter() -> true/false, the runtime's file or why it is missing }
function lang_treesitter(L: Plua_State): Integer;
begin
  PushBool(L, TSAvailable);
  PushStr(L, TSRuntimeInfo);
  Result := 2;
end;

{ lang.get(id) -> the spec it was defined with, or nil }
function lang_get(L: Plua_State): Integer;
var
  Id: string;
begin
  Id := ArgStr(L, 1);
  Result := 1;
  if FindLanguage(Id) = nil then
  begin
    lua_pushnil(L);
    Exit;
  end;
  if lua_getfield(L, LUA_REGISTRYINDEX, 'otb_lang_specs') <> LUA_TTABLE then
  begin
    lua_pop(L, 1);
    lua_pushnil(L);
    Exit;
  end;
  lua_getfield(L, -1, PChar(Id));
  lua_remove(L, -2);
end;

(* lang.list() -> { {id=, name=, files={...}}, ... } in definition order *)
function lang_list(L: Plua_State): Integer;
var
  I, J: Integer;
  Lg: TLanguage;
begin
  lua_createtable(L, LanguageCount, 0);
  for I := 0 to LanguageCount - 1 do
  begin
    Lg := LanguageAt(I);
    lua_createtable(L, 0, 3);
    PushStr(L, Lg.Id); lua_setfield(L, -2, 'id');
    PushStr(L, Lg.Name); lua_setfield(L, -2, 'name');
    lua_createtable(L, Lg.Files.Count, 0);
    for J := 0 to Lg.Files.Count - 1 do
    begin
      PushStr(L, Lg.Files[J]);
      lua_rawseti(L, -2, J + 1);
    end;
    lua_setfield(L, -2, 'files');
    lua_rawseti(L, -2, I + 1);
  end;
  Result := 1;
end;

{ lang.detect(file_name[, first_line]) -> id or nil }
function lang_detect(L: Plua_State): Integer;
var
  Lg: TLanguage;
begin
  Lg := DetectLanguage(ArgStr(L, 1), OptStr(L, 2, ''));
  if Lg = nil then lua_pushnil(L) else PushStr(L, Lg.Id);
  Result := 1;
end;

{ buf.language([id]) -> language id (or nil), set_by_hand }
(* buf.symbols([id]) -> the outline's symbols: { {name, kind, line,
  end_line, depth, parent}, ... } in line order (parent: index or nil),
  and which parser found them ('tree-sitter', 'ctags', 'patterns', with
  '+tags' when tags files added some, 'tags' or nil) *)
function buf_symbols(L: Plua_State): Integer;
var
  B: TBuffer;
  S: TSymbolArray;
  Src: string;
  Depth: array of Integer;
  I, K: Integer;
begin
  if (ArgCount(L) >= 1) and not ArgIsNil(L, 1) then B := BufById(L, 1)
  else B := MainForm.ActiveFrame.Buffer;
  S := BuildOutline(B, Src);
  SetLength(Depth, Length(S));
  lua_createtable(L, Length(S), 0);
  for I := 0 to High(S) do
  begin
    // a parent may come after its children (outline.MergeScopes)
    Depth[I] := 0;
    K := S[I].Parent;
    while K >= 0 do
    begin
      Inc(Depth[I]);
      K := S[K].Parent;
    end;
    lua_createtable(L, 0, 6);
    PushStr(L, S[I].Name); lua_setfield(L, -2, 'name');
    PushStr(L, S[I].Kind); lua_setfield(L, -2, 'kind');
    PushInt(L, S[I].Line); lua_setfield(L, -2, 'line');
    if S[I].EndLine > 0 then
    begin
      PushInt(L, S[I].EndLine);
      lua_setfield(L, -2, 'end_line');
    end;
    PushInt(L, Depth[I]); lua_setfield(L, -2, 'depth');
    if S[I].Parent >= 0 then
    begin
      PushInt(L, S[I].Parent + 1);
      lua_setfield(L, -2, 'parent');
    end;
    lua_rawseti(L, -2, I + 1);
  end;
  if Src = '' then lua_pushnil(L) else PushStr(L, Src);
  Result := 2;
end;

function buf_language(L: Plua_State): Integer;
var
  B: TBuffer;
begin
  B := BufById(L, 1);
  if B.Language = nil then lua_pushnil(L) else PushStr(L, B.LanguageId);
  PushBool(L, B.LanguageFixed);
  Result := 2;
end;

{ buf.set_language(id, lang|nil): nil finds it from the file again }
function buf_set_language(L: Plua_State): Integer;
begin
  BufById(L, 1).SetLanguage(OptStr(L, 2, ''));
  Result := 0;
end;

{ targets: buf.with / win.with (see the prelude) }
function buf_push_target(L: Plua_State): Integer;
begin
  MainForm.PushTargetBuffer(BufById(L, 1));
  Result := 0;
end;

function app_pop_target(L: Plua_State): Integer;
begin
  MainForm.PopTarget;
  Result := 0;
end;

function buf_list(L: Plua_State): Integer;
var
  I: Integer;
begin
  lua_createtable(L, MainForm.Buffers.Count, 0);
  for I := 0 to MainForm.Buffers.Count - 1 do
  begin
    PushBufInfo(L, MainForm.Buffers[I]);
    lua_rawseti(L, -2, I + 1);
  end;
  Result := 1;
end;

function buf_current(L: Plua_State): Integer;
begin
  PushInt(L, CurBuffer.Id);
  Result := 1;
end;

function buf_info(L: Plua_State): Integer;
begin
  PushBufInfo(L, BufById(L, 1));
  Result := 1;
end;

function buf_open(L: Plua_State): Integer;
begin
  PushInt(L, MainForm.OpenBuffer(ArgStr(L, 1)).Id);
  Result := 1;
end;

function buf_new(L: Plua_State): Integer;
begin
  PushInt(L, MainForm.NewBuffer.Id);
  Result := 1;
end;

function buf_show(L: Plua_State): Integer;
begin
  MainForm.ShowBufferInActive(BufById(L, 1));
  Result := 0;
end;

function buf_close(L: Plua_State): Integer;
begin
  MainForm.CloseBuffer(BufById(L, 1));
  Result := 0;
end;

function buf_save(L: Plua_State): Integer;
var
  B: TBuffer;
begin
  B := BufById(L, 1);
  SaveBufferAs(B, OptStr(L, 2, B.FileName));
  PushStr(L, B.FileName);
  Result := 1;
end;

function buf_set_filename(L: Plua_State): Integer;
begin
  SetBufferFileName(BufById(L, 1), ArgStr(L, 2));
  Result := 0;
end;

function buf_set_modified(L: Plua_State): Integer;
begin
  BufById(L, 1).Modified := ArgBool(L, 2);
  Result := 0;
end;

{ buf.check_files(): reloads the open files that changed outside the editor
  (even with auto_reload off); returns how many }
function buf_check_files(L: Plua_State): Integer;
begin
  PushInt(L, CheckFiles);
  Result := 1;
end;

{ buf.changed_on_disk([id]): the file is not what was last read or saved }
function buf_changed_on_disk(L: Plua_State): Integer;
var
  B: TBuffer;
begin
  B := BufById(L, 1);
  PushBool(L, (B.FileName <> '') and not SameStamp(GetFileStamp(B.FileName), B.DiskStamp));
  Result := 1;
end;

function buf_revert(L: Plua_State): Integer;
begin
  RevertBuffer(BufById(L, 1));
  Result := 0;
end;


{ ---------------- built-in commands ---------------- }

{ app.builtin(name) runs the built-in Pascal command, even when a Lua
  command of the same name replaces it (cmd.<name>() calls this) }
function app_builtin(L: Plua_State): Integer;
var
  P: TCommandProc;
begin
  P := FindCommand(ArgStr(L, 1));
  if P = nil then
    raise EOtbError.CreateFmt('no built-in command "%s"', [ArgStr(L, 1)]);
  P();
  Result := 0;
end;

function app_has_builtin(L: Plua_State): Integer;
begin
  PushBool(L, FindCommand(ArgStr(L, 1)) <> nil);
  Result := 1;
end;

function app_command_help(L: Plua_State): Integer;
begin
  PushStr(L, CommandHelp(ArgStr(L, 1)));
  Result := 1;
end;

(* app.search_settings() -> {pattern, backward, regex, case, word,
  translate_pattern, replacement}; app.search_settings{...} changes them *)
function app_search_settings(L: Plua_State): Integer;
begin
  if lua_type(L, 1) = LUA_TTABLE then
  begin
    SearchPattern := TableStr(L, 1, 'pattern', SearchPattern);
    SearchBackward := TableBool(L, 1, 'backward', SearchBackward);
    SearchRegex := TableBool(L, 1, 'regex', SearchRegex);
    SearchCase := TableBool(L, 1, 'case', SearchCase);
    SearchWord := TableBool(L, 1, 'word', SearchWord);
    TranslatePattern := TableStr(L, 1, 'translate_pattern', TranslatePattern);
    TranslateReplacement := TableStr(L, 1, 'replacement', TranslateReplacement);
    Exit(0);
  end;
  lua_createtable(L, 0, 7);
  PushStr(L, SearchPattern); lua_setfield(L, -2, 'pattern');
  PushBool(L, SearchBackward); lua_setfield(L, -2, 'backward');
  PushBool(L, SearchRegex); lua_setfield(L, -2, 'regex');
  PushBool(L, SearchCase); lua_setfield(L, -2, 'case');
  PushBool(L, SearchWord); lua_setfield(L, -2, 'word');
  PushStr(L, TranslatePattern); lua_setfield(L, -2, 'translate_pattern');
  PushStr(L, TranslateReplacement); lua_setfield(L, -2, 'replacement');
  Result := 1;
end;

{ ---------------- text operations (same routines as the commands) ---------------- }

function LinesArg(L: Plua_State; out L1, L2: Int64): Boolean;
begin
  Result := not ArgIsNil(L, 1);
  if Result then
  begin
    L1 := ArgInt(L, 1);
    L2 := OptInt(L, 2, L1);
  end
  else
    BlockLines(L1, L2);
end;

function ed_indent(L: Plua_State): Integer;
var
  L1, L2: Int64;
begin
  LinesArg(L, L1, L2);
  IndentLines(L1, L2, ArgBool(L, 3));
  Result := 0;
end;

(* ed.sort_lines(l1, l2 [, {col=, len=, descending=, ignore_case=}]) *)
function ed_sort_lines(L: Plua_State): Integer;
var
  L1, L2: Int64;
begin
  LinesArg(L, L1, L2);
  SortLines(L1, L2, StrToIntDef(TableStr(L, 3, 'col', '1'), 1),
    StrToIntDef(TableStr(L, 3, 'len', '0'), 0),
    TableBool(L, 3, 'descending', False), TableBool(L, 3, 'ignore_case', False));
  Result := 0;
end;

function ed_convert_tabs(L: Plua_State): Integer;
var
  L1, L2: Int64;
begin
  LinesArg(L, L1, L2);
  ConvertTabsLines(L1, L2, ArgIsNil(L, 3) or ArgBool(L, 3));
  Result := 0;
end;

function ed_center_lines(L: Plua_State): Integer;
var
  L1, L2: Int64;
begin
  LinesArg(L, L1, L2);
  CenterLines(L1, L2, OptInt(L, 3, EditorOptions.RightMargin));
  Result := 0;
end;

function ed_comment(L: Plua_State): Integer;
var
  L1, L2: Int64;
begin
  LinesArg(L, L1, L2);
  ToggleComment(L1, L2);
  Result := 0;
end;

function ed_align(L: Plua_State): Integer;
begin
  AlignOperator(ArgInt(L, 1), ArgInt(L, 2), ArgStr(L, 3));
  Result := 0;
end;

{ ed.format_paragraph(line, "reformat"|"justify"|"unjustify"[, margin])
  -> the first line after the paragraph }
function ed_format_paragraph(L: Plua_State): Integer;
var
  M: string;
  Mode: TParaMode;
begin
  M := LowerCase(OptStr(L, 2, 'reformat'));
  if M = 'justify' then Mode := pmJustify
  else if M = 'unjustify' then Mode := pmUnjustify
  else if M = 'reformat' then Mode := pmReformat
  else raise EOtbError.CreateFmt('unknown paragraph mode "%s"', [M]);
  PushInt(L, FormatParagraph(OptInt(L, 1, CurLine), Mode,
    OptInt(L, 3, EditorOptions.RightMargin)));
  Result := 1;
end;

function CaseArg(L: Plua_State; I: Integer): Char;
var
  M: string;
begin
  M := LowerCase(ArgStr(L, I));
  if (M = '') or not (M[1] in ['l', 'u', 'p', 't']) then
    raise EOtbError.Create('case must be "lower", "upper", "proper" or "toggle"');
  Result := M[1];
end;

{ ed.change_case(mode) - the block, or the word at the cursor }
function ed_change_case(L: Plua_State): Integer;
begin
  ChangeCaseAtCaret(CaseArg(L, 1));
  Result := 0;
end;

function app_convert_case(L: Plua_State): Integer;
begin
  PushStr(L, ConvertCase(ArgStr(L, 1), CaseArg(L, 2)));
  Result := 1;
end;

function ed_fill_block(L: Plua_State): Integer;
begin
  FillBlock(ArgStr(L, 1));
  Result := 0;
end;

function ed_fill_series(L: Plua_State): Integer;
begin
  FillSeries(OptInt(L, 1, 1), OptInt(L, 2, 1), ArgBool(L, 3));
  Result := 0;
end;

function ed_end_marking(L: Plua_State): Integer;
begin
  Frm.EndMarking;
  Result := 0;
end;

function ed_highlight(L: Plua_State): Integer;
begin
  SetHighlight(OptStr(L, 1, ''));
  Result := 0;
end;

function ed_ruler(L: Plua_State): Integer;
begin
  if not ArgIsNil(L, 1) then Frm.RulerVisible := ArgBool(L, 1);
  PushBool(L, Frm.RulerVisible);
  Result := 1;
end;

{ app.calc_format(n, base [, bits]) -> n as the calculator shows it in
  base 2, 8, 10 or 16 (whole numbers of bits, default 32, unsigned) }
function app_calc_format(L: Plua_State): Integer;
var
  B: Integer;
begin
  B := ArgInt(L, 2);
  if not (B in [2, 8, 10, 16]) then raise Exception.Create('calc_format: base 2, 8, 10 or 16');
  PushStr(L, CalcFormat(lua_tonumberx(L, 1, nil), B, OptInt(L, 3, 32)));
  Result := 1;
end;

function app_calc(L: Plua_State): Integer;
begin
  lua_pushnumber(L, EvalExpr(ArgStr(L, 1)));
  Result := 1;
end;

{ app.compile(command[, dir]) -> exit code; output goes to the *compile*
  buffer and app.next_error() steps through its messages }
function app_compile(L: Plua_State): Integer;
var
  D, Lg: string;
begin
  D := OptStr(L, 2, ExtractFileDir(CurBuffer.FileName));
  if D = '' then D := GetCurrentDir;
  // the buffer's language reads the errors (app.next_error); taken first,
  // as the output buffer may become the current one
  Lg := '';
  if CurBuffer.Language <> nil then Lg := CurBuffer.LanguageId;
  PushInt(L, RunCompiler(ArgStr(L, 1), D));
  SetErrorLanguage(Lg);
  Result := 1;
end;

function app_next_error(L: Plua_State): Integer;
begin
  PushBool(L, GotoError(ArgIsNil(L, 1) or ArgBool(L, 1)));
  Result := 1;
end;

{ app.find_in_files(pattern, mask, dir[, recursive]) -> count; results go
  to the *find* buffer (uses the search settings for case / regex) }
function app_find_in_files(L: Plua_State): Integer;
begin
  PushInt(L, FindInFiles(ArgStr(L, 1), OptStr(L, 2, '*'),
    ExpandFileName(OptStr(L, 3, GetCurrentDir)), ArgIsNil(L, 4) or ArgBool(L, 4)));
  Result := 1;
end;

{ app.replace_in_files(pattern, replacement [, mask [, dir [, recursive]]])
  -> the number of changes. As File Replace: the changed files are opened, not
  saved; files with a definition of the pattern (tags) are done first. }
function app_replace_in_files(L: Plua_State): Integer;
begin
  PushInt(L, FileReplace(ArgStr(L, 1), ArgStr(L, 2), OptStr(L, 3, '*'),
    ExpandFileName(OptStr(L, 4, GetCurrentDir)), ArgIsNil(L, 5) or ArgBool(L, 5), False));
  Result := 1;
end;

{ app.regenerate_tags([dir[, background]]) -> the number of tags stored for
  dir (default the directory otb was started in), or nil when the user
  stopped it. In the background: returns true at once, and editing goes on. }
function app_regenerate_tags(L: Plua_State): Integer;
var
  N: Integer;
begin
  if (ArgCount(L) >= 2) and not ArgIsNil(L, 2) and ArgBool(L, 2) then
  begin
    BackgroundTags(OptStr(L, 1, SessionDir));
    PushBool(L, True);
    Exit(1);
  end;
  N := GenerateTags(OptStr(L, 1, SessionDir));
  if N < 0 then lua_pushnil(L) else PushInt(L, N);
  Result := 1;
end;

{ app.generating_tags() -> the directory tags are being generated for, or nil }
function app_generating_tags(L: Plua_State): Integer;
begin
  if TagsRunning = '' then lua_pushnil(L) else PushStr(L, TagsRunning);
  Result := 1;
end;

{ app.wait_tags([ms]) -> true once no tags are being made or waiting to be
  (background jobs run meanwhile), false when ms (default 60000) ran out }
function app_wait_tags(L: Plua_State): Integer;
begin
  PushBool(L, WaitTags(OptInt(L, 1, 60000)));
  Result := 1;
end;

{ app.stop_tags() -> true, or false when no tags were being generated }
function app_stop_tags(L: Plua_State): Integer;
begin
  PushBool(L, StopTags);
  Result := 1;
end;

procedure PushTag(L: Plua_State; const E: TTagEntry);
begin
  lua_createtable(L, 0, 7);
  PushStr(L, E.Name); lua_setfield(L, -2, 'name');
  PushStr(L, E.Kind); lua_setfield(L, -2, 'kind');
  PushStr(L, E.FileName); lua_setfield(L, -2, 'file');
  if E.Line > 0 then begin PushInt(L, E.Line); lua_setfield(L, -2, 'line'); end;
  if E.EndLine > 0 then begin PushInt(L, E.EndLine); lua_setfield(L, -2, 'end_line'); end;
  if E.Scope <> '' then begin PushStr(L, E.Scope); lua_setfield(L, -2, 'scope'); end;
  if E.Signature <> '' then begin PushStr(L, E.Signature); lua_setfield(L, -2, 'signature'); end;
end;

(* app.tag_search(text[, max]) -> { {name, kind, file, line, ...}, ... } (the
  best max, default 500, as the Go to Symbol dialog finds them), and how many
  match in all *)
function app_tag_search(L: Plua_State): Integer;
var
  A: TTagEntries;
  I, Total: Integer;
  FN: string;
begin
  FN := CurBuffer.FileName;
  if FN <> '' then FN := ExpandFileName(FN);
  A := SearchTags(ActiveTagFiles, ArgStr(L, 1), FN, OptInt(L, 2, 500), Total);
  lua_createtable(L, Length(A), 0);
  for I := 0 to High(A) do
  begin
    PushTag(L, A[I]);
    lua_rawseti(L, -2, I + 1);
  end;
  PushInt(L, Total);
  Result := 2;
end;

(* app.tag_lookup(name) -> { {name, kind, file, line, ...}, ... }: the tags of
  exactly that name, as goto_options (Ctrl+click) lists them *)
(* app.file_tags(file[, text]) -> the file's tags as otb makes them for an
  edited or saved file: {source = "tree-sitter" | "ctags", missing = a name
  tree-sitter lacked (then ctags was used), tags = {...}}; text: the file's
  text (default: its buffer's, else the file's) *)
function app_file_tags(L: Plua_State): Integer;
var
  FN, Text, Src, Missing: string;
  A: TTagEntries;
  B: TBuffer;
  I: Integer;
begin
  FN := ExpandFileName(ArgStr(L, 1));
  if (ArgCount(L) >= 2) and not ArgIsNil(L, 2) then Text := ArgStr(L, 2)
  else
  begin
    B := MainForm.Buffers.FindByFile(FN);
    if B <> nil then Text := B.Master.Lines.Text else Text := ReadFileText(FN);
  end;
  A := FileTagsNow(FN, Text, Src, Missing);
  lua_createtable(L, 0, 3);
  PushStr(L, Src);
  lua_setfield(L, -2, 'source');
  PushStr(L, Missing);
  lua_setfield(L, -2, 'missing');
  lua_createtable(L, Length(A), 0);
  for I := 0 to High(A) do
  begin
    PushTag(L, A[I]);
    lua_rawseti(L, -2, I + 1);
  end;
  lua_setfield(L, -2, 'tags');
  Result := 1;
end;

function app_tag_lookup(L: Plua_State): Integer;
var
  A: TTagEntries;
  I: Integer;
begin
  A := LookupTags(ActiveTagFiles, ArgStr(L, 1));
  lua_createtable(L, Length(A), 0);
  for I := 0 to High(A) do
  begin
    PushTag(L, A[I]);
    lua_rawseti(L, -2, I + 1);
  end;
  Result := 1;
end;

{ app.tag_preview(name[, file[, line]]) -> its file and line, then its whole
  source line (as the lists of tags show below them), or nil }
function app_tag_preview(L: Plua_State): Integer;
var
  A: TTagEntries;
  I: Integer;
  FN: string;
  Line: Int64;
begin
  FN := OptStr(L, 2, '');
  if FN <> '' then FN := ExpandFileName(FN);
  Line := OptInt(L, 3, 0);
  A := LookupTags(ActiveTagFiles, ArgStr(L, 1), FN <> '');
  for I := 0 to High(A) do
    if ((FN = '') or (A[I].FileName = FN)) and ((Line = 0) or (A[I].Line = Line)) then
    begin
      PushStr(L, TagPreview(A[I]));
      Exit(1);
    end;
  lua_pushnil(L);
  Result := 1;
end;

{ app.tag_goto(name[, file[, line]]) -> true, or false when no tag of that
  name (in that file, on that line) is known }
function app_tag_goto(L: Plua_State): Integer;
var
  A: TTagEntries;
  I: Integer;
  FN: string;
  Line: Int64;
begin
  FN := OptStr(L, 2, '');
  if FN <> '' then FN := ExpandFileName(FN);
  Line := OptInt(L, 3, 0);
  A := LookupTags(ActiveTagFiles, ArgStr(L, 1), FN <> '');
  for I := 0 to High(A) do
    if ((FN = '') or (A[I].FileName = FN)) and ((Line = 0) or (A[I].Line = Line)) then
    begin
      GotoTagEntry(A[I]);
      PushBool(L, True);
      Exit(1);
    end;
  PushBool(L, False);
  Result := 1;
end;

{ app.tag_files() -> the tag sources in use, those of the current file first }
function app_tag_files(L: Plua_State): Integer;
var
  A: TStringArray;
  I: Integer;
begin
  A := ActiveTagFiles;
  lua_createtable(L, Length(A), 0);
  for I := 0 to High(A) do
  begin
    PushStr(L, A[I]);
    lua_rawseti(L, -2, I + 1);
  end;
  Result := 1;
end;

{ app.editing_locked() -> true while editing is off (tags being generated) }
function app_editing_locked(L: Plua_State): Integer;
begin
  PushBool(L, MainForm.EditLocked);
  Result := 1;
end;

{ ui.status_hint([panel]) -> the whole text of a status bar panel too narrow
  for it (what hovering shows), else nil; 1 (the default) is the message }
function ui_status_hint(L: Plua_State): Integer;
var
  N: Int64;
  S: string;
begin
  if ArgIsNil(L, 1) then N := 1 else N := ArgInt(L, 1);
  S := MainForm.TruncatedStatus(N - 1);
  if S = '' then lua_pushnil(L) else PushStr(L, S);
  Result := 1;
end;

function app_config_dir(L: Plua_State): Integer;
begin
  PushStr(L, ConfigDir);
  Result := 1;
end;

{ app.get_menu() -> the menu bar in the format app.set_menu takes }
procedure PushMenuItems(L: Plua_State; Parent: TMenuItem; First: Integer);
var
  I, N: Integer;
  M: TMenuItem;
begin
  N := First;
  for I := 0 to Parent.Count - 1 do
  begin
    M := Parent.Items[I];
    if M.IsLine then
      PushStr(L, '-')
    else if M.Count > 0 then
    begin
      lua_createtable(L, M.Count + 1, 0);
      PushStr(L, M.Caption);
      lua_rawseti(L, -2, 1);
      PushMenuItems(L, M, 2);
    end
    else
    begin
      lua_createtable(L, 2, 0);
      PushStr(L, M.Caption);
      lua_rawseti(L, -2, 1);
      PushStr(L, MainForm.MenuBar.CommandOf(M));
      lua_rawseti(L, -2, 2);
    end;
    lua_rawseti(L, -2, N);
    Inc(N);
  end;
end;

function app_get_menu(L: Plua_State): Integer;
begin
  lua_createtable(L, MainForm.MenuBar.Root.Count, 0);
  PushMenuItems(L, MainForm.MenuBar.Root, 1);
  Result := 1;
end;

{ ---------------- win ---------------- }

function win_split(L: Plua_State): Integer;
var
  Msg: string;
begin
  PushBool(L, MainForm.SplitActive(DirArg(L, 1), Msg));
  PushStr(L, Msg);
  Result := 2;
end;

function win_focus(L: Plua_State): Integer;
begin
  PushBool(L, MainForm.FocusDir(DirArg(L, 1)));
  Result := 1;
end;

function win_delete(L: Plua_State): Integer;
var
  Msg: string;
begin
  PushBool(L, MainForm.DeleteDir(DirArg(L, 1), Msg));
  PushStr(L, Msg);
  Result := 2;
end;

function win_close(L: Plua_State): Integer;
begin
  PushBool(L, MainForm.CloseActiveWindow);
  Result := 1;
end;

function win_move_edge(L: Plua_State): Integer;
begin
  PushBool(L, MainForm.MoveActiveEdge(DirArg(L, 1), ArgInt(L, 2)));
  Result := 1;
end;

function win_zoom(L: Plua_State): Integer;
begin
  PushBool(L, MainForm.ToggleZoom);
  Result := 1;
end;

function win_count(L: Plua_State): Integer;
begin
  PushInt(L, MainForm.Frames.Count);
  Result := 1;
end;

function win_mode(L: Plua_State): Integer;
begin
  if MainForm.Mdi then PushStr(L, 'mdi') else PushStr(L, 'brief');
  Result := 1;
end;

function win_set_mode(L: Plua_State): Integer;
var
  M: string;
begin
  M := LowerCase(ArgStr(L, 1));
  if (M <> 'mdi') and (M <> 'brief') then
    raise Exception.CreateFmt('invalid window mode "%s" (use brief or mdi)', [M]);
  MainForm.SetWindowMode(M = 'mdi');
  Result := 0;
end;

{ MDI child windows: count, and the active one's state and tile count }
function win_children(L: Plua_State): Integer;
var
  Lst: TList;
begin
  Lst := TList.Create;
  try
    MainForm.ListChildren(Lst);
    PushInt(L, Lst.Count);
  finally
    Lst.Free;
  end;
  Result := 1;
end;

function win_child_state(L: Plua_State): Integer;
const
  Names: array[TMdiState] of string = ('normal', 'minimized', 'maximized');
var
  C: TMdiChild;
  Lst: TList;
begin
  C := MainForm.ActiveChild;
  if C = nil then
  begin
    lua_pushnil(L);
    PushInt(L, 0);
    Exit(2);
  end;
  PushStr(L, Names[C.State]);
  Lst := TList.Create;
  try
    ChildFrames(C, Lst);
    PushInt(L, Lst.Count);
  finally
    Lst.Free;
  end;
  Result := 2;
end;

{ views (windows): ids, their buffers, and targets }
function ViewArg(L: Plua_State; I: Integer): TEditorFrame;
begin
  if ArgIsNil(L, I) then
    Result := MainForm.ActiveFrame
  else
  begin
    Result := MainForm.FrameById(ArgInt(L, I));
    if Result = nil then
      raise Exception.CreateFmt('no view %d', [ArgInt(L, I)]);
  end;
end;

function win_list(L: Plua_State): Integer;
var
  I: Integer;
  F: TEditorFrame;
  C: TMdiChild;
  Ch: TList;
begin
  Ch := TList.Create;
  try
    MainForm.ListChildren(Ch);
    lua_createtable(L, MainForm.Frames.Count, 0);
    for I := 0 to MainForm.Frames.Count - 1 do
    begin
      F := TEditorFrame(MainForm.Frames[I]);
      lua_createtable(L, 0, 4);
      PushInt(L, F.ViewId); lua_setfield(L, -2, 'id');
      if F.Buffer <> nil then
      begin
        PushInt(L, F.Buffer.Id); lua_setfield(L, -2, 'buffer');
      end;
      PushBool(L, F = MainForm.FocusFrame); lua_setfield(L, -2, 'active');
      C := ChildOf(F);
      if C <> nil then
      begin
        PushInt(L, Ch.IndexOf(C) + 1); lua_setfield(L, -2, 'window');
      end;
      lua_rawseti(L, -2, I + 1);
    end;
  finally
    Ch.Free;
  end;
  Result := 1;
end;

function win_current(L: Plua_State): Integer;
begin
  PushInt(L, MainForm.ActiveFrame.ViewId);
  Result := 1;
end;

function win_buffer(L: Plua_State): Integer;
begin
  PushInt(L, ViewArg(L, 1).Buffer.Id);
  Result := 1;
end;

function win_activate(L: Plua_State): Integer;
begin
  MainForm.SetActiveFrame(ViewArg(L, 1));
  Result := 0;
end;

function win_push_target(L: Plua_State): Integer;
begin
  MainForm.PushTargetFrame(ViewArg(L, 1));
  Result := 0;
end;

{ ---------------- ui ---------------- }

function ui_message(L: Plua_State): Integer;
begin
  MainForm.ShowMsg(OptStr(L, 1, ''));
  Result := 0;
end;

function ui_error(L: Plua_State): Integer;
begin
  MainForm.ShowMsg(OptStr(L, 1, ''), True);
  Result := 0;
end;

function ui_beep(L: Plua_State): Integer;
begin
  Beep;
  Result := 0;
end;

function ui_prompt(L: Plua_State): Integer;
var
  V: string;
begin
  if MainForm.FromMenu then
  begin
    // the dialogs option: a small dialog (title: the optional 3rd argument)
    if AskText(OptStr(L, 3, 'otb'), Trim(ArgStr(L, 1)), ArgStr(L, 1), OptStr(L, 2, ''), V, '', False) then
      PushStr(L, V)
    else
      lua_pushnil(L);
  end
  else if MainForm.Prompt(ArgStr(L, 1), OptStr(L, 2, ''), V) then
    PushStr(L, V)
  else
    lua_pushnil(L);
  Result := 1;
end;

function ui_getkey(L: Plua_State): Integer;
begin
  PushStr(L, MainForm.GetKey(OptStr(L, 1, '')));
  Result := 1;
end;

type
  TLuaFooter = class
    Lines: TStringList;
    function Text(Index: Integer): string;
  end;

function TLuaFooter.Text(Index: Integer): string;
begin
  if Index < Lines.Count then Result := Lines[Index] else Result := '';
end;

{ ui.choose(title, items[, selected[, footers]]) -> index or nil
  footers: what is shown below the list for each item ('' for nothing) }
function ui_choose(L: Plua_State): Integer;
var
  Items, Feet: TStringList;
  Footer: TLuaFooter;
  I, N, R: Integer;
begin
  if lua_type(L, 2) <> LUA_TTABLE then
    raise Exception.Create('bad argument #2 (table of strings expected)');
  if not (lua_type(L, 4) in [LUA_TTABLE, LUA_TNIL]) and (lua_gettop(L) >= 4) then
    raise Exception.Create('bad argument #4 (table of strings expected)');
  Items := TStringList.Create;
  Feet := TStringList.Create;
  Footer := TLuaFooter.Create;
  try
    Footer.Lines := Feet;
    N := lua_rawlen(L, 2);
    for I := 1 to N do
    begin
      lua_rawgeti(L, 2, I);
      Items.Add(lua_tostring(L, -1));
      lua_pop(L, 1);
    end;
    if lua_type(L, 4) = LUA_TTABLE then
    begin
      for I := 1 to N do
      begin
        lua_rawgeti(L, 4, I);
        Feet.Add(lua_tostring(L, -1));
        lua_pop(L, 1);
      end;
      R := MainForm.Choose(ArgStr(L, 1), Items, OptInt(L, 3, 1) - 1, @Footer.Text);
    end
    else
      R := MainForm.Choose(ArgStr(L, 1), Items, OptInt(L, 3, 1) - 1);
  finally
    Footer.Free;
    Feet.Free;
    Items.Free;
  end;
  if R < 0 then lua_pushnil(L) else PushInt(L, R + 1);
  Result := 1;
end;

{ ui.open_dialog([title[, start[, must_exist]]]) -> file name or nil
  must_exist defaults to true; pass false to allow naming a new file. }
function ui_open_dialog(L: Plua_State): Integer;
var
  FN: string;
  MustExist: Boolean;
begin
  if ArgIsNil(L, 3) then MustExist := True else MustExist := ArgBool(L, 3);
  if MainForm.FileDialog(False, MustExist, OptStr(L, 1, 'Open File'),
     OptStr(L, 2, ''), FN) then
    PushStr(L, FN)
  else
    lua_pushnil(L);
  Result := 1;
end;

{ ui.save_dialog([title[, start]]) -> file name or nil (asks before overwriting) }
function ui_save_dialog(L: Plua_State): Integer;
var
  FN: string;
begin
  if MainForm.FileDialog(True, False, OptStr(L, 1, 'Write File'),
     OptStr(L, 2, ''), FN) then
    PushStr(L, FN)
  else
    lua_pushnil(L);
  Result := 1;
end;

{ ---------------- app ---------------- }

function app_bind(L: Plua_State): Integer;
begin
  MainForm.Bind(ArgStr(L, 1), ArgStr(L, 2));
  Result := 0;
end;

function app_unbind(L: Plua_State): Integer;
begin
  MainForm.Unbind(ArgStr(L, 1));
  Result := 0;
end;

function app_binding(L: Plua_State): Integer;
var
  Cmd: string;
begin
  if MainForm.KeyMap.TryGetData(MainForm.NormalizeBinding(ArgStr(L, 1)), Cmd) then
    PushStr(L, Cmd)
  else
    lua_pushnil(L);
  Result := 1;
end;

function app_bindings(L: Plua_State): Integer;
var
  I: Integer;
begin
  lua_createtable(L, 0, MainForm.KeyMap.Count);
  for I := 0 to MainForm.KeyMap.Count - 1 do
  begin
    PushStr(L, MainForm.KeyMap.Data[I]);
    lua_setfield(L, -2, PChar(MainForm.KeyMap.Keys[I]));
  end;
  Result := 1;
end;

function app_keymap(L: Plua_State): Integer;
begin
  PushStr(L, MainForm.KeymapName);
  Result := 1;
end;

function app_keymaps(L: Plua_State): Integer;
var
  List: TStringList;
  I: Integer;
begin
  List := TStringList.Create;
  try
    ListKeymaps(List);
    lua_createtable(L, List.Count, 0);
    for I := 0 to List.Count - 1 do
    begin
      PushStr(L, List[I]);
      lua_rawseti(L, -2, I + 1);
    end;
  finally
    List.Free;
  end;
  Result := 1;
end;

{ app.create_keymap(name [, base [, title]]): a new keymap of the user's,
  a copy of base's keys (none when base is nil or "") }
{ app.version() -> "0.1.0.12", major, minor, patch, build }
function app_version(L: Plua_State): Integer;
var
  A, B, C, D: Integer;
begin
  VersionParts(A, B, C, D);
  PushStr(L, OtbVersion);
  PushInt(L, A);
  PushInt(L, B);
  PushInt(L, C);
  PushInt(L, D);
  Result := 5;
end;

function app_create_keymap(L: Plua_State): Integer;
begin
  CreateKeymap(ArgStr(L, 1), OptStr(L, 3, ''), OptStr(L, 2, ''));
  Result := 0;
end;

function app_load_keymap(L: Plua_State): Integer;
begin
  LoadKeymap(ArgStr(L, 1));
  Result := 0;
end;

function app_save_keymap(L: Plua_State): Integer;
var
  N: string;
begin
  N := OptStr(L, 1, MainForm.KeymapName);
  if not ValidKeymapName(N) then
    raise Exception.CreateFmt('bad keymap name "%s"', [N]);
  SaveCurrentKeymap(N);
  PushStr(L, KeymapFile(N));
  Result := 1;
end;

function app_reset_keymap(L: Plua_State): Integer;
begin
  ResetKeymap(ArgStr(L, 1));
  Result := 0;
end;

function app_mode(L: Plua_State): Integer;
begin
  PushStr(L, MainForm.Mode);
  Result := 1;
end;

function app_set_mode(L: Plua_State): Integer;
begin
  MainForm.SetMode(OptStr(L, 1, ''));
  Result := 0;
end;

function app_commands(L: Plua_State): Integer;
var
  List: TStringList;
  I: Integer;
begin
  List := TStringList.Create;
  try
    MainForm.ListAllCommands(List);
    lua_createtable(L, List.Count, 0);
    for I := 0 to List.Count - 1 do
    begin
      PushStr(L, List[I]);
      lua_rawseti(L, -2, I + 1);
    end;
  finally
    List.Free;
  end;
  Result := 1;
end;

function app_run(L: Plua_State): Integer;
begin
  PushBool(L, MainForm.RunCommand(ArgStr(L, 1)));
  Result := 1;
end;

function app_run_key(L: Plua_State): Integer;
begin
  PushBool(L, MainForm.RunKey(NormalizeKeyName(ArgStr(L, 1))));
  Result := 1;
end;

function app_last_key(L: Plua_State): Integer;
begin
  PushStr(L, MainForm.CurrentKey);
  Result := 1;
end;

function app_last_command(L: Plua_State): Integer;
begin
  PushStr(L, MainForm.LastCommand);
  Result := 1;
end;

function app_consecutive(L: Plua_State): Integer;
begin
  PushInt(L, MainForm.Consecutive);
  Result := 1;
end;

function app_record(L: Plua_State): Integer;
begin
  PushBool(L, MainForm.ToggleRecording);
  Result := 1;
end;

function app_recording(L: Plua_State): Integer;
begin
  PushBool(L, MainForm.Recording);
  Result := 1;
end;

function app_playback(L: Plua_State): Integer;
begin
  PushBool(L, MainForm.Playback);
  Result := 1;
end;

// app.play{ "F3", "Down", {text="abc"}, {prompt="foo"}, {cancel=true}, {item=2},
//   {command="sort_dialog"}, {dialog={col=3, nocase=true, action="ok"}} }
// replays keys exactly like a keystroke macro. A dialog entry answers the
// next dialog: the named fields change, the rest keep their values; action
// is the button (default: the dialog's default button; "cancel" cancels).
function DialogEntry(L: Plua_State; T: Integer): string;
var
  V: TStringList;
  K, S: string;
begin
  V := TStringList.Create;
  try
    lua_pushnil(L);
    while lua_next(L, T) <> 0 do
    begin
      if lua_type(L, -2) = LUA_TSTRING then
      begin
        K := lua_tostring(L, -2);
        case lua_type(L, -1) of
          LUA_TBOOLEAN: S := IntToStr(Ord(lua_toboolean(L, -1) <> 0));
          LUA_TNUMBER: S := FloatToStr(lua_tonumberx(L, -1, nil));
        else
          S := lua_tostring(L, -1);
        end;
        V.Add(K + '=' + S);
      end;
      lua_pop(L, 1);
    end;
    Result := 'D:' + V.CommaText;
  finally
    V.Free;
  end;
end;

// app.menu_command(name): runs it as if chosen from the menu (dialogs
// instead of line prompts) once the current script or command is done
function app_menu_command(L: Plua_State): Integer;
begin
  MainForm.QueueMenuCommand(ArgStr(L, 1));
  Result := 0;
end;

function app_play(L: Plua_State): Integer;
var
  List: TStringList;
  I, N: Integer;
begin
  if lua_type(L, 1) <> LUA_TTABLE then
    raise Exception.Create('bad argument #1 (table expected)');
  List := TStringList.Create;
  try
    N := lua_rawlen(L, 1);
    for I := 1 to N do
    begin
      lua_rawgeti(L, 1, I);
      if lua_type(L, -1) = LUA_TSTRING then
        List.Add('K:' + NormalizeKeyName(lua_tostring(L, -1)))
      else if lua_type(L, -1) = LUA_TTABLE then
      begin
        if TableStr(L, -1, 'text', #0) <> #0 then
          List.Add('C:' + TableStr(L, -1, 'text', ''))
        else if TableStr(L, -1, 'prompt', #0) <> #0 then
          List.Add('P:' + TableStr(L, -1, 'prompt', ''))
        else if TableBool(L, -1, 'cancel', False) then
          List.Add('X:')
        else if TableStr(L, -1, 'item', '') <> '' then
          List.Add('I:' + IntToStr(StrToInt(TableStr(L, -1, 'item', '1')) - 1))
        else if TableStr(L, -1, 'command', '') <> '' then
          List.Add('M:' + TableStr(L, -1, 'command', ''))
        else
        begin
          lua_getfield(L, -1, 'dialog');
          if lua_type(L, -1) = LUA_TTABLE then
            List.Add(DialogEntry(L, lua_gettop(L)));
          lua_pop(L, 1);
        end;
      end;
      lua_pop(L, 1);
    end;
    PushBool(L, MainForm.PlayEntries(List));
  finally
    List.Free;
  end;
  Result := 1;
end;

(* Adds the entries at positions First.. of the table at absolute stack
  index T to Parent (nil = the menu bar). An entry is "-" (separator),
  { caption, "command" } (an item), or { caption, entry, entry, ... }
  (a submenu). *)
procedure AddMenuEntries(L: Plua_State; T: Integer; Parent: TMenuItem;
  First: Integer; const Path: string);
var
  I, N, E: Integer;
  Caption, Where: string;
  Sub: TMenuItem;
begin
  N := lua_rawlen(L, T);
  for I := First to N do
  begin
    lua_rawgeti(L, T, I);
    E := lua_gettop(L);
    Where := Path + '[' + IntToStr(I) + ']';
    try
      if lua_type(L, E) = LUA_TSTRING then
      begin
        if lua_tostring(L, E) <> '-' then
          raise Exception.CreateFmt('menu%s: a string entry must be "-"', [Where]);
        MainForm.MenuBar.AddSeparator(Parent);
      end
      else if lua_type(L, E) = LUA_TTABLE then
      begin
        lua_rawgeti(L, E, 1);
        if lua_type(L, -1) <> LUA_TSTRING then
          raise Exception.CreateFmt('menu%s: the first element must be the caption', [Where]);
        Caption := lua_tostring(L, -1);
        lua_pop(L, 1);
        lua_rawgeti(L, E, 2);
        if lua_type(L, -1) = LUA_TSTRING then
        begin
          MainForm.MenuBar.AddItem(Parent, Caption, lua_tostring(L, -1));
          lua_pop(L, 1);
        end
        else
        begin
          lua_pop(L, 1);
          Sub := MainForm.MenuBar.AddSubmenu(Parent, Caption);
          AddMenuEntries(L, E, Sub, 2, Where);
        end;
      end
      else
        raise Exception.CreateFmt('menu%s: expected a table or "-"', [Where]);
    finally
      lua_settop(L, E - 1);
    end;
  end;
end;

// app.set_menu{ {"&File", {"&Open...", "edit_file"}, "-", ...}, ... }
// replaces the menu bar (an empty table removes it)
function app_set_menu(L: Plua_State): Integer;
begin
  if lua_type(L, 1) <> LUA_TTABLE then
    raise Exception.Create('bad argument #1 (table expected)');
  MainForm.MenuBar.Clear;
  AddMenuEntries(L, 1, nil, 1, '');
  MainForm.MenuBar.Attach;
  MainForm.MenuKeysChanged;
  Result := 0;
end;

function app_open_menu(L: Plua_State): Integer;
begin
  MainForm.OpenMenu;
  Result := 0;
end;

function app_exit(L: Plua_State): Integer;
begin
  MainForm.RequestExit;
  Result := 0;
end;


{ app.project_open(path) opens a file as the project pane does (relative
  paths are under the pane's directory) and selects it in the pane }
function app_project_open(L: Plua_State): Integer;
var
  P: string;
begin
  P := ArgStr(L, 1);
  if (ProjectPane <> nil) and not FilenameIsAbsolute(P) then
    P := IncludeTrailingPathDelimiter(ProjectPane.Root) + P;
  PaneFile := ExpandFileName(P);
  MainForm.RunCommand('project_open_file');
  if ProjectPane <> nil then ProjectPane.Reveal(PaneFile);
  Result := 0;
end;

(* app.open_files{path, ...} (or one path) opens files as dropping them does *)
function app_open_files(L: Plua_State): Integer;
var
  I: Integer;
  F: TStringList;

  procedure Add(const Name: string);
  begin
    if Pos('://', Name) > 0 then F.Add(Name)   // reported by open_files
    else F.Add(ExpandFileName(Name));
  end;

begin
  F := TStringList.Create;
  try
    if lua_type(L, 1) = LUA_TTABLE then
      for I := 1 to lua_rawlen(L, 1) do
      begin
        lua_rawgeti(L, 1, I);
        Add(ArgStr(L, lua_gettop(L)));
        lua_pop(L, 1);
      end
    else
      Add(ArgStr(L, 1));
    FilesToOpen.Assign(F);
  finally
    F.Free;
  end;
  MainForm.RunCommand('open_files');
  Result := 0;
end;

{ app.files_to_open() -> the files open_files opens (for a Lua override) }
function app_files_to_open(L: Plua_State): Integer;
var
  I: Integer;
begin
  lua_newtable(L);
  for I := 0 to FilesToOpen.Count - 1 do
  begin
    PushStr(L, FilesToOpen[I]);
    lua_rawseti(L, -2, I + 1);
  end;
  Result := 1;
end;

{ app.save_context() -> true, or false and the error }
function app_save_context(L: Plua_State): Integer;
var
  E: string;
begin
  E := SaveContext(True);
  PushBool(L, E = '');
  if E <> '' then
  begin
    PushStr(L, E);
    Exit(2);
  end;
  Result := 1;
end;

{ app.context_db([dir]) -> the database the context of dir (the session
  directory by default) is kept in (its .otb folder's, or the central one:
  the context_store setting), and the key dir is kept under in it }
function app_context_db(L: Plua_State): Integer;
var
  D: string;
begin
  D := OptStr(L, 1, SessionDir);
  PushStr(L, ContextDbOf(ExpandFileName(D)));
  PushStr(L, DirKey(ExpandFileName(D)));
  Result := 2;
end;

function app_reload(L: Plua_State): Integer;
begin
  MainForm.RequestReload;
  Result := 0;
end;

function app_last_error(L: Plua_State): Integer;
begin
  PushStr(L, MainForm.LastError);
  Result := 1;
end;

function app_clipboard(L: Plua_State): Integer;
begin
  if ArgIsNil(L, 1) then
  begin
    PushStr(L, NormNL(Clipboard.AsText));
    Result := 1;
  end
  else
  begin
    Clipboard.AsText := ArgStr(L, 1);
    Result := 0;
  end;
end;

function app_script_dirs(L: Plua_State): Integer;
var
  I: Integer;
begin
  lua_createtable(L, MainForm.Lua.ScriptDirs.Count, 0);
  for I := 0 to MainForm.Lua.ScriptDirs.Count - 1 do
  begin
    PushStr(L, MainForm.Lua.ScriptDirs[I]);
    lua_rawseti(L, -2, I + 1);
  end;
  Result := 1;
end;

{ ---- gutter.* ---- }

{ the buffer of an optional id argument, else the target / active one }
function OptBuf(L: Plua_State; I: Integer): TBuffer;
begin
  if (ArgCount(L) >= I) and not ArgIsNil(L, I) then Result := BufById(L, I)
  else Result := MainForm.ActiveFrame.Buffer;
end;

{ the field F of the table at I is set }
function HasField(L: Plua_State; I: Integer; const F: string): Boolean;
begin
  Result := lua_getfield(L, I, PChar(F)) <> LUA_TNIL;
  lua_pop(L, 1);
end;

function ColorField(L: Plua_State; I: Integer; const F: string; Def: TColor): TColor;
var
  S: string;
begin
  if not HasField(L, I, F) then Exit(Def);
  S := TableStr(L, I, F, '');
  if S = '' then Result := clNone else Result := ParseColor(S);
end;

function OptColorStr(C: TColor): string;
begin
  if C = clNone then Result := '' else Result := ColorStr(C);
end;

(* gutter.get() -> {enabled, line_numbers, marks, changes, separator, fold,
  script, script_width, bg, fg, click_command, width} *)
function gutter_get(L: Plua_State): Integer;
var
  O: TEditorOptions;
begin
  O := EditorOptions;
  lua_createtable(L, 0, 12);
  PushBool(L, O.Gutter); lua_setfield(L, -2, 'enabled');
  PushBool(L, O.LineNumbers); lua_setfield(L, -2, 'line_numbers');
  PushBool(L, O.GutterMarks); lua_setfield(L, -2, 'marks');
  PushBool(L, O.GutterChanges); lua_setfield(L, -2, 'changes');
  PushBool(L, O.GutterSeparator); lua_setfield(L, -2, 'separator');
  PushBool(L, O.FoldGutter); lua_setfield(L, -2, 'fold');
  PushBool(L, O.GutterScript); lua_setfield(L, -2, 'script');
  PushInt(L, O.GutterScriptChars); lua_setfield(L, -2, 'script_width');
  PushStr(L, OptColorStr(O.GutterBg)); lua_setfield(L, -2, 'bg');
  PushStr(L, OptColorStr(O.GutterFg)); lua_setfield(L, -2, 'fg');
  PushStr(L, MainForm.GutterClickCommand); lua_setfield(L, -2, 'click_command');
  if MainForm.ActiveFrame.Editor.Gutter.Visible then
    PushInt(L, MainForm.ActiveFrame.Editor.Gutter.Width)
  else
    PushInt(L, 0);
  lua_setfield(L, -2, 'width');
  Result := 1;
end;

(* gutter.set{...}: the fields of gutter.get (but width) *)
function gutter_set(L: Plua_State): Integer;
var
  O: ^TEditorOptions;
begin
  if lua_type(L, 1) <> LUA_TTABLE then raise Exception.Create('gutter.set: a table expected');
  O := @EditorOptions;
  O^.Gutter := TableBool(L, 1, 'enabled', O^.Gutter);
  O^.LineNumbers := TableBool(L, 1, 'line_numbers', O^.LineNumbers);
  O^.GutterMarks := TableBool(L, 1, 'marks', O^.GutterMarks);
  O^.GutterChanges := TableBool(L, 1, 'changes', O^.GutterChanges);
  O^.GutterSeparator := TableBool(L, 1, 'separator', O^.GutterSeparator);
  O^.FoldGutter := TableBool(L, 1, 'fold', O^.FoldGutter);
  O^.GutterScript := TableBool(L, 1, 'script', O^.GutterScript);
  if HasField(L, 1, 'script_width') then
    O^.GutterScriptChars := EnsureRange(StrToIntDef(TableStr(L, 1, 'script_width', '2'), 2), 1, 20);
  O^.GutterBg := ColorField(L, 1, 'bg', O^.GutterBg);
  O^.GutterFg := ColorField(L, 1, 'fg', O^.GutterFg);
  if HasField(L, 1, 'click_command') then
    MainForm.GutterClickCommand := TableStr(L, 1, 'click_command', '');
  MainForm.RefreshGutters;
  Result := 0;
end;

(* gutter.mark(line, text[, {fg=, bg=, hint=, group=, buf=}]) *)
function gutter_mark(L: Plua_State): Integer;
var
  M: TGutterMark;
  B: TBuffer;
begin
  M := NewGutterMark(ArgInt(L, 1) - 1, ArgStr(L, 2));
  B := MainForm.ActiveFrame.Buffer;
  if lua_type(L, 3) = LUA_TTABLE then
  begin
    M.Fg := ColorField(L, 3, 'fg', clNone);
    M.Bg := ColorField(L, 3, 'bg', clNone);
    M.Hint := TableStr(L, 3, 'hint', '');
    M.Group := TableStr(L, 3, 'group', '');
    if HasField(L, 3, 'buf') then
    begin
      lua_getfield(L, 3, 'buf');
      B := BufById(L, lua_gettop(L));
      lua_pop(L, 1);
    end;
  end;
  if (M.Line < 0) or (M.Line >= B.TotalLines) then
    raise Exception.CreateFmt('line %d is outside the buffer', [M.Line + 1]);
  B.Marks.SetMark(M);
  MainForm.RefreshGutters;
  Result := 0;
end;

{ gutter.unmark(line[, group[, buf]]) -> count removed }
function gutter_unmark(L: Plua_State): Integer;
begin
  PushInt(L, OptBuf(L, 3).Marks.Remove(ArgInt(L, 1) - 1, OptStr(L, 2, '')));
  MainForm.RefreshGutters;
  Result := 1;
end;

{ gutter.clear([group[, buf]]) -> count removed }
function gutter_clear(L: Plua_State): Integer;
begin
  PushInt(L, OptBuf(L, 2).Marks.Remove(-1, OptStr(L, 1, '')));
  MainForm.RefreshGutters;
  Result := 1;
end;

(* gutter.marks([group[, buf]]) -> { {line, text, fg, bg, hint, group}, ... } *)
function gutter_marks(L: Plua_State): Integer;
var
  B: TBuffer;
  G: string;
  I, N: Integer;
  M: TGutterMark;
begin
  G := OptStr(L, 1, '');
  B := OptBuf(L, 2);
  lua_newtable(L);
  N := 0;
  for I := 0 to B.Marks.Count - 1 do
  begin
    M := B.Marks[I];
    if (G <> '') and (M.Group <> G) then Continue;
    lua_createtable(L, 0, 6);
    PushInt(L, M.Line + 1); lua_setfield(L, -2, 'line');
    PushStr(L, M.Text); lua_setfield(L, -2, 'text');
    PushStr(L, OptColorStr(M.Fg)); lua_setfield(L, -2, 'fg');
    PushStr(L, OptColorStr(M.Bg)); lua_setfield(L, -2, 'bg');
    PushStr(L, M.Hint); lua_setfield(L, -2, 'hint');
    PushStr(L, M.Group); lua_setfield(L, -2, 'group');
    Inc(N);
    lua_rawseti(L, -2, N);
  end;
  Result := 1;
end;

{ gutter.on_click(command | nil): the command a gutter click runs }
function gutter_on_click(L: Plua_State): Integer;
begin
  if ArgIsNil(L, 1) then MainForm.GutterClickCommand := ''
  else MainForm.GutterClickCommand := ArgStr(L, 1);
  Result := 0;
end;

{ gutter.clicked() -> line, part of the last click (nil if none) }
function gutter_clicked(L: Plua_State): Integer;
begin
  if MainForm.GutterClickLine <= 0 then
  begin
    lua_pushnil(L);
    Exit(1);
  end;
  PushInt(L, MainForm.GutterClickLine);
  PushStr(L, MainForm.GutterClickPart);
  Result := 2;
end;

{ gutter.click(line[, part]): acts as a click in the active window's gutter }
function gutter_click(L: Plua_State): Integer;
var
  M: TGutterMark;
begin
  MainForm.GutterClickLine := ArgInt(L, 1);
  MainForm.GutterClickPart := OptStr(L, 2, 'script');
  if MainForm.GutterClickCommand <> '' then
    MainForm.RunCommand(MainForm.GutterClickCommand)
  else if MainForm.ActiveFrame.Buffer.Marks.Find(MainForm.GutterClickLine - 1, M) and
    (M.Hint <> '') then
    MainForm.ShowMsg(M.Hint);
  Result := 0;
end;

{ ---- messages.* (the message pane) ---- }

function MPane: TMessagePane;
begin
  if MessagePane = nil then raise Exception.Create('no message pane');
  Result := MessagePane;
end;

function TabArg(L: Plua_State; I: Integer): TMsgTab;
begin
  if (ArgCount(L) < I) or ArgIsNil(L, I) then Exit(MPane.Tab);
  if not MsgTabFromName(ArgStr(L, I), Result) then
    raise Exception.CreateFmt('unknown tab "%s" (messages, errors, console or find)', [ArgStr(L, I)]);
end;

{ messages.show([on[, tab]]): open (default) or collapse; tab picks one }
function messages_show(L: Plua_State): Integer;
var
  T: TMsgTab;
begin
  T := TabArg(L, 2);
  if (ArgCount(L) >= 1) and not ArgIsNil(L, 1) and not ArgBool(L, 1) then
    MPane.Collapsed := True
  else
    MPane.ShowTab(T);
  Result := 0;
end;

{ messages.shown() -> open (not collapsed) }
function messages_shown(L: Plua_State): Integer;
begin
  PushBool(L, not MPane.Collapsed);
  Result := 1;
end;

{ messages.tab([name]) -> the current tab: 'messages', 'errors', 'console',
  'find', or the id of a script's view; nil when every tab is closed. name
  makes a tab current (and gives it its tab again when it was closed). }
function messages_tab(L: Plua_State): Integer;
var
  V: TPaneView;
begin
  if (ArgCount(L) >= 1) and not ArgIsNil(L, 1) then
  begin
    V := MPane.Strip.Find(ArgStr(L, 1));
    if V = nil then
      raise Exception.CreateFmt('unknown tab "%s" (messages, errors, console, find or a view''s id)',
        [ArgStr(L, 1)]);
    MPane.Strip.Active := V;
  end;
  if MPane.Strip.Active = nil then lua_pushnil(L) else PushStr(L, MPane.Strip.Active.Id);
  Result := 1;
end;

{ messages.add(tab, text): appends to a tab (console lines get no time) }
function messages_add(L: Plua_State): Integer;
var
  T: TMsgTab;
begin
  T := TabArg(L, 1);
  MPane.Add(T, OptStr(L, 2, ''), T <> mtConsole);
  Result := 0;
end;

{ messages.lines([tab]) -> the tab's lines }
function messages_lines(L: Plua_State): Integer;
var
  S: TStringList;
  I: Integer;
begin
  S := TStringList.Create;
  try
    MPane.GetLines(TabArg(L, 1), S);
    lua_createtable(L, S.Count, 0);
    for I := 0 to S.Count - 1 do
    begin
      PushStr(L, S[I]);
      lua_rawseti(L, -2, I + 1);
    end;
  finally
    S.Free;
  end;
  Result := 1;
end;

{ messages.clear([tab]) }
function messages_clear(L: Plua_State): Integer;
begin
  MPane.Clear(TabArg(L, 1));
  Result := 0;
end;

{ messages.height([px]) -> the open height }
function messages_height(L: Plua_State): Integer;
begin
  if (ArgCount(L) >= 1) and not ArgIsNil(L, 1) then MPane.OpenHeight := ArgInt(L, 1);
  PushInt(L, MPane.OpenHeight);
  Result := 1;
end;

function messages_focus(L: Plua_State): Integer;
begin
  MPane.FocusMemo;
  Result := 0;
end;

{ ---- view.* (the panes' views: tabs of the message pane and the side pane) ---- }

const
  ViewKindNames: array[TViewKind] of string = ('builtin', 'text', 'tree');

{ the view named by argument I }
function PaneViewArg(L: Plua_State; I: Integer): TPaneView;
var
  Id: string;
begin
  Id := ArgStr(L, I);
  Result := FindView(Id);
  if Result = nil then raise Exception.CreateFmt('no view "%s"', [Id]);
end;

function PaneOf(V: TPaneView): TViewPane;
begin
  Result := ViewPanes[HostOf(V)];
  if Result = nil then raise Exception.Create('no pane');
end;

function HostArg(L: Plua_State; I: Integer; Def: TViewHost): TViewHost;
begin
  Result := Def;
  if (ArgCount(L) >= I) and not ArgIsNil(L, I) and
    not ViewHostFromName(ArgStr(L, I), Result) then
    raise Exception.CreateFmt('unknown pane "%s" (bottom or left)', [ArgStr(L, I)]);
end;

{ an absolute stack index }
function AbsIdx(L: Plua_State; I: Integer): Integer;
begin
  if (I < 0) and (I > LUA_REGISTRYINDEX) then Result := lua_gettop(L) + I + 1 else Result := I;
end;

(* the items of the table at Idx as children of Parent (nil: top level):
   each a string, or {text=, id=, hint=, children={...}, lazy=, expanded=} *)
procedure FillItems(L: Plua_State; Idx: Integer; T: TTreeContent; Parent: TTreeNode);
var
  I, N: Integer;
  Txt, Id, H: string;
  Node: TTreeNode;
  Lazy, Exp: Boolean;
begin
  Idx := AbsIdx(L, Idx);
  N := lua_rawlen(L, Idx);
  for I := 1 to N do
  begin
    case lua_rawgeti(L, Idx, I) of
      LUA_TSTRING:
        begin
          Txt := lua_tostring(L, -1);
          T.AddItem(Parent, Txt, Txt, '', False);
        end;
      LUA_TTABLE:
        begin
          Txt := TableStr(L, -1, 'text', '');
          Id := TableStr(L, -1, 'id', Txt);
          H := TableStr(L, -1, 'hint', '');
          Lazy := TableBool(L, -1, 'lazy', False);
          Exp := TableBool(L, -1, 'expanded', False);
          Node := T.AddItem(Parent, Txt, Id, H, Lazy);
          if lua_getfield(L, -1, 'children') = LUA_TTABLE then FillItems(L, -1, T, Node);
          lua_pop(L, 1);
          if Exp and not Lazy then Node.Expanded := True;
        end;
    end;
    lua_pop(L, 1);
  end;
end;

{ lines of a text view: from the table at Idx }
procedure TableLines(L: Plua_State; Idx: Integer; Lines: TStrings);
var
  I, N: Integer;
begin
  Idx := AbsIdx(L, Idx);
  N := lua_rawlen(L, Idx);
  Lines.BeginUpdate;
  try
    Lines.Clear;
    for I := 1 to N do
    begin
      lua_rawgeti(L, Idx, I);
      Lines.Add(lua_tostring(L, -1));
      lua_pop(L, 1);
    end;
  finally
    Lines.EndUpdate;
  end;
end;

procedure PushLines(L: Plua_State; Lines: TStrings);
var
  I: Integer;
begin
  lua_createtable(L, Lines.Count, 0);
  for I := 0 to Lines.Count - 1 do
  begin
    PushStr(L, Lines[I]);
    lua_rawseti(L, -2, I + 1);
  end;
end;

{ the script's callbacks of a view (view.define's table): runs one }
procedure ScriptViewEvent(V: TPaneView; const Event, Item: string; Line: Integer; Node: TTreeNode);
var
  L: Plua_State;
  Top, NArgs: Integer;
  Ok: Boolean;
  Err: string;
begin
  if (MainForm = nil) or (MainForm.Lua = nil) or (MainForm.Lua.L = nil) then Exit;
  L := MainForm.Lua.L;
  Top := lua_gettop(L);
  try
    if lua_getfield(L, LUA_REGISTRYINDEX, 'otb_views') <> LUA_TTABLE then Exit;
    if lua_getfield(L, -1, PChar(V.Id)) <> LUA_TTABLE then Exit;
    if Event = 'menu' then
    begin
      // menu = list of {caption, fn}: fn(item, view)
      if lua_getfield(L, -1, 'menu') <> LUA_TTABLE then Exit;
      if lua_rawgeti(L, -1, Line + 1) <> LUA_TTABLE then Exit;
      if lua_rawgeti(L, -1, 2) <> LUA_TFUNCTION then Exit;
      PushStr(L, Item);
      PushStr(L, V.Id);
      NArgs := 2;
    end
    else
    begin
      if lua_getfield(L, -1, PChar('on_' + Event)) <> LUA_TFUNCTION then Exit;
      if Event = 'activate' then
      begin
        // text: (line, text, view); tree: (item, text, view)
        if V.Kind = vkText then
        begin
          PushInt(L, Line);
          PushStr(L, Item);
        end
        else
        begin
          PushStr(L, Item);
          if Node <> nil then PushStr(L, Node.Text) else PushStr(L, '');
        end;
        PushStr(L, V.Id);
        NArgs := 3;
      end
      else if Event = 'expand' then
      begin
        PushStr(L, Item);
        PushStr(L, V.Id);
        NArgs := 2;
      end
      else
      begin
        PushStr(L, V.Id);
        NArgs := 1;
      end;
    end;
    if Event = 'expand' then
    begin
      // on_expand(item, view) returns the item's children
      Ok := MainForm.Lua.CallTopN(NArgs, 1, Err);
      if Ok and (lua_type(L, -1) = LUA_TTABLE) and (V.Content is TTreeContent) then
        FillItems(L, -1, TTreeContent(V.Content), Node);
    end
    else
      Ok := MainForm.Lua.CallTop(NArgs, Err);
    if not Ok then MainForm.ReportError(Err);
  finally
    lua_settop(L, Top);
  end;
end;

(* view.define{id=, title=, pane="bottom"|"left", kind="text"|"tree", hint=,
   closable=true, open=true, owner=, lines={...}, items={...}, menu={{caption,
   fn}, ...}, on_activate=, on_expand=, on_refresh=, on_open=, on_close=}
   -> id. Defining an id again replaces that view. *)
function view_define(L: Plua_State): Integer;
var
  Id, K: string;
  H: TViewHost;
  V, Old: TPaneView;
  I, N: Integer;
  Pn: TViewPane;
  WasOpen: Boolean;
begin
  if lua_type(L, 1) <> LUA_TTABLE then raise Exception.Create('view.define: a table expected');
  Id := Trim(TableStr(L, 1, 'id', ''));
  if Id = '' then raise Exception.Create('view.define: id missing');
  if (Pos(',', Id) > 0) or (Pos(' ', Id) > 0) or (Pos('=', Id) > 0) then
    raise Exception.CreateFmt('view.define: bad id "%s" (no spaces, commas or =)', [Id]);
  if not ViewHostFromName(TableStr(L, 1, 'pane', 'bottom'), H) then
    raise Exception.CreateFmt('view.define: unknown pane "%s" (bottom or left)',
      [TableStr(L, 1, 'pane', '')]);
  Pn := ViewPanes[H];
  if Pn = nil then raise Exception.Create('no pane');
  K := TableStr(L, 1, 'kind', 'text');
  Old := FindView(Id);
  WasOpen := True;
  if Old <> nil then
  begin
    if not Old.Script then raise Exception.CreateFmt('view.define: "%s" is a built-in view', [Id]);
    WasOpen := Old.Open;
    PaneOf(Old).DropView(Old);
  end;
  if K = 'tree' then V := TPaneView.Create(Id, TableStr(L, 1, 'title', Id), vkTree)
  else if K = 'text' then V := TPaneView.Create(Id, TableStr(L, 1, 'title', Id), vkText)
  else raise Exception.CreateFmt('view.define: unknown kind "%s" (text or tree)', [K]);
  V.Hint := TableStr(L, 1, 'hint', '');
  V.Owner := TableStr(L, 1, 'owner', '');
  V.Closable := TableBool(L, 1, 'closable', True);
  V.Open := WasOpen and TableBool(L, 1, 'open', True);
  if lua_getfield(L, 1, 'menu') = LUA_TTABLE then
  begin
    N := lua_rawlen(L, -1);
    for I := 1 to N do
    begin
      if lua_rawgeti(L, -1, I) = LUA_TTABLE then
      begin
        lua_rawgeti(L, -1, 1);
        V.MenuCaptions.Add(lua_tostring(L, -1));
        lua_pop(L, 1);
      end;
      lua_pop(L, 1);
    end;
  end;
  lua_pop(L, 1);
  if V.Kind = vkTree then V.Content := TTreeContent.CreateFor(Pn, V)
  else
  begin
    V.Content := TTextContent.CreateFor(Pn, V);
    if MessagePane <> nil then
    begin
      V.Content.Font.Name := MessagePane.ViewOf(mtMessages).Content.Font.Name;
      V.Content.Font.Size := MessagePane.ViewOf(mtMessages).Content.Font.Size;
    end;
  end;
  // the callbacks: the table itself, by id
  if lua_getfield(L, LUA_REGISTRYINDEX, 'otb_views') <> LUA_TTABLE then
  begin
    lua_pop(L, 1);
    lua_newtable(L);
    lua_pushvalue(L, -1);
    lua_setfield(L, LUA_REGISTRYINDEX, 'otb_views');
  end;
  lua_pushvalue(L, 1);
  lua_setfield(L, -2, PChar(Id));
  lua_pop(L, 1);
  Pn.AddScriptView(V);
  // (getfield first: it always pushes, and the pop must match it)
  if (lua_getfield(L, 1, 'lines') = LUA_TTABLE) and (V.Kind = vkText) then
    TableLines(L, -1, TTextContent(V.Content).Lines);
  lua_pop(L, 1);
  if (lua_getfield(L, 1, 'items') = LUA_TTABLE) and (V.Kind = vkTree) then
    FillItems(L, -1, TTreeContent(V.Content), nil);
  lua_pop(L, 1);
  PushStr(L, Id);
  Result := 1;
end;

{ view.remove(id): a script's view goes (built-in ones can only be closed) }
function view_remove(L: Plua_State): Integer;
var
  V: TPaneView;
  Id: string;
begin
  V := PaneViewArg(L, 1);
  if not V.Script then raise Exception.CreateFmt('"%s" is a built-in view: close it instead', [V.Id]);
  Id := V.Id;
  PaneOf(V).DropView(V);
  if lua_getfield(L, LUA_REGISTRYINDEX, 'otb_views') = LUA_TTABLE then
  begin
    lua_pushnil(L);
    lua_setfield(L, -2, PChar(Id));
  end;
  lua_pop(L, 1);
  Result := 0;
end;

{ view.open(id[, focus]): its pane opens on it (its tab comes back) }
function view_open(L: Plua_State): Integer;
var
  V: TPaneView;
  F: Boolean;
begin
  V := PaneViewArg(L, 1);
  F := (ArgCount(L) >= 2) and not ArgIsNil(L, 2) and ArgBool(L, 2);
  if F and (V = MessagePane.ViewOf(mtFind)) then
  begin
    MessagePane.ShowView(V, False);
    MessagePane.FocusMemo;
  end
  else if F and (V = ProjectPane.ProjectView) then
    ProjectPane.FocusTree
  else
    PaneOf(V).ShowView(V, F);
  Result := 0;
end;

{ view.close(id): its tab goes (view.open brings it back) }
function view_close(L: Plua_State): Integer;
var
  V: TPaneView;
begin
  V := PaneViewArg(L, 1);
  if not V.Closable then raise Exception.CreateFmt('view "%s" cannot be closed', [V.Id]);
  if PaneOf(V).ContainsControl(Screen.ActiveControl) and (PaneOf(V).Strip.Active = V) then
    MainForm.FocusActive;
  PaneOf(V).CloseView(V);
  Result := 0;
end;

{ view.toggle(id) -> shown: closes it when it is what its open pane shows,
  else opens it }
function view_toggle(L: Plua_State): Integer;
var
  V: TPaneView;
begin
  V := PaneViewArg(L, 1);
  if V.Shown and V.Closable then PaneOf(V).CloseView(V)
  else PaneOf(V).ShowView(V, False);
  PushBool(L, V.Shown);
  Result := 1;
end;

{ view.is_open(id) -> has a tab, is shown (the current tab of an open pane) }
function view_is_open(L: Plua_State): Integer;
var
  V: TPaneView;
begin
  V := PaneViewArg(L, 1);
  PushBool(L, V.Open);
  PushBool(L, V.Shown);
  Result := 2;
end;

(* view.list([pane]) -> { {id, title, pane, kind, open, shown, current,
   closable, owner}, ... } in tab order *)
function view_list(L: Plua_State): Integer;
var
  H, H0, H1: TViewHost;
  I, N: Integer;
  V: TPaneView;
begin
  if (ArgCount(L) >= 1) and not ArgIsNil(L, 1) then
  begin
    H0 := HostArg(L, 1, vhBottom);
    H1 := H0;
  end
  else
  begin
    H0 := Low(TViewHost);
    H1 := High(TViewHost);
  end;
  lua_createtable(L, 0, 0);
  N := 0;
  for H := H0 to H1 do
    if ViewPanes[H] <> nil then
      for I := 0 to ViewPanes[H].Strip.Count - 1 do
      begin
        V := ViewPanes[H].Strip.View(I);
        lua_createtable(L, 0, 9);
        PushStr(L, V.Id); lua_setfield(L, -2, 'id');
        PushStr(L, V.Title); lua_setfield(L, -2, 'title');
        PushStr(L, ViewHostName(H)); lua_setfield(L, -2, 'pane');
        PushStr(L, ViewKindNames[V.Kind]); lua_setfield(L, -2, 'kind');
        PushBool(L, V.Open); lua_setfield(L, -2, 'open');
        PushBool(L, V.Shown); lua_setfield(L, -2, 'shown');
        PushBool(L, V = ViewPanes[H].Strip.Active); lua_setfield(L, -2, 'current');
        PushBool(L, V.Closable); lua_setfield(L, -2, 'closable');
        PushStr(L, V.Owner); lua_setfield(L, -2, 'owner');
        Inc(N);
        lua_rawseti(L, -2, N);
      end;
  Result := 1;
end;

{ view.current([pane]) -> the id of a pane's current tab (default bottom), or nil }
function view_current(L: Plua_State): Integer;
var
  H: TViewHost;
begin
  H := HostArg(L, 1, vhBottom);
  if (ViewPanes[H] = nil) or (ViewPanes[H].Strip.Active = nil) then lua_pushnil(L)
  else PushStr(L, ViewPanes[H].Strip.Active.Id);
  Result := 1;
end;

{ view.pane(pane[, open]) -> open: a pane open (true) or collapsed (false) }
function view_pane(L: Plua_State): Integer;
var
  H: TViewHost;
begin
  H := HostArg(L, 1, vhBottom);
  if ViewPanes[H] = nil then raise Exception.Create('no pane');
  if (ArgCount(L) >= 2) and not ArgIsNil(L, 2) then
    ViewPanes[H].PaneCollapsed := not ArgBool(L, 2);
  PushBool(L, not ViewPanes[H].PaneCollapsed);
  Result := 1;
end;

{ view.title(id[, title]) -> its title }
function view_title(L: Plua_State): Integer;
var
  V: TPaneView;
begin
  V := PaneViewArg(L, 1);
  if (ArgCount(L) >= 2) and not ArgIsNil(L, 2) then
  begin
    V.Title := ArgStr(L, 2);
    V.Pane.Changed;
  end;
  PushStr(L, V.Title);
  Result := 1;
end;

function BuiltinMsgTab(V: TPaneView; out T: TMsgTab): Boolean;
begin
  Result := (MessagePane <> nil) and MessagePane.BuiltinTab(V, T);
end;

{ view.append(id, text): lines at the end of a text view (or of messages,
  errors, console: as messages.add) }
function view_append(L: Plua_State): Integer;
var
  V: TPaneView;
  T: TMsgTab;
  M: TTextContent;
  S: TStringList;
  I: Integer;
begin
  V := PaneViewArg(L, 1);
  if BuiltinMsgTab(V, T) then
  begin
    if T = mtFind then raise Exception.Create('the find view holds File Find''s results only');
    MessagePane.Add(T, OptStr(L, 2, ''), T <> mtConsole);
    Exit(0);
  end;
  if not (V.Content is TTextContent) then
    raise Exception.CreateFmt('view "%s" is not a text view', [V.Id]);
  M := TTextContent(V.Content);
  S := TStringList.Create;
  try
    S.Text := OptStr(L, 2, '');
    if S.Count = 0 then S.Add('');
    M.Lines.BeginUpdate;
    try
      for I := 0 to S.Count - 1 do M.Lines.Add(S[I]);
      while M.Lines.Count > MaxPaneLines do M.Lines.Delete(0);
    finally
      M.Lines.EndUpdate;
    end;
  finally
    S.Free;
  end;
  if V.Shown then M.CaretPos := Point(0, M.Lines.Count - 1)
  else
  begin
    Inc(V.Unseen);
    V.Pane.Changed;
  end;
  Result := 0;
end;

(* view.set_lines(id, {lines}): a text view's lines *)
function view_set_lines(L: Plua_State): Integer;
var
  V: TPaneView;
begin
  V := PaneViewArg(L, 1);
  if not (V.Content is TTextContent) then
    raise Exception.CreateFmt('view "%s" is not a text view', [V.Id]);
  if lua_type(L, 2) <> LUA_TTABLE then raise Exception.Create('a table of lines expected');
  TableLines(L, 2, TTextContent(V.Content).Lines);
  Result := 0;
end;

{ view.lines(id) -> a text view's lines (messages, errors, console: theirs;
  find: the current search's results) }
function view_lines(L: Plua_State): Integer;
var
  V: TPaneView;
  T: TMsgTab;
  S: TStringList;
begin
  V := PaneViewArg(L, 1);
  S := TStringList.Create;
  try
    if BuiltinMsgTab(V, T) then MessagePane.GetLines(T, S)
    else if V.Content is TTextContent then S.Assign(TTextContent(V.Content).Lines)
    else raise Exception.CreateFmt('view "%s" has no lines', [V.Id]);
    PushLines(L, S);
  finally
    S.Free;
  end;
  Result := 1;
end;

{ view.clear(id): empties a text or tree view (messages, errors, console,
  find too) }
function view_clear(L: Plua_State): Integer;
var
  V: TPaneView;
  T: TMsgTab;
begin
  V := PaneViewArg(L, 1);
  if BuiltinMsgTab(V, T) then MessagePane.Clear(T)
  else if V.Content is TTextContent then TTextContent(V.Content).Lines.Clear
  else if V.Content is TTreeContent then TTreeContent(V.Content).Items.Clear
  else raise Exception.CreateFmt('view "%s" cannot be cleared', [V.Id]);
  V.Unseen := 0;
  V.Pane.Changed;
  Result := 0;
end;

function TreeOf(V: TPaneView): TTreeContent;
begin
  if not (V.Content is TTreeContent) then
    raise Exception.CreateFmt('view "%s" is not a tree view', [V.Id]);
  Result := TTreeContent(V.Content);
end;

(* view.set_items(id, {items}[, item]): a tree view's items, or one item's
   children *)
function view_set_items(L: Plua_State): Integer;
var
  T: TTreeContent;
  N: TTreeNode;
begin
  T := TreeOf(PaneViewArg(L, 1));
  if lua_type(L, 2) <> LUA_TTABLE then raise Exception.Create('a table of items expected');
  N := nil;
  if (ArgCount(L) >= 3) and not ArgIsNil(L, 3) then
  begin
    N := T.FindItem(ArgStr(L, 3));
    if N = nil then raise Exception.CreateFmt('no item "%s"', [ArgStr(L, 3)]);
  end;
  T.Items.BeginUpdate;
  try
    if N = nil then T.Items.Clear
    else
    begin
      N.DeleteChildren;
      if N.Data <> nil then TTreeItem(N.Data).Lazy := False;
    end;
    FillItems(L, 2, T, N);
    if N <> nil then N.Expanded := True;
  finally
    T.Items.EndUpdate;
  end;
  Result := 0;
end;

{ view.selected(id) -> tree: the item's id and text; text: the caret's line
  number and text; project: the selected path }
function view_selected(L: Plua_State): Integer;
var
  V: TPaneView;
  T: TTreeContent;
  M: TTextContent;
  N: Integer;
begin
  V := PaneViewArg(L, 1);
  if V.Content is TTreeContent then
  begin
    T := TTreeContent(V.Content);
    if T.Selected = nil then
    begin
      lua_pushnil(L);
      Exit(1);
    end;
    PushStr(L, T.ItemId(T.Selected));
    PushStr(L, T.Selected.Text);
    Exit(2);
  end;
  if V.Content is TTextContent then
  begin
    M := TTextContent(V.Content);
    N := M.CaretLine;
    PushInt(L, N);
    if (N >= 1) and (N <= M.Lines.Count) then PushStr(L, M.Lines[N - 1]) else PushStr(L, '');
    Exit(2);
  end;
  if V = ProjectPane.ProjectView then
  begin
    PushStr(L, ProjectPane.SelectedPath);
    Exit(1);
  end;
  lua_pushnil(L);
  Result := 1;
end;

{ view.select(id, item) -> found: selects a tree view's item }
function view_select(L: Plua_State): Integer;
var
  T: TTreeContent;
  N: TTreeNode;
begin
  T := TreeOf(PaneViewArg(L, 1));
  N := T.FindItem(ArgStr(L, 2));
  if N <> nil then
  begin
    T.Selected := N;
    N.MakeVisible;
  end;
  PushBool(L, N <> nil);
  Result := 1;
end;

{ view.expand(id, item[, on]) -> found: expands (or collapses) an item }
function view_expand(L: Plua_State): Integer;
var
  T: TTreeContent;
  N: TTreeNode;
begin
  T := TreeOf(PaneViewArg(L, 1));
  N := T.FindItem(ArgStr(L, 2));
  if N <> nil then N.Expanded := (ArgCount(L) < 3) or ArgIsNil(L, 3) or ArgBool(L, 3);
  PushBool(L, N <> nil);
  Result := 1;
end;

{ win.new([file[, side]]) -> the new window's id: an MDI window, or in Brief
  mode the active window split (side: right (default), left, up, down) }
function win_new(L: Plua_State): Integer;
var
  F: TEditorFrame;
  D: TDirection;
  M, FN: string;
begin
  D := dirRight;
  if (ArgCount(L) >= 2) and not ArgIsNil(L, 2) then D := DirArg(L, 2);
  FN := '';
  if (ArgCount(L) >= 1) and not ArgIsNil(L, 1) then FN := ArgStr(L, 1);
  if FN <> '' then FN := ExpandFileName(FN);
  F := NewEditorWindow(FN, D, M);
  if F = nil then raise Exception.Create(M);
  PushInt(L, F.ViewId);
  Result := 1;
end;

{ ---- project.* (the project pane) ---- }

function Pane: TProjectPane;
begin
  if ProjectPane = nil then raise Exception.Create('no project pane');
  Result := ProjectPane;
end;

{ a path argument: relative ones are under the pane's root }
function PanePath(L: Plua_State; I: Integer): string;
begin
  Result := ArgStr(L, I);
  if not FilenameIsAbsolute(Result) then
    Result := IncludeTrailingPathDelimiter(Pane.Root) + Result;
  Result := ExcludeTrailingPathDelimiter(ExpandFileName(Result));
end;

function project_root(L: Plua_State): Integer;
begin
  PushStr(L, Pane.Root);
  Result := 1;
end;

function project_set_root(L: Plua_State): Integer;
var
  D: string;
begin
  D := ExpandFileName(ArgStr(L, 1));
  if not DirectoryExists(D) then raise Exception.CreateFmt('no such directory: %s', [D]);
  Pane.SetRoot(D);
  AutoTagDir(D);
  Result := 0;
end;

{ project.shown() -> open (not collapsed) }
function project_shown(L: Plua_State): Integer;
begin
  PushBool(L, not Pane.Collapsed);
  Result := 1;
end;

{ project.show([on]): open (default) or collapse the pane }
function project_show(L: Plua_State): Integer;
begin
  if (ArgCount(L) >= 1) and not ArgIsNil(L, 1) then Pane.Collapsed := not ArgBool(L, 1)
  else Pane.Collapsed := False;
  Result := 0;
end;

{ project.width([px]) -> the open width }
function project_width(L: Plua_State): Integer;
begin
  if (ArgCount(L) >= 1) and not ArgIsNil(L, 1) then Pane.OpenWidth := ArgInt(L, 1);
  PushInt(L, Pane.OpenWidth);
  Result := 1;
end;

function project_refresh(L: Plua_State): Integer;
begin
  Pane.Refresh;
  Result := 0;
end;

function project_focus(L: Plua_State): Integer;
begin
  Pane.FocusTree;
  Result := 0;
end;

{ project.select(path) -> true if it is in the tree (its directories open) }
function project_select(L: Plua_State): Integer;
var
  P: string;
begin
  P := PanePath(L, 1);
  Pane.Reveal(P);
  PushBool(L, Pane.SelectedPath = P);
  Result := 1;
end;

{ project.selected() -> path or nil }
function project_selected(L: Plua_State): Integer;
begin
  if Pane.SelectedPath = '' then lua_pushnil(L) else PushStr(L, Pane.SelectedPath);
  Result := 1;
end;

{ project.expand(dir[, on]) -> true if dir is a directory in the tree }
function project_expand(L: Plua_State): Integer;
var
  E: Boolean;
begin
  E := True;
  if (ArgCount(L) >= 2) and not ArgIsNil(L, 2) then E := ArgBool(L, 2);
  PushBool(L, Pane.SetExpanded(PanePath(L, 1), E));
  Result := 1;
end;

(* project.items([dir]) -> { {name=, path=, dir=}, ... } as the pane lists them *)
function project_items(L: Plua_State): Integer;
var
  D: string;
  S: TStringList;
  I: Integer;
begin
  if (ArgCount(L) >= 1) and not ArgIsNil(L, 1) then D := PanePath(L, 1) else D := Pane.Root;
  S := TStringList.Create;
  try
    Pane.ListDir(D, S);
    lua_createtable(L, S.Count, 0);
    for I := 0 to S.Count - 1 do
    begin
      lua_createtable(L, 0, 3);
      PushStr(L, S[I]); lua_setfield(L, -2, 'name');
      PushStr(L, IncludeTrailingPathDelimiter(D) + S[I]); lua_setfield(L, -2, 'path');
      PushBool(L, S.Objects[I] <> nil); lua_setfield(L, -2, 'dir');
      lua_rawseti(L, -2, I + 1);
    end;
  finally
    S.Free;
  end;
  Result := 1;
end;

{ project.open(path): opens a file as the pane does (project_open_file) }
function project_open(L: Plua_State): Integer;
begin
  PaneFile := PanePath(L, 1);
  MainForm.RunCommand('project_open_file');
  Pane.Reveal(PaneFile);
  Result := 0;
end;

{ project.target() -> the file project_open_file opens (for a Lua override) }
function project_target(L: Plua_State): Integer;
begin
  PushStr(L, PaneFile);
  Result := 1;
end;

{ project.show_hidden([on]) -> whether .hidden entries are listed }
function project_show_hidden(L: Plua_State): Integer;
begin
  if (ArgCount(L) >= 1) and not ArgIsNil(L, 1) then Pane.ShowHidden := ArgBool(L, 1);
  PushBool(L, Pane.ShowHidden);
  Result := 1;
end;

{ app.dialog_command(cmd) -> the dialog command its keys run (dialogs on), or nil }
function app_dialog_command(L: Plua_State): Integer;
var
  D: string;
begin
  D := MainForm.DialogMap.Values[ArgStr(L, 1)];
  if D = '' then lua_pushnil(L) else PushStr(L, D);
  Result := 1;
end;

{ app.set_dialog_command(cmd, dialog | nil) }
function app_set_dialog_command(L: Plua_State): Integer;
begin
  if (ArgCount(L) >= 2) and not ArgIsNil(L, 2) then
    MainForm.SetDialogCommand(ArgStr(L, 1), ArgStr(L, 2))
  else
    MainForm.SetDialogCommand(ArgStr(L, 1), '');
  Result := 0;
end;

(* app.dialog_commands() -> {cmd = dialog, ...} *)
function app_dialog_commands(L: Plua_State): Integer;
var
  I: Integer;
begin
  lua_newtable(L);
  for I := 0 to MainForm.DialogMap.Count - 1 do
  begin
    PushStr(L, MainForm.DialogMap.ValueFromIndex[I]);
    lua_setfield(L, -2, PChar(MainForm.DialogMap.Names[I]));
  end;
  Result := 1;
end;

function app_reset_dialog_commands(L: Plua_State): Integer;
begin
  MainForm.ResetDialogMap;
  Result := 0;
end;

{ app.option(name) -> its value; app.option(name, value) sets it (options.pas,
  shared with the Settings dialog) }
function app_option(L: Plua_State): Integer;
var
  N, V: string;
  K: TOptKind;
begin
  N := LowerCase(ArgStr(L, 1));
  if not OptionKind(N, K) then raise Exception.CreateFmt('unknown option "%s"', [N]);
  if lua_gettop(L) >= 2 then
  begin
    if K = okBool then V := BoolValue(ArgBool(L, 2))
    else if K = okInt then V := IntToStr(ArgInt(L, 2))
    else V := ArgStr(L, 2);
    OptionSet(N, V);
    Result := 0;
  end
  else
  begin
    V := OptionGet(N);
    if K = okBool then PushBool(L, V = 'true')
    else if K = okInt then PushInt(L, StrToInt64(V))
    else PushStr(L, V);
    Result := 1;
  end;
end;

{ ---- settings.* (settings.pas) ---- }

const
  OptKindNames: array[TOptKind] of string = ('bool', 'int', 'text', 'choice',
    'color', 'font', 'style');

(* one setting as a table: {key, command, category, caption, help, kind,
  choices, saved} (key or command) *)
procedure PushSetting(L: Plua_State; I: Integer);
const
  SaveNames: array[TSettingSave] of string = ('settings.ini', 'self', 'colors.ini', 'fonts.ini');
var
  D: TSettingDef;
begin
  D := SettingDef(I);
  lua_newtable(L);
  if D.Key <> '' then
  begin
    PushStr(L, D.Key);
    lua_setfield(L, -2, 'key');
    PushStr(L, OptKindNames[D.Kind]);
    lua_setfield(L, -2, 'kind');
    PushStr(L, SaveNames[D.Save]);
    lua_setfield(L, -2, 'saved');
  end
  else
  begin
    PushStr(L, D.Command);
    lua_setfield(L, -2, 'command');
    PushStr(L, 'dialog');
    lua_setfield(L, -2, 'kind');
  end;
  PushStr(L, D.Path);
  lua_setfield(L, -2, 'category');
  PushStr(L, D.Caption);
  lua_setfield(L, -2, 'caption');
  PushStr(L, D.Help);
  lua_setfield(L, -2, 'help');
  if D.Choices = '@templates' then PushStr(L, 'color templates')
  else PushStr(L, D.Choices);
  lua_setfield(L, -2, 'choices');
end;

{ settings.list() -> every setting, in the dialog's order }
function settings_list(L: Plua_State): Integer;
var
  I: Integer;
begin
  lua_newtable(L);
  for I := 0 to SettingCount - 1 do
  begin
    PushSetting(L, I);
    lua_rawseti(L, -2, I + 1);
  end;
  Result := 1;
end;

{ settings.find(text) -> the settings the dialog's search finds, best first }
function settings_find(L: Plua_State): Integer;
var
  A: TIntArray;
  I: Integer;
begin
  A := SearchSettings(ArgStr(L, 1));
  lua_newtable(L);
  for I := 0 to High(A) do
  begin
    PushSetting(L, A[I]);
    lua_rawseti(L, -2, I + 1);
  end;
  Result := 1;
end;

{ settings.get(key) -> the value, as app.option gives it }
function settings_get(L: Plua_State): Integer;
begin
  Result := app_option(L);
end;

{ settings.set(key, value): as in the dialog: set and kept for later starts }
function settings_set(L: Plua_State): Integer;
var
  N, V: string;
  K: TOptKind;
begin
  N := LowerCase(ArgStr(L, 1));
  if not OptionKind(N, K) then raise Exception.CreateFmt('unknown option "%s"', [N]);
  if K = okBool then V := BoolValue(ArgBool(L, 2))
  else if K = okInt then V := IntToStr(ArgInt(L, 2))
  else V := ArgStr(L, 2);
  SetSetting(N, V);
  Result := 0;
end;

{ settings.show([search]): the Settings dialog (waits until it is closed) }
function settings_show(L: Plua_State): Integer;
begin
  if (ArgCount(L) >= 1) and not ArgIsNil(L, 1) then ShowSettings(ArgStr(L, 1), True)
  else ShowSettings('', False);
  Result := 0;
end;

{ settings.file() -> where the dialog's settings are kept }
function settings_file(L: Plua_State): Integer;
begin
  PushStr(L, SettingsFile);
  Result := 1;
end;

procedure RegisterLuaApi(H: TLuaHost);
begin
  OnScriptViewEvent := @ScriptViewEvent;
  H.RegisterFunc('ed', 'pos', @ed_pos);
  H.RegisterFunc('ed', 'move_to', @ed_move_to);
  H.RegisterFunc('ed', 'line_count', @ed_line_count);
  H.RegisterFunc('ed', 'line', @ed_line);
  H.RegisterFunc('ed', 'set_line', @ed_set_line);
  H.RegisterFunc('ed', 'insert', @ed_insert);
  H.RegisterFunc('ed', 'insert_at', @ed_insert_at);
  H.RegisterFunc('ed', 'text', @ed_text);
  H.RegisterFunc('ed', 'delete', @ed_delete);
  H.RegisterFunc('ed', 'cmd', @ed_cmd);
  H.RegisterFunc('ed', 'top_line', @ed_top_line);
  H.RegisterFunc('ed', 'set_top_line', @ed_set_top_line);
  H.RegisterFunc('ed', 'window_lines', @ed_window_lines);
  H.RegisterFunc('ed', 'insert_mode', @ed_insert_mode);
  H.RegisterFunc('ed', 'set_insert_mode', @ed_set_insert_mode);
  H.RegisterFunc('ed', 'mark', @ed_mark);
  H.RegisterFunc('ed', 'mark_mode', @ed_mark_mode);
  H.RegisterFunc('ed', 'has_selection', @ed_has_selection);
  H.RegisterFunc('ed', 'selection', @ed_selection);
  H.RegisterFunc('ed', 'selection_range', @ed_selection_range);
  H.RegisterFunc('ed', 'delete_selection', @ed_delete_selection);
  H.RegisterFunc('ed', 'search', @ed_search);
  H.RegisterFunc('ed', 'find', @ed_find);
  H.RegisterFunc('ed', 'replace', @ed_replace);
  H.RegisterFunc('ed', 'modified', @ed_modified);
  H.RegisterFunc('ed', 'filename', @ed_filename);
  H.RegisterFunc('ed', 'undo', @ed_undo);
  H.RegisterFunc('ed', 'redo', @ed_redo);
  H.RegisterFunc('ed', 'tab_width', @ed_tab_width);
  H.RegisterFunc('ed', 'word_at', @ed_word_at);
  H.RegisterFunc('ed', 'line_length', @ed_line_length);
  H.RegisterFunc('ed', 'delete_lines', @ed_delete_lines);
  H.RegisterFunc('ed', 'block_lines', @ed_block_lines);
  H.RegisterFunc('ed', 'scrap', @ed_scrap);
  H.RegisterFunc('ed', 'set_scrap', @ed_set_scrap);
  H.RegisterFunc('ed', 'paste_text', @ed_paste_text);
  H.RegisterFunc('ed', 'bookmark', @ed_bookmark);
  H.RegisterFunc('ed', 'set_bookmark', @ed_set_bookmark);
  H.RegisterFunc('ed', 'bookmarks', @ed_bookmarks);
  H.RegisterFunc('ed', 'clear_bookmarks', @ed_clear_bookmarks);
  H.RegisterFunc('ed', 'push_position', @ed_push_position);
  H.RegisterFunc('ed', 'pop_position', @ed_pop_position);
  H.RegisterFunc('ed', 'indent', @ed_indent);
  H.RegisterFunc('ed', 'sort_lines', @ed_sort_lines);
  H.RegisterFunc('ed', 'convert_tabs', @ed_convert_tabs);
  H.RegisterFunc('ed', 'center_lines', @ed_center_lines);
  H.RegisterFunc('ed', 'comment', @ed_comment);
  H.RegisterFunc('ed', 'align', @ed_align);
  H.RegisterFunc('ed', 'format_paragraph', @ed_format_paragraph);
  H.RegisterFunc('ed', 'change_case', @ed_change_case);
  H.RegisterFunc('ed', 'fill_block', @ed_fill_block);
  H.RegisterFunc('ed', 'fill_series', @ed_fill_series);
  H.RegisterFunc('ed', 'end_marking', @ed_end_marking);
  H.RegisterFunc('ed', 'highlight', @ed_highlight);
  H.RegisterFunc('ed', 'ruler', @ed_ruler);

  H.RegisterFunc('buf', 'list', @buf_list);
  H.RegisterFunc('buf', 'current', @buf_current);
  H.RegisterFunc('buf', 'info', @buf_info);
  H.RegisterFunc('buf', 'open', @buf_open);
  H.RegisterFunc('buf', 'new', @buf_new);
  H.RegisterFunc('buf', 'show', @buf_show);
  H.RegisterFunc('buf', 'close', @buf_close);
  H.RegisterFunc('buf', 'save', @buf_save);
  H.RegisterFunc('buf', 'set_filename', @buf_set_filename);
  H.RegisterFunc('buf', 'set_modified', @buf_set_modified);
  H.RegisterFunc('buf', 'revert', @buf_revert);
  H.RegisterFunc('buf', 'check_files', @buf_check_files);
  H.RegisterFunc('buf', 'changed_on_disk', @buf_changed_on_disk);

  H.RegisterFunc('win', 'split', @win_split);
  H.RegisterFunc('win', 'focus', @win_focus);
  H.RegisterFunc('win', 'delete', @win_delete);
  H.RegisterFunc('win', 'close', @win_close);
  H.RegisterFunc('win', 'move_edge', @win_move_edge);
  H.RegisterFunc('win', 'zoom', @win_zoom);
  H.RegisterFunc('win', 'count', @win_count);
  H.RegisterFunc('win', 'mode', @win_mode);
  H.RegisterFunc('win', 'list', @win_list);
  H.RegisterFunc('win', 'current', @win_current);
  H.RegisterFunc('win', 'buffer', @win_buffer);
  H.RegisterFunc('win', 'activate', @win_activate);
  H.RegisterFunc('win', '_target', @win_push_target);
  H.RegisterFunc('buf', 'find', @buf_find);
  H.RegisterFunc('ed', 'fold', @ed_fold);
  H.RegisterFunc('ed', 'unfold', @ed_unfold);
  H.RegisterFunc('ed', 'toggle_fold', @ed_toggle_fold);
  H.RegisterFunc('ed', 'is_folded', @ed_is_folded);
  H.RegisterFunc('ed', 'fold_all', @ed_fold_all);
  H.RegisterFunc('ed', 'unfold_all', @ed_unfold_all);
  H.RegisterFunc('ed', 'fold_lines', @ed_fold_lines);
  H.RegisterFunc('buf', 'folds', @buf_folds);
  H.RegisterFunc('lang', 'define', @lang_define);
  H.RegisterFunc('lang', 'remove', @lang_remove);
  H.RegisterFunc('lang', 'get', @lang_get);
  H.RegisterFunc('lang', 'syntax_tree', @lang_syntax_tree);
  H.RegisterFunc('lang', 'treesitter', @lang_treesitter);
  H.RegisterFunc('lsp', 'status', @lsp_status);
  H.RegisterFunc('lsp', 'include_dirs', @lsp_include_dirs);
  H.RegisterFunc('lsp', 'wait', @lsp_wait);
  H.RegisterFunc('lsp', 'restart', @lsp_restart);
  H.RegisterFunc('lsp', 'problems', @lsp_problems);
  H.RegisterFunc('lang', 'list', @lang_list);
  H.RegisterFunc('lang', 'detect', @lang_detect);
  H.RegisterFunc('lang', 'tokens', @lang_tokens);
  H.RegisterFunc('ed', 'token_at', @ed_token_at);
  H.RegisterFunc('buf', 'language', @buf_language);
  H.RegisterFunc('buf', 'symbols', @buf_symbols);
  H.RegisterFunc('buf', 'set_language', @buf_set_language);
  H.RegisterFunc('buf', 'add_fold', @buf_add_fold);
  H.RegisterFunc('buf', 'remove_fold', @buf_remove_fold);
  H.RegisterFunc('buf', 'clear_folds', @buf_clear_folds);
  H.RegisterFunc('buf', 'fold_patterns', @buf_fold_patterns);
  H.RegisterFunc('buf', 'set_fold_patterns', @buf_set_fold_patterns);
  H.RegisterFunc('outline', 'mode', @outline_mode);
  H.RegisterFunc('outline', 'set_mode', @outline_set_mode);
  H.RegisterFunc('outline', 'filter', @outline_filter);
  H.RegisterFunc('outline', 'set_filter', @outline_set_filter);
  H.RegisterFunc('outline', 'rows', @outline_rows);
  H.RegisterFunc('outline', 'sort', @outline_sort);
  H.RegisterFunc('outline', 'selected', @outline_selected);
  H.RegisterFunc('outline', 'activate', @outline_activate);
  H.RegisterFunc('outline', 'wait', @outline_wait);
  H.RegisterFunc('outline', 'refresh', @outline_refresh);
  H.RegisterFunc('fold', 'rules', @fold_rules);
  H.RegisterFunc('fold', 'set_rules', @fold_set_rules);
  H.RegisterFunc('fold', 'add_rule', @fold_add_rule);
  H.RegisterFunc('fold', 'remove_rule', @fold_remove_rule);
  H.RegisterFunc('fold', 'set_state', @fold_set_state);
  H.RegisterFunc('fold', 'apply', @fold_apply);
  H.RegisterFunc('fold', 'suggest', @fold_suggest);
  H.RegisterFunc('fold', 'from_block', @fold_from_block);
  H.RegisterFunc('fold', 'blocks', @fold_blocks);
  H.RegisterFunc('fold', 'check', @fold_check);
  H.RegisterFunc('buf', 'text', @buf_text);
  H.RegisterFunc('buf', 'line', @buf_line);
  H.RegisterFunc('buf', 'line_count', @buf_line_count);
  H.RegisterFunc('buf', 'set_encoding', @buf_set_encoding);
  H.RegisterFunc('buf', '_target', @buf_push_target);
  H.RegisterFunc('app', '_untarget', @app_pop_target);
  H.RegisterFunc('win', 'set_mode', @win_set_mode);
  H.RegisterFunc('win', 'children', @win_children);
  H.RegisterFunc('win', 'child_state', @win_child_state);

  H.RegisterFunc('ui', 'message', @ui_message);
  H.RegisterFunc('ui', 'error', @ui_error);
  H.RegisterFunc('ui', 'beep', @ui_beep);
  H.RegisterFunc('ui', 'prompt', @ui_prompt);
  H.RegisterFunc('ui', 'getkey', @ui_getkey);
  H.RegisterFunc('ui', 'choose', @ui_choose);
  H.RegisterFunc('ui', 'status_hint', @ui_status_hint);
  H.RegisterFunc('ui', 'open_dialog', @ui_open_dialog);
  H.RegisterFunc('ui', 'save_dialog', @ui_save_dialog);

  H.RegisterFunc('app', 'bind', @app_bind);
  H.RegisterFunc('app', 'unbind', @app_unbind);
  H.RegisterFunc('app', 'binding', @app_binding);
  H.RegisterFunc('app', 'bindings', @app_bindings);
  H.RegisterFunc('app', 'keymap', @app_keymap);
  H.RegisterFunc('app', 'keymaps', @app_keymaps);
  H.RegisterFunc('app', 'load_keymap', @app_load_keymap);
  H.RegisterFunc('app', 'create_keymap', @app_create_keymap);
  H.RegisterFunc('app', 'version', @app_version);
  H.RegisterFunc('app', 'save_keymap', @app_save_keymap);
  H.RegisterFunc('app', 'reset_keymap', @app_reset_keymap);
  H.RegisterFunc('app', 'mode', @app_mode);
  H.RegisterFunc('app', 'set_mode', @app_set_mode);
  H.RegisterFunc('app', 'commands', @app_commands);
  H.RegisterFunc('app', 'run', @app_run);
  H.RegisterFunc('app', 'run_key', @app_run_key);
  H.RegisterFunc('app', 'last_command', @app_last_command);
  H.RegisterFunc('app', 'last_key', @app_last_key);
  H.RegisterFunc('app', 'consecutive', @app_consecutive);
  H.RegisterFunc('app', 'record', @app_record);
  H.RegisterFunc('app', 'recording', @app_recording);
  H.RegisterFunc('app', 'playback', @app_playback);
  H.RegisterFunc('app', 'play', @app_play);
  H.RegisterFunc('app', 'menu_command', @app_menu_command);
  H.RegisterFunc('app', 'exit', @app_exit);
  H.RegisterFunc('view', 'define', @view_define);
  H.RegisterFunc('view', 'remove', @view_remove);
  H.RegisterFunc('view', 'open', @view_open);
  H.RegisterFunc('view', 'close', @view_close);
  H.RegisterFunc('view', 'toggle', @view_toggle);
  H.RegisterFunc('view', 'is_open', @view_is_open);
  H.RegisterFunc('view', 'list', @view_list);
  H.RegisterFunc('view', 'current', @view_current);
  H.RegisterFunc('view', 'pane', @view_pane);
  H.RegisterFunc('view', 'title', @view_title);
  H.RegisterFunc('view', 'append', @view_append);
  H.RegisterFunc('view', 'set_lines', @view_set_lines);
  H.RegisterFunc('view', 'lines', @view_lines);
  H.RegisterFunc('view', 'clear', @view_clear);
  H.RegisterFunc('view', 'set_items', @view_set_items);
  H.RegisterFunc('view', 'selected', @view_selected);
  H.RegisterFunc('view', 'select', @view_select);
  H.RegisterFunc('view', 'expand', @view_expand);
  H.RegisterFunc('win', 'new', @win_new);
  H.RegisterFunc('app', 'save_context', @app_save_context);
  H.RegisterFunc('app', 'project_open', @app_project_open);
  H.RegisterFunc('app', 'open_files', @app_open_files);
  H.RegisterFunc('app', 'files_to_open', @app_files_to_open);
  H.RegisterFunc('app', 'dialog_command', @app_dialog_command);
  H.RegisterFunc('app', 'set_dialog_command', @app_set_dialog_command);
  H.RegisterFunc('app', 'dialog_commands', @app_dialog_commands);
  H.RegisterFunc('app', 'reset_dialog_commands', @app_reset_dialog_commands);
  H.RegisterFunc('gutter', 'get', @gutter_get);
  H.RegisterFunc('gutter', 'set', @gutter_set);
  H.RegisterFunc('gutter', 'mark', @gutter_mark);
  H.RegisterFunc('gutter', 'unmark', @gutter_unmark);
  H.RegisterFunc('gutter', 'clear', @gutter_clear);
  H.RegisterFunc('gutter', 'marks', @gutter_marks);
  H.RegisterFunc('gutter', 'on_click', @gutter_on_click);
  H.RegisterFunc('gutter', 'clicked', @gutter_clicked);
  H.RegisterFunc('gutter', 'click', @gutter_click);
  H.RegisterFunc('messages', 'show', @messages_show);
  H.RegisterFunc('messages', 'shown', @messages_shown);
  H.RegisterFunc('messages', 'tab', @messages_tab);
  H.RegisterFunc('messages', 'add', @messages_add);
  H.RegisterFunc('messages', 'lines', @messages_lines);
  H.RegisterFunc('messages', 'clear', @messages_clear);
  H.RegisterFunc('messages', 'height', @messages_height);
  H.RegisterFunc('messages', 'focus', @messages_focus);
  H.RegisterFunc('project', 'root', @project_root);
  H.RegisterFunc('project', 'set_root', @project_set_root);
  H.RegisterFunc('project', 'shown', @project_shown);
  H.RegisterFunc('project', 'show', @project_show);
  H.RegisterFunc('project', 'width', @project_width);
  H.RegisterFunc('project', 'refresh', @project_refresh);
  H.RegisterFunc('project', 'focus', @project_focus);
  H.RegisterFunc('project', 'select', @project_select);
  H.RegisterFunc('project', 'selected', @project_selected);
  H.RegisterFunc('project', 'expand', @project_expand);
  H.RegisterFunc('project', 'items', @project_items);
  H.RegisterFunc('project', 'open', @project_open);
  H.RegisterFunc('project', 'target', @project_target);
  H.RegisterFunc('project', 'show_hidden', @project_show_hidden);
  H.RegisterFunc('app', 'context_db', @app_context_db);
  H.RegisterFunc('app', 'set_menu', @app_set_menu);
  H.RegisterFunc('app', 'open_menu', @app_open_menu);
  H.RegisterFunc('app', 'reload', @app_reload);
  H.RegisterFunc('app', 'last_error', @app_last_error);
  H.RegisterFunc('app', 'clipboard', @app_clipboard);
  H.RegisterFunc('app', 'script_dirs', @app_script_dirs);
  H.RegisterFunc('app', 'option', @app_option);
  H.RegisterFunc('settings', 'list', @settings_list);
  H.RegisterFunc('settings', 'find', @settings_find);
  H.RegisterFunc('settings', 'get', @settings_get);
  H.RegisterFunc('settings', 'set', @settings_set);
  H.RegisterFunc('settings', 'show', @settings_show);
  H.RegisterFunc('settings', 'file', @settings_file);
  H.RegisterFunc('app', 'builtin', @app_builtin);
  H.RegisterFunc('app', 'has_builtin', @app_has_builtin);
  H.RegisterFunc('app', 'command_help', @app_command_help);
  H.RegisterFunc('app', 'search_settings', @app_search_settings);
  H.RegisterFunc('app', 'convert_case', @app_convert_case);
  H.RegisterFunc('app', 'calc', @app_calc);
  H.RegisterFunc('app', 'calc_format', @app_calc_format);
  H.RegisterFunc('app', 'compile', @app_compile);
  H.RegisterFunc('app', 'next_error', @app_next_error);
  H.RegisterFunc('app', 'find_in_files', @app_find_in_files);
  H.RegisterFunc('app', 'replace_in_files', @app_replace_in_files);
  H.RegisterFunc('app', 'regenerate_tags', @app_regenerate_tags);
  H.RegisterFunc('app', 'generating_tags', @app_generating_tags);
  H.RegisterFunc('app', 'stop_tags', @app_stop_tags);
  H.RegisterFunc('app', 'tag_search', @app_tag_search);
  H.RegisterFunc('app', 'tag_lookup', @app_tag_lookup);
  H.RegisterFunc('app', 'wait_tags', @app_wait_tags);
  H.RegisterFunc('app', 'file_tags', @app_file_tags);
  H.RegisterFunc('app', 'tag_preview', @app_tag_preview);
  H.RegisterFunc('app', 'tag_goto', @app_tag_goto);
  H.RegisterFunc('app', 'tag_files', @app_tag_files);
  H.RegisterFunc('app', 'editing_locked', @app_editing_locked);
  H.RegisterFunc('app', 'config_dir', @app_config_dir);
  H.RegisterFunc('app', 'get_menu', @app_get_menu);
end;

end.
