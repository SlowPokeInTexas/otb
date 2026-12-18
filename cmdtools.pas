unit cmdtools;

{ Larger Multi-Edit tools: file compare (diff), ctags tags, version control
  (git), sessions, HTML export, hex view, customising, help search.

  Like the other command units: plain RTL/LCL/FCL, so GTK2 and Windows
  behave the same; external programs (git, ctags) are run through the
  shell with TProcess. }

{$mode objfpc}{$H+}
{ event handlers and callbacks keep their signatures, used or not }
{$WARN 5024 OFF}

interface

uses
  Classes, SysUtils, Math, StrUtils, LazUTF8, LazFileUtils,
  commands, edcore, editorframe, buffers, winlayout, cmdbrief, cmdextra, tagindex;

type
  THunk = record
    A1, ACount, B1, BCount: Integer;   // 1-based start lines and counts
  end;
  THunks = array of THunk;

  { the footer of a list of tags, which start at its item First }
  TTagFooter = class
    Tags: TTagEntries;
    First: Integer;
    function Text(Index: Integer): string;
  end;

{ line diff (Myers); hunks of changed lines between A and B }
function DiffLines(A, B: TStrings): THunks;
function CompareBuffers(BA, BB: TBuffer): Integer;   // number of differences
function GotoDifference(Forward: Boolean): Boolean;
function UnifiedDiff(A, B: TStrings; const NameA, NameB: string; const H: THunks): string;
function ExportHtml(const FileName: string): Integer;
{ 'Generate Tags', or 'Re-generate Tags' when there are tags for the
  current file or for the directory otb was started in }
