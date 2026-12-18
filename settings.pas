unit settings;

{ The Settings dialog (File > Settings > All Settings, command settings):
  categories in a tree on the left, the chosen category's settings on the
  right, and a search box over the tree that finds any setting by its name,
  its description or its app.option name (command settings_find starts
  there).

  Every setting is an app.option (options.pas), so the dialog, init.lua and
  Lua scripts change the same thing. Some entries open one of the older
  dialogs (Colors, Fonts, Keyboard...) instead.

  What the dialog (or settings.set) changes is kept in ConfigDir/settings.ini
  and applied at every start, before init.lua (which can still change it).
  Options that keep themselves (auto_tags, the bookmark scope, the panes) are
  not written there; colours and fonts go to colors.ini and fonts.ini as the
  Colors and Fonts dialogs keep them. }

{$mode objfpc}{$H+}
{ event handlers and callbacks keep their signatures, used or not }
{$WARN 5024 OFF}

interface

uses
  Classes, SysUtils, options;

type
  { how a setting is kept: settings.ini, by itself, colors.ini, fonts.ini }
  TSettingSave = (ssStore, ssSelf, ssColors, ssFonts);

  TSettingDef = record
    Key: string;        // the app.option name ('' for an entry that opens a dialog)
    Path: string;       // its category: "Editor/Text"
    Caption: string;
    Help: string;
    Words: string;      // more words the search finds it by
    Command: string;    // an entry that opens a dialog: the command
    Choices: string;    // okChoice: "a|b|c", or "@templates"
    MinV, MaxV: Integer;
    Save: TSettingSave;
    Kind: TOptKind;
  end;

  TIntArray = array of Integer;

function SettingCount: Integer;
function SettingDef(I: Integer): TSettingDef;
{ the definition of an option (-1 none) }
function FindSettingDef(const Key: string): Integer;
{ the categories, parents before children ("Editor", "Editor/Text"...) }
procedure ListCategories(List: TStrings);
{ the settings matching Query, best first (indexes of definitions) }
function SearchSettings(const Query: string): TIntArray;

function SettingsFile: string;
{ applies settings.ini; at start, before init.lua }
procedure LoadSettings;
{ sets an option and keeps it (settings.ini, colors.ini or fonts.ini) }
procedure SetSetting(const Key, Value: string);

{ the Settings dialog. Query: put in the search box; FocusSearch: start in
  the search box. Commands an entry asked for run after it closes. }
procedure ShowSettings(const Query: string; FocusSearch: Boolean);

implementation

uses
  Math, StrUtils, IniFiles, Graphics, Controls, Forms, StdCtrls, ExtCtrls,
  ComCtrls, Spin, Dialogs, LCLType, LCLIntf, commands, cmdbrief, cmdextra, main, appearance,
  syntax;

var
  Defs: array of TSettingDef;

{ ---- the definitions ---- }

procedure Add(const Path, Key, Caption, Help: string; const Words: string = '';
  Save: TSettingSave = ssStore; const Choices: string = ''; MinV: Integer = 0;
  MaxV: Integer = 0);
var
  D: TSettingDef;
begin
  D := Default(TSettingDef);
  D.Path := Path;
  D.Key := Key;
  D.Caption := Caption;
  D.Help := Help;
  D.Words := Words;
  D.Save := Save;
  D.Choices := Choices;
  D.MinV := MinV;
  D.MaxV := MaxV;
  if not OptionKind(Key, D.Kind) then
    raise Exception.CreateFmt('settings: no option %s', [Key]);
  SetLength(Defs, Length(Defs) + 1);
  Defs[High(Defs)] := D;
end;

{ an entry that opens a dialog }
procedure AddDialog(const Path, Command, Caption, Help: string; const Words: string = '');
var
  D: TSettingDef;
begin
  D := Default(TSettingDef);
  D.Path := Path;
  D.Command := Command;
  D.Caption := Caption;
  D.Help := Help;
  D.Words := Words;
  D.Save := ssSelf;
  D.Kind := okText;
  SetLength(Defs, Length(Defs) + 1);
  Defs[High(Defs)] := D;
end;

procedure Define;
var
  TK: TTokenKind;
