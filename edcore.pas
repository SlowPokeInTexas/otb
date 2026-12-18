unit edcore;

{ Editor core: the primitives every command is built from, in plain Pascal.

  The built-in commands (cmdbrief, cmdextra) and the Lua API (luaapi) both
  call these, so a Lua script gets exactly the same behaviour as the
  editor's own commands.

  Everything works on the active window. Lines are absolute (1-based) even
  in a large file, where the editor only holds a window of the text;
  columns are screen columns (tabs expanded; the caret may sit past the end
  of a line). Text uses #10 line breaks. Errors raise EOtbError.

  Also holds the editor-wide state commands share: the scrap, the search
  and translate settings, bookmarks and the position stack. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Math, StrUtils, Clipbrd, SynEdit, SynEditTypes,
  SynEditKeyCmds, editorframe, buffers;

type
  EOtbError = class(Exception);

  TScrapKind = (skStream, skLine, skColumn);

  TSearchOptions = record
    Backward, Regex, MatchCase, WholeWord, Skip: Boolean;
  end;

  TSavedPos = record
    BufId: Integer;
    Line: Int64;
    Col: Integer;
  end;

var
  { the scrap (Brief's paste buffer) }
  ScrapText: string = '';
  ScrapKind: TScrapKind = skStream;
  ScrapValid: Boolean = False;
  { search / translate settings shared by the search commands }
  SearchPattern: string = '';
  SearchBackward: Boolean = False;
  SearchRegex: Boolean = False;
  SearchCase: Boolean = False;   // searchrace keeps the last one used
  SearchWord: Boolean = False;
  TranslatePattern: string = '';
  TranslateReplacement: string = '';
  TranslateBackward: Boolean = False;
  PosStack: array of TSavedPos;
  { the places PopPosition left, newest last: GoForward returns to them;
    PushPosition (a new jump) clears it, as a browser does }
  ForwardStack: array of TSavedPos;
  { the mark was made by Shift+arrow keys (the CUA keymaps): moving without
    Shift drops it, typing replaces it, copying keeps it }
  ShiftSelecting: Boolean = False;

function Frm: TEditorFrame;
function Ed: TSynEdit;
function NormNL(const S: string): string;
procedure Fail(const Msg: string);
procedure FailFmt(const Fmt: string; const Args: array of const);

{ ---- caret and text ---- }
function CurLine: Int64;
function CurCol: Integer;
procedure MoveTo(Line: Int64; Col: Integer = 0);   // Col <= 0 keeps the column
{ a jump (a find, a tag, a bookmark, go to line...) between BeginJump and
  EndJump: when it lands off the screen as it was (the window had to scroll,
  or it went to another file or window), the caret's line ends up in the
  middle of the window. Nested jumps count once (the outermost). Ordinary
  caret moves (MoveTo alone) still scroll only as far as they must. }
procedure BeginJump;
procedure EndJump;
{ the caret's line to the middle of the window (folded lines count as the
  screen shows them) }
procedure CenterCaret;
function LineCount: Int64;
function HasLine(N: Int64): Boolean;
function LineText(N: Int64): string;               // '' when out of range
function CurLineText: string;
procedure SetLineText(N: Int64; const S: string);
procedure InsertText(const S: string);              // at the caret, caret after it
procedure InsertTextAt(Line: Int64; Col: Integer; const S: string);
function GetText(L1: Int64; C1: Integer; L2: Int64; C2: Integer): string;
procedure DeleteText(L1: Int64; C1: Integer; L2: Int64; C2: Integer);
procedure ReplaceLines(L1, L2: Int64; const Lines: TStrings);
procedure DeleteLines(L1, L2: Int64);
procedure EdCommand(Cmd: TSynEditorCommand);
procedure EdCommandByName(const Name: string);
function TopLine: Int64;
procedure SetTopLine(N: Int64);
function WindowLines: Integer;
function TabWidth: Integer;
function WordAtCaret: string;
function LineLength(N: Int64): Integer;   // in screen columns
function PhysToByte(const S: string; Col: Integer): Integer;  // byte index of column in S
function ExpandTabs(const S: string; TabW: Integer): string;

{ ---- marks and blocks ---- }
procedure SetMark(Mode: TMarkMode);
function MarkMode: TMarkMode;
function HasSelection: Boolean;
procedure GetSelection(out Text: string; out Kind: TScrapKind);
function SelectionRange(out L1: Int64; out C1: Integer; out L2: Int64;
  out C2: Integer): Boolean;
function SelectionKind: TScrapKind;
procedure DeleteSelection;
{ the lines a command should work on: the marked block's lines, or the
  current line when nothing is marked }
procedure BlockLines(out L1, L2: Int64);
function ScrapKindName(K: TScrapKind): string;
function StrToScrapKind(const S: string): TScrapKind;

{ ---- scrap ---- }
procedure SetScrap(const Text: string; Kind: TScrapKind);
procedure PasteScrapText(const Text: string; Kind: TScrapKind);

{ ---- search ---- }
function DefaultSearchOptions(Backward, Skip: Boolean): TSearchOptions;
function Search(const Pat: string; const O: TSearchOptions; out Len: Integer;
  out Found: string): Boolean;
function SearchSimple(const Pat: string; const O: TSearchOptions): Boolean;
function ReplaceAtCaret(const Pat, Repl: string; const O: TSearchOptions): Boolean;

{ ---- undo ---- }
procedure Undo;
procedure Redo;

{ ---- buffers ---- }
{ bytes in the UTF-8 character at P (1 for a byte that does not start a
  valid one, 0 for nil): LazUTF8's UTF8CodepointSize, which is never inlined
  outside LazUTF8 (its body calls a routine private to that unit) }
function CodepointBytes(P: PChar): Integer;
function CurBuffer: TBuffer;
function BufferById(Id: Integer): TBuffer;
procedure SaveBufferAs(B: TBuffer; const FileName: string);
var
  { a buffer was written to FileName (taggen.pas updates its tags) }
  OnFileSaved: procedure(const FileName: string) = nil;
  { a buffer is about to be written to FileName: the file still has its old
    text (tagfresh.pas reads it) }
  OnFileSaving: procedure(const FileName: string) = nil;
procedure SetBufferFileName(B: TBuffer; const FileName: string);
procedure UpdateAllTitles;

{ ---- positions ---- }
procedure PushPosition;
function PopPosition: Boolean;
{ back to where the last PopPosition left (False: nothing to go to) }
function GoForward: Boolean;

{ ---- misc ---- }
function ExpandHome(const Name: string): string;
function ReadFileText(const FileName: string): string;
procedure WriteFileText(const FileName, Text: string);

implementation

uses
  main, largefile, folding;

function Frm: TEditorFrame;
begin
  Result := MainForm.ActiveFrame;
end;

function Ed: TSynEdit;
begin
  Result := MainForm.ActiveFrame.Editor;
end;

function NormNL(const S: string): string;
begin
  Result := StringReplace(S, #13#10, #10, [rfReplaceAll]);
  Result := StringReplace(Result, #13, #10, [rfReplaceAll]);
end;

procedure Fail(const Msg: string);
begin
  raise EOtbError.Create(Msg);
end;

procedure FailFmt(const Fmt: string; const Args: array of const);
begin
  raise EOtbError.CreateFmt(Fmt, Args);
end;

{ Large files: window line W's absolute line, and the window line of
  absolute line A (the same for normal buffers) }
function W2A(W: Int64): Int64;
begin
  Result := Frm.Buffer.WinToAbs(W);
end;

function A2W(A: Int64): Int64;
begin
  Result := Frm.Buffer.AbsToWin(A);
end;

{ a large file's folds that hide any of absolute lines A..B open, and the
  window shows them again; True if any did }
function RevealLines(A, B: Int64): Boolean;
var
  Buf: TBuffer;
  I: Integer;
  GA, GB: Int64;
begin
  Result := False;
  Buf := Frm.Buffer;
  if not Buf.IsLarge or (Buf.GapCount = 0) then Exit;
  for I := 0 to Buf.GapCount - 1 do
  begin
    Buf.GapRange(I, GA, GB);
    if (GA <= B) and (GB >= A) then Result := True;
  end;
  if not Result then Exit;
  MainForm.RevealLarge(Buf, A, B);
end;

{ makes sure absolute lines A..B are in the window (opening the folds
  that hide any of them); returns A's window line }
function Span(A, B: Int64): Integer;
var
  Buf: TBuffer;

  function Shown(X: Int64): Boolean;
  var
    W: Int64;
  begin
    W := Buf.AbsToWin(X);
    Result := (W >= 1) and ((W <= Ed.Lines.Count) or (Buf.LinesAfter = 0)) and
      not Buf.HidesLine(X);
  end;

begin
  Buf := Frm.Buffer;
  if Buf.IsLarge then
  begin
    RevealLines(Min(A, B), Max(A, B));
    if not Shown(A) or not Shown(B) then
      if (A <= Buf.TotalLines) or (B <= Buf.TotalLines) then
      begin
        MainForm.RecenterLarge(Buf, A, B);
        RevealLines(Min(A, B), Max(A, B));
        if not Shown(A) or not Shown(B) then
          Fail('range is larger than the large-file window');
      end;
  end;
  Result := A2W(A);
end;

function ToLog(Line, Col: Int64): TPoint;
var
  E: TSynEdit;
begin
  E := Ed;
  Line := EnsureRange(Line, 1, Max(1, E.Lines.Count));
  Col := Max(1, Col);
  Result := E.PhysicalToLogicalPos(Point(Col, Line));
end;

{ pad the (window) line with spaces so that physical column Col exists }
function EnsureColumn(Line, Col: Int64): TPoint;
var
  E: TSynEdit;
  S: string;
  Phys: TPoint;
  LastLen: Integer;
begin
  E := Ed;
  Col := Max(1, Col);
  Line := Max(1, Line);
  if E.Lines.Count = 0 then
  begin
    if Col > 1 then
      E.TextBetweenPoints[Point(1, 1), Point(1, 1)] := StringOfChar(' ', Col - 1);
    Exit(Point(Col, 1));
  end;
  while E.Lines.Count < Line do
  begin
    LastLen := Length(E.Lines[E.Lines.Count - 1]);
    E.TextBetweenPoints[Point(LastLen + 1, E.Lines.Count),
      Point(LastLen + 1, E.Lines.Count)] := LineEnding;
  end;
  S := E.Lines[Line - 1];
  Phys := E.LogicalToPhysicalPos(Point(Length(S) + 1, Line));
  if Phys.X < Col then
    E.TextBetweenPoints[Point(Length(S) + 1, Line), Point(Length(S) + 1, Line)] :=
      StringOfChar(' ', Col - Phys.X);
  Result := E.PhysicalToLogicalPos(Point(Col, Line));
end;

{ ---- caret and text ---- }

function CurLine: Int64;
begin
  Result := W2A(Ed.CaretY);
end;

function CurCol: Integer;
begin
  Result := Ed.CaretX;
end;

procedure MoveTo(Line: Int64; Col: Integer);
begin
  if Col <= 0 then Col := Ed.CaretX;
  Line := EnsureRange(Line, 1, Max(1, Frm.Buffer.TotalLines));
  MainForm.EnsureLargeWindow(Frm, Line, True);
  Ed.CaretXY := Point(Max(1, Col), A2W(Line));
  Ed.EnsureCursorPosVisible;
end;

type
  { TopView (the top row as the screen counts rows, folds closed) is protected }
  TSynEditView = class(TSynEdit);

var
  JumpDepth: Integer = 0;
  JumpFrame: TObject = nil;
  JumpBuf: TObject = nil;
  JumpTop: Integer = 0;

procedure BeginJump;
begin
  if JumpDepth = 0 then
  begin
    JumpFrame := Frm;
    JumpBuf := nil;
    JumpTop := 0;
    if Frm <> nil then
    begin
      JumpBuf := Frm.Buffer;
      JumpTop := Ed.TopLine;
    end;
  end;
  Inc(JumpDepth);
end;

procedure EndJump;
begin
  if JumpDepth > 0 then Dec(JumpDepth);
  if (JumpDepth > 0) or (Frm = nil) then Exit;
  if (Frm <> JumpFrame) or (Frm.Buffer <> JumpBuf) or (Ed.TopLine <> JumpTop) then
    CenterCaret;
end;

procedure CenterCaret;
var
  Row, Half: Integer;
begin
  if (Frm = nil) or (Ed.LinesInWindow < 3) then Exit;
  Half := Ed.LinesInWindow div 2;
  {$WARN SYMBOL_DEPRECATED OFF}
  Row := Ed.RowToScreenRow(Ed.CaretY);   // 0: the top row of the window
  {$WARN SYMBOL_DEPRECATED ON}
  if Row = Half then Exit;
  TSynEditView(Ed).TopView := Max(1, TSynEditView(Ed).TopView + Row - Half);
end;

function LineCount: Int64;
begin
  Result := Frm.Buffer.TotalLines;
end;

function HasLine(N: Int64): Boolean;
begin
  Result := (N >= 1) and (N <= Frm.Buffer.TotalLines);
end;

function LineText(N: Int64): string;
begin
  if HasLine(N) then
    Result := Frm.Buffer.LineText(N)
  else
    Result := '';
end;

function CurLineText: string;
begin
  Result := LineText(CurLine);
end;

procedure SetLineText(N: Int64; const S: string);
begin
  if not HasLine(N) then FailFmt('line %d out of range', [N]);
  N := Span(N, N);
  Ed.TextBetweenPoints[Point(1, N), Point(Length(Ed.Lines[N - 1]) + 1, N)] := S;
end;

{ SynEdit adds an empty last line when text goes into a buffer with no
  lines at all; take it off again unless the text asked for it }
procedure FixEmptyInsert(WasEmpty: Boolean; const S: string);
var
  N: Integer;
  C: TPoint;
begin
  N := Ed.Lines.Count;
  if WasEmpty and (N > 1) and (Ed.Lines[N - 1] = '') and
     ((S = '') or (S[Length(S)] <> #10)) then
  begin
    C := Ed.LogicalCaretXY;
    Ed.SetTextBetweenPoints(Point(Length(Ed.Lines[N - 2]) + 1, N - 1), Point(1, N), '',
      [], scamIgnore);
    if C.Y > N - 1 then C := Point(Length(Ed.Lines[N - 2]) + 1, N - 1);
    Ed.LogicalCaretXY := C;
  end;
end;

procedure InsertText(const S: string);
var
  P: TPoint;
  WasEmpty: Boolean;
begin
  WasEmpty := Ed.Lines.Count = 0;
  P := EnsureColumn(Ed.CaretY, Ed.CaretX);
  Ed.SetTextBetweenPoints(P, P, S, [], scamEnd);
  FixEmptyInsert(WasEmpty, S);
end;

procedure InsertTextAt(Line: Int64; Col: Integer; const S: string);
var
  P: TPoint;
  WasEmpty: Boolean;
begin
  WasEmpty := Ed.Lines.Count = 0;
  P := EnsureColumn(Span(Line, Line), Col);
  Ed.SetTextBetweenPoints(P, P, S, [], scamAdjust);
  FixEmptyInsert(WasEmpty, S);
end;

function GetText(L1: Int64; C1: Integer; L2: Int64; C2: Integer): string;
var
  W1: Integer;
begin
  W1 := Span(L1, L2);
  Result := NormNL(Ed.TextBetweenPoints[ToLog(W1, C1), ToLog(A2W(L2), C2)]);
end;

procedure DeleteText(L1: Int64; C1: Integer; L2: Int64; C2: Integer);
var
  A, B: TPoint;
begin
  A := ToLog(Span(L1, L2), C1);
  B := ToLog(A2W(L2), C2);
  if B.X > Length(Ed.Lines[B.Y - 1]) + 1 then B.X := Length(Ed.Lines[B.Y - 1]) + 1;
  if A.X > Length(Ed.Lines[A.Y - 1]) + 1 then A.X := Length(Ed.Lines[A.Y - 1]) + 1;
  Ed.SetTextBetweenPoints(A, B, '', [], scamAdjust);
end;

{ replaces lines L1..L2 with Lines in one edit (one undo step) }
procedure ReplaceLines(L1, L2: Int64; const Lines: TStrings);
var
  W1, W2: Integer;
  S: string;
  I: Integer;
begin
  W1 := Span(L1, L2);
  W2 := A2W(L2);
  S := '';
  for I := 0 to Lines.Count - 1 do
  begin
    if I > 0 then S := S + LineEnding;
    S := S + Lines[I];
  end;
  Ed.SetTextBetweenPoints(Point(1, W1), Point(Length(Ed.Lines[W2 - 1]) + 1, W2),
    S, [], scamAdjust);
end;

procedure DeleteLines(L1, L2: Int64);
var
  W1, W2: Integer;
begin
  W1 := Span(L1, L2);
  W2 := A2W(L2);
  if W2 < Ed.Lines.Count then
    Ed.SetTextBetweenPoints(Point(1, W1), Point(1, W2 + 1), '', [], scamAdjust)
  else if W1 > 1 then
    Ed.SetTextBetweenPoints(Point(Length(Ed.Lines[W1 - 2]) + 1, W1 - 1),
      Point(Length(Ed.Lines[W2 - 1]) + 1, W2), '', [], scamAdjust)
  else
    Ed.SetTextBetweenPoints(Point(1, 1), Point(Length(Ed.Lines[W2 - 1]) + 1, W2),
      '', [], scamAdjust);
end;

{ large files: opens a collapsed fold that Cmd would reach across (a join
  with the line after a fold, a break or delete of its first line), so the
  lines it hides take part as they are in the file }
procedure RevealForCommand(Cmd: TSynEditorCommand);
var
  Buf: TBuffer;
  W, I: Integer;
  X: Integer;
  A, B: Int64;
begin
  Buf := Frm.Buffer;
  if not Buf.IsLarge or (Buf.GapCount = 0) then Exit;
  // (a block is not deleted by these: blocks persist; DeleteSelection
  // opens the folds in one)
  W := Ed.CaretY;
  X := Ed.LogicalCaretXY.X;
  I := -1;
  case Cmd of
    // a join with the line before: the fold hanging from it
    ecDeleteLastChar, ecDeleteLastWord, ecDeleteBOL:
      if X = 1 then I := Buf.GapAfter(W - 1);
    // a join with the line after
    ecDeleteChar, ecDeleteWord:
      if X > Length(Ed.Lines[W - 1]) then I := Buf.GapAfter(W);
    // the fold's first line goes, or is split
    ecDeleteLine:
      I := Buf.GapAfter(W);
    ecLineBreak, ecInsertLine:
      if X > 1 then I := Buf.GapAfter(W);
  end;
  if I < 0 then Exit;
  Buf.GapRange(I, A, B);
  RevealLines(A, B);
end;

procedure EdCommand(Cmd: TSynEditorCommand);
begin
  RevealForCommand(Cmd);
  Ed.CommandProcessor(Cmd, '', nil);
end;

procedure EdCommandByName(const Name: string);
var
  N: string;
  Cmd: LongInt;
begin
  N := Name;
  if not AnsiStartsText('ec', N) then N := 'ec' + N;
  if not IdentToEditorCommand(N, Cmd) then
    FailFmt('unknown SynEdit command "%s"', [Name]);
  EdCommand(TSynEditorCommand(Cmd));
end;

function TopLine: Int64;
begin
  Result := W2A(Ed.TopLine);
end;

procedure SetTopLine(N: Int64);
begin
  N := Max(1, N);
  MainForm.EnsureLargeWindow(Frm, N + Ed.LinesInWindow div 2, True);
  Ed.TopLine := Max(1, A2W(N));
end;

function WindowLines: Integer;
begin
  Result := Ed.LinesInWindow;
end;

function TabWidth: Integer;
begin
  Result := Ed.TabWidth;
end;

function WordAtCaret: string;
begin
  Result := Ed.GetWordAtRowCol(Ed.LogicalCaretXY);
end;

function ExpandTabs(const S: string; TabW: Integer): string;
var
  I, Col: Integer;
begin
  if Pos(#9, S) = 0 then Exit(S);
  Result := '';
  Col := 0;
  for I := 1 to Length(S) do
    if S[I] = #9 then
    begin
      repeat
        Result := Result + ' ';
        Inc(Col);
      until Col mod TabW = 0;
    end
    else
    begin
      Result := Result + S[I];
      // count UTF-8 lead bytes only
      if (Ord(S[I]) and $C0) <> $80 then Inc(Col);
    end;
end;

function LineLength(N: Int64): Integer;
var
  S: string;
  I: Integer;
begin
  S := ExpandTabs(LineText(N), TabWidth);
  Result := 0;
  for I := 1 to Length(S) do
    if (Ord(S[I]) and $C0) <> $80 then Inc(Result);
end;

{ byte index in S (1-based) of screen column Col; past the end gives
  Length(S) + 1 + the missing columns }
function PhysToByte(const S: string; Col: Integer): Integer;
var
  I, C, TW: Integer;
begin
  TW := TabWidth;
  C := 1;
  I := 1;
  while (I <= Length(S)) and (C < Col) do
  begin
    if S[I] = #9 then
      C := ((C - 1) div TW + 1) * TW + 1
    else
      Inc(C);
    Inc(I);
    while (I <= Length(S)) and ((Ord(S[I]) and $C0) = $80) do Inc(I);
  end;
  Result := I + Max(0, Col - C);
end;

{ ---- marks and blocks ---- }

procedure SetMark(Mode: TMarkMode);
begin
  ShiftSelecting := False;
  Frm.SetMark(Mode);
end;

function MarkMode: TMarkMode;
begin
  Result := Frm.MarkMode;
end;

{ A Brief line mark on a single line is a block of one line, though
  SynEdit sees an empty selection there. }
function SingleLineMark: Boolean;
begin
  Result := (Frm.MarkMode = mmLine) and not Ed.SelAvail;
end;

function HasSelection: Boolean;
begin
  Result := Ed.SelAvail or SingleLineMark;
end;

function SelectionKind: TScrapKind;
begin
  if SingleLineMark then Exit(skLine);
  case Ed.SelectionMode of
    smLine: Result := skLine;
    smColumn: Result := skColumn;
  else
    Result := skStream;
  end;
end;

{ large files: the selection takes in the lines of collapsed folds inside
  it (the window holds only the shown ones) }
procedure RevealSelection;
var
  L1, L2: Int64;
  C1, C2: Integer;
begin
  if CurBuffer.IsLarge and (CurBuffer.GapCount > 0) and SelectionRange(L1, C1, L2, C2) then
    RevealLines(L1, L2);
end;

procedure GetSelection(out Text: string; out Kind: TScrapKind);
begin
  RevealSelection;
  if SingleLineMark then
  begin
    Text := CurLineText + #10;
    Kind := skLine;
    Exit;
  end;
  Text := NormNL(Ed.SelText);
  Kind := SelectionKind;
  // a line block always ends in a newline
  if (Kind = skLine) and (Text <> '') and (Text[Length(Text)] <> #10) then
    Text := Text + #10;
end;

function SelectionRange(out L1: Int64; out C1: Integer; out L2: Int64;
  out C2: Integer): Boolean;
var
  B, E: TPoint;
begin
  Result := HasSelection;
  L1 := 0; C1 := 0; L2 := 0; C2 := 0;
  if not Result then Exit;
  if SingleLineMark then
  begin
    L1 := CurLine; L2 := L1; C1 := 1; C2 := 1;
    Exit;
  end;
  B := Ed.LogicalToPhysicalPos(Ed.BlockBegin);
  E := Ed.LogicalToPhysicalPos(Ed.BlockEnd);
  L1 := W2A(B.Y); C1 := B.X;
  L2 := W2A(E.Y); C2 := E.X;
end;

procedure DeleteSelection;
var
  B: TPoint;
  Mode: TSynSelectionMode;
begin
  RevealSelection;
  if SingleLineMark then
  begin
    Frm.SetMark(mmNone);
    DeleteLines(CurLine, CurLine);
    Exit;
  end;
  if Ed.SelAvail then
  begin
    B := Ed.BlockBegin;
    Mode := Ed.SelectionMode;
    Ed.SelText := '';
    if Mode = smLine then
      B.X := 1;
    B.Y := Min(B.Y, Max(1, Ed.Lines.Count));
    Ed.LogicalCaretXY := B;
  end;
  Frm.SetMark(mmNone);
end;

procedure BlockLines(out L1, L2: Int64);
var
  C1, C2: Integer;
begin
  if SelectionRange(L1, C1, L2, C2) then
  begin
    // a stream block ending at column 1 does not include that line
    if (L2 > L1) and (C2 = 1) and (SelectionKind = skStream) then Dec(L2);
  end
  else
  begin
    L1 := CurLine;
    L2 := L1;
  end;
end;

function ScrapKindName(K: TScrapKind): string;
begin
  case K of
    skLine: Result := 'line';
    skColumn: Result := 'column';
  else
    Result := 'stream';
  end;
end;

function StrToScrapKind(const S: string): TScrapKind;
begin
  if SameText(S, 'line') then Result := skLine
  else if SameText(S, 'column') then Result := skColumn
  else if (S = '') or SameText(S, 'stream') then Result := skStream
  else FailFmt('unknown block kind "%s"', [S]);
end;

{ ---- scrap ---- }

procedure SetScrap(const Text: string; Kind: TScrapKind);
begin
  ScrapText := Text;
  ScrapKind := Kind;
  ScrapValid := True;
  // offer it to other programs too
  try
    Clipboard.AsText := Text;
  except
    // no clipboard (headless): the scrap still works
  end;
end;

procedure PasteScrapText(const Text: string; Kind: TScrapKind);
var
  Line: Int64;
  Col, P, N: Integer;
  T, Row: string;
begin
  SetMark(mmNone);
  Line := CurLine;
  Col := CurCol;
  case Kind of
    skLine:
      begin
        InsertTextAt(Line, 1, Text);
        MoveTo(Line, Col);
      end;
    skColumn:
      begin
        T := Text;
        if (T <> '') and (T[Length(T)] = #10) then SetLength(T, Length(T) - 1);
        N := 0;
        repeat
          P := Pos(#10, T);
          if P > 0 then
          begin
            Row := Copy(T, 1, P - 1);
            Delete(T, 1, P);
          end
          else
          begin
            Row := T;
            T := '';
          end;
          if Line + N > LineCount then
            InsertTextAt(LineCount, LineLength(LineCount) + 1, #10);
          InsertTextAt(Line + N, Col, Row);
          Inc(N);
        until P = 0;
        MoveTo(Line, Col);
      end;
  else
    InsertText(Text);
  end;
end;

{ ---- search ---- }

function DefaultSearchOptions(Backward, Skip: Boolean): TSearchOptions;
begin
  Result.Backward := Backward;
  Result.Regex := SearchRegex;
  Result.MatchCase := SearchCase;
  Result.WholeWord := SearchWord;
  Result.Skip := Skip;
end;

function SynOpts(const O: TSearchOptions): TSynSearchOptions;
begin
  Result := [];
  if O.Backward then Include(Result, ssoBackwards);
  if O.Regex then Include(Result, ssoRegExpr);
  if O.MatchCase then Include(Result, ssoMatchCase);
  if O.WholeWord then Include(Result, ssoWholeWord);
end;

{ Large files: continue a search on disk beyond (or before) the window.
  On a hit the window moves there and the match is found again in it. }
function SearchOutsideWindow(const Pat: string; Opts: TSynSearchOptions): Integer;
var
  Buf: TBuffer;
  M: TLineMatcher;
  Off, AbsLine: Int64;
  Local: Integer;
begin
  Result := 0;
  Buf := Frm.Buffer;
  M := TLineMatcher.Create(Pat, ssoMatchCase in Opts, ssoRegExpr in Opts,
    ssoWholeWord in Opts);
  try
    MainForm.ShowMsg('Searching...');
    if ssoBackwards in Opts then
      Off := Buf.Doc.FindBackward(0, Buf.WinStartOff, M)
    else
      Off := Buf.Doc.FindForward(Buf.WinEndOff, Buf.Doc.Size, M);
  finally
    M.Free;
  end;
  if Off < 0 then Exit;
  AbsLine := Buf.DocLineToAbs(Buf.Doc.LineOfOffset(Off));
  MainForm.EnsureLargeWindow(Frm, AbsLine, True);
  Local := Buf.AbsToWin(AbsLine);
  if (Local < 1) or (Local > Ed.Lines.Count) then Exit;
  if ssoBackwards in Opts then
    Result := Ed.SearchReplaceEx(Pat, '', Opts,
      Point(Length(Ed.Lines[Local - 1]) + 1, Local))
  else
    Result := Ed.SearchReplaceEx(Pat, '', Opts, Point(1, Local));
end;

{ large files: the first match in the window's collapsed folds between
  window lines From and Upto (a gap after line W is between them when
  From <= W < Upto, or Upto <= W < From backward); opens that fold and
  selects the match. Returns SearchReplaceEx's count, or 0 for none }
function SearchGaps(const Pat: string; Opts: TSynSearchOptions; From, Upto: Integer): Integer;
var
  Buf: TBuffer;
  M: TLineMatcher;
  I: Integer;
  G: TWinGap;
  Off, AbsLine: Int64;
  Local: Integer;
  Back: Boolean;
begin
  Result := 0;
  Buf := Frm.Buffer;
  if not Buf.IsLarge or (Buf.GapCount = 0) then Exit;
  Back := ssoBackwards in Opts;
  Off := -1;
  M := TLineMatcher.Create(Pat, ssoMatchCase in Opts, ssoRegExpr in Opts,
    ssoWholeWord in Opts);
  try
    if Back then
    begin
      for I := Buf.GapCount - 1 downto 0 do
      begin
        G := Buf.Gap(I);
        if G.K >= From then Continue;
        if G.K < Upto then Break;
        Off := Buf.Doc.FindBackward(G.StartOff, G.EndOff, M);
        if Off >= 0 then Break;
      end;
    end
    else
      for I := 0 to Buf.GapCount - 1 do
      begin
        G := Buf.Gap(I);
        if G.K < From then Continue;
        if G.K >= Upto then Break;
        Off := Buf.Doc.FindForward(G.StartOff, G.EndOff, M);
        if Off >= 0 then Break;
      end;
  finally
    M.Free;
  end;
  if Off < 0 then Exit;
  AbsLine := Buf.DocLineToAbs(Buf.Doc.LineOfOffset(Off));
  RevealLines(AbsLine, AbsLine);
  if not Buf.ShowsLine(AbsLine) then Exit;
  Local := Buf.AbsToWin(AbsLine);
  if Back then
    Result := Ed.SearchReplaceEx(Pat, '', Opts,
      Point(Length(Ed.Lines[Local - 1]) + 1, Local))
  else
    Result := Ed.SearchReplaceEx(Pat, '', Opts, Point(1, Local));
end;

function Search(const Pat: string; const O: TSearchOptions; out Len: Integer;
  out Found: string): Boolean;
var
  Opts: TSynSearchOptions;
  Start, FB, FE: TPoint;
  N, G: Integer;
begin
  Len := 0;
  Found := '';
  BeginJump;
  try
  Opts := SynOpts(O);
  Start := Ed.LogicalCaretXY;
  if Start.Y > Ed.Lines.Count then Start.Y := Max(1, Ed.Lines.Count);
  if Ed.Lines.Count > 0 then
    Start.X := Min(Start.X, Length(Ed.Lines[Start.Y - 1]) + 1);
  if O.Skip and not O.Backward then
    Inc(Start.X);
  N := 0;
  if (Ed.Lines.Count > 0) and (Start.X > Length(Ed.Lines[Start.Y - 1]) + 1) then
  begin
    if Start.Y < Ed.Lines.Count then
      Start := Point(1, Start.Y + 1)
    else
      Start.Y := -1;   // at the very end: nothing left in the window
  end;
  if Start.Y > 0 then
    N := Ed.SearchReplaceEx(Pat, '', Opts, Start);
  if Frm.Buffer.IsLarge and (Frm.Buffer.GapCount > 0) then
  begin
    // a match hidden in a collapsed fold before the window's match
    if O.Backward then
    begin
      if N > 0 then G := SearchGaps(Pat, Opts, Max(Start.Y, 1), Ed.BlockBegin.Y)
      else G := SearchGaps(Pat, Opts, Max(Start.Y, 1), 0);
    end
    else if Start.Y > 0 then
    begin
      if N > 0 then G := SearchGaps(Pat, Opts, Start.Y, Ed.BlockBegin.Y)
      else G := SearchGaps(Pat, Opts, Start.Y, MaxInt);
    end
    else
      G := 0;
    if G > 0 then N := G;
  end;
  if (N = 0) and Frm.Buffer.IsLarge then
    N := SearchOutsideWindow(Pat, Opts);
  Result := N > 0;
  if Result then
  begin
    FB := Ed.BlockBegin;
    FE := Ed.BlockEnd;
    Ed.LogicalCaretXY := FB;
    Frm.HighlightTransient(FB, FE);
    Frm.ApplyMark;
    Ed.EnsureCursorPosVisible;
    Len := Ed.LogicalToPhysicalPos(FE).X - Ed.LogicalToPhysicalPos(FB).X;
    Found := NormNL(Ed.TextBetweenPoints[FB, FE]);
  end;
  finally
    EndJump;
  end;
end;

function SearchSimple(const Pat: string; const O: TSearchOptions): Boolean;
var
  Len: Integer;
  Found: string;
begin
  Result := Search(Pat, O, Len, Found);
end;

{ replaces the match that starts at the caret (as found by Search). Regex
  replacements may use $1..$9. Leaves the caret after the replacement. }
function ReplaceAtCaret(const Pat, Repl: string; const O: TSearchOptions): Boolean;
var
  Opts: TSynSearchOptions;
begin
  Opts := SynOpts(O) - [ssoBackwards] + [ssoReplace];
  Result := Ed.SearchReplaceEx(Pat, Repl, Opts, Ed.LogicalCaretXY) > 0;
  Frm.ClearSelection;
end;

{ ---- undo ---- }

procedure Undo;
begin
  MainForm.EndUndoGroup;
  Frm.Buffer.Undo(Ed);
end;

procedure Redo;
begin
  MainForm.EndUndoGroup;
  Frm.Buffer.Redo(Ed);
end;

{ ---- buffers ---- }

function CodepointBytes(P: PChar): Integer;

  function Cont(C: Char): Boolean; inline;
  begin
    Result := (Ord(C) and $C0) = $80;
  end;

begin
  if P = nil then Exit(0);
  case P^ of
    #192..#223: if Cont(P[1]) then Exit(2);
    #224..#239: if Cont(P[1]) and Cont(P[2]) then Exit(3);
    #240..#247: if Cont(P[1]) and Cont(P[2]) and Cont(P[3]) then Exit(4);
  end;
  Result := 1;
end;

function CurBuffer: TBuffer;
begin
  Result := Frm.Buffer;
end;

function BufferById(Id: Integer): TBuffer;
begin
  Result := MainForm.Buffers.FindById(Id);
  if Result = nil then FailFmt('no buffer with id %d', [Id]);
end;

procedure UpdateAllTitles;
var
  I: Integer;
begin
  for I := 0 to MainForm.Frames.Count - 1 do
    TEditorFrame(MainForm.Frames[I]).UpdateTitle;
  MainForm.UpdateStatus;
end;

procedure SaveBufferAs(B: TBuffer; const FileName: string);
begin
  if FileName = '' then Fail('buffer has no file name');
  if Assigned(OnFileSaving) then
  try
    OnFileSaving(ExpandFileName(FileName));
  except
    // a hook must not stop a save
  end;
  B.SaveToFile(ExpandFileName(FileName));
  UpdateAllTitles;
  // the fold pattern file applies when it is saved
  if IsFoldPatternFile(B.FileName) then ReloadFoldPatterns;
  if Assigned(OnFileSaved) then OnFileSaved(B.FileName);
end;

procedure SetBufferFileName(B: TBuffer; const FileName: string);
begin
  B.FileName := ExpandFileName(FileName);
  UpdateAllTitles;
end;

{ ---- positions ---- }

procedure PushPosition;
var
  N: Integer;
begin
  N := Length(PosStack);
  SetLength(PosStack, N + 1);
  PosStack[N].BufId := CurBuffer.Id;
  PosStack[N].Line := CurLine;
  PosStack[N].Col := CurCol;
  ForwardStack := nil;
end;

function HerePosition: TSavedPos;
begin
  Result.BufId := CurBuffer.Id;
  Result.Line := CurLine;
  Result.Col := CurCol;
end;

function GoForward: Boolean;
var
  N: Integer;
  P, Here: TSavedPos;
  B: TBuffer;
begin
  Result := False;
  while Length(ForwardStack) > 0 do
  begin
    N := Length(ForwardStack) - 1;
    P := ForwardStack[N];
    SetLength(ForwardStack, N);
    B := MainForm.Buffers.FindById(P.BufId);
    if B = nil then Continue;   // buffer gone: try the next one
    // back can return here (not PushPosition: that clears the forward ones)
    Here := HerePosition;
    N := Length(PosStack);
    SetLength(PosStack, N + 1);
    PosStack[N] := Here;
    BeginJump;
    try
      MainForm.ShowBufferInActive(B);
      MoveTo(P.Line, P.Col);
    finally
      EndJump;
    end;
    Exit(True);
  end;
end;

function PopPosition: Boolean;
var
  N: Integer;
  P: TSavedPos;
  B: TBuffer;
begin
  Result := False;
  while Length(PosStack) > 0 do
  begin
    N := Length(PosStack) - 1;
    P := PosStack[N];
    SetLength(PosStack, N);
    B := MainForm.Buffers.FindById(P.BufId);
    if B = nil then Continue;   // buffer gone: try the next one
    // go_forward comes back here
    N := Length(ForwardStack);
    SetLength(ForwardStack, N + 1);
    ForwardStack[N] := HerePosition;
    BeginJump;
    try
      MainForm.ShowBufferInActive(B);
      MoveTo(P.Line, P.Col);
    finally
      EndJump;
    end;
    Exit(True);
  end;
end;

{ ---- misc ---- }

function ExpandHome(const Name: string): string;
var
  H: string;
begin
  Result := Name;
  if (Copy(Name, 1, 2) = '~/') or (Copy(Name, 1, 2) = '~\') then
  begin
    H := GetEnvironmentVariable('HOME');
    if H = '' then H := GetEnvironmentVariable('USERPROFILE');
    Result := ExcludeTrailingPathDelimiter(H) + Copy(Name, 2, MaxInt);
  end;
end;

function ReadFileText(const FileName: string): string;
var
  F: TFileStream;
  Enc: TTextEncoding;
begin
  F := TFileStream.Create(FileName, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Result, F.Size);
    if F.Size > 0 then F.ReadBuffer(Result[1], F.Size);
  finally
    F.Free;
  end;
  // no byte order mark in the text (UTF-16 becomes UTF-8)
  Result := NormNL(DecodeFileText(Result, Enc));
end;

procedure WriteFileText(const FileName, Text: string);
var
  F: TFileStream;
  S: string;
begin
  S := Text;
  {$IFDEF WINDOWS}
  S := StringReplace(S, #10, #13#10, [rfReplaceAll]);
  {$ENDIF}
  F := TFileStream.Create(FileName, fmCreate);
  try
    if S <> '' then F.WriteBuffer(S[1], Length(S));
  finally
    F.Free;
  end;
end;

end.
