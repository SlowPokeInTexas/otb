unit outline;

{ The outline: the symbols of the active buffer (functions, methods,
  classes...) in a tree under the project pane's file tree.

  Symbols come from the first parser the buffer's language has:

  - tree-sitter (treesitter.pas), when the language names a grammar and
    an outline query and the runtime is installed. Nesting comes from the
    definitions' extents in the syntax tree; qualified names (and a query's
    @scope) nest under groups that merge into a container of the same name
    (GroupQualified, MergeScopes).
  - universal ctags (a real parser per language), when the language sets
    `ctags` and the ctags program is found. Nesting comes from each
    symbol's end line, or its scope.
  - the language's `symbols` patterns: regexes tried on each line, the name
    in group 1. Nesting follows indentation; a "section" symbol (Pascal's
    interface / implementation) holds everything after it, and a qualified
    name (TFoo.Bar, with the language's scope_separator) goes under a TFoo
    group.

  When tags have been generated for the file (tagindex.pas; a tags file in
  its directory or above), they are added: what the parser did not find, or
  everything when no parser reads the file (no language, a large file). Each
  tag is looked for in the text as it is now, so edits do not put it on a
  wrong line.

  When the project has been scanned for symbols (a tag index above the file,
  or in the project root), the outline shows the whole project in one of two
  modes (outline_mode switches; the choice is kept):

  - tree: a node per file, sorted by file name, with that file's symbols
    under it. The active file's symbols come from its live parse and are
    drawn in the normal colour; the other files' come from the index, are
    read when their node is opened, and are drawn lighter.
  - list: every symbol in two columns, its name and its file, sorted by
    name.

  The search box above narrows either one to the symbols (or files) whose
  names hold every word typed.

  The tree is rebuilt shortly after the text stops changing, and follows the
  cursor (also in list mode, and after a jump such as Ctrl+click). Parsing runs in a worker thread (TOutlineWorker) on a copy of what
  it needs (TOutlineInput), so opening or editing a big file never waits for
  it; the view's timer picks up the result and shows it only if no newer
  request was made meanwhile. One parse runs at a time; the newest waiting
  request runs next. A click shows the symbol in the editor; Enter or a double-click
  goes there. Its state is kept in ConfigDir/outline.

  Commands: view_outline, outline_focus, outline_refresh, outline_goto,
  outline_mode, outline_tree, outline_list, outline_search. }

{$mode objfpc}{$H+}
{ event handlers and callbacks keep their signatures, used or not }
{$WARN 5024 OFF}

interface

uses
  Classes, SysUtils, Controls, ExtCtrls, ComCtrls, StdCtrls, Buttons, Graphics,
  LCLType, ImgList, Math, RegExpr, Process, FileUtil, LazFileUtils, Types,
  fpjson, jsonparser, Generics.Collections, Menus, LazUTF8,
  buffers, languages, treesitter, tagindex;

type
  TSymbol = record
    Name, Kind: string;
    Line, EndLine: Integer;   // EndLine 0: not known
    Parent: Integer;          // index in the list, -1 for top level
    Indent: Integer;
    Scope: string;            // ctags' scope
  end;
  TSymbolArray = array of TSymbol;

  { what a parse needs, copied from the buffer and its language on the main
    thread, so the parse can run in a worker thread }
  TOutlineInput = record
    Gen: Integer;
    FileName: string;    // the buffer's file ('' none)
    FromFile: Boolean;   // the saved UTF-8 file is the text: read it there
    Text: string;        // the text otherwise
    Ctags: string;       // the language's ctags setting
    CtagsExe: string;    // the ctags program ('' none)
    Symbols: array of TSymbolPattern;
    ScopeSep, LineComment: string;
    NestBySymbols: Boolean;
    TSLang: Pointer;     // tree-sitter grammar and outline query, or nil
    TSQuery: PTSQuery;
    TSNested: Boolean;   // blank nested brace comments first (Pascal)
    TSNoDirectives: Boolean;   // and compiler directives
    TagFiles: TStringArray;    // tags files that may know the file, nearest first
    NoText: Boolean;           // a large file: neither read nor parsed
    IndexFile: string;         // the project's tag source for the files view ('' none)
  end;

  TOutlineMode = (omTree, omList);

  { a row of the list mode }
  TOutRow = record
    Name, Kind: string;
    Fid: Integer;      // the index's file id (-1: the active file)
    Line: Integer;
    Sym: Integer;      // a live symbol, -1
    Tag: Integer;      // an index entry, -1
  end;
  TOutRows = array of TOutRow;

  { a symbol node of a file that is not the active one }
  TTagNodeRef = record
    F: Integer;        // in Files
    E: TTagEntry;
  end;

  TOutlineView = class(TPanel)
  private
    FHeader: TPanel;
    FTitle: TLabel;
    FBtnToggle: TSpeedButton;
    FTree: TTreeView;
    FSplitter: TSplitter;
    FImages: TImageList;
    FTimer: TTimer;
    FCollapsed: Boolean;
    FOpenHeight: Integer;
    FSyms: TSymbolArray;
    FNodes: array of TTreeNode;
    FSource: string;
    // what the tree shows, to see when it must be built again
    FBuf: TBuffer;
    FBufId: Integer;
    FStamp: Int64;
    FLangId: string;
    FPendingStamp: Int64;
    FCaretLine: Integer;
    FSyncing: Boolean;
    FClosedPaths: TStringList;   // collapsed nodes, kept across rebuilds
    FDirty: Boolean;
    // the background parse: one at a time, the newest request waits
    FGen: Integer;               // the newest request
    FRunning: Boolean;
    FHasQueued: Boolean;
    FQueued: TOutlineInput;
    // the project's files (when it has a tag index)
    FMode: TOutlineMode;
    FBtnMode: TSpeedButton;
    FFilter: TEdit;
    FList: TListView;
    FIndex: ITagIndex;
    FIndexDir: string;
    FFiles: TStringList;         // full paths, sorted by file name
    FFids: array of Integer;     // the index's id of each (-1 none)
    FIdToFile: array of Integer;
    FActive: Integer;            // the shown buffer's place in FFiles
    FActiveKey: string;
    FFileNodes: array of TTreeNode;
    FTagNodes: array of TTagNodeRef;
    FOpenFiles: TStringList;     // files opened in the tree
    FTagRows: TOutRows;          // every index symbol, by name (on demand)
    FTagRowsOf: Pointer;
    FRows: TOutRows;             // what the list shows
    FLiveRow: array of Integer;
    FDirect: Boolean;            // a script activates a row: go at once
    FSwitching: Boolean;         // SetMode is filling the other view
    FSortByName: Boolean;        // a file's symbols by name, not by line
    FMenu: TPopupMenu;
    FMenuByName, FMenuByLine: TMenuItem;
    procedure SetSortByName(AValue: Boolean);
    function CompareNodes(Node1, Node2: TTreeNode): Integer;
    procedure SortKids(N: TTreeNode);
    procedure ApplySort;
    procedure MenuPopup(Sender: TObject);
    procedure SortNameClick(Sender: TObject);
    procedure SortLineClick(Sender: TObject);
    procedure StartWorker(const Inp: TOutlineInput);
    function Multi: Boolean;
    procedure SetIndex(const Ix: ITagIndex);
    procedure BuildFiles;
    function RelPath(const FN: string): string;
    function FileText(F: Integer): string;
    function Matches(const AName, AFileName: string; const Words: TStringArray): Boolean;
    function FilterWords: TStringArray;
    procedure AddFileSymbols(F: Integer; N: TTreeNode);
    procedure FillTree;
    procedure FillMulti;
    procedure FillList;
    procedure EnsureTagRows;
    procedure UpdateModeLook;
    procedure ModeClick(Sender: TObject);
    procedure FilterChange(Sender: TObject);
    procedure FilterKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure TreeExpanding(Sender: TObject; Node: TTreeNode; var AllowExpansion: Boolean);
    procedure ListData(Sender: TObject; Item: TListItem);
    procedure ListClick(Sender: TObject);
    procedure ListDblClick(Sender: TObject);
    procedure ListKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure ListResize(Sender: TObject);
    procedure ListDrawItem(Sender: TCustomListView; Item: TListItem;
      State: TCustomDrawState; var DefaultDraw: Boolean);
    procedure GoRow(I: Integer; Focus: Boolean);
    procedure GoFileLine(F, Line: Integer; const E: TTagEntry; HasEntry, Focus: Boolean);
    function NodeIsActive(N: TTreeNode): Boolean;
    procedure SetMode(AValue: TOutlineMode);
    function GetFilterText: string;
    procedure SetFilterText(const AValue: string);
    procedure DoActivateRow(I: Integer; Focus: Boolean);
    procedure UpdateLook;
    procedure TreeDrawItem(Sender: TCustomTreeView; Node: TTreeNode;
      State: TCustomDrawState; Stage: TCustomDrawStage; var PaintImages,
      DefaultDraw: Boolean);
    procedure CheckResult;
    procedure UpdateTitle;
    function HeaderHeight: Integer;
    procedure SetCollapsed(AValue: Boolean);
    procedure SetOpenHeight(AValue: Integer);
    procedure SetBottomHeight(H: Integer);
    procedure MakeImages;
    procedure Tick(Sender: TObject);
    procedure Fill;
    function NodeKey(N: TTreeNode): string;
    procedure FollowCaret(Line: Integer);
    procedure GoNode(N: TTreeNode; Focus: Boolean);
    procedure ToggleClick(Sender: TObject);
    procedure TreeClick(Sender: TObject);
    procedure TreeDblClick(Sender: TObject);
    procedure TreeKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure TreeCollapsed(Sender: TObject; Node: TTreeNode);
    procedure TreeExpanded(Sender: TObject; Node: TTreeNode);
    procedure SplitterMoved(Sender: TObject);
  public
    procedure SetTreeFont(const AName: string; ASize: Integer);
    constructor CreateView(AOwner: TComponent; AParent: TWinControl);
    destructor Destroy; override;
    { parses the current buffer again (in the background) }
    procedure Refresh;
    procedure FocusTree;
    procedure FocusFilter;
    { waits (up to Ms) for a parse under way; False if it is still running }
    function WaitIdle(Ms: Integer): Boolean;
    { the rows shown, in order: name, file, line, depth (tree), kind, whether
      it is a file node and whether it is in the active file }
    function RowCount: Integer;
    procedure RowInfo(I: Integer; out AName, AFileName, AKind: string;
      out ALine, ADepth: Integer; out AIsFile, AInActive: Boolean);
    function SelectedRow: Integer;
    { goes to row I as a click does (Focus: as Enter does) }
    procedure ActivateRow(I: Integer; Focus: Boolean);
    property Mode: TOutlineMode read FMode write SetMode;
    property FilterText: string read GetFilterText write SetFilterText;
    property Index: ITagIndex read FIndex;
    { shows or hides with the project pane (the splitter lives outside) }
    procedure PaneShown(AShown: Boolean);
    procedure LoadState;
    procedure SaveState;
    property Collapsed: Boolean read FCollapsed write SetCollapsed;
    property OpenHeight: Integer read FOpenHeight write SetOpenHeight;
    property Symbols: TSymbolArray read FSyms;
    { 'tree-sitter', 'ctags', 'patterns', 'tags', one of the first three
      and '+tags', or '' (nothing to parse) }
    property Source: string read FSource;
    property Tree: TTreeView read FTree;
    { the tree shows each file's symbols (and each one's members) by name
      instead of in the file's order; kept in ConfigDir/outline }
    property SortByName: Boolean read FSortByName write SetSortByName;
  end;

{ the symbols of B, in line order (a parent before its children); Source
  says which parser found them }
function BuildOutline(B: TBuffer; out Source: string): TSymbolArray;
{ B's syntax tree from its language's tree-sitter grammar (to help write
  outline queries); '' with Err when there is none }
function SyntaxTree(B: TBuffer; out Err: string): string;
{ where the tree-sitter runtime is looked for (beside otb), set once }
procedure SetTSSearchDirs;

