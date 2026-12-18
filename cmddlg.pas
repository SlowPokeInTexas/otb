unit cmddlg;

{ The menu's dialog commands. Brief's keys prompt on the message line; the
  menu opens these dialogs instead, laid out like Multi-Edit 2008's (the
  tabbed Search dialog, Text Sort, Layout, Change Case, ...). Each dialog
  only gathers settings and then calls the same Pascal routines as the
  line-prompt commands, so both behave alike. They are ordinary commands
  (search_dialog, sort_dialog, ...) that can be bound to keys. }

{$mode objfpc}{$H+}

interface

procedure RegisterDialogCommands;

implementation

uses
  Classes, SysUtils, Math, Controls, LazFileUtils, FileUtil,
  commands, edcore, editorframe, buffers, otbdlg, cmdbrief, cmdextra, main, largefile,
  languages, bookmarks, bookmarkdlg, calcdlg;

const
  pgFind = 0;
  pgReplace = 1;
  pgFileFind = 2;
  pgFileReplace = 3;
  pgHilite = 4;
  pgOptions = 5;

  ModeItems: array[0..2] of string = ('literal=&Literal',
    'regex=Regular &expression', 'word=Wor&d/Phrase search');

var
  ReplacePrompted: Boolean = True;
  SearchFromTop: Boolean = False;
  FileSubdirs: Boolean = True;
  LastCase: string = 'u';
  LastCompileDir: string = '';

function ModeValue: string;
begin
  if SearchRegex then Result := 'regex'
  else if SearchWord then Result := 'word'
  else Result := 'literal';
end;

procedure SetMode(const Mode: string; MatchCase: Boolean);
begin
  SearchRegex := Mode = 'regex';
  SearchWord := Mode = 'word';
  SearchCase := MatchCase;
end;

procedure EndPos;
begin
  MoveTo(LineCount, Length(LineText(LineCount)) + 1);
end;

{ ---------------- the Search dialog ---------------- }

procedure ModeAndOptions(D: TOtbDialog; Page: TObject; const P: string; Prompted: Boolean);
var
  L, R, G: TWinControl;
begin
  D.AddColumns(TWinControl(Page), L, R);
  D.AddRadio(L, P + 'mode', 'Mode', ModeItems);
  G := D.AddGroup(R, 'Options');
  if Prompted then D.AddCheck(G, P + 'prompt', 'Pr&ompted replace');
  D.AddCheck(G, P + 'back', '&Backward search');
  D.AddCheck(G, P + 'case', 'Case sensiti&ve');
  D.AddCheck(G, P + 'global', '&Global search (whole file)');
end;

procedure FileTab(D: TOtbDialog; Page: TObject; const P: string; Replace: Boolean);
var
  G: TWinControl;
begin
  D.AddText(TWinControl(Page), P + 'find', 'Sear&ch for:', 'search');
  if Replace then D.AddText(TWinControl(Page), P + 'with', 'Re&place with:', 'replace');
  D.AddText(TWinControl(Page), P + 'mask', '&Filespec:', 'filespec');
  D.AddDir(TWinControl(Page), P + 'dir', 'Starting &path:', 'path');
  G := D.AddGroup(TWinControl(Page), 'Options');
  D.AddCheck(G, P + 'regex', 'Regular &expressions');
  D.AddCheck(G, P + 'case', 'Case sensiti&ve');
  D.AddCheck(G, P + 'sub', 'Search sub-&directories');
end;

procedure SearchDialog(Page: Integer; Backward: Boolean);
var
  D: TOtbDialog;
  Pg: TWinControl;
  G: TWinControl;
  A, Pat, Dir, Sel: string;
  Kind: TScrapKind;
