unit tagfirst;

{ Searches try the tags first. A search for a symbol's name goes to where it
  is defined; its uses are the ordinary text search after that.

  - Find in the file (the Find dialog, search_forward/backward) goes to the
    name's definition in this file, unless the caret is on one already; Search
    Again then finds the uses.
  - Replace with prompts offers the definition in this file first, then every
    match as usual (the definition is not asked about twice).
  - File Find lists the definitions in the tree first, then the text matches.
  - File Replace does the files with a definition first.

  Only names (Foo, Foo.Bar, Foo::Bar) are looked up, in the tags otb knows
  (Tools > Generate Tags); without tags, or for any other text, searches are
  text searches as before. Case follows the search's case setting. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, tagindex;

type
  TLineArray = array of Integer;

{ Pat could be a symbol's name }
function SymbolLike(const Pat: string): Boolean;
{ the definitions of Pat in the tags for NearFile (a file, or a directory with
  a trailing separator), with the search's case; nil: none, or Pat is not a name }
function TagDefinitions(const Pat, NearFile: string): TTagEntries;
{ the same in the tags Files, with the case MatchCase; reads no editor state,
  so a thread can call it (searchrace). Cancel^ set: it gives up (nil) }
function TagDefinitionsIn(const Files: TStringArray; const Pat: string;
  MatchCase: Boolean; Cancel: PBoolean = nil): TTagEntries;
{ the definition line to go to from line Cur, of A (sorted), wrapping; 0 when
  there is none, or Cur is one (the uses are next then) }
function PickDefinition(const A: TLineArray; Cur: Integer; Backward: Boolean): Integer;
{ the caret to Pat on Line, shown as a search shows a match }
procedure ShowDefinitionAt(const Pat: string; Line: Integer);
{ the lines (1-based, sorted, each once) Defs has in FileName, found in Lines
  (the file's text now) }
function DefinitionLines(const Defs: TTagEntries; const FileName: string;
  Lines: TStrings): TLineArray;

{ Find: goes to Pat's next definition in the file shown (wrapping); False
  when there is none, or the caret is on one: search the text then }
function FindDefinitionFirst(const Pat: string; Backward: Boolean): Boolean;
{ the first line in the file shown that defines Pat }
function DefinitionInFile(const Pat: string; out Line: Integer): Boolean;

implementation

uses
  LazFileUtils, edcore, buffers, flashmark;

function SymbolLike(const Pat: string): Boolean;
var
  I: Integer;
begin
  Result := (Pat <> '') and (Pat[1] in ['A'..'Z', 'a'..'z', '_']) and
    (Pat[Length(Pat)] in ['A'..'Z', 'a'..'z', '0'..'9', '_']);
  if not Result then Exit;
  for I := 2 to Length(Pat) - 1 do
    case Pat[I] of
      'A'..'Z', 'a'..'z', '0'..'9', '_': ;
      // a dot means any character to a regular expression
      '.': if SearchRegex then Exit(False);
      ':': ;
    else
      Exit(False);
    end;
end;

function SameName(const A, B: string; MatchCase: Boolean): Boolean;
begin
  if MatchCase then Result := A = B else Result := SameText(A, B);
end;

function TagDefinitions(const Pat, NearFile: string): TTagEntries;
begin
  Result := nil;
  if not SymbolLike(Pat) then Exit;
  Result := TagDefinitionsIn(KnownTagFiles(NearFile), Pat, SearchCase);
end;

function TagDefinitionsIn(const Files: TStringArray; const Pat: string;
  MatchCase: Boolean; Cancel: PBoolean): TTagEntries;
var
  A: TTagEntries;
  I, N: Integer;
begin
  Result := nil;
  if Length(Files) = 0 then Exit;
  A := LookupTags(Files, Pat, True, Cancel);
  SetLength(Result, Length(A));
  N := 0;
  for I := 0 to High(A) do
    if SameName(A[I].Name, Pat, MatchCase) or
      SameName(TagTail(A[I].Name), TagTail(Pat), MatchCase) then
    begin
      Result[N] := A[I];
      Inc(N);
    end;
  SetLength(Result, N);
end;

function DefinitionLines(const Defs: TTagEntries; const FileName: string;
  Lines: TStrings): TLineArray;
var
  R: TTagResolver;
  I, J, L, N: Integer;
  Found, Seen: Boolean;
begin
  Result := nil;
  N := 0;
  R := nil;
  try
    for I := 0 to High(Defs) do
    begin
      if not SameFileName(Defs[I].FileName, FileName) then Continue;
      if R = nil then R := TTagResolver.Create(Lines);
      L := R.Resolve(Defs[I], Found);
      if (L < 1) or (L > Lines.Count) then Continue;
      Seen := False;
      for J := 0 to N - 1 do
        if Result[J] = L then Seen := True;
      if Seen then Continue;
      // sorted as it goes
      SetLength(Result, N + 1);
      J := N;
      while (J > 0) and (Result[J - 1] > L) do
      begin
        Result[J] := Result[J - 1];
        Dec(J);
      end;
      Result[J] := L;
      Inc(N);
    end;
  finally
    R.Free;
  end;
end;

{ the definitions of Pat in the file shown (nil: none, or no file) }
function LinesHere(const Pat: string): TLineArray;
var
  B: TBuffer;
  Defs: TTagEntries;
begin
  Result := nil;
  if Frm = nil then Exit;
  B := Frm.Buffer;
  // a large file is a window on the file: its lines are not all there
  if (B.FileName = '') or B.IsLarge then Exit;
  Defs := TagDefinitions(Pat, B.FileName);
  if Length(Defs) > 0 then Result := DefinitionLines(Defs, B.FileName, B.Master.Lines);
end;

procedure ShowDefinitionAtJump(const Pat: string; Line: Integer);
var
  O: TSearchOptions;
begin
  MoveTo(Line, 1);
  O := DefaultSearchOptions(False, False);
  O.Regex := False;
  if SearchSimple(Pat, O) and (CurLine = Line) then
  begin
    FlashSelection(Ed);
    Exit;
  end;
  // the tag's name is not as typed (a qualified name): only the line
  MoveTo(Line, 1);
  FlashNameOnLine(Ed, Ed.CaretY, TagTail(Pat));
end;

{ a jump: centred when it lands off screen (edcore.BeginJump) }
procedure ShowDefinitionAt(const Pat: string; Line: Integer);
begin
  BeginJump;
  try
    ShowDefinitionAtJump(Pat, Line);
  finally
    EndJump;
  end;
end;

function PickDefinition(const A: TLineArray; Cur: Integer; Backward: Boolean): Integer;
var
  I, L: Integer;
begin
  Result := 0;
  if Length(A) = 0 then Exit;
  for I := 0 to High(A) do
    if A[I] = Cur then Exit;   // at a definition: its uses are next
  if Backward then
  begin
    L := A[High(A)];
    for I := High(A) downto 0 do
      if A[I] < Cur then
      begin
        L := A[I];
        Break;
      end;
  end
  else
  begin
    L := A[0];
    for I := 0 to High(A) do
      if A[I] > Cur then
      begin
        L := A[I];
        Break;
      end;
  end;
  Result := L;
end;

function FindDefinitionFirst(const Pat: string; Backward: Boolean): Boolean;
var
  L: Integer;
begin
  L := PickDefinition(LinesHere(Pat), CurLine, Backward);
  Result := L > 0;
  if Result then ShowDefinitionAt(Pat, L);
end;

function DefinitionInFile(const Pat: string; out Line: Integer): Boolean;
var
  A: TLineArray;
begin
  A := LinesHere(Pat);
  Result := Length(A) > 0;
  if Result then Line := A[0] else Line := 0;
end;

end.