var
  OutlineView: TOutlineView = nil;
  { the ctags program for the outline; '' never uses ctags }
  OutlineCtags: string = 'ctags';
  { use tree-sitter grammars when a language has one }
  OutlineTreeSitter: Boolean = True;
  { add symbols from generated tags files }
  OutlineTags: Boolean = True;
  { the line outline_goto goes to (set by the outline) }
  OutlineLine: Integer = 0;
  { or the file (and the symbol, when OutlineHasEntry) in another file }
  OutlineFile: string = '';
  OutlineEntry: TTagEntry;
  OutlineHasEntry: Boolean = False;
  { show the project's files when it has a tag index }
  OutlineFiles: Boolean = True;

function OutlineModeName(M: TOutlineMode): string;

implementation

uses
  main, commands, cmdbrief, cmdextra, cmdtools, edcore, editorframe, projpane, largefile,
  msgpane, plugins, context, Forms;

{ again: compiling the units above can reset it (a uses cycle) }
{$WARN 5024 OFF}

{ the number a tree node's Data holds (small, never negative). Read through
  PtrUInt: a pointer turned straight into a signed number draws a warning. }
function NodeValue(N: TTreeNode): PtrInt; inline;
begin
  Result := PtrInt(PtrUInt(N.Data));
end;


const
  DefaultHeight = 260;
  MinHeight = 60;

{ ---- kinds ---- }

type
  TKindIcon = (kiFunction, kiMethod, kiClass, kiModule, kiType, kiEnum,
    kiVariable, kiConstant, kiMacro, kiOther, kiFile, kiHeading);

const
  IconLetters: array[TKindIcon] of string =
    ('f', 'm', 'C', 'N', 'T', 'E', 'v', 'c', '#', '-', 'F', 'H');
  IconColors: array[TKindIcon] of TColor =
    ($BF3F7B, $D9709A, $0676D9, $DA6909, $867C0E, $0059B3,
     $6A6057, $6A6057, $81776E, $9F958C, $7A6A5A, $2E8B57);

function KindIcon(const Kind: string): TKindIcon;
var
  K: string;
begin
  K := LowerCase(Kind);
  if (K = 'function') or (K = 'procedure') or (K = 'subroutine') or
     (K = 'func') or (K = 'prototype') or (K = 'singletonmethod') then Result := kiFunction
  else if (K = 'method') or (K = 'member') or (K = 'constructor') or
     (K = 'destructor') or (K = 'operator') then Result := kiMethod
  else if (K = 'class') or (K = 'struct') or (K = 'union') or
     (K = 'interface') or (K = 'record') or (K = 'object') or
     (K = 'trait') or (K = 'protocol') or (K = 'implementation') or
     (K = 'scope') then Result := kiClass
  else if (K = 'namespace') or (K = 'module') or (K = 'package') or
     (K = 'unit') or (K = 'section') or (K = 'program') or
     (K = 'target') then Result := kiModule
  else if (K = 'heading') or (K = 'chapter') or (K = 'subsection') or
     (K = 'subsubsection') then Result := kiHeading
  else if (K = 'type') or (K = 'typedef') or (K = 'alias') then Result := kiType
  else if (K = 'enum') then Result := kiEnum
  else if (K = 'variable') or (K = 'field') or (K = 'property') or
     (K = 'var') or (K = 'local') or (K = 'externvar') then Result := kiVariable
  else if (K = 'constant') or (K = 'const') or (K = 'enumerator') then Result := kiConstant
  else if (K = 'macro') or (K = 'define') then Result := kiMacro
  else Result := kiOther;
end;

function IsContainerKind(const Kind: string): Boolean;
begin
  Result := KindIcon(Kind) = kiClass;
end;

{ ---- the patterns parser ---- }

function IndentOf(const S: string): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 1 to Length(S) do
    case S[I] of
      ' ': Inc(Result);
      #9: Result := (Result div 8 + 1) * 8;
    else
      Break;
    end;
end;

function AddSym(var A: TSymbolArray; var N: Integer; const AName, AKind: string;
  ALine, AIndent, AParent: Integer): Integer;
begin
  if N >= Length(A) then SetLength(A, Max(64, N * 2));
  A[N].Name := AName;
  A[N].Kind := AKind;
  A[N].Line := ALine;
  A[N].EndLine := 0;
  A[N].Indent := AIndent;
  A[N].Parent := AParent;
  A[N].Scope := '';
  Result := N;
  Inc(N);
end;

function ScanPatterns(const Inp: TOutlineInput; Lines: TStrings): TSymbolArray;
var
  Res: array of TRegExpr;
  Stack: array of Integer;
  SP, N, I, J, P, D, Parent, G, K: Integer;
  S, T, Name, Kind, Prefix: string;
  Found, Headings, InFence: Boolean;
begin
  Result := nil;
  N := 0;
  Headings := False;
  InFence := False;
  SetLength(Res, Length(Inp.Symbols));
  for I := 0 to High(Res) do
  begin
    Res[I] := TRegExpr.Create(Inp.Symbols[I].Re);
    Res[I].ModifierM := False;
    if Inp.Symbols[I].Kind = 'heading' then Headings := True;
  end;
  SetLength(Stack, 64);
  SP := 0;
  try
    for I := 0 to Lines.Count - 1 do
    begin
      S := Lines[I];
      T := TrimLeft(S);
      if T = '' then Continue;
      // headings (Markdown): none in a ``` or ~~~ code block
      if Headings and ((Copy(T, 1, 3) = '```') or (Copy(T, 1, 3) = '~~~')) then
      begin
        InFence := not InFence;
        Continue;
      end;
      if InFence then Continue;
      if (Inp.LineComment <> '') and (Copy(T, 1, Length(Inp.LineComment)) = Inp.LineComment) then
        Continue;
      Found := False;
      for J := 0 to High(Res) do
      begin
        try
          if not Res[J].Exec(S) then Continue;
        except
          Continue;
        end;
        if (Res[J].SubExprMatchCount >= 1) and (Res[J].Match[1] <> '') then
          Name := Res[J].Match[1]
        else
          Name := Trim(Res[J].Match[0]);
        Kind := Inp.Symbols[J].Kind;
        D := IndentOf(S);
        Found := True;
        if Kind = 'heading' then
        begin
          // group 1 the #s (their number is the level), group 2 the title;
          // a heading is inside the nearest one above it of a lower level
          if Res[J].SubExprMatchCount >= 2 then
          begin
            D := Max(1, Length(Res[J].Match[1]));
            Name := Trim(Res[J].Match[2]);
          end
          else
            D := 1;
          while (SP > 0) and ((Result[Stack[SP - 1]].Kind <> 'heading') or
            (Result[Stack[SP - 1]].Indent >= D)) do Dec(SP);
          if SP > 0 then Parent := Stack[SP - 1] else Parent := -1;
          K := AddSym(Result, N, Name, Kind, I + 1, D, Parent);
          if SP >= Length(Stack) then SetLength(Stack, SP * 2);
          Stack[SP] := K;
          Inc(SP);
          Break;
        end;
        if Kind = 'section' then
        begin
          SP := 0;
          K := AddSym(Result, N, Name, Kind, I + 1, -1, -1);
          Stack[0] := K;
          SP := 1;
          Break;
        end;
        // close the symbols this one is not inside
        while (SP > 0) and (Result[Stack[SP - 1]].Kind <> 'section') and
          (Result[Stack[SP - 1]].Indent >= D) do Dec(SP);
        if SP > 0 then Parent := Stack[SP - 1] else Parent := -1;
        // TFoo.Bar: under a TFoo group
        if Inp.ScopeSep <> '' then
        begin
          P := LastDelimiter(Inp.ScopeSep, Name);
          if (P > 1) and (P < Length(Name)) and (Pos(Name[1], Inp.ScopeSep) = 0) then
          begin
            Prefix := Copy(Name, 1, P - 1);
            Name := Copy(Name, P + 1, MaxInt);
            // Foo::bar: drop the rest of a two-character separator
            while (Prefix <> '') and (Pos(Prefix[Length(Prefix)], Inp.ScopeSep) > 0) do
              SetLength(Prefix, Length(Prefix) - 1);
            G := -1;
            for K := N - 1 downto 0 do
              if (Result[K].Parent = Parent) and (Result[K].Kind = 'scope') and
                 (Result[K].Name = Prefix) then
              begin
                G := K;
                Break;
              end;
            if G < 0 then G := AddSym(Result, N, Prefix, 'scope', I + 1, D, Parent);
            Parent := G;
          end;
        end;
        if (Kind = 'function') and (Parent >= 0) and IsContainerKind(Result[Parent].Kind) then
          Kind := 'method';
        K := AddSym(Result, N, Name, Kind, I + 1, D, Parent);
        if SP >= Length(Stack) then SetLength(Stack, SP * 2);
        Stack[SP] := K;
        Inc(SP);
        Break;
      end;
      // any other line back at a symbol's indentation ends that symbol
      if not Found and not Inp.NestBySymbols then
      begin
        D := IndentOf(S);
        while (SP > 0) and (Result[Stack[SP - 1]].Kind <> 'section') and
          (Result[Stack[SP - 1]].Kind <> 'heading') and
          (Result[Stack[SP - 1]].Indent >= D) do Dec(SP);
      end;
    end;
  finally
    for I := 0 to High(Res) do Res[I].Free;
  end;
  SetLength(Result, N);
end;

{ ---- the ctags parser ---- }

var
  TempCounter: LongInt = 0;

procedure WriteText(const FN, Text: string);
var
  F: TFileStream;
begin
  F := TFileStream.Create(FN, fmCreate);
  try
    if Text <> '' then F.WriteBuffer(Text[1], Length(Text));
  finally
    F.Free;
  end;
end;

var
  CtagsChecked: string = #0;   // the program last checked
  CtagsOk: Boolean = False;

function CtagsExe: string;
var
  Outp: string;
begin
  Result := '';
  if OutlineCtags = '' then Exit;
  if FilenameIsAbsolute(OutlineCtags) then Result := OutlineCtags
  else Result := FindDefaultExecutablePath(OutlineCtags);
  if Result = '' then Exit;
  if CtagsChecked <> Result then
  begin
    CtagsChecked := Result;
    // universal ctags with JSON output, not exuberant ctags
    CtagsOk := RunCommand(Result, ['--list-features'], Outp, [poNoConsole]) and
      (Pos('json', Outp) > 0);
  end;
  if not CtagsOk then Result := '';
end;

function ScopeTail(const Scope: string): string;
var
  I: Integer;
begin
  Result := Scope;
  for I := Length(Scope) downto 1 do
    if Scope[I] in ['.', ':', '/', '\', '#'] then
      Exit(Copy(Scope, I + 1, MaxInt));
end;

procedure NestByExtent(var Result: TSymbolArray); forward;

function ScanCtags(const Inp: TOutlineInput; out Ok: Boolean): TSymbolArray;
var
  Exe, FN, Tmp, Outp, Line: string;
  Args: array of string;
  L: TStringList;
  J: TJSONData;
  O: TJSONObject;
  N, I: Integer;
begin
  Result := nil;
  Ok := False;
  Exe := Inp.CtagsExe;
  if Exe = '' then Exit;
  if (Inp.Ctags = '*') and (Inp.FileName = '') then Exit;
  Tmp := '';
  if Inp.FromFile then
    FN := Inp.FileName
  else
  begin
    // the text as it is now, under the same name so ctags picks the parser
    if Inp.FileName <> '' then FN := ExtractFileName(Inp.FileName) else FN := 'untitled';
    // in otb's working folder: ctags (a snap's, say) may have a /tmp of its own
    Tmp := IncludeTrailingPathDelimiter(WorkTempDir(Exe)) + 'outline-' +
      IntToStr(GetProcessID) + '-' + IntToStr(InterLockedIncrement(TempCounter));
    ForceDirectories(Tmp);
    FN := IncludeTrailingPathDelimiter(Tmp) + FN;
    WriteText(FN, Inp.Text);
  end;
  try
    // C / C++ prototypes too, so a class shows its members
    Args := ['--output-format=json', '--sort=no', '--fields=+neKZ',
      '--kinds-C=+p', '--kinds-C++=+p', '-o', '-'];
    if Inp.Ctags <> '*' then
    begin
      SetLength(Args, Length(Args) + 1);
      Args[High(Args)] := '--language-force=' + Inp.Ctags;
    end;
    SetLength(Args, Length(Args) + 1);
    Args[High(Args)] := FN;
    if not RunCommand(Exe, Args, Outp, [poNoConsole]) then Exit;
  finally
    if Tmp <> '' then
    begin
      DeleteFile(FN);
      RemoveDir(Tmp);
    end;
  end;
  Ok := True;
  L := TStringList.Create;
  try
    L.Text := Outp;
    N := 0;
    SetLength(Result, L.Count);
    for I := 0 to L.Count - 1 do
    begin
      Line := Trim(L[I]);
      if (Line = '') or (Line[1] <> '{') then Continue;
      try
        J := GetJSON(Line);
      except
        Continue;
      end;
      try
        if not (J is TJSONObject) then Continue;
        O := TJSONObject(J);
        if O.Get('_type', '') <> 'tag' then Continue;
        Result[N].Name := O.Get('name', '');
        Result[N].Kind := O.Get('kind', '');
        Result[N].Line := O.Get('line', 0);
        Result[N].EndLine := O.Get('end', 0);
        Result[N].Scope := O.Get('scope', '');
        Result[N].Parent := -1;
        Result[N].Indent := 0;
        if (Result[N].Name <> '') and (Result[N].Line > 0) then Inc(N);
      finally
        J.Free;
      end;
    end;
    SetLength(Result, N);
  finally
    L.Free;
  end;
  NestByExtent(Result);
end;

{ parents for symbols in line order: the innermost one whose lines hold
  each, or its scope }
procedure NestByExtent(var Result: TSymbolArray);
var
  Stack: array of Integer;
  N, I, K, SP, Parent: Integer;
begin
  N := Length(Result);
  SetLength(Stack, Max(1, N));
  SP := 0;
  for I := 0 to N - 1 do
  begin
    Parent := -1;
    while SP > 0 do
    begin
      K := Stack[SP - 1];
      if Result[K].EndLine > 0 then
      begin
        if Result[I].Line <= Result[K].EndLine then
        begin
          Parent := K;
          Break;
        end;
      end
      else if (Result[I].Scope <> '') and (ScopeTail(Result[I].Scope) = Result[K].Name) then
      begin
        Parent := K;
        Break;
      end;
      Dec(SP);
    end;
    // a method defined away from its class (Foo::bar): under Foo
    if (Parent < 0) and (Result[I].Scope <> '') then
      for K := I - 1 downto 0 do
        if (Result[K].Name = ScopeTail(Result[I].Scope)) and IsContainerKind(Result[K].Kind) then
        begin
          Parent := K;
          Break;
        end;
    Result[I].Parent := Parent;
    Stack[SP] := I;
    Inc(SP);
  end;
end;

{ ---- the tree-sitter parser ---- }

{ a qualified name's parts: TFoo.Bar -> TFoo, Bar; a::b::c -> a, b, c.
  Separators inside <>, () or [] (template arguments) do not split. }
function SplitQualified(const Name, Sep: string): TStringArray;
var
  I, Depth, Start, N: Integer;

  procedure Take(Stop: Integer);
  begin
    if Stop > Start then
    begin
      SetLength(Result, N + 1);
      Result[N] := Copy(Name, Start, Stop - Start);
      Inc(N);
    end;
  end;

begin
  Result := nil;
  N := 0;
  Depth := 0;
  Start := 1;
  for I := 1 to Length(Name) do
    case Name[I] of
      '<', '(', '[': Inc(Depth);
      '>', ')', ']': if Depth > 0 then Dec(Depth);
    else
      if (Depth = 0) and (Pos(Name[I], Sep) > 0) then
      begin
        Take(I);
        Start := I + 1;
      end;
    end;
  Take(Length(Name) + 1);
end;

{ a declaration that a definition merged into its container replaces: a
  routine on one line with nothing inside it (C++'s prototypes, Pascal's
  method headers) }
function IsDeclaration(const A: TSymbolArray; I: Integer; const HasKids: array of Boolean): Boolean;
begin
  Result := (KindIcon(A[I].Kind) in [kiFunction, kiMethod]) and not HasKids[I] and
    ((LowerCase(A[I].Kind) = 'prototype') or ((A[I].EndLine > 0) and (A[I].EndLine <= A[I].Line)));
end;

{ a "scope X" group beside a real container X (class, struct...) with the
  same parent goes into it: C++'s Point::len under class Point, a Go method
  under its type, a Pascal method body under a class declared in the same
  section. The definitions replace the container's declarations of the same
  name. The array stays in line order; a container may now come after some
  of its children (Go allows methods before their type). }
procedure MergeScopes(var A: TSymbolArray);
var
  Gone, HasKids: array of Boolean;
  Map: array of Integer;
  I, J, K, C, N: Integer;
  Changed: Boolean;
  R: TSymbolArray;
begin
  SetLength(Gone, Length(A));
  SetLength(HasKids, Length(A));
  repeat
    Changed := False;
    for I := 0 to High(A) do
    begin
      if Gone[I] or (A[I].Kind <> 'scope') then Continue;
      C := -1;
      for J := 0 to High(A) do
        if (J <> I) and not Gone[J] and (A[J].Parent = A[I].Parent) and
          (A[J].Kind <> 'scope') and IsContainerKind(A[J].Kind) and
          (A[J].Name = A[I].Name) then
        begin
          C := J;
          Break;
        end;
      if C < 0 then Continue;
      for J := 0 to High(A) do HasKids[J] := False;
      for J := 0 to High(A) do
        if not Gone[J] and (A[J].Parent >= 0) then HasKids[A[J].Parent] := True;
      // the container's declarations of what is defined here go
      for J := 0 to High(A) do
        if not Gone[J] and (A[J].Parent = C) and IsDeclaration(A, J, HasKids) then
          for K := 0 to High(A) do
            if not Gone[K] and (A[K].Parent = I) and (A[K].Name = A[J].Name) and
              (KindIcon(A[K].Kind) in [kiFunction, kiMethod]) then
            begin
              Gone[J] := True;
              Break;
            end;
      for J := 0 to High(A) do
        if A[J].Parent = I then A[J].Parent := C;
      Gone[I] := True;
      Changed := True;
    end;
  until not Changed;
  // drop what went, keeping the order
  SetLength(Map, Length(A));
  SetLength(R, Length(A));
  N := 0;
  for I := 0 to High(A) do
    if Gone[I] then Map[I] := -1
    else
    begin
      Map[I] := N;
      R[N] := A[I];
      Inc(N);
    end;
  if N = Length(A) then Exit;
  SetLength(R, N);
  for I := 0 to N - 1 do
    if R[I].Parent >= 0 then R[I].Parent := Map[R[I].Parent];
  A := R;
end;

{ TFoo.Bar (with a separator of the language) under a TFoo group, and
  a.b.c under a, then b }
procedure GroupQualified(var A: TSymbolArray; const Sep: string);
var
  R: TSymbolArray;
  Map: array of Integer;
  Parts: TStringArray;
  N, I, J, K, P, G: Integer;
begin
  if Sep = '' then Exit;
  R := nil;
  SetLength(Map, Length(A));
  N := 0;
  for I := 0 to High(A) do
  begin
    if A[I].Parent >= 0 then P := Map[A[I].Parent] else P := -1;
    if (A[I].Name <> '') and (Pos(A[I].Name[1], Sep) = 0) then
      Parts := SplitQualified(A[I].Name, Sep)
    else
      Parts := nil;
    if Length(Parts) > 1 then
    begin
      for J := 0 to High(Parts) - 1 do
      begin
        // Wrap<T>::go goes with struct Wrap
        K := Pos('<', Parts[J]);
        if K > 1 then SetLength(Parts[J], K - 1);
        G := -1;
        for K := N - 1 downto 0 do
          if (R[K].Parent = P) and (R[K].Kind = 'scope') and (R[K].Name = Parts[J]) then
          begin
            G := K;
            Break;
          end;
        if G < 0 then
        begin
          G := N;
          if N >= Length(R) then SetLength(R, N * 2 + 16);
          R[N] := Default(TSymbol);
          R[N].Name := Parts[J];
          R[N].Kind := 'scope';
          R[N].Line := A[I].Line;
          R[N].Parent := P;
          Inc(N);
        end;
        P := G;
      end;
      A[I].Name := Parts[High(Parts)];
      if (A[I].Kind = 'function') then A[I].Kind := 'method';
    end;
    if N >= Length(R) then SetLength(R, N * 2 + 16);
    R[N] := A[I];
    R[N].Parent := P;
    Map[I] := N;
    Inc(N);
  end;
  SetLength(R, N);
  A := R;
  MergeScopes(A);
end;

function ScanTreeSitter(const Inp: TOutlineInput; out Ok: Boolean): TSymbolArray;
var
  Text: string;
  D: TTSDefArray;
  T: TTSDef;
  Stack: array of Integer;
  I, J, N, SP, P: Integer;
  F: TFileStream;
begin
  Result := nil;
  Ok := False;
  if Inp.FromFile then
  begin
    F := TFileStream.Create(Inp.FileName, fmOpenRead or fmShareDenyNone);
    try
      SetLength(Text, F.Size);
      if F.Size > 0 then F.ReadBuffer(Text[1], F.Size);
    finally
      F.Free;
    end;
  end
  else
    Text := Inp.Text;
  if Inp.TSNested or Inp.TSNoDirectives then
  begin
    UniqueString(Text);
    BlankNestedBraces(Text, Inp.TSNoDirectives);
  end;
  D := TSOutline(Inp.TSLang, Inp.TSQuery, Text);
  Ok := True;
  // document order, outer before inner
  for I := 1 to High(D) do
  begin
    T := D[I];
    J := I - 1;
    // (one node found by two patterns: the earlier, more specific, first)
    while (J >= 0) and ((D[J].StartByte > T.StartByte) or
      ((D[J].StartByte = T.StartByte) and (D[J].EndByte < T.EndByte)) or
      ((D[J].StartByte = T.StartByte) and (D[J].EndByte = T.EndByte) and
       (D[J].Pattern > T.Pattern))) do
    begin
      D[J + 1] := D[J];
      Dec(J);
    end;
    D[J + 1] := T;
  end;
  SetLength(Result, Length(D));
  SetLength(Stack, Length(D) + 1);
  N := 0;
  SP := 0;
  for I := 0 to High(D) do
  begin
    // the same node twice (two patterns): keep the first
    if (N > 0) and (I > 0) and (D[I].StartByte = D[I - 1].StartByte) and
      (D[I].EndByte = D[I - 1].EndByte) then Continue;
    // inside the symbols whose extents hold it
    while (SP > 0) and not ((D[I].StartByte >= D[Stack[SP - 1]].StartByte) and
      (D[I].EndByte <= D[Stack[SP - 1]].EndByte)) do Dec(SP);
    if SP > 0 then P := Stack[SP - 1] else P := -1;
    Result[N] := Default(TSymbol);
    Result[N].Name := D[I].Name;
    // a Go method's receiver type: Point + Len -> Point:Len, grouped below
    if (D[I].Scope <> '') and (Inp.ScopeSep <> '') then
      Result[N].Name := D[I].Scope + Inp.ScopeSep[1] + D[I].Name;
    Result[N].Kind := D[I].Kind;
    Result[N].Line := D[I].StartRow + 1;
    Result[N].EndLine := D[I].EndRow + 1;
    Result[N].Parent := P;   // an index into Result: D and Result move together
    if (Result[N].Kind = 'function') and (P >= 0) and IsContainerKind(Result[P].Kind) then
      Result[N].Kind := 'method';
    Stack[SP] := N;
    Inc(SP);
    // the stack holds Result indexes, so compare with their D extents
    D[N] := D[I];
    Inc(N);
  end;
  SetLength(Result, N);
  GroupQualified(Result, Inp.ScopeSep);
end;

var
  Reported: TStringList = nil;

{ where the runtime may be: beside the binary (its real place, then the path
  it was run as), and ../lib/otb from there }
procedure SetTSSearchDirs;

  procedure Add(const Exe: string);
  var
    D: string;
  begin
    if Exe = '' then Exit;
    D := ExtractFileDir(ExpandFileName(Exe));
    if TSSearchDirs.IndexOf(D) < 0 then TSSearchDirs.Add(D);
    D := ExpandFileName(D + PathDelim + '..' + PathDelim + 'lib' + PathDelim + 'otb');
    if TSSearchDirs.IndexOf(D) < 0 then TSSearchDirs.Add(D);
  end;

begin
  if TSSearchDirs.Count > 0 then Exit;
  Add(RealExe);
  Add(ParamStr(0));
  Add(InvokedAs);
end;

{ a tree-sitter problem goes to the Errors tab once (the runtime missing is
  not a problem: the other parsers take over) }
procedure ReportOnce(const Err: string);
begin
  if (Err = '') or (Pos('runtime not found', Err) > 0) or
     (Pos('no grammar library', Err) > 0) then Exit;
  if Reported = nil then
  begin
    Reported := TStringList.Create;
    Reported.Sorted := True;
  end;
  if Reported.IndexOf(Err) >= 0 then Exit;
  Reported.Add(Err);
  if MessagePane <> nil then MessagePane.Add(mtErrors, 'outline: ' + Err);
end;

{ the tag source for the files view: the nearest above the file, else the
  project root's }
function ProjectIndexFile(const FileName: string): string;
var
  A: TStringArray;
  Root: string;
begin
  Result := '';
  if FileName <> '' then
  begin
    A := TagFilesAbove(FileName);
    if Length(A) > 0 then Exit(A[0]);
  end;
  if ProjectPane <> nil then Root := ProjectPane.Root else Root := context.SessionDir;
  if Root <> '' then Result := TagSourceIn(Root);
end;

function MakeInput(B: TBuffer; out Inp: TOutlineInput): Boolean;
var
  Lang: TLanguage;
  Err: string;
begin
  Inp := Default(TOutlineInput);
  Result := False;
  if B = nil then Exit;
  Inp.FileName := B.FileName;
  if OutlineFiles then Inp.IndexFile := ProjectIndexFile(B.FileName);
  if OutlineTags then Inp.TagFiles := TagFilesAbove(B.FileName);
  Result := Length(Inp.TagFiles) > 0;
  Inp.NoText := B.IsLarge;
  if Inp.NoText then Exit;
  Lang := B.Language;
  if (Lang = nil) and not Result then Exit;
  Inp.FromFile := (B.FileName <> '') and not B.Modified and
    (B.Encoding = teUTF8) and FileExists(B.FileName);
  if not Inp.FromFile then Inp.Text := B.Master.Lines.Text;
  if Lang = nil then Exit;
  Inp.Ctags := Lang.Ctags;
  if Lang.Ctags <> '' then Inp.CtagsExe := CtagsExe;
  Inp.Symbols := Copy(Lang.Symbols);
  Inp.ScopeSep := Lang.ScopeSep;
  Inp.LineComment := Lang.LineComment;
  Inp.NestBySymbols := Lang.NestBySymbols;
  if OutlineTreeSitter and (Lang.TSGrammar <> '') then
  begin
    SetTSSearchDirs;
    // loaded and compiled once, here on the main thread
    Inp.TSLang := TSLoadLanguage(Lang.TSGrammar, Lang.TSEntry, Err);
    if Inp.TSLang <> nil then Inp.TSQuery := TSCompileQuery(Inp.TSLang, Lang.TSQuery, Err);
    Inp.TSNested := Lang.TSNestedComments;
    Inp.TSNoDirectives := Lang.TSBlankDirectives;
    if Inp.TSQuery = nil then
    begin
      Inp.TSLang := nil;
      ReportOnce(Lang.Id + ': ' + Err);
    end;
  end;
  Result := Result or (Inp.TSQuery <> nil) or (Inp.CtagsExe <> '') or (Length(Inp.Symbols) > 0);
end;

{ the symbols the language's own parser finds }
function ParseLive(const Inp: TOutlineInput; out Source: string): TSymbolArray;
var
  Ok: Boolean;
  Lines: TStringList;
begin
  Result := nil;
  Source := '';
  if Inp.TSQuery <> nil then
  begin
    Result := ScanTreeSitter(Inp, Ok);
    if Ok then
    begin
      Source := 'tree-sitter';
      Exit;
    end;
  end;
  if Inp.CtagsExe <> '' then
  begin
    Result := ScanCtags(Inp, Ok);
    if Ok and ((Length(Result) > 0) or (Length(Inp.Symbols) = 0)) then
    begin
      Source := 'ctags';
      Exit;
    end;
  end;
  if Length(Inp.Symbols) > 0 then
  begin
    Lines := TStringList.Create;
    try
      if Inp.FromFile then Lines.LoadFromFile(Inp.FileName) else Lines.Text := Inp.Text;
      Result := ScanPatterns(Inp, Lines);
    finally
      Lines.Free;
    end;
    Source := 'patterns';
  end;
end;

{ the name two parsers' symbols are compared by }
function PlainName(const S: string): string;
begin
  Result := TagTail(S);
end;

{ stable: equal lines keep their order }
procedure SortByLine(var A: TSymbolArray);
var
  T: TSymbolArray;

  procedure Sort(Lo, Hi: Integer);
  var
    Mid, I, J, K: Integer;
  begin
    if Lo >= Hi then Exit;
    Mid := (Lo + Hi) div 2;
    Sort(Lo, Mid);
    Sort(Mid + 1, Hi);
    if A[Mid].Line <= A[Mid + 1].Line then Exit;
    for K := Lo to Hi do T[K] := A[K];
    I := Lo;
    J := Mid + 1;
    for K := Lo to Hi do
      if (J > Hi) or ((I <= Mid) and (T[I].Line <= T[J].Line)) then
      begin
        A[K] := T[I];
        Inc(I);
      end
      else
      begin
        A[K] := T[J];
        Inc(J);
      end;
  end;

begin
  SetLength(T, Length(A));
  Sort(0, High(A));
end;

{ adds the tags of Inp's file that A (in line order) does not have }
function AddTagSymbols(var A: TSymbolArray; const Inp: TOutlineInput): Boolean;
type
  TDict = specialize TDictionary<string, Integer>;
var
  Ix: ITagIndex;
  T: TTagEntries;
  New, R: TSymbolArray;
  IsNew: array of Boolean;
  Map, Same, Stack: array of Integer;
  Names, Containers: TDict;
  Lines: TStringList;
  Res: TTagResolver;
  FN, K: string;
  I, J, N, L, P, SP: Integer;
  Found, Dup: Boolean;
  S: TSymbol;
begin
  Result := False;
  T := nil;
  FN := ExpandFileName(Inp.FileName);
  for I := 0 to High(Inp.TagFiles) do
  begin
    Ix := LoadTagIndex(Inp.TagFiles[I]);
    if (Ix = nil) or not Ix.HasFile(FN) then Continue;
    T := Ix.EntriesOf(FN);
    Break;
  end;
  if T = nil then Exit;

  // A by name: Names has the last one, Same the one before it
  Names := TDict.Create;
  Containers := TDict.Create;
  Lines := TStringList.Create;
  Res := nil;
  try
    if not Inp.NoText then
    begin
      if Inp.FromFile then Lines.LoadFromFile(Inp.FileName) else Lines.Text := Inp.Text;
      Res := TTagResolver.Create(Lines);
    end;
    SetLength(Same, Length(A) + Length(T));
    for I := 0 to High(A) do
    begin
      K := PlainName(A[I].Name);
      if not Names.TryGetValue(K, Same[I]) then Same[I] := -1;
      Names.AddOrSetValue(K, I);
    end;
    SetLength(New, Length(T));
    N := 0;
    for I := 0 to High(T) do
    begin
      if (T[I].Kind = 'file') or (T[I].Kind = 'F') or (T[I].Name = '') then Continue;
      S := Default(TSymbol);
      S.Name := T[I].Name;
      S.Kind := T[I].Kind;
      S.Scope := T[I].Scope;
      S.Parent := -1;
      S.Line := T[I].Line;
      if Res <> nil then
      begin
        S.Line := Res.Resolve(T[I], Found);
        if not Found then Continue;   // that line is gone
      end;
      if S.Line <= 0 then Continue;
      if (T[I].EndLine > 0) and (T[I].Line > 0) then
        S.EndLine := T[I].EndLine + S.Line - T[I].Line;
      // the parser has it, perhaps with its first line a little earlier
      K := PlainName(S.Name);
      Dup := False;
      if not Names.TryGetValue(K, J) then J := -1;
      while (J >= 0) and not Dup do
      begin
        if J > High(A) then
          Dup := New[J - Length(A)].Line = S.Line
        else
          Dup := (A[J].Line = S.Line) or (S.Kind = 'prototype') or
            ((Abs(A[J].Line - S.Line) <= 3) and
             (IsContainerKind(A[J].Kind) = IsContainerKind(S.Kind)));
        // a "scope TFoo" group stands for qualified names, not for a symbol
        if Dup and (J <= High(A)) and (A[J].Kind = 'scope') and
          (A[J].Line <> S.Line) then Dup := False;
        J := Same[J];
      end;
      if Dup then Continue;
      New[N] := S;
      if not Names.TryGetValue(K, Same[Length(A) + N]) then Same[Length(A) + N] := -1;
      Names.AddOrSetValue(K, Length(A) + N);
      Inc(N);
    end;
    SetLength(New, N);
    if N = 0 then Exit;
    SortByLine(New);

    // both in line order
    SetLength(R, Length(A) + N);
    SetLength(IsNew, Length(R));
    SetLength(Map, Length(A));
    I := 0;
    J := 0;
    for L := 0 to High(R) do
      if (J > High(New)) or ((I <= High(A)) and (A[I].Line <= New[J].Line)) then
      begin
        R[L] := A[I];
        Map[I] := L;
        Inc(I);
      end
      else
      begin
        R[L] := New[J];
        IsNew[L] := True;
        Inc(J);
      end;
    for L := 0 to High(R) do
      if not IsNew[L] and (R[L].Parent >= 0) then R[L].Parent := Map[R[L].Parent];

    // a new one goes inside the symbol whose lines hold it, else its scope's
    for L := High(R) downto 0 do
      if not IsNew[L] and (IsContainerKind(R[L].Kind) or (R[L].Kind = 'scope')) then
        Containers.AddOrSetValue(PlainName(R[L].Name), L);
    SetLength(Stack, Length(R));
    SP := 0;
    for L := 0 to High(R) do
    begin
      while (SP > 0) and (R[Stack[SP - 1]].EndLine < R[L].Line) do Dec(SP);
      if IsNew[L] then
      begin
        P := SP - 1;
        while (P >= 0) and (R[Stack[P]].Line = R[L].Line) and
          not IsContainerKind(R[Stack[P]].Kind) do Dec(P);
        if P >= 0 then R[L].Parent := Stack[P]
        else if (R[L].Scope <> '') and
          Containers.TryGetValue(PlainName(R[L].Scope), J) and (J <> L) then
          R[L].Parent := J;
        // a parent that came from tags has to be above it
        Containers.AddOrSetValue(PlainName(R[L].Name), L);
      end;
      if R[L].EndLine >= R[L].Line then
      begin
        Stack[SP] := L;
        Inc(SP);
      end;
    end;
    A := R;
    Result := True;
  finally
    Res.Free;
    Lines.Free;
    Names.Free;
    Containers.Free;
  end;
end;

{ runs in any thread: touches nothing but Inp (and the shared tag indexes) }
function ParseOutline(const Inp: TOutlineInput; out Source: string): TSymbolArray;
begin
  Result := nil;
  Source := '';
  if not Inp.NoText then Result := ParseLive(Inp, Source);
  if Length(Inp.TagFiles) = 0 then Exit;
  if AddTagSymbols(Result, Inp) then
    if Length(Result) = 0 then Exit
    else if Source = '' then Source := 'tags'
    else Source := Source + '+tags';
end;

function BuildOutline(B: TBuffer; out Source: string): TSymbolArray;
var
  Inp: TOutlineInput;
begin
  Source := '';
  if MakeInput(B, Inp) then Result := ParseOutline(Inp, Source) else Result := nil;
end;

function SyntaxTree(B: TBuffer; out Err: string): string;
var
  Lang: TLanguage;
  TL: Pointer;
  Text: string;
begin
  Result := '';
  Err := '';
  if B = nil then Exit;
  Lang := B.Language;
  if (Lang = nil) or (Lang.TSGrammar = '') then
  begin
    Err := 'no tree-sitter grammar for this buffer''s language';
    Exit;
  end;
  SetTSSearchDirs;
  TL := TSLoadLanguage(Lang.TSGrammar, Lang.TSEntry, Err);
  if TL <> nil then
  begin
    Text := B.Master.Lines.Text;
    if Lang.TSNestedComments or Lang.TSBlankDirectives then
      BlankNestedBraces(Text, Lang.TSBlankDirectives);
    Result := TSTreeString(TL, Text);
  end;
end;

{ ---- the worker ---- }

type
  TOutlineWorker = class(TThread)
  private
    FInp: TOutlineInput;
  protected
    procedure Execute; override;
  public
    constructor Start(const AInp: TOutlineInput);
  end;

var
  { the finished parse, waiting for the view's timer to take it }
  ResultLock: TRTLCriticalSection;
  ResultReady: Boolean = False;
  ResultGen: Integer = 0;
  ResultSyms: TSymbolArray = nil;
  ResultSource: string = '';
  ResultIndex: ITagIndex = nil;
  { workers running (they free themselves): waited for at exit, so none is
    still in the tag index's cache when its unit is finalized }
  Workers: LongInt = 0;

constructor TOutlineWorker.Start(const AInp: TOutlineInput);
begin
  FInp := AInp;
  FreeOnTerminate := True;
  InterLockedIncrement(Workers);
  inherited Create(False);
end;

procedure TOutlineWorker.Execute;
var
  S: TSymbolArray;
  Src: string;
  Ix: ITagIndex;
begin
  try
  try
    S := ParseOutline(FInp, Src);
  except
    S := nil;
    Src := '';
  end;
  Ix := nil;
  // the project's index (read here: a big one takes a while the first time)
  if FInp.IndexFile <> '' then
  try
    Ix := LoadTagIndex(FInp.IndexFile);
  except
    Ix := nil;
  end;
  EnterCriticalSection(ResultLock);
  try
    ResultSyms := S;
    ResultSource := Src;
    ResultIndex := Ix;
    ResultGen := FInp.Gen;
    ResultReady := True;
  finally
    LeaveCriticalSection(ResultLock);
  end;
  finally
    InterLockedDecrement(Workers);
  end;
end;

{ waits (at most MaxMs) for the running workers to finish }
procedure WaitForWorkers(MaxMs: Integer);
var
  Until_: QWord;
begin
  Until_ := GetTickCount64 + QWord(MaxMs);
  while (Workers > 0) and (GetTickCount64 < Until_) do Sleep(10);
end;

{ ---- the view ---- }

procedure CmdOutlineGoto; forward;

const
  { Node.Data: a live symbol's index; TagBase + an FTagNodes index; FileBase
    + an FFiles index; DummyData on a closed file's placeholder child }
  TagBase = $20000000;
  FileBase = $40000000;
  DummyData = $3FFFFFFF;
  { the most symbols a search shows in the tree }
  MaxFound = 5000;

function OutlineModeName(M: TOutlineMode): string;
begin
  if M = omList then Result := 'list' else Result := 'tree';
end;

constructor TOutlineView.CreateView(AOwner: TComponent; AParent: TWinControl);
var
  C: TListColumn;
begin
  inherited Create(AOwner);
  BevelOuter := bvNone;
  Caption := '';
  FOpenHeight := DefaultHeight;
  FClosedPaths := TStringList.Create;
  FClosedPaths.Sorted := True;
  FClosedPaths.Duplicates := dupIgnore;
  FOpenFiles := TStringList.Create;
  FOpenFiles.Sorted := True;
  FOpenFiles.Duplicates := dupIgnore;
  FFiles := TStringList.Create;
  FActive := -1;
  Align := alBottom;
  Height := FOpenHeight;
  Top := AParent.ClientHeight - Height;
  Parent := AParent;

  FHeader := TPanel.Create(Self);
  FHeader.Parent := Self;
  FHeader.Align := alTop;
  FHeader.Height := HeaderHeight;
  FHeader.BevelOuter := bvNone;
  FHeader.Caption := '';

  FBtnToggle := TSpeedButton.Create(Self);
  FBtnToggle.Parent := FHeader;
  FBtnToggle.Align := alRight;
  FBtnToggle.Width := 24;
  FBtnToggle.Left := 1000;   // the rightmost
  FBtnToggle.Flat := True;
  FBtnToggle.ShowHint := True;
  FBtnToggle.OnClick := @ToggleClick;

  FBtnMode := TSpeedButton.Create(Self);
  FBtnMode.Parent := FHeader;
  FBtnMode.Align := alRight;
  FBtnMode.Left := 0;
  FBtnMode.Width := 40;
  FBtnMode.Flat := True;
  FBtnMode.ShowHint := True;
  FBtnMode.OnClick := @ModeClick;

  FTitle := TLabel.Create(Self);
  FTitle.Parent := FHeader;
  FTitle.Align := alClient;
  FTitle.Layout := tlCenter;
  FTitle.BorderSpacing.Left := 6;
  FTitle.Font.Style := [fsBold];
  FTitle.Caption := 'Outline';
  FTitle.ShowHint := True;

  FFilter := TEdit.Create(Self);
  FFilter.Parent := Self;
  FFilter.Align := alTop;
  FFilter.Top := FHeader.Top + FHeader.Height + 1;
  FFilter.BorderSpacing.Around := 2;
  FFilter.TextHint := 'Search symbols';
  FFilter.ShowHint := True;
  FFilter.Hint := 'Every word must be in the symbol''s (or its file''s) name. ' +
    'Down goes to the results, Esc clears.';
  FFilter.OnChange := @FilterChange;
  FFilter.OnKeyDown := @FilterKeyDown;

  FImages := TImageList.Create(Self);
  MakeImages;

  FTree := TTreeView.Create(Self);
  FTree.Parent := Self;
  FTree.Align := alClient;
  FTree.ReadOnly := True;
  FTree.RowSelect := True;
  FTree.ShowRoot := True;
  FTree.HideSelection := False;
  FTree.ToolTips := True;
  FTree.BorderStyle := bsNone;
  FTree.ScrollBars := ssAutoVertical;   // a horizontal bar hides the row scrolled to
  FTree.Images := FImages;
  FTree.OnClick := @TreeClick;
  FTree.OnDblClick := @TreeDblClick;
  FTree.OnKeyDown := @TreeKeyDown;
  FTree.OnCollapsed := @TreeCollapsed;
  FTree.OnExpanded := @TreeExpanded;
  FTree.OnExpanding := @TreeExpanding;
  FTree.OnAdvancedCustomDrawItem := @TreeDrawItem;
  // right-click: the order of the symbols
  FMenu := TPopupMenu.Create(Self);
  FMenu.OnPopup := @MenuPopup;
  FMenuByName := TMenuItem.Create(FMenu);
  FMenuByName.Caption := 'Sort by &Name';
  FMenuByName.RadioItem := True;
  FMenuByName.GroupIndex := 1;
  FMenuByName.OnClick := @SortNameClick;
  FMenu.Items.Add(FMenuByName);
  FMenuByLine := TMenuItem.Create(FMenu);
  FMenuByLine.Caption := 'Sort by &Position in File';
  FMenuByLine.RadioItem := True;
  FMenuByLine.GroupIndex := 1;
  FMenuByLine.OnClick := @SortLineClick;
  FMenu.Items.Add(FMenuByLine);
  FTree.PopupMenu := FMenu;
  UpdateLook;

  FList := TListView.Create(Self);
  FList.Parent := Self;
  FList.Align := alClient;
  FList.Visible := False;
  FList.ViewStyle := vsReport;
  FList.OwnerData := True;
  FList.ReadOnly := True;
  FList.RowSelect := True;
  FList.HideSelection := False;
  FList.BorderStyle := bsNone;
  C := FList.Columns.Add;
  C.Caption := 'Symbol';
  C := FList.Columns.Add;
  C.Caption := 'File';
  FList.OnData := @ListData;
  FList.OnClick := @ListClick;
  FList.OnDblClick := @ListDblClick;
  FList.OnKeyDown := @ListKeyDown;
  FList.OnResize := @ListResize;
  FList.OnCustomDrawItem := @ListDrawItem;

  FSplitter := TSplitter.Create(AOwner);
  FSplitter.Align := alBottom;
  FSplitter.Height := 4;
  FSplitter.Top := Top - FSplitter.Height;
  FSplitter.Parent := AParent;
  FSplitter.MinSize := MinHeight;
  FSplitter.ResizeStyle := rsUpdate;
  FSplitter.OnMoved := @SplitterMoved;

  FTimer := TTimer.Create(Self);
  FTimer.Interval := 400;
  FTimer.OnTimer := @Tick;
  FTimer.Enabled := True;

  FBufId := -1;
  FCaretLine := -1;
  UpdateModeLook;
  FCollapsed := True;   // SetCollapsed(False) below acts
  SetCollapsed(False);
end;

destructor TOutlineView.Destroy;
begin
  if OutlineView = Self then OutlineView := nil;
  FClosedPaths.Free;
  FOpenFiles.Free;
  FFiles.Free;
  inherited Destroy;
end;

function TOutlineView.HeaderHeight: Integer;
begin
  Result := 24;
end;

procedure TOutlineView.MakeImages;
var
  K: TKindIcon;
  Bmp: TBitmap;
  Sz: TSize;
begin
  FImages.Width := 16;
  FImages.Height := 16;
  for K := Low(TKindIcon) to High(TKindIcon) do
  begin
    Bmp := TBitmap.Create;
    try
      Bmp.SetSize(16, 16);
      Bmp.Canvas.Brush.Color := clFuchsia;
      Bmp.Canvas.FillRect(0, 0, 16, 16);
      Bmp.Canvas.Brush.Color := IconColors[K];
      Bmp.Canvas.Pen.Color := IconColors[K];
      if K = kiFile then
        Bmp.Canvas.Rectangle(3, 1, 13, 15)   // a page
      else
        Bmp.Canvas.RoundRect(1, 1, 15, 15, 5, 5);
      Bmp.Canvas.Font.Color := clWhite;
      Bmp.Canvas.Font.Style := [fsBold];
      Bmp.Canvas.Font.Size := 8;
      Bmp.Canvas.Brush.Style := bsClear;
      Sz := Bmp.Canvas.TextExtent(IconLetters[K]);
      Bmp.Canvas.TextOut((16 - Sz.cx) div 2, (16 - Sz.cy) div 2, IconLetters[K]);
      FImages.AddMasked(Bmp, clFuchsia);
    finally
      Bmp.Free;
    end;
  end;
end;

procedure TOutlineView.SetBottomHeight(H: Integer);
begin
  if Parent <> nil then Parent.DisableAlign;
  try
    SetBounds(Left, Top + Height - H, Width, H);
    FSplitter.Top := Top - FSplitter.Height;
  finally
    if Parent <> nil then Parent.EnableAlign;
  end;
end;

procedure TOutlineView.SetCollapsed(AValue: Boolean);
begin
  if FCollapsed = AValue then Exit;
  FCollapsed := AValue;
  if FCollapsed then
  begin
    if Height > HeaderHeight then FOpenHeight := Height;
    if FTree.Focused or FList.Focused or FFilter.Focused then MainForm.FocusActive;
    FTree.Visible := False;
    FList.Visible := False;
    FFilter.Visible := False;
    FSplitter.Visible := False;
    SetBottomHeight(HeaderHeight);
    FBtnToggle.Caption := #$E2#$96#$B4;   // ▴
    FBtnToggle.Hint := 'Open the outline';
  end
  else
  begin
    SetBottomHeight(FOpenHeight);
    FFilter.Visible := True;
    FTree.Visible := FMode = omTree;
    FList.Visible := FMode = omList;
    FSplitter.Visible := Visible;
    FSplitter.Top := Top - FSplitter.Height;
    FBtnToggle.Caption := #$E2#$96#$BE;   // ▾
    FBtnToggle.Hint := 'Collapse the outline';
    FDirty := True;
    Tick(nil);
  end;
  SaveState;
end;

procedure TOutlineView.SetOpenHeight(AValue: Integer);
begin
  FOpenHeight := Max(MinHeight, AValue);
  if not FCollapsed then SetBottomHeight(FOpenHeight);
  SaveState;
end;

procedure TOutlineView.PaneShown(AShown: Boolean);
begin
  Visible := AShown;
  FSplitter.Visible := AShown and not FCollapsed;
  if AShown then
  begin
    FSplitter.Top := Top - FSplitter.Height;
    FDirty := True;
  end;
end;

function TOutlineView.NodeKey(N: TTreeNode): string;
var
  D: PtrInt;
begin
  Result := '';
  while N <> nil do
  begin
    D := NodeValue(N);
    // a file by its path (two files may have one name)
    if (D >= FileBase) and (D - FileBase < FFiles.Count) then
      Result := FFiles[D - FileBase] + #1 + Result
    else
      Result := N.Text + #1 + Result;
    N := N.Parent;
  end;
end;

{ A between colours B and C: Part of 256 from B }
function MixColor(B, C: TColor; Part: Integer): TColor;
var
  X, Y: LongInt;
begin
  X := ColorToRGB(B);
  Y := ColorToRGB(C);
  Result := RGBToColor(
    (Red(X) * Part + Red(Y) * (256 - Part)) div 256,
    (Green(X) * Part + Green(Y) * (256 - Part)) div 256,
    (Blue(X) * Part + Blue(Y) * (256 - Part)) div 256);
end;

{ the colour of what is not in the active file: clearly lighter }
function OtherColor: TColor;
begin
  Result := MixColor(clWindowText, clWindow, 120);
end;

{ levels that stand apart: a wider indent and solid guide lines in a colour
  between the text and the background, so they show in dark themes too.
  From the system colours each time (cheap: unchanged values do nothing). }
procedure TOutlineView.UpdateLook;
begin
  FTree.Indent := FTree.Scale96ToFont(20);
  FTree.ShowLines := True;
  FTree.TreeLinePenStyle := psSolid;
  FTree.TreeLineColor := MixColor(clWindowText, clWindow, 90);
end;

{ the project's files view is on: there is an index and the option allows it }
function TOutlineView.Multi: Boolean;
begin
  Result := OutlineFiles and (FIndex <> nil);
end;

function TOutlineView.RelPath(const FN: string): string;
begin
  Result := FN;
  if (FIndexDir <> '') and (Copy(FN, 1, Length(FIndexDir)) = FIndexDir) then
    Delete(Result, 1, Length(FIndexDir));
end;

function TOutlineView.FileText(F: Integer): string;
begin
  if (F < 0) or (F >= FFiles.Count) then Exit('');
  Result := ExtractFileName(FFiles[F]);
  if Result = '' then Result := FFiles[F];
end;

{ a node of the active file (or the file node itself) }
function TOutlineView.NodeIsActive(N: TTreeNode): Boolean;
var
  D: PtrInt;
begin
  D := NodeValue(N);
  if D >= FileBase then Result := D - FileBase = FActive
  else if D >= TagBase then
    Result := (D - TagBase <= High(FTagNodes)) and (FTagNodes[D - TagBase].F = FActive)
  else Result := True;
end;

{ the active file's nodes in the normal colour, the others lighter; after
  each name, its line (a file: its directory) in a muted colour }
procedure TOutlineView.TreeDrawItem(Sender: TCustomTreeView; Node: TTreeNode;
  State: TCustomDrawState; Stage: TCustomDrawStage; var PaintImages,
  DefaultDraw: Boolean);
var
  R: TRect;
  D: PtrInt;
  C: TCanvas;
  Txt: string;
  Active: Boolean;
begin
  DefaultDraw := True;
  if not Multi then Active := True else Active := NodeIsActive(Node);
  if Stage = cdPrePaint then
  begin
    if not Active and not Node.Selected then
      Sender.Canvas.Font.Color := OtherColor;
    Exit;
  end;
  if Stage <> cdPostPaint then Exit;
  D := NodeValue(Node);
  Txt := '';
  if D >= FileBase then
  begin
    if D - FileBase < FFiles.Count then
      Txt := ExtractFilePath(RelPath(FFiles[D - FileBase]));
  end
  else if D >= TagBase then
  begin
    if (D < DummyData) and (D - TagBase <= High(FTagNodes)) and (FTagNodes[D - TagBase].E.Line > 0) then
      Txt := IntToStr(FTagNodes[D - TagBase].E.Line);
  end
  else if (D >= 0) and (D <= High(FSyms)) and (FSyms[D].Line > 0) then
    Txt := IntToStr(FSyms[D].Line);
  if Txt = '' then Exit;
  R := Node.DisplayRect(True);
  C := Sender.Canvas;
  C.Font.Assign(FTree.Font);
  if Node.Selected then
    C.Font.Color := MixColor(clHighlightText, clHighlight, 170)
  else if Active then
    C.Font.Color := MixColor(clWindowText, clWindow, 110)
  else
    C.Font.Color := MixColor(clWindowText, clWindow, 70);
  C.Brush.Style := bsClear;
  C.TextOut(R.Right + C.TextWidth(' '),
    R.Top + (R.Bottom - R.Top - C.TextHeight(Txt)) div 2, Txt);
  C.Brush.Style := bsSolid;
end;

{ ---- the project's files ---- }

procedure TOutlineView.SetIndex(const Ix: ITagIndex);
var
  Key: string;
begin
  if FBuf <> nil then
  begin
    if FBuf.FileName <> '' then Key := ExpandFileName(FBuf.FileName)
    else Key := FBuf.DisplayName;
  end
  else
    Key := '';
  if (Pointer(Ix) = Pointer(FIndex)) and (Key = FActiveKey) and (FFiles.Count > 0) then Exit;
  FIndex := Ix;
  FActiveKey := Key;
  BuildFiles;
end;

{ the index's files and the active one, by file name }
procedure TOutlineView.BuildFiles;
var
  L: TStringList;
  I, J, N: Integer;
  T: TStringList;
  Found: Boolean;
begin
  FFiles.Clear;
  FFids := nil;
  FIdToFile := nil;
  FActive := -1;
  FTagRows := nil;
  FTagRowsOf := nil;
  FIndexDir := '';
  if FIndex = nil then
  begin
    if FActiveKey <> '' then
    begin
      FFiles.Add(FActiveKey);
      SetLength(FFids, 1);
      FFids[0] := -1;
      FActive := 0;
    end;
    Exit;
  end;
  L := TStringList.Create;
  T := TStringList.Create;
  try
    FIndex.ListFiles(L);
    if FBuf <> nil then FIndexDir := ProjectIndexFile(FBuf.FileName);
    if FIndexDir <> '' then
      FIndexDir := IncludeTrailingPathDelimiter(TagSourceDir(FIndexDir));
    // sort key: lower-case name, then path; Objects: the file id + 1
    for I := 0 to L.Count - 1 do
      T.AddObject(LowerCase(ExtractFileName(L[I])) + #0 + L[I], TObject(PtrInt(I + 1)));
    Found := False;
    for I := 0 to L.Count - 1 do
      if L[I] = FActiveKey then Found := True;
    if not Found and (FActiveKey <> '') then
      T.AddObject(LowerCase(ExtractFileName(FActiveKey)) + #0 + FActiveKey, TObject(PtrInt(0)));
    T.Sort;
    N := T.Count;
    SetLength(FFids, N);
    SetLength(FIdToFile, L.Count);
    for I := 0 to N - 1 do
    begin
      J := Pos(#0, T[I]);
      FFiles.Add(Copy(T[I], J + 1, MaxInt));
      FFids[I] := PtrInt(T.Objects[I]) - 1;
      if FFids[I] >= 0 then FIdToFile[FFids[I]] := I;
      if FFiles[I] = FActiveKey then FActive := I;
    end;
  finally
    L.Free;
    T.Free;
  end;
end;

function TOutlineView.FilterWords: TStringArray;
begin
  Result := LowerCase(Trim(FFilter.Text)).Split([' ', #9], TStringSplitOptions.ExcludeEmpty);
end;

{ every word is in the name, or in the file's name }
function TOutlineView.Matches(const AName, AFileName: string; const Words: TStringArray): Boolean;
var
  W, N, F: string;
begin
  N := LowerCase(AName);
  F := LowerCase(ExtractFileName(AFileName));
  for W in Words do
    if (Pos(W, N) = 0) and (Pos(W, F) = 0) then Exit(False);
  Result := True;
end;

{ a file's symbols from the index, nested, under N }
procedure TOutlineView.AddFileSymbols(F: Integer; N: TTreeNode);
var
  E: TTagEntries;
  A: TSymbolArray;
  Nodes: array of TTreeNode;
  I, J, K, Base: Integer;
  T: TTagEntry;
  P: TTreeNode;
begin
  if (FIndex = nil) or (F < 0) or (F >= FFiles.Count) or (FFids[F] < 0) then Exit;
  E := FIndex.EntriesOf(FFiles[F]);
  // in line order (insertion sort: a file's tags are nearly sorted)
  for I := 1 to High(E) do
  begin
    T := E[I];
    J := I - 1;
    while (J >= 0) and (E[J].Line > T.Line) do
    begin
      E[J + 1] := E[J];
      Dec(J);
    end;
    E[J + 1] := T;
  end;
  // the file's own entry is not a symbol
  K := 0;
  for I := 0 to High(E) do
    if (E[I].Kind <> 'file') and (E[I].Kind <> 'F') and (E[I].Name <> '') then
    begin
      E[K] := E[I];
      Inc(K);
    end;
  SetLength(E, K);
  SetLength(A, Length(E));
  for I := 0 to High(E) do
  begin
    A[I] := Default(TSymbol);
    A[I].Name := E[I].Name;
    A[I].Kind := E[I].Kind;
    A[I].Line := E[I].Line;
    A[I].EndLine := E[I].EndLine;
    A[I].Scope := E[I].Scope;
  end;
  NestByExtent(A);
  Base := Length(FTagNodes);
  SetLength(FTagNodes, Base + Length(E));
  SetLength(Nodes, Length(E));
  for I := 0 to High(E) do
  begin
    FTagNodes[Base + I].F := F;
    FTagNodes[Base + I].E := E[I];
    if A[I].Parent >= 0 then P := Nodes[A[I].Parent] else P := N;
    Nodes[I] := FTree.Items.AddChild(P, A[I].Name);
    Nodes[I].Data := Pointer(PtrInt(TagBase + Base + I));
    Nodes[I].ImageIndex := Ord(KindIcon(A[I].Kind));
    Nodes[I].SelectedIndex := Nodes[I].ImageIndex;
  end;
  for I := 0 to High(Nodes) do
    if Nodes[I].HasChildren and (FClosedPaths.IndexOf(NodeKey(Nodes[I])) < 0) then
      Nodes[I].Expanded := True;
  if FSortByName then SortKids(N);
end;

{ opening a file's node reads its symbols }
procedure TOutlineView.TreeExpanding(Sender: TObject; Node: TTreeNode;
  var AllowExpansion: Boolean);
var
  D: PtrInt;
  Ch: TTreeNode;
begin
  AllowExpansion := True;
  D := NodeValue(Node);
  Ch := Node.GetFirstChild;
  if (D < FileBase) or (Ch = nil) or (NodeValue(Ch) <> DummyData) then Exit;
  FSyncing := True;
  FTree.Items.BeginUpdate;
  try
    Ch.Delete;
    AddFileSymbols(D - FileBase, Node);
  finally
    FTree.Items.EndUpdate;
    FSyncing := False;
  end;
end;

{ ---- sorting by name ---- }

{ symbols by name, any case; a file's node keeps its place (the merge sort
  is stable, so 0 leaves an order as it was) }
function TOutlineView.CompareNodes(Node1, Node2: TTreeNode): Integer;

  { a part of the file (Pascal's interface and implementation, a unit, a
    program) stays where it is; what is in it is sorted }
  function Fixed(D: PtrInt): Boolean;
  var
    K: string;
  begin
    if (D >= FileBase) or (D = DummyData) or (D < 0) then Exit(True);
    if D >= TagBase then
    begin
      if D - TagBase > High(FTagNodes) then Exit(True);
      K := FTagNodes[D - TagBase].E.Kind;
    end
    else if D <= High(FSyms) then K := FSyms[D].Kind
    else Exit(True);
    Result := (K = 'section') or (K = 'unit') or (K = 'program');
  end;

begin
  if Fixed(NodeValue(Node1)) or Fixed(NodeValue(Node2)) then Exit(0);
  Result := UTF8CompareText(Node1.Text, Node2.Text);
end;

{ N's children by name, and theirs below }
procedure TOutlineView.SortKids(N: TTreeNode);
var
  C: TTreeNode;
begin
  if N.Count > 1 then N.CustomSort(@CompareNodes);
  C := N.GetFirstChild;
  while C <> nil do
  begin
    SortKids(C);
    C := C.GetNextSibling;
  end;
end;

procedure TOutlineView.ApplySort;
var
  N: TTreeNode;
begin
  if not FSortByName or (FTree.Items.Count = 0) then Exit;
  FTree.Items.BeginUpdate;
  try
    // one file's symbols at the top; the project's files keep their order
    if not Multi then FTree.Items.SortTopLevelNodes(@CompareNodes);
    N := FTree.Items.GetFirstNode;
    while N <> nil do
    begin
      SortKids(N);
      N := N.GetNextSibling;
    end;
  finally
    FTree.Items.EndUpdate;
  end;
end;

procedure TOutlineView.SetSortByName(AValue: Boolean);
begin
  if FSortByName = AValue then Exit;
  FSortByName := AValue;
  // by line: built again in the file's order
  FillTree;
  SaveState;
end;

procedure TOutlineView.MenuPopup(Sender: TObject);
begin
  FMenuByName.Checked := FSortByName;
  FMenuByLine.Checked := not FSortByName;
end;

procedure TOutlineView.SortNameClick(Sender: TObject);
begin
  SortByName := True;
end;

procedure TOutlineView.SortLineClick(Sender: TObject);
begin
  SortByName := False;
end;

procedure TOutlineView.FillTree;
var
  I, Sel: Integer;
  SelKey, TopKey: string;
  Kids: array of array of Integer;   // per symbol, and last: the top level

  procedure AddKids(Of_: Integer; P: TTreeNode);
  var
    J, K: Integer;
    N: TTreeNode;
  begin
    for J := 0 to High(Kids[Of_]) do
    begin
      K := Kids[Of_][J];
      N := FTree.Items.AddChild(P, FSyms[K].Name);
      N.Data := Pointer(PtrInt(K));
      N.ImageIndex := Ord(KindIcon(FSyms[K].Kind));
      N.SelectedIndex := N.ImageIndex;
      FNodes[K] := N;
      AddKids(K, N);
    end;
  end;

begin
  if Multi then
  begin
    FillMulti;
    ApplySort;
    Exit;
  end;
  if FTree.Selected <> nil then SelKey := NodeKey(FTree.Selected) else SelKey := '';
  if FTree.TopItem <> nil then TopKey := NodeKey(FTree.TopItem) else TopKey := '';
  FSyncing := True;
  FTree.Items.BeginUpdate;
  try
    FTree.Items.Clear;
    FTagNodes := nil;
    FFileNodes := nil;
    SetLength(FNodes, Length(FSyms));
    for I := 0 to High(FNodes) do FNodes[I] := nil;
    if FFilter.Text <> '' then
    begin
      // a search: the matching symbols, in line order
      for I := 0 to High(FSyms) do
        if (FSyms[I].Kind <> 'scope') and Matches(FSyms[I].Name, '', FilterWords) then
        begin
          FNodes[I] := FTree.Items.AddChild(nil, FSyms[I].Name);
          FNodes[I].Data := Pointer(PtrInt(I));
          FNodes[I].ImageIndex := Ord(KindIcon(FSyms[I].Kind));
          FNodes[I].SelectedIndex := FNodes[I].ImageIndex;
        end;
    end
    else
    begin
      // children in line order under each parent; a parent may come after
      // its children in FSyms (see MergeScopes), so go down from the top
      SetLength(Kids, Length(FSyms) + 1);
      for I := 0 to High(FSyms) do
      begin
        if FSyms[I].Parent >= 0 then Sel := FSyms[I].Parent else Sel := High(Kids);
        SetLength(Kids[Sel], Length(Kids[Sel]) + 1);
        Kids[Sel][High(Kids[Sel])] := I;
      end;
      AddKids(High(Kids), nil);
    end;
    ApplySort;
    UpdateLook;
    Sel := -1;
    for I := 0 to High(FNodes) do
    begin
      if FNodes[I] = nil then Continue;
      if FNodes[I].HasChildren and (FClosedPaths.IndexOf(NodeKey(FNodes[I])) < 0) then
        FNodes[I].Expanded := True;
      if (SelKey <> '') and (Sel < 0) and (NodeKey(FNodes[I]) = SelKey) then Sel := I;
    end;
    if Sel >= 0 then FTree.Selected := FNodes[Sel];
    for I := 0 to High(FNodes) do
      if (FNodes[I] <> nil) and (TopKey <> '') and (NodeKey(FNodes[I]) = TopKey) then
      begin
        FTree.TopItem := FNodes[I];
        Break;
      end;
  finally
    FTree.Items.EndUpdate;
    FSyncing := False;
  end;
end;

{ the tree of the project's files }
procedure TOutlineView.FillMulti;
var
  I, F, J, K, Sel, Fid: Integer;
  SelKey, TopKey, Key: string;
  N, P: TTreeNode;
  Words: TStringArray;
  Found: array of array of Integer;   // per file: index entries found
  Total: Integer;
  Kids: array of array of Integer;
  E: TTagEntry;
  All: TTreeNode;

  procedure AddKids(Of_: Integer; PN: TTreeNode);
  var
    J2, K2: Integer;
    NN: TTreeNode;
  begin
    for J2 := 0 to High(Kids[Of_]) do
    begin
      K2 := Kids[Of_][J2];
      NN := FTree.Items.AddChild(PN, FSyms[K2].Name);
      NN.Data := Pointer(PtrInt(K2));
      NN.ImageIndex := Ord(KindIcon(FSyms[K2].Kind));
      NN.SelectedIndex := NN.ImageIndex;
      FNodes[K2] := NN;
      AddKids(K2, NN);
    end;
  end;

  function FileNode(F2: Integer): TTreeNode;
  begin
    Result := FTree.Items.AddChild(nil, FileText(F2));
    Result.Data := Pointer(PtrInt(FileBase + F2));
    Result.ImageIndex := Ord(kiFile);
    Result.SelectedIndex := Result.ImageIndex;
    FFileNodes[F2] := Result;
  end;

begin
  if FTree.Selected <> nil then SelKey := NodeKey(FTree.Selected) else SelKey := '';
  if FTree.TopItem <> nil then TopKey := NodeKey(FTree.TopItem) else TopKey := '';
  Words := FilterWords;
  FSyncing := True;
  FTree.Items.BeginUpdate;
  try
    FTree.Items.Clear;
    FTagNodes := nil;
    SetLength(FNodes, Length(FSyms));
    for I := 0 to High(FNodes) do FNodes[I] := nil;
    SetLength(FFileNodes, FFiles.Count);
    for I := 0 to High(FFileNodes) do FFileNodes[I] := nil;
    if Length(Words) > 0 then
    begin
      // a search: per file, the symbols that match (flat, in line order)
      SetLength(Found, FFiles.Count);
      Total := 0;
      for I := 0 to FIndex.Count - 1 do
      begin
        Fid := FIndex.FileIdOf(I);
        if (Fid < 0) or (Fid > High(FIdToFile)) then Continue;
        F := FIdToFile[Fid];
        if F = FActive then Continue;   // its live symbols stand for it
        if FIndex.MatchName(I, Words[0], Words[0]) = tmNone then
          // the first word may be in the file's name
          if Pos(Words[0], LowerCase(ExtractFileName(FFiles[F]))) = 0 then Continue;
        E := FIndex.Entry(I);
        if (E.Kind = 'file') or (E.Kind = 'F') then Continue;
        if not Matches(E.Name, E.FileName, Words) then Continue;
        SetLength(Found[F], Length(Found[F]) + 1);
        Found[F][High(Found[F])] := I;
        Inc(Total);
        if Total >= MaxFound then Break;
      end;
      for F := 0 to FFiles.Count - 1 do
      begin
        if F = FActive then
        begin
          P := nil;
          for I := 0 to High(FSyms) do
            if (FSyms[I].Kind <> 'scope') and Matches(FSyms[I].Name, FFiles[F], Words) then
            begin
              if P = nil then P := FileNode(F);
              FNodes[I] := FTree.Items.AddChild(P, FSyms[I].Name);
              FNodes[I].Data := Pointer(PtrInt(I));
              FNodes[I].ImageIndex := Ord(KindIcon(FSyms[I].Kind));
              FNodes[I].SelectedIndex := FNodes[I].ImageIndex;
            end;
          if P <> nil then P.Expanded := True;
          Continue;
        end;
        if Length(Found[F]) = 0 then Continue;
        P := FileNode(F);
        K := Length(FTagNodes);
        SetLength(FTagNodes, K + Length(Found[F]));
        for J := 0 to High(Found[F]) do
        begin
          FTagNodes[K + J].F := F;
          FTagNodes[K + J].E := FIndex.Entry(Found[F][J]);
        end;
        // in line order
        for J := K + 1 to High(FTagNodes) do
        begin
          I := J;
          while (I > K) and (FTagNodes[I - 1].E.Line > FTagNodes[I].E.Line) do
          begin
            E := FTagNodes[I].E;
            FTagNodes[I].E := FTagNodes[I - 1].E;
            FTagNodes[I - 1].E := E;
            Dec(I);
          end;
        end;
        for J := K to High(FTagNodes) do
        begin
          N := FTree.Items.AddChild(P, FTagNodes[J].E.Name);
          N.Data := Pointer(PtrInt(TagBase + J));
          N.ImageIndex := Ord(KindIcon(FTagNodes[J].E.Kind));
          N.SelectedIndex := N.ImageIndex;
        end;
        P.Expanded := True;
      end;
    end
    else
    begin
      for F := 0 to FFiles.Count - 1 do
      begin
        P := FileNode(F);
        Key := FFiles[F] + #1;
        if F = FActive then
        begin
          SetLength(Kids, Length(FSyms) + 1);
          for I := 0 to High(FSyms) do
          begin
            if FSyms[I].Parent >= 0 then Sel := FSyms[I].Parent else Sel := High(Kids);
            SetLength(Kids[Sel], Length(Kids[Sel]) + 1);
            Kids[Sel][High(Kids[Sel])] := I;
          end;
          AddKids(High(Kids), P);
          for I := 0 to High(FNodes) do
            if (FNodes[I] <> nil) and FNodes[I].HasChildren and
               (FClosedPaths.IndexOf(NodeKey(FNodes[I])) < 0) then
              FNodes[I].Expanded := True;
          // the active file is open unless it was closed by hand
          if FClosedPaths.IndexOf(Key) < 0 then P.Expanded := True;
        end
        else if FOpenFiles.IndexOf(FFiles[F]) >= 0 then
        begin
          AddFileSymbols(F, P);
          P.Expanded := True;
        end
        else if FFids[F] >= 0 then
        begin
          // read when opened
          All := FTree.Items.AddChild(P, '');
          All.Data := Pointer(PtrInt(DummyData));
        end;
      end;
    end;
    UpdateLook;
    // the selection and scroll as they were
    if SelKey <> '' then
    begin
      N := FTree.Items.GetFirstNode;
      while N <> nil do
      begin
        if NodeKey(N) = SelKey then
        begin
          FTree.Selected := N;
          Break;
        end;
        N := N.GetNext;
      end;
    end;
    if TopKey <> '' then
    begin
      N := FTree.Items.GetFirstNode;
      while N <> nil do
      begin
        if NodeKey(N) = TopKey then
        begin
          FTree.TopItem := N;
          Break;
        end;
        N := N.GetNext;
      end;
    end;
  finally
    FTree.Items.EndUpdate;
    FSyncing := False;
  end;
end;

{ ---- the list ---- }

function RowLess(const A, B: TOutRow; const KA, KB: string; const FA, FB: string): Boolean;
begin
  if KA <> KB then Exit(KA < KB);
  if FA <> FB then Exit(FA < FB);
  Result := A.Line < B.Line;
end;

{ sorts R by lower-case name, then file name, then line (stable merge sort) }
procedure SortRows(var R: TOutRows; const FileOf: TStringArray);
var
  Keys, FKeys: TStringArray;
  Idx, Tmp: array of Integer;
  Res: TOutRows;
  I: Integer;

  function FKey(const Row: TOutRow): string;
  begin
    if (Row.Fid >= 0) and (Row.Fid <= High(FileOf)) then Result := FileOf[Row.Fid]
    else if Length(FileOf) > 0 then Result := FileOf[High(FileOf)]
    else Result := '';
  end;

  procedure Sort(Lo, Hi: Integer);
  var
    Mid, A, B, K: Integer;
  begin
    if Lo >= Hi then Exit;
    Mid := (Lo + Hi) div 2;
    Sort(Lo, Mid);
    Sort(Mid + 1, Hi);
    for K := Lo to Hi do Tmp[K] := Idx[K];
    A := Lo;
    B := Mid + 1;
    for K := Lo to Hi do
      if (B > Hi) or ((A <= Mid) and not RowLess(R[Tmp[B]], R[Tmp[A]],
        Keys[Tmp[B]], Keys[Tmp[A]], FKeys[Tmp[B]], FKeys[Tmp[A]])) then
      begin
        Idx[K] := Tmp[A];
        Inc(A);
      end
      else
      begin
        Idx[K] := Tmp[B];
        Inc(B);
      end;
  end;

begin
  SetLength(Keys, Length(R));
  SetLength(FKeys, Length(R));
  SetLength(Idx, Length(R));
  SetLength(Tmp, Length(R));
  for I := 0 to High(R) do
  begin
    Keys[I] := LowerCase(R[I].Name);
    FKeys[I] := FKey(R[I]);
    Idx[I] := I;
  end;
  Sort(0, High(R));
  SetLength(Res, Length(R));
  for I := 0 to High(R) do Res[I] := R[Idx[I]];
  R := Res;
end;

{ the lower-case file names by index file id; the last one is the active
  file's, for its live rows }
function FileKeys(const Ix: ITagIndex; const ActiveFile: string): TStringArray;
var
  L: TStringList;
  I: Integer;
begin
  Result := nil;
  L := TStringList.Create;
  try
    if Ix <> nil then Ix.ListFiles(L);
    SetLength(Result, L.Count + 1);
    for I := 0 to L.Count - 1 do Result[I] := LowerCase(ExtractFileName(L[I]));
    Result[L.Count] := LowerCase(ExtractFileName(ActiveFile));
  finally
    L.Free;
  end;
end;

{ every symbol of the index, by name (once per index) }
procedure TOutlineView.EnsureTagRows;
var
  I, N: Integer;
  E: TTagEntry;
begin
  if (FIndex = nil) or (FTagRowsOf = Pointer(FIndex)) then Exit;
  FTagRowsOf := Pointer(FIndex);
  SetLength(FTagRows, FIndex.Count);
  N := 0;
  for I := 0 to FIndex.Count - 1 do
  begin
    E := FIndex.Entry(I);
    if (E.Kind = 'file') or (E.Kind = 'F') or (E.Name = '') then Continue;
    FTagRows[N].Name := E.Name;
    FTagRows[N].Kind := E.Kind;
    FTagRows[N].Line := E.Line;
    FTagRows[N].Fid := FIndex.FileIdOf(I);
    FTagRows[N].Sym := -1;
    FTagRows[N].Tag := I;
    Inc(N);
  end;
  SetLength(FTagRows, N);
  SortRows(FTagRows, FileKeys(FIndex, ''));
end;

{ the list: the index's symbols but the active file's, which come from its
  live parse, merged by name; narrowed by the search }
procedure TOutlineView.FillList;
var
  Live, R: TOutRows;
  Keys: TStringArray;
  Words: TStringArray;
  I, J, K, N, ActFid, SelRow: Integer;
  SelName: string;

  function FileOfRow(const Row: TOutRow): string;
  begin
    if Row.Fid < 0 then
    begin
      if FActive >= 0 then Result := FFiles[FActive] else Result := '';
    end
    else
      Result := FIndex.FileOfId(Row.Fid);
  end;

  procedure Take(const Row: TOutRow);
  begin
    if (Length(Words) > 0) and not Matches(Row.Name, FileOfRow(Row), Words) then Exit;
    if N >= Length(R) then SetLength(R, N * 2 + 64);
    R[N] := Row;
    if Row.Sym >= 0 then FLiveRow[Row.Sym] := N;
    Inc(N);
  end;

begin
  SelName := '';
  SelRow := -1;
  if (FList.Selected <> nil) and (FList.Selected.Index <= High(FRows)) then
    SelName := FRows[FList.Selected.Index].Name + #1 + IntToStr(FRows[FList.Selected.Index].Line);
  Words := FilterWords;
  SetLength(FLiveRow, Length(FSyms));
  for I := 0 to High(FLiveRow) do FLiveRow[I] := -1;
  // the active file's live symbols
  SetLength(Live, Length(FSyms));
  K := 0;
  for I := 0 to High(FSyms) do
  begin
    if FSyms[I].Kind = 'scope' then Continue;
    Live[K].Name := FSyms[I].Name;
    Live[K].Kind := FSyms[I].Kind;
    Live[K].Line := FSyms[I].Line;
    Live[K].Fid := -1;
    Live[K].Sym := I;
    Live[K].Tag := -1;
    Inc(K);
  end;
  SetLength(Live, K);
  if FActive >= 0 then Keys := FileKeys(FIndex, FFiles[FActive]) else Keys := FileKeys(FIndex, '');
  SortRows(Live, Keys);
  ActFid := -2;
  if (FActive >= 0) and (FActive <= High(FFids)) and (FFids[FActive] >= 0) then ActFid := FFids[FActive];
  R := nil;
  N := 0;
  if FIndex <> nil then
  begin
    EnsureTagRows;
    I := 0;
    J := 0;
    while (I <= High(FTagRows)) or (J <= High(Live)) do
    begin
      if (I <= High(FTagRows)) and (FTagRows[I].Fid = ActFid) then
      begin
        Inc(I);
        Continue;
      end;
      if (J > High(Live)) or ((I <= High(FTagRows)) and
        (LowerCase(FTagRows[I].Name) <= LowerCase(Live[J].Name))) then
      begin
        Take(FTagRows[I]);
        Inc(I);
      end
      else
      begin
        Take(Live[J]);
        Inc(J);
      end;
    end;
  end
  else
    for J := 0 to High(Live) do Take(Live[J]);
  SetLength(R, N);
  FRows := R;
  FSyncing := True;
  try
    // (GTK complains when rows go away under a selection)
    FList.ItemIndex := -1;
    FList.Items.Count := Length(FRows);
    FList.Invalidate;
    if SelName <> '' then
      for I := 0 to High(FRows) do
        if FRows[I].Name + #1 + IntToStr(FRows[I].Line) = SelName then
        begin
          SelRow := I;
          Break;
        end;
    FList.ItemIndex := SelRow;
  finally
    FSyncing := False;
  end;
  ListResize(nil);
end;

procedure TOutlineView.ListData(Sender: TObject; Item: TListItem);
var
  R: TOutRow;
  FN: string;
begin
  if (Item.Index < 0) or (Item.Index > High(FRows)) then Exit;
  R := FRows[Item.Index];
  Item.Caption := R.Name;
  if R.Fid < 0 then
  begin
    if FActive >= 0 then FN := FFiles[FActive] else FN := '';
  end
  else
    FN := FIndex.FileOfId(R.Fid);
  Item.SubItems.Add(RelPath(FN));
end;

procedure TOutlineView.ListDrawItem(Sender: TCustomListView; Item: TListItem;
  State: TCustomDrawState; var DefaultDraw: Boolean);
begin
  DefaultDraw := True;
  if (Item = nil) or (Item.Index > High(FRows)) then Exit;
  if (FRows[Item.Index].Fid >= 0) and not (cdsSelected in State) then
    Sender.Canvas.Font.Color := OtherColor
  else
    Sender.Canvas.Font.Color := clWindowText;
end;

procedure TOutlineView.ListResize(Sender: TObject);
var
  W: Integer;
begin
  if FList.Columns.Count < 2 then Exit;
  W := FList.ClientWidth;
  if W <= 40 then Exit;
  FList.Columns[0].Width := W * 55 div 100;
  FList.Columns[1].Width := W - FList.Columns[0].Width - 4;
end;

procedure TOutlineView.ListClick(Sender: TObject);
begin
  if FList.ItemIndex >= 0 then GoRow(FList.ItemIndex, False);
end;

procedure TOutlineView.ListDblClick(Sender: TObject);
begin
  if FList.ItemIndex >= 0 then GoRow(FList.ItemIndex, True);
end;

procedure TOutlineView.ListKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  if Key = VK_RETURN then
  begin
    Key := 0;
    if FList.ItemIndex >= 0 then GoRow(FList.ItemIndex, True);
  end
  else if Key = VK_ESCAPE then
  begin
    Key := 0;
    MainForm.FocusActive;
  end;
end;

procedure TOutlineView.GoRow(I: Integer; Focus: Boolean);
var
  R: TOutRow;
  F: Integer;
begin
  if FSyncing or (I < 0) or (I > High(FRows)) then Exit;
  R := FRows[I];
  if R.Sym >= 0 then
    GoFileLine(FActive, R.Line, Default(TTagEntry), False, Focus)
  else
  begin
    if (R.Fid >= 0) and (R.Fid <= High(FIdToFile)) then F := FIdToFile[R.Fid] else F := -1;
    GoFileLine(F, R.Line, FIndex.Entry(R.Tag), True, Focus);
  end;
end;

{ ---- the shared parts ---- }

procedure TOutlineView.Fill;
begin
  if FMode = omList then FillList else FillTree;
end;

procedure TOutlineView.UpdateModeLook;
begin
  if FMode = omTree then
  begin
    FBtnMode.Caption := 'Tree';
    FBtnMode.Hint := 'A tree of the files and their symbols. Click for a list of every symbol by name (outline_mode).';
  end
  else
  begin
    FBtnMode.Caption := 'List';
    FBtnMode.Hint := 'Every symbol by name, with its file. Click for the tree of files (outline_mode).';
  end;
  if not FCollapsed then
  begin
    FTree.Visible := FMode = omTree;
    FList.Visible := FMode = omList;
  end;
end;

{ switching may take a while (the list sorts every symbol of the project):
  meanwhile the editors take no input and the pointer waits }
procedure TOutlineView.SetMode(AValue: TOutlineMode);
var
  WasFocused: Boolean;
  Off: TList;
  I: Integer;
  Fr: TEditorFrame;
  Had: TWinControl;
begin
  if (FMode = AValue) or FSwitching then Exit;
  WasFocused := FTree.Focused or FList.Focused;
  Had := Screen.ActiveControl;
  FSwitching := True;
  Off := TList.Create;
  Screen.Cursor := crHourGlass;
  try
    for I := 0 to MainForm.Frames.Count - 1 do
    begin
      Fr := TEditorFrame(MainForm.Frames[I]);
      if Fr.Editor.Enabled then
      begin
        Fr.Editor.Enabled := False;
        Off.Add(Fr);
      end;
    end;
    FBtnMode.Enabled := False;
    FTitle.Caption := 'Outline (building the ' + OutlineModeName(AValue) + '...)';
    Application.ProcessMessages;   // shows the pointer and the title
    FMode := AValue;
    UpdateModeLook;
    Fill;
    FCaretLine := -1;
  finally
    for I := 0 to Off.Count - 1 do
      if MainForm.Frames.IndexOf(Off[I]) >= 0 then
        TEditorFrame(Off[I]).Editor.Enabled := True;
    Off.Free;
    FBtnMode.Enabled := True;
    Screen.Cursor := crDefault;
    FSwitching := False;
    UpdateTitle;
  end;
  // an editor that was typed in gets its focus back
  if not WasFocused and (Had <> nil) and (MainForm.Frames.IndexOf(Had.Owner) >= 0) and
     Had.CanFocus then
    Had.SetFocus;
  if WasFocused then
    if (FMode = omList) and FList.CanFocus then FList.SetFocus
    else if (FMode = omTree) and FTree.CanFocus then FTree.SetFocus;
  SaveState;
end;

procedure TOutlineView.ModeClick(Sender: TObject);
begin
  if FMode = omTree then Mode := omList else Mode := omTree;
end;

function TOutlineView.GetFilterText: string;
begin
  Result := FFilter.Text;
end;

procedure TOutlineView.SetFilterText(const AValue: string);
begin
  FFilter.Text := AValue;   // OnChange fills
end;

procedure TOutlineView.FilterChange(Sender: TObject);
begin
  Fill;
  FCaretLine := -1;
end;

procedure TOutlineView.FilterKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
var
  N2: TTreeNode;
begin
  case Key of
    VK_DOWN, VK_NEXT:
      begin
        Key := 0;
        if FMode = omList then
        begin
          if FList.CanFocus then FList.SetFocus;
          if (FList.ItemIndex < 0) and (FList.Items.Count > 0) then
          begin
            FSyncing := True;
            FList.ItemIndex := 0;
            FSyncing := False;
          end;
        end
        else
        begin
          if FTree.CanFocus then FTree.SetFocus;
          if (FTree.Selected = nil) and (FTree.Items.Count > 0) then
          begin
            FSyncing := True;
            FTree.Selected := FTree.Items.GetFirstNode;
            FSyncing := False;
          end;
        end;
      end;
    VK_RETURN:
      begin
        Key := 0;
        // the first result
        if FMode = omList then
        begin
          if FList.Items.Count > 0 then GoRow(Max(0, FList.ItemIndex), True);
        end
        else if FTree.Selected <> nil then GoNode(FTree.Selected, True)
        else if FTree.Items.Count > 0 then
        begin
          N2 := FTree.Items.GetFirstNode;
          while (N2 <> nil) and (NodeValue(N2) >= FileBase) and N2.HasChildren do
            N2 := N2.GetFirstChild;
          GoNode(N2, True);
        end;
      end;
    VK_ESCAPE:
      begin
        Key := 0;
        if FFilter.Text <> '' then FFilter.Text := ''
        else MainForm.FocusActive;
      end;
  end;
end;

procedure TOutlineView.UpdateTitle;
begin
  if (FBuf = nil) or (FSource <> '') or Multi then FTitle.Caption := 'Outline'
  else if FRunning and (Length(FSyms) = 0) then FTitle.Caption := 'Outline (reading...)'
  else if FBuf.IsLarge then FTitle.Caption := 'Outline (large file)'
  else if FBuf.Language = nil then FTitle.Caption := 'Outline (no language)'
  else FTitle.Caption := 'Outline (' + FBuf.Language.Name + ': no parser)';
  if FSource <> '' then
    FTitle.Hint := Format('%d symbols, from %s', [Length(FSyms), FSource])
  else
    FTitle.Hint := '';
  if Multi then
  begin
    if FTitle.Hint <> '' then FTitle.Hint := FTitle.Hint + '; ';
    FTitle.Hint := FTitle.Hint + Format('project: %d files, %d symbols',
      [FFiles.Count, FIndex.Count]);
  end;
end;

procedure TOutlineView.StartWorker(const Inp: TOutlineInput);
begin
  FRunning := True;
  FTimer.Interval := 50;   // look for the result often while it runs
  TOutlineWorker.Start(Inp);
end;

{ takes a finished parse; shows it if it is the newest request }
procedure TOutlineView.CheckResult;
var
  Got: Boolean;
  Gen: Integer;
  S: TSymbolArray;
  Src: string;
  Ix: ITagIndex;
begin
  if not FRunning then Exit;
  EnterCriticalSection(ResultLock);
  try
    Got := ResultReady;
    if Got then
    begin
      Gen := ResultGen;
      S := ResultSyms;
      Src := ResultSource;
      Ix := ResultIndex;
      ResultSyms := nil;
      ResultIndex := nil;
      ResultReady := False;
    end;
  finally
    LeaveCriticalSection(ResultLock);
  end;
  if not Got then Exit;
  FRunning := False;
  if FHasQueued then
  begin
    FHasQueued := False;
    StartWorker(FQueued);
    FQueued := Default(TOutlineInput);
  end
  else
    FTimer.Interval := 400;
  if Gen <> FGen then Exit;   // an older request: a newer one is coming
  if (FBuf = nil) or (MainForm.Buffers.IndexOf(FBuf) < 0) then
  begin
    FDirty := True;           // the buffer went away meanwhile
    Exit;
  end;
  FSyms := S;
  FSource := Src;
  SetIndex(Ix);
  UpdateTitle;
  Fill;
  FCaretLine := -1;
  // focused before the symbols came: start on the first
  if FTree.Focused and (FTree.Selected = nil) and (FTree.Items.Count > 0) then
  begin
    FSyncing := True;
    FTree.Selected := FTree.Items.GetFirstNode;
    FSyncing := False;
  end;
end;

procedure TOutlineView.Refresh;
var
  F: TEditorFrame;
  B: TBuffer;
  Inp: TOutlineInput;
  Switched, Parse: Boolean;
begin
  F := MainForm.FocusFrame;
  if (F <> nil) then B := F.Buffer else B := nil;
  Switched := (B <> FBuf) or (B = nil) or (B.Id <> FBufId);
  FBuf := B;
  FDirty := False;
  Inc(FGen);
  if B <> nil then
  begin
    FBufId := B.Id;
    FStamp := B.Master.ChangeStamp;
    FPendingStamp := FStamp;
    FLangId := B.LanguageId;
  end
  else
    FBufId := -1;
  // the copy is quick; the parse runs in a worker thread
  Parse := MakeInput(B, Inp);
  if not Parse and (Inp.IndexFile = '') then
  begin
    FSyms := nil;
    FSource := '';
    SetIndex(nil);
    UpdateTitle;
    Fill;
    FCaretLine := -1;
    Exit;
  end;
  Inp.Gen := FGen;
  if Switched then
  begin
    // another file: its old symbols would be wrong, so show none meanwhile
    FSyms := nil;
    FSource := '';
    SetIndex(FIndex);   // the active file moved
    Fill;
  end;
  if FRunning then
  begin
    FQueued := Inp;
    FHasQueued := True;
  end
  else
    StartWorker(Inp);
  UpdateTitle;
end;

function TOutlineView.WaitIdle(Ms: Integer): Boolean;
var
  T: QWord;
begin
  T := GetTickCount64;
  repeat
    Application.ProcessMessages;
    Tick(nil);
    if not FRunning and not FDirty and not FHasQueued then Exit(True);
    Sleep(10);
  until GetTickCount64 - T >= QWord(Ms);
  Result := False;
end;

procedure TOutlineView.Tick(Sender: TObject);
var
  F: TEditorFrame;
  B: TBuffer;
  St: Int64;
  Ln: Integer;
begin
  if MainForm = nil then Exit;
  CheckResult;
  if FCollapsed or not Visible then Exit;
  if MainForm.Targeting then Exit;   // a script is working elsewhere
  F := MainForm.FocusFrame;
  if (F = nil) or (F.Buffer = nil) then Exit;
  B := F.Buffer;
  St := B.Master.ChangeStamp;
  if FDirty or (B <> FBuf) or (B.Id <> FBufId) or (B.LanguageId <> FLangId) then
    Refresh
  else if St <> FStamp then
  begin
    // the text changed: wait until it has been still for a tick
    if St <> FPendingStamp then
    begin
      FPendingStamp := St;
      Exit;
    end;
    Refresh;
  end;
  Ln := B.WinToAbs(F.Editor.CaretY);
  if (Ln <> FCaretLine) and not FTree.Focused and not FList.Focused and
     not FFilter.Focused then FollowCaret(Ln);
end;

{ selects the innermost symbol the line is in (the last one starting at or
  before it): in the tree, opening the active file's node; in the list, its
  row }
procedure TOutlineView.FollowCaret(Line: Integer);
var
  I, Best: Integer;
  N: TTreeNode;
begin
  FCaretLine := Line;
  Best := -1;
  for I := 0 to High(FSyms) do
  begin
    if FSyms[I].Line > Line then Break;
    if (FSyms[I].EndLine > 0) and (FSyms[I].EndLine < Line) then Continue;
    Best := I;
  end;
  FSyncing := True;
  try
    if FMode = omList then
    begin
      // the row of that symbol (or of its container, when it is not listed)
      while (Best >= 0) and ((Best > High(FLiveRow)) or (FLiveRow[Best] < 0)) do
        Best := FSyms[Best].Parent;
      if Best < 0 then FList.ItemIndex := -1
      else
      begin
        FList.ItemIndex := FLiveRow[Best];
        if FList.HandleAllocated then FList.Items[FLiveRow[Best]].MakeVisible(False);
      end;
      Exit;
    end;
    // in the tree: a symbol not shown (a search) stands for nothing
    while (Best >= 0) and ((Best > High(FNodes)) or (FNodes[Best] = nil)) do
      Best := FSyms[Best].Parent;
    // a closed parent stands for what is inside it
    if Best >= 0 then
    begin
      N := FNodes[Best];
      while (N.Parent <> nil) and not N.Parent.Expanded do N := N.Parent;
      // the active file's node, when closed by hand, stands for the rest
      FTree.Selected := N;
      N.MakeVisible;
    end
    else if Multi and (FActive >= 0) and (FActive <= High(FFileNodes)) and
      (FFileNodes[FActive] <> nil) then
    begin
      FTree.Selected := FFileNodes[FActive];
      FFileNodes[FActive].MakeVisible;
    end
    else
      FTree.Selected := nil;
  finally
    FSyncing := False;
  end;
end;

{ goes to Line of file F: in the active file by line, in another one by its
  tag entry (or to its top) }
procedure TOutlineView.GoFileLine(F, Line: Integer; const E: TTagEntry;
  HasEntry, Focus: Boolean);
begin
  if FSyncing then Exit;
  if (F < 0) or (F = FActive) then
  begin
    OutlineFile := '';
    OutlineHasEntry := False;
    OutlineLine := Line;
    FCaretLine := Line;
  end
  else
  begin
    OutlineFile := FFiles[F];
    OutlineEntry := E;
    OutlineHasEntry := HasEntry;
    OutlineLine := Line;
  end;
  if FDirect then CmdOutlineGoto
  else MainForm.RunPaneCommand('outline_goto', not Focus);
end;

procedure TOutlineView.GoNode(N: TTreeNode; Focus: Boolean);
var
  D: PtrInt;
begin
  if (N = nil) or FSyncing then Exit;
  D := NodeValue(N);
  if D >= FileBase then
  begin
    // a file: Enter or a double-click opens it; a click only selects
    if Focus and (D - FileBase <> FActive) then
      GoFileLine(D - FileBase, 0, Default(TTagEntry), False, True);
  end
  else if D >= DummyData then
    Exit
  else if D >= TagBase then
  begin
    if D - TagBase > High(FTagNodes) then Exit;
    with FTagNodes[D - TagBase] do
      GoFileLine(F, E.Line, E, True, Focus);
  end
  else if D <= High(FSyms) then
    GoFileLine(FActive, FSyms[D].Line, Default(TTagEntry), False, Focus);
end;

procedure TOutlineView.FocusTree;
begin
  Collapsed := False;
  Refresh;
  if FMode = omList then
  begin
    if FList.CanFocus then FList.SetFocus;
    if (FList.ItemIndex < 0) and (FList.Items.Count > 0) then
    begin
      FSyncing := True;
      FList.ItemIndex := 0;
      FSyncing := False;
    end;
    Exit;
  end;
  if FTree.CanFocus then FTree.SetFocus;
  if (FTree.Selected = nil) and (FTree.Items.Count > 0) then
  begin
    FSyncing := True;
    FTree.Selected := FTree.Items.GetFirstNode;
    FSyncing := False;
  end;
end;

procedure TOutlineView.FocusFilter;
begin
  Collapsed := False;
  if FFilter.CanFocus then FFilter.SetFocus;
  FFilter.SelectAll;
end;

procedure TOutlineView.SetTreeFont(const AName: string; ASize: Integer);
begin
  if AName <> '' then FTree.Font.Name := AName else FTree.Font.Name := 'default';
  if ASize > 0 then FTree.Font.Size := ASize else FTree.Font.Size := 0;
  FList.Font.Assign(FTree.Font);
end;

procedure TOutlineView.ToggleClick(Sender: TObject);
begin
  Collapsed := not Collapsed;
end;

procedure TOutlineView.TreeClick(Sender: TObject);
begin
  GoNode(FTree.Selected, False);
end;

procedure TOutlineView.TreeDblClick(Sender: TObject);
begin
  GoNode(FTree.Selected, True);
end;

procedure TOutlineView.TreeKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  if Key = VK_RETURN then
  begin
    Key := 0;
    GoNode(FTree.Selected, True);
  end
  else if Key = VK_ESCAPE then
  begin
    Key := 0;
    MainForm.FocusActive;
  end;
end;

procedure TOutlineView.TreeCollapsed(Sender: TObject; Node: TTreeNode);
var
  D: PtrInt;
  I: Integer;
begin
  if FSyncing then Exit;
  FClosedPaths.Add(NodeKey(Node));
  D := NodeValue(Node);
  if (D >= FileBase) and (D - FileBase < FFiles.Count) then
  begin
    I := FOpenFiles.IndexOf(FFiles[D - FileBase]);
    if I >= 0 then FOpenFiles.Delete(I);
  end;
end;

procedure TOutlineView.TreeExpanded(Sender: TObject; Node: TTreeNode);
var
  I: Integer;
  D: PtrInt;
begin
  if FSyncing then Exit;
  I := FClosedPaths.IndexOf(NodeKey(Node));
  if I >= 0 then FClosedPaths.Delete(I);
  D := NodeValue(Node);
  if (D >= FileBase) and (D - FileBase < FFiles.Count) and (D - FileBase <> FActive) then
    FOpenFiles.Add(FFiles[D - FileBase]);
end;

procedure TOutlineView.SplitterMoved(Sender: TObject);
begin
  if not FCollapsed then
  begin
    FOpenHeight := Max(MinHeight, Height);
    SaveState;
  end;
end;

{ ---- rows, for scripts ---- }

function TOutlineView.RowCount: Integer;
var
  N: TTreeNode;
begin
  if FMode = omList then Exit(Length(FRows));
  Result := 0;
  N := FTree.Items.GetFirstVisibleNode;
  while N <> nil do
  begin
    Inc(Result);
    N := N.GetNextVisible;
  end;
end;

function TOutlineView.SelectedRow: Integer;
var
  N: TTreeNode;
begin
  if FMode = omList then Exit(FList.ItemIndex);
  Result := 0;
  if FTree.Selected = nil then Exit(-1);
  N := FTree.Items.GetFirstVisibleNode;
  while (N <> nil) and (N <> FTree.Selected) do
  begin
    Inc(Result);
    N := N.GetNextVisible;
  end;
  if N = nil then Result := -1;
end;

function VisibleNode(T: TTreeView; I: Integer): TTreeNode;
begin
  Result := T.Items.GetFirstVisibleNode;
  while (Result <> nil) and (I > 0) do
  begin
    Result := Result.GetNextVisible;
    Dec(I);
  end;
end;

procedure TOutlineView.RowInfo(I: Integer; out AName, AFileName, AKind: string;
  out ALine, ADepth: Integer; out AIsFile, AInActive: Boolean);
var
  N: TTreeNode;
  D: PtrInt;
  R: TOutRow;
begin
  AName := '';
  AFileName := '';
  AKind := '';
  ALine := 0;
  ADepth := 0;
  AIsFile := False;
  AInActive := False;
  if FMode = omList then
  begin
    if (I < 0) or (I > High(FRows)) then Exit;
    R := FRows[I];
    AName := R.Name;
    AKind := R.Kind;
    ALine := R.Line;
    AInActive := R.Fid < 0;
    if R.Fid < 0 then
    begin
      if FActive >= 0 then AFileName := FFiles[FActive];
    end
    else
      AFileName := FIndex.FileOfId(R.Fid);
    Exit;
  end;
  N := VisibleNode(FTree, I);
  if N = nil then Exit;
  AName := N.Text;
  ADepth := N.Level;
  D := NodeValue(N);
  AInActive := not Multi or NodeIsActive(N);
  if D >= FileBase then
  begin
    AIsFile := True;
    AKind := 'file';
    AFileName := FFiles[D - FileBase];
  end
  else if (D >= TagBase) and (D < DummyData) then
  begin
    AKind := FTagNodes[D - TagBase].E.Kind;
    ALine := FTagNodes[D - TagBase].E.Line;
    AFileName := FFiles[FTagNodes[D - TagBase].F];
  end
  else if (D >= 0) and (D <= High(FSyms)) then
  begin
    AKind := FSyms[D].Kind;
    ALine := FSyms[D].Line;
    if FActive >= 0 then AFileName := FFiles[FActive]
    else if FBuf <> nil then AFileName := FBuf.FileName;
  end;
end;

procedure TOutlineView.ActivateRow(I: Integer; Focus: Boolean);
var
  N: TTreeNode;
begin
  FDirect := True;
  try
    DoActivateRow(I, Focus);
  finally
    FDirect := False;
  end;
end;

procedure TOutlineView.DoActivateRow(I: Integer; Focus: Boolean);
var
  N: TTreeNode;
begin
  if FMode = omList then
  begin
    if (I < 0) or (I > High(FRows)) then Exit;
    FSyncing := True;
    FList.ItemIndex := I;
    FSyncing := False;
    GoRow(I, Focus);
    Exit;
  end;
  N := VisibleNode(FTree, I);
  if N = nil then Exit;
  FSyncing := True;
  FTree.Selected := N;
  FSyncing := False;
  if (NodeValue(N) >= FileBase) and not Focus then
    N.Expanded := not N.Expanded   // a click on a file opens or closes it
  else
    GoNode(N, Focus);
end;

{ "open 260 tree" or "collapsed 260 list" }
procedure TOutlineView.LoadState;
var
  S: string;
  W: TStringArray;
begin
  S := '';
  if FileExists(ConfigDir + 'outline') then
  try
    S := Trim(ReadFileText(ConfigDir + 'outline'));
  except
    S := '';
  end;
  W := S.Split([' '], TStringSplitOptions.ExcludeEmpty);
  if Length(W) >= 2 then
  begin
    FOpenHeight := StrToIntDef(W[1], DefaultHeight);
    if FOpenHeight < MinHeight then FOpenHeight := DefaultHeight;
  end;
  if (Length(W) >= 3) and (W[2] = 'list') then FMode := omList else FMode := omTree;
  FSortByName := (Length(W) >= 4) and (W[3] = 'name');
  UpdateModeLook;
  if not FCollapsed then SetBottomHeight(FOpenHeight);
  SetCollapsed((Length(W) >= 1) and (W[0] = 'collapsed'));
end;

procedure TOutlineView.SaveState;
var
  S: string;
begin
  if FCollapsed then S := 'collapsed' else S := 'open';
  try
    ForceDirectories(ConfigDir);
    S := S + ' ' + IntToStr(FOpenHeight) + ' ' + OutlineModeName(FMode);
    if FSortByName then S := S + ' name' else S := S + ' line';
    WriteFileText(ConfigDir + 'outline', S);
  except
  end;
end;

{ ---- commands ---- }

procedure CmdViewOutline;
begin
  if OutlineView = nil then Exit;
  if (ProjectPane <> nil) and (ProjectPane.Collapsed or
    (ProjectPane.Strip.Active <> ProjectPane.ProjectView)) then
  begin
    ProjectPane.ShowProject;
    OutlineView.Collapsed := False;
  end
  else
    OutlineView.Collapsed := not OutlineView.Collapsed;
end;

procedure CmdOutlineFocus;
begin
  if OutlineView = nil then Exit;
  if ProjectPane <> nil then ProjectPane.ShowProject;
  OutlineView.FocusTree;
  Msg('Outline: Enter goes to the symbol, Esc returns to the editor.');
end;

procedure CmdOutlineRefresh;
begin
  if OutlineView <> nil then OutlineView.Refresh;
end;

procedure CmdOutlineGotoJump;
var
  B: TBuffer;
begin
  if OutlineFile <> '' then
  begin
    // in another file of the project
    if OutlineHasEntry then
      GotoTagEntry(OutlineEntry)
    else
    begin
      if not FileExists(OutlineFile) then FailFmt('File not found: %s', [OutlineFile]);
      PushPosition;
      B := MainForm.OpenBuffer(OutlineFile);
      MainForm.ShowBufferInActive(B);
      if OutlineLine > 0 then MoveTo(OutlineLine, 1);
    end;
    OutlineFile := '';
    OutlineHasEntry := False;
    Exit;
  end;
  if OutlineLine <= 0 then Exit;
  MoveTo(OutlineLine, 1);
end;

{ a jump: centred when it lands off screen (edcore.BeginJump) }
procedure CmdOutlineGoto;
begin
  BeginJump;
  try
    CmdOutlineGotoJump;
  finally
    EndJump;
  end;
end;

procedure CmdOutlineMode;
begin
  if OutlineView = nil then Exit;
  if ProjectPane <> nil then ProjectPane.ShowProject;
  OutlineView.Collapsed := False;
  if OutlineView.Mode = omTree then OutlineView.Mode := omList
  else OutlineView.Mode := omTree;
  Msg('Outline: ' + OutlineModeName(OutlineView.Mode) + ' view.');
end;

procedure CmdOutlineTree;
begin
  if OutlineView = nil then Exit;
  OutlineView.Mode := omTree;
end;

procedure CmdOutlineList;
begin
  if OutlineView = nil then Exit;
  OutlineView.Mode := omList;
end;

procedure CmdOutlineSortName;
begin
  if OutlineView <> nil then OutlineView.SortByName := True;
end;

procedure CmdOutlineSortLine;
begin
  if OutlineView <> nil then OutlineView.SortByName := False;
end;

procedure CmdOutlineSort;
begin
  if OutlineView = nil then Exit;
  OutlineView.SortByName := not OutlineView.SortByName;
  if OutlineView.SortByName then Msg('Outline: symbols by name.')
  else Msg('Outline: symbols in file order.');
end;

procedure CmdOutlineSearch;
begin
  if OutlineView = nil then Exit;
  if ProjectPane <> nil then ProjectPane.ShowProject;
  OutlineView.FocusFilter;
  Msg('Outline search: type words of the name; Down goes to the results, Enter to the first, Esc clears.');
end;

initialization
  InitCriticalSection(ResultLock);
  SetTSSearchDirs;
  RegisterCommand('view_outline', @CmdViewOutline, 'Open or collapse the outline (the symbols of the current file) in the project pane.');
  RegisterCommand('outline_focus', @CmdOutlineFocus, 'Move to the outline (Enter goes to the symbol, Esc returns).');
  RegisterCommand('outline_refresh', @CmdOutlineRefresh, 'Read the current file''s symbols again.');
  RegisterCommand('outline_goto', @CmdOutlineGoto, 'Go to the symbol chosen in the outline.');
  RegisterCommand('outline_mode', @CmdOutlineMode, 'Switch the outline between the tree of files and the list of every symbol by name.');
  RegisterCommand('outline_tree', @CmdOutlineTree, 'Show the outline as a tree: files, with their symbols under them.');
  RegisterCommand('outline_list', @CmdOutlineList, 'Show the outline as a list: every symbol by name, with its file.');
  RegisterCommand('outline_sort_name', @CmdOutlineSortName, 'Sort the outline''s symbols by name within each file (right-click the outline).');
  RegisterCommand('outline_sort_line', @CmdOutlineSortLine, 'Show the outline''s symbols in the order they come in the file.');
  RegisterCommand('outline_sort', @CmdOutlineSort, 'Switch the outline between symbols by name and in file order.');
  RegisterCommand('outline_search', @CmdOutlineSearch, 'Move to the outline''s search box (narrows the tree or the list as you type).');
finalization
  WaitForWorkers(5000);

end.
