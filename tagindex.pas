unit tagindex;

{ Reads tags, for going to symbols, searching them and filling the outline.

  A tag source is a directory's tags in its context database (context.pas:
  its .otb folder's otb.db, or the central otb.db; taggen.pas puts them
  there), named <dir>/<otb tags> (TagSourceName), or a `tags` file made by
  ctags outside otb. When a directory has both, the database's are used. A
  directory's tags in otb.db can come from two tools, ctags and tree-sitter,
  each with a set of its own: an index has both, and where both have the
  same name on the same line of a file, tree-sitter's (which knows where
  the symbol ends and what it is in).

  LoadTagIndex keeps a source's text and a small record per tag (where its
  name is, which source file it is in); the rest of a tag is taken apart only
  when the tag is wanted. An index never changes once made, is reference
  counted, and is read again when the source has newer tags, so the outline's
  worker thread and the main thread can share one.

  Which sources count: the ones up the tree from the current file, from the
  directory otb was started in and from the project pane's folder, every
  one otb has generated (remembered in ConfigDir/tagfiles) and, with the
  central store, every directory with tags in it. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, StrUtils, Math, Generics.Collections, LazFileUtils;

type
  TTagEntry = record
    Name, FileName: string;    // the source file, absolute
    Pattern: string;           // the line's text ('' when only a line is known)
    WholeLine: Boolean;        // Pattern is the whole line, not its start
    Kind, Scope, Signature: string;
    Line, EndLine: Integer;    // when the tags were made; 0 not known
  end;
  TTagEntries = array of TTagEntry;

  TTagMatch = (tmExact, tmFoldCase, tmPrefix, tmWord, tmInside, tmNone);

  ITagIndex = interface
    function Count: Integer;
    function Entry(I: Integer): TTagEntry;
    function HasFile(const FileName: string): Boolean;
    { the tags of one source file, in the tags file's order }
    function EntriesOf(const FileName: string): TTagEntries;
    procedure ListFiles(List: TStrings);
    function FileCount: Integer;
    function FileOfId(Id: Integer): string;
    function FileIdOf(I: Integer): Integer;
    { how the tag's name matches W (W in lower case, Exact as typed) }
    function MatchName(I: Integer; const W, Exact: string): TTagMatch;
    { the name, or its last part (Bar of TFoo.Bar), is exactly W }
    function IsNamed(I: Integer; const W: string; FoldCase: Boolean): Boolean;
  end;

  { finds the tags of a text that may have changed since they were made }
  TTagResolver = class
  private
    FLines: TStrings;
    FFirst: specialize TDictionary<string, Integer>;
    FNext: array of Integer;
    procedure Build;
  public
    constructor Create(ALines: TStrings);
    destructor Destroy; override;
    { the 1-based line E is on now; its old line with Found False when its
      text is not there any more }
    function Resolve(const E: TTagEntry; out Found: Boolean): Integer;
  end;

  TTagIndexes = array of ITagIndex;

var
  { the tags of files changed since their tags were made (an unsaved edit,
    or a save the tags have not caught up with), made from their text now,
    for files under the given sources (tagfresh.pas). A lookup reads them
    first, and the older tags of those files are passed over. }
  FreshTagIndexes: function(const Sources: TStringArray): TTagIndexes = nil;

{ the index of a tag source; nil when there is none or it cannot be read }
function LoadTagIndex(const FileName: string): ITagIndex;
{ changes whenever the source's tags do ('' none) }
function TagSourceKey(const FileName: string): string;
{ the index of ctags' output, its file names relative to Dir }
function ParseTagsFile(const FileName, Dir: string): ITagIndex;
{ E as a line of a tags file, as ctags writes it (no line break) }
function TagFileLine(const E: TTagEntry): string;
{ an index of Entries (made some other way than ctags: tree-sitter), as if
  ctags had written them; their file names are absolute. It has FileName
  even when Entries is empty, so it stands in for that file's stored tags. }
function TagIndexOf(const FileName: string; const Entries: TTagEntries): ITagIndex;
{ FileName names tags in a context database (not a tags file) }
function IsTagDb(const FileName: string): Boolean;
{ the directory a source's tags are for }
function TagSourceDir(const FileName: string): string;
{ the tag source in a directory ('' none) }
function TagSourceIn(const Dir: string): string;
{ a source got new tags: read it again }
procedure ForgetTagIndex(const FileName: string);

type
  { a background reload finished (main thread); Installed: its new index is
    in use (False: the source was forgotten meanwhile, or could not be read) }
  TTagReloaded = procedure(const FileName: string; Installed: Boolean) of object;

{ reads a source again on a thread, the one in use serving lookups until
  the new one is ready; then Done (main thread). Main thread only. }
procedure ReloadTagIndex(const FileName: string; Done: TTagReloaded);
{ FN is a tags file (or empty), not some other file called tags }
function LooksLikeTags(const FN: string): Boolean;

{ the tag source in D or the nearest directory above it }
function FindTagsFrom(D: string; out Dir: string): string;
{ the sources in the directories above a file, nearest first }
function TagFilesAbove(const FileName: string): TStringArray;
{ all sources in use, those above ForFile first }
function KnownTagFiles(const ForFile: string): TStringArray;
{ remembers a generated source for later sessions }
procedure RememberTagFile(const FileName: string);

{ definitions of exactly Name: from the first of Files that has any (All:
  from every one), else ignoring case and qualifiers }
function LookupTags(const Files: TStringArray; const Name: string;
  All: Boolean = False; Cancel: PBoolean = nil): TTagEntries;
{ the best Max tags for what was typed, of Total. The first word is looked
  for in the names; other words in the names, scopes or file names; a word with
  a slash, or after @, only in the file names. Tags of CurFile come first
  among equals. }
function SearchTags(const Files: TStringArray; const Query, CurFile: string;
  Max: Integer; out Total: Integer): TTagEntries;

{ Bar of TFoo.Bar or Foo::Bar (the name itself when it has no qualifier) }
function TagTail(const Name: string): string;

implementation

uses
  context, cmdextra, projpane;

const
  CacheMax = 16;

type
  TIntDict = specialize TDictionary<string, Integer>;

  TTagPos = record
    Start, NameLen, FileId, Next: Integer;   // Next: in the same source file
  end;

  TTagIndex = class(TInterfacedObject, ITagIndex)
  private
    FText: string;
    FLen: Integer;        // of FText in use, while it is put together
    FDir: string;
    FStamp: string;
    FFromDb: Boolean;     // FText: name, #1 and the fields, a line per tag
    FTags: array of TTagPos;
    FCount: Integer;
    FFiles: TStringList;
    FHead: array of Integer;
    FIds: TIntDict;       // file key -> id
    procedure Parse;
    procedure ReadDb(const FileName: string);
    procedure Append(const S: string);
    function AddFile(const Path: string): Integer;
    procedure AddTag(AStart, ANameLen, AFileId: Integer);
    function DbEntry(I: Integer): TTagEntry;
    function LineOf(I: Integer): string;
    function NameOf(I: Integer): string;
  public
    constructor Create(const FileName, Dir: string);
    { from a tags file's text }
    constructor CreateText(const AText, Dir: string);
    destructor Destroy; override;
    function Count: Integer;
    function Entry(I: Integer): TTagEntry;
    function HasFile(const FileName: string): Boolean;
    function EntriesOf(const FileName: string): TTagEntries;
    procedure ListFiles(List: TStrings);
    function FileCount: Integer;
    function FileOfId(Id: Integer): string;
    function FileIdOf(I: Integer): Integer;
    function MatchName(I: Integer; const W, Exact: string): TTagMatch;
    function IsNamed(I: Integer; const W: string; FoldCase: Boolean): Boolean;
  end;

  TCached = record
    FileName: string;
    Size, Age: Int64;     // a tags file
    Stamp: string;        // a database
    Index: ITagIndex;
    Pinned: Integer;      // reloads running: Index serves as it is
  end;

  { reads a source on a thread for ReloadTagIndex }
  TIndexLoader = class(TThread)
  private
    FFileName: string;
    FEpoch: Integer;
    FIndex: ITagIndex;
    FDone: TTagReloaded;
    FRan: Boolean;        // Finish has run: free to free
    procedure Finish;
  protected
    procedure Execute; override;
  end;

var
  CacheLock: TRTLCriticalSection;
  Cache: array of TCached;
  Epoch: Integer;             // raised by ForgetTagIndex: older reloads lose
  Loaders: TList;             // TIndexLoader running or waiting to finish
  Building: TStringList;      // sources LoadTagIndex is reading now (CacheLock)

function FileKey(const FileName: string): string;
begin
  {$IFDEF WINDOWS}
  Result := LowerCase(StringReplace(FileName, '/', '\', [rfReplaceAll]));
  {$ELSE}
  Result := FileName;
  {$ENDIF}
end;

function TagTail(const Name: string): string;
var
  I: Integer;
begin
  Result := Name;
  for I := Length(Name) - 1 downto 2 do
    if Name[I] in ['.', ':', '/', '\', '#'] then
      Exit(Copy(Name, I + 1, MaxInt));
end;

{ ---- the index ---- }

constructor TTagIndex.Create(const FileName, Dir: string);
var
  F: TFileStream;
begin
  inherited Create;
  FDir := IncludeTrailingPathDelimiter(Dir);
  FFiles := TStringList.Create;
  FIds := TIntDict.Create;
  FFromDb := IsTagDb(FileName);
  if FFromDb then
  begin
    ReadDb(FileName);
    Exit;
  end;
  F := TFileStream.Create(FileName, fmOpenRead or fmShareDenyNone);
  try
    if F.Size > MaxInt - 16 then Exit;
    SetLength(FText, F.Size);
    if F.Size > 0 then F.ReadBuffer(FText[1], F.Size);
  finally
    F.Free;
  end;
  Parse;
end;

constructor TTagIndex.CreateText(const AText, Dir: string);
begin
  inherited Create;
  FDir := IncludeTrailingPathDelimiter(Dir);
  FFiles := TStringList.Create;
  FIds := TIntDict.Create;
  FText := AText;
  Parse;
end;

procedure TTagIndex.Append(const S: string);
begin
  if S = '' then Exit;
  if FLen + Length(S) > Length(FText) then
    SetLength(FText, Max(FLen + Length(S), Length(FText) * 2 + 65536));
  Move(S[1], FText[FLen + 1], Length(S));
  Inc(FLen, Length(S));
end;

function TTagIndex.AddFile(const Path: string): Integer;
var
  Key: string;
begin
  Key := Path;
  if not FilenameIsAbsolute(Key) then Key := FDir + Key;
  Key := ExpandFileName(Key);
  if FIds.TryGetValue(FileKey(Key), Result) then Exit;
  Result := FFiles.Add(Key);
  FIds.Add(FileKey(Key), Result);
  if Result >= Length(FHead) then SetLength(FHead, Result * 2 + 16);
  FHead[Result] := -1;
end;

procedure TTagIndex.AddTag(AStart, ANameLen, AFileId: Integer);
begin
  if FCount >= Length(FTags) then SetLength(FTags, FCount * 2 + 256);
  FTags[FCount].Start := AStart;
  FTags[FCount].NameLen := ANameLen;
  FTags[FCount].FileId := AFileId;
  FTags[FCount].Next := FHead[AFileId];
  FHead[AFileId] := FCount;
  Inc(FCount);
end;

function MetaValue(Db: TCtxDb; const Key: string): string;
var
  St: TCtxStmt;
begin
  Result := '';
  St := Db.Prepare('SELECT value FROM meta WHERE key = ? AND dir = :dir');
  try
    St.Bind(1, Key);
    if St.Step then Result := St.Str(0);
  finally
    St.Free;
  end;
end;

procedure TTagIndex.ReadDb(const FileName: string);
var
  Db: TCtxDb;
  St: TCtxStmt;
  Ids: specialize TDictionary<Int64, Integer>;
  Seen: TIntDict;      // file, name and line of the tags read so far
  Gens: array of Int64;
  G: Integer;
  Id, P: Integer;
  Name, Line, Key: string;
begin
  Ids := specialize TDictionary<Int64, Integer>.Create;
  Seen := nil;
  Db := OpenContextRead(TagSourceDir(FileName));
  if Db = nil then raise Exception.Create('no tags');
  try
    // one generation per tool, whatever is written meanwhile
    Db.Exec('BEGIN');
    FStamp := MetaValue(Db, 'tags_stamp');
    Gens := nil;
    // tree-sitter's first: they win a tie
    St := Db.Prepare('SELECT value FROM meta WHERE key LIKE ''tags_gen_%'' AND dir = :dir' +
      ' ORDER BY key DESC');
    try
      while St.Step do
      begin
        SetLength(Gens, Length(Gens) + 1);
        Gens[High(Gens)] := StrToInt64Def(St.Str(0), -1);
      end;
    finally
      St.Free;
    end;
    if Length(Gens) > 1 then Seen := TIntDict.Create;
    for G := 0 to High(Gens) do
    begin
      Ids.Clear;
      St := Db.Prepare('SELECT id, path FROM tag_files WHERE gen = ? AND dir = :dir');
      try
        St.Bind(1, Gens[G]);
        while St.Step do Ids.AddOrSetValue(St.Int(0), AddFile(St.Str(1)));
      finally
        St.Free;
      end;
      St := Db.Prepare('SELECT file, name, whole, kind, scope, signature, line, end_line,' +
        ' pattern FROM tags WHERE gen = ? AND dir = :dir ORDER BY file, rowid');
      try
        St.Bind(1, Gens[G]);
        while St.Step do
        begin
          if not Ids.TryGetValue(St.Int(0), Id) then Continue;
          Name := St.Str(1);
          Line := St.Str(6);
          if Seen <> nil then
          begin
            Key := IntToStr(Id) + #1 + Name + #1 + Line;
            if G > 0 then
            begin
              if Seen.ContainsKey(Key) then Continue;
            end
            else
              Seen.AddOrSetValue(Key, 0);
          end;
          P := FLen + 1;
          Append(Name + #1 + St.Str(2) + #1 + St.Str(3) + #1 + St.Str(4) + #1 + St.Str(5) +
            #1 + Line + #1 + St.Str(7) + #1 + St.Str(8) + #10);
          AddTag(P, Length(Name), Id);
        end;
      finally
        St.Free;
      end;
    end;
    Db.Exec('COMMIT');
  finally
    Db.Free;
    Ids.Free;
    Seen.Free;
  end;
  SetLength(FText, FLen);
  SetLength(FTags, FCount);
end;

destructor TTagIndex.Destroy;
begin
  FFiles.Free;
  FIds.Free;
  inherited Destroy;
end;

procedure TTagIndex.Parse;
var
  Raw: TIntDict;     // as written in the tags file
  P, Len, E, T1, T2, Id: Integer;
  F, LastF: string;
  LastId: Integer;
begin
  Raw := TIntDict.Create;
  try
    Len := Length(FText);
    P := 1;
    LastF := '';
    LastId := -1;
    while P <= Len do
    begin
      E := P;
      T1 := 0;
      T2 := 0;
      while (E <= Len) and (FText[E] <> #10) do
      begin
        if FText[E] = #9 then
          if T1 = 0 then T1 := E
          else if T2 = 0 then T2 := E;
        Inc(E);
      end;
      if (T1 > P) and (T2 > T1 + 1) and
        not ((FText[P] = '!') and (StrLComp(@FText[P], '!_TAG_', 6) = 0)) then
      begin
        F := Copy(FText, T1 + 1, T2 - T1 - 1);
        if (LastId >= 0) and (F = LastF) then
          Id := LastId
        else if not Raw.TryGetValue(F, Id) then
        begin
          Id := AddFile(F);
          Raw.Add(F, Id);
        end;
        LastF := F;
        LastId := Id;
        AddTag(P, T1 - P, Id);
      end;
      P := E + 1;
    end;
    SetLength(FTags, FCount);
  finally
    Raw.Free;
  end;
end;

function TTagIndex.Count: Integer;
begin
  Result := FCount;
end;

function TTagIndex.LineOf(I: Integer): string;
var
  E: Integer;
begin
  E := PosEx(#10, FText, FTags[I].Start);
  if E = 0 then E := Length(FText) + 1;
  Result := Copy(FText, FTags[I].Start, E - FTags[I].Start);
  if not FFromDb and (Result <> '') and (Result[Length(Result)] = #13) then SetLength(Result, Length(Result) - 1);
end;

function TTagIndex.NameOf(I: Integer): string;
begin
  Result := Copy(FText, FTags[I].Start, FTags[I].NameLen);
end;

{ a kind given as a letter (tags not made with --fields=+K) }
function LetterKind(const K: string): string;
begin
  Result := K;
  if Length(K) <> 1 then Exit;
  case K[1] of
    'f': Result := 'function';
    'p': Result := 'prototype';
    'c': Result := 'class';
    's': Result := 'struct';
    'u': Result := 'union';
    'g': Result := 'enum';
    'e': Result := 'enumerator';
    'm': Result := 'member';
    'v': Result := 'variable';
    'd': Result := 'macro';
    't': Result := 'typedef';
    'n': Result := 'namespace';
    'i': Result := 'interface';
  end;
end;

function IsScopeField(const K: string): Boolean;
begin
  case K of
    'class', 'struct', 'union', 'enum', 'interface', 'namespace', 'module',
    'package', 'packageName', 'function', 'method', 'procedure', 'trait',
    'record', 'object', 'type', 'typedef', 'protocol', 'unit', 'program',
    'section', 'subsection', 'chapter', 'subsubsection', 'table', 'impl',
    'enumerator', 'member', 'field', 'variable', 'macro', 'component', 'group':
      Result := True;
  else
    Result := False;
  end;
end;

function TTagIndex.DbEntry(I: Integer): TTagEntry;
var
  S: string;
  P: Integer;

  function Next: string;
  var
    Q: Integer;
  begin
    Q := PosEx(#1, S, P);
    Result := Copy(S, P, Q - P);
    P := Q + 1;
  end;

begin
  Result := Default(TTagEntry);
  Result.Name := NameOf(I);
  Result.FileName := FFiles[FTags[I].FileId];
  S := LineOf(I);
  P := FTags[I].NameLen + 2;
  Result.WholeLine := Next = '1';
  Result.Kind := Next;
  Result.Scope := Next;
  Result.Signature := Next;
  Result.Line := StrToIntDef(Next, 0);
  Result.EndLine := StrToIntDef(Next, 0);
  Result.Pattern := Copy(S, P, MaxInt);
end;

function TTagIndex.Entry(I: Integer): TTagEntry;
var
  S, Fld, K, V: string;
  P, Q, Len: Integer;
  Delim: Char;
  Dollar: Boolean;
begin
  if FFromDb then Exit(DbEntry(I));
  Result := Default(TTagEntry);
  Result.Name := NameOf(I);
  Result.FileName := FFiles[FTags[I].FileId];
  S := LineOf(I);
  Len := Length(S);
  P := PosEx(#9, S, FTags[I].NameLen + 2) + 1;
  // the address: a line number, a /pattern/ (it may hold tabs), or 12;/pattern/
  Q := P;
  while (P <= Len) and (S[P] in ['0'..'9']) do Inc(P);
  if P > Q then
  begin
    Result.Line := StrToIntDef(Copy(S, Q, P - Q), 0);
    if (P < Len) and (S[P] = ';') and (S[P + 1] in ['/', '?']) then Inc(P);
  end;
  if (P <= Len) and (S[P] in ['/', '?']) then
  begin
    Delim := S[P];
    Inc(P);
    if (P <= Len) and (S[P] = '^') then Inc(P);
    Dollar := False;
    while (P <= Len) and (S[P] <> Delim) do
    begin
      if (S[P] = '\') and (P < Len) then
      begin
        Inc(P);
        Dollar := False;
      end
      else
        Dollar := S[P] = '$';
      Result.Pattern := Result.Pattern + S[P];
      Inc(P);
    end;
    if Dollar then SetLength(Result.Pattern, Length(Result.Pattern) - 1);
    Result.WholeLine := Dollar;
  end;
  // the fields, after ;"
  P := PosEx(';"'#9, S, P);
  if P = 0 then Exit;
  Inc(P, 3);
  while P <= Len do
  begin
    Q := PosEx(#9, S, P);
    if Q = 0 then Q := Len + 1;
    Fld := Copy(S, P, Q - P);
    P := Q + 1;
    Q := Pos(':', Fld);
    if Q = 0 then
    begin
      Result.Kind := LetterKind(Fld);
      Continue;
    end;
    K := Copy(Fld, 1, Q - 1);
    V := StringReplace(Copy(Fld, Q + 1, MaxInt), '\\', '\', [rfReplaceAll]);
    case K of
      'kind': Result.Kind := LetterKind(V);
      'line': Result.Line := StrToIntDef(V, Result.Line);
      'end': Result.EndLine := StrToIntDef(V, 0);
      'signature': Result.Signature := V;
      'scope':
        begin
          Q := Pos(':', V);   // class:Foo
          Result.Scope := Copy(V, Q + 1, MaxInt);
        end;
    else
      if (Result.Scope = '') and IsScopeField(K) then Result.Scope := V;
    end;
  end;
end;

function TTagIndex.HasFile(const FileName: string): Boolean;
begin
  Result := FIds.ContainsKey(FileKey(FileName));
end;

function TTagIndex.EntriesOf(const FileName: string): TTagEntries;
var
  Id, I, N: Integer;
begin
  Result := nil;
  if not FIds.TryGetValue(FileKey(FileName), Id) then Exit;
  N := 0;
  I := FHead[Id];
  while I >= 0 do
  begin
    Inc(N);
    I := FTags[I].Next;
  end;
  SetLength(Result, N);
  I := FHead[Id];
  while I >= 0 do
  begin
    Dec(N);   // the chain runs backwards
    Result[N] := Entry(I);
    I := FTags[I].Next;
  end;
end;

procedure TTagIndex.ListFiles(List: TStrings);
begin
  List.AddStrings(FFiles);
end;

function TTagIndex.FileCount: Integer;
begin
  Result := FFiles.Count;
end;

function TTagIndex.FileOfId(Id: Integer): string;
begin
  Result := FFiles[Id];
end;

function TTagIndex.FileIdOf(I: Integer): Integer;
begin
  Result := FTags[I].FileId;
end;

function Low7(C: Char): Char; inline;
begin
  if C in ['A'..'Z'] then Result := Chr(Ord(C) + 32) else Result := C;
end;

function TTagIndex.MatchName(I: Integer; const W, Exact: string): TTagMatch;
var
  P, N: PChar;
  NLen, WLen, J, K: Integer;
  M: TTagMatch;
begin
  Result := tmNone;
  WLen := Length(W);
  if WLen = 0 then Exit(tmInside);
  NLen := FTags[I].NameLen;
  if WLen > NLen then Exit;
  N := @FText[FTags[I].Start];
  for J := 0 to NLen - WLen do
  begin
    P := N + J;
    if Low7(P^) <> W[1] then Continue;
    K := 1;
    while (K < WLen) and (Low7(P[K]) = W[K + 1]) do Inc(K);
    if K < WLen then Continue;
    if J = 0 then
    begin
      if WLen < NLen then Exit(tmPrefix);
      if StrLComp(N, PChar(Exact), NLen) = 0 then Exit(tmExact);
      Exit(tmFoldCase);
    end;
    M := tmInside;
    if not (N[J - 1] in ['a'..'z', 'A'..'Z', '0'..'9', #128..#255]) then
    begin
      M := tmWord;
      // the whole last part of a qualified name
      if (J + WLen = NLen) and (N[J - 1] in ['.', ':']) then
        if StrLComp(P, PChar(Exact), WLen) = 0 then M := tmExact else M := tmFoldCase;
    end
    else if (P^ in ['A'..'Z']) and (N[J - 1] in ['a'..'z', '0'..'9']) then
      M := tmWord;
    if M < Result then Result := M;
  end;
end;

function TTagIndex.IsNamed(I: Integer; const W: string; FoldCase: Boolean): Boolean;
var
  M: TTagMatch;
begin
  if not FoldCase then
    Exit((FTags[I].NameLen = Length(W)) and (W <> '') and
      (StrLComp(@FText[FTags[I].Start], PChar(W), Length(W)) = 0));
  M := MatchName(I, LowerCase(W), W);
  Result := (W <> '') and (M in [tmExact, tmFoldCase]);
end;

{ ---- resolving ---- }

constructor TTagResolver.Create(ALines: TStrings);
begin
  FLines := ALines;
end;

destructor TTagResolver.Destroy;
begin
  FFirst.Free;
  inherited Destroy;
end;

procedure TTagResolver.Build;
var
  I, J: Integer;
  S: string;
begin
  FFirst := TIntDict.Create;
  SetLength(FNext, FLines.Count);
  for I := FLines.Count - 1 downto 0 do
  begin
    S := FLines[I];
    if FFirst.TryGetValue(S, J) then FNext[I] := J else FNext[I] := -1;
    FFirst.AddOrSetValue(S, I);
  end;
end;

function TTagResolver.Resolve(const E: TTagEntry; out Found: Boolean): Integer;
var
  I, Best: Integer;

  function Fits(N: Integer): Boolean;
  begin
    if E.WholeLine then Result := FLines[N] = E.Pattern
    else Result := StrLComp(PChar(FLines[N]), PChar(E.Pattern), Length(E.Pattern)) = 0;
  end;

  procedure Offer(N: Integer);
  begin
    if (Best < 0) or (Abs(N + 1 - E.Line) < Abs(Best + 1 - E.Line)) then Best := N;
  end;

begin
  Found := True;
  if (E.Line > 0) and (E.Line <= FLines.Count) and
    ((E.Pattern = '') or Fits(E.Line - 1)) then Exit(E.Line);
  Best := -1;
  if E.Pattern <> '' then
    if E.WholeLine then
    begin
      if FFirst = nil then Build;
      if not FFirst.TryGetValue(E.Pattern, I) then I := -1;
      while I >= 0 do
      begin
        Offer(I);
        I := FNext[I];
      end;
    end
    else
      for I := 0 to FLines.Count - 1 do
        if Fits(I) then Offer(I);
  if Best >= 0 then Exit(Best + 1);
  Found := False;
  Result := EnsureRange(E.Line, 1, Max(1, FLines.Count));
end;

{ ---- the files ---- }

function LooksLikeTags(const FN: string): Boolean;
var
  F: TFileStream;
  S: string;
  P: Integer;
begin
  S := '';
  F := TFileStream.Create(FN, fmOpenRead or fmShareDenyNone);
  try
    SetLength(S, Min(F.Size, 4096));
    if S <> '' then SetLength(S, F.Read(S[1], Length(S)));
  finally
    F.Free;
  end;
  P := Pos(#10, S);
  if P > 0 then SetLength(S, P - 1);
  Result := (S = '') or AnsiStartsStr('!_TAG_', S) or
    (PosEx(#9, S, Pos(#9, S) + 1) > Pos(#9, S));
end;

function IsTagDb(const FileName: string): Boolean;
begin
  Result := ExtractFileName(FileName) = TagSourceMark;
end;

function TagSourceDir(const FileName: string): string;
begin
  Result := ExtractFileDir(FileName);
end;

var
  DirStamps: specialize TDictionary<string, string> = nil;   // DirKey -> tags_stamp
  StampsAt: QWord = 0;
  StampsEpoch: Integer = -1;

const
  StampsFor = 1000;   // ms otb.db's stamps are trusted (others may write)

{ the stamps of every directory with tags in otb.db, read again when they
  are older than StampsFor or otb.db changed here (CacheLock held) }
procedure RefreshStamps;
var
  Db: TCtxDb;
  St: TCtxStmt;
begin
  if (DirStamps <> nil) and (StampsEpoch = ContextEpoch) and
    (GetTickCount64 - StampsAt < StampsFor) then Exit;
  if DirStamps = nil then DirStamps := specialize TDictionary<string, string>.Create;
  StampsEpoch := ContextEpoch;
  StampsAt := GetTickCount64;
  Db := OpenCentralDb(True);
  if Db = nil then
  begin
    DirStamps.Clear;
    Exit;
  end;
  try
    try
      St := Db.Prepare('SELECT d.path, m.value FROM meta m JOIN dirs d ON d.id = m.dir' +
        ' WHERE m.key = ''tags_stamp'' AND EXISTS (SELECT 1 FROM meta g' +
        ' WHERE g.dir = m.dir AND g.key LIKE ''tags_gen_%'')');
      try
        DirStamps.Clear;
        while St.Step do DirStamps.AddOrSetValue(St.Str(0), St.Str(1));
      finally
        St.Free;
      end;
    except
      // busy, or no tables yet: what was known stands
    end;
  finally
    Db.Free;
  end;
end;

type
  TLocalStamp = record
    FileName: string;
    Age, Size, WalAge, WalSize: Int64;
    Stamp: string;        // '' no tags in it
  end;

var
  LocalStamps: array of TLocalStamp;

{ a .otb folder's database: its stamp, read only when the file changed
  (CacheLock held) }
function LocalStamp(const Dir: string): string;
var
  FN: string;
  Age, Size, WAge, WSize: Int64;
  I, K: Integer;
  Db: TCtxDb;
  St: TCtxStmt;
begin
  Result := '';
  FN := ContextDbOf(Dir);
  Age := FileAgeUTF8(FN);
  if Age < 0 then Exit;
  Size := FileSizeUtf8(FN);
  // commits sit in the write-ahead log until a checkpoint
  WAge := FileAgeUTF8(FN + '-wal');
  WSize := FileSizeUtf8(FN + '-wal');
  K := -1;
  for I := 0 to High(LocalStamps) do
    if LocalStamps[I].FileName = FN then K := I;
  if (K >= 0) and (LocalStamps[K].Age = Age) and (LocalStamps[K].Size = Size) and
    (LocalStamps[K].WalAge = WAge) and (LocalStamps[K].WalSize = WSize) then
    Exit(LocalStamps[K].Stamp);
  try
    Db := OpenContextRead(Dir);
    if Db <> nil then
    try
      St := Db.Prepare('SELECT 1 FROM meta WHERE key LIKE ''tags_gen_%'' AND dir = :dir');
      try
        if St.Step then Result := MetaValue(Db, 'tags_stamp');
      finally
        St.Free;
      end;
    finally
      Db.Free;
    end;
  except
    if K >= 0 then Result := LocalStamps[K].Stamp;
    Exit;   // busy: what was known stands; asked again next time
  end;
  if K < 0 then
  begin
    if Length(LocalStamps) >= 256 then Delete(LocalStamps, 0, 1);
    K := Length(LocalStamps);
    SetLength(LocalStamps, K + 1);
    LocalStamps[K].FileName := FN;
  end;
  LocalStamps[K].Age := Age;
  LocalStamps[K].Size := Size;
  LocalStamps[K].WalAge := WAge;
  LocalStamps[K].WalSize := WSize;
  LocalStamps[K].Stamp := Result;
end;

{ names Dir's present tags; '' when it has none }
function DirTagStamp(const Dir: string): string;
var
  K: string;
begin
  EnterCriticalSection(CacheLock);
  try
    if not UsingCentral then Exit(LocalStamp(Dir));
    K := DirKey(Dir);
    RefreshStamps;
    if not DirStamps.TryGetValue(K, Result) then Result := '';
  finally
    LeaveCriticalSection(CacheLock);
  end;
end;

{ names a source's present tags in otb.db; '' when there are none }
function TagStamp(const FileName: string): string;
begin
  Result := DirTagStamp(TagSourceDir(FileName));
end;

function TagSourceKey(const FileName: string): string;
begin
  if IsTagDb(FileName) then Result := TagStamp(FileName)
  else if FileExists(FileName) then
    Result := IntToStr(FileSizeUtf8(FileName)) + '/' + IntToStr(FileAgeUTF8(FileName))
  else
    Result := '';
end;

function ParseTagsFile(const FileName, Dir: string): ITagIndex;
begin
  Result := TTagIndex.Create(FileName, Dir);
end;

{ E as a line of a tags file (as Entry reads it back) }
function TagFileLine(const E: TTagEntry): string;

  // a field's value: tabs and line breaks are not allowed, \ is a backslash
  function Fld(const V: string): string;
  begin
    Result := StringReplace(V, '\', '\\', [rfReplaceAll]);
    Result := StringReplace(StringReplace(StringReplace(Result, #9, ' ', [rfReplaceAll]),
      #13, ' ', [rfReplaceAll]), #10, ' ', [rfReplaceAll]);
  end;

var
  Pat: string;
begin
  if E.Pattern <> '' then
  begin
    Pat := StringReplace(E.Pattern, '\', '\\', [rfReplaceAll]);
    Pat := StringReplace(Pat, '/', '\/', [rfReplaceAll]);
    if E.WholeLine then Pat := '/^' + Pat + '$/' else Pat := '/^' + Pat + '/';
  end
  else
    Pat := IntToStr(E.Line);
  Result := E.Name + #9 + E.FileName + #9 + Pat + ';"' + #9 + 'kind:' + Fld(E.Kind);
  if E.Line > 0 then Result := Result + #9'line:' + IntToStr(E.Line);
  if E.EndLine > 0 then Result := Result + #9'end:' + IntToStr(E.EndLine);
  if E.Signature <> '' then Result := Result + #9'signature:' + Fld(E.Signature);
  if E.Scope <> '' then Result := Result + #9'scope:s:' + Fld(E.Scope);
end;

function TagIndexOf(const FileName: string; const Entries: TTagEntries): ITagIndex;
var
  SB: TStringBuilder;
  I: Integer;
  Ix: TTagIndex;
begin
  SB := TStringBuilder.Create;
  try
    for I := 0 to High(Entries) do
      if (Entries[I].Name <> '') and (Pos(#9, Entries[I].Name) = 0) then
        SB.Append(TagFileLine(Entries[I])).Append(#10);
    Ix := TTagIndex.CreateText(SB.ToString, ExtractFileDir(FileName));
    // a file with no tags left still hides its stored ones
    Ix.AddFile(FileName);
    Result := Ix;
  finally
    SB.Free;
  end;
end;

function LoadTagIndex(const FileName: string): ITagIndex;
var
  I, Old, MyEpoch: Integer;
  Size, Age: Int64;
  Stamp: string;
  Ix: TTagIndex;
begin
  Result := nil;
  Size := 0;
  Age := 0;
  Stamp := '';
  EnterCriticalSection(CacheLock);
  try
    repeat
      for I := 0 to High(Cache) do
        if (Cache[I].FileName = FileName) and (Cache[I].Pinned > 0) then
          Exit(Cache[I].Index);
      if IsTagDb(FileName) then
      begin
        Stamp := TagStamp(FileName);
        if Stamp = '' then Exit;
      end
      else
      begin
        Size := FileSizeUtf8(FileName);
        Age := FileAgeUTF8(FileName);
        if (Age < 0) or DirectoryExists(FileName) then Exit;
      end;
      Result := nil;
      for I := 0 to High(Cache) do
        if Cache[I].FileName = FileName then
        begin
          Result := Cache[I].Index;
          if (Cache[I].Size = Size) and (Cache[I].Age = Age) and (Cache[I].Stamp = Stamp) then
            Exit;
        end;
      try
        if not IsTagDb(FileName) and not LooksLikeTags(FileName) then Exit(nil);
      except
        Exit;   // the old one, if any
      end;
      if Building.IndexOf(FileName) < 0 then Break;
      // another thread is reading this one: its index will do, once it is
      // in; the lock stays free meanwhile
      LeaveCriticalSection(CacheLock);
      try
        Sleep(5);
      finally
        EnterCriticalSection(CacheLock);
      end;
    until False;
    Building.Add(FileName);
    MyEpoch := Epoch;
  finally
    LeaveCriticalSection(CacheLock);
  end;

  // reading a big index takes a while: not under the lock, which the main
  // thread needs for every tag stamp (a search, a tag jump) meanwhile
  Ix := nil;
  try
    try
      Ix := TTagIndex.Create(FileName, TagSourceDir(FileName));
    except
      Ix := nil;   // the old one, if any
    end;
  finally
    EnterCriticalSection(CacheLock);
    try
      I := Building.IndexOf(FileName);
      if I >= 0 then Building.Delete(I);
      if Ix <> nil then
      begin
        Result := Ix;
        // forgotten meanwhile (new tags): this one is not kept
        if MyEpoch = Epoch then
        begin
          Old := -1;
          for I := 0 to High(Cache) do
            if Cache[I].FileName = FileName then Old := I;
          if Old >= 0 then Delete(Cache, Old, 1);
          if Length(Cache) >= CacheMax then Delete(Cache, 0, 1);
          SetLength(Cache, Length(Cache) + 1);
          Cache[High(Cache)].FileName := FileName;
          Cache[High(Cache)].Size := Size;
          Cache[High(Cache)].Age := Age;
          Cache[High(Cache)].Stamp := Ix.FStamp;
          Cache[High(Cache)].Index := Result;
        end;
      end;
    finally
      LeaveCriticalSection(CacheLock);
    end;
  end;
end;

procedure ForgetTagIndex(const FileName: string);
var
  I: Integer;
begin
  EnterCriticalSection(CacheLock);
  try
    for I := High(Cache) downto 0 do
      if Cache[I].FileName = FileName then Delete(Cache, I, 1);
    StampsAt := 0;   // otb.db's stamps are read again
    LocalStamps := nil;
    Inc(Epoch);
  finally
    LeaveCriticalSection(CacheLock);
  end;
end;

procedure TIndexLoader.Execute;
begin
  try
    if IsTagDb(FFileName) or LooksLikeTags(FFileName) then
      FIndex := TTagIndex.Create(FFileName, TagSourceDir(FFileName));
  except
    FIndex := nil;
  end;
  Queue(@Finish);
end;

procedure TIndexLoader.Finish;
var
  I, K: Integer;
  Ok: Boolean;
begin
  Ok := False;
  EnterCriticalSection(CacheLock);
  try
    K := -1;
    for I := 0 to High(Cache) do
      if Cache[I].FileName = FFileName then K := I;
    if K >= 0 then Cache[K].Pinned := Max(0, Cache[K].Pinned - 1);
    if (FIndex <> nil) and (FEpoch = Epoch) then
    begin
      if K < 0 then
      begin
        if Length(Cache) >= CacheMax then Delete(Cache, 0, 1);
        SetLength(Cache, Length(Cache) + 1);
        K := High(Cache);
        Cache[K].FileName := FFileName;
        Cache[K].Pinned := 0;
      end;
      Cache[K].Index := FIndex;
      Cache[K].Size := FileSizeUtf8(FFileName);
      Cache[K].Age := FileAgeUTF8(FFileName);
      Cache[K].Stamp := (FIndex as TTagIndex).FStamp;
      Ok := True;
    end;
  finally
    LeaveCriticalSection(CacheLock);
  end;
  FIndex := nil;
  FRan := True;
  if Assigned(FDone) then FDone(FFileName, Ok);
end;

procedure ReloadTagIndex(const FileName: string; Done: TTagReloaded);
var
  I: Integer;
  T: TIndexLoader;
begin
  // the finished ones go
  for I := Loaders.Count - 1 downto 0 do
    if TIndexLoader(Loaders[I]).FRan then
    begin
      TIndexLoader(Loaders[I]).WaitFor;
      TIndexLoader(Loaders[I]).Free;
      Loaders.Delete(I);
    end;
  T := TIndexLoader.Create(True);
  T.FreeOnTerminate := False;
  T.FFileName := FileName;
  T.FDone := Done;
  EnterCriticalSection(CacheLock);
  try
    T.FEpoch := Epoch;
    for I := 0 to High(Cache) do
      if Cache[I].FileName = FileName then Inc(Cache[I].Pinned);
  finally
    LeaveCriticalSection(CacheLock);
  end;
  Loaders.Add(T);
  T.Start;
end;

function TagSourceIn(const Dir: string): string;
begin
  if DirTagStamp(Dir) <> '' then Exit(TagSourceName(Dir));
  Result := IncludeTrailingPathDelimiter(Dir) + 'tags';
  if not FileExists(Result) then Result := '';
end;

function FindTagsFrom(D: string; out Dir: string): string;
var
  P: string;
begin
  // an older .otb folder is brought up to date (or moved) first
  MigrateLegacyAbove(D);
  repeat
    Result := TagSourceIn(D);
    if Result <> '' then
    begin
      Dir := D;
      Exit;
    end;
    P := ExtractFileDir(ExcludeTrailingPathDelimiter(D));
    if (P = D) or (P = '') then Break;
    D := P;
  until False;
  Result := '';
  Dir := '';
end;

procedure AddTagFile(var A: TStringArray; const FN: string);
var
  I: Integer;
begin
  for I := 0 to High(A) do
    if FileKey(A[I]) = FileKey(FN) then Exit;
  SetLength(A, Length(A) + 1);
  A[High(A)] := FN;
end;

procedure AddTagsAbove(var A: TStringArray; D: string);
var
  FN, Dir, P: string;
begin
  if D = '' then Exit;
  D := ExpandFileName(D);
  repeat
    FN := FindTagsFrom(D, Dir);
    if FN = '' then Exit;
    AddTagFile(A, FN);
    P := ExtractFileDir(ExcludeTrailingPathDelimiter(Dir));
    if (P = Dir) or (P = '') then Exit;
    D := P;
  until False;
end;

function TagFilesAbove(const FileName: string): TStringArray;
begin
  Result := nil;
  if FileName <> '' then AddTagsAbove(Result, ExtractFileDir(ExpandFileName(FileName)));
end;

function RememberedFile: string;
begin
  Result := ConfigDir + 'tagfiles';
end;

procedure LoadRemembered(L: TStrings);
begin
  if FileExists(RememberedFile) then
  try
    L.LoadFromFile(RememberedFile);
  except
    L.Clear;
  end;
end;

procedure RememberTagFile(const FileName: string);
var
  L: TStringList;
  I: Integer;
begin
  L := TStringList.Create;
  try
    LoadRemembered(L);   // another otb may have added to it
    for I := L.Count - 1 downto 0 do
      if (L[I] = FileName) or (TagSourceIn(TagSourceDir(L[I])) <> L[I]) then L.Delete(I);
    L.Insert(0, FileName);
    try
      L.SaveToFile(RememberedFile);
    except
    end;
  finally
    L.Free;
  end;
end;

function KnownTagFiles(const ForFile: string): TStringArray;
var
  L: TStringList;
  I: Integer;
  FN: string;
begin
  Result := TagFilesAbove(ForFile);
  if context.SessionDir <> '' then AddTagsAbove(Result, context.SessionDir)
  else AddTagsAbove(Result, GetCurrentDir);
  if ProjectPane <> nil then AddTagsAbove(Result, ProjectPane.Root);
  // with the central store, every directory with tags in it
  if UsingCentral then
  begin
    EnterCriticalSection(CacheLock);
    try
      RefreshStamps;
      for FN in DirStamps.Keys do AddTagFile(Result, TagSourceName(FN));
    finally
      LeaveCriticalSection(CacheLock);
    end;
  end;
  L := TStringList.Create;
  try
    LoadRemembered(L);
    for I := 0 to L.Count - 1 do
      if L[I] <> '' then
      begin
        // a directory's tags file may have given way to its database; the
        // .otb/context.db older otbs remembered is the directory's
        FN := L[I];
        if (ExtractFileName(FN) = LegacyDbName) and
          (ExtractFileName(ExtractFileDir(FN)) = ContextDirName) then
          FN := ExtractFileDir(FN);
        FN := TagSourceIn(TagSourceDir(FN));
        if FN <> '' then AddTagFile(Result, FN);
      end;
  finally
    L.Free;
  end;
end;

{ ---- looking up ---- }

function GetFresh(const Files: TStringArray): TTagIndexes;
begin
  Result := nil;
  if Assigned(FreshTagIndexes) and (Length(Files) > 0) then
    Result := FreshTagIndexes(Files);
end;

function LookupTags(const Files: TStringArray; const Name: string;
  All: Boolean; Cancel: PBoolean): TTagEntries;
var
  Ix: ITagIndex;
  Fresh: TTagIndexes;
  Pass, F, I, J, N, Before: Integer;
  Shadowed: Boolean;

  procedure Add(const E: TTagEntry);
  begin
    if N >= Length(Result) then SetLength(Result, N * 2 + 8);
    Result[N] := E;
    Inc(N);
  end;

begin
  Result := nil;
  N := 0;
  Fresh := GetFresh(Files);
  for Pass := 0 to 1 do
  begin
    // changed files: their tags as they are now
    for F := 0 to High(Fresh) do
      for I := 0 to Fresh[F].Count - 1 do
        if Fresh[F].IsNamed(I, Name, Pass = 1) then Add(Fresh[F].Entry(I));
    for F := 0 to High(Files) do
    begin
      Ix := LoadTagIndex(Files[F]);
      if Ix = nil then Continue;
      Before := N;
      for I := 0 to Ix.Count - 1 do
      begin
        // a search that no longer wants the answer (searchrace)
        if (I and 4095 = 0) and (Cancel <> nil) and Cancel^ then Exit(nil);
        if Ix.IsNamed(I, Name, Pass = 1) then
        begin
          // the old tags of a changed file are passed over
          Shadowed := False;
          if Length(Fresh) > 0 then
            for J := 0 to High(Fresh) do
              if Fresh[J].HasFile(Ix.FileOfId(Ix.FileIdOf(I))) then Shadowed := True;
          if not Shadowed then Add(Ix.Entry(I));
        end;
      end;
      // from the first source that has any (with the changed files' tags)
      if (N > Before) and not All then Break;
    end;
    if N > 0 then Break;
  end;
  SetLength(Result, N);
end;

type
  TWordMode = (wmName, wmAny, wmFile);
  TSearchWord = record
    Typed, Lower, Tail, Head: string;   // Head, Tail: Foo and bar of Foo::bar
    Mode: TWordMode;
  end;

function SearchTags(const Files: TStringArray; const Query, CurFile: string;
  Max: Integer; out Total: Integer): TTagEntries;
type
  THit = record
    Ix, Tag: Integer;
  end;
var
  Words: array of TSearchWord;
  Parts: TStringArray;
  Ixs: array of ITagIndex;
  Fresh: TTagIndexes;
  Skip: array of Boolean;             // per source file: shown from an earlier index
  InFile: array of array of Boolean;  // per word, per source file
  Hits: array[0..11] of array of THit;
  Counts: array[0..11] of Integer;
  I, J, F, W, Id, B, N: Integer;
  S, Cur, Sc: string;
  M, Best: TTagMatch;
  E: TTagEntry;
  Named, Ok: Boolean;
begin
  Result := nil;
  Total := 0;
  Words := nil;
  Ixs := nil;
  Named := False;
  Parts := Query.Split([' ', #9], TStringSplitOptions.ExcludeEmpty);
  for I := 0 to High(Parts) do
  begin
    S := Parts[I];
    SetLength(Words, Length(Words) + 1);
    with Words[High(Words)] do
    begin
      if (S[1] = '@') or (Pos('/', S) > 0) or (Pos('\', S) > 0) then
      begin
        Mode := wmFile;
        if S[1] = '@' then System.Delete(S, 1, 1);
        {$IFDEF WINDOWS}
        S := StringReplace(S, '/', '\', [rfReplaceAll]);
        {$ENDIF}
      end
      else if Named then Mode := wmAny
      else
      begin
        Mode := wmName;
        Named := True;
      end;
      Typed := S;
      Lower := LowerCase(S);
      Tail := TagTail(Lower);
      if (Mode <> wmFile) and (Tail <> Lower) then
      begin
        Head := Copy(Lower, 1, Length(Lower) - Length(Tail));
        while (Head <> '') and (Head[Length(Head)] in ['.', ':', '#']) do
          SetLength(Head, Length(Head) - 1);
      end;
    end;
  end;
  for B := 0 to High(Counts) do
  begin
    Counts[B] := 0;
    Hits[B] := nil;
  end;
  // changed files' tags as they are now first: an index passes over the
  // files an earlier one has
  Fresh := GetFresh(Files);
  SetLength(Ixs, Length(Fresh) + Length(Files));
  Cur := FileKey(CurFile);
  for F := 0 to High(Ixs) do
  begin
    if F <= High(Fresh) then Ixs[F] := Fresh[F]
    else Ixs[F] := LoadTagIndex(Files[F - Length(Fresh)]);
    if Ixs[F] = nil then Continue;
    Skip := nil;
    SetLength(Skip, Ixs[F].FileCount);
    InFile := nil;
    SetLength(InFile, Length(Words), Ixs[F].FileCount);
    for Id := 0 to Ixs[F].FileCount - 1 do
    begin
      S := Ixs[F].FileOfId(Id);
      for J := 0 to F - 1 do
        if (Ixs[J] <> nil) and Ixs[J].HasFile(S) then Skip[Id] := True;
      S := LowerCase(S);
      for W := 0 to High(Words) do
        InFile[W][Id] := (Words[W].Mode <> wmName) and (Pos(Words[W].Lower, S) > 0);
    end;
    for I := 0 to Ixs[F].Count - 1 do
    begin
      Id := Ixs[F].FileIdOf(I);
      if Skip[Id] then Continue;
      Best := tmInside;
      Ok := True;
      for W := 0 to High(Words) do
      begin
        if InFile[W][Id] then Continue;
        Ok := False;
        if Words[W].Mode = wmFile then Break;
        M := Ixs[F].MatchName(I, Words[W].Lower, Words[W].Typed);
        if (M = tmNone) and (Words[W].Head <> '') then
        begin
          // Foo::bar typed, and the tag is bar in scope Foo
          M := Ixs[F].MatchName(I, Words[W].Tail, TagTail(Words[W].Typed));
          if M <> tmNone then
          begin
            Sc := LowerCase(Ixs[F].Entry(I).Scope);
            if not AnsiEndsStr(Words[W].Head, Sc) then M := tmNone;
          end;
        end;
        if (M = tmNone) and (Words[W].Mode = wmAny) and
          (Pos(Words[W].Lower, LowerCase(Ixs[F].Entry(I).Scope)) > 0) then M := tmInside;
        if M = tmNone then Break;
        if Words[W].Mode = wmName then Best := M;
        Ok := True;
      end;
      if not Ok then Continue;
      Inc(Total);
      B := Ord(Best) * 2;
      if (Cur = '') or (FileKey(Ixs[F].FileOfId(Id)) <> Cur) then Inc(B);
      if Counts[B] >= Max then Continue;
      if Counts[B] >= Length(Hits[B]) then SetLength(Hits[B], Counts[B] * 2 + 32);
      Hits[B][Counts[B]].Ix := F;
      Hits[B][Counts[B]].Tag := I;
      Inc(Counts[B]);
    end;
  end;
  N := 0;
  SetLength(Result, Min(Total, Max));
  for B := 0 to High(Counts) do
    for I := 0 to Counts[B] - 1 do
    begin
      if N >= Length(Result) then Exit;
      E := Ixs[Hits[B][I].Ix].Entry(Hits[B][I].Tag);
      Result[N] := E;
      Inc(N);
    end;
  SetLength(Result, N);
end;

procedure EndLoaders;
var
  I: Integer;
  T: TIndexLoader;
begin
  // reloads still running at exit: wait for them, and drop what they queued
  for I := Loaders.Count - 1 downto 0 do
  begin
    T := TIndexLoader(Loaders[I]);
    T.WaitFor;
    TThread.RemoveQueuedEvents(T);
    T.Free;
  end;
  Loaders.Free;
  // Building is not freed: a search's tag thread (searchrace) can still be
  // reading an index at exit
end;

initialization
  InitCriticalSection(CacheLock);
  Loaders := TList.Create;
  Building := TStringList.Create;

finalization
  EndLoaders;
  Cache := nil;
  FreeAndNil(DirStamps);
  LocalStamps := nil;
  // a thread still in it (an outline worker that outlived the wait at exit):
  // leave the lock to the process' end rather than fail destroying it
  if TryEnterCriticalSection(CacheLock) <> 0 then
    DoneCriticalSection(CacheLock);

end.