begin
  // Editor
  Add('Editor/Text', 'tab_width', 'Tab width',
    'Columns between tab stops.', 'tabs indent spacing', ssStore, '', 1, 32);
  Add('Editor/Text', 'tabs_to_spaces', 'Insert spaces for tabs',
    'Tab inserts spaces up to the next tab stop instead of a tab character.', 'expand tabs indent');
  Add('Editor/Text', 'auto_indent', 'Auto indent',
    'A new line starts at the indent of the line above.', 'indentation enter');
  Add('Editor/Text', 'right_margin', 'Right margin',
    'The column paragraphs are wrapped and justified at.', 'wrap width reformat justify', ssStore, '', 10, 1000);
  Add('Editor/Text', 'table_view', 'Line up Markdown tables',
    'Show the columns of Markdown tables lined up, without changing the text (Text > Align ' +
    'Markdown Table changes the text).', 'markdown table columns align pipes');
  Add('Editor/Text', 'persistent_blocks', 'Persistent blocks',
    'A marked block stays marked when the cursor moves away (Brief style).', 'selection mark');
  AddDialog('Editor/Text', 'layout_dialog', 'Layout dialog',
    'The Multi-Edit Layout dialog: the same settings, plus the ruler and insert mode for this window.');
  Add('Search', 'search_case', 'Match case',
    'Searches match upper and lower case exactly. Every search dialog changes it; the last ' +
    'one used is kept for next time (the first search ignores case).',
    'case sensitive ignore case find', ssSelf);
  Add('Search', 'search_race', 'Race the tags against the text search',
    'Find looks for a name in the text and in the tags (its definition in this file) at ' +
    'once, in two threads, and goes to whichever finds it first. Off: the definition first, ' +
    'then the text, one after the other.',
    'tags tree-sitter definition threads speed find');
  Add('Editor/Gutter', 'line_numbers', 'Line numbers',
    'Show line numbers beside the text.', 'numbering');
  Add('Editor/Gutter', 'gutter', 'Gutter',
    'Show the gutter: marks, changes and folds beside the text.', 'margin bookmarks');
  Add('Editor/Gutter', 'fold_gutter', 'Fold marks in the gutter',
    'Show the [+] / [-] fold buttons in the gutter.', 'folding collapse expand');
  Add('Editor/Large Files', 'large_file_mb', 'Large file size (MB)',
    'Files at least this big open as large files: only a window of the file is in memory.',
    'big huge memory', ssStore, '', 1, 1000000);
  Add('Editor/Large Files', 'large_window_mb', 'Large file window (MB)',
    'How much of a large file is in memory at a time.', 'big huge memory', ssStore, '', 1, 256);

  // Files
  Add('Files', 'auto_reload', 'Reload files changed on disk',
    'A file changed by another program is read again, unless it has unsaved changes here.',
    'watch external modified refresh');
  Add('Files', 'single_instance', 'One otb at a time',
    'Opening files from the command line hands them to the otb already running.',
    'instance window open');
  Add('Files', 'context', 'Remember editing context',
    'Remember the session and each file''s position, folds and marks (where: Where to keep ' +
    'context).', 'session restore position database');
  Add('Files', 'context_store', 'Where to keep context',
    'local: a hidden .otb folder in each directory (its own database; otb instances in ' +
    'different directories never wait on each other). central: one database for all ' +
    'directories, otb.db in the config folder, and nothing written into your directories; ' +
    'every otb instance shares it, so their writes take turns. Choosing central moves the ' +
    '.otb folders otb knows of into it (others when otb comes to them) and deletes them; ' +
    'choosing local again starts new .otb folders (what is in otb.db stays there).',
    'session database sqlite folder gitignore central local otb.db', ssSelf, 'local|central');
  AddDialog('Files', 'customize', 'Startup script (init.lua)',
    'Open init.lua, the Lua script that runs at every start, after these settings.',
    'lua script startup customize');

  // Appearance
  Add('Appearance/Fonts', 'font_name', 'Editor font',
    'The font of the text windows (fixed-pitch fonts work best).', 'typeface monospace', ssFonts);
  Add('Appearance/Fonts', 'font_size', 'Editor font size',
    'In points.', 'zoom text size', ssFonts, '', 4, 200);
  Add('Appearance/Fonts', 'message_font', 'Message pane font',
    'Font of the message pane, as "Name Size" (empty: the default).', 'messages console', ssFonts);
  Add('Appearance/Fonts', 'project_font', 'Project pane font',
    'Font of the project pane and outline, as "Name Size".', 'tree outline', ssFonts);
  Add('Appearance/Fonts', 'dialog_font', 'Dialog font',
    'Font of dialogs, as "Name Size".', 'windows forms', ssFonts);
  AddDialog('Appearance/Fonts', 'fonts_dialog', 'Fonts dialog',
    'Choose the fonts from the system''s font list.', 'typeface');
  Add('Appearance/Colors', 'color_template', 'Color template',
    'A ready-made colour scheme (Multi-Edit''s, and any you saved).', 'theme scheme dark light', ssColors, '@templates');
  Add('Appearance/Colors', 'syntax', 'Syntax highlighting',
    'Colour keywords, strings, comments and so on.', 'colours highlight', ssColors);
  Add('Appearance/Colors', 'fg', 'Text', 'Normal text colour.', 'foreground', ssColors);
  Add('Appearance/Colors', 'bg', 'Background', 'Normal background colour.', 'background', ssColors);
  Add('Appearance/Colors', 'sel_fg', 'Selected text', 'Text colour of a marked block.', 'selection highlight block', ssColors);
  Add('Appearance/Colors', 'sel_bg', 'Selection background', 'Background of a marked block.', 'selection highlight block', ssColors);
  Add('Appearance/Colors', 'find_fg', 'Found text', 'Text colour of a search match.', 'search match', ssColors);
  Add('Appearance/Colors', 'find_bg', 'Found background', 'Background of a search match.', 'search match', ssColors);
  Add('Appearance/Colors', 'gutter_fg', 'Gutter text', 'Line numbers and gutter text.', 'line numbers', ssColors);
  Add('Appearance/Colors', 'gutter_bg', 'Gutter background', 'Background of the gutter.', 'line numbers', ssColors);
  Add('Appearance/Colors', 'title_fg', 'Window title text', 'Title of the windows that are not active.', 'caption', ssColors);
  Add('Appearance/Colors', 'title_bg', 'Window title background', 'Title of the windows that are not active.', 'caption', ssColors);
  Add('Appearance/Colors', 'active_title_fg', 'Active title text', 'Title of the active window.', 'caption current', ssColors);
  Add('Appearance/Colors', 'active_title_bg', 'Active title background', 'Title of the active window.', 'caption current', ssColors);
  AddDialog('Appearance/Colors', 'colors_dialog', 'Colors dialog',
    'Every screen item with colour grids, custom colours and templates.', 'palette theme');
  for TK := Succ(tkText) to High(TTokenKind) do
    Add('Appearance/Syntax Colors', 'syn_' + TokenKindNames[TK],
      UpperCase(Copy(TokenKindNames[TK], 1, 1)) + Copy(TokenKindNames[TK], 2, MaxInt),
      'Colour and style of ' + TokenKindNames[TK] + ' tokens: "#RRGGBB [bold] [italic]", or "none".',
      'syntax highlighting token style', ssColors);

  // Panes
  Add('Panes', 'project_pane', 'Project pane',
    'The file tree on the left (with the outline below it).', 'files tree sidebar', ssSelf);
  Add('Panes', 'outline', 'Symbol outline',
    'The symbols of the current file, under the project pane.', 'symbols structure', ssSelf);
  Add('Panes', 'message_pane', 'Message pane',
    'Messages, errors and the Lua console, under the windows.', 'console log errors output', ssSelf);

  // Outline
  Add('Outline', 'outline_mode', 'Outline view',
    'A tree of the symbols, or a flat list.', 'symbols tree list', ssSelf, 'tree|list');
  Add('Outline', 'treesitter', 'Use tree-sitter',
    'Find symbols with tree-sitter grammars when there is one for the language.', 'parser grammar symbols');
  Add('Outline', 'outline_ctags', 'ctags program',
    'The ctags the outline runs when there is no grammar (empty: never use ctags).', 'universal ctags command path');
  Add('Outline', 'outline_tags', 'Symbols from tags',
    'Add the symbols the generated tags know of to the outline.', 'tags symbols');
  Add('Outline', 'outline_files', 'Other files in the outline',
    'The tree also lists the symbols of other files from the tags.', 'tags symbols project');

  // Tags
  Add('Tags', 'auto_tags', 'Generate tags for new directories',
    'Opening otb in a directory without tags generates them in the background, and keeps tags ' +
    'up to date as files are saved or change on disk.', 'ctags automatic update background symbols', ssSelf);
  Add('Tags', 'tag_threads', 'Tag generation threads',
    'How many ctags tag a whole tree at once, each on a share of its files (default: the ' +
    'number of CPU cores; 0: one per core, half that in the background, at most 16; 1: a ' +
    'single ctags).',
    'ctags parallel threads cores speed', ssStore, '', 0, 64);
  AddDialog('Tags', 'tag_regenerate', 'Generate tags now', 'Generate or re-generate the tags of a directory.',
    'ctags symbols');

  // Language servers
  Add('Language Servers', 'lsp', 'Use language servers',
    'Go to definition, references and problems from gopls, clangd and the others.',
    'lsp gopls clangd definition references completion');
  Add('Language Servers', 'problems', 'Show problems',
    'Underline errors and warnings the language server reports, with marks in the gutter.',
    'errors warnings diagnostics squiggles underline');

  // Keyboard and prompts
  Add('Keyboard', 'dialogs', 'Dialogs instead of prompts',
    'Commands ask with dialogs; off: Brief''s one-line prompts on the message line.',
    'brief prompt line ask');
  Add('Keyboard', 'bookmarks', 'Bookmarks',
    'global: one set of bookmarks for all files; local: each file has its own.',
    'random access marks', ssSelf, 'global|local');
  AddDialog('Keyboard', 'keymap_dialog', 'Keyboard dialog',
    'Choose a keymap (Brief, vi, VS Code...) and change key bindings.',
    'keys bindings shortcuts keymap vi vscode emacs');

  // Windows
  AddDialog('Windows', 'window_mode', 'Window mode',
    'Brief''s tiled windows or Multi-Edit''s overlapping (MDI) windows.', 'tile mdi split');

  // Folding
  AddDialog('Folding', 'fold_rules', 'Fold rules', 'Rules that fold or hide lines when a file opens.',
    'collapse hide regex');
  AddDialog('Folding', 'fold_patterns', 'Fold patterns', 'The start / end patterns of fold regions.',
    'collapse regions');
