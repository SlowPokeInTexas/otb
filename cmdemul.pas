unit cmdemul;

{ Commands the other keymaps need.

  - CUA editing (VS Code, Visual Studio, JetBrains): Shift+arrow selection,
    wrapping arrows, smart Home, find next / previous, duplicate / move /
    join lines, clipboard paste, case changes, window focus and splits.
  - vi: modal editing. Normal mode is the key mode 'normal' (see
    TMainForm.SetMode), insert mode the plain table, visual mode 'visual'.
    Operators (d c y > <) read a motion key and run the command it is bound
    to, so any normal-mode motion works with them; a count (3dw, 5G) comes
    from vi_count. ':' runs a small ex command line.
  - chord_prefix: the first key of a multi-key binding reads the rest. }

{$mode objfpc}{$H+}

interface

var
  { a vi count waiting for a command that uses it (0 = none) }
  ViCount: Int64 = 0;

implementation

uses
  Classes, SysUtils, Math, StrUtils, RegExpr, SynEditKeyCmds, commands, edcore,
  editorframe, buffers, winlayout, cmdbrief, cmdextra, main;

{ ---------------- helpers ---------------- }

{ runs a built-in directly: not through TMainForm.RunCommand, which would
  drop a Shift+arrow selection on a movement command }
procedure Motion(const Cmd: string);
var
  P: TCommandProc;
begin
  P := FindCommand(Cmd);
  if P <> nil then P() else MainForm.RunCommand(Cmd);
end;

function LineEndCol(L: Int64): Integer;
begin
  Result := LineLength(L) + 1;
end;

function FirstNonBlankCol(L: Int64): Integer;
var
  S: string;
  I: Integer;
