unit bigfold;

{ Folding in large files (buffers.pas's large-file mode, where the editor
  holds only a window of the file).

  The folds of the whole file come from a background scan (TBigScan) over
  a snapshot of the document. It matches the same regex pairs and line
  rules as folding.pas's TFoldHighlighter, the same way: one block stack
  for every pair; an end closes the innermost open block of its pair and
  every block opened inside it; a language's pairs skip matches inside
  comments and strings; a block that ends on the line it starts on is no
  fold. A fold from line First to Last hides lines First + 1 .. Last.
  Lines here are 1-based document lines.

  Collapsed folds are kept apart from the fold list (TBigCollapse: the
  lines a fold had when it was collapsed), so they hold while a scan runs
  and outlive it. The outermost collapsed folds make the gaps: runs of
  lines the window leaves out (buffers.pas). A collapsed fold shows its
  first line; a hidden one (a fold rule's "hidden" state) shows none. }

{$mode objfpc}{$H+}
{ event handlers and callbacks keep their signatures, used or not }
{$WARN 5024 OFF}

interface

uses
  Classes, SysUtils, Math, RegExpr, Forms, ExtCtrls, largefile, syntax, folding;

type
  TBigFold = record
    First, Last: Int64;
    Kind: PtrUInt;     // folding.pas's block type (pair index + 1, or FoldManualBase + id)
  end;
  TBigFoldArray = array of TBigFold;

  TBigCollapse = record
    First, Last: Int64;
    Hidden: Boolean;   // its first line is hidden too
  end;
  TBigCollapses = array of TBigCollapse;

  { lines the window leaves out }
  TBigGap = record
    First, Last: Int64;
    Fold: Int64;       // first line of the (outermost) collapsed fold that makes it
    Header: Boolean;   // that line is shown, just before the gap
  end;
  TBigGaps = array of TBigGap;

  { a fold rule's state for one fold (TBigFolds.ApplyStates) }
  TBigStateAct = record
    First, Last: Int64;
    State: TFoldState;
  end;
  TBigStateActs = array of TBigStateAct;

  { what a scan reads and matches }
  TBigScanInput = record
    Snap: TDocSnapshot;
    Pairs: TFoldPairs;       // TFoldHighlighter.AllPairs
    Syntax: ISyntax;         // nil: no lexer (CodeOnly pairs match anywhere)
    Manual: TBigFoldArray;   // the line rules (1-based lines)
  end;

  { the lexer state a line starts in }
  TLexAt = record
    Line: Int64;
    State: Integer;
  end;
  TLexAtArray = array of TLexAt;

  TBigFolds = class
  private
    FFolds: TBigFoldArray;
    // from the last scan, for colouring: the lexer state at the start of
    // every LexStep-th line (line 1 + i * LexStep), and at the start of the
    // line after each fold
    FLex: array of Integer;
    FLexEnds: TLexAtArray;
    FCollapsed: TBigCollapses;
    FGaps: TBigGaps;
    FGapsValid: Boolean;
    FScan: TThread;
    FGen: Integer;
    FTimer: TTimer;
    FScanned: Boolean;
    FOnScanRequest: TNotifyEvent;
    FOnScanned: TNotifyEvent;
    procedure TimerFire(Sender: TObject);
    procedure ScanDone(Data: PtrInt);
    procedure ScanProgress(Data: PtrInt);
    procedure Changed;
    function IndexOfCollapse(First: Int64): Integer;
    function GetCollapse(I: Integer): TBigCollapse;
  public
    constructor Create;
    destructor Destroy; override;
    { the folds, by first line (outer before inner on one line) }
    function Count: Integer;
    function Fold(I: Integer): TBigFold;
    { the first fold starting on Line (the outermost), or -1 }
    function StartingAt(Line: Int64): Integer;
    { the nearest line at or before Line whose lexer state the last scan
      knows (Line itself after a fold's end): False if none (no scan, or
      no lexer) }
    function LexStateBefore(Line: Int64; out At: Int64; out State: Integer): Boolean;
    { the innermost fold holding Line (its first line counts), or -1 }
    function Around(Line: Int64): Integer;
    { the nearest fold around fold I (holding all of it), or -1 }
    function Enclosing(I: Integer): Integer;
    { the innermost fold holding Line that is not collapsed, or -1 }
    function OpenAround(Line: Int64): Integer;
    { how many folds are of block type Kind }
    function CountKind(Kind: PtrUInt): Integer;
    { the first fold of block type Kind, or -1 }
    function FirstOfKind(Kind: PtrUInt): Integer;
    { collapsed folds, by first line }
    function CollapsedCount: Integer;
    property Collapses[I: Integer]: TBigCollapse read GetCollapse;
    function IsCollapsed(First: Int64): Boolean;
    { the collapsed fold starting on First, if any }
    function FindCollapse(First: Int64; out C: TBigCollapse): Boolean;
    procedure Collapse(First, Last: Int64; Hidden: Boolean);
    function Expand(First: Int64): Boolean;
    procedure ExpandAll;
    { collapses every fold }
    procedure CollapseAll;
    { expands the collapsed folds that hide any of lines A..B; True if any }
    function Reveal(A, B: Int64): Boolean;
    procedure SetCollapses(const C: TBigCollapses);
    { sets many folds (by first line) expanded, collapsed or hidden }
    procedure ApplyStates(const Acts: TBigStateActs);
    { the window has a gap hiding lines First..Last (after its edits were
      saved): the collapsed fold that makes it starts just before it (or,
      hidden, on First) }
    procedure Anchor(First, Last: Int64; Header: Boolean);
    { the lines the outermost collapsed folds hide, in order }
    function Gaps: TBigGaps;
    { the gap that hides Line, or -1 }
    function GapAt(Line: Int64): Integer;
    { the first gap starting at or after Line (Length(Gaps) if none) }
    function GapFrom(Line: Int64): Integer;
    { moves every line through Map (edits in the window were saved to the
      document); Map must never go down as Line goes up }
    procedure Remap(Map: TFoldLineMap);
    { forgets the folds and the collapsed ones (the file was read again) }
    procedure Clear;
    { asks for a scan after Delay ms (OnScanRequest starts it) }
    procedure RequestScan(Delay: Integer = 300);
    procedure StartScan(const Input: TBigScanInput);
    procedure StopScan;
    { a scan is pending or running }
    function Scanning: Boolean;
    { a scan thread is running }
    function Running: Boolean;
    { waits for the running scan and takes its folds }
    procedure WaitScan;
    { a scan has finished since the fold list was last made stale }
    property Scanned: Boolean read FScanned;
    property OnScanRequest: TNotifyEvent read FOnScanRequest write FOnScanRequest;
    { a scan finished (the new folds are in) }
    property OnScanned: TNotifyEvent read FOnScanned write FOnScanned;
    { the collapsed folds as text ("first-last" or "first-lasth", comma
      separated), and back }
    function StateText: string;
    procedure SetStateText(const S: string);
  end;

{ the lines collapsed fold C hides }
function CollapseFirstHidden(const C: TBigCollapse): Int64;

var
  { shows how far a scan has got ('' when it is done) }
  BigFoldStatus: TProgressProc = nil;
  { the folds or the collapsed folds of a TBigFolds (Sender) changed }
  BigFoldsChanged: TNotifyEvent = nil;

implementation

const
  ScanBlock = 4 * 1024 * 1024;
  // lines between the lexer states a scan keeps
  LexStep = 256;
  MaxStateFolds = 100000;

type
  TOpenBlock = record
    Line: Int64;
    Kind: PtrUInt;
  end;

  TScanEvent = record
    Pos, Len: Integer;
    Pair: Integer;
    IsBegin: Boolean;
  end;

  { TBigScan }

  TBigScan = class(TThread)
  private
    FOwner: TBigFolds;
    FGen: Integer;
    FIn: TBigScanInput;
    FSyn: TSyntax;
    FBegins, FEnds: array of TRegExpr;
    // a character each must find on a line (#0: no such test)
    FBeginCh, FEndCh: array of Char;
    FStack: array of TOpenBlock;
    FSP: Integer;
    FOut: TBigFoldArray;
    FOutCount: Integer;
    FLex: array of Integer;
    FLexCount: Integer;
    FLexEnds: TLexAtArray;
    FLexEndCount: Integer;
    FEmitted: Boolean;
    FToks: TTokenArray;
    FTokCount: Integer;
    FState: Integer;
    { the first characters of the syntax's comments and strings: a line
      without any, starting outside them, needs no tokenizing }
    FTrigger: set of Char;
    FAlwaysTokenize: Boolean;
    FEv: array of TScanEvent;
    FByOpen, FByClose: TBigFoldArray;   // the line rules, by first / by last line
    FOpenAt, FCloseAt: Integer;
    FError: string;
    procedure Emit(First, Last: Int64; Kind: PtrUInt);
    procedure CloseKind(Kind: PtrUInt; Line: Int64);
    procedure Push(Line: Int64; Kind: PtrUInt);
    procedure SetTriggers;
    function NeedsTokens(const S: string): Boolean;
    function InCodeOnlyGap(APos, ALen: Integer): Boolean;
    procedure DoLine(const S: string; Line: Int64);
  protected
    procedure Execute; override;
  public
    constructor Create(AOwner: TBigFolds; AGen: Integer; const Input: TBigScanInput);
    destructor Destroy; override;
  end;

function CollapseFirstHidden(const C: TBigCollapse): Int64;
begin
  if C.Hidden then Result := C.First else Result := C.First + 1;
end;

{ sorts by First, then by Last going down (outer folds first) }
procedure SortFolds(var A: TBigFoldArray; N: Integer);
var
  T: TBigFoldArray;
  W, I, Lo, Mid, Hi, L, R, K: Integer;

  function Before(const X, Y: TBigFold): Boolean; inline;
  begin
    Result := (X.First < Y.First) or ((X.First = Y.First) and (X.Last > Y.Last));
  end;

begin
  if N < 2 then Exit;
  SetLength(T, N);
  W := 1;
  while W < N do
  begin
    Lo := 0;
    while Lo < N do
    begin
      Mid := Min(Lo + W, N);
      Hi := Min(Lo + 2 * W, N);
      L := Lo;
      R := Mid;
      K := Lo;
      while (L < Mid) and (R < Hi) do
      begin
        if Before(A[R], A[L]) then
        begin
          T[K] := A[R];
          Inc(R);
        end
        else
        begin
          T[K] := A[L];
          Inc(L);
        end;
        Inc(K);
      end;
      while L < Mid do begin T[K] := A[L]; Inc(L); Inc(K); end;
      while R < Hi do begin T[K] := A[R]; Inc(R); Inc(K); end;
      Lo := Hi;
    end;
    for I := 0 to N - 1 do A[I] := T[I];
    W := W * 2;
  end;
end;

{ TBigScan }

{ a character every match of regular expression P has, or #0 if none is
  known for sure: a plain or escaped punctuation character outside groups
  and classes, not made optional by a quantifier. Expressions with
  alternatives or inline options get #0, and so do letters (a modifier
  could make them match either case) }
function RequiredChar(const P: string): Char;
var
  I, N, Depth: Integer;
  C: Char;
  Lit: Boolean;
begin
  Result := #0;
  if (Pos('|', P) > 0) or (Pos('(?', P) > 0) then Exit;
  N := Length(P);
  I := 1;
  Depth := 0;
  while I <= N do
  begin
    C := P[I];
    Lit := False;
    case C of
      '\':
        begin
          if I = N then Exit;
          Inc(I);
          C := P[I];
          Lit := not (C in ['a'..'z', 'A'..'Z', '0'..'9']);
        end;
      '[':
        begin
          // to the end of the class
          Inc(I);
          if (I <= N) and (P[I] = '^') then Inc(I);
          if (I <= N) and (P[I] = ']') then Inc(I);
          while (I <= N) and (P[I] <> ']') do
          begin
            if P[I] = '\' then Inc(I);
            Inc(I);
          end;
        end;
      '(': Inc(Depth);
      ')': Dec(Depth);
      // a {n,m} quantifier
      '{':
        while (I < N) and (P[I] <> '}') do Inc(I);
      '.', '^', '$', '*', '+', '?', '}': ;
    else
      Lit := not (C in ['a'..'z', 'A'..'Z', '0'..'9', '_', ' ']) and (C > ' ');
    end;
    Inc(I);
    if Lit and (Depth = 0) then
    begin
      // optional if a quantifier allowing none follows
      if (I <= N) and (P[I] in ['*', '?']) then Continue;
      if (I <= N) and (P[I] = '{') and (I < N) and (P[I + 1] in ['0', ',']) then Continue;
      Exit(C);
    end;
  end;
end;

constructor TBigScan.Create(AOwner: TBigFolds; AGen: Integer; const Input: TBigScanInput);
var
  I, N: Integer;
  T: TBigFold;
begin
  FOwner := AOwner;
  FGen := AGen;
  FIn := Input;
  FIn.Pairs := Copy(Input.Pairs);
  FIn.Manual := Copy(Input.Manual);
  // the lexer keeps state while it works: the thread gets its own
  if Input.Syntax <> nil then FSyn := Input.Syntax.Obj.Clone;
  if FSyn <> nil then SetTriggers;
  FIn.Syntax := nil;
  N := Length(FIn.Pairs);
  SetLength(FBegins, N);
  SetLength(FEnds, N);
  for I := 0 to N - 1 do
  begin
    FBegins[I] := TRegExpr.Create(FIn.Pairs[I].BeginRe);
    FEnds[I] := TRegExpr.Create(FIn.Pairs[I].EndRe);
  end;
  SetLength(FBeginCh, N);
  SetLength(FEndCh, N);
  for I := 0 to N - 1 do
  begin
    FBeginCh[I] := RequiredChar(FIn.Pairs[I].BeginRe);
    FEndCh[I] := RequiredChar(FIn.Pairs[I].EndRe);
  end;
  FByOpen := Copy(FIn.Manual);
  SortFolds(FByOpen, Length(FByOpen));
  // by last line
  FByClose := Copy(FIn.Manual);
  for I := 1 to High(FByClose) do
  begin
    T := FByClose[I];
    N := I - 1;
    while (N >= 0) and (FByClose[N].Last > T.Last) do
    begin
      FByClose[N + 1] := FByClose[N];
      Dec(N);
    end;
    FByClose[N + 1] := T;
  end;
  inherited Create(False);
end;

destructor TBigScan.Destroy;
var
  I: Integer;
begin
  for I := 0 to High(FBegins) do FBegins[I].Free;
  for I := 0 to High(FEnds) do FEnds[I].Free;
  FSyn.Free;
  inherited Destroy;
end;

procedure TBigScan.Emit(First, Last: Int64; Kind: PtrUInt);
begin
  if Last <= First then Exit;
  FEmitted := True;
  if FOutCount >= Length(FOut) then SetLength(FOut, FOutCount * 2 + 1024);
  FOut[FOutCount].First := First;
  FOut[FOutCount].Last := Last;
  FOut[FOutCount].Kind := Kind;
  Inc(FOutCount);
end;

procedure TBigScan.Push(Line: Int64; Kind: PtrUInt);
begin
  if FSP >= Length(FStack) then SetLength(FStack, FSP * 2 + 64);
  FStack[FSP].Line := Line;
  FStack[FSP].Kind := Kind;
  Inc(FSP);
end;

{ as TFoldHighlighter.CloseType: the innermost open block of Kind ends on
  Line, and so do the blocks opened inside it }
procedure TBigScan.CloseKind(Kind: PtrUInt; Line: Int64);
var
  D, J: Integer;
begin
  D := FSP - 1;
  while (D >= 0) and (FStack[D].Kind <> Kind) do Dec(D);
  if D < 0 then Exit;   // not open: ignored
  for J := FSP - 1 downto D do
    Emit(FStack[J].Line, Line, FStack[J].Kind);
  FSP := D;
end;

procedure TBigScan.SetTriggers;
var
  I: Integer;
begin
  FTrigger := [];
  FAlwaysTokenize := False;
  for I := 0 to FSyn.LineComments.Count - 1 do
    if FSyn.LineComments[I] <> '' then Include(FTrigger, FSyn.LineComments[I][1]);
  for I := 0 to High(FSyn.BlockComments) do
    if FSyn.BlockComments[I].Open <> '' then Include(FTrigger, FSyn.BlockComments[I].Open[1])
    else FAlwaysTokenize := True;
  for I := 0 to High(FSyn.Strings) do
    if FSyn.Strings[I].Open <> '' then Include(FTrigger, FSyn.Strings[I].Open[1])
    else FAlwaysTokenize := True;
  // a rule can make comments or strings out of anything
  for I := 0 to High(FSyn.Rules) do
    if FSyn.Rules[I].Kind in [tkComment, tkString] then FAlwaysTokenize := True;
  // case-insensitive openers (Pascal's "(*" has none, but a word might)
  if not FSyn.CaseSensitive then
    for I := Ord('a') to Ord('z') do
      if (Chr(I) in FTrigger) or (Chr(I - 32) in FTrigger) then
      begin
        Include(FTrigger, Chr(I));
        Include(FTrigger, Chr(I - 32));
      end;
end;

function TBigScan.NeedsTokens(const S: string): Boolean;
var
  I: Integer;
begin
  if FAlwaysTokenize or (FState <> 0) then Exit(True);
  for I := 1 to Length(S) do
    if S[I] in FTrigger then Exit(True);
  Result := False;
end;

function TBigScan.InCodeOnlyGap(APos, ALen: Integer): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to FTokCount - 1 do
    with FToks[I] do
      if (APos >= Start) and (APos < Start + Len) then
      begin
        if not (Kind in [tkComment, tkString]) then Exit(False);
        if APos = Start then Exit(False);
        if Closed and (APos + ALen = Start + Len) then Exit(False);
        Exit(True);
      end;
end;

procedure TBigScan.DoLine(const S: string; Line: Int64);
var
  N, I, J: Integer;
  T: TScanEvent;
  StateOut: Integer;

  procedure Collect(R: TRegExpr; Pair: Integer; IsBegin: Boolean);
  begin
    if S = '' then Exit;
    if R.Exec(S) then
      repeat
        if FIn.Pairs[Pair].CodeOnly and (FSyn <> nil) and
           InCodeOnlyGap(R.MatchPos[0], R.MatchLen[0]) then
          Continue;
        if N >= Length(FEv) then SetLength(FEv, N * 2 + 4);
        FEv[N].Pos := R.MatchPos[0];
        FEv[N].Len := R.MatchLen[0];
        FEv[N].Pair := Pair;
        FEv[N].IsBegin := IsBegin;
        Inc(N);
      until (R.MatchLen[0] <= 0) or not R.ExecNext;
  end;

begin
  // line rules ending here close first
  while (FCloseAt <= High(FByClose)) and (FByClose[FCloseAt].Last < Line) do Inc(FCloseAt);
  I := FCloseAt;
  while (I <= High(FByClose)) and (FByClose[I].Last = Line) do
  begin
    CloseKind(FByClose[I].Kind, Line);
    Inc(I);
  end;
  if FSyn <> nil then
    if NeedsTokens(S) then
    begin
      FSyn.Tokenize(S, FState, FToks, FTokCount, StateOut);
      FState := StateOut;
    end
    else
      FTokCount := 0;   // plain code throughout, and so after it too
  // then the matches, in the order they appear
  N := 0;
  for I := 0 to High(FBegins) do
  begin
    if (FBeginCh[I] = #0) or (Pos(FBeginCh[I], S) > 0) then
      Collect(FBegins[I], I, True);
    if (FEndCh[I] = #0) or (Pos(FEndCh[I], S) > 0) then
      Collect(FEnds[I], I, False);
  end;
  for I := 1 to N - 1 do
  begin
    T := FEv[I];
    J := I - 1;
    while (J >= 0) and (FEv[J].Pos > T.Pos) do
    begin
      FEv[J + 1] := FEv[J];
      Dec(J);
    end;
    FEv[J + 1] := T;
  end;
  for I := 0 to N - 1 do
    if FEv[I].IsBegin then
      Push(Line, PtrUInt(FEv[I].Pair + 1))
    else
      CloseKind(PtrUInt(FEv[I].Pair + 1), Line);
  // then the line rules starting here open
  while (FOpenAt <= High(FByOpen)) and (FByOpen[FOpenAt].First < Line) do Inc(FOpenAt);
  I := FOpenAt;
  while (I <= High(FByOpen)) and (FByOpen[I].First = Line) do
  begin
    if FByOpen[I].Last > Line then Push(Line, FByOpen[I].Kind);
    Inc(I);
  end;
end;

procedure TBigScan.Execute;
var
  Orig, Add, Src: TFileStream;
  Data, Carry, S: RawByteString;
  P, I, J, N: Integer;
  Off, Rem, Done, NextReport: Int64;
  Line: Int64;

  procedure Process(const L: RawByteString);
  var
    X: RawByteString;
  begin
    Inc(Line);
    X := L;
    if FIn.Snap.CRLF and (X <> '') and (X[Length(X)] = #13) then SetLength(X, Length(X) - 1);
    if (FSyn <> nil) and ((Line - 1) mod LexStep = 0) then
    begin
      if FLexCount >= Length(FLex) then SetLength(FLex, FLexCount * 2 + 256);
      FLex[FLexCount] := FState;
      Inc(FLexCount);
    end;
    FEmitted := False;
    DoLine(X, Line);
    // the line after a fold: where a collapsed one's window gap ends
    if FEmitted and (FSyn <> nil) then
    begin
      if FLexEndCount >= Length(FLexEnds) then SetLength(FLexEnds, FLexEndCount * 2 + 1024);
      FLexEnds[FLexEndCount].Line := Line + 1;
      FLexEnds[FLexEndCount].State := FState;
      Inc(FLexEndCount);
    end;
  end;

begin
  Orig := nil;
  Add := nil;
  try
    try
      for I := 0 to High(FBegins) do
      begin
        FBegins[I].Compile;
        FEnds[I].Compile;
      end;
      Orig := TFileStream.Create(FIn.Snap.OrigName, fmOpenRead or fmShareDenyNone);
      Add := TFileStream.Create(FIn.Snap.AddName, fmOpenRead or fmShareDenyNone);
      Line := 0;
      Carry := '';
      Done := 0;
      NextReport := ScanBlock * 16;
      SetLength(Data, ScanBlock);
      for P := 0 to High(FIn.Snap.Pieces) do
      begin
        if FIn.Snap.Pieces[P].Src = 0 then Src := Orig else Src := Add;
        Off := FIn.Snap.Pieces[P].Off;
        Rem := FIn.Snap.Pieces[P].Len;
        while Rem > 0 do
        begin
          if Terminated then Exit;
          N := Min(Rem, ScanBlock);
          if Length(Data) <> N then SetLength(Data, N);
          Src.Position := Off;
          Src.ReadBuffer(Data[1], N);
          I := 1;
          while I <= N do
          begin
            J := IndexByte(Data[I], N - I + 1, 10);
            if J < 0 then
            begin
              Carry := Carry + Copy(Data, I, N - I + 1);
              Break;
            end;
            if Carry <> '' then
            begin
              S := Carry + Copy(Data, I, J);
              Carry := '';
            end
            else
              S := Copy(Data, I, J);
            Process(S);
            Inc(I, J + 1);
          end;
          Inc(Off, N);
          Dec(Rem, N);
          Inc(Done, N);
          if (Done >= NextReport) and (FIn.Snap.Size > 0) then
          begin
            Application.QueueAsyncCall(@FOwner.ScanProgress,
              PtrInt(FGen) shl 8 or PtrInt(Min(99, Done * 100 div FIn.Snap.Size)));
            Inc(NextReport, ScanBlock * 16);
          end;
        end;
      end;
      if Carry <> '' then Process(Carry);
      SortFolds(FOut, FOutCount);
      SetLength(FOut, FOutCount);
      SetLength(FLex, FLexCount);
      SetLength(FLexEnds, FLexEndCount);
    except
      on E: Exception do
      begin
        FError := E.Message;
        FOut := nil;
        FOutCount := 0;
        FLex := nil;
        FLexEnds := nil;
      end;
    end;
  finally
    Orig.Free;
    Add.Free;
  end;
  if not Terminated then
    Application.QueueAsyncCall(@FOwner.ScanDone, FGen);
end;

{ TBigFolds }

constructor TBigFolds.Create;
begin
  inherited Create;
  FTimer := TTimer.Create(nil);
  FTimer.Enabled := False;
  FTimer.OnTimer := @TimerFire;
end;

destructor TBigFolds.Destroy;
begin
  StopScan;
  FTimer.Free;
  Application.RemoveAsyncCalls(Self);
  inherited Destroy;
end;

procedure TBigFolds.Changed;
begin
  FGapsValid := False;
  if Assigned(BigFoldsChanged) then BigFoldsChanged(Self);
end;

function TBigFolds.Count: Integer;
begin
  Result := Length(FFolds);
end;

function TBigFolds.Fold(I: Integer): TBigFold;
begin
  Result := FFolds[I];
end;

{ the first fold whose First >= Line }
function LowerFold(const A: TBigFoldArray; Line: Int64): Integer;
var
  Lo, Hi, Mid: Integer;
begin
  Lo := 0;
  Hi := Length(A);
  while Lo < Hi do
  begin
    Mid := (Lo + Hi) div 2;
    if A[Mid].First < Line then Lo := Mid + 1 else Hi := Mid;
  end;
  Result := Lo;
end;

function TBigFolds.StartingAt(Line: Int64): Integer;
begin
  Result := LowerFold(FFolds, Line);
  if (Result >= Length(FFolds)) or (FFolds[Result].First <> Line) then Result := -1;
end;

function TBigFolds.Around(Line: Int64): Integer;
var
  I, Steps: Integer;
begin
  // the folds starting on or before Line, nearest first: the innermost
  // holding it starts last (folds nest)
  I := LowerFold(FFolds, Line + 1) - 1;
  Steps := 0;
  while I >= 0 do
  begin
    if FFolds[I].Last >= Line then
    begin
      // inner folds that start on the same line come after the outer one
      while (I + 1 < Length(FFolds)) and (FFolds[I + 1].First = FFolds[I].First) and
            (FFolds[I + 1].Last >= Line) do Inc(I);
      Exit(I);
    end;
    Dec(I);
    Inc(Steps);
    // a long run of short folds before Line (none holding it): an outer
    // fold, if any, starts further up; keep looking, but not forever
    if Steps > 2000000 then Break;
  end;
  Result := -1;
end;

function TBigFolds.LexStateBefore(Line: Int64; out At: Int64; out State: Integer): Boolean;
var
  Lo, Hi, M: Integer;
  C: Int64;
begin
  Result := False;
  At := 0;
  State := 0;
  // the grid
  if Length(FLex) > 0 then
  begin
    C := Min(Int64(High(FLex)), (Line - 1) div LexStep);
    if C >= 0 then
    begin
      At := 1 + C * LexStep;
      State := FLex[C];
      Result := True;
    end;
  end;
  // a fold's end nearer to it
  Lo := 0;
  Hi := High(FLexEnds);
  M := -1;
  while Lo <= Hi do
  begin
    if FLexEnds[(Lo + Hi) div 2].Line <= Line then
    begin
      M := (Lo + Hi) div 2;
      Lo := M + 1;
    end
    else
      Hi := (Lo + Hi) div 2 - 1;
  end;
  if (M >= 0) and (FLexEnds[M].Line > At) then
  begin
    At := FLexEnds[M].Line;
    State := FLexEnds[M].State;
    Result := True;
  end;
end;

function TBigFolds.Enclosing(I: Integer): Integer;
var
  J: Integer;
begin
  for J := I - 1 downto 0 do
    if (FFolds[J].First <= FFolds[I].First) and (FFolds[J].Last >= FFolds[I].Last) then
      Exit(J);
  Result := -1;
end;

function TBigFolds.OpenAround(Line: Int64): Integer;
begin
  Result := Around(Line);
  while (Result >= 0) and IsCollapsed(FFolds[Result].First) do
    Result := Enclosing(Result);
end;

function TBigFolds.CountKind(Kind: PtrUInt): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to High(FFolds) do
    if FFolds[I].Kind = Kind then Inc(Result);
end;

function TBigFolds.FirstOfKind(Kind: PtrUInt): Integer;
var
  I: Integer;
begin
  for I := 0 to High(FFolds) do
    if FFolds[I].Kind = Kind then Exit(I);
  Result := -1;
end;

function TBigFolds.IndexOfCollapse(First: Int64): Integer;
var
  Lo, Hi, Mid: Integer;
begin
  Lo := 0;
  Hi := Length(FCollapsed);
  while Lo < Hi do
  begin
    Mid := (Lo + Hi) div 2;
    if FCollapsed[Mid].First < First then Lo := Mid + 1 else Hi := Mid;
  end;
  Result := Lo;
end;

function TBigFolds.GetCollapse(I: Integer): TBigCollapse;
begin
  Result := FCollapsed[I];
end;

function TBigFolds.CollapsedCount: Integer;
begin
  Result := Length(FCollapsed);
end;

function TBigFolds.IsCollapsed(First: Int64): Boolean;
var
  C: TBigCollapse;
begin
  Result := FindCollapse(First, C);
end;

function TBigFolds.FindCollapse(First: Int64; out C: TBigCollapse): Boolean;
var
  I: Integer;
begin
  I := IndexOfCollapse(First);
  Result := (I < Length(FCollapsed)) and (FCollapsed[I].First = First);
  if Result then C := FCollapsed[I] else C := Default(TBigCollapse);
end;

procedure TBigFolds.Collapse(First, Last: Int64; Hidden: Boolean);
var
  I: Integer;
begin
  if (Last <= First) and not (Hidden and (Last = First)) then Exit;
  I := IndexOfCollapse(First);
  if (I < Length(FCollapsed)) and (FCollapsed[I].First = First) then
  begin
    FCollapsed[I].Last := Last;
    FCollapsed[I].Hidden := Hidden;
  end
  else
  begin
    Insert(Default(TBigCollapse), FCollapsed, I);
    FCollapsed[I].First := First;
    FCollapsed[I].Last := Last;
    FCollapsed[I].Hidden := Hidden;
  end;
  Changed;
end;

function TBigFolds.Expand(First: Int64): Boolean;
var
  I: Integer;
begin
  I := IndexOfCollapse(First);
  Result := (I < Length(FCollapsed)) and (FCollapsed[I].First = First);
  if not Result then Exit;
  Delete(FCollapsed, I, 1);
  Changed;
end;

procedure TBigFolds.ExpandAll;
begin
  if FCollapsed = nil then Exit;
  FCollapsed := nil;
  Changed;
end;

procedure TBigFolds.CollapseAll;
var
  I, N: Integer;
  Last: Int64;
begin
  SetLength(FCollapsed, Length(FFolds));
  N := 0;
  Last := -1;
  for I := 0 to High(FFolds) do
  begin
    // one per line: the outermost fold starting there
    if FFolds[I].First = Last then Continue;
    Last := FFolds[I].First;
    FCollapsed[N].First := FFolds[I].First;
    FCollapsed[N].Last := FFolds[I].Last;
    FCollapsed[N].Hidden := False;
    Inc(N);
  end;
  SetLength(FCollapsed, N);
  Changed;
end;

function TBigFolds.Reveal(A, B: Int64): Boolean;
var
  I, N: Integer;
begin
  Result := False;
  N := 0;
  for I := 0 to High(FCollapsed) do
    if (CollapseFirstHidden(FCollapsed[I]) <= B) and (FCollapsed[I].Last >= A) and
       (CollapseFirstHidden(FCollapsed[I]) <= FCollapsed[I].Last) then
      Result := True
    else
    begin
      FCollapsed[N] := FCollapsed[I];
      Inc(N);
    end;
  if not Result then Exit;
  SetLength(FCollapsed, N);
  Changed;
end;

procedure TBigFolds.SetCollapses(const C: TBigCollapses);
var
  I, J: Integer;
  T: TBigCollapse;
begin
  FCollapsed := Copy(C);
  // by first line; one per line
  for I := 1 to High(FCollapsed) do
  begin
    T := FCollapsed[I];
    J := I - 1;
    while (J >= 0) and (FCollapsed[J].First > T.First) do
    begin
      FCollapsed[J + 1] := FCollapsed[J];
      Dec(J);
    end;
    FCollapsed[J + 1] := T;
  end;
  J := 0;
  for I := 0 to High(FCollapsed) do
    if (J = 0) or (FCollapsed[J - 1].First <> FCollapsed[I].First) then
    begin
      FCollapsed[J] := FCollapsed[I];
      Inc(J);
    end;
  SetLength(FCollapsed, J);
  Changed;
end;

procedure TBigFolds.ApplyStates(const Acts: TBigStateActs);
var
  C: TBigCollapses;
  I, J, N: Integer;
  A: TBigStateAct;
  Done: Boolean;
begin
  // merge by first line: the acts (in order) over the collapsed folds
  SetLength(C, Length(FCollapsed) + Length(Acts));
  N := 0;
  I := 0;
  J := 0;
  while (I < Length(FCollapsed)) or (J < Length(Acts)) do
  begin
    if (J >= Length(Acts)) or ((I < Length(FCollapsed)) and (FCollapsed[I].First < Acts[J].First)) then
    begin
      C[N] := FCollapsed[I];
      Inc(N);
      Inc(I);
      Continue;
    end;
    A := Acts[J];
    Inc(J);
    // the existing one on the same line is replaced
    if (I < Length(FCollapsed)) and (FCollapsed[I].First = A.First) then Inc(I);
    // two acts on one line: the first (the outer fold) wins
    Done := (N > 0) and (C[N - 1].First = A.First);
    if Done or (A.State = fsExpanded) then Continue;
    C[N].First := A.First;
    C[N].Last := A.Last;
    C[N].Hidden := A.State = fsHidden;
    Inc(N);
  end;
  SetLength(C, N);
  FCollapsed := C;
  Changed;
end;

procedure TBigFolds.Anchor(First, Last: Int64; Header: Boolean);
var
  I: Integer;
  Found: Boolean;
begin
  Found := False;
  for I := 0 to High(FCollapsed) do
    if (FCollapsed[I].Last >= First) and (FCollapsed[I].Last <= Last) and
       (CollapseFirstHidden(FCollapsed[I]) <= First) then
    begin
      // an outer fold of this gap: it starts right before it
      if FCollapsed[I].Hidden then FCollapsed[I].First := First
      else FCollapsed[I].First := First - 1;
      Found := True;
    end;
  if not Found then
  begin
    I := Length(FCollapsed);
    SetLength(FCollapsed, I + 1);
    FCollapsed[I].Hidden := not Header;
    if Header then FCollapsed[I].First := First - 1 else FCollapsed[I].First := First;
    FCollapsed[I].Last := Last;
  end;
  SetCollapses(FCollapsed);
end;

function TBigFolds.Gaps: TBigGaps;
var
  I, N: Integer;
  A: Int64;
begin
  if not FGapsValid then
  begin
    SetLength(FGaps, Length(FCollapsed));
    N := 0;
    for I := 0 to High(FCollapsed) do
    begin
      A := CollapseFirstHidden(FCollapsed[I]);
      if A > FCollapsed[I].Last then Continue;
      // inside (or next to) the gap before: part of it
      if (N > 0) and (A <= FGaps[N - 1].Last + 1) then
      begin
        FGaps[N - 1].Last := Max(FGaps[N - 1].Last, FCollapsed[I].Last);
        Continue;
      end;
      FGaps[N].First := A;
      FGaps[N].Last := FCollapsed[I].Last;
      FGaps[N].Fold := FCollapsed[I].First;
      FGaps[N].Header := not FCollapsed[I].Hidden;
      Inc(N);
    end;
    SetLength(FGaps, N);
    FGapsValid := True;
  end;
  Result := FGaps;
end;

function TBigFolds.GapFrom(Line: Int64): Integer;
var
  G: TBigGaps;
  Lo, Hi, Mid: Integer;
begin
  G := Gaps;
  Lo := 0;
  Hi := Length(G);
  while Lo < Hi do
  begin
    Mid := (Lo + Hi) div 2;
    if G[Mid].First < Line then Lo := Mid + 1 else Hi := Mid;
  end;
  Result := Lo;
end;

function TBigFolds.GapAt(Line: Int64): Integer;
var
  G: TBigGaps;
begin
  G := Gaps;
  Result := GapFrom(Line + 1) - 1;
  if (Result >= 0) and (G[Result].Last < Line) then Result := -1;
end;

procedure TBigFolds.Remap(Map: TFoldLineMap);
var
  I, N: Integer;
begin
  N := 0;
  for I := 0 to High(FFolds) do
  begin
    FFolds[N].First := Map(FFolds[I].First);
    FFolds[N].Last := Map(FFolds[I].Last);
    FFolds[N].Kind := FFolds[I].Kind;
    if FFolds[N].Last > FFolds[N].First then Inc(N);
  end;
  SetLength(FFolds, N);
  N := 0;
  for I := 0 to High(FCollapsed) do
  begin
    FCollapsed[N].First := Map(FCollapsed[I].First);
    FCollapsed[N].Last := Map(FCollapsed[I].Last);
    FCollapsed[N].Hidden := FCollapsed[I].Hidden;
    if (FCollapsed[N].Last > FCollapsed[N].First) and
       ((N = 0) or (FCollapsed[N - 1].First <> FCollapsed[N].First)) then
      Inc(N);
  end;
  SetLength(FCollapsed, N);
  // the states by line number: the grid no longer fits, the ends move
  FLex := nil;
  N := 0;
  for I := 0 to High(FLexEnds) do
  begin
    FLexEnds[N].Line := Map(FLexEnds[I].Line);
    FLexEnds[N].State := FLexEnds[I].State;
    if (FLexEnds[N].Line >= 1) and ((N = 0) or (FLexEnds[N].Line > FLexEnds[N - 1].Line)) then
      Inc(N);
  end;
  SetLength(FLexEnds, N);
  FScanned := False;
  Changed;
end;

procedure TBigFolds.Clear;
begin
  StopScan;
  FFolds := nil;
  FCollapsed := nil;
  FLex := nil;
  FLexEnds := nil;
  FScanned := False;
  Changed;
end;

procedure TBigFolds.RequestScan(Delay: Integer);
begin
  // a running scan reads a document that is changing: start again
  StopScan;
  FScanned := False;
  FTimer.Enabled := False;
  FTimer.Interval := Max(1, Delay);
  FTimer.Enabled := True;
end;

procedure TBigFolds.TimerFire(Sender: TObject);
begin
  FTimer.Enabled := False;
  if Assigned(FOnScanRequest) then FOnScanRequest(Self);
end;

procedure TBigFolds.StartScan(const Input: TBigScanInput);
begin
  StopScan;
  Inc(FGen);
  FScanned := False;
  FScan := TBigScan.Create(Self, FGen, Input);
end;

procedure TBigFolds.StopScan;
begin
  FTimer.Enabled := False;
  if FScan = nil then Exit;
  FScan.Terminate;
  FScan.WaitFor;
  FreeAndNil(FScan);
  // its queued calls carry an old generation: ignored
  Inc(FGen);
  if Assigned(BigFoldStatus) then BigFoldStatus('');
end;

function TBigFolds.Scanning: Boolean;
begin
  Result := (FScan <> nil) or FTimer.Enabled;
end;

function TBigFolds.Running: Boolean;
begin
  Result := FScan <> nil;
end;

procedure TBigFolds.WaitScan;
begin
  if FScan = nil then Exit;
  FTimer.Enabled := False;
  FScan.WaitFor;
  ScanDone(FGen);
end;

procedure TBigFolds.ScanProgress(Data: PtrInt);
begin
  if (FScan = nil) or ((Data shr 8) <> FGen) then Exit;
  if Assigned(BigFoldStatus) then
    BigFoldStatus(Format('Folds %d%%', [Data and $FF]));
end;

procedure TBigFolds.ScanDone(Data: PtrInt);
var
  S: TBigScan;
begin
  if (FScan = nil) or (Data <> FGen) then Exit;
  S := TBigScan(FScan);
  S.WaitFor;
  FFolds := S.FOut;
  S.FOut := nil;
  FLex := S.FLex;
  FLexEnds := S.FLexEnds;
  S.FLex := nil;
  S.FLexEnds := nil;
  FScan := nil;
  S.Free;
  FScanned := True;
  if Assigned(BigFoldStatus) then BigFoldStatus('');
  Changed;
  if Assigned(FOnScanned) then FOnScanned(Self);
end;

function TBigFolds.StateText: string;
var
  I: Integer;
  SB: TStringBuilder;
begin
  SB := TStringBuilder.Create;
  try
    for I := 0 to Min(High(FCollapsed), MaxStateFolds - 1) do
    begin
      if I > 0 then SB.Append(',');
      SB.Append(IntToStr(FCollapsed[I].First));
      SB.Append('-');
      SB.Append(IntToStr(FCollapsed[I].Last));
      if FCollapsed[I].Hidden then SB.Append('h');
    end;
    Result := SB.ToString;
  finally
    SB.Free;
  end;
end;

procedure TBigFolds.SetStateText(const S: string);
var
  Parts: TStringArray;
  C: TBigCollapses;
  I, N, D: Integer;
  P: string;
  F, L: Int64;
  H: Boolean;
begin
  C := nil;
  if S <> '' then
  begin
    Parts := S.Split([',']);
    SetLength(C, Length(Parts));
    N := 0;
    for I := 0 to High(Parts) do
    begin
      P := Trim(Parts[I]);
      H := (P <> '') and (P[Length(P)] = 'h');
      if H then SetLength(P, Length(P) - 1);
      D := Pos('-', P);
      if D <= 1 then Continue;
      F := StrToInt64Def(Copy(P, 1, D - 1), 0);
      L := StrToInt64Def(Copy(P, D + 1, MaxInt), 0);
      if (F < 1) or (L < F) then Continue;
      C[N].First := F;
      C[N].Last := L;
      C[N].Hidden := H;
      Inc(N);
    end;
    SetLength(C, N);
  end;
  SetCollapses(C);
end;

end.
