unit cmdextra;

{ The Multi-Edit menu commands: files, blocks, text formatting, searching,
  tools. Each interactive command is a thin layer over a routine with
  parameters (exported below), which the Lua API also exposes, so a script
  doing the same thing gets the same result.

  Plain LCL/FCL only (TProcess, TRegExpr, FindFirst), so it works the same
  on GTK2 and Windows. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Math, StrUtils, DateUtils, Process, RegExpr, LazUTF8, LazFileUtils,
  SynEditTypes, SynEditKeyCmds, commands, edcore, editorframe, buffers, cmdbrief,
  languages;

type
  TParaMode = (pmReformat, pmJustify, pmUnjustify);

{ text helpers (pure) }
function ConvertCase(const S: string; Mode: Char): string;   // l u p t
function EvalExpr(const S: string): Double;
function FormatNumber(V: Double): string;

{ editing routines; L1..L2 are absolute lines }
procedure IndentLines(L1, L2: Int64; Undent: Boolean);
procedure SortLines(L1, L2: Int64; KeyCol, KeyLen: Integer; Descending, IgnoreCase: Boolean);
procedure ConvertTabsLines(L1, L2: Int64; ToSpaces: Boolean);
procedure CenterLines(L1, L2: Int64; Margin: Integer);
function FormatParagraph(Line: Int64; Mode: TParaMode; Margin: Integer): Int64;
procedure AlignOperator(L1, L2: Int64; const Op: string);
procedure ToggleComment(L1, L2: Int64);
procedure ChangeCaseAtCaret(Mode: Char);
procedure FillBlock(const Pat: string);
procedure FillBlockDown(Up: Boolean);
procedure FillSeries(Start, Step: Int64; Hex: Boolean);
procedure SetHighlight(const Pat: string);

{ tools }
{ runs a shell command in Dir, collecting stdout and stderr; the window
  stays responsive while it runs. AMsg is shown instead of the command. With
  CanStop the user can stop it (MainForm.StopRequested): the tool is killed
  and the result is ToolStopped. }
const
  ToolStopped = -9999;
function RunTool(const Cmd, Dir: string; out Output: string; const AMsg: string = '';
  CanStop: Boolean = False): Integer;
{ a buffer (no file) for tool output, created on first use }
function ToolBuffer(const ATitle: string): TBuffer;
{ replaces a buffer's text and shows it in the active window }
procedure SetBufferText(B: TBuffer; const Text: string);
{ shows "file:line: text" lines (relative to Dir) in a tool buffer that
  next_error / previous_error (Ctrl+N / Ctrl+P) then step through }
procedure ShowResultList(const ATitle, Text, Dir: string);
function RunCompiler(const Cmd, Dir: string): Integer;
function GotoError(Forward: Boolean): Boolean;
function FindInFiles(const Pat, Mask, Dir: string; Recursive: Boolean): Integer;
{ the File Find / File Replace commands without their prompts }
procedure FileFind(const Pat, Mask, Dir: string; Recursive: Boolean);
function FileReplace(const Pat, Repl, Mask, Dir: string; Recursive, Confirm: Boolean): Integer;
function DefaultFindDir: string;
{ a, s, m or d over the numbers in the marked block; the result goes to the scrap }
procedure MathOperation(Op: Char);
{ saves nothing: runs ACmd ($f = the file) in ADir and goes to the first error }
procedure Compile(const ACmd, ADir: string);
{ the command the compile prompt offers: the last one used for the
  buffer's language, else the language's build command, else the last one }
function DefaultCompileCommand: string;
{ the language whose error patterns read the last output (after RunCompiler) }
procedure SetErrorLanguage(const Id: string);

{ recently closed files }
procedure NoteClosedFile(const FileName: string);
function ConfigDir: string;

procedure RevertBuffer(B: TBuffer);

var
  LastCompile: string = '';            // the last compile command
  LastFindMask: string = '*';          // the last File Find file mask
  { the output next_error / previous_error walk: compile, file find, or the
    language servers' problem list (diagnostics.pas) }
  ErrBufId: Integer = -1;
  ErrLine: Int64 = 0;
  ErrDir: string = '';
  ErrLangId: string = '';          // language whose error patterns read the output

implementation

uses
  main, otbdlg, cmdmdi, bookmarks, asciidlg, tagindex, tagfirst, findpane, msgpane, plugins;

{$PUSH}{$WARN SYMBOL_PLATFORM OFF}
const
  { FindFirst's attribute for a symbolic link (FPC marks faSymLink as
    platform-specific) }
  SymLinkAttr = faSymLink;
{$POP}



var
  RecentClosed: TStringList = nil;
  LangCompile: TStringList = nil;  // language id = the last command used for it
  // word completion
  CompActive: Boolean = False;
  CompLine: Int64;
  CompCol: Integer;            // where the prefix starts
  CompPrefix, CompCurrent: string;
  CompSrcLine: Int64;          // where the offered word was found
  CompSrcEnd: Integer;         // byte index after it in that line
  CompSeen: TStringList = nil;

function ConfigDir: string;
begin
  Result := IncludeTrailingPathDelimiter(GetAppConfigDir(False));
  ForceDirectories(Result);
end;

{ ---------------- column helpers (expanded text, one char per column) ---------------- }

function Expanded(N: Int64): string;
begin
  Result := ExpandTabs(LineText(N), TabWidth);
end;

{ chars C1..C2-1 of S, padded with spaces }
function ColGet(const S: string; C1, C2: Integer): string;
begin
  Result := UTF8Copy(S, C1, C2 - C1);
  Result := Result + StringOfChar(' ', (C2 - C1) - UTF8Length(Result));
end;

{ S with columns C1..C2-1 replaced by T }
function ColSet(const S: string; C1, C2: Integer; const T: string): string;
var
  Len: Integer;
  P: string;
begin
  P := S;
  Len := UTF8Length(P);
  if Len < C2 - 1 then P := P + StringOfChar(' ', C2 - 1 - Len);
  Result := UTF8Copy(P, 1, C1 - 1) + T + UTF8Copy(P, C2, MaxInt);
  if C2 - 1 >= Len then Result := TrimRight(Result);
end;

function IsBlank(const S: string): Boolean;
begin
  Result := Trim(S) = '';
end;

function LeadingWS(const S: string): string;
var
  I: Integer;
begin
  I := 1;
  while (I <= Length(S)) and (S[I] in [' ', #9]) do Inc(I);
  Result := Copy(S, 1, I - 1);
end;

{ the marked block as lines plus columns; column blocks give C1..C2 (C2
  exclusive), other blocks the whole line (C1 = 0) }
function GetRegion(out L1, L2: Int64; out C1, C2: Integer): Boolean;
var
  A, B: Int64;
begin
  Result := HasSelection;
  if not Result then Exit;
  SelectionRange(A, C1, B, C2);
  BlockLines(L1, L2);
  if SelectionKind = skColumn then
  begin
    if C2 < C1 then begin A := C1; C1 := C2; C2 := A; end;
  end
  else
  begin
    C1 := 0;
    C2 := 0;
  end;
end;

procedure NeedBlock;
begin
  if not HasSelection then Fail('No block marked.');
end;

procedure NotLarge;
begin
  if CurBuffer.IsLarge then
    Fail('Not available on the whole of a large file; mark a block.');
end;

{ the block's lines, or the whole buffer }
procedure LinesOrAll(out L1, L2: Int64);
begin
  if HasSelection then
    BlockLines(L1, L2)
  else
  begin
    NotLarge;
    L1 := 1;
    L2 := LineCount;
  end;
end;

procedure ReplaceRange(L1, L2: Int64; Lines: TStrings);
var
  Line: Int64;
  Col: Integer;
  Mode: TMarkMode;
begin
  Line := CurLine;
  Col := CurCol;
  Mode := MarkMode;
  ReplaceLines(L1, L2, Lines);
  if Mode = mmNone then MoveTo(Min(Line, LineCount), Col);
end;

{ ---------------- pure text helpers ---------------- }

function ConvertCase(const S: string; Mode: Char): string;
var
  I: Integer;
  Up, Lo: string;
  NewWord: Boolean;
  Ch: string;
begin
  case Mode of
    'l': Result := UTF8LowerCase(S);
    'u': Result := UTF8UpperCase(S);
    'p':
      begin
        Result := '';
        NewWord := True;
        I := 1;
        while I <= Length(S) do
        begin
          Ch := Copy(S, I, CodepointBytes(@S[I]));
          Inc(I, Length(Ch));
          if (Length(Ch) = 1) and not (Ch[1] in ['A'..'Z', 'a'..'z', '0'..'9', '''']) then
          begin
            NewWord := True;
            Result := Result + Ch;
          end
          else
          begin
            if NewWord then Result := Result + UTF8UpperCase(Ch)
            else Result := Result + UTF8LowerCase(Ch);
            NewWord := False;
          end;
        end;
      end;
    't':
      begin
        Result := '';
        I := 1;
        while I <= Length(S) do
        begin
          Ch := Copy(S, I, CodepointBytes(@S[I]));
          Inc(I, Length(Ch));
          Up := UTF8UpperCase(Ch);
          Lo := UTF8LowerCase(Ch);
          if Ch = Up then Result := Result + Lo else Result := Result + Up;
        end;
      end;
  else
    Result := S;
  end;
end;

{ a small calculator: + - * / % ^ ( ), unary minus, decimal, 0x / $ hex }
type
  TExprParser = class
    S: string;
    P: Integer;
    procedure SkipWS;
    function Peek: Char;
    function Expr: Double;
    function Term: Double;
    function Power: Double;
    function Factor: Double;
  end;

procedure TExprParser.SkipWS;
begin
  while (P <= Length(S)) and (S[P] in [' ', #9]) do Inc(P);
end;

function TExprParser.Peek: Char;
begin
  SkipWS;
  if P <= Length(S) then Result := S[P] else Result := #0;
end;

function TExprParser.Expr: Double;
begin
  Result := Term;
  while Peek in ['+', '-'] do
  begin
    Inc(P);
    if S[P - 1] = '+' then Result := Result + Term else Result := Result - Term;
  end;
end;

function TExprParser.Term: Double;
var
  Op: Char;
  R: Double;
begin
  Result := Power;
  while Peek in ['*', '/', '%'] do
  begin
    Op := S[P];
    Inc(P);
    R := Power;
    case Op of
      '*': Result := Result * R;
      '/': if R = 0 then Fail('Division by zero.') else Result := Result / R;
      '%': if R = 0 then Fail('Division by zero.') else Result := FMod(Result, R);
    end;
  end;
end;

function TExprParser.Power: Double;
begin
  Result := Factor;
  if Peek = '^' then
  begin
    Inc(P);
    Result := Math.Power(Result, Self.Power);   // right associative
  end;
end;

function TExprParser.Factor: Double;
var
  Start: Integer;
  T: string;
  V: Int64;
begin
  Result := 0;
  case Peek of
    '-': begin Inc(P); Exit(-Self.Factor); end;
    '+': begin Inc(P); Exit(Self.Factor); end;
    '(':
      begin
        Inc(P);
        Result := Expr;
        if Peek <> ')' then Fail('Missing ")".');
        Inc(P);
        Exit;
      end;
  end;
  Start := P;
  if (P < Length(S)) and (S[P] = '0') and (S[P + 1] in ['x', 'X']) then
  begin
    Inc(P, 2);
    Start := P;
    while (P <= Length(S)) and (S[P] in ['0'..'9', 'a'..'f', 'A'..'F']) do Inc(P);
    if not TryStrToInt64('$' + Copy(S, Start, P - Start), V) then Fail('Bad hex number.');
    Exit(V);
  end;
  if (P <= Length(S)) and (S[P] = '$') then
  begin
    Inc(P);
    Start := P;
    while (P <= Length(S)) and (S[P] in ['0'..'9', 'a'..'f', 'A'..'F']) do Inc(P);
    if not TryStrToInt64('$' + Copy(S, Start, P - Start), V) then Fail('Bad hex number.');
    Exit(V);
  end;
  while (P <= Length(S)) and (S[P] in ['0'..'9', '.']) do Inc(P);
  if (P <= Length(S)) and (S[P] in ['e', 'E']) then
  begin
    Inc(P);
    if (P <= Length(S)) and (S[P] in ['+', '-']) then Inc(P);
    while (P <= Length(S)) and (S[P] in ['0'..'9']) do Inc(P);
  end;
  T := Copy(S, Start, P - Start);
  if (T = '') or not TryStrToFloat(T, Result, DefaultFormatSettings) then
  begin
    // FormatSettings may use a decimal comma; numbers here always use "."
    T := StringReplace(T, '.', DefaultFormatSettings.DecimalSeparator, []);
    if (T = '') or not TryStrToFloat(T, Result) then
      FailFmt('Bad number at position %d.', [Start]);
  end;
end;

function EvalExpr(const S: string): Double;
var
  E: TExprParser;
begin
  E := TExprParser.Create;
  try
    E.S := S;
    E.P := 1;
    Result := E.Expr;
    if E.Peek <> #0 then FailFmt('Unexpected "%s".', [Copy(S, E.P, MaxInt)]);
  finally
    E.Free;
  end;
end;

function FormatNumber(V: Double): string;
var
  FS: TFormatSettings;
begin
  FS := DefaultFormatSettings;
  FS.DecimalSeparator := '.';
  if (Frac(V) = 0) and (Abs(V) < 1e15) then
    Result := IntToStr(Trunc(V))
  else
    Result := FloatToStrF(V, ffGeneral, 15, 0, FS);
end;

{ first number in S: optional sign, digits, optional fraction }
function FirstNumber(const S: string; out V: Double; out P1, P2: Integer): Boolean;
var
  I, J: Integer;
  FS: TFormatSettings;
begin
  Result := False;
  FS := DefaultFormatSettings;
  FS.DecimalSeparator := '.';
  I := 1;
  while I <= Length(S) do
  begin
    if S[I] in ['0'..'9'] then
    begin
      J := I;
      if (I > 1) and (S[I - 1] = '-') then Dec(I);
      while (J <= Length(S)) and (S[J] in ['0'..'9']) do Inc(J);
      if (J < Length(S)) and (S[J] = '.') and (S[J + 1] in ['0'..'9']) then
      begin
        Inc(J);
        while (J <= Length(S)) and (S[J] in ['0'..'9']) do Inc(J);
      end;
      P1 := I;
      P2 := J;
      Exit(TryStrToFloat(Copy(S, I, J - I), V, FS));
    end;
    Inc(I);
  end;
end;

{ ---------------- block operations ---------------- }

procedure IndentLines(L1, L2: Int64; Undent: Boolean);
var
  L: TStringList;
  N: Int64;
  S, Unit_: string;
  I, TW: Integer;
begin
  TW := TabWidth;
  if EditorOptions.TabsToSpaces then Unit_ := StringOfChar(' ', TW) else Unit_ := #9;
  L := TStringList.Create;
  try
    for N := L1 to L2 do
    begin
      S := LineText(N);
      if not Undent then
      begin
        if S <> '' then S := Unit_ + S;
      end
      else if (S <> '') and (S[1] = #9) then
        Delete(S, 1, 1)
      else
      begin
        I := 0;
        while (I < TW) and (I < Length(S)) and (S[I + 1] = ' ') do Inc(I);
        Delete(S, 1, I);
      end;
      L.Add(S);
    end;
    ReplaceRange(L1, L2, L);
  finally
    L.Free;
  end;
end;

{ fill the block with Pat repeated; a line block is filled across its
  widest line (or the right margin when its lines are empty) }
procedure FillBlock(const Pat: string);
var
  L1, L2, N: Int64;
  C1, C2, W: Integer;
  L: TStringList;
  T: string;
begin
  if Pat = '' then Fail('Nothing to fill with.');
  if not GetRegion(L1, L2, C1, C2) then Fail('No block marked.');
  if C1 = 0 then
  begin
    W := 0;
    for N := L1 to L2 do W := Max(W, UTF8Length(Expanded(N)));
    if W = 0 then W := EditorOptions.RightMargin;
    C1 := 1;
    C2 := W + 1;
  end;
  T := '';
  while UTF8Length(T) < C2 - C1 do T := T + Pat;
  T := UTF8Copy(T, 1, C2 - C1);
  L := TStringList.Create;
  try
    for N := L1 to L2 do L.Add(ColSet(Expanded(N), C1, C2, T));
    ReplaceRange(L1, L2, L);
  finally
    L.Free;
  end;
end;

{ copies the top (or, Up, the bottom) line of the block through the block }
procedure FillBlockDown(Up: Boolean);
var
  L1, L2, N, Src: Int64;
  C1, C2: Integer;
  L: TStringList;
  T: string;
begin
  if not GetRegion(L1, L2, C1, C2) then Fail('No block marked.');
  if Up then Src := L2 else Src := L1;
  L := TStringList.Create;
  try
    if C1 = 0 then
    begin
      T := LineText(Src);
      for N := L1 to L2 do L.Add(T);
    end
    else
    begin
      T := ColGet(Expanded(Src), C1, C2);
      for N := L1 to L2 do L.Add(ColSet(Expanded(N), C1, C2, T));
    end;
    ReplaceRange(L1, L2, L);
  finally
    L.Free;
  end;
end;

{ copies the block's top line (column part) or the current line down to
  the following lines, up to the next blank line }
procedure FillParagraphDown;
var
  L1, L2, N, Last: Int64;
  C1, C2: Integer;
  L: TStringList;
  T: string;
begin
  if not GetRegion(L1, L2, C1, C2) then
  begin
    L1 := CurLine;
    C1 := 0;
  end;
  Last := L1;
  while (Last < LineCount) and not IsBlank(LineText(Last + 1)) do Inc(Last);
  if Last = L1 then Fail('No lines below to fill (stops at a blank line).');
  L := TStringList.Create;
  try
    if C1 = 0 then
    begin
      T := LineText(L1);
      for N := L1 to Last do L.Add(T);
    end
    else
    begin
      T := ColGet(Expanded(L1), C1, C2);
      for N := L1 to Last do L.Add(ColSet(Expanded(N), C1, C2, T));
    end;
    ReplaceRange(L1, Last, L);
  finally
    L.Free;
  end;
end;

function SeriesText(V: Int64; Hex: Boolean): string;
begin
  if Hex then Result := IntToHex(V, 1) else Result := IntToStr(V);
end;

{ numbers the block's lines: a column block gets the numbers right-aligned
  in its columns; otherwise a leading number on each line is replaced (or
  one is inserted after the indent) }
procedure FillSeries(Start, Step: Int64; Hex: Boolean);
var
  L1, L2, N, V: Int64;
  C1, C2, P1, P2: Integer;
  L: TStringList;
  S, T, Ind: string;
  D: Double;
begin
  if not GetRegion(L1, L2, C1, C2) then Fail('No block marked.');
  L := TStringList.Create;
  try
    V := Start;
    for N := L1 to L2 do
    begin
      T := SeriesText(V, Hex);
      if C1 > 0 then
      begin
        if UTF8Length(T) < C2 - C1 then T := StringOfChar(' ', C2 - C1 - UTF8Length(T)) + T;
        L.Add(ColSet(Expanded(N), C1, C2, T));
      end
      else
      begin
        S := LineText(N);
        Ind := LeadingWS(S);
        if FirstNumber(S, D, P1, P2) and (P1 = Length(Ind) + 1) then
          L.Add(Copy(S, 1, P1 - 1) + T + Copy(S, P2, MaxInt))
        else
          L.Add(Ind + T + ' ' + Copy(S, Length(Ind) + 1, MaxInt));
      end;
      Inc(V, Step);
    end;
    ReplaceRange(L1, L2, L);
  finally
    L.Free;
  end;
end;

function RegionText(N: Int64; C1, C2: Integer): string;
begin
  if C1 > 0 then Result := ColGet(Expanded(N), C1, C2) else Result := LineText(N);
end;

procedure SeriesDefaults(out Start, Step: Int64);
var
  L1, L2: Int64;
  C1, C2, P1, P2: Integer;
  A, B: Double;
begin
  Start := 1;
  Step := 1;
  if not GetRegion(L1, L2, C1, C2) then Exit;
  if FirstNumber(RegionText(L1, C1, C2), A, P1, P2) then
  begin
    Start := Trunc(A);
    if (L2 > L1) and FirstNumber(RegionText(L1 + 1, C1, C2), B, P1, P2) and
       (Trunc(B) <> Trunc(A)) then
      Step := Trunc(B) - Trunc(A);
  end;
end;

const
  OpChars = [':', '+', '-', '*', '/', '<', '>', '!', '=', '&', '|', '^', '%', '.'];

{ start of Op in S, moved back over operator characters glued to it, so
  aligning "=" lines up ":=" and "+=" by their first character }
function OpStart(const S, Op: string): Integer;
begin
  Result := Pos(Op, S);
  if Result = 0 then Exit;
  while (Result > 1) and (S[Result - 1] in OpChars) do Dec(Result);
end;

procedure AlignOperator(L1, L2: Int64; const Op: string);
var
  N: Int64;
  L: TStringList;
  S: string;
  P, MaxCol, C: Integer;
begin
  if Op = '' then Exit;
  MaxCol := 0;
  for N := L1 to L2 do
  begin
    S := Expanded(N);
    P := OpStart(S, Op);
    if P > 0 then
    begin
      // align on the operator, not on the spaces before it
      C := UTF8Length(TrimRight(Copy(S, 1, P - 1))) + 2;
      MaxCol := Max(MaxCol, C);
    end;
  end;
  if MaxCol = 0 then FailFmt('No "%s" in the block.', [Op]);
  L := TStringList.Create;
  try
    for N := L1 to L2 do
    begin
      S := Expanded(N);
      P := OpStart(S, Op);
      if P > 0 then
      begin
        S := TrimRight(Copy(S, 1, P - 1));
        S := S + StringOfChar(' ', MaxCol - 1 - UTF8Length(S)) +
          Copy(Expanded(N), P, MaxInt);
        L.Add(S);
      end
      else
        L.Add(LineText(N));
    end;
    ReplaceRange(L1, L2, L);
  finally
    L.Free;
  end;
end;

{ the operator to align on: the first of these found in the block }
function GuessOperator(L1, L2: Int64): string;
const
  Ops: array[0..9] of string = (':=', '=>', '==', '!=', '+=', '-=', '<=', '>=', '=', ':');
var
  I: Integer;
  N: Int64;
begin
  for I := Low(Ops) to High(Ops) do
    for N := L1 to L2 do
      if Pos(Ops[I], LineText(N)) > 0 then Exit(Ops[I]);
  Result := '';
end;

{ ---------------- text ---------------- }

procedure SortLines(L1, L2: Int64; KeyCol, KeyLen: Integer; Descending, IgnoreCase: Boolean);
var
  Keys: array of string;
  Idx: array of Integer;
  Src, L: TStringList;
  I, N: Integer;

  function Cmp(A, B: Integer): Integer;
  begin
    if IgnoreCase then
      Result := UTF8CompareText(Keys[A], Keys[B])
    else
      Result := UTF8CompareStr(Keys[A], Keys[B]);
    if Descending then Result := -Result;
    if Result = 0 then Result := A - B;   // stable
  end;

  procedure MergeSort(Lo, Hi: Integer; var Tmp: array of Integer);
  var
    Mid, A, B, K: Integer;
  begin
    if Hi - Lo < 1 then Exit;
    Mid := (Lo + Hi) div 2;
    MergeSort(Lo, Mid, Tmp);
    MergeSort(Mid + 1, Hi, Tmp);
    A := Lo; B := Mid + 1; K := Lo;
    while (A <= Mid) and (B <= Hi) do
    begin
      if Cmp(Idx[A], Idx[B]) <= 0 then begin Tmp[K] := Idx[A]; Inc(A); end
      else begin Tmp[K] := Idx[B]; Inc(B); end;
      Inc(K);
    end;
    while A <= Mid do begin Tmp[K] := Idx[A]; Inc(A); Inc(K); end;
    while B <= Hi do begin Tmp[K] := Idx[B]; Inc(B); Inc(K); end;
    for K := Lo to Hi do Idx[K] := Tmp[K];
  end;

var
  Tmp: array of Integer;
begin
  if L2 <= L1 then Exit;
  N := L2 - L1 + 1;
  Src := TStringList.Create;
  L := TStringList.Create;
  try
    SetLength(Keys, N);
    SetLength(Idx, N);
    SetLength(Tmp, N);
    for I := 0 to N - 1 do
    begin
      Src.Add(LineText(L1 + I));
      if KeyLen > 0 then
        Keys[I] := UTF8Copy(Expanded(L1 + I), Max(1, KeyCol), KeyLen)
      else
        Keys[I] := UTF8Copy(Expanded(L1 + I), Max(1, KeyCol), MaxInt);
      Idx[I] := I;
    end;
    MergeSort(0, N - 1, Tmp);
    for I := 0 to N - 1 do L.Add(Src[Idx[I]]);
    ReplaceRange(L1, L2, L);
  finally
    Src.Free;
    L.Free;
  end;
end;

{ tabs to spaces everywhere; spaces to tabs in the indentation only (so
  text inside strings is never changed) }
procedure ConvertTabsLines(L1, L2: Int64; ToSpaces: Boolean);
var
  N: Int64;
  L: TStringList;
  S, Ind: string;
  W, TW: Integer;
begin
  TW := TabWidth;
  L := TStringList.Create;
  try
    for N := L1 to L2 do
    begin
      S := LineText(N);
      if ToSpaces then
        S := ExpandTabs(S, TW)
      else
      begin
        Ind := ExpandTabs(LeadingWS(S), TW);
        W := Length(Ind);
        S := StringOfChar(#9, W div TW) + StringOfChar(' ', W mod TW) +
          Copy(S, Length(LeadingWS(S)) + 1, MaxInt);
      end;
      L.Add(S);
    end;
    ReplaceRange(L1, L2, L);
  finally
    L.Free;
  end;
end;

procedure CenterLines(L1, L2: Int64; Margin: Integer);
var
  N: Int64;
  L: TStringList;
  S: string;
  Pad: Integer;
begin
  L := TStringList.Create;
  try
    for N := L1 to L2 do
    begin
      S := Trim(ExpandTabs(LineText(N), TabWidth));
      Pad := Max(0, (Margin - UTF8Length(S)) div 2);
      if S = '' then L.Add('') else L.Add(StringOfChar(' ', Pad) + S);
    end;
    ReplaceRange(L1, L2, L);
  finally
    L.Free;
  end;
end;

procedure ParagraphAt(Line: Int64; out P1, P2: Int64);
begin
  P1 := Line;
  P2 := Line;
  while (P1 > 1) and not IsBlank(LineText(P1 - 1)) do Dec(P1);
  while (P2 < LineCount) and not IsBlank(LineText(P2 + 1)) do Inc(P2);
end;

{ reformats (word wraps), justifies or unjustifies the paragraph holding
  Line; returns the first line after it }
function FormatParagraph(Line: Int64; Mode: TParaMode; Margin: Integer): Int64;
var
  P1, P2, N: Int64;
  Words, Outp, Cur: TStringList;
  Ind1, Ind2, S, W: string;
  I, Width, Gaps, J: Integer;

  procedure SplitWords(const T: string);
  var
    K, St: Integer;
  begin
    K := 1;
    while K <= Length(T) do
    begin
      while (K <= Length(T)) and (T[K] in [' ', #9]) do Inc(K);
      St := K;
      while (K <= Length(T)) and not (T[K] in [' ', #9]) do Inc(K);
      if K > St then Words.Add(Copy(T, St, K - St));
    end;
  end;

  function JoinLine(Ind: string; L: TStringList; Justify: Boolean): string;
  var
    K, Spaces, Each, Left: Integer;
  begin
    Result := Ind;
    if L.Count = 0 then Exit;
    Spaces := 0;
    if Justify and (L.Count > 1) then
    begin
      Spaces := Margin - UTF8Length(ExpandTabs(Ind, TabWidth));
      for K := 0 to L.Count - 1 do Dec(Spaces, UTF8Length(L[K]));
    end;
    for K := 0 to L.Count - 1 do
    begin
      if K > 0 then
      begin
        if Justify and (L.Count > 1) and (Spaces > L.Count - 1) then
        begin
          Each := Spaces div (L.Count - 1);
          Left := Spaces mod (L.Count - 1);
          if K <= Left then Inc(Each);
          Result := Result + StringOfChar(' ', Each);
        end
        else
          Result := Result + ' ';
      end;
      Result := Result + L[K];
    end;
  end;

begin
  if IsBlank(LineText(Line)) then
  begin
    // on a blank line: work on the next paragraph
    N := Line;
    while (N < LineCount) and IsBlank(LineText(N)) do Inc(N);
    if IsBlank(LineText(N)) then Exit(Line + 1);
    Line := N;
  end;
  ParagraphAt(Line, P1, P2);
  Words := TStringList.Create;
  Outp := TStringList.Create;
  Cur := TStringList.Create;
  try
    Ind1 := LeadingWS(LineText(P1));
    if P2 > P1 then Ind2 := LeadingWS(LineText(P1 + 1)) else Ind2 := Ind1;
    if Mode = pmUnjustify then
    begin
      // collapse runs of spaces between words, keep the line breaks
      for N := P1 to P2 do
      begin
        Words.Clear;
        S := LineText(N);
        SplitWords(S);
        W := '';
        for I := 0 to Words.Count - 1 do
        begin
          if I > 0 then W := W + ' ';
          W := W + Words[I];
        end;
        Outp.Add(LeadingWS(S) + W);
      end;
    end
    else
    begin
      for N := P1 to P2 do SplitWords(LineText(N));
      Width := UTF8Length(ExpandTabs(Ind1, TabWidth));
      for I := 0 to Words.Count - 1 do
      begin
        W := Words[I];
        if (Cur.Count > 0) and (Width + 1 + UTF8Length(W) > Margin) then
        begin
          if Outp.Count = 0 then S := Ind1 else S := Ind2;
          Outp.Add(JoinLine(S, Cur, Mode = pmJustify));
          Cur.Clear;
          Width := UTF8Length(ExpandTabs(Ind2, TabWidth));
        end;
        if Cur.Count > 0 then Inc(Width);
        Cur.Add(W);
        Inc(Width, UTF8Length(W));
      end;
      if Outp.Count = 0 then S := Ind1 else S := Ind2;
      if Cur.Count > 0 then Outp.Add(JoinLine(S, Cur, False));
    end;
    // only touch the buffer when something changes
    Gaps := 0;
    if Outp.Count = P2 - P1 + 1 then
      for J := 0 to Outp.Count - 1 do
        if Outp[J] <> LineText(P1 + J) then Inc(Gaps);
    if (Outp.Count <> P2 - P1 + 1) or (Gaps > 0) then
      ReplaceLines(P1, P2, Outp);
    Result := P1 + Outp.Count;
  finally
    Words.Free;
    Outp.Free;
    Cur.Free;
  end;
end;

function CommentPrefix: string;
var
  E: string;
  Lg: TLanguage;
begin
  // the buffer's language says; the table below is for files without one
  Lg := CurBuffer.Language;
  if (Lg <> nil) and (Lg.LineComment <> '') then Exit(Lg.LineComment);
  E := LowerCase(ExtractFileExt(CurBuffer.FileName));
  case E of
    '.pas', '.pp', '.inc', '.lpr', '.dpr', '.c', '.h', '.cpp', '.hpp', '.cc', '.cs',
    '.java', '.js', '.ts', '.go', '.rs', '.swift', '.kt', '.php', '.scala', '.dart':
      Result := '//';
    '.lua', '.sql', '.ada', '.adb', '.ads', '.hs', '.elm':
      Result := '--';
    '.bat', '.cmd':
      Result := 'REM ';
    '.ini', '.asm', '.s', '.lisp', '.el', '.clj', '.scm':
      Result := ';';
    '.vb', '.bas', '.vbs':
      Result := '''';
    '.tex', '.m', '.erl':
      Result := '%';
  else
    Result := '#';
  end;
end;

{ comments the lines out with the file type's line comment, or, when every
  non-blank line already is, removes the comments }
procedure ToggleComment(L1, L2: Int64);
var
  N: Int64;
  L: TStringList;
  S, Ind, C: string;
  All: Boolean;
begin
  C := CommentPrefix;
  All := True;
  for N := L1 to L2 do
  begin
    S := TrimLeft(LineText(N));
    if (S <> '') and not AnsiStartsStr(TrimRight(C), S) then All := False;
  end;
  L := TStringList.Create;
  try
    for N := L1 to L2 do
    begin
      S := LineText(N);
      Ind := LeadingWS(S);
      if IsBlank(S) then
        L.Add(S)
      else if All then
      begin
        S := Copy(S, Length(Ind) + 1, MaxInt);
        if AnsiStartsStr(C, S) then Delete(S, 1, Length(C))
        else Delete(S, 1, Length(TrimRight(C)));
        if (C <> 'REM ') and (S <> '') and (S[1] = ' ') then Delete(S, 1, 1);
        L.Add(Ind + S);
      end
      else if C = 'REM ' then
        L.Add(Ind + C + Copy(S, Length(Ind) + 1, MaxInt))
      else
        L.Add(Ind + C + ' ' + Copy(S, Length(Ind) + 1, MaxInt));
    end;
    ReplaceRange(L1, L2, L);
  finally
    L.Free;
  end;
end;

procedure ChangeCaseAtCaret(Mode: Char);
var
  L1, L2, N: Int64;
  C1, C2, P, Q: Integer;
  L: TStringList;
  S: string;
  A1, A2: Int64;
  B1, B2: Integer;
begin
  L := TStringList.Create;
  try
    if HasSelection then
    begin
      if SelectionKind = skColumn then
      begin
        GetRegion(L1, L2, C1, C2);
        for N := L1 to L2 do
        begin
          S := Expanded(N);
          L.Add(ColSet(S, C1, C2, ConvertCase(ColGet(S, C1, C2), Mode)));
        end;
        ReplaceRange(L1, L2, L);
      end
      else
      begin
        SelectionRange(A1, B1, A2, B2);
        if SelectionKind = skLine then
        begin
          BlockLines(L1, L2);
          for N := L1 to L2 do L.Add(ConvertCase(LineText(N), Mode));
          ReplaceRange(L1, L2, L);
        end
        else
        begin
          S := GetText(A1, B1, A2, B2);
          N := CurLine;
          P := CurCol;
          DeleteText(A1, B1, A2, B2);
          InsertTextAt(A1, B1, ConvertCase(S, Mode));
          MoveTo(N, P);
        end;
      end;
    end
    else
    begin
      // the word at (or just before) the cursor
      S := CurLineText;
      P := PhysToByte(S, CurCol);
      if (P > Length(S)) or not (S[P] in ['A'..'Z', 'a'..'z', '0'..'9', '_', #128..#255]) then
        Dec(P);
      if (P < 1) or (P > Length(S)) or
         not (S[P] in ['A'..'Z', 'a'..'z', '0'..'9', '_', #128..#255]) then
        Fail('No word at the cursor.');
      Q := P;
      while (P > 1) and (S[P - 1] in ['A'..'Z', 'a'..'z', '0'..'9', '_', #128..#255]) do Dec(P);
      while (Q < Length(S)) and (S[Q + 1] in ['A'..'Z', 'a'..'z', '0'..'9', '_', #128..#255]) do Inc(Q);
      S := Copy(S, 1, P - 1) + ConvertCase(Copy(S, P, Q - P + 1), Mode) + Copy(S, Q + 1, MaxInt);
      N := CurLine;
      C1 := CurCol;
      SetLineText(N, S);
      MoveTo(N, C1);
    end;
  finally
    L.Free;
  end;
end;

procedure SetHighlight(const Pat: string);
var
  O: TSynSearchOptions;
begin
  O := [];
  if SearchCase then Include(O, ssoMatchCase);
  if SearchRegex then Include(O, ssoRegExpr);
  if SearchWord then Include(O, ssoWholeWord);
  EditorOptions.Highlight := Pat;
  EditorOptions.HighlightOptions := O;
  MainForm.ApplyOptionsAll;
end;

{ ---------------- buffers holding tool output ---------------- }

function ToolBuffer(const ATitle: string): TBuffer;
var
  I: Integer;
begin
  for I := 0 to MainForm.Buffers.Count - 1 do
    if (MainForm.Buffers[I].FileName = '') and (MainForm.Buffers[I].Title = ATitle) then
      Exit(MainForm.Buffers[I]);
  Result := MainForm.NewBuffer;
  Result.Title := ATitle;
end;

{ replaces a (non-large) buffer's whole text; shows it in the active window }
procedure SetBufferText(B: TBuffer; const Text: string);
var
  N: Integer;
begin
  MainForm.ShowBufferInActive(B);
  SetMark(mmNone);
  N := Ed.Lines.Count;
  if N = 0 then
    InsertText(Text)   // handles SynEdit's extra line in an empty buffer
  else
    Ed.TextBetweenPoints[Point(1, 1), Point(Length(Ed.Lines[N - 1]) + 1, N)] := Text;
  B.Modified := False;
  MoveTo(1, 1);
end;

procedure RevertBuffer(B: TBuffer);
var
  T: string;
  Was: TBuffer;
begin
  if B.FileName = '' then Fail('The buffer has no file to revert to.');
  if not FileExists(B.FileName) then Fail('The file does not exist on disk.');
  if B.IsLarge then Fail('A large file is always read from disk; nothing to revert.');
  T := ReadFileText(B.FileName);
  if (T <> '') and (T[Length(T)] = #10) then SetLength(T, Length(T) - 1);
  Was := CurBuffer;
  SetBufferText(B, T);
  B.NoteDiskStamp;
  if Was <> B then MainForm.ShowBufferInActive(Was);
end;

{ ---------------- compiler and error list ---------------- }

function RunTool(const Cmd, Dir: string; out Output: string; const AMsg: string;
  CanStop: Boolean): Integer;
var
  P: TProcess;
  Outp: TStringStream;
  Buf: array[0..4095] of Byte;
  N: Integer;
begin
  P := TProcess.Create(nil);
  Outp := TStringStream.Create('');
  try
    P.CurrentDirectory := Dir;
    {$IFDEF WINDOWS}
    P.Executable := GetEnvironmentVariable('COMSPEC');
    if P.Executable = '' then P.Executable := 'cmd.exe';
    P.Parameters.Add('/c');
    P.Parameters.Add(Cmd);
    P.ShowWindow := swoHIDE;
    {$ELSE}
    P.Executable := '/bin/sh';
    P.Parameters.Add('-c');
    P.Parameters.Add(Cmd);
    {$ENDIF}
    P.Options := [poUsePipes, poStderrToOutPut, poNoConsole];
    if AMsg <> '' then Msg(AMsg) else Msg('Running: ' + Cmd);
    P.Execute;
    while P.Running or (P.Output.NumBytesAvailable > 0) do
    begin
      if CanStop and MainForm.StopRequested then
      begin
        P.Terminate(1);
        P.WaitOnExit;
        Output := NormNL(Outp.DataString);
        Exit(ToolStopped);
      end;
      if P.Output.NumBytesAvailable > 0 then
      begin
        N := P.Output.Read(Buf, SizeOf(Buf));
        if N > 0 then Outp.WriteBuffer(Buf, N);
      end
      else
      begin
        MainForm.PumpMessages;
        Sleep(10);
      end;
    end;
    repeat
      N := P.Output.Read(Buf, SizeOf(Buf));
      if N > 0 then Outp.WriteBuffer(Buf, N);
    until N <= 0;
    Result := P.ExitCode;
    Output := NormNL(Outp.DataString);
  finally
    Outp.Free;
    P.Free;
  end;
end;

procedure ShowResultList(const ATitle, Text, Dir: string);
var
  B: TBuffer;
begin
  B := ToolBuffer(ATitle);
  SetBufferText(B, Text);
  ErrBufId := B.Id;
  ErrLine := 1;
  ErrDir := ExcludeTrailingPathDelimiter(Dir);
  ErrLangId := '';
end;

function RunCompiler(const Cmd, Dir: string): Integer;
var
  T: string;
  B: TBuffer;
begin
  Result := RunTool(Cmd, Dir, T);
  T := '$ ' + Cmd + #10 + T + Format('[exit code %d]', [Result]);
  B := ToolBuffer('*compile*');
  SetBufferText(B, T);
  ErrBufId := B.Id;
  ErrLine := 1;
  ErrDir := Dir;
  ErrLangId := '';
end;

var
  ErrRE: array[0..3] of TRegExpr;

{ file, line and column from a compiler/grep message line }
function ParseErrorLine(const S: string; out FN: string; out Line, Col: Integer): Boolean;
var
  I: Integer;
  F: string;
  Lg: TLanguage;
  R: TRegExpr;
begin
  Result := False;
  // the language's own patterns first
  Lg := FindLanguage(ErrLangId);
  if Lg <> nil then
    for I := 0 to Lg.ErrorPatterns.Count - 1 do
    begin
      R := TRegExpr.Create(Lg.ErrorPatterns[I]);
      try
        if R.Exec(S) and (R.SubExprMatchCount >= 2) then
        begin
          F := Trim(R.Match[1]);
          if not FilenameIsAbsolute(F) and (ErrDir <> '') then
            F := IncludeTrailingPathDelimiter(ErrDir) + F;
          if FileExists(F) then
          begin
            FN := ExpandFileName(F);
            Line := StrToIntDef(R.Match[2], 1);
            Col := 1;
            if R.SubExprMatchCount >= 3 then Col := StrToIntDef(R.Match[3], 1);
            Exit(True);
          end;
        end;
      finally
        R.Free;
      end;
    end;
  if ErrRE[0] = nil then
  begin
    // gcc / grep:  file:12:5: msg   file:12: msg
    ErrRE[0] := TRegExpr.Create('^(.+?):(\d+):(\d+)');
    ErrRE[1] := TRegExpr.Create('^(.+?):(\d+)[: ]');
    // FPC / Delphi:  file.pas(12,5) Error: msg
    ErrRE[2] := TRegExpr.Create('^(.+?)\((\d+),(\d+)\)');
    // MSVC:  file.c(12): error
    ErrRE[3] := TRegExpr.Create('^(.+?)\((\d+)\)');
  end;
  for I := 0 to High(ErrRE) do
    if ErrRE[I].Exec(S) then
    begin
      F := Trim(ErrRE[I].Match[1]);
      // Windows drive letters ("C:\x.c:3:") are matched whole by the lazy group
      if not FilenameIsAbsolute(F) and (ErrDir <> '') then
        F := IncludeTrailingPathDelimiter(ErrDir) + F;
      if not FileExists(F) then Continue;
      FN := ExpandFileName(F);
      Line := StrToIntDef(ErrRE[I].Match[2], 1);
      if (I in [0, 2]) then Col := StrToIntDef(ErrRE[I].Match[3], 1) else Col := 1;
      Exit(True);
    end;
end;

function GotoError(Forward: Boolean): Boolean;
var
  B, T: TBuffer;
  N: Int64;
  FN: string;
  Line, Col: Integer;
begin
  Result := False;
  B := MainForm.Buffers.FindById(ErrBufId);
  if B = nil then Fail('No compiler or find output.');
  N := ErrLine;
  while True do
  begin
    if Forward then Inc(N) else Dec(N);
    if (N < 1) or (N > B.TotalLines) then Break;
    if ParseErrorLine(B.LineText(N), FN, Line, Col) then
    begin
      ErrLine := N;
      T := MainForm.OpenBuffer(FN);
      MainForm.ShowBufferInActive(T);
      MoveTo(Line, Col);
      Msg(Trim(B.LineText(N)));
      Exit(True);
    end;
  end;
  if Forward then Msg('No more errors.') else Msg('No previous errors.');
end;

{ ---------------- find in files ---------------- }

function MatchesMask(const Name, Masks: string): Boolean;
var
  L: TStringList;
  I: Integer;
begin
  L := TStringList.Create;
  try
    L.Delimiter := ';';
    L.StrictDelimiter := True;
    L.DelimitedText := Masks;
    for I := 0 to L.Count - 1 do
      if IsWild(Name, Trim(L[I]), {$IFDEF WINDOWS}True{$ELSE}False{$ENDIF}) then
        Exit(True);
    Result := False;
  finally
    L.Free;
  end;
end;

{ FN is under Dir (in Dir itself, unless Recursive) and matches Mask }
function InSearch(const FN, Dir, Mask: string; Recursive: Boolean): Boolean;
var
  D, Rel: string;
begin
  D := IncludeTrailingPathDelimiter(Dir);
  Result := (Length(FN) > Length(D)) and SameFileName(Copy(FN, 1, Length(D)), D);
  if not Result then Exit;
  Rel := Copy(FN, Length(D) + 1, MaxInt);
  // hidden directories are not searched
  Result := (Rel[1] <> '.') and (Pos(PathDelim + '.', Rel) = 0) and
    (Recursive or (Pos(PathDelim, Rel) = 0)) and
    MatchesMask(ExtractFileName(FN), Mask);
end;

function LooksBinary(const S: string): Boolean;
begin
  Result := Pos(#0, Copy(S, 1, 8192)) > 0;
end;

function FindInFiles(const Pat, Mask, Dir: string; Recursive: Boolean): Integer;
var
  Outp, Defs, DefAt: TStringList;   // DefAt: file#line of each definition
  RE: TRegExpr;
  LPat: string;
  DefHits, TextHits: TFindHits;     // for the Find tab

  procedure AddHit(var A: TFindHits; const FN: string; Line, ByteCol: Integer;
    const Text: string; IsDef: Boolean);
  begin
    SetLength(A, Length(A) + 1);
    A[High(A)].FileName := FN;
    A[High(A)].Line := Line;
    A[High(A)].ByteCol := ByteCol;
    A[High(A)].Text := Text;
    A[High(A)].IsDef := IsDef;
  end;

  { the definitions tags know in the search, first in the output }
  procedure AddDefinitions;
  var
    A: TTagEntries;
    Done, Lines: TStringList;
    L: TLineArray;
    I, J: Integer;
    FN: string;
  begin
    A := TagDefinitions(Pat, IncludeTrailingPathDelimiter(Dir));
    if Length(A) = 0 then Exit;
    Done := TStringList.Create;
    Lines := TStringList.Create;
    try
      for I := 0 to High(A) do
      begin
        FN := A[I].FileName;
        if (Done.IndexOf(FN) >= 0) or not InSearch(FN, Dir, Mask, Recursive) or
          not FileExists(FN) or (FileSizeUtf8(FN) > 64 * 1024 * 1024) then Continue;
        Done.Add(FN);
        try
          Lines.Text := ReadFileText(FN);
        except
          Continue;
        end;
        L := DefinitionLines(A, FN, Lines);
        for J := 0 to High(L) do
        begin
          Defs.Add(Format('%s:%d: %s   [definition]', [ExtractRelativePath(
            IncludeTrailingPathDelimiter(Dir), FN), L[J], Lines[L[J] - 1]]));
          AddHit(DefHits, FN, L[J], Max(1, Pos(TagTail(A[I].Name), Lines[L[J] - 1])),
            Lines[L[J] - 1], True);
          DefAt.Add(FN + '#' + IntToStr(L[J]));
        end;
      end;
    finally
      Done.Free;
      Lines.Free;
    end;
  end;

  procedure ScanFile(const FN: string);
  var
    Lines: TStringList;
    I: Integer;
    S, Hit: string;
    Found: Boolean;
    At: Integer;
  begin
    if FileSizeUtf8(FN) > 64 * 1024 * 1024 then Exit;
    try
      S := ReadFileText(FN);
    except
      Exit;
    end;
    if LooksBinary(S) then Exit;
    Lines := TStringList.Create;
    try
      Lines.Text := S;
      for I := 0 to Lines.Count - 1 do
      begin
        Hit := Lines[I];
        At := 0;
        if RE <> nil then
        begin
          Found := RE.Exec(Hit);
          if Found then At := RE.MatchPos[0];
        end
        else if SearchCase then At := Pos(Pat, Hit)
        else At := Pos(LPat, UTF8LowerCase(Hit));
        if RE = nil then Found := At > 0;
        // a definition is listed already, first
        if Found and (DefAt.Count > 0) and (DefAt.IndexOf(FN + '#' + IntToStr(I + 1)) >= 0) then
          Continue;
        if Found then
        begin
          Outp.Add(Format('%s:%d: %s', [ExtractRelativePath(
            IncludeTrailingPathDelimiter(Dir), FN), I + 1, Hit]));
          AddHit(TextHits, FN, I + 1, Max(1, At), Hit, False);
          Inc(Result);
        end;
      end;
    finally
      Lines.Free;
    end;
  end;

  procedure Walk(const D: string);
  var
    SR: TSearchRec;
  begin
    if FindFirst(IncludeTrailingPathDelimiter(D) + AllFilesMask, faAnyFile, SR) = 0 then
    try
      repeat
        if (SR.Name = '.') or (SR.Name = '..') then Continue;
        if (SR.Attr and faDirectory) <> 0 then
        begin
          if Recursive and (SR.Name[1] <> '.') and ((SR.Attr and SymLinkAttr) = 0) then
            Walk(IncludeTrailingPathDelimiter(D) + SR.Name);
        end
        else if MatchesMask(SR.Name, Mask) then
          ScanFile(IncludeTrailingPathDelimiter(D) + SR.Name);
      until FindNext(SR) <> 0;
    finally
      FindClose(SR);
    end;
  end;

var
  B, Was: TBuffer;
  I: Integer;
  FS: TFindSet;
begin
  Result := 0;
  RE := nil;
  DefHits := nil;
  TextHits := nil;
  Outp := TStringList.Create;
  Defs := TStringList.Create;
  DefAt := TStringList.Create;
  try
    if SearchRegex then
    begin
      RE := TRegExpr.Create(Pat);
      RE.ModifierI := not SearchCase;
    end;
    LPat := UTF8LowerCase(Pat);
    Msg('Searching files...');
    MainForm.PumpMessages;
    AddDefinitions;
    DefAt.Sorted := True;
    Walk(ExcludeTrailingPathDelimiter(Dir));
    Inc(Result, Defs.Count);
    for I := Defs.Count - 1 downto 0 do Outp.Insert(0, Defs[I]);
    if Defs.Count > 0 then
      Outp.Insert(0, Format('Find "%s" in %s (%s): %d found, the %d definition(s) first',
        [Pat, Dir, Mask, Result, Defs.Count]))
    else
      Outp.Insert(0, Format('Find "%s" in %s (%s): %d found', [Pat, Dir, Mask, Result]));
    Was := nil;
    if MainForm.ActiveFrame <> nil then Was := CurBuffer;
    B := ToolBuffer('*find*');
    SetBufferText(B, TrimRight(Outp.Text));
    // the Find tab shows the results: the editor stays on the file it was on
    // (the *find* buffer is still what Ctrl+N / Ctrl+P step through)
    if (MessagePane <> nil) and (Was <> nil) and (Was <> B) then
      MainForm.ShowBufferInActive(Was);
    ErrBufId := B.Id;
    ErrLine := 1;
    ErrDir := ExcludeTrailingPathDelimiter(Dir);
    // a page on the message pane's Find tab
    if MessagePane <> nil then
    begin
      FS := TFindSet.Create;
      FS.Pattern := Pat;
      FS.Mask := Mask;
      FS.Dir := ExcludeTrailingPathDelimiter(Dir);
      FS.Regex := SearchRegex;
      FS.MatchCase := SearchCase;
      FS.Recursive := Recursive;
      FS.Hits := Concat(DefHits, TextHits);
      MessagePane.AddFindSet(FS);
    end;
  finally
    RE.Free;
    Outp.Free;
    Defs.Free;
    DefAt.Free;
  end;
end;

{ ---------------- recently closed ---------------- }

function RecentFile: string;
begin
  Result := ConfigDir + 'recent.txt';
end;

procedure LoadRecent;
begin
  if RecentClosed <> nil then Exit;
  RecentClosed := TStringList.Create;
  try
    if FileExists(RecentFile) then RecentClosed.LoadFromFile(RecentFile);
  except
    RecentClosed.Clear;
  end;
end;

procedure NoteClosedFile(const FileName: string);
var
  I: Integer;
begin
  if FileName = '' then Exit;
  LoadRecent;
  I := RecentClosed.IndexOf(FileName);
  if I >= 0 then RecentClosed.Delete(I);
  RecentClosed.Insert(0, FileName);
  while RecentClosed.Count > 30 do RecentClosed.Delete(RecentClosed.Count - 1);
  try
    RecentClosed.SaveToFile(RecentFile);
  except
    // no writable config directory: keep the list for this session
  end;
end;

{ ================ commands ================ }

function AskFileName(const ATitle, AStart: string; Save: Boolean; out FN: string): Boolean;
begin
  Result := MainForm.FileDialog(Save, False, ATitle, AStart, FN);
  if not Result then Msg('');
end;

procedure CmdNewFile;
begin
  MainForm.OpenInWindow(MainForm.NewBuffer);
  Msg('New buffer.');
end;

{ the file name under the cursor: a run of path characters; "name:12"
  or "name(12)" also gives a line }
procedure CmdOpenFileUnderCursor;
var
  S, Name, Dir, Cand: string;
  P, Q, Line: Integer;
  B: TBuffer;
const
  PathChars = ['A'..'Z', 'a'..'z', '0'..'9', '_', '-', '.', '/', '\', '~', ':', '+', '@', '%', #128..#255];
begin
  S := CurLineText;
  P := Min(PhysToByte(S, CurCol), Length(S));
  if (P < 1) or not (S[P] in PathChars) then Fail('No file name at the cursor.');
  Q := P;
  while (P > 1) and (S[P - 1] in PathChars) do Dec(P);
  while (Q < Length(S)) and (S[Q + 1] in PathChars) do Inc(Q);
  Name := Copy(S, P, Q - P + 1);
  Line := 0;
  // trailing :line or (line)
  if (Q < Length(S)) and (S[Q + 1] = '(') then
    Line := StrToIntDef(Copy(S, Q + 2, PosEx(')', S, Q + 2) - Q - 2), 0);
  if (Pos(':', Name) > 2) and TryStrToInt(Copy(Name, RPos(':', Name) + 1, MaxInt), P) then
  begin
    Line := P;
    Name := Copy(Name, 1, RPos(':', Name) - 1);
    if (Pos(':', Name) > 2) and TryStrToInt(Copy(Name, RPos(':', Name) + 1, MaxInt), P) then
    begin
      Line := P;
      Name := Copy(Name, 1, RPos(':', Name) - 1);
    end;
  end;
  Name := TrimRight(ExpandHome(Name));
  while (Name <> '') and (Name[Length(Name)] in ['.', ':', ',']) do SetLength(Name, Length(Name) - 1);
  Dir := ExtractFilePath(CurBuffer.FileName);
  if FilenameIsAbsolute(Name) then Cand := Name
  else if Dir <> '' then Cand := Dir + Name
  else Cand := Name;
  if not FileExists(Cand) and FileExists(Name) then Cand := Name;
  if not FileExists(Cand) then FailFmt('File not found: %s', [Name]);
  B := MainForm.OpenBuffer(Cand);
  MainForm.ShowBufferInActive(B);
  if Line > 0 then MoveTo(Line, 1);
  Msg(B.FileName);
end;

procedure CmdRevert;
var
  B: TBuffer;
begin
  B := CurBuffer;
  if B.Modified and (AskChoice('Discard changes and reload from disk [yn]? ', 'yn',
    'Revert to Saved', 'Discard the changes to ' + ExtractFileName(B.DisplayName) +
    ' and reload it from disk?', ['y=&Revert']) <> 'y') then
  begin
    Msg('');
    Exit;
  end;
  RevertBuffer(B);
  Msg('Reverted to ' + B.FileName);
end;

procedure CmdRecentlyClosed;
var
  R: Integer;
  B: TBuffer;
begin
  LoadRecent;
  if RecentClosed.Count = 0 then
  begin
    Msg('No recently closed files.');
    Exit;
  end;
  R := MainForm.Choose('Recently Closed', RecentClosed, 0);
  if R < 0 then Exit;
  B := MainForm.OpenBuffer(RecentClosed[R]);
  MainForm.ShowBufferInActive(B);
  Msg(B.FileName);
end;

procedure CmdSaveAs;
var
  FN: string;
begin
  if not AskFileName('Save As', CurBuffer.FileName, True, FN) then Exit;
  SaveBufferAs(CurBuffer, FN);
  Msg('Written: ' + FN);
end;

procedure CmdSaveCopyAs;
var
  FN, T: string;
  N: Int64;
  L: TStringList;
begin
  if CurBuffer.IsLarge then Fail('Use Save As for a large file.');
  if not AskFileName('Save Copy As', CurBuffer.FileName, True, FN) then Exit;
  L := TStringList.Create;
  try
    for N := 1 to LineCount do L.Add(LineText(N));
    T := L.Text;
  finally
    L.Free;
  end;
  WriteFileText(FN, T);
  Msg('Copy written: ' + FN);
end;

procedure CmdSaveAll;
var
  I, N: Integer;
  B: TBuffer;
begin
  N := 0;
  for I := 0 to MainForm.Buffers.Count - 1 do
  begin
    B := MainForm.Buffers[I];
    if B.Modified and ((B.FileName <> '') or (B.Title = '')) then
    begin
      if not SaveBuffer(B) then Exit;
      Inc(N);
    end;
  end;
  if N = 1 then Msg('1 buffer written.') else Msg(Format('%d buffers written.', [N]));
end;

procedure CmdWriteBlock;
var
  FN, T: string;
  K: TScrapKind;
begin
  NeedBlock;
  if not AskFileName('Save Block to Disk', '', True, FN) then Exit;
  GetSelection(T, K);
  WriteFileText(FN, T);
  SetMark(mmNone);
  Msg('Block written to ' + FN);
end;

procedure CmdCloseAll;
var
  Closed: Boolean;
  N: Integer;
begin
  N := 0;
  while (MainForm.Buffers.Count > 1) or (CurBuffer.FileName <> '') or CurBuffer.Modified do
  begin
    ConfirmAndClose(CurBuffer, Closed);
    if not Closed then Exit;
    Inc(N);
    if N > 10000 then Break;
  end;
  Msg('All buffers closed.');
end;

{ ---- scrap ---- }

procedure AppendToScrap(Cut: Boolean);
var
  T: string;
  K: TScrapKind;
begin
  if HasSelection then
  begin
    GetSelection(T, K);
    if Cut then DeleteSelection else SetMark(mmNone);
  end
  else
  begin
    if not HasLine(CurLine) then Fail('Nothing to append.');
    T := CurLineText + #10;
    K := skLine;
    if Cut then EdCommand(ecDeleteLine);
  end;
  if ScrapValid then
  begin
    if K <> ScrapKind then K := skStream;
    SetScrap(ScrapText + T, K);
  end
  else
    SetScrap(T, K);
  if Cut then Msg('Cut and appended to scrap.') else Msg('Appended to scrap.');
end;

procedure CmdAppend;
begin
  AppendToScrap(False);
end;

procedure CmdCutAppend;
begin
  AppendToScrap(True);
end;

{ Brief's paste special: the operating-system clipboard, if it holds text }
procedure CmdPasteSpecial;
var
  T: string;
begin
  T := MainForm.ClipboardText;
  if T = '' then Fail('No text on the clipboard.');
  if ShiftSelecting and HasSelection then DeleteSelection;
  PasteScrapText(T, skStream);
  Msg('Clipboard inserted.');
end;

{ the scrap or the clipboard, as stream, lines or column }
procedure CmdPasteAs;
var
  Items: TStringList;
  R: Integer;
  T: string;
begin
  Items := TStringList.Create;
  try
    Items.Add('Scrap as stream (at the cursor)');
    Items.Add('Scrap as lines (above this line)');
    Items.Add('Scrap as column (rectangle at the cursor)');
    Items.Add('System clipboard as stream');
    Items.Add('System clipboard as lines');
    Items.Add('System clipboard as column');
    R := MainForm.Choose('Paste As', Items, 0);
  finally
    Items.Free;
  end;
  if R < 0 then Exit;
  if R < 3 then
  begin
    if not ScrapValid then Fail('Scrap is empty.');
    T := ScrapText;
  end
  else
  begin
    T := MainForm.ClipboardText;
    if T = '' then Fail('Clipboard is empty.');
  end;
  if (R mod 3 = 1) and (T <> '') and (T[Length(T)] <> #10) then T := T + #10;
  PasteScrapText(T, TScrapKind(R mod 3));
  Msg('Inserted.');
end;

procedure CmdShowScrap;
var
  L: TStringList;
begin
  if not ScrapValid then
  begin
    Msg('Scrap is empty.');
    Exit;
  end;
  L := TStringList.Create;
  try
    L.Text := ScrapText;
    // Enter pastes it, Esc just closes
    if MainForm.Choose(Format('Scrap (%s, %d lines) - Enter inserts it',
      [ScrapKindName(ScrapKind), L.Count]), L, 0) >= 0 then
      PasteScrap;
  finally
    L.Free;
  end;
end;

{ ---- block operations ---- }

procedure CmdIndentBlock;
var
  L1, L2: Int64;
begin
  BlockLines(L1, L2);
  IndentLines(L1, L2, False);
end;

procedure CmdUndentBlock;
var
  L1, L2: Int64;
begin
  BlockLines(L1, L2);
  IndentLines(L1, L2, True);
end;

procedure CmdDeleteBlock;
begin
  NeedBlock;
  DeleteSelection;
  Msg('Block deleted.');
end;

procedure CmdClearBlock;
var
  L1, L2, N: Int64;
  C1, C2: Integer;
  L: TStringList;
begin
  if not GetRegion(L1, L2, C1, C2) then Fail('No block marked.');
  L := TStringList.Create;
  try
    for N := L1 to L2 do
      if C1 > 0 then L.Add(ColSet(Expanded(N), C1, C2, StringOfChar(' ', C2 - C1)))
      else L.Add('');
    ReplaceRange(L1, L2, L);
  finally
    L.Free;
  end;
  Msg('Block cleared.');
end;

procedure CmdFillBlock;
var
  S: string;
begin
  NeedBlock;
  if not AskText('Fill Block', 'Fill &with:', 'Fill with: ', '', S, 'fill') or (S = '') then
  begin
    Msg('');
    Exit;
  end;
  FillBlock(S);
  Msg('Block filled.');
end;

procedure CmdFillBlockDown;
begin
  FillBlockDown(False);
  Msg('Block filled down.');
end;

procedure CmdFillBlockUp;
begin
  FillBlockDown(True);
  Msg('Block filled up.');
end;

procedure CmdFillParagraph;
begin
  FillParagraphDown;
  Msg('Filled to the next blank line.');
end;

function ParseIntSpec(const S: string; out V: Int64; out Hex: Boolean): Boolean;
var
  T: string;
begin
  T := Trim(S);
  Hex := False;
  if AnsiStartsText('0x', T) then
  begin
    Hex := True;
    T := '$' + Copy(T, 3, MaxInt);
  end
  else if AnsiStartsStr('$', T) then
    Hex := True;
  Result := TryStrToInt64(T, V);
end;

{ Fill Series from the menu: start and increment in one dialog }
function SeriesDialog(var Start, Step: Int64; out Hex: Boolean): Boolean;
var
  D: TOtbDialog;
  H2: Boolean;
begin
  Hex := False;
  D := TOtbDialog.Create('Fill Series', 320, 110);
  try
    D.AddText(nil, 'start', '&Start value:');
    D.AddText(nil, 'step', '&Increment:');
    D.AddLabel(nil, '0x.. for hexadecimal numbers.');
    D.AddButton('OK', 'ok', True);
    D.AddButton('Cancel', 'cancel');
    D['start'] := IntToStr(Start);
    D['step'] := IntToStr(Step);
    Result := D.Execute <> '';
    if not Result then Exit;
    if not ParseIntSpec(D['start'], Start, Hex) then Fail('Invalid start value.');
    if not ParseIntSpec(D['step'], Step, H2) then Fail('Invalid increment.');
  finally
    D.Free;
  end;
end;

procedure CmdFillSeries;
var
  Start, Step: Int64;
  S: string;
  Hex, H2: Boolean;
begin
  NeedBlock;
  SeriesDefaults(Start, Step);
  if MainForm.FromMenu then
  begin
    if not SeriesDialog(Start, Step, Hex) then Exit;
    FillSeries(Start, Step, Hex);
    Msg('Series filled.');
    Exit;
  end;
  if not PromptStr('Start value (0x.. for hex): ', IntToStr(Start), S) then
  begin
    Msg('');
    Exit;
  end;
  if not ParseIntSpec(S, Start, Hex) then Fail('Invalid start value.');
  if not PromptStr('Increment: ', IntToStr(Step), S) then
  begin
    Msg('');
    Exit;
  end;
  if not ParseIntSpec(S, Step, H2) then Fail('Invalid increment.');
  FillSeries(Start, Step, Hex);
  Msg('Series filled.');
end;

procedure CmdFillSmart;
var
  L1, L2: Int64;
  C1, C2, P1, P2: Integer;
  A: Double;
  Start, Step: Int64;
begin
  if not GetRegion(L1, L2, C1, C2) then Fail('No block marked.');
  // numbers in the first line make a series, anything else is copied down
  if FirstNumber(RegionText(L1, C1, C2), A, P1, P2) then
  begin
    SeriesDefaults(Start, Step);
    FillSeries(Start, Step, False);
    Msg(Format('Series filled (start %d, step %d).', [Start, Step]));
  end
  else
  begin
    FillBlockDown(False);
    Msg('Block filled down.');
  end;
end;

procedure CmdAlignOperators;
var
  L1, L2: Int64;
  Op: string;
begin
  NeedBlock;
  BlockLines(L1, L2);
  if not AskText('Align Operators', 'Align &on:', 'Align on: ', GuessOperator(L1, L2),
    Op, 'align') or (Op = '') then
  begin
    Msg('');
    Exit;
  end;
  AlignOperator(L1, L2, Op);
  Msg('Aligned on "' + Op + '".');
end;

procedure CmdEndMarking;
begin
  if MarkMode = mmNone then Fail('No mark to end.');
  Frm.EndMarking;
  Msg('Marking ended.');
end;

procedure CmdPersistentBlocks;
begin
  EditorOptions.PersistentBlocks := not EditorOptions.PersistentBlocks;
  if EditorOptions.PersistentBlocks then
    Msg('Persistent blocks on.')
  else
    Msg('Persistent blocks off: typing replaces a block, moving unmarks an ended block.');
end;

procedure CmdMathOperation;
var
  L1, L2: Int64;
  C1, C2: Integer;
  Op: Char;
begin
  if not GetRegion(L1, L2, C1, C2) then Fail('Mark the numbers first (a column or line block).');
  Op := Ask('Math on block: [A]dd [S]ubtract [M]ultiply [D]ivide? ', 'asmd');
  if Op = #0 then Exit;
  MathOperation(Op);
end;

procedure MathOperation(Op: Char);
var
  L1, L2, N: Int64;
  C1, C2, P1, P2, Count: Integer;
  V, R: Double;
  First: Boolean;
  Res, Name: string;
begin
  if not GetRegion(L1, L2, C1, C2) then Fail('Mark the numbers first (a column or line block).');
  R := 0;
  First := True;
  Count := 0;
  for N := L1 to L2 do
    if FirstNumber(RegionText(N, C1, C2), V, P1, P2) then
    begin
      Inc(Count);
      if First then
      begin
        R := V;
        First := False;
      end
      else
        case Op of
          'a': R := R + V;
          's': R := R - V;
          'm': R := R * V;
          'd': if V = 0 then Fail('Division by zero.') else R := R / V;
        end;
    end;
  if Count = 0 then Fail('No numbers in the block.');
  case Op of
    'a': Name := 'Sum';
    's': Name := 'Difference';
    'm': Name := 'Product';
  else
    Name := 'Quotient';
  end;
  Res := FormatNumber(R);
  SetMark(mmNone);
  SetScrap(Res, skStream);
  Msg(Format('%s of %d numbers = %s  (in the scrap: Ins inserts it)', [Name, Count, Res]));
end;

procedure CmdSelectAll;
begin
  MoveTo(1, 1);
  SetMark(mmNonInclusive);
  MoveTo(LineCount, 1);
  EdCommand(ecLineEnd);
  Msg('Buffer marked.');
end;

{ ---- search ---- }

procedure CmdIncrementalSearch;
var
  Text, Key, T, Status: string;
  OrgLine: Int64;
  OrgCol: Integer;
  O: TSearchOptions;
  Ok: Boolean;
begin
  OrgLine := CurLine;
  OrgCol := CurCol;
  Text := '';
  Ok := True;
  O := DefaultSearchOptions(False, False);
  O.Regex := False;
  while True do
  begin
    if Ok then Status := 'I-search: ' else Status := 'Failing I-search: ';
    Key := MainForm.GetKey(Status + Text + '   (Alt+N next, Alt+P previous, Enter ends, Esc returns)');
    if Key = 'Enter' then Break;
    if Key = 'Esc' then
    begin
      MoveTo(OrgLine, OrgCol);
      Frm.DropTransientSelection;
      Msg('');
      Exit;
    end;
    if (Key = 'Alt+N') or (Key = 'Down') or (Key = 'F5') then
    begin
      if Text = '' then begin Text := SearchPattern; if Text = '' then Continue; end;
      O.Backward := False;
      O.Skip := True;
      Ok := SearchSimple(Text, O);
      if not Ok then Beep;
      Continue;
    end;
    if (Key = 'Alt+P') or (Key = 'Up') then
    begin
      if Text = '' then Continue;
      O.Backward := True;
      O.Skip := False;
      Ok := SearchSimple(Text, O);
      if not Ok then Beep;
      Continue;
    end;
    if Key = 'Backspace' then
    begin
      if Text <> '' then Text := UTF8Copy(Text, 1, UTF8Length(Text) - 1);
    end
    else
    begin
      T := KeyToText(Key);
      if T = '' then
      begin
        Beep;
        Continue;
      end;
      Text := Text + T;
    end;
    // search again from where it started
    MoveTo(OrgLine, OrgCol);
    if Text = '' then
    begin
      Frm.DropTransientSelection;
      Ok := True;
      Continue;
    end;
    O.Backward := False;
    O.Skip := False;
    Ok := SearchSimple(Text, O);
    if not Ok then
    begin
      Beep;
      MoveTo(OrgLine, OrgCol);
    end;
  end;
  if Text <> '' then
  begin
    SearchPattern := Text;
    SearchBackward := False;
  end;
  Msg('');
end;

function IsWordChar(C: Char): Boolean;
begin
  Result := C in ['A'..'Z', 'a'..'z', '0'..'9', '_', #128..#255];
end;

{ word completion: the prefix before the cursor is completed with the next
  (or previous) word in the buffer that starts with it; repeating the
  command offers the next candidate }
procedure Complete(Backward: Boolean);
var
  S, Prefix, W: string;
  P, Q, I, St: Integer;
  N, StartLine, Limit, Count: Int64;
  Continuing, Found: Boolean;
begin
  Continuing := CompActive and (CurLine = CompLine) and
    ((MainForm.LastCommand = 'complete_backward') or (MainForm.LastCommand = 'complete_forward')) and
    (CurCol = CompCol + UTF8Length(CompCurrent));
  if not Continuing then
  begin
    S := CurLineText;
    P := PhysToByte(S, CurCol);
    Q := P;
    while (Q > 1) and IsWordChar(S[Q - 1]) do Dec(Q);
    Prefix := Copy(S, Q, P - Q);
    if Prefix = '' then Fail('No word to complete before the cursor.');
    CompActive := True;
    CompLine := CurLine;
    CompCol := CurCol - UTF8Length(Prefix);
    CompPrefix := Prefix;
    CompCurrent := Prefix;
    CompSrcLine := CurLine;
    CompSrcEnd := Q;   // search starts around the prefix itself
    if CompSeen = nil then
    begin
      CompSeen := TStringList.Create;
      CompSeen.Sorted := True;
      CompSeen.CaseSensitive := True;
    end;
    CompSeen.Clear;
    CompSeen.Add(Prefix);
  end;
  Prefix := CompPrefix;
  Found := False;
  N := CompSrcLine;
  StartLine := N;
  Limit := LineCount;
  Count := 0;
  W := '';
  while not Found and (Count <= Limit) do
  begin
    S := LineText(N);
    if N = CompLine then
      // ignore the word being completed
      S := Copy(S, 1, PhysToByte(S, CompCol) - 1) + StringOfChar(' ', Length(CompCurrent)) +
        Copy(S, PhysToByte(S, CompCol) + Length(CompCurrent), MaxInt);
    if not Backward then
    begin
      if (N = StartLine) and (Count = 0) then I := CompSrcEnd else I := 1;
      while I <= Length(S) do
      begin
        if IsWordChar(S[I]) and ((I = 1) or not IsWordChar(S[I - 1])) then
        begin
          St := I;
          while (I <= Length(S)) and IsWordChar(S[I]) do Inc(I);
          W := Copy(S, St, I - St);
          if AnsiStartsStr(Prefix, W) and (CompSeen.IndexOf(W) < 0) then
          begin
            Found := True;
            CompSrcEnd := I;
            Break;
          end;
        end
        else
          Inc(I);
      end;
    end
    else
    begin
      if (N = StartLine) and (Count = 0) then I := CompSrcEnd - 1 else I := Length(S);
      while I >= 1 do
      begin
        if IsWordChar(S[I]) then
        begin
          St := I;
          while (St > 1) and IsWordChar(S[St - 1]) do Dec(St);
          W := Copy(S, St, I - St + 1);
          if AnsiStartsStr(Prefix, W) and (CompSeen.IndexOf(W) < 0) then
          begin
            Found := True;
            CompSrcEnd := St;
            Break;
          end;
          I := St - 1;
        end
        else
          Dec(I);
      end;
    end;
    if Found then Break;
    Inc(Count);
    if Backward then
    begin
      Dec(N);
      if N < 1 then N := LineCount;
    end
    else
    begin
      Inc(N);
      if N > LineCount then N := 1;
    end;
  end;
  if not Found then
  begin
    Msg('No more completions.');
    Beep;
    Exit;
  end;
  CompSrcLine := N;
  CompSeen.Add(W);
  // replace what was offered last with the new word
  DeleteText(CompLine, CompCol, CompLine, CompCol + UTF8Length(CompCurrent));
  InsertTextAt(CompLine, CompCol, W);
  CompCurrent := W;
  MoveTo(CompLine, CompCol + UTF8Length(W));
  Msg('Completed from line ' + IntToStr(N) + '.');
end;

procedure CmdCompleteBackward;
begin
  Complete(True);
end;

procedure CmdCompleteForward;
begin
  Complete(False);
end;

{ after a completion: add the word that follows the found word }
procedure CmdCompleteExtend;
var
  S, Add: string;
  I, St: Integer;
begin
  if not CompActive then Fail('Complete a word first.');
  S := LineText(CompSrcLine);
  if not ((MainForm.LastCommand = 'complete_backward') or
    (MainForm.LastCommand = 'complete_forward') or
    (MainForm.LastCommand = 'complete_extend')) then
    Fail('Complete a word first.');
  // CompSrcEnd: after the found word (forward) or at its start (backward)
  I := CompSrcEnd;
  while (I <= Length(S)) and IsWordChar(S[I]) do Inc(I);
  St := I;
  while (I <= Length(S)) and not IsWordChar(S[I]) do Inc(I);
  while (I <= Length(S)) and IsWordChar(S[I]) do Inc(I);
  Add := Copy(S, St, I - St);
  if Add = '' then Fail('Nothing follows the completed word.');
  CompSrcEnd := I;
  InsertText(Add);
  CompCurrent := CompCurrent + Add;
end;

procedure FileFind(const Pat, Mask, Dir: string; Recursive: Boolean);
var
  D: string;
  N: Integer;
begin
  D := ExpandFileName(ExpandHome(Dir));
  if not DirectoryExists(D) then FailFmt('No such directory: %s', [D]);
  SearchPattern := Pat;
  LastFindMask := Mask;
  N := FindInFiles(Pat, Mask, D, Recursive);
  if N = 0 then Msg('Not found.')
  else Msg(Format('%d found. Next/Previous Compiler Error (Ctrl+N / Ctrl+P) step through them.', [N]));
end;

function DefaultFindDir: string;
begin
  Result := ExtractFileDir(CurBuffer.FileName);
  if Result = '' then Result := GetCurrentDir;
end;

procedure CmdFileFind;
var
  Pat, Mask, Dir: string;
begin
  if not PromptStr('Find in files: ', SearchPattern, Pat) or (Pat = '') then
  begin
    Msg('');
    Exit;
  end;
  if not PromptStr('Files (masks separated by ;): ', LastFindMask, Mask) or (Mask = '') then
  begin
    Msg('');
    Exit;
  end;
  if not PromptStr('In directory (and below): ', DefaultFindDir, Dir) or (Dir = '') then
  begin
    Msg('');
    Exit;
  end;
  FileFind(Pat, Mask, Dir, True);
end;

{ the files with a definition of Pat (tags) to the front of Files }
procedure DefinitionFilesFirst(Files: TStringList; const Pat, Dir: string);
var
  A: TTagEntries;
  I, J, N: Integer;
begin
  A := TagDefinitions(Pat, IncludeTrailingPathDelimiter(Dir));
  N := 0;
  for I := 0 to High(A) do
    for J := N to Files.Count - 1 do
      if SameFileName(Files[J], A[I].FileName) then
      begin
        Files.Move(J, N);
        Inc(N);
        Break;
      end;
end;

function FileReplace(const Pat, Repl, Mask, Dir: string; Recursive, Confirm: Boolean): Integer;
var
  Files: TStringList;
  I, FileCount, N: Integer;
  B, Org: TBuffer;
  O: TSearchOptions;
  OrgLine: Int64;
  OrgCol: Integer;
  D, Text: string;

  procedure Collect(const ADir: string);
  var
    SR: TSearchRec;
  begin
    if FindFirst(IncludeTrailingPathDelimiter(ADir) + AllFilesMask, faAnyFile, SR) = 0 then
    try
      repeat
        if (SR.Name = '.') or (SR.Name = '..') then Continue;
        if (SR.Attr and faDirectory) <> 0 then
        begin
          if Recursive and (SR.Name[1] <> '.') and ((SR.Attr and SymLinkAttr) = 0) then
            Collect(IncludeTrailingPathDelimiter(ADir) + SR.Name);
        end
        else if MatchesMask(SR.Name, Mask) then
          Files.Add(IncludeTrailingPathDelimiter(ADir) + SR.Name);
      until FindNext(SR) <> 0;
    finally
      FindClose(SR);
    end;
  end;

begin
  Result := 0;
  D := ExpandFileName(ExpandHome(Dir));
  if not DirectoryExists(D) then FailFmt('No such directory: %s', [D]);
  TranslatePattern := Pat;
  TranslateReplacement := Repl;
  LastFindMask := Mask;
  Files := TStringList.Create;
  try
    Collect(ExcludeTrailingPathDelimiter(D));
    if Files.Count = 0 then Fail('No files match.');
    DefinitionFilesFirst(Files, Pat, D);
    if Confirm then
      if Ask(Format('Replace in up to %d files? The changed files are opened, not saved [yn] ',
        [Files.Count]), 'yn') <> 'y' then
      begin
        Msg('');
        Exit;
      end;
    Org := CurBuffer;
    OrgLine := CurLine;
    OrgCol := CurCol;
    FileCount := 0;
    O := DefaultSearchOptions(False, False);
    for I := 0 to Files.Count - 1 do
    begin
      if FileSizeUtf8(Files[I]) > LargeFileThreshold then Continue;
      Text := ReadFileText(Files[I]);
      if LooksBinary(Text) then Continue;
      // only open files that contain the pattern
      if not O.Regex then
        if (O.MatchCase and (Pos(Pat, Text) = 0)) or
           (not O.MatchCase and (Pos(UTF8LowerCase(Pat), UTF8LowerCase(Text)) = 0)) then
          Continue;
      B := MainForm.OpenBuffer(Files[I]);
      MainForm.ShowBufferInActive(B);
      MoveTo(1, 1);
      N := 0;
      O.Skip := False;
      while SearchSimple(Pat, O) do
      begin
        ReplaceAtCaret(Pat, Repl, O);
        Inc(N);
      end;
      SetMark(mmNone);
      if N > 0 then Inc(FileCount);
      Inc(Result, N);
    end;
    MainForm.ShowBufferInActive(Org);
    MoveTo(OrgLine, OrgCol);
    Msg(Format('%d changes in %d files (not saved yet: Save All writes them).', [Result, FileCount]));
  finally
    Files.Free;
  end;
end;

procedure CmdFileReplace;
var
  Pat, Repl, Mask, Dir: string;
begin
  if not PromptStr('Replace in files: ', TranslatePattern, Pat) or (Pat = '') then
  begin
    Msg('');
    Exit;
  end;
  if not PromptStr('Replacement: ', TranslateReplacement, Repl) then
  begin
    Msg('');
    Exit;
  end;
  if not PromptStr('Files (masks separated by ;): ', LastFindMask, Mask) or (Mask = '') then
  begin
    Msg('');
    Exit;
  end;
  if not PromptStr('In directory (and below): ', DefaultFindDir, Dir) or (Dir = '') then
  begin
    Msg('');
    Exit;
  end;
  FileReplace(Pat, Repl, Mask, Dir, True, True);
end;

function YesNo(B: Boolean): string;
begin
  if B then Result := 'Yes' else Result := 'No';
end;

procedure CmdSearchOptions;
var
  Items: TStringList;
  R: Integer;
begin
  Items := TStringList.Create;
  try
    R := 0;
    while True do
    begin
      Items.Clear;
      Items.Add('Case sensitive:       ' + YesNo(SearchCase));
      Items.Add('Regular expressions:  ' + YesNo(SearchRegex));
      Items.Add('Whole words only:     ' + YesNo(SearchWord));
      Items.Add('Search backward:      ' + YesNo(SearchBackward));
      R := MainForm.Choose('Search Options (Enter toggles, Esc closes)', Items, R);
      case R of
        0: SearchCase := not SearchCase;
        1: SearchRegex := not SearchRegex;
        2: SearchWord := not SearchWord;
        3: SearchBackward := not SearchBackward;
      else
        Break;
      end;
    end;
  finally
    Items.Free;
  end;
  Msg('');
end;

procedure CmdExpressionHighlight;
var
  S: string;
begin
  if not PromptStr('Highlight everywhere (empty clears): ', EditorOptions.Highlight, S) then
  begin
    Msg('');
    Exit;
  end;
  SetHighlight(S);
  if S = '' then Msg('Highlight cleared.') else Msg('Highlighting "' + S + '".');
end;

procedure CmdPushPosition;
begin
  PushPosition;
  Msg(Format('Position pushed (%d on the stack).', [Length(PosStack)]));
end;

procedure CmdPopPosition;
begin
  if not PopPosition then Msg('Marker stack is empty.')
  else Msg(Format('Position restored (%d left).', [Length(PosStack)]));
end;

procedure CmdClearBookmark;
var
  Key: string;
  N: Char;
begin
  Key := MainForm.GetKey('Clear bookmark [0-9, a-z, * for all]: ');
  N := BookmarkName(Key);
  if (Key = '*') or (Key = 'Shift+8') or (Key = 'KP*') then
  begin
    ClearAllBookmarks;
    Msg('All bookmarks cleared.');
  end
  else if N <> #0 then
  begin
    if ClearBookmark(N) then Msg('Bookmark ' + N + ' cleared.')
    else Msg('Bookmark ' + N + ' was not set.');
  end
  else
    Msg('');
end;

{ ---- text ---- }

procedure CmdLayout;
var
  Items: TStringList;
  R, V: Integer;
  S: string;
begin
  Items := TStringList.Create;
  try
    R := 0;
    while True do
    begin
      Items.Clear;
      Items.Add('Tab width:          ' + IntToStr(EditorOptions.TabWidth));
      Items.Add('Right margin:       ' + IntToStr(EditorOptions.RightMargin));
      Items.Add('Auto indent:        ' + YesNo(EditorOptions.AutoIndent));
      Items.Add('Tabs to spaces:     ' + YesNo(EditorOptions.TabsToSpaces));
      Items.Add('Line numbers:       ' + YesNo(EditorOptions.LineNumbers));
      Items.Add('Ruler:              ' + YesNo(Frm.RulerVisible));
      Items.Add('Persistent blocks:  ' + YesNo(EditorOptions.PersistentBlocks));
      Items.Add('Insert mode:        ' + YesNo(Ed.InsertMode));
      R := MainForm.Choose('Layout (Enter changes, Esc closes)', Items, R);
      case R of
        0, 1:
          begin
            if R = 0 then V := EditorOptions.TabWidth else V := EditorOptions.RightMargin;
            if PromptStr(Trim(Copy(Items[R], 1, 19)) + ' ', IntToStr(V), S) then
            begin
              V := StrToIntDef(Trim(S), V);
              if R = 0 then EditorOptions.TabWidth := EnsureRange(V, 1, 32)
              else EditorOptions.RightMargin := EnsureRange(V, 10, 1000);
            end;
          end;
        2: EditorOptions.AutoIndent := not EditorOptions.AutoIndent;
        3: EditorOptions.TabsToSpaces := not EditorOptions.TabsToSpaces;
        4: EditorOptions.LineNumbers := not EditorOptions.LineNumbers;
        5: Frm.RulerVisible := not Frm.RulerVisible;
        6: EditorOptions.PersistentBlocks := not EditorOptions.PersistentBlocks;
        7: Ed.InsertMode := not Ed.InsertMode;
      else
        Break;
      end;
      MainForm.ApplyOptionsAll;
    end;
  finally
    Items.Free;
  end;
  Msg('');
end;

procedure CmdToggleLineNumbers;
begin
  EditorOptions.LineNumbers := not EditorOptions.LineNumbers;
  // line numbers show in the gutter: turning them on opens it
  if EditorOptions.LineNumbers then EditorOptions.Gutter := True;
  MainForm.ApplyOptionsAll;
  if EditorOptions.LineNumbers then Msg('Line numbers on.') else Msg('Line numbers off.');
end;

procedure CmdToggleGutter;
begin
  EditorOptions.Gutter := not EditorOptions.Gutter;
  MainForm.ApplyOptionsAll;
  if EditorOptions.Gutter then Msg('Gutter on.') else Msg('Gutter off.');
end;

procedure CmdSortText;
var
  L1, L2: Int64;
  S: string;
  Col, Len: Integer;
  Desc, NoCase: Boolean;
  A: Char;
begin
  LinesOrAll(L1, L2);
  if not PromptStr('Starting column of sort key: ', '1', S) then begin Msg(''); Exit; end;
  Col := Max(1, StrToIntDef(Trim(S), 1));
  if not PromptStr('Characters in sort key (0 = all): ', '0', S) then begin Msg(''); Exit; end;
  Len := Max(0, StrToIntDef(Trim(S), 0));
  A := Ask('[A]scending or [D]escending? ', 'ad');
  if A = #0 then Exit;
  Desc := A = 'd';
  A := Ask('Ignore case [yn]? ', 'yn');
  if A = #0 then Exit;
  NoCase := A = 'y';
  SortLines(L1, L2, Col, Len, Desc, NoCase);
  Msg(Format('%d lines sorted.', [L2 - L1 + 1]));
end;

procedure CmdConvertTabs;
var
  L1, L2: Int64;
  A: Char;
begin
  LinesOrAll(L1, L2);
  A := AskChoice('Convert [T]abs to spaces or [S]paces to tabs (indentation)? ', 'ts',
    'Convert Tabs', 'Convert the indentation of the block (or file):',
    ['t=&Tabs to Spaces', 's=&Spaces to Tabs']);
  if A = #0 then Exit;
  ConvertTabsLines(L1, L2, A = 't');
  Msg('Tabs converted.');
end;

procedure CmdCenterText;
var
  L1, L2: Int64;
begin
  BlockLines(L1, L2);
  CenterLines(L1, L2, EditorOptions.RightMargin);
  Msg('');
end;

procedure CmdChangeCase;
var
  A: Char;
begin
  A := Ask('Change case: [L]ower [U]pper [P]roper [T]oggle? ', 'lupt');
  if A = #0 then Exit;
  ChangeCaseAtCaret(A);
end;

procedure CmdInsertDate;
var
  Items: TStringList;
  Fmts: array[0..6] of string = ('yyyy-mm-dd', 'yyyy-mm-dd hh:nn:ss',
    'yyyy-mm-dd"T"hh:nn:ss', '', 'dddd, d mmmm yyyy', 'hh:nn:ss', 'ddd, d mmm yyyy hh:nn:ss');
  I, R: Integer;
  T: TDateTime;
begin
  T := Now;
  Fmts[3] := DefaultFormatSettings.ShortDateFormat + ' ' + DefaultFormatSettings.LongTimeFormat;
  Items := TStringList.Create;
  try
    for I := 0 to High(Fmts) do Items.Add(FormatDateTime(Fmts[I], T));
    R := MainForm.Choose('Insert Time/Date', Items, 0);
    if R >= 0 then InsertText(Items[R]);
  finally
    Items.Free;
  end;
end;

procedure CmdRuler;
begin
  Frm.RulerVisible := not Frm.RulerVisible;
end;

procedure CmdPageBreak;
begin
  InsertTextAt(CurLine, 1, #12#10);
  MoveTo(CurLine + 1, 1);
  Msg('Page break inserted.');
end;

procedure FormatCmd(Mode: TParaMode);
var
  Next: Int64;
begin
  Next := FormatParagraph(CurLine, Mode, EditorOptions.RightMargin);
  // on to the next paragraph, so repeating the key formats the following ones
  while (Next <= LineCount) and IsBlank(LineText(Next)) do Inc(Next);
  MoveTo(Min(Next, LineCount), 1);
end;

procedure CmdReformatParagraph;
begin
  FormatCmd(pmReformat);
end;

procedure CmdJustifyParagraph;
begin
  FormatCmd(pmJustify);
end;

procedure CmdUnjustifyParagraph;
begin
  FormatCmd(pmUnjustify);
end;

{ ---- macros ---- }

procedure CmdLoadMacro;
var
  FN: string;
begin
  if not MainForm.FileDialog(False, True, 'Load Lua Macro', '', FN) then
  begin
    Msg('');
    Exit;
  end;
  MainForm.RunLuaFile(FN);
end;

function MacroDir: string;
begin
  Result := ConfigDir + 'macros' + PathDelim;
  ForceDirectories(Result);
end;

procedure CmdRecordedMacros;
var
  Items, Names: TStringList;
  SR: TSearchRec;
  R: Integer;
  Name: string;
  A: Char;
  M: TStringList;
begin
  Items := TStringList.Create;
  Names := TStringList.Create;
  try
    if FindFirst(MacroDir + '*.mac', faAnyFile, SR) = 0 then
    begin
      repeat
        Names.Add(ChangeFileExt(SR.Name, ''));
      until FindNext(SR) <> 0;
      FindClose(SR);
    end;
    Names.Sort;
    Items.Add('<Save the current keystroke macro...>');
    Items.AddStrings(Names);
    R := MainForm.Choose('Recorded Macros', Items, 0);
    if R < 0 then Exit;
    if R = 0 then
    begin
      if MainForm.Macro.Count = 0 then Fail('No keystroke macro recorded (F7 records).');
      if not AskText('Save Macro', 'Save macro &as:', 'Save macro as: ', '', Name) or
         (Trim(Name) = '') then
      begin
        Msg('');
        Exit;
      end;
      Name := Trim(Name);
      if (Pos('/', Name) > 0) or (Pos('\', Name) > 0) then Fail('Invalid macro name.');
      MainForm.Macro.SaveToFile(MacroDir + Name + '.mac');
      Msg('Macro saved as ' + Name + '.');
      Exit;
    end;
    Name := Names[R - 1];
    A := AskChoice(Name + ': [P]lay, [L]oad as current macro (F8), [D]elete? ', 'pld',
      'Recorded Macros', 'Macro ' + Name + ':',
      ['p=&Play', 'l=&Load (F8 plays it)', 'd=&Delete']);
    M := TStringList.Create;
    try
      case A of
        'p':
          begin
            M.LoadFromFile(MacroDir + Name + '.mac');
            MainForm.PlayEntries(M);
          end;
        'l':
          begin
            MainForm.Macro.LoadFromFile(MacroDir + Name + '.mac');
            Msg(Name + ' loaded; F8 plays it.');
          end;
        'd':
          begin
            DeleteFile(MacroDir + Name + '.mac');
            Msg(Name + ' deleted.');
          end;
      end;
    finally
      M.Free;
    end;
  finally
    Items.Free;
    Names.Free;
  end;
end;

{ ---- tools ---- }

{ picks the buffer's language from a list (or back to automatic) }
procedure CmdSetLanguage;
var
  Items, Ids: TStringList;
  I, R, Sel: Integer;
  Lg, Auto: TLanguage;
  First: string;
begin
  Items := TStringList.Create;
  Ids := TStringList.Create;
  try
    for I := 0 to LanguageCount - 1 do
    begin
      Lg := LanguageAt(I);
      Ids.Add(Lg.Name + #1 + Lg.Id);
    end;
    Ids.Sort;
    First := '';
    if CurBuffer.TotalLines >= 1 then First := CurBuffer.LineText(1);
    Auto := DetectLanguage(CurBuffer.FileName, First);
    if Auto <> nil then Items.Add('(automatic: ' + Auto.Name + ')')
    else Items.Add('(automatic: none)');
    Sel := 0;
    for I := 0 to Ids.Count - 1 do
    begin
      Items.Add(Copy(Ids[I], 1, Pos(#1, Ids[I]) - 1));
      Ids[I] := Copy(Ids[I], Pos(#1, Ids[I]) + 1, MaxInt);
      if CurBuffer.LanguageFixed and (Ids[I] = CurBuffer.LanguageId) then Sel := I + 1;
    end;
    if Ids.Count = 0 then Fail('No languages are defined (they come from plugins).');
    R := MainForm.Choose('Language', Items, Sel);
    if R < 0 then Exit;
    if R = 0 then CurBuffer.SetLanguage('') else CurBuffer.SetLanguage(Ids[R - 1]);
    if CurBuffer.Language = nil then Msg('Language: none.')
    else Msg('Language: ' + CurBuffer.Language.Name + '.');
  finally
    Ids.Free;
    Items.Free;
  end;
end;

procedure CmdCompile;
var
  Cmd, Dir: string;
begin
  if (CurBuffer.Modified) and (CurBuffer.FileName <> '') then
    if not SaveBuffer(CurBuffer) then Exit;
  if not PromptStr('Compile command: ', DefaultCompileCommand, Cmd) or (Trim(Cmd) = '') then
  begin
    Msg('');
    Exit;
  end;
  Dir := ExtractFileDir(CurBuffer.FileName);
  if Dir = '' then Dir := GetCurrentDir;
  Compile(Cmd, Dir);
end;

procedure SetErrorLanguage(const Id: string);
begin
  ErrLangId := Id;
end;

function DefaultCompileCommand: string;
var
  Lg: TLanguage;
begin
  Lg := CurBuffer.Language;
  if Lg <> nil then
  begin
    if LangCompile <> nil then
    begin
      Result := LangCompile.Values[Lg.Id];
      if Result <> '' then Exit;
    end;
    if Lg.Build <> '' then Exit(Lg.Build);
  end;
  Result := LastCompile;
  if Result = '' then Result := 'make';
end;

procedure Compile(const ACmd, ADir: string);
var
  Cmd, LangId: string;
  Code: Integer;
begin
  LastCompile := ACmd;
  LangId := CurBuffer.LanguageId;
  if CurBuffer.Language = nil then LangId := '';
  if LangId <> '' then
  begin
    if LangCompile = nil then LangCompile := TStringList.Create;
    LangCompile.Values[LangId] := ACmd;
  end;
  // $f in the command is replaced by the file name
  Cmd := StringReplace(ACmd, '$f', CurBuffer.FileName, [rfReplaceAll]);
  Code := RunCompiler(Cmd, ExpandFileName(ExpandHome(ADir)));
  ErrLangId := LangId;
  if not GotoError(True) then
    if Code = 0 then Msg('Done: no errors.')
    else Msg(Format('Exit code %d; no error locations found.', [Code]));
end;

procedure CmdNextError;
begin
  GotoError(True);
end;

procedure CmdPreviousError;
begin
  GotoError(False);
end;

procedure CmdMatchStructure;
var
  P: TPoint;
  S, W, LW: string;
  N, Line: Int64;
  Depth, I, St: Integer;
  Forward: Boolean;
  Openers, Closer: string;

  function IsOpener(const X: string): Boolean;
  begin
    Result := Pos(' ' + X + ' ', ' ' + Openers + ' ') > 0;
  end;

begin
  // brackets first
  P := Ed.FindMatchingBracketLogical(Ed.LogicalCaretXY, True, True, False, False);
  if (P.Y > 0) and (P.X > 0) then
  begin
    Msg('');
    Exit;
  end;
  // begin ... end style keyword pairs
  W := LowerCase(WordAtCaret);
  Openers := 'begin case try record asm class object interface';
  if IsOpener(W) then begin Forward := True; Closer := 'end'; end
  else if W = 'end' then begin Forward := False; Closer := 'end'; end
  else if W = 'repeat' then begin Forward := True; Openers := 'repeat'; Closer := 'until'; end
  else if W = 'until' then begin Forward := False; Openers := 'repeat'; Closer := 'until'; end
  else Fail('Not on a bracket or begin/end keyword.');
  Line := CurLine;
  Depth := 0;
  N := Line;
  while (N >= 1) and (N <= LineCount) do
  begin
    S := LineText(N);
    I := Pos('//', S);
    if I > 0 then S := Copy(S, 1, I - 1);
    // walk the words of the line in the search direction
    if Forward then I := 1 else I := Length(S);
    while (I >= 1) and (I <= Length(S)) do
    begin
      if IsWordChar(S[I]) then
      begin
        St := I;
        if Forward then
        begin
          while (I <= Length(S)) and IsWordChar(S[I]) do Inc(I);
          LW := LowerCase(Copy(S, St, I - St));
        end
        else
        begin
          while (St > 1) and IsWordChar(S[St - 1]) do Dec(St);
          LW := LowerCase(Copy(S, St, I - St + 1));
          I := St - 1;
        end;
        if (Forward and IsOpener(LW)) or (not Forward and (LW = Closer)) then
          Inc(Depth)
        else if (Forward and (LW = Closer)) or (not Forward and IsOpener(LW)) then
        begin
          Dec(Depth);
          if Depth = 0 then
          begin
            MoveTo(N, 1);
            MoveTo(N, UTF8Length(ExpandTabs(Copy(LineText(N), 1, St - 1), TabWidth)) + 1);
            Msg('');
            Exit;
          end;
        end;
      end
      else if Forward then Inc(I) else Dec(I);
    end;
    if Forward then Inc(N) else Dec(N);
  end;
  Fail('No match found.');
end;

procedure CmdComment;
var
  L1, L2: Int64;
begin
  BlockLines(L1, L2);
  ToggleComment(L1, L2);
end;

procedure CmdAsciiTable;
var
  T: string;
begin
  if AsciiTableDialog(T) then InsertText(T);
end;

procedure CmdCalculator;
var
  S, Res, Last: string;
  V: Double;
  A: Char;
begin
  S := '';
  while True do
  begin
    // not S twice: Value is an out parameter, cleared before ADefault is read
    Last := S;
    if not PromptStr('Calculate: ', Last, S) or (Trim(S) = '') then
    begin
      Msg('');
      Exit;
    end;
    try
      V := EvalExpr(S);
    except
      on E: Exception do
      begin
        Err(E.Message);
        Continue;
      end;
    end;
    Res := FormatNumber(V);
    if (Frac(V) = 0) and (Abs(V) < 1e15) and (V >= 0) then
      A := Ask(Format('%s = %s (%sh)   [I]nsert, [A]gain, [Q]uit? ',
        [S, Res, IntToHex(Trunc(V), 1)]), 'iaq')
    else
      A := Ask(Format('%s = %s   [I]nsert, [A]gain, [Q]uit? ', [S, Res]), 'iaq');
    case A of
      'i':
        begin
          InsertText(Res);
          Exit;
        end;
      'a': S := Res;
    else
      Exit;
    end;
  end;
end;

procedure CmdNotebook;
var
  FN: string;
begin
  FN := ConfigDir + 'notebook.txt';
  if not FileExists(FN) then WriteFileText(FN, '');
  MainForm.ShowBufferInActive(MainForm.OpenBuffer(FN));
  Msg('Notebook: ' + FN);
end;

{ ---- windows ---- }

procedure CmdHideWindow;
begin
  // MDI: a file closes with its last view, so hiding is closing
  if MainForm.Mdi then
  begin
    MdiCloseView;
    Exit;
  end;
  if not MainForm.CloseActiveWindow then Fail('Can''t hide the last window.');
end;

{ ---- help ---- }

procedure CmdHelpContents;
var
  FN: string;
begin
  FN := BundledFile('README.md');
  if FN = '' then Fail('README.md not found next to the program or in ../share/otb.');
  MainForm.ShowBufferInActive(MainForm.OpenBuffer(FN));
end;

initialization
  RegisterCommand('new_file', @CmdNewFile, 'Start a new, empty buffer.');
  RegisterCommand('open_file_under_cursor', @CmdOpenFileUnderCursor, 'Open the file named at the cursor (name:line works).');
  RegisterCommand('revert', @CmdRevert, 'Reload the buffer from disk.');
  RegisterCommand('recently_closed', @CmdRecentlyClosed, 'Reopen a recently closed file.');
  RegisterCommand('save_as', @CmdSaveAs, 'Save the buffer under a new name.');
  RegisterCommand('save_copy_as', @CmdSaveCopyAs, 'Write a copy of the buffer, keeping its name.');
  RegisterCommand('save_all', @CmdSaveAll, 'Write all modified buffers.');
  RegisterCommand('write_block', @CmdWriteBlock, 'Write the marked block to a file.');
  RegisterCommand('close_all', @CmdCloseAll, 'Close all buffers.');
  RegisterCommand('append', @CmdAppend, 'Append the block (or line) to the scrap.');
  RegisterCommand('cut_append', @CmdCutAppend, 'Cut the block (or line) and append it to the scrap.');
  RegisterCommand('paste_special', @CmdPasteSpecial, 'Insert the text on the operating-system clipboard.');
  RegisterCommand('paste_as', @CmdPasteAs, 'Insert the scrap or clipboard as stream, lines or column.');
  RegisterCommand('show_scrap', @CmdShowScrap, 'Show the scrap.');
  RegisterCommand('indent_block', @CmdIndentBlock, 'Indent the block (or line).');
  RegisterCommand('undent_block', @CmdUndentBlock, 'Undent the block (or line).');
  RegisterCommand('delete_block', @CmdDeleteBlock, 'Delete the marked block.');
  RegisterCommand('clear_block', @CmdClearBlock, 'Blank out the block.');
  RegisterCommand('fill_block', @CmdFillBlock, 'Fill the block with characters.');
  RegisterCommand('fill_block_up', @CmdFillBlockUp, 'Copy the block''s bottom line up through it.');
  RegisterCommand('fill_block_down', @CmdFillBlockDown, 'Copy the block''s top line down through it.');
  RegisterCommand('fill_paragraph', @CmdFillParagraph, 'Copy the line (or block top) down to the next blank line.');
  RegisterCommand('fill_series', @CmdFillSeries, 'Number the block''s lines.');
  RegisterCommand('fill_smart', @CmdFillSmart, 'Series if the block starts with a number, else fill down.');
  RegisterCommand('align_operators', @CmdAlignOperators, 'Line up an operator (:= = : ...) in the block.');
  RegisterCommand('end_marking', @CmdEndMarking, 'Stop the block following the cursor.');
  RegisterCommand('persistent_blocks', @CmdPersistentBlocks, 'Toggle persistent blocks.');
  RegisterCommand('math_operation', @CmdMathOperation, 'Add/subtract/multiply/divide the numbers in the block.');
  RegisterCommand('select_all', @CmdSelectAll, 'Mark the whole buffer.');
  RegisterCommand('incremental_search', @CmdIncrementalSearch, 'Search as you type.');
  RegisterCommand('complete_backward', @CmdCompleteBackward, 'Complete the word from earlier in the buffer.');
  RegisterCommand('complete_forward', @CmdCompleteForward, 'Complete the word from later in the buffer.');
  RegisterCommand('complete_extend', @CmdCompleteExtend, 'Add the word that follows the completion.');
  RegisterCommand('file_find', @CmdFileFind, 'Search files in a directory tree.');
  RegisterCommand('file_replace', @CmdFileReplace, 'Replace in files in a directory tree.');
  RegisterCommand('search_options', @CmdSearchOptions, 'Search settings.');
  RegisterCommand('expression_highlight', @CmdExpressionHighlight, 'Highlight every occurrence of a pattern.');
  RegisterCommand('push_position', @CmdPushPosition, 'Push the cursor position onto the marker stack.');
  RegisterCommand('pop_position', @CmdPopPosition, 'Return to the last pushed position.');
  RegisterCommand('clear_bookmark', @CmdClearBookmark, 'Clear a bookmark.');
  RegisterCommand('layout', @CmdLayout, 'Tab width, margin, indent and display settings.');
  RegisterCommand('toggle_line_numbers', @CmdToggleLineNumbers, 'Show or hide line numbers (in the gutter: showing them opens it).');
  RegisterCommand('toggle_gutter', @CmdToggleGutter, 'Show or hide the gutter (marks, change bars, fold column).');
  RegisterCommand('sort_text', @CmdSortText, 'Sort the block''s lines (or the buffer).');
  RegisterCommand('convert_tabs', @CmdConvertTabs, 'Tabs to spaces or spaces to tabs.');
  RegisterCommand('center_text', @CmdCenterText, 'Centre the line (or block lines) within the right margin.');
  RegisterCommand('change_case', @CmdChangeCase, 'Lower/upper/proper/toggle case of the block or word.');
  RegisterCommand('insert_date', @CmdInsertDate, 'Insert the time or date.');
  RegisterCommand('ruler', @CmdRuler, 'Show or hide the column ruler.');
  RegisterCommand('page_break', @CmdPageBreak, 'Insert a page break (form feed) line.');
  RegisterCommand('reformat_paragraph', @CmdReformatParagraph, 'Word wrap the paragraph to the right margin.');
  RegisterCommand('justify_paragraph', @CmdJustifyParagraph, 'Wrap and justify the paragraph.');
  RegisterCommand('unjustify_paragraph', @CmdUnjustifyParagraph, 'Remove justification spaces.');
  RegisterCommand('load_macro', @CmdLoadMacro, 'Run a Lua file.');
  RegisterCommand('recorded_macros', @CmdRecordedMacros, 'Save, play, load or delete keystroke macros.');
  RegisterCommand('compile', @CmdCompile, 'Run a compiler or build command.');
  RegisterCommand('set_language', @CmdSetLanguage, 'Choose the buffer''s language (or let otb find it from the file).');
  RegisterCommand('next_error', @CmdNextError, 'Go to the next compiler error or find result.');
  RegisterCommand('previous_error', @CmdPreviousError, 'Go to the previous compiler error or find result.');
  RegisterCommand('match_structure', @CmdMatchStructure, 'Jump to the matching bracket or begin/end.');
  RegisterCommand('comment', @CmdComment, 'Comment or uncomment the block (or line).');
  RegisterCommand('ascii_table', @CmdAsciiTable, 'Pick a character from the ASCII table.');
  RegisterCommand('calculator', @CmdCalculator, 'Evaluate an expression.');
  RegisterCommand('notebook', @CmdNotebook, 'Open your notebook file.');
  RegisterCommand('hide_window', @CmdHideWindow, 'Close the current window (the buffer stays).');
  RegisterCommand('help_contents', @CmdHelpContents, 'Open the README.');

finalization
  RecentClosed.Free;
  CompSeen.Free;
  ErrRE[0].Free; ErrRE[1].Free; ErrRE[2].Free; ErrRE[3].Free;

end.