begin
  S := LineText(L);
  I := 1;
  while (I <= Length(S)) and (S[I] in [' ', #9]) do Inc(I);
  Result := Length(ExpandTabs(Copy(S, 1, I - 1), TabWidth)) + 1;
end;

function TakeCount: Int64;
begin
  Result := Max(1, ViCount);
  ViCount := 0;
end;

{ vi's normal mode keeps the cursor on a character, not after the last one }
procedure ClampNormal;
begin
  if (MainForm.Mode = 'normal') and (LineEndCol(CurLine) > 1) and
     (CurCol >= LineEndCol(CurLine)) then
    MoveTo(CurLine, LineEndCol(CurLine) - 1);
end;

function JoinedLines(L1, L2: Int64): string;
var
  L: Int64;
begin
  Result := '';
  for L := L1 to L2 do Result := Result + LineText(L) + #10;
end;

procedure CmdChordPrefix;
var
  Cmd: string;
begin
  if MainForm.ReadChord(MainForm.CurrentKey, Cmd) then
    MainForm.RunCommand(Cmd);
end;

{ ---------------- movement ---------------- }

procedure CmdLeftWrap;
begin
  if CurCol > LineEndCol(CurLine) then
    MoveTo(CurLine, LineEndCol(CurLine))
  else if CurCol > 1 then
    EdCommand(ecLeft)
  else if CurLine > 1 then
    MoveTo(CurLine - 1, LineEndCol(CurLine - 1));
end;

procedure CmdRightWrap;
begin
  if CurCol >= LineEndCol(CurLine) then
  begin
    if CurLine < LineCount then MoveTo(CurLine + 1, 1);
  end
  else
    EdCommand(ecRight);
end;

procedure CmdSmartHome;
var
  F: Integer;
begin
  F := FirstNonBlankCol(CurLine);
  if CurCol <> F then MoveTo(CurLine, F) else MoveTo(CurLine, 1);
end;

procedure CmdFirstNonBlank;
begin
  MoveTo(CurLine, FirstNonBlankCol(CurLine));
end;

procedure CmdBeginningOfLine;
begin
  MoveTo(CurLine, 1);
end;

procedure CmdEndOfLine;
begin
  MoveTo(CurLine, LineEndCol(CurLine));
  ClampNormal;
end;

{ ---------------- Shift+arrow selection ---------------- }

procedure ShiftSelect(const MoveCmd: string);
begin
  if not ShiftSelecting or (MarkMode = mmNone) then
  begin
    SetMark(mmNonInclusive);
    ShiftSelecting := True;
  end;
  Motion(MoveCmd);
end;

procedure CmdSelectLeft;      begin ShiftSelect('left_wrap'); end;
procedure CmdSelectRight;     begin ShiftSelect('right_wrap'); end;
procedure CmdSelectUp;        begin ShiftSelect('up'); end;
procedure CmdSelectDown;      begin ShiftSelect('down'); end;
procedure CmdSelectHome;      begin ShiftSelect('smart_home'); end;
procedure CmdSelectEnd;       begin ShiftSelect('end_of_line'); end;
procedure CmdSelectPageUp;    begin ShiftSelect('page_up'); end;
procedure CmdSelectPageDown;  begin ShiftSelect('page_down'); end;
procedure CmdSelectWordLeft;  begin ShiftSelect('word_left'); end;
procedure CmdSelectWordRight; begin ShiftSelect('word_right'); end;
procedure CmdSelectTop;       begin ShiftSelect('top_of_buffer'); end;
procedure CmdSelectBottom;    begin ShiftSelect('end_of_buffer'); end;

procedure CmdSelectLine;
begin
  if MarkMode <> mmLine then
  begin
    SetMark(mmLine);
    ShiftSelecting := True;
  end
  else if CurLine < LineCount then
    Motion('down');
end;

{ ---------------- search ---------------- }

procedure NeedPattern;
begin
  if SearchPattern = '' then Fail('No previous search.');
end;

procedure CmdSearchNext;
begin
  NeedPattern;
  Find(SearchPattern, False, True);
end;

procedure CmdSearchPrevious;
begin
  NeedPattern;
  Find(SearchPattern, True, False);
end;

{ the last search, the other way (vi N) }
procedure CmdSearchReverse;
begin
  NeedPattern;
  Find(SearchPattern, not SearchBackward, SearchBackward);
end;

procedure SearchWordAtCaret(Backward: Boolean);
var
  W: string;
  OldWord, OldRegex: Boolean;
begin
  W := WordAtCaret;
  if W = '' then Fail('No word at the cursor.');
  SearchPattern := W;
  SearchBackward := Backward;
  OldWord := SearchWord;
  OldRegex := SearchRegex;
  SearchWord := True;
  SearchRegex := False;
  try
    Find(W, Backward, not Backward);
  finally
    SearchWord := OldWord;
    SearchRegex := OldRegex;
  end;
end;

procedure CmdSearchWord;
begin
  SearchWordAtCaret(False);
end;

procedure CmdSearchWordBackward;
begin
  SearchWordAtCaret(True);
end;

{ ---------------- lines ---------------- }

procedure DuplicateLines(MoveDown: Boolean);
var
  L1, L2, L0: Int64;
  Col: Integer;
  T: string;
begin
  BlockLines(L1, L2);
  Col := CurCol;
  L0 := CurLine;
  T := JoinedLines(L1, L2);
  if HasSelection then SetMark(mmNone);
  if L2 < LineCount then
    InsertTextAt(L2 + 1, 1, T)
  else
    InsertTextAt(L2, LineEndCol(L2), #10 + Copy(T, 1, Length(T) - 1));
  if MoveDown then MoveTo(L0 + (L2 - L1 + 1), Col) else MoveTo(L0, Col);
end;

procedure CmdDuplicateLine;
begin
  DuplicateLines(True);
end;

procedure CmdDuplicateLineUp;
begin
  DuplicateLines(False);
end;

procedure MoveLines(Up: Boolean);
var
  L1, L2: Int64;
  Col: Integer;
  Lines: TStringList;
  L, L0: Int64;
begin
  BlockLines(L1, L2);
  if Up and (L1 <= 1) then Exit;
  if not Up and (L2 >= LineCount) then Exit;
  Col := CurCol;
  L0 := CurLine;
  if HasSelection then SetMark(mmNone);
  Lines := TStringList.Create;
  try
    if Up then
    begin
      for L := L1 to L2 do Lines.Add(LineText(L));
      Lines.Add(LineText(L1 - 1));
      ReplaceLines(L1 - 1, L2, Lines);
      MoveTo(L0 - 1, Col);
    end
    else
    begin
      Lines.Add(LineText(L2 + 1));
      for L := L1 to L2 do Lines.Add(LineText(L));
      ReplaceLines(L1, L2 + 1, Lines);
      MoveTo(L0 + 1, Col);
    end;
  finally
    Lines.Free;
  end;
end;

procedure CmdMoveLineUp;
begin
  MoveLines(True);
end;

procedure CmdMoveLineDown;
begin
  MoveLines(False);
end;

procedure CmdOpenLineAbove;
var
  Ind, S: string;
  I: Integer;
begin
  S := CurLineText;
  I := 1;
  while (I <= Length(S)) and (S[I] in [' ', #9]) do Inc(I);
  Ind := Copy(S, 1, I - 1);
  InsertTextAt(CurLine, 1, Ind + #10);
  MoveTo(CurLine - 1, Length(ExpandTabs(Ind, TabWidth)) + 1);
end;

{ joins L with the N following lines, one space between them }
procedure JoinLines(L: Int64; N: Int64);
var
  S, T: string;
  I: Int64;
  Col: Integer;
begin
  Col := 0;
  for I := 1 to N do
  begin
    if L >= LineCount then Break;
    S := TrimRight(LineText(L));
    T := TrimLeft(LineText(L + 1));
    Col := Length(ExpandTabs(S, TabWidth)) + 1;
    if (S <> '') and (T <> '') then S := S + ' ';
    SetLineText(L, S + T);
    DeleteLines(L + 1, L + 1);
  end;
  if Col > 0 then MoveTo(L, Col);
end;

procedure CmdJoinLines;
var
  L1, L2: Int64;
begin
  BlockLines(L1, L2);
  if HasSelection then SetMark(mmNone);
  JoinLines(L1, Max(1, L2 - L1));
end;

procedure CmdUpperCase;  begin ChangeCaseAtCaret('u'); end;
procedure CmdLowerCase;  begin ChangeCaseAtCaret('l'); end;
procedure CmdToggleCaseBlock; begin ChangeCaseAtCaret('t'); end;

{ Ctrl+V of the CUA keymaps: the system clipboard, keeping the scrap's line
  or column form when the clipboard still holds what was copied here }
procedure CmdClipboardPaste;
var
  T: string;
begin
  T := NormNL(MainForm.ClipboardText);
  if ShiftSelecting and HasSelection then DeleteSelection;
  if ScrapValid and ((T = '') or (T = ScrapText)) then
    PasteScrapText(ScrapText, ScrapKind)
  else if T <> '' then
    PasteScrapText(T, skStream)
  else
    Err('The clipboard is empty.');
end;

{ ---------------- windows ---------------- }

procedure Focus(D: TDirection);
begin
  if not MainForm.FocusDir(D) then Err('No window there.');
end;

procedure CmdFocusLeft;  begin Focus(dirLeft); end;
procedure CmdFocusRight; begin Focus(dirRight); end;
procedure CmdFocusUp;    begin Focus(dirUp); end;
procedure CmdFocusDown;  begin Focus(dirDown); end;

procedure Split(D: TDirection);
var
  S: string;
begin
  if not MainForm.SplitActive(D, S) then Err(S);
end;

procedure CmdSplitBelow; begin Split(dirDown); end;
procedure CmdSplitRight; begin Split(dirRight); end;

procedure CmdNextWindow;
var
  I: Integer;
begin
  if MainForm.Frames.Count < 2 then Exit;
  I := MainForm.Frames.IndexOf(MainForm.ActiveFrame);
  MainForm.SetActiveFrame(TEditorFrame(MainForm.Frames[(I + 1) mod MainForm.Frames.Count]));
end;

{ ---------------- vi: modes ---------------- }

procedure EnterInsert;
begin
  SetMark(mmNone);
  MainForm.SetMode('');
end;

procedure CmdViNormal;
begin
  if not Ed.InsertMode then Ed.InsertMode := True;   // after R
  SetMark(mmNone);
  MainForm.SetMode('normal');
  if CurCol > 1 then MoveTo(CurLine, CurCol - 1);
  ClampNormal;
end;

procedure CmdViInsert;
begin
  EnterInsert;
end;

procedure CmdViAppend;
begin
  if CurCol < LineEndCol(CurLine) then MoveTo(CurLine, CurCol + 1);
  EnterInsert;
end;

procedure CmdViInsertBol;
begin
  MoveTo(CurLine, FirstNonBlankCol(CurLine));
  EnterInsert;
end;

procedure CmdViAppendEol;
begin
  MoveTo(CurLine, LineEndCol(CurLine));
  EnterInsert;
end;

procedure CmdViOpenBelow;
begin
  Motion('open_line');
  EnterInsert;
end;

procedure CmdViOpenAbove;
begin
  CmdOpenLineAbove;
  EnterInsert;
end;

procedure CmdViReplaceMode;
begin
  EnterInsert;
  Ed.InsertMode := False;
end;

{ ---------------- vi: motions ---------------- }

procedure CmdViRight;
begin
  if CurCol < LineEndCol(CurLine) - 1 then EdCommand(ecRight);
end;

procedure CmdViDown;
begin
  if CurLine < LineCount then MoveTo(CurLine + 1);
  ClampNormal;
end;

procedure CmdViUp;
begin
  if CurLine > 1 then MoveTo(CurLine - 1);
  ClampNormal;
end;

procedure CmdViNextLine;
begin
  if CurLine < LineCount then MoveTo(CurLine + 1, FirstNonBlankCol(CurLine + 1));
end;

procedure CmdViPrevLine;
begin
  if CurLine > 1 then MoveTo(CurLine - 1, FirstNonBlankCol(CurLine - 1));
end;

function CharClass(C: Char): Integer;
begin
  if C in [' ', #9] then Result := 0
  else if C in ['A'..'Z', 'a'..'z', '0'..'9', '_', #128..#255] then Result := 1
  else Result := 2;
end;

{ e: the end of this word, or of the next one }
procedure CmdViWordEnd;
var
  L: Int64;
  S: string;
  P, Cls: Integer;
begin
  L := CurLine;
  S := ExpandTabs(LineText(L), TabWidth);
  P := CurCol + 1;
  while True do
  begin
    while (P <= Length(S)) and (S[P] in [' ', #9]) do Inc(P);
    if P <= Length(S) then Break;
    if L >= LineCount then Exit;
    Inc(L);
    S := ExpandTabs(LineText(L), TabWidth);
    P := 1;
  end;
  Cls := CharClass(S[P]);
  while (P < Length(S)) and (CharClass(S[P + 1]) = Cls) do Inc(P);
  MoveTo(L, P);
end;

procedure CmdViGotoLine;
var
  N: Int64;
begin
  N := ViCount;
  ViCount := 0;
  if N <= 0 then N := LineCount;
  N := Min(N, LineCount);
  MoveTo(N, FirstNonBlankCol(N));
end;

{ ---------------- vi: counts and operators ---------------- }

function ReadBinding(const K: string; out Cmd: string): Boolean;
begin
  if MainForm.IsKeyPrefix(K) then Result := MainForm.ReadChord(K, Cmd)
  else Result := MainForm.LookupKey(K, Cmd);
end;

function IsDigitKey(const K: string; AllowZero: Boolean): Boolean;
begin
  Result := (Length(K) = 1) and ((K[1] in ['1'..'9']) or (AllowZero and (K = '0')));
end;

const
  CountedCommands: array[0..10] of string = ('vi_delete', 'vi_change', 'vi_yank',
    'vi_indent', 'vi_outdent', 'vi_goto_line', 'vi_delete_char', 'vi_delete_before',
    'vi_paste_after', 'vi_paste_before', 'vi_join');
  LinewiseMotions: array[0..12] of string = ('down', 'up', 'vi_down', 'vi_up',
    'vi_goto_line', 'top_of_buffer', 'end_of_buffer', 'page_down', 'page_up',
    'vi_next_line', 'vi_prev_line', 'top_of_window', 'end_of_window');
  InclusiveMotions: array[0..2] of string = ('vi_word_end', 'end_of_line',
    'match_structure');

procedure CmdViCount;
var
  N: Int64;
  K, Cmd: string;
  I: Int64;
begin
  K := MainForm.CurrentKey;
  N := Ord(K[Length(K)]) - Ord('0');
  repeat
    K := MainForm.GetKey(IntToStr(N));
    if not IsDigitKey(K, True) then Break;
    N := Min(N * 10 + Ord(K[1]) - Ord('0'), 10000000);
  until False;
  Msg('');
  if (K = 'Esc') or not ReadBinding(K, Cmd) then Exit;
  if Pos(' ', MainForm.CurrentKey) = 0 then MainForm.CurrentKey := K;
  if AnsiIndexStr(Cmd, CountedCommands) >= 0 then
  begin
    ViCount := N;
    MainForm.RunCommand(Cmd);
  end
  else
    for I := 1 to Min(N, 100000) do MainForm.RunCommand(Cmd);
  ViCount := 0;
end;

{ d c y > <: the operator key again works on whole lines (dd); otherwise
  the next key is a motion, and the operator works on the text it passes }
procedure ViOperator(Op: Char; const OpKey: string);
var
  N, M, La, Lb, L0, L1, T: Int64;
  C0, C1, TC: Integer;
  K, Cmd, Text, Ind: string;
  I: Int64;
  Linewise, Incl: Boolean;
begin
  N := TakeCount;
  M := 0;
  K := MainForm.GetKey('');
  while IsDigitKey(K, M > 0) do
  begin
    M := Min(M * 10 + Ord(K[1]) - Ord('0'), 10000000);
    K := MainForm.GetKey('');
  end;
  if K = 'Esc' then Exit;
  L0 := CurLine;
  C0 := CurCol;
  L1 := L0;
  C1 := C0;
  Cmd := '';
  if K = OpKey then
  begin
    Linewise := True;
    La := L0;
    Lb := Min(LineCount, L0 + N * Max(1, M) - 1);
  end
  else
  begin
    if not ReadBinding(K, Cmd) then
    begin
      Beep;
      Exit;
    end;
    if (Op = 'c') and (Cmd = 'word_right') then Cmd := 'vi_word_end';   // cw = ce
    if Cmd = 'vi_goto_line' then
    begin
      ViCount := M;
      Motion(Cmd);
    end
    else
      for I := 1 to Min(N * Max(1, M), 100000) do Motion(Cmd);
    L1 := CurLine;
    C1 := CurCol;
    Linewise := AnsiIndexStr(Cmd, LinewiseMotions) >= 0;
    Incl := AnsiIndexStr(Cmd, InclusiveMotions) >= 0;
    if (L1 < L0) or ((L1 = L0) and (C1 < C0)) then
    begin
      T := L0; L0 := L1; L1 := T;
      TC := C0; C0 := C1; C1 := TC;
    end;
    La := L0;
    Lb := L1;
    if not Linewise then
    begin
      if Incl then Inc(C1);
      // dw on a line's last word stops at the end of the line
      if (Cmd = 'word_right') and (L1 > L0) then
      begin
        L1 := L0;
        C1 := LineEndCol(L0);
      end;
    end;
  end;

  if Linewise then
  begin
    Text := JoinedLines(La, Lb);
    case Op of
      'y':
        begin
          SetScrap(Text, skLine);
          MoveTo(La, C0);
          Msg(Format('%d lines yanked.', [Lb - La + 1]));
        end;
      'd':
        begin
          SetScrap(Text, skLine);
          DeleteLines(La, Lb);
          La := Min(La, LineCount);
          MoveTo(La, FirstNonBlankCol(La));
        end;
      'c':
        begin
          SetScrap(Text, skLine);
          Ind := LineText(La);
          Ind := Copy(Ind, 1, Length(Ind) - Length(TrimLeft(Ind)));
          if Lb > La then DeleteLines(La + 1, Lb);
          SetLineText(La, Ind);
          MoveTo(La, Length(ExpandTabs(Ind, TabWidth)) + 1);
          EnterInsert;
        end;
      '>', '<': IndentLines(La, Lb, Op = '<');
    end;
  end
  else
  begin
    Text := GetText(L0, C0, L1, C1);
    case Op of
      'y':
        begin
          SetScrap(Text, skStream);
          MoveTo(L0, C0);
        end;
      'd', 'c':
        begin
          SetScrap(Text, skStream);
          DeleteText(L0, C0, L1, C1);
          MoveTo(L0, C0);
          if Op = 'c' then EnterInsert else ClampNormal;
        end;
      '>', '<':
        begin
          IndentLines(L0, L1, Op = '<');
          MoveTo(L0, C0);
        end;
    end;
  end;
end;

procedure CmdViDelete;  begin ViOperator('d', 'D'); end;
procedure CmdViChange;  begin ViOperator('c', 'C'); end;
procedure CmdViYank;    begin ViOperator('y', 'Y'); end;
procedure CmdViIndent;  begin ViOperator('>', 'Shift+.'); end;
procedure CmdViOutdent; begin ViOperator('<', 'Shift+,'); end;

{ ---------------- vi: simple edits ---------------- }

procedure DeleteChars(L: Int64; C1, C2: Integer);
begin
  if C2 <= C1 then Exit;
  SetScrap(GetText(L, C1, L, C2), skStream);
  DeleteText(L, C1, L, C2);
  MoveTo(L, C1);
end;

procedure CmdViDeleteChar;
var
  N: Int64;
begin
  N := TakeCount;
  DeleteChars(CurLine, CurCol, Min(CurCol + N, LineEndCol(CurLine)));
  ClampNormal;
end;

procedure CmdViDeleteBefore;
var
  N: Int64;
  C: Integer;
begin
  N := TakeCount;
  C := Min(CurCol, LineEndCol(CurLine));
  DeleteChars(CurLine, Max(1, C - N), C);
end;

procedure CmdViDeleteEol;
begin
  DeleteChars(CurLine, CurCol, LineEndCol(CurLine));
  ClampNormal;
end;

procedure CmdViChangeEol;
begin
  DeleteChars(CurLine, CurCol, LineEndCol(CurLine));
  EnterInsert;
end;

procedure CmdViSubstitute;
begin
  DeleteChars(CurLine, CurCol, Min(CurCol + TakeCount, LineEndCol(CurLine)));
  EnterInsert;
end;

procedure CmdViChangeLine;
var
  Ind: string;
begin
  SetScrap(CurLineText + #10, skLine);
  Ind := CurLineText;
  Ind := Copy(Ind, 1, Length(Ind) - Length(TrimLeft(Ind)));
  SetLineText(CurLine, Ind);
  MoveTo(CurLine, Length(ExpandTabs(Ind, TabWidth)) + 1);
  EnterInsert;
end;

procedure CmdViYankLine;
begin
  SetScrap(CurLineText + #10, skLine);
  Msg('1 line yanked.');
end;

procedure CmdViPasteAfter;
var
  N, I, L: Int64;
begin
  if not ScrapValid then Fail('Nothing to paste.');
  N := TakeCount;
  for I := 1 to N do
    if ScrapKind = skLine then
    begin
      L := CurLine;
      if L < LineCount then
      begin
        MoveTo(L + 1, 1);
        PasteScrapText(ScrapText, skLine);
      end
      else
        InsertTextAt(L, LineEndCol(L), #10 + Copy(ScrapText, 1, Length(ScrapText) - 1));
      MoveTo(L + 1, FirstNonBlankCol(L + 1));
    end
    else
    begin
      if CurCol < LineEndCol(CurLine) then MoveTo(CurLine, CurCol + 1);
      PasteScrapText(ScrapText, ScrapKind);
      if CurCol > 1 then MoveTo(CurLine, CurCol - 1);
    end;
end;

procedure CmdViPasteBefore;
var
  N, I, L: Int64;
begin
  if not ScrapValid then Fail('Nothing to paste.');
  N := TakeCount;
  for I := 1 to N do
  begin
    L := CurLine;
    PasteScrapText(ScrapText, ScrapKind);
    if ScrapKind = skLine then MoveTo(L, FirstNonBlankCol(L))
    else if CurCol > 1 then MoveTo(CurLine, CurCol - 1);
  end;
end;

procedure CmdViReplaceChar;
var
  K, T, R: string;
  N: Int64;
  L: Int64;
  C, E: Integer;
begin
  N := TakeCount;
  K := MainForm.GetKey('');
  T := KeyToText(K);
  if (T = '') or (T = #9) and (K <> 'Tab') then Exit;
  L := CurLine;
  C := CurCol;
  E := Min(C + N, LineEndCol(L));
  if E <= C then Exit;
  R := DupeString(T, E - C);
  DeleteText(L, C, L, E);
  InsertTextAt(L, C, R);
  MoveTo(L, E - 1);
end;

procedure CmdViToggleCaseChar;
var
  L: Int64;
  C: Integer;
  T: string;
begin
  L := CurLine;
  C := CurCol;
  if C >= LineEndCol(L) then Exit;
  T := GetText(L, C, L, C + 1);
  DeleteText(L, C, L, C + 1);
  InsertTextAt(L, C, ConvertCase(T, 't'));
  MoveTo(L, Min(C + 1, LineEndCol(L)));
  ClampNormal;
end;

procedure CmdViJoin;
begin
  JoinLines(CurLine, Max(1, TakeCount - 1));
end;

procedure CmdViSearch(Backward: Boolean);
var
  P: string;
begin
  if Backward then P := '?' else P := '/';
  if not PromptStr(P, '', P) then
  begin
    Msg('');
    Exit;
  end;
  if P = '' then P := SearchPattern;
  if P = '' then Exit;
  SearchPattern := P;
  SearchBackward := Backward;
  Find(P, Backward, not Backward);
end;

procedure CmdViSearchForward;  begin CmdViSearch(False); end;
procedure CmdViSearchBackward; begin CmdViSearch(True); end;

{ ---------------- vi: visual mode ---------------- }

procedure Visual(Mode: TMarkMode);
begin
  if (MainForm.Mode = 'visual') and (MarkMode = Mode) then
  begin
    SetMark(mmNone);
    MainForm.SetMode('normal');
    Exit;
  end;
  if MarkMode <> mmNone then
  begin
    // switch the kind of mark, keeping where it started
    Frm.SetMarkKeepAnchor(Mode);
  end
  else
    SetMark(Mode);
  MainForm.SetMode('visual');
end;

procedure CmdViVisual;      begin Visual(mmInclusive); end;
procedure CmdViVisualLine;  begin Visual(mmLine); end;
procedure CmdViVisualBlock; begin Visual(mmColumn); end;

procedure LeaveVisual;
begin
  SetMark(mmNone);
  MainForm.SetMode('normal');
  ClampNormal;
end;

{ visual zf: the selected lines become a fold }
procedure CmdViVisualFold;
begin
  MainForm.RunCommand('fold_block');
  LeaveVisual;
end;

procedure CmdViVisualExit;
begin
  LeaveVisual;
end;

procedure CmdViVisualDelete;
var
  Text: string;
  Kind: TScrapKind;
  L1, L2: Int64;
  C1, C2: Integer;
begin
  if not HasSelection then
  begin
    LeaveVisual;
    Exit;
  end;
  GetSelection(Text, Kind);
  SelectionRange(L1, C1, L2, C2);
  SetScrap(Text, Kind);
  DeleteSelection;
  if Kind = skLine then MoveTo(Min(L1, LineCount), FirstNonBlankCol(Min(L1, LineCount)));
  LeaveVisual;
end;

procedure CmdViVisualYank;
var
  Text: string;
  Kind: TScrapKind;
  L1, L2: Int64;
  C1, C2: Integer;
begin
  if HasSelection then
  begin
    GetSelection(Text, Kind);
    SetScrap(Text, Kind);
    SelectionRange(L1, C1, L2, C2);
    SetMark(mmNone);
    if Kind = skLine then MoveTo(L1) else MoveTo(L1, C1);
  end;
  LeaveVisual;
end;

procedure CmdViVisualChange;
var
  Text: string;
  Kind: TScrapKind;
begin
  if not HasSelection then
  begin
    LeaveVisual;
    Exit;
  end;
  GetSelection(Text, Kind);
  SetScrap(Text, Kind);
  DeleteSelection;
  if Kind = skLine then CmdOpenLineAbove;
  EnterInsert;
end;

procedure VisualLines(Op: Char);
var
  L1, L2: Int64;
begin
  BlockLines(L1, L2);
  SetMark(mmNone);
  case Op of
    '>': IndentLines(L1, L2, False);
    '<': IndentLines(L1, L2, True);
    'J': JoinLines(L1, Max(1, L2 - L1));
  end;
  MoveTo(L1, FirstNonBlankCol(L1));
  LeaveVisual;
end;

procedure CmdViVisualIndent;  begin VisualLines('>'); end;
procedure CmdViVisualOutdent; begin VisualLines('<'); end;
procedure CmdViVisualJoin;    begin VisualLines('J'); end;

procedure VisualCase(Mode: Char);
begin
  ChangeCaseAtCaret(Mode);
  LeaveVisual;
end;

procedure CmdViVisualUpper;  begin VisualCase('u'); end;
procedure CmdViVisualLower;  begin VisualCase('l'); end;
procedure CmdViVisualToggle; begin VisualCase('t'); end;

{ ---------------- vi: the : command line ---------------- }

function ParseLineAddr(const S: string; out L: Int64): Boolean;
begin
  Result := True;
  if S = '.' then L := CurLine
  else if S = '$' then L := LineCount
  else Result := TryStrToInt64(S, L);
end;

{ [range]s/pattern/replacement/[g]: regular expressions; \1 or $1 and & in
  the replacement }
procedure ExSubstitute(const Range, Cmd: string);
var
  D: Char;
  Parts: TStringList;
  I, P: Integer;
  L1, L2, L: Int64;
  Pat, Rep, Flags, S, R: string;
  RE: TRegExpr;
  Count: Integer;
begin
  if Length(Cmd) < 2 then Fail('Usage: s/pattern/replacement/[g]');
  D := Cmd[2];
  Parts := TStringList.Create;
  RE := TRegExpr.Create;
  try
    S := '';
    I := 3;
    while I <= Length(Cmd) do
    begin
      if (Cmd[I] = '\') and (I < Length(Cmd)) and (Cmd[I + 1] = D) then
      begin
        S := S + D;
        Inc(I, 2);
        Continue;
      end;
      if Cmd[I] = D then
      begin
        Parts.Add(S);
        S := '';
      end
      else
        S := S + Cmd[I];
      Inc(I);
    end;
    Parts.Add(S);
    if Parts.Count < 2 then Fail('Usage: s/pattern/replacement/[g]');
    Pat := Parts[0];
    if Pat = '' then Pat := SearchPattern;
    Rep := Parts[1];
    if Parts.Count > 2 then Flags := Parts[2] else Flags := '';
    // vi's \1 and & become TRegExpr's $1 and $0
    for P := 1 to 9 do
      Rep := StringReplace(Rep, '\' + IntToStr(P), '$' + IntToStr(P), [rfReplaceAll]);
    Rep := StringReplace(Rep, '\&', #1, [rfReplaceAll]);
    Rep := StringReplace(Rep, '&', '$0', [rfReplaceAll]);
    Rep := StringReplace(Rep, #1, '&', [rfReplaceAll]);
    if Range = '%' then
    begin
      L1 := 1;
      L2 := LineCount;
    end
    else if Range = '' then
    begin
      L1 := CurLine;
      L2 := L1;
    end
    else
    begin
      P := Pos(',', Range);
      if P = 0 then
      begin
        if not ParseLineAddr(Range, L1) then Fail('Bad range: ' + Range);
        L2 := L1;
      end
      else if not ParseLineAddr(Copy(Range, 1, P - 1), L1) or
              not ParseLineAddr(Copy(Range, P + 1, MaxInt), L2) then
        Fail('Bad range: ' + Range);
    end;
    L1 := EnsureRange(L1, 1, LineCount);
    L2 := EnsureRange(L2, L1, LineCount);
    RE.Expression := Pat;
    RE.ModifierI := Pos('i', Flags) > 0;
    Count := 0;
    for L := L1 to L2 do
    begin
      S := LineText(L);
      if not RE.Exec(S) then Continue;
      if Pos('g', Flags) > 0 then
        R := RE.Replace(S, Rep, True)
      else
        R := Copy(S, 1, RE.MatchPos[0] - 1) + RE.Substitute(Rep) +
          Copy(S, RE.MatchPos[0] + RE.MatchLen[0], MaxInt);
      if R <> S then
      begin
        SetLineText(L, R);
        Inc(Count);
      end;
    end;
    SearchPattern := Pat;
    if Count = 1 then Msg('1 line changed.')
    else Msg(Format('%d lines changed.', [Count]));
  finally
    RE.Free;
    Parts.Free;
  end;
end;

procedure DiscardAllChanges;
var
  I: Integer;
begin
  for I := 0 to MainForm.Buffers.Count - 1 do
    MainForm.Buffers[I].Modified := False;
end;

procedure CmdViEx;
var
  S, Arg, Verb, Range: string;
  N: Int64;
  P: Integer;
  B: TBuffer;
begin
  if not PromptStr(':', '', S) then
  begin
    Msg('');
    Exit;
  end;
  S := Trim(S);
  if S = '' then Exit;
  if TryStrToInt64(S, N) then
  begin
    N := EnsureRange(N, 1, LineCount);
    MoveTo(N, FirstNonBlankCol(N));
    Exit;
  end;
  if S = '$' then
  begin
    MoveTo(LineCount, FirstNonBlankCol(LineCount));
    Exit;
  end;
  // [range]s/../../
  P := 1;
  while (P <= Length(S)) and (S[P] in ['0'..'9', '.', '$', ',', '%']) do Inc(P);
  if (P < Length(S)) and (S[P] = 's') and not (S[P + 1] in ['a'..'z', ' ']) then
  begin
    ExSubstitute(Copy(S, 1, P - 1), Copy(S, P, MaxInt));
    Exit;
  end;
  P := Pos(' ', S);
  if P > 0 then
  begin
    Verb := Copy(S, 1, P - 1);
    Arg := Trim(Copy(S, P + 1, MaxInt));
  end
  else
  begin
    Verb := S;
    Arg := '';
  end;
  Range := '';
  if (Verb = 'w') or (Verb = 'write') then
  begin
    if Arg = '' then SaveBuffer(CurBuffer)
    else
    begin
      SaveBufferAs(CurBuffer, ExpandFileName(ExpandHome(Arg)));
      Msg('Written: ' + Arg);
    end;
  end
  else if (Verb = 'wq') or (Verb = 'x') or (Verb = 'xit') then
  begin
    if SaveBuffer(CurBuffer) then MainForm.RunCommand('exit');
  end
  else if (Verb = 'wa') or (Verb = 'wall') then MainForm.RunCommand('save_all')
  else if (Verb = 'q') or (Verb = 'quit') then
  begin
    if MainForm.Frames.Count > 1 then MainForm.RunCommand('close_window')
    else MainForm.RunCommand('exit');
  end
  else if (Verb = 'q!') or (Verb = 'quit!') or (Verb = 'qa!') then
  begin
    DiscardAllChanges;
    MainForm.RequestExit;
  end
  else if (Verb = 'qa') or (Verb = 'qall') then MainForm.RunCommand('exit')
  else if (Verb = 'e') or (Verb = 'edit') then
  begin
    if Arg = '' then MainForm.RunCommand('edit_file')
    else
    begin
      B := MainForm.OpenBuffer(ExpandFileName(ExpandHome(Arg)));
      ShowBuffer(B);
    end;
  end
  else if Verb = 'e!' then RevertBuffer(CurBuffer)
  else if (Verb = 'r') or (Verb = 'read') then
  begin
    if Arg = '' then Fail('Usage: r file');
    S := NormNL(ReadFileText(ExpandFileName(ExpandHome(Arg))));
    if (S <> '') and (S[Length(S)] <> #10) then S := S + #10;
    if CurLine < LineCount then InsertTextAt(CurLine + 1, 1, S)
    else InsertTextAt(CurLine, LineEndCol(CurLine), #10 + Copy(S, 1, Length(S) - 1));
  end
  else if (Verb = 'bn') or (Verb = 'bnext') then MainForm.RunCommand('next_buffer')
  else if (Verb = 'bp') or (Verb = 'bprev') or (Verb = 'bprevious') then
    MainForm.RunCommand('prev_buffer')
  else if (Verb = 'bd') or (Verb = 'bdelete') then MainForm.RunCommand('delete_buffer')
  else if (Verb = 'ls') or (Verb = 'buffers') then MainForm.RunCommand('buffer_list')
  else if (Verb = 'sp') or (Verb = 'split') then CmdSplitBelow
  else if (Verb = 'vs') or (Verb = 'vsplit') then CmdSplitRight
  else if (Verb = 'clo') or (Verb = 'close') then MainForm.RunCommand('close_window')
  else if (Verb = 'noh') or (Verb = 'nohlsearch') then SetHighlight('')
  else if (Verb = 'h') or (Verb = 'help') then MainForm.RunCommand('help')
  else if Verb = 'set' then
  begin
    if (Arg = 'nu') or (Arg = 'number') then EditorOptions.LineNumbers := True
    else if (Arg = 'nonu') or (Arg = 'nonumber') then EditorOptions.LineNumbers := False
    else if (Arg = 'ic') or (Arg = 'ignorecase') then SearchCase := False
    else if (Arg = 'noic') or (Arg = 'noignorecase') then SearchCase := True
    else if (Pos('ts=', Arg) = 1) or (Pos('tabstop=', Arg) = 1) then
      EditorOptions.TabWidth := EnsureRange(StrToIntDef(Copy(Arg, Pos('=', Arg) + 1, MaxInt),
        EditorOptions.TabWidth), 1, 32)
    else if (Arg = 'et') or (Arg = 'expandtab') then EditorOptions.TabsToSpaces := True
    else if (Arg = 'noet') or (Arg = 'noexpandtab') then EditorOptions.TabsToSpaces := False
    else if (Arg = 'ai') or (Arg = 'autoindent') then EditorOptions.AutoIndent := True
    else if (Arg = 'noai') or (Arg = 'noautoindent') then EditorOptions.AutoIndent := False
    else Fail('Unknown option: ' + Arg);
    MainForm.ApplyOptionsAll;
  end
  else if MainForm.CommandExists(S) then
    MainForm.RunCommand(S)   // any OTB command by name
  else
    Fail('Not an editor command: ' + S);
end;

initialization
  RegisterCommand('chord_prefix', @CmdChordPrefix, 'Reads the rest of a multi-key binding.');
  RegisterCommand('left_wrap', @CmdLeftWrap, 'Cursor left, onto the previous line at column 1.');
  RegisterCommand('right_wrap', @CmdRightWrap, 'Cursor right, onto the next line at the line end.');
  RegisterCommand('smart_home', @CmdSmartHome, 'First non-blank character, then column 1.');
  RegisterCommand('first_nonblank', @CmdFirstNonBlank, 'First non-blank character of the line.');
  RegisterCommand('beginning_of_line', @CmdBeginningOfLine, 'Column 1.');
  RegisterCommand('end_of_line', @CmdEndOfLine, 'End of the line.');
  RegisterCommand('select_left', @CmdSelectLeft, 'Extend the selection left (Shift+Left).');
  RegisterCommand('select_right', @CmdSelectRight, 'Extend the selection right.');
  RegisterCommand('select_up', @CmdSelectUp, 'Extend the selection up.');
  RegisterCommand('select_down', @CmdSelectDown, 'Extend the selection down.');
  RegisterCommand('select_home', @CmdSelectHome, 'Extend the selection to the line start.');
  RegisterCommand('select_end', @CmdSelectEnd, 'Extend the selection to the line end.');
  RegisterCommand('select_page_up', @CmdSelectPageUp, 'Extend the selection a page up.');
  RegisterCommand('select_page_down', @CmdSelectPageDown, 'Extend the selection a page down.');
  RegisterCommand('select_word_left', @CmdSelectWordLeft, 'Extend the selection a word left.');
  RegisterCommand('select_word_right', @CmdSelectWordRight, 'Extend the selection a word right.');
  RegisterCommand('select_top', @CmdSelectTop, 'Extend the selection to the start of the buffer.');
  RegisterCommand('select_bottom', @CmdSelectBottom, 'Extend the selection to the end of the buffer.');
  RegisterCommand('select_line', @CmdSelectLine, 'Select the line; again adds the next line.');
  RegisterCommand('search_next', @CmdSearchNext, 'Find the last search text forward.');
  RegisterCommand('search_previous', @CmdSearchPrevious, 'Find the last search text backward.');
  RegisterCommand('search_reverse', @CmdSearchReverse, 'Repeat the last search the other way.');
  RegisterCommand('search_word', @CmdSearchWord, 'Find the next whole word under the cursor.');
  RegisterCommand('search_word_backward', @CmdSearchWordBackward, 'Find the word under the cursor backward.');
  RegisterCommand('duplicate_line', @CmdDuplicateLine, 'Duplicate the line (or block lines) below.');
  RegisterCommand('duplicate_line_up', @CmdDuplicateLineUp, 'Duplicate the line (or block lines), staying on the first copy.');
  RegisterCommand('move_line_up', @CmdMoveLineUp, 'Move the line (or block lines) up.');
  RegisterCommand('move_line_down', @CmdMoveLineDown, 'Move the line (or block lines) down.');
  RegisterCommand('open_line_above', @CmdOpenLineAbove, 'Open a new line above the current one.');
  RegisterCommand('join_lines', @CmdJoinLines, 'Join the next line (or the block''s lines) onto this one.');
  RegisterCommand('upper_case', @CmdUpperCase, 'Upper case the block or word.');
  RegisterCommand('lower_case', @CmdLowerCase, 'Lower case the block or word.');
  RegisterCommand('toggle_case_block', @CmdToggleCaseBlock, 'Toggle the case of the block or word.');
  RegisterCommand('clipboard_paste', @CmdClipboardPaste, 'Paste the clipboard (replacing a Shift+arrow selection).');
  RegisterCommand('focus_left', @CmdFocusLeft, 'Go to the window on the left.');
  RegisterCommand('focus_right', @CmdFocusRight, 'Go to the window on the right.');
  RegisterCommand('focus_up', @CmdFocusUp, 'Go to the window above.');
  RegisterCommand('focus_down', @CmdFocusDown, 'Go to the window below.');
  RegisterCommand('split_below', @CmdSplitBelow, 'Split the window, the new one below.');
  RegisterCommand('split_right', @CmdSplitRight, 'Split the window, the new one on the right.');
  RegisterCommand('next_window', @CmdNextWindow, 'Go to the next window.');
  RegisterCommand('vi_normal', @CmdViNormal, 'vi: normal mode.');
  RegisterCommand('vi_insert', @CmdViInsert, 'vi i: insert before the cursor.');
  RegisterCommand('vi_append', @CmdViAppend, 'vi a: insert after the cursor.');
  RegisterCommand('vi_insert_bol', @CmdViInsertBol, 'vi I: insert at the first non-blank.');
  RegisterCommand('vi_append_eol', @CmdViAppendEol, 'vi A: insert at the end of the line.');
  RegisterCommand('vi_open_below', @CmdViOpenBelow, 'vi o: open a line below.');
  RegisterCommand('vi_open_above', @CmdViOpenAbove, 'vi O: open a line above.');
  RegisterCommand('vi_replace_mode', @CmdViReplaceMode, 'vi R: overstrike until Esc.');
  RegisterCommand('vi_right', @CmdViRight, 'vi l: right, staying on the line.');
  RegisterCommand('vi_down', @CmdViDown, 'vi j: down a line.');
  RegisterCommand('vi_up', @CmdViUp, 'vi k: up a line.');
  RegisterCommand('vi_next_line', @CmdViNextLine, 'vi +: first non-blank of the next line.');
  RegisterCommand('vi_prev_line', @CmdViPrevLine, 'vi -: first non-blank of the previous line.');
  RegisterCommand('vi_word_end', @CmdViWordEnd, 'vi e: end of the word.');
  RegisterCommand('vi_goto_line', @CmdViGotoLine, 'vi G: line count, or the last line.');
  RegisterCommand('vi_count', @CmdViCount, 'vi: a count for the next command (3dd, 5j).');
  RegisterCommand('vi_delete', @CmdViDelete, 'vi d{motion}: delete.');
  RegisterCommand('vi_change', @CmdViChange, 'vi c{motion}: change.');
  RegisterCommand('vi_yank', @CmdViYank, 'vi y{motion}: yank (copy) to the scrap.');
  RegisterCommand('vi_indent', @CmdViIndent, 'vi >{motion}: indent lines.');
  RegisterCommand('vi_outdent', @CmdViOutdent, 'vi <{motion}: outdent lines.');
  RegisterCommand('vi_delete_char', @CmdViDeleteChar, 'vi x: delete the character.');
  RegisterCommand('vi_delete_before', @CmdViDeleteBefore, 'vi X: delete the character before.');
  RegisterCommand('vi_delete_eol', @CmdViDeleteEol, 'vi D: delete to the end of the line.');
  RegisterCommand('vi_change_eol', @CmdViChangeEol, 'vi C: change to the end of the line.');
  RegisterCommand('vi_substitute', @CmdViSubstitute, 'vi s: change the character.');
  RegisterCommand('vi_change_line', @CmdViChangeLine, 'vi S: change the line.');
  RegisterCommand('vi_yank_line', @CmdViYankLine, 'vi Y: yank the line.');
  RegisterCommand('vi_paste_after', @CmdViPasteAfter, 'vi p: put after the cursor (or below the line).');
  RegisterCommand('vi_paste_before', @CmdViPasteBefore, 'vi P: put before the cursor (or above the line).');
  RegisterCommand('vi_replace_char', @CmdViReplaceChar, 'vi r: replace the character.');
  RegisterCommand('vi_toggle_case_char', @CmdViToggleCaseChar, 'vi ~: toggle the case of the character.');
  RegisterCommand('vi_join', @CmdViJoin, 'vi J: join lines.');
  RegisterCommand('vi_search_forward', @CmdViSearchForward, 'vi /: search forward.');
  RegisterCommand('vi_search_backward', @CmdViSearchBackward, 'vi ?: search backward.');
  RegisterCommand('vi_visual', @CmdViVisual, 'vi v: visual mode (characters).');
  RegisterCommand('vi_visual_line', @CmdViVisualLine, 'vi V: visual mode (lines).');
  RegisterCommand('vi_visual_block', @CmdViVisualBlock, 'vi Ctrl+V: visual mode (column block).');
  RegisterCommand('vi_visual_exit', @CmdViVisualExit, 'vi: leave visual mode.');
  RegisterCommand('vi_visual_delete', @CmdViVisualDelete, 'vi visual d: delete the selection.');
  RegisterCommand('vi_visual_yank', @CmdViVisualYank, 'vi visual y: yank the selection.');
  RegisterCommand('vi_visual_fold', @CmdViVisualFold, 'vi visual zf: fold the selected lines.');
  RegisterCommand('vi_visual_change', @CmdViVisualChange, 'vi visual c: change the selection.');
  RegisterCommand('vi_visual_indent', @CmdViVisualIndent, 'vi visual >: indent.');
  RegisterCommand('vi_visual_outdent', @CmdViVisualOutdent, 'vi visual <: outdent.');
  RegisterCommand('vi_visual_join', @CmdViVisualJoin, 'vi visual J: join lines.');
  RegisterCommand('vi_visual_upper', @CmdViVisualUpper, 'vi visual U: upper case.');
  RegisterCommand('vi_visual_lower', @CmdViVisualLower, 'vi visual u: lower case.');
  RegisterCommand('vi_visual_toggle_case', @CmdViVisualToggle, 'vi visual ~: toggle case.');
  RegisterCommand('vi_ex', @CmdViEx, 'vi :  w q wq q! e r s/../../ set bn bp sp vs, a line number, or any command.');

end.
