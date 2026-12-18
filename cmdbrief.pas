unit cmdbrief;

{ The Brief commands: movement, editing, marks and the scrap, search and
  translate, bookmarks, buffers, windows, macros. Also the small
  interaction helpers (Ask, GetDirection, ...) other command units use. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Math, StrUtils, Process, LazFileUtils, SynEditKeyCmds,
  commands, edcore, editorframe, buffers, winlayout, keynames;

procedure Msg(const S: string);
procedure Err(const S: string);
{ one-key question; returns the lowercase letter pressed or #0 (Esc) }
function Ask(const APrompt, Allowed: string): Char;
{ reads a cursor key; False on Esc. From the menu: a dialog titled ATitle }
function GetDirection(const APrompt: string; out Dir: TDirection;
  const ATitle: string = 'Window'): Boolean;
{ the text a key name would type, '' if it is not a printable key }
function KeyToText(const Key: string): string;
function PromptStr(const APrompt, ADefault: string; out Value: string): Boolean;
{ asks for a line of text: on the message line (APrompt), or in a dialog
  (ATitle, ALabel; History names its drop-down list) when the command was
  started from the menu. IsDir adds a folder button. }
function AskText(const ATitle, ALabel, APrompt, ADefault: string; out Value: string;
  const History: string = ''; IsDir: Boolean = False): Boolean;
{ one-key question (APrompt, Allowed) on the message line, or from the menu a
  dialog showing AText with a button per 'key=&Caption' in Buttons (the first
  is the default) and Cancel; returns the key or #0 }
function AskChoice(const APrompt, Allowed, ATitle, AText: string;
  const Buttons: array of string): Char;
procedure ToggleMark(Mode: TMarkMode; const ALabel: string);
function CopyToScrap(Cut: Boolean): Boolean;
procedure PasteScrap;
function Find(const Pat: string; Backward, Skip: Boolean): Boolean;
{ a new search (not Search Again): a name goes to its definition in this file
  first (tags), else the text is searched for }
function FindOrDefinition(const Pat: string; Backward: Boolean): Boolean;
{ search and replace from the caret (FromTop: from the start, or the end
  when Backward); Prompted asks at each match in a small dialog }
function Translate(const Pat, Repl: string; Backward, Prompted, FromTop: Boolean): Integer;
procedure ShowBuffer(B: TBuffer);
function SaveBuffer(B: TBuffer): Boolean;
function ModifiedBuffers: TList;   // caller frees
procedure ConfirmAndClose(B: TBuffer; out Closed: Boolean);

implementation

uses
  main, otbdlg, cmdmdi, folding, about, bookmarks, tagfirst, extdeps,
  flashmark, searchrace;

{ ---------------- helpers ---------------- }

procedure Msg(const S: string);
begin
  MainForm.ShowMsg(S);
end;

procedure Err(const S: string);
begin
  MainForm.ShowMsg(S, True);
end;

function PromptStr(const APrompt, ADefault: string; out Value: string): Boolean;
begin
  Result := MainForm.Prompt(APrompt, ADefault, Value);
end;

function AskText(const ATitle, ALabel, APrompt, ADefault: string; out Value: string;
  const History: string; IsDir: Boolean): Boolean;
var
  D: TOtbDialog;
begin
  if not MainForm.FromMenu then
    Exit(PromptStr(APrompt, ADefault, Value));
  Value := '';
  D := TOtbDialog.Create(ATitle, 440, 120);
  try
    if IsDir then D.AddDir(nil, 'text', ALabel, History)
    else D.AddText(nil, 'text', ALabel, History);
    D['text'] := ADefault;
    D.AddButton('OK', 'ok', True);
    D.AddButton('Cancel', 'cancel');
    Result := D.Execute <> '';
    if Result then Value := D['text'];
  finally
    D.Free;
  end;
end;

function AskChoice(const APrompt, Allowed, ATitle, AText: string;
  const Buttons: array of string): Char;
var
  D: TOtbDialog;
  I, P: Integer;
  A: string;
begin
  if not MainForm.FromMenu then
    Exit(Ask(APrompt, Allowed));
  D := TOtbDialog.Create(ATitle, 300);
  try
    D.AddLabel(nil, AText);
    for I := 0 to High(Buttons) do
    begin
      P := Pos('=', Buttons[I]);
      D.AddButton(Copy(Buttons[I], P + 1, MaxInt), Copy(Buttons[I], 1, P - 1), I = 0);
    end;
    D.AddButton('Cancel', 'cancel');
    A := D.Execute;
  finally
    D.Free;
  end;
  Msg('');
  if A = '' then Result := #0 else Result := A[1];
end;

function Ask(const APrompt, Allowed: string): Char;
var
  Key: string;
  Ch: Char;
begin
  while True do
  begin
    Key := MainForm.GetKey(APrompt);
    if Key = 'Esc' then
    begin
      Msg('');
      Exit(#0);
    end;
    if AnsiStartsStr('Shift+', Key) then Delete(Key, 1, 6);
    if (Length(Key) = 1) and (Key[1] in ['A'..'Z', 'a'..'z']) then
    begin
      Ch := LowerCase(Key)[1];
      if (Allowed = '') or (Pos(Ch, Allowed) > 0) then
      begin
        Msg('');
        Exit(Ch);
      end;
    end;
    Beep;
  end;
end;

function GetDirection(const APrompt: string; out Dir: TDirection;
  const ATitle: string): Boolean;
var
  Key: string;
begin
  if MainForm.FromMenu then
  begin
    // the same four-arrow picker create_window uses in the MDI mode
    Result := AskDirection(ATitle, Dir);
    if not Result then Msg('Command cancelled.');
    Exit;
  end;
  while True do
  begin
    Key := MainForm.GetKey(APrompt);
    Result := True;
    if Key = 'Up' then Dir := dirUp
    else if Key = 'Down' then Dir := dirDown
    else if Key = 'Left' then Dir := dirLeft
    else if Key = 'Right' then Dir := dirRight
    else if Key = 'Esc' then
    begin
      Msg('Command cancelled.');
      Exit(False);
    end
    else
    begin
      Beep;
      Continue;
    end;
    Msg('');
    Exit;
  end;
end;

function KeyToText(const Key: string): string;
const
  Plain = '1234567890-=,./;''[]\`';
  Shifted = '!@#$%^&*()_+<>?:"{}|~';
var
  K: string;
  P: Integer;
begin
  Result := '';
  if Key = 'Space' then Exit(' ');
  if Key = 'Tab' then Exit(#9);
  if AnsiStartsStr('Shift+', Key) then
  begin
    K := Copy(Key, 7, MaxInt);
    if Length(K) <> 1 then Exit;
    if K[1] in ['A'..'Z', 'a'..'z'] then Exit(UpperCase(K));
    P := Pos(K, Plain);
    if P > 0 then Result := Shifted[P];
    Exit;
  end;
  if Length(Key) = 1 then Result := LowerCase(Key);
end;

procedure ToggleMark(Mode: TMarkMode; const ALabel: string);
begin
  if MarkMode = Mode then
  begin
    SetMark(mmNone);
    Msg('Mark removed.');
  end
  else
  begin
    SetMark(Mode);
    Msg(ALabel + ' mark dropped.');
  end;
end;

function CopyToScrap(Cut: Boolean): Boolean;
var
  Text: string;
  Kind: TScrapKind;
  Line: Int64;
begin
  if HasSelection then
  begin
    GetSelection(Text, Kind);
    if Cut then DeleteSelection
    else if not ShiftSelecting then SetMark(mmNone);
    if Cut then Msg('Block deleted to scrap.') else Msg('Block copied to scrap.');
  end
  else
  begin
    Line := CurLine;
    if not HasLine(Line) then
    begin
      Err('Nothing to copy.');
      Exit(False);
    end;
    Text := LineText(Line) + #10;
    Kind := skLine;
    if Cut then EdCommand(ecDeleteLine);
    if Cut then Msg('Line deleted to scrap.') else Msg('Line copied to scrap.');
  end;
  SetScrap(Text, Kind);
  Result := True;
end;

procedure PasteScrap;
begin
  if not ScrapValid then
  begin
    Err('Scrap is empty.');
    Exit;
  end;
  PasteScrapText(ScrapText, ScrapKind);
  Msg('Scrap inserted.');
end;

function Find(const Pat: string; Backward, Skip: Boolean): Boolean;
begin
  Result := SearchSimple(Pat, DefaultSearchOptions(Backward, Skip));
  if Result then FlashSelection(Ed);
  if Result then Msg('Search completed.') else Err('Pattern not found.');
end;

{ the text search and the tags' definition race (searchrace) }
function FindOrDefinition(const Pat: string; Backward: Boolean): Boolean;
var
  How: TFindHow;
begin
  How := FindRacing(Pat, Backward);
  case How of
    fhDefinition:
      Msg(Format('Definition of %s (tags). Search Again finds where it is used.', [Pat]));
    fhText: Msg('Search completed.');
  else
    Err('Pattern not found.');
  end;
  Result := How <> fhNone;
end;

procedure PromptSearch(Backward: Boolean);
var
  Pat, L: string;
begin
  if Backward then L := 'Search back for: ' else L := 'Search for: ';
  if not PromptStr(L, SearchPattern, Pat) or (Pat = '') then
  begin
    Msg('');
    Exit;
  end;
  SearchPattern := Pat;
  SearchBackward := Backward;
  FindOrDefinition(Pat, Backward);
end;

{ the translate loop from the caret. Prompted asks Yes/No/Global/One at
  each match: on the message line, or in a small dialog when AskInDialog.
  Returns the number of changes. }
function AskChange(AskInDialog: Boolean): Char;
begin
  if AskInDialog or MainForm.FromMenu then Result := AskReplaceDialog
  else Result := Ask('Change [Yes|No|Global|One]? ', 'yngo');
end;

{ SkipLine/SkipCol: a match already asked about (and left) }
function TranslateLoop(const Pat, Repl: string; Backward, Prompted,
  AskInDialog: Boolean; SkipLine: Int64 = 0; SkipCol: Integer = 0): Integer;
var
  O: TSearchOptions;
  Global, Skip: Boolean;
  Line: Int64;
  Col: Integer;
  Answer: Char;
begin
  O := DefaultSearchOptions(Backward, False);
  Result := 0;
  Global := not Prompted;
  Skip := False;
  while True do
  begin
    O.Skip := Skip;
    if not SearchSimple(Pat, O) then Break;
    Line := CurLine;
    Col := CurCol;
    if (Line = SkipLine) and (Col = SkipCol) then
    begin
      Skip := not Backward;
      Continue;
    end;
    Answer := 'y';
    if not Global then
    begin
      Answer := AskChange(AskInDialog);
      if Answer = #0 then Break;
    end;
    if Answer = 'g' then
    begin
      Global := True;
      Answer := 'y';
    end;
    if Answer in ['y', 'o'] then
    begin
      ReplaceAtCaret(Pat, Repl, O);
      Inc(Result);
      if Backward then MoveTo(Line, Col);
      Skip := False;
      if Answer = 'o' then Break;
    end
    else
      Skip := not Backward;
  end;
  SetMark(mmNone);
end;

{ a prompted translate that offers Pat's definition in this file (tags)
  first, then goes on from the caret as usual }
function TranslateFromDefinition(const Pat, Repl: string; Backward,
  AskInDialog: Boolean): Integer;
var
  DefLine: Integer;
  StartLine, SkipLine: Int64;
  StartCol, SkipCol: Integer;
  O: TSearchOptions;
  Answer: Char;
  Global: Boolean;
begin
  if not DefinitionInFile(Pat, DefLine) then
    Exit(TranslateLoop(Pat, Repl, Backward, True, AskInDialog));
  Result := 0;
  StartLine := CurLine;
  StartCol := CurCol;
  MoveTo(DefLine, 1);
  O := DefaultSearchOptions(False, False);
  if not SearchSimple(Pat, O) or (CurLine <> DefLine) then
  begin
    // the definition is not as typed here: the usual translate
    MoveTo(StartLine, StartCol);
    Exit(TranslateLoop(Pat, Repl, Backward, True, AskInDialog));
  end;
  Msg('The definition first (tags).');
  SkipLine := 0;
  SkipCol := 0;
  Global := False;
  Answer := AskChange(AskInDialog);
  case Answer of
    #0:
      begin
        SetMark(mmNone);
        Exit;
      end;
    'y', 'o', 'g':
      begin
        ReplaceAtCaret(Pat, Repl, O);
        Inc(Result);
        Global := Answer = 'g';
      end;
  else
    begin
      SkipLine := CurLine;
      SkipCol := CurCol;
    end;
  end;
  SetMark(mmNone);
  MoveTo(StartLine, StartCol);
  if Answer = 'o' then Exit;
  Inc(Result, TranslateLoop(Pat, Repl, Backward, not Global, AskInDialog,
    SkipLine, SkipCol));
end;

procedure ChangesMsg(Count: Integer);
begin
  if Count = 1 then Msg('1 change made.')
  else Msg(Format('%d changes made.', [Count]));
end;

function Translate(const Pat, Repl: string; Backward, Prompted, FromTop: Boolean): Integer;
begin
  TranslatePattern := Pat;
  TranslateReplacement := Repl;
  TranslateBackward := Backward;
  if FromTop then
    if Backward then MoveTo(LineCount, Length(LineText(LineCount)) + 1)
    else MoveTo(1, 1);
  if Prompted then Result := TranslateFromDefinition(Pat, Repl, Backward, True)
  else Result := TranslateLoop(Pat, Repl, Backward, Prompted, True);
  ChangesMsg(Result);
end;

{ translate (search & replace) with Brief's Yes/No/Global/One prompt }
procedure RunTranslate(Backward, Again: Boolean);
var
  P, R: string;
begin
  if not (Again and (TranslatePattern <> '')) then
  begin
    if Backward then P := 'Pattern (back): ' else P := 'Pattern: ';
    if not PromptStr(P, TranslatePattern, P) or (P = '') then
    begin
      Msg('');
      Exit;
    end;
    if not PromptStr('Replacement: ', TranslateReplacement, R) then
    begin
      Msg('');
      Exit;
    end;
    TranslatePattern := P;
    TranslateReplacement := R;
  end;
  if not Again then TranslateBackward := Backward;
  if Again then
    ChangesMsg(TranslateLoop(TranslatePattern, TranslateReplacement,
      TranslateBackward, True, False))
  else
    ChangesMsg(TranslateFromDefinition(TranslatePattern, TranslateReplacement,
      TranslateBackward, False));
end;

procedure ShowBuffer(B: TBuffer);
var
  S: string;
begin
  MainForm.ShowBufferInActive(B);
  S := B.DisplayName;
  if B.Modified then S := S + ' (modified)';
  Msg(S);
end;

{ True unless B's file was changed by something else since it was last read
  or written here and the user does not want to overwrite it. (A file that
  was deleted is simply written again.) }
function OverwriteOK(B: TBuffer): Boolean;
var
  S: TFileStamp;
  D: TOtbDialog;
  Name: string;
begin
  Result := True;
  if B.FileName = '' then Exit;
  S := GetFileStamp(B.FileName);
  if not S.Exists or SameStamp(S, B.DiskStamp) then Exit;
  Name := ExtractFileName(B.FileName);
  if not MainForm.FromMenu then
    Exit(Ask(Name + ' changed on disk. Overwrite it [yn]? ', 'yn') = 'y');
  D := TOtbDialog.Create('File Changed on Disk', 300);
  try
    D.AddLabel(nil, Name + ' was changed outside the editor.');
    D.AddLabel(nil, 'Saving replaces those changes.');
    // first (so focused) and the default: Enter must not overwrite
    D.AddButton('Cancel', 'cancel', True);
    D.AddButton('&Overwrite', 'overwrite');
    Result := D.Execute = 'overwrite';
  finally
    D.Free;
  end;
end;

function SaveBuffer(B: TBuffer): Boolean;
var
  Name: string;
begin
  if not OverwriteOK(B) then
  begin
    Err('Not written: ' + B.FileName + ' changed on disk.');
    Exit(False);
  end;
  Name := B.FileName;
  if Name = '' then
    if not MainForm.FileDialog(True, False, 'Write ' + B.DisplayName + ' As', '', Name) then
    begin
      Msg('');
      Exit(False);
    end;
  try
    SaveBufferAs(B, Name);
  except
    on E: Exception do
    begin
      Err('Write failed: ' + E.Message);
      Exit(False);
    end;
  end;
  Msg('Written: ' + Name);
  Result := True;
  // the fold pattern file applies when saved
  if IsFoldPatternFile(Name) then
    if LastFoldPatternError <> '' then
      Err('Fold patterns: ' + LastFoldPatternError)
    else
      Msg('Fold patterns applied.');
end;

function ModifiedBuffers: TList;
var
  I: Integer;
begin
  Result := TList.Create;
  for I := 0 to MainForm.Buffers.Count - 1 do
    if MainForm.Buffers[I].Modified then Result.Add(MainForm.Buffers[I]);
end;

procedure ConfirmAndClose(B: TBuffer; out Closed: Boolean);
var
  A: Char;
begin
  Closed := False;
  if B.Modified then
  begin
    A := AskChoice(B.DisplayName + ' has not been saved. Delete [ynw]? ', 'ynw',
      'Close', ExtractFileName(B.DisplayName) + ' has not been saved.',
      ['w=&Save and Close', 'y=Close &Without Saving']);
    if A = 'w' then
    begin
      if not SaveBuffer(B) then Exit;
    end
    else if A <> 'y' then
    begin
      Msg('');
      Exit;
    end;
  end;
  MainForm.CloseBuffer(B);
  Closed := True;
end;

function BufferIndex(B: TBuffer): Integer;
begin
  Result := Max(0, MainForm.Buffers.IndexOf(B));
end;

{ ---------------- movement ---------------- }

procedure CmdLeft;
begin
  if CurCol > 1 then EdCommand(ecLeft);
end;

procedure CmdRight;
begin
  EdCommand(ecRight);
end;

procedure CmdUp;
begin
  EdCommand(ecUp);
end;

procedure CmdDown;
begin
  if CurLine < LineCount then EdCommand(ecDown);
end;

procedure CmdHome;
var
  N: Integer;
begin
  N := MainForm.Consecutive;
  if N = 1 then MoveTo(CurLine, 1)
  else if N = 2 then MoveTo(TopLine, 1)
  else MoveTo(1, 1);
end;

procedure CmdEndKey;
var
  N: Integer;
begin
  N := MainForm.Consecutive;
  if N = 2 then
    MoveTo(Min(TopLine + WindowLines - 1, LineCount))
  else if N >= 3 then
    MoveTo(LineCount);
  EdCommand(ecLineEnd);
end;

procedure CmdPageUp;
begin
  EdCommand(ecPageUp);
end;

procedure CmdPageDown;
begin
  EdCommand(ecPageDown);
end;

procedure CmdTopOfBuffer;
begin
  MoveTo(1, 1);
end;

procedure CmdEndOfBuffer;
begin
  MoveTo(LineCount);
  EdCommand(ecLineEnd);
end;

procedure CmdTopOfWindow;
begin
  MoveTo(TopLine, CurCol);
end;

procedure CmdEndOfWindow;
begin
  MoveTo(Min(TopLine + WindowLines - 1, LineCount), CurCol);
end;

procedure CmdWordLeft;
begin
  EdCommand(ecWordLeft);
end;

procedure CmdWordRight;
begin
  EdCommand(ecWordRight);
end;

procedure CmdGotoLine;
var
  S: string;
  N: Int64;
begin
  if not PromptStr('Go to line: ', '', S) or (Trim(S) = '') then
  begin
    Msg('');
    Exit;
  end;
  if not TryStrToInt64(Trim(S), N) then
  begin
    Err('Invalid line number.');
    Exit;
  end;
  BeginJump;
  try
    MoveTo(N, 1);
  finally
    EndJump;
  end;
  Msg('');
end;

{ ---------------- scrolling ---------------- }

procedure CmdScrollDown;
var
  Top: Int64;
begin
  Top := TopLine;
  if Top + WindowLines - 1 >= LineCount then Exit;
  SetTopLine(Top + 1);
  if CurLine < Top + 1 then MoveTo(Top + 1, CurCol);
end;

procedure CmdScrollUp;
var
  Top, Last: Int64;
begin
  Top := TopLine;
  if Top <= 1 then Exit;
  SetTopLine(Top - 1);
  Last := Top - 1 + WindowLines - 1;
  if CurLine > Last then MoveTo(Last, CurCol);
end;

procedure CmdLineToTop;
begin
  SetTopLine(CurLine);
end;

procedure CmdLineToBottom;
begin
  SetTopLine(Max(1, CurLine - WindowLines + 1));
end;

procedure CmdCenterLine;
begin
  SetTopLine(Max(1, CurLine - WindowLines div 2));
end;

{ ---------------- editing ---------------- }

procedure CmdEnter;
var
  Line: Int64;
begin
  if Ed.InsertMode then
    EdCommand(ecLineBreak)
  else
  begin
    Line := CurLine;
    if Line >= LineCount then
    begin
      MoveTo(Line);
      EdCommand(ecLineEnd);
      EdCommand(ecLineBreak);
    end
    else
      MoveTo(Line + 1, 1);
  end;
end;

procedure CmdOpenLine;
begin
  EdCommand(ecLineEnd);
  EdCommand(ecLineBreak);
end;

procedure CmdTab;
begin
  if HasSelection then EdCommand(ecBlockIndent) else EdCommand(ecTab);
end;

procedure CmdBackTab;
var
  TW: Integer;
begin
  if HasSelection then
    EdCommand(ecBlockUnindent)
  else
  begin
    TW := TabWidth;
    MoveTo(CurLine, Max(1, ((CurCol - 2) div TW) * TW + 1));
  end;
end;

procedure CmdBackspace;
begin
  // a Shift+arrow selection is deleted, as in the CUA editors
  if ShiftSelecting and HasSelection then
  begin
    DeleteSelection;
    Exit;
  end;
  // in virtual space just move left
  if (CurCol > 1) and (CurCol - 1 > LineLength(CurLine)) then
    MoveTo(CurLine, CurCol - 1)
  else
    EdCommand(ecDeleteLastChar);
end;

procedure CmdDelete;
begin
  if HasSelection then DeleteSelection else EdCommand(ecDeleteChar);
end;

procedure CmdDeleteLine;
var
  Col: Integer;
begin
  Col := CurCol;
  EdCommand(ecDeleteLine);
  MoveTo(CurLine, Col);
end;

procedure CmdDeleteToEol;
begin
  EdCommand(ecDeleteEOL);
end;

procedure CmdDeleteToBol;
begin
  EdCommand(ecDeleteBOL);
end;

procedure CmdDeletePrevWord;
begin
  EdCommand(ecDeleteLastWord);
end;

procedure CmdDeleteNextWord;
begin
  EdCommand(ecDeleteWord);
end;

procedure CmdToggleInsert;
begin
  Ed.InsertMode := not Ed.InsertMode;
  if Ed.InsertMode then Msg('Insert mode.') else Msg('Overstrike mode.');
end;

procedure CmdQuote;
var
  Key, T: string;
begin
  Key := MainForm.GetKey('Quote: ');
  T := '';
  if AnsiStartsStr('Ctrl+', Key) and (Length(Key) = 6) and (Key[6] in ['A'..'Z']) then
    T := Chr(Ord(Key[6]) - 64)
  else if Key = 'Enter' then T := #13
  else if Key = 'Esc' then T := #27
  else T := KeyToText(Key);
  Msg('');
  if T <> '' then InsertText(T) else Beep;
end;

procedure CmdUndo;
begin
  Undo;
end;

procedure CmdRedo;
begin
  Redo;
end;

procedure CmdRepeatCommand;
var
  S, Key, T: string;
  N, I: Integer;
begin
  if not PromptStr('Repeat count: ', '', S) then
  begin
    Msg('');
    Exit;
  end;
  N := StrToIntDef(Trim(S), 0);
  if N < 1 then
  begin
    Msg('');
    Exit;
  end;
  Key := MainForm.GetKey(Format('Press the key to repeat %d times...', [N]));
  Msg('');
  if MainForm.KeyMap.IndexOf(Key) >= 0 then
  begin
    for I := 1 to N do
      if not MainForm.RunKey(Key) then Break;
  end
  else
  begin
    T := KeyToText(Key);
    if T <> '' then InsertText(DupeString(T, N)) else Beep;
  end;
end;

procedure CmdEscape;
begin
  if MarkMode <> mmNone then SetMark(mmNone);
  Msg('');
end;

{ ---------------- marks and scrap ---------------- }

procedure CmdMark;
begin
  ToggleMark(mmInclusive, 'Normal');
end;

procedure CmdMarkNonInclusive;
begin
  ToggleMark(mmNonInclusive, 'Non-inclusive');
end;

procedure CmdMarkLine;
begin
  ToggleMark(mmLine, 'Line');
end;

procedure CmdMarkColumn;
begin
  ToggleMark(mmColumn, 'Column');
end;

procedure CmdCopy;
begin
  CopyToScrap(False);
end;

procedure CmdCut;
begin
  CopyToScrap(True);
end;

procedure CmdPaste;
begin
  PasteScrap;
end;

procedure CmdPasteClipboard;
var
  T: string;
begin
  T := MainForm.ClipboardText;
  if T = '' then
  begin
    Err('Clipboard is empty.');
    Exit;
  end;
  SetMark(mmNone);
  InsertText(T);
  Msg('Clipboard inserted.');
end;

{ ---------------- search ---------------- }

procedure CmdSearchForward;
begin
  PromptSearch(False);
end;

procedure CmdSearchBackward;
begin
  PromptSearch(True);
end;

procedure CmdSearchAgain;
begin
  if SearchPattern = '' then
  begin
    Err('No previous search.');
    Exit;
  end;
  Find(SearchPattern, SearchBackward, True);
end;

procedure CmdToggleCase;
begin
  SearchCase := not SearchCase;
  if SearchCase then Msg('Case sensitive search.')
  else Msg('Case insensitive search.');
end;

procedure CmdToggleRegex;
begin
  SearchRegex := not SearchRegex;
  if SearchRegex then Msg('Regular expressions on.')
  else Msg('Regular expressions off.');
end;

procedure CmdTranslateForward;
begin
  RunTranslate(False, False);
end;

procedure CmdTranslateBackward;
begin
  RunTranslate(True, False);
end;

procedure CmdTranslateAgain;
begin
  RunTranslate(False, True);
end;

{ ---------------- bookmarks ---------------- }

{ a bookmark's name from a key: 0-9 or a-z (bookmarks.pas) }
function AskBookmarkName(const APrompt: string; out Name: Char): Boolean;
begin
  Name := BookmarkName(MainForm.GetKey(APrompt));
  Result := Name <> #0;
  if not Result then Msg('');
end;

{ a modifier+digit key (Alt+3, Ctrl+Shift+3) names bookmark 3 }
function KeyDigit(out Name: Char): Boolean;
var
  Key: string;
begin
  Key := MainForm.CurrentKey;
  Result := (Length(Key) >= 3) and (Key[Length(Key)] in ['0'..'9']) and
    (Key[Length(Key) - 1] = '+');
  if Result then Name := Key[Length(Key)];
end;

procedure CmdDropBookmark;
var
  N: Char;
begin
  // Alt+0..Alt+9 name the bookmark; run another way it asks
  if KeyDigit(N) then
  else if MainForm.FromMenu then
  begin
    MainForm.RunCommand('set_mark_dialog');
    Exit;
  end
  else if not AskBookmarkName('Drop bookmark [0-9, a-z]: ', N) then
    Exit;
  SetBookmark(N);
  Msg('Bookmark ' + N + ' dropped.');
end;

procedure CmdJumpBookmark;
var
  N: Char;
begin
  if KeyDigit(N) then
    GotoBookmark(N)
  else if MainForm.FromMenu then
    MainForm.RunCommand('get_mark_dialog')
  else if AskBookmarkName('Go to bookmark [0-9, a-z]: ', N) then
    GotoBookmark(N);
end;

procedure CmdToggleBookmarkScope;
begin
  if BookmarkScope = bsGlobal then SetBookmarkScope(bsLocal)
  else SetBookmarkScope(bsGlobal);
  if BookmarkScope = bsLocal then Msg('Bookmarks are local to each file.')
  else Msg('Bookmarks are global.');
end;

{ ---------------- buffers and files ---------------- }

procedure CmdEditFile;
var
  Name: string;
  B: TBuffer;
begin
  // the file does not have to exist: a new name makes a new buffer that is
  // written on the first save
  if not MainForm.FileDialog(False, False, 'Edit File', '', Name) then
  begin
    Msg('');
    Exit;
  end;
  try
    B := MainForm.OpenBuffer(Name);
  except
    on E: Exception do
    begin
      Err(E.Message);
      Exit;
    end;
  end;
  MainForm.OpenInWindow(B);
  if B.TotalLines = 1 then
    Msg(Format('%s: 1 line', [B.FileName]))
  else
    Msg(Format('%s: %d lines', [B.FileName, B.TotalLines]));
end;

procedure CmdReadFile;
var
  Name: string;
begin
  if not MainForm.FileDialog(False, True, 'Read File into Buffer', '', Name) then
  begin
    Msg('');
    Exit;
  end;
  // a huge file would have to be loaded whole into the window
  if FileSizeUtf8(Name) > LargeWindowBytes then
  begin
    Err('File too large to read into the buffer; use Alt+E to edit it.');
    Exit;
  end;
  InsertText(ReadFileText(Name));
  Msg('File read.');
end;

procedure CmdWriteBuffer;
var
  Name, Text: string;
  Kind: TScrapKind;
begin
  if HasSelection then
  begin
    if not MainForm.FileDialog(True, False, 'Write Marked Block', '', Name) then
    begin
      Msg('');
      Exit;
    end;
    GetSelection(Text, Kind);
    WriteFileText(Name, Text);
    SetMark(mmNone);
    Msg('Block written to ' + Name);
  end
  else
    SaveBuffer(CurBuffer);
end;

procedure CmdChangeOutputFile;
var
  Name: string;
begin
  if not MainForm.FileDialog(True, False, 'Change Output File', CurBuffer.FileName, Name) then
  begin
    Msg('');
    Exit;
  end;
  SetBufferFileName(CurBuffer, Name);
  Msg('Output file changed to ' + Name);
end;

procedure CmdBufferList;
var
  Items: TStringList;
  I, R: Integer;
  B: TBuffer;
  M: string;
begin
  Items := TStringList.Create;
  try
    for I := 0 to MainForm.Buffers.Count - 1 do
    begin
      B := MainForm.Buffers[I];
      if B.Modified then M := '*' else M := ' ';
      Items.Add(Format('%s %-50s %6d lines', [M, B.DisplayName, B.TotalLines]));
    end;
    // last entry: open a file that is not in a buffer yet
    Items.Add('  Browse for a file...');
    R := MainForm.Choose('Buffer List', Items, BufferIndex(CurBuffer));
  finally
    Items.Free;
  end;
  if R = MainForm.Buffers.Count then
    CmdEditFile
  else if R >= 0 then
    ShowBuffer(MainForm.Buffers[R]);
end;

procedure CmdNextBuffer;
var
  N: Integer;
begin
  N := MainForm.Buffers.Count;
  if N < 2 then
  begin
    Msg('No other buffers.');
    Exit;
  end;
  ShowBuffer(MainForm.Buffers[(BufferIndex(CurBuffer) + 1) mod N]);
end;

procedure CmdPrevBuffer;
var
  N: Integer;
begin
  N := MainForm.Buffers.Count;
  if N < 2 then
  begin
    Msg('No other buffers.');
    Exit;
  end;
  ShowBuffer(MainForm.Buffers[(BufferIndex(CurBuffer) + N - 1) mod N]);
end;

procedure CmdDeleteBuffer;
var
  Closed: Boolean;
begin
  ConfirmAndClose(CurBuffer, Closed);
  if Closed then Msg('Buffer deleted.');
end;

procedure CmdDisplayFileName;
var
  B: TBuffer;
  S: string;
begin
  B := CurBuffer;
  S := B.DisplayName;
  if B.Modified then S := S + ' (modified)';
  Msg(Format('%s   Line %d of %d', [S, CurLine, B.TotalLines]));
end;

function SaveAllModified: Boolean;
var
  L: TList;
  I: Integer;
begin
  Result := True;
  L := ModifiedBuffers;
  try
    for I := 0 to L.Count - 1 do
      if not SaveBuffer(TBuffer(L[I])) then Exit(False);
  finally
    L.Free;
  end;
end;

procedure CmdExit;
var
  L: TList;
  N: Integer;
  A: Char;
  S: string;
begin
  L := ModifiedBuffers;
  try
    N := L.Count;
  finally
    L.Free;
  end;
  if N > 0 then
  begin
    if N = 1 then S := '1 buffer has' else S := IntToStr(N) + ' buffers have';
    A := AskChoice(S + ' not been saved. Exit [ynw]? ', 'ynw', 'Exit',
      S + ' not been saved.', ['w=&Save All and Exit', 'y=Exit &Without Saving']);
    if A = 'w' then
    begin
      if not SaveAllModified then Exit;
    end
    else if A <> 'y' then
    begin
      Msg('');
      Exit;
    end;
  end;
  MainForm.RequestExit;
end;

procedure CmdWriteAndExit;
begin
  if SaveAllModified then MainForm.RequestExit;
end;

{ ---------------- windows ---------------- }

{ With exactly two panes there is only one place to go: its direction. The
  direction is recorded like an answer, so a macro means the same whatever
  the number of panes when it plays. }
function OnlyOtherPane(out Dir: TDirection): Boolean;
var
  D: TDirection;
begin
  Result := False;
  Dir := dirRight;
  if MainForm.NeighborFrames.Count <> 2 then Exit;
  for D := Low(TDirection) to High(TDirection) do
    if MainForm.NeighborOf(D) <> nil then
    begin
      Dir := D;
      MainForm.RecordEntry('P:' + DirectionToStr(D));
      Exit(True);
    end;
end;

procedure CmdChangeWindow;
var
  D: TDirection;
begin
  // only where the arrow picker would show; the line prompt stays F1 + arrow
  if MainForm.FromMenu and not MainForm.Playing and OnlyOtherPane(D) then
  begin
    if MainForm.FocusDir(D) then Msg('') else Err('No window there.');
    Exit;
  end;
  if GetDirection('Point to destination (use cursor keys).', D, 'Adjacent Window') then
    if not MainForm.FocusDir(D) then Err('No window there.');
end;

procedure CmdCreateWindow;
var
  D: TDirection;
  S: string;
begin
  if MainForm.Mdi then
  begin
    MdiCreateWindow;
    Exit;
  end;
  if not GetDirection('Select side for new window (use cursor keys).', D, 'Split Window') then Exit;
  if not MainForm.SplitActive(D, S) then Err(S);
end;

procedure CmdDeleteWindow;
var
  D: TDirection;
  S: string;
begin
  if not GetDirection('Select window edge to delete (use cursor keys).', D, 'Unsplit Window') then Exit;
  if MainForm.Mdi then
  begin
    MdiDeleteWindow(D);
    Exit;
  end;
  if not MainForm.DeleteDir(D, S) then Err(S);
end;

procedure CmdCloseWindow;
begin
  if MainForm.Mdi then
  begin
    MdiCloseView;
    Exit;
  end;
  if not MainForm.CloseActiveWindow then Err('Can''t close the last window.');
end;

procedure CmdResizeWindow;
var
  Edge: TDirection;
  Stacked: Boolean;
  Key: string;
  Delta: Integer;
begin
  if not GetDirection('Select an edge to move (use cursor keys).', Edge, 'Move Edge') then Exit;
  Stacked := Edge in [dirUp, dirDown];
  while True do
  begin
    Key := MainForm.GetKey('Move to new edge position and press Enter.');
    if (Key = 'Enter') or (Key = 'Esc') then Break;
    Delta := 0;
    if Stacked then
    begin
      if Key = 'Up' then Delta := -1 else if Key = 'Down' then Delta := 1;
    end
    else if Key = 'Left' then Delta := -1
    else if Key = 'Right' then Delta := 1;
    if Delta = 0 then
      Beep
    else if not MainForm.MoveActiveEdge(Edge, Delta) then
    begin
      Err('That edge cannot be moved.');
      Exit;
    end;
  end;
  Msg('');
end;

procedure CmdZoomWindow;
begin
  if MainForm.Frames.Count < 2 then
  begin
    Msg('Only one window.');
    Exit;
  end;
  MainForm.ToggleZoom;
end;

{ ---------------- macros, scripts, misc ---------------- }

procedure CmdRemember;
begin
  MainForm.ToggleRecording;
end;

procedure CmdPlayback;
begin
  MainForm.Playback;
end;

procedure CmdReloadScripts;
begin
  MainForm.RequestReload;
end;

procedure CmdMenu;
begin
  MainForm.OpenMenu;
end;

procedure CmdExecuteCommand;
var
  Name: string;
  List: TStringList;
  R: Integer;
begin
  // a command name runs that command; an empty answer lists them all;
  // anything else is run as Lua (=expr shows the value)
  if not PromptStr('Command: ', '', Name) then
  begin
    Msg('');
    Exit;
  end;
  Name := Trim(Name);
  if Name = '' then
  begin
    List := TStringList.Create;
    try
      MainForm.ListAllCommands(List);
      R := MainForm.Choose('Commands', List, 0);
      if R >= 0 then MainForm.RunCommand(List[R]);
    finally
      List.Free;
    end;
    Exit;
  end;
  if MainForm.CommandExists(Name) then
    MainForm.RunCommand(Name)
  else
    MainForm.RunLuaLine(Name);
end;

procedure CmdHelp;
var
  Keys: TStringList;
  Items: TStringList;
  I, R: Integer;
  Cmd: string;
begin
  // key assignments sorted by command; choosing one runs its command
  Keys := TStringList.Create;
  Items := TStringList.Create;
  try
    for I := 0 to MainForm.KeyMap.Count - 1 do
      Keys.Add(Format('%-22s %s', [MainForm.KeyMap.Data[I], MainForm.KeyMap.Keys[I]]));
    Keys.Sort;
    Items.Assign(Keys);
    R := MainForm.Choose('Key assignments (Enter runs the command)', Items, 0);
    if R >= 0 then
    begin
      Cmd := Trim(Copy(Items[R], 1, 22));
      MainForm.RunCommand(Cmd);
    end;
  finally
    Keys.Free;
    Items.Free;
  end;
end;

procedure CmdVersion;
begin
  Msg(VersionLine + ' - Ode to Brief. Help > About lists the open-source software it uses.');
end;

procedure CmdShowError;
var
  L: TStringList;
begin
  if MainForm.LastError = '' then
  begin
    Msg('No errors.');
    Exit;
  end;
  L := TStringList.Create;
  try
    L.Text := MainForm.LastError;
    MainForm.Choose('Last script error', L, 0);
  finally
    L.Free;
  end;
end;

procedure CmdShell;
var
  Dir: string;
  P: TProcess;
  {$IFNDEF WINDOWS}
  Term: string;
  {$ENDIF}
begin
  // a terminal in the directory of the current file
  Dir := ExtractFileDir(CurBuffer.FileName);
  if (Dir = '') or not DirectoryExists(Dir) then Dir := GetCurrentDir;
  P := TProcess.Create(nil);
  try
    P.CurrentDirectory := Dir;
    {$IFDEF WINDOWS}
    P.Executable := 'cmd.exe';
    P.Options := [poNewConsole];
    {$ELSE}
    // $TERMINAL, x-terminal-emulator, then the common ones (extdeps)
    Term := FindTerminal;
    if Term = '' then
    begin
      Err('No terminal found: set TERMINAL, or see Help > External Programs.');
      Exit;
    end;
    P.Executable := '/bin/sh';
    P.Parameters.Add('-c');
    P.Parameters.Add('"$0" >/dev/null 2>&1 &');
    P.Parameters.Add(Term);
    {$ENDIF}
    try
      P.Execute;
    except
      on E: Exception do Err('Cannot start a shell: ' + E.Message);
    end;
  finally
    P.Free;
  end;
end;

initialization
  RegisterCommand('left', @CmdLeft, 'Cursor left (stops at column 1).');
  RegisterCommand('right', @CmdRight, 'Cursor right (may enter virtual space).');
  RegisterCommand('up', @CmdUp, 'Cursor up one line.');
  RegisterCommand('down', @CmdDown, 'Cursor down one line.');
  RegisterCommand('home', @CmdHome, 'Start of line; twice top of window; three times top of buffer.');
  RegisterCommand('end_key', @CmdEndKey, 'End of line; twice end of window; three times end of buffer.');
  RegisterCommand('page_up', @CmdPageUp, 'Page up.');
  RegisterCommand('page_down', @CmdPageDown, 'Page down.');
  RegisterCommand('top_of_buffer', @CmdTopOfBuffer, 'First character of the buffer.');
  RegisterCommand('end_of_buffer', @CmdEndOfBuffer, 'Last character of the buffer.');
  RegisterCommand('top_of_window', @CmdTopOfWindow, 'First line in the window.');
  RegisterCommand('end_of_window', @CmdEndOfWindow, 'Last line in the window.');
  RegisterCommand('word_left', @CmdWordLeft, 'Previous word.');
  RegisterCommand('word_right', @CmdWordRight, 'Next word.');
  RegisterCommand('goto_line', @CmdGotoLine, 'Go to a line number.');
  RegisterCommand('scroll_down', @CmdScrollDown, 'Scroll the text one line.');
  RegisterCommand('scroll_up', @CmdScrollUp, 'Scroll the text one line the other way.');
  RegisterCommand('line_to_top', @CmdLineToTop, 'Scroll the current line to the top of the window.');
  RegisterCommand('line_to_bottom', @CmdLineToBottom, 'Scroll the current line to the bottom of the window.');
  RegisterCommand('center_line', @CmdCenterLine, 'Scroll the current line to the middle of the window.');
  RegisterCommand('enter', @CmdEnter, 'Split the line (insert) or go to the next line (overstrike).');
  RegisterCommand('open_line', @CmdOpenLine, 'Open a new line below the current one.');
  RegisterCommand('tab', @CmdTab, 'Indent the block, or insert a tab.');
  RegisterCommand('back_tab', @CmdBackTab, 'Outdent the block, or go to the previous tab stop.');
  RegisterCommand('backspace', @CmdBackspace, 'Delete the character before the cursor.');
  RegisterCommand('delete', @CmdDelete, 'Delete the block, or the character under the cursor.');
  RegisterCommand('delete_line', @CmdDeleteLine, 'Delete the current line.');
  RegisterCommand('delete_to_eol', @CmdDeleteToEol, 'Delete to the end of the line.');
  RegisterCommand('delete_to_bol', @CmdDeleteToBol, 'Delete to the start of the line.');
  RegisterCommand('delete_prev_word', @CmdDeletePrevWord, 'Delete the previous word.');
  RegisterCommand('delete_next_word', @CmdDeleteNextWord, 'Delete the next word.');
  RegisterCommand('toggle_insert', @CmdToggleInsert, 'Switch between insert and overstrike.');
  RegisterCommand('quote', @CmdQuote, 'Insert the next key literally.');
  RegisterCommand('undo', @CmdUndo, 'Undo.');
  RegisterCommand('redo', @CmdRedo, 'Redo.');
  RegisterCommand('repeat_command', @CmdRepeatCommand, 'Repeat the next key a number of times.');
  RegisterCommand('escape', @CmdEscape, 'Remove the mark.');
  RegisterCommand('mark', @CmdMark, 'Start or remove an inclusive stream mark.');
  RegisterCommand('mark_noninclusive', @CmdMarkNonInclusive, 'Start or remove a non-inclusive mark.');
  RegisterCommand('mark_line', @CmdMarkLine, 'Start or remove a line mark.');
  RegisterCommand('mark_column', @CmdMarkColumn, 'Start or remove a column mark.');
  RegisterCommand('copy', @CmdCopy, 'Copy the block (or line) to the scrap.');
  RegisterCommand('cut', @CmdCut, 'Cut the block (or line) to the scrap.');
  RegisterCommand('paste', @CmdPaste, 'Insert the scrap.');
  RegisterCommand('paste_clipboard', @CmdPasteClipboard, 'Insert the system clipboard.');
  RegisterCommand('search_forward', @CmdSearchForward, 'Search forward.');
  RegisterCommand('search_backward', @CmdSearchBackward, 'Search backward.');
  RegisterCommand('search_again', @CmdSearchAgain, 'Repeat the last search.');
  RegisterCommand('toggle_case', @CmdToggleCase, 'Toggle case sensitive searching.');
  RegisterCommand('toggle_regex', @CmdToggleRegex, 'Toggle regular expressions.');
  RegisterCommand('translate_forward', @CmdTranslateForward, 'Search and replace forward.');
  RegisterCommand('translate_backward', @CmdTranslateBackward, 'Search and replace backward.');
  RegisterCommand('translate_again', @CmdTranslateAgain, 'Repeat the last translate.');
  RegisterCommand('drop_bookmark', @CmdDropBookmark, 'Drop a bookmark (0-9, a-z).');
  RegisterCommand('jump_bookmark', @CmdJumpBookmark, 'Jump to a bookmark.');
  RegisterCommand('toggle_bookmark_scope', @CmdToggleBookmarkScope,
    'Make bookmarks global or local to each file.');
  RegisterCommand('edit_file', @CmdEditFile, 'Edit a file.');
  RegisterCommand('read_file', @CmdReadFile, 'Insert a file at the cursor.');
  RegisterCommand('write_buffer', @CmdWriteBuffer, 'Write the buffer, or the block to a file.');
  RegisterCommand('change_output_file', @CmdChangeOutputFile, 'Change the buffer''s file name.');
  RegisterCommand('buffer_list', @CmdBufferList, 'Pick a buffer from a list.');
  RegisterCommand('next_buffer', @CmdNextBuffer, 'Next buffer.');
  RegisterCommand('prev_buffer', @CmdPrevBuffer, 'Previous buffer.');
  RegisterCommand('delete_buffer', @CmdDeleteBuffer, 'Delete (close) the buffer.');
  RegisterCommand('display_file_name', @CmdDisplayFileName, 'Show the file name and position.');
  RegisterCommand('exit', @CmdExit, 'Exit, asking about modified buffers.');
  RegisterCommand('write_and_exit', @CmdWriteAndExit, 'Write all modified buffers and exit.');
  RegisterCommand('change_window', @CmdChangeWindow, 'Move to an adjacent window.');
  RegisterCommand('create_window', @CmdCreateWindow, 'Split the window.');
  RegisterCommand('delete_window', @CmdDeleteWindow, 'Delete an adjacent window.');
  RegisterCommand('close_window', @CmdCloseWindow, 'Close the current window.');
  RegisterCommand('resize_window', @CmdResizeWindow, 'Move a window edge.');
  RegisterCommand('zoom_window', @CmdZoomWindow, 'Zoom the window or restore the layout.');
  RegisterCommand('remember', @CmdRemember, 'Start/stop recording a keystroke macro.');
  RegisterCommand('playback', @CmdPlayback, 'Play back the keystroke macro.');
  RegisterCommand('reload_scripts', @CmdReloadScripts, 'Reset keys and menu, then rerun init.lua.');
  RegisterCommand('menu', @CmdMenu, 'Open the menu bar.');
  RegisterCommand('execute_command', @CmdExecuteCommand, 'Run a command by name, or a line of Lua.');
  RegisterCommand('help', @CmdHelp, 'List key assignments.');
  RegisterCommand('version', @CmdVersion, 'Show the version.');
  RegisterCommand('show_error', @CmdShowError, 'Show the last script error.');
  RegisterCommand('shell', @CmdShell, 'Open a terminal in the file''s directory.');

end.
