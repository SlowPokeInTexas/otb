unit tstags;

{ Tags from tree-sitter, for one file at a time: the files being edited.

  A whole tree is tagged by ctags (taggen, several at once). When a file is
  edited or saved, its tags are made again from its text with its
  language's tree-sitter grammar and tags query (the language's
  treesitter.tags rules; C and C++ have them) - in milliseconds, in this
  process, with exact end lines and scopes.

  A tree-sitter grammar cannot see through every macro, so a file can have
  names ctags finds and tree-sitter does not. The tags are only used when
  they lose nothing: every name the file's current tags have (the ones
  ctags made) that is still a word in its text must be among them.
  Otherwise the caller uses ctags for that file, as before.

  Grammars and queries are loaded and compiled here, on the main thread
  (languages are looked up there too). }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, tagindex;

{ FileName's tags from Text with tree-sitter (FileName says the language
  and the grammar). False: its language has no tree-sitter tags, or they
  cannot be had (no runtime, a bad query). }
function TreeSitterTags(const FileName, Text: string; out Tags: TTagEntries): Boolean;

{ as TreeSitterTags, and only when no name of Blind (names tree-sitter
  cannot see in this file, BlindNames) is a word in Text; Missing: the
  first one that is }
function TreeSitterTagsChecked(const FileName, Text: string; const Blind: TStringArray;
  out Tags: TTagEntries; out Missing: string): Boolean;

