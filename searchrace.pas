unit searchrace;

{ Find in the file shown, racing: when the pattern is a name and there are
  tags (ctags' or tree-sitter's), two threads start at once:

  - the text search, from the caret, as Find always searched;
  - the tags' definition of the name in this file (as tagfirst finds it).

  Whichever finds something first is where the caret goes, the match drawn
  with the landing flash (flashmark); the other thread is told to stop and
  its answer is dropped. A thread that finds nothing does not win: the other
  one is waited for. Both work on a copy of the lines, so neither touches the
  editor; only the main thread moves the caret.

  The main thread waits for the first answer, as a search always made it
  wait, so macros, scripts and Search Again see a finished search. What used
  to make searches slow, reading a tag index (and re-tagging changed files on
  the main thread), no longer holds up a text match.

  Option search_race (default on); off, a search tries the tags first and
  then the text, one after the other, as before.

  The case setting of the searches (SearchCase) is remembered between
  sessions in ConfigDir/search_case; the first search ever ignores case. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils;

type
  TFindHow = (fhNone, fhText, fhDefinition);

var
  RaceSearches: Boolean = True;

{ Find Pat from the caret (the Find dialog, search_forward/back, ed.find) }
function FindRacing(const Pat: string; Backward: Boolean): TFindHow;

{ the remembered case setting into SearchCase (once, at start), and back }
procedure LoadSearchCase;
procedure SaveSearchCase;

implementation

uses
  edcore, buffers, tagindex, tagfirst, largefile, flashmark, cmdextra;

type
  { what the two threads share; freed when the last of them (and the
    search) lets go of it }
  TRaceState = class(TInterfacedObject)
  public
    Lines: TStringList;
    Pat, FileName: string;
    Files: TStringArray;
    Backward, MatchCase, Regex, WholeWord: Boolean;
    CaretLine, CaretCol: Integer;
    Cancelled: Boolean;       // the search has its answer: stop
    Lock: TRTLCriticalSection;
    Wake: PRTLEvent;
    Seq: Integer;             // finishing order
    TextDone, TextFailed: Boolean;
    TextLine, TextCol, TextRank: Integer;   // TextLine 0: no match
    TagDone: Boolean;
    TagLine, TagRank: Integer;              // TagLine 0: nowhere to go
    constructor Create;
    destructor Destroy; override;
  end;

  TRaceWorker = class(TThread)
  protected
    FState: TRaceState;
    FKeep: IUnknown;   // keeps FState alive while this thread runs
  public
    constructor Create(AState: TRaceState);
  end;

  TTextWorker = class(TRaceWorker)
  protected
    procedure Execute; override;
  end;

  TTagWorker = class(TRaceWorker)
  protected
    procedure Execute; override;
  end;

constructor TRaceState.Create;
begin
  inherited Create;
  Lines := TStringList.Create;
  InitCriticalSection(Lock);
  Wake := RTLEventCreate;
end;

destructor TRaceState.Destroy;
begin
  RTLEventDestroy(Wake);
  DoneCriticalSection(Lock);
  Lines.Free;
  inherited Destroy;
end;

constructor TRaceWorker.Create(AState: TRaceState);
begin
  FState := AState;
  FKeep := AState;
  inherited Create(True);
  FreeOnTerminate := True;
end;

procedure TTextWorker.Execute;
var
  S: TRaceState;
  M: TLineMatcher;
  L, P, N: Integer;
  Failed: Boolean;
begin
  S := FState;
  L := 0;
  P := 0;
  Failed := False;
  try
    M := TLineMatcher.Create(S.Pat, S.MatchCase, S.Regex, S.WholeWord);
    try
      N := S.Lines.Count;
      L := S.CaretLine;
      if S.Backward then
        while L >= 1 do
        begin
          if (L and 1023 = 0) and S.Cancelled then Exit;
          if L = S.CaretLine then P := M.LastBefore(S.Lines[L - 1], S.CaretCol)
          else P := M.Last(S.Lines[L - 1]);
          if P > 0 then Break;
          Dec(L);
        end
      else
        while L <= N do
        begin
          if (L and 1023 = 0) and S.Cancelled then Exit;
          if L = S.CaretLine then P := M.FirstFrom(S.Lines[L - 1], S.CaretCol)
          else P := M.First(S.Lines[L - 1]);
          if P > 0 then Break;
          Inc(L);
        end;
    finally
      M.Free;
    end;
  except
    // a pattern the matcher will not take: the editor's own search says why
    Failed := True;
    P := 0;
  end;
  EnterCriticalSection(S.Lock);
  try
    S.TextDone := True;
    S.TextFailed := Failed;
    Inc(S.Seq);
    S.TextRank := S.Seq;
    if P > 0 then
    begin
      S.TextLine := L;
      S.TextCol := P;
    end;
  finally
    LeaveCriticalSection(S.Lock);
  end;
  RTLEventSetEvent(S.Wake);
end;

procedure TTagWorker.Execute;
var
  S: TRaceState;
  Defs: TTagEntries;
  L: Integer;
begin
  S := FState;
  L := 0;
  try
    Defs := TagDefinitionsIn(S.Files, S.Pat, S.MatchCase, @S.Cancelled);
    if S.Cancelled then Exit;
    if Length(Defs) > 0 then
      L := PickDefinition(DefinitionLines(Defs, S.FileName, S.Lines),
        S.CaretLine, S.Backward);
  except
    L := 0;
  end;
  EnterCriticalSection(S.Lock);
  try
    S.TagDone := True;
    Inc(S.Seq);
    S.TagRank := S.Seq;
    S.TagLine := L;
  finally
    LeaveCriticalSection(S.Lock);
  end;
  RTLEventSetEvent(S.Wake);
end;

{ the old way: the definition first, then the text }
function FindInTurn(const Pat: string; Backward: Boolean): TFindHow;
begin
  if FindDefinitionFirst(Pat, Backward) then Exit(fhDefinition);
  if SearchSimple(Pat, DefaultSearchOptions(Backward, False)) then
  begin
    FlashSelection(Ed);
    Exit(fhText);
  end;
  Result := fhNone;
end;

function FindRacingJump(const Pat: string; Backward: Boolean): TFindHow;
var
  B: TBuffer;
  Files: TStringArray;
  State: TRaceState;
  Keep: IUnknown;
  Caret: TPoint;
  I: Integer;
  Text, Tags, Failed, Decided: Boolean;
  TextLine, TextCol, TagLine: Integer;
  Winner: TFindHow;
begin
  Result := fhNone;
  if Frm = nil then Exit;
  B := Frm.Buffer;
  // a large file is a window on the file, and has no definitions to offer
  if not RaceSearches or (B.FileName = '') or B.IsLarge or not SymbolLike(Pat) then
    Exit(FindInTurn(Pat, Backward));
  Files := KnownTagFiles(B.FileName);
  if Length(Files) = 0 then
    Exit(FindInTurn(Pat, Backward));

  State := TRaceState.Create;
  Keep := State;
  State.Pat := Pat;
  State.FileName := B.FileName;
  State.Files := Files;
  State.Backward := Backward;
  State.MatchCase := SearchCase;
  State.Regex := SearchRegex;
  State.WholeWord := SearchWord;
  State.Lines.Capacity := Ed.Lines.Count;
  for I := 0 to Ed.Lines.Count - 1 do
    State.Lines.Add(Ed.Lines[I]);
  // where the text search starts, as edcore's Search has it
  Caret := Ed.LogicalCaretXY;
  if Caret.Y > State.Lines.Count then Caret.Y := State.Lines.Count;
  if Caret.Y < 1 then Caret.Y := 1;
  if State.Lines.Count > 0 then
    if Caret.X > Length(State.Lines[Caret.Y - 1]) + 1 then
      Caret.X := Length(State.Lines[Caret.Y - 1]) + 1;
  State.CaretLine := Caret.Y;
  State.CaretCol := Caret.X;

  TTextWorker.Create(State).Start;
  TTagWorker.Create(State).Start;

  // the first to find something; nothing only when both found nothing
  repeat
    EnterCriticalSection(State.Lock);
    try
      Text := State.TextDone and (State.TextLine > 0);
      Tags := State.TagDone and (State.TagLine > 0);
      if Text and Tags then
      begin
        Text := State.TextRank < State.TagRank;
        Tags := not Text;
      end;
      Decided := Text or Tags or (State.TextDone and State.TagDone);
      if Text then Winner := fhText
      else if Tags then Winner := fhDefinition
      else Winner := fhNone;
      TextLine := State.TextLine;
      TextCol := State.TextCol;
      TagLine := State.TagLine;
      Failed := State.TextFailed;
    finally
      LeaveCriticalSection(State.Lock);
    end;
    if Decided then Break;
    RTLEventWaitFor(State.Wake, 20);
  until False;
  // the loser stops when it next looks, and frees itself
  State.Cancelled := True;
  Keep := nil;

  case Winner of
    fhDefinition:
      begin
        ShowDefinitionAt(Pat, TagLine);
        Result := fhDefinition;
      end;
    fhText:
      begin
        // the editor selects the match there, as its own search would
        MoveTo(TextLine, 1);
        Ed.LogicalCaretXY := Point(TextCol, TextLine);
        if SearchSimple(Pat, DefaultSearchOptions(False, False)) and
          (CurLine = TextLine) then
        begin
          FlashSelection(Ed);
          Result := fhText;
        end
        else
        begin
          // the copy and the editor disagree: the editor's search decides
          Ed.LogicalCaretXY := Caret;
          if SearchSimple(Pat, DefaultSearchOptions(Backward, False)) then
          begin
            FlashSelection(Ed);
            Result := fhText;
          end;
        end;
      end;
  else
    if Failed and SearchSimple(Pat, DefaultSearchOptions(Backward, False)) then
    begin
      FlashSelection(Ed);
      Result := fhText;
    end;
  end;
end;

{ a jump: centred when it lands off screen (edcore.BeginJump) }
function FindRacing(const Pat: string; Backward: Boolean): TFindHow;
begin
  BeginJump;
  try
    Result := FindRacingJump(Pat, Backward);
  finally
    EndJump;
  end;
end;

{ ---- the case setting, between sessions ---- }

var
  LoadedCase: string = '';
  CaseLoaded: Boolean = False;

function CaseFile: string;
begin
  Result := ConfigDir + 'search_case';
end;

procedure LoadSearchCase;
begin
  // once: a script reload keeps the session's setting
  if CaseLoaded then Exit;
  CaseLoaded := True;
  LoadedCase := '';
  try
    if FileExists(CaseFile) then LoadedCase := Trim(ReadFileText(CaseFile));
  except
    LoadedCase := '';
  end;
  // never chosen: searches ignore case
  SearchCase := LoadedCase = 'true';
end;

procedure SaveSearchCase;
var
  V: string;
begin
  if SearchCase then V := 'true' else V := 'false';
  if V = LoadedCase then Exit;
  try
    WriteFileText(CaseFile, V);
    LoadedCase := V;
  except
    // a read-only config: the setting lasts this session only
  end;
end;

end.
