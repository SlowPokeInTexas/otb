unit treesitter;

{ A minimal tree-sitter binding, loaded at run time (like lua54.pas), for
  the outline. The runtime library is optional: without it the outline uses
  ctags or the language's patterns.

  The runtime is looked for in $OTB_TREESITTER (a file), next to the otb
  binary (its real location, then the path it was started by), in
  ../lib/otb beside it, then as the system library. Grammars are shared
  libraries named by the languages (plugins ship them); each exports
  tree_sitter_<name>() returning its TSLanguage.

  Loading the runtime, grammars and queries happens on the main thread and
  is cached for the life of the program. TSOutline runs anywhere: it makes
  its own parser and query cursor, and TSLanguage / TSQuery objects are
  immutable, so worker threads can share them. }

{$mode objfpc}{$H+}
{$PACKRECORDS C}

interface

uses
  Classes, SysUtils, dynlibs;

type
  TSPoint = record
    row, column: LongWord;
  end;

  TSNode = record
    context: array[0..3] of LongWord;
    id: Pointer;
    tree: Pointer;
  end;

  PTSQueryCapture = ^TSQueryCapture;
  TSQueryCapture = record
    node: TSNode;
    index: LongWord;
  end;

  TSQueryMatch = record
    id: LongWord;
    pattern_index: Word;
    capture_count: Word;
    captures: PTSQueryCapture;
  end;

  { one definition found by an outline query }
  TTSDef = record
    Name, Kind: string;
    Scope: string;                  // @scope: what it belongs to (a Go receiver's type)
    Signature: string;              // @signature: its parameters, as written
    StartByte, EndByte: LongWord;
    StartRow, EndRow: LongWord;     // 0-based
    NameRow: LongWord;              // the row of @name (StartRow without one)
    Pattern: Integer;               // the query pattern that found it
  end;
  TTSDefArray = array of TTSDef;

  { a compiled outline query and what its captures mean }
  TTSQuery = record
    Query: Pointer;
    NameCapture: Integer;           // index of @name, -1 none
    ScopeCapture: Integer;          // index of @scope, -1 none
    SigCapture: Integer;            // index of @signature, -1 none
    DefKinds: array of string;      // per capture: the kind of @definition.<kind>, '' other
  end;
  PTSQuery = ^TTSQuery;