{ the names of Old (the file's tags from ctags, made from Text) that
  tree-sitter does not find in Text and that are words in it: the file's
  blind spots. nil when there are none, or tree-sitter cannot read it. }
function BlindNames(const FileName, Text: string; const Old: TStringArray): TStringArray;

{ the language of FileName has tree-sitter tags }
function HasTreeSitterTags(const FileName: string): Boolean;

implementation

uses
  Masks, Generics.Collections, languages, treesitter, outline;

type
  TCompiled = record
    Key: string;          // grammar + #0 + query
    Lang: Pointer;
    Query: PTSQuery;
    Err: string;
  end;

var
  Compiled: array of TCompiled;
  Reported: TStringList = nil;

{ the tags rule of FileName's language that fits it; False: none }
function RuleFor(const FileName: string; out Grammar, Entry, Query: string): Boolean;
var
  L: TLanguage;
  I, J: Integer;
  Base: string;
  Fits: Boolean;
begin
  Result := False;
  L := DetectLanguage(FileName, '');
  if (L = nil) or (Length(L.TSTags) = 0) then Exit;
  Base := ExtractFileName(FileName);
  for I := 0 to High(L.TSTags) do
  begin
    Fits := Length(L.TSTags[I].Files) = 0;
    for J := 0 to High(L.TSTags[I].Files) do
      if MatchesMask(Base, L.TSTags[I].Files[J], False) then Fits := True;
    if not Fits then Continue;
    Grammar := L.TSTags[I].Grammar;
    Entry := L.TSTags[I].Entry;
    Query := L.TSTags[I].Query;
    Exit(True);
  end;
end;

function HasTreeSitterTags(const FileName: string): Boolean;
var
  G, E, Q: string;
begin
  Result := RuleFor(FileName, G, E, Q);
end;

{ the grammar and compiled query, once each }
function Compile(const Grammar, Entry, Query: string; out Lang: Pointer;
  out Q: PTSQuery): Boolean;
var
  I: Integer;
  Key, Err: string;
begin
  Lang := nil;
  Q := nil;
  Key := Grammar + #0 + Entry + #0 + Query;
  for I := 0 to High(Compiled) do
    if Compiled[I].Key = Key then
    begin
      Lang := Compiled[I].Lang;
      Q := Compiled[I].Query;
      Exit(Q <> nil);
    end;
  Err := '';
  SetTSSearchDirs;
  if TSAvailable then
  begin
    Lang := TSLoadLanguage(Grammar, Entry, Err);
    if Lang <> nil then Q := TSCompileQuery(Lang, Query, Err);
  end
  else
    Err := 'no tree-sitter runtime';
  SetLength(Compiled, Length(Compiled) + 1);
  Compiled[High(Compiled)].Key := Key;
  Compiled[High(Compiled)].Lang := Lang;
  Compiled[High(Compiled)].Query := Q;
  Compiled[High(Compiled)].Err := Err;
  if (Q = nil) and (Reported.IndexOf(Grammar) < 0) then
  begin
    Reported.Add(Grammar);
    // once: the tags of such files come from ctags
    if Err <> '' then WriteLn(StdErr, 'otb: tree-sitter tags (', ExtractFileName(Grammar), '): ', Err);
  end;
  Result := Q <> nil;
end;

{ the parameters as ctags writes them: one line, no space inside the
  parentheses or after a comma }
function Signature(const S: string): string;
var
  I: Integer;
  C: Char;
  Space: Boolean;
begin
  Result := '';
  Space := False;
  for I := 1 to Length(S) do
  begin
    C := S[I];
    if C in [' ', #9, #10, #13] then
    begin
      Space := Result <> '';
      Continue;
    end;
    if Space and not (C in [')', ',']) and (Result <> '') and
      not (Result[Length(Result)] in ['(', ',']) then Result := Result + ' ';
    Space := False;
    Result := Result + C;
  end;
end;

const
  // a macro the grammar cannot see through can make it read a statement as
  // a definition (a function called if): a keyword is never a tag's name
  Keywords = ' if else for while do switch case default return goto break continue' +
    ' sizeof typedef struct union enum class namespace template typename using' +
    ' static extern const volatile register auto inline virtual public private' +
    ' protected friend operator new delete this throw try catch void int char' +
    ' short long float double signed unsigned bool true false nullptr ';

function IsKeyword(const Name: string): Boolean;
begin
  Result := Pos(' ' + Name + ' ', Keywords) > 0;
end;

function IsContainer(const Kind: string): Boolean;
begin
  Result := (Kind = 'struct') or (Kind = 'union') or (Kind = 'enum') or
    (Kind = 'class') or (Kind = 'namespace');
end;

function Min(A, B: LongWord): LongWord;
begin
  if A < B then Result := A else Result := B;
end;

{ a declaration that only says something is elsewhere: not a tag }
function IsExtern(const Text: string; StartByte, EndByte: LongWord): Boolean;
var
  S: string;
begin
  S := Copy(Text, StartByte + 1, Min(EndByte - StartByte, 200));
  Result := (Copy(S, 1, 7) = 'extern ') or (Pos(' extern ', S) > 0) or
    (Copy(S, 1, 7) = 'extern'#9);
end;

function HasBody(const Kind: string): Boolean;
begin
  Result := IsContainer(Kind) or (Kind = 'function');
end;

{ the brace that closes the first one from From (0-based byte offsets), as
  ctags finds a body's end: comments, strings and character literals do not
  count; -1 when there is none, or a ; comes first (a declaration) }
function BraceEnd(const Text: string; From, Limit: LongWord): Integer;
var
  P, L, Depth: Integer;
  C, Q: Char;
begin
  Result := -1;
  L := Length(Text);
  P := From + 1;
  Depth := 0;
  while P <= L do
  begin
    C := Text[P];
    if (C = '/') and (P < L) and (Text[P + 1] = '/') then
    begin
      while (P <= L) and (Text[P] <> #10) do Inc(P);
      Continue;
    end;
    if (C = '/') and (P < L) and (Text[P + 1] = '*') then
    begin
      Inc(P, 2);
      while (P < L) and not ((Text[P] = '*') and (Text[P + 1] = '/')) do Inc(P);
      Inc(P, 2);
      Continue;
    end;
    if C in ['"', ''''] then
    begin
      Q := C;
      Inc(P);
      while (P <= L) and (Text[P] <> Q) and (Text[P] <> #10) do
      begin
        if Text[P] = '\' then Inc(P);
        Inc(P);
      end;
      Inc(P);
      Continue;
    end;
    if C = '{' then Inc(Depth)
    else if C = '}' then
    begin
      Dec(Depth);
      if Depth = 0 then Exit(P - 1);
      if Depth < 0 then Exit;
    end
    else if (C = ';') and (Depth = 0) and (LongWord(P - 1) >= Limit) then
      Exit;   // past the definition and no body
    Inc(P);
  end;
end;

{ the 0-based row of byte offset B; Starts: where each row starts }
function RowOf(const Starts: array of Integer; B: Integer): Integer;
var
  Lo, Hi, M: Integer;
begin
  Lo := 0;
  Hi := High(Starts);
  while Lo < Hi do
  begin
    M := (Lo + Hi + 1) div 2;
    if Starts[M] <= B then Lo := M else Hi := M - 1;
  end;
  Result := Lo;
end;

function TreeSitterTags(const FileName, Text: string; out Tags: TTagEntries): Boolean;
var
  G, E, Qs: string;
  Lang: Pointer;
  Q: PTSQuery;
  D: TTSDefArray;
  T: TTSDef;
  Lines: TStringList;
  Stack: array of Integer;   // indexes into D: the containers around
  Starts: array of Integer;  // byte offsets where rows start
  I, J, N, SP, B: Integer;
  Scope: string;
begin
  Tags := nil;
  Result := False;
  if not RuleFor(FileName, G, E, Qs) then Exit;
  if not Compile(G, E, Qs, Lang, Q) then Exit;
  D := TSOutline(Lang, Q, Text);
  // a body ends at its closing brace, as ctags has it: a macro the grammar
  // cannot read can end a definition early in the syntax tree
  N := 1;
  for I := 1 to Length(Text) do
    if Text[I] = #10 then Inc(N);
  SetLength(Starts, N);
  Starts[0] := 0;
  N := 1;
  for I := 1 to Length(Text) do
    if Text[I] = #10 then
    begin
      Starts[N] := I;
      Inc(N);
    end;
  for I := 0 to High(D) do
  begin
    // the row of its last character (a #define's node takes its line break)
    if D[I].EndByte > D[I].StartByte then
      D[I].EndRow := RowOf(Starts, D[I].EndByte - 1);
    if HasBody(D[I].Kind) then
    begin
      B := BraceEnd(Text, D[I].StartByte, D[I].EndByte);
      if B >= 0 then
      begin
        D[I].EndByte := B + 1;
        D[I].EndRow := RowOf(Starts, B);
      end;
    end;
  end;
  // document order, outer before inner (as the outline sorts them)
  for I := 1 to High(D) do
  begin
    T := D[I];
    J := I - 1;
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
  Lines := TStringList.Create;
  try
    Lines.Text := Text;
    SetLength(Tags, Length(D));
    SetLength(Stack, Length(D) + 1);
    N := 0;
    SP := 0;
    for I := 0 to High(D) do
    begin
      // the same name twice (two patterns, or one node seen twice)
      if (I > 0) and (D[I].StartByte = D[I - 1].StartByte) and
        (D[I].EndByte = D[I - 1].EndByte) and (D[I].Name = D[I - 1].Name) then Continue;
      while (SP > 0) and not ((D[I].StartByte >= D[Stack[SP - 1]].StartByte) and
        (D[I].EndByte <= D[Stack[SP - 1]].EndByte)) do Dec(SP);
      if (D[I].Kind = 'variable') and IsExtern(Text, D[I].StartByte, D[I].EndByte) then Continue;
      if IsKeyword(D[I].Name) then Continue;
      // the named containers around it, outermost first: A::B
      Scope := '';
      for J := 0 to SP - 1 do
        if D[Stack[J]].Name <> '' then
        begin
          if Scope <> '' then Scope := Scope + '::';
          Scope := Scope + D[Stack[J]].Name;
        end;
      // Foo of Foo::Bar written outside Foo
      if D[I].Scope <> '' then
      begin
        if Scope <> '' then Scope := Scope + '::';
        Scope := Scope + StringReplace(D[I].Scope, ' ', '', [rfReplaceAll]);
      end;
      Tags[N] := Default(TTagEntry);
      Tags[N].Name := D[I].Name;
      Tags[N].FileName := FileName;
      Tags[N].Kind := D[I].Kind;
      Tags[N].Scope := Scope;
      // the line of the name, as ctags gives it; the pattern is that line
      Tags[N].Line := D[I].NameRow + 1;
      Tags[N].EndLine := D[I].EndRow + 1;
      if Integer(D[I].NameRow) < Lines.Count then
        Tags[N].Pattern := Lines[D[I].NameRow];
      Tags[N].WholeLine := True;
      if D[I].Signature <> '' then Tags[N].Signature := Signature(D[I].Signature);
      Inc(N);
      if IsContainer(D[I].Kind) then
      begin
        Stack[SP] := I;
        Inc(SP);
      end;
    end;
    SetLength(Tags, N);
  finally
    Lines.Free;
  end;
  Result := True;
end;

{ the words of Text: identifiers }
procedure Words(const Text: string; Into: specialize THashSet<string>);
var
  I, S, L: Integer;
begin
  L := Length(Text);
  I := 1;
  while I <= L do
  begin
    if Text[I] in ['A'..'Z', 'a'..'z', '_'] then
    begin
      S := I;
      while (I <= L) and (Text[I] in ['A'..'Z', 'a'..'z', '0'..'9', '_']) do Inc(I);
      Into.Add(Copy(Text, S, I - S));
    end
    else
      Inc(I);
  end;
end;

function TreeSitterTagsChecked(const FileName, Text: string; const Blind: TStringArray;
  out Tags: TTagEntries; out Missing: string): Boolean;
var
  InText: specialize THashSet<string>;
  I: Integer;
begin
  Missing := '';
  Result := TreeSitterTags(FileName, Text, Tags);
  if not Result or (Length(Blind) = 0) then Exit;
  InText := specialize THashSet<string>.Create;
  try
    Words(Text, InText);
    for I := 0 to High(Blind) do
      if InText.Contains(Blind[I]) then
      begin
        Missing := Blind[I];
        Tags := nil;
        Exit(False);
      end;
  finally
    InText.Free;
  end;
end;

function BlindNames(const FileName, Text: string; const Old: TStringArray): TStringArray;
var
  Tags: TTagEntries;
  Have, InText, Seen: specialize THashSet<string>;
  I, N: Integer;
  W: string;
begin
  Result := nil;
  if (Length(Old) = 0) or not TreeSitterTags(FileName, Text, Tags) then Exit;
  Have := specialize THashSet<string>.Create;
  InText := specialize THashSet<string>.Create;
  Seen := specialize THashSet<string>.Create;
  try
    for I := 0 to High(Tags) do Have.Add(Tags[I].Name);
    Words(Text, InText);
    N := 0;
    for I := 0 to High(Old) do
    begin
      W := TagTail(Old[I]);
      // names ctags makes up (anonymous structs) are in no text
      if (W = '') or Have.Contains(W) or not InText.Contains(W) or Seen.Contains(W) then Continue;
      Seen.Add(W);
      if N >= Length(Result) then SetLength(Result, N * 2 + 8);
      Result[N] := W;
      Inc(N);
    end;
    SetLength(Result, N);
  finally
    Have.Free;
    InText.Free;
    Seen.Free;
  end;
end;

initialization
  Reported := TStringList.Create;

finalization
  Reported.Free;
  Compiled := nil;
end.