end;

function SettingCount: Integer;
begin
  Result := Length(Defs);
end;

function SettingDef(I: Integer): TSettingDef;
begin
  Result := Defs[I];
end;

function FindSettingDef(const Key: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(Defs) do
    if (Defs[I].Key <> '') and SameText(Defs[I].Key, Key) then Exit(I);
  Result := -1;
end;

procedure ListCategories(List: TStrings);
var
  I, P: Integer;
  S: string;
begin
  List.Clear;
  for I := 0 to High(Defs) do
  begin
    S := Defs[I].Path;
    // the parents too, first
    P := 0;
    repeat
      P := PosEx('/', S, P + 1);
      if P = 0 then Break;
      if List.IndexOf(Copy(S, 1, P - 1)) < 0 then List.Add(Copy(S, 1, P - 1));
    until False;
    if List.IndexOf(S) < 0 then List.Add(S);
  end;
end;

{ ---- search ---- }

{ lower case, with _ / . ( ) and the like as spaces: words to look in }
function Normal(const S: string): string;
var
  I: Integer;
begin
  Result := LowerCase(S);
  for I := 1 to Length(Result) do
    if Result[I] in ['_', '/', '.', ',', '(', ')', '"', ':', ';', '-', '[', ']', #9] then Result[I] := ' ';
end;

{ Words in a setting (Mode 0: each at the start of a word; 1: anywhere,
  also across "tab_width" as "tabwidth"); its score, -1 when not all are }
function MatchScore(const D: TSettingDef; const Words: TStringArray; Mode: Integer): Integer;
var
  J: Integer;
  Hay, Cap, Key, Joined, W: string;
begin
  Cap := ' ' + Normal(D.Caption);
  Key := ' ' + Normal(D.Key + ' ' + D.Command);
  Hay := Cap + Key + ' ' + Normal(D.Path + ' ' + D.Help + ' ' + D.Words);
  Joined := StringReplace(Hay, ' ', '', [rfReplaceAll]);
  Result := 0;
  for J := 0 to High(Words) do
  begin
    W := Words[J];
    if Pos(' ' + W, Cap) = 2 then Inc(Result, 100)          // the caption starts with it
    else if Pos(' ' + W, Cap) > 0 then Inc(Result, 60)      // a word of the caption
    else if Pos(' ' + W, Key) > 0 then Inc(Result, 40)      // a word of its Lua name
    else if Pos(' ' + W, Hay) > 0 then Inc(Result, 10)      // a word of the rest
    else if (Mode = 1) and (Pos(W, Hay) > 0) then Inc(Result, 5)
    else if (Mode = 1) and (Pos(W, Joined) > 0) then Inc(Result, 3)
    else Exit(-1);
  end;
end;

{ all of Pat's characters in S, in order }
function Subsequence(const Pat, S: string): Boolean;
var
  I, J: Integer;
begin
  J := 1;
  for I := 1 to Length(S) do
    if (J <= Length(Pat)) and (S[I] = Pat[J]) then Inc(J);
  Result := (Pat <> '') and (J > Length(Pat));
end;

function SearchSettings(const Query: string): TIntArray;
var
  Words: TStringArray;
  Scores: array of Integer;
  I, J, K, N, Mode: Integer;
  Q: string;
begin
  Result := nil;
  Q := Trim(Normal(Query));
  if Q = '' then Exit;
  Words := Q.Split([' '], TStringSplitOptions.ExcludeEmpty);
  SetLength(Scores, Length(Defs));
  N := 0;
  // whole words first; anywhere in a word only when that finds nothing;
  // then the letters in order ("lnnum" finds Line numbers)
  for Mode := 0 to 2 do
  begin
    for I := 0 to High(Defs) do
    begin
      if Mode < 2 then Scores[I] := MatchScore(Defs[I], Words, Mode)
      else if Subsequence(StringReplace(Q, ' ', '', [rfReplaceAll]), LowerCase(Defs[I].Caption)) or
        Subsequence(StringReplace(Q, ' ', '', [rfReplaceAll]), LowerCase(Defs[I].Key)) then Scores[I] := 1
      else Scores[I] := -1;
      if Scores[I] >= 0 then Inc(N);
    end;
    if N > 0 then Break;
  end;
  SetLength(Result, N);
  K := 0;
  for I := 0 to High(Defs) do
    if Scores[I] >= 0 then
    begin
      Result[K] := I;
      Inc(K);
    end;
  // best first; equal ones in their order in the dialog
  for I := 1 to High(Result) do
  begin
    J := I;
    K := Result[I];
    while (J > 0) and (Scores[Result[J - 1]] < Scores[K]) do
    begin
      Result[J] := Result[J - 1];
      Dec(J);
    end;
    Result[J] := K;
  end;
end;

{ ---- keeping them ---- }

function SettingsFile: string;
begin
  Result := ConfigDir + 'settings.ini';
end;

procedure LoadSettings;
var
  Ini: TIniFile;
  Keys: TStringList;
  I, D: Integer;
begin
  if not FileExists(SettingsFile) then Exit;
  Keys := TStringList.Create;
  Ini := TIniFile.Create(SettingsFile);
  try
    Ini.ReadSection('Settings', Keys);
    for I := 0 to Keys.Count - 1 do
    begin
      D := FindSettingDef(Keys[I]);
      if (D < 0) or (Defs[D].Save <> ssStore) then Continue;
      try
        OptionSet(Keys[I], Ini.ReadString('Settings', Keys[I], ''), False);
      except
        on E: Exception do
          Err(Format('%s: %s: %s', [SettingsFile, Keys[I], E.Message]));
      end;
    end;
  finally
    Ini.Free;
    Keys.Free;
  end;
end;

procedure SetSetting(const Key, Value: string);
var
  D: Integer;
  Ini: TIniFile;
begin
  OptionSet(Key, Value);
  D := FindSettingDef(Key);
  if D < 0 then Exit;   // an option without a page (syn_ ones have one): just set
  case Defs[D].Save of
    ssStore:
      begin
        ForceDirectories(ConfigDir);
        Ini := TIniFile.Create(SettingsFile);
        try
          Ini.WriteString('Settings', LowerCase(Key), OptionGet(Key));
        finally
          Ini.Free;
        end;
      end;
    ssColors: SaveColors;
    ssFonts: SaveFonts;
    ssSelf: ;
  end;
end;

{ ---- the dialog ---- }

type
  TSettingsDialog = class
  private
    FForm: TForm;
    FSearch: TEdit;
    FTree: TTreeView;
    FHead: TLabel;
    FPage: TScrollBox;
    FPending: TStringList;   // key=value changed but not applied
    FRows: TList;            // the page's controls, for focusing a setting
    FCategory: string;
    FFound: TIntArray;       // the search's matches, grouped by category
    FShown: string;          // what the page shows: a category, or '?' + the search
    FMeasure: TBitmap;       // for wrapping help text
    FLeft: TPanel;
    FLastWidth: Integer;
    FRunAfter: string;
    FBuilding: Boolean;
    procedure FillTree;
    procedure ShowItems(const Title, Base: string; const Items: TIntArray; Focus: Integer);
    procedure ShowCategory(const Cat: string; Focus: Integer);
    procedure ShowSearch(Focus: Integer);
    procedure FocusRow(Idx: Integer);
    function ValueOf(I: Integer): string;
    procedure Changed(I: Integer; const V: string);
    procedure SearchChange(Sender: TObject);
    procedure SearchKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure TreeSelect(Sender: TObject; Node: TTreeNode);
    procedure TreeKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure FormKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure FormResize(Sender: TObject);
    procedure FormShow(Sender: TObject);
    function PageWidth: Integer;
    procedure CheckClick(Sender: TObject);
    procedure SpinChange(Sender: TObject);
    procedure EditChange(Sender: TObject);
    procedure ComboChange(Sender: TObject);
    procedure ColorClick(Sender: TObject);
    procedure FontClick(Sender: TObject);
    procedure OpenClick(Sender: TObject);
    procedure OkClick(Sender: TObject);
    procedure ApplyClick(Sender: TObject);
    function Apply: Boolean;
  public
    constructor Create;
    destructor Destroy; override;
  end;

function Px(N: Integer): Integer;
begin
  Result := MulDiv(N, Screen.PixelsPerInch, 96);
end;

constructor TSettingsDialog.Create;
var
  Left, Bottom: TPanel;
  B: TButton;
begin
  FPending := TStringList.Create;
  FRows := TList.Create;
  FMeasure := TBitmap.Create;
  FForm := TForm.CreateNew(nil);
  FForm.Caption := 'Settings';
  FForm.Position := poMainFormCenter;
  FForm.Width := Px(820);
  FForm.Height := Px(560);
  FForm.KeyPreview := True;
  FForm.OnKeyDown := @FormKeyDown;
  FForm.OnResize := @FormResize;
  FForm.OnShow := @FormShow;

  Bottom := TPanel.Create(FForm);
  Bottom.Align := alBottom;
  Bottom.Height := Px(44);
  Bottom.BevelOuter := bvNone;
  Bottom.Parent := FForm;
  B := TButton.Create(FForm);
  B.Caption := '&Apply';
  B.SetBounds(Bottom.ClientWidth - Px(94), Px(8), Px(86), Px(28));
  B.Anchors := [akTop, akRight];
  B.OnClick := @ApplyClick;
  B.Parent := Bottom;
  B := TButton.Create(FForm);
  B.Caption := 'Cancel';
  B.Cancel := True;
  B.ModalResult := mrCancel;
  B.SetBounds(Bottom.ClientWidth - Px(188), Px(8), Px(86), Px(28));
  B.Anchors := [akTop, akRight];
  B.Parent := Bottom;
  B := TButton.Create(FForm);
  B.Caption := 'OK';
  B.Default := True;
  B.SetBounds(Bottom.ClientWidth - Px(282), Px(8), Px(86), Px(28));
  B.Anchors := [akTop, akRight];
  B.OnClick := @OkClick;
  B.Parent := Bottom;

  // master: search over the category tree
  Left := TPanel.Create(FForm);
  FLeft := Left;
  Left.Align := alLeft;
  Left.Width := Px(230);
  Left.BevelOuter := bvNone;
  Left.BorderSpacing.Around := Px(6);
  Left.Parent := FForm;
  FSearch := TEdit.Create(FForm);
  FSearch.Align := alTop;
  FSearch.TextHint := 'Search settings (Ctrl+F)';
  FSearch.OnChange := @SearchChange;
  FSearch.OnKeyDown := @SearchKeyDown;
  FSearch.Parent := Left;
  FTree := TTreeView.Create(FForm);
  FTree.Align := alClient;
  FTree.BorderSpacing.Top := Px(6);
  FTree.ReadOnly := True;
  FTree.HideSelection := False;
  FTree.RowSelect := True;
  FTree.ShowRoot := True;
  FTree.ScrollBars := ssAutoBoth;
  FTree.OnChange := @TreeSelect;
  FTree.OnKeyDown := @TreeKeyDown;
  FTree.Parent := Left;

  with TSplitter.Create(FForm) do
  begin
    Align := alLeft;
    Left := Px(240);
    Parent := FForm;
  end;

  // detail: the category's settings
  FHead := TLabel.Create(FForm);
  FHead.Align := alTop;
  FHead.BorderSpacing.Around := Px(8);
  FHead.Font.Style := [fsBold];
  FHead.Font.Height := -Px(17);
  FHead.Parent := FForm;
  FPage := TScrollBox.Create(FForm);
  FPage.Align := alClient;
  FPage.BorderSpacing.Right := Px(6);
  FPage.HorzScrollBar.Visible := False;
  FPage.VertScrollBar.Tracking := True;
  FPage.Parent := FForm;

  FillTree;
end;

destructor TSettingsDialog.Destroy;
begin
  FForm.Free;
  FMeasure.Free;
  FPending.Free;
  FRows.Free;
  inherited Destroy;
end;

{ categories (Data: nil), or with a search the matching settings (Data:
  index + 1) }
procedure TSettingsDialog.FillTree;
var
  Cats: TStringList;
  I, P: Integer;
  Parent, N: TTreeNode;
  Found: TIntArray;
  S: string;

begin
  FBuilding := True;
  FTree.Items.BeginUpdate;
  try
    FTree.Items.Clear;
    FFound := nil;
    if Trim(FSearch.Text) = '' then
    begin
      Cats := TStringList.Create;
      try
        ListCategories(Cats);
        for I := 0 to Cats.Count - 1 do
        begin
          S := Cats[I];
          P := RPos('/', S);
          Parent := nil;
          if P > 0 then
          begin
            Parent := FTree.Items.GetFirstNode;
            while (Parent <> nil) and (Parent.Text <> Copy(S, 1, P - 1)) do
              Parent := Parent.GetNextSibling;
          end;
          if Parent = nil then N := FTree.Items.Add(nil, Copy(S, P + 1, MaxInt))
          else N := FTree.Items.AddChild(Parent, Copy(S, P + 1, MaxInt));
        end;
      finally
        Cats.Free;
      end;
      FTree.FullExpand;
      FTree.ShowRoot := True;
    end
    else
    begin
      // the matches under their categories, the category of the best first
      Found := SearchSettings(FSearch.Text);
      FFound := nil;
      Cats := TStringList.Create;
      try
        for I := 0 to High(Found) do
          if Cats.IndexOf(Defs[Found[I]].Path) < 0 then Cats.Add(Defs[Found[I]].Path);
        for P := 0 to Cats.Count - 1 do
        begin
          Parent := FTree.Items.Add(nil, StringReplace(Cats[P], '/', ' > ', [rfReplaceAll]));
          for I := 0 to High(Found) do
            if Defs[Found[I]].Path = Cats[P] then
            begin
              N := FTree.Items.AddChild(Parent, Defs[Found[I]].Caption);
              N.Data := Pointer(PtrInt(Found[I] + 1));
              SetLength(FFound, Length(FFound) + 1);
              FFound[High(FFound)] := Found[I];
            end;
        end;
      finally
        Cats.Free;
      end;
      if Length(Found) = 0 then
      begin
        N := FTree.Items.Add(nil, 'No setting matches');
        N.Data := Pointer(PtrInt(-1));
      end;
      FTree.FullExpand;
      FTree.ShowRoot := False;
    end;
  finally
    FTree.Items.EndUpdate;
    FBuilding := False;
  end;
  if Trim(FSearch.Text) <> '' then
  begin
    // the page shows every match at once; the tree's first one selected
    ShowSearch(-1);
    FBuilding := True;
    if FTree.Items.Count > 1 then FTree.Selected := FTree.Items[1]
    else if FTree.Items.Count > 0 then FTree.Selected := FTree.Items[0];
    FBuilding := False;
  end
  else if FTree.Items.Count > 0 then
  begin
    FTree.Selected := nil;
    FTree.Selected := FTree.Items[0];
  end;
end;

{ a category node's path: its text and its parents' }
function NodePath(N: TTreeNode): string;
begin
  Result := N.Text;
  N := N.Parent;
  while N <> nil do
  begin
    Result := N.Text + '/' + Result;
    N := N.Parent;
  end;
end;

procedure TSettingsDialog.TreeSelect(Sender: TObject; Node: TTreeNode);
var
  I: PtrInt;
begin
  if FBuilding or (Node = nil) then Exit;
  I := PtrInt(Node.Data);
  if Trim(FSearch.Text) <> '' then
  begin
    // a match: to it on the page; a category: to its first match
    if (I = 0) and (Node.GetFirstChild <> nil) then I := PtrInt(Node.GetFirstChild.Data);
    if I > 0 then FocusRow(I - 1);
  end
  else if I = 0 then ShowCategory(NodePath(Node), -1);
end;

{ scrolls setting Idx into view and focuses it, without leaving the tree's
  keyboard focus when the tree has it }
procedure TSettingsDialog.FocusRow(Idx: Integer);
var
  J: Integer;
begin
  for J := 0 to FRows.Count - 1 do
    if TWinControl(FRows[J]).Tag = Idx then
    begin
      FPage.VertScrollBar.Position := Max(0, TWinControl(FRows[J]).Top - Px(40));
      Exit;
    end;
end;

procedure TSettingsDialog.ShowCategory(const Cat: string; Focus: Integer);
var
  Items: TIntArray;
  I: Integer;
begin
  Items := nil;
  for I := 0 to High(Defs) do
    if (Defs[I].Path = Cat) or AnsiStartsStr(Cat + '/', Defs[I].Path) then
    begin
      SetLength(Items, Length(Items) + 1);
      Items[High(Items)] := I;
    end;
  FCategory := Cat;
  ShowItems(StringReplace(Cat, '/', ' > ', [rfReplaceAll]), Cat, Items, Focus);
  FShown := Cat;
end;

procedure TSettingsDialog.ShowSearch(Focus: Integer);
var
  T: string;
begin
  if Length(FFound) = 1 then T := '1 setting matches'
  else T := Format('%d settings match', [Length(FFound)]);
  ShowItems(T + ' "' + Trim(FSearch.Text) + '"', '', FFound, Focus);
  FShown := '?' + FSearch.Text;
end;

function TSettingsDialog.ValueOf(I: Integer): string;
var
  J: Integer;
begin
  J := FPending.IndexOfName(Defs[I].Key);
  if J >= 0 then Result := FPending.ValueFromIndex[J]
  else
  try
    Result := OptionGet(Defs[I].Key);
  except
    Result := '';
  end;
end;

procedure TSettingsDialog.Changed(I: Integer; const V: string);
begin
  if FBuilding or (I < 0) then Exit;
  FPending.Values[Defs[I].Key] := V;
  if V = '' then
  begin
    // Values[] := '' deletes the entry: keep an empty value
    if FPending.IndexOfName(Defs[I].Key) < 0 then FPending.Add(Defs[I].Key + '=');
  end;
end;

{ S broken into lines no wider than Width (at spaces) }
function WrapText(C: TCanvas; const S: string; Width: Integer; out Lines: Integer): string;
var
  Words: TStringArray;
  Line: string;
  I: Integer;
begin
  Result := '';
  Lines := 1;
  Line := '';
  Words := S.Split([' ']);
  for I := 0 to High(Words) do
  begin
    if (Line <> '') and (C.TextWidth(Line + ' ' + Words[I]) > Width) then
    begin
      Result := Result + Line + LineEnding;
      Inc(Lines);
      Line := Words[I];
    end
    else if Line = '' then Line := Words[I]
    else Line := Line + ' ' + Words[I];
  end;
  Result := Result + Line;
end;

{ Items on the page, under a heading for each category (relative to Base:
  a parent category's page has its sub-categories' headings) }
procedure TSettingsDialog.ShowItems(const Title, Base: string; const Items: TIntArray;
  Focus: Integer);
const
  RowGap = 10;
var
  K, I, Y, W, Lines: Integer;
  Sub, LastSub, V: string;
  L: TLabel;
  C: TControl;
  FocusCtl: TWinControl;
  Cb: TComboBox;
  E: TEdit;
  Sp: TSpinEdit;
  Ck: TCheckBox;
  Sw: TShape;
  B: TButton;
  T: TStringList;

  function NewLabel(const S: string; X: Integer; Style: TFontStyles; Gray: Boolean): TLabel;
  begin
    Result := TLabel.Create(FPage);
    Result.Caption := S;
    Result.Left := X;
    Result.Top := Y;
    Result.Font.Style := Style;
    if Gray then Result.Font.Color := clGrayText;
    Result.Parent := FPage;
  end;

begin
  FBuilding := True;
  FPage.DisableAutoSizing;
  try
    while FPage.ControlCount > 0 do FPage.Controls[0].Free;
    FRows.Clear;
    FHead.Caption := Title;
    FPage.VertScrollBar.Position := 0;
    W := PageWidth;
    FLastWidth := FForm.ClientWidth;
    Y := Px(4);
    LastSub := #0;
    FocusCtl := nil;
    for K := 0 to High(Items) do
    begin
      I := Items[K];
      // a heading for each (sub-)category
      if Base = '' then Sub := Defs[I].Path
      else Sub := Copy(Defs[I].Path, Length(Base) + 2, MaxInt);
      if Sub <> LastSub then
      begin
        if Sub <> '' then
        begin
          if LastSub <> #0 then Inc(Y, Px(8));
          L := NewLabel(StringReplace(Sub, '/', ' > ', [rfReplaceAll]), Px(8), [fsBold], False);
          Inc(Y, L.Height + Px(6));
        end;
        LastSub := Sub;
      end;
      C := nil;
      V := ValueOf(I);
      if Defs[I].Command <> '' then
      begin
        B := TButton.Create(FPage);
        B.Caption := Defs[I].Caption + '...';
        B.SetBounds(Px(8), Y, Px(220), Px(28));
        B.Tag := I;
        B.OnClick := @OpenClick;
        B.Parent := FPage;
        C := B;
        Inc(Y, B.Height + Px(2));
      end
      else if Defs[I].Kind = okBool then
      begin
        Ck := TCheckBox.Create(FPage);
        Ck.Caption := Defs[I].Caption;
        Ck.Left := Px(8);
        Ck.Top := Y;
        Ck.Checked := V = 'true';
        Ck.Tag := I;
        Ck.OnClick := @CheckClick;
        Ck.Parent := FPage;
        C := Ck;
        Inc(Y, Ck.Height + Px(2));
      end
      else
      begin
        L := NewLabel(Defs[I].Caption + ':', Px(8), [], False);
        L.Top := Y + Px(5);
        case Defs[I].Kind of
          okInt:
            begin
              Sp := TSpinEdit.Create(FPage);
              Sp.SetBounds(Px(220), Y, Px(110), Px(28));
              if Defs[I].MaxV > Defs[I].MinV then
              begin
                Sp.MinValue := Defs[I].MinV;
                Sp.MaxValue := Defs[I].MaxV;
              end;
              Sp.Value := StrToIntDef(V, 0);
              Sp.Tag := I;
              Sp.OnChange := @SpinChange;
              Sp.Parent := FPage;
              C := Sp;
            end;
          okChoice:
            begin
              Cb := TComboBox.Create(FPage);
              Cb.Style := csDropDownList;
              Cb.SetBounds(Px(220), Y, Px(240), Px(28));
              Cb.DropDownCount := 16;
              if Defs[I].Choices = '@templates' then
              begin
                T := TStringList.Create;
                try
                  ListTemplates(T);
                  Cb.Items.Assign(T);
                finally
                  T.Free;
                end;
                if (V <> '') and (Cb.Items.IndexOf(V) < 0) then Cb.Items.Insert(0, V);
              end
              else
                Cb.Items.Text := StringReplace(Defs[I].Choices, '|', LineEnding, [rfReplaceAll]);
              Cb.ItemIndex := Cb.Items.IndexOf(V);
              Cb.Tag := I;
              Cb.OnChange := @ComboChange;
              Cb.Parent := FPage;
              C := Cb;
            end;
        else
          begin
            E := TEdit.Create(FPage);
            E.SetBounds(Px(220), Y, Px(240), Px(28));
            E.Text := V;
            E.Tag := I;
            E.OnChange := @EditChange;
            E.Parent := FPage;
            C := E;
            if Defs[I].Kind = okColor then
            begin
              E.Width := Px(110);
              Sw := TShape.Create(FPage);
              Sw.SetBounds(Px(336), Y + Px(2), Px(36), Px(24));
              try
                Sw.Brush.Color := ParseColor(V);
              except
                Sw.Brush.Color := clNone;
              end;
              Sw.Tag := I;
              Sw.Parent := FPage;
              E.Hint := '';
              B := TButton.Create(FPage);
              B.Caption := 'Choose...';
              B.SetBounds(Px(380), Y, Px(90), Px(28));
              B.Tag := I;
              B.OnClick := @ColorClick;
              B.Parent := FPage;
            end
            else if Defs[I].Kind = okFont then
            begin
              B := TButton.Create(FPage);
              B.Caption := 'Choose...';
              B.SetBounds(Px(466), Y, Px(90), Px(28));
              B.Tag := I;
              B.OnClick := @FontClick;
              B.Parent := FPage;
            end;
          end;
        end;
        Inc(Y, Px(30));
      end;
      // what it does, and its Lua name
      L := NewLabel('', Px(30), [], True);
      FMeasure.Canvas.Font.Assign(L.Font);
      L.Caption := WrapText(FMeasure.Canvas, Defs[I].Help, Max(Px(100), W - Px(40)), Lines);
      Inc(Y, Lines * FMeasure.Canvas.TextHeight('Ag') + Px(2));
      if Defs[I].Key <> '' then
        L := NewLabel('app.option("' + Defs[I].Key + '")', Px(30), [fsItalic], True)
      else
        L := NewLabel('command: ' + Defs[I].Command, Px(30), [fsItalic], True);
      L.Font.Height := -Px(11);
      Inc(Y, L.Height + Px(RowGap));
      if C is TWinControl then
      begin
        FRows.Add(C);
        if I = Focus then FocusCtl := TWinControl(C);
      end;
    end;
    if Length(Items) = 0 then NewLabel('Nothing here.', Px(8), [], True);
    // something at the end, so the scroll range takes in the last row
    with TBevel.Create(FPage) do
    begin
      Shape := bsSpacer;
      SetBounds(0, Y, Px(4), Px(8));
      Parent := FPage;
    end;
  finally
    FPage.EnableAutoSizing;
    FBuilding := False;
  end;
  if (FocusCtl <> nil) and FForm.Visible then
  begin
    FPage.ScrollInView(FocusCtl);
    if FocusCtl.CanFocus then FocusCtl.SetFocus;
  end;
end;

procedure TSettingsDialog.SearchChange(Sender: TObject);
begin
  FillTree;
end;

procedure TSettingsDialog.SearchKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
var
  I: PtrInt;
begin
  if (Key = VK_DOWN) and (FTree.Items.Count > 0) then
  begin
    FTree.SetFocus;
    Key := 0;
  end
  else if (Key = VK_RETURN) and (Trim(FSearch.Text) <> '') then
  begin
    // the best match: into its control
    Key := 0;
    for I := 0 to FRows.Count - 1 do
      if TWinControl(FRows[I]).CanFocus then
      begin
        TWinControl(FRows[I]).SetFocus;
        Break;
      end;
  end
  else if (Key = VK_ESCAPE) and (FSearch.Text <> '') then
  begin
    FSearch.Text := '';
    Key := 0;
  end;
end;

procedure TSettingsDialog.TreeKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
var
  I: PtrInt;
  J: Integer;
begin
  if (Key = VK_RETURN) and (FTree.Selected <> nil) then
  begin
    Key := 0;
    I := PtrInt(FTree.Selected.Data);
    if (I = 0) and (FTree.Selected.GetFirstChild <> nil) and (Trim(FSearch.Text) <> '') then
      I := PtrInt(FTree.Selected.GetFirstChild.Data);
    // into the setting's control (a category: its first)
    for J := 0 to FRows.Count - 1 do
      if ((I <= 0) or (TWinControl(FRows[J]).Tag = I - 1)) and TWinControl(FRows[J]).CanFocus then
      begin
        TWinControl(FRows[J]).SetFocus;
        Break;
      end;
  end
  else if (Key = VK_UP) and (FTree.Selected = FTree.Items.GetFirstNode) then
  begin
    FSearch.SetFocus;
    Key := 0;
  end;
end;

{ the page's width: from the form, which has its size before it is shown }
function TSettingsDialog.PageWidth: Integer;
begin
  Result := FForm.ClientWidth - FLeft.Width - FLeft.BorderSpacing.Around * 2 - Px(5 + 6) -
    GetSystemMetrics(SM_CXVSCROLL) - Px(4);
end;

{ the page again once the dialog has its window: the scroll range and the
  wrapping come right then }
procedure TSettingsDialog.FormShow(Sender: TObject);
begin
  if FShown = '' then Exit;
  if FShown[1] = '?' then ShowSearch(-1) else ShowCategory(FShown, -1);
end;

procedure TSettingsDialog.FormResize(Sender: TObject);
begin

  // the help text wraps again at the new width
  if (FLastWidth = 0) or (FLastWidth = FForm.ClientWidth) or (FShown = '') then Exit;
  FLastWidth := FForm.ClientWidth;
  if FShown[1] = '?' then ShowSearch(-1) else ShowCategory(FShown, -1);
end;

procedure TSettingsDialog.FormKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  if ((Key = VK_F) and (ssCtrl in Shift)) or ((Key = VK_E) and (ssCtrl in Shift)) then
  begin
    FSearch.SetFocus;
    FSearch.SelectAll;
    Key := 0;
  end;
end;

procedure TSettingsDialog.CheckClick(Sender: TObject);
begin
  Changed(TCheckBox(Sender).Tag, BoolValue(TCheckBox(Sender).Checked));
end;

procedure TSettingsDialog.SpinChange(Sender: TObject);
begin
  Changed(TSpinEdit(Sender).Tag, IntToStr(TSpinEdit(Sender).Value));
end;

procedure TSettingsDialog.EditChange(Sender: TObject);
var
  I, J: Integer;
begin
  I := TEdit(Sender).Tag;
  Changed(I, TEdit(Sender).Text);
  if Defs[I].Kind = okColor then
    for J := 0 to FPage.ControlCount - 1 do
      if (FPage.Controls[J] is TShape) and (FPage.Controls[J].Tag = I) then
      try
        TShape(FPage.Controls[J]).Brush.Color := ParseColor(TEdit(Sender).Text);
      except
        // not a colour (yet)
      end;
end;

procedure TSettingsDialog.ComboChange(Sender: TObject);
begin
  with TComboBox(Sender) do
    if ItemIndex >= 0 then Changed(Tag, Items[ItemIndex]);
end;

{ the edit box of setting I on the page }
function EditOf(Page: TWinControl; I: Integer): TEdit;
var
  J: Integer;
begin
  for J := 0 to Page.ControlCount - 1 do
    if (Page.Controls[J] is TEdit) and (Page.Controls[J].Tag = I) then
      Exit(TEdit(Page.Controls[J]));
  Result := nil;
end;

procedure TSettingsDialog.ColorClick(Sender: TObject);
var
  D: TColorDialog;
  E: TEdit;
begin
  E := EditOf(FPage, TButton(Sender).Tag);
  if E = nil then Exit;
  D := TColorDialog.Create(nil);
  try
    try
      D.Color := ParseColor(E.Text);
    except
    end;
    if D.Execute then E.Text := ColorStr(D.Color);   // EditChange keeps it
  finally
    D.Free;
  end;
end;

procedure TSettingsDialog.FontClick(Sender: TObject);
var
  D: TFontDialog;
  E: TEdit;
  F: TUIFont;
begin
  E := EditOf(FPage, TButton(Sender).Tag);
  if E = nil then Exit;
  D := TFontDialog.Create(nil);
  try
    F := ParseFontSpec(E.Text);
    if F.Name <> '' then D.Font.Name := F.Name;
    if F.Size > 0 then D.Font.Size := F.Size;
    if D.Execute then
    begin
      F.Name := D.Font.Name;
      F.Size := D.Font.Size;
      E.Text := FontSpecStr(F);
    end;
  finally
    D.Free;
  end;
end;

procedure TSettingsDialog.OpenClick(Sender: TObject);
begin
  // the dialog it opens comes after this one: changes so far are kept
  if not Apply then Exit;
  FRunAfter := Defs[TButton(Sender).Tag].Command;
  FForm.ModalResult := mrOk;
end;

function TSettingsDialog.Apply: Boolean;
var
  I: Integer;
  K: string;
begin
  Result := True;
  for I := 0 to FPending.Count - 1 do
  begin
    K := FPending.Names[I];
    try
      SetSetting(K, FPending.ValueFromIndex[I]);
    except
      on E: Exception do
      begin
        MessageDlg('Settings', Format('%s: %s', [K, E.Message]), mtError, [mbOK], 0);
        // show where it is
        FSearch.Text := '';
        ShowCategory(Defs[FindSettingDef(K)].Path, FindSettingDef(K));
        Exit(False);
      end;
    end;
  end;
  FPending.Clear;
end;

procedure TSettingsDialog.ApplyClick(Sender: TObject);
begin
  if not Apply then Exit;
  if Trim(FSearch.Text) <> '' then ShowSearch(-1) else ShowCategory(FCategory, -1);
end;

procedure TSettingsDialog.OkClick(Sender: TObject);
begin
  if Apply then FForm.ModalResult := mrOk;
end;

var
  LastCategory: string = '';

procedure ShowSettings(const Query: string; FocusSearch: Boolean);
var
  D: TSettingsDialog;
  Cmd: string;
  N: TTreeNode;
begin
  Cmd := '';
  D := TSettingsDialog.Create;
  try
    if Query <> '' then D.FSearch.Text := Query
    else if LastCategory <> '' then
    begin
      // back where it was last time
      N := D.FTree.Items.GetFirstNode;
      while N <> nil do
      begin
        if NodePath(N) = LastCategory then
        begin
          D.FTree.Selected := N;
          Break;
        end;
        N := N.GetNext;
      end;
    end;
    if FocusSearch or (Query <> '') then D.FForm.ActiveControl := D.FSearch
    else D.FForm.ActiveControl := D.FTree;
    D.FForm.ShowModal;
    if D.FCategory <> '' then LastCategory := D.FCategory;
    Cmd := D.FRunAfter;
  finally
    D.Free;
  end;
  if Cmd <> '' then MainForm.RunCommand(Cmd);
end;

{ ---- commands ---- }

procedure CmdSettings;
begin
  ShowSettings('', False);
end;

procedure CmdSettingsFind;
begin
  ShowSettings('', True);
end;

initialization
  Define;
  RegisterCommand('settings', @CmdSettings,
    'All settings, by category, with a search box (File > Settings > All Settings).');
  RegisterCommand('settings_find', @CmdSettingsFind,
    'Find a setting: the Settings dialog, starting in its search box.');
end.
