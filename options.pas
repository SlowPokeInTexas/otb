unit options;

{ The editor's options by name: what app.option (Lua) and the Settings
  dialog both read and change, so the two cannot differ.

  Values are strings: booleans "true" / "false", numbers in decimal, colours
  "#RRGGBB", fonts "Name Size", choices by name. OptionSet raises an
  exception for an unknown option or a bad value, and applies the change to
  every window (unless Apply is False). Nothing here is saved; settings.pas keeps what the Settings
  dialog sets. }

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Graphics;

type
  TOptKind = (okBool, okInt, okText, okChoice, okColor, okFont, okStyle);

{ the option's kind; False when there is no such option }
function OptionKind(const Name: string; out Kind: TOptKind): Boolean;
function OptionExists(const Name: string): Boolean;
function OptionGet(const Name: string): string;
procedure OptionSet(const Name, Value: string; Apply: Boolean = True);

{ "true", "1", "on", "yes" -> True; "false", "0", "off", "no", "" -> False }
function ParseBoolValue(const S: string): Boolean;
function BoolValue(B: Boolean): string;

{ "#RRGGBB", an LCL colour name ("clYellow") or a plain one ("yellow") }
function ParseColor(const S: string): TColor;
function ColorStr(C: TColor): string;

implementation

uses
  Math, StrUtils, main, editorframe, buffers, largefile, context, syntax, projpane,
  msgpane, outline, appearance, lsp, bookmarks, filewatch, openfiles, taggen,
  diagnostics, mdtables, edcore, searchrace;

function ParseColor(const S: string): TColor;
var
  V: LongInt;
  C: LongInt;
begin
  if (Length(S) = 7) and (S[1] = '#') then
  begin
    V := StrToInt('$' + Copy(S, 2, 6));
    Result := RGBToColor((V shr 16) and $FF, (V shr 8) and $FF, V and $FF);
  end
  else if IdentToColor(S, C) or IdentToColor('cl' + S, C) then
    Result := C
  else
    Result := StringToColor(S);
end;

function ColorStr(C: TColor): string;
var
  V: LongInt;
begin
  V := ColorToRGB(C);
  Result := Format('#%.2x%.2x%.2x', [Red(V), Green(V), Blue(V)]);
end;

function ParseBoolValue(const S: string): Boolean;
var
  T: string;
begin
  T := LowerCase(Trim(S));
  if (T = 'true') or (T = '1') or (T = 'on') or (T = 'yes') then Exit(True);
  if (T = 'false') or (T = '0') or (T = 'off') or (T = 'no') or (T = '') then Exit(False);
  raise Exception.CreateFmt('"%s" is not true or false', [S]);
end;

function BoolValue(B: Boolean): string;
begin
  if B then Result := 'true' else Result := 'false';
end;

const
  BoolNames: array[0..22] of string = ('line_numbers', 'auto_indent',
    'tabs_to_spaces', 'dialogs', 'auto_reload', 'single_instance', 'context',
    'gutter', 'outline', 'problems', 'lsp', 'treesitter', 'auto_tags',
    'outline_tags', 'outline_files', 'message_pane', 'project_pane',
    'fold_gutter', 'persistent_blocks', 'syntax', 'table_view', 'search_case',
    'search_race');
  IntNames: array[0..5] of string = ('font_size', 'tab_width', 'large_file_mb',
    'large_window_mb', 'right_margin', 'tag_threads');
  ColorNames: array[0..11] of string = ('bg', 'fg', 'sel_bg', 'sel_fg',
    'title_bg', 'title_fg', 'active_title_bg', 'active_title_fg', 'find_bg',
    'find_fg', 'gutter_bg', 'gutter_fg');

function InList(const N: string; const A: array of string): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(A) do
    if A[I] = N then Exit(True);
  Result := False;
end;

function OptionKind(const Name: string; out Kind: TOptKind): Boolean;
var
  N: string;
  TK: TTokenKind;
begin
  N := LowerCase(Name);
  Result := True;
  if InList(N, BoolNames) then Kind := okBool
  else if InList(N, IntNames) then Kind := okInt
  else if InList(N, ColorNames) then Kind := okColor
  else if (N = 'bookmarks') or (N = 'outline_mode') or (N = 'color_template') or
    (N = 'context_store') then Kind := okChoice
  else if (N = 'font_name') or (N = 'outline_ctags') then Kind := okText
  else if (N = 'message_font') or (N = 'project_font') or (N = 'dialog_font') then Kind := okFont
  else if (Copy(N, 1, 4) = 'syn_') and TokenKindFromName(Copy(N, 5, MaxInt), TK) then Kind := okStyle
  else Result := False;
end;

function OptionExists(const Name: string): Boolean;
var
  K: TOptKind;
begin
  Result := OptionKind(Name, K);
end;

function OutlineOrFail: TOutlineView;
begin
  Result := OutlineView;
  if Result = nil then raise Exception.Create('no outline');
end;

function FontKindOf(const N: string): TUIFontKind;
begin
  if N = 'message_font' then Result := ufMessages
  else if N = 'project_font' then Result := ufProject
  else Result := ufDialogs;
end;

function OptionGet(const Name: string): string;
var
  N: string;
  O: ^TEditorOptions;
  TK: TTokenKind;
begin
  N := LowerCase(Name);
  O := @EditorOptions;
  if N = 'font_name' then Result := O^.FontName
  else if N = 'font_size' then Result := IntToStr(O^.FontSize)
  else if N = 'tab_width' then Result := IntToStr(O^.TabWidth)
  else if N = 'line_numbers' then Result := BoolValue(O^.LineNumbers)
  else if N = 'auto_indent' then Result := BoolValue(O^.AutoIndent)
  else if N = 'tabs_to_spaces' then Result := BoolValue(O^.TabsToSpaces)
  else if N = 'large_file_mb' then Result := IntToStr(LargeFileThreshold div (1024 * 1024))
  else if N = 'large_window_mb' then Result := IntToStr(LargeWindowBytes div (1024 * 1024))
  else if N = 'right_margin' then Result := IntToStr(O^.RightMargin)
  else if N = 'tag_threads' then Result := IntToStr(TagThreads)
  else if N = 'dialogs' then Result := BoolValue(MainForm.UseDialogs)
  else if N = 'auto_reload' then Result := BoolValue(AutoReload)
  else if N = 'single_instance' then Result := BoolValue(GetSingleInstance)
  else if N = 'bookmarks' then Result := BookmarkScopeNames[BookmarkScope]
  else if N = 'context' then Result := BoolValue(ContextEnabled)
  else if N = 'context_store' then Result := StoreName
  else if N = 'gutter' then Result := BoolValue(O^.Gutter)
  else if N = 'outline' then
    Result := BoolValue((OutlineView <> nil) and not OutlineView.Collapsed and
      (ProjectPane <> nil) and not ProjectPane.Collapsed and
      (ProjectPane.Strip.Active = ProjectPane.ProjectView))
  else if N = 'problems' then Result := BoolValue(ProblemsShown)
  else if N = 'lsp' then Result := BoolValue(LspEnabled)
  else if N = 'treesitter' then Result := BoolValue(OutlineTreeSitter)
  else if N = 'auto_tags' then Result := BoolValue(AutoTags)
  else if N = 'outline_tags' then Result := BoolValue(OutlineTags)
  else if N = 'outline_files' then Result := BoolValue(OutlineFiles)
  else if N = 'outline_mode' then Result := OutlineModeName(OutlineOrFail.Mode)
  else if N = 'outline_ctags' then Result := OutlineCtags
  else if N = 'message_pane' then Result := BoolValue((MessagePane <> nil) and not MessagePane.Collapsed)
  else if N = 'project_pane' then Result := BoolValue((ProjectPane <> nil) and not ProjectPane.Collapsed)
  else if N = 'fold_gutter' then Result := BoolValue(O^.FoldGutter)
  else if N = 'persistent_blocks' then Result := BoolValue(O^.PersistentBlocks)
  else if N = 'bg' then Result := ColorStr(O^.Bg)
  else if N = 'fg' then Result := ColorStr(O^.Fg)
  else if N = 'sel_bg' then Result := ColorStr(O^.SelBg)
  else if N = 'sel_fg' then Result := ColorStr(O^.SelFg)
  else if N = 'title_bg' then Result := ColorStr(O^.TitleBg)
  else if N = 'title_fg' then Result := ColorStr(O^.TitleFg)
  else if N = 'active_title_bg' then Result := ColorStr(O^.ActiveTitleBg)
  else if N = 'active_title_fg' then Result := ColorStr(O^.ActiveTitleFg)
  else if (N = 'find_bg') or (N = 'find_fg') or (N = 'gutter_bg') or (N = 'gutter_fg') then
    Result := GetColorKey(N)
  else if N = 'color_template' then Result := ColorTemplate
  else if (N = 'message_font') or (N = 'project_font') or (N = 'dialog_font') then
    Result := FontSpecStr(GetUIFont(FontKindOf(N)))
  else if N = 'syntax' then Result := BoolValue(SyntaxEnabled)
  else if N = 'table_view' then Result := BoolValue(TableViewEnabled)
  else if N = 'search_case' then Result := BoolValue(SearchCase)
  else if N = 'search_race' then Result := BoolValue(RaceSearches)
  else if (Copy(N, 1, 4) = 'syn_') and TokenKindFromName(Copy(N, 5, MaxInt), TK) then
    Result := SyntaxStyleStr(SyntaxStyles[TK])
  else
    raise Exception.CreateFmt('unknown option "%s"', [N]);
end;

procedure OptionSet(const Name, Value: string; Apply: Boolean);
var
  N: string;
  O: ^TEditorOptions;
  TK: TTokenKind;
  St: TSyntaxStyle;
  BS: TBookmarkScope;

  function B: Boolean;
  begin
    Result := ParseBoolValue(Value);
  end;

  function I: Integer;
  begin
    if not TryStrToInt(Trim(Value), Result) then
      raise Exception.CreateFmt('%s: "%s" is not a number', [N, Value]);
  end;

begin
  N := LowerCase(Name);
  O := @EditorOptions;
  if N = 'font_name' then O^.FontName := Value
  else if N = 'font_size' then O^.FontSize := I
  else if N = 'tab_width' then O^.TabWidth := I
  else if N = 'line_numbers' then O^.LineNumbers := B
  else if N = 'auto_indent' then O^.AutoIndent := B
  else if N = 'tabs_to_spaces' then O^.TabsToSpaces := B
  else if N = 'large_file_mb' then LargeFileThreshold := Int64(Max(1, I)) * 1024 * 1024
  else if N = 'large_window_mb' then LargeWindowBytes := Int64(EnsureRange(I, 1, 256)) * 1024 * 1024
  else if N = 'right_margin' then O^.RightMargin := EnsureRange(I, 10, 1000)
  else if N = 'tag_threads' then TagThreads := EnsureRange(I, 0, 64)
  else if N = 'dialogs' then
  begin
    MainForm.UseDialogs := B;
    MainForm.MenuKeysChanged;   // keys move between Brief and dialog items
  end
  else if N = 'auto_reload' then AutoReload := B
  else if N = 'single_instance' then SetSingleInstance(B)
  else if N = 'bookmarks' then
  begin
    if not ParseBookmarkScope(Value, BS) then
      raise Exception.Create('bookmarks is "global" or "local"');
    SetBookmarkScope(BS);
  end
  else if N = 'context' then ContextEnabled := B
  else if N = 'context_store' then
  begin
    if LowerCase(Value) = 'central' then SetStore(True)
    else if LowerCase(Value) = 'local' then SetStore(False)
    else raise Exception.Create('context_store is "local" or "central"');
  end
  else if N = 'gutter' then O^.Gutter := B
  else if N = 'outline' then
  begin
    if OutlineView <> nil then
    begin
      if B and (ProjectPane <> nil) then ProjectPane.ShowProject;
      OutlineView.Collapsed := not B;
    end;
  end
  else if N = 'problems' then SetProblemsShown(B)
  else if N = 'lsp' then
  begin
    LspEnabled := B;
    if not LspEnabled then LspRestart;
  end
  else if N = 'treesitter' then
  begin
    OutlineTreeSitter := B;
    if OutlineView <> nil then OutlineView.Refresh;
  end
  else if N = 'auto_tags' then SetAutoTags(B)
  else if N = 'outline_tags' then
  begin
    OutlineTags := B;
    if OutlineView <> nil then OutlineView.Refresh;
  end
  else if N = 'outline_files' then
  begin
    OutlineFiles := B;
    if OutlineView <> nil then OutlineView.Refresh;
  end
  else if N = 'outline_mode' then
  begin
    if Value = 'list' then OutlineOrFail.Mode := omList
    else if Value = 'tree' then OutlineOrFail.Mode := omTree
    else raise Exception.Create('outline_mode: "tree" or "list"');
  end
  else if N = 'outline_ctags' then
  begin
    OutlineCtags := Value;
    if OutlineView <> nil then OutlineView.Refresh;
  end
  else if N = 'message_pane' then
  begin
    if MessagePane <> nil then MessagePane.Collapsed := not B;
  end
  else if N = 'project_pane' then
  begin
    if ProjectPane <> nil then ProjectPane.Collapsed := not B;
  end
  else if N = 'fold_gutter' then O^.FoldGutter := B
  else if N = 'persistent_blocks' then O^.PersistentBlocks := B
  else if N = 'bg' then O^.Bg := ParseColor(Value)
  else if N = 'fg' then O^.Fg := ParseColor(Value)
  else if N = 'sel_bg' then O^.SelBg := ParseColor(Value)
  else if N = 'sel_fg' then O^.SelFg := ParseColor(Value)
  else if N = 'title_bg' then O^.TitleBg := ParseColor(Value)
  else if N = 'title_fg' then O^.TitleFg := ParseColor(Value)
  else if N = 'active_title_bg' then O^.ActiveTitleBg := ParseColor(Value)
  else if N = 'active_title_fg' then O^.ActiveTitleFg := ParseColor(Value)
  else if (N = 'find_bg') or (N = 'find_fg') or (N = 'gutter_bg') or (N = 'gutter_fg') then
    SetColorKey(N, Value)
  else if N = 'color_template' then UseTemplate(Value)
  else if (N = 'message_font') or (N = 'project_font') or (N = 'dialog_font') then
    SetUIFont(FontKindOf(N), ParseFontSpec(Value))
  else if N = 'syntax' then SyntaxEnabled := B
  else if N = 'search_case' then
  begin
    SearchCase := B;
    SaveSearchCase;
  end
  else if N = 'search_race' then RaceSearches := B
  else if N = 'table_view' then
  begin
    TableViewEnabled := B;
    if MainForm <> nil then MainForm.Buffers.ApplyTableView;
  end
  else if (Copy(N, 1, 4) = 'syn_') and TokenKindFromName(Copy(N, 5, MaxInt), TK) then
  begin
    // syn_keyword = "#RRGGBB bold italic" ("none": the normal text colour)
    if not ParseSyntaxStyle(Value, St) then
      raise Exception.CreateFmt('bad style "%s" (use "#RRGGBB [bold] [italic]")', [Value]);
    SyntaxStyles[TK] := St;
  end
  else
    raise Exception.CreateFmt('unknown option "%s"', [N]);
  if Apply then MainForm.ApplyOptionsAll;
end;

end.
