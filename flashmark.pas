unit flashmark;

{ A go-to's landing flash: the name a jump arrives at is drawn fiery orange,
  and the orange fades over FlashMs back into the colour the scheme gives
  it. The fade is an alpha blend over the token's own colour (SynEdit
  merges markup colours that way), so it always ends exactly on the
  scheme's colour, whatever that is. For the first FlashBackMs the
  background behind the name also pulses orange, FlashPulses times, so the
  landing spot catches the eye.

  FlashWordAt(Editor, Line, Col): the identifier at (or right of) the
  logical column flashes. One flash per editor; a new one replaces it, and
  editing the text stops it. }

{$mode objfpc}{$H+}
{ event handlers and callbacks keep their signatures, used or not }
{$WARN 5024 OFF}

interface

uses
  Classes, SysUtils, Graphics, ExtCtrls, SynEdit, SynEditMarkup,
  SynEditMiscClasses, LazSynEditText, LazVersion;

const
  FlashColor = TColor($0060FF);   // RGB(255, 96, 0): fiery orange
  FlashMs = 5000;
  FlashBackMs = 5000;               // the background pulsing lasts this long
  FlashPulses = 8;                  // pulses of the background in that time
  FlashBackMaxAlpha = 120;          // background's peak weight (of 255)

{ Line: the editor's line (1-based); Col: a logical (byte) column, 1-based }
procedure FlashWordAt(E: TSynEdit; Line, Col: Integer);
{ the same, for a name known to be on Line (the first whole-word match) }
procedure FlashNameOnLine(E: TSynEdit; Line: Integer; const Name: string);
{ logical columns StartCol up to (not including) EndCol of Line }
procedure FlashRange(E: TSynEdit; Line, StartCol, EndCol: Integer);
{ what is selected (a search's match): its first line, if it spans more }
procedure FlashSelection(E: TSynEdit);

implementation

{$IF laz_fullversion >= 4990000}
uses
  LazEditTextAttributes;
{$ENDIF}

type
  { Lazarus 5 (trunk 4.99 on) widened the markup attribute's type }
  {$IF laz_fullversion >= 4990000}
  TFlashMarkupAttr = TLazEditTextAttributeModifier;
  {$ELSE}
  TFlashMarkupAttr = TSynSelectedColor;
  {$ENDIF}

  TFlashMarkup = class(TSynEditMarkup)
  private
    FRow, FStart, FEnd: Integer;   // logical columns, FEnd exclusive
    FStartTick: QWord;
    FTimer: TTimer;
    procedure Tick(Sender: TObject);
    procedure Stop;
  protected
    procedure DoTextChanged(StartLine, EndLine, ACountDiff: Integer); override;
  public
    constructor Create(ASynEdit: TSynEditBase);
    destructor Destroy; override;
    procedure Start(ARow, AStart, AEnd: Integer);
    function GetMarkupAttributeAtRowCol(const aRow: Integer;
      const aStartCol: TLazSynDisplayTokenBound;
      const AnRtlInfo: TLazSynDisplayRtlInfo): TFlashMarkupAttr; override;
    procedure GetNextMarkupColAfterRowCol(const aRow: Integer;
      const aStartCol: TLazSynDisplayTokenBound;
      const AnRtlInfo: TLazSynDisplayRtlInfo;
      out ANextPhys, ANextLog: Integer); override;
  end;

constructor TFlashMarkup.Create(ASynEdit: TSynEditBase);
begin
  inherited Create(ASynEdit);
  MarkupInfo.Clear;
  MarkupInfo.Foreground := FlashColor;
  // above the selection: a search selects the match it flashes
  MarkupInfo.ForePriority := 100000;
  MarkupInfo.BackPriority := 100000;
  FTimer := TTimer.Create(nil);
  FTimer.Enabled := False;
  FTimer.Interval := 40;
  FTimer.OnTimer := @Tick;
end;

destructor TFlashMarkup.Destroy;
begin
  FTimer.Free;
  inherited Destroy;
end;

procedure TFlashMarkup.Start(ARow, AStart, AEnd: Integer);
begin
  if FRow > 0 then InvalidateSynLines(FRow, FRow);
  FRow := ARow;
  FStart := AStart;
  FEnd := AEnd;
  FStartTick := GetTickCount64;
  MarkupInfo.ForeAlpha := 0;   // solid at first
  MarkupInfo.Background := clNone;   // each pulse starts from nothing
  FTimer.Enabled := True;
  InvalidateSynLines(FRow, FRow);
end;

procedure TFlashMarkup.Stop;
begin
  FTimer.Enabled := False;
  if FRow > 0 then InvalidateSynLines(FRow, FRow);
  FRow := 0;
end;

{ the orange's weight falls evenly from full to nothing over FlashMs;
  meanwhile, for FlashBackMs, the background swells and fades FlashPulses
  times (a sin² wave) }
procedure TFlashMarkup.Tick(Sender: TObject);
var
  Ms: QWord;
  T, P: Double;
  A, BA: Integer;
begin
  Ms := GetTickCount64 - FStartTick;
  BA := 0;
  if Ms < FlashBackMs then
  begin
    P := Sin(Pi * FlashPulses * Ms / FlashBackMs);
    BA := Round(FlashBackMaxAlpha * P * P);
  end;
  if BA >= 1 then
  begin
    MarkupInfo.Background := FlashColor;
    MarkupInfo.BackAlpha := BA;
  end
  else
    MarkupInfo.Background := clNone;   // alpha 0 would mean solid
  T := Ms / FlashMs;
  if (T >= 1) or (FRow = 0) then
  begin
    Stop;
    Exit;
  end;
  A := Round(255 * (1 - T));
  if A < 1 then
  begin
    Stop;
    Exit;
  end;
  MarkupInfo.ForeAlpha := A;
  InvalidateSynLines(FRow, FRow);
end;

procedure TFlashMarkup.DoTextChanged(StartLine, EndLine, ACountDiff: Integer);
begin
  inherited DoTextChanged(StartLine, EndLine, ACountDiff);
  if FRow > 0 then Stop;
end;

function TFlashMarkup.GetMarkupAttributeAtRowCol(const aRow: Integer;
  const aStartCol: TLazSynDisplayTokenBound;
  const AnRtlInfo: TLazSynDisplayRtlInfo): TFlashMarkupAttr;
begin
  Result := nil;
  if (FRow > 0) and (aRow = FRow) and (aStartCol.Logical >= FStart) and
    (aStartCol.Logical < FEnd) then
  begin
    Result := MarkupInfo;
    MarkupInfo.SetFrameBoundsLog(FStart, FEnd);
  end;
end;

procedure TFlashMarkup.GetNextMarkupColAfterRowCol(const aRow: Integer;
  const aStartCol: TLazSynDisplayTokenBound;
  const AnRtlInfo: TLazSynDisplayRtlInfo; out ANextPhys, ANextLog: Integer);
begin
  ANextPhys := -1;
  ANextLog := -1;
  if (FRow = 0) or (aRow <> FRow) then Exit;
  if FStart > aStartCol.Logical then ANextLog := FStart
  else if FEnd > aStartCol.Logical then ANextLog := FEnd;
end;

function MarkupOf(E: TSynEdit): TFlashMarkup;
begin
  Result := TFlashMarkup(E.MarkupManager.MarkupByClass[TFlashMarkup]);
  if Result = nil then
  begin
    Result := TFlashMarkup.Create(E);
    E.MarkupManager.AddMarkUp(Result);
  end;
end;

function IsWordByte(C: Char): Boolean;
begin
  Result := C in ['A'..'Z', 'a'..'z', '0'..'9', '_', #$80..#$FF];
end;

procedure FlashWordAt(E: TSynEdit; Line, Col: Integer);
var
  S: string;
  A, B: Integer;
begin
  if (E = nil) or (Line < 1) or (Line > E.Lines.Count) then Exit;
  S := E.Lines[Line - 1];
  if S = '' then Exit;
  A := Col;
  if A < 1 then A := 1;
  // on a space or a symbol: the name just after it on the line
  while (A <= Length(S)) and not IsWordByte(S[A]) do Inc(A);
  if A > Length(S) then Exit;
  while (A > 1) and IsWordByte(S[A - 1]) do Dec(A);
  B := A;
  while (B <= Length(S)) and IsWordByte(S[B]) do Inc(B);
  MarkupOf(E).Start(Line, A, B);
end;

procedure FlashRange(E: TSynEdit; Line, StartCol, EndCol: Integer);
begin
  if (E = nil) or (Line < 1) or (Line > E.Lines.Count) or (EndCol <= StartCol) then Exit;
  MarkupOf(E).Start(Line, StartCol, EndCol);
end;

procedure FlashSelection(E: TSynEdit);
var
  B, F: TPoint;
begin
  if (E = nil) or not E.SelAvail then Exit;
  B := E.BlockBegin;
  F := E.BlockEnd;
  if (B.Y < 1) or (B.Y > E.Lines.Count) then Exit;
  if F.Y <> B.Y then F.X := Length(E.Lines[B.Y - 1]) + 1;
  FlashRange(E, B.Y, B.X, F.X);
end;

procedure FlashNameOnLine(E: TSynEdit; Line: Integer; const Name: string);
var
  S: string;
  P: Integer;
begin
  if (E = nil) or (Name = '') or (Line < 1) or (Line > E.Lines.Count) then Exit;
  S := E.Lines[Line - 1];
  P := Pos(Name, S);
  while P > 0 do
  begin
    // a whole word
    if ((P = 1) or not IsWordByte(S[P - 1])) and
      ((P + Length(Name) > Length(S)) or not IsWordByte(S[P + Length(Name)])) then
    begin
      MarkupOf(E).Start(Line, P, P + Length(Name));
      Exit;
    end;
    P := Pos(Name, S, P + 1);
  end;
end;

end.
