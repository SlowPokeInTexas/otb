unit mdtables;

{ Markdown tables shown with their columns lined up, the file untouched.

  TTableTabExpander takes the place of SynEdit's tab expander in every
  editor (TabViewClass). It expands tabs as SynEdit's does, and in a buffer
  with table alignment on (SetTableAlign: the Markdown language's
  align_tables, while the table_view option is on) it widens the character
  before each | of a table row so that every row's pipes sit in the same
  columns. SynEdit paints a widened character as the character and blank
  space after it, as it paints a tab, and the caret steps over the space
  the same way.

  A table: a run of lines with an unescaped | outside `code`, from the row
  above its first |---|---| line to the end of the run. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Math, LazSynEditText, SynEditTextBase, SynEditTextTabExpander, SynEditTypes;

type
  TIntArray = array of Integer;

  TTableTabExpander = class(TSynEditStringTabExpanderWithLongest)
  private type
    TTableLayout = record
      First, Last: Integer;           // 0-based lines
      Ends: TIntArray;                // the column each delimiter | starts at
    end;
  private
    FTabWidth: Integer;
    FLastLineHasTab: Boolean;
    FLastLinePhysLen: Integer;
    FViewChangeStamp: Int64;
    FInChange: Boolean;
    FLayouts: array of TTableLayout;  // tables laid out since the last change
    function Root: TObject;
    function IsOn: Boolean;
    function ExpandTabs(Line: PChar; LineLen: Integer; PWidths: PPhysicalCharWidth): Integer;
    function BaseWidths(Index: Integer; const S: string): TPhysicalCharWidths;
    function LayoutAt(Index: Integer; out Lay: TTableLayout): Boolean;
    procedure PadRow(Line: PChar; LineLen, Index: Integer; PWidths: PPhysicalCharWidth);
    procedure TablesChanged(AIndex, ACount: Integer);
    function ExpandedString(Index: Integer): string;
  protected
    procedure TextBufferChanged(Sender: TObject); override;
    procedure LineCountChanged(Sender: TSynEditStrings; AIndex, ACount: Integer); override;
    procedure LineTextChanged(Sender: TSynEditStrings; AIndex, ACount: Integer); override;
    function GetViewChangeStamp: Int64; override;
    function GetTabWidth: Integer; override;
    procedure SetTabWidth(const AValue: Integer); override;
    function GetExpandedString(Index: Integer): string; override;
    function GetKnownLengthOfLine(AnIndex: IntIdx): Integer; override;
    function GetIndexOfLongestLine(AStartIndex, AnEndIndex: IntIdx; out ALen: Integer): Integer; override;
    procedure DoGetPhysicalCharWidths(Line: PChar; LineLen, Index: Integer; PWidths: PPhysicalCharWidth); override;
  public
    constructor Create; override;
    destructor Destroy; override;
    { lays the whole text out again (alignment turned on or off) }
    procedure Refresh;
  end;

var
  { the table_view option: Markdown tables lined up (in languages with
    align_tables) }
  TableViewEnabled: Boolean = True;

{ table alignment for the editors showing Lines (a buffer's shared text,
  TSynEdit.TextBuffer / TBuffer.TextLines) }
procedure SetTableAlign(Lines: TObject; AOn: Boolean);
function TableAlign(Lines: TObject): Boolean;

{ the delimiter pipes of a Markdown table row: byte offsets (0-based) of the
  | characters that are not escaped or in `code`; Lead is True when the row
  starts with a | (the first offset is then that leading pipe) }
function RowPipes(Line: PChar; LineLen: Integer; out Lead: Boolean): TIntArray;
{ a |---|:---:| line }
function IsSeparatorRow(const S: string): Boolean;

implementation

type
  TManagerAccess = class(TSynTextViewsManager);

var
  AlignedLines: TFPList = nil;   // the buffers with alignment on
  Expanders: TFPList = nil;      // every TTableTabExpander

procedure SetTableAlign(Lines: TObject; AOn: Boolean);
var
  I: Integer;
begin
  if Lines = nil then Exit;
  if TableAlign(Lines) = AOn then Exit;
  if AOn then AlignedLines.Add(Lines) else AlignedLines.Remove(Lines);
  for I := 0 to Expanders.Count - 1 do
    if TTableTabExpander(Expanders[I]).Root = Lines then
      TTableTabExpander(Expanders[I]).Refresh;
end;

function TableAlign(Lines: TObject): Boolean;
begin
  Result := (Lines <> nil) and (AlignedLines.IndexOf(Lines) >= 0);
end;

function RowPipes(Line: PChar; LineLen: Integer; out Lead: Boolean): TIntArray;
var
  I, J, N, Code, Run: Integer;
  Seen: Boolean;
begin
  Result := nil;
  Lead := False;
  N := 0;
  Code := 0;            // the length of the backtick run that opened `code`
  Seen := False;        // a character other than a space came before
  I := 0;
  while I < LineLen do
  begin
    case Line[I] of
      '\':
        if Code = 0 then Inc(I);   // \| is a | in the cell
      '`':
        begin
          J := I;
          while (J < LineLen) and (Line[J] = '`') do Inc(J);
          Run := J - I;
          if Code = 0 then Code := Run else if Code = Run then Code := 0;
          I := J - 1;
        end;
      '|':
        if Code = 0 then
        begin
          if not Seen then Lead := True;
          if N = Length(Result) then SetLength(Result, N * 2 + 8);
          Result[N] := I;
          Inc(N);
        end;
    end;
    if not (Line[I] in [' ', #9]) then Seen := True;
    Inc(I);
  end;
  SetLength(Result, N);
end;

function IsSeparatorRow(const S: string): Boolean;
var
  I: Integer;
  Dash, Bar: Boolean;
begin
  // only | : - and blanks, with a | and a -
  Dash := False;
  Bar := False;
  for I := 1 to Length(S) do
    case S[I] of
      '-': Dash := True;
      '|': Bar := True;
      ':', ' ', #9: ;
    else
      Exit(False);
    end;
  Result := Dash and Bar;
end;

{ a line that can be a table row: a delimiter pipe (not just a leading one) }
function IsRow(const S: string): Boolean;
var
  Lead: Boolean;
  P: TIntArray;
begin
  if S = '' then Exit(False);
  P := RowPipes(PChar(S), Length(S), Lead);
  Result := Length(P) > 0;
end;

{ TTableTabExpander }

constructor TTableTabExpander.Create;
begin
  inherited Create;
  FTabWidth := 8;
  Expanders.Add(Self);
end;

destructor TTableTabExpander.Destroy;
begin
  Expanders.Remove(Self);
  inherited Destroy;
end;

function TTableTabExpander.Root: TObject;
begin
  if Manager = nil then Result := nil
  else Result := TManagerAccess(Manager).TextBuffer;
end;

function TTableTabExpander.IsOn: Boolean;
begin
  Result := (AlignedLines.Count > 0) and (AlignedLines.IndexOf(Root) >= 0);
end;

procedure TTableTabExpander.Refresh;
begin
  {$PUSH}{$Q-}{$R-}
  Inc(FViewChangeStamp);
  {$POP}
  FLayouts := nil;
  if (NextLines = nil) or (TabData = nil) then Exit;
  InvalidateLongestLineInfo;
  LineTextChanged(nil, 0, Count);
  if not FInChange then
  begin
    FInChange := True;
    try
      SendNotification(senrLineChange, Self, 0, Count);
    finally
      FInChange := False;
    end;
  end;
end;

{ the rows of the table (or table-like run) touching lines AIndex..AIndex+
  ACount-1 change how they look: forget the layouts, have them measured
  and painted again }
procedure TTableTabExpander.TablesChanged(AIndex, ACount: Integer);
var
  A, B, I: Integer;
begin
  FLayouts := nil;
  if not IsOn then Exit;
  A := Max(0, AIndex);
  B := Min(Count - 1, AIndex + Max(ACount, 1) - 1);
  while (A > 0) and IsRow(NextLines[A - 1]) do Dec(A);
  while (B < Count - 1) and IsRow(NextLines[B + 1]) do Inc(B);
  if B < A then Exit;
  {$PUSH}{$Q-}{$R-}
  Inc(FViewChangeStamp);
  {$POP}
  for I := A to B do TabData.SetLineInfoUnknown(I);
  InvalidateLongestLineInfo;
  FInChange := True;
  try
    SendNotification(senrLineChange, Self, A, B - A + 1);
  finally
    FInChange := False;
  end;
end;

procedure TTableTabExpander.TextBufferChanged(Sender: TObject);
begin
  inherited TextBufferChanged(Sender);
  FLayouts := nil;
  LineTextChanged(nil, 0, Count);
end;

procedure TTableTabExpander.LineCountChanged(Sender: TSynEditStrings; AIndex, ACount: Integer);
begin
  inherited LineCountChanged(Sender, AIndex, ACount);
  if FInChange then Exit;
  if ACount > 0 then TablesChanged(AIndex, ACount)
  else TablesChanged(AIndex - 1, 2);
end;

procedure TTableTabExpander.LineTextChanged(Sender: TSynEditStrings; AIndex, ACount: Integer);
begin
  inherited LineTextChanged(Sender, AIndex, ACount);
  if FInChange or (Sender = Self) or (Sender = nil) then Exit;
  TablesChanged(AIndex, ACount);
end;

function TTableTabExpander.GetViewChangeStamp: Int64;
begin
  Result := inherited GetViewChangeStamp;
  {$PUSH}{$Q-}{$R-}
  Result := Result + FViewChangeStamp;
  {$POP}
end;

function TTableTabExpander.GetTabWidth: Integer;
begin
  Result := FTabWidth;
end;

procedure TTableTabExpander.SetTabWidth(const AValue: Integer);
begin
  if FTabWidth = AValue then Exit;
  {$PUSH}{$Q-}{$R-}
  Inc(FViewChangeStamp);
  {$POP}
  FTabWidth := AValue;
  FLayouts := nil;
  if NextLines <> nil then
    LineTextChanged(nil, 0, Count);
  InvalidateLongestLineInfo;
end;

function TTableTabExpander.ExpandTabs(Line: PChar; LineLen: Integer;
  PWidths: PPhysicalCharWidth): Integer;
var
  I, W: Integer;
begin
  Result := 0;
  FLastLineHasTab := False;
  for I := 0 to LineLen - 1 do
  begin
    W := PWidths[I] and PCWMask;
    if W <> 0 then
    begin
      if Line[I] = #9 then
      begin
        W := FTabWidth - (Result mod FTabWidth);
        PWidths[I] := (W and PCWMask) or (PWidths[I] and not PCWMask);
        FLastLineHasTab := True;
      end;
      Inc(Result, W);
    end;
  end;
end;

{ line Index's widths before the tables: the lower views' and tabs }
function TTableTabExpander.BaseWidths(Index: Integer; const S: string): TPhysicalCharWidths;
var
  Keep: Boolean;
begin
  Result := nil;
  if S = '' then Exit;
  SetLength(Result, Length(S));
  inherited DoGetPhysicalCharWidths(PChar(S), Length(S), Index, @Result[0]);
  Keep := FLastLineHasTab;
  ExpandTabs(PChar(S), Length(S), @Result[0]);
  FLastLineHasTab := Keep;
end;

function TTableTabExpander.LayoutAt(Index: Integer; out Lay: TTableLayout): Boolean;
var
  A, B, Sep, R, K, Col, Prev, Start, P, NPipes: Integer;
  S: string;
  Pipes: TIntArray;
  W: TPhysicalCharWidths;
  Lead: Boolean;
  Ends: TIntArray;
begin
  for K := 0 to High(FLayouts) do
    if (Index >= FLayouts[K].First) and (Index <= FLayouts[K].Last) then
    begin
      Lay := FLayouts[K];
      Exit(True);
    end;
  Result := False;
  if not IsRow(NextLines[Index]) then Exit;
  A := Index;
  B := Index;
  while (A > 0) and IsRow(NextLines[A - 1]) do Dec(A);
  while (B < Count - 1) and IsRow(NextLines[B + 1]) do Inc(B);
  // the table starts at the row above the first |---| line
  Sep := -1;
  for R := A + 1 to B do
    if IsSeparatorRow(NextLines[R]) then
    begin
      Sep := R;
      Break;
    end;
  if (Sep < 0) or (Index < Sep - 1) then Exit;
  A := Sep - 1;
  // Ends[0]: the first delimiter's column, the furthest any row puts it;
  // Ends[k]: first the widest cell k, then (below) that pipe's column
  Ends := nil;
  for R := A to B do
  begin
    S := NextLines[R];
    Pipes := RowPipes(PChar(S), Length(S), Lead);
    W := BaseWidths(R, S);
    Prev := 0;          // bytes counted
    Start := 0;         // where the first cell starts
    NPipes := 0;
    for K := 0 to High(Pipes) do
    begin
      P := Pipes[K];
      Col := 0;         // the columns from the previous pipe to this one
      while Prev < P do
      begin
        Inc(Col, W[Prev] and PCWMask);
        Inc(Prev);
      end;
      Inc(Prev);        // past the pipe
      if Lead and (K = 0) then
      begin
        Start := Col + 1;
        Continue;
      end;
      if NPipes = Length(Ends) then
      begin
        SetLength(Ends, NPipes + 1);
        Ends[NPipes] := 0;
      end;
      if NPipes = 0 then Col := Start + Col;
      Ends[NPipes] := Max(Ends[NPipes], Col);
      Inc(NPipes);
    end;
  end;
  for K := 1 to High(Ends) do
    Ends[K] := Ends[K - 1] + 1 + Ends[K];
  Lay.First := A;
  Lay.Last := B;
  Lay.Ends := Ends;
  SetLength(FLayouts, Length(FLayouts) + 1);
  FLayouts[High(FLayouts)] := Lay;
  Result := True;
end;

procedure TTableTabExpander.PadRow(Line: PChar; LineLen, Index: Integer;
  PWidths: PPhysicalCharWidth);
var
  Lay: TTableLayout;
  Pipes: TIntArray;
  Lead: Boolean;
  K, N, P, Col, Prev, Pad, Q, Room: Integer;
begin
  if not LayoutAt(Index, Lay) then Exit;
  Pipes := RowPipes(Line, LineLen, Lead);
  Col := 0;
  Prev := 0;
  N := 0;
  for K := 0 to High(Pipes) do
  begin
    P := Pipes[K];
    while Prev < P do
    begin
      Inc(Col, PWidths[Prev] and PCWMask);
      Inc(Prev);
    end;
    if Lead and (K = 0) then Continue;
    if N > High(Lay.Ends) then Break;
    Pad := Lay.Ends[N] - Col;
    Inc(N);
    // the padding goes on the characters before the pipe, the last first
    // (a width is at most PCWMask)
    Q := P - 1;
    while (Pad > 0) and (Q >= 0) do
    begin
      if (PWidths[Q] and PCWMask) <> 0 then
      begin
        Room := Min(Pad, PCWMask - (PWidths[Q] and PCWMask));
        PWidths[Q] := PWidths[Q] + Room;
        Inc(Col, Room);
        Dec(Pad, Room);
      end;
      Dec(Q);
    end;
  end;
end;

procedure TTableTabExpander.DoGetPhysicalCharWidths(Line: PChar; LineLen,
  Index: Integer; PWidths: PPhysicalCharWidth);
var
  I, J: Integer;
begin
  inherited DoGetPhysicalCharWidths(Line, LineLen, Index, PWidths);
  FLastLinePhysLen := ExpandTabs(Line, LineLen, PWidths);
  if (LineLen > 0) and (Index >= 0) and (Index < Count) and IsOn then
  begin
    PadRow(Line, LineLen, Index, PWidths);
    J := 0;
    for I := 0 to LineLen - 1 do Inc(J, PWidths[I] and PCWMask);
    FLastLinePhysLen := J;
  end;
end;

function TTableTabExpander.ExpandedString(Index: Integer): string;
var
  Line: string;
  W: TPhysicalCharWidths;
  I, J, L: Integer;
begin
  // as SynEditTextTabExpander's: used by the trimmer only
  Line := NextLines[Index];
  if (Line = '') or (Pos(#9, Line) = 0) then Exit(Line);
  W := GetPhysicalCharWidths(PChar(Line), Length(Line), Index);
  Result := '';
  for I := 1 to Length(W) do
    if Line[I] <> #9 then Result := Result + Line[I]
    else
    begin
      L := W[I - 1] and PCWMask;
      for J := 1 to L do Result := Result + ' ';
    end;
  TabData.SetLineInfo(Index, Length(Result), True);
end;

function TTableTabExpander.GetExpandedString(Index: Integer): string;
begin
  if (Index >= 0) and (Index < Count) then
  begin
    if TabData.HasTab[Index] then Result := ExpandedString(Index)
    else Result := NextLines[Index];
  end
  else
    Result := '';
end;

function TTableTabExpander.GetKnownLengthOfLine(AnIndex: IntIdx): Integer;
begin
  Result := TabData[AnIndex];
end;

function TTableTabExpander.GetIndexOfLongestLine(AStartIndex, AnEndIndex: IntIdx;
  out ALen: Integer): Integer;
var
  Line: PChar;
  LineLen: Integer;
  CharWidths: PPhysicalCharWidth;
  I, J, M: Integer;
begin
  Result := 0;
  ALen := 0;
  CharWidths := nil;
  try
    M := 0;
    for I := AStartIndex to AnEndIndex do
    begin
      J := TabData[I];
      if J = LINE_LEN_UNKNOWN then
      begin
        Line := NextLines.GetPChar(I, LineLen);
        J := 0;
        if LineLen = 0 then
          TabData.SetLineInfo(I, 0, False)
        else
        begin
          if LineLen > M then
          begin
            ReAllocMem(CharWidths, LineLen * SizeOf(TPhysicalCharWidth));
            M := LineLen;
          end;
          DoGetPhysicalCharWidths(Line, LineLen, I, CharWidths);
          J := FLastLinePhysLen;
          TabData.SetLineInfo(I, J, FLastLineHasTab);
        end;
      end;
      if J > ALen then
      begin
        ALen := J;
        Result := I;
      end;
    end;
  finally
    ReAllocMem(CharWidths, 0);
  end;
end;

initialization
  AlignedLines := TFPList.Create;
  Expanders := TFPList.Create;

finalization
  FreeAndNil(AlignedLines);
  FreeAndNil(Expanders);

end.
