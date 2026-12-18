unit lsp;

{ Language servers (LSP) in the editor.

  A language names its servers in its definition (lang.define's `lsp`
  field; the bundled plugins set gopls, clangd, pyright...). When a file of
  that language is open, otb starts the first of them that is installed,
  once per project root (found from the root markers, e.g. go.mod or .git),
  in the background. The server then indexes the project itself. Open
  buffers are kept in sync with it (the whole text, a moment after typing
  stops), and the commands here ask it things:

    goto_definition, goto_declaration, goto_type_definition,
    goto_implementation, find_references, symbol_info, go_back, go_forward

  The problems servers report (publishDiagnostics) go to diagnostics.pas,
  which marks them in the text.

  Ctrl+click on a name that has tags lists the places to go to: what the
  file's server can look up, then the tags (goto_options). On any other name
  it goes to the definition. The editor's context menu offers what the file's
  server can do. Without a server,
  goto_definition falls back to a ctags tags file.

  Everything runs on the main thread from a timer (lspclient's threads only
  read the pipes), so no request ever blocks the editor. }

{$mode objfpc}{$H+}
{ event handlers and callbacks keep their signatures, used or not }
{$WARN 5024 OFF}

interface

uses
  Classes, SysUtils;

var
  { app.option("lsp"): start language servers at all }
  LspEnabled: Boolean = True;

{ starts the timer and the context menu (once the main form is up) }
procedure LspInit;
{ stops every server (at exit) }
procedure LspShutdown;
{ stops the servers; they start again for the open files }
procedure LspRestart;
{ one line per server: "gopls  ready  /home/me/proj  3 files" }
procedure LspStatus(List: TStrings);
{ runs the event loop until no server is starting and no request is
  waiting, or Ms pass; True if everything settled (for scripts and tests) }