function GenerateTagsTitle: string;
{ opens the tag's file and goes to its line (found again when lines moved) }
procedure GotoTagEntry(const E: TTagEntry);
{ the tag sources the tag commands use, those of the current file first }
function ActiveTagFiles: TStringArray;
{ the whole source line of a tag as it is now, after its file and line }
function TagPreview(const E: TTagEntry): string;
{ goes to A[Index]; tag_find_again then goes through the rest of A }
procedure GotoTagOf(const A: TTagEntries; Index: Integer);

implementation

uses
  main, context, flashmark, outline, tagdlg, taggen, plugins;

{ again: compiling the units above can reset it (a uses cycle) }
{$WARN 5024 OFF}

var
  DiffA: Integer = -1;     // buffer ids of the last compare
  DiffB: Integer = -1;
  Hunks: THunks;
  HunkIdx: Integer = -1;
  // tags
  TagMatches: TTagEntries = nil;   // of the last lookup
  TagIdx: Integer = -1;
  ToolOutput: string = '';   // the last git output

{ ---------------- diff ---------------- }

function DiffLines(A, B: TStrings): THunks;
var
  N, M, MaxD, D, K, X, Y, I, Off, PrevK, PrevX, PrevY: Integer;
  V: array of Integer;
  Trace: array of array of Integer;
  Pairs: array of TPoint;   // matched (x, y), 0-based, collected backwards
  NP, AI, BI, Cnt: Integer;
  Found: Boolean;
begin
  Result := nil;
  N := A.Count;
  M := B.Count;
  MaxD := N + M;
  Off := MaxD + 1;
  SetLength(V, 2 * MaxD + 3);
  V[Off + 1] := 0;
  Found := False;
  Trace := nil;
  D := 0;
  while D <= MaxD do
  begin
    SetLength(Trace, D + 1);
    K := -D;
    while K <= D do
    begin
      if (K = -D) or ((K <> D) and (V[Off + K - 1] < V[Off + K + 1])) then
        X := V[Off + K + 1]
      else
        X := V[Off + K - 1] + 1;
      Y := X - K;
      while (X < N) and (Y < M) and (A[X] = B[Y]) do
      begin
        Inc(X);
        Inc(Y);
      end;
      V[Off + K] := X;
      if (X >= N) and (Y >= M) then
      begin
        Found := True;
        Break;
      end;
      Inc(K, 2);
    end;
    Trace[D] := Copy(V);
    if Found then Break;
    Inc(D);
    if D > 20000 then Fail('The files are too different to compare.');
  end;
  // walk back through the trace collecting matched line pairs
  SetLength(Pairs, Min(N, M) + 1);
  NP := 0;
  X := N;
  Y := M;
  for I := D downto 0 do
  begin
    K := X - Y;
    if (I = 0) then
    begin
      while (X > 0) and (Y > 0) do
      begin
        Dec(X); Dec(Y);
        Pairs[NP] := Point(X, Y); Inc(NP);
      end;
      Break;
    end;
    V := Trace[I - 1];
    if (K = -I) or ((K <> I) and (V[Off + K - 1] < V[Off + K + 1])) then
      PrevK := K + 1
    else
      PrevK := K - 1;
    PrevX := V[Off + PrevK];
    PrevY := PrevX - PrevK;
    while (X > PrevX) and (Y > PrevY) do
    begin
      Dec(X); Dec(Y);
      Pairs[NP] := Point(X, Y); Inc(NP);
    end;
    X := PrevX;
    Y := PrevY;
  end;
  // turn the gaps between matched pairs into hunks
  AI := 0;
  BI := 0;
  Cnt := 0;
  for I := NP - 1 downto -1 do
  begin
    if I >= 0 then
    begin
      X := Pairs[I].X;
      Y := Pairs[I].Y;
    end
    else
    begin
      X := N;
      Y := M;
    end;
    if (X > AI) or (Y > BI) then
    begin
      SetLength(Result, Cnt + 1);
      Result[Cnt].A1 := AI + 1;
      Result[Cnt].ACount := X - AI;
      Result[Cnt].B1 := BI + 1;
      Result[Cnt].BCount := Y - BI;
      Inc(Cnt);
    end;
    AI := X + 1;
    BI := Y + 1;
  end;
end;

procedure BufferLines(B: TBuffer; L: TStrings);
var
  N: Int64;
begin
  if B.IsLarge then Fail('Large files cannot be compared.');
  L.Clear;
  for N := 1 to B.TotalLines do L.Add(B.LineText(N));
  // an empty buffer has no lines rather than one empty line
  if (L.Count = 1) and (L[0] = '') then L.Clear;
end;

function FrameFor(B: TBuffer; Avoid: TEditorFrame): TEditorFrame;
var
  I: Integer;
  F: TEditorFrame;
begin
  Result := nil;
  for I := 0 to MainForm.Frames.Count - 1 do
  begin
    F := TEditorFrame(MainForm.Frames[I]);
    if (F.Buffer = B) and (F <> Avoid) then Exit(F);
  end;
end;

procedure ShowLineIn(F: TEditorFrame; Line: Integer);
begin
  if F = nil then Exit;
  Line := EnsureRange(Line, 1, Max(1, F.Editor.Lines.Count));
  F.Editor.CaretXY := Point(1, Line);
  F.Editor.TopLine := Max(1, Line - 3);
end;

function CompareBuffers(BA, BB: TBuffer): Integer;
var
  A, B: TStringList;
begin
  A := TStringList.Create;
  B := TStringList.Create;
  try
    BufferLines(BA, A);
    BufferLines(BB, B);
    Hunks := DiffLines(A, B);
  finally
    A.Free;
    B.Free;
  end;
  DiffA := BA.Id;
  DiffB := BB.Id;
  HunkIdx := -1;
  Result := Length(Hunks);
end;

function GotoDifference(Forward: Boolean): Boolean;
var
  BA, BB: TBuffer;
  FA, FB: TEditorFrame;
  H: THunk;
begin
  Result := False;
  BA := MainForm.Buffers.FindById(DiffA);
  BB := MainForm.Buffers.FindById(DiffB);
  if (BA = nil) or (BB = nil) then Fail('Compare two files first.');
  if Length(Hunks) = 0 then
  begin
    Msg('The files are identical.');
    Exit;
  end;
  if Forward then
  begin
    if HunkIdx >= High(Hunks) then begin Msg('No more differences.'); Exit; end;
    Inc(HunkIdx);
  end
  else
  begin
    if HunkIdx <= 0 then begin Msg('No previous differences.'); Exit; end;
    Dec(HunkIdx);
  end;
  H := Hunks[HunkIdx];
  // both files move to the difference when they are on screen
  FA := FrameFor(BA, nil);
  FB := FrameFor(BB, FA);
  if FA = nil then
  begin
    MainForm.ShowBufferInActive(BA);
    FA := Frm;
  end;
  ShowLineIn(FA, H.A1);
  ShowLineIn(FB, H.B1);
  if (H.ACount > 0) and (H.BCount > 0) then
    Msg(Format('Difference %d of %d: %d line(s) changed at %d / %d.',
      [HunkIdx + 1, Length(Hunks), Max(H.ACount, H.BCount), H.A1, H.B1]))
  else if H.ACount > 0 then
    Msg(Format('Difference %d of %d: %d line(s) only in the first file at %d.',
      [HunkIdx + 1, Length(Hunks), H.ACount, H.A1]))
  else
    Msg(Format('Difference %d of %d: %d line(s) only in the second file at %d.',
      [HunkIdx + 1, Length(Hunks), H.BCount, H.B1]));
  Result := True;
end;

function UnifiedDiff(A, B: TStrings; const NameA, NameB: string; const H: THunks): string;
const
  Ctx = 3;
var
  Outp: TStringList;
  I, J, S1, E1, S2, Start, Stop, Next: Integer;
begin
  Outp := TStringList.Create;
  try
    Outp.Add('--- ' + NameA);
    Outp.Add('+++ ' + NameB);
    I := 0;
    while I <= High(H) do
    begin
      // join hunks whose context would overlap
      Start := I;
      Stop := I;
      while (Stop < High(H)) and
        (H[Stop + 1].A1 - (H[Stop].A1 + H[Stop].ACount) <= 2 * Ctx) do Inc(Stop);
      S1 := Max(1, H[Start].A1 - Ctx);
      S2 := Max(1, H[Start].B1 - (H[Start].A1 - S1));
      E1 := Min(A.Count, H[Stop].A1 + H[Stop].ACount - 1 + Ctx);
      Outp.Add(Format('@@ -%d,%d +%d,%d @@', [S1, E1 - S1 + 1, S2,
        (E1 - S1 + 1) + (H[Stop].B1 + H[Stop].BCount - H[Start].B1) -
        (H[Stop].A1 + H[Stop].ACount - H[Start].A1)]));
      J := S1;
      for Next := Start to Stop do
      begin
        while J < H[Next].A1 do begin Outp.Add(' ' + A[J - 1]); Inc(J); end;
        for J := H[Next].A1 to H[Next].A1 + H[Next].ACount - 1 do Outp.Add('-' + A[J - 1]);
        for J := H[Next].B1 to H[Next].B1 + H[Next].BCount - 1 do Outp.Add('+' + B[J - 1]);
        J := H[Next].A1 + H[Next].ACount;
      end;
      while J <= E1 do begin Outp.Add(' ' + A[J - 1]); Inc(J); end;
      I := Stop + 1;
    end;
    if Length(H) = 0 then Outp.Add('(no differences)');
    Result := TrimRight(Outp.Text);
  finally
    Outp.Free;
  end;
end;

function ChooseOtherBuffer(const ATitle: string): TBuffer;
var
  Items: TStringList;
  I, R: Integer;
  FN: string;
begin
  Result := nil;
  Items := TStringList.Create;
  try
    for I := 0 to MainForm.Buffers.Count - 1 do
      Items.Add(MainForm.Buffers[I].DisplayName);
    Items.Add('<Open a file...>');
    R := MainForm.Choose(ATitle, Items, Min(MainForm.Buffers.IndexOf(CurBuffer) + 1,
      Items.Count - 1));
  finally
    Items.Free;
  end;
  if R < 0 then Exit;
  if R < MainForm.Buffers.Count then Exit(MainForm.Buffers[R]);
  if MainForm.FileDialog(False, True, ATitle, '', FN) then
    Result := MainForm.OpenBuffer(FN);
end;

procedure CmdCompareFiles;
var
  BA, BB: TBuffer;
  N: Integer;
  S: string;
begin
  BA := CurBuffer;
  BB := ChooseOtherBuffer('Compare ' + BA.DisplayName + ' with');
  if BB = nil then Exit;
  if BB = BA then Fail('Choose a different buffer.');
  N := CompareBuffers(BA, BB);
  // side by side: the second file in a window to the right
  if FrameFor(BB, nil) = nil then
  begin
    if MainForm.SplitActive(dirRight, S) then
      MainForm.ShowBufferInActive(BB)
    else
      Msg(S);
  end;
  if N = 0 then Msg('The files are identical.')
  else
  begin
    GotoDifference(True);
    Msg(Format('%d difference(s). Next / Previous Difference step through them.', [N]) );
  end;
end;

procedure CmdNextDifference;
begin
  GotoDifference(True);
end;

procedure CmdPreviousDifference;
begin
  GotoDifference(False);
end;

procedure ReportDiff(Composite: Boolean);
var
  BA, BB: TBuffer;
  A, B, Outp: TStringList;
  I, J, AI: Integer;
begin
  BA := MainForm.Buffers.FindById(DiffA);
  BB := MainForm.Buffers.FindById(DiffB);
  if (BA = nil) or (BB = nil) then
  begin
    CmdCompareFiles;
    BA := MainForm.Buffers.FindById(DiffA);
    BB := MainForm.Buffers.FindById(DiffB);
    if (BA = nil) or (BB = nil) then Exit;
  end;
  A := TStringList.Create;
  B := TStringList.Create;
  Outp := TStringList.Create;
  try
    BufferLines(BA, A);
    BufferLines(BB, B);
    Hunks := DiffLines(A, B);
    if not Composite then
      SetBufferText(ToolBuffer('*diff*'), UnifiedDiff(A, B, BA.DisplayName, BB.DisplayName, Hunks))
    else
    begin
      // the whole first file with the second file's changes merged in
      AI := 1;
      for I := 0 to High(Hunks) do
      begin
        while AI < Hunks[I].A1 do begin Outp.Add('  ' + A[AI - 1]); Inc(AI); end;
        for J := Hunks[I].A1 to Hunks[I].A1 + Hunks[I].ACount - 1 do Outp.Add('- ' + A[J - 1]);
        for J := Hunks[I].B1 to Hunks[I].B1 + Hunks[I].BCount - 1 do Outp.Add('+ ' + B[J - 1]);
        AI := Hunks[I].A1 + Hunks[I].ACount;
      end;
      while AI <= A.Count do begin Outp.Add('  ' + A[AI - 1]); Inc(AI); end;
      SetBufferText(ToolBuffer('*composite*'), TrimRight(Outp.Text));
    end;
    Msg(Format('%d difference(s).', [Length(Hunks)]));
  finally
    A.Free;
    B.Free;
    Outp.Free;
  end;
end;

procedure CmdDifferenceReport;
begin
  ReportDiff(False);
end;

procedure CmdCompositeDiff;
begin
  ReportDiff(True);
end;

{ ---------------- tags (ctags) ---------------- }

function FindTagsFile(out Dir: string): string;
var
  D: string;
begin
  D := ExtractFileDir(CurBuffer.FileName);
  if D = '' then D := GetCurrentDir;
  Result := FindTagsFrom(D, Dir);
end;

function GenerateTagsTitle: string;
var
  Dir: string;
begin
  if (FindTagsFrom(context.SessionDir, Dir) <> '') or
     ((MainForm.ActiveFrame <> nil) and (FindTagsFile(Dir) <> '')) then
    Result := 'Re-generate Tags'
  else
    Result := 'Generate Tags';
end;

function ActiveTagFiles: TStringArray;
var
  FN: string;
begin
  FN := '';
  if MainForm.ActiveFrame <> nil then FN := CurBuffer.FileName;
  Result := KnownTagFiles(FN);
end;

function TagFilesOrFail: TStringArray;
begin
  Result := ActiveTagFiles;
  if Length(Result) = 0 then
    Fail('No tags yet: Tools > Generate Tags makes them.');
end;

procedure LookupTag(const Name: string);
begin
  TagIdx := -1;
  TagMatches := nil;
  TagMatches := LookupTags(TagFilesOrFail, Name);
  if Length(TagMatches) = 0 then FailFmt('Tag "%s" not found.', [Name]);
end;

{ from the caret (a large file, and tags without line numbers) }
function SearchTagText(const Pat: string): Boolean;
var
  O: TSearchOptions;
begin
  O.Backward := False; O.Regex := False; O.MatchCase := True;
  O.WholeWord := False; O.Skip := False;
  Result := (Pat <> '') and SearchSimple(Pat, O);
  Frm.DropTransientSelection;
end;

procedure GotoTagEntryJump(const E: TTagEntry);
var
  B: TBuffer;
  R: TTagResolver;
  Line: Integer;
  Found: Boolean;
begin
  if not FileExists(E.FileName) then FailFmt('File not found: %s', [E.FileName]);
  PushPosition;
  B := MainForm.OpenBuffer(E.FileName);
  MainForm.ShowBufferInActive(B);
  if not B.IsLarge then
  begin
    R := TTagResolver.Create(B.Master.Lines);
    try
      Line := R.Resolve(E, Found);
    finally
      R.Free;
    end;
    MoveTo(Line, 1);
  end
  else if E.Line > 0 then
  begin
    MoveTo(E.Line, 1);
    Found := (E.Pattern = '') or AnsiStartsStr(E.Pattern, LineText(E.Line));
  end
  else
  begin
    MoveTo(1, 1);
    Found := SearchTagText(E.Pattern);
  end;
  // the name it arrived at glows, then fades
  if Pos(E.Name, LineText(CurLine)) > 0 then FlashNameOnLine(Ed, Ed.CaretY, E.Name)
  else FlashNameOnLine(Ed, Ed.CaretY, TagTail(E.Name));
  if Found then
    Msg(Format('%s: %s:%d', [E.Name, ExtractFileName(E.FileName), CurLine]))
  else
    Msg('Tag found, but its line has changed.');
end;

{ a jump: centred when it lands off screen (edcore.BeginJump) }
procedure GotoTagEntry(const E: TTagEntry);
begin
  BeginJump;
  try
    GotoTagEntryJump(E);
  finally
    EndJump;
  end;
end;

{ the text of a file not open here that is too big to preview is not read }
const
  MaxPreviewFile = 8 * 1024 * 1024;

function TagPreview(const E: TTagEntry): string;
var
  B: TBuffer;
  SL: TStringList;
  R: TTagResolver;
  Lines: TStrings;
  Line: Integer;
  Found: Boolean;
  S: string;
begin
  Line := E.Line;
  S := E.Pattern;   // when the file cannot be read
  B := MainForm.Buffers.FindByFile(E.FileName);
  SL := nil;
  R := nil;
  try
    Lines := nil;
    if B <> nil then
    begin
      if not B.IsLarge then Lines := B.Master.Lines
      else if Line > 0 then S := B.LineText(Line);
    end
    else if FileExists(E.FileName) and (FileSizeUtf8(E.FileName) <= MaxPreviewFile) then
    begin
      SL := TStringList.Create;
      try
        SL.Text := ReadFileText(E.FileName);
        Lines := SL;
      except
        on EStreamError do ;   // not readable: the tag's own text
      end;
    end;
    if (Lines <> nil) and (Lines.Count > 0) then
    begin
      R := TTagResolver.Create(Lines);
      Line := R.Resolve(E, Found);
      // not there any more: what the tag says
      if Found then S := Lines[Line - 1] else Line := E.Line;
    end;
  finally
    R.Free;
    SL.Free;
  end;
  Result := E.FileName;
  if Line > 0 then Result := Result + ':' + IntToStr(Line);
  Result := Result + LineEnding + Trim(StringReplace(S, #9, ' ', [rfReplaceAll]));
  UTF8FixBroken(Result);
end;

function TTagFooter.Text(Index: Integer): string;
begin
  Dec(Index, First);
  if (Index >= 0) and (Index <= High(Tags)) then Result := TagPreview(Tags[Index])
  else Result := '';
end;

procedure GotoTag(Index: Integer);
begin
  GotoTagEntry(TagMatches[Index]);
  TagIdx := Index;
  if Length(TagMatches) > 1 then
    Msg(Format('Tag %d of %d: %s', [Index + 1, Length(TagMatches),
      ExtractFileName(TagMatches[Index].FileName)]));
end;

procedure GotoTagOf(const A: TTagEntries; Index: Integer);
begin
  TagMatches := A;
  GotoTag(Index);
end;

procedure FindTagInteractive(const Name: string);
var
  Items: TStringList;
  Footer: TTagFooter;
  I, R: Integer;
begin
  LookupTag(Name);
  if Length(TagMatches) = 1 then
  begin
    GotoTag(0);
    Exit;
  end;
  Items := TStringList.Create;
  Footer := TTagFooter.Create;
  try
    Footer.Tags := TagMatches;
    for I := 0 to High(TagMatches) do
      Items.Add(TagLine(TagMatches[I], ''));
    R := MainForm.Choose(Format('Tag "%s" (%d matches)', [Name, Length(TagMatches)]), Items, 0,
      @Footer.Text);
  finally
    Footer.Free;
    Items.Free;
  end;
  if R >= 0 then GotoTag(R);
end;

procedure CmdTagSymbols;
var
  E: TTagEntry;
  FN: string;
begin
  FN := CurBuffer.FileName;
  if FN <> '' then FN := ExpandFileName(FN);
  if not PickSymbol(TagFilesOrFail, FN, '', E) then Exit;
  TagMatches := nil;
  SetLength(TagMatches, 1);
  TagMatches[0] := E;
  GotoTag(0);
end;

procedure CmdTagFind;
var
  W: string;
begin
  W := WordAtCaret;
  if W = '' then Fail('No word at the cursor.');
  FindTagInteractive(W);
end;

procedure CmdTagPrompt;
var
  W: string;
begin
  if not AskText('Prompt for Tag', '&Tag:', 'Tag: ', WordAtCaret, W, 'tag') or
     (Trim(W) = '') then
  begin
    Msg('');
    Exit;
  end;
  FindTagInteractive(Trim(W));
end;

procedure CmdTagFindAgain;
begin
  if TagMatches = nil then Fail('Find a tag first.');
  if TagIdx >= High(TagMatches) then
  begin
    Msg('No more matches for that tag.');
    Exit;
  end;
  GotoTag(TagIdx + 1);
end;

procedure CmdTagBack;
begin
  if not PopPosition then Msg('Nothing to go back to.');
end;

procedure CmdTagListFiles;
var
  Tags: TStringArray;
  Ix: ITagIndex;
  Files: TStringList;
  I, R: Integer;
begin
  Tags := TagFilesOrFail;
  Files := TStringList.Create;
  try
    Files.Sorted := True;
    Files.Duplicates := dupIgnore;
    for I := 0 to High(Tags) do
    begin
      Ix := LoadTagIndex(Tags[I]);
      if Ix <> nil then Ix.ListFiles(Files);
    end;
    R := MainForm.Choose('Tagged files', Files, 0);
    if R >= 0 then MainForm.ShowBufferInActive(MainForm.OpenBuffer(Files[R]));
  finally
    Files.Free;
  end;
end;

{ new tags: the commands and the outline use them at once }
procedure TagsWritten(const Source: string);
begin
  // the last lookup's matches came from the old ones
  TagMatches := nil;
  TagIdx := -1;
  MainForm.MenuBar.UpdateEnabled;   // Generate Tags is now Re-generate Tags
  if OutlineView <> nil then OutlineView.Refresh;
end;

function Quote(const S: string): string;
begin
  Result := ShellQuote(S);
end;

{ asks for a directory tree, starting from the one otb was started in }
procedure CmdTagRegenerate;
var
  D, Def, Title: string;
begin
  Title := GenerateTagsTitle;
  Def := context.SessionDir;
  if Def = '' then Def := GetCurrentDir;
  if not AskText(Title, '&Directory tree:', Title + ' for directory tree: ',
    Def, D, 'path', True) or (Trim(D) = '') then
  begin
    Msg('');
    Exit;
  end;
  GenerateTags(D);
end;

procedure CmdTagScanFile;
var
  D: string;
begin
  if CurBuffer.FileName = '' then Fail('The buffer has no file.');
  if FindTagsFile(D) = '' then D := ExtractFileDir(CurBuffer.FileName);
  ScanTags(D, Quote(ExtractRelativePath(IncludeTrailingPathDelimiter(D),
    CurBuffer.FileName)), ExpandFileName(CurBuffer.FileName));
end;

procedure CmdTagScanWildcard;
var
  D, Mask: string;
begin
  D := ExtractFileDir(CurBuffer.FileName);
  if D = '' then D := GetCurrentDir;
  if not AskText('Wildcard Tag Scan', '&Files (e.g. *.pas *.c):',
    'Files to scan (e.g. *.pas *.c): ', '*', Mask, 'tagmask') or (Trim(Mask) = '') then
  begin
    Msg('');
    Exit;
  end;
  ScanTags(D, Mask, '');
end;

procedure CmdTagScanProject;
var
  D, Def: string;
begin
  if FindTagsFile(Def) = '' then Def := ExtractFileDir(CurBuffer.FileName);
  if Def = '' then Def := GetCurrentDir;
  if not AskText('Scan Project for Tags', '&Directory tree:', 'Scan directory tree: ',
    Def, D, 'path', True) or (Trim(D) = '') then
  begin
    Msg('');
    Exit;
  end;
  GenerateTags(D);
end;

procedure CmdTagConfigure;
var
  S: string;
begin
  if AskText('Configure Tags', '&ctags command:', 'ctags command: ', CtagsCmd, S) and
     (Trim(S) <> '') then
    CtagsCmd := Trim(S);
  Msg('');
end;

{ ---------------- version control (git) ---------------- }

var
  VcsFile: string = '';

{ the file the Vcs commands work on: the buffer's file, or (from the *vcs*
  output buffer) the file of the last Vcs command }
function TargetFile: string;
begin
  if CurBuffer.FileName <> '' then VcsFile := CurBuffer.FileName
  else if VcsFile = '' then Fail('The buffer has no file.');
  Result := VcsFile;
end;

function FileDirOrFail: string;
begin
  Result := ExtractFileDir(TargetFile);
end;

procedure GitToBuffer(const Args, ATitle: string);
var
  Outp: string;
  Code: Integer;
begin
  Code := RunTool('git ' + Args, FileDirOrFail, Outp);
  Outp := TrimRight(Outp);
  if Outp = '' then Outp := '(no output)';
  ToolOutput := '$ git ' + Args + #10 + Outp;
  SetBufferText(ToolBuffer('*vcs*'), ToolOutput);
  if Code <> 0 then Msg(Format('git exited with %d.', [Code])) else Msg(ATitle);
end;

function FileArg: string;
begin
  Result := Quote(ExtractFileName(TargetFile));
end;

procedure CmdVcsHistory;
begin
  GitToBuffer('log --follow --date=short --format="%h %ad %<(16,trunc)%an %s" -- ' + FileArg,
    'History of the file.');
end;

procedure CmdVcsCompare;
begin
  GitToBuffer('diff HEAD -- ' + FileArg, 'Changes since the last commit.');
end;

procedure CmdVcsProperties;
begin
  GitToBuffer('log -1 --format="Last commit: %h %ad %an%n  %s" --date=iso -- ' + FileArg +
    ' && git status --short -- ' + FileArg, 'File status.');
end;

procedure CmdVcsPut;
var
  M, Outp: string;
  Code: Integer;
begin
  if (CurBuffer.FileName <> '') and CurBuffer.Modified then
    if not SaveBuffer(CurBuffer) then Exit;
  if not AskText('Put (Update) Current File', 'Commit &message:', 'Commit message: ',
    '', M, 'commit') or (Trim(M) = '') then
  begin
    Msg('');
    Exit;
  end;
  Code := RunTool('git add -- ' + FileArg + ' && git commit -m ' + Quote(M) + ' -- ' +
    FileArg, FileDirOrFail, Outp);
  // keep the file on screen; the output is in *vcs* (Vcs > Browse last results)
  Outp := TrimRight(Outp);
  if Code = 0 then Msg('Committed: ' + Copy(Outp, 1, Pos(#10, Outp + #10) - 1))
  else Msg(Format('git exited with %d: %s', [Code, Copy(Outp, 1, 200)]));
  ToolOutput := Outp;
end;

procedure CmdVcsCheckout;
var
  Outp, FN: string;
  Code: Integer;
begin
  FN := TargetFile;
  if AskChoice('Discard all uncommitted changes to this file [yn]? ', 'yn',
    'Extract (Checkout) Current File', 'Discard all uncommitted changes to ' +
    ExtractFileName(FN) + '?', ['y=&Discard Changes']) <> 'y' then
  begin
    Msg('');
    Exit;
  end;
  Code := RunTool('git checkout -- ' + FileArg, FileDirOrFail, Outp);
  if Code <> 0 then FailFmt('git: %s', [Trim(Outp)]);
  RevertBuffer(MainForm.OpenBuffer(VcsFile));
  Msg('File restored from the repository.');
end;

procedure CmdVcsRefresh;
begin
  RevertBuffer(CurBuffer);
  Msg('Reloaded from disk.');
end;

procedure CmdVcsResults;
begin
  if ToolOutput <> '' then SetBufferText(ToolBuffer('*vcs*'), ToolOutput)
  else MainForm.ShowBufferInActive(ToolBuffer('*vcs*'));
end;

procedure CmdVcsRun;
begin
  MainForm.RunCommand('shell');
end;

procedure CmdVcsUser;
var
  Outp, N: string;
begin
  RunTool('git config user.name', FileDirOrFail, Outp);
  if not AskText('Change User Id', 'git &user.name:', 'git user.name (this repository): ',
    Trim(Outp), N) or (Trim(N) = '') then
  begin
    Msg('');
    Exit;
  end;
  RunTool('git config user.name ' + Quote(Trim(N)), FileDirOrFail, Outp);
  Msg('user.name set to ' + Trim(N) + '.');
end;

procedure CmdVcsNoLocks;
begin
  Msg('git has no file locks; use Put to commit.');
end;

{ ---------------- sessions ---------------- }

function SessionDir: string;
begin
  Result := ConfigDir + 'sessions' + PathDelim;
  ForceDirectories(Result);
end;

procedure SaveSession(const Name: string);
var
  L: TStringList;
  I: Integer;
  B: TBuffer;
  Pos: TPoint;
begin
  L := TStringList.Create;
  try
    // the active buffer first, so it is shown again on load
    if CurBuffer.FileName <> '' then
      L.Add(Format('%s'#9'%d'#9'%d', [CurBuffer.FileName, CurLine, CurCol]));
    for I := 0 to MainForm.Buffers.Count - 1 do
    begin
      B := MainForm.Buffers[I];
      if (B = CurBuffer) or (B.FileName = '') then Continue;
      Pos := B.Caret;
      L.Add(Format('%s'#9'%d'#9'%d', [B.FileName, Pos.Y, Pos.X]));
    end;
    L.SaveToFile(SessionDir + Name + '.session');
  finally
    L.Free;
  end;
end;

procedure LoadSession(const Name: string);
var
  L, P: TStringList;
  I: Integer;
  B, First: TBuffer;
begin
  L := TStringList.Create;
  P := TStringList.Create;
  First := nil;
  try
    L.LoadFromFile(SessionDir + Name + '.session');
    P.Delimiter := #9;
    P.StrictDelimiter := True;
    for I := L.Count - 1 downto 0 do
    begin
      P.DelimitedText := L[I];
      if (P.Count < 1) or not FileExists(P[0]) then Continue;
      B := MainForm.OpenBuffer(P[0]);
      MainForm.ShowBufferInActive(B);
      if P.Count >= 3 then MoveTo(StrToInt64Def(P[1], 1), StrToIntDef(P[2], 1));
      First := B;
    end;
  finally
    L.Free;
    P.Free;
  end;
  if First = nil then Msg('No files of that session exist any more.')
  else Msg('Session ' + Name + ' loaded.');
end;

procedure CmdSessionManager;
var
  Items, Names: TStringList;
  SR: TSearchRec;
  R: Integer;
  N: string;
  A: Char;
begin
  Items := TStringList.Create;
  Names := TStringList.Create;
  try
    if FindFirst(SessionDir + '*.session', faAnyFile, SR) = 0 then
    begin
      repeat
        Names.Add(ChangeFileExt(SR.Name, ''));
      until FindNext(SR) <> 0;
      FindClose(SR);
    end;
    Names.Sort;
    Items.Add('<Save the open files as a session...>');
    Items.AddStrings(Names);
    R := MainForm.Choose('Sessions', Items, 0);
    if R < 0 then Exit;
    if R = 0 then
    begin
      if not AskText('Save Session', 'Session &name:', 'Session name: ', '', N) or
         (Trim(N) = '') then
      begin
        Msg('');
        Exit;
      end;
      N := Trim(N);
      if (Pos('/', N) > 0) or (Pos('\', N) > 0) then Fail('Invalid session name.');
      SaveSession(N);
      Msg('Session ' + N + ' saved.');
      Exit;
    end;
    N := Names[R - 1];
    A := AskChoice(N + ': [L]oad, [S]ave over, [D]elete? ', 'lsd', 'Session Manager',
      'Session ' + N + ':', ['l=&Load', 's=&Save Over', 'd=&Delete']);
    case A of
      'l': LoadSession(N);
      's': begin SaveSession(N); Msg('Session ' + N + ' saved.'); end;
      'd': begin DeleteFile(SessionDir + N + '.session'); Msg('Session ' + N + ' deleted.'); end;
    end;
  finally
    Items.Free;
    Names.Free;
  end;
end;

{ ---------------- HTML, hex, customise, help ---------------- }

function HtmlEscape(const S: string): string;
begin
  Result := StringReplace(S, '&', '&amp;', [rfReplaceAll]);
  Result := StringReplace(Result, '<', '&lt;', [rfReplaceAll]);
  Result := StringReplace(Result, '>', '&gt;', [rfReplaceAll]);
  Result := StringReplace(Result, '"', '&quot;', [rfReplaceAll]);
end;

{ writes the block (or the buffer) as an HTML page; returns the line count }
function ExportHtml(const FileName: string): Integer;
var
  L: TStringList;
  T, Title: string;
  K: TScrapKind;
  L1, L2, N: Int64;
begin
  L := TStringList.Create;
  try
    if HasSelection then
    begin
      GetSelection(T, K);
      L.Text := T;
    end
    else
    begin
      if CurBuffer.IsLarge then Fail('Mark a block to export from a large file.');
      L1 := 1;
      L2 := LineCount;
      for N := L1 to L2 do L.Add(LineText(N));
    end;
    Title := HtmlEscape(ExtractFileName(CurBuffer.DisplayName));
    T := '<!DOCTYPE html>' + LineEnding + '<html><head><meta charset="utf-8">' +
      '<title>' + Title + '</title>' + LineEnding +
      '<style>pre{font-family:monospace;tab-size:' + IntToStr(TabWidth) + '}</style>' +
      '</head><body>' + LineEnding + '<pre>' +
      HtmlEscape(TrimRight(L.Text)) + '</pre>' + LineEnding + '</body></html>' + LineEnding;
    WriteFileText(FileName, T);
    Result := L.Count;
  finally
    L.Free;
  end;
end;

procedure CmdCodeToHtml;
var
  FN: string;
  N: Integer;
begin
  FN := CurBuffer.FileName;
  if FN <> '' then FN := FN + '.html';
  if not MainForm.FileDialog(True, False, 'Create HTML', FN, FN) then
  begin
    Msg('');
    Exit;
  end;
  N := ExportHtml(FN);
  Msg(Format('%d lines written to %s', [N, FN]));
end;

{ read-only hex dump of the file (or buffer text) in a *hex* buffer }
procedure CmdHexMode;
var
  Data: RawByteString;
  F: TFileStream;
  L: TStringList;
  I, J: Integer;
  Hex, Asc: string;
  N: Int64;
begin
  if (CurBuffer.FileName <> '') and FileExists(CurBuffer.FileName) and not CurBuffer.Modified then
  begin
    if FileSizeUtf8(CurBuffer.FileName) > 16 * 1024 * 1024 then
      Fail('Hex view is limited to 16 MB.');
    F := TFileStream.Create(CurBuffer.FileName, fmOpenRead or fmShareDenyNone);
    try
      SetLength(Data, F.Size);
      if F.Size > 0 then F.ReadBuffer(Data[1], F.Size);
    finally
      F.Free;
    end;
  end
  else
  begin
    if CurBuffer.IsLarge then Fail('Save the file first.');
    L := TStringList.Create;
    try
      for N := 1 to LineCount do L.Add(LineText(N));
      Data := L.Text;
    finally
      L.Free;
    end;
  end;
  L := TStringList.Create;
  try
    L.Add('Hex view of ' + CurBuffer.DisplayName + Format(' (%d bytes, read-only copy)', [Length(Data)]));
    I := 1;
    while I <= Length(Data) do
    begin
      Hex := '';
      Asc := '';
      for J := I to Min(I + 15, Length(Data)) do
      begin
        Hex := Hex + IntToHex(Ord(Data[J]), 2) + ' ';
        if J - I = 7 then Hex := Hex + ' ';
        if Data[J] in [#32..#126] then Asc := Asc + Data[J] else Asc := Asc + '.';
      end;
      L.Add(Format('%.8x  %-50s %s', [I - 1, Hex, Asc]));
      Inc(I, 16);
    end;
    SetBufferText(ToolBuffer('*hex*'), TrimRight(L.Text));
  finally
    L.Free;
  end;
end;

{ opens the user's init.lua (made from the example the first time) }
procedure CmdCustomize;
var
  Dir, FN, Example: string;
begin
  Dir := IncludeTrailingPathDelimiter(GetAppConfigDir(False)) + 'scripts';
  FN := IncludeTrailingPathDelimiter(Dir) + 'init.lua';
  if not FileExists(FN) then
  begin
    ForceDirectories(Dir);
    Example := BundledFile('scripts' + PathDelim + 'examples' + PathDelim + 'init.lua');
    if Example <> '' then
      WriteFileText(FN, ReadFileText(Example))
    else
      WriteFileText(FN, '-- OTB settings: see the README (Lua API).' + #10);
  end;
  MainForm.ShowBufferInActive(MainForm.OpenBuffer(FN));
  Msg('Your settings. Save, then F9 (reload_scripts) applies them.');
end;

procedure CmdHelpSearch;
var
  S, Dir: string;
  N: Integer;
  OldCase: Boolean;
begin
  Dir := ExtractFileDir(ParamStr(0));
  if not FileExists(IncludeTrailingPathDelimiter(Dir) + 'README.md') then
    Fail('README.md not found next to the program.');
  if not AskText('Search for Help', '&Search for:', 'Search help for: ', WordAtCaret, S,
    'help') or (Trim(S) = '') then
  begin
    Msg('');
    Exit;
  end;
  OldCase := SearchCase;
  SearchCase := False;
  try
    N := FindInFiles(Trim(S), 'README.md', Dir, False);
  finally
    SearchCase := OldCase;
  end;
  if N = 0 then Msg('Not found in the help.')
  else Msg(Format('%d matches; Next Compiler Error (Ctrl+N) jumps to each.', [N]));
end;

procedure CmdCommandList;
var
  L, Items: TStringList;
  I, R: Integer;
begin
  L := TStringList.Create;
  Items := TStringList.Create;
  try
    MainForm.ListAllCommands(L);
    for I := 0 to L.Count - 1 do
      Items.Add(Format('%-24s %s', [L[I], CommandHelp(L[I])]));
    R := MainForm.Choose('Commands (Enter runs one)', Items, 0);
    if R >= 0 then MainForm.RunCommand(L[R]);
  finally
    L.Free;
    Items.Free;
  end;
end;

initialization
  OnTagsWritten := @TagsWritten;
  RegisterCommand('compare_files', @CmdCompareFiles, 'Compare this buffer with another, side by side.');
  RegisterCommand('next_difference', @CmdNextDifference, 'Next difference of the last compare.');
  RegisterCommand('previous_difference', @CmdPreviousDifference, 'Previous difference of the last compare.');
  RegisterCommand('difference_report', @CmdDifferenceReport, 'Unified diff of the last compare.');
  RegisterCommand('composite_diff', @CmdCompositeDiff, 'The first file with the changes merged in (+/-).');
  RegisterCommand('tag_symbols', @CmdTagSymbols, 'Go to any symbol in the tags: type to search.');
  RegisterCommand('view_tags', @CmdTagSymbols, 'Go to any symbol in the tags: type to search.');
  RegisterCommand('tag_find', @CmdTagFind, 'Go to the definition of the word at the cursor (ctags).');
  RegisterCommand('tag_find_again', @CmdTagFindAgain, 'Next definition of the last tag.');
  RegisterCommand('tag_back', @CmdTagBack, 'Return to where the tag was looked up.');
  RegisterCommand('tag_prompt', @CmdTagPrompt, 'Go to a tag by name.');
  RegisterCommand('tag_list_files', @CmdTagListFiles, 'Pick a file from the tags file.');
  RegisterCommand('tag_scan_file', @CmdTagScanFile, 'Add this file to the tags (runs ctags).');
  RegisterCommand('tag_update_file', @CmdTagScanFile, 'Update this file''s tags (runs ctags).');
  RegisterCommand('tag_scan_wildcard', @CmdTagScanWildcard, 'Add files matching a mask to the tags.');
  RegisterCommand('tag_scan_project', @CmdTagScanProject, 'Make tags for a directory tree (ctags -R).');
  RegisterCommand('tag_regenerate', @CmdTagRegenerate,
    'Generate (or re-generate) the tags file of a directory tree (the current directory unless another is chosen).');
  RegisterCommand('tag_configure', @CmdTagConfigure, 'Set the ctags command.');
  RegisterCommand('vcs_history', @CmdVcsHistory, 'git log of the file.');
  RegisterCommand('vcs_compare', @CmdVcsCompare, 'git diff of the file against the last commit.');
  RegisterCommand('vcs_properties', @CmdVcsProperties, 'git status and last commit of the file.');
  RegisterCommand('vcs_put', @CmdVcsPut, 'Commit the file (git add + commit).');
  RegisterCommand('vcs_checkout', @CmdVcsCheckout, 'Discard changes: restore the file from git.');
  RegisterCommand('vcs_refresh', @CmdVcsRefresh, 'Reload the file from disk.');
  RegisterCommand('vcs_results', @CmdVcsResults, 'Show the last git output.');
  RegisterCommand('vcs_run', @CmdVcsRun, 'Open a shell in the file''s directory.');
  RegisterCommand('vcs_user', @CmdVcsUser, 'Set git user.name for the repository.');
  RegisterCommand('vcs_lock', @CmdVcsNoLocks, 'git has no locks.');
  RegisterCommand('vcs_unlock', @CmdVcsNoLocks, 'git has no locks.');
  RegisterCommand('session_manager', @CmdSessionManager, 'Save and load sets of open files.');
  RegisterCommand('code_to_html', @CmdCodeToHtml, 'Write the buffer (or block) as an HTML page.');
  RegisterCommand('hex_mode', @CmdHexMode, 'Hex dump of the file in a read-only *hex* buffer.');
  RegisterCommand('customize', @CmdCustomize, 'Open your init.lua settings.');
  RegisterCommand('help_search', @CmdHelpSearch, 'Search the README.');
  RegisterCommand('help_overview', @CmdCommandList, 'List all commands with a description.');

end.