begin
  D := TOtbDialog.Create('Search', 470);
  try
    // Find
    Pg := D.AddPage('Find');
    D.AddText(Pg, 'find', 'Sear&ch for:', 'search');
    ModeAndOptions(D, Pg, 'find_', False);
    // Replace
    Pg := D.AddPage('Replace');
    D.AddText(Pg, 'repl_find', 'Sear&ch for:', 'search');
    D.AddText(Pg, 'repl_with', 'Re&place with:', 'replace');
    ModeAndOptions(D, Pg, 'repl_', True);
    // File find / File replace
    FileTab(D, D.AddPage('File find'), 'ff_', False);
    FileTab(D, D.AddPage('File replace'), 'fr_', True);
    // Hilite
    Pg := D.AddPage('Hilite');
    D.AddText(Pg, 'hl_find', 'E&xpression:', 'search');
    D.AddRadio(Pg, 'hl_mode', 'Mode', ModeItems);
    D.AddCheck(Pg, 'hl_case', 'Case sensiti&ve');
    D.AddLabel(Pg, 'Every match is highlighted in all windows until cleared.');
    // Options
    Pg := D.AddPage('Options');
    D.AddRadio(Pg, 'opt_mode', 'Default mode', ModeItems);
    G := D.AddGroup(Pg, 'Defaults');
    D.AddCheck(G, 'opt_case', 'Case sensiti&ve');
    D.AddCheck(G, 'opt_back', 'Search &backward (Search Again goes back)');
    D.AddCheck(G, 'opt_prompt', 'Pr&ompted replace');
    D.AddLabel(Pg, 'Brief''s keys use these too: Ctrl+F5 toggles case,');
    D.AddLabel(Pg, 'Ctrl+F6 regular expressions.');

    D.AddButton('&Search', 'search', True, pgFind);
    D.AddButton('&Replace', 'replace', True, pgReplace);
    D.AddButton('&All', 'replace_all', False, pgReplace);
    D.AddButton('&Find', 'file_find', True, pgFileFind);
    D.AddButton('&Replace', 'file_replace', True, pgFileReplace);
    D.AddButton('&Highlight', 'highlight', True, pgHilite);
    D.AddButton('C&lear', 'clear_highlight', False, pgHilite);
    D.AddButton('&OK', 'options', True, pgOptions);
    D.AddButton('Close', 'cancel');

    // fill in from the current settings; a one-line block is the pattern
    Sel := '';
    if HasSelection and (MarkMode <> mmColumn) then
    begin
      GetSelection(Sel, Kind);
      if Pos(#10, Sel) > 0 then Sel := '';
    end;
    Pat := SearchPattern;
    if Sel <> '' then Pat := Sel;
    D['_page'] := IntToStr(Page);
    D['find'] := Pat;
    D['find_mode'] := ModeValue;
    D.SetBool('find_case', SearchCase);
    D.SetBool('find_back', Backward);
    D.SetBool('find_global', SearchFromTop);
    if Sel <> '' then D['repl_find'] := Sel else D['repl_find'] := TranslatePattern;
    D['repl_with'] := TranslateReplacement;
    D['repl_mode'] := ModeValue;
    D.SetBool('repl_case', SearchCase);
    D.SetBool('repl_back', Backward);
    D.SetBool('repl_global', SearchFromTop);
    D.SetBool('repl_prompt', ReplacePrompted);
    Dir := DefaultFindDir;
    D['ff_find'] := Pat;
    D['ff_mask'] := LastFindMask;
    D['ff_dir'] := Dir;
    D.SetBool('ff_regex', SearchRegex);
    D.SetBool('ff_case', SearchCase);
    D.SetBool('ff_sub', FileSubdirs);
    D['fr_find'] := D['repl_find'];
    D['fr_with'] := TranslateReplacement;
    D['fr_mask'] := LastFindMask;
    D['fr_dir'] := Dir;
    D.SetBool('fr_regex', SearchRegex);
    D.SetBool('fr_case', SearchCase);
    D.SetBool('fr_sub', FileSubdirs);
    if EditorOptions.Highlight <> '' then D['hl_find'] := EditorOptions.Highlight
    else D['hl_find'] := Pat;
    D['hl_mode'] := ModeValue;
    D.SetBool('hl_case', SearchCase);
    D['opt_mode'] := ModeValue;
    D.SetBool('opt_case', SearchCase);
    D.SetBool('opt_back', SearchBackward);
    D.SetBool('opt_prompt', ReplacePrompted);

    A := D.Execute;
    if A = '' then
    begin
      Msg('');
      Exit;
    end;

    if A = 'search' then
    begin
      Pat := D['find'];
      if Pat = '' then Exit;
      SetMode(D['find_mode'], D.Bool('find_case'));
      SearchPattern := Pat;
      SearchBackward := D.Bool('find_back');
      SearchFromTop := D.Bool('find_global');
      if SearchFromTop then
        if SearchBackward then EndPos else MoveTo(1, 1);
      FindOrDefinition(Pat, SearchBackward);
    end
    else if (A = 'replace') or (A = 'replace_all') then
    begin
      Pat := D['repl_find'];
      if Pat = '' then Exit;
      SetMode(D['repl_mode'], D.Bool('repl_case'));
      SearchFromTop := D.Bool('repl_global');
      ReplacePrompted := D.Bool('repl_prompt');
      Translate(Pat, D['repl_with'], D.Bool('repl_back'),
        (A = 'replace') and ReplacePrompted, SearchFromTop);
    end
    else if A = 'file_find' then
    begin
      if (D['ff_find'] = '') or (D['ff_mask'] = '') then Exit;
      SearchRegex := D.Bool('ff_regex');
      SearchWord := False;
      SearchCase := D.Bool('ff_case');
      FileSubdirs := D.Bool('ff_sub');
      FileFind(D['ff_find'], D['ff_mask'], D['ff_dir'], FileSubdirs);
    end
    else if A = 'file_replace' then
    begin
      if (D['fr_find'] = '') or (D['fr_mask'] = '') then Exit;
      SearchRegex := D.Bool('fr_regex');
      SearchWord := False;
      SearchCase := D.Bool('fr_case');
      FileSubdirs := D.Bool('fr_sub');
      FileReplace(D['fr_find'], D['fr_with'], D['fr_mask'], D['fr_dir'], FileSubdirs, False);
    end
    else if A = 'highlight' then
    begin
      SetMode(D['hl_mode'], D.Bool('hl_case'));
      SetHighlight(D['hl_find']);
      if D['hl_find'] = '' then Msg('Highlight cleared.')
      else Msg('Highlighting "' + D['hl_find'] + '".');
    end
    else if A = 'clear_highlight' then
    begin
      SetHighlight('');
      Msg('Highlight cleared.');
    end
    else if A = 'options' then
    begin
      SetMode(D['opt_mode'], D.Bool('opt_case'));
      SearchBackward := D.Bool('opt_back');
      ReplacePrompted := D.Bool('opt_prompt');
      Msg('Search options set.');
    end;
  finally
    D.Free;
  end;
end;

procedure CmdSearchDialog;
begin
  SearchDialog(pgFind, False);
end;

procedure CmdSearchBackwardDialog;
begin
  SearchDialog(pgFind, True);
end;

procedure CmdTranslateDialog;
begin
  SearchDialog(pgReplace, False);
end;

procedure CmdTranslateBackwardDialog;
begin
  SearchDialog(pgReplace, True);
end;

procedure CmdFileFindDialog;
begin
  SearchDialog(pgFileFind, False);
end;

procedure CmdFileReplaceDialog;
begin
  SearchDialog(pgFileReplace, False);
end;

procedure CmdHighlightDialog;
begin
  SearchDialog(pgHilite, False);
end;

procedure CmdSearchOptionsDialog;
begin
  SearchDialog(pgOptions, SearchBackward);
end;

{ ---------------- Goto Line ---------------- }

procedure CmdGotoLineDialog;
var
  D: TOtbDialog;
  N: Int64;
begin
  D := TOtbDialog.Create('Goto Line Number', 280, 105);
  try
    D.AddText(nil, 'line', '&Line number:');
    D.AddNumber(nil, 'col', '&Column:', 1, 100000);
    D.AddInfo(nil, 'count', 'Lines in file:');
    D['line'] := IntToStr(CurLine);
    D['col'] := IntToStr(CurCol);
    D['count'] := IntToStr(CurBuffer.TotalLines);
    D.AddButton('OK', 'ok', True);
    D.AddButton('Cancel', 'cancel');
    if D.Execute = '' then Exit;
    if not TryStrToInt64(Trim(D['line']), N) then Fail('Invalid line number.');
    BeginJump;
    try
      MoveTo(N, Max(1, D.Int('col', 1)));
    finally
      EndJump;
    end;
    Msg('');
  finally
    D.Free;
  end;
end;

{ ---------------- Random access marks (bookmarks) ---------------- }

{ Kind: 0 set, 1 get (go to), 2 clear. The name box lists every name
  (set) or the set ones (get, clear) with where they are; typing a name
  works too. }
procedure MarkDialog(Kind: Integer);
const
  Titles: array[0..2] of string = ('Set Random Access Mark',
    'Retrieve Random Access Mark', 'Clear Random Access Mark');
var
  D: TOtbDialog;
  Items: TStringList;
  L: TBookmarkInfos;
  Info: TBookmarkInfo;
  C, N, First: Char;
  A, Where: string;
begin
  L := ListBookmarks;
  if (Kind > 0) and (L = nil) then
  begin
    if BookmarkScope = bsLocal then Msg('No bookmarks in this file.')
    else Msg('No bookmarks are set.');
    Exit;
  end;
  Items := TStringList.Create;
  D := TOtbDialog.Create(Titles[Kind], 460, 90);
  try
    First := #0;
    for C in BookmarkNames do
      if FindBookmark(C, Info) then
      begin
        Items.Add(DescribeBookmark(Info));
        if (Kind > 0) and (First = #0) then First := C;
      end
      else if Kind = 0 then
      begin
        Items.Add(C + '   (not set)');
        if First = #0 then First := C;
      end;
    if BookmarkScope = bsLocal then Where := 'Bookmarks of this file'
    else Where := 'Bookmarks of all files';
    D.AddLabel(nil, Where + ' (0-9, a-z):');
    D.AddChoice(nil, 'name', '&Name:', Items);
    D['name'] := First;
    D.AddButton('&OK', 'ok', True);
    if Kind = 2 then D.AddButton('Clear &All', 'all');
    D.AddButton('Cancel', 'cancel');
    A := D.Execute;
    if A = 'ok' then N := BookmarkName(Copy(TrimLeft(D['name']), 1, 1)) else N := #0;
  finally
    D.Free;
    Items.Free;
  end;
  if A = 'all' then
  begin
    ClearAllBookmarks;
    Msg('All bookmarks cleared.');
    Exit;
  end;
  if A <> 'ok' then Exit;
  if N = #0 then
  begin
    Err('A bookmark is named 0-9 or a-z.');
    Exit;
  end;
  case Kind of
    0:
      begin
        SetBookmark(N);
        Msg('Bookmark ' + N + ' dropped.');
      end;
    1: GotoBookmark(N);
  else
    if ClearBookmark(N) then Msg('Bookmark ' + N + ' cleared.')
    else Msg('Bookmark ' + N + ' was not set.');
  end;
end;

procedure CmdSetMarkDialog;
begin
  MarkDialog(0);
end;

procedure CmdGetMarkDialog;
var
  N: Char;
begin
  // the list of bookmarks over a preview (bookmarkdlg.pas)
  N := PickBookmark;
  if N <> #0 then GotoBookmark(N);
end;

procedure CmdClearMarkDialog;
begin
  MarkDialog(2);
end;

{ ---------------- Text ---------------- }

procedure CmdLayoutDialog;
var
  D: TOtbDialog;
  G: TWinControl;
begin
  D := TOtbDialog.Create('Layout', 360, 110);
  try
    D.AddRadio(nil, 'indent', 'Indent Style', ['off=&Off', 'auto=&Auto'], 2);
    D.AddNumber(nil, 'tab', '&Tab Spacing:', 1, 32);
    D.AddNumber(nil, 'margin', '&Right Margin:', 10, 1000);
    G := D.AddGroup(nil, 'Options');
    D.AddCheck(G, 'spaces', 'Tabs to &spaces');
    D.AddCheck(G, 'numbers', '&Line numbers');
    D.AddCheck(G, 'ruler', 'R&uler');
    D.AddCheck(G, 'persistent', '&Persistent blocks');
    D.AddCheck(G, 'insert', '&Insert mode');
    D.AddButton('OK', 'ok', True);
    D.AddButton('Cancel', 'cancel');
    if EditorOptions.AutoIndent then D['indent'] := 'auto' else D['indent'] := 'off';
    D['tab'] := IntToStr(EditorOptions.TabWidth);
    D['margin'] := IntToStr(EditorOptions.RightMargin);
    D.SetBool('spaces', EditorOptions.TabsToSpaces);
    D.SetBool('numbers', EditorOptions.LineNumbers);
    D.SetBool('ruler', Frm.RulerVisible);
    D.SetBool('persistent', EditorOptions.PersistentBlocks);
    D.SetBool('insert', Ed.InsertMode);
    if D.Execute = '' then Exit;
    EditorOptions.AutoIndent := D['indent'] = 'auto';
    EditorOptions.TabWidth := EnsureRange(D.Int('tab', 8), 1, 32);
    EditorOptions.RightMargin := EnsureRange(D.Int('margin', 70), 10, 1000);
    EditorOptions.TabsToSpaces := D.Bool('spaces');
    EditorOptions.LineNumbers := D.Bool('numbers');
    EditorOptions.PersistentBlocks := D.Bool('persistent');
    Frm.RulerVisible := D.Bool('ruler');
    Ed.InsertMode := D.Bool('insert');
    MainForm.ApplyOptionsAll;
    Msg('');
  finally
    D.Free;
  end;
end;

procedure CmdSortDialog;
var
  D: TOtbDialog;
  L1, L2: Int64;
begin
  D := TOtbDialog.Create('Text Sort', 420, 320);
  try
    D.AddNumber(nil, 'col', '&Starting Column of Sort Key:', 1, 100000);
    D.AddNumber(nil, 'len', '&Number of Characters in Sort Key (0 = All):', 0, 100000);
    D.AddCheck(nil, 'block', 'Sort Marked &Block Only');
    D.AddCheck(nil, 'nocase', '&Ignore Case');
    D.AddRadio(nil, 'order', 'Order', ['asc=&Ascending', 'desc=&Descending'], 2);
    D.AddButton('OK', 'ok', True);
    D.AddButton('Cancel', 'cancel');
    D['col'] := '1';
    D['len'] := '0';
    D.SetBool('block', HasSelection);
    D.Enable('block', HasSelection);
    D['order'] := 'asc';
    if D.Execute = '' then Exit;
    if D.Bool('block') and HasSelection then
      BlockLines(L1, L2)
    else
    begin
      if CurBuffer.IsLarge then
        Fail('Not available on the whole of a large file; mark a block.');
      L1 := 1;
      L2 := LineCount;
    end;
    SortLines(L1, L2, Max(1, D.Int('col', 1)), Max(0, D.Int('len', 0)),
      D['order'] = 'desc', D.Bool('nocase'));
    Msg(Format('%d lines sorted.', [L2 - L1 + 1]));
  finally
    D.Free;
  end;
end;

procedure CmdChangeCaseDialog;
var
  D: TOtbDialog;
begin
  D := TOtbDialog.Create('Change Case', 220);
  try
    D.AddRadio(nil, 'case', 'Options', ['l=&lowercase', 'u=&UPPERCASE',
      'p=&Proper Case', 't=&Toggle case']);
    D.AddButton('OK', 'ok', True);
    D.AddButton('Cancel', 'cancel');
    D['case'] := LastCase;
    if D.Execute = '' then Exit;
    if D['case'] = '' then Exit;
    LastCase := D['case'];
    ChangeCaseAtCaret(LastCase[1]);
  finally
    D.Free;
  end;
end;

{ ---------------- Edit ---------------- }

procedure CmdMathDialog;
var
  D: TOtbDialog;
  A: string;
begin
  if not HasSelection then Fail('Mark the numbers first (a column or line block).');
  D := TOtbDialog.Create('Select Operation', 260);
  try
    D.AddLabel(nil, 'Combine the numbers in the marked block.');
    D.AddLabel(nil, 'The result goes to the scrap (Ins inserts it).');
    D.AddButton('&+', 'a', True, -1, True, 44);
    D.AddButton('&-', 's', False, -1, True, 44);
    D.AddButton('&*', 'm', False, -1, True, 44);
    D.AddButton('&/', 'd', False, -1, True, 44);
    D.AddButton('Close', 'cancel');
    A := D.Execute;
  finally
    D.Free;
  end;
  if A <> '' then MathOperation(A[1]);
end;

{ ---------------- File properties ---------------- }

procedure CmdPropertiesDialog;
var
  D: TOtbDialog;
  B: TBuffer;
  FN: string;
  Age: LongInt;
begin
  B := CurBuffer;
  FN := B.FileName;
  D := TOtbDialog.Create('File Properties', 420, 100);
  try
    D.AddInfo(nil, 'name', 'Name:');
    D.AddInfo(nil, 'dir', 'Directory:');
    D.AddInfo(nil, 'size', 'Size on disk:');
    D.AddInfo(nil, 'date', 'Last written:');
    D.AddInfo(nil, 'lines', 'Lines:');
    D.AddInfo(nil, 'enc', 'Encoding:');
    D.AddInfo(nil, 'lang', 'Language:');
    D.AddInfo(nil, 'pos', 'Cursor:');
    D.AddInfo(nil, 'state', 'Buffer:');
    D.AddButton('Close', 'cancel', True);
    D['name'] := ExtractFileName(B.DisplayName);
    D['dir'] := ExtractFileDir(FN);
    if (FN <> '') and FileExistsUTF8(FN) then
    begin
      D['size'] := Format('%.0n bytes', [Double(FileSizeUtf8(FN))]);
      Age := FileAgeUTF8(FN);
      if Age <> -1 then
        D['date'] := FormatDateTime('yyyy-mm-dd hh:nn:ss', FileDateToDateTime(Age));
      if not FileIsWritable(FN) then D['name'] := D['name'] + '  (read-only)';
    end
    else
      D['size'] := '(not on disk)';
    D['lines'] := IntToStr(B.TotalLines);
    case B.Encoding of
      teUTF8BOM: D['enc'] := 'UTF-8 with byte order mark';
      teUTF16LE: D['enc'] := 'UTF-16 little endian (byte order mark)';
      teUTF16BE: D['enc'] := 'UTF-16 big endian (byte order mark)';
    else
      D['enc'] := 'UTF-8';
    end;
    if B.Language = nil then D['lang'] := '(none)'
    else if B.LanguageFixed then D['lang'] := B.Language.Name + ' (set by hand)'
    else D['lang'] := B.Language.Name;
    D['pos'] := Format('line %d, column %d', [CurLine, CurCol]);
    if B.Modified then D['state'] := 'modified' else D['state'] := 'unmodified';
    if B.IsLarge then D['state'] := D['state'] + ', large file (shown a window at a time)';
    D.Execute;
  finally
    D.Free;
  end;
end;

{ ---------------- Tools ---------------- }

procedure CmdCompileDialog;
var
  D: TOtbDialog;
  Dir: string;
begin
  D := TOtbDialog.Create('Execute Compiler', 460, 90);
  try
    D.AddText(nil, 'cmd', '&Command:', 'compile');
    D.AddDir(nil, 'dir', '&Directory:', 'compile_dir');
    D.AddCheck(nil, 'save', '&Save the file first');
    D.AddLabel(nil, '$f in the command is replaced by the file name.');
    D.AddLabel(nil, 'Ctrl+N / Ctrl+P step through the errors in the output.');
    D.AddButton('&Execute', 'ok', True);
    D.AddButton('Cancel', 'cancel');
    D['cmd'] := DefaultCompileCommand;
    Dir := ExtractFileDir(CurBuffer.FileName);
    if Dir = '' then Dir := GetCurrentDir;
    if LastCompileDir <> '' then Dir := LastCompileDir;
    D['dir'] := Dir;
    D.SetBool('save', True);
    if D.Execute = '' then Exit;
    if Trim(D['cmd']) = '' then Exit;
    if D.Bool('save') and CurBuffer.Modified and (CurBuffer.FileName <> '') then
      if not SaveBuffer(CurBuffer) then Exit;
    Dir := Trim(D['dir']);
    if Dir = '' then Dir := GetCurrentDir;
    if Dir <> ExtractFileDir(CurBuffer.FileName) then LastCompileDir := Dir
    else LastCompileDir := '';
    Compile(D['cmd'], Dir);
  finally
    D.Free;
  end;
end;

procedure CmdCalculatorDialog;
var
  T: string;
begin
  if CalculatorDialog(T) and (T <> '') then InsertText(T);
end;

{ ---------------- Macro ---------------- }

procedure CmdRunCommandDialog;
var
  D: TOtbDialog;
  L: TStringList;
  S: string;
begin
  L := TStringList.Create;
  D := TOtbDialog.Create('Run', 420, 80);
  try
    MainForm.ListAllCommands(L);
    D.AddChoice(nil, 'cmd', '&Command:', L);
    D.AddLabel(nil, 'A command name, or a line of Lua (=expr shows its value).');
    D.AddButton('&Run', 'ok', True);
    D.AddButton('Cancel', 'cancel');
    if D.Execute = '' then Exit;
    S := Trim(D['cmd']);
  finally
    D.Free;
    L.Free;
  end;
  if S = '' then Exit;
  if MainForm.CommandExists(S) then MainForm.RunCommand(S)
  else MainForm.RunLuaLine(S);
end;

procedure RegisterDialogCommands;
begin
  RegisterCommand('search_dialog', @CmdSearchDialog, 'Search dialog (Find tab).');
  RegisterCommand('search_backward_dialog', @CmdSearchBackwardDialog, 'Search dialog, searching backward.');
  RegisterCommand('translate_dialog', @CmdTranslateDialog, 'Search dialog (Replace tab).');
  RegisterCommand('translate_backward_dialog', @CmdTranslateBackwardDialog, 'Search dialog (Replace tab), backward.');
  RegisterCommand('file_find_dialog', @CmdFileFindDialog, 'Search dialog (File find tab).');
  RegisterCommand('file_replace_dialog', @CmdFileReplaceDialog, 'Search dialog (File replace tab).');
  RegisterCommand('highlight_dialog', @CmdHighlightDialog, 'Search dialog (Hilite tab).');
  RegisterCommand('search_options_dialog', @CmdSearchOptionsDialog, 'Search dialog (Options tab).');
  RegisterCommand('goto_line_dialog', @CmdGotoLineDialog, 'Go to a line and column.');
  RegisterCommand('set_mark_dialog', @CmdSetMarkDialog, 'Set a bookmark from a dialog.');
  RegisterCommand('get_mark_dialog', @CmdGetMarkDialog, 'Go to a bookmark from a dialog.');
  RegisterCommand('clear_mark_dialog', @CmdClearMarkDialog, 'Clear bookmarks from a dialog.');
  RegisterCommand('layout_dialog', @CmdLayoutDialog, 'Tab spacing, margin, indent and display settings.');
  RegisterCommand('sort_dialog', @CmdSortDialog, 'Sort lines: key column and length, order, case.');
  RegisterCommand('change_case_dialog', @CmdChangeCaseDialog, 'Change the case of the block or word.');
  RegisterCommand('math_dialog', @CmdMathDialog, 'Add/subtract/multiply/divide the numbers in the block.');
  RegisterCommand('properties_dialog', @CmdPropertiesDialog, 'File name, size, date and buffer state.');
  RegisterCommand('compile_dialog', @CmdCompileDialog, 'Run a compiler or build command.');
  RegisterCommand('calculator_dialog', @CmdCalculatorDialog, 'Calculator with a tape, Bin/Oct/Dec/Hex and bit operators; Paste inserts the result.');
  RegisterCommand('run_command_dialog', @CmdRunCommandDialog, 'Run a command or a line of Lua.');
end;

initialization
  RegisterDialogCommands;

end.
