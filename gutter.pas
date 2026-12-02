unit gutter;

{ Script marks in the gutter: short texts (a letter, a symbol, a number)
  with optional colours and a hint, put on lines from Lua (gutter.mark).
  Each buffer has a TGutterMarks list, shared by every window showing it;
  the marks move with the text as lines are inserted and deleted. Each
  window draws them in a TScriptMarkPart, its leftmost gutter column.

  Lines are 0-based and absolute here; in a large file the window's base
  (TBuffer.WinBase) is added when painting, and marks do not move with edits
  (the window's moves would shift them). }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Math, Graphics, Types, SynEdit, SynGutterBase,
  SynEditMiscProcs, LazSynEditText, SynEditTypes;

type
  TGutterMark = record
    Line: Integer;     // 0-based, absolute
    Text: string;
    Fg, Bg: TColor;    // clNone: the gutter's colours
    Hint: string;
    Group: string;
    Col: Integer;      // the owner's use (bookmarks: the column)
  end;

  { the marks of one buffer }
  TGutterMarks = class
  private
    FMarks: array of TGutterMark;
    FView: TSynEditStringsLinked;
    FOwner: TObject;   // the TBuffer
    // a line count change waits for the edit report that follows it, which
    // tells whether the text moved with a line break / join at column 1
    FPending: Boolean;
    FPendIndex, FPendCount: Integer;
    FJoinLine, FJoinBytes: Integer;   // a join waiting for its line's text to go
    procedure LineCountChanged(Sender: TSynEditStrings; AIndex, ACount: Integer);
    procedure EditAction(Sender: TSynEditStrings; aLinePos, aBytePos, aCount,
      aLineBrkCnt: Integer; aText: String);
    procedure Shift(AIndex, ACount: Integer);
    procedure Flush;
    function GetMark(I: Integer): TGutterMark;
  public
    constructor Create(AOwner: TObject);
    destructor Destroy; override;
    procedure Attach(AView: TSynEditStringsLinked);
    procedure Detach;
    { adds a mark, replacing one of the same group on the same line }
    procedure SetMark(const M: TGutterMark);
    { removes the marks on Line (all lines when Line < 0) of Group (any group
      when Group is ''); returns how many went }
    function Remove(Line: Integer; const Group: string): Integer;
    { the mark shown on Line: the last one added there }
    function Find(Line: Integer; out M: TGutterMark): Boolean;
    function Count: Integer;
    { the marks not hidden by HiddenMarkPrefix }
    function ShownCount: Integer;
    { the window's first line in a large file, else 0 }
    function Base: Int64;
    property Marks[I: Integer]: TGutterMark read GetMark; default;
  end;

  { the gutter column that shows a buffer's marks }
  TScriptMarkPart = class(TSynGutterPartBase)
  private
    FMarks: TGutterMarks;
    FChars: Integer;
    procedure SetChars(AValue: Integer);
  protected
    function PreferedWidthAtCurrentPPI: Integer; override;
  public
    constructor Create(AOwner: TComponent); override;
    procedure Paint(Canvas: TCanvas; AClip: TRect; FirstLine, LastLine: Integer); override;
    procedure Resize;
    property Marks: TGutterMarks read FMarks write FMarks;
    { the width in characters }
    property Chars: Integer read FChars write SetChars;
  end;

function NewGutterMark(ALine: Integer; const AText: string): TGutterMark;

var
  { marks whose group starts with this are kept but not shown (the
    bookmarks of the scope not in use) }
  HiddenMarkPrefix: string = '';

implementation

uses
  buffers;

function NewGutterMark(ALine: Integer; const AText: string): TGutterMark;
begin
  Result.Line := ALine;
  Result.Text := AText;
  Result.Fg := clNone;
  Result.Bg := clNone;
  Result.Hint := '';
  Result.Group := '';
  Result.Col := 0;
end;

function IsHidden(const M: TGutterMark): Boolean; inline;
begin
  Result := (HiddenMarkPrefix <> '') and
    (Copy(M.Group, 1, Length(HiddenMarkPrefix)) = HiddenMarkPrefix);
end;

{ TGutterMarks }

constructor TGutterMarks.Create(AOwner: TObject);
begin
  inherited Create;
  FOwner := AOwner;
end;

destructor TGutterMarks.Destroy;
begin
  Detach;
  inherited Destroy;
end;

procedure TGutterMarks.Attach(AView: TSynEditStringsLinked);
begin
  Detach;
  FView := AView;
  if FView <> nil then
  begin
    FView.AddChangeHandler(senrLineCount, @LineCountChanged);
    FView.AddEditHandler(@EditAction);
  end;
end;

procedure TGutterMarks.Detach;
begin
  if FView <> nil then
  begin
    FView.RemoveChangeHandler(senrLineCount, @LineCountChanged);
    FView.RemoveEditHandler(@EditAction);
  end;
  FView := nil;
  FPending := False;
end;

function TGutterMarks.Base: Int64;
begin
  if (FOwner is TBuffer) and TBuffer(FOwner).IsLarge then
    Result := TBuffer(FOwner).WinBase
  else
    Result := 0;
end;

procedure TGutterMarks.LineCountChanged(Sender: TSynEditStrings; AIndex, ACount: Integer);
begin
  Flush;
  if (FMarks = nil) or ((FOwner is TBuffer) and TBuffer(FOwner).IsLarge) then Exit;
  FPending := True;
  FPendIndex := AIndex;
  FPendCount := ACount;
  FJoinBytes := -1;
end;

{ A line break at column 1 of line P moves all of P down (the new, empty
  line is above it); a join where line P was empty leaves the next line's
  text in P: in both cases the change belongs one line up. Deleting whole
  lines comes as a join after line P's text and then that text's deletion
  (from column 1, all of it): the same. }
procedure TGutterMarks.EditAction(Sender: TSynEditStrings; aLinePos, aBytePos,
  aCount, aLineBrkCnt: Integer; aText: String);
begin
  if not FPending then Exit;
  if FJoinBytes >= 0 then
  begin
    if (aLineBrkCnt = 0) and (aLinePos = FJoinLine) and (aBytePos = 1) and
      (aCount = -FJoinBytes) then
      Dec(FPendIndex);
    FJoinBytes := -1;
    Flush;
    Exit;
  end;
  if (aLineBrkCnt <> 0) and (aBytePos = 1) and (FPendIndex = aLinePos) and
    (Sign(aLineBrkCnt) = Sign(FPendCount)) then
    Dec(FPendIndex)
  else if (aLineBrkCnt < 0) and (aBytePos > 1) and (FPendIndex = aLinePos) then
  begin
    // wait: is the joined line's own text deleted next?
    FJoinLine := aLinePos;
    FJoinBytes := aBytePos - 1;
    Exit;
  end;
  Flush;
end;

procedure TGutterMarks.Flush;
begin
  if not FPending then Exit;
  FPending := False;
  FJoinBytes := -1;
  Shift(FPendIndex, FPendCount);
end;

procedure TGutterMarks.Shift(AIndex, ACount: Integer);
var
  I, J: Integer;
begin
  if FMarks = nil then Exit;
  if ACount > 0 then
  begin
    for I := 0 to High(FMarks) do
      if FMarks[I].Line >= AIndex then Inc(FMarks[I].Line, ACount);
  end
  else if ACount < 0 then
  begin
    // marks on deleted lines go; those below move up
    J := 0;
    for I := 0 to High(FMarks) do
    begin
      if (FMarks[I].Line >= AIndex) and (FMarks[I].Line < AIndex - ACount) then Continue;
      if FMarks[I].Line >= AIndex - ACount then Inc(FMarks[I].Line, ACount);
      FMarks[J] := FMarks[I];
      Inc(J);
    end;
    SetLength(FMarks, J);
  end;
end;

function TGutterMarks.GetMark(I: Integer): TGutterMark;
begin
  Flush;
  Result := FMarks[I];
end;

procedure TGutterMarks.SetMark(const M: TGutterMark);
var
  I: Integer;
begin
  Flush;
  for I := 0 to High(FMarks) do
    if (FMarks[I].Line = M.Line) and (FMarks[I].Group = M.Group) then
    begin
      Delete(FMarks, I, 1);
      Break;
    end;
  I := Length(FMarks);
  SetLength(FMarks, I + 1);
  FMarks[I] := M;
end;

function TGutterMarks.Remove(Line: Integer; const Group: string): Integer;
var
  I, J: Integer;
begin
  Flush;
  J := 0;
  for I := 0 to High(FMarks) do
  begin
    if ((Line < 0) or (FMarks[I].Line = Line)) and
      ((Group = '') or (FMarks[I].Group = Group)) then Continue;
    FMarks[J] := FMarks[I];
    Inc(J);
  end;
  Result := Length(FMarks) - J;
  SetLength(FMarks, J);
end;

function TGutterMarks.Find(Line: Integer; out M: TGutterMark): Boolean;
var
  I: Integer;
begin
  Flush;
  for I := High(FMarks) downto 0 do
    if (FMarks[I].Line = Line) and not IsHidden(FMarks[I]) then
    begin
      M := FMarks[I];
      Exit(True);
    end;
  Result := False;
end;

function TGutterMarks.Count: Integer;
begin
  Flush;
  Result := Length(FMarks);
end;

function TGutterMarks.ShownCount: Integer;
var
  I: Integer;
begin
  Flush;
  Result := 0;
  for I := 0 to High(FMarks) do
    if not IsHidden(FMarks[I]) then Inc(Result);
end;

{ TScriptMarkPart }

constructor TScriptMarkPart.Create(AOwner: TComponent);
begin
  FChars := 2;
  inherited Create(AOwner);
end;

procedure TScriptMarkPart.SetChars(AValue: Integer);
begin
  AValue := EnsureRange(AValue, 1, 20);
  if FChars = AValue then Exit;
  FChars := AValue;
  Resize;
end;

function TScriptMarkPart.PreferedWidthAtCurrentPPI: Integer;
begin
  if SynEdit <> nil then
    Result := FChars * TSynEdit(SynEdit).CharWidth + 4
  else
    Result := FChars * 8 + 4;
end;

procedure TScriptMarkPart.Resize;
begin
  if AutoSize then DoAutoSize;
end;

procedure TScriptMarkPart.Paint(Canvas: TCanvas; AClip: TRect; FirstLine, LastLine: Integer);
var
  I, T, LH, Idx, Cnt: Integer;
  R: TRect;
  LR: TLineRange;
  M: TGutterMark;
  B: Int64;
begin
  if not Visible then Exit;
  PaintBackground(Canvas, AClip);
  if (FMarks = nil) or (FMarks.ShownCount = 0) then Exit;
  LH := SynEdit.LineHeight;
  T := ToIdx(GutterArea.TextArea.TopLine);
  Cnt := SynEdit.Lines.Count;
  B := FMarks.Base;
  Canvas.Font.Assign(TSynEdit(SynEdit).Font);
  R.Left := Left + LeftOffset;
  R.Right := R.Left + Width;
  R.Top := AClip.Top;
  for I := T + FirstLine to T + LastLine do
  begin
    Idx := ViewedTextBuffer.DisplayView.ViewToTextIndexEx(I, LR);
    if (Idx < 0) or (Idx >= Cnt) then Break;
    R.Bottom := R.Top + LH;
    if (I = LR.Top) and FMarks.Find(Idx + B, M) then
    begin
      if M.Bg <> clNone then
      begin
        Canvas.Brush.Style := bsSolid;
        Canvas.Brush.Color := M.Bg;
        Canvas.FillRect(R);
      end;
      Canvas.Brush.Style := bsClear;
      if M.Fg <> clNone then Canvas.Font.Color := M.Fg
      else Canvas.Font.Color := MarkupInfo.Foreground;
      Canvas.TextRect(R, R.Left + 2, R.Top, M.Text);
    end;
    R.Top := R.Bottom;
  end;
end;

end.
