unit diagnostics;

{ Problems from language servers (LSP diagnostics), shown in the editor.

  A server sends a file's problems (textDocument/publishDiagnostics) when
  it opens and again after edits: errors, warnings, information and hints,
  each with a range and a message. lsp.pas hands them to SetDiagnostics,
  which keeps them per file, and for an open buffer:

  - underlines each range with a wavy line: red for errors, amber for
    warnings, blue for information, gray (dotted) for hints;
  - puts the line's worst one in the gutter: E (errors), W (warnings) or
    i (information), whose hint (a tooltip when the mouse rests on it, the message line on
    a gutter click) is the line's messages;
  - says the problem on the message line when the caret comes onto a line
    that has one.

  Ranges stay on their text while you type: each problem is anchored by a
  hidden mark (TBuffer.DiagAnchors) that moves with inserted and deleted
  lines, until the server sends the file's problems again.

  next_problem / previous_problem go through the current file's problems;
  problem_list writes every reported file's problems, compiler style, to
  a *problems* buffer that next_error / previous_error (Ctrl+N / Ctrl+P)
  then walk. app.option("problems", false) hides them all. }

{$mode objfpc}{$H+}
{ event handlers and callbacks keep their signatures, used or not }
{$WARN 5024 OFF}

interface

uses
  Classes, SysUtils, LazVersion;

type
  TDiag = record
    Line, EndLine: Integer;   // 0-based, as the server sent them
    Ch, EndCh: Integer;       // characters in the server's units (UTF-16 or bytes)
    Severity: Integer;        // 1 error, 2 warning, 3 information, 4 hint
    Message, Source, Code: string;
  end;
  TDiagArray = array of TDiag;

  { a problem as one buffer shows it }
  TShownDiag = record
    Severity: Integer;
    StartByte: Integer;       // 1-based byte column on its first line
    Span: Integer;            // lines after the first that it covers
    EndByte: Integer;         // on its last line, exclusive
    Text: string;             // "error: message [source code]"
  end;

  { the problems of one buffer (TBuffer.Diags) }
  TBufferDiags = class
    Items: array of TShownDiag;
  end;

var
  { app.option("problems") }
  ProblemsShown: Boolean = True;

{ the problems a server reports for FileName (all of that file's: an empty
  array clears them); Utf8: its characters are bytes, else UTF-16 units }