function LspWait(Ms: Integer): Boolean;
{ the project whose include directories apply to the current file: the root
  its language server (one that takes them) would have; else the project
  pane's folder, else the directory otb started in }
function LspIncludeRoot: string;
{ stops the servers of project Root that take include directories; they
  start again (with the new ones) for the open files. Returns how many. }
function LspRestartIncludes(const Root: string): Integer;

implementation

uses
  Math, StrUtils, LazUTF8, LazFileUtils, Forms, Controls, ExtCtrls, Menus,
  fpjson, jsonparser, SynEdit, extdeps,
  lspclient, flashmark, buffers, languages, editorframe, edcore, commands, cmdextra,
  msgpane, projpane, cmdbrief, cmdtools, tagindex, tagdlg, diagnostics, includes,
  includedlg, context, main;

type
  TLspDoc = class
    Uri, FileName, LangId: string;
    BufId: Integer;
    Version: Integer;
    Stamp: Int64;
    DirtySince: QWord;     // when an unsent change was first seen (0: none)
    Modified: Boolean;
  end;

  TLspKind = (lkDefinition, lkDeclaration, lkTypeDefinition, lkImplementation,
    lkReferences, lkHover);

  { a server for one project root, with the documents it has open }
  TLspSession = class(TLspServer)
  public
    Key: string;              // command + root
    Settings: TJSONData;      // for workspace/configuration (nil: none)
    InitOptions: string;
    IncludeOption: string;    // the init option that got the project's include dirs
    Caps: TJSONObject;        // the server's capabilities (after initialize)
    Utf8: Boolean;            // positions count bytes (else UTF-16 units)
    SyncKind: Integer;        // textDocumentSync: 0 none, 1 full, 2 incremental
    Docs: TList;
    Progress: TStringList;    // token = title of what is in progress
    Reported: Boolean;        // its failure went to the Errors tab
    constructor Create(const ACommand: string; const AArgs: array of string; const ARoot: string);
    destructor Destroy; override;
    function DocOf(BufId: Integer): TLspDoc;
    function Can(const Provider: string): Boolean;
    function StateText: string;
  end;

  TLspAction = record
    Kind: TLspKind;
    Session: TLspSession;
    BufId: Integer;
    Line, Col: Integer;    // 0-based line, 1-based byte column
    Word: string;
  end;

  { the timer, the menus and the protocol events (methods, for the events) }
  TLspManager = class
  private
    FTimer: TTimer;
    FMenu: TPopupMenu;
    FBusy: Boolean;
    procedure Tick(Sender: TObject);
    procedure MenuPopup(Sender: TObject);
    procedure MenuClick(Sender: TObject);
  public
    procedure Initialized(Server: TLspServer; Result: TJSONData; const Error: string; Tag: PtrInt);
    procedure Answer(Server: TLspServer; Result: TJSONData; const Error: string; Tag: PtrInt);
    procedure Notification(Server: TLspServer; const Method: string; Params: TJSONData);
    function ServerRequest(Server: TLspServer; const Method: string; Params: TJSONData;
      out Error: string): TJSONData;
    procedure Log(Server: TLspServer; const Line: string);
  end;

var
  Manager: TLspManager = nil;
  Sessions: TList = nil;          // TLspSession
  Missing: TStringList = nil;     // commands not on the PATH (checked once)
  Pending: TLspAction;            // waits for its server to be ready
  HasPending: Boolean = False;
  Generation: Integer = 0;        // the newest request: older answers are dropped
  RequestKind: TLspKind;
  RequestWord: string;
  Hover: Boolean;

const
  KindNames: array[TLspKind] of string = ('definition', 'declaration',
    'type definition', 'implementation', 'references', 'symbol info');
  KindMethods: array[TLspKind] of string = ('textDocument/definition',
    'textDocument/declaration', 'textDocument/typeDefinition',
    'textDocument/implementation', 'textDocument/references', 'textDocument/hover');
  KindProviders: array[TLspKind] of string = ('definitionProvider',
    'declarationProvider', 'typeDefinitionProvider', 'implementationProvider',
    'referencesProvider', 'hoverProvider');
  SyncDelay = 400;   // ms after the last edit before the text goes out

{ ---- small helpers ---- }

procedure ToMessages(const S: string);
begin
  if MessagePane <> nil then MessagePane.Add(mtMessages, S);
end;

procedure ToConsole(const S: string);
begin
  if MessagePane <> nil then MessagePane.Add(mtConsole, S, False);
end;

procedure ToErrors(const S: string);
begin
  if MessagePane <> nil then MessagePane.Add(mtErrors, S);
end;

{ file:///path, with what a URI cannot hold percent-encoded }
function FileToUri(const FileName: string): string;
var
  S: string;
  C: Char;
begin
  S := ExpandFileName(FileName);
  {$IFDEF WINDOWS}
  S := '/' + StringReplace(S, '\', '/', [rfReplaceAll]);
  {$ENDIF}
  Result := 'file://';
  for C in S do
    if C in ['A'..'Z', 'a'..'z', '0'..'9', '-', '_', '.', '~', '/', ':'] then
      Result := Result + C
    else
      Result := Result + '%' + IntToHex(Ord(C), 2);
end;

function UriToFile(const Uri: string): string;
var
  I: Integer;
  S: string;
begin
  S := Uri;
  if AnsiStartsText('file://', S) then Delete(S, 1, 7) else Exit('');
  Result := '';
  I := 1;
  while I <= Length(S) do
  begin
    if (S[I] = '%') and (I + 2 <= Length(S)) then
    begin
      Result := Result + Chr(StrToIntDef('$' + Copy(S, I + 1, 2), Ord('?')));
      Inc(I, 3);
    end
    else
    begin
      Result := Result + S[I];
      Inc(I);
    end;
  end;
  {$IFDEF WINDOWS}
  if (Length(Result) > 2) and (Result[1] = '/') and (Result[3] = ':') then Delete(Result, 1, 1);
  Result := StringReplace(Result, '/', '\', [rfReplaceAll]);
  {$ENDIF}
end;

{ UTF-16 code units in the first Bytes bytes of S }
function Utf16Len(const S: string; Bytes: Integer): Integer;
var
  I, N: Integer;
  C: Byte;
begin
  Result := 0;
  I := 1;
  N := Min(Bytes, Length(S));
  while I <= N do
  begin
    C := Ord(S[I]);
    if C < $80 then Inc(I)
    else if C < $E0 then Inc(I, 2)
    else if C < $F0 then Inc(I, 3)
    else
    begin
      Inc(I, 4);
      Inc(Result);   // a surrogate pair
    end;
    Inc(Result);
  end;
end;

{ the byte offset (0-based) of UTF-16 unit U in S }
function Utf16ToByte(const S: string; U: Integer): Integer;
var
  I, N: Integer;
  C: Byte;
begin
  I := 1;
  N := 0;
  while (I <= Length(S)) and (N < U) do
  begin
    C := Ord(S[I]);
    if C < $80 then Inc(I)
    else if C < $E0 then Inc(I, 2)
    else if C < $F0 then Inc(I, 3)
    else
    begin
      Inc(I, 4);
      Inc(N);
    end;
    Inc(N);
  end;
  Result := Min(I, Length(S) + 1) - 1;
end;

{ the nearest directory from FileName up holding one of Markers }
function FindRoot(const FileName: string; const Markers: array of string): string;
var
  D, Parent, M: string;
begin
  D := ExtractFileDir(ExpandFileName(FileName));
  repeat
    for M in Markers do
      if FileExists(IncludeTrailingPathDelimiter(D) + M) or
         DirectoryExists(IncludeTrailingPathDelimiter(D) + M) then
        Exit(D);
    Parent := ExtractFileDir(ExcludeTrailingPathDelimiter(D));
    if (Parent = D) or (Parent = '') then Break;
    D := Parent;
  until False;
  // no marker: the project pane's folder if the file is in it, else its own
  if (ProjectPane <> nil) and (ProjectPane.Root <> '') and
     AnsiStartsStr(IncludeTrailingPathDelimiter(ProjectPane.Root), ExpandFileName(FileName)) then
    Result := ExcludeTrailingPathDelimiter(ProjectPane.Root)
  else
    Result := ExtractFileDir(ExpandFileName(FileName));
end;

function JsonOrNil(const S: string): TJSONData;
begin
  Result := nil;
  if Trim(S) = '' then Exit;
  try
    Result := GetJSON(S);
  except
    Result := nil;
  end;
end;

{ ---- TLspSession ---- }

constructor TLspSession.Create(const ACommand: string; const AArgs: array of string;
  const ARoot: string);
begin
  inherited Create(ACommand, AArgs, ARoot);
  Docs := TList.Create;
  Progress := TStringList.Create;
  SyncKind := 1;
end;

destructor TLspSession.Destroy;
var
  I: Integer;
begin
  for I := 0 to Docs.Count - 1 do TObject(Docs[I]).Free;
  Docs.Free;
  Progress.Free;
  Caps.Free;
  Settings.Free;
  inherited Destroy;
end;

function TLspSession.DocOf(BufId: Integer): TLspDoc;
var
  I: Integer;
begin
  for I := 0 to Docs.Count - 1 do
    if TLspDoc(Docs[I]).BufId = BufId then Exit(TLspDoc(Docs[I]));
  Result := nil;
end;

function TLspSession.Can(const Provider: string): Boolean;
var
  D: TJSONData;
begin
  Result := False;
  if (Caps = nil) or (State <> lsReady) then Exit;
  D := Caps.Find(Provider);
  if D = nil then Exit;
  // true, or an options object
  Result := (D.JSONType = jtObject) or ((D.JSONType = jtBoolean) and D.AsBoolean);
end;

function TLspSession.StateText: string;
begin
  case State of
    lsStarting: Result := 'starting';
    lsReady:
      if Progress.Count > 0 then
        Result := 'ready, ' + Progress.ValueFromIndex[Progress.Count - 1]
      else
        Result := 'ready';
    lsFailed: Result := 'failed: ' + Error;
    lsStopped: Result := 'stopped';
  else
    Result := 'new';
  end;
end;

{ ---- sessions ---- }

function FindSession(const Key: string): TLspSession;
var
  I: Integer;
begin
  for I := 0 to Sessions.Count - 1 do
    if TLspSession(Sessions[I]).Key = Key then Exit(TLspSession(Sessions[I]));
  Result := nil;
end;

{ the init options D (nil: none yet) with the project's include directories
  added to its array Key as -I flags (after any the plugin gave) }
function WithIncludeDirs(D: TJSONData; const Key, Root: string): TJSONData;
var
  Dirs: TStringArray;
  O: TJSONObject;
  A: TJSONArray;
  I: Integer;
begin
  Result := D;
  Dirs := ProjectIncludeDirs(Root);
  if Length(Dirs) = 0 then Exit;
  if (Result = nil) or not (Result is TJSONObject) then
  begin
    Result.Free;
    Result := TJSONObject.Create;
  end;
  O := TJSONObject(Result);
  I := O.IndexOfName(Key);
  if (I >= 0) and (O.Items[I] is TJSONArray) then A := TJSONArray(O.Items[I])
  else
  begin
    if I >= 0 then O.Delete(I);
    A := TJSONArray.Create;
    O.Add(Key, A);
  end;
  for I := 0 to High(Dirs) do A.Add('-I' + Dirs[I]);
  ToMessages(Format('Include directories for %s: %d (%s)', [Root, Length(Dirs), IncludesFile(Root)]));
end;

function StartSession(const Cfg: TLspConfig; const Root, Key: string): TLspSession;
var
  P, Caps, TD, Sync, W, G, F: TJSONObject;
  A: TJSONArray;
  Err: string;
  D: TJSONData;
begin
  Result := TLspSession.Create(Cfg.Command, Cfg.Args, Root);
  Result.Key := Key;
  Result.InitOptions := Cfg.InitOptions;
  Result.IncludeOption := Cfg.IncludeOption;
  Result.Settings := JsonOrNil(Cfg.Settings);
  Result.OnNotification := @Manager.Notification;
  Result.OnServerRequest := @Manager.ServerRequest;
  Result.OnLog := @Manager.Log;
  Sessions.Add(Result);
  if not Result.Start(Err) then
  begin
    Result.State := lsFailed;
    Result.Error := Err;
    ToErrors('Language server ' + Err);
    Result.Reported := True;
    Exit;
  end;
  ToMessages(Format('%s started for %s', [Result.Name, Root]));

  P := TJSONObject.Create;
  P.Add('processId', GetProcessID);
  F := TJSONObject.Create;
  F.Add('name', 'otb');
  P.Add('clientInfo', F);
  P.Add('rootUri', FileToUri(Root));
  P.Add('rootPath', Root);
  A := TJSONArray.Create;
  F := TJSONObject.Create;
  F.Add('uri', FileToUri(Root));
  F.Add('name', ExtractFileName(Root));
  A.Add(F);
  P.Add('workspaceFolders', A);
  D := JsonOrNil(Cfg.InitOptions);
  if Cfg.IncludeOption <> '' then D := WithIncludeDirs(D, Cfg.IncludeOption, Root);
  if D <> nil then P.Add('initializationOptions', D);

  Caps := TJSONObject.Create;
  G := TJSONObject.Create;
  G.Add('positionEncodings', TJSONArray.Create(['utf-8', 'utf-16']));
  Caps.Add('general', G);
  W := TJSONObject.Create;
  W.Add('workDoneProgress', True);
  Caps.Add('window', W);
  W := TJSONObject.Create;
  W.Add('configuration', True);
  W.Add('workspaceFolders', True);
  Caps.Add('workspace', W);
  TD := TJSONObject.Create;
  Sync := TJSONObject.Create;
  Sync.Add('didSave', True);
  TD.Add('synchronization', Sync);
  TD.Add('definition', TJSONObject.Create(['linkSupport', True]));
  TD.Add('declaration', TJSONObject.Create(['linkSupport', True]));
  TD.Add('typeDefinition', TJSONObject.Create(['linkSupport', True]));
  TD.Add('implementation', TJSONObject.Create(['linkSupport', True]));
  TD.Add('references', TJSONObject.Create);
  TD.Add('hover', TJSONObject.Create(['contentFormat', TJSONArray.Create(['plaintext', 'markdown'])]));
  TD.Add('publishDiagnostics', TJSONObject.Create);
  Caps.Add('textDocument', TD);
  P.Add('capabilities', Caps);
  Result.Request('initialize', P, @Manager.Initialized);
end;

{ the session for a buffer: started if needed; nil if it has none }
function SessionFor(B: TBuffer; Start: Boolean): TLspSession;
var
  Lang: TLanguage;
  I: Integer;
  Root, Key: string;
  AllMissing: Boolean;
begin
  Result := nil;
  if (B = nil) or (B.FileName = '') or B.IsLarge then Exit;
  Lang := B.Language;
  if (Lang = nil) or (Length(Lang.Lsp) = 0) then Exit;
  AllMissing := True;
  for I := 0 to High(Lang.Lsp) do
  begin
    if Missing.IndexOf(Lang.Lsp[I].Command) >= 0 then Continue;
    if FindProgram(Lang.Lsp[I].Command) = '' then
    begin
      Missing.Add(Lang.Lsp[I].Command);
      Continue;
    end;
    AllMissing := False;
    Root := FindRoot(B.FileName, Lang.Lsp[I].RootMarkers);
    Key := Lang.Lsp[I].Command + #0 + Root;
    Result := FindSession(Key);
    if (Result = nil) and Start and LspEnabled then
      Result := StartSession(Lang.Lsp[I], Root, Key);
    // a server that failed: the next one in the list, if any
    if (Result <> nil) and (Result.State in [lsFailed, lsStopped]) then
    begin
      Result := nil;
      Continue;
    end;
    Exit;
  end;
  // none of the language's servers is installed: tell the user (once)
  if AllMissing and Start then NoteServerMissing(Lang);
end;

function LangIdOf(B: TBuffer): string;
var
  Lang: TLanguage;
  I: Integer;
begin
  Lang := B.Language;
  Result := '';
  if Lang = nil then Exit;
  for I := 0 to High(Lang.Lsp) do
    if Lang.Lsp[I].LanguageId <> '' then Exit(Lang.Lsp[I].LanguageId);
  Result := Lang.Id;
end;

function DocParams(Doc: TLspDoc): TJSONObject;
begin
  Result := TJSONObject.Create(['uri', Doc.Uri]);
end;

procedure OpenDoc(S: TLspSession; B: TBuffer);
var
  Doc: TLspDoc;
  P, T: TJSONObject;
begin
  Doc := TLspDoc.Create;
  Doc.Uri := FileToUri(B.FileName);
  Doc.FileName := B.FileName;
  Doc.BufId := B.Id;
  Doc.LangId := LangIdOf(B);
  Doc.Version := 1;
  Doc.Stamp := B.Master.ChangeStamp;
  Doc.Modified := B.Modified;
  S.Docs.Add(Doc);
  T := TJSONObject.Create;
  T.Add('uri', Doc.Uri);
  T.Add('languageId', Doc.LangId);
  T.Add('version', Doc.Version);
  T.Add('text', B.Master.Lines.Text);
  P := TJSONObject.Create;
  P.Add('textDocument', T);
  S.Notify('textDocument/didOpen', P);
end;

procedure CloseDoc(S: TLspSession; Doc: TLspDoc);
var
  P: TJSONObject;
begin
  P := TJSONObject.Create;
  P.Add('textDocument', DocParams(Doc));
  S.Notify('textDocument/didClose', P);
  S.Docs.Remove(Doc);
  Doc.Free;
end;

procedure SendChange(S: TLspSession; B: TBuffer; Doc: TLspDoc);
var
  P, T: TJSONObject;
  A: TJSONArray;
begin
  Doc.Stamp := B.Master.ChangeStamp;
  Doc.DirtySince := 0;
  if S.SyncKind = 0 then Exit;
  Inc(Doc.Version);
  T := TJSONObject.Create;
  T.Add('uri', Doc.Uri);
  T.Add('version', Doc.Version);
  P := TJSONObject.Create;
  P.Add('textDocument', T);
  // the whole text, with no range: valid for full and incremental sync
  A := TJSONArray.Create;
  A.Add(TJSONObject.Create(['text', B.Master.Lines.Text]));
  P.Add('contentChanges', A);
  S.Notify('textDocument/didChange', P);
end;

{ brings the server's copy of B up to date (Now: send any change at once) }
procedure SyncBuffer(S: TLspSession; B: TBuffer; Now: Boolean);
var
  Doc: TLspDoc;
  P: TJSONObject;
begin
  if S.State <> lsReady then Exit;
  Doc := S.DocOf(B.Id);
  if (Doc <> nil) and (Doc.FileName <> B.FileName) then
  begin
    CloseDoc(S, Doc);   // saved under another name
    Doc := nil;
  end;
  if Doc = nil then
  begin
    OpenDoc(S, B);
    Exit;
  end;
  if B.Master.ChangeStamp <> Doc.Stamp then
  begin
    if Doc.DirtySince = 0 then Doc.DirtySince := GetTickCount64;
    if Now or (GetTickCount64 - Doc.DirtySince >= SyncDelay) then SendChange(S, B, Doc);
  end;
  if Doc.Modified and not B.Modified and (Doc.DirtySince = 0) then
  begin
    P := TJSONObject.Create;
    P.Add('textDocument', DocParams(Doc));
    S.Notify('textDocument/didSave', P);
  end;
  Doc.Modified := B.Modified;
end;

{ ---- requests from the commands ---- }

function ActiveBuffer: TBuffer;
begin
  Result := nil;
  if (MainForm <> nil) and (MainForm.ActiveFrame <> nil) then
    Result := MainForm.ActiveFrame.Buffer;
end;

procedure SendAction(const A: TLspAction);
var
  B: TBuffer;
  P, Ctx: TJSONObject;
  Doc: TLspDoc;
  Ch: Integer;
  LineText: string;
begin
  B := MainForm.Buffers.FindById(A.BufId);
  if B = nil then Exit;
  SyncBuffer(A.Session, B, True);
  Doc := A.Session.DocOf(B.Id);
  if Doc = nil then Exit;
  LineText := B.LineText(A.Line + 1);
  if A.Session.Utf8 then Ch := A.Col - 1 else Ch := Utf16Len(LineText, A.Col - 1);
  P := TJSONObject.Create;
  P.Add('textDocument', DocParams(Doc));
  P.Add('position', TJSONObject.Create(['line', A.Line, 'character', Ch]));
  if A.Kind = lkReferences then
  begin
    Ctx := TJSONObject.Create(['includeDeclaration', True]);
    P.Add('context', Ctx);
  end;
  Inc(Generation);
  RequestKind := A.Kind;
  RequestWord := A.Word;
  A.Session.Request(KindMethods[A.Kind], P, @Manager.Answer, Generation);
  if A.Kind <> lkHover then
    Msg(Format('Looking up the %s of "%s"...', [KindNames[A.Kind], A.Word]));
end;

{ a request at the caret; False if the buffer has no server }
function AskAtCaret(Kind: TLspKind): Boolean;
var
  B: TBuffer;
  S: TLspSession;
  A: TLspAction;
  P: TPoint;
begin
  B := ActiveBuffer;
  S := SessionFor(B, True);
  if S = nil then Exit(False);
  Result := True;
  P := Ed.LogicalCaretXY;
  A.Kind := Kind;
  A.Session := S;
  A.BufId := B.Id;
  A.Line := CurLine - 1;
  A.Col := P.X;
  A.Word := WordAtCaret;
  if S.State = lsStarting then
  begin
    Pending := A;
    HasPending := True;
    Msg(Format('%s is starting; the %s follows when it is ready.', [S.Name, KindNames[Kind]]));
  end
  else if (Kind <> lkHover) and not S.Can(KindProviders[Kind]) then
    Msg(Format('%s cannot look up %s.', [S.Name, KindNames[Kind]]))
  else
    SendAction(A);
end;

type
  TLoc = record
    FileName: string;
    Line, Char: Integer;   // 0-based, in the server's units
  end;
  TLocs = array of TLoc;

procedure AddLoc(var L: TLocs; D: TJSONData);
var
  O, R: TJSONObject;
  Uri: string;
  N: Integer;
  S: TJSONData;
begin
  if not (D is TJSONObject) then Exit;
  O := TJSONObject(D);
  // Location {uri, range} or LocationLink {targetUri, targetSelectionRange}
  Uri := O.Get('uri', O.Get('targetUri', ''));
  S := O.Find('targetSelectionRange');
  if S = nil then S := O.Find('range');
  if (Uri = '') or not (S is TJSONObject) then Exit;
  R := TJSONObject(S).Find('start') as TJSONObject;
  if R = nil then Exit;
  N := Length(L);
  SetLength(L, N + 1);
  L[N].FileName := UriToFile(Uri);
  L[N].Line := R.Get('line', 0);
  L[N].Char := R.Get('character', 0);
end;

function LineOfFile(const FileName: string; Line: Integer): string;
var
  B: TBuffer;
  SL: TStringList;
begin
  Result := '';
  B := MainForm.Buffers.FindByFile(FileName);
  if B <> nil then Exit(B.LineText(Line + 1));
  SL := TStringList.Create;
  try
    try
      SL.LoadFromFile(FileName);
      if Line < SL.Count then Result := SL[Line];
    except
    end;
  finally
    SL.Free;
  end;
end;

procedure JumpToJump(const L: TLoc; Utf8: Boolean);
var
  B: TBuffer;
  Col: Integer;
  T: string;
begin
  if not FileExists(L.FileName) then
  begin
    Msg('File not found: ' + L.FileName);
    Exit;
  end;
  PushPosition;
  B := MainForm.OpenBuffer(L.FileName);
  MainForm.ShowBufferInActive(B);
  T := B.LineText(L.Line + 1);
  if Utf8 then Col := Min(L.Char, Length(T)) + 1 else Col := Utf16ToByte(T, L.Char) + 1;
  MoveTo(L.Line + 1, 1);
  Ed.LogicalCaretXY := Point(Col, Ed.CaretY);
  Ed.EnsureCursorPosVisible;
  // the name it arrived at glows, then fades
  FlashWordAt(Ed, Ed.CaretY, Col);
end;

{ a jump: centred when it lands off screen (edcore.BeginJump) }
procedure JumpTo(const L: TLoc; Utf8: Boolean);
begin
  BeginJump;
  try
    JumpToJump(L, Utf8);
  finally
    EndJump;
  end;
end;

function RelName(const FileName, Root: string): string;
begin
  if AnsiStartsStr(IncludeTrailingPathDelimiter(Root), FileName) then
    Result := Copy(FileName, Length(IncludeTrailingPathDelimiter(Root)) + 1, MaxInt)
  else
    Result := FileName;
end;

{ the plain text of a hover result }
function HoverText(D: TJSONData): string;
var
  I: Integer;
begin
  Result := '';
  if D = nil then Exit;
  case D.JSONType of
    jtString: Result := D.AsString;
    jtObject: Result := TJSONObject(D).Get('value', '');
    jtArray:
      for I := 0 to D.Count - 1 do
      begin
        if Result <> '' then Result := Result + LineEnding;
        Result := Result + HoverText(D.Items[I]);
      end;
  end;
end;

procedure ShowHover(Result: TJSONData);
var
  T, Line, First: string;
  L: TStringList;
  I: Integer;
begin
  if Result is TJSONObject then T := HoverText(TJSONObject(Result).Find('contents')) else T := '';
  if Trim(T) = '' then
  begin
    Msg(Format('No information on "%s".', [RequestWord]));
    Exit;
  end;
  // markdown fences out; the first real line on the message line, all of it
  // in the message pane
  L := TStringList.Create;
  try
    L.Text := T;
    First := '';
    for I := L.Count - 1 downto 0 do
      if AnsiStartsStr('```', Trim(L[I])) then L.Delete(I);
    for I := 0 to L.Count - 1 do
    begin
      Line := Trim(L[I]);
      if (Line <> '') and (First = '') then First := Line;
    end;
    ToMessages(TrimRight(L.Text));
    Msg(First);
  finally
    L.Free;
  end;
end;

{ ---- TLspManager: protocol events ---- }

procedure TLspManager.Initialized(Server: TLspServer; Result: TJSONData;
  const Error: string; Tag: PtrInt);
var
  S: TLspSession;
  C, D: TJSONData;
  P: TJSONObject;
begin
  S := TLspSession(Server);
  if (Error <> '') or not (Result is TJSONObject) then
  begin
    S.State := lsFailed;
    if Error <> '' then S.Error := Error else S.Error := 'no answer to initialize';
    ToErrors(Format('Language server %s: %s', [S.Name, S.Error]));
    S.Reported := True;
    Exit;
  end;
  C := TJSONObject(Result).Find('capabilities');
  if C is TJSONObject then S.Caps := TJSONObject(C.Clone) else S.Caps := TJSONObject.Create;
  S.Utf8 := S.Caps.Get('positionEncoding', 'utf-16') = 'utf-8';
  D := S.Caps.Find('textDocumentSync');
  if D <> nil then
    case D.JSONType of
      jtNumber: S.SyncKind := D.AsInteger;
      jtObject: S.SyncKind := TJSONObject(D).Get('change', 1);
    end;
  S.Notify('initialized', TJSONObject.Create);
  if S.Settings <> nil then
  begin
    P := TJSONObject.Create;
    P.Add('settings', S.Settings.Clone);
    S.Notify('workspace/didChangeConfiguration', P);
  end;
  S.State := lsReady;
  ToMessages(Format('%s ready (%s)', [S.Name, S.Root]));
  // the open files go to it on the next tick; a waiting request too
  Tick(nil);
  if HasPending and (Pending.Session = S) then
  begin
    HasPending := False;
    if (Pending.Kind <> lkHover) and not S.Can(KindProviders[Pending.Kind]) then
      Msg(Format('%s cannot look up %s.', [S.Name, KindNames[Pending.Kind]]))
    else
      SendAction(Pending);
  end;
end;

procedure TLspManager.Answer(Server: TLspServer; Result: TJSONData;
  const Error: string; Tag: PtrInt);
var
  S: TLspSession;
  L: TLocs;
  I, R: Integer;
  Items: TStringList;
  Text: string;
begin
  if Tag <> Generation then Exit;   // a newer request was made since
  S := TLspSession(Server);
  if Error <> '' then
  begin
    Msg(Format('%s: %s', [S.Name, Error]));
    Exit;
  end;
  if RequestKind = lkHover then
  begin
    ShowHover(Result);
    Exit;
  end;
  L := nil;
  if Result is TJSONArray then
    for I := 0 to Result.Count - 1 do AddLoc(L, Result.Items[I])
  else if Result <> nil then
    AddLoc(L, Result);
  if Length(L) = 0 then
  begin
    if (RequestKind = lkDefinition) and MainForm.CommandExists('tag_find') then
    begin
      // the server knows nothing: a tags file might
      try
        MainForm.RunCommand('tag_find');
      except
        Msg(Format('No definition found for "%s".', [RequestWord]));
      end;
    end
    else
      Msg(Format('No %s found for "%s".', [KindNames[RequestKind], RequestWord]));
    Exit;
  end;
  if RequestKind = lkReferences then
  begin
    Text := Format('References to "%s": %d found', [RequestWord, Length(L)]) + LineEnding;
    for I := 0 to High(L) do
      Text := Text + Format('%s:%d: %s', [RelName(L[I].FileName, S.Root), L[I].Line + 1,
        Trim(LineOfFile(L[I].FileName, L[I].Line))]) + LineEnding;
    PushPosition;
    ShowResultList('*references*', TrimRight(Text), S.Root);
    Msg(Format('%d references. Ctrl+N / Ctrl+P step through them.', [Length(L)]));
    Exit;
  end;
  if Length(L) = 1 then
  begin
    JumpTo(L[0], S.Utf8);
    Msg(Format('%s: %s:%d', [KindNames[RequestKind], ExtractFileName(L[0].FileName), L[0].Line + 1]));
    Exit;
  end;
  Items := TStringList.Create;
  try
    for I := 0 to High(L) do
      Items.Add(Format('%s:%d: %s', [RelName(L[I].FileName, S.Root), L[I].Line + 1,
        Trim(LineOfFile(L[I].FileName, L[I].Line))]));
    R := MainForm.Choose(Format('%s of "%s" (%d)', [KindNames[RequestKind], RequestWord, Length(L)]),
      Items, 0);
  finally
    Items.Free;
  end;
  if R >= 0 then JumpTo(L[R], S.Utf8);
end;

{ a file's problems (all of them; none clears them) to diagnostics.pas }
procedure PublishDiagnostics(S: TLspSession; P: TJSONObject);
var
  A: TJSONArray;
  O, R, St, En: TJSONObject;
  D: TDiagArray;
  I, N: Integer;
  FN: string;
  C: TJSONData;
begin
  FN := UriToFile(P.Get('uri', ''));
  if FN = '' then Exit;
  D := nil;
  N := 0;
  if P.Find('diagnostics') is TJSONArray then
  begin
    A := TJSONArray(P.Find('diagnostics'));
    SetLength(D, A.Count);
    for I := 0 to A.Count - 1 do
    begin
      if not (A.Items[I] is TJSONObject) then Continue;
      O := TJSONObject(A.Items[I]);
      if not (O.Find('range') is TJSONObject) then Continue;
      R := TJSONObject(O.Find('range'));
      if not (R.Find('start') is TJSONObject) or not (R.Find('end') is TJSONObject) then Continue;
      St := TJSONObject(R.Find('start'));
      En := TJSONObject(R.Find('end'));
      D[N].Line := St.Get('line', 0);
      D[N].Ch := St.Get('character', 0);
      D[N].EndLine := En.Get('line', D[N].Line);
      D[N].EndCh := En.Get('character', D[N].Ch);
      D[N].Severity := O.Get('severity', 1);
      D[N].Message := O.Get('message', '');
      D[N].Source := O.Get('source', '');
      C := O.Find('code');
      if (C <> nil) and not (C is TJSONNull) and not (C is TJSONObject) and
         not (C is TJSONArray) then
        D[N].Code := C.AsString
      else
        D[N].Code := '';
      Inc(N);
    end;
    SetLength(D, N);
  end;
  SetDiagnostics(FN, S.Key, S.Utf8, D);
end;

procedure TLspManager.Notification(Server: TLspServer; const Method: string;
  Params: TJSONData);
var
  S: TLspSession;
  P, V: TJSONObject;
  Kind, Tok, Title, M: string;
  I, Typ: Integer;
begin
  S := TLspSession(Server);
  if not (Params is TJSONObject) then Exit;
  P := TJSONObject(Params);
  if Method = '$/progress' then
  begin
    // indexing and loading, reported as begin / report / end
    if P.Find('value') is TJSONObject then V := TJSONObject(P.Find('value')) else Exit;
    Tok := P.Find('token').AsString;
    Kind := V.Get('kind', '');
    if Kind = 'begin' then
    begin
      Title := V.Get('title', '');
      S.Progress.Values[Tok] := Title;
      ToMessages(Format('%s: %s...', [S.Name, Title]));
    end
    else if Kind = 'report' then
    begin
      I := S.Progress.IndexOfName(Tok);
      M := V.Get('message', '');
      if (I >= 0) and (M <> '') then
        S.Progress.ValueFromIndex[I] := Copy(S.Progress.ValueFromIndex[I], 1,
          Pos(' (', S.Progress.ValueFromIndex[I] + ' (') - 1) + ' (' + M + ')';
    end
    else if Kind = 'end' then
    begin
      I := S.Progress.IndexOfName(Tok);
      if I >= 0 then
      begin
        Title := S.Progress.ValueFromIndex[I];
        if Pos(' (', Title) > 0 then SetLength(Title, Pos(' (', Title) - 1);
        S.Progress.Delete(I);
        ToMessages(Format('%s: %s done', [S.Name, Title]));
      end;
    end;
  end
  else if (Method = 'window/showMessage') or (Method = 'window/logMessage') then
  begin
    Typ := P.Get('type', 4);
    M := Format('[%s] %s', [S.Name, P.Get('message', '')]);
    if Method = 'window/logMessage' then ToConsole(M)
    else if Typ = 1 then ToErrors(M)
    else ToMessages(M);
  end
  else if Method = 'textDocument/publishDiagnostics' then
    PublishDiagnostics(S, P);
end;

{ the part of the settings that a section ("gopls", "python.analysis") names }
function SettingsSection(S: TLspSession; const Section: string): TJSONData;
var
  D: TJSONData;
  Parts: TStringArray;
  Part: string;
begin
  Result := nil;
  if S.Settings = nil then Exit;
  D := S.Settings;
  if Section <> '' then
  begin
    Parts := Section.Split(['.']);
    for Part in Parts do
    begin
      if not (D is TJSONObject) then Exit;
      D := TJSONObject(D).Find(Part);
      if D = nil then Exit;
    end;
  end;
  Result := D.Clone;
end;

function TLspManager.ServerRequest(Server: TLspServer; const Method: string;
  Params: TJSONData; out Error: string): TJSONData;
var
  S: TLspSession;
  A: TJSONArray;
  Items: TJSONData;
  I: Integer;
  V: TJSONData;
begin
  S := TLspSession(Server);
  Error := '';
  Result := nil;
  if Method = 'workspace/configuration' then
  begin
    A := TJSONArray.Create;
    Items := nil;
    if Params is TJSONObject then Items := TJSONObject(Params).Find('items');
    if Items is TJSONArray then
      for I := 0 to Items.Count - 1 do
      begin
        V := nil;
        if Items.Items[I] is TJSONObject then
          V := SettingsSection(S, TJSONObject(Items.Items[I]).Get('section', ''));
        if V = nil then V := TJSONNull.Create;
        A.Add(V);
      end;
    Result := A;
  end
  else if Method = 'workspace/workspaceFolders' then
  begin
    A := TJSONArray.Create;
    A.Add(TJSONObject.Create(['uri', FileToUri(S.Root), 'name', ExtractFileName(S.Root)]));
    Result := A;
  end
  else if Method = 'workspace/applyEdit' then
    Result := TJSONObject.Create(['applied', False])
  else if (Method = 'window/workDoneProgress/create') or
          (Method = 'client/registerCapability') or
          (Method = 'client/unregisterCapability') or
          (Method = 'window/showMessageRequest') or
          (Method = 'workspace/semanticTokens/refresh') or
          (Method = 'workspace/inlayHint/refresh') or
          (Method = 'workspace/diagnostic/refresh') or
          (Method = 'workspace/codeLens/refresh') then
    Result := nil   // null: fine
  else
    Error := 'method not supported: ' + Method;
end;

procedure TLspManager.Log(Server: TLspServer; const Line: string);
begin
  ToConsole(Format('[%s] %s', [TLspServer(Server).Name, Line]));
end;

{ ---- the timer ---- }

procedure TLspManager.Tick(Sender: TObject);
var
  I, J: Integer;
  S: TLspSession;
  B: TBuffer;
  Doc: TLspDoc;
begin
  if FBusy or (MainForm = nil) then Exit;
  FBusy := True;
  try
    DiagnosticsTick;
    for I := Sessions.Count - 1 downto 0 do
    begin
      S := TLspSession(Sessions[I]);
      S.Poll;
      if (S.State = lsFailed) and not S.Reported then
      begin
        ToErrors(Format('Language server %s: %s', [S.Name, S.Error]));
        S.Reported := True;
        ClearServerDiagnostics(S.Key);
        if HasPending and (Pending.Session = S) then
        begin
          HasPending := False;
          Msg(S.Name + ' failed: ' + S.Error);
        end;
      end;
    end;
    if not LspEnabled then Exit;
    // open buffers: start servers, open documents, send edits
    for I := 0 to MainForm.Buffers.Count - 1 do
    begin
      B := MainForm.Buffers[I];
      S := SessionFor(B, True);
      if S <> nil then SyncBuffer(S, B, False);
    end;
    // closed buffers: close their documents
    for I := 0 to Sessions.Count - 1 do
    begin
      S := TLspSession(Sessions[I]);
      if S.State <> lsReady then Continue;
      for J := S.Docs.Count - 1 downto 0 do
      begin
        Doc := TLspDoc(S.Docs[J]);
        B := MainForm.Buffers.FindById(Doc.BufId);
        if (B = nil) or (SessionFor(B, False) <> S) then CloseDoc(S, Doc);
      end;
    end;
  finally
    FBusy := False;
  end;
end;

{ ---- the context menu ---- }

type
  TMenuEntry = record
    Caption, Command: string;
    Kind: TLspKind;
  end;

const
  MenuEntries: array[0..5] of TMenuEntry = (
    (Caption: 'Go to &Definition'; Command: 'goto_definition'; Kind: lkDefinition),
    (Caption: 'Go to D&eclaration'; Command: 'goto_declaration'; Kind: lkDeclaration),
    (Caption: 'Go to &Type Definition'; Command: 'goto_type_definition'; Kind: lkTypeDefinition),
    (Caption: 'Go to &Implementation'; Command: 'goto_implementation'; Kind: lkImplementation),
    (Caption: 'Find &References'; Command: 'find_references'; Kind: lkReferences),
    (Caption: '&Symbol Info'; Command: 'symbol_info'; Kind: lkHover));

{ the main menu's submenu that has an item running Cmd (nil: none) }
function MenuWith(Parent: TMenuItem; const Cmd: string): TMenuItem;
var
  I: Integer;
begin
  Result := nil;
  if Parent = nil then Exit;
  for I := 0 to Parent.Count - 1 do
  begin
    if Parent[I].Count > 0 then
    begin
      Result := MenuWith(Parent[I], Cmd);
      if Result <> nil then Exit;
    end
    else if MainForm.MenuBar.CommandOf(Parent[I]) = Cmd then
      Exit(Parent);
  end;
end;

procedure TLspManager.MenuPopup(Sender: TObject);
var
  B: TBuffer;
  S: TLspSession;
  Lang: TLanguage;
  It: TMenuItem;
  I: Integer;
  Head, K: string;

  procedure Add(const ACaption, ACommand: string; AEnabled: Boolean;
    AParent: TMenuItem = nil);
  begin
    It := TMenuItem.Create(FMenu);
    It.Caption := ACaption;
    It.Hint := ACommand;
    It.Enabled := AEnabled;
    if ACommand <> '' then
    begin
      It.OnClick := @MenuClick;
      K := MainForm.KeyForCommand(ACommand);
      if K <> '' then It.Caption := It.Caption + #9 + K;
    end;
    if AParent <> nil then AParent.Add(It) else FMenu.Items.Add(It);
  end;

  { with a block marked: what folding does with it, and the whole Folding
    menu (as the main menu has it) }
  procedure AddFolding;
  var
    Fm, Sub: TMenuItem;
    J: Integer;
    C: string;
  begin
    Add('&Fold Marked Block', 'fold_block', True);
    Add('Add Fold &Rule from Block...', 'fold_rule_add', True);
    Fm := MenuWith(MainForm.MenuBar.Root, 'fold_block');
    if Fm <> nil then
    begin
      Sub := TMenuItem.Create(FMenu);
      Sub.Caption := StripHotkey(Fm.Caption);
      FMenu.Items.Add(Sub);
      for J := 0 to Fm.Count - 1 do
      begin
        C := MainForm.MenuBar.CommandOf(Fm[J]);
        if Fm[J].IsLine then Add('-', '', True, Sub)
        else if C <> '' then
          // the caption without the key the main menu shows after a tab
          Add(Copy(Fm[J].Caption, 1, Pos(#9, Fm[J].Caption + #9) - 1), C, True, Sub);
      end;
    end;
    Add('-', '', True);
  end;

begin
  FMenu.Items.Clear;
  // right-clicked on the gutter, or near the left edge with it off
  // (editorframe.pas); the item runs toggle_gutter (Settings > Editor > Gutter)
  case ContextGutter of
    cgHide: Add('Hide &Gutter', 'toggle_gutter', True);
    cgShow: Add('Show &Gutter', 'toggle_gutter', True);
  end;
  if ContextGutter <> cgNone then Add('-', '', True);
  ContextGutter := cgNone;
  if (MainForm.ActiveFrame <> nil) and (HasSelection or (MarkMode <> mmNone)) then
    AddFolding;
  B := ActiveBuffer;
  S := SessionFor(B, True);
  if B <> nil then Lang := B.Language else Lang := nil;
  // what the language has, as a heading
  if S <> nil then Head := S.Name + ': ' + S.StateText
  else if (Lang <> nil) and (Length(Lang.Lsp) > 0) then
  begin
    Head := Lang.Lsp[0].Command;
    for I := 1 to High(Lang.Lsp) do Head := Head + ' / ' + Lang.Lsp[I].Command;
    Head := Format('No language server for %s (install %s)', [Lang.Name, Head]);
  end
  else if Lang <> nil then Head := Format('No language server for %s', [Lang.Name])
  else Head := '';
  if not LspEnabled then Head := 'Language servers are off';
  if Head <> '' then Add(Head, '', False);
  for I := 0 to High(MenuEntries) do
    if (S <> nil) and ((S.State = lsStarting) or S.Can(KindProviders[MenuEntries[I].Kind])) then
      Add(MenuEntries[I].Caption, MenuEntries[I].Command, True)
    else if (I = 0) and (S = nil) then
      Add(MenuEntries[I].Caption, MenuEntries[I].Command, True);   // tags may do
  Add('Go &Back', 'go_back', True);
  if Length(ForwardStack) > 0 then Add('Go &Forward', 'go_forward', True);
  Add('-', '', True);
  Add('Cu&t', 'cut', True);
  Add('&Copy', 'copy', True);
  Add('&Paste', 'paste', True);
end;

procedure TLspManager.MenuClick(Sender: TObject);
begin
  MainForm.MenuCommand(TMenuItem(Sender).Hint, StripHotkey(TMenuItem(Sender).Caption));
end;

{ ---- links: Ctrl+hover underlines a name, Ctrl+click goes to it ---- }

const
  HoverKeep = 2000;   // ms

var
  HoverFile, HoverWord: string;
  HoverTime: QWord = 0;
  HoverHas: Boolean;

{ asked with every mouse move: the last answer is kept for a moment }
function HasTags(const FileName, Word: string): Boolean;
begin
  if Word = '' then Exit(False);
  if (HoverTime = 0) or (FileName <> HoverFile) or (Word <> HoverWord) or
     (GetTickCount64 - HoverTime > HoverKeep) then
  begin
    HoverHas := Length(LookupTags(KnownTagFiles(FileName), Word)) > 0;
    HoverFile := FileName;
    HoverWord := Word;
    HoverTime := GetTickCount64;   // after the lookup, which may be slow
  end;
  Result := HoverHas;
end;

function LinkAllowed(Frame: TEditorFrame; Col, Line: Integer): Boolean;
var
  S: TLspSession;
begin
  S := SessionFor(Frame.Buffer, False);
  // a server still starting cannot say yet; the request waits for it
  Result := ((S <> nil) and ((S.State = lsStarting) or S.Can('definitionProvider'))) or
    HasTags(Frame.Buffer.FileName, Frame.Editor.GetWordAtRowCol(Point(Col, Line)));
end;

procedure LinkClicked(Frame: TEditorFrame);
begin
  // once the editor is done with the click: a list may come up
  MainForm.MenuCommand('goto_options', 'Go to');
end;

{ ---- commands ---- }

procedure CmdGotoDefinition;
begin
  if not AskAtCaret(lkDefinition) then
  begin
    // no server for this file: a tags file, if there is one
    if MainForm.CommandExists('tag_find') then MainForm.RunCommand('tag_find')
    else Msg('No language server for this file.');
  end;
end;

procedure NeedServer(Kind: TLspKind);
var
  B: TBuffer;
  Lang: TLanguage;
begin
  if AskAtCaret(Kind) then Exit;
  B := ActiveBuffer;
  if B <> nil then Lang := B.Language else Lang := nil;
  if (Lang <> nil) and (Length(Lang.Lsp) > 0) then
    Msg(Format('No language server for %s: install %s.', [Lang.Name, Lang.Lsp[0].Command]))
  else
    Msg('No language server for this file.');
end;

procedure CmdGotoDeclaration; begin NeedServer(lkDeclaration); end;
procedure CmdGotoTypeDefinition; begin NeedServer(lkTypeDefinition); end;
procedure CmdGotoImplementation; begin NeedServer(lkImplementation); end;
procedure CmdFindReferences; begin NeedServer(lkReferences); end;
procedure CmdSymbolInfo; begin NeedServer(lkHover); end;

{ the places the name at the caret can lead to: what the server can look up,
  then the name's tags. A single place is gone to at once. }
procedure CmdGotoOptions;
const
  Captions: array[lkDefinition..lkReferences] of string = ('Definition',
    'Declaration', 'Type definition', 'Implementation', 'References');
var
  Files: TStringArray;
  A: TTagEntries;
  S: TLspSession;
  K: TLspKind;
  Kinds: array of TLspKind;
  Items: TStringList;
  Footer: TTagFooter;
  I, R: Integer;
  W, Base: string;
begin
  W := WordAtCaret;
  if W = '' then
  begin
    Msg('No word at the cursor.');
    Exit;
  end;
  Files := ActiveTagFiles;
  A := LookupTags(Files, W);
  if Length(A) = 0 then
  begin
    CmdGotoDefinition;
    Exit;
  end;
  Kinds := nil;
  S := SessionFor(ActiveBuffer, True);
  Items := TStringList.Create;
  Footer := TTagFooter.Create;
  try
    if S <> nil then
      for K := Low(Captions) to High(Captions) do
        if S.Can(KindProviders[K]) then
        begin
          SetLength(Kinds, Length(Kinds) + 1);
          Kinds[High(Kinds)] := K;
          Items.Add(Format('%s (%s)', [Captions[K], S.Name]));
        end;
    Base := IncludeTrailingPathDelimiter(TagSourceDir(Files[0]));
    for I := 0 to High(A) do Items.Add(TagLine(A[I], Base));
    R := 0;
    if Items.Count > 1 then
    begin
      Footer.First := Length(Kinds);
      Footer.Tags := A;
      R := MainForm.Choose(Format('Go to "%s"', [W]), Items, 0, @Footer.Text);
    end;
  finally
    Footer.Free;
    Items.Free;
  end;
  if R < 0 then Exit;
  if R < Length(Kinds) then AskAtCaret(Kinds[R])
  else if R - Length(Kinds) <= High(A) then GotoTagOf(A, R - Length(Kinds));
end;

procedure CmdGoBack;
begin
  if not PopPosition then Msg('Nothing to go back to.');
end;

procedure CmdGoForward;
begin
  if not GoForward then Msg('Nothing to go forward to.');
end;

procedure CmdLspStatus;
var
  L: TStringList;
  I: Integer;
begin
  L := TStringList.Create;
  try
    LspStatus(L);
    if L.Count = 0 then
    begin
      Msg('No language servers running.');
      Exit;
    end;
    for I := 0 to L.Count - 1 do ToMessages(L[I]);
    Msg(L[0] + IfThen(L.Count > 1, Format(' (and %d more: see Messages)', [L.Count - 1]), ''));
  finally
    L.Free;
  end;
end;

procedure CmdLspRestart;
begin
  LspRestart;
  Msg('Language servers restarted.');
end;

{ ---- the interface ---- }

procedure LspInit;
begin
  if Manager <> nil then Exit;
  Manager := TLspManager.Create;
  Manager.FTimer := TTimer.Create(nil);
  Manager.FTimer.Interval := 150;
  Manager.FTimer.OnTimer := @Manager.Tick;
  Manager.FMenu := TPopupMenu.Create(nil);
  Manager.FMenu.OnPopup := @Manager.MenuPopup;
  EditorContextMenu := Manager.FMenu;
  EditorLinkAllowed := @LinkAllowed;
  EditorLinkClick := @LinkClicked;
  Manager.FTimer.Enabled := True;
end;

procedure StopAll;
var
  I: Integer;
begin
  for I := 0 to Sessions.Count - 1 do
  begin
    TLspSession(Sessions[I]).Stop;
    TLspSession(Sessions[I]).Free;
  end;
  Sessions.Clear;
  Missing.Clear;
  HasPending := False;
end;

procedure LspShutdown;
begin
  if Manager = nil then Exit;
  Manager.FTimer.Enabled := False;
  StopAll;
end;

procedure LspRestart;
begin
  StopAll;
  ClearServerDiagnostics('');   // they come again from the new servers
end;

function LspIncludeRoot: string;
var
  F: TEditorFrame;
  B: TBuffer;
  Lang: TLanguage;
  I: Integer;
begin
  F := MainForm.ActiveFrame;
  B := nil;
  if F <> nil then B := F.Buffer;
  if (B <> nil) and (B.FileName <> '') and (B.Language <> nil) then
  begin
    Lang := B.Language;
    for I := 0 to High(Lang.Lsp) do
      if Lang.Lsp[I].IncludeOption <> '' then
        Exit(FindRoot(B.FileName, Lang.Lsp[I].RootMarkers));
  end;
  if (ProjectPane <> nil) and (ProjectPane.Root <> '') then
    Result := ExcludeTrailingPathDelimiter(ProjectPane.Root)
  else
    Result := ExcludeTrailingPathDelimiter(context.SessionDir);
end;

function LspRestartIncludes(const Root: string): Integer;
var
  I: Integer;
  S: TLspSession;
begin
  Result := 0;
  for I := Sessions.Count - 1 downto 0 do
  begin
    S := TLspSession(Sessions[I]);
    if (S.IncludeOption = '') or not SameFileName(ExcludeTrailingPathDelimiter(S.Root),
      ExcludeTrailingPathDelimiter(Root)) then Continue;
    ClearServerDiagnostics(S.Key);   // they come again from the new server
    if HasPending and (Pending.Session = S) then HasPending := False;
    S.Stop;
    S.Free;
    Sessions.Delete(I);
    Inc(Result);
  end;
end;

procedure LspStatus(List: TStrings);
var
  I: Integer;
  S: TLspSession;
begin
  List.Clear;
  for I := 0 to Sessions.Count - 1 do
  begin
    S := TLspSession(Sessions[I]);
    List.Add(Format('%s: %s, %s, %d file(s)', [S.Name, S.StateText, S.Root, S.Docs.Count]));
  end;
end;

function LspWait(Ms: Integer): Boolean;
var
  T: QWord;
  I: Integer;
  Busy: Boolean;
begin
  T := GetTickCount64;
  repeat
    Application.ProcessMessages;
    if Manager <> nil then Manager.Tick(nil);
    Busy := HasPending;
    for I := 0 to Sessions.Count - 1 do
      with TLspSession(Sessions[I]) do
        if (State = lsStarting) or ((State = lsReady) and (PendingCount > 0)) then Busy := True;
    if not Busy then Exit(True);
    Sleep(10);
  until GetTickCount64 - T >= QWord(Ms);
  Result := False;
end;

initialization
  Sessions := TList.Create;
  Missing := TStringList.Create;
  RegisterCommand('goto_definition', @CmdGotoDefinition,
    'Go to the definition of the name at the cursor (language server, else ctags).');
  RegisterCommand('goto_options', @CmdGotoOptions,
    'List the places the name at the cursor can lead to (language server and tags) and go to one.');
  RegisterCommand('goto_declaration', @CmdGotoDeclaration, 'Go to the declaration of the name at the cursor.');
  RegisterCommand('goto_type_definition', @CmdGotoTypeDefinition, 'Go to the type of the name at the cursor.');
  RegisterCommand('goto_implementation', @CmdGotoImplementation, 'Go to the implementations of the name at the cursor.');
  RegisterCommand('find_references', @CmdFindReferences, 'List the references to the name at the cursor.');
  RegisterCommand('symbol_info', @CmdSymbolInfo, 'Show what the language server knows of the name at the cursor.');
  RegisterCommand('go_back', @CmdGoBack, 'Return to where the last go-to started.');
  RegisterCommand('go_forward', @CmdGoForward, 'Go forward again to where go_back left.');
  RegisterCommand('lsp_status', @CmdLspStatus, 'Show the language servers and what they are doing.');
  RegisterCommand('lsp_restart', @CmdLspRestart, 'Stop the language servers; they start again for the open files.');

finalization
  if Manager <> nil then
  begin
    Manager.FTimer.Free;
    Manager.FMenu.Free;
    Manager.Free;
  end;
  StopAll;
  Sessions.Free;
  Missing.Free;
end.