{ loads the runtime (once); False if it is not there }
function TSAvailable: Boolean;
{ the runtime's file, or why it did not load }
function TSRuntimeInfo: string;
{ a grammar's TSLanguage (cached); nil with Err when it cannot load }
function TSLoadLanguage(const Path, Entry: string; out Err: string): Pointer;
{ an outline query compiled for Lang (cached by text); nil with Err }
function TSCompileQuery(Lang: Pointer; const Source: string; out Err: string): PTSQuery;
{ runs the query over Text: the definitions in document order. Thread-safe. }
function TSOutline(Lang: Pointer; Q: PTSQuery; const Text: string): TTSDefArray;
{ the syntax tree of Text as an S-expression (to help write queries) }
function TSTreeString(Lang: Pointer; const Text: string): string;
(* Free Pascal lets brace comments nest; tree-sitter-pascal ends one at the
   first closing brace. Blanks the inner braces of nested comments (same
   length, so offsets and lines stay put), skipping strings and the other
   kinds of comment. With Directives, compiler directives are blanked too:
   the parser then reads every $IFDEF branch, which suits an outline better
   than the grammar's limits on where directives may stand. *)
procedure BlankNestedBraces(var S: string; Directives: Boolean = False);
{ the library file name of a grammar or runtime for this platform }
function TSLibName(const Base: string): string;

var
  { set by the host: candidate directories for the runtime, best first }
  TSSearchDirs: TStringList = nil;

implementation

type
  PTSQueryError = ^LongWord;
  TParserNew = function: Pointer; cdecl;
  TParserDelete = procedure(P: Pointer); cdecl;
  TParserSetLanguage = function(P, Lang: Pointer): Boolean; cdecl;
  TParserParseString = function(P, Old: Pointer; S: PChar; Len: LongWord): Pointer; cdecl;
  TTreeDelete = procedure(T: Pointer); cdecl;
  TTreeRootNode = function(T: Pointer): TSNode; cdecl;
  TNodeByte = function(N: TSNode): LongWord; cdecl;
  TNodePoint = function(N: TSNode): TSPoint; cdecl;
  TNodeString = function(N: TSNode): PChar; cdecl;
  TQueryNew = function(Lang: Pointer; S: PChar; Len: LongWord; ErrOffset: PLongWord;
    ErrType: PTSQueryError): Pointer; cdecl;
  TQueryCaptureCount = function(Q: Pointer): LongWord; cdecl;
  TQueryCaptureName = function(Q: Pointer; Index: LongWord; Len: PLongWord): PChar; cdecl;
  TCursorNew = function: Pointer; cdecl;
  TCursorDelete = procedure(C: Pointer); cdecl;
  TCursorExec = procedure(C, Q: Pointer; N: TSNode); cdecl;
  TCursorNextMatch = function(C: Pointer; out M: TSQueryMatch): Boolean; cdecl;
  TLanguageFn = function: Pointer; cdecl;
  TFreeFn = procedure(P: Pointer); cdecl;

var
  Lib: TLibHandle = NilHandle;
  Tried: Boolean = False;
  Info: string = '';
  ts_parser_new: TParserNew;
  ts_parser_delete: TParserDelete;
  ts_parser_set_language: TParserSetLanguage;
  ts_parser_parse_string: TParserParseString;
  ts_tree_delete: TTreeDelete;
  ts_tree_root_node: TTreeRootNode;
  ts_node_start_byte, ts_node_end_byte: TNodeByte;
  ts_node_start_point, ts_node_end_point: TNodePoint;
  ts_node_string: TNodeString;
  ts_query_new: TQueryNew;
  ts_query_capture_count: TQueryCaptureCount;
  ts_query_capture_name_for_id: TQueryCaptureName;
  ts_query_cursor_new: TCursorNew;
  ts_query_cursor_delete: TCursorDelete;
  ts_query_cursor_exec: TCursorExec;
  ts_query_cursor_next_match: TCursorNextMatch;
  ts_current_free: ^TFreeFn = nil;

  Grammars: TStringList = nil;   // "path|entry" -> TSLanguage (Objects), errors cached as ''
  GrammarErrs: TStringList = nil;
  Queries: TList = nil;          // PTSQuery, matched by QueryKeys
  QueryKeys: TStringList = nil;

procedure BlankNestedBraces(var S: string; Directives: Boolean);
var
  I, N, Depth: Integer;
begin
  I := 1;
  N := Length(S);
  while I <= N do
    case S[I] of
      '''':   // a string: to its closing quote ('' inside is two strings)
        begin
          Inc(I);
          while (I <= N) and not (S[I] in ['''', #10]) do Inc(I);
          Inc(I);
        end;
      '/':
        if (I < N) and (S[I + 1] = '/') then
          while (I <= N) and (S[I] <> #10) do Inc(I)
        else
          Inc(I);
      '(':
        if (I < N) and (S[I + 1] = '*') then
        begin
          Inc(I, 2);
          while (I < N) and not ((S[I] = '*') and (S[I + 1] = ')')) do Inc(I);
          Inc(I, 2);
        end
        else
          Inc(I);
      '{':
        if Directives and (I < N) and (S[I + 1] = '$') then
        begin
          while (I <= N) and (S[I] <> '}') do
          begin
            if not (S[I] in [#10, #13]) then S[I] := ' ';
            Inc(I);
          end;
          if I <= N then S[I] := ' ';
          Inc(I);
        end
        else
        begin
          Depth := 1;
          Inc(I);
          while (I <= N) and (Depth > 0) do
          begin
            if S[I] = '{' then
            begin
              Inc(Depth);
              S[I] := ' ';
            end
            else if S[I] = '}' then
            begin
              Dec(Depth);
              if Depth > 0 then S[I] := ' ';
            end;
            Inc(I);
          end;
        end;
    else
      Inc(I);
    end;
end;

function TSLibName(const Base: string): string;
begin
  {$IF defined(WINDOWS)}
  Result := Base + '.dll';
  {$ELSEIF defined(DARWIN)}
  Result := Base + '.dylib';
  {$ELSE}
  Result := Base + '.so';
  {$ENDIF}
end;

function TryLoad(const FN: string): Boolean;
begin
  Lib := LoadLibrary(FN);
  Result := Lib <> NilHandle;
  if Result then Info := FN;
end;

function Bind(const Name: string): Pointer;
begin
  Result := GetProcAddress(Lib, Name);
  if Result = nil then raise Exception.CreateFmt('the tree-sitter runtime has no %s', [Name]);
end;

function TSAvailable: Boolean;
var
  I: Integer;
  Names: array of string;
  N, D: string;
begin
  if Tried then Exit(Lib <> NilHandle);
  Tried := True;
  {$IFDEF WINDOWS}
  Names := ['tree-sitter.dll', 'libtree-sitter.dll'];
  {$ELSE}
  Names := [TSLibName('libtree-sitter'), TSLibName('libtree-sitter') + '.0'];
  {$ENDIF}
  N := GetEnvironmentVariable('OTB_TREESITTER');
  if (N <> '') and FileExists(N) then TryLoad(N);
  if (Lib = NilHandle) and (TSSearchDirs <> nil) then
    for I := 0 to TSSearchDirs.Count - 1 do
    begin
      D := IncludeTrailingPathDelimiter(TSSearchDirs[I]);
      for N in Names do
        if (Lib = NilHandle) and FileExists(D + N) then TryLoad(D + N);
      if Lib <> NilHandle then Break;
    end;
  if Lib = NilHandle then   // the system's
    for N in Names do
      if (Lib = NilHandle) then TryLoad(N);
  if Lib = NilHandle then
  begin
    Info := 'tree-sitter runtime not found';
    Exit(False);
  end;
  try
    Pointer(ts_parser_new) := Bind('ts_parser_new');
    Pointer(ts_parser_delete) := Bind('ts_parser_delete');
    Pointer(ts_parser_set_language) := Bind('ts_parser_set_language');
    Pointer(ts_parser_parse_string) := Bind('ts_parser_parse_string');
    Pointer(ts_tree_delete) := Bind('ts_tree_delete');
    Pointer(ts_tree_root_node) := Bind('ts_tree_root_node');
    Pointer(ts_node_start_byte) := Bind('ts_node_start_byte');
    Pointer(ts_node_end_byte) := Bind('ts_node_end_byte');
    Pointer(ts_node_start_point) := Bind('ts_node_start_point');
    Pointer(ts_node_end_point) := Bind('ts_node_end_point');
    Pointer(ts_node_string) := Bind('ts_node_string');
    Pointer(ts_query_new) := Bind('ts_query_new');
    Pointer(ts_query_capture_count) := Bind('ts_query_capture_count');
    Pointer(ts_query_capture_name_for_id) := Bind('ts_query_capture_name_for_id');
    Pointer(ts_query_cursor_new) := Bind('ts_query_cursor_new');
    Pointer(ts_query_cursor_delete) := Bind('ts_query_cursor_delete');
    Pointer(ts_query_cursor_exec) := Bind('ts_query_cursor_exec');
    Pointer(ts_query_cursor_next_match) := Bind('ts_query_cursor_next_match');
    ts_current_free := GetProcAddress(Lib, 'ts_current_free');
  except
    on E: Exception do
    begin
      Info := Info + ': ' + E.Message;
      UnloadLibrary(Lib);
      Lib := NilHandle;
      Exit(False);
    end;
  end;
  Result := True;
end;

function TSRuntimeInfo: string;
begin
  TSAvailable;
  Result := Info;
end;

function TSLoadLanguage(const Path, Entry: string; out Err: string): Pointer;
var
  Key, FN: string;
  I: Integer;
  H: TLibHandle;
  F: TLanguageFn;
  P: Pointer;
begin
  Result := nil;
  Err := '';
  if not TSAvailable then
  begin
    Err := Info;
    Exit;
  end;
  Key := Path + '|' + Entry;
  I := Grammars.IndexOf(Key);
  if I >= 0 then
  begin
    Result := Pointer(Grammars.Objects[I]);
    if Result = nil then Err := GrammarErrs[I];
    Exit;
  end;
  // the path may leave out the extension
  FN := Path;
  if not FileExists(FN) and FileExists(TSLibName(Path)) then FN := TSLibName(Path);
  if not FileExists(FN) then Err := 'no grammar library ' + TSLibName(Path)
  else
  begin
    H := LoadLibrary(FN);
    if H = NilHandle then Err := 'cannot load ' + FN
    else
    begin
      F := TLanguageFn(GetProcAddress(H, Entry));
      if not Assigned(F) then Err := Format('%s has no %s()', [FN, Entry])
      else
      begin
        Result := F();
        // a parser refuses a grammar of an ABI the runtime does not know
        if Result <> nil then
        begin
          P := ts_parser_new();
          if not ts_parser_set_language(P, Result) then
          begin
            Err := 'grammar ' + FN + ' does not suit this tree-sitter runtime (ABI)';
            Result := nil;
          end;
          ts_parser_delete(P);
        end;
      end;
    end;
  end;
  Grammars.AddObject(Key, TObject(Result));
  GrammarErrs.Add(Err);
end;

function TSCompileQuery(Lang: Pointer; const Source: string; out Err: string): PTSQuery;
const
  ErrNames: array[0..6] of string = ('', 'syntax error', 'unknown node type',
    'unknown field', 'bad capture', 'impossible pattern', 'language');
var
  Key, Name: string;
  I: Integer;
  Off, ET, N, Len: LongWord;
  Q: Pointer;
  P: PChar;
begin
  Result := nil;
  Err := '';
  Key := IntToHex(PtrUInt(Lang), 16) + #0 + Source;
  I := QueryKeys.IndexOf(Key);
  if I >= 0 then Exit(PTSQuery(Queries[I]));
  Off := 0;
  ET := 0;
  Q := ts_query_new(Lang, PChar(Source), Length(Source), @Off, @ET);
  if Q = nil then
  begin
    if ET <= 6 then Err := ErrNames[ET] else Err := 'error';
    Name := Copy(Source, 1, Off);
    Err := Format('outline query: %s at line %d: %s', [Err,
      Length(Name) - Length(StringReplace(Name, #10, '', [rfReplaceAll])) + 1,
      Trim(Copy(Source, Off + 1, 40))]);
    Exit;
  end;
  New(Result);
  Result^.Query := Q;
  Result^.NameCapture := -1;
  Result^.ScopeCapture := -1;
  Result^.SigCapture := -1;
  N := ts_query_capture_count(Q);
  SetLength(Result^.DefKinds, N);
  for I := 0 to Integer(N) - 1 do
  begin
    Len := 0;
    P := ts_query_capture_name_for_id(Q, I, @Len);
    SetString(Name, P, Len);
    if Name = 'name' then Result^.NameCapture := I
    else if Name = 'scope' then Result^.ScopeCapture := I
    else if Name = 'signature' then Result^.SigCapture := I
    else if Copy(Name, 1, 11) = 'definition.' then
      Result^.DefKinds[I] := Copy(Name, 12, MaxInt)
    else
      Result^.DefKinds[I] := '';
  end;
  Queries.Add(Result);
  QueryKeys.Add(Key);
end;

function TSOutline(Lang: Pointer; Q: PTSQuery; const Text: string): TTSDefArray;
var
  Parser, Tree, Cursor: Pointer;
  M: TSQueryMatch;
  C: PTSQueryCapture;
  I, N: Integer;
  HaveDef, HaveName: Boolean;
  D: TTSDef;
  NameNode: TSNode;
  S, E: LongWord;
begin
  Result := nil;
  if (Lang = nil) or (Q = nil) or (Lib = NilHandle) then Exit;
  N := 0;
  Parser := ts_parser_new();
  try
    if not ts_parser_set_language(Parser, Lang) then Exit;
    Tree := ts_parser_parse_string(Parser, nil, PChar(Text), Length(Text));
    if Tree = nil then Exit;
    Cursor := ts_query_cursor_new();
    try
      ts_query_cursor_exec(Cursor, Q^.Query, ts_tree_root_node(Tree));
      while ts_query_cursor_next_match(Cursor, M) do
      begin
        HaveDef := False;
        HaveName := False;
        D := Default(TTSDef);
        D.Pattern := M.pattern_index;
        C := M.captures;
        for I := 0 to M.capture_count - 1 do
        begin
          if Integer(C^.index) = Q^.NameCapture then
          begin
            NameNode := C^.node;
            HaveName := True;
          end
          else if Integer(C^.index) = Q^.ScopeCapture then
          begin
            S := ts_node_start_byte(C^.node);
            E := ts_node_end_byte(C^.node);
            D.Scope := Copy(Text, S + 1, E - S);
          end
          else if Integer(C^.index) = Q^.SigCapture then
          begin
            S := ts_node_start_byte(C^.node);
            E := ts_node_end_byte(C^.node);
            D.Signature := Copy(Text, S + 1, E - S);
          end
          else if (C^.index < LongWord(Length(Q^.DefKinds))) and
            (Q^.DefKinds[C^.index] <> '') and not HaveDef then
          begin
            HaveDef := True;
            D.Kind := Q^.DefKinds[C^.index];
            D.StartByte := ts_node_start_byte(C^.node);
            D.EndByte := ts_node_end_byte(C^.node);
            D.StartRow := ts_node_start_point(C^.node).row;
            D.EndRow := ts_node_end_point(C^.node).row;
          end;
          Inc(C);
        end;
        if not HaveDef then Continue;
        D.NameRow := D.StartRow;
        if HaveName then
        begin
          S := ts_node_start_byte(NameNode);
          E := ts_node_end_byte(NameNode);
          D.NameRow := ts_node_start_point(NameNode).row;
        end
        else
        begin
          // no @name: the definition's first line
          S := D.StartByte;
          E := S;
          while (E < D.EndByte) and (E < LongWord(Length(Text))) and
            not (Text[E + 1] in [#10, #13]) do Inc(E);
        end;
        D.Name := Trim(Copy(Text, S + 1, E - S));
        if D.Name = '' then Continue;
        if N >= Length(Result) then SetLength(Result, N * 2 + 16);
        Result[N] := D;
        Inc(N);
      end;
    finally
      ts_query_cursor_delete(Cursor);
      ts_tree_delete(Tree);
    end;
  finally
    ts_parser_delete(Parser);
    SetLength(Result, N);
  end;
end;

function TSTreeString(Lang: Pointer; const Text: string): string;
var
  Parser, Tree: Pointer;
  P: PChar;
begin
  Result := '';
  if (Lang = nil) or not TSAvailable then Exit;
  Parser := ts_parser_new();
  try
    if not ts_parser_set_language(Parser, Lang) then Exit;
    Tree := ts_parser_parse_string(Parser, nil, PChar(Text), Length(Text));
    if Tree = nil then Exit;
    try
      P := ts_node_string(ts_tree_root_node(Tree));
      Result := P;
      if (ts_current_free <> nil) and Assigned(ts_current_free^) then ts_current_free^(P);
    finally
      ts_tree_delete(Tree);
    end;
  finally
    ts_parser_delete(Parser);
  end;
end;

initialization
  Grammars := TStringList.Create;
  GrammarErrs := TStringList.Create;
  Queries := TList.Create;
  QueryKeys := TStringList.Create;
  TSSearchDirs := TStringList.Create;

end.