procedure SetDiagnostics(const FileName, Server: string; Utf8: Boolean;
  const D: TDiagArray);
{ a server stopped: the problems it reported go ('' : every server's) }
procedure ClearServerDiagnostics(const Server: string);
{ every ~100 ms (from lsp's timer): windows get the underlines, buffers
  opened since get their file's problems, the caret's line says its own }
procedure DiagnosticsTick;
{ shows or hides every problem (app.option("problems")) }
procedure SetProblemsShown(AValue: Boolean);
{ the problems reported for FileName ('' : every file), one table row each
  for the Lua API: file, line, col, end_line, end_col (1-based; columns in
  bytes for an open file), severity name, message, source, code }
procedure ListDiagnostics(const FileName: string; List: TStrings);
{ counts for FileName: errors, warnings, other }
procedure CountDiagnostics(const FileName: string; out Errors, Warnings, Others: Integer);
{ the problem nearest the caret, forwards or backwards, in the current
  buffer: goes there and says it; False when there is none that way }
function GotoProblem(Forward: Boolean): Boolean;
function SeverityName(Sev: Integer): string;

implementation

uses
  Math, Types, Graphics, Forms, Controls, LCLType, LCLIntf, LazFileUtils, SynEdit, SynEditMarkup, SynEditMiscClasses,
  LazSynEditText, SynEditTypes,
  {$IF laz_fullversion >= 4990000} LazEditTextAttributes, {$ENDIF}
  buffers, gutter, editorframe, edcore, cmdbrief, cmdextra, commands, main;

type
  {$IF laz_fullversion >= 4990000}
  TDiagAttr = TLazEditTextAttributeModifier;
  {$ELSE}
  TDiagAttr = TSynSelectedColor;
  {$ENDIF}

  TDiagFile = class
    FileName, Server: string;
    Utf8: Boolean;
    Items: TDiagArray;
  end;

  TSpan = record
    A, B: Integer;      // bytes, B exclusive
    Severity: Integer;
  end;

  { the underlines of one window }
  TDiagMarkup = class(TSynEditMarkup)
  private
    FFrame: TEditorFrame;
    FAttrs: array[1..4] of TSynSelectedColor;
    FRow: Integer;
    FSpans: array of TSpan;
    procedure Collect(aRow: Integer);
  public
    constructor Create(ASynEdit: TSynEditBase; AFrame: TEditorFrame);
    destructor Destroy; override;
    procedure PrepareMarkupForRow(aRow: Integer); override;
    function GetMarkupAttributeAtRowCol(const aRow: Integer;
      const aStartCol: TLazSynDisplayTokenBound;
      const AnRtlInfo: TLazSynDisplayRtlInfo): TDiagAttr; override;
    procedure GetNextMarkupColAfterRowCol(const aRow: Integer;
      const aStartCol: TLazSynDisplayTokenBound;
      const AnRtlInfo: TLazSynDisplayRtlInfo;
      out ANextPhys, ANextLog: Integer); override;
  end;

const
  GutterGroup = 'problems';
  SevColors: array[1..4] of TColor = (
    TColor($3030FF),    // error: red
    TColor($00B4FF),    // warning: amber
    TColor($FF9030),    // information: blue
    TColor($A0A0A0));   // hint: gray
  SevLetters: array[1..3] of string = ('E', 'W', 'i');

var
  Files: TStringList = nil;    // file name -> TDiagFile (sorted)
  LastFrame: TObject = nil;    // where the caret's line message was said last
  LastBuf, LastLine: Integer;
  LastText: string;

function SeverityName(Sev: Integer): string;
begin
  case Sev of
    1: Result := 'error';
    2: Result := 'warning';
    3: Result := 'info';
  else
    Result := 'hint';
  end;
end;

function ClampSev(S: Integer): Integer;
begin
  if (S < 1) or (S > 4) then Result := 1 else Result := S;
end;

function Key(const FileName: string): string;
begin
  Result := ExpandFileName(FileName);
end;

{ the byte offset (0-based) of character U in S, U counted in UTF-16 units }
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

function ByteCol(const S: string; Ch: Integer; Utf8: Boolean): Integer;
begin
  if Utf8 then Result := Min(Max(Ch, 0), Length(S)) + 1
  else Result := Utf16ToByte(S, Max(Ch, 0)) + 1;
end;

function DiagText(const D: TDiag): string;
var
  Extra: string;
begin
  Result := SeverityName(D.Severity) + ': ' +
    StringReplace(Trim(D.Message), LineEnding, ' ', [rfReplaceAll]);
  Result := StringReplace(Result, #10, ' ', [rfReplaceAll]);
  Extra := Trim(D.Source + ' ' + D.Code);
  if Extra <> '' then Result := Result + '  [' + Extra + ']';
end;

function FindFile(const FileName: string): TDiagFile;
var
  I: Integer;
begin
  Result := nil;
  if (Files <> nil) and Files.Find(Key(FileName), I) then
    Result := TDiagFile(Files.Objects[I]);
end;

function BufferOfFile(const FileName: string): TBuffer;
var
  I: Integer;
  K: string;
begin
  Result := nil;
  if MainForm = nil then Exit;
  K := Key(FileName);
  for I := 0 to MainForm.Buffers.Count - 1 do
    if (MainForm.Buffers[I].FileName <> '') and
       (Key(MainForm.Buffers[I].FileName) = K) then
      Exit(MainForm.Buffers[I]);
end;

{ ---- one buffer ---- }

procedure RepaintBuffer(B: TBuffer);
var
  I: Integer;
  F: TEditorFrame;
begin
  if MainForm = nil then Exit;
  for I := 0 to MainForm.Frames.Count - 1 do
  begin
    F := TEditorFrame(MainForm.Frames[I]);
    if F.Buffer = B then F.Editor.Invalidate;
  end;
end;

{ B shows F's problems (none when F is nil or problems are hidden) }
procedure ApplyToBuffer(B: TBuffer; F: TDiagFile);
var
  BD: TBufferDiags;
  I, J, Worst, Line: Integer;
  D: TDiag;
  S: string;
  M: TGutterMark;
  Lines: TStringList;   // line -> its messages, for the gutter
begin
  B.DiagAnchors.Remove(-1, '');
  B.Marks.Remove(-1, GutterGroup);
  B.Diags.Free;
  BD := TBufferDiags.Create;
  B.Diags := BD;
  if (F = nil) or not ProblemsShown or B.IsLarge then
  begin
    MainForm.RefreshGutters;
    Exit;
  end;
  SetLength(BD.Items, Length(F.Items));
  Lines := TStringList.Create;
  try
    for I := 0 to High(F.Items) do
    begin
      D := F.Items[I];
      D.Line := EnsureRange(D.Line, 0, Max(0, B.TotalLines - 1));
      D.EndLine := EnsureRange(D.EndLine, D.Line, Max(0, B.TotalLines - 1));
      BD.Items[I].Severity := ClampSev(D.Severity);
      BD.Items[I].Span := D.EndLine - D.Line;
      S := B.LineText(D.Line + 1);
      BD.Items[I].StartByte := ByteCol(S, D.Ch, F.Utf8);
      if D.EndLine <> D.Line then S := B.LineText(D.EndLine + 1);
      BD.Items[I].EndByte := ByteCol(S, D.EndCh, F.Utf8);
      BD.Items[I].Text := DiagText(D);
      M := NewGutterMark(D.Line, '');
      M.Group := IntToStr(I);
      B.DiagAnchors.SetMark(M);
      // the gutter: the worst problem of each line, and all its messages
      if BD.Items[I].Severity <= 3 then
      begin
        J := Lines.IndexOf(IntToStr(D.Line));
        if J < 0 then J := Lines.AddObject(IntToStr(D.Line), TObject(PtrInt(9)));
        Worst := Min(PtrInt(Lines.Objects[J]), BD.Items[I].Severity);
        Lines.Objects[J] := TObject(PtrInt(Worst));
      end;
    end;
    for J := 0 to Lines.Count - 1 do
    begin
      Line := StrToInt(Lines[J]);
      Worst := PtrInt(Lines.Objects[J]);
      M := NewGutterMark(Line, SevLetters[Worst]);
      M.Fg := clWhite;
      if Worst = 2 then M.Fg := clBlack;
      M.Bg := SevColors[Worst];
      M.Group := GutterGroup;
      S := '';
      for I := 0 to High(F.Items) do
        if EnsureRange(F.Items[I].Line, 0, Max(0, B.TotalLines - 1)) = Line then
        begin
          if S <> '' then S := S + LineEnding;
          S := S + BD.Items[I].Text;
        end;
      M.Hint := S;
      B.Marks.SetMark(M);
    end;
  finally
    Lines.Free;
  end;
  MainForm.RefreshGutters;
  RepaintBuffer(B);
end;

{ the first line (0-based, now) of buffer problem I }
function AnchorLine(B: TBuffer; I: Integer; out Line: Integer): Boolean;
var
  J: Integer;
  G: string;
begin
  G := IntToStr(I);
  for J := 0 to B.DiagAnchors.Count - 1 do
    if B.DiagAnchors[J].Group = G then
    begin
      Line := B.DiagAnchors[J].Line;
      Exit(True);
    end;
  Result := False;
end;

{ ---- the store ---- }

procedure SetDiagnostics(const FileName, Server: string; Utf8: Boolean;
  const D: TDiagArray);
var
  I: Integer;
  F: TDiagFile;
  B: TBuffer;
begin
  if Files = nil then
  begin
    Files := TStringList.Create;
    Files.Sorted := True;
    Files.OwnsObjects := True;
  end;
  if Files.Find(Key(FileName), I) then Files.Delete(I);
  F := nil;
  if Length(D) > 0 then
  begin
    F := TDiagFile.Create;
    F.FileName := Key(FileName);
    F.Server := Server;
    F.Utf8 := Utf8;
    F.Items := Copy(D);
    Files.AddObject(F.FileName, F);
  end;
  B := BufferOfFile(FileName);
  if B <> nil then
  begin
    ApplyToBuffer(B, F);
    if (MainForm.ActiveFrame <> nil) and (MainForm.ActiveFrame.Buffer = B) then
      LastFrame := nil;   // say the caret line's problem again, if it changed
  end;
end;

procedure ClearServerDiagnostics(const Server: string);
var
  I: Integer;
  FN: string;
  B: TBuffer;
begin
  if Files = nil then Exit;
  for I := Files.Count - 1 downto 0 do
    if (Server = '') or (TDiagFile(Files.Objects[I]).Server = Server) then
    begin
      FN := Files[I];
      Files.Delete(I);
      B := BufferOfFile(FN);
      if B <> nil then ApplyToBuffer(B, nil);
    end;
end;

procedure SetProblemsShown(AValue: Boolean);
var
  I: Integer;
  B: TBuffer;
begin
  ProblemsShown := AValue;
  if MainForm = nil then Exit;
  for I := 0 to MainForm.Buffers.Count - 1 do
  begin
    B := MainForm.Buffers[I];
    if B.FileName <> '' then ApplyToBuffer(B, FindFile(B.FileName));
  end;
end;

procedure ListDiagnostics(const FileName: string; List: TStrings);
var
  I, J, Col, EndCol, Line, EndLine, First: Integer;
  F: TDiagFile;
  B: TBuffer;
  BD: TBufferDiags;
  D: TDiag;
begin
  List.Clear;
  if Files = nil then Exit;
  for I := 0 to Files.Count - 1 do
  begin
    F := TDiagFile(Files.Objects[I]);
    if (FileName <> '') and (F.FileName <> Key(FileName)) then Continue;
    B := BufferOfFile(F.FileName);
    // an open buffer shows them where its edits since have moved them
    BD := nil;
    if (B <> nil) and (B.Diags is TBufferDiags) and
       (Length(TBufferDiags(B.Diags).Items) = Length(F.Items)) then
      BD := TBufferDiags(B.Diags);
    for J := 0 to High(F.Items) do
    begin
      D := F.Items[J];
      if (BD <> nil) and AnchorLine(B, J, First) then
      begin
        Line := First + 1;
        EndLine := Line + BD.Items[J].Span;
        Col := BD.Items[J].StartByte;
        EndCol := BD.Items[J].EndByte;
      end
      else
      begin
        Line := D.Line + 1;
        EndLine := D.EndLine + 1;
        Col := D.Ch + 1;
        EndCol := D.EndCh + 1;
      end;
      // file|line|col|end_line|end_col|severity|source|code|message
      List.Add(Format('%s|%d|%d|%d|%d|%s|%s|%s|%s', [F.FileName, Line, Col,
        EndLine, EndCol, SeverityName(D.Severity), D.Source, D.Code,
        StringReplace(D.Message, '|', '¦', [rfReplaceAll])]));
    end;
  end;
end;

procedure CountDiagnostics(const FileName: string; out Errors, Warnings, Others: Integer);
var
  F: TDiagFile;
  I: Integer;
begin
  Errors := 0;
  Warnings := 0;
  Others := 0;
  F := FindFile(FileName);
  if F = nil then Exit;
  for I := 0 to High(F.Items) do
    case ClampSev(F.Items[I].Severity) of
      1: Inc(Errors);
      2: Inc(Warnings);
    else
      Inc(Others);
    end;
end;

{ ---- the underlines ---- }

constructor TDiagMarkup.Create(ASynEdit: TSynEditBase; AFrame: TEditorFrame);
var
  S: Integer;
begin
  inherited Create(ASynEdit);
  FFrame := AFrame;
  FRow := -1;
  MarkupInfo.Clear;
  // SynEdit only asks a markup whose own colours are set: a frame, which
  // the colours per severity below then replace where there is a problem
  MarkupInfo.FrameColor := SevColors[1];
  MarkupInfo.FrameEdges := sfeBottom;
  for S := 1 to 4 do
  begin
    FAttrs[S] := TSynSelectedColor.Create;
    FAttrs[S].Clear;
    FAttrs[S].FrameColor := SevColors[S];
    if S = 4 then FAttrs[S].FrameStyle := slsDotted
    else FAttrs[S].FrameStyle := slsWaved;
    FAttrs[S].FrameEdges := sfeBottom;
  end;
end;

destructor TDiagMarkup.Destroy;
var
  S: Integer;
begin
  for S := 1 to 4 do FAttrs[S].Free;
  inherited Destroy;
end;

function IsWordByte(C: Char): Boolean;
begin
  Result := C in ['A'..'Z', 'a'..'z', '0'..'9', '_', #$80..#$FF];
end;

{ the spans on editor row aRow (1-based): each problem's part of the line }
{ where problem I of B is on Line (0-based) of text S: bytes A to Z
  (exclusive); False when it is not on that line or has nothing to mark }
function SpanOn(B: TBuffer; BD: TBufferDiags; I, Line: Integer; const S: string;
  out A, Z: Integer): Boolean;
var
  First: Integer;
begin
  Result := False;
  A := 0;
  Z := 0;
  if not AnchorLine(B, I, First) then Exit;
  if (Line < First) or (Line > First + BD.Items[I].Span) then Exit;
  if Line = First then A := BD.Items[I].StartByte else A := 1;
  if Line = First + BD.Items[I].Span then Z := BD.Items[I].EndByte
  else Z := Length(S) + 1;
  A := Min(A, Length(S) + 1);
  Z := Min(Z, Length(S) + 1);
  if Z <= A then
  begin
    // an empty range: the word there, else the character before it
    Z := A;
    while (Z <= Length(S)) and IsWordByte(S[Z]) do Inc(Z);
    if Z = A then
      if A <= Length(S) then Z := A + 1
      else if A > 1 then
      begin
        Dec(A);
        Z := A + 1;
      end;
    if Z <= A then Exit;   // an empty line: the gutter shows it
  end;
  Result := True;
end;

function BufferDiagsOf(B: TBuffer): TBufferDiags;
begin
  Result := nil;
  if (B = nil) or not ProblemsShown or B.IsLarge or not (B.Diags is TBufferDiags) then Exit;
  Result := TBufferDiags(B.Diags);
  if Length(Result.Items) = 0 then Result := nil;
end;

{ the spans on editor row aRow (1-based): each problem's part of the line }
procedure TDiagMarkup.Collect(aRow: Integer);
var
  B: TBuffer;
  BD: TBufferDiags;
  I, N, A, Z: Integer;
  S: string;
begin
  FRow := aRow;
  SetLength(FSpans, 0);
  B := FFrame.Buffer;
  BD := BufferDiagsOf(B);
  if BD = nil then Exit;
  S := '';
  if aRow <= SynEdit.Lines.Count then S := SynEdit.Lines[aRow - 1];
  N := 0;
  for I := 0 to High(BD.Items) do
    if SpanOn(B, BD, I, aRow - 1, S, A, Z) then
    begin
      SetLength(FSpans, N + 1);
      FSpans[N].A := A;
      FSpans[N].B := Z;
      FSpans[N].Severity := BD.Items[I].Severity;
      Inc(N);
    end;
end;

procedure TDiagMarkup.PrepareMarkupForRow(aRow: Integer);
begin
  inherited PrepareMarkupForRow(aRow);
  Collect(aRow);
end;

function TDiagMarkup.GetMarkupAttributeAtRowCol(const aRow: Integer;
  const aStartCol: TLazSynDisplayTokenBound;
  const AnRtlInfo: TLazSynDisplayRtlInfo): TDiagAttr;
var
  I, Best, C: Integer;
begin
  Result := nil;
  if aRow <> FRow then Collect(aRow);
  C := aStartCol.Logical;
  Best := -1;
  for I := 0 to High(FSpans) do
    if (C >= FSpans[I].A) and (C < FSpans[I].B) and
       ((Best < 0) or (FSpans[I].Severity < FSpans[Best].Severity)) then
      Best := I;
  if Best < 0 then Exit;
  Result := FAttrs[FSpans[Best].Severity];
  Result.SetFrameBoundsLog(FSpans[Best].A, FSpans[Best].B);
end;

procedure TDiagMarkup.GetNextMarkupColAfterRowCol(const aRow: Integer;
  const aStartCol: TLazSynDisplayTokenBound;
  const AnRtlInfo: TLazSynDisplayRtlInfo; out ANextPhys, ANextLog: Integer);
var
  I, C: Integer;
begin
  ANextPhys := -1;
  ANextLog := -1;
  if aRow <> FRow then Collect(aRow);
  C := aStartCol.Logical;
  for I := 0 to High(FSpans) do
  begin
    if (FSpans[I].A > C) and ((ANextLog < 0) or (FSpans[I].A < ANextLog)) then
      ANextLog := FSpans[I].A;
    if (FSpans[I].B > C) and ((ANextLog < 0) or (FSpans[I].B < ANextLog)) then
      ANextLog := FSpans[I].B;
  end;
end;

{ ---- the timer ---- }

procedure EnsureMarkup(F: TEditorFrame);
begin
  if F.Editor.MarkupManager.MarkupByClass[TDiagMarkup] = nil then
    F.Editor.MarkupManager.AddMarkUp(TDiagMarkup.Create(F.Editor, F));
end;

{ the problems on the caret's line, for the message line ('' : none) }
function CaretLineText(F: TEditorFrame): string;
var
  B: TBuffer;
  BD: TBufferDiags;
  I, First, Line, Worst: Integer;
begin
  Result := '';
  B := F.Buffer;
  if (B = nil) or not ProblemsShown or not (B.Diags is TBufferDiags) then Exit;
  BD := TBufferDiags(B.Diags);
  Line := F.Editor.CaretY - 1;
  Worst := 9;
  for I := 0 to High(BD.Items) do
    if AnchorLine(B, I, First) and (Line >= First) and
       (Line <= First + BD.Items[I].Span) and (BD.Items[I].Severity < Worst) then
    begin
      Worst := BD.Items[I].Severity;
      Result := BD.Items[I].Text;
    end;
end;

{ the messages of the problems underlined at Row, Col (1-based; Col in
  bytes) of F's buffer, the worst first; '' : none }
function ProblemsAt(F: TEditorFrame; Row, Col: Integer): string;
var
  B: TBuffer;
  BD: TBufferDiags;
  I, Sev, A, Z: Integer;
  S: string;
begin
  Result := '';
  B := F.Buffer;
  BD := BufferDiagsOf(B);
  if (BD = nil) or (Row < 1) or (Row > F.Editor.Lines.Count) then Exit;
  S := F.Editor.Lines[Row - 1];
  for Sev := 1 to 4 do
    for I := 0 to High(BD.Items) do
      if (BD.Items[I].Severity = Sev) and SpanOn(B, BD, I, Row - 1, S, A, Z) and
         (Col >= A) and (Col < Z) then
      begin
        if Result <> '' then Result := Result + LineEnding;
        Result := Result + BD.Items[I].Text;
      end;
end;

var
  HintWin: THintWindow = nil;
  HoverText: string = '';      // what the mouse rests on ('' : nothing)
  HoverSince: QWord = 0;

const
  HoverDelay = 350;   // ms the mouse rests on an underline before its tooltip

procedure HideHover;
begin
  if (HintWin <> nil) and HintWin.Visible then HintWin.Hide;
end;

{ the hint of the gutter mark (E/W/i, a bookmark, a script's) at C, in F's
  editor's client coordinates; '' when C is not on one }
function MarkHintAt(F: TEditorFrame; C: TPoint): string;
var
  Part: TScriptMarkPart;
  LP: TPoint;
  M: TGutterMark;
begin
  Result := '';
  Part := F.MarkPart;
  if (Part = nil) or not Part.Visible or (Part.Marks = nil) or
    (C.X < Part.Left) or (C.X >= Part.Left + Part.FullWidth) then Exit;
  // the row's line, as if the mouse were on its text
  LP := F.Editor.PixelsToLogicalPos(Point(F.Editor.Gutter.Width, C.Y));
  if (LP.Y < 1) or (LP.Y > F.Editor.Lines.Count) then Exit;
  if Part.Marks.Find(Part.Marks.ToAbs(LP.Y - 1), M) then Result := Trim(M.Hint);
end;

{ the tooltip of what the mouse rests on: a problem's underline, or a mark
  in the gutter (its hint). Shown once the mouse has rested on it a moment,
  gone when it moves off }
procedure UpdateHover;
var
  I: Integer;
  F, Over: TEditorFrame;
  P, C, LP: TPoint;
  T: string;
  R: TRect;
begin
  Over := nil;
  T := '';
  if Application.Active and (MainForm <> nil) then
  begin
    P := Mouse.CursorPos;
    for I := 0 to MainForm.Frames.Count - 1 do
    begin
      F := TEditorFrame(MainForm.Frames[I]);
      if not F.Editor.IsVisible then Continue;
      C := F.Editor.ScreenToClient(P);
      if PtInRect(F.Editor.ClientRect, C) then
      begin
        Over := F;
        Break;
      end;
    end;
    if Over = nil then
    else if C.X < Over.Editor.Gutter.Width then
      // marks show whether problems do or not (bookmarks are not problems)
      T := MarkHintAt(Over, C)
    else if ProblemsShown then
    begin
      LP := Over.Editor.PixelsToLogicalPos(C);
      T := ProblemsAt(Over, LP.Y, LP.X);
    end;
  end;
  if T = '' then
  begin
    HoverText := '';
    HideHover;
    Exit;
  end;
  if T <> HoverText then
  begin
    // a new spot: wait for the mouse to rest
    HoverText := T;
    HoverSince := GetTickCount64;
    HideHover;
    Exit;
  end;
  if (HintWin <> nil) and HintWin.Visible then Exit;   // shown already
  if GetTickCount64 - HoverSince < HoverDelay then Exit;
  if HintWin = nil then HintWin := THintWindow.Create(nil);
  R := HintWin.CalcHintRect(MulDiv(520, Screen.PixelsPerInch, 96), T, nil);
  Types.OffsetRect(R, P.X + 4, P.Y + MulDiv(20, Screen.PixelsPerInch, 96));
  HintWin.ActivateHint(R, T);
end;

procedure DiagnosticsTick;
var
  I: Integer;
  F: TEditorFrame;
  B: TBuffer;
  S: string;
begin
  if MainForm = nil then Exit;
  for I := 0 to MainForm.Frames.Count - 1 do
    EnsureMarkup(TEditorFrame(MainForm.Frames[I]));
  UpdateHover;
  // buffers opened since their file's problems came
  for I := 0 to MainForm.Buffers.Count - 1 do
  begin
    B := MainForm.Buffers[I];
    if (B.Diags = nil) and (B.FileName <> '') then
      ApplyToBuffer(B, FindFile(B.FileName));
  end;
  // the caret's line: say its problem once, when the caret gets there
  F := MainForm.ActiveFrame;
  if (F = nil) or (F.Buffer = nil) or not MainForm.Idle then Exit;
  if (F = LastFrame) and (F.Buffer.Id = LastBuf) and (F.Editor.CaretY = LastLine) then Exit;
  S := CaretLineText(F);
  if (S <> '') and ((F <> LastFrame) or (F.Buffer.Id <> LastBuf) or
     (F.Editor.CaretY <> LastLine) or (S <> LastText)) then
    Msg(S);
  LastFrame := F;
  LastBuf := F.Buffer.Id;
  LastLine := F.Editor.CaretY;
  LastText := S;
end;

{ ---- commands ---- }

function GotoProblemJump(Forward: Boolean): Boolean;
var
  B: TBuffer;
  BD: TBufferDiags;
  I, First, Best, BestLine, BestCol, Line, Col: Integer;
  Better: Boolean;
begin
  Result := False;
  B := CurBuffer;
  if not ProblemsShown then Fail('Problems are hidden (app.option("problems")).');
  if not (B.Diags is TBufferDiags) or (Length(TBufferDiags(B.Diags).Items) = 0) then
    Fail('No problems in this file.');
  BD := TBufferDiags(B.Diags);
  Line := Ed.CaretY - 1;
  Col := Ed.LogicalCaretXY.X;
  Best := -1;
  BestLine := 0;
  BestCol := 0;
  for I := 0 to High(BD.Items) do
  begin
    if not AnchorLine(B, I, First) then Continue;
    if Forward then
      Better := ((First > Line) or ((First = Line) and (BD.Items[I].StartByte > Col))) and
        ((Best < 0) or (First < BestLine) or
         ((First = BestLine) and (BD.Items[I].StartByte < BestCol)))
    else
      Better := ((First < Line) or ((First = Line) and (BD.Items[I].StartByte < Col))) and
        ((Best < 0) or (First > BestLine) or
         ((First = BestLine) and (BD.Items[I].StartByte > BestCol)));
    if Better then
    begin
      Best := I;
      BestLine := First;
      BestCol := BD.Items[I].StartByte;
    end;
  end;
  if Best < 0 then
  begin
    if Forward then Msg('No more problems in this file.')
    else Msg('No previous problems in this file.');
    Exit;
  end;
  MoveTo(BestLine + 1);
  Ed.LogicalCaretXY := Point(BestCol, Ed.CaretY);
  Ed.EnsureCursorPosVisible;
  LastFrame := Frm;
  LastBuf := B.Id;
  LastLine := Ed.CaretY;
  LastText := BD.Items[Best].Text;
  Msg(BD.Items[Best].Text);
  Result := True;
end;

{ a jump: centred when it lands off screen (edcore.BeginJump) }
function GotoProblem(Forward: Boolean): Boolean;
begin
  BeginJump;
  try
    Result := GotoProblemJump(Forward);
  finally
    EndJump;
  end;
end;

procedure CmdNextProblem;
begin
  GotoProblem(True);
end;

procedure CmdPreviousProblem;
begin
  GotoProblem(False);
end;

procedure CmdProblemList;
var
  L: TStringList;
  Parts: TStringArray;
  T: string;
  I, NE, NW, NO: Integer;
  B: TBuffer;
begin
  L := TStringList.Create;
  try
    ListDiagnostics('', L);
    NE := 0;
    NW := 0;
    NO := 0;
    T := '';
    for I := 0 to L.Count - 1 do
    begin
      Parts := L[I].Split(['|'], 9);
      if Length(Parts) < 9 then Continue;
      case Parts[5] of
        'error': Inc(NE);
        'warning': Inc(NW);
      else
        Inc(NO);
      end;
      T := T + Format('%s:%s:%s: %s: %s', [Parts[0], Parts[1], Parts[2], Parts[5],
        StringReplace(Trim(Parts[8]), #10, ' ', [rfReplaceAll])]);
      if Trim(Parts[6] + ' ' + Parts[7]) <> '' then
        T := T + '  [' + Trim(Parts[6] + ' ' + Parts[7]) + ']';
      T := T + #10;
    end;
    if L.Count = 0 then T := 'No problems reported by the language servers.' + #10;
    T := Format('Problems: %d errors, %d warnings, %d other.  Ctrl+N / Ctrl+P go to each.',
      [NE, NW, NO]) + #10 + T;
    B := ToolBuffer('*problems*');
    SetBufferText(B, T);
    ErrBufId := B.Id;
    ErrLine := 1;
    ErrDir := '';
    ErrLangId := '';
    MainForm.ShowBufferInActive(B);
    Msg(Format('%d errors, %d warnings, %d other. Ctrl+N goes to the first.', [NE, NW, NO]));
  finally
    L.Free;
  end;
end;

procedure CmdToggleProblems;
begin
  SetProblemsShown(not ProblemsShown);
  if ProblemsShown then Msg('Problems shown.') else Msg('Problems hidden.');
end;

initialization
  RegisterCommand('toggle_problems', @CmdToggleProblems,
    'Show or hide the language servers'' problems: underlines, gutter marks and messages.');
  RegisterCommand('next_problem', @CmdNextProblem,
    'Go to the next problem (error, warning...) a language server reported in this file, and say it.');
  RegisterCommand('previous_problem', @CmdPreviousProblem,
    'Go to the previous problem a language server reported in this file, and say it.');
  RegisterCommand('problem_list', @CmdProblemList,
    'List every problem the language servers reported, by file, in *problems*; ' +
    'next_error / previous_error (Ctrl+N / Ctrl+P) then go to each.');

finalization
  Files.Free;
  HintWin.Free;

end.
